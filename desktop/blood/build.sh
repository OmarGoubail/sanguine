#!/bin/bash
# Builds a relocatable application in OUT, never installs or registers it.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
case $(blood --version) in
  'blood 0.0.23 '*) ;;
  *) echo 'Use Blood 0.0.23.' >&2; exit 1 ;;
esac
out=${1:?Supply a new output directory}
mkdir -p "$out"
out=$(cd "$out" && pwd)
if [[ -e "$out/Sanguine" || -e "$out/Sanguine.app" ]]; then echo 'Choose a fresh output folder.' >&2; exit 1; fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
case $(uname -s) in
  Linux)
    case $(uname -m) in
      x86_64) arch=x86_64; sum=95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a ;;
      *) echo 'The Linux bundle requires x86_64.' >&2; exit 1 ;;
    esac
    if [[ -n ${WGPU_ZIP:-} ]]; then cp "$WGPU_ZIP" wgpu.zip
    else curl -fLsS "https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-linux-$arch-release.zip" -o wgpu.zip; fi
    echo "$sum  wgpu.zip" | sha256sum -c -
    unzip -q wgpu.zip -d wgpu
    bin="$out/Sanguine/lib"
    resources="$bin"
    mkdir -p "$bin"
    cp wgpu/lib/libwgpu_native.so "$bin/"
    cat > "$out/Sanguine/Sanguine" <<'EOF'
#!/bin/sh
set -eu
lib=$(CDPATH='' cd -- "$(dirname -- "$0")/lib" && pwd)
export LD_LIBRARY_PATH="$lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$lib/Sanguine" "$@"
EOF
    chmod +x "$out/Sanguine/Sanguine"
    ;;
  Darwin)
    contents="$out/Sanguine.app/Contents"
    bin="$contents/MacOS"
    resources="$contents/Resources"
    mkdir -p "$bin" "$contents/Resources"
    cp "$root/desktop/Resources/Sanguine.icns" "$contents/Resources/"
    sed 's/app.sanguine.desktop/app.sanguine.blood/' "$root/desktop/Resources/Info.plist" > "$contents/Info.plist"
    ;;
  *) exit 1 ;;
esac
"$root/desktop/blood/stage.sh"
lib="$work/ui/tools/ink/lib"
(cd "$root/engine" && blood check tools/ink && blood build desk --emit staticlib --rt-prefix deskrt --emit-header "$lib/desk.h" -o "$lib/libdesk.a")
(cd "$root/desktop/blood" && CGO_ENABLED=1 go build -trimpath -buildmode=c-archive -o "$lib/libinkstore.a" .)
(cd ui && blood build ink.main -o "$bin/Sanguine")
mkdir -p "$resources/fonts" "$resources/licenses"
cp "$root"/engine/assets/fonts/*.ttf "$resources/fonts/"
cp "$root"/engine/licenses/*.txt "$resources/licenses/"
cp ui/LICENSE "$resources/licenses/Blood.txt"
cp ui/THIRD-PARTY-NOTICES.md "$resources/licenses/"
go_license="$(go env GOROOT)/LICENSE"
if [[ ! -f $go_license ]]; then go_license=/usr/share/licenses/go/LICENSE; fi
cp "$go_license" "$resources/licenses/Go.txt"
(
  cd "$root/desktop/blood"
  cp "$(go list -m -f '{{.Dir}}' github.com/fogleman/gg)/LICENSE.md" "$resources/licenses/gg.md"
  cp "$(go list -m -f '{{.Dir}}' github.com/golang/freetype)/licenses/ftl.txt" "$resources/licenses/FreeType.txt"
  cp "$(go list -m -f '{{.Dir}}' golang.org/x/image)/LICENSE" "$resources/licenses/x-image.txt"
)
if [[ $(uname) == Darwin ]]; then
  codesign --force --sign - --timestamp=none "$out/Sanguine.app"
  codesign --verify --strict "$out/Sanguine.app"
  ditto -c -k --keepParent "$out/Sanguine.app" "$out/Sanguine-mac.zip"
else
  cp "$root/desktop/blood/wgpu-native-MIT.txt" "$resources/licenses/"
  tar -czf "$out/Sanguine-linux.tar.gz" -C "$out" Sanguine
fi
