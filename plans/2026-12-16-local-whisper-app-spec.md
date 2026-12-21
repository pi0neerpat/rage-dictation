# Best Dictation: local whisper by default, one-command install, new icon

Date: 2026-12-16. Repo: ~/Projects/best-dictation (deliverable). Live dev copy: ~/Projects/homelab/dictate.

## Goal
Ship Best Dictation as something a stranger can install on their own Mac and use. Whisper runs on the
same machine by default. The remote host-media backend stays available as an opt-in.

## Requirements
1. Sync first: bring the newest code from ~/Projects/homelab/dictate (live streaming, commit 5b0d8ec,
   2026-12-16) into best-dictation. Keep best-dictation's README voice, LICENSE, docs/.
2. Backends: `local` (default) and `remote` (current host-media :8781 job API, for the author's VM).
   Chosen by a config file (e.g. `~/.config/best-dictation/config` or `~/.local/share/<app>/backend`).
   Local backend runs whisper.cpp (`whisper-cli`, or a resident `whisper-server` on localhost if that
   is clearly faster for streaming segments) with the same greedy flags (`-bs 1 -bo 1 -nf`), same
   segmenter, same non-speech tag stripping. Streaming and non-streaming both work locally.
3. Installer `./install.sh` (one command): checks macOS; uses existing whisper.cpp if found on PATH
   (`whisper-cli`, `whisper-server`), else `brew install whisper-cpp` (if brew missing, print the
   one-line fix and stop). Downloads `ggml-base.en.bin` (default) from the official
   huggingface ggerganov/whisper.cpp URL into the app's models dir, verifies size/sha, skips if present.
   Installs Hammerspoon via `brew install --cask hammerspoon` if missing, builds the Swift recorder,
   installs the Lua into ~/.hammerspoon (idempotent require line), and tells the user which macOS
   permissions to grant (Microphone, Accessibility). Re-runnable safely.
4. Model picker in the menu lists locally installed models (local) or host models (remote).
5. New icon: menubar template icon (monochrome, crisp at 18pt @1x/@2x) plus a full-colour app/README
   icon (1024 PNG + .icns + SVG source). Not a generic mic. Style reference:
   ~/Projects/Scribular/notes-assistant-electron/build/icon.png (spaceship-ish). Brief: "the best
   microphone ever" - e.g. a mic with rocket fins / thruster flame / lightning / sparkle, bold and fun.
   The template icon must still read at menubar size. Show it in README.
6. README: install = `git clone … && ./install.sh`; document backend switch; keep the model table.

## Constraints
- Do NOT touch the live install: ~/.local/share/dictate/, ~/.hammerspoon, the running Hammerspoon,
  ~/Projects/homelab. Do not run install.sh for real on this VM. Test the installer with a temp HOME
  / dry-run flag, with brew + downloads stubbed.
- Whisper on this VM is very slow. Run AT MOST two real local transcriptions in total (one short
  non-streaming clip with ggml-base.en or tiny.en, optionally one short stream). Model downloads go
  under a temp dir, delete them afterwards. Everything else: fast unit/filter checks.
- Keep the code small. No new dependencies beyond whisper.cpp, Hammerspoon, Swift toolchain, python3 stdlib.
- Commit only this repo's files; push to `origin` (forgejo). Never push to the `github` remote.

## Acceptance
- `./selfcheck.sh --filter-only` passes; installer dry-run in temp HOME passes (idempotent on 2nd run).
- One real local transcription on the VM returns the expected text.
- Icon PNG previews rendered to docs/ (menubar icon at 1x/2x on light and dark backgrounds).
