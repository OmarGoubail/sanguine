// Records what Blaze (Kobalt's CREngine fork, GPL) shows, for bench/fidelity/check.py. Benchmark only.
// Build: bench/fidelity/blaze.sh BLAZE_SRC OUT_DIR
//
// probe BOOK FONTPREFIX W H SIZE MARGIN BLAZE_SRC OUT_DIR [PGM]
//
// Blaze lays the book out with BLAZE_SRC/data/epub.css, a page break before each spine item, and the book's styles
// unless BLAZE_BOOK_STYLES=0, as a reader shows it, and
// hyphenates with BLAZE_SRC/hyph.
// OUT_DIR gets t<page>.txt and, when PGM is 1 (the default), p<page>.pgm for every page, and:
//   pages.tsv  spine, page, -, -, image file, text file
//   toc.tsv    depth, label, landed spine, landed text file (- when the entry has no target)
//   links.tsv  spine, ordinal, href, source text file, followed (0/1), landed spine, landed text file, back text file
// A link's ordinal counts <a href> elements in document order within its spine item.
#include "crsetup.h"
#include "lvdocview.h"
#include "lvfntman.h"
#include "hyphman.h"
#include "textlang.h"
#include "crengine.h"
#include "lvrend.h"
#include "fb2def.h"
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

static std::string out_dir;
static std::string utf8(const lString32 &s) {
  std::string u = UnicodeToUtf8(s).c_str();
  for (char &q : u) if (q == '\t' || q == '\n' || q == '\r') q = ' ';
  return u;
}
static int spine_of(ldomNode *n) {
  for (; n; n = n->getParentNode()) {
    if (n->isElement() && n->getNodeName() == U"DocFragment") {
      std::string id = utf8(n->getAttributeValue(U"id"));
      const char *p = "_doc_fragment_";
      if (id.rfind(p, 0) == 0) return atoi(id.c_str() + strlen(p));
      return -1;
    }
  }
  return -1;
}
static int page_spine(LVDocView &d, int page) {
  // The full range of a chapter's first page starts at the end of the previous chapter; visible text does not.
  LVRef<ldomXRange> r = d.getPageDocumentRange(page, true);
  if (r.isNull()) r = d.getPageDocumentRange(page);
  if (r.isNull()) return -1;
  return spine_of(r->getStart().getNode());
}
static std::string save_text(LVDocView &d, int page, const std::string &name) {
  std::ofstream f(out_dir + "/" + name);
  f << UnicodeToUtf8(d.getPageText(false, page)).c_str();
  return name;
}
static void toc(LVDocView &d, LVTocItem *item, int base, FILE *f, int &n) {
  for (int i = 0; i < item->getChildCount(); i++) {
    LVTocItem *c = item->getChild(i);
    ldomXPointer xp = c->getXPointer();
    if (xp.isNull()) fprintf(f, "%d\t%s\t-\t-\n", c->getLevel() - base, utf8(c->getName()).c_str());
    else {
      int page = d.getBookmarkPage(xp);
      std::string name = save_text(d, page, "toc" + std::to_string(n++) + ".txt");
      fprintf(f, "%d\t%s\t%d\t%s\n", c->getLevel() - base, utf8(c->getName()).c_str(), spine_of(xp.getNode()), name.c_str());
    }
    toc(d, c, base, f, n);
  }
}
static void anchors(ldomNode *n, std::vector<ldomNode *> &out) {
  if (!n->isElement()) return;
  if (n->getNodeId() == el_a && !n->getAttributeValue(U"href").empty()) out.push_back(n);
  for (int i = 0; i < (int)n->getChildCount(); i++) anchors(n->getChildNode(i), out);
}

