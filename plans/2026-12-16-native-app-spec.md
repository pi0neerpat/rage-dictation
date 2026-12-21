# Best Dictation: self-contained native macOS app (no Hammerspoon)

Date: 2026-12-16. Follows plans/2026-12-16-local-whisper-app-spec.md (local whisper, installer, icon).

## Goal
Best Dictation is one `BestDictation.app`. The only outside pieces are whisper.cpp and the model,
both fetched by `install.sh`. No Hammerspoon, no Python, no other apps for the user to install.

## Requirements
1. Native Swift app (SwiftPM, AppKit, no third-party packages), LSUIElement menubar app:
   - NSStatusItem with the new template icon; menu: Streaming toggle, model picker, backend
     (local/remote), Last (latency), Open at Login (SMAppService), Quit. Settings in UserDefaults.
   - Hold Right-Command to talk (CGEventTap or NSEvent global flagsChanged monitor, same behaviour
     as the Lua: right-cmd alone, ignore when combined with other keys).
   - Waveform pill overlay (non-activating NSPanel, bottom-centre) with the same look/feel as the Lua.
   - Mic capture in-process (reuse record-mic.swift logic: AudioQueue, 512-frame RMS).
   - Port the segmenter + filters from host-transcribe.py to Swift (400 ms quiet cut, ~9 s low-energy
     cut, ordered submission, non-speech tag stripping). Same behaviour, checked by a small test.
   - Backends: local whisper.cpp (resident `whisper-server` on 127.0.0.1 managed by the app, or
     `whisper-cli` per segment, whichever is faster) and remote host-media (existing job API).
   - Output: type at cursor (paste via pasteboard + Cmd-V, restoring the previous clipboard, or
     CGEvent unicode typing; match the current Lua behaviour) and copy the whole take to clipboard.
   - Prompts for Microphone and Accessibility with a clear first-run message.
2. Full-colour icon as AppIcon (.icns) in the bundle.
3. `install.sh`: whisper.cpp (reuse existing or `brew install whisper-cpp`), model download, builds
   the app (`swift build -c release`, assemble .app, ad-hoc codesign) or uses a prebuilt one if
   present, installs to ~/Applications, launches it. Remove Hammerspoon steps; offer to remove an old
   Best Dictation Hammerspoon require line if it finds one (only lines it owns).
4. Delete the Lua, Python and shell runtime pieces that the app replaces. Keep one selfcheck.
5. A headless check mode, e.g. `BestDictation.app/Contents/MacOS/BestDictation --transcribe x.wav
   [--stream]`, that runs the real segmenter + backend and prints the text.
6. README updated: download/install, permissions, backends, models. Note: ad-hoc signed builds need
   Accessibility re-granted after a rebuild.

## Constraints
- Same as the previous spec: never touch the live install (~/.local/share/dictate, ~/.hammerspoon,
  running Hammerspoon, ~/Projects/homelab). The live tool owns Right-Command on this VM: do not run
  the new app with its hotkey active here; give it a `--no-hotkey` or test env flag for launch checks.
- At most two real whisper transcriptions on this VM in total (use --transcribe with a short clip).
- Commit to this repo only, push to `origin` (forgejo) only.

## Acceptance
- `swift build` clean; segmenter/filter tests pass.
- `--transcribe` on a short clip with the local backend returns the expected text.
- App launches (with hotkey disabled), status item appears: screenshot saved to docs/.
- install.sh dry-run in a temp HOME passes twice (idempotent).

## Icon fixes (from review of e4c7258)
- docs/icon.png and best-dictation.icns were rendered with gradients dropped (mic body and background
  came out solid black). Re-render from docs/icons/best-dictation.svg with a renderer that supports
  gradients (`qlmanage -t -s 1024` renders it correctly, or draw with CoreGraphics), rebuild the .icns
  at all sizes, and view the PNG to confirm before committing.
- Give it more spunk: bigger, brighter thruster flame with a motion trail; keep the rocket fins and stars.
- Menubar dark preview showed a black glyph on dark. A template image must render white on dark
  menubars: regenerate previews with the template tinted correctly and check it.
