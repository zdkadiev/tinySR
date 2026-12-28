# Living Sun measurement notes

Measured on 29 December 2026 on an Apple M4 Pro, macOS 26.7.3, Swift 6.3.3, built-in 2× display with a 120 Hz maximum. Low Power Mode was off. The release comparison uses the exact indicator source at `50df13e`. Both renderers were compiled with `swiftc -O` and hosted in identical accessory apps. The existing installation was never launched or replaced by the benchmark.

## Frame pacing

Each state ran for eight seconds. `make benchmark-indicator` runs two separate observations. The first uses a main-thread display link with the requested frame range. The second polls `NSScreen.lastDisplayUpdateTimestamp` every 2 ms without requesting a refresh rate. These timestamps describe the screen, including other visible apps. They cannot prove that every individual layer was presented on every refresh. Neither probe ships in KeyMic.

| State | Requested | Callback median | Callback p99 | Longest callback gap | Passive screen median | Longest screen gap |
|---|---:|---:|---:|---:|---:|---:|
| Listening | 60 Hz | 16.666 ms | 16.699 ms | 16.760 ms | 16.667 ms | 16.672 ms |
| Speaking | 60–120 Hz | 8.333 ms | 8.784 ms | 9.904 ms | 8.333 ms | 16.667 ms |
| Processing | 60 Hz | 16.667 ms | 16.700 ms | 16.746 ms | 8.333 ms | 16.670 ms |

The display-link run averaged 60.00, 120.00 and 60.00 Hz respectively. The passive run averaged 76.13, 118.25 and 84.16 Hz. Individual intervals exceeded the 8.33 and 16.67 ms budgets. The longest speaking update on the application thread was 2.29 ms. None of the observed gaps during these runs exceeded 50 ms.

An early build took 76.8 ms to construct and show the panel on its first activation. KeyMic now prepares the hidden panel at launch. Cold setup can still cost more than 50 ms before any animation begins. The first show in the two pacing runs took 16.89 and 10.30 ms, including the transaction flush.

## Stress checks

`make stress-indicator STRESS_ARGS=--microphone` ran with existing microphone authorization. The hardware test stops input immediately and discards the samples. A separate system-voice fixture exercises the actual recognizer. The benchmark process lacked Accessibility permission, so the editor test used an isolated pasteboard and local `NSTextView` with an injected 150 ms wait on the Accessibility actor. External-editor AX writes and global paste events remain unverified.

| Exercise | Longest callback gap | Longest screen interval |
|---|---:|---:|
| 12 TinyASR recognition passes | 16.68 ms | 25.00 ms |
| 12 local insertions with delayed Accessibility work | 33.35 ms | 33.33 ms |
| 6 microphone starts and stops | 8.37 ms | 25.00 ms |
| 80 rapid reactivations during exit animations | 16.69 ms | 16.67 ms |

The longest restart took 6.91 ms. Hardware startup took 69–229 ms in this run. An exploratory run saw one 568 ms startup and screen gaps up to 100 ms while the test allowed the window to disappear for 90 ms between starts. The longest callback gap during those starts was 16.67 ms. The table uses a continuously visible panel and restarts 120 ms into the 190 ms exit.

## Hidden work

`Tools/benchmark-indicator.sh --hidden` interrupts a pending completion, starts a new recording and hides it. Both the layer tree and its masks had zero animations on hide and after 20 seconds. LLVM counters reset after teardown recorded zero calls to the 172 instrumented indicator functions during the interval, which includes the 18-second color refill deadline.

## Resources against the original meter

Medians from three paired runs of eight seconds per state, alternating which build ran first. Both received identical 20 Hz synthetic measurements while recording. The resource runs excluded the display-link and timestamp probes, recognition, and audio capture. The measurement harness still sampled GPU utilization four times per second, including when hidden.

Each pair of values is **original meter → Living Sun**. CPU is a percentage of one core. Physical memory is the process footprint at the end of the state. Average power is the change in the kernel's process energy counter (`ri_energy_nj`) divided by elapsed time. The GPU column measures all clients on this Mac.

| State | CPU % | Physical MiB | Process mW | Device GPU % |
|---|---:|---:|---:|---:|
| Listening | 1.834 → 0.544 | 10.860 → 11.313 | 4.223 → 1.566 | 11.94 → 15.53 |
| Speaking | 2.232 → 1.914 | 10.985 → 11.360 | 5.083 → 4.132 | 14.66 → 23.62 |
| Processing | 0.172 → 0.215 | 11.423 → 11.407 | 0.405 → 0.296 | 13.06 → 18.97 |
| Hidden after use | 0.211 → 0.153 | 11.407 → 11.235 | 0.179 → 0.582 | 8.25 → 11.19 |

Median lifetime peak footprint changed from 11.735 to 11.766 MiB, an increase of **0.031 MiB**. Before first activation, preparing the sun increased the empty host's median footprint by 4.172 MiB, with a maximum of 4.423 MiB. The original app creates its meter lazily. The additional cost relative to that release stayed under 5 MiB. Under the stricter comparison to an empty host, the entire active panel including AppKit peaked up to 5.407 MiB above the host.

Process power is noisy over short intervals. The original listening samples ranged from 3.944 to 40.205 mW. The app GPU counter (`TASK_POWER_INFO_V2`) stayed at zero for both renderers. Only system-wide IOAccelerator readings were available for compositor work. Those readings also moved while the panel was hidden. This setup cannot isolate WindowServer GPU consumption or establish whole-system energy savings. The Command Line Tools installation lacked Instruments and `powermetrics` required root.

Reproduce with `make benchmark-indicator`. For additional pairs run `.build/indicator-bench/sun` and `.build/indicator-bench/baseline` separately in alternating order. Run `make check` for the regression suite, signed bundle checks and English, Russian and Ukrainian transcription smoke tests.
