<p align="center">
  <img src="docs/rage-hero.png" alt="Rage Dictation: hold or double-tap Right Command, speak, and your words land at the cursor" width="100%">
</p>

<h1 align="center">Rage Dictation</h1>

<p align="center">
  <b>Get your thoughts into the AI prompt. Now.</b><br>
  A free, local, open-source macOS dictation app powered by whisper.cpp — built for speed, zero length limits, and hands-free flow.
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-1f2937">
  <img alt="Swift + AudioQueue" src="https://img.shields.io/badge/recorder-Swift%20%2B%20AudioQueue-f05138">
  <img alt="whisper.cpp" src="https://img.shields.io/badge/engine-whisper.cpp-4b5563">
  <img alt="License MIT" src="https://img.shields.io/badge/license-MIT-16a34a">
</p>

---

I wanted dictation that gets out of the way so I can get ideas and prompts out as fast as I think — no app window, no subscription, no time caps, and no sending my voice to someone else's cloud. It runs locally on your Mac, stays out of your way in the menu bar, and lands words straight at your cursor in any editor, terminal, browser, or chat box.

## Why Rage Dictation

- **No length limits.** Talk for 3 seconds or 30+ minutes without hitting recording caps or timeouts. Streaming slices speech on natural pauses (and every 9 s of continuous speech) while keeping audio memory bounded (~2 MB) no matter how long you dictate.
- **Live streaming speed.** Your words land at the cursor while you're still speaking, powered by a resident local `whisper-server` on Apple Silicon GPU with greedy decoding and low-latency AudioQueue capture.
- **Double-tap `Right ⌘` for hands-free mode.** Double-tap `Right ⌘` to lock continuous listening (the waveform pill and menu bar icon turn green). Keep typing, clicking, and using shortcuts normally while it listens — then tap `Right ⌘` once (or click **Stop Hands-Free Recording** in the menu bar) to finish.
- **One-click local model picker.** Defaults to `ggml-large-v3-turbo-q5_0` for fast, accurate punctuation, and lets you switch or download `tiny.en`, `base.en`, `small.en`, `large-v3-turbo-q5_0`, and `large-v3-turbo` straight from the menu bar.
- **Always backed up to clipboard & noise-filtered.** The full take is copied to your clipboard when you finish, and Whisper artifacts (`[BLANK_AUDIO]`, `(laughs)`, `*breathes*`, `♪ lyrics ♪`, speaker dashes) are stripped automatically.

## Controls

| Action | Behavior |
|---|---|
| **Hold `Right ⌘` + speak + release** | Push-to-talk: streams words during pauses, finishes on release |
| **Double-tap `Right ⌘`** | Hands-free continuous listening (unlimited duration; typing and shortcuts stay active) |
| **Tap `Right ⌘` once (while hands-free)** | Stops hands-free listening and copies the full take to clipboard |
| **`Right ⌘` + another key (e.g. `Right ⌘ + C`)** | Ignored as a normal shortcut; does not trigger or stop dictation |
| **Menu bar icon** | Pick/download models, toggle Streaming, VM Bridge (Tart), Local/Remote backend, Open at Login, or stop hands-free |

## How it works

```mermaid
flowchart LR
    K["Right ⌘ hold / double-tap"] --> R["AudioQueue Capture<br/>512-frame RMS · bounded buffer"]
    R -- "live levels" --> O["Floating Waveform Pill<br/>green in hands-free mode"]
    R -- "pause / 9 s chunks" --> W[("whisper.cpp<br/>local GPU server or remote")]
    W -- "text" --> F["Non-speech Filter"]
    F -- "host app" --> H["Native CGEvent Unicode<br/>+ Clipboard"]
    F -- "Tart VM frontmost" --> V["TCP Bridge (192.168.64.1:8783)<br/>→ VM --vm-receiver → CGEvent Unicode"]
```

## Install

