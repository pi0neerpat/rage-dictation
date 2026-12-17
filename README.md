# Rage Dictation

Get your thoughts into the AI prompt. Now.

![Hold a key to dictate into the AI prompt.](docs/rage-hero.png)

- **One key.** Hold Right ⌘, talk, let go. Your words land at the cursor. With streaming on, they land during pauses.
- **Set up once.** Download the model and grant mic and Accessibility access.
- **Free and local.** Runs on your Mac. No account. Works offline after setup.
- **See it listening.** A live waveform moves with your voice.

## Install

Rage Dictation runs on macOS 13 or later. With Xcode Command Line Tools and
[Homebrew](https://brew.sh/) available, download this repository and run the installer.

```bash
git clone https://github.com/pi0neerpat/rage-dictation.git
cd rage-dictation
./install.sh
```

The installer reuses whisper.cpp if installed, downloads and verifies the default model, and
installs **RageDictation.app** in **~/Applications**. It uses a prebuilt bundle beside the
installer when present and otherwise builds and ad-hoc signs the app with Swift. If you're
upgrading from the Hammerspoon version, the installer offers to remove its old standalone
`require("best-dictation")` line. Reload any Hammerspoon config you change to release the old
shortcut.

Quit the native Best Dictation app before upgrading. The installer imports its models and
dictation settings, keeps any existing Rage Dictation settings, and removes the old app.
Grant macOS permissions for Rage Dictation and turn on **Open at Login** if you used it before.

On first launch, grant Rage Dictation **Microphone** access for voice capture and
**Accessibility** access for the Right Command shortcut and typing at the cursor. Both are
under **System Settings → Privacy & Security**. Quit and reopen the app after granting
Accessibility. macOS requires you to re-grant it after rebuilding an ad-hoc signed app.

Click into a text field, then hold **Right Command** on its own and speak. Release to
finish. The full transcript is also copied to your clipboard. Click the menu bar icon to
change the backend or model, toggle streaming or Open at Login, check latency, or quit.

### Models and backends

**Local is the default.** The app transcribes on your Mac with a whisper.cpp server bound to
localhost when `whisper-server` is available. It can also use `whisper-cli` directly. The installer
places `ggml-base.en.bin` in `~/.local/share/rage-dictation/models/`. Add compatible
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

### Dictating from the host into a Tart macOS VM

If you run Rage Dictation on your host Mac and want live-streaming dictation inside a Tart macOS VM window without sending raw HID keycodes across `VZVirtualMachineView`, enable **VM Bridge (Tart)** in the host menu bar and install the lightweight guest receiver inside the VM:

```bash
./install.sh --vm-receiver
```

The host binds strictly to the VM bridge address (`192.168.64.1:8783`) and streams UTF-8 text chunks only while the Tart VM window is frontmost. Inside the VM, `RageDictation --vm-receiver` runs as a LaunchAgent (`com.pi0neerpat.rage-dictation.vm-receiver`), connects outbound to the host, and injects Unicode text natively via `CGEvent`. Grant Accessibility access to `~/Applications/RageDictation.app` inside the VM (re-grant after rebuilds). If the receiver is disconnected, transcripts are still copied to the clipboard for manual paste (`⌘V`).

### Check a recording from Terminal

The bundle's executable can transcribe a WAV without starting the menu bar app or
requesting microphone or Accessibility permissions. Add `--stream` to run the segmenter
over the file before transcription.

```bash
~/Applications/RageDictation.app/Contents/MacOS/RageDictation --transcribe sample.wav --stream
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
