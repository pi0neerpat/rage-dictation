<p align="center">
  <img src="docs/hero.svg" alt="Best Dictation: hold right Command, speak, release, and the text is typed at your cursor" width="100%">
</p>

<h1 align="center">Best Dictation</h1>

<p align="center">
  <b>Hold a key, talk, let go. Your words appear wherever the cursor is.</b><br>
  A free, open-source push-to-talk dictation tool for macOS, powered by whisper.cpp.
</p>

<p align="center">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-Hammerspoon-1f2937">
  <img alt="Swift" src="https://img.shields.io/badge/recorder-Swift%20%2B%20AudioQueue-f05138">
  <img alt="whisper.cpp" src="https://img.shields.io/badge/engine-whisper.cpp-4b5563">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-16a34a">
</p>

---

I wanted dictation that gets out of the way: one key, no app window, no subscription, and no sending my voice to
someone else's cloud. So I built it for myself. It's small, it works the way I use my computer every day, and it's
here in case it's useful to you too.

## What it does

- **Hold right ⌘ to talk, release to type.** The transcript is typed at the cursor in any app: editor, browser,
  chat, terminal.
- **Always copied to the clipboard as well,** so nothing is lost if focus wasn't in a text field.
- **A live waveform pill** at the bottom of the screen shows the mic is really picking you up, then switches to
  "Transcribing…", then disappears when the text lands.
- **Menu bar model picker** to trade speed for accuracy (`base.en` by default, up to `large-v3-turbo`).
- **Only the words you said.** Whisper's `[BLANK_AUDIO]`, `(laughs)`, `*breathes*`, `♪ lyrics ♪` and speaker
  dashes are stripped.

## How fast

Measured on real recordings of my voice. Times are for the transcription step after you release the key.

| | Result |
|---|---|
| Key press → first waveform bar | **240–350 ms** |
| Mic sample → bar on screen | **~40 ms** (24 ms audio buffer + ~2 ms IPC + one frame) |
| 15 s of speech, `base.en` | **~2–5 s** |
| 72 s of speech, `base.en` | **6.5 s** (vs 20–22 s on `large-v3-turbo`) |

## How it works

```mermaid
flowchart LR
    K["right ⌘ held<br/>(Hammerspoon eventtap)"] --> R["record-mic<br/>Swift · AudioQueue · 512-frame buffers"]
    R -- "RMS levels over stdout<br/>~94 per second" --> O["Overlay pill<br/>noise gate + fast attack"]
    R -- "mic.caf" --> T["host-transcribe.py"]
    T -- "16 kHz WAV + job" --> W[("whisper.cpp<br/>on a GPU host")]
    W -- text --> F["Non-speech filter"]
    F --> C["Clipboard + keystrokes<br/>at the cursor"]
```

| File | Role |
|---|---|
| `hammerspoon-dictate.lua` | Hotkey, state machine (idle → starting → recording → stopping), overlay, menu bar, 180 s watchdog |
| `record-mic.swift` | Low-latency mic capture with AudioQueue, streams RMS levels for the waveform |
| `dictate.sh` | `record` / `stop` / `models` / `model [name]` / `last`, with a lock so takes can't overlap |
| `host-transcribe.py` | Ships the take to whisper, polls at 0.1 s, filters non-speech text |
| `install-hammerspoon.sh` | Builds the recorder and installs a frozen copy, so editing the repo can't break the running tool |
| `selfcheck.sh`, `test-waveform.lua`, `measure-waveform.sh` | End-to-end check, waveform unit test, per-stage latency measurement |

### A note on the engine

**In my setup, whisper runs on a different machine.** I work inside a macOS VM, which is far too slow for speech
recognition (minutes per take), so the VM only records and sends each take to whisper.cpp on the host Mac's GPU
through a small authenticated job server. That part lives in my homelab, not in this repo.

To run it on your own Mac, point `transcribe()` in `host-transcribe.py` at a local
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) instead, for example
`whisper-cli -m ggml-base.en.bin -f take.wav -otxt -nt -bs 1 -bo 1 -nf`. The recorder, overlay, hotkey and filter
don't depend on where whisper runs.

## Setup

Requirements: macOS, [Hammerspoon](https://www.hammerspoon.org) (with Accessibility permission), Xcode command
line tools (`swiftc`), `ffmpeg`, and a whisper.cpp backend (see above).

```bash
git clone https://github.com/pi0neerpat/best-dictation.git
cd best-dictation
./install-hammerspoon.sh      # builds the recorder, installs into ~/.hammerspoon
./selfcheck.sh                # filter test + a real transcription
```

Then reload Hammerspoon, click into any text field, and hold right ⌘.

## Built with AI agents

This was built in an afternoon by directing coding agents. I acted as the product owner and supervisor, not the
typist. The process is the part I'm proudest of:

1. **Spec first.** Every change started as a short written spec. The full history is in
   [`docs/development-log.md`](docs/development-log.md): v1 to v9, each section added after I used the previous
   build and found something wrong.
2. **One agent per bounded chunk.** Implementation went to Codex agents, each with a narrow brief, explicit
   constraints ("never touch the other voice tool", "never print the token") and acceptance checks to run.
3. **Verified in the real app, not just in tests.** "Done" meant a synthesized hotkey press in the running app,
   screenshots of the overlay mid-take, and the text checked on the clipboard. Mocks weren't enough.
4. **Measure, then fix.** When something felt slow, the agents had to produce numbers before changing code.

What that looked like in practice: the bugs were found by measuring, not by guessing.

| Symptom | Root cause found | Fix |
|---|---|---|
| Long takes lost their last sentences | ffmpeg's macOS mic input overwrote unread audio: 498 dropped frames, exactly the missing 5.3 s | Replaced it with a native Swift recorder |
| Waveform looked like two interleaved waveforms | Overlay drew 20 bars/s, recorder sent 10 levels/s, so every other bar was empty | Advance bars only on real data |
| Waveform lagged behind my voice | `AVAudioEngine` ignored the requested buffer size and delivered 100 ms chunks | AudioQueue with 512-frame buffers: 94 callbacks/s |
| Waveform started late | Creating an `AVAudioEngine` just to read the sample rate cost ~350 ms per press | One CoreAudio property read: press-to-bar dropped from up to 1.2 s to ~0.3 s |
| Transcripts were slow | Beam search plus a client polling every 2 s, on a large model | `base.en` + greedy decoding + 0.1 s polling: 72 s of audio in 6.5 s instead of 21 s |
| "Metal should be faster" | Inside the VM, the virtual GPU was 2× *slower* than the CPU | Moved whisper to the host's real GPU |

## License

MIT. Use it, fork it, make it yours.
