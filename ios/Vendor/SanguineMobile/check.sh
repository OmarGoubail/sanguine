#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
engine=$(cd ../../../engine && pwd)
out="$engine/build/mobile/check"
mkdir -p "$out"
xcodebuild -quiet -scheme SanguineMobile -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$out" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
product="$out/Build/Products/Debug-iphonesimulator"
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.4-simulator \
    -I "$product" -I "$product/include" Checks/main.swift "$product/SanguineMobile.o" \
    "$product/libCSanguine.a" -o "$out/read"
for action in turn resume; do
    xcrun simctl spawn "${1:-booted}" "$out/read" "$engine/bench/controlled/hiawatha.epub" \
        "$engine/assets/fonts/Literata" "$out/page.json" "$action"
done

# Enough selectable clusters to overflow the reply at a permitted pixel count.
python3 -I - "$engine/bench/controlled/hiawatha.epub" "$out/dense.epub" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as src, zipfile.ZipFile(sys.argv[2], 'w') as dst:
    for name in src.namelist():
        data = src.read(name)
        if name == 'OEBPS/intro.xhtml':
            data = b'<html><body>' + (b'<p>' + b'ill ' * 170 + b'</p>') * 325 + b'</body></html>'
        dst.writestr(name, data)
PY
xcrun simctl spawn "${1:-booted}" "$out/read" "$out/dense.epub" "$engine/assets/fonts/Literata" "$out/page.json" dense
