"""Run after make gpu and Tools/Replay/build.sh. Only synthetic prompts are replayed."""
import argparse
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / ".build/replay"
MODELS = ROOT / "dist/gpu/TinySR.app/Contents/Resources/Models"
BASE = json.loads((HERE.parent / "CoreML/phrases.json").read_text())
TERMS = json.loads((HERE / "terms.json").read_text())
VOICES = {"en": "Samantha", "ru": "Milena"}
RATES = dict(full=165, other=186, slow=140, fast=205, notes=152, directions=193)


def corpus(suite):
    if suite == "ordinary":
        return BASE
    if suite == "terms":
        return {f"term{i}": {l: t[i] for l, t in TERMS["phrases"].items()} for i in range(6)}
    if suite == "long":
        groups = ("full", "other", "slow", "notes", "directions", "full")
        return {"long": {l: " ".join(BASE[g][l] for g in groups) for l in VOICES}}
    if suite == "mixed":
        return {"mixed": {"ru": "Сделай rebase на main и проверь PostgreSQL.",
                          "en": "Please review the changes in проект and check Docker."}}
    return {"repeats": {"ru": "Да да да, открой проект. Нет, открой другой проект.",
                        "en": "Go go go to the store. No, go to the other store."}}


def words(text):
    return re.sub(r"[^\w\s]", "", text.casefold()).split()


def errors(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a):
        new = [i + 1]
        for j, y in enumerate(b):
            new.append(min(new[-1] + 1, row[j + 1] + 1, row[j] + int(x != y)))
        row = new
    return row[-1]


def measure(row, prompt, mode):
    events = row.pop("changes")
    times = [float(e["time"]) for e in events]
    expected = words(prompt)
    text = events[-1]["text"]
    actual = words(text)
    gaps = sorted(b-a for a, b in zip(times, times[1:]))
    first_pair = next((t for t, e in zip(times, events)
                       if words(e["text"])[:2] == expected[:2]), None)
    terms = set(TERMS["words"].casefold().split()) & set(expected)
    committed = words(events[-2]["text"]) if mode == "terminal" and len(events) > 1 else []
    row.update(first=times[0], firstCorrectPair=first_pair, maxGap=max(gaps, default=0),
               p95Gap=gaps[int(len(gaps)*.95)] if gaps else 0, updates=len(events)-1,
               errors=errors(expected, actual), words=len(expected), wer=errors(expected, actual)/len(expected),
               terms=len(terms), hits=len(terms.intersection(actual)), text=text,
               irreversibleErrors=min(errors(expected[:i], committed) for i in range(len(expected)+1))
               if committed else 0)
    return row


def compare(args, directory):
    clips = {}
    for group, prompts in corpus(args.suite).items():
        for lang, prompt in prompts.items():
            path = directory / f"{group}-{lang}.aiff"
            subprocess.run(["say", "-v", VOICES[lang], "-r", str(RATES.get(group, 165)),
                            "-o", path, prompt], check=True)
            clips[path] = prompt
    baseline = {}
    env = dict(os.environ, REPLAY_COLD=str(int(args.cold)))
    if args.dictionary:
        env["REPLAY_TERMS"] = TERMS["words"]
    for mode in args.mode:
        for version in ("baseline", "current"):
            data = subprocess.check_output([OUT/version, MODELS, args.backend, mode, args.speed, *clips], env=env)
            for path, line in zip(clips, data.splitlines(), strict=True):
                row = measure(json.loads(line), clips[path], mode)
                if args.speed == "start":
                    for metric in ("wer", "errors", "words", "terms", "hits"):
                        del row[metric]
                if version == "baseline":
                    baseline[path] = row["text"]
                print(json.dumps(dict(row, clip=path.stem, version=version, mode=mode,
                                      speed=args.speed, backend=args.backend, cold=args.cold,
                                      dictionary=args.dictionary and version == "current", identical=row["text"] == baseline[path]),
                                 ensure_ascii=False), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=["ordinary", "terms", "mixed", "repeats", "long"], default="ordinary")
    parser.add_argument("--backend", choices=["cpu", "gpu"], default="gpu")
    parser.add_argument("--speed", choices=["fast", "real", "start"], default="fast")
    parser.add_argument("--cold", action="store_true", help="Reload ASR weights for each clip")
    parser.add_argument("--dictionary", action="store_true", help="Use the synthetic terms in the current build")
    modes = ["editor", "terminal", "release"]
    parser.add_argument("--mode", nargs="+", choices=modes, default=modes)
    with tempfile.TemporaryDirectory() as tmp:
        compare(parser.parse_args(), Path(tmp))
