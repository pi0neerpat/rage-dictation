#!/bin/bash
set -euo pipefail

usage() {
  echo "Usage: $0 [--dry-run | --build-app | --vm-receiver]"
  echo '  --build-app     Build a signed RageDictation.app in the source directory.'
  echo '  --vm-receiver   Install RageDictation.app and LaunchAgent in a Tart VM (no Whisper).'
}

case ${1:-} in
  ''|--dry-run|--build-app|--vm-receiver) ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then usage >&2; exit 2; fi
mode=${1:-}
if [[ $(uname -s) != Darwin ]]; then
  echo "Rage Dictation requires macOS 13 or later." >&2
  exit 1
fi
version=$(sw_vers -productVersion)
if [[ ${version%%.*} -lt 13 ]]; then
  echo "Rage Dictation requires macOS 13 or later." >&2
  exit 1
fi

export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
source_dir=$(cd -- "$(dirname "$0")" && pwd)
prebuilt=$source_dir/RageDictation.app
app=$HOME/Applications/RageDictation.app
old_app=$HOME/Applications/BestDictation.app
old_state=$HOME/.local/share/best-dictation
best_preferences=$HOME/Library/Preferences/com.pi0neerpat.best-dictation.plist
rage_preferences=$HOME/Library/Preferences/com.pi0neerpat.rage-dictation.plist
new_preferences=$HOME/Library/Preferences/com.patrickgallagher.ragedictation.app.plist
state=${DICTATE_DIR:-$HOME/.local/share/rage-dictation}
models=$state/models
model_name=${MODEL:-ggml-large-v3-turbo-q5_0}
model_name=${model_name%.bin}
model=$models/$model_name.bin
case $model_name in
  ggml-large-v3-turbo-q5_0) sha=394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2 ;;
  ggml-base.en) sha=a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002 ;;
  *) sha= ;;
esac
config=$HOME/.hammerspoon/init.lua
legacy="^[[:space:]]*require[[:space:]]*\\([[:space:]]*('best-dictation'|\"best-dictation\")[[:space:]]*\\)[[:space:]]*$"
build=
stage=
preference_stage=
model_stage=
download=
cleanup() {
  if [[ -n $build ]]; then rm -rf -- "$build"; fi
  if [[ -n $download ]]; then rm -rf -- "$download"; fi
  if [[ -n $preference_stage ]]; then rm -f -- "$preference_stage"; fi
  if [[ -n $model_stage ]]; then rm -f -- "$model_stage"; fi
  if [[ -n $stage ]]; then
    if [[ -e $stage/previous.app && ! -e $app ]]; then
      mv -- "$stage/previous.app" "$app" || { echo "Previous app kept in $stage" >&2; return; }
    fi
    rm -rf -- "$stage"
  fi
}
trap cleanup EXIT

verified_model() {
  [[ -f $1 ]] || return 1
  if [[ -n $sha ]]; then
    printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c - >/dev/null
  else
    [[ -s $1 ]]
  fi
}

