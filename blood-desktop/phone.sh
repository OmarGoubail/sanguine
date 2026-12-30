#!/bin/bash
# Phone captures: replay the phone screens headless at an iPhone safe area and,
# with agent-browser and ImageMagick, pair each with prototypes/studio/phone.html.
# Usage: blood-desktop/phone.sh BIN OUT_DIR   (BIN from build.sh or a staged build)
# W and H set the safe area in points (default 402 x 778, iPhone 18 Pro in the Simulator).
# PROTO=0 skips the prototype. Uses a temporary home and the fixture books.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
app=${1:?Supply the Sanguine executable}
out=${2:?Supply a capture directory without spaces}
W=${W:-402} H=${H:-778}
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d)
server=
trap '[[ -n $server ]] && kill "$server" 2>/dev/null; rm -rf "$work"' EXIT
unset SANGUINE_SERVER_CONFIG SANGUINE_DEMO
page=root/reader/page/stage/pages/page0
mkdir -m 700 "$work/home"
cat > "$work/script" <<EOF
do jump 4
do stay
wait pages
capture $out/b-reader.png
press $page
capture $out/b-chrome.png
press $page
drag $page 300 300 100 304
chapter CHAPTER II
do appearance
capture $out/b-aa.png
do cancel
do tab Contents
capture $out/b-side.png
do tab Search
press root/reader/drawer/panel/search/field/input
text Pierre
key Return
capture $out/b-search.png
do sidebar
do touch start 0 40 150
do touch hold now
do touch end 0 40 150
capture $out/b-hl.png
do escape
do library
capture $out/b-library.png
do view Covers
capture $out/b-covers.png
do view Index
capture $out/b-index.png
EOF
SANGUINE_HOME="$work/home" SANGUINE_SCRIPT="$work/script" SANGUINE_WIDTH=$W SANGUINE_HEIGHT=$H SANGUINE_DEMO=1 \
  "$app" "$root/blood-desktop/Fixtures/books/moby.epub" "$root/engine/bench/controlled/hiawatha.epub" "$root/blood-desktop/Fixtures/books/warpeace.epub"
[[ ${PROTO:-1} == 1 ]] && command -v agent-browser >/dev/null && command -v magick >/dev/null || exit 0
# Serve the checkout so the prototype can load Literata like the app.
port=$((40000 + RANDOM % 20000))
(cd "$root" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
server=$!
sleep 0.5
export AGENT_BROWSER_SESSION=sanguine-phone-$$
agent-browser set viewport 393 852 2 >/dev/null
font="@font-face{font-family:Literata;src:url(/engine/assets/fonts/Literata-Regular.ttf)}@font-face{font-family:Literata;font-weight:700;src:url(/engine/assets/fonts/Literata-Bold.ttf)}@font-face{font-family:Literata;font-style:italic;src:url(/engine/assets/fonts/Literata-Italic.ttf)}"
for g in reader chrome aa side hl library; do
  go=$g; [[ $g == chrome ]] && go=reader
  agent-browser open "http://127.0.0.1:$port/prototypes/studio/phone.html#plat=ios&go=$go" >/dev/null
  agent-browser eval "location.reload()" >/dev/null
  agent-browser eval "(()=>{const s=document.createElement('style');s.textContent='$font';document.head.append(s);document.getElementById('testpill').style.display='none';return document.fonts.ready.then(()=>1)})()" >/dev/null
  if [[ $g == chrome ]]; then agent-browser mouse move 196 420 >/dev/null; agent-browser mouse down >/dev/null; agent-browser mouse up >/dev/null; fi
  sleep 0.3
  agent-browser screenshot "$out/p-$g.png" >/dev/null
  # The prototype's app area sits between its 50 pt status bar and 30 pt home bar.
  ew=$((2*W > 786 ? 2*W : 786)) eh=$((2*H > 1544 ? 2*H : 1544))
  magick \( "$out/p-$g.png" -crop 786x1544+0+100 +repage -background '#e6e5e2' -gravity north -extent ${ew}x$eh \) \( "$out/b-$g.png" -background '#e6e5e2' -gravity north -extent ${ew}x$eh \) \
    -bordercolor '#e6e5e2' -border 12 +append -resize 50% "$out/pair-$g.png"
done
agent-browser close >/dev/null