int main(int c, char **v) {
  if (c < 9) { fprintf(stderr, "usage: probe BOOK FONTPREFIX W H SIZE MARGIN BLAZE_SRC OUT_DIR [PGM]\n"); return 2; }
  std::string font = v[2];
  int w = atoi(v[3]), h = atoi(v[4]), size = atoi(v[5]), m = atoi(v[6]);
  out_dir = v[8];
  bool pgm = c < 10 || v[9][0] == '1';
  InitFontManager(lString8());
  for (const char *f : {"Regular", "Italic", "Bold", "BoldItalic"})
    if (!fontMan->RegisterFont(lString8((font + "-" + f + ".ttf").c_str()))) return 2;
  std::string blaze = v[7];
  HyphMan::initDictionaries(Utf8ToUnicode((blaze + "/hyph/").c_str()));
  TextLangMan::setMainLang(lString32("en")); TextLangMan::setHyphenationEnabled(true);
  fontMan->SetKerningMode(KERNING_MODE_HARFBUZZ);
  LVDocView d(8, true);
  CRPropRef p = LVCreatePropsContainer();
  // BLAZE_BOOK_STYLES=0 ignores the book's stylesheets, as bench/blaze.cpp does.
  const char *styles = getenv("BLAZE_BOOK_STYLES");
  p->setBool(PROP_EMBEDDED_STYLES, !styles || styles[0] != '0'); p->setBool(PROP_EMBEDDED_FONTS, false);
  d.propsApply(p);
  d.setViewMode(DVM_PAGES, 1); d.setDefaultFontFace(lString8("Literata")); d.setFontSize(size);
  d.setPageHeaderInfo(0); d.setShowCover(false); d.setBackgroundColor(0xffffff); d.setTextColor(0);
  d.setPageMargins(lvRect(m, m, m, m));
  std::string css_path = blaze + "/data/epub.css";
  std::ifstream css(css_path);
  std::stringstream sheet; sheet << css.rdbuf();
  if (sheet.str().empty()) { fprintf(stderr, "no stylesheet at %s\n", css_path.c_str()); return 2; }
  // Each spine item starts a page, as in Kobalt and the timing driver (bench/blaze.cpp).
  sheet << "\nDocFragment { page-break-before: always }\n";
  d.setStyleSheet(lString8(sheet.str().c_str()), true);
  setStorageMaxUncompressedSizeFactor(4.0f);
  d.Resize(w, h);
  if (!d.LoadDocument(v[1])) return 3;
  d.checkRender();
  FILE *pf = fopen((out_dir + "/pages.tsv").c_str(), "w");
  LVGrayDrawBuf b(w, h, 8);
  for (int i = 0; i < d.getPageCount(); i++) {
    std::string img = "-";
    if (pgm) {
      d.goToPage(i); d.Draw(b, false);
      img = "p" + std::to_string(i) + ".pgm";
      FILE *f = fopen((out_dir + "/" + img).c_str(), "wb");
      fprintf(f, "P5 %d %d 255\n", w, h);
      for (int y = 0; y < h; y++) fwrite(b.GetScanLine(y), 1, w, f);
      fclose(f);
    }
    fprintf(pf, "%d\t%d\t-\t-\t%s\t%s\n", page_spine(d, i), i, img.c_str(),
            save_text(d, i, "t" + std::to_string(i) + ".txt").c_str());
  }
  fclose(pf);
  FILE *tf = fopen((out_dir + "/toc.tsv").c_str(), "w");
  LVTocItem *root = d.getToc();
  int base = 1 << 30;
  for (int i = 0; root && i < root->getChildCount(); i++) base = std::min(base, root->getChild(i)->getLevel());
  int n = 0;
  if (root) toc(d, root, base, tf, n);
  fclose(tf);
  FILE *lf = fopen((out_dir + "/links.tsv").c_str(), "w");
  ldomNode *body = d.getDocument()->getRootNode();
  std::vector<ldomNode *> all;
  anchors(body, all);
  int last_spine = -1, ordinal = 0, k = 0;
  for (ldomNode *a : all) {
    int spine = spine_of(a);
    ordinal = spine == last_spine ? ordinal + 1 : 0;
    last_spine = spine;
    lString32 href = a->getAttributeValue(U"href");
    int from = d.getBookmarkPage(ldomXPointer(a, 0));
    d.goToPage(from);
    std::string id = std::to_string(k++);
    std::string src = save_text(d, from, "ls" + id + ".txt");
    bool moved = d.goLink(href, true);
    int at = d.getCurPage();
    std::string landed = save_text(d, at, "ll" + id + ".txt");
    if (moved) d.goBack();
    std::string back = save_text(d, d.getCurPage(), "lb" + id + ".txt");
    fprintf(lf, "%d\t%d\t%s\t%s\t%d\t%d\t%s\t%s\n", spine, ordinal, utf8(href).c_str(), src.c_str(), moved ? 1 : 0,
            page_spine(d, at), landed.c_str(), back.c_str());
  }
  fclose(lf);
  printf("pages %d toc %d links %d\n", d.getPageCount(), n, (int)all.size());
  return 0;
}
