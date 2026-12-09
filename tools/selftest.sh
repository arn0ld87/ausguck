#!/bin/zsh
# Runs the in-app self-test: synthetic frames through the real encoder and
# TLS server to a loopback receiver, plus the storage guard. Exit code 0 when every check passed.
set -euo pipefail
source "${0:A:h}/env.sh"
"$workspace/App/Ausguck.app/Contents/MacOS/Ausguck" -ApplePersistenceIgnoreState YES --selftest
