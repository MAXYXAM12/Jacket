#!/usr/bin/env bash
# Supply an optional path to the unmodified 0.12.1 Sources/JacketResearch directory.
set -euo pipefail
lab="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
compile_refinement() {
    local source="$1" target="$2"
    local opts=(-std=c++20 -O2 -fPIC -I"$source/include")
    if [[ "$(uname -s)" == Darwin ]]; then
        c++ "${opts[@]}" -dynamiclib "$source/Refine.cpp" -framework Accelerate -o "$target"
    else
        c++ "${opts[@]}" -I"$lab/Compat" -shared "$source/Refine.cpp" -l:libfftw3.so.3 -l:liblapack.so.3 -l:libblas.so.3 -o "$target"
    fi
}
compile_refinement "$lab/../../Sources/JacketResearch" "$tmp/current.so"
if [[ "${1:-}" == --seams ]]; then
    python3 "$lab/seams.py" "$tmp/current.so"
    exit 0
fi
if [[ "${1:-}" == --lcr ]]; then
    python3 "$lab/lcr.py" "$tmp/current.so"
    exit 0
fi
args=("$tmp/current.so")
if [[ $# -gt 0 ]]; then
    compile_refinement "$1" "$tmp/legacy.so"
    args+=("$tmp/legacy.so")
fi
python3 "$lab/probe.py" "${args[@]}"
