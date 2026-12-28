// Times stock KOReader CREngine (GPL) on the same job as bench/blaze.cpp. Benchmark only; Sanguine never links it.
// Build: bench/koreader.sh CRE_SRC OUT_DIR, where CRE_SRC is a koreader/crengine tree; OUT_DIR works as tools/bench's BLAZE_DIR.
//
// drive BOOK FONTPREFIX W H SIZE MARGIN SPINE(-1 = whole book) OUT PAGE [LINES]
//   Same arguments, settings and printed numbers as bench/blaze.cpp. Stock CREngine has no spine window or slice,
//   so it always parses and lays out the whole book; SPINE only picks which page to draw: the first page of
//   DocFragment SPINE with more than 40 characters, Blaze's rule. SLICE_PAGES is ignored.
// drive session BOOK FONTPREFIX W H SIZE MARGIN SPINE OUT_PREFIX OTHER_FONTPREFIX
//   One cold open, then turns, jumps, font size changes, a viewport resize and a font family change, each timed.
// drive prime BOOK FONTPREFIX W H SIZE MARGIN SPINE CACHE_DIR
//   Opens the book with KOReader's document cache in CACHE_DIR and saves it, as KOReader does on close.
// drive reopen BOOK FONTPREFIX W H SIZE MARGIN SPINE CACHE_DIR OUT
//   Opens from that cache in a new process and draws the same page as drive.
#include "crsetup.h"
#include "lvdocview.h"
#include "lvfntman.h"
#include "hyphman.h"
#include "textlang.h"
#include "crengine.h"
#include "lvrend.h"
#include <sys/resource.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
using C=std::chrono::steady_clock;
static double us(C::time_point a,C::time_point b){return std::chrono::duration<double,std::micro>(b-a).count();}
static long peak(){ rusage r; getrusage(RUSAGE_SELF,&r); return r.ru_maxrss; }
// One row per laid-out line for tools/bench; an empty row ends a paragraph. Same as bench/blaze.cpp.
static void lines(ldomNode*n,FILE*f){
  if(n->isText()) return;
  if(n->getRendMethod()==erm_final){
    RenderRectAccessor r(n); LFormattedTextRef t; n->renderFinalBlock(t,&r,RENDER_RECT_HAS_FLAG(r,INNER_FIELDS_SET)?r.getInnerWidth():r.getWidth());
    for(int i=0;i<t->GetLineCount();i++){
      const formatted_line_t*l=t->GetLineInfo(i); if(!l->word_count) continue;
      lString32 text; bool plain=true;
      for(int k=0;k<l->word_count;k++){ const formatted_word_t&w=l->words[k]; if(w.flags&(LTEXT_WORD_IS_IMAGE|LTEXT_WORD_IS_INLINE_BOX|LTEXT_WORD_IS_PAD)){plain=false;continue;}
        const src_text_fragment_t*s=t->GetSrcInfo(w.src_text_index); LVFont*q=(LVFont*)s->t.font; if(q->getItalic()||q->getWeight()>500) plain=false; text.append(s->t.text+w.t.start,w.t.len); }
      const formatted_word_t&a=l->words[l->word_count-1]; std::string u=UnicodeToUtf8(text).c_str(); for(char&q:u) if((unsigned char)q<32) q=' ';
      fprintf(f,"%d\t%d\t%d\t%d\t%d\t%s\n",(int)n->getFont()->getSize(),plain,(a.flags&LTEXT_WORD_CAN_HYPH_BREAK_LINE_AFTER)!=0,(a.flags&LTEXT_WORD_ENDS_PARAGRAPH)!=0,a.x+a.width+l->width_overflow-l->words[0].x,u.c_str());
    }
    fprintf(f,"\n"); return;
  }
  for(int i=0;i<(int)n->getChildCount();i++) lines(n->getChildNode(i),f);
}
// bench/blaze.cpp's stylesheet with the family as a parameter.
static lString8 sheet(const std::string&face){
  return lString8(("html,body{font-family:\""+face+"\";line-height:1.5;hyphens:auto} body{text-align:justify} DocFragment{page-break-before:always} head,script,style{display:none} div,section,body,p,h1,h2,h3,h4,blockquote,li,ul,ol,table{display:block} p{text-indent:1.5em;margin:0;widows:2;orphans:2} h1+p,h2+p,h3+p,h4+p{text-indent:0} h1,h2,h3,h4{text-align:center;hyphens:none;line-height:1.25;page-break-after:avoid;margin:1em 0 .5em} h1{font-size:1.6em} h2{font-size:1.35em} h3,h4{font-size:1.15em} blockquote{margin:0 1.5em} i,em,cite{font-style:italic} b,strong{font-weight:bold}").c_str());
}
static bool family(const std::string&prefix){
  for(const char*f:{"Regular","Italic","Bold","BoldItalic"}) if(!fontMan->RegisterFont(lString8((prefix+"-"+f+".ttf").c_str()))) return false;
  return true;
}
// The face name FreeType reports for a registered prefix, such as "Literata" or "Noto Serif".
static std::string face_of(const std::string&prefix){
  lString32Collection before; fontMan->getFaceList(before);
  std::string base=prefix.substr(prefix.rfind('/')+1);
  for(int i=0;i<before.length();i++){ std::string n=UnicodeToUtf8(before[i]).c_str(); std::string a=n,b=base; a.erase(std::remove(a.begin(),a.end(),' '),a.end()); if(a==b) return n; }
  return base;
}
static void setup(LVDocView&d,const std::string&face,int w,int h,int size,int m){
  CRPropRef p=LVCreatePropsContainer(); p->setBool(PROP_EMBEDDED_STYLES,false); p->setBool(PROP_EMBEDDED_FONTS,false); d.propsApply(p);
  d.setViewMode(DVM_PAGES,1); d.setDefaultFontFace(lString8(face.c_str())); d.setFontSize(size); d.setDefaultInterlineSpace(100);
  d.setPageHeaderInfo(0); d.setShowCover(false); d.setBackgroundColor(0xffffff); d.setTextColor(0);
  d.setPageMargins(lvRect(m,m,m,m));
  d.setStyleSheet(sheet(face),true);
  d.Resize(w,h);
}
static int fragments(LVDocView&d){
  ldomNode*body=d.getDocument()->createXPointer(U"/body").getNode(); if(!body) return 0;
  int n=0; for(int i=0;i<(int)body->getChildCount();i++){ ldomNode*c=body->getChildNode(i); if(c->isElement()&&c->getNodeName()==U"DocFragment") n++; }
  return n;
}
static ldomXPointer fragment(LVDocView&d,int spine){ return d.getDocument()->createXPointer(lString32("/body/DocFragment[")<<lString32::itoa(spine+1)<<"]"); }
// Blaze's rule inside the spine window: the first page with more than 40 characters, from the fragment's first page.
// Not timed in drive mode; a reader knows its page already.
// It also settles the start position: CREngine sets it on first use, and until then the first goToPage
// lands on page 0. Blaze's page search does the same through its own goToPage calls.
static int text_page(LVDocView&d,int spine){
  d.getCurPage();
  ldomXPointer x=fragment(d,spine); if(x.isNull()) return -1;
  int start=d.getBookmarkPage(x), next=spine+1<fragments(d)?d.getBookmarkPage(fragment(d,spine+1)):d.getPageCount();
  for(int i=start;i<std::max(next,start+1)&&i<d.getPageCount();i++) if(d.getPageText(false,i).length()>40) return i;
  return start;
}
static std::string text(LVDocView&d,int page,size_t n=60){ std::string s=UnicodeToUtf8(d.getPageText(false,page)).c_str(); for(char&q:s) if((unsigned char)q<32) q=' '; return s.substr(0,n); }
static bool save(LVGrayDrawBuf&b,const std::string&path){
  FILE*f=fopen(path.c_str(),"wb"); if(!f) return false; fprintf(f,"P5 %d %d 255\n",b.GetWidth(),b.GetHeight());
  for(int y=0;y<b.GetHeight();y++) fwrite(b.GetScanLine(y),1,b.GetWidth(),f); fclose(f); return true;
}
static bool same(LVGrayDrawBuf&a,LVGrayDrawBuf&b){
  if(a.GetWidth()!=b.GetWidth()||a.GetHeight()!=b.GetHeight()) return false;
  for(int y=0;y<a.GetHeight();y++) if(memcmp(a.GetScanLine(y),b.GetScanLine(y),a.GetWidth())) return false;
  return true;
}
static void init_engine(){
  InitFontManager(lString8());
  HyphMan::initDictionaries(lString32("hyph/"));
  TextLangMan::setMainLang(lString32("en")); TextLangMan::setHyphenationEnabled(true);
  fontMan->SetKerningMode(KERNING_MODE_HARFBUZZ); fontMan->SetHintingMode(HINTING_MODE_DISABLED);
  // bench/blaze.cpp's factor. KOReader's own default is 1, which makes War and Peace pack its text store.
  setStorageMaxUncompressedSizeFactor(4.0f);
}
// Times draws of pages from..from+n-1, each goToPage and Draw. Prints median, p95 and worst.
static void turns(LVDocView&d,LVGrayDrawBuf&b,int from,int n,const char*label){
  std::vector<double> t; for(int i=0;i<n&&from+i<d.getPageCount();i++){ auto a=C::now(); d.goToPage(from+i); d.Draw(b,false); t.push_back(us(a,C::now())); }
  double sum=0; for(double x:t) sum+=x; std::sort(t.begin(),t.end());
  printf("%s %zu turns %.0f us: median %.0f us p95 %.0f us worst %.0f us\n",label,t.size(),sum,t[t.size()/2],t[std::min(t.size()-1,t.size()*95/100)],t.back());
}

