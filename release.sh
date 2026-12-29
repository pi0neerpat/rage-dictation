#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "Usage: ./release.sh [--unsigned] [--arch native|universal] [--version X.Y.Z]"
    echo "Builds a signed, notarized universal DMG by default, using the version in Info.plist."
    echo "Use --unsigned for an ad-hoc signed app and an unsigned DMG."
}

die() {
    echo "release.sh: $*" >&2
    exit 1
}

signed=true
arch=universal
version=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --unsigned) signed=false; shift ;;
        --arch)
            [[ ${2:-} == native || ${2:-} == universal ]] || die "--arch requires native or universal"
            arch=$2
            shift 2
            ;;
        --version)
            [[ ${2:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version requires X.Y.Z"
            version=$2
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown argument '$1' (see --help)" ;;
    esac
done

if $signed; then
    for name in APPLE_IDENTITY APPLE_ID APPLE_ID_PASSWORD APPLE_TEAM_ID; do
        [[ -n ${!name:-} ]] || die "$name is required for a signed release. Use --unsigned for a local build."
    done
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$SCRIPT_DIR"
plist=/usr/libexec/PlistBuddy
bundle_identifier=$("$plist" -c 'Print :CFBundleIdentifier' Info.plist)
bundle_executable=$("$plist" -c 'Print :CFBundleExecutable' Info.plist)
[[ -n $bundle_identifier && -n $bundle_executable ]] || die "Info.plist requires a bundle identifier and executable"
if [[ -z $version ]]; then
    version=$("$plist" -c 'Print :CFBundleShortVersionString' Info.plist)
    [[ $version =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "Invalid CFBundleShortVersionString in Info.plist"
fi

DIST_DIR="$SCRIPT_DIR/dist"
APP_DIR="$DIST_DIR/Rage Dictation.app"
DMG_PATH="$DIST_DIR/Rage-Dictation-$version.dmg"
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/rage-release.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

swift_build_flags=(-c release -Xswiftc -DRAGE_COMMERCIAL_BUILD)
echo "Building $bundle_identifier $version ($arch)"
if [[ $arch == universal ]]; then
    swift build "${swift_build_flags[@]}" --arch arm64
    arm64_dir=$(swift build "${swift_build_flags[@]}" --arch arm64 --show-bin-path)
    swift build "${swift_build_flags[@]}" --arch x86_64
    x86_64_dir=$(swift build "${swift_build_flags[@]}" --arch x86_64 --show-bin-path)
    lipo -create "$arm64_dir/RageDictation" "$x86_64_dir/RageDictation" -output "$work_dir/RageDictation"
    binary="$work_dir/RageDictation"
    im_binary="$work_dir/RageDictationIM"
    lipo -create "$arm64_dir/RageDictationIM" "$x86_64_dir/RageDictationIM" -output "$im_binary"
else
    swift build "${swift_build_flags[@]}"
    bin_dir=$(swift build "${swift_build_flags[@]}" --show-bin-path)
    binary="$bin_dir/RageDictation"
    im_binary="$bin_dir/RageDictationIM"
fi

rm -rf "$APP_DIR"
contents="$APP_DIR/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Info.plist "$contents/Info.plist"
"$plist" -c "Set :CFBundleShortVersionString $version" "$contents/Info.plist"
"$plist" -c "Set :CFBundleVersion $version" "$contents/Info.plist"
if ! "$plist" -c 'Print :CFBundleIconName' "$contents/Info.plist" >/dev/null 2>&1; then
    "$plist" -c 'Add :CFBundleIconName string AppIcon' "$contents/Info.plist"
fi
xcrun actool Resources/Assets.xcassets \
    --compile "$contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 13.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$work_dir/asset-info.plist"
cp assets/rage-menu-template.tiff "$contents/Resources/"
onboarding=Resources/Onboarding
[[ -d $onboarding ]] || die "Missing onboarding resource directory: $onboarding"
for image in "$onboarding"/{step1-edit,step2-plus,step3-add}.png; do
    [[ -f $image ]] || die "Missing onboarding image: $image"
done
mkdir -p "$contents/Resources/Onboarding"
cp "$onboarding"/*.png "$contents/Resources/Onboarding/"
cp "$binary" "$contents/MacOS/$bundle_executable"
cp "$im_binary" "$contents/MacOS/RageDictationIM"
im_app="$contents/Resources/RageDictationIM.app"
cat > "$work_dir/main.swift" <<'SWIFT'
import Foundation
try InputMethodInstaller.assembleBundle(
    binaryURL: URL(fileURLWithPath: CommandLine.arguments[1]),
    at: URL(fileURLWithPath: CommandLine.arguments[2])
)
SWIFT
swiftc Sources/DictationCore/TextInsertionMode.swift "$work_dir/main.swift" -o "$work_dir/assemble-im"
"$work_dir/assemble-im" "$im_binary" "$im_app"

notarize() {
    xcrun notarytool submit "$1" --wait \
        --apple-id "$APPLE_ID" --password "$APPLE_ID_PASSWORD" --team-id "$APPLE_TEAM_ID"
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

sign_args=(--force --sign -)
if $signed; then
    sign_args=(--force --sign "$APPLE_IDENTITY" --options runtime --timestamp)
fi
codesign "${sign_args[@]}" "$contents/MacOS/RageDictationIM"
codesign "${sign_args[@]}" "$im_app"
codesign --verify --strict --verbose=2 "$im_app"
codesign "${sign_args[@]}" --entitlements "$SCRIPT_DIR/entitlements.plist" "$APP_DIR"
if $signed; then
    ditto -c -k --keepParent "$APP_DIR" "$work_dir/app.zip"
    notarize "$work_dir/app.zip" "$APP_DIR"
fi
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
if $signed; then
    spctl -a -vv "$APP_DIR"
fi

mkdir "$work_dir/dmg"
ditto "$APP_DIR" "$work_dir/dmg/Rage Dictation.app"
ln -s /Applications "$work_dir/dmg/Applications"
rm -f "$DMG_PATH.sha256"
for attempt in 1 2 3; do
    if hdiutil create -volname 'Rage Dictation' -srcfolder "$work_dir/dmg" -ov -format UDZO "$DMG_PATH"; then
        break
    fi
    [[ $attempt -lt 3 ]] || die "hdiutil create failed after 3 attempts"
    sleep 2
done

if $signed; then
    codesign --force --sign "$APPLE_IDENTITY" --timestamp "$DMG_PATH"
    notarize "$DMG_PATH" "$DMG_PATH"
    spctl -a -t open --context context:primary-signature -v "$DMG_PATH"
fi

(cd "$DIST_DIR" && shasum -a 256 "${DMG_PATH##*/}" > "${DMG_PATH##*/}.sha256")
echo "Wrote $DMG_PATH and its SHA-256 checksum"
