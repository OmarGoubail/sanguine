"""Proves that missing glyphs, picture placeholders and the engine's own page text cannot pass as a drawing.

usage: python3 -I bench/compat/tools/selftest.py      (after bench/compat/check.py, which leaves the probe output)

For every check that passes on Sanguine, it rewrites the probe output three ways and runs the check again:

  tofu     every glyph becomes glyph 0, the missing-glyph box; checks that read glyphs must now fail
  crossed  every picture box becomes a crossed frame; checks that read pixels of a picture must now fail
  textonly every glyph is removed and only Reader.page_text is left; checks that read glyphs must now fail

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
    rows = []
    for line in open(os.path.join(src, "probe.tsv"), encoding="utf-8").read().splitlines():
        f = line.split("\t")
        if how == "tofu" and f[0] in ("g", "hyphen") and f[2] != "0":
            f[2] = "0"
        if how == "crossed" and f[0] == "picture":
            f[6] = "crossed"
        if how == "textonly" and f[0] in ("g", "hyphen"):
            continue
        rows.append("\t".join(f))
    open(os.path.join(dst, "probe.tsv"), "w", encoding="utf-8").write("\n".join(rows) + "\n")


def main():
    survived, tried = [], 0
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
            for how, kinds in (("tofu", GLYPH_CHECKS), ("textonly", GLYPH_CHECKS - {"no_tofu"}), ("crossed", PIXEL_CHECKS)):
                if c["type"] not in kinds:
                    continue
                if how == "crossed" and not base.pictures:
                    continue
                dst = os.path.join(corpus.BUILD, "selftest", how, case["id"])
                mutate(out, dst, how)
                d = check.read_probe(dst, case["spine"], unpacked)
                tried += 1
                ok2, msg = check.run_check(d, c, ctx)
                if ok2:
                    survived.append(f"{how}: {case['id']} #{n + 1} {check.describe(c)} still passes: {msg}")
    print(f"{tried} mutated runs of passing checks; {len(survived)} still pass")
    for s in survived:
        print("  " + s)
    sys.exit(1 if survived else 0)


if __name__ == "__main__":
    main()
