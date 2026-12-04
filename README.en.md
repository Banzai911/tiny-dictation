<img align="right" width="120" src="assets/icon.png" alt="Tiny Dictation icon">

# Tiny Dictation

Push-to-talk dictation for macOS that runs entirely on the Mac. Hold the right **Option**
key, speak, release — the text appears in whatever app had focus (Telegram, browser, editor).
No floating window to copy from, no manual paste.

Speech recognition is [tinyasr](https://github.com/dkaraush/tinyasr) with the `en-ru-uk`
model (63M parameters). Audio never leaves the machine: ~36 MB on disk, ~46 MB in RAM.

[Русская версия →](README.md)

## Features

- **Hold right Option** to dictate, ⌥⌘D as a fallback when Input Monitoring is unavailable.
- **Live transcript** in a floating HUD that follows your speech and shows the last words.
- **Two recognition passes**: streaming for the live text, full-context over the whole
  recording after release — the second one is more accurate and gets inserted.
- **Automatic insertion** into the app that was focused when you started. The clipboard is
  used as a transport for a fraction of a second and then restored.
- **Russian, English, or both**, switchable from the menu.
- **Ducks playing audio** during recording and restores the volume afterwards.
- **Optional DeepSeek cleanup**: removes filler words, fixes punctuation and grammar.
  Without a key everything stays local.
- Menu-bar app: no Dock icon, no settings window.

## Requirements

- macOS 13 Ventura or later. Tested on Apple Silicon; Intel is untested.
- Rust (`rustup`) to build the recognizer.
- Command Line Tools: `xcode-select --install`. Full Xcode is not needed.

## Build

```bash
git clone https://github.com/<USER>/tiny-dictation-mac.git
cd tiny-dictation-mac
./scripts/build.sh
open "build/Tiny Dictation.app"
```

The script builds `libtinyasr.a` from the Rust sources, downloads the models into
`resources/` (checksum-verified), compiles the Swift app and codesigns the bundle with an
Apple Development certificate if one exists, otherwise ad-hoc.

### Models are not in the repository

The recognizer and Silero VAD total ~36 MB and are `.gitignore`d.
`scripts/fetch-models.sh` downloads them from the official tinyasr repository at a
**pinned commit** and verifies SHA-256, so a swapped or truncated file is rejected.

```bash
./scripts/fetch-models.sh            # fetch what is missing
./scripts/fetch-models.sh --force    # re-download
MODEL_DIR=/tmp/models ./scripts/fetch-models.sh
```

The app looks for the model in `TINYASR_MODEL_DIR`, then in the bundle's Resources, then in
`resources/` next to the app.

## Permissions

All three are granted in System Settings → Privacy & Security.

| Permission | Why | When |
|---|---|---|
| **Microphone** | recording | first launch |
| **Input Monitoring** | catching the Option hold | first launch |
| **Accessibility** | pasting into the active app | first dictation |

Restart the app after granting Input Monitoring. Check the status in the menu →
“Проверить разрешения…”.

Ad-hoc signing means every rebuild invalidates the signature and macOS may ask for
permissions again. Signing with one stable `CODESIGN_IDENTITY="Apple Development: …"`
keeps them across rebuilds.

## Usage

- **Hold right Option** — dictate; release to insert.
- **⌥⌘D** — toggle dictation instead of holding.
- **Esc or any other key while holding** — cancel, nothing is inserted.
- Menu: language, cleanup on/off, insert last text, permissions, quit.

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
pasted there with ⌘V, the previous clipboard contents are restored 0.6 s later.

**Cleanup (optional).** With a DeepSeek key configured, the transcript is sent to
`api.deepseek.com` and returned polished; if that channel fails, a local OpenCode service
is tried, and if both fail the raw text is inserted. The final punctuation mark is taken
from the recognizer, which heard the intonation. Turn the menu item off for a fully
local pipeline.

**Privacy.** Recognition is always local. Only the transcript can leave the Mac, and only
when cleanup is enabled and a channel is configured. No telemetry.

## DeepSeek key

No key is stored in the repository or inside the `.app` — it is read at launch.

```bash
install -d -m 700 ~/.config/deepseek
install -m 600 docs/deepseek.env.example ~/.config/deepseek/deepseek.env
$EDITOR ~/.config/deepseek/deepseek.env
```

`DEEPSEEK_API_KEY` (or `DEEPSEEK_API_KEY_PERS`) from the environment takes priority over
the file. `.gitignore` excludes `*.env`.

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

## Debugging

```bash
./scripts/build-tools.sh
./build/transcribe resources /path/to/audio.wav ru   # recognise a file
./build/filetest   resources /path/to/audio.wav ru   # full-context pass only
./build/enginetest resources /path/to/audio.wav      # app path: stream + full pass
```

## Limitations

- Built around the single `en-ru-uk` model; other tinyasr models need a code change.
- No installer or Apple notarization; the bundle runs from the build directory.
- No settings window — languages and cleanup live in the menu.
- DeepSeek cleanup adds 1–2 s per dictation.

## License

**GPL-3.0-or-later** — the app statically links tinyasr, which is GPL-3.0. See [LICENSE](LICENSE).

- [tinyasr](https://github.com/dkaraush/tinyasr) and its models — GPL-3.0-or-later.
- [Silero VAD](https://github.com/snakers4/silero-vad) — MIT.
- Models were trained partly on [YODAS v3](https://huggingface.co/datasets/espnet/yodas3) (CC BY 3.0).
