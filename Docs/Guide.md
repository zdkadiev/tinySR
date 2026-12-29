# TinySR user guide

Offline dictation for macOS. One global shortcut inserts speech into the focused editor at the caret. TinySR never presses Return.

## First use

1. Open `~/Applications/TinySR.app`. TinySR asks for Accessibility access at startup if it needs it. Approve access in System Settings so it can type into the focused editor. Without access, dictation goes to the clipboard.
2. Click the dot in the menu bar and click **Allow** beside Microphone. Choose **Auto** to detect English or Russian for each recording. In editors that allow revisions, TinySR can correct the initial choice when you finish. Select 🇺🇸 English or 🇷🇺 Russian to fix the language for short phrases.
3. Focus an editor. The default shortcut is **⌥ Space**. In **Toggle** mode (the default), press once to start, wait for Earth to appear, then speak. Press again to finish. Select **Hold to talk** to record while holding the shortcut and finish on release. A recording stops at five minutes.
4. Choose **Live** (the default) to type as you speak or **On Release** to insert the full transcript once recording stops. In **Toggle** mode, the second press ends the recording. **Dictation sounds** plays one tone when the microphone is ready and another when it stops.

## Shortcuts

Click the pencil in the menu to change the shortcut. Press Escape to cancel.

- Press a modified key, a function key (F1–F20), or two keys together. Pairs can include two ordinary keys or two modifiers. Release either key to finish in hold mode. A chosen shortcut can replace another app’s normal keyboard action.
- Double-tap one key, including a modifier. In hold mode, keep the second press down as you speak. In toggle mode, double-tap again to finish.
- To set **Force Click**, press firmly with one finger on a Force Touch trackpad while the shortcut field says **Listening…**. Release to save it. Ease off to finish in hold mode, or lift fully before the next press in toggle mode. The active app may also perform its own Force Click action. TinySR listens for the system pressure event and, on supported built-in trackpads, can also recognize a firm physical click directly. This fallback uses the optional macOS MultitouchSupport framework while recording a shortcut or using Force Click. It reads touch state and force, without storing contact data. Its thresholds may differ from the system’s second click. If unavailable, TinySR relies on system pressure events.

TinySR registers conventional hotkeys with macOS. For paired keys and double taps, it uses an Accessibility-authorized event tap only while that shortcut is selected. Left and right modifiers are distinct for these gestures. Press the keys within 350 ms. TinySR briefly defers a possible matching ordinary key and forwards it if the gesture misses. Choose modifiers to avoid delaying ordinary typing. TinySR doesn't save keystrokes.

## Text output

