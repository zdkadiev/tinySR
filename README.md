# <img src="Docs/dot.png" alt="" width="28" height="28"> tinySR

Offline dictation for macOS. Press **⌥ Space**, speak in English or Russian, then press again to finish. tinySR types at your cursor and never presses Return.

## Install

Requires macOS 14 or later, Swift 6, Git and Rust with the 2024 edition.

```sh
git clone https://github.com/zdkadiev/tinySR.git
cd tinySR
make install
open "$HOME/Applications/tinySR.app"
```

The first build downloads the speech models. Dictation runs on your Mac without an account or API key.

## Use

1. Allow **Microphone** access to record and **Accessibility** access to type into other apps.
2. Place the cursor in an editor. Press **⌥ Space** and start speaking. The indicator shows the sun for the first minute, Earth then gathers from sun dust, and from the fourth minute a rocket launches from Earth, releases a satellite into orbit and burns up in the atmosphere.
3. Press **⌥ Space** again to finish. Click the menu bar dot to change the shortcut, language or recording mode.

**Auto** detects English or Russian. In **Live**, switch fields or apps while recording to dictate the next phrase there. In **On Release**, the full transcript goes into the field focused when you stop. **Continuous** keeps recording across pauses and commits one phrase at a time until you stop.

Open **Advanced…** to customize dictionaries and formatting by application, choose finished phrases for terminals, or assign a shortcut for verified undo.

[User guide](Docs/Guide.md) · [Core ML build](Tools/CoreML/README.md) · [Third-party notices](Resources/Notices.txt)
