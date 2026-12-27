#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
workspace="$(mktemp -d "${TMPDIR:-/tmp}/jacket-binaural-checks.XXXXXXXX")"
trap 'rm -rf -- "$workspace"' EXIT
"${SWIFTC:-swiftc}" -module-cache-path "$workspace/module-cache" -O \
  Sources/JacketCore/{PartitionedFFTConvolver,SwitchingPartitionedConvolver,HeadphoneCompensationReference,BinauralRoomKernelReference}.swift \
  Tests/Portable/BinauralTransitionChecks.swift -o "$workspace/checks"
"$workspace/checks"