- The microphone stays open when you switch apps, windows or fields.
- In **On Release**, TinySR buffers the recording in memory and inserts one transcript into the field focused when you stop. Earlier fields stay unchanged.
- In **Live**, each new field receives speech from the moment macOS reports the switch. Moving the caret in an editable text area also starts a new segment. A word spoken across the switch may be cut short.
- In **Live**, with an empty selection in an editor that exposes a writable caret range, TinySR updates the text as it hears you. It replaces only the changed suffix of its previous draft. At the end it checks the final segment and applies corrections once.
- In **Live**, when a terminal or other app hides the caret range, TinySR starts with a short phrase. Once a phrase is underway, a single stable word can follow. Each word must agree across two recognition passes. TinySR keeps one word for context when timing agrees closely or the GPU build reports high token scores in both passes. It keeps three when the alignment is uncertain or words repeat. Short phrases may appear only when you finish. Already inserted words cannot be corrected in these fields. TinySR never guesses a number of characters to erase.
- If you selected text before recording, TinySR waits until the end to replace that selection.
- In **Live**, TinySR leaves earlier text in place after a switch. It can append delayed words directly to an inactive field only if its caret and any dictated text can still be verified. Otherwise it copies the pending text for manual pasting at the end. If a draft changed during final recognition, the copy can include the whole earlier segment. It never sends a paste command to an inactive field.
- Insertion pauses in recognized secure fields and resumes at the next editable field. Speech captured during that pause is discarded.
- In a Rex terminal, an empty screen cursor may shift when the terminal redraws or scrolls. TinySR keeps appending in the original window and field while the selection stays empty. It never uses those screen offsets to select or delete text.
- Click the menu bar icon to discard a recording. TinySR removes the current draft only if it can still verify the field, caret, and exact text. Earlier fields stay unchanged. Committed text in a terminal stays in place.
- After a local update, check that **Accessibility** says **Enabled**. If the switch in System Settings disagrees, see [Repair permissions after an update](#repair-permissions-after-an-update).

## Living Sun

The sun breathes from the center out. Speech expands the corona horizontally while the textured disk stays round. The three speech bands drive the disk, curling flames, and glow independently. Colors converge during transcription. Successful delivery ends with a pulse and fade. The **Dictation sounds** switch controls the two recording cues. It defaults to on and respects an existing mute setting. TinySR plays the installed macOS dictation sounds at system volume and falls back to Bottle and Pop. If you stop quickly, the start tone finishes before the stop tone plays. With Bluetooth headphones, the stop tone briefly waits for the audio output to switch back to stereo. Transcription continues during that wait. Cancellation stays silent.

Earth marks the first captured samples. It starts at twelve o’clock, eases clockwise one tick each second and completes a lap every minute. The orbit's tilt and proportions vary between recordings. The globe turns on an inclined axis with independently drifting clouds and a sunlit hemisphere. The panel is click-through and never takes keyboard focus.

The indicator follows local time, appearance, Low Power Mode, Reduce Motion, Reduce Transparency, and Increase Contrast. Reduce Motion keeps Earth still and shows speech through light changes. The built-in display's backlight influences the palette when macOS exposes it through IOKit. Other displays use neutral brightness.

### Preview without installing

Run `make preview` on macOS 14 or newer with Swift 6. This builds the same AppKit and Core Animation renderer with simulated levels. It requires no Rust, models, microphone, Accessibility access, or global shortcut. Close the controls to quit.

- **Cycle** shows a full one-minute orbit through five times of day with pauses and simulated speech, followed by processing, completion and a separate silent cancellation. Select a stage to hold it or replay a transition. Choose **Cycle** again to resume.
- Change the palette, appearance, power, motion, or sound in the preview without changing TinySR or system settings.
- `make preview PREVIEW_ARGS=--once` runs one automatic pass without the controls and exits.

## How it works

The menu bar app uses Swift, AppKit, AVAudioEngine, AVAudioConverter, and the macOS hotkey API. It converts microphone input to mono 16 kHz floats in memory. [TinyASR](https://github.com/dkaraush/tinyasr) is compiled into the native executable. The bundled [Telegram model](https://huggingface.co/TelegramMessenger/TinyASR) is `en-ru-uk.tzf`, with Silero for voice activity detection and TinyLID for language detection. A single consumer feeds microphone chunks to TinyASR’s live session. Editors that support corrections use low-CPU previews with up to four workers. The final pass reuses the loaded weights. Append-only fields use more frequent full-context passes with up to six native workers. TinySR uses the model’s word timestamps to avoid resending earlier phrases and releases its audio buffer after the first irreversible phrase. TinySR prepares the Rust model as capture starts and releases it and its workers after each dictation. In On Release mode the recognizer receives the buffered audio once, when recording ends.

Accelerate measures loudness and three frequency bands from the same converted samples. A 512-sample Hann window spans 32 ms. The UI reads levels at 20 Hz and Core Animation interpolates between measurements. The compositor runs the independent motion cycles and queued OKLCH colors. Each activation gets a fresh seed. Hiding the panel cancels pending work and removes layer and mask animations.

TinySR needs no server, runtime downloads, Python installation, or API key. The microphone is inactive while idle. TinySR writes no microphone recordings or transcript history to disk.

TinySR checks the application, window, focus, and available selection information before insertion. It skips recognized secure fields. It reads back only the dictated range to verify corrections. It uses native text replacement when supported. Apps that require ⌘V use a temporary local clipboard entry for each update. TinySR restores readable clipboard data up to 4 MiB when permitted, unless you copied something else meanwhile. If the previous contents cannot be restored, the completed transcript may remain on the clipboard. Clipboard managers may also retain text.

### GPU build

Run `make gpu` on Apple silicon with `uv` installed. It generates and compiles the full-context encoder from the pinned model and tests `dist/gpu/TinySR.app`. Quit TinySR and run `Tools/install.sh --coreml` to install this build. The standard `make install` builds the CPU version.

Core ML warms up in the background and keeps the encoder in memory. It uses CPU and GPU compute for full-context windows of about 1.6 to 16 seconds. Rust handles streaming chunks, other lengths, voice detection, language detection, and token decoding. Recording length is independent of the window size. If the GPU is unavailable or prediction fails, Rust handles the window. See [GPU build and benchmarks](../Tools/CoreML/README.md).

## Repair permissions after an update

If macOS shows TinySR switched on while TinySR still says **Enable…**, the permission may refer to a previous build. [Apple ties ad hoc signatures to a particular build](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements). Switching the existing entry off and on can leave the old signature in place.

1. Quit TinySR. Open **System Settings → Privacy & Security → Accessibility**, select the old TinySR row, and click **−**. Click **+** and select `~/Applications/TinySR.app`. Use the installed copy, even if a build directory also contains an app with the same name.
2. If the old entry persists, use the [per-app reset](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos). Run only the command for the affected permission. It removes the previous decision for TinySR and lets macOS ask again.
   ```sh
   tccutil reset Accessibility local.tinysr.dictation
   tccutil reset Microphone local.tinysr.dictation
   ```
3. Reopen TinySR. Use **Enable…** for Accessibility and **Allow** for Microphone as needed. Approve the macOS prompts. Reopen the menu and verify that Accessibility says **Enabled** and Microphone says **Allowed**.

The installer compares the replacement app against the installed version’s signing requirement and warns if it changes. It never resets permissions automatically. For repeat builds, use the same Apple Development or Developer ID signing identity via `SIGN_IDENTITY`.

## Build and verify

macOS 14 or newer, Swift 6 with Apple Command Line Tools or Xcode, Git, and Rust with the 2024 edition. The first build fetches a pinned TinyASR revision with a sparse checkout. Cargo builds the library offline. Model checksums are in [Resources/Models.sha256](../Resources/Models.sha256). The original model in Downloads is optional after building.

```sh
make check
make install
open "$HOME/Applications/TinySR.app"
```

To use an existing copy of the exact model during a build, run `TINYSR_MODEL="$HOME/Downloads/en-ru-uk.tzf" make check`. The app bundle is created under `dist/TinySR.app`. Quit TinySR before updating. Local builds are ad hoc signed by default. After a rebuild, macOS may require you to re-enable Accessibility for the new build. Set `SIGN_IDENTITY` to a local signing identity if desired.

- `make test` exercises the shortcut, settings, audio conversion, silence, errors, isolated pasteboards, native text views, and live recognition using the Samantha and Milena system voices.
- `TINYSR_REALTIME=1 make test` feeds the integration test at speaking speed and reports when text first appeared.
- `make check` also verifies the signed bundle, system library dependencies, model checksums, automatic versus manual recognition, and installer warnings with temporary signed test bundles.
- `make benchmark` times seven in-process recognition passes per generated clip, including model loading. It excludes microphone startup and text insertion.
- `make benchmark-indicator` compares the original indicator from `a2cbd5c` with the current renderer, then samples display pacing. See the [M4 Pro measurements](Living-Sun.md). The benchmark needs Git history and a visible display. Set `SAMPLE_SECONDS` to change the default eight seconds per state.
- `Tools/benchmark-indicator.sh --hidden` checks for leftover animations and measures 20 seconds of hidden renderer activity with LLVM coverage counters.
- `make stress-indicator` exercises real recognition on synthesized speech, a private text view and pasteboard, delayed Accessibility work, and 80 rapid restarts. Add `STRESS_ARGS=--microphone` to start and immediately stop the actual input six times if already authorized. The test discards the captured samples.
- To transcribe a local audio file of up to five minutes, run `~/Applications/TinySR.app/Contents/MacOS/TinySR --transcribe "file.wav" auto`. Language choices are `auto`, `en`, and `ru`.

For a live check, put the caret between two words in TextEdit. Dictate a sentence and verify interim edits before finishing, with the original surrounding text intact. Without stopping, switch to another editor and dictate a different sentence. Only the second sentence should appear in the new editor. Check that the microphone stays on and that there is just one start tone and one stop tone. Repeat with two fields in one app. In On Release, verify that both sentences appear together in the last field only.

See [third-party notices](../Resources/Notices.txt) for TinyASR, its models, and Silero VAD.
