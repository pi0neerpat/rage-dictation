# Development log: the spec the agents built from

This is the working spec I handed to coding agents, kept verbatim. Each `vN` section was appended after I used the previous build and found something wrong. It references my homelab (an alto voice agent, a T480s server, the host-media service), which is not part of this repo.

---

# Dictation hotkey (prototype): local speech-to-text typed at the cursor

## Goal
Hold Right-Command, speak, release, and the transcript is typed wherever the cursor is. Everything runs on this Mac. Nothing touches alto, Hermes, ssh, or the T480s.

## Constraints
- Do not modify anything under `alto-ptt/` or `alto-glue/`. The alto hotkey stays exactly as it is.
- New, self-contained folder `dictate/`:
  - `dictate/dictate.sh record|stop`, with its own state dir `${DICTATE_DIR:-$HOME/.local/share/dictate}` (its own WAV and PID files).
  - `record`: `ffmpeg -f avfoundation -i ":default" -ar 16000 -ac 1` in the background, as `alto-ptt/alto-ptt.sh:48-49` does.
  - `stop`: SIGINT ffmpeg, wait for it to exit, then transcribe by calling the existing local transcriber `~/Projects/homelab/alto-ptt/alto-ptt.sh stt <wav>`. That command is local whisper only (127.0.0.1:8178, whisper-cli fallback) and makes no alto call. Print the trimmed text to stdout. Print nothing for blank output or `[BLANK_AUDIO]`.
  - `dictate/hammerspoon-dictate.lua`: its own `flagsChanged` eventtap global `dictateTap`, right command = keyCode 54. Press runs `dictate.sh record`. Release runs `dictate.sh stop` with an `hs.task` callback that calls `hs.eventtap.keyStrokes(text)` when the text is non-empty. Never swallow the key.
  - `dictate/install-hammerspoon.sh`: copy the Lua file to `~/.hammerspoon/dictate.lua` and add `require("dictate")` to `~/.hammerspoon/init.lua` if it isn't there, like `alto-ptt/install-hammerspoon.sh`.
  - `dictate/selfcheck.sh`: synthesize a sample with `say` and convert it to 16 kHz WAV, run the transcription path on it, and assert the expected words come back.

## Out of scope
Configurable key, clipboard paste, streaming text.

## v2: on-screen overlay (2026-12-14)
- An `hs.canvas` pill at the bottom center of the main screen, about 80 px above the bottom edge. Rounded dark translucent background. It ignores the mouse, never takes focus, and shows on every Space.
- **Recording:** a live waveform, a row of about 24 bars driven by the real mic level, so a dead mic shows flat bars.
  - Level source: ffmpeg in `dictate.sh record` adds a second branch. Use `-filter_complex asplit`, keep the WAV output unchanged, and add `astats=metadata=1:reset=1` plus `ametadata=print:key=lavfi.astats.Overall.RMS_level:file=$dir/level.log` on the other branch (or an equivalent tested ffmpeg approach). Delete `level.log` at the start of each recording.
  - Lua polls about every 50 ms with an `hs.timer`. It reads only the file's last ~256 bytes (seek from the end), maps dB (-60..0) to bar height, and scrolls the bars.
- **Transcribing:** after release, the bars are replaced by the text "Transcribing…".
- **Hide** right after `keyStrokes` runs. Also hide on an empty transcript or an error. Never leave it stuck on screen.
- Accept: `dictate/selfcheck.sh` still passes, and a new check shows `level.log` gains numeric RMS lines during a 1 s `record`/`stop`.

## v3: long-recording bug + menu bar model picker (2026-12-14)

### Bug: long dictation cut off after ~3-4 sentences
Evidence from Patrick's last take, kept in `~/.local/share/dictate/`: `level.log` runs to `pts_time:35.84`, but `rec.wav` is only 30.54 s (977316 bytes). Re-transcribing that WAV gives 110 words in 18 s (`alto-ptt/timing.log`). So about 5 s of audio never reached the WAV, and the typed text may have been cut too. Copy these files to a scratch dir under `dictate/.debug/` (gitignored) before testing, so they aren't overwritten.
Find the root cause and fix it. Suspects:
- `stop` gives ffmpeg 5 s after SIGINT, then sends TERM, which can truncate the WAV.
- asplit/anullsink buffering keeps the WAV branch behind the levels branch.
- avfoundation stops the capture.
- `hs.eventtap.keyStrokes` drops long text.
- `hs.task` output is cut short.
Prove it with a long test (a `say`-generated 60-90 s file fed through ffmpeg in place of the mic, plus one live 45 s capture) that shows the WAV duration ≈ the hold time and the full transcript typed. If keyStrokes is the problem, typing in chunks is fine. Clipboard paste is still out.

