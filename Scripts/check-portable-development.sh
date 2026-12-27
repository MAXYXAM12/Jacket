#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc=${SWIFTC:-swiftc}
extra=()
if [[ -n ${SWIFT_CLANG_INCLUDE:-} ]]; then
  extra=(-Xcc -isystem -Xcc "$SWIFT_CLANG_INCLUDE")
fi
check() {
  "$swiftc" -module-cache-path "$tmp/cache" ${extra[@]+"${extra[@]}"} -O "Sources/JacketCore/$1.swift" "Tests/Portable/$2.swift" -o "$tmp/check"
  "$tmp/check"
}
check OutputRouteTransition OutputRouteChecks
check SignalProbe SignalProbeChecks
check LibraryPresence LibraryPresenceChecks
check LateSendBudget LateSendBudgetChecks
check BoundedPrefetchQueue BoundedPrefetchChecks
check PrivatePCMStorage PrivatePCMStorageChecks
check PoseFreshness PoseFreshnessChecks
check StreamingDecodeGate StreamingDecodeGateChecks
check SampleRateFamilyPolicy SampleRateFamilyPolicyChecks
check HeadphoneCompensationReference HeadphoneCompensationChecks
SWIFTC="$swiftc" bash Scripts/check-partitioned-fft.sh
SWIFTC="$swiftc" bash Scripts/check-binaural-transition.sh
SWIFTC="$swiftc" bash Scripts/check-reference-playback.sh
