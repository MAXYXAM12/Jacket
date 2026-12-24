#!/bin/zsh
# Offline tests only. Never bind a device, write device volume, or play audio.
set -eo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/local-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build --disable-sandbox -c release -debug-info-format none
bin="$(swift build --disable-sandbox -c release -debug-info-format none --show-bin-path)"
"$bin/JacketChecks" --dsp-only
"$bin/JacketChecks" --apple-src
"$bin/JacketChecks" --fingerprint
"$bin/JacketChecks" --profile-playback
"$bin/JacketChecks" --profile-first
"$bin/JacketChecks" --compare-src
"$bin/JacketChecks" --compare-src --wide
"$bin/JacketChecks" --profile-first --streaming
"$bin/JacketChecks" --profile-first --streaming --double-rate
"$bin/JacketChecks" --profile-first --streaming --double-rate --mastering
