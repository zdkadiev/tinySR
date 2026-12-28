# KeyMic GPU build

Run `make gpu` at the repository root on Apple silicon. The build needs the regular KeyMic toolchain and `uv`. It creates an isolated Python 3.12 environment, converts the checksum-verified EN/RU/UK weights locally, compiles the model with Core ML and signs `dist/gpu/KeyMic.app`. No Python runtime is bundled. The standard SwiftPM targets still use the original CPU library.

To install this specific build, quit KeyMic and run `Tools/install.sh --coreml`. To switch back, quit and run `make install`. A changed ad hoc signature may require granting Accessibility and microphone permissions again.

## Recognition

- `build_bridge.py` copies the pinned TinyASR source into `.build/encoder/static` and adds a synchronous full-context callback. It also keeps the audio after a confirmed sentence available for another pass if the next word starts over 800 ms later. Cutting halfway through a missed phrase could otherwise discard its first words.
- Append-only previews compare four candidate transcriptions for short passages. At four seconds of audio beyond the replayed left context, they keep two candidates to reduce repeated CPU work. End-of-speech and finish passes keep four. Revisable fields keep their greedy previews.
- `weights.py` unpacks the TZF3 quantized weights. `encoder.py` implements the acoustic encoder in the Core ML intermediate language. The model accepts a 1607 × 80 feature matrix, a three-element language vector and the valid row count after the front end. Masks, repeated last rows and convolution edge weights preserve variable input lengths. The output holds up to 400 × 512 values.
- `GPU.swift` warms up the FP16 model in the background. Core ML chooses the compute device for each operation with CPU and GPU enabled. The Swift callback accepts 320–1607 feature rows and checks output shape and finiteness. Rust retains streaming state and performs detection and token search. It handles windows outside that range, startup and prediction failures. The CLI waits for warmup. Set `KEYMIC_GPU_TRACE=1` for per-call feature counts on stderr.
- The GPU app carries both the original pack and a compiled encoder. This costs about 116 MiB of extra disk space. The encoder stays loaded between dictations.

## Verification

`make benchmark-gpu` rebuilds, runs the signed app smoke tests and replays six synthetic `say` clips with known languages through KeyMic’s append-only live recognizer. Each process runs the same Rust library with or without the Core ML callback. A clip with more normalized word errors in GPU mode fails the comparison. The benchmark reports setup separately. It feeds 100 ms chunks without waiting and excludes capture, clipboard and target editor latency. The word comparison ignores case and punctuation. The clips cover two speaking rates and three languages. Use natural speech separately to evaluate real-world accuracy.

After that build, additional checks are available.

```sh
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --long
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --varied
.build/encoder/venv/bin/python Tools/CoreML/benchmark.py --revise
.build/encoder/venv/bin/python Tools/CoreML/activity.py
```

The long test combines the English prompts twice in one session. The varied test covers slower and faster voices, repetitions and corrections. The revision test allows live text changes and runs final file recognition. JSON lines under `.build/encoder` contain synthetic transcripts, timings, peak process memory and Core ML call counts. The activity test compares Core ML CPU-only and GPU-enabled execution on identical synthetic features. Its GPU utilization samples are machine-wide.
