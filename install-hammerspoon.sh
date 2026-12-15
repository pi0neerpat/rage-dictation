#!/bin/bash
set -eu
config=$HOME/.hammerspoon
dir=${DICTATE_DIR:-$HOME/.local/share/dictate}
live=$dir/live
source_dir=$(dirname "$0")
mkdir -p "$config" "$live"
build=$(mktemp -d "$live/build.XXXXXX")
trap 'rm -rf "$build"' EXIT
swiftc -module-cache-path "$live/swift-cache" -O "$source_dir/record-mic.swift" -o "$build/record-mic"
cp "$source_dir/dictate.sh" "$source_dir/record-mic.swift" "$source_dir/host-transcribe.py" "$live/"
mv -f "$build/record-mic" "$live/record-mic"
if [[ -d "$dir/server" ]]; then touch "$dir/server/stop"; fi
# Fast models are staged in VMShare for the HOST's whisper to load. Never run whisper in the VM.
models="/Volumes/My Shared Files/VMShare/.dictate/models"
mkdir -p "$models"
for m in ggml-base.en ggml-tiny.en; do
  [[ -s "$models/$m.bin" ]] || { curl -fL -o "$models/$m.bin.part" "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$m.bin" && mv -f "$models/$m.bin.part" "$models/$m.bin"; }
done
cp "$source_dir/hammerspoon-dictate.lua" "$config/dictate.lua"
touch "$config/init.lua"
if ! grep -Eq "^[[:space:]]*require[[:space:]]*\\([[:space:]]*['\"]dictate['\"][[:space:]]*\\)" "$config/init.lua"; then
  printf '\nrequire("dictate")\n' >>"$config/init.lua"
fi
