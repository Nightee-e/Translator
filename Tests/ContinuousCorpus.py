"""Stress-test turn boundaries with the existing mixed-speech clips."""
import argparse
import array
import json
from pathlib import Path
import sys
import wave

from CompareCorpus import pair_runs
from ScoreCorpus import read_lines, units


def prepare(folder):
    pairs = json.loads((folder / "ascend.json").read_text())
    assert len(pairs) == 12 and all(len(pair) == 2 for pair in pairs)
    streams = []
    for i, items in enumerate(zip(*pairs)):
        key = f"continuous{i}"
        ends = []
        audio = bytearray()
        for clip in items:
            if audio:
                audio.extend(bytes(160 * 16 * 2))
            with wave.open(str(folder / (clip["key"] + ".wav")), "rb") as src:
                assert src.getparams()[:3] == (1, 2, 16000)
                raw = src.readframes(src.getnframes())
            samples = array.array("h", raw)
            if sys.byteorder == "big":
                samples.byteswap()
            threshold = max(map(abs, samples)) * 0.05
            trailing = next(k for k, s in enumerate(reversed(samples)) if abs(s) > threshold)
            audio.extend(raw)
            ends.append(round((len(audio) // 2 - trailing) / 16))
        with wave.open(str(folder / (key + ".wav")), "wb") as dst:
            dst.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            dst.writeframes(audio)
        ref = " ".join(x["ref"] for x in items)
        streams.append(dict(key=key, lang="mix", ref=ref, ends=ends))
    (folder / "continuous.json").write_text(json.dumps([streams], ensure_ascii=False))


def matches(expected, observed, tolerance=400):
    # For a fixed tolerance, pair each endpoint with its earliest valid
    # counterpart. A single long caption cannot match two turns.
    i = 0
    hit = 0
    for t in sorted(observed):
        while i < len(expected) and expected[i] < t - tolerance:
            i += 1
        if i < len(expected) and expected[i] <= t + tolerance:
            hit += 1
            i += 1
    return hit


def deletions(ref, hyp):
    # Among minimum-cost alignments report the fewest deletions.
    costs = [(j, 0) for j in range(len(hyp) + 1)]
    for i, a in enumerate(ref, 1):
        prev, costs = costs, [(i, i)]
        for j, b in enumerate(hyp, 1):
            costs.append(min((prev[j-1][0] + int(a != b), prev[j-1][1]),
                             (prev[j][0] + 1, prev[j][1] + 1),
                             (costs[-1][0] + 1, costs[-1][1])))
    return costs[-1][1]


def compare(folder, before, after):
    streams, = json.loads((folder / "continuous.json").read_text())
    runs = pair_runs(folder, before, after, "continuous")
    for name, path, (stats, rows) in zip(("before", "after"), (before, after), runs):
        events = read_lines(path / "continuous.jsonl")
        hits = total = removed = 0
        for stream, row in zip(streams, rows):
            assert row["key"] == stream["key"]
            finals = [e for e in events if e["event"] == "final" and e["lane"] == row["lane"]]
            hits += matches(stream["ends"], [e["end"] for e in finals])
            total += len(stream["ends"])
            text = " ".join(e["text"] for e in finals)
            removed += deletions(units(stream["ref"], "mix"), units(text, "mix"))
        result = stats["mix"]
        n = result["segments"]
        print(name, dict(hits=hits, ends=total, captions=n,
                         f1=round(200 * hits / (total + n), 2),
                         deletions=removed, edits=result["edits"], units=result["units"],
                         mer=result["errorRate"], translatedStreams=result["translated"]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BEFORE", "AFTER"))
    args = parser.parse_args()
    if args.compare:
        compare(args.folder, *args.compare)
    else:
        prepare(args.folder)
