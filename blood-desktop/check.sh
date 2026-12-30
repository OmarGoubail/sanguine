#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
app=${1:?Supply the Sanguine executable}
out=${2:?Supply a capture directory without spaces}
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset SANGUINE_SERVER_CONFIG SANGUINE_DEMO SANGUINE_WIDTH SANGUINE_HEIGHT
# Scripts find controls by their accessible labels ("tap") or key paths
# ("press", "drag"), so a change of layout or type metrics does not move them.
page=root/reader/body/main/stage/pages/page0
hit=root/reader/body/main/side/sidebar/Search/#0
note=root/reader/body/panel/panel/content/form/first/input
path=root/library/panel/content/form/first/input
for scale in 1 2; do
  export SANGUINE_SCALE=$scale SANGUINE_HOME="$work/$scale" SANGUINE_SCRIPT="$work/script"
  cat > "$work/script" <<EOF
tap CHAPTER 1. Loomings.
chapter CHAPTER 1. Loomings.
capture $out/$scale-chapter.png
key /
text Ishmael
field Ishmael
key Return
press $hit
capture $out/$scale-hit.png
key Backspace
key c
key Right
capture $out/$scale-turn.png
drag $page 120 100 260 101
capture $out/$scale-selection.png
tap Copy
copied ht and left, the s
capture $out/$scale-copied.png
drag $page 120 100 260 101
press root/reader/body/selection/bar/green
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
press $note
text The narrator has a name.
field The narrator has a name.
key Return
notice Saved to Journal
cmd l
screen Reading
capture $out/$scale-library.png
tap Covers
screen Covers
capture $out/$scale-covers.png
tap Journal
screen Journal
tap Moby Dick; Or, The Whale
panel Reading log
capture $out/$scale-journal.png
tap Statistics
screen Statistics
capture $out/$scale-stats.png
tap Devices
screen Devices
tap Pair
panel Pair
capture $out/$scale-pair.png
EOF
  "$app" "$root/blood-desktop/Fixtures/books/moby.epub"
  grep -q '"quote":"ht and left, the s"' "$SANGUINE_HOME/desktop.json"
  grep -q '"color":"green"' "$SANGUINE_HOME/desktop.json"
  grep -q 'The narrator has a name.' "$SANGUINE_HOME/desktop.json"
  cat > "$work/script" <<EOF
screen Covers
tap Moby Dick; Or, The Whale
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
tap Journal
screen Journal
tap Moby Dick; Or, The Whale
panel Reading log
tap Export books…
panel Export
tap War and Peace
capture $out/$scale-export.png
tap Copy Markdown
notice Copied journal
press $path
text $work/$scale.md
capture $out/$scale-save.png
tap Save Markdown
notice Exported journal
key Escape
tap Moby Dick; Or, The Whale
panel Reading log
tap Export books…
panel Export
capture $out/$scale-reset.png
EOF
  "$app" "$root/blood-desktop/Fixtures/books/warpeace.epub"
  grep -q 'Moby Dick' "$work/$scale.md"
  grep -q 'War and Peace' "$work/$scale.md"
done
export SANGUINE_HOME="$work/drop"
cat > "$work/script" <<EOF
drop file://$root/blood-desktop/Fixtures/books/moby.epub|https://example.invalid/bad.epub|file://$root/blood-desktop/Fixtures/books/warpeace.epub
notice Skipped 1 item. Drop local EPUB files only.
screen Reading
books 2
capture $out/drop-library.png
drop file://$root/blood-desktop/Fixtures/books/warpeace.epub
title War and Peace
capture $out/drop-cover.png
tap CHAPTER I
chapter CHAPTER I
capture $out/drop-before.png
drop file://$root/README.md|file://$root/blood-desktop/Fixtures/books/moby.epub
notice Skipped 1 item: README.md. Choose a local EPUB file.
title War and Peace
chapter CHAPTER I
capture $out/drop-text.png
EOF
"$app"
printf 'books 2\n' > "$work/script"
"$app"
