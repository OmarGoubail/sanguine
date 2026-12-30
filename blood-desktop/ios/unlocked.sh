#!/bin/bash
# Exits 0 when this user's Mac session is on screen and unlocked. Otherwise it
# prints "locked" or "away" and exits 1. Xcode keeps the Apple ID, and the
# keychain keeps the signing key, where they cannot be read while the screen
# is locked; a scheduled build that signs then makes Xcode drop the account.
set -euo pipefail
ioreg -n Root -d1 -a | python3 -I -c '
import os, plistlib, sys
try:
    users = plistlib.loads(sys.stdin.buffer.read()).get("IOConsoleUsers", [])
except Exception:
    users = []
mine = [u for u in users if u.get("kCGSSessionUserIDKey") == os.getuid()]
if not mine or not mine[0].get("kCGSSessionOnConsoleKey"):
    print("away"); sys.exit(1)
if mine[0].get("CGSSessionScreenIsLocked"):
    print("locked"); sys.exit(1)'
