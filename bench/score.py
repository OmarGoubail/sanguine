"""Scores how evenly Sanguine and Blaze set justified text. Lower is better in every row.

usage: score.py BLAZE_DIR FONT_SIZE BOOK...   (needs uharfbuzz; build tools/render and bench/blaze.cpp first)
A gap is the space between two words, as a multiple of the font's own space. Only full lines in the upright face count.
"""
import pathlib, statistics as st, subprocess, sys, tempfile
import uharfbuzz as hb
root = pathlib.Path(__file__).resolve().parent.parent
blaze = pathlib.Path(sys.argv[1]).resolve()
size = int(sys.argv[2])
job = [str(root / "assets/fonts/Literata"), "1236", "1648", str(size), "96"]
font = hb.Font(hb.Face(hb.Blob.from_file_path(job[0] + "-Regular.ttf")))
def advance(text):
    b = hb.Buffer(); b.add_str(text); b.guess_segment_properties(); hb.shape(font, b, {})
    return sum(p.x_advance for p in b.glyph_positions) * size / font.face.upem
space = advance(" ")
def gap(row):
    if len(row) == 5: return int(row[4]) / 1000
    text = row[5].strip()
    n = text.count(" ") + text.count("\u00a0")
    return 1 + (int(row[4]) - advance(text + "-" * int(row[2]))) / n / space if n else 0
def score(path):
    # Blaze keeps the blank spacer lines that some books put between chapters; Sanguine drops them.
    paras = [[r.split("\t") for r in p.split("\n") if r and (r.count("\t") == 4 or r.split("\t")[5].strip())] for p in path.read_text().split("\n\n")]
    paras = [p for p in paras if p and p[0][0] == str(size)]
    full = [r for p in paras for r in p if r[1] == "1" and r[3] == "0"]
    gaps = [g for g in map(gap, full) if g]
    # Sanguine leaves a line unjustified when its gaps would be too wide; its gap is then exactly one space.
    short = sum(len(r) == 5 and r[4] == "0" for r in full)
    ladders = []
    for p in paras:
        run = 0
        for r in p + [["", "", "0"]]:
            if r[2] == "1": run += 1
            elif run: ladders.append(run); run = 0
    total = sum(map(len, paras))
    per = lambda n, of: 1000 * n / of
    return {"lines": total, "mean distance from a normal gap": st.mean(abs(g - 1) for g in gaps),
            "gap changes between lines": st.mean(abs(a - b) for a, b in zip(gaps, gaps[1:])),
            "lines per 1000 with gaps over 2x": per(sum(g > 2 for g in gaps), len(gaps)),
            "lines per 1000 with gaps over 3x": per(sum(g > 3 for g in gaps), len(gaps)),
            "lines per 1000 with gaps under 0.8x": per(sum(g < .8 for g in gaps), len(gaps)),
            "widest gap": max(gaps),
            "lines per 1000 that stop short": per(short, len(full)),
            "hyphens per 1000 lines": per(sum(ladders), total),
            "stacks of 3+ hyphens per 1000 lines": per(sum(l > 2 for l in ladders), total),
            "longest hyphen stack": max(ladders, default=0)}
with tempfile.TemporaryDirectory() as t:
    for book in [str(pathlib.Path(b).resolve()) for b in sys.argv[3:]]:
        subprocess.run([root / "build/render", book, *job, f"{t}/s-"], check=True, capture_output=True)
        subprocess.run(["./drive", book, *job, "-1", "-", "0", f"{t}/b.tsv"], cwd=blaze, check=True, capture_output=True)
        a, b = score(pathlib.Path(t, "s-lines.tsv")), score(pathlib.Path(t, "b.tsv"))
        print(pathlib.Path(book).name)
        for k in a: print(f"  {k:38} Sanguine {a[k]:9.2f}  Blaze {b[k]:9.2f}")
