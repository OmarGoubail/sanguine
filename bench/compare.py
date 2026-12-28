"""Alternates Sanguine and Blaze on one core, each job in a new process, and prints medians and peak memory.

usage: compare.py BLAZE_DIR BOOK [RUNS]
BLAZE_DIR holds a build of Kobalt's Blaze in out/, bench/blaze.cpp built as drive, and hyph/.
"""
import os, pathlib, re, statistics as st, subprocess, sys
root = pathlib.Path(__file__).resolve().parent.parent
blaze, book, runs = pathlib.Path(sys.argv[1]).resolve(), str(pathlib.Path(sys.argv[2]).resolve()), int(sys.argv[3]) if len(sys.argv) > 3 else 15
job = [str(root / "assets/fonts/Literata"), "1236", "1648", "44", "96"]
pin = ["taskset", "-c", "8"]
def run(cmd, cwd):
    """Returns the program's output and its peak memory in MB."""
    p = subprocess.Popen(pin + cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    out = p.stdout.read()
    _, status, usage = os.wait4(p.pid, 0)
    if status: sys.exit(f"{cmd[0]} failed")
    return out, usage.ru_maxrss / 1024
def num(pat, s): return int(re.search(pat, s)[1]) / 1000
rows = {k: ([], []) for k in ["first page, ms", "next page, ms", "whole book, ms", "font size change, ms", "memory, first page, MB", "memory, whole book, MB"]}
def add(who, names, values):
    for k, v in zip(names, values): rows[k][who].append(v)
early, late = ["first page, ms", "next page, ms", "memory, first page, MB"], ["whole book, ms", "font size change, ms", "memory, whole book, MB"]
pages = [0, 0]
def ours():
    s, mb = run([str(root / "build/render"), book, *job, "-", "first"], root)
    add(0, early, [num(r"first page (\d+)", s), num(r"next page (\d+)", s), mb])
    s, mb = run([str(root / "build/render"), book, *job, "-"], root)
    add(0, late, [num(r"whole book (\d+)", s), num(r"font size change (\d+)", s), mb])
    pages[0] = int(re.search(r"pages (\d+)", s)[1])
    return int(re.search(r"chapters (\d+)", s)[1]) // 2
def theirs(mid):
    s, mb = run(["./drive", book, *job, str(mid), "-", "0"], blaze)
    add(1, early, [num(r"total (\d+)", s), num(r"next draw (\d+)", s), mb])
    s, mb = run(["./drive", book, *job, "-1", "-", "0"], blaze)
    add(1, late, [num(r"load (\d+)", s) + num(r"layout (\d+)", s), num(r"change (\d+)", s), mb])
    pages[1] = int(re.search(r"pages (\d+)", s)[1])
for i in range(runs):
    if i % 2: theirs(mid); ours()
    else: mid = ours(); theirs(mid)
print(f"{pathlib.Path(book).name}: {runs} runs, pages Sanguine {pages[0]}, Blaze {pages[1]}")
for k, (a, b) in rows.items():
    wins = sum(x < y for x, y in zip(a, b))
    print(f"{k:22} Sanguine {st.median(a):8.2f}  Blaze {st.median(b):8.2f}  {st.median(b)/st.median(a):5.1f}x  better in {wins}/{runs}")
