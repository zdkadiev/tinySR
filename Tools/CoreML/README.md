# tinySR GPU build

Run `make gpu` at the repository root on Apple silicon. The build needs the regular tinySR toolchain and `uv`. It creates an isolated Python 3.12 environment, converts the checksum-verified EN/RU/UK weights locally, compiles the model with Core ML and signs `dist/gpu/tinySR.app`. No Python runtime is bundled. The standard SwiftPM targets still use the original CPU library.

To install this specific build, quit tinySR and run `Tools/install.sh --coreml`. To switch back, quit and run `make install`. A changed ad hoc signature may require granting Accessibility and microphone permissions again.

## Recognition

- `build_bridge.py` copies the pinned TinyASR source into `.build/encoder/static` and adds a synchronous full-context callback. It also keeps the audio after a confirmed sentence available for another pass if the next word starts over 800 ms later. Cutting halfway through a missed phrase could otherwise discard its first words.
- Append-only previews compare four candidate transcriptions for short passages. At four seconds of audio beyond the replayed left context, they keep two candidates to reduce repeated CPU work. End-of-speech and finish passes keep four. Revisable fields keep their greedy previews. For append-only fields, voice activity triggers full-context updates directly. This avoids running a parallel decoder whose tentative tail cannot be inserted. Speech missed by the voice detector may appear only at the final pass.
- `preview.rs` keeps up to 512 predictor states per session. A state is reusable only for the same complete token history. For two-candidate previews, the duration-aware decoder saves pending hypotheses before the last 64 speech frames (2.56 seconds). It resumes only if the previous source-frame prefix still matches. Every fifth reuse opportunity starts from scratch. This is an approximation because new speech can change earlier encoder outputs. When a matching checkpoint is available, previews over 16 seconds can also skip old audio in the encoder. They retain at least four seconds before the checkpoint and keep the original frame indices for timestamps. A fresh pass or a changed source prefix disables trimming. Final passes bypass the cache.
- Each partial includes the lowest token probability for each open word. When both passes score at least 0.95, the terminal can publish with one word of context even if the timestamps moved slightly. This score is a heuristic. Text, spacing and the 320 ms outer timing limit must still agree. Missing scores use the timing rules.
- `weights.py` unpacks the TZF3 quantized weights. `encoder.py` implements the acoustic encoder in the Core ML intermediate language. On macOS 15 or later the build exports three functions with shared weights for 647, 1007 and 1607 feature rows. A macOS 14 build uses the longer window alone. Each function accepts a padded feature matrix with 80 columns, a three-element language vector and the valid row count after the front end. Masks, repeated last rows and convolution edge weights preserve variable input lengths. The output holds up to 400 × 512 values.
- `GPU.swift` warms up the FP16 model in the background. Core ML chooses the compute device for each operation with CPU and GPU enabled. The Swift callback accepts 160–1607 feature rows and checks output shape and finiteness. Rust retains streaming state and performs detection and token search. It handles windows outside that range, startup and prediction failures. The CLI waits for warmup. If a smaller function is unavailable, the next larger loaded function can service that window. Set `TINYSR_GPU_TRACE=1` for per-call feature counts on stderr.
- The GPU app carries both the original pack and a compiled encoder. This costs about 122 MiB of extra disk space. Each warmed function remains in memory between dictations. The compact function trades extra resident memory for less padding and lower CPU use on short phrases.

## Verification

`make benchmark-gpu` rebuilds, runs the signed app smoke tests and replays four synthetic `say` clips with known languages through tinySR’s append-only live recognizer. Each process runs the same Rust library with or without the Core ML callback. A clip with more normalized word errors in GPU mode fails the comparison. The benchmark reports setup separately. It feeds 100 ms chunks without waiting and excludes capture, clipboard and target editor latency. The word comparison ignores case and punctuation. The clips cover two speaking rates in English and Russian. Use natural speech separately to evaluate real-world accuracy.

After that build, additional checks are available.

```sh
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --long
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --varied
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --holdout
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --continuous
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --revise
cargo test --manifest-path .build/encoder/static/Cargo.toml --offline --lib --features c-api preview_tests
.build/encoder/venv/bin/python Tools/CoreML/activity.py
```

The long test combines the English prompts twice in one session. The varied test covers slower and faster voices, repetitions and corrections. The holdout suite uses four separate prompts at two more speaking rates. The continuous test joins three prompts into one long sentence per language. The revision test allows live text changes and runs final file recognition. JSON lines under `.build/encoder` contain synthetic transcripts, timings, peak process memory and Core ML call counts. The activity test compares Core ML CPU-only and GPU-enabled execution on identical synthetic features. Its GPU utilization samples are machine-wide.
