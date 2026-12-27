#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 Tests/Portable/make_sofa_fixture.py "$tmp"
python3 Scripts/decode-sofa.py "$tmp/valid.sofa" "$tmp/reference.json"
if python3 Scripts/decode-sofa.py "$tmp/invalid.sofa" "$tmp/invalid.json"; then
    echo "unexpectedly accepted non-sample delay metadata" >&2
    exit 1
fi
test ! -e "$tmp/invalid.json"
extra=()
if [[ -n ${SWIFT_CLANG_INCLUDE:-} ]]; then
  extra=(-Xcc -isystem -Xcc "$SWIFT_CLANG_INCLUDE")
fi
"${SWIFTC:-swiftc}" -module-cache-path "$tmp/cache" ${extra[@]+"${extra[@]}"} \
    Sources/JacketCore/{BinauralConvolver,SOFAHRIRReference,DecodedSOFAHRIR}.swift \
    Tests/Portable/DecodedSOFAChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp/reference.json"
