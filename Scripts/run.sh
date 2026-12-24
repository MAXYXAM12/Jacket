#!/bin/zsh
set -eo pipefail
cd "$(dirname "$0")/.."
# Launch the signed bundle so the privacy declarations and helper are available.
zsh Scripts/package.sh
app=(dist/stage.*/Jacket.app(N/om[1]))
[[ $#app == 1 ]] || exit 1
open "$app[1]"