static int drive(int c,char**v){
  std::string font=v[2]; int w=atoi(v[3]),h=atoi(v[4]),size=atoi(v[5]),m=atoi(v[6]),spine=atoi(v[7]);
  init_engine(); if(!family(font)) return 2;
  LVDocView d(8,true); setup(d,face_of(font),w,h,size,m);
  auto t0=C::now(); if(!d.LoadDocument(v[1])) return 3;
  auto t1=C::now(); d.checkRender(); auto t2=C::now();
  int want=atoi(v[9]);
  if(spine>=0){ want=text_page(d,spine); if(want<0){ fprintf(stderr,"no DocFragment %d of %d\n",spine,fragments(d)); return 6; } }
  else d.getCurPage();
  LVGrayDrawBuf b(w,h,8);
  auto t3=C::now(); d.goToPage(want); d.Draw(b,false); auto t4=C::now();
  if(d.getCurPage()!=want){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),want); return 8; }
  // The whole text of the timed page, so tools/bench can check where the passage starts and ends.
  printf("page %d text %s\n",want,text(d,want,std::string::npos).c_str());
  // The page written is the timed draw itself.
  if(v[8][0]!='-'&&!save(b,v[8])) return 5;
  if(want+1>=d.getPageCount()){ fprintf(stderr,"spine %d has %d pages and no next page to time\n",spine,d.getPageCount()); return 4; }
  d.goToPage(want+1);
  auto t5=C::now(); d.Draw(b,false); auto t6=C::now();
  if(d.getCurPage()!=want+1){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),want+1); return 8; }
  printf("pages %d | load %.0f us style+layout %.0f us draw %.0f us next draw %.0f us total %.0f us\n",d.getPageCount(),us(t0,t1),us(t1,t2),us(t3,t4),us(t5,t6),us(t0,t2)+us(t3,t4));
  printf("fragments %d, whole book laid out\n",fragments(d));
  if(c>10){ FILE*f=fopen(v[10],"w"); lines(d.getDocument()->getRootNode(),f); fclose(f); }
  if(spine<0){ int from=d.getPageCount()/2; auto a=C::now(); for(int i=0;i<200;i++){ d.goToPage(from+i); d.Draw(b,false); } printf("200 turns %.0f us\n",us(a,C::now())); }
  if(spine<0){ d.setFontSize(size+4); auto a=C::now(); d.checkRender(); printf("font size change %.0f us pages %d\n",us(a,C::now()),d.getPageCount()); d.setFontSize(size); }
  printf("peak %ld KB\n",peak());
  return 0;
}

