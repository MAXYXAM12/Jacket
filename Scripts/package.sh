#!/bin/zsh
set -eo pipefail
cd "$(dirname "$0")/.."
export COPYFILE_DISABLE=1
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
! otool -L "$bin/JacketAnalyzer" | grep -F 'MusicUnderstanding.framework/' >/dev/null || {
    print -u2 "Unexpected MusicUnderstanding.framework link in JacketAnalyzer"
    exit 1
}
"$bin/JacketChecks" --next-scene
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
"$bin/JacketChecks" --review-154
"$bin/JacketChecks" --combination-gate
"$bin/JacketChecks" --spatial-basis
"$bin/JacketChecks" --nextgen-models
"$bin/JacketChecks" --pa-metric-selftest
"$bin/JacketChecks" --spatial-lab-core
# On the R10 preview runner, keep slow optimizer checks as a separate
# workflow step against this exact binary, after archiving the test DMG.
if [[ "${JACKET_NEXT_DEFER_LAB:-0}" == 1 && "${GITHUB_ACTIONS:-}" == true ]]; then
    print -r -- "NEXT_CHECKS=$bin/JacketChecks" >> "$GITHUB_ENV"
else
    "$bin/JacketChecks" --spatial-lab-binaural
    "$bin/JacketChecks" --spatial-corpus-core
fi
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/stage.XXXXXXXX")
name="Jacket Next R10"
version="Next-R10"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :JacketLocalExperiment' Resources/Info.plist 2>/dev/null || true)" == true ]]; then
    name="Jacket ${version} Lab"
fi
if [[ "${JACKET_PROBE_LAB:-0}" == 1 ]]; then
    name="Jacket Probe Lab"
    version="$version-Probe-Lab"
fi
app="$stage/$name.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin/Jacket" "$bin/JacketAnalyzer" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
plist="$contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.jacket.audio.next.r10 "$plist"
plutil -replace CFBundleName -string "$name" "$plist"
plutil -replace CFBundleDisplayName -string "$name" "$plist"
plutil -replace JacketLocalExperiment -bool true "$plist"
plutil -replace CFBundleVersion -string "110" "$plist"
if [[ "${JACKET_PROBE_LAB:-0}" == 1 ]]; then
    plist="$contents/Info.plist"
    plutil -replace CFBundleIdentifier -string app.jacket.audio.probelab "$plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -replace CFBundleDisplayName -string "$name" "$plist"
    plutil -replace JacketLocalExperiment -bool true "$plist"
fi
cp Resources/AppIcon.icns THIRD_PARTY_NOTICES.md Docs/Listening.md "$contents/Resources/"
cp LICENSE "$contents/Resources/LICENSE.txt"
cp NOTICE "$contents/Resources/NOTICE.txt"
typeset -a bundled_presets=(Resources/Presets/*.json(N))
if (( ${#bundled_presets[@]} > 0 )); then
    mkdir -p "$contents/Resources/Presets"
    cp "${bundled_presets[@]}" "$contents/Resources/Presets/"
    if [[ -f Resources/Presets/README.md ]]; then
        cp Resources/Presets/README.md "$contents/Resources/Presets/"
    fi
fi
identity="${JACKET_SIGN_IDENTITY:--}"
sign=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign+=(--options runtime)
fi
xattr -cr "$app"
codesign "${sign[@]}" "$contents/MacOS/JacketAnalyzer"
if [[ -n "$JACKET_PROFILE" && "$identity" != "-" ]]; then
    cp "$JACKET_PROFILE" "$contents/embedded.provisionprofile"
    xattr -c "$contents/embedded.provisionprofile"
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
    ditto --norsrc --noextattr --noqtn "$app" "$image/$name.app"
    codesign --verify --deep --strict "$image/$name.app"
    ln -s /Applications "$image/Applications"
    if (( ${#bundled_presets[@]} > 0 )); then
        mkdir "$image/精选预设"
        cp "${bundled_presets[@]}" "$image/精选预设/"
        if [[ -f Resources/Presets/README.md ]]; then
            cp Resources/Presets/README.md "$image/精选预设/预设说明.md"
        fi
    fi
    # makehybrid adds synthetic FinderInfo despite xattr cleanup.
    # Remove only that catalog metadata from the signed app subtree.
    hdiutil makehybrid -quiet -hfs -hfs-volume-name "Jacket Next R10" -o "$stage/source.dmg" "$image"
    python3 Scripts/clean-hfs-finderinfo.py "$stage/source.dmg" "$name.app"
    python3 Scripts/clean-hfs-finderinfo.py "$stage/source.dmg" "$name.app" --verify
    hdiutil convert -quiet "$stage/source.dmg" -format UDZO -o "$stage/release.dmg"
    hdiutil verify "$stage/release.dmg"
    mountdir="$stage/verify-mount"
    mkdir "$mountdir"
    if hdiutil attach -readonly -nobrowse -mountpoint "$mountdir" "$stage/release.dmg"; then
        trap 'hdiutil detach "$mountdir" >/dev/null 2>&1 || true' EXIT
        codesign --verify --deep --strict --verbose=2 "$mountdir/$name.app"
        hdiutil detach "$mountdir"
        trap - EXIT
        print "PASS mounted DMG strict signature"
    elif [[ "${JACKET_ALLOW_UNMOUNTED_DMG:-0}" == 1 && "${CI:-}" != true ]]; then
        # Restricted local builders cannot use DiskArbitration. Validate
        # the compressed image's HFS metadata and extracted code signatures.
        # CI never takes this exception.
        command -v 7zz >/dev/null
        7zz x -tDmg -so "$stage/release.dmg" 2.hfs > "$stage/verify.hfs"
        python3 Scripts/clean-hfs-finderinfo.py "$stage/verify.hfs" "$name.app" --verify
        7zz x -y "-o$stage/verify-extract" "$stage/release.dmg" >/dev/null
        extracted="$(find "$stage/verify-extract" -type d -name "$name.app" -print)"
        [[ -d "$extracted" ]]
        codesign --verify --deep --strict --verbose=2 "$extracted"
        print "PASS extracted DMG strict signature + raw HFS metadata (mount unavailable)"
    else
        print -u2 "Cannot mount DMG for strict signature verification"
        exit 1
    fi
    mv "$stage/release.dmg" "$PWD/dist/Jacket-$version.dmg"
    (cd dist && shasum -a 256 "Jacket-$version.dmg" > "Jacket-$version.dmg.sha256")
    presetdir="$stage/presets"
    "$bin/JacketChecks" --canonicalize-presets "$presetdir" "${bundled_presets[@]}"
    if [[ -f Resources/Presets/README.md ]]; then
        cp Resources/Presets/README.md "$presetdir/README.md"
    fi
    zip -qj "$stage/presets.zip" "$presetdir"/*
    unzip -t "$stage/presets.zip"
    mv "$stage/presets.zip" "$PWD/dist/Jacket-$version-Presets.zip"
    print "DMG   $PWD/dist/Jacket-$version.dmg"
fi