build_app() {
  if ! xcode-select -p >/dev/null 2>&1; then
    echo 'Install the Swift tools with: xcode-select --install' >&2
    exit 1
  fi
  build=$(mktemp -d "${TMPDIR:-/tmp}/rage-dictation-build.XXXXXX")
  local bundle=$build/RageDictation.app
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  swift build --package-path "$source_dir" -c release --product RageDictation
  swift build --package-path "$source_dir" -c release --product RageDictationIM
  local bin
  bin=$(swift build --package-path "$source_dir" -c release --show-bin-path)
  cp "$bin/RageDictation" "$bundle/Contents/MacOS/"
  if [[ -x "$bin/RageDictationIM" ]]; then
    cp "$bin/RageDictationIM" "$bundle/Contents/MacOS/"
  fi
  cp "$source_dir/Info.plist" "$bundle/Contents/"
  if [[ -d $source_dir/Resources/Assets.xcassets ]]; then
    xcrun actool --compile "$bundle/Contents/Resources" --platform macosx --minimum-deployment-target 13.0 --app-icon AppIcon --output-partial-info-plist "$build/assetcatalog_generated_info.plist" "$source_dir/Resources/Assets.xcassets" >/dev/null
  else
    cp "$source_dir/assets/rage-dictation.icns" "$bundle/Contents/Resources/AppIcon.icns"
  fi
  cp "$source_dir/assets/rage-menu-template.tiff" "$bundle/Contents/Resources/"
  local onboarding=$source_dir/Resources/Onboarding
  if [[ ! -d $onboarding ]]; then
    echo "Missing onboarding resource directory: $onboarding" >&2
    exit 1
  fi
  local image
  for image in "$onboarding"/{step1-edit,step2-plus,step3-add}.png; do
    if [[ ! -f $image ]]; then
      echo "Missing onboarding image: $image" >&2
      exit 1
    fi
  done
  mkdir -p "$bundle/Contents/Resources/Onboarding"
  cp "$onboarding"/*.png "$bundle/Contents/Resources/Onboarding/"
  codesign --force --sign - "$bundle"
  codesign --verify --strict "$bundle"
}

install_app_bundle() {
  local bundle
  if [[ -x $prebuilt/Contents/MacOS/RageDictation ]]; then
    bundle=$prebuilt
  else
    build_app
    bundle=$build/RageDictation.app
  fi
  mkdir -p "$HOME/Applications"
  stage=$(mktemp -d "$HOME/Applications/.rage-dictation.XXXXXX")
  ditto "$bundle" "$stage/RageDictation.app"
  codesign --verify --strict "$stage/RageDictation.app"
  if [[ -e $app ]]; then mv -- "$app" "$stage/previous.app"; fi
  mv -- "$stage/RageDictation.app" "$app"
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
  elif verified_model "$old_state/models/$model_name.bin"; then echo "Reuse verified old model from $old_state/models."
  else echo "Download and verify $model."
  fi
  if [[ -x $prebuilt/Contents/MacOS/RageDictation ]]; then echo 'Use the prebuilt app.'
  else echo 'Build and ad-hoc sign the Swift app.'
  fi
  if [[ -e $old_app ]]; then echo "Replace verified old app $old_app."; fi
  if [[ -d $old_state && $state == "$HOME/.local/share/rage-dictation" ]]; then
    echo "Migrate missing models from $old_state/models after installation."
  fi
  if [[ ! -f $new_preferences ]]; then
    [[ -f $rage_preferences ]] && echo "Migrate settings from $rage_preferences."
    [[ -f $best_preferences ]] && echo "Migrate settings from $best_preferences."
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
  ditto "$build/RageDictation.app" "$prebuilt"
  echo "$prebuilt"
  exit 0
fi

if [[ $mode == --vm-receiver ]]; then
  label=com.patrickgallagher.ragedictation.app.vm-receiver
  legacy_label=com.pi0neerpat.rage-dictation.vm-receiver
  plist=$HOME/Library/LaunchAgents/$label.plist
  legacy_plist=$HOME/Library/LaunchAgents/$legacy_label.plist
  log=$HOME/Library/Logs/rage-dictation-vm-receiver.log
  if [[ -e $app || -L $app ]]; then
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
    if [[ -L $app || ( $bundle_id != com.pi0neerpat.rage-dictation && $bundle_id != com.patrickgallagher.ragedictation.app ) ]]; then
      echo "Move the existing $app before installing." >&2
      exit 1
    fi
  fi
  launchctl bootout "gui/$(id -u)/$legacy_label" 2>/dev/null || true
  rm -f "$legacy_plist"
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  if pgrep -f 'RageDictation[.]app/Contents/MacOS/RageDictation' >/dev/null; then
    echo 'Quit Rage Dictation before installing the VM receiver.' >&2
    exit 1
  fi
  install_app_bundle
  mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
  cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$app/Contents/MacOS/RageDictation</string>
        <string>--vm-receiver</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$log</string>
    <key>StandardErrorPath</key>
    <string>$log</string>
</dict>
</plist>
PLIST
  for try in 1 2 3 4 5; do
    launchctl bootstrap "gui/$(id -u)" "$plist" && break
    if [[ $try -eq 5 ]]; then
      echo "Could not start $label LaunchAgent." >&2
      exit 1
    fi
    sleep 1
  done
  echo "Installed VM receiver LaunchAgent: $plist"
  echo "Log: $log"
  echo "Grant Accessibility access to $app in System Settings → Privacy & Security → Accessibility (re-grant after rebuilds)."
  exit 0
fi

if [[ -e $old_app || -L $old_app ]]; then
  old_bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$old_app/Contents/Info.plist" 2>/dev/null || true)
  if [[ -L $old_app || $old_bundle_id != com.pi0neerpat.best-dictation ]]; then
    echo "Move the existing $old_app before installing." >&2
    exit 1
  fi
  if pgrep -f 'BestDictation[.]app/Contents/MacOS/BestDictation' >/dev/null; then
    echo 'Quit Best Dictation before installing the update.' >&2
    exit 1
  fi
fi
if [[ -e "/Applications/Rage Dictation.app" ]]; then
  echo "Warning: /Applications/Rage Dictation.app exists alongside $app (duplicate bundle ID)." >&2
fi
if [[ -e $app || -L $app ]]; then
  bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
  if [[ -L $app || ( $bundle_id != com.pi0neerpat.rage-dictation && $bundle_id != com.patrickgallagher.ragedictation.app ) ]]; then
    echo "Move the existing $app before installing." >&2
    exit 1
  fi
  if pgrep -f 'Rage ?Dictation[.]app/Contents/MacOS/RageDictation' >/dev/null; then
    echo 'Quit Rage Dictation before installing the update.' >&2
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
  if verified_model "$old_state/models/$model_name.bin"; then
    model_stage=$(mktemp "$models/.$model_name.bin.XXXXXX")
    cp -p "$old_state/models/$model_name.bin" "$model_stage"
    mv -f "$model_stage" "$model"
    model_stage=
  else
    download=$(mktemp -d "$models/download.XXXXXX")
    curl -fLsS --retry 2 -o "$download/$model_name.bin" \
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$model_name.bin"
    if ! verified_model "$download/$model_name.bin"; then
      echo 'The downloaded Whisper model failed verification.' >&2
      exit 1
    fi
    mv -f -- "$download/$model_name.bin" "$model"
  fi
fi
for tool in whisper-server whisper-cli; do
  if path=$(type -P "$tool"); then
    path=$(cd -- "$(dirname "$path")" && pwd)/$(basename "$path")
    tool_path=$(mktemp "$state/$tool-path.XXXXXX")
    printf '%s\n' "$path" >"$tool_path"
    mv -f -- "$tool_path" "$state/$tool-path"
  fi
done

install_app_bundle

if [[ -d $old_state && $state == "$HOME/.local/share/rage-dictation" ]]; then
  mkdir -p "$state/models"
  for old_model in "$old_state"/models/ggml-*.bin; do
    [[ -f $old_model ]] || continue
    if [[ ! -e $state/models/${old_model##*/} ]]; then
      model_stage=$(mktemp "$state/models/.${old_model##*/}.XXXXXX")
      cp -p "$old_model" "$model_stage"
      mv "$model_stage" "$state/models/${old_model##*/}"
      model_stage=
    fi
  done
fi
if [[ ! -f $new_preferences && ( -f $rage_preferences || -f $best_preferences ) ]]; then
  mkdir -p "$(dirname "$new_preferences")"
  preference_stage=$(mktemp "$(dirname "$new_preferences")/.rage-preferences.XXXXXX")
  plutil -create xml1 "$preference_stage"
  for key in model.local streaming last; do
    value=
    key_path=${key//./\\.}
    found=false
    for source in "$rage_preferences" "$best_preferences"; do
      if [[ -f $source ]] && /usr/libexec/PlistBuddy -c "Print :$key" "$source" >/dev/null 2>&1; then
        value=$(plutil -extract "$key_path" raw "$source")
        found=true
        break
      fi
    done
    if [[ $found == true ]]; then
      case $key in
        streaming) plutil -insert "$key_path" -bool "$value" "$preference_stage" ;;
        *) plutil -insert "$key_path" -string "$value" "$preference_stage" ;;
      esac
    fi
  done
  mv -f "$preference_stage" "$new_preferences"
  echo 'Migrated Rage Dictation settings. Re-enable Open at Login and grant permissions to Rage Dictation.'
fi
if [[ -e $old_app ]]; then rm -rf -- "$old_app"; fi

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
