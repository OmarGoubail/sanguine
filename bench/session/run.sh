#!/bin/sh
# Runs the reader lifecycle (open, turn, jump, font size, viewport, font family, reopen) on Sanguine, Blaze and stock
# KOReader CREngine, PROCESSES processes per engine with ROUNDS rounds of each operation, engines taking turns on one
# CPU (BENCH_CPU or 8). Writes every process's raw output to OUT_DIR/raw and the summary to OUT_DIR/report.txt.
# Build first: bench/blaze.sh, bench/koreader.sh, bench/session/build.sh, blood build render.main -o build/render.
# Run it from the repository. Paths may hold spaces. Exits 1 when a process fails.
# usage: bench/session/run.sh BLAZE_DIR CRE_DIR BOOK PROCESSES ROUNDS OUT_DIR OTHER_FONT_PREFIX
set -eu
root=$(pwd)
blaze=$(cd "$1" && pwd); cre=$(cd "$2" && pwd); book=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
processes=$4; rounds=$5; mkdir -p "$6/raw"; out=$(cd "$6" && pwd)
font=$root/assets/fonts/Literata
other=$(cd "$(dirname "$7")" && pwd)/$(basename "$7")
cpu=${BENCH_CPU:-8}
W=1236 H=1648 SIZE=44 MARGIN=96
for old in "$out"/raw/*.txt; do
  if [ -e "$old" ]; then echo "choose a fresh output directory: $out/raw already contains results" >&2; exit 1; fi
done
# The warm-up reads the book and fonts into the OS cache and finds the middle chapter, as tools/bench does.
chapters=$(BLOOD_THREADS=1 taskset -c "$cpu" build/render "$book" "$font" $W $H $SIZE $MARGIN - first | sed -n 's/^chapters \([0-9]*\).*/\1/p')
spine=$((chapters / 2))
one() {
  case $1 in
    sanguine) (cd "$root" && BLOOD_THREADS=1 taskset -c "$cpu" build/session "$book" "$font" "$other" $W $H $SIZE $MARGIN $spine "$rounds") ;;
    blaze) (cd "$blaze" && taskset -c "$cpu" ./session session "$book" "$font" "$other" $W $H $SIZE $MARGIN $spine "$rounds") ;;
    cre) (cd "$cre" && taskset -c "$cpu" ./session session "$book" "$font" "$other" $W $H $SIZE $MARGIN $spine "$rounds") ;;
  esac
}
for e in sanguine blaze cre; do one $e >/dev/null; done
failed=0
i=1
while [ $i -le "$processes" ]; do
  case $((i % 3)) in 0) order="sanguine blaze cre" ;; 1) order="blaze cre sanguine" ;; *) order="cre sanguine blaze" ;; esac
  for e in $order; do
    if ! one $e > "$out/raw/$e-$i.txt" 2> "$out/raw/$e-$i.err"; then echo "failed: $e process $i: $(cat "$out/raw/$e-$i.err")" >&2; failed=1; fi
  done
  i=$((i + 1))
done
{
  echo "book $book, chapter $spine of $chapters, ${W}x$H, size $SIZE, margin $MARGIN, CPU $cpu"
  echo "fonts $font and $other"
  python3 -I "$root/bench/session/report.py" "$out/raw" "$rounds"
} > "$out/report.txt"
cat "$out/report.txt"
exit $failed
