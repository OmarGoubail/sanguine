#!/bin/sh
# Builds bench/blaze.cpp as OUT_DIR/drive against a Blaze tree, with the flags of Blaze's own CMake build.
# OUT_DIR then works as tools/bench's BLAZE_DIR; the Blaze tree is not changed.
# usage: bench/blaze.sh BLAZE_SRC OUT_DIR
set -eu
src=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
test -f "$src/out/libcrengine.so" || { echo "no $src/out/libcrengine.so: build Blaze with CMake in out/ first" >&2; exit 1; }
ln -sfn "$src/out" "$out/out"
ln -sfn "$src/hyph" "$out/hyph"
c++ -O3 -march=native -DNDEBUG -pthread -I"$src/out" -I"$src/crengine/include" \
  $(pkg-config --cflags freetype2 harfbuzz fribidi) \
  "$here/blaze.cpp" -o "$out/drive" -L"$src/out" -lcrengine -Wl,-rpath,"$src/out"
echo "built $out/drive"
