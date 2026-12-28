#!/bin/sh
# Builds stock KOReader CREngine with the options of Blaze's build, then bench/koreader.cpp as OUT_DIR/drive.
# OUT_DIR then works as tools/bench's BLAZE_DIR. CRE_SRC is a koreader/crengine tree; its out/ is created when missing.
# usage: bench/koreader.sh CRE_SRC OUT_DIR
set -eu
src=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
if [ ! -f "$src/out/libcrengine.so" ]; then
  cmake -S "$src" -B "$src/out" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_FLAGS="-O3 -march=native" -DANTIWORD=OFF -DCHMLIB=OFF
  ninja -C "$src/out" crengine
fi
ln -sfn "$src/out" "$out/out"
ln -sfn "$src/cr3gui/data/hyph" "$out/hyph"
c++ -O3 -march=native -DNDEBUG -pthread -I"$src/out" -I"$src/crengine/include" \
  $(pkg-config --cflags freetype2 harfbuzz fribidi) \
  "$here/koreader.cpp" -o "$out/drive" -L"$src/out" -lcrengine -Wl,-rpath,"$src/out"
echo "built $out/drive from koreader/crengine $(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo unknown)"
