# W3C EPUB tests

These directories are copied unchanged from [w3c/epub-tests](https://github.com/w3c/epub-tests), commit
`dbbe050e4c68311514fbd36bf513376598747e0b` (2026-12-25), under the W3C Software and Document License in
`W3C-LICENSE.md`. The corpus zips each one with fixed times, as the repository's `generateEpubs.sh` does.

| Test | What it holds | Font license |
| --- | --- | --- |
| `cnt-css-fonts_tt` | a TrueType font from a `<style>` element | Lobster, OFL 1.1 |
| `cnt-css-fonts_woff` | a WOFF font | Pacifico, OFL 1.1 |
| `cnt-css-fonts_woff2` | a WOFF2 font | Macondo, OFL 1.1 |
| `ocf-font_obfuscation` | Lobster obfuscated with the IDPF algorithm | Lobster, OFL 1.1 |
| `cnt-mathml-support` | `msup` and `mfenced` | |
| `cnt-svg-support` | an SVG document in the spine | |
| `cnt-svg-embedded` | inline SVG in XHTML | |

`cnt-css-fonts_ot` is left out: its font, Franky Toys, names no license.
