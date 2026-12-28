// The lifecycle of tools/session on CREngine: Blaze (Kobalt's fork) when koblaze.h is on the include path, else
// stock KOReader CREngine. Benchmark only; Sanguine never links it. Build: bench/session/build.sh.
// Output lines are tools/session's: sample, text, mismatch, unsupported, memory and scope.
//
// session BOOK FONT_PREFIX OTHER_FONT_PREFIX W H SIZE MARGIN SPINE ROUNDS
//
// Settings are bench/blaze.cpp's. Blaze opens only the spine window of the chapter it shows, its whole chapter
// with no slice; it shows another chapter by opening the book again with that window, as koblaze.h says a host
// does. Stock CREngine lays out the whole book and moves between its pages.
#include "crsetup.h"
#include "lvdocview.h"
#include "lvfntman.h"
#include "hyphman.h"
#include "textlang.h"
#include "crengine.h"
#if __has_include("koblaze.h")
#include "koblaze.h"
#endif
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
using C=std::chrono::steady_clock;
static long us(C::time_point a){ return (long)std::chrono::duration_cast<std::chrono::microseconds>(C::now()-a).count(); }
static void sample(const char*op,C::time_point a){ printf("sample %s %ld\n",op,us(a)); }

static lString8 sheet(const std::string&face){
  return lString8(("html,body{font-family:\""+face+"\";line-height:1.5;hyphens:auto} body{text-align:justify} DocFragment{page-break-before:always} head,script,style{display:none} div,section,body,p,h1,h2,h3,h4,blockquote,li,ul,ol,table{display:block} p{text-indent:1.5em;margin:0;widows:2;orphans:2} h1+p,h2+p,h3+p,h4+p{text-indent:0} h1,h2,h3,h4{text-align:center;hyphens:none;line-height:1.25;page-break-after:avoid;margin:1em 0 .5em} h1{font-size:1.6em} h2{font-size:1.35em} h3,h4{font-size:1.15em} blockquote{margin:0 1.5em} i,em,cite{font-style:italic} b,strong{font-weight:bold}").c_str());
}
// Registers a family and returns the face name FreeType reports, such as "Literata" or "Noto Serif".
static std::string family(const std::string&prefix){
  for(const char*f:{"Regular","Italic","Bold","BoldItalic"}) if(!fontMan->RegisterFont(lString8((prefix+"-"+f+".ttf").c_str()))){ fprintf(stderr,"cannot load %s\n",prefix.c_str()); exit(2); }
  lString32Collection faces; fontMan->getFaceList(faces);
  std::string base=prefix.substr(prefix.rfind('/')+1);
  for(int i=0;i<faces.length();i++){ std::string n=UnicodeToUtf8(faces[i]).c_str(),a=n; a.erase(std::remove(a.begin(),a.end(),' '),a.end()); if(a==base) return n; }
  return base;
}
static void memory(const char*label){
  FILE*f=fopen("/proc/self/status","r"); if(!f) return; char l[256]; std::string rss,peak;
  while(fgets(l,sizeof l,f)){ std::string s=l; s.erase(s.find_last_not_of(" \n\t")+1);
    if(!s.compare(0,6,"VmRSS:")) rss=s.substr(s.find_first_not_of(" \t",6));
    if(!s.compare(0,6,"VmHWM:")) peak=s.substr(s.find_first_not_of(" \t",6)); }
  fclose(f); printf("memory %s rss %s peak %s\n",label,rss.c_str(),peak.c_str());
}

struct Job { const char*book; std::string face,other; int w,h,size,m,spine; };

static std::unique_ptr<LVDocView> view(const Job&j,int spine){
#ifdef KOBLAZE
  koblazeSetSpineWindow(spine,spine);
#endif
  std::unique_ptr<LVDocView> d(new LVDocView(8,true));
  CRPropRef p=LVCreatePropsContainer(); p->setBool(PROP_EMBEDDED_STYLES,false); p->setBool(PROP_EMBEDDED_FONTS,false); d->propsApply(p);
  d->setViewMode(DVM_PAGES,1); d->setDefaultFontFace(lString8(j.face.c_str())); d->setFontSize(j.size); d->setDefaultInterlineSpace(100);
  d->setPageHeaderInfo(0); d->setShowCover(false); d->setBackgroundColor(0xffffff); d->setTextColor(0);
  d->setPageMargins(lvRect(j.m,j.m,j.m,j.m)); d->setStyleSheet(sheet(j.face),true); d->Resize(j.w,j.h);
  if(!d->LoadDocument(j.book)){ fprintf(stderr,"cannot open %s\n",j.book); exit(3); }
  d->checkRender();
  // CREngine sets its start position on first use; until then the first goToPage lands on page 0.
  d->getCurPage();
  return d;
}
static ldomXPointer fragment(LVDocView&d,int spine){ return d.getDocument()->createXPointer(lString32("/body/DocFragment[")<<lString32::itoa(spine+1)<<"]"); }
// The first page of the fragment with more than 40 characters, bench/blaze.cpp's rule.
static int start_page(LVDocView&d,int spine){
  int from=d.getBookmarkPage(fragment(d,spine));
  for(int i=std::max(from,0);i<d.getPageCount();i++) if(d.getPageText(false,i).length()>40) return i;
  return from;
}
static void show(LVDocView&d,int page,LVDrawBuf&b){
  d.goToPage(page); d.Draw(b,false);
  if(d.getCurPage()!=page){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),page); exit(8); }
}
static void text(const char*label,LVDocView&d,bool first){
  if(!first) return;
  std::string s=UnicodeToUtf8(d.getPageText(false,d.getCurPage())).c_str(); for(char&q:s) if((unsigned char)q<32) q=' ';
  printf("text %s %s\n",label,s.c_str());
}
static void same(const char*label,LVGrayDrawBuf&a,LVGrayDrawBuf&b){
  bool eq=a.GetWidth()==b.GetWidth()&&a.GetHeight()==b.GetHeight();
  for(int y=0;eq&&y<a.GetHeight();y++) eq=!memcmp(a.GetScanLine(y),b.GetScanLine(y),a.GetWidth());
  if(!eq) printf("mismatch %s the page differs from the open page\n",label);
}
static void face(LVDocView&d,const std::string&f){ d.setDefaultFontFace(lString8(f.c_str())); d.setStyleSheet(sheet(f),true); }

