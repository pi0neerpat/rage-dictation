<p align="center">
  <img src="docs/rage-hero.png" alt="A finger presses a glowing key, sending a lime audio waveform into the floating Rage Dictation pill." width="100%">
</p>

<p align="center">
  <img src="docs/rage-icon.png" alt="Rage Dictation app icon" width="96" />
</p>

<h1 align="center">Rage Dictation</h1>

<p align="center">
  <strong>Press. Speak. Rage.</strong><br>
  Fast, private, on-device dictation for macOS — Apple SpeechAnalyzer on macOS 26 Tahoe, whisper.cpp, and Parakeet CoreML. Zero cloud, zero subscription.
</p>

<p align="center">
  <img alt="macOS 14+ Universal" src="https://img.shields.io/badge/platform-macOS%2014%2B%20Universal-1f2937?style=flat-square">
  <img alt="Engines: SpeechAnalyzer, whisper.cpp, Parakeet" src="https://img.shields.io/badge/engines-SpeechAnalyzer%20%7C%20whisper.cpp%20%7C%20Parakeet-4b5563?style=flat-square">
  <img alt="Source-Available Personal Use License" src="https://img.shields.io/badge/license-Source--Available%20(Personal%20Use)-374151?style=flat-square">
  <a href="https://ragedictation.com"><img alt="$30 one-time — ragedictation.com" src="https://img.shields.io/badge/%2430%20one--time-ragedictation.com-007aff?style=flat-square"></a>
</p>

## Get Rage Dictation

### Download Signed `.dmg` — `$30` one-time

Get the official signed and notarized universal `.dmg` via Stripe checkout at **[ragedictation.com](https://ragedictation.com)**.

Drag **Rage Dictation.app** to **/Applications** and launch. No cloud, no account, zero subscriptions. Supports Apple Silicon and Intel on macOS 14 or later (Apple SpeechAnalyzer requires macOS 26 Tahoe).

### Build from Source — Free (Personal Use)

Under the [Source-Available Personal Use License](LICENSE), you can view, modify, and compile Rage Dictation from source for personal, non-commercial use on Macs you own or control:

```bash
git clone https://github.com/pi0neerpat/rage-dictation.git
cd rage-dictation
./install.sh
```

Or compile the Swift package directly:

```bash
swift build -c release
```

If using `whisper.cpp`, install the local transcription engine with Homebrew (`./install.sh` installs it automatically if missing):

```bash
brew install whisper-cpp
```

## Features

<p align="center">
  <img src="docs/rage-features.png" alt="Six Rage Dictation features. Hold or double-tap Right Command, on-device Whisper, built-in model manager, live waveform pill, live text injection, and source-available native Swift." width="100%">
</p>

## Engines

| Engine | Notes |
| --- | --- |
| **Apple SpeechAnalyzer** | Native on-device streaming on macOS 26 Tahoe using Apple speech assets. |
| **whisper.cpp** | Local `ggml-*.bin` model with VAD streaming via `whisper-server` or `whisper-cli`. |
| **Parakeet (CoreML)** | Parakeet TDT v3 (~480 MB) on Apple Silicon via FluidAudio (batch mode). |

## Quick Controls

| Control | What it does |
| --- | --- |
| Hold Right ⌘ | Start push-to-talk. Speak, then release to finish. |
| Double-tap Right ⌘ | Start hands-free dictation and keep using your keyboard normally. |
| Tap Right ⌘ once while hands-free | Stop dictation and copy the full transcript to the clipboard. |
| Right ⌘ + another key | Use a normal keyboard shortcut without toggling dictation. |
| Menu bar icon | Manage models, open About, or stop hands-free dictation. |

## Models & Updates

Open **Manage Models…** from the menu bar to download, switch, or delete local Whisper models in the native **Models & About** window. You can also reveal `~/.local/share/rage-dictation/models/` in Finder from there.

Official signed updates are distributed via **[ragedictation.com](https://ragedictation.com)**, or pull and rebuild from source at any time.

## Permissions

Grant these permissions under **System Settings → Privacy & Security**.

- **Microphone** lets Rage Dictation capture your voice.
- **Accessibility** lets Rage Dictation detect Right ⌘ globally without triggering the macOS Dictation popup, and insert live text at your cursor in the active app.

Quit and reopen Rage Dictation after granting Accessibility.

## Local Models

| Model | Download size |
| --- | ---: |
| `ggml-large-v3-turbo-q5_0` (default) | 547 MB |
| `ggml-large-v3-turbo` | 1.5 GB |
| `ggml-small.en` | 465 MB |
| `ggml-base.en` | 141 MB |
| `ggml-tiny.en` | 74 MB |

Add extra `ggml-*.bin` files to `~/.local/share/rage-dictation/models/`. Rage Dictation detects them automatically.

## CLI & Tests

`./install.sh` installs `whisper.cpp` if needed, downloads the default model, and builds and installs `~/Applications/RageDictation.app`.

Use `--transcribe` to transcribe a WAV file headlessly. Add `--stream` to use the streaming segmenter.

```bash
~/Applications/RageDictation.app/Contents/MacOS/RageDictation --transcribe sample.wav --stream
```

Run the test suite from the source directory.

```bash
swift test
```

## License

Rage Dictation is released under the **Rage Dictation Source-Available Personal Use License** ([LICENSE](LICENSE)).

- **Free for personal use from source:** You may view, modify, and compile from source for personal, non-commercial use on Macs you own or control.
- **No redistribution or resale:** Redistributing or commercially reselling compiled binaries (`.app`, `.dmg`, installers, package feeds, App Store builds) or derivative works requires a separate written commercial license.
- **Official signed `.dmg`:** Available for a one-time **`$30` license** at **[ragedictation.com](https://ragedictation.com)**.
- **Third-party components:** `whisper.cpp`, OpenAI Whisper models, `FluidAudio`, and NVIDIA Parakeet weights remain under their own respective licenses.
