# tinySR synthetic replay

The reference is commit `1836aed`. Measurements below used Milena and Samantha on an Apple M4 Pro. No microphone audio or user documents were used. A replay measures the recognizer up to publication of a hypothesis, excluding microphone startup, Accessibility and the receiving app. The real-time producer delivers 1,024 samples per block at 16 kHz. Accelerated runs measure throughput and word errors. Their stop time includes any outstanding input backlog.

## Reproduce

Run from the repository root with Git history containing the reference commit. The two replay executables use the same Rust bridge, models and generated clips. Output is one JSON object per clip, mode and version. Times are in seconds. The process peak RSS is in decimal MB. Core ML setup is reported separately. Use `--cold` to reload recognition weights for every recording. Otherwise the process reuses the weights between clips.

```sh
make benchmark-gpu
Tools/Replay/build.sh
python=.build/encoder/venv/bin/python
"$python" Tools/Replay/compare.py --cold
"$python" Tools/Replay/compare.py --backend cpu --mode editor terminal
"$python" Tools/Replay/compare.py --speed start --mode editor terminal
"$python" Tools/Replay/compare.py --speed real --suite long --mode editor
"$python" Tools/Replay/compare.py --suite terms --dictionary
"$python" Tools/Replay/compare.py --suite mixed --dictionary
"$python" Tools/Replay/compare.py --suite repeats
Tools/Replay/continuous.sh 60
cargo test --release --offline --features c-api --lib --manifest-path .build/encoder/static/Cargo.toml
make stress-indicator
Tools/benchmark-indicator.sh --hidden
```

`start` feeds the first 2.8 seconds per clip at speaking speed. `firstCorrectPair` is the first update starting with the first two reference words, including the final result if needed. `irreversibleErrors` counts the minimum word edit distance between the last append-only publication before finalization and a reference prefix. The replay has no actual paste target. Term hits count distinct expected dictionary terms per clip, ignoring case. WER uses word edit distance after case folding and punctuation removal. The calibration phrases are known to the dictionary.

## Results during implementation

| Core ML Auto | Reference | Updated |
| --- | ---: | ---: |
| First Russian editor draft, median of six starts | 880 ms | 545 ms |
| First correct pair in Russian editor | 1,037 ms | 1,017 ms |
| First Russian terminal publication | 1,574 ms | 1,258 ms |
| First correct pair in Russian terminal | 1,574 ms | 1,567 ms |
| First English editor draft | 880 ms | 885 ms |
| First English terminal publication | 1,253 ms | 1,252 ms |
| Stop after 97.35 s Russian | 1,024 ms | 205 ms |
| Stop after 87.75 s English | 946 ms | 344 ms |

A second terminal run measured 1,569 → 1,249.6 ms for Russian. The 1,250 ms goal is borderline. Both runs had one irreversible error across the six Russian starts for each version. The long pair matched the original final strings. The long measurements preceded the final language retry adjustment. Timings are individual development runs, with other work occurring on the machine.

- Ordinary Auto, 12 clips and 477 words per mode. The cold comparison matched all 36 final strings. Editors and On Release had 13 word errors each (2.73%). Terminals had 5 (1.05%) with 3 irreversible prefix errors, unchanged. An earlier warm comparison differed in punctuation and capitalization on one English terminal clip with the same normalized words.
- With vocabulary hints the editor and On Release term sets went from 19 to 7 errors in 87 words, with 15 → 22 hits out of 26. English accounted for 10 → 1 errors, Russian for 9 → 6. Standard Live terminals stayed at 17 errors and 15 hits. The two mixed prompts stayed at 5 errors in 16 words. Repeated speech stayed at 3 in 21. Switching between separate utterances is covered by Swift integration tests.
- The fixed-language GPU benchmark processed 81.76 seconds of terminal audio in 4.66 seconds versus 9.74 on CPU. Each had one error in 250 words. Peak RSS was 731 MB on GPU and 473 MB on CPU.
- The first unbounded Continuous stress run was interrupted after severe memory growth. With 14-second windows and timed carryover, an accelerated hour of repeated speech yielded 432 commits. Resident memory at 5, 15 and 60 minutes was 640.8, 642.4 and 642.9 MB. An hour of silence yielded no commits and stayed near 594 MB. The harness stops above 1,600 MB. These are decoder tests with pull-driven synthetic audio. They exclude hardware and real field changes.
- The indicator stress run showed no frame gaps over 50 ms during recognition, delayed private-editor work or 80 restarts. The longest restart was 2.17 ms. The hidden check executed zero renderer lines during its observation window.

## Physical checks still open

No live speech was supplied. Bluetooth disconnection, auto-insertion in real Rex and TextEdit windows, rapid Tab at release, system privacy prompts, and hour-long wall-clock recording with field switches still require interactive validation. The tests use simulated device changes, private pasteboards, native text views and synthetic audio.
