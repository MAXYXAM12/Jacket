#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
workspace="$(mktemp -d "${TMPDIR:-/tmp}/jacket-fft-checks.XXXXXXXX")"
trap 'rm -rf -- "$workspace"' EXIT
"${SWIFTC:-swiftc}" -module-cache-path "$workspace/module-cache" -O Sources/JacketCore/PartitionedFFTConvolver.swift \
  Tests/Portable/PartitionedFFTChecks.swift -o "$workspace/checks"
"$workspace/checks"
