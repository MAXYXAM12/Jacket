#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
extra=()
if [[ -n ${SWIFT_CLANG_INCLUDE:-} ]]; then
  extra=(-Xcc -isystem -Xcc "$SWIFT_CLANG_INCLUDE")
fi
"${SWIFTC:-swiftc}" -module-cache-path "$tmp/cache" ${extra[@]+"${extra[@]}"} -O \
    Sources/JacketCore/{BinauralConvolver,SOFAHRIRReference,DecodedSOFAHRIR,ReferenceBinauralDataset,OfflineHRIRRenderer,PartitionedFFTConvolver,BinauralRoomKernelReference,HeadphoneCompensationReference}.swift \
    Tests/Portable/ReferenceBinauralChecks.swift -o "$tmp/check"
"$tmp/check"
