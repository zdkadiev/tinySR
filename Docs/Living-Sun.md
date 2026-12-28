# Living Sun measurement notes

Measured on 29 December 2026 on an Apple M4 Pro, macOS 26.7.3, Swift 6.3.3, built-in 2× display with a 120 Hz maximum. Low Power Mode was off. The release comparison uses the exact indicator source at `50df13e`. Both renderers were compiled with `swiftc -O` and hosted in identical accessory apps. The existing installation was never launched or replaced by the benchmark.

## Frame pacing

Each state ran for eight seconds. `make benchmark-indicator` runs two separate observations. The first uses a main-thread display link with the requested frame range. The second polls `NSScreen.lastDisplayUpdateTimestamp` every 2 ms without requesting a refresh rate. These timestamps describe the screen, including other visible apps. They cannot prove that every individual layer was presented on every refresh. Neither probe ships in KeyMic.

| State | Requested | Callback median | Callback p99 | Longest callback gap | Passive screen median | Longest screen gap |
|---|---:|---:|---:|---:|---:|---:|
| Listening | 60 Hz | 16.666 ms | 16.698 ms | 16.708 ms | 16.667 ms | 16.667 ms |
| Speaking | 60–120 Hz | 8.333 ms | 10.021 ms | 11.650 ms | 8.333 ms | 16.667 ms |
| Processing | 60 Hz | 16.666 ms | 16.734 ms | 16.881 ms | 16.667 ms | 16.667 ms |

The display-link run averaged 60.00, 120.02 and 60.00 Hz respectively. The passive run averaged 67.37, 116.87 and 67.36 Hz. Individual intervals exceeded the 8.33 and 16.67 ms budgets. The longest speaking update on the application thread was 3.54 ms. None of the observed gaps during these runs exceeded 50 ms.

An early build took 76.8 ms to construct and show the panel on its first activation. KeyMic now prepares the hidden panel at launch. Cold setup can still cost more than 50 ms before any animation begins. After the pacing run, texture allocation moved to first use to reduce the launch footprint. The steady animation path is unchanged. The resource run below includes this final change.

## Stress checks

`make stress-indicator STRESS_ARGS=--microphone` ran with existing microphone authorization. The hardware test stops input immediately and discards the samples. A separate system-voice fixture exercises the actual recognizer. The benchmark process lacked Accessibility permission, so the editor test used an isolated pasteboard and local `NSTextView` with an injected 150 ms wait on the Accessibility actor. External-editor AX writes and global paste events remain unverified.

| Exercise | Longest callback gap | Longest screen interval |
|---|---:|---:|
| 12 TinyASR recognition passes | 16.70 ms | 25.00 ms |
| 12 local insertions with delayed Accessibility work | 33.33 ms | 33.33 ms |
| 6 microphone starts and stops | 16.95 ms | 116.67 ms |
| 80 rapid reactivations during exit animations | 16.81 ms | 16.67 ms |

The longest restart took 8.78 ms. Hardware startup took 276–491 ms. One screen timestamp gap during startup exceeded the 50 ms target. The worst main-thread callback interval during those same starts was 16.95 ms. The screen measurement alone cannot establish the cause. The indicator shows a dim sun until the first microphone samples arrive. Earth appears when recording is ready.

## Hidden work

`Tools/benchmark-indicator.sh --hidden` interrupts a pending completion, starts a new recording and hides it. Both the layer tree and its masks had zero animations on hide and after 20 seconds. LLVM counters reset after teardown recorded zero calls to the 204 instrumented indicator functions during the interval, which includes the 18-second color refill deadline.

## Resources against the original meter

One eight-second interval per state and build on the final comparison. Both hosts received the same 20 Hz synthetic measurements while recording. The resource runs excluded the display-link and timestamp probes, recognition and audio capture. The harness still sampled GPU utilization four times per second, including when hidden.

Each pair of values is **original meter → Living Sun**. CPU is a percentage of one core. Physical memory is the process footprint at the end of the state. Average power is the change in the kernel's process energy counter (`ri_energy_nj`) divided by elapsed time. The GPU column measures all clients on this Mac.

| State | CPU % | Physical MiB | Process mW | Device GPU % |
|---|---:|---:|---:|---:|
| Listening | 1.993 → 0.600 | 10.829 → 14.282 | 3.296 → 0.589 | 18.81 → 9.53 |
| Speaking | 2.536 → 2.730 | 10.845 → 14.360 | 3.102 → 5.202 | 22.50 → 28.91 |
| Processing | 0.178 → 0.173 | 10.720 → 13.516 | 0.504 → 0.530 | 17.66 → 23.19 |
| Hidden after use | 0.195 → 0.082 | 10.751 → 13.532 | 0.339 → 1.460 | 11.59 → 14.59 |

Lifetime peak footprint changed from 11.298 to 15.173 MiB, an increase of **3.875 MiB** against the original release. This meets the incremental 5 MiB target. Before first activation, preparing the hidden panel used 4.422 MiB above the empty host. Against that empty host, the entire active panel including AppKit peaked 8.563 MiB higher. The initial setup took 60.99 ms at launch. First display took 20.09 ms including texture creation and transaction flush, exceeding one frame budget.

Listening CPU fell. Speaking CPU and measured process power increased. Power is noisy over short intervals. The app GPU counter (`TASK_POWER_INFO_V2`) stayed at zero for both renderers. Only system-wide IOAccelerator readings were available for compositor work. Those readings also moved while the panel was hidden. This setup cannot isolate WindowServer GPU consumption or establish whole-system energy savings. The Command Line Tools installation lacked Instruments and `powermetrics` required root.

Reproduce with `make benchmark-indicator`. Run `make check` for the regression suite, signed bundle checks and English, Russian and Ukrainian transcription smoke tests.
