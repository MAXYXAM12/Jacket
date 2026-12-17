#!/bin/zsh
set -e
ROOT="${0:A:h:h}"
swift run --disable-sandbox --package-path "$ROOT" Jacket
