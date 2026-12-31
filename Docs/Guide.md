# tinySR user guide

Offline dictation for macOS. One global shortcut inserts speech into the focused editor at the caret. tinySR never presses Return.

## First use

1. Open `~/Applications/tinySR.app`. tinySR asks for Accessibility access at startup if it needs it. Approve access in System Settings so it can type into the focused editor. Without access, dictation goes to the clipboard.
2. Click the dot in the menu bar and click **Allow** beside Microphone. Choose **Auto** to detect English or Russian. tinySR checks again after confirmed speech boundaries. When uncertain, it keeps the previous language. In editors that allow revisions, tinySR can correct the initial choice when you finish. Select 🇺🇸 English or 🇷🇺 Russian to fix the language for short phrases.
3. Focus an editor. The default shortcut is **⌥ Space**. In **Toggle** mode (the default), press once to start, wait for the sun to brighten, then speak. Press again to finish. Select **Hold to talk** to record while holding the shortcut and finish on release. Live and On Release stop at five minutes. The sun shows reminders with 30 and 10 seconds remaining.
4. Choose **Live** (the default) to type as you speak, **On Release** to insert the full transcript once recording stops, or **Continuous** for longer dictation. In **Toggle** mode, the second press ends the recording. **Dictation sounds** plays one tone when the microphone is ready and another when it stops.

## Shortcuts

Click the pencil in the menu to change the shortcut. Press Escape to cancel.

- Press a modified key, a function key (F1–F20), or two keys together. Pairs can include two ordinary keys or two modifiers. Release either key to finish in hold mode. A chosen shortcut can replace another app’s normal keyboard action.
- Double-tap one key, including a modifier. In hold mode, keep the second press down as you speak. In toggle mode, double-tap again to finish.
- To set **Force Click**, press firmly with one finger on a Force Touch trackpad while the shortcut field says **Listening…**. Release to save it. Ease off to finish in hold mode, or lift fully before the next press in toggle mode. The active app may also perform its own Force Click action. tinySR listens for the system pressure event and, on supported built-in trackpads, can also recognize a firm physical click directly. This fallback uses the optional macOS MultitouchSupport framework while recording a shortcut or using Force Click. It reads touch state and force, without storing contact data. Its thresholds may differ from the system’s second click. If unavailable, tinySR relies on system pressure events.

tinySR registers conventional hotkeys with macOS. For paired keys and double taps, it uses an Accessibility-authorized event tap only while that shortcut is selected. Left and right modifiers are distinct for these gestures. Press the keys within 350 ms. tinySR briefly defers a possible matching ordinary key and forwards it if the gesture misses. Choose modifiers to avoid delaying ordinary typing. tinySR doesn't save keystrokes.

## Text output

