<p align="center">
  <img src="docs/icon.png" alt="Best Dictation rocket microphone" width="144">
</p>

<p align="center">
  <img src="docs/hero.svg" alt="Best Dictation: hold right Command, speak, release, and the text is typed at your cursor" width="100%">
</p>

<h1 align="center">Best Dictation</h1>

<p align="center">
  <b>Hold a key, talk, let go. Your words appear wherever the cursor is.</b><br>
  A free, open-source push-to-talk dictation tool for macOS, powered by whisper.cpp.
</p>

<p align="center">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-13%2B-1f2937">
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
- **Menu bar model picker** to trade speed for accuracy. The menu also lets you toggle streaming, which starts
  transcribing during pauses while you hold right ⌘.
- **Only the words you said.** Whisper's `[BLANK_AUDIO]`, `(laughs)`, `*breathes*`, `♪ lyrics ♪` and speaker
  dashes are stripped.

## Install

Best Dictation runs on macOS 13 or later. With Xcode Command Line Tools and
[Homebrew](https://brew.sh/) available, download this repository and run the installer.

```bash
git clone https://github.com/pi0neerpat/best-dictation.git
cd best-dictation
./install.sh
```

The installer reuses whisper.cpp if installed, downloads and verifies the default model, and
installs **BestDictation.app** in **~/Applications**. It uses a prebuilt bundle beside the
installer when present and otherwise builds and ad-hoc signs the app with Swift. If you're
upgrading from the Hammerspoon version, the installer offers to remove its old standalone
`require("best-dictation")` line. Reload any Hammerspoon config you change to release the old
shortcut.

On first launch, grant Best Dictation **Microphone** access for voice capture and
**Accessibility** access for the Right Command shortcut and typing at the cursor. Both are
under **System Settings → Privacy & Security**. Quit and reopen the app after granting
Accessibility. macOS requires you to re-grant it after rebuilding an ad-hoc signed app.

Click into a text field, then hold **Right Command** on its own and speak. Release to
finish. The menu bar rocket opens the Streaming, Backend, Model, Last latency, Open at
Login, and Quit controls.

<p>
  <img src="docs/icon-previews/menubar-2x-light.png" alt="Rocket microphone in a light menu bar">
  <img src="docs/icon-previews/menubar-2x-dark.png" alt="Rocket microphone in a dark menu bar">
</p>

### Models and backends

**Local is the default.** The app transcribes on your Mac with a whisper.cpp server bound to
localhost when `whisper-server` is available. It can also use `whisper-cli` directly. The installer
places `ggml-base.en.bin` in `~/.local/share/best-dictation/models/`. Add compatible
`ggml-*.bin` files from the [whisper.cpp model repository](https://huggingface.co/ggerganov/whisper.cpp/tree/main)
to that directory to make them available in the menu. In Streaming mode, the app starts
transcribing segments as you speak and delivers them in order.

| Model | Trade-off |
|---|---|
| `ggml-tiny.en` | Fastest English model |
| `ggml-base.en` | Default balance of speed and accuracy for English |
| `ggml-small.en` | More accurate English model, with more memory and compute |
| `ggml-large-v3-turbo-q5_0` | Quantized multilingual model, with higher memory and compute needs than base |

**Remote is opt-in.** I use it from a macOS VM to send takes to my host Mac's GPU. It
requires the host-media Whisper job API, usually on port 8781, and the VMShare mount at
`/Volumes/My Shared Files/VMShare`. The app reads the `whisper_url` and `token` keys from the
existing `.host-media/client.json` on that share and stages recordings in `.dictate/`.
Models staged under `.dictate/models/` can be used by the host. Select **Remote** in
the Backend menu to use this setup.

### Check a recording from Terminal

The bundle's executable can transcribe a WAV without starting the menu bar app or
requesting microphone or Accessibility permissions. Add `--stream` to run the segmenter
over the file before transcription.

```bash
~/Applications/BestDictation.app/Contents/MacOS/BestDictation --transcribe sample.wav --stream
```

Run `swift test` from the source directory to check pause detection, long speech cuts,
and transcript cleanup.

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