// Whether the point held before a change is still on the page shown after it.
static bool shows(LVDocView&d,ldomXPointer held){ int p=d.getBookmarkPage(held); return p==d.getCurPage(); }

static int session(char**v){
  std::string font=v[2],out=v[8],other=v[9]; int w=atoi(v[3]),h=atoi(v[4]),size=atoi(v[5]),m=atoi(v[6]),spine=atoi(v[7]);
  bool write=out!="-";
  init_engine(); if(!family(font)) return 2;
  LVDocView d(8,true); setup(d,face_of(font),w,h,size,m);
  auto t0=C::now(); if(!d.LoadDocument(v[1])) return 3; auto t1=C::now(); d.checkRender(); auto t2=C::now();
  int want=text_page(d,spine); if(want<0) return 6;
  LVGrayDrawBuf b(w,h,8);
  auto t3=C::now(); d.goToPage(want); d.Draw(b,false); auto t4=C::now();
  if(d.getCurPage()!=want){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),want); return 8; }
  printf("cold open: load %.0f us style+layout %.0f us find page %.0f us draw %.0f us total %.0f us, %d pages of %d fragments, page %d text %s\n",
    us(t0,t1),us(t1,t2),us(t2,t3),us(t3,t4),us(t0,t4),d.getPageCount(),fragments(d),want,text(d,want).c_str());
  if(write&&!save(b,out+"open.pgm")) return 5;
  LVGrayDrawBuf open(w,h,8); d.Draw(open,false);
  // The touch point Sanguine's session holds: the middle of the page, 45% down.
  ldomXPointer held=d.getNodeByPoint(lvPoint(w/2,(int)(h*0.45)));
  ldomXPointer top=d.getBookmark();
  { auto a=C::now(); d.goToPage(want+1); d.Draw(b,false); auto z=C::now(); d.goToPage(want); d.Draw(b,false); auto y=C::now();
    printf("next %.0f us, back %.0f us, back matches open page: %s\n",us(a,z),us(z,y),same(b,open)?"yes":"NO"); }
  turns(d,b,want,200,"from the open page,");
  int fr=fragments(d);
  for(int to:{fr/4,fr*3/4}){
    auto a=C::now(); int p=d.getBookmarkPage(fragment(d,to)); d.goToPage(p); d.Draw(b,false); auto z=C::now();
    if(d.getCurPage()!=p) return 8;
    printf("jump to fragment %d (page %d) %.0f us, text %s\n",to,p,us(a,z),text(d,p,40).c_str());
  }
  { auto a=C::now(); d.goToBookmark(top); d.Draw(b,false); auto z=C::now(); printf("jump back to saved bookmark %.0f us, matches open page: %s\n",us(a,z),same(b,open)?"yes":"NO"); }
  for(int delta:{8,4}){
    auto a=C::now(); d.setFontSize(size+delta); d.checkRender(); d.Draw(b,false); auto z=C::now();
    printf("font size +%d %.0f us, %d pages, held point visible: %s, page text %s\n",delta,us(a,z),d.getPageCount(),shows(d,held)?"yes":"no",text(d,d.getCurPage(),40).c_str());
    if(write&&!save(b,out+"plus"+std::to_string(delta)+".pgm")) return 5;
  }
  int changed=size+4;
  { LVGrayDrawBuf r(h,w,8); auto a=C::now(); d.Resize(h,w); d.checkRender(); d.Draw(r,false); auto z=C::now();
    printf("viewport resize to %dx%d %.0f us, %d pages, held point visible: %s\n",h,w,us(a,z),d.getPageCount(),shows(d,held)?"yes":"no");
    if(write&&!save(r,out+"landscape.pgm")) return 5;
    a=C::now(); d.Resize(w,h); d.checkRender(); d.Draw(b,false); z=C::now();
    printf("viewport resize back to %dx%d %.0f us, %d pages, held point visible: %s\n",w,h,us(a,z),d.getPageCount(),shows(d,held)?"yes":"no"); }
  { if(!family(other)) return 2; std::string face=face_of(other);
    auto a=C::now(); d.setDefaultFontFace(lString8(face.c_str())); d.setStyleSheet(sheet(face),true); d.checkRender(); d.Draw(b,false); auto z=C::now();
    printf("font family change to %s at size %d %.0f us, %d pages, held point visible: %s, page text %s\n",face.c_str(),changed,us(a,z),d.getPageCount(),shows(d,held)?"yes":"no",text(d,d.getCurPage(),40).c_str());
    if(write&&!save(b,out+"font.pgm")) return 5;
    LVGrayDrawBuf here(w,h,8); d.Draw(here,false); int at=d.getCurPage();
    d.goToPage(at+1); d.Draw(b,false); d.goToPage(at); d.Draw(b,false);
    printf("next and back after font change matches: %s\n",same(b,here)?"yes":"NO"); }
  printf("peak %ld KB\n",peak());
  return 0;
}

