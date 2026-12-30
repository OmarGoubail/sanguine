#!/bin/bash
# Builds the iPhone app for a device, signed by an Apple team, and installs it
# on a paired iPhone. A free team's profile lasts 7 days, and the app stops
# opening when it expires, so this has to run again within the week.
# usage: TEAM=TEAM_ID [DEVICE=UDID] blood-desktop/ios/install-device.sh [--scheduled] OUT_DIR
#   --scheduled  do nothing while the screen is locked or the installed
#                profile has more than 48 h left, so a job can run this
#                every few hours; see dev.sanguine.blood.refresh.plist
#   DEVICE       the iPhone's UDID; the default is the one paired iPhone,
#                not counting Simulators, which devicectl also lists
# It builds the checkout's last commit, exported afresh, never uncommitted
# work. Needs Xcode signed in to the team's Apple account, and Blood on PATH.
# A scheduled run that needs Omar posts a notification and fails.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
scheduled=false
if [[ ${1:-} == --scheduled ]]; then scheduled=true; shift; fi
[[ $# -eq 1 ]] || { echo "usage: TEAM=TEAM_ID [DEVICE=UDID] $0 [--scheduled] OUT_DIR" >&2; exit 2; }
: "${TEAM:?set TEAM to the Apple team ID}"
mkdir -p "$1"
out=$(cd "$1" && pwd)
log() { echo "$(date '+%F %T') $*"; }
notify() {
  log "$1" >&2
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Sanguine Blood"' -e 'end run' "$1" >/dev/null || true
}
hours() { if (( $1 > 0 )); then echo "$(( $1 / 3600 )) h left"; else echo "expired"; fi; }
# The profile of the last install that succeeded, and its seconds left.
installed=$out/installed.mobileprovision
old=
if $scheduled; then
  # The LaunchAgent appends to refresh.log. Writing over it in place keeps
  # the file launchd opened.
  if [[ -f $out/refresh.log ]] && (( $(wc -l < "$out/refresh.log") > 1000 )); then
    tail -n 1000 "$out/refresh.log" > "$out/refresh.log.tmp"
    cat "$out/refresh.log.tmp" > "$out/refresh.log"
    rm "$out/refresh.log.tmp"
  fi
  if ! state=$("$here/unlocked.sh"); then log "skipped: the screen is ${state:-unreadable}"; exit 0; fi
  if [[ ! -f $installed ]]; then notify "No installed profile in $out. Run install-device.sh once by hand."; exit 1; fi
  if ! old=$(python3 -I "$here/provision.py" expires "$installed" 2>&1); then
    notify "The installed profile cannot be read: $old. Run install-device.sh once by hand."
    exit 1
  fi
  if (( old > 48 * 3600 )); then log "skipped: the installed profile has $(hours "$old")"; exit 0; fi
elif [[ -f $installed ]] && ! old=$(python3 -I "$here/provision.py" expires "$installed" 2>/dev/null); then
  log "the installed profile cannot be read; this install replaces it"
  old=
fi
if [[ -z ${DEVICE:-} ]]; then
  xcrun devicectl list devices --json-output "$out/devices.json" >/dev/null
  DEVICE=$(python3 -I -c '
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d["hardwareProperties"]["udid"] for d in devices
          if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
          and d.get("hardwareProperties", {}).get("reality") == "physical"
          and d.get("connectionProperties", {}).get("pairingState") == "paired"]
if len(phones) != 1:
    sys.exit(f"install-device.sh: {len(phones)} paired iPhones; set DEVICE to the UDID of one")
print(phones[0])' "$out/devices.json")
fi
# Stage afresh each time, so an app never mixes with an older engine or Blood UI.
revision=$(git -C "$repo" rev-parse HEAD)
src=$out/src
rm -rf "$src" "$out/app"
mkdir -p "$src"
git -C "$repo" archive "$revision" | tar -x -C "$src"
log "building ${revision:0:12}"
if ! profile=$(DEVICE=$DEVICE "$src/blood-desktop/ios/profile.sh" "$out/profile"); then
  if grep -qE 'Failed to load credentials|No Accounts' "$out/profile/xcodebuild.log" 2>/dev/null; then
    notify "Xcode has lost the Apple ID for team $TEAM. Sign in again in Xcode, Settings, Accounts.${old:+ The iPhone app has $(hours "$old").}"
  elif $scheduled; then
    notify "Xcode could not make a profile; see $out/profile/xcodebuild.log.${old:+ The iPhone app has $(hours "$old").}"
  fi
  exit 1
fi
if [[ -z $profile || ! -f $profile ]]; then notify "profile.sh gave no profile; see $out/profile/xcodebuild.log."; exit 1; fi
# A scheduled build checks the lock again before it signs; 75 means locked.
status=0
SDK=iphoneos TARGET=arm64-apple-ios17.4 BLOOD_TARGET=ios-arm64 PROFILE=$profile CHECK_UNLOCKED=$($scheduled && echo 1 || true) \
  "$src/blood-desktop/ios/build.sh" "$out/app" >"$out/build.log" 2>&1 || status=$?
if (( status == 75 )); then log "skipped: the screen locked before signing"; exit 0; fi
if (( status )); then tail -20 "$out/build.log" >&2; notify "The iPhone build failed; see $out/build.log."; exit 1; fi
xcrun devicectl device install app --device "$DEVICE" "$out/app/Sanguine.app"
new=$(python3 -I "$here/provision.py" expires "$out/app/Sanguine.app/embedded.mobileprovision")
cp "$out/app/Sanguine.app/embedded.mobileprovision" "$installed"
# Xcode makes a new profile only near expiry; a scheduled run comes then.
if $scheduled && (( new <= old + 3600 )); then
  notify "Reinstalled, but Xcode kept the old profile, which has $(hours "$new")."
  exit 1
fi
log "installed ${revision:0:12} on $DEVICE; the profile has $(hours "$new")"
