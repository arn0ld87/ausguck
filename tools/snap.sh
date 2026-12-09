#!/bin/zsh
# Snapshots of every window state and Settings tab in light and dark.
# Uses a throwaway key and never opens the camera. PNGs land in work/shots on the external volume.
# Usage: tools/snap.sh
#        APP_SNAPSHOT_PAGES=idle,settings tools/snap.sh
set -euo pipefail
source "${0:A:h}/env.sh"
shots="$work/shots"
mkdir -p "$shots"
find "$shots" -maxdepth 1 -type f \( -name '*.png' -o -name '*-layout.json' \) -delete
APP_SNAPSHOT="$shots" "$workspace/App/Ausguck.app/Contents/MacOS/Ausguck" -ApplePersistenceIgnoreState YES "$@"
