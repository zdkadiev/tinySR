# KeyMic

Offline dictation for macOS. One global shortcut records speech and inserts the result into the focused editor, including Codex. The app never presses Return.

## First use

1. Open `~/Applications/KeyMic.app` and click the waveform in the menu bar.
2. Click **Allow** beside Microphone. For automatic insertion, click **Enable…** beside Auto-insert and grant KeyMic Accessibility access in System Settings. Without Accessibility, KeyMic puts the text on your clipboard for manual pasting.
3. Focus an editor. Press **⌥ Space** once. A dim sun appears above the Dock while the microphone starts. When Earth appears, speak. Press **⌥ Space** again to stop and transcribe. To discard a recording, click the existing menu bar icon.
4. **Toggle** is the default. An explicitly saved **Hold to talk** setting is preserved. In that mode, hold the shortcut to record and release to finish. To change the shortcut, click the pencil and press a function key (F1–F20) or a combination containing Control, Option, or Command. Escape cancels shortcut selection. Some keyboards require Fn for function keys.

**Auto** detects English, Russian, or Ukrainian once per recording. Pick a language explicitly if short phrases are misidentified. A recording stops at five minutes. Keyboard capture for changing a shortcut is local to the settings panel. Only the chosen global shortcut is registered with macOS.

## Living Sun

The sun breathes from the center out. Speech expands the corona horizontally while the textured disk stays round. The three speech bands drive the disk, curling flames, and glow independently. Colors converge during transcription. Successful delivery ends with a pulse and fade. Enable **Completion sound** for a quiet cue. Cancellation stays silent.

Earth marks the first captured samples. It starts at twelve o’clock, eases clockwise one tick each second and completes a lap every minute. The orbit's tilt and proportions vary between recordings. The globe turns on an inclined axis with independently drifting clouds and a sunlit hemisphere. The panel is click-through and never takes keyboard focus.

The indicator follows local time, appearance, Low Power Mode, Reduce Motion, Reduce Transparency, and Increase Contrast. Reduce Motion keeps Earth still and shows speech through light changes. The built-in display's backlight influences the palette when macOS exposes it through IOKit. Other displays use neutral brightness.

### Preview without installing

Run `make preview` on macOS 14 or newer with Swift 6. This builds the same AppKit and Core Animation renderer with simulated levels. It requires no Rust, models, microphone, Accessibility access, or global shortcut. Close the controls to quit.

- **Cycle** shows a full one-minute orbit through five times of day with pauses and simulated speech, followed by processing, completion and a separate silent cancellation. Select a stage to hold it or replay a transition. Choose **Cycle** again to resume.
- Change the palette, appearance, power, motion, or sound in the preview without changing KeyMic or system settings.
- `make preview PREVIEW_ARGS=--once` runs one automatic pass without the controls and exits.

## How it works

The menu bar app uses Swift, AppKit, AVAudioEngine, AVAudioConverter, and the macOS hotkey API. It converts microphone input to mono 16 kHz floats in memory. [TinyASR](https://github.com/dkaraush/tinyasr) is compiled into the native executable. The bundled [Telegram model](https://huggingface.co/TelegramMessenger/TinyASR) is `en-ru-uk.tzf`, with Silero for voice activity detection and TinyLID for language detection. Recognition runs on the CPU with up to four workers. The model and workers are released after each transcription.

Accelerate measures loudness and three frequency bands from the same converted samples. A 512-sample Hann window spans 32 ms. The UI reads levels at 20 Hz and Core Animation interpolates between measurements. The compositor runs the independent motion cycles and queued OKLCH colors. Each activation gets a fresh seed. Hiding the panel cancels pending work and removes layer and mask animations.

KeyMic needs no server, runtime downloads, Python installation, or API key. The microphone is inactive while idle. KeyMic writes no microphone recordings or transcript history to disk. **Copy last text** retains only the latest result in memory for two minutes, cleared on sleep or quit.

KeyMic checks the active application, window, and focused element before automatic insertion. It skips detected secure fields. When focus changes, use **Copy last text** to recover the result. For editable controls, KeyMic tries replacing the selected text. In apps that need ⌘V, it uses the local clipboard. It restores readable clipboard data up to 4 MiB when allowed, unless you copied something else meanwhile. When clipboard access is limited or the previous content cannot be restored, the transcript may remain on the clipboard. Clipboard managers can also retain it.

## Build and verify

macOS 14 or newer, Swift 6 with Apple Command Line Tools or Xcode, Git, and Rust with the 2024 edition. The first build fetches a pinned TinyASR revision with a sparse checkout. Cargo builds the library offline. Model checksums are in [Resources/Models.sha256](Resources/Models.sha256). The original model in Downloads is optional after building.

```sh
make check
make install
open "$HOME/Applications/KeyMic.app"
```

To use an existing copy of the exact model during a build, run `KEYMIC_MODEL="$HOME/Downloads/en-ru-uk.tzf" make check`. The app bundle is created under `dist/KeyMic.app`. Quit KeyMic before updating. Local builds are ad hoc signed by default. After a rebuild, macOS may require you to re-enable Accessibility for the new build. Set `SIGN_IDENTITY` to a local signing identity if desired.

- `make test` exercises the shortcut, settings, audio conversion, silence, errors, and isolated pasteboards.
- `make check` also verifies the signed bundle, system library dependencies, model checksums, and automatic versus manual recognition with the Samantha, Milena, and Lesya system voices.
- `make benchmark` times seven in-process recognition passes per generated clip, including model loading. It excludes microphone startup and text insertion.
- `make benchmark-indicator` compares the original indicator from `50df13e` with the current renderer, then samples display pacing. See the [M4 Pro measurements](Docs/Living-Sun.md). The benchmark needs Git history and a visible display. Set `SAMPLE_SECONDS` to change the default eight seconds per state.
- `Tools/benchmark-indicator.sh --hidden` checks for leftover animations and measures 20 seconds of hidden renderer activity with LLVM coverage counters.
- `make stress-indicator` exercises real recognition on synthesized speech, a private text view and pasteboard, delayed Accessibility work, and 80 rapid restarts. Add `STRESS_ARGS=--microphone` to start and immediately stop the actual input six times if already authorized. The test discards the captured samples.
- To transcribe a local audio file of up to five minutes, run `~/Applications/KeyMic.app/Contents/MacOS/KeyMic --transcribe "file.wav" auto`. Language choices are `auto`, `en`, `ru`, and `uk`.

For a live check, dictate into an empty text document. Verify that the second shortcut press inserts text once and does not submit it. Try Hold to talk, cancellation, and switching to another editor before finishing. The latter should leave the new editor unchanged.

See [third-party notices](Resources/Notices.txt) for TinyASR, its models, and Silero VAD.