// prime writes the cache as KOReader does on close; reopen times opening from it in a new process.
static int cached(char**v,bool reopen){
  std::string font=v[2]; int w=atoi(v[3]),h=atoi(v[4]),size=atoi(v[5]),m=atoi(v[6]),spine=atoi(v[7]);
  init_engine(); if(!family(font)) return 2;
  if(!ldomDocCache::init(lString32(v[8]),64*1024*1024)) return 7;
  LVDocView d(8,true); setup(d,face_of(font),w,h,size,m); d.setMinFileSizeToCache(0);
  auto t0=C::now(); if(!d.LoadDocument(v[1])) return 3; auto t1=C::now(); d.checkRender(); auto t2=C::now();
  int want=text_page(d,spine); if(want<0) return 6;
  LVGrayDrawBuf b(w,h,8);
  auto t3=C::now(); d.goToPage(want); d.Draw(b,false); auto t4=C::now();
  if(!reopen){ auto a=C::now(); d.swapToCache(); printf("primed cache in %s: open %.0f us, save %.0f us\n",v[8],us(t0,t4),us(a,C::now())); return 0; }
  printf("page %d text %s\n",want,text(d,want).c_str());
  printf("reopen from cache: load %.0f us style+layout %.0f us find page %.0f us draw %.0f us total %.0f us, %d pages\n",us(t0,t1),us(t1,t2),us(t2,t3),us(t3,t4),us(t0,t4),d.getPageCount());
  if(v[9][0]!='-'&&!save(b,v[9])) return 5;
  printf("peak %ld KB\n",peak());
  return 0;
}

int main(int c,char**v){
  if(c>9&&!strcmp(v[1],"session")) return session(v+1);
  if(c>9&&!strcmp(v[1],"prime")) return cached(v+1,false);
  if(c>10&&!strcmp(v[1],"reopen")) return cached(v+1,true);
  if(c<10) return 1;
  return drive(c,v);
}