int main(int c,char**v){
  if(c<11||strcmp(v[1],"session")) return 1;
  InitFontManager(lString8());
  HyphMan::initDictionaries(lString32("hyph/"));
  TextLangMan::setMainLang(lString32("en")); TextLangMan::setHyphenationEnabled(true);
  fontMan->SetKerningMode(KERNING_MODE_HARFBUZZ); fontMan->SetHintingMode(HINTING_MODE_DISABLED);
  setStorageMaxUncompressedSizeFactor(4.0f);
#ifdef KOBLAZE
  koblazeSetPairKerning(true); koblazeSetWordWidths(true); koblazeSetWordPairs(true); koblazeSetPlainJoiner(true);
  printf("scope Blaze: lays out the spine window of the shown chapter; jump and reopen open the book again with a window\n");
#else
  printf("scope KOReader CREngine: lays out the whole book at open, at every resize and at every font change\n");
#endif
  Job j{v[2],family(v[3]),family(v[4]),atoi(v[5]),atoi(v[6]),atoi(v[7]),atoi(v[8]),atoi(v[9])}; int k=atoi(v[10]);
  LVGrayDrawBuf open(j.w,j.h,8), b(j.w,j.h,8), land(j.h,j.w,8);
  auto t0=C::now(); auto d=view(j,j.spine); int at=start_page(*d,j.spine); show(*d,at,open); sample("open",t0);
  text("open",*d,true); memory("open");
  ldomXPointer saved=d->getBookmark();
  for(int i=0;i<k;i++){
    auto t=C::now(); if(at+1>=d->getPageCount()){ fprintf(stderr,"no next page\n"); return 4; } show(*d,at+1,b); sample("turn",t); text("turn_next",*d,i==0);
    t=C::now(); show(*d,at,b); sample("turn",t); text("turn_back",*d,i==0); same("turn_back",b,open);
  }
  for(int i=0;i<k;i++){
#ifdef KOBLAZE
    auto t=C::now(); d.reset(); d=view(j,0); show(*d,start_page(*d,0),b); sample("jump",t); text("jump_away",*d,i==0);
    t=C::now(); d.reset(); d=view(j,j.spine); at=start_page(*d,j.spine); show(*d,at,b); sample("jump",t); text("jump_back",*d,i==0);
#else
    // A table of contents gives the target; finding its page is not timed.
    int away=start_page(*d,0);
    auto t=C::now(); show(*d,away,b); sample("jump",t); text("jump_away",*d,i==0);
    t=C::now(); d->goToBookmark(saved); d->Draw(b,false); sample("jump",t); text("jump_back",*d,i==0);
#endif
    same("jump_back",b,open);
  }
  for(int i=0;i<k;i++){
    auto t=C::now(); d->setFontSize(j.size+4); d->checkRender(); d->Draw(b,false); sample("resize",t); text("resize_bigger",*d,i==0);
    t=C::now(); d->setFontSize(j.size); d->checkRender(); d->Draw(b,false); sample("resize",t); text("resize_back",*d,i==0); same("resize_back",b,open);
  }
  for(int i=0;i<k;i++){
    auto t=C::now(); d->Resize(j.h,j.w); d->checkRender(); d->Draw(land,false); sample("viewport",t); text("viewport_landscape",*d,i==0);
    t=C::now(); d->Resize(j.w,j.h); d->checkRender(); d->Draw(b,false); sample("viewport",t); text("viewport_portrait",*d,i==0); same("viewport_portrait",b,open);
  }
  for(int i=0;i<k;i++){
    auto t=C::now(); face(*d,j.other); d->checkRender(); d->Draw(b,false); sample("font",t); text("font_other",*d,i==0);
    t=C::now(); face(*d,j.face); d->checkRender(); d->Draw(b,false); sample("font",t); text("font_back",*d,i==0); same("font_back",b,open);
  }
  for(int i=0;i<k;i++){
    auto t=C::now(); auto again=view(j,j.spine); show(*again,start_page(*again,j.spine),b); sample("reopen",t); text("reopen",*again,i==0); same("reopen",b,open);
  }
  // LVDocView::swapToCache never writes a cache for a file under 30,000 bytes.
  FILE*f=fopen(j.book,"rb"); long size=0; if(f){ fseek(f,0,SEEK_END); size=ftell(f); fclose(f); }
  if(size<30000) printf("unsupported reopen_cache the book is %ld bytes, and CREngine does not cache files under 30000 bytes\n",size);
  else printf("unsupported reopen_cache not measured here; bench/koreader.cpp prime and reopen measure it\n");
  memory("end");
  return 0;
}
