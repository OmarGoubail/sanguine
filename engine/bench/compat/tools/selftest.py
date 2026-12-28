"""Proves that missing glyphs, picture placeholders and the engine's own page text cannot pass as a drawing.

usage: python3 -I bench/compat/tools/selftest.py      (after bench/compat/check.py, which leaves the probe output)

For every check that passes on Sanguine, it rewrites the probe output three ways and runs the check again:

  tofu     every glyph becomes glyph 0, the missing-glyph box; checks that read glyphs must now fail
  crossed  every picture box becomes a crossed frame; checks that read pixels of a picture must now fail
  textonly every glyph is removed and only Reader.page_text is left; checks that read glyphs must now fail

and, for `glyphs` checks, moves glyphs the way a shaping bug would; each must now fail:

  dropmark  zero-width glyphs (marks, dots) are not drawn          (only when HarfBuzz draws one)
  movemark  zero-width glyphs move 0.15 em to the right            (only when HarfBuzz draws one)
  raisemark zero-width glyphs are raised 0.15 em more              (only when HarfBuzz draws one)
  movebase  every second glyph with an advance moves 0.15 em right
  mirror    each line is drawn mirrored, as logical order would be in right-to-left text

It exits 1 and names each check that still passes.
"""
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check  # noqa: E402
import corpus  # noqa: E402

GLYPH_CHECKS = {"drawn", "chars", "visual", "style", "size", "same_line", "above", "apart", "left_of", "aligned",
                "x_between", "right_edge", "centered", "y_min", "width", "glyphs", "order", "no_tofu"}
PIXEL_CHECKS = {"ink", "ocr"}


def mutate(src, dst, how):
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst)
    rows, bases = [], [0]
    for line in open(os.path.join(src, "probe.tsv"), encoding="utf-8").read().splitlines():
        f = line.split("\t")
        if how == "tofu" and f[0] in ("g", "hyphen") and f[2] != "0":
            f[2] = "0"
        if how == "crossed" and f[0] == "picture":
            f[6] = "crossed"
        if how == "textonly" and f[0] in ("g", "hyphen"):
            continue
        if how == "remove_indent" and f[0] == "g":
            f[3] = str(int(f[3]) + int(1.5 * int(f[7])))
        if f[0] == "g" and how in ("dropmark", "movemark", "raisemark", "movebase"):
            adv, size = int(f[6]), int(f[7])
            if adv == 0 and how == "dropmark":
                continue
            if adv == 0 and how == "movemark":
                f[3] = str(int(f[3]) + int(0.15 * size))
            if adv == 0 and how == "raisemark":
                f[5] = str(int(f[5]) + int(0.15 * size))
            if adv > 0 and how == "movebase":
                bases[0] += 1
                if bases[0] % 2 == 0:
                    f[3] = str(int(f[3]) + int(0.15 * size))
        rows.append("\t".join(f))
    if how == "mirror":
        lines = {}
        for f in (r.split("\t") for r in rows):
            if f[0] == "g":
                k = (f[4], f[8])
                lo, hi = lines.get(k, (10 ** 9, -10 ** 9))
                lines[k] = (min(lo, int(f[3])), max(hi, int(f[3]) + int(f[6])))
        out = []
        for r in rows:
            f = r.split("\t")
            if f[0] == "g":
                lo, hi = lines[(f[4], f[8])]
                f[3] = str(lo + hi - int(f[3]) - int(f[6]))
            out.append("\t".join(f))
        rows = out
    open(os.path.join(dst, "probe.tsv"), "w", encoding="utf-8").write("\n".join(rows) + "\n")


def main():
    survived, tried, counts = [], 0, {}
    for case in corpus.load_cases():
        out = os.path.join(corpus.BUILD, "pages", case["id"])
        unpacked = os.path.join(corpus.BUILD, "unpacked", case["id"])
        if case.get("negative") or not os.path.exists(os.path.join(out, "probe.tsv")):
            continue
        try:
            base = check.read_probe(out, case["spine"], unpacked)
        except Exception:
            continue
        ctx = {"hb": check.hb_index(case["id"]), "font_path": check.font_resolver(case, None), "reader_cmap": None}
        for n, c in enumerate(case["checks"]):
            ok, _ = check.run_check(base, c, ctx)
            if not ok:
                continue
            hb_ref = ctx["hb"].get(("glyphs", c.get("text")), {})
            has_mark = any(g["x_advance"] == 0 for g in hb_ref.get("glyphs", []))
            shaping = [(m, {"glyphs"}) for m in ("movebase", "mirror")] + \
                ([(m, {"glyphs"}) for m in ("dropmark", "movemark", "raisemark")] if has_mark else [])
            if "reader_first_line_indent_em" in c:
                shaping.append(("remove_indent", {"right_edge"}))
            for how, kinds in [("tofu", GLYPH_CHECKS), ("textonly", GLYPH_CHECKS - {"no_tofu"}), ("crossed", PIXEL_CHECKS)] + shaping:
                if c["type"] not in kinds:
                    continue
                if how == "crossed" and not base.pictures:
                    continue
                dst = os.path.join(corpus.BUILD, "selftest", how, case["id"])
                mutate(out, dst, how)
                d = check.read_probe(dst, case["spine"], unpacked)
                tried += 1
                counts[how] = counts.get(how, 0) + 1
                ok2, msg = check.run_check(d, c, ctx)
                if ok2:
                    survived.append(f"{how}: {case['id']} #{n + 1} {check.describe(c)} still passes: {msg}")
    for how in sorted(counts):
        print(f"  {how}: {counts[how]} runs")
    print(f"{tried} mutated runs of passing checks; {len(survived)} still pass")
    for s in survived:
        print("  " + s)
    sys.exit(1 if survived else 0)


if __name__ == "__main__":
    main()
