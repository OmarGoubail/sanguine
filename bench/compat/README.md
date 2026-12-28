# Compatibility corpus

This corpus checks what Sanguine draws on difficult books against independent references. It covers CSS inheritance, embedded fonts, font fallback, tables, floats, SVG, bidi, Arabic, Indic scripts, MathML and ruby. Wave three owns JPEG, PNG, notes and navigation, so they are left out here.

Every check runs twice: once on Sanguine's pages, and once on a reference. A check counts as a finding only when the reference passes it and Sanguine fails it. When the reference fails a check, the check is broken and the run fails.

```sh
bench/compat/run.sh                 # build the probe, run every case, then the self-test; seconds once built
bench/compat/run.sh --only svg-text # one case
bench/compat/run.sh --write-baseline
bench/compat/fetch.sh               # download the pinned real books, once
python3 -I bench/compat/tools/ref.py [CASE...]   # refresh references; needs Chromium and HarfBuzz
python3 -I bench/compat/tools/fonts.py           # refresh the vendored fonts from /usr/share/fonts
```

`run.sh` needs `blood`, Python 3 with fontTools and Pillow, and `tesseract`. It does not need the network, Chromium or HarfBuzz, because the references are committed. It exits 1 on a regression against `baseline.tsv`, a broken check, a missing book, a probe crash or a self-test survivor. It writes `build/compat/report.md`, the probe output and page images under `build/compat/pages/ID/`, and side-by-side images under `build/compat/side/ID.png`.

## How a check sees a page

```text
 case (XHTML + case.json)            real book (books.tsv, sha256)          W3C epub-tests (w3c/)
            \                               |                                 /
             +--------- EPUB, built with fixed times: the same sources give the same bytes ---------+
                         |                                                    |
     probe: Book.read_at, Reader.draw, page_text,             Chromium 159 renders the chapter file
     load_pictures after each turn, page_glyphs,              at the same page size and reader font
     page_pictures                                            (refs/chromium/ID.json + ID.png)
                         |                                                    |
                         +---------- the same check on both ----------------+
                                                 |
                          catches (ref passes, Sanguine fails) / passes / broken
```

The probe follows a reader through the visible pages of each spine item. For each page it records:

- the page image, after `load_pictures`
- `Reader.page_text`
- every glyph, with its face, glyph id and pen position
- every picture box, with what Sanguine painted there

The checker reads each glyph's text from the font that drew it: the cmap, then the font's substitutions. It never takes that text from the engine's source text.

Two rules stop a placeholder from passing as the real drawing:

| Placeholder | What it reads as | Effect |
| --- | --- | --- |
| Missing-glyph box (glyph 0) | `�` | It cannot match a character |
| Crossed frame (failed decode) or light frame (not loaded) | A failed picture | Every `ink` and `ocr` check over that box fails, whatever its ink |

`tools/selftest.py` proves both rules. It rewrites the probe output of every passing check in several ways: all glyphs become glyph 0, all pictures become crossed frames, only `page_text` is left, a mark is dropped, moved or raised, every second base moves 0.15 em, or each line is mirrored. It then requires every affected check to fail. Two negative-control cases add the same proof with real books: a broken PNG and Arabic set in Literata.

Each case sets one reader family. `literata` is the app default. `dejavu` covers Latin, Hebrew and Arabic. `arabic`, `deva`, `tamil` and `cjk` are Noto subsets. A shaping test therefore does not depend on fallback.

## Checks

| Type | Passes when | Reference |
| --- | --- | --- |
| `drawn`, `absent`, `order`, `chars` | The text is drawn or not drawn, in order, or every character appears; compared after NFKC with no spaces | Chromium |
| `visual` | One line reads the text left to right, for bidi | Chromium |
| `style`, `size` | The text is italic or bold, or has a size relative to the body | Chromium |
| `same_line`, `above`, `apart`, `left_of`, `aligned`, `x_between`, `right_edge`, `centered`, `y_min` | Geometry: rows, columns, floats, scripts, ruby, alignment | Chromium |
| `width` | The text's width in ems matches HarfBuzz in the named font, within 3 to 6 %. The check is broken when the reader font would match too | HarfBuzz and Chromium |
| `glyphs` | Each HarfBuzz glyph is drawn with the same glyph id at HarfBuzz's pen place: x and raise within 0.03 em (plus 0.012 em per base glyph of justification drift in `contains` mode). Order among glyphs at one place is not compared. Whole-line mode also fails on extra glyphs | HarfBuzz |
| `no_tofu` | No missing-glyph box is drawn | Sanguine only |
| `ink`, `ocr` | A painted picture covers the box, and it has ink or Tesseract reads the words | Chromium screenshot |

