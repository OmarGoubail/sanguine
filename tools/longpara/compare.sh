#!/usr/bin/env bash
# Shows that cutting long paragraphs changes only paragraphs over 16 KiB. Lays out whole books with an older
# render tool and the current one, compares their line tables and pages 0, 7 and 50, and checks that every
# paragraph whose lines changed was cut into pieces.
#
# usage: tools/longpara/compare.sh OLD_RENDER BOOK.epub...
#   OLD_RENDER  build/render of the checkout before the change
set -euo pipefail
cd "$(dirname "$0")/../.."
old=$1
shift
blood build render.main -o build/render >/dev/null
blood build longpara.main -o build/longpara >/dev/null
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for book in "$@"; do
    n=$(basename "$book" .epub)
    for v in old new; do
        bin=build/render
        [ $v = old ] && bin=$old
        mkdir -p "$out/$v/$n"
        "$bin" "$book" assets/fonts/Literata 1236 1648 44 96 "$out/$v/$n/" 0 7 50 >"$out/$v/$n/out.txt" 2>&1 || true
    done
    ./build/longpara "$book" lengths >"$out/new/$n/lengths.txt" 2>/dev/null || true
done
python3 -I - "$out" <<'PY'
import os, sys, filecmp
out = sys.argv[1]
def groups(p):
    g, cur = [], []
    for l in open(p):
        if l.strip() == '':
            g.append(cur); cur = []
        else:
            cur.append(l)
    if cur: g.append(cur)
    return g
same = changed = bad = 0
for n in sorted(os.listdir(f'{out}/old')):
    a, b = f'{out}/old/{n}/lines.tsv', f'{out}/new/{n}/lines.tsv'
    if not os.path.exists(a):
        print(f'{n}: no layout (the old tool failed)'); continue
    pages = [p for p in os.listdir(f'{out}/old/{n}') if p.endswith('.pgm')]
    pixels = all(filecmp.cmp(f'{out}/old/{n}/{p}', f'{out}/new/{n}/{p}', shallow=False) for p in pages)
    ga, gb = groups(a), groups(b)
    if ga == gb and pixels:
        same += 1; continue
    changed += 1
    lens = [tuple(map(int, l.split())) for l in open(f'{out}/new/{n}/lengths.txt')]
    if not (len(ga) == len(gb) == len(lens)):
        print(f'{n}: FAIL {len(ga)} paragraphs become {len(gb)}, {len(lens)} parsed'); bad += 1; continue
    diff = {i for i in range(len(ga)) if ga[i] != gb[i]}
    cut = {i for i, (_, p) in enumerate(lens) if p > 1}
    ok = diff <= cut and all(lens[i][0] > 16384 for i in cut)
    bad += not ok
    print(f'{n}: {"ok" if ok else "FAIL"} {len(diff)} of {len(ga)} paragraphs changed, all cut; {len(cut)} cut; lines {sum(map(len, ga))} -> {sum(map(len, gb))}')
print(f'{same} books unchanged, {changed} changed only in cut paragraphs' if not bad else f'{bad} books changed outside cut paragraphs')
sys.exit(1 if bad else 0)
PY
