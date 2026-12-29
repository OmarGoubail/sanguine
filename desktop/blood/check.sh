#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
app=${1:?Supply the Sanguine executable}
out=${2:?Supply a capture directory without spaces}
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset SANGUINE_SERVER_CONFIG
# Native type metrics change the spacing of the library rail. Click each
# button near its center in logical points on both display scales.
if [[ $(uname) == Darwin ]]; then
  covers=130 journal=193 statistics=224 devices=287
else
  covers=135 journal=202 statistics=239 devices=297
fi
for scale in 1 2; do
  export SANGUINE_SCALE=$scale SANGUINE_HOME="$work/$scale" SANGUINE_SCRIPT="$work/script"
  cat > "$work/script" <<EOF
click 74 352
chapter CHAPTER 1. Loomings.
capture $out/$scale-chapter.png
key /
text Ishmael
field Ishmael
key Return
click 56 216
capture $out/$scale-hit.png
key Backspace
key c
click 1050 460
capture $out/$scale-turn.png
down 416 168
move 555 169
up 555 169
capture $out/$scale-selection.png
click 818 62
copied ed like silent se
capture $out/$scale-copied.png
down 416 168
move 555 169
up 555 169
click 620 64
key t
panel Appearance
capture $out/$scale-options.png
key +
size 22
key =
size 24
key -
size 22
capture $out/$scale-larger.png
key -
size 20
key Escape
key j
panel Thought
click 900 160
text The narrator has a name.
field The narrator has a name.
key Return
notice Saved to Journal
cmd l
screen Reading
capture $out/$scale-library.png
click 50 $covers
screen Covers
capture $out/$scale-covers.png
click 50 $journal
screen Journal
click 305 111
panel Reading log
capture $out/$scale-journal.png
click 57 $statistics
screen Statistics
capture $out/$scale-stats.png
click 56 $devices
screen Devices
click 257 108
panel Pair
capture $out/$scale-pair.png
EOF
  "$app" "$root/prototypes/assets/books/moby.epub"
  grep -q '"quote":"ed like silent se"' "$SANGUINE_HOME/desktop.json"
  grep -q '"color":"green"' "$SANGUINE_HOME/desktop.json"
  grep -q 'The narrator has a name.' "$SANGUINE_HOME/desktop.json"
  cat > "$work/script" <<EOF
screen Covers
click 285 219
chapter CHAPTER 1. Loomings.
key h
capture $out/$scale-resume.png
key f
wheel 700 400 351
capture $out/$scale-scroll.png
EOF
  "$app"
  cat > "$work/script" <<EOF
cmd l
click 50 $journal
screen Journal
click 305 111
panel Reading log
click 822 358
panel Export
click 817 362
capture $out/$scale-export.png
click 807 250
notice Copied journal
click 810 190
click 850 106
text $work/$scale.md
capture $out/$scale-save.png
click 807 250
notice Exported journal
key Escape
click 305 111
panel Reading log
click 822 358
panel Export
capture $out/$scale-reset.png
EOF
  "$app" "$root/prototypes/assets/books/warpeace.epub"
  grep -q 'Moby Dick' "$work/$scale.md"
  grep -q 'War and Peace' "$work/$scale.md"
done
export SANGUINE_HOME="$work/drop"
cat > "$work/script" <<EOF
drop file://$root/prototypes/assets/books/moby.epub|https://example.invalid/bad.epub|file://$root/prototypes/assets/books/warpeace.epub
notice Skipped 1 item. Drop local EPUB files only.
screen Reading
books 2
capture $out/drop-library.png
drop file://$root/prototypes/assets/books/warpeace.epub
title War and Peace
capture $out/drop-cover.png
click 62 226
chapter CHAPTER I
capture $out/drop-before.png
drop file://$root/README.md|file://$root/prototypes/assets/books/moby.epub
notice Skipped 1 item: README.md. Choose a local EPUB file.
title War and Peace
chapter CHAPTER I
capture $out/drop-text.png
EOF
"$app"
printf 'books 2\n' > "$work/script"
"$app"
