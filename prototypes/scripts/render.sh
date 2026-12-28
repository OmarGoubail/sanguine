#!/usr/bin/env bash
# Renders every Sanguine page, note and contents list that the prototypes embed, into work/out.
#
# Needs Blood (toolchain 0.0.23), Python 3 with Pillow, and the Sanguine Git history.
# The script reads commit $SANGUINE_REV from that checkout with `git archive`; it never writes to it.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANGUINE=${SANGUINE:-$ROOT/..}
SANGUINE_REV=${SANGUINE_REV:-a7f5cf1}
NOTO_SERIF=${NOTO_SERIF:-/usr/share/fonts/noto/NotoSerif}
WORK=$ROOT/work
ENGINE=$WORK/engine
OUT=$WORK/out

for f in Regular Italic Bold BoldItalic; do
  [ -f "$NOTO_SERIF-$f.ttf" ] || { echo "missing $NOTO_SERIF-$f.ttf; set NOTO_SERIF to the file prefix" >&2; exit 1; }
done

# Before the monorepo the engine occupied the repository root.
tree=$SANGUINE_REV
if git -C "$SANGUINE" cat-file -e "$tree:engine/workspace.blood" 2>/dev/null; then
  tree=$tree:engine
else
  git -C "$SANGUINE" cat-file -e "$tree:workspace.blood"
fi
rm -rf "$ENGINE" "$OUT"
mkdir -p "$ENGINE" "$OUT/r"
git -C "$SANGUINE" archive "$tree" | tar -x -C "$ENGINE"
mkdir -p "$ENGINE/tools/proto" "$ENGINE/build"
cp "$ROOT/engine-tool/main.blood" "$ROOT/engine-tool/package.blood" "$ENGINE/tools/proto/"
(cd "$ENGINE" && blood build proto.main -o build/proto)

BOOK=$WORK/warpeace-linked.epub
python3 -I "$ROOT/scripts/make_sample_epub.py" "$ROOT/assets/books/warpeace.epub" "$BOOK"

LITERATA=$ENGINE/assets/fonts/Literata
# Spine item 3 is Book One, Chapter II. Nine pages from its start cover the passage at every size;
# build.py keeps only the pages that the smallest size shows on its first four.
# Phone pages: 390 x 740 points at 2x. Desktop pages: 520 x 700 points at 1.5x.
for fam in L N; do
  font=$LITERATA; [ $fam = N ] && font=$NOTO_SERIF
  i=0; for size in 31 36 43; do
    "$ENGINE/build/proto" "$BOOK" "$font" 780 1480 $size 56 3 9 "$OUT/r/phone-$fam-$i" 700 480; i=$((i + 1))
  done
  i=0; for size in 24.75 28.5 33.75; do
    "$ENGINE/build/proto" "$BOOK" "$font" 780 1050 $size 60 3 9 "$OUT/r/desk-$fam-$i" 570 360; i=$((i + 1))
  done
done
"$ENGINE/build/proto" "$BOOK" toc "$OUT/r/toc.tsv"

python3 -I "$ROOT/scripts/extract_covers.py" "$ROOT/assets/books" "$OUT"

# Every setting must find the note, read it without moving, and come back to identical pixels.
fails=$(grep -L -P '^returned\ttrue\t0$' "$OUT"/r/phone-*.tsv "$OUT"/r/desk-*.tsv || true)
if [ -n "$fails" ]; then echo "note follow and return failed in: $fails" >&2; exit 1; fi
echo "rendered $(ls "$OUT"/r/*-[0-9].pgm | wc -l) pages into $OUT/r"