- The microphone stays open when you switch apps, windows or fields.
- In **On Release**, tinySR buffers the recording in memory and inserts one transcript into the field focused when you stop. Earlier fields stay unchanged.
- In **Live**, each new field receives speech from the moment macOS reports the switch. Moving the caret in an editable text area also starts a new segment. A word spoken across the switch may be cut short.
- In **Live**, with an empty selection in an editor that exposes a writable caret range, tinySR updates the text as it hears you. It replaces only the changed suffix of its previous draft. At the end it checks the final segment and applies corrections once.
- In **Live**, when a terminal or other app hides the caret range, tinySR can begin with a single stable word. Each word must agree across two recognition passes. tinySR keeps one word for context when timing agrees closely or the GPU build reports high token scores in both passes. It keeps three when the alignment is uncertain or words repeat. Short phrases may appear only when you finish. Already inserted words cannot be corrected in these fields. tinySR never guesses a number of characters to erase.
- If you selected text before recording, tinySR waits until the end to replace that selection.
- In **Live**, tinySR leaves earlier text in place after a switch. It can append delayed words directly to an inactive field only if its caret and any dictated text can still be verified. tinySR discards speech it cannot deliver safely. It never sends a paste command to an inactive field.
- Insertion pauses in recognized secure fields and resumes at the next editable field. Speech captured during that pause is discarded.
- In a Rex terminal, an empty screen cursor may shift when the terminal redraws or scrolls. tinySR keeps appending in the original window and field while the selection stays empty. It never uses those screen offsets to select or delete text.
- Click the menu bar icon to discard a recording. tinySR removes the current draft only if it can still verify the field, caret, and exact text. Earlier fields stay unchanged. Committed text in a terminal stays in place.
- After a local update, check that **Accessibility** says **Enabled**. If the switch in System Settings disagrees, see [Repair permissions after an update](#repair-permissions-after-an-update).

## Continuous dictation

Choose **Continuous** with either Toggle or Hold to talk. The microphone stays open through silence and field switches. tinySR commits completed phrases, keeps a revisable draft in compatible editors and uses bounded windows during uninterrupted speech. Cancelling leaves completed phrases in place. A starting selection is replaced on the first completed phrase. With Accessibility disabled, only the last phrase is available for copying at stop. Use On Release for a single clipboard result of up to five minutes.

## Headsets and microphone selection

Select your headset under **System Settings → Sound → Input** before recording. tinySR uses the Mac’s selected microphone in all three modes. A Bluetooth headset can play stereo audio at a different sample rate from its microphone. tinySR opens a dedicated input queue for Bluetooth microphones so playback changes do not reconfigure the recording engine. Wait for the sun to brighten before speaking.

If the selected microphone changes or capture stops, tinySR processes the valid audio it has already received. It never switches to a fallback microphone during a recording. Start a new recording to use another input.

## Dictionary and corrections

Open **Advanced…** in the menu. Choose **Default** for all apps, select a preset or enter a bundle identifier to create a profile. tinySR uses the app identifier at each field change in Live and Continuous, or at stop in On Release. Application settings override inherited settings. Both dictionaries contribute terms.

- Use **Add term** to enter a technology, name or phrase in the desired case. Leave the spoken form empty for a vocabulary hint. Enter a spoken form for an explicit replacement. Untick an entry to disable it temporarily or use the trash button to remove it. Select **Save**.
- The initial recognition weights are 1.3 for Russian and 0.5 for English. These are experimental. High weights may encourage false matches. A session recognizes one language at a time. For English names within Russian sentences, add terms or specify a correction.
- **Technical formatting** defaults to off. Enable it for spoken forms such as «гит статус», «пять процентов» and «свифт ю ай». Explicit replacements take priority. Within a group the longest phrase wins. A replacement is applied once.
- Standard Live terminal updates are irreversible. Choose **Finished phrases** to wait for final recognition and apply corrections before pasting. tinySR never submits commands.
- Use **Remember correction…** after a verified insertion. Edit the spoken form and replacement, choose the default or app dictionary, then save. tinySR does not monitor edits. Only the settings and entries you save go to `~/Library/Application Support/tinySR/Profiles.json`.

## Undo

Choose **Undo last** in the menu or set an optional shortcut in **Advanced…**. Leave the caret directly after the inserted phrase. tinySR checks focus, field identity, caret and exact UTF-16 content again before removing it. Terminals, unverifiable ranges and replacements of existing selections are excluded. The last verified phrase is held only in memory until the next dictation, screen lock, sleep, undo or quit.

## Living Sun

The sun breathes from the center out. Speech expands the corona horizontally while the textured disk stays round. The three speech bands drive the disk, curling flames, and glow independently. Colors converge during transcription. Successful delivery ends with a pulse and fade. The **Dictation sounds** switch controls the two recording cues. It defaults to on and respects an existing mute setting. tinySR plays the installed macOS dictation sounds at system volume and falls back to Bottle and Pop. If you stop quickly, the start tone finishes before the stop tone plays. With Bluetooth headphones, the stop tone briefly waits for the audio output to switch back to stereo. Transcription continues during that wait. Cancellation stays silent.

The brighter sun marks the first captured samples. For the first minute of recording only the sun is shown. Through the second and third minutes dust swirls around the sun in faster inner belts, then gathers and condenses into Earth at twelve o’clock, which eases clockwise one tick each second and completes a lap every minute. The orbit's tilt and proportions vary between recordings. The globe turns on an inclined axis with independently drifting clouds and a sunlit hemisphere. From the fourth minute a small rocket launches from Earth, releases a satellite that keeps orbiting Earth, and then falls back to burn up in the atmosphere while recording continues. The panel is click-through and never takes keyboard focus.

The indicator follows local time, appearance, Low Power Mode, Reduce Motion, Reduce Transparency, and Increase Contrast. Reduce Motion keeps Earth still, replaces the dust swirl with a plain fade and shows a stationary satellite after lift-off instead of a launch and burn, while speech appears through light changes. The built-in display's backlight influences the palette when macOS exposes it through IOKit. Other displays use neutral brightness.

### Preview without installing

Run `make preview` on macOS 14 or newer with Swift 6. This builds the same AppKit and Core Animation renderer with simulated levels. It requires no Rust, models, microphone, Accessibility access, or global shortcut. Close the controls to quit.

- **Cycle** shows a full one-minute orbit through five times of day with pauses and simulated speech, followed by processing, completion and a separate silent cancellation. Select a stage to hold it or replay a transition. Choose **Cycle** again to resume.
- Change the palette, appearance, power, motion, or sound in the preview without changing tinySR or system settings.
- `make preview PREVIEW_ARGS=--once` runs one automatic pass without the controls and exits.

## How it works

The menu bar app uses Swift, AppKit, Audio Queue Services for Bluetooth input, AVAudioEngine for other microphones, and the macOS hotkey API. It converts microphone input to mono 16 kHz floats in memory. [TinyASR](https://github.com/dkaraush/tinyasr) is compiled into the native executable. The bundled [Telegram model](https://huggingface.co/TelegramMessenger/TinyASR) is `en-ru-uk.tzf`, with Silero for voice activity detection and TinyLID for language detection. A single consumer feeds microphone chunks to TinyASR’s live session. Editors that support corrections use low-CPU previews with up to four workers. The final pass reuses the loaded weights. Append-only fields use more frequent full-context passes with up to six native workers. tinySR uses the model’s word timestamps to avoid resending earlier phrases and discards unneeded audio in fixed-language append-only sessions. tinySR prepares the Rust model as capture starts and releases it and its workers after each dictation. In On Release mode the recognizer receives the buffered audio once, when recording ends.

Accelerate measures loudness and three frequency bands from the same converted samples. A 512-sample Hann window spans 32 ms. The UI reads levels at 20 Hz and Core Animation interpolates between measurements. The compositor runs the independent motion cycles and queued OKLCH colors. Each activation gets a fresh seed. Hiding the panel cancels pending work and removes layer and mask animations.

tinySR needs no server, runtime downloads, Python installation, or API key. The microphone is inactive while idle. tinySR writes no microphone recordings or transcript history to disk.

tinySR checks the application, window, focus, and available selection information before insertion. It skips recognized secure fields. It reads back only the dictated range to verify corrections. It uses native text replacement when supported. Apps that require ⌘V use a temporary local clipboard entry for each update. tinySR restores readable clipboard data up to 4 MiB when permitted, unless you copied something else meanwhile. Overlapping pastes share one snapshot. tinySR skips known protected or oversized items. When reading is disallowed, it clears its transient item after pasting. Clipboard managers may also retain text.

### GPU build

Run `make gpu` on Apple silicon with `uv` installed. It generates and compiles the full-context encoder from the pinned model and tests `dist/gpu/tinySR.app`. Quit tinySR and run `Tools/install.sh --coreml` to install this build. The standard `make install` builds the CPU version.

Core ML warms up in the background and keeps the encoder in memory. It uses CPU and GPU compute for full-context windows of about 1.6 to 16 seconds. Rust handles streaming chunks, other lengths, voice detection, language detection, and token decoding. Recording length is independent of the window size. If the GPU is unavailable or prediction fails, Rust handles the window. See [GPU build and benchmarks](../Tools/CoreML/README.md).

## Updating an existing installation

The app is now named **tinySR**. It keeps the same bundle identifier and preferences, including existing shortcuts. The installer recognizes earlier spellings of the name and checks the bundle identifier before replacing an older copy. Quit the old app before updating.

The default location is `~/Applications`. For an existing installation in `/Applications`, use `TINYSR_INSTALL_DIR=/Applications Tools/install.sh` after building, adding `--coreml` for the GPU build. This updates that location without installing a second copy in your home directory.

## Repair permissions after an update

If macOS shows tinySR switched on while tinySR still says **Enable…**, the permission may refer to a previous build. [Apple ties ad hoc signatures to a particular build](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements). Switching the existing entry off and on can leave the old signature in place.

1. Quit tinySR. Open **System Settings → Privacy & Security → Accessibility**, select the old tinySR row, and click **−**. Click **+** and select `~/Applications/tinySR.app`. Use the installed copy, even if a build directory also contains an app with the same name.
2. If the old entry persists, use the [per-app reset](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos). Run only the command for the affected permission. It removes the previous decision for tinySR and lets macOS ask again.
   ```sh
   tccutil reset Accessibility local.tinysr.dictation
   tccutil reset Microphone local.tinysr.dictation
   ```
3. Reopen tinySR. Use **Enable…** for Accessibility and **Allow** for Microphone as needed. Approve the macOS prompts. Reopen the menu and verify that Accessibility says **Enabled** and Microphone says **Allowed**.

The installer compares the replacement app against the installed version’s signing requirement and warns if it changes. It never resets permissions automatically. For repeat builds, use the same Apple Development or Developer ID signing identity via `SIGN_IDENTITY`.

## Build and verify

macOS 14 or newer, Swift 6 with Apple Command Line Tools or Xcode, Git, and Rust with the 2024 edition. The first build fetches a pinned TinyASR revision with a sparse checkout. Cargo builds the library offline. Model checksums are in [Resources/Models.sha256](../Resources/Models.sha256). The original model in Downloads is optional after building.

```sh
make check
make install
open "$HOME/Applications/tinySR.app"
```

To use an existing copy of the exact model during a build, run `TINYSR_MODEL="$HOME/Downloads/en-ru-uk.tzf" make check`. The app bundle is created under `dist/tinySR.app`. Quit tinySR before updating. Local builds are ad hoc signed by default. After a rebuild, macOS may require you to re-enable Accessibility for the new build. Set `SIGN_IDENTITY` to a local signing identity if desired.

- `make test` exercises the shortcut, settings, audio conversion, silence, errors, isolated pasteboards, native text views, and live recognition using the Samantha and Milena system voices.
- To test a hardware route change, use `TINYSR_TEST_VIRTUAL_INPUT=<virtual-device-id> Tools/test.sh --filter rebindingTheAudioUnit` with the built-in input selected, a virtual input available, and existing microphone permission for the test process. This optional test rebinds a stopped test engine only. It never starts capture or changes the system default.
- With a Bluetooth microphone selected and microphone access already granted to the test process, `TINYSR_TEST_BLUETOOTH=1 Tools/test.sh --filter bluetoothMicrophoneDeliversFrames` opens the input for 1.2 seconds and checks that the frame count advances. With `TINYSR_TEST_BLUETOOTH=repeat`, the test opens the same microphone three times with short gaps. Both variants discard the sound without playback, transcription or storage.
- `TINYSR_REALTIME=1 make test` feeds the integration test at speaking speed and reports when text first appeared.
- `make check` also verifies the signed bundle, system library dependencies, model checksums, automatic versus manual recognition, and installer warnings with temporary signed test bundles.
- [Synthetic replay and stress results](Replay.md) include CPU and Core ML comparisons, first words, finalization and memory.
- `make benchmark` times seven in-process recognition passes per generated clip, including model loading. It excludes microphone startup and text insertion.
- `make benchmark-indicator` compares the original indicator from `a2cbd5c` with the current renderer, then samples display pacing. See the [M4 Pro measurements](Living-Sun.md). The benchmark needs Git history and a visible display. Set `SAMPLE_SECONDS` to change the default eight seconds per state.
- `Tools/benchmark-indicator.sh --hidden` checks for leftover animations and measures 20 seconds of hidden renderer activity with LLVM coverage counters.
- `make stress-indicator` exercises real recognition on synthesized speech, a private text view and pasteboard, delayed Accessibility work, and 80 rapid restarts. Add `STRESS_ARGS=--microphone` to start and immediately stop the actual input six times if already authorized. The test discards the captured samples.
- To transcribe a local audio file of up to five minutes, run `~/Applications/tinySR.app/Contents/MacOS/tinySR --transcribe "file.wav" auto`. Language choices are `auto`, `en`, and `ru`.

For a live check, put the caret between two words in TextEdit. Dictate a sentence and verify interim edits before finishing, with the original surrounding text intact. Without stopping, switch to another editor and dictate a different sentence. Only the second sentence should appear in the new editor. Check that the microphone stays on and that there is just one start tone and one stop tone. Repeat with two fields in one app. In On Release, verify that both sentences appear together in the last field only.

See [third-party notices](../Resources/Notices.txt) for TinyASR, its models, and Silero VAD.