### Menu bar model picker
- Dictation stops depending on alto: it runs its own `whisper-server` on 127.0.0.1:8179, started lazily by `dictate.sh` with the selected model. Use Metal (no `-ng`) unless testing shows Metal breaks. Shut it down after it has been idle for a while, like `alto-ptt/whisper-resident.sh`. Its models live in `~/.local/share/dictate/models/`. You may reuse `~/.local/share/alto-ptt/ggml-small.en.bin` by symlink or path, but never modify alto's files or its server on :8178.
- `hs.menubar` item (a small mic glyph). The menu lists models with a checkmark on the selected one and the file size, plus each one not yet downloaded with "Download (NNN MB)". Offer at least: `ggml-base.en`, `ggml-small.en`, `ggml-large-v3-turbo-q5_0`, `ggml-large-v3-turbo`. Download from `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/<name>.bin` with `curl -fL` into a `.part` file, then rename it into place. While downloading, show progress in the menu title or the item. Notify on success or failure.
- Selecting a model saves the choice to `~/.local/share/dictate/model` and restarts the :8179 server. The next dictation uses the new model.
- `dictate.sh` grows only what it needs: `model [name]`, `download <name>`, and the server start. Keep `alto-ptt.sh` unused, or only as a fallback.
- Add to the selfcheck: transcription through :8179 with the selected model. Add an assert that WAV duration ≈ input duration for a long synthesized input.

## v4: polish fixes (2026-12-14, from Patrick's live test)
1. **Waveform has empty gaps between bars**, as if two waveforms were interleaved. Since v3, levels come from `record-mic.swift:28-29` and not from ffmpeg astats, so the line rate has changed. Likely cause: the Lua polls every 50 ms, but the AVAudioEngine tap delivers less often (a large buffer). Polls with no new line push an empty or zero bar. Fix: only advance the bars when a new reading arrives (or hold the last value), and/or make the tap buffer about 1024 frames. Bars must look continuous.
2. **Newlines in the typed text.** Patrick doesn't speak them. Whisper-server output has a line per segment, and v1 relied on alto's `clean()` (`alto-ptt/alto-ptt.sh:18`, `tr '\n' ' '`), which `dictate.sh` no longer goes through. Join segments with single spaces, collapse runs of whitespace, and trim. Add a selfcheck assert that the output has no newline.
3. **Transcription is slower than before.** Measure, don't guess: time a cold start versus a warm request on :8179 (Metal) for the same ~25 s WAV, and compare with `-ng` and with alto's :8178. Likely factors: the lazy server start and model load on the first press after idle, and Metal init/compile. Fix what the numbers show. Options: keep the server warm longer, start it at Hammerspoon load, or default to whichever of CPU/Metal is faster on this Mac. Report the numbers.

## v5: transcribe on the host, always copy to clipboard (2026-12-14)
This Mac is an Apple M2 **VM** (6 vCPU, load ~40), so whisper in the VM is unusable: 2.5 min for 34 s of audio. Patrick: the host runs whisper, not the VM.
- **Transcription goes through host-media** (`/Volumes/My Shared Files/VMShare/host-media`, README there). Client: `~/.local/bin/host-whisper` / `vm/hm_client.py`. Config and token: `VMShare/.host-media/client.json` (whisper on `http://192.168.64.1:8781`). Never print or log the token. Input files must live under VMShare. Write the WAV to `VMShare/.dictate/` (create it), and delete it after the job.
  - Measured from the VM on Patrick's 30.5 s take: `ggml-small.en.bin` 23-61 s, `ggml-large-v3-turbo-q5_0.bin` 21 s with much better punctuation. Default to `large-v3-turbo-q5_0`.
  - Call: `host-whisper -m <model> -f <wav> -otxt -nt`. It writes `<wav>.txt`. Or call hm_client directly if it's simpler and faster. Check `hm_client.py` for poll delays that add latency, but do not edit host-media.
