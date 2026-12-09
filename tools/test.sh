#!/bin/zsh
# Unit tests for AusguckKit. Build output stays in <workspace>/work.
set -euo pipefail
here=${0:A:h}
source "$here/env.sh"
swift test --package-path "${here:h}" --scratch-path "$work/test-build" $spm_flags "$@"
