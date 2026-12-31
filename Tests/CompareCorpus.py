"""Compare two runs scored with the same manifests. Print no transcriptions."""
import argparse
from pathlib import Path

from ScoreCorpus import distribution, read_lines, score


def windows(events):
    return [(x["key"], x["lane"], x["base"], x["start"], x["finish"], x["limit"])
            for x in events if x["event"] == "clip"]


def pair_runs(manifests, before, after, corpus):
    paths = [directory / (corpus + ".jsonl") for directory in (before, after)]
    timelines = list(map(read_lines, paths))
    if windows(timelines[0]) != windows(timelines[1]):
        raise ValueError(f"{corpus} — input windows or source assignments differ")
    for events in timelines:
        if events[-1]["event"] != "done" or any(events[-1][k] for k in ("lost", "cloud", "errors")):
            raise ValueError(f"{corpus} — incomplete run, dropped audio, errors or cloud requests")
        for e in events:
            if e["event"] == "clip" and abs(e["ms"] - e["base"]) > 250:
                raise ValueError(f"{corpus} — input did not run in real time")
    return [score(manifests / (corpus + ".json"), path) for path in paths]


def paired_count(rows):
    delta = [b["edits"] - a["edits"] for a, b in rows]
    return (sum(x < 0 for x in delta), sum(x == 0 for x in delta), sum(x > 0 for x in delta))


def percentile(rows, metric):
    values = distribution([row[metric] for row in rows if row[metric] is not None])
    return values["p95"] if values else "—"


def compare(manifests, before, after, corpora):
    runs = {name: pair_runs(manifests, before, after, name) for name in corpora}
    main = [[], []]
    print("# 实时字幕 · 同一批录音前后对照\n")
    print("每个单元格按旧版 → 新版列出。原有样本、双路重放和另抽的混说样本分别统计。\n")
    names = {"fleurs": "FLEURS", "ascend": "ASCEND", "replay": "同录音重放", "holdout": "另抽混说"}
    print("| 组别 | 输入 | 识别错误率 | 全程方向正确 / 英文词召回 | chrF2 | BLEU | 首译中位 ms | 末译中位 ms |")
    print("|---|---|---:|---:|---:|---:|---:|---:|")
    for corpus, pair in runs.items():
        for i, (_, rows) in enumerate(pair):
            if corpus in ("fleurs", "ascend"):
                main[i].extend(rows)
        groups = {"fleurs": ["en", "zh"], "replay": ["zh系统音频", "zh麦克风"]}.get(corpus, ["mix"])
        for key in groups:
            old, new = (run[0][key] for run in pair)
            label = {"en": "英译中", "zh": "中译英", "mix": "混说"}.get(key, key[2:])
            def change(get):
                return f"{get(old)} → {get(new)}"
            counts = change(lambda s: f'{s["recalled"]}/{s["words"]}' if key == "mix"
                            else f'{s["allCorrect"]}/{s["n"]}')
            fields = [names[corpus], label, change(lambda s: f'{s["errorRate"]:.2f}%'), counts]
            for measure in ("live", "liveBLEU"):
                fields.append(change(lambda x: f"{x[measure]:.2f}") if key != "mix" else "—")
            fields.extend(change(lambda s: s[k]["median"] if s[k] else "—") for k in ("first", "last"))
            print("| " + " | ".join(fields) + " |")
    if main[0]:
        better, same, worse = paired_count(zip(*main))
        print(f"\n原有 {len(main[0])} 条录音中，识别编辑数减少 {better} 条、持平 {same} 条、增加 {worse} 条。")
        for label, rows in zip(("旧版", "新版"), main):
            print(f"\n- {label}产生定稿译文的录音共 {sum(r['translated'] for r in rows)} 条。"
                  f"首译 P95 为 {percentile(rows, 'first')} ms，末译 P95 为 {percentile(rows, 'last')} ms。")
    print("\n识别错误率越低越好。英译中按词，中译英按字，混说按汉字和英文单词计算。"
          "翻译分数越高代表越接近参考译文，混说缺少参考译文。首译从开口起算，末译从最后一个信号块算起。"
          "末译提前可能有尾部噪声或漏识，时间统计仅包括有相应输出的样本。\n")
    for corpus, pair in runs.items():
        print("## " + names[corpus] + "\n")
        print("| 编号 | 输入 | 识别编辑数 | 方向通过 / 英文词命中数 | 段数 | 首译 ms | 末译 ms |")
        print("|---|---|---:|---:|---:|---:|---:|")
        for a, b in zip(pair[0][1], pair[1][1]):
            def entry(k):
                values = [x[k] for x in (a, b)]
                if k == "allCorrect":
                    values = ["是" if v else "否" for v in values]
                return " → ".join(str(v) if v is not None else "—" for v in values)
            print("| " + " | ".join([a["key"], a["lane"], entry("edits"),
                  entry("recalled" if a["lang"] == "mix" else "allCorrect"),
                  entry("segments"), entry("first"), entry("last")]) + " |")
        print()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("manifests", "before", "after"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--extra", action="store_true", help="Include replay and the separate ASCEND panel")
    args = parser.parse_args()
    names = ["fleurs", "ascend"] + (["replay", "holdout"] if args.extra else [])
    compare(args.manifests, args.before, args.after, names)
