#!/bin/sh
# Builds bench/fidelity/blaze_probe.cpp as OUT_DIR/probe against a Blaze tree, as bench/blaze.sh builds the timing driver.
# usage: bench/fidelity/blaze.sh BLAZE_SRC OUT_DIR
set -eu
src=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
test -f "$src/out/libcrengine.so" || { echo "no $src/out/libcrengine.so: build Blaze with CMake in out/ first" >&2; exit 1; }
c++ -O2 -DNDEBUG -pthread -I"$src/out" -I"$src/crengine/include" \
  $(pkg-config --cflags freetype2 harfbuzz fribidi) \
  "$here/blaze_probe.cpp" -o "$out/probe" -L"$src/out" -lcrengine -Wl,-rpath,"$src/out"
echo "built $out/probe"
