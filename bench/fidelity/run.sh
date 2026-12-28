#!/usr/bin/env bash
# Runs the fidelity benchmark: reference books, then real books, through Sanguine and Blaze.
#
# usage: bench/fidelity/run.sh [BOOK.epub...]
#   With no books it uses the real books listed below, from REAL_BOOKS (default ../stored-layouts/lab/books),
#   and MOBY (default ../engine/books/moby.epub), the timing book.
#
# env: BLAZE_SRC (default ../engine/blaze, a Blaze tree with a CMake build in out/), FONT (Literata prefix),
#      BLAZE_BOOK_STYLES=0 (Blaze ignores book stylesheets; default 1),
#      SANGUINE_PROBE (default build/fidelity-probe; any program with the probe's arguments and output).
# Writes OUT (default build/fidelity): refs/, expect/, obs/ENGINE/BOOK/, results/ENGINE-BOOK.json, report.txt,
# summary.md, selftest.txt and wave2.tsv. Exits 1 when the references do not reproduce, the deriver
# disagrees with the generator, the plain control fails on an engine, or a self-test damage passes.
set -uo pipefail
cd "$(dirname "$0")/../.."
here=bench/fidelity
out=${OUT:-build/fidelity}
BLAZE_SRC=${BLAZE_SRC:-../engine/blaze}
FONT=${FONT:-assets/fonts/Literata}
REAL_BOOKS=${REAL_BOOKS:-../stored-layouts/lab/books}
W=740 H=1040 SIZE=30 MARGIN=46
fail=0
mkdir -p "$out"/{expect,results,obs}

blood build fidelity.main -o build/fidelity-probe >/dev/null || exit 1
blood build render.main -o build/render >/dev/null || exit 1
sh "$here/blaze.sh" "$BLAZE_SRC" build/blaze-fidelity >/dev/null || exit 1
probe=${SANGUINE_PROBE:-build/fidelity-probe}

# The references are bytes in the repository; regenerating them must give the same bytes.
rm -rf "$out/refs" && python3 -I "$here/make_refs.py" "$out/refs"
if diff -r "$here/refs" "$out/refs" >/dev/null; then echo "references reproduce byte for byte"
else echo "FAIL: regenerated references differ from $here/refs"; fail=1; fi
for e in "$here"/refs/*.expect.json; do
    b=${e%.expect.json}
    python3 -I "$here/expect_epub.py" --agree "$b.epub" "$e" | tail -1 | grep -q agree || { echo "FAIL: deriver disagrees on $b"; fail=1; }
done

books=("$here"/refs/*.epub)
if [ $# -gt 0 ]; then books+=("$@"); else
    for b in samples/internallinks samples/epub30-spec samples/childrens-literature samples/figure-gallery-bindings \
        samples/haruko-html-jpeg samples/accessible_epub_3 gutenberg/11 gutenberg/84; do books+=("$REAL_BOOKS/$b.epub"); done
    books+=("${MOBY:-../engine/books/moby.epub}")
fi

: >"$out/report.txt"
printf 'book\tfirst exit\tfirst says\tsession exit\tsession says\n' >"$out/wave2.tsv"
for book in "${books[@]}"; do
    name=$(basename "$book" .epub)
    if [ -f "$here/refs/$name.expect.json" ] && [ "$(dirname "$book")" = "$here/refs" ]; then exp="$here/refs/$name.expect.json"
    else exp="$out/expect/$name.expect.json"; python3 -I "$here/expect_epub.py" "$book" "$exp" >/dev/null; fi
    for engine in sanguine blaze; do
        o="$out/obs/$engine/$name"
        rm -rf "$o" && mkdir -p "$o"
        if [ $engine = sanguine ]; then timeout 300 "$probe" "$book" "$FONT" $W $H $SIZE $MARGIN "$o" >"$o/log" 2>&1
        else timeout 300 build/blaze-fidelity/probe "$book" "$PWD/$FONT" $W $H $SIZE $MARGIN "$PWD/$BLAZE_SRC" "$o" >"$o/log" 2>&1; fi
        echo $? >"$o/exit"
        touch "$o/pages.tsv"
        result="$out/results/$engine-$name.json"
        python3 -I "$here/check.py" score "$exp" "$o" --json "$result" >>"$out/report.txt" || fail=1
        if [[ $engine == sanguine && $book == "$here"/refs/* ]]; then
            python3 -I -c 'import json,sys
r = json.load(open(sys.argv[1]))
sys.exit(r["exit"] != 0 or not r["pages"] or any(v["passed"] != v["total"] for v in r.values() if isinstance(v, dict) and "total" in v))' "$result" || { echo "FAIL: Sanguine reference $name"; fail=1; }
        fi
        # Real books keep their text but not their page images, which take about 0.8 MB a page.
        case $book in "$here"/refs/*) ;; *) rm -f "$o"/*.pgm ;; esac
    done
    # What wave two's render tool says about the same book.
    f=$(BLOOD_THREADS=1 timeout 300 build/render "$book" "$FONT" $W $H $SIZE $MARGIN - first 2>&1); fe=$?
    s=$(BLOOD_THREADS=1 timeout 300 build/render "$book" "$FONT" $W $H $SIZE $MARGIN - session "$FONT" 2>&1); se=$?
    printf '%s\t%d\t%s\t%d\t%s\n' "$name" $fe "$(tail -1 <<<"$f" | cut -c1-80)" $se "$(tail -1 <<<"$s" | cut -c1-80)" >>"$out/wave2.tsv"
done
cat "$out/report.txt"

for engine in sanguine blaze; do
    python3 -c "import json,sys; r=json.load(open(sys.argv[1])); sys.exit(r['text']['passed']!=r['text']['total'])" \
        "$out/results/$engine-plain.json" || { echo "FAIL: plain control fails on $engine"; fail=1; }
done
: >"$out/selftest.txt"
for e in "$here"/refs/*.expect.json; do
    name=$(basename "$e" .expect.json)
    echo "== $name" >>"$out/selftest.txt"
    python3 -I "$here/check.py" selftest "$e" "$out/obs/blaze/$name" >>"$out/selftest.txt" || { echo "FAIL: a damage to $name passed"; fail=1; }
done
python3 -I "$here/check.py" summary "$out"/results/sanguine-*.json "$out"/results/blaze-*.json >"$out/summary.md"
echo; cat "$out/selftest.txt"; echo; column -t -s $'\t' "$out/wave2.tsv"; echo; cat "$out/summary.md"
exit $fail
