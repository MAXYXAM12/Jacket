#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/jacket-rate-check.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
"${SWIFTC:-swiftc}" -module-cache-path "$work/modules" -O \
    Sources/JacketCore/SampleRateFamilyPolicy.swift Tests/Portable/SampleRateFamilyPolicyChecks.swift \
    -o "$work/check"
"$work/check"
