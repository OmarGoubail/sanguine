"""Alternates Sanguine and Blaze on one core and prints medians.

usage: compare.py BLAZE_DIR BOOK [RUNS]
BLAZE_DIR holds a build of Kobalt's Blaze in out/, bench/blaze.cpp built as drive, and hyph/.
"""
import re, statistics as st, subprocess, sys, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
blaze, book, runs = pathlib.Path(sys.argv[1]).resolve(), str(pathlib.Path(sys.argv[2]).resolve()), int(sys.argv[3]) if len(sys.argv) > 3 else 15
job = [str(root / "assets/fonts/Literata"), "1236", "1648", "44", "96"]
pin = ["taskset", "-c", "8"]
def run(cmd, cwd): return subprocess.run(pin + cmd, cwd=cwd, capture_output=True, text=True, check=True).stdout
def num(pat, s): return int(re.search(pat, s)[1]) / 1000
rows = {k: ([], []) for k in ["first page", "next page", "whole book", "font size change"]}
pages = [0, 0]
for i in range(runs):
    def ours():
        s = run([str(root / "build/render"), book, *job, "-"], root)
        rows["first page"][0].append(num(r"first page (\d+)", s))
        rows["next page"][0].append(num(r"next page (\d+)", s))
        rows["whole book"][0].append(sum(num(p + r" (\d+) us", s) for p in ["open", "parse", "prepare", "layout"]))
        rows["font size change"][0].append(num(r"font size change (\d+)", s))
        pages[0] = int(re.search(r"pages (\d+)", s)[1])
        return int(re.search(r"chapters (\d+)", s)[1])
    def theirs(mid):
        s = run(["./drive", book, *job, "-1", "-", "0"], blaze)
        rows["whole book"][1].append(num(r"load (\d+)", s) + num(r"layout (\d+)", s))
        rows["font size change"][1].append(num(r"change (\d+)", s))
        pages[1] = int(re.search(r"pages (\d+)", s)[1])
        s = run(["./drive", book, *job, str(mid), "-", "0"], blaze)
        rows["first page"][1].append(num(r"total (\d+)", s))
        rows["next page"][1].append(num(r"next draw (\d+)", s))
    if i % 2: theirs(mid); ours()
    else: mid = ours() // 2; theirs(mid)
print(f"{pathlib.Path(book).name}: {runs} runs, pages Sanguine {pages[0]}, Blaze {pages[1]}")
for k, (a, b) in rows.items():
    wins = sum(x < y for x, y in zip(a, b))
    print(f"{k:17} Sanguine {st.median(a):8.2f} ms  Blaze {st.median(b):8.2f} ms  {st.median(b)/st.median(a):5.1f}x  faster in {wins}/{runs}")
