#!/bin/bash
# Builds the iPhone app on a Mac with Xcode and Blood 0.0.23.
# usage: blood-desktop/ios/build.sh OUT_DIR [fixtures]
#   OUT_DIR    the build directory; the app is OUT_DIR/Sanguine.app
#   fixtures   also bundle the fixture books, which the app adds at launch
# The default is the iOS Simulator. A device build sets SDK=iphoneos,
# TARGET=arm64-apple-ios17.4, BLOOD_TARGET=ios-arm64 and PROFILE to a
# .mobileprovision for the bundle ID, such as the one profile.sh prints. The
# app then carries the profile and is signed with its entitlements, by SIGN or
# else by the profile's certificate that is in the keychain. install-device.sh
# does all of this for a connected iPhone. DEBUG=1 builds the
# automation the Simulator runs use: SANGUINE_BENCH, SANGUINE_COMMANDS and
# SANGUINE_TRACE. Release builds leave it out.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
bundle=${BUNDLE_ID:-dev.sanguine.blood}
sdk=${SDK:-iphonesimulator}
target=${TARGET:-arm64-apple-ios17.4-simulator}
blood_target=${BLOOD_TARGET:-ios-sim-arm64}
debug=()
if [[ ${DEBUG:-} == 1 ]]; then debug=(-DSANGUINE_DEBUG); fi
platform=$([[ $sdk == iphoneos ]] && echo iPhoneOS || echo iPhoneSimulator)
# Check the profile before the build, which takes a while.
profile=
# Bash 3.2, the Mac's, calls an empty array unbound, hence ${a[@]+"${a[@]}"}.
entitlements=()
if [[ -n ${PROFILE:-} ]]; then
  profile=$(cd "$(dirname "$PROFILE")" && pwd)/$(basename "$PROFILE")
  certs=$(python3 -I "$root/blood-desktop/ios/provision.py" entitlements "$profile" "$bundle" "$out/entitlements.plist")
  entitlements=(--entitlements "$out/entitlements.plist")
  if [[ -z ${SIGN:-} ]]; then
    identities=$(security find-identity -v -p codesigning)
    for cert in $certs; do
      if grep -q "$cert" <<<"$identities"; then SIGN=$cert; break; fi
    done
    [[ -n ${SIGN:-} ]] || { echo "build.sh: none of the certificates in $profile is in the keychain" >&2; exit 1; }
  fi
fi
cd "$out"
[[ -f ui/workspace.blood ]] || "$root/blood-desktop/stage.sh"
cp "$root"/blood-desktop/ink/*.blood ui/tools/ink/
(cd ui && blood build ink --release --emit staticlib --target "$blood_target" --emit-header "$out/BloodApp.h" -o "$out/libSanguine.a")
# The adapter logs a line for each frame that draws an image. The app uploads
# its pages and covers itself, so drop that line.
grep -v 'image uploads unavailable' ui/pkg/ui/ios/BloodViewController.m > BloodViewController.m
app=Sanguine.app
rm -rf "$app"
mkdir -p "$app/fonts"
xcrun --sdk "$sdk" clang -std=c23 -fobjc-arc -O2 -target "$target" ${debug[@]+"${debug[@]}"} \
  -I "$out" -I ui/pkg/ui -I ui/pkg/ui/ios -I ui/pkg/ui/mac \
  "$root/blood-desktop/ios/SanguineHost.m" ui/pkg/ui/mac/metal_mac.m libSanguine.a \
  -framework UIKit -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics \
  -framework ImageIO -framework UniformTypeIdentifiers -framework CoreVideo -framework IOSurface \
  -o "$app/Sanguine"
sed -e "s/BUNDLE_ID/$bundle/" -e "s/PLATFORM/$platform/" "$root/blood-desktop/ios/Info.plist" > "$app/Info.plist"
cp "$root"/engine/assets/fonts/{Literata,FiraSans}-*.ttf "$app/fonts/"
if [[ ${2:-} == fixtures ]]; then
  mkdir -p "$app/books"
  cp "$root/engine/bench/controlled/hiawatha.epub" "$root"/blood-desktop/Fixtures/books/{moby,warpeace}.epub "$app/books/"
fi
if [[ -n $profile ]]; then cp "$profile" "$app/embedded.mobileprovision"; fi
# CHECK_UNLOCKED=1, for scheduled builds, stops with status 75 instead of
# signing while the screen is locked.
if [[ ${CHECK_UNLOCKED:-} == 1 ]] && ! "$root/blood-desktop/ios/unlocked.sh" >/dev/null; then
  echo "build.sh: the screen is locked, so the app is not signed" >&2
  exit 75
fi
codesign --force --sign "${SIGN:--}" ${entitlements[@]+"${entitlements[@]}"} "$app"
echo "$out/$app"
