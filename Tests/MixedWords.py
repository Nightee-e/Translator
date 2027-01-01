"""Paired exact English word matches. Retain insertions and substitutions."""
import argparse
from pathlib import Path
import re

from CompareCorpus import pair_runs
from ScoreCorpus import read_lines, units


def words(logfile, rows):
    events = read_lines(logfile)
    clips = [e for e in events if e["event"] == "clip"]
    assert len(rows) == len(clips)
    result = []
    for row, clip in zip(rows, clips):
        text = " ".join(e["text"] for e in events if e["event"] == "final" and
                        e["lane"] == clip["lane"] and clip["base"] < e["end"] <= clip["limit"])
        count = sum(bool(re.fullmatch("[a-z]+(?:'[a-z]+)*", x)) for x in units(text, "mix"))
        hit = row["recalled"]
        assert 0 <= hit <= min(count, row["words"])
        result.append((hit, row["words"] - hit, count - hit))
    return result


def summarize(folder, before, after, group):
    pair = pair_runs(folder, before, after, group)
    counts = [words(path / (group + ".jsonl"), run[1]) for path, run in zip((before, after), pair)]
    print("## " + group + "\n")
    print("| 版本 | 词命中 | 参考词未命中 | 输出词未匹配 | 召回率 | 精确率 | F1 |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for tag, run in zip(("旧版","新版"), counts):
        hits, missing, extra = (sum(col) for col in zip(*run))
        recall = hits / max(1, hits+missing)
        precision = hits / max(1, hits+extra)
        f1 = 2*hits / max(1, 2*hits + missing + extra)
        print(f"| {tag} | {hits} | {missing} | {extra} | {recall:.1%} | {precision:.1%} | {f1:.1%} |")
    delta = [b[0]-a[0] for a,b in zip(*counts)]
    print(f"\n英文命中增加 {sum(n>0 for n in delta)} 条，持平 {delta.count(0)} 条，减少 {sum(n<0 for n in delta)} 条。\n")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for field in ("folder","before","after"):
        p.add_argument(field,type=Path)
    p.add_argument("--groups", nargs="+", choices=["ascend","holdout","terms","continuous"], default=["ascend","holdout"])
    args = p.parse_args()
    for group in args.groups:
        summarize(args.folder, args.before, args.after, group)
