#!/bin/zsh
set -eo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/local-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
# Preserve the deployment target but link against the active SDK. Some SwiftPM
# toolchains otherwise record 14.2 as both values and select legacy SwiftUI.
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
flags=(--disable-sandbox -c release -debug-info-format none --sdk "$sdk_path"
       -Xlinker -platform_version -Xlinker macos -Xlinker 14.2 -Xlinker "$sdk_version")
if [[ -n "${JACKET_BUILD_PATH:-}" ]]; then flags+=(--scratch-path "$JACKET_BUILD_PATH"); fi
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)"
linked_sdk="$(otool -l "$bin/Jacket" | awk '/LC_BUILD_VERSION/{found=1} found && $1=="sdk"{print $2;found=0}')"
print "Jacket SDK: $linked_sdk (active: $sdk_version)"
[[ "${linked_sdk%%.*}" == "${sdk_version%%.*}" ]] || { print -u2 "Linked SDK mismatch"; exit 1; }
"$bin/JacketChecks" --dsp-only
"$bin/JacketChecks" --apple-src
"$bin/JacketChecks" --release-101
"$bin/JacketChecks" --library-clock
"$bin/JacketChecks" --lrcself
"$bin/JacketChecks" --webdsp
"$bin/JacketChecks" --live-input
"$bin/JacketChecks" --yaw-calibration
"$bin/JacketChecks" --spatial-14
"$bin/JacketChecks" --spatial-dsp
"$bin/JacketChecks" --pa-ablation
"$bin/JacketChecks" --sample-rate-matrix
"$bin/JacketChecks" --integration-15
"$bin/JacketChecks" --spatial-wav-export
"$bin/JacketChecks" --pipeline-trace
"$bin/JacketChecks" --review-153
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/stage.XXXXXXXX")
name="Jacket"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :JacketLocalExperiment' Resources/Info.plist 2>/dev/null || true)" == true ]]; then
    name="Jacket ${version} Lab"
fi
app="$stage/$name.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin/Jacket" "$bin/JacketAnalyzer" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
cp Resources/AppIcon.icns THIRD_PARTY_NOTICES.md Docs/Listening.md "$contents/Resources/"
cp LICENSE "$contents/Resources/LICENSE.txt"
cp NOTICE "$contents/Resources/NOTICE.txt"
identity="${JACKET_SIGN_IDENTITY:--}"
sign=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign+=(--options runtime)
fi
codesign "${sign[@]}" "$contents/MacOS/JacketAnalyzer"
if [[ -n "$JACKET_PROFILE" && "$identity" != "-" ]]; then
    cp "$JACKET_PROFILE" "$contents/embedded.provisionprofile"
    sign+=(--entitlements Resources/Spatial.entitlements)
fi
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$contents/Info.plist"
zip="$PWD/dist/Jacket-$version.zip"
ditto -c -k --keepParent --sequesterRsrc "$app" "$stage/app.zip"
mv "$stage/app.zip" "$zip"
print "App   $app"
print "ZIP   $zip"
if [[ "$1" == "--dmg" ]]; then
    image="$stage/image"
    mkdir "$image"
    ditto "$app" "$image/$name.app"
    ln -s /Applications "$image/Applications"
    # Build a read-only HFS+ image without attaching a virtual disk.
    hdiutil makehybrid -quiet -hfs -hfs-volume-name Jacket -o "$stage/source.dmg" "$image"
    hdiutil convert -quiet "$stage/source.dmg" -format UDZO -o "$stage/release.dmg"
    hdiutil verify "$stage/release.dmg"
    mv "$stage/release.dmg" "$PWD/dist/Jacket-$version.dmg"
    (cd dist && shasum -a 256 "Jacket-$version.dmg" > "Jacket-$version.dmg.sha256")
    print "DMG   $PWD/dist/Jacket-$version.dmg"
fi
