#!/bin/bash
set -euo pipefail

usage() {
  echo "Usage: $0 [--dry-run | --build-app]"
  echo '  --build-app   Build a signed BestDictation.app in the source directory.'
}

case ${1:-} in
  ''|--dry-run|--build-app) ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then usage >&2; exit 2; fi
mode=${1:-}
if [[ $(uname -s) != Darwin ]]; then
  echo "Best Dictation requires macOS 13 or later." >&2
  exit 1
fi
version=$(sw_vers -productVersion)
if [[ ${version%%.*} -lt 13 ]]; then
  echo "Best Dictation requires macOS 13 or later." >&2
  exit 1
fi

export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
source_dir=$(cd -- "$(dirname "$0")" && pwd)
prebuilt=$source_dir/BestDictation.app
app=$HOME/Applications/BestDictation.app
state=${DICTATE_DIR:-$HOME/.local/share/best-dictation}
models=$state/models
model=$models/ggml-base.en.bin
sha=a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002
config=$HOME/.hammerspoon/init.lua
legacy="^[[:space:]]*require[[:space:]]*\\([[:space:]]*('best-dictation'|\"best-dictation\")[[:space:]]*\\)[[:space:]]*$"
build=
stage=
download=
cleanup() {
  if [[ -n $build ]]; then rm -rf -- "$build"; fi
  if [[ -n $download ]]; then rm -rf -- "$download"; fi
  if [[ -n $stage ]]; then
    if [[ -e $stage/previous.app && ! -e $app ]]; then
      mv -- "$stage/previous.app" "$app" || { echo "Previous app kept in $stage" >&2; return; }
    fi
    rm -rf -- "$stage"
  fi
}
trap cleanup EXIT

verified_model() {
  [[ -f $1 ]] && printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c - >/dev/null
}

build_app() {
  if ! xcode-select -p >/dev/null 2>&1; then
    echo 'Install the Swift tools with: xcode-select --install' >&2
    exit 1
  fi
  build=$(mktemp -d "${TMPDIR:-/tmp}/best-dictation-build.XXXXXX")
  local bundle=$build/BestDictation.app
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  swift build --package-path "$source_dir" -c release --product BestDictation
  local bin
  bin=$(swift build --package-path "$source_dir" -c release --show-bin-path)
  cp "$bin/BestDictation" "$bundle/Contents/MacOS/"
  cp "$source_dir/Info.plist" "$bundle/Contents/"
  cp "$source_dir/docs/best-dictation.icns" "$bundle/Contents/Resources/AppIcon.icns"
  cp "$source_dir/docs/menubar-template.tiff" "$bundle/Contents/Resources/"
  codesign --force --sign - "$bundle"
  codesign --verify --strict "$bundle"
}

has_legacy_require() {
  [[ -f $config ]] && grep -Eq "$legacy" "$config"
}

if [[ $mode == --dry-run ]]; then
  if command -v whisper-server >/dev/null || command -v whisper-cli >/dev/null; then
    echo 'Reuse installed whisper.cpp.'
  else
    echo 'Install whisper.cpp with Homebrew.'
  fi
  if verified_model "$model"; then echo "Reuse verified model at $model."
  else echo "Download and verify $model."
  fi
  if [[ -x $prebuilt/Contents/MacOS/BestDictation ]]; then echo 'Use the prebuilt app.'
  else echo 'Build and ad-hoc sign the Swift app.'
  fi
  if has_legacy_require; then echo "Offer to remove the Best Dictation require from $config."; fi
  echo "Install and launch $app."
  exit 0
fi

if [[ $mode == --build-app ]]; then
  if [[ -e $prebuilt ]]; then
    echo "Move $prebuilt before building a replacement." >&2
    exit 1
  fi
  build_app
  ditto "$build/BestDictation.app" "$prebuilt"
  echo "$prebuilt"
  exit 0
fi

if [[ -e $app || -L $app ]]; then
  bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
  if [[ -L $app || $bundle_id != com.pi0neerpat.best-dictation ]]; then
    echo "Move the existing $app before installing." >&2
    exit 1
  fi
  if pgrep -f 'BestDictation[.]app/Contents/MacOS/BestDictation' >/dev/null; then
    echo 'Quit Best Dictation before installing the update.' >&2
    exit 1
  fi
fi
if ! command -v whisper-server >/dev/null && ! command -v whisper-cli >/dev/null; then
  if ! command -v brew >/dev/null; then
    echo 'Install Homebrew with: /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"' >&2
    exit 1
  fi
  brew install whisper-cpp
fi
if ! command -v whisper-server >/dev/null && ! command -v whisper-cli >/dev/null; then
  echo 'whisper.cpp was not found. Add its bin directory to PATH.' >&2
  exit 1
fi
if ! verified_model "$model"; then
  mkdir -p "$models"
  download=$(mktemp -d "$models/download.XXXXXX")
  curl -fLsS --retry 2 -o "$download/ggml-base.en.bin" \
    https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
  if ! verified_model "$download/ggml-base.en.bin"; then
    echo 'The downloaded Whisper model failed SHA-256 verification.' >&2
    exit 1
  fi
  mv -f -- "$download/ggml-base.en.bin" "$model"
fi
for tool in whisper-server whisper-cli; do
  if path=$(type -P "$tool"); then
    path=$(cd -- "$(dirname "$path")" && pwd)/$(basename "$path")
    tool_path=$(mktemp "$state/$tool-path.XXXXXX")
    printf '%s\n' "$path" >"$tool_path"
    mv -f -- "$tool_path" "$state/$tool-path"
  fi
done

if [[ -x $prebuilt/Contents/MacOS/BestDictation ]]; then
  bundle=$prebuilt
else
  build_app
  bundle=$build/BestDictation.app
fi
mkdir -p "$HOME/Applications"
stage=$(mktemp -d "$HOME/Applications/.best-dictation.XXXXXX")
ditto "$bundle" "$stage/BestDictation.app"
codesign --verify --strict "$stage/BestDictation.app"
if [[ -e $app ]]; then mv -- "$app" "$stage/previous.app"; fi
mv -- "$stage/BestDictation.app" "$app"

if [[ -t 0 ]] && has_legacy_require; then
  read -r -p "Remove the old Best Dictation require from $config? [y/N] " answer || answer=
  if [[ $answer == [yY] || $answer == [yY][eE][sS] ]]; then
    # Keep everything except the exact standalone line written by the old installer.
    if sed -E -i '' "/$legacy/d" "$config"; then
      echo 'Reload your Hammerspoon config to release the old Right Command shortcut.'
    else
      echo "Could not update $config. Remove the old Best Dictation require manually." >&2
    fi
  fi
fi

open "$app"
