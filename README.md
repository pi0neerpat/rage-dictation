<p align="center">
  <img src="docs/rage-hero.png" alt="A finger presses a glowing key, sending a lime audio waveform into the floating Rage Dictation pill." width="100%">
</p>

<p align="center">
  <img src="docs/rage-icon.png" alt="Rage Dictation app icon" width="96" />
</p>

<h1 align="center">Rage Dictation</h1>

<p align="center">
  <strong>Speak your mind. Watch it land at your cursor.</strong><br>
  Free, on-device dictation for macOS, powered by whisper.cpp.
</p>

<p align="center">
  <img alt="Latest release" src="https://img.shields.io/github/v/release/pi0neerpat/rage-dictation?display_name=tag&amp;style=flat-square">
  <img alt="Total downloads" src="https://img.shields.io/github/downloads/pi0neerpat/rage-dictation/total?style=flat-square">
  <img alt="macOS 13+ Universal" src="https://img.shields.io/badge/platform-macOS%2013%2B%20Universal-1f2937?style=flat-square">
  <img alt="whisper.cpp" src="https://img.shields.io/badge/engine-whisper.cpp-4b5563?style=flat-square">
  <img alt="Free and open source under the MIT license" src="https://img.shields.io/badge/license-Free%20%26%20Open%20Source%20%E2%80%94%20MIT-16a34a?style=flat-square">
</p>

## Download

**[Download Rage Dictation for macOS](https://github.com/pi0neerpat/rage-dictation/releases/latest)**

Open the signed, notarized `.dmg` and drag **Rage Dictation.app** to **/Applications**. The universal build supports Apple Silicon and Intel on macOS 13 or later.

Install the local transcription engine with Homebrew.

```bash
brew install whisper-cpp
```

## Features

<p align="center">
  <img src="docs/rage-features.png" alt="Six Rage Dictation features. Hold or double-tap Right Command, on-device Whisper, built-in model manager, live waveform pill, live text injection, and free, open-source Swift." width="100%">
</p>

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

Open **About Rage Dictation…** and check [GitHub Releases](https://github.com/pi0neerpat/rage-dictation/releases/latest) for updates.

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

## Build from Source

With Xcode Command Line Tools and Homebrew installed, clone the repository and run the installer.

```bash
git clone https://github.com/pi0neerpat/rage-dictation.git
cd rage-dictation
./install.sh
```

The script installs whisper.cpp if needed, downloads the default model, and builds and installs `~/Applications/RageDictation.app`.

Use `--transcribe` to transcribe a WAV file headlessly. Add `--stream` to use the streaming segmenter.

```bash
~/Applications/RageDictation.app/Contents/MacOS/RageDictation --transcribe sample.wav --stream
```

Run the test suite from the source directory.

```bash
swift test
```

## Open Source / License

Rage Dictation is free and open source under the [MIT License](LICENSE).
