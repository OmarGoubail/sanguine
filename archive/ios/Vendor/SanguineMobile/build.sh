#!/bin/bash
set -euo pipefail

package=$(cd "$(dirname "$0")" && pwd)
cd "$package/../../../../engine"
blood pkg fetch
out="$PWD/build/mobile"
args=()
for target in ios-sim-arm64 ios-arm64; do
    slice="$out/$target"
    mkdir -p "$slice/include"
    blood build desk --target "$target" --emit staticlib \
        --emit-header "$slice/include/sanguine.h" -o "$slice/libCSanguine.a"
    echo 'module CSanguine { header "sanguine.h" export * }' > "$slice/include/module.modulemap"
    args+=(-library "$slice/libCSanguine.a" -headers "$slice/include")
done
rm -rf "$out/CSanguine.xcframework"
xcodebuild -create-xcframework "${args[@]}" -output "$out/CSanguine.xcframework"
rm -rf "$package/CSanguine.xcframework"
mv "$out/CSanguine.xcframework" "$package/"
