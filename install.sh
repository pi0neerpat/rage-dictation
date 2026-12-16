#!/bin/bash
set -eu

if [[ $(uname -s) != Darwin ]]; then
  echo "Best Dictation requires macOS." >&2
  exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Install the Swift and Python tools with: xcode-select --install" >&2
  exit 1
fi

export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
need_brew() {
  if ! command -v brew >/dev/null; then
    echo 'Install Homebrew with: /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"' >&2
    exit 1
  fi
}

if ! command -v whisper-cli >/dev/null && ! command -v whisper-server >/dev/null; then
  need_brew
  brew install whisper-cpp
fi
if [[ ! -d /Applications/Hammerspoon.app && ! -d "$HOME/Applications/Hammerspoon.app" ]]; then
  need_brew
  brew install --cask hammerspoon
fi

source_dir=$(cd -- "$(dirname "$0")" && pwd)
dir=${DICTATE_DIR:-$HOME/.local/share/best-dictation}
live=$dir/live
config=$HOME/.hammerspoon
models=$dir/models
model=$models/ggml-base.en.bin
sha=a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002
mkdir -p "$models" "$live" "$config"
build=$(mktemp -d "$dir/install.XXXXXX")
trap 'rm -rf "$build"' EXIT

verified_model() {
  [[ -f $1 ]] && printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c - >/dev/null
}
if ! verified_model "$model"; then
  curl -fLsS --retry 2 -o "$build/ggml-base.en.bin" \
    https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
  if ! verified_model "$build/ggml-base.en.bin"; then
    echo "The downloaded Whisper model failed SHA-256 verification." >&2
    exit 1
  fi
  mv -f "$build/ggml-base.en.bin" "$model"
fi

swiftc -module-cache-path "$build/swift-cache" -O "$source_dir/record-mic.swift" -o "$build/record-mic"
cp "$source_dir/dictate.sh" "$source_dir/host-transcribe.py" "$build/"
cp "$source_dir/docs/menubar-template.tiff" "$build/"
printf '%s\n' "$PATH" >"$build/tool-path"
for file in record-mic dictate.sh host-transcribe.py menubar-template.tiff; do
  mv -f "$build/$file" "$live/$file"
done
mv -f "$build/tool-path" "$dir/tool-path"

cp "$source_dir/hammerspoon-dictate.lua" "$build/best-dictation.lua"
mv -f "$build/best-dictation.lua" "$config/best-dictation.lua"
touch "$config/init.lua"
if ! grep -Eq "^[[:space:]]*require[[:space:]]*\\([[:space:]]*['\"]best-dictation['\"][[:space:]]*\\)" "$config/init.lua"; then
  printf '\nrequire("best-dictation")\n' >>"$config/init.lua"
fi

echo "In System Settings → Privacy & Security, allow Hammerspoon under Microphone and Accessibility."
echo "Open Hammerspoon or reload its config, then hold right Command to dictate."
