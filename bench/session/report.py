#!/usr/bin/env python3
"""Summarises the raw lifecycle runs that bench/session/run.sh writes.

usage: python3 -I bench/session/report.py RAW_DIR ROUNDS

RAW_DIR holds ENGINE-N.txt, one per process, with the lines of tools/session and bench/session/cre.cpp.
An operation of Blaze or CREngine is ranked against Sanguine only when each sampled state has the same
nonempty text after whitespace normalization, no page that must come back differs,
and both engines support it. Unmatched and unsupported operations are listed apart with their raw numbers.
"""
import glob
import os
import re
import sys

ENGINES = [("sanguine", "Sanguine"), ("blaze", "Blaze"), ("cre", "KOReader CREngine")]
OPS = [("open", ["open"], "cold process, warm OS cache: the first open in a new process"),
       ("turn", ["turn_next", "turn_back"], "next page, then back"),
       ("jump", ["jump_away", "jump_back"], "to the start of chapter 0, then back to the open page"),
       ("resize", ["resize_bigger", "resize_back"], "font size +4, then back"),
       ("viewport", ["viewport_landscape", "viewport_portrait"], "1648x1236, then back"),
       ("font", ["font_other", "font_back"], "Noto Serif, then Literata"),
       ("reopen", ["reopen"], "open the book again at the bookmark, in the same process"),
       ("reopen_cache", [], "open from a saved layout cache")]
FRAME_US = 16700


def read(raw):
    """Per engine: samples by op (a list per process), texts by label (a set), mismatches, unsupported, memory."""
    out = {}
    for key, _ in ENGINES:
        e = {"samples": {}, "texts": {}, "mismatch": set(), "unsupported": {}, "memory": {}, "scope": "", "processes": 0}
        for path in sorted(glob.glob(os.path.join(raw, key + "-*.txt"))):
            if os.path.getsize(path) == 0:
                continue
            e["processes"] += 1
            per = {}
            for line in open(path, encoding="utf-8", errors="replace"):
                kind, _, rest = line.rstrip("\n").partition(" ")
                if kind == "sample":
                    op, value = rest.split(" ")
                    per.setdefault(op, []).append(int(value))
                elif kind == "text":
                    label, _, text = rest.partition(" ")
                    e["texts"].setdefault(label, set()).add(" ".join(text.split()))
                elif kind == "mismatch":
                    e["mismatch"].add(rest)
                elif kind == "unsupported":
                    op, _, why = rest.partition(" ")
                    e["unsupported"][op] = why
                elif kind == "memory":
                    m = re.match(r"(\w+) rss (\d+) kB peak (\d+) kB", rest)
                    if m:
                        e["memory"].setdefault(m.group(1), []).append((int(m.group(2)), int(m.group(3))))
                elif kind == "scope":
                    e["scope"] = rest
            for op, values in per.items():
                e["samples"].setdefault(op, []).append(values)
        out[key] = e
    return out