Rage Dictation runs on macOS 13 or later. With Xcode Command Line Tools and
[Homebrew](https://brew.sh/) available, clone this repository and run the installer:

```bash
git clone https://github.com/pi0neerpat/rage-dictation.git
cd rage-dictation
./install.sh
```

The installer reuses `whisper.cpp` if already installed (or installs it via Homebrew), downloads and verifies the default model (`ggml-large-v3-turbo-q5_0`; override with `MODEL=ggml-base.en ./install.sh`), builds and ad-hoc signs **RageDictation.app**, and installs it in **~/Applications**.

On first launch, grant Rage Dictation **Microphone** and **Accessibility** access under **System Settings → Privacy & Security**. Quit and reopen the app after granting Accessibility. macOS requires re-granting Accessibility after rebuilding an ad-hoc signed app.

> **Upgrading from Best Dictation or Hammerspoon:** Quit the old app before running `./install.sh`. The installer migrates existing models and settings and offers to remove the old Hammerspoon `require("best-dictation")` line.

## Models & one-click downloads

**Local Whisper is the default.** The app manages a resident localhost `whisper-server` (falling back to `whisper-cli`) and stores models in `~/.local/share/rage-dictation/models/`. Click any uninstalled model in the menu bar to download it from [ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp/tree/main) with live progress; once finished, it auto-selects and prewarms the local server. Any extra `ggml-*.bin` file you drop into that folder also appears automatically.

| Model | Size | Trade-off |
|---|---|---|
| `ggml-large-v3-turbo-q5_0` *(default)* | 547 MB | Best balance of speed, accuracy, and punctuation (multilingual) |
| `ggml-large-v3-turbo` | 1.5 GB | Full-precision multilingual turbo model |
| `ggml-small.en` | 465 MB | Accurate English-only model |
| `ggml-base.en` | 141 MB | Fast, lightweight English-only model |
| `ggml-tiny.en` | 74 MB | Fastest English-only model |

## Dictating from the host into a Tart macOS VM

If you run Rage Dictation on your host Mac and want live-streaming dictation inside a **Tart macOS VM** window without sending raw HID keycodes across `VZVirtualMachineView`, enable **VM Bridge (Tart)** in the host menu bar and install the lightweight guest receiver inside the VM:

```bash
./install.sh --vm-receiver
```

- The host binds strictly to the private VM bridge address (`192.168.64.1:8783`, never `0.0.0.0`) and streams UTF-8 text chunks only while the Tart VM window is frontmost.
- Inside the VM, `RageDictation --vm-receiver` runs as a LaunchAgent (`com.pi0neerpat.rage-dictation.vm-receiver`), connects outbound to the host, and injects Unicode text natively via `CGEvent`.
- Grant **Accessibility** access to `~/Applications/RageDictation.app` inside the VM (re-grant after rebuilds). If the receiver isn't connected, host dictation never injects raw keycodes into Tart and still copies the full take to the clipboard for manual `⌘V`.

## Remote Whisper server (opt-in)

If you run Rage Dictation inside a macOS VM instead of the host, select **Remote Whisper** in the Backend menu to ship audio to a host-media Whisper job server (typically `http://192.168.64.1:8781`). The app reads `whisper_url` and `token` from `/Volumes/My Shared Files/VMShare/.host-media/client.json` and stages temporary recordings in `.dictate/`.

## Check a recording from Terminal

The bundle's executable can transcribe a WAV file headlessly without starting the menu bar app or requesting Microphone/Accessibility permissions. Add `--stream` to run the pause/9 s segmenter first:

```bash
~/Applications/RageDictation.app/Contents/MacOS/RageDictation --transcribe sample.wav --stream
```

Run `swift test` from the source directory to run the unit test suite (segmenter, transcript filter, hotkey state machine, model catalog/downloader, and Tart VM bridge).

## Built with AI agents

This was built by directing coding agents. I acted as the product owner and supervisor, not the typist:

1. **Spec first.** Every change started as a short written spec. The full history is in
   [`docs/development-log.md`](docs/development-log.md): v1 to v9, each section added after using the previous build and finding something wrong.
2. **One agent per bounded chunk.** Implementation went to coding agents with narrow briefs, explicit constraints, and acceptance checks to run.
3. **Verified in the real app, not just in tests.** "Done" meant real recordings, live overlays, and verified output at the cursor and clipboard.
4. **Measure, then fix.** When something felt slow, agents produced numbers before changing code.

| Symptom | Root cause found | Fix |
|---|---|---|
| Long takes lost their last sentences | ffmpeg's macOS mic input overwrote unread audio: 498 dropped frames, exactly the missing 5.3 s | Replaced it with a native Swift AudioQueue recorder |
| Waveform looked like two interleaved waveforms | Overlay drew 20 bars/s, recorder sent 10 levels/s, so every other bar was empty | Advance bars only on real data |
| Waveform lagged behind my voice | `AVAudioEngine` ignored the requested buffer size and delivered 100 ms chunks | AudioQueue with 512-frame buffers: 94 callbacks/s |
| Waveform started late | Creating an `AVAudioEngine` just to read the sample rate cost ~350 ms per press | One CoreAudio property read: press-to-bar dropped to ~0.3 s |
| Transcripts were slow | Beam search plus 2 s polling on a large model | Greedy decoding (`-bs 1 -bo 1 -nf`) + resident local `whisper-server` |
| Host typing broke inside a Tart VM | `VZVirtualMachineView` ignores `CGEvent` Unicode strings, and raw keycodes collide with held `Right ⌘` | One-way host→VM TCP bridge (`192.168.64.1:8783`) to native guest Unicode injection |

## License

MIT. Use it, fork it, make it yours.
