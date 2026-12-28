// Times Kobalt's CREngine fork (Blaze, GPL) on the same job as tools/render. Benchmark only; Sanguine never links it.
// Build: bench/blaze.sh BLAZE_SRC OUT_DIR, where BLAZE_SRC has crengine/, hyph/ and a CMake build in out/.
// SLICE_PAGES=N in the environment lays out only about N pages of the spine item, sized as Kobalt sizes its
// first slice (Kobalt uses 25). Unset or 0 lays out the whole spine item.
#include "crsetup.h"
#include "lvdocview.h"
#include "lvfntman.h"
#include "hyphman.h"
#include "textlang.h"
#include "crengine.h"
#include "koblaze.h"
#include "lvrend.h"
#include <sys/resource.h>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
using C=std::chrono::steady_clock;
static double us(C::time_point a,C::time_point b){return std::chrono::duration<double,std::micro>(b-a).count();}
// One row per laid-out line for tools/bench; an empty row ends a paragraph.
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
// drive BOOK FONTPREFIX W H SIZE MARGIN SPINE(-1 = whole book) OUT PAGE [LINES]
int main(int c,char**v){
  std::string font=v[2]; int w=atoi(v[3]),h=atoi(v[4]),size=atoi(v[5]),m=atoi(v[6]),spine=atoi(v[7]);
  InitFontManager(lString8());
  for(const char*f:{"Regular","Italic","Bold","BoldItalic"}) if(!fontMan->RegisterFont(lString8((font+"-"+f+".ttf").c_str()))) return 2;
  HyphMan::initDictionaries(lString32("hyph/"));
  TextLangMan::setMainLang(lString32("en")); TextLangMan::setHyphenationEnabled(true);
  fontMan->SetKerningMode(KERNING_MODE_HARFBUZZ); fontMan->SetHintingMode(HINTING_MODE_DISABLED);
  koblazeSetPairKerning(true); koblazeSetWordWidths(true); koblazeSetWordPairs(true); koblazeSetPlainJoiner(true);
  LVDocView d(8,true);
  CRPropRef p=LVCreatePropsContainer(); p->setBool(PROP_EMBEDDED_STYLES,false); p->setBool(PROP_EMBEDDED_FONTS,false); d.propsApply(p);
  d.setViewMode(DVM_PAGES,1); d.setDefaultFontFace(lString8("Literata")); d.setFontSize(size); d.setDefaultInterlineSpace(100);
  d.setPageHeaderInfo(0); d.setShowCover(false); d.setBackgroundColor(0xffffff); d.setTextColor(0);
  d.setPageMargins(lvRect(m,m,m,m));
  d.setStyleSheet(lString8("html,body{font-family:\"Literata\";line-height:1.5;hyphens:auto} body{text-align:justify} DocFragment{page-break-before:always} head,script,style{display:none} div,section,body,p,h1,h2,h3,h4,blockquote,li,ul,ol,table{display:block} p{text-indent:1.5em;margin:0;widows:2;orphans:2} h1+p,h2+p,h3+p,h4+p{text-indent:0} h1,h2,h3,h4{text-align:center;hyphens:none;line-height:1.25;page-break-after:avoid;margin:1em 0 .5em} h1{font-size:1.6em} h2{font-size:1.35em} h3,h4{font-size:1.15em} blockquote{margin:0 1.5em} i,em,cite{font-style:italic} b,strong{font-weight:bold}"),true);
  setStorageMaxUncompressedSizeFactor(4.0f);
  d.Resize(w,h);
  if(spine>=0) koblazeSetSpineWindow(spine,spine);
  const char*sp=getenv("SLICE_PAGES"); int slice=sp?atoi(sp):0;
  auto t0=C::now(); if(!d.LoadDocument(v[1])) return 3;
  // Kobalt's EngineDocument::sliceSize: characters per page from the font size, at least 2000.
  if(slice>0&&spine>=0){ double page=((w-2*m)/(size/2.0))*((h-2*m)/(size*1.2)); int chars=(int)(slice*page); d.getDocument()->setKoblazeLayoutSlice(0,chars<2000?2000:chars); }
  auto t1=C::now(); d.checkRender(); auto t2=C::now();
  int want=atoi(v[9]); if(spine>=0) want=0;
  LVGrayDrawBuf b(w,h,8);
  // Finding the first page with text is not timed; a reader knows its page already.
  if(spine>=0) for(int i=0;i<d.getPageCount();i++) { want=i; d.goToPage(i); lString32 s=d.getPageText(false,i); if(s.length()>40) break; }
  // CREngine sets its start position on first use, and until then the first goToPage lands on page 0.
  d.getCurPage();
  auto t3=C::now(); d.goToPage(want); d.Draw(b,false); auto t4=C::now();
  if(d.getCurPage()!=want){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),want); return 8; }
  // The whole text of the timed page, so tools/bench can check where the passage starts and ends.
  { std::string s=UnicodeToUtf8(d.getPageText(false,want)).c_str(); for(char&q:s) if((unsigned char)q<32) q=' '; printf("page %d text %s\n",want,s.c_str()); }
  // The page written is the timed draw itself.
  if(v[8][0]!='-'){ FILE*f=fopen(v[8],"wb"); if(!f) return 5; fprintf(f,"P5 %d %d 255\n",w,h); for(int y=0;y<h;y++) fwrite(b.GetScanLine(y),1,w,f); fclose(f);}
  // Without a next page this would time a second drawing of the same one.
  if(want+1>=d.getPageCount()){ fprintf(stderr,"spine %d has %d pages and no next page to time\n",spine,d.getPageCount()); return 4; }
  d.goToPage(want+1);
  auto t5=C::now(); d.Draw(b,false); auto t6=C::now();
  if(d.getCurPage()!=want+1){ fprintf(stderr,"drew page %d, not %d\n",d.getCurPage(),want+1); return 8; }
  auto peak=[]{ rusage r; getrusage(RUSAGE_SELF,&r); return r.ru_maxrss; };
  printf("pages %d | load %.0f us style+layout %.0f us draw %.0f us next draw %.0f us total %.0f us\n",d.getPageCount(),us(t0,t1),us(t1,t2),us(t3,t4),us(t5,t6),us(t0,t2)+us(t3,t4));
  if(c>10){ FILE*f=fopen(v[10],"w"); lines(d.getDocument()->getRootNode(),f); fclose(f); }
  if(spine<0){ int from=d.getPageCount()/2; auto a=C::now(); for(int i=0;i<200;i++){ d.goToPage(from+i); d.Draw(b,false); } printf("200 turns %.0f us\n",us(a,C::now())); }
  if(spine<0){ d.setFontSize(size+4); auto a=C::now(); d.checkRender(); printf("font size change %.0f us pages %d\n",us(a,C::now()),d.getPageCount()); d.setFontSize(size); }
  printf("peak %ld KB\n",peak());
}
