# KeyMic

Offline push-to-talk dictation for macOS. One global shortcut records speech and inserts the result into the focused editor, including Codex. The app never presses Return.

## First use

1. Open `~/Applications/KeyMic.app` and click the waveform in the menu bar.
2. Click **Allow** beside Microphone. For automatic insertion, click **Enable…** beside Auto-insert and grant KeyMic Accessibility access in System Settings. Without Accessibility, KeyMic puts the text on your clipboard for manual pasting.
3. Focus an editor. Hold **⌥ Space**, speak, and release. A small meter appears while recording. Click its **×** to discard.
4. To choose another shortcut, click the pencil and press a function key (F1–F20) or a combination containing Control, Option, or Command. Escape cancels. Some keyboards require Fn for function keys. **Toggle** uses the same shortcut once to start and once to finish.

**Auto** detects English, Russian, or Ukrainian once per recording. Pick a language explicitly if short phrases are misidentified. A recording stops at five minutes. Keyboard capture for changing a shortcut is local to the settings panel. Only the chosen global shortcut is registered with macOS.

## How it works

The menu bar app uses Swift, AppKit, AVAudioEngine, AVAudioConverter, and the macOS hotkey API. It converts microphone input to mono 16 kHz floats in memory. [TinyASR](https://github.com/dkaraush/tinyasr) is compiled into the native executable. The bundled [Telegram model](https://huggingface.co/TelegramMessenger/TinyASR) is `en-ru-uk.tzf`, with Silero for voice activity detection and TinyLID for language detection. Recognition runs on the CPU with up to four workers. The model and workers are released after each transcription.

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
- To transcribe a local audio file of up to five minutes, run `~/Applications/KeyMic.app/Contents/MacOS/KeyMic --transcribe "file.wav" auto`. Language choices are `auto`, `en`, `ru`, and `uk`.

For a live check, dictate into an empty text document. Verify that releasing the key inserts text once and does not submit it. Try Toggle, cancellation, and switching to another editor before releasing. The latter should leave the new editor unchanged.

See [third-party notices](Resources/Notices.txt) for TinyASR, its models, and Silero VAD.
