<img align="right" width="120" src="assets/icon.png" alt="Tiny Dictation icon">

# Tiny Dictation

Push-to-talk dictation for macOS that runs on the Mac itself. Hold the right **Option**
key, speak, release — the text appears wherever the cursor was: in Telegram, a browser, an
editor. No window to copy from, no manual paste. The interface is in English; you can dictate
in Russian or English.

Speech recognition is [tinyasr](https://github.com/dkaraush/tinyasr) with the `en-ru-uk`
model (63M parameters). Audio never leaves the machine: the model takes ~36 MB on disk and
~46 MB in RAM.

## Features

- **Hold right Option** to dictate, ⌥⌘D as a fallback when Input Monitoring is unavailable.
- **Live transcript** in a floating HUD that follows your speech and shows the last words.
- **Two recognition passes**: streaming for the live text, full-context over the whole
  recording after release — the second one is more accurate and gets inserted.
- **Automatic insertion** into the app that was focused when you started. The clipboard is
  used as a transport for under a second and then restored.
- **Russian, English, or both**, switchable from the menu.
- **Ducks playing audio** during recording and restores the volume afterwards, including
  the separate call-mode volume of a Bluetooth headset.
- **Optional cleanup via DeepSeek or OpenCode Go**: removes filler words, fixes punctuation
  and grammar. It is off by default and is the only step that can send text off the Mac — see
  [Privacy](#privacy).
- Menu-bar app: no Dock icon, no settings window.

## Install

There is no ready-made download: you build the app on your own Mac. It takes a few commands
in Terminal.

1. Install Apple's Command Line Tools and wait for the installer to finish:

   ```bash
   xcode-select --install
   ```

2. Install Rust, accept the default options, then close Terminal and open it again:

   ```bash
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
   ```

3. On this GitHub page press **Code → Download ZIP** and unpack the archive.

4. In Terminal type `cd ` (with a space), drag the unpacked folder into the window, press
   Enter, then build. The speech model (~36 MB) is downloaded automatically:

   ```bash
   ./scripts/build.sh
   ```

5. Move the app to Applications and start it:

   ```bash
   cp -R "build/Tiny Dictation.app" /Applications/
   open "/Applications/Tiny Dictation.app"
   ```

6. A microphone icon appears in the menu bar. Allow **Microphone** and **Input Monitoring**
   when asked, then quit the app from its menu and open it again.

7. Click into any text field, hold the right **Option** key, speak, release. On the first
   dictation allow **Accessibility** so the text can be pasted.

## Requirements

- macOS 13 Ventura or later. Tested on Apple Silicon; Intel is untested.
- Rust (`rustup`) to build the recognizer.
- Command Line Tools: `xcode-select --install`. Full Xcode is not needed.

## Build

Clone the repository and run the build script from its root. The first build takes a few
minutes: the recognizer is compiled in release mode.

```bash
./scripts/build.sh
```

The script builds `libtinyasr.a` from the Rust sources, downloads the models into
`resources/` (checksum-verified, ~35 MB), compiles the Swift app into
`build/Tiny Dictation.app` and codesigns the bundle with an Apple Development certificate if
one exists, otherwise ad-hoc.

The bundle is built for the CPU architecture of the Mac it is compiled on and targets macOS 13
or later.

```bash
open "build/Tiny Dictation.app"
```

A microphone icon appears in the menu bar. There is no Dock icon; that is by design.

### Models are not in the repository

The recognizer and Silero VAD total ~36 MB and are `.gitignore`d.
`scripts/fetch-models.sh` downloads them from the official tinyasr repository at a
**pinned commit** and verifies SHA-256, so a swapped or truncated archive is rejected.

```bash
./scripts/fetch-models.sh            # fetch what is missing
./scripts/fetch-models.sh --force    # re-download
MODEL_DIR=/tmp/models ./scripts/fetch-models.sh
```

The app looks for the model files in this order: the `TINYASR_MODEL_DIR` variable, the
bundle's `Contents/Resources`, then `resources/` relative to the current working directory
(that is what the raw binary uses when it is started from the repository root).

## Permissions

All three are granted in System Settings → Privacy & Security.

| Permission | Why | When |
|---|---|---|
| **Microphone** | recording | first launch |
| **Input Monitoring** | catching the Option hold | first launch |
| **Accessibility** | pasting into the active app | first dictation |

Restart the app after granting Input Monitoring. The status is shown by the menu item
`Check permissions…`.

Ad-hoc signing means every rebuild invalidates the signature and macOS may ask for
permissions again. Signing with one stable `CODESIGN_IDENTITY="Apple Development: …"`
keeps them across rebuilds.

## Usage

- **Hold right Option** — dictate; release to insert. A tap shorter than 0.3 s is ignored.
- **⌥⌘D** — toggle dictation instead of holding.
- **Esc or any other key while holding** — cancel, nothing is inserted.
- Menu:
  - `Start dictation` / `Stop and insert` — start dictation or stop and insert;
  - `Insert last transcript` — insert the last transcript again;
  - `Language` — Russian, English, or both;
  - `Clean up text (DeepSeek / OpenCode)` — cleanup on or off;
  - `Check permissions…` — permission status;
  - `Quit`.

## How it works

**Recognition.** A streaming Zipformer2 transducer decodes 0.3 s chunks while you speak
(live text). On release, the same model re-reads the whole recording in one pass, which
disambiguates words that sound alike on a short context; that text is inserted. The full
pass costs ~0.1 s per 8 s of speech. If it yields nothing (or the recording exceeded five
minutes), the streaming text is used.

**Audio.** The app records from the system default input. During recording it lowers the
playback volume to 10% — only if something was playing — and restores it afterwards,
including a Bluetooth headset's separate call-mode volume. Details go to
`~/Library/Logs/TinyDictation.log`.

**Insertion.** The frontmost app is remembered when dictation starts; the transcript is
pasted there with ⌘V, and the previous clipboard contents are restored 0.6 s later. A
trailing space is added so that the next dictation does not stick to this one.

### Cleanup (optional)

Cleanup is off by default; turn it on in the menu. The transcript then goes to a language model that returns it tidied
up: no filler words or repetitions, corrected spelling, punctuation and word forms. The
meaning, numbers and names are preserved, and the final punctuation mark is taken from the
recognizer, which heard the intonation. Two channels are tried in turn:

1. The DeepSeek API (`api.deepseek.com`) with a key — see [DeepSeek key](#deepseek-key).
2. A local OpenCode service, found automatically through the OpenCode CLI, which runs the
   request on an OpenCode Go subscription.

A reply usually takes 1–2 s. If neither channel answers within 15 s, the raw transcript is inserted.
Turn `Clean up text (DeepSeek / OpenCode)` off for a fully local pipeline.

### Privacy

Recognition is always local: audio never leaves the Mac. Only the transcript can leave the
machine, and only after you turn cleanup on and one of its channels is available. No
telemetry.

## DeepSeek key

The key is never stored in the repository or inside the `.app`: the app reads it from the
environment or from `~/.config/deepseek/deepseek.env` each time it needs it.

```bash
install -d -m 700 ~/.config/deepseek
install -m 600 docs/deepseek.env.example ~/.config/deepseek/deepseek.env
$EDITOR ~/.config/deepseek/deepseek.env
```

`DEEPSEEK_API_KEY_PERS` is preferred over `DEEPSEEK_API_KEY`, and a variable from the
environment wins over the file. Environment variables reach the app only when it is started
from a terminal, not from Finder. `.gitignore` excludes `*.env`.

## Repository layout

```
Sources/TinyDictation/   Swift app: menu bar, capture, HUD, insertion, cleanup
native/tinyasr/          tinyasr (Rust, GPL-3.0), vendored — see UPSTREAM.md
native/lib/              built libtinyasr.a (not in git)
resources/               models (downloaded, not in git)
assets/                  app icon
scripts/build.sh         build the .app
scripts/fetch-models.sh  download models with SHA-256 verification
scripts/build-tools.sh   build the debug utilities
scripts/make-icon.py     redraw the icon
tools/                   debug runs: recognition, HUD, clipboard, cleanup
docs/                    configuration example
```

`build/` is the build output and is not kept in git.

## Debugging

```bash
./scripts/build-tools.sh
./build/transcribe resources /path/to/audio.wav ru   # recognise a file
./build/filetest   resources /path/to/audio.wav ru   # full-context pass only
./build/enginetest resources /path/to/audio.wav      # app path: stream + full pass
```

`holdtest`, `hudtest`, `cliptest` and `polishtest` exercise the hold logic, the HUD, the
clipboard handling and the cleanup. They are manual checks without assertions: `holdtest`
and `cliptest` print `OK` or `FAIL`, the others just show or print the result. There is no
test suite.

## Limitations

- Built around the single `en-ru-uk` model; other tinyasr models need a code change.
- No installer or Apple notarization; the bundle runs from the build directory.
- No settings window — languages and cleanup live in the menu.
- Cleanup adds 1–2 s per dictation.
- No automated tests.

## License

**GPL-3.0-or-later** — the app statically links tinyasr, which is GPL-3.0. See [LICENSE](LICENSE).

- [tinyasr](https://github.com/dkaraush/tinyasr) and its models — GPL-3.0-or-later.
- [Silero VAD](https://github.com/snakers4/silero-vad) — MIT.
- Models were trained primarily on [YODAS v3](https://huggingface.co/datasets/espnet/yodas3) (CC BY 3.0).

Tiny Dictation is an independent project, not affiliated with or endorsed by the authors of
tinyasr, other projects with similar names, Apple, DeepSeek or OpenCode.