def rank(xs, q):
    """Nearest-rank percentile of a sorted list."""
    return xs[max(0, -(-len(xs) * q // 100) - 1)]


def stats(runs):
    all_ = sorted(v for r in runs for v in r)
    first = sorted(r[0] for r in runs)
    later = sorted(v for r in runs for v in r[1:])
    s = {"n": len(all_), "median": rank(all_, 50), "p95": rank(all_, 95), "max": all_[-1],
         "frame": sum(1 for v in all_ if v <= FRAME_US) / len(all_), "first": rank(first, 50)}
    s["later_p95"] = rank(later, 95) if later else None
    return s


def ms(us):
    return "%.3f" % (us / 1000.0)


def ends(text):
    return text[:40], text[-40:]


def compare(engine, sanguine, labels):
    """Why an engine's pages differ from Sanguine's in the states of one operation, or []."""
    why = []
    for label in labels:
        a, b = sanguine["texts"].get(label), engine["texts"].get(label)
        if not a or not b or "" in a or "" in b:
            why.append("%s: no page text" % label)
        elif len(a) > 1 or len(b) > 1:
            why.append("%s: page text changes between processes" % label)
        else:
            (x,), (y,) = a, b
            hx, tx = ends(x)
            hy, ty = ends(y)
            if hx != hy and tx != ty:
                why.append('%s: starts "%s" and ends "%s", Sanguine "%s" and "%s"' % (label, hy, ty, hx, tx))
            elif hx != hy:
                why.append('%s: starts "%s", Sanguine "%s"' % (label, hy, hx))
            elif tx != ty:
                why.append('%s: ends "%s", Sanguine "%s"' % (label, ty, tx))
            elif x != y:
                why.append('%s: text differs inside the page' % label)
    return why


def main(raw, rounds):
    data = read(raw)
    print("%s rounds of each operation in every process; each round changes the page and changes it back" % rounds)
    print("state: the OS file cache is warm (one untimed process per engine first); `open` is the only cold-process"
          " sample; every other sample runs in a warm process, and `first` gives the median of each process's"
          " first sample of that operation")
    print("times are engine-only: inside the process, from the request to the drawn page, in ms;"
          " p95 is nearest-rank; frame = share of samples within 16.7 ms")
    for key, name in ENGINES:
        e = data[key]
        print("  %s: %d processes; %s" % (name, e["processes"], e["scope"]))
    s = data["sanguine"]
    ranked, unmatched, unsupported = [], [], []
    rows = {}
    for op, labels, what in OPS:
        for key, name in ENGINES:
            e = data[key]
            if op in e["unsupported"] or not e["samples"].get(op):
                unsupported.append((op, name, e["unsupported"].get(op, "no samples")))
                continue
            st = stats(e["samples"][op])
            rows[(op, key)] = st
            bad = sorted(m for m in e["mismatch"] if m.split(" ")[0] in labels)
            if key == "sanguine":
                if bad:
                    unmatched.append((op, name, st, ["page did not come back: " + m for m in bad]))
                continue
            why = compare(e, s, labels) + ["page did not come back: " + m for m in bad]
            if op in s["unsupported"] or not s["samples"].get(op):
                why.append("Sanguine does not support it")
            if any(m.split(" ")[0] in labels for m in s["mismatch"]):
                why.append("Sanguine's page did not come back")
            if why:
                unmatched.append((op, name, st, why))
            else:
                ranked.append((op, name, st, st["median"] / stats(s["samples"][op])["median"]))

    def line(st):
        return "n %5d  median %8s  p95 %8s  max %8s  first %8s  frame %5.1f%%" % (
            st["n"], ms(st["median"]), ms(st["p95"]), ms(st["max"]), ms(st["first"]), st["frame"] * 100)

    print("\nSanguine, every operation (reference for ranking)")
    for op, labels, what in OPS:
        if (op, "sanguine") in rows:
            print("  %-9s %s   %s" % (op, line(rows[(op, "sanguine")]), what))
    if ("resize", "sanguine") in rows:
        st = rows[("resize", "sanguine")]
        print("  Sanguine resize, engine-only: p95 %s ms over %d samples; %.1f%% within 16.7 ms; worst %s ms"
              % (ms(st["p95"]), st["n"], st["frame"] * 100, ms(st["max"])))
    print("\nRanked: same passage as Sanguine in every state of the operation")
    if not ranked:
        print("  none")
    for op, name, st, ratio in ranked:
        print("  %-9s %-18s %s   %.2fx Sanguine's median" % (op, name, line(st), ratio))
    print("\nNot ranked: the passage differs or a page did not come back; raw numbers only")
    if not unmatched:
        print("  none")
    for op, name, st, why in unmatched:
        print("  %-9s %-18s %s" % (op, name, line(st)))
        for w in why:
            print("            %s" % w)
    print("\nUnsupported")
    for op, name, why in unsupported:
        print("  %-12s %-18s %s" % (op, name, why))
    print("\nMemory, median over processes, MiB: resident after open, resident at the end, peak")
    for key, name in ENGINES:
        m = data[key]["memory"]
        if "open" in m and "end" in m:
            med = lambda xs: sorted(xs)[len(xs) // 2] / 1024.0
            print("  %-18s rss open %6.2f  rss end %6.2f  peak %6.2f" % (
                name, med([r for r, _ in m["open"]]), med([r for r, _ in m["end"]]), med([p for _, p in m["end"]])))
    print("\nPassages, Sanguine's page in each state")
    for _, labels, _ in OPS:
        for label in labels:
            t = data["sanguine"]["texts"].get(label)
            if t:
                h, tl = ends(sorted(t)[0])
                print('  %-19s starts "%s", ends "%s"' % (label, h, tl))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
