"""Matched, silent technical speech probes. Only synthetic voices go to files."""
import argparse
from array import array
import json
from pathlib import Path
import subprocess
import tempfile
import wave

pairs = [
    ("请检查", "working electrode", "的状态"),
    ("我们要测量", "current density", "随时间的变化"),
    ("请报告", "charge transfer resistance", "的数值"),
    ("我们改用", "cyclic voltammetry", "来做这个实验"),
    ("请更新", "reference electrode", "的校准记录"),
    ("请记录", "open circuit voltage", "和环境温度"),
    ("程序崩溃可能是因为", "memory leak", ""),
    ("请再次运行", "unit test", "确认结果"),
    ("这次更新修复了一个", "race condition", ""),
    ("请解释", "dependency injection", "的原理"),
    ("我们需要开启", "acoustic echo cancellation", ""),
    ("请用", "version control", "管理这个项目"),
]


def render(text, voice, temp):
    if not text:
        return array("h")
    path = temp / "speech.wav"
    subprocess.run(["/usr/bin/say", "-o", str(path), "-v", voice, "-r", "165",
                    "--file-format=WAVE", "--data-format=LEI16@16000", text], check=True)
    with wave.open(str(path), "rb") as f:
        assert f.getparams()[:3] == (1, 2, 16000)
        pcm = array("h", f.readframes(f.getnframes()))
    path.unlink()
    first = next(i for i, s in enumerate(pcm) if abs(s) > 328)
    last = next(i for i, s in enumerate(reversed(pcm)) if abs(s) > 328)
    return pcm[max(0, first-640):len(pcm)-max(0, last-960)]


def prepare(folder):
    folder.mkdir(parents=True, exist_ok=True)
    clips = []
    with tempfile.TemporaryDirectory() as tmp:
        for i, parts in enumerate(pairs):
            key = f"term{i:02}"
            pcm = array("h")
            for text, voice in zip(parts, ("Tingting", "Samantha", "Tingting")):
                pcm.extend(render(text, voice, Path(tmp)))
            with wave.open(str(folder / (key + ".wav")), "wb") as f:
                f.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                f.writeframes(pcm.tobytes())
            clips.append(dict(key=key, lang="mix", ref=" ".join(parts), term=parts[1]))
    (folder / "terms.json").write_text(json.dumps([clips[i:i+2] for i in range(0,len(clips),2)], ensure_ascii=False))


def compare(folder, before, after):
    from CompareCorpus import pair_runs
    from ScoreCorpus import read_lines, units
    runs = pair_runs(folder, before, after, "terms")
    def hit(text, term):
        tokens = units(text, "mix")
        words = units(term, "mix")
        return any(tokens[i:i+len(words)] == words for i in range(len(tokens)))
    for path, (stats, rows) in zip((before, after), runs):
        events = read_lines(path / "terms.jsonl")
        clips = [x for x in events if x["event"] == "clip"]
        results = []
        for parts, c, row in zip(pairs, clips, rows, strict=True):
            source = " ".join(x["text"] for x in events if x["event"] == "final" and
                              x["lane"] == c["lane"] and c["base"] < x["end"] <= c["limit"])
            results.append([hit(source, parts[1]), hit(row["live"], parts[1])])
            print(parts[1], *results[-1], source, row["live"])
        s = stats["mix"]
        print(path.name, "term hits (source, translation)", [sum(x) for x in zip(*results)],
              "English words", s["recalled"], s["words"], "MER", s["errorRate"], s["last"])


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder", type=Path)
    p.add_argument("--compare", nargs=2, type=Path)
    args = p.parse_args()
    if args.compare:
        compare(args.folder, *args.compare)
    else:
        prepare(args.folder)
