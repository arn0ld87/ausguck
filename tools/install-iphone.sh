#!/bin/zsh
# Builds the iOS receiver for a connected iPhone and installs it.
# All build output stays on the external volume (tools/env.sh).
# Usage: tools/install-iphone.sh            first connected iPhone
#        tools/install-iphone.sh <udid>     a specific device (xcrun devicectl list devices)
# The signing team comes from Empfaenger/Local.xcconfig, or from the first
# "Apple Development" certificate in the keychain.
# Note: Xcode keeps provisioning profiles and, on first contact with a device,
# its debug symbols under ~/Library/Developer/Xcode. That part cannot be moved.
set -euo pipefail
source "${0:A:h}/env.sh"
cd "$repo/Empfaenger"

team_args=()
if [[ ! -f Local.xcconfig ]]; then
  team=$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | awk -F'= ' '/organizationalUnitName/ {print $2; exit}')
  [[ -n "$team" ]] || { echo "No signing team found. Copy Local.xcconfig.example to Local.xcconfig and set DEVELOPMENT_TEAM."; exit 1; }
  team_args=("DEVELOPMENT_TEAM=$team")
fi

device="${1:-}"
if [[ -z "$device" ]]; then
  list="$work/tmp/devices.json"
  xcrun devicectl list devices --json-output "$list" >/dev/null
  device=$(python3 -I -c '
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d for d in devices
          if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
          and d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]
print(phones[0]["identifier"] if phones else "")' "$list")
  rm -f "$list"
  [[ -n "$device" ]] || { echo "No connected iPhone found. Unlock it, connect it by cable, and tap Trust."; exit 1; }
fi

xcodebuild -project AusguckEmpfaenger.xcodeproj -scheme AusguckEmpfaenger \
  -destination 'generic/platform=iOS' -configuration Debug \
  -derivedDataPath "$work/DerivedData" \
  -clonedSourcePackagesDirPath "$work/SourcePackages" \
  -packageCachePath "$work/spm-cache" \
  -allowProvisioningUpdates "${team_args[@]}" build | tail -3

xcrun devicectl device install app --device "$device" \
  "$work/DerivedData/Build/Products/Debug-iphoneos/AusguckEmpfaenger.app"
echo "Installed. On the iPhone: Settings > General > VPN & Device Management > trust the developer, then open Ausguck."
