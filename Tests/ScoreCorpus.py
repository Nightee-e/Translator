"""Score offline results. No network, no publishing of speech or transcripts."""
import collections
import json
import math
import re
import statistics
import sys
import unicodedata
from pathlib import Path

from sacrebleu.metrics import BLEU, CHRF


def read_lines(file):
    return [json.loads(line) for line in Path(file).read_text().splitlines()]


def normalize(s):
    return unicodedata.normalize("NFKC", s).casefold().replace("’", "'")


def units(s, lang):
    s = normalize(s)
    if lang == "zh":
        return [c for c in s if c.isalnum()]
    if lang == "en":
        return re.findall(r"[^\W_]+(?:'[^\W_]+)*", s)
    return re.findall(r"[\u3400-\u9fff]|[a-z]+(?:'[a-z]+)*|\d+", s)


def edits(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a):
        new = [i + 1]
        for j, y in enumerate(b):
            new.append(min(row[j] + (x != y), new[-1] + 1, row[j+1] + 1))
        row = new
    return row[-1]


def distribution(values):
    if not values:
        return None
    return dict(n=len(values), median=statistics.median(values),
                p95=sorted(values)[math.ceil(.95*len(values)) - 1])


def summarize(rows):
    result = {"n": len(rows)}
    for key in ("first", "last", "processing"):
        result[key] = distribution([x[key] for x in rows if x[key] is not None])
    for key in ("early", "translated", "segments", "low", "beforeFinish", "edits", "units",
                "mixed", "words", "recalled", "allCorrect", "complete2s"):
        result[key] = sum(x[key] for x in rows)
    result["errorRate"] = round(100*result["edits"]/result["units"], 2)
    if rows[0]["lang"] == "mix":
        # No reference direction or translation for code switching.
        del result["allCorrect"]
    else:
        for k in ("words", "recalled", "mixed"):
            del result[k]
        bleu = BLEU(tokenize="zh" if rows[0]["lang"] == "en" else "13a")
        gold = [[x["target"] for x in rows]]
        for key in ("live", "control"):
            if all(key in x for x in rows):
                hypotheses = [x[key] for x in rows]
                result[key] = round(CHRF().corpus_score(hypotheses, gold).score, 2)
                result[key + "BLEU"] = round(bleu.corpus_score(hypotheses, gold).score, 2)
    return result


def score(manifest, output, control=None):
    pairs = json.loads(Path(manifest).read_text())
    events = read_lines(output)
    assert events[0]["event"] == "ready" and events[-1]["event"] == "done"
    inputs = [item for pair in pairs for item in pair]
    clips = [e for e in events if e["event"] == "clip"]
    assert [c["key"] for c in clips] == [x["key"] for x in inputs]
    results = {e["id"]: e for e in events if e["event"] == "translation" and e["ok"]}
    baseline = {e["key"]: e["out"] for e in read_lines(control)} if control else {}
    rows = []
    for x, c in zip(inputs, clips):
        matched = [e for e in events if e.get("lane") == c["lane"] and "end" in e
                   and c["base"] < e["end"] <= c["limit"]]
        finals = [e for e in matched if e["event"] == "final"]
        success = [results[e["id"]] for e in finals if e["id"] in results]
        times = [e["ms"] for e in matched if e["event"] == "preview"] + [e["ms"] for e in success]
        # A clip can yield multiple captions. Keep wrong-language output and
        # score blanks as deletions. Never report a missing last caption as fast.
        first = min(times) - c["start"] if times else None
        complete = bool(finals) and len(success) == len(finals)
        last = max(e["ms"] for e in success) - c["finish"] if complete else None
        lang = x["lang"]
        ref = units(x["ref"], lang)
        text = " ".join(e["text"] for e in finals)
        hyp = units(text, lang)
        a, b = [collections.Counter(t for t in seq if re.fullmatch("[a-z]+(?:'[a-z]+)*", t))
                for seq in (ref, hyp)]
        record = dict(key=x["key"], lane=c["lane"], lang=lang, first=first, last=last,
                      processing=success[-1]["ms"] - finals[-1]["ms"] if complete else None,
                      early=bool(times and min(times) < c["finish"]), translated=complete,
                      segments=len(finals), low=sum(e["uncertain"] for e in finals),
                      beforeFinish=last is not None and last < 0, units=len(ref), edits=edits(ref, hyp),
                      mixed=bool(b and re.search(r"[\u3400-\u9fff]", text)),
                      words=sum(a.values()), recalled=sum((a & b).values()),
                      allCorrect=complete and all(e["lang"] == lang for e in finals),
                      complete2s=complete and last <= 2000,
                      live=" ".join(e["out"] for e in success), target=x.get("target"))
        if control:
            record["control"] = baseline[x["key"]]
        rows.append(record)
    assert sum(x["segments"] for x in rows) == sum(e["event"] == "final" for e in events)
    summary = {"run": events[-1], "boot": events[0]["boot"]}
    for lang in sorted({r["lang"] for r in rows}):
        for lane in ("", "系统音频", "麦克风"):
            group = [x for x in rows if x["lang"] == lang and (not lane or x["lane"] == lane)]
            if group:
                summary[lang + lane] = summarize(group)
    return summary, rows


if __name__ == "__main__":
    summary, _ = score(*sys.argv[1:])
    print(json.dumps(summary, ensure_ascii=False, indent=2))
