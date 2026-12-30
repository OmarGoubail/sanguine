# Imported code

| Package | Origin | Commit | License |
| --- | --- | --- | --- |
| `pkg/sanguine/search.blood` | [bgrep 0.1.9 in Blood v0.0.23, `next_fold_byte_hit256`](https://github.com/anomalyco/blood/blob/f3fc22cb0beab5bef698feaf274a7d472deb61af/apps/bgrep/prefilter/fold.blood#L5-L49), adapted 32-byte loop only | f3fc22c | MIT, `bgrep-MIT.txt` |
| `pkg/otf`, `pkg/textbreak`, `pkg/unicode` | jmorrell/typst-blood | 60c2e16 | Apache-2.0, see its NOTICE |
| `pkg/raster` | jmorrell/typst-blood, `pkg/render/src/pixglyph.blood` | 60c2e16 | Apache-2.0, see its NOTICE |
| `assets/fonts/Literata-*` | The Literata Project | | SIL Open Font License 1.1 |
| `assets/fonts/FiraSans-*` | Fira Sans 4.203, unmodified [Google Fonts files](https://github.com/google/fonts/tree/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl/firasans) | d50d12f | SIL Open Font License 1.1, see `OFL-FiraSans.txt` |
| `assets/fonts/test/NotoSerifJPSubset-Regular.ttf` | A CID-keyed CFF subset of Noto Serif CJK JP (Adobe, Google), made with fontTools `pyftsubset` | | SIL Open Font License 1.1, see `OFL-NotoSerifCJK.txt` |
| `assets/fonts/test/Fira*` | Subsets of Fira Sans (Mozilla, Telefonica, Carrois, bBox Type), made with fontTools `pyftsubset` | | SIL Open Font License 1.1, see `OFL-FiraSans.txt` |
| `assets/fonts/test/Noto*` | Noto Sans Armenian, Noto Sans Georgian (Noto Project Authors), a subset of Noto Serif Armenian and a Han subset of Noto Sans CJK (Adobe), subsets made with fontTools `pyftsubset` | | SIL Open Font License 1.1, see `OFL-Noto.txt` |
| `pkg/bloodbuzz` | jpowersdev/bloodbuzz, without `cli.blood` and `wasm.blood`, with `pkg/bloodbuzz/patches/` | bf21431 | MIT, `pkg/bloodbuzz/LICENSE` |
| `pkg/bloodbuzz` is a port of | harfbuzz/harfrust | 61fa435 | MIT, `HarfRust-MIT.txt`; its Unicode tables, `Unicode-LICENSE-V3.txt` |
| `assets/fonts/NotoNaskhArabic-Regular.ttf`, version 2.021 | The Noto Project, through Arch Linux `noto-fonts` 2026.12.01 | | SIL Open Font License 1.1, `OFL-Noto.txt` |
| `assets/fonts/NotoSansDevanagari-Regular.ttf`, version 2.007 | The Noto Project, through Arch Linux `noto-fonts` 2026.12.01 | | SIL Open Font License 1.1, `OFL-Noto.txt` |
| `assets/fonts/hostile/*.ttf` | Built by `make.py` from Noto Naskh Arabic, with fontTools 4.69.1 | | SIL Open Font License 1.1, `OFL-Noto.txt` |

`pkg/bloodbuzz/vendor.sh` copies bloodbuzz again from its commit and applies `patches/`; `SHA256SUMS` lists the result. bloodbuzz's own license names only its author, so the HarfRust notice is kept here.

| Font file | SHA-256 |
| --- | --- |
| `NotoNaskhArabic-Regular.ttf` | `6f0a92031367b2f5a2078fe9d24f3433122b61a0bad57c423aad8f3c39aa2e6e` |
| `NotoSansDevanagari-Regular.ttf` | `4e3c66638958c3e2ab5d37f47a8deb89fffeb7be9985c665a519bbc7ba762313` |
| `NotoSerifJPSubset-Regular.ttf` | `2f0d8791aa66d057767675bad92f9c1f7c2fd693444ae36cf88bb19aae6e9d96` |

Sanguine retains the font and text routines and tables the reader uses. The upstream NOTICE remains intact. `pkg/otf` and `pkg/raster` can parse a `CFF ` table without copying it and draw from an outline read once (`parse_cff_unowned`, `Cff.outline_glyph_from`, `pg_rasterize_outline`).
