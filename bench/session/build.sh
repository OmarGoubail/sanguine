#!/bin/sh
# Builds bench/session/cre.cpp as BLAZE_DIR/session and CRE_DIR/session, and tools/session as build/session.
# BLAZE_DIR and CRE_DIR are what bench/blaze.sh and bench/koreader.sh build. Run it from the repository.
# usage: bench/session/build.sh BLAZE_DIR CRE_DIR
set -eu
here=$(cd "$(dirname "$0")" && pwd)
for dir in "$1" "$2"; do
  lib=$(cd "$dir/out" && pwd -P)
  src=$(dirname "$lib")
  c++ -O3 -march=native -DNDEBUG -pthread -I"$lib" -I"$src/crengine/include" \
    $(pkg-config --cflags freetype2 harfbuzz fribidi) \
    "$here/cre.cpp" -o "$dir/session" -L"$lib" -lcrengine -Wl,-rpath,"$lib"
  echo "built $dir/session"
done
blood build session.main -o build/session
