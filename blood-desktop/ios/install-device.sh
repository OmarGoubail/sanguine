#!/bin/bash
# Builds the iPhone app for a device, signed by an Apple team, and installs it
# on a paired iPhone. A free team's profile lasts 7 days, and the app stops
# opening when it expires, so this has to run again within the week.
# usage: TEAM=TEAM_ID [DEVICE=UDID] blood-desktop/ios/install-device.sh [--scheduled] OUT_DIR
#   --scheduled  do nothing while the screen is locked or the installed
#                profile has more than 48 h left, so a job can run this
#                every few hours; see dev.sanguine.blood.refresh.plist
#   DEVICE       the iPhone's UDID; the default is the one paired iPhone
# Needs Xcode signed in to the team's Apple account, and Blood on PATH. When
# Xcode has lost the account, this posts a notification and fails.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scheduled=false
if [[ ${1:-} == --scheduled ]]; then scheduled=true; shift; fi
[[ $# -eq 1 ]] || { echo "usage: TEAM=TEAM_ID [DEVICE=UDID] $0 [--scheduled] OUT_DIR" >&2; exit 2; }
: "${TEAM:?set TEAM to the Apple team ID}"
mkdir -p "$1"
out=$(cd "$1" && pwd)
# The profile of the last install that succeeded.
installed=$out/installed.mobileprovision
# Xcode keeps the Apple ID in the login keychain, which is locked with the
# screen. Signing then fails to read it, and Xcode drops the account.
if $scheduled && ! ioreg -n Root -d1 -a | python3 -I -c '
import os, plistlib, sys
users = plistlib.loads(sys.stdin.buffer.read()).get("IOConsoleUsers", [])
mine = [u for u in users if u.get("kCGSSessionUserIDKey") == os.getuid()]
sys.exit(0 if mine and mine[0].get("kCGSSessionOnConsoleKey") and not mine[0].get("CGSSessionScreenIsLocked") else 1)'; then
  exit 0
fi
if $scheduled && [[ -f $installed ]]; then
  left=$(python3 -I "$here/provision.py" expires "$installed")
  if (( left > 48 * 3600 )); then
    echo "$(date '+%F %T') the installed profile has $(( left / 3600 )) h left"
    exit 0
  fi
fi
if [[ -z ${DEVICE:-} ]]; then
  xcrun devicectl list devices --json-output "$out/devices.json" >/dev/null
  DEVICE=$(python3 -I -c '
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d["hardwareProperties"]["udid"] for d in devices
          if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
          and d.get("connectionProperties", {}).get("pairingState") == "paired"]
if len(phones) != 1:
    sys.exit(f"install-device.sh: {len(phones)} paired iPhones; set DEVICE to the UDID of one")
print(phones[0])' "$out/devices.json")
fi
if ! profile=$(DEVICE=$DEVICE "$here/profile.sh" "$out/profile"); then
  if grep -qE 'Failed to load credentials|No Accounts' "$out/profile/xcodebuild.log" 2>/dev/null; then
    message="Xcode has lost the Apple ID for team $TEAM. Sign in again in Xcode, Settings, Accounts."
    if [[ -f $installed ]]; then
      message+=" The iPhone app stops opening in $(( $(python3 -I "$here/provision.py" expires "$installed") / 3600 )) h."
    fi
    echo "$(date '+%F %T') $message" >&2
    osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Sanguine Blood"' -e 'end run' "$message" || true
  fi
  exit 1
fi
SDK=iphoneos TARGET=arm64-apple-ios17.4 BLOOD_TARGET=ios-arm64 PROFILE=$profile "$here/build.sh" "$out/app" >/dev/null
xcrun devicectl device install app --device "$DEVICE" "$out/app/Sanguine.app"
cp "$out/app/Sanguine.app/embedded.mobileprovision" "$installed"
left=$(python3 -I "$here/provision.py" expires "$installed")
echo "$(date '+%F %T') installed on $DEVICE; the profile has $(( left / 3600 )) h left"
