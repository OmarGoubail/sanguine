#!/usr/bin/env bash
# Draws each SVG with svgdraw and with librsvg's rsvg-convert at the same size, both reduced to the same gray
# (Rec. 709 luma over white), and reports how far they differ. Writes OUT/NAME.png: ours, librsvg's, and their
# difference magnified four times.
#
# usage: SCALE=K tools/svgdraw/compare.sh OUT FILE.svg...   (SCALE, 1 by default, multiplies each file's own size)
# With SVGDRAW_FONT=PREFIX, svgdraw sets labels in PREFIX-Regular.ttf and its styles, and librsvg gets the same
# faces for every family.
# A drawing passes when its mean difference is under 1.5 and under 1% of its pixels differ by more than 64.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$1
shift
mkdir -p "$out"
blood build svgdraw.main -o build/svgdraw >/dev/null
if [ -n "${SVGDRAW_FONT:-}" ]; then
    family=$(fc-scan --format '%{family[0]}' "$SVGDRAW_FONT-Regular.ttf")
    dir=$(cd "$(dirname "$SVGDRAW_FONT")" && pwd)
    mkdir -p "$out/fc"
    cat >"$out/fc/fonts.conf" <<EOF
<?xml version="1.0"?>
<fontconfig><dir>$dir</dir><cachedir>$PWD/$out/fc/cache</cachedir>
<match target="pattern"><edit name="family" mode="assign" binding="strong"><string>$family</string></edit></match>
</fontconfig>
EOF
    export FONTCONFIG_FILE=$PWD/$out/fc/fonts.conf
fi
for f in "$@"; do
    n=$(basename "$f" .svg)
    if ! ./build/svgdraw "$f" "$out/$n.pgm" "${SCALE:-1}" >"$out/$n.txt" 2>&1; then
        echo "$n: not drawn: $(cat "$out/$n.txt")"
        continue
    fi
    size=$(head -c 40 "$out/$n.pgm" | head -1 | cut -d' ' -f2,3)
    w=${size% *}
    h=${size#* }
    rsvg-convert -w "$w" -h "$h" -b white "$f" -o "$out/$n.rsvg.png" 2>/dev/null || { echo "$n: librsvg failed"; continue; }
    python3 -I - "$out/$n" "$(tail -n +2 "$out/$n.txt" | grep -v '^  label' | tr '\n' ' ')" <<'PY'
import sys
import numpy as np
from PIL import Image
base, notes = sys.argv[1], sys.argv[2].strip()
ours = np.asarray(Image.open(base + ".pgm"), dtype=np.float64)
ref = Image.open(base + ".rsvg.png").convert("RGBA")
rgba = np.asarray(ref, dtype=np.float64) / 255.0
a = rgba[..., 3:4]
rgb = rgba[..., :3] * a + (1.0 - a)
theirs = (rgb @ np.array([0.2126, 0.7152, 0.0722])) * 255.0
d = np.abs(ours - theirs)
mean, worst, far = d.mean(), d.max(), (d > 64).mean() * 100
ok = mean < 1.5 and far < 1.0
name = base.rsplit("/", 1)[-1]
print(f"{name}: {'pass' if ok else 'FAIL'} mean {mean:.2f} max {worst:.0f} far {far:.2f}%" + (f"  [{notes}]" if notes else ""))
side = np.concatenate([ours, np.full((ours.shape[0], 4), 128.0), theirs, np.full((ours.shape[0], 4), 128.0), 255.0 - np.clip(d * 4, 0, 255)], axis=1)
Image.fromarray(side.round().astype(np.uint8), "L").save(base + ".png")
PY
done
