#!/usr/bin/env bash
set -euo pipefail
root=$(realpath "$(dirname "$0")/../../..")
module=$root/android/engine
out=$module/build/host
mkdir -p "$out"
export SANGUINE_HOME=$out/home
export JAVA_HOME=${JAVA_HOME:-$(dirname "$(dirname "$(realpath "$(command -v javac)")")")}

# The desktop JVM does not supply Android's org.json. Keep it out of the app.
if [[ ! -f $out/json.jar ]]; then
    curl -fsSL https://repo.maven.apache.org/maven2/org/json/json/20250517/json-20250517.jar -o "$out/json.jar"
fi
echo "3ea61b2a06e31edf1c91134fe9106b0ebb16628be169f3db75bc7a2b06b45796  $out/json.jar" | sha256sum -c -

cd "$root/engine"
blood build desk --emit cdylib --opt 1 --emit-header "$out/sanguine.h" -o "$out/libsanguine.so"
clang -shared -fPIC -O2 -Wall -Werror -I"$JAVA_HOME/include" -I"$JAVA_HOME/include/linux" -I"$out" \
    "$module/src/main/c/reader.c" -L"$out" -lsanguine '-Wl,-z,defs,-rpath,$ORIGIN' -o "$out/libsanguine_jni.so"
javac --release 17 -cp "$out/json.jar" -d "$out" "$module/src/main/java/io/sanguine/engine/NativeReader.java" \
    "$module/smoke/ReaderSmoke.java"
timeout 45 java -Xcheck:jni -Xmx192m -Djava.library.path="$out" -cp "$out:$out/json.jar" ReaderSmoke \
    assets/fonts/Literata bench/controlled/hiawatha.epub ../prototypes/assets/books/{warpeace,moby}.epub