- **Remove the VM-local whisper server on :8179** and its idle/Metal logic. Remove model downloads from the menu (the VM can't install on the host). The menu lists the host's models instead: use `GET /info` or the README's `models` list if available, otherwise a fixed list of the two models above. The checkmark marks the selected one, still saved in `~/.local/share/dictate/model`. Add a menu line with the last transcription time ("Last: 21.0 s").
- **Clipboard:** always copy the final transcript to the clipboard (`hs.pasteboard.setContents`) before typing it, even when typing works. If the text is empty, leave the clipboard alone.
- **Filter whisper non-speech tags:** drop `[BLANK_AUDIO]`, `[no audio]`, `[INAUDIBLE]`, `(silence)` and any other bracketed or parenthesized whole-segment tag. Keep joining segments with single spaces.
- **No compiling on the hotkey path:** `install-hammerspoon.sh` compiles `record-mic.swift` into `~/.local/share/dictate/live/record-mic`. `dictate.sh record` uses that prebuilt binary and fails fast with a clear error if it's missing. It never runs swiftc. (Today, a reinstall makes the source newer than the binary, so the next press compiled for 23 s+ and hung.)
- **Overlay watchdog:** if transcription runs longer than 180 s, kill the task, hide the overlay and show `hs.notify` "Dictation timed out". The overlay can never stay stuck.
- **Investigate:** a 2 s CLI `record`/`stop` produced a 34.5 s WAV. Find out why (a stale capture dir? the recorder starting late?) and fix it.
- Selfcheck: a synthesized sample goes through the host path and comes back as the expected text, with no newline, and with a tag-filter unit check.

## v6: waveform feel (2026-12-14, Patrick live test)
The bars look jittery and flat: background noise keeps them half-height in silence, and speech doesn't stand out. Display-only change, in `hammerspoon-dictate.lua`. Do not change the recorded audio.
- **Noise gate with an adaptive floor:** track the room's noise floor (e.g. a slow-rising minimum of recent RMS dB). Anything within ~6 dB of the floor draws as a tiny resting bar (about 2 px). Silence must look clearly flat.
- **Expand the range:** map (floor+6 dB .. about -15 dB) onto the full bar height with a curve (e.g. squared), so speech peaks are tall and quiet speech is clearly shorter.
- **Smoothing:** fast attack (~50 ms) and slower release (~150-200 ms) on the level, so bars don't flicker frame to frame.
- Test with recorded level logs: one of room noise only (e.g. the start of `dictate/.debug/level.log`, or a synthesized constant -45 dB) shows bars at rest height, and speech shows a wide spread. A mocked Lua test is fine.

## v7: waveform latency (2026-12-14, Patrick: "it lags, needs real-time fidelity")
Measure each stage before changing anything, and report the numbers:
1. The recorder's level cadence and buffer size. `record-mic.swift` currently emits about 10 readings/s, which suggests ~100 ms tap buffers. Try a smaller tap `bufferSize` (e.g. 512-1024 frames) and/or set the input device's `kAudioDevicePropertyBufferFrameSize`. If macOS ignores the request, split each buffer into ~20 ms chunks and emit each chunk's RMS (latest last). Flush stdout every line.
2. Lua polling: 50 ms now. Go to ~16-33 ms (an `hs.timer`), read only new bytes, and draw only the newest reading(s).
3. Smoothing: v6's 180 ms release adds visible lag. Keep the attack at ~0-30 ms and shorten the release to ~80-100 ms. The v6 gate and range stay.
4. This Mac is a VM, so virtual audio adds latency. Estimate it if possible (stamp each level line with a mach/wall time and compare to the buffer's host time) and report what can't be removed.
Target: speech onset to visible bar change under ~60 ms excluding the VM audio path. Keep the v6 waveform tests passing and add a cadence test (≥40 readings/s on a synthesized input).

## v8: real latency, natural scroll speed (2026-12-14, Patrick live test)
v7 sped up the scroll but did not cut the delay: a clap still shows up late, and the waveform now scrolls "scary fast".
1. **Decouple scroll from sampling.** Bars scroll at a fixed, calm rate, about 12-15 new bars/s, the feel from before v7. Between scroll steps, the newest bar (rightmost) updates its height on every new reading, so a sound shows up immediately without speeding the scroll.
2. **Find the real delay, then cut it.** Measure each stage of clap → bar with timestamps:
   - (a) The AudioQueue buffer's `mStartTime.mHostTime` versus `mach_absolute_time()` in the callback. That is the input pipeline latency.
   - (b) The callback writing the level.
   - (c) Lua reading it: the `hs.timer` cadence and the file read.
   - (d) Canvas redraw.
   Also log the device `kAudioDevicePropertyLatency` and `kAudioDevicePropertySafetyOffset`. If (c) dominates, drop the file poll and push levels into Hammerspoon with a stream: an `hs.task` streaming callback on the recorder's stdout, or `hs.socket`/`hs.ipc` instead of polling a file. Attack must be instant (0 ms). Keep release at ~90 ms, gate and range as v6.
3. Report the per-stage numbers before and after.
4. `test-waveform.lua` must refuse to run inside Hammerspoon: if `hs` already exists with `hs.reload`, error out before mocking anything.

## v9: speed (2026-12-14)

**Hard rule: whisper runs on the host (host-media :8781), never in the VM.** v3 ran whisper-server in the VM and
it was unusably slow. Speed comes from model and decode choices on the host, not from moving whisper.

- Default model `ggml-base.en`, staged in `VMShare/.dictate/models/` (VM downloads it, host loads it). Menu also
  offers tiny.en, small.en, large-v3-turbo-q5_0.
- Greedy decode `-bs 1 -bo 1 -nf`; own 0.1 s job poll instead of hm_client's 0.5–2 s backoff.
- Measured on a 15 s clip: turbo 12.8–13.8 s, small.en 7.7–8.9 s, base.en 3.3–4.8 s, tiny.en 4.1–4.6 s.