Locators such as `after` (start after this text) and `near` (find `b` after `a`) keep a short token from matching somewhere else.

## Cases

| Feature | Synthetic cases | Real and W3C cases |
| --- | --- | --- |
| css-inheritance | `css-*`: `<style>` element, descendant and child selectors, `inherit` and `initial`, `display: none` and `hidden`, `text-transform`, `font-size`, `text-align`, `@media` and `@supports`, `::before` and `<q>`, `<pre>`; controls for tag and class inheritance and for specificity | |
| embedded-fonts | `font-*`: TTF, WOFF, WOFF2, font stack, bold face, IDPF obfuscation | `wasteland-otf`, `-woff`, `-otf-obf`; `w3c-fonts-tt`, `-woff`, `-woff2`, `w3c-font-obfuscation` |
| font-fallback | `fallback-*`: other scripts in Literata, a gap in an embedded font, control for combining marks | `regime-arabic-fallback`, `mahabharata-fallback` |
| tables | `table-grid`, `table-sections` | |
| floats | `float-sidebar`, `float-dropcap` | |
| svg | `svg-inline-shape`, `svg-text`, `svg-in-spine`, `svg-img` | `svg-in-spine-cover`, `w3c-svg-spine`, `w3c-svg-embedded` |
| bidi | `bidi-override` (Latin only), `bidi-hebrew-in-latin`, `bidi-rtl-paragraph` | `regime-arabic-layout`, `israelsailing-hebrew` |
| arabic | `arabic-in-latin`, `arabic-shaping` (joining, lam-alef, harakat) | `regime-arabic-shaping` |
| indic | `indic-devanagari` (i-matra, conjunct, reph), `indic-tamil` (two-part vowels) | `mahabharata-devanagari` |
| mathml | `math-scripts`, `math-fraction` (and `<annotation>`) | `linear-algebra-math`, `w3c-mathml` |
| ruby | `ruby-latin`, `ruby-cjk` | `hefty-water-ruby` |
| harness | `control-broken-picture`, `control-tofu`, `control-arabic-isolated` (isolated Arabic forms): negative controls that must fail | |

`baseline.tsv` records each check at Sanguine `4e4ab10`, with the probe accessors added in `pkg/sanguine`.

## Fixtures and licenses

| What | Where | License |
| --- | --- | --- |
| Synthetic chapters and case files | `cases/` | Written for this corpus; same terms as the repository |
| Noto Sans Arabic, Devanagari, Tamil, Mono and Noto Sans CJK subsets | `fonts/` | OFL 1.1, `fonts/OFL-1.1.txt`; `fonts/SOURCES.tsv` gives each source file and its checksum |
| DejaVu Sans subsets | `fonts/dejavu-*` | Bitstream Vera, with DejaVu changes in the public domain; `fonts/DejaVu-LICENSE.txt` |
| W3C epub-tests | `w3c/` | W3C Software and Document License; fonts OFL 1.1; see `w3c/README.md` |
| IDPF epub3-samples books | not vendored; `books.tsv` pins URL and sha256 | CC BY-SA 3.0, CC BY-SA 2.5, CC BY or GFDL 1.2 per book. `hefty-water` states no rights |
| Chromium and HarfBuzz references | `refs/` | Output of Chromium 159.0.8154.6 and HarfBuzz 15.2.0 on the fixtures above |

The books are looked up in `$COMPAT_BOOKS`, then `build/compat/books`. A missing book or a checksum mismatch makes the run fail with the reason.

## Limits

- Chromium is a browser, not a paginated reader. Its page is one long screen, so the geometry checks compare positions on a line, never across page breaks. The reference keeps the screens that the probe's pages can reach.
- Chromium does not draw `mfenced` and falls back to system fonts. The math checks leave `mfenced` out, and `no_tofu` runs on Sanguine only.
- The OCR uses Tesseract's Afrikaans model, the only Latin model installed. It reads the words the checks name. Keep OCR words long and distinct.
- Vertical writing, `text-emphasis`, `text-combine` and fixed layout are not covered.
- The probe needs `Reader.page_glyphs`, `Reader.page_pictures`, `Reader.face_count`, `Reader.face_entry`, `Fonts.face_entry` and `GlyphCache.painted`. These read-only accessors are in `pkg/sanguine/reader.blood`, `fontface.blood` and `pictures.blood`.
