"""Extract deterministic samples from the official test files. No network."""
import csv
import json
from pathlib import Path
import random
import re
import sys
import tarfile


def write(name, pairs):
    assert all(len(pair) == 2 for pair in pairs)
    Path(name + ".json").write_text(json.dumps(pairs, ensure_ascii=False))


def transcripts(name):
    with open(name + ".tsv", encoding="utf8") as t:
        return {r[1]: (int(r[0]), r[2]) for r in csv.reader(t, delimiter="\t", quoting=csv.QUOTE_NONE)}


def select(lang, name, other):
    target = dict(other.values())
    rows = transcripts(lang)
    clips, seen = [], set()
    # Stream just the prefix of each test archive. No extraction to untrusted paths.
    with tarfile.open(name + ".part", "r|gz") as archive:
        for item in archive:
            filename = item.name.split("/")[-1]
            if not item.isfile() or filename not in rows:
                continue
            num, ref = rows[filename]
            if num not in target or num in seen:
                continue
            seen.add(num)
            key = lang + str(num)
            audio = archive.extractfile(item).read()
            assert audio[:4] == b"RIFF"
            Path(key + ".wav").write_bytes(audio)
            clips.append(dict(key=key, lang=lang, ref=ref, target=target[num], file=filename))
            if len(clips) == 20:
                break
    assert len(clips) == 20
    return clips


def fleurs():
    a = select("en", "en_us", transcripts("zh"))
    b = select("zh", "cmn_hans_cn", transcripts("en"))
    pairs = [[x, y] if i % 2 == 0 else [y, x] for i, (x, y) in enumerate(zip(a, b))]
    write("fleurs", pairs)
    write("replay", [[x, x] for x, _ in pairs if x["lang"] == "zh"])


def ascend(holdout=False):
    import pyarrow.parquet as pq
    data = pq.read_table("full.parquet", columns=["id", "language", "audio", "transcription"])
    indices = [i for i, (lang, text) in enumerate(zip(data["language"].to_pylist(), data["transcription"].to_pylist()))
               if lang == "mixed" and re.search(r"[\u3400-\u9fff]", text) and re.search("[A-Za-z]", text)]
    items = []
    chosen = random.Random(14).sample(indices, 24)
    if holdout:
        # Preselected second panel, disjoint from the original 24 utterances.
        remaining = [i for i in indices if i not in chosen]
        chosen = random.Random(1515).sample(remaining, 24)
    for i in chosen:
        key = "mix" + data["id"][i].as_py()
        assert re.fullmatch(r"mix[0-9]+", key)
        audio = data["audio"][i].as_py()["bytes"]
        assert audio[:4] == b"RIFF"
        Path(key + ".wav").write_bytes(audio)
        items.append(dict(key=key, lang="mix", ref=data["transcription"][i].as_py()))
    write("holdout" if holdout else "ascend", [items[i:i+2] for i in range(0, len(items), 2)])


if __name__ == "__main__":
    {"fleurs": fleurs, "ascend": ascend, "holdout": lambda: ascend(True)}[sys.argv[1]]()
