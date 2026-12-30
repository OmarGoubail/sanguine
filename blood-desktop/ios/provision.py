#!/usr/bin/env python3
"""Reads a provisioning profile for build.sh and install-device.sh.

provision.py entitlements PROFILE BUNDLE_ID OUT
    Refuses a profile that has expired or whose app ID does not cover
    BUNDLE_ID. Otherwise writes the entitlements to sign the app with to OUT,
    and prints the SHA-1 of each certificate the profile allows, one per line.
provision.py expires PROFILE
    Prints the whole seconds until the profile expires, negative once it has.
"""
import datetime
import hashlib
import plistlib
import shutil
import subprocess
import sys


def read(path):
    # A profile is a plist inside a signed CMS message. macOS reads it with
    # security; elsewhere openssl does, for tests.
    if shutil.which("security"):
        command = ["security", "cms", "-D", "-i", path]
    else:
        command = ["openssl", "cms", "-verify", "-noverify", "-inform", "DER", "-in", path]
    result = subprocess.run(command, capture_output=True)
    try:
        return plistlib.loads(result.stdout)
    except Exception:
        sys.exit(f"{path}: not a provisioning profile")


def seconds_left(profile):
    # plistlib gives dates in UTC without a time zone.
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    return int((profile["ExpirationDate"] - now).total_seconds())


def entitlements(path, bundle, out):
    profile = read(path)
    name = profile.get("Name", "")
    if seconds_left(profile) <= 0:
        sys.exit(f'{path}: profile "{name}" expired on {profile["ExpirationDate"]:%Y-%m-%d %H:%M} UTC')
    granted = profile.get("Entitlements", {})
    app_id = granted.get("application-identifier", "")
    prefix, _, pattern = app_id.partition(".")
    team = granted.get("com.apple.developer.team-identifier") or (profile.get("TeamIdentifier") or [""])[0]
    if not (pattern == bundle or (pattern.endswith("*") and bundle.startswith(pattern[:-1]))) or not team:
        sys.exit(f'{path}: profile "{name}" is for {app_id or "no app ID"}, not {bundle}')
    # A wildcard profile grants patterns; the app is signed for its own ID.
    signed = {
        "application-identifier": f"{prefix}.{bundle}",
        "com.apple.developer.team-identifier": team,
        "get-task-allow": bool(granted.get("get-task-allow", False)),
    }
    if "keychain-access-groups" in granted:
        signed["keychain-access-groups"] = [f"{prefix}.{bundle}"]
    with open(out, "wb") as f:
        plistlib.dump(signed, f)
    for der in profile.get("DeveloperCertificates", []):
        print(hashlib.sha1(der).hexdigest().upper())


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) == 4 and args[0] == "entitlements":
        entitlements(*args[1:])
    elif len(args) == 2 and args[0] == "expires":
        print(seconds_left(read(args[1])))
    else:
        sys.exit(__doc__.strip())
