// Times Kobalt's CREngine fork (Blaze, GPL) on the same job as tools/render. Benchmark only; Sanguine never links it.
#include "crsetup.h"
#include "lvdocview.h"
#include "lvfntman.h"
#include "hyphman.h"
#include "textlang.h"
#include "crengine.h"
#include "koblaze.h"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
using C=std::chrono::steady_clock;
static double us(C::time_point a,C::time_point b){return std::chrono::duration<double,std::micro>(b-a).count();}
// drive BOOK FONTPREFIX W H SIZE MARGIN SPINE(-1 = whole book) OUT PAGE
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
  auto t0=C::now(); if(!d.LoadDocument(v[1])) return 3;
  auto t1=C::now(); d.checkRender(); auto t2=C::now();
  int want=atoi(v[9]); if(spine>=0) want=0;
  LVGrayDrawBuf b(w,h,8);
  if(spine>=0) for(int i=0;i<d.getPageCount();i++) { want=i; d.goToPage(i); lString32 s=d.getPageText(false,i); if(s.length()>40) break; }
  d.goToPage(want); auto t3=C::now(); d.Draw(b,false); auto t4=C::now();
  if(want+1<d.getPageCount()) d.goToPage(want+1);
  auto t5=C::now(); d.Draw(b,false); auto t6=C::now();
  printf("pages %d | load %.0f us style+layout %.0f us draw %.0f us next draw %.0f us total %.0f us\n",d.getPageCount(),us(t0,t1),us(t1,t2),us(t3,t4),us(t5,t6),us(t0,t2)+us(t3,t4));
  if(v[8][0]!='-'){ d.goToPage(want); d.Draw(b,false); FILE*f=fopen(v[8],"wb"); fprintf(f,"P5 %d %d 255\n",w,h); for(int y=0;y<h;y++) fwrite(b.GetScanLine(y),1,w,f); fclose(f);}
  if(spine<0){ d.setFontSize(size+4); auto a=C::now(); d.checkRender(); printf("font size change %.0f us pages %d\n",us(a,C::now()),d.getPageCount()); d.setFontSize(size); }
}
