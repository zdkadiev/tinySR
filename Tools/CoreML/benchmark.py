"""Run native KeyMic against the same synthetic clips in each process."""

import argparse
import json
import os
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".build/encoder"
MODELS = ROOT / "dist/gpu/KeyMic.app/Contents/Resources/Models"
PHRASES = json.loads(Path(__file__).with_name("phrases.json").read_text())
RATES = {
    "full": 165,
    "other": 186,
    "long": 165,
    "slow": 140,
    "fast": 205,
    "notes": 152,
    "directions": 193,
    "continuous": 155,
}
VOICES = {"en": "Samantha", "ru": "Milena", "uk": "Lesya"}


def words(s):
    return re.sub(r"[^\w\s]", "", s.casefold()).split()


def errors(reference, prediction):
    a, b = words(reference), words(prediction)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a):
        new = [i + 1]
        for j, y in enumerate(b):
            new.append(min(new[-1] + 1, row[j + 1] + 1, row[j] + int(x != y)))
        row = new
    return row[-1], len(a)


def synthesize(group, code, text, rate):
    folder = OUT / "fixtures" / group
    folder.mkdir(parents=True, exist_ok=True)
    audio = folder / (code + ".aiff")
    wav = audio.with_suffix(".wav")
    subprocess.run(
        ["say", "-v", VOICES[code], "-r", str(rate), "-o", audio, text], check=True
    )
    subprocess.run(
        ["afconvert", "-f", "WAVE", "-d", "LEF32@16000", "-c", "1", audio, wav],
        check=True,
    )
    return wav


def run(mode, clips, revise):
    label = {
        "long": "long-",
        "slow": "varied-",
        "notes": "holdout-",
        "continuous": "continuous-",
    }.get(next(iter(PHRASES)), "")
    name = label + mode + ("-revise" if revise else "-append")
    log = OUT / (name + ".jsonl")
    with log.open("w") as f:
        subprocess.run(
            [OUT / "measure", MODELS, mode, *clips],
            stdout=f,
            check=True,
            env={**os.environ, "REVISE": "1" if revise else "0"},
        )
    rows = [json.loads(line) for line in log.read_text().splitlines()]
    assert len(rows) == len(clips)
    for row in rows:
        group, code = row["clip"].split("/")
        row["errors"], row["words"] = errors(PHRASES[group][code], row["transcript"])
        print(
            name,
            row["clip"],
            f"{row['seconds']:.3f}s",
            row["gpuCalls"],
            "Core ML calls",
            row["updates"],
            "updates",
            row["errors"],
            "word errors",
        )
    print(
        name,
        {
            key: round(sum(r[key] for r in rows), 3)
            for key in ("duration", "seconds", "cpu", "gpuCalls", "errors", "words")
        },
        "peak MB",
        round(rows[-1]["peakMB"]),
        "setup",
        round(rows[0]["setup"], 3),
        flush=True,
    )
    return rows


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--revise", action="store_true")
    suite = parser.add_mutually_exclusive_group()
    suite.add_argument("--long", action="store_true")
    suite.add_argument("--varied", action="store_true")
    suite.add_argument("--holdout", action="store_true")
    suite.add_argument("--continuous", action="store_true")
    args = parser.parse_args()
    if args.long:
        PHRASES = {
            "long": {
                "en": " ".join([PHRASES["full"]["en"], PHRASES["other"]["en"]] * 2)
            }
        }
    elif args.continuous:
        # Keep each language talking across both Core ML window boundaries.
        groups = ("directions", "notes", "slow")
        PHRASES = {
            "continuous": {
                lang: " ".join(
                    words(" ".join(PHRASES[g][lang] for g in groups))
                ).capitalize()
                + "."
                for lang in VOICES
            }
        }
    else:
        groups = ("slow", "fast") if args.varied else ("full", "other")
        if args.holdout:
            groups = ("notes", "directions")
        PHRASES = {g: PHRASES[g] for g in groups}
    clips = [
        synthesize(g, l, t, RATES[g])
        for g, group in PHRASES.items()
        for l, t in group.items()
    ]
    cpu = run("cpu", clips, args.revise)
    gpu = run("gpu", clips, args.revise)
    if any(b["errors"] > a["errors"] for a, b in zip(cpu, gpu)):
        raise SystemExit(
            "Word errors increased. Inspect the transcripts in .build/encoder."
        )
