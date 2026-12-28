'use strict';
const esc = s => String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const ICONS = {
  back: '<path d="M15 5l-7 7 7 7"/>',
  arrow: '<path d="M19 12H5M11 6l-6 6 6 6"/>',
  toc: '<path d="M4 6h16M4 12h16M4 18h10"/>',
  theme: '<circle cx="12" cy="12" r="8"/><path d="M12 4a8 8 0 0 1 0 16z" fill="currentColor"/>',
  search: '<circle cx="11" cy="11" r="6"/><path d="M20 20l-4.5-4.5"/>',
  bookmark: '<path d="M7 4h10v16l-5-4-5 4z"/>',
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  grid: '<rect x="4" y="4" width="6" height="7"/><rect x="14" y="4" width="6" height="7"/><rect x="4" y="14" width="6" height="7"/><rect x="14" y="14" width="6" height="7"/>',
  list: '<path d="M10 6h10M10 12h10M10 18h10"/><rect x="3.5" y="4.5" width="3" height="3"/><rect x="3.5" y="10.5" width="3" height="3"/><rect x="3.5" y="16.5" width="3" height="3"/>',
  home: '<path d="M4 11l8-7 8 7v9h-5v-6h-6v6H4z"/>',
  more: '<circle cx="6" cy="12" r="1.3" fill="currentColor"/><circle cx="12" cy="12" r="1.3" fill="currentColor"/><circle cx="18" cy="12" r="1.3" fill="currentColor"/>',
  check: '<path d="M5 12l5 5 9-10"/>',
  ret: '<path d="M9 14l-5-5 5-5"/><path d="M4 9h10a6 6 0 0 1 0 12h-3"/>',
  books: '<path d="M5 4h4v16H5zM10 4h4v16h-4z"/><path d="M15.5 5l3.6-1 3 15.5-3.6 1z"/>',
  clock: '<circle cx="12" cy="12" r="8"/><path d="M12 8v4l3 2"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M5.6 18.4l2.1-2.1M16.3 7.7l2.1-2.1"/>',
};
const ic = (n, s = 22) => `<svg class="icon" viewBox="0 0 24 24" width="${s}" height="${s}" aria-hidden="true">${ICONS[n]}</svg>`;
const STATUS_ICONS = `<span class="icons"><svg width="18" height="12" viewBox="0 0 18 12"><rect x="0" y="8" width="3" height="4" rx="1"/><rect x="5" y="5" width="3" height="7" rx="1"/><rect x="10" y="2.5" width="3" height="9.5" rx="1"/><rect x="15" y="0" width="3" height="12" rx="1"/></svg><svg width="16" height="12" viewBox="0 0 16 12"><path d="M8 11.5l2.4-2.6a3.4 3.4 0 0 0-4.8 0zM3.6 6.9a6.2 6.2 0 0 1 8.8 0l1.4-1.5a8.3 8.3 0 0 0-11.6 0zM.8 3.9a10.3 10.3 0 0 1 14.4 0L16 3A11.6 11.6 0 0 0 0 3z"/></svg><svg width="26" height="12" viewBox="0 0 26 12"><rect x=".5" y=".5" width="22" height="11" rx="3" fill="none" stroke="currentColor" opacity=".5"/><rect x="2" y="2" width="16" height="8" rx="1.6"/><rect x="23.5" y="4" width="1.6" height="4" rx=".8" opacity=".5"/></svg></span>`;

const BOOKS = [
  { id: 'warpeace', t: 'War and Peace', a: 'Leo Tolstoy', p: 0.01, st: 'reading', cover: 'warpeace', at: 'Chapter II' },
  { id: 'moby', t: 'Moby-Dick', a: 'Herman Melville', p: 0.34, st: 'reading', cover: 'moby', at: 'Chapter 46' },
  { id: 'anna', t: 'Anna Karenina', a: 'Leo Tolstoy', p: 0.61, st: 'reading', c: '#3a3f5c', at: 'Part Five' },
  { id: 'dub', t: 'Dubliners', a: 'James Joyce', p: 0.12, st: 'reading', c: '#2f4a3f', at: 'Araby' },
  { id: 'mid', t: 'Middlemarch', a: 'George Eliot', p: 0, st: 'new', c: '#6b2d24' },
  { id: 'bleak', t: 'Bleak House', a: 'Charles Dickens', p: 0, st: 'new', c: '#5c4a2f' },
  { id: 'kara', t: 'The Brothers Karamazov', a: 'Fyodor Dostoevsky', p: 1, st: 'done', c: '#4b3049' },
  { id: 'pride', t: 'Pride and Prejudice', a: 'Jane Austen', p: 1, st: 'done', c: '#2c4b5a' },
];
const FAMS = { L: 'Literata', N: 'Noto Serif' };
const THEMES = [['paper', 'Paper'], ['sepia', 'Sepia'], ['night', 'Night']];
const SIZES = { phone: [15.5, 18, 21.5], desk: [16.5, 19, 22.5] };
const MARGIN = { phone: 28, desk: 40 };

const TOC = DATA.toc.map((e, i) => {
  const head = /^BOOK |EPILOGUE/.test(e.label);
  return { ...e, i, head };
});
const CUR_TOC = TOC.findIndex(e => e.spine === 3);
const nice = l => l.toLowerCase().replace(/\b([a-z])/g, m => m.toUpperCase()).replace(/\b([ivxlc]+)\b/gi, m => m.toUpperCase()).replace(/(?!^)\b(And|Of|The)\b/g, m => m.toLowerCase());

const LOG = [];
function log(m) { LOG.push(`${new Date().toTimeString().slice(0, 8)}  ${m}`); const el = document.getElementById('log'); if (el) { el.textContent = LOG.slice(-60).join('\n'); el.scrollTop = 1e6; } }

class App {
  constructor(host, dir, plat, name) {
    this.host = host; this.dir = dir; this.plat = plat; this.name = name;
    this.s = { screen: 'library', fam: 'L', size: 1, theme: dir === 'A' ? 'paper' : 'sepia', page: 0, chrome: plat === 'desktop' && dir === 'B', panel: null, note: false, followed: false, toast: null, tocPage: null, libView: 'grid', mark: false };
    this.anim = null;
    host.addEventListener('click', e => this.onClick(e));
    host.addEventListener('pointerdown', e => this.onDown(e));
    host.addEventListener('pointerup', e => this.onUp(e));
    this.render();
  }
  get form() { return this.plat === 'desktop' ? 'desk' : 'phone'; }
  // Phone pages are drawn at 2x and desktop pages at 1.5x.
  get k() { return this.plat === 'desktop' ? 520 / 780 : 0.5; }
  cfg(fam = this.s.fam, size = this.s.size) { return DATA.configs[`${this.form}-${fam}-${size}`]; }
  geom() {
    if (this.plat === 'desktop') return { W: 1200, H: 800, top: 34, pageTop: 64, pageW: 520, pageH: 700, lefts: [60, 620], footTop: 764, footH: 36, bottom: 800 };
    const st = this.plat === 'ios' ? 47 : 28, bot = this.plat === 'ios' ? 27 : 46;
    return { W: 390, H: 844, top: st, pageTop: st, pageW: 390, pageH: 740, lefts: [0], footTop: st + 740, footH: 30, bottom: 844 - bot };
  }
  set(p, anim) { Object.assign(this.s, p); this.anim = anim || null; this.render(); }
  toast(msg) {
    clearTimeout(this.tt); this.s.toast = msg; this.render();
    this.tt = setTimeout(() => { this.s.toast = null; this.render(); }, 2600);
  }
  step() { return this.plat === 'desktop' ? 2 : 1; }

  // ---------- Input ----------
  onDown(e) {
    window.__active = this;
    this.swiped = false;
    const sheet = e.target.closest('.notesheet');
    const zone = e.target.closest('[data-act="zone"]');
    this.down = (sheet || zone) ? { x: e.clientX, y: e.clientY, sheet: !!sheet } : null;
  }
  onUp(e) {
    if (!this.down) return;
    const dx = e.clientX - this.down.x, dy = e.clientY - this.down.y, d = this.down; this.down = null;
    if (d.sheet && Math.abs(dy) > 45 && Math.abs(dy) > Math.abs(dx)) { this.swiped = true; dy > 0 ? this.closeNote('swipe down') : this.follow('swipe up'); return; }
    if (!d.sheet && Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy) && !this.s.note && !this.s.panel) { this.swiped = true; dx < 0 ? this.turn(1, 'swipe') : this.turn(-1, 'swipe'); }
  }
  onClick(e) {
    if (this.swiped) { this.swiped = false; return; }
    const t = e.target.closest('[data-act]');
    if (!t || !this.host.contains(t)) return;
    window.__active = this;
    const a = t.dataset.act, arg = t.dataset.arg;
    if (this.plat !== 'desktop') window.amp?.haptic?.('selection');
    if (a === 'zone') {
      const r = t.getBoundingClientRect(), f = (e.clientX - r.left) / r.width;
      return this.zone(f);
    }
    this.act(a, arg);
  }
  key(e) {
    const k = e.key;
    if (k === 'Escape') { this.back('Esc'); return true; }
    if (this.s.screen !== 'reader') return false;
    if (k === 'ArrowRight' || k === 'PageDown' || k === ' ') { this.s.note ? this.closeNote('key') : this.turn(1, 'key'); return true; }
    if (k === 'ArrowLeft' || k === 'PageUp') { this.s.note ? this.closeNote('key') : this.turn(-1, 'key'); return true; }
    if (k === '+' || k === '=') { this.layout(this.s.fam, Math.min(2, this.s.size + 1)); return true; }
    if (k === '-') { this.layout(this.s.fam, Math.max(0, this.s.size - 1)); return true; }
    if (k === 't') { this.act('tab', 'text'); return true; }
    if (k === 'c') { this.act('tab', 'toc'); return true; }
    if (k === 'm') { this.set({ chrome: !this.s.chrome, panel: null }); return true; }
    if (k === 'n') { this.openNote('key'); return true; }
    return false;
  }
  zone(f) {
    const s = this.s;
    if (s.note) return this.closeNote('tap outside');
    if (s.followed) return;
    if (s.panel) { log(`${this.name}: tap on page closes ${s.panel}`); return this.set({ panel: null, chrome: this.plat === 'desktop' && this.dir === 'B' }); }
    if (f < 0.33) return this.turn(-1, 'tap');
    if (f > 0.67) return this.turn(1, 'tap');
    if (this.plat === 'desktop' && this.dir === 'B') return;
    this.set({ chrome: !s.chrome });
  }
  back(how) {
    const s = this.s;
    if (s.note) return this.closeNote(how);
    if (s.followed) return this.ret(how);
    if (s.panel) return this.set({ panel: null });
    if (s.chrome && !(this.plat === 'desktop' && this.dir === 'B')) return this.set({ chrome: false });
    if (s.screen === 'reader') { log(`${this.name}: ${how} → Library`); return this.set({ screen: 'library', chrome: this.plat === 'desktop' && this.dir === 'B' }); }
  }
  act(a, arg) {
    const s = this.s;
    switch (a) {
      case 'open': {
        const b = BOOKS.find(x => x.id === arg);
        if (b.id !== 'warpeace') return this.toast(`Sample data. Only War and Peace has Sanguine pages here.`);
        log(`${this.name}: open War and Peace at Chapter II, page ${s.page + 1}`);
        return this.set({ screen: 'reader', chrome: this.plat === 'desktop' && this.dir === 'B', panel: null });
      }
      case 'lib': return this.set({ screen: 'library', panel: null, chrome: false, followed: false });
      case 'sysback': return this.back('system Back');
      case 'next': return this.turn(1, 'button');
      case 'prev': return this.turn(-1, 'button');
      case 'tab': {
        if (s.note) this.s.note = false;
        const p = s.panel === arg ? null : arg;
        if (p === 'toc') this.s.tocPage = null;
        log(`${this.name}: ${p ? 'open ' + p : 'close ' + arg}`);
        return this.set({ panel: p, chrome: p ? true : s.chrome }, p);
      }
      case 'size': return this.layout(s.fam, arg === '+' ? Math.min(2, s.size + 1) : arg === '-' ? Math.max(0, s.size - 1) : +arg);
      case 'fam': return this.layout(arg, s.size);
      case 'theme': log(`${this.name}: theme ${arg} (simulated tint)`); return this.set({ theme: arg });
      case 'note': return this.openNote('tap on *');
      case 'closenote': return this.closeNote('close button');
      case 'follow': return this.follow('Go to note');
      case 'return': return this.ret('Return button');
      case 'toc': {
        const e = TOC[+arg];
        if (e.spine === 3) { log(`${this.name}: contents → Chapter II`); return this.set({ page: 0, panel: null, chrome: this.plat === 'desktop' && this.dir === 'B', followed: false }); }
        return this.toast(`Only Chapter II is rendered in this sample. ${nice(e.label)} is spine item ${e.spine}.`);
      }
      case 'tocpage': return this.set({ tocPage: Math.max(0, (s.tocPage ?? this.curTocPage()) + +arg) });
      case 'libview': return this.set({ libView: arg });
      case 'mark': return this.set({ mark: !s.mark });
      case 'sim': return this.toast(arg || 'Simulated control.');
    }
  }
  turn(d, how) {
    const s = this.s, c = this.cfg();
    if (s.note || s.followed) return;
    const n = s.page + d * this.step();
    if (n < 0) return this.toast('Start of the sample. Chapter I is not rendered.');
    if (n >= c.pages.length) return this.toast(`Sample ends here. Sanguine counts ${c.total} pages in Chapter II at this size.`);
    log(`${this.name}: ${how} → page ${n + 1} of ${c.total}`);
    this.set({ page: n, panel: null, chrome: this.plat === 'desktop' && this.dir === 'B' ? true : false });
  }
  // Keep the passage: find the page that holds the first byte of the current page, as Reader.resize keeps an anchor.
  layout(fam, size) {
    const s = this.s, old = this.cfg(), anchor = old.pages[s.page].offset;
    const c = this.cfg(fam, size);
    this.reanchor(c, anchor, fam, size);
  }
  reanchor(c, anchor, fam, size) {
    let i = 0;
    for (let k = 0; k < c.pages.length; k++) if (c.pages[k].offset <= anchor) i = k;
    if (this.step() === 2) i -= i % 2;
    log(`${this.name}: ${FAMS[fam]} ${SIZES[this.form][size]} px; byte ${anchor} → page ${i + 1} of ${c.total}`);
    this.set({ fam, size, page: i });
  }
  openNote(how) {
    const c = this.cfg(), s = this.s;
    if (!this.visible(c.marker.page)) return this.toast('No note reference on this page.');
    log(`${this.name}: ${how} → Reader.note(${c.marker.href}); page stays ${s.page + 1}`);
    this.noteFrom = s.page;
    this.set({ note: true, panel: null, chrome: this.plat === 'desktop' && this.dir === 'B' }, 'note');
  }
  closeNote(how) {
    const same = this.noteFrom === this.s.page;
    log(`${this.name}: note closed by ${how}; still on page ${this.s.page + 1}${same ? ' (unchanged)' : ''}`);
    this.set({ note: false });
    this.toast(`Note closed · still on page ${this.s.page + 1}`);
  }
  follow(how) {
    log(`${this.name}: ${how} → Reader.follow to the note at the end of Chapter II`);
    clearTimeout(this.tt);
    this.set({ note: false, followed: true, toast: null, chrome: this.plat === 'desktop' && this.dir === 'B' });
  }
  ret(how) {
    const c = this.cfg();
    log(`${this.name}: ${how} → Reader.return_from_link; Sanguine matched every pixel: ${c.returned}`);
    this.set({ followed: false });
    this.toast(`Back on page ${this.s.page + 1}. Sanguine restored the same pixels.`);
  }
  visible(p) { return p >= this.s.page && p < this.s.page + this.step(); }
  curTocPage() { return Math.floor(CUR_TOC / this.tocRows()); }
  tocRows() { return this.plat === 'desktop' ? 9 : 10; }

  // ---------- Render ----------
  render() {
    const s = this.s, g = this.geom();
    const cls = `screen dir${this.dir} t-${s.theme}`;
    let h = '';
    if (this.plat === 'ios') h += `<div class="island"></div><div class="status" data-src="sim"><span>9:41</span>${STATUS_ICONS}</div>`;
    if (this.plat === 'android') h += `<div class="punch"></div><div class="status" data-src="sim"><span>9:41</span>${STATUS_ICONS}</div>`;
    if (this.plat === 'desktop') h += `<div class="titlebar"><span class="dots"><i></i><i></i><i></i></span><span class="ttl">${s.screen === 'reader' ? 'War and Peace — Sanguine' : 'Sanguine — Library'}</span><span class="kbd">← → Esc + − T C N</span></div>`;
    h += s.screen === 'library' ? this.library(g) : this.reader(g);
    if (this.plat === 'ios') h += `<div class="homebar"></div>`;
    if (this.plat === 'android') h += `<div class="navbar" data-src="sim"><button class="sysback" data-act="sysback" style="pointer-events:auto">◁ Back</button><span class="pill"></span></div>`;
    if (s.toast) h += `<div class="toast">${esc(s.toast)}</div>`;
    this.host.innerHTML = `<div class="${cls}">${h}</div>`;
    if (this.anim === 'toc') { const cur = this.host.querySelector('.trow.cur'); if (cur) cur.scrollIntoView({ block: 'center' }); }
    this.anim = null;
  }

  pageImg(c, i, g, k) {
    const p = c.pages[i], left = g.lefts[k];
    if (this.s.followed && k === 0) {
      return `<div class="pg" style="left:${left}px;top:${g.pageTop}px;width:${g.pageW}px;height:${g.pageH}px" data-src="engine"><img class="page" src="${c.followed.src}" alt="${esc(c.followed.text)}"></div>`;
    }
    if (!p || (this.s.followed && k > 0)) return `<div class="pg" style="left:${left}px;top:${g.pageTop}px;width:${g.pageW}px;height:${g.pageH}px"></div>`;
    let extra = '';
    const m = c.marker;
    if (m.page === i && !this.s.followed) {
      const cx = (m.x + m.advance / 2) * this.k, cy = (m.baseline - m.size * 0.33) * this.k, r = Math.max(19, m.size * 0.95 * this.k);
      extra += `<button class="hot${this.s.note ? ' on' : ''}" data-act="note" aria-label="Note reference" style="left:${cx - r}px;top:${cy - r}px;width:${2 * r}px;height:${2 * r}px" data-src="engine"></button>`;
      if (this.s.note) {
        const mg = MARGIN[this.form];
        extra += `<div class="lineband" style="left:${mg - 4}px;right:${mg - 4}px;top:${(m.baseline - m.size * 1.02) * this.k}px;height:${m.size * 1.3 * this.k}px"></div>`;
      }
    }
    return `<div class="pg" style="left:${left}px;top:${g.pageTop}px;width:${g.pageW}px;height:${g.pageH}px"><img class="page" data-src="engine" src="${p.src}" alt="${esc(p.text)}" data-page="${i}">${extra}</div>`;
  }

  reader(g) {
    const s = this.s, c = this.cfg();
    let h = '';
    for (let k = 0; k < g.lefts.length; k++) h += this.pageImg(c, s.page + k, g, k);
    h += `<div data-act="zone" style="position:absolute;left:0;right:0;top:${g.pageTop}px;height:${g.footTop + g.footH - g.pageTop}px;z-index:2"></div>`;
    h += this.dir === 'A' ? this.readerA(g, c) : this.readerB(g, c);
    return h;
  }

  // ---------- Direction A ----------
  stripsA(g, c) {
    const s = this.s, n = s.page + 1, last = Math.min(c.total, s.page + this.step());
    const left = s.followed ? 'Note · end of chapter' : `${c.total - last} pages left`;
    const right = s.followed ? '' : (this.step() === 2 ? `${n}–${last} / ${c.total}` : `${n} / ${c.total}`);
    let h = `<div class="strip" style="top:${g.footTop}px;height:${g.footH}px" data-src="engine"><span>${left}</span><span>${right}</span></div>`;
    if (this.plat === 'desktop') h += `<div class="strip" style="top:${g.top}px;height:30px"><span data-src="sim">9:41</span><span class="c">Chapter II</span><span data-src="sim">${s.mark ? 'Bookmarked' : ''}</span></div>`;
    return h;
  }
  readerA(g, c) {
    const s = this.s, d = this.plat === 'desktop';
    let h = this.stripsA(g, c);
    if (s.mark && !s.followed) h += `<svg style="position:absolute;z-index:6;right:${d ? 90 : 22}px;top:${g.pageTop}px" width="22" height="34" viewBox="0 0 22 34"><path d="M0 0h22v34l-11-8-11 8z" fill="var(--ink)"/></svg>`;
    if (s.followed) {
      h += `<button class="returnbar" data-act="return" style="bottom:${844 - g.footTop + 12 - (d ? 44 : 0)}px;${d ? 'left:340px;right:340px' : ''}">${ic('ret', 20)} Return to passage · page ${s.page + 1}</button>`;
    }
    if (s.note) h += this.noteA(g, c);
    if (!s.chrome) return h;
    const tabsH = 66, tabsTop = g.bottom - tabsH;
    h += `<div class="bar top" style="top:${g.top}px">
      <button class="cell grow" data-act="lib">${ic(this.plat === 'android' ? 'arrow' : 'back')} Library</button>
      <button class="cell" data-act="sim" data-arg="Search is not part of this prototype." aria-label="Search" data-src="sim">${ic('search')}</button>
      <button class="cell${s.mark ? ' pressed' : ''}" data-act="mark" aria-label="Bookmark" data-src="sim">${ic('bookmark')}</button>
      <button class="cell" data-act="tab" data-arg="theme" aria-label="Appearance">${ic('gear')}</button></div>`;
    const tab = (id, icon, label) => `<button class="cell tab" data-act="tab" data-arg="${id}" aria-selected="${s.panel === id}">${icon}${label}</button>`;
    h += `<div class="bar tabs" style="top:${tabsTop}px;height:${tabsH + (d ? 0 : 0)}px">${tab('toc', ic('toc'), 'Contents')}${tab('text', '<span style="font:600 19px/22px var(--serif)">Aa</span>', 'Text')}${tab('theme', ic('theme'), 'Theme')}</div>`;
    const pw = d ? 'left:50%;width:600px;margin-left:-300px;border-left:3px solid var(--line);border-right:3px solid var(--line);' : '';
    if (s.panel === 'text') {
      const sz = SIZES[this.form], pos = k => 6 + k * 44 + '%';
      h += `<div class="panel" style="bottom:${g.H - tabsTop}px;${pw}">
        <div class="row"><span class="lbl">Font</span><div class="opts">${['L', 'N'].map(f => `<button class="fambtn" data-act="fam" data-arg="${f}" aria-pressed="${s.fam === f}" aria-label="${FAMS[f]}"><img class="swatch" src="${DATA.swatches[f]}" alt="" data-src="engine"><span style="font-size:10.5px;font-family:var(--mono)">${FAMS[f]}</span></button>`).join('')}</div></div>
        <div class="row"><span class="lbl">Size</span><div class="stepper">
          <button class="sq" data-act="size" data-arg="-" ${s.size === 0 ? 'disabled' : ''} aria-label="Smaller">−</button>
          <div class="track">${[0, 1, 2].map(k => `<span class="mark" style="left:${pos(k)}" data-act="size" data-arg="${k}"></span>`).join('')}<span class="rule"></span><span class="knob" style="left:${pos(s.size)}"></span>${[0, 1, 2].map(k => `<button data-act="size" data-arg="${k}" aria-label="Size ${sz[k]}" style="position:absolute;top:0;bottom:0;left:calc(${pos(k)} - 22px);width:44px"></button>`).join('')}</div>
          <button class="sq" data-act="size" data-arg="+" ${s.size === 2 ? 'disabled' : ''} aria-label="Larger">+</button></div>
          <span class="val">${sz[s.size]} px</span></div>
        <div class="row" style="min-height:34px;font:11px/1.35 var(--mono);color:var(--muted)">Pages re-laid by Sanguine · ${c.total} in this chapter</div></div>`;
    }
    if (s.panel === 'theme' && this.appearance) h += this.appearance(g.H - tabsTop, pw);
    else if (s.panel === 'theme') {
      const sw = { paper: '#fff', sepia: '#f5eddc', night: '#161616' };
      h += `<div class="panel" style="bottom:${g.H - tabsTop}px;${pw}"><div class="row"><span class="lbl">Theme</span><div class="opts">${THEMES.map(([k, l]) => `<button data-act="theme" data-arg="${k}" aria-pressed="${s.theme === k}" data-src="sim"><i style="width:16px;height:16px;border:2px solid currentColor;border-radius:3px;background:${sw[k]}"></i>${l}</button>`).join('')}</div></div>
        <div class="row" style="min-height:34px;font:11px/1.35 var(--mono);color:var(--muted)">Theme tint is simulated over the engine's gray pages</div></div>`;
    }
    if (s.panel === 'toc') h += this.tocA(g, tabsTop);
    return h;
  }
  noteA(g, c) {
    const m = c.marker, k = m.page - this.s.page, d = this.plat === 'desktop';
    const pageLeft = g.lefts[k];
    const cx = pageLeft + (m.x + m.advance / 2) * this.k, cyTop = g.pageTop + (m.baseline - m.size * 1.05) * this.k, cyBot = g.pageTop + (m.baseline + m.size * 0.35) * this.k;
    const w = d ? 420 : g.W - 20, left = d ? Math.min(Math.max(cx - w / 2, pageLeft), pageLeft + g.pageW - w) : 10;
    const bodyH = c.note.h * this.k + 12, cardH = 44 + bodyH + 6;
    // Prefer the space above: it covers text already read, not the lines that come next.
    const below = cyTop - 14 - cardH < g.pageTop + 8 && cyBot + 14 + cardH < g.footTop;
    const top = below ? cyBot + 14 : cyTop - 14 - cardH;
    const nx = cx - left - 12;
    const notch = below ? `top:-12px;left:${nx}px;border-right:0;border-bottom:0` : `bottom:-12px;left:${nx}px;border-left:0;border-top:0`;
    return `<div class="scrim" data-act="zone"></div>
      <div class="notecard anim-pop" role="dialog" aria-label="Note" style="left:${left}px;top:${top}px;width:${w}px">
        <span class="notch" style="${notch}"></span>
        <div class="nh"><span class="t">Note *</span><button data-act="follow">${ic('link', 18)} Go to note</button><button data-act="closenote" aria-label="Close note">${ic('close', 18)}</button></div>
        <div class="nb" data-src="engine"><img class="note-img" src="${c.note.src}" alt="${esc(c.note.text)}" style="width:${c.note.w * this.k}px;height:${c.note.h * this.k}px"></div>
      </div>`;
  }
  tocA(g, tabsTop) {
    const s = this.s, d = this.plat === 'desktop', rows = this.tocRows();
    const pages = Math.ceil(TOC.length / rows), p = Math.min(pages - 1, s.tocPage ?? this.curTocPage());
    const items = TOC.slice(p * rows, p * rows + rows);
    const body = items.map(e => e.head
      ? `<button class="lrow head" data-act="toc" data-arg="${e.i}">${esc(e.label)}</button>`
      : `<button class="lrow${e.i === CUR_TOC ? ' cur' : ''}" data-act="toc" data-arg="${e.i}"><span>${esc(nice(e.label))}</span><span class="pgn">${e.spine === 3 ? `Reading · ${s.page + 1}/${this.cfg().total}` : ''}</span></button>`).join('');
    return `<div class="list" style="top:${g.top}px;height:${tabsTop - g.top}px;${d ? 'width:480px;border-right:3px solid var(--line)' : ''}" data-src="engine">
      <div class="bar top" style="position:relative;"><span class="cell grow" style="font:600 12px var(--mono);letter-spacing:.1em;text-transform:uppercase">Contents · ${TOC.length}</span><button class="cell" data-act="tab" data-arg="toc" aria-label="Close contents">${ic('close')}</button></div>
      ${body}
      <div class="pager"><button data-act="tocpage" data-arg="-1" ${p === 0 ? 'disabled' : ''} aria-label="Previous page">‹</button><span class="pc">${p + 1} / ${pages}</span><button data-act="tocpage" data-arg="1" ${p >= pages - 1 ? 'disabled' : ''} aria-label="Next page">›</button></div></div>`;
  }

  // ---------- Direction B ----------
  readerB(g, c) {
    const s = this.s, d = this.plat === 'desktop';
    let h = '';
    const n = s.page + 1, last = Math.min(c.total, s.page + this.step());
    const ticks = Array.from({ length: c.total - 1 }, (_, k) => `<b style="left:${(k + 1) / c.total * 100}%"></b>`).join('');
    const foot = (left, w) => `<div class="foot" style="top:${g.footTop}px;${w ? `left:${left}px;width:${w}px` : ''}" data-src="engine"><div class="track"><i style="width:${last / c.total * 100}%"></i>${ticks}</div><div class="txt"><span>${s.followed ? 'Note · end of Chapter II' : (this.step() === 2 ? `Pages ${n}–${last} of ${c.total}` : `${n} of ${c.total}`)}</span><span>${s.followed ? '' : `${c.total - last} left in chapter`}</span></div></div>`;
    h += d ? foot(g.lefts[0], g.lefts[1] + g.pageW - g.lefts[0]) : foot();
    if (s.mark && !s.followed) h += `<svg style="position:absolute;z-index:6;right:${d ? 90 : 26}px;top:${g.pageTop}px" width="18" height="30" viewBox="0 0 18 30"><path d="M0 0h18v30l-9-7-9 7z" fill="var(--blood)"/></svg>`;
    if (s.followed) h += `<button class="returnpill" data-act="return" style="bottom:${g.H - g.footTop + 18}px">${ic('ret', 18)} Back to the passage · page ${s.page + 1}</button>`;
    if (s.note) h += this.noteB(g, c);
    if (d) return h + this.chromeBDesk(g, c);
    if (!s.chrome) return h;
    const tb = this.plat === 'ios' ? 52 : 60;
    h += `<div class="topbar" style="top:0;padding-top:${g.top}px;height:${g.top + tb}px">
      ${this.plat === 'ios' ? `<button class="back" data-act="lib">${ic('back', 24)}Library</button>` : `<button class="ib" data-act="lib" aria-label="Back to library">${ic('arrow', 24)}</button>`}
      <div class="ttl"><b>War and Peace</b><span>Chapter II</span></div>
      ${this.plat === 'ios' ? '<span style="width:78px"></span>' : `<button class="ib" data-act="sim" data-arg="Overflow menu is not part of this prototype." data-src="sim">${ic('more', 24)}</button>`}</div>`;
    const dk = (id, icon, label) => `<button class="dk" data-act="${id === 'mark' ? 'mark' : 'tab'}" data-arg="${id}" aria-selected="${id === 'mark' ? s.mark : s.panel === id}"><span class="ico">${icon}</span>${label}</button>`;
    const dockStyle = this.plat === 'ios' ? `bottom:${g.H - g.footTop + 14}px` : `bottom:${g.H - g.bottom}px`;
    if (!s.panel) h += `<div class="dock" style="${dockStyle}">${dk('toc', ic('toc'), 'Contents')}${dk('text', '<span style="font:600 19px/22px var(--serif)">Aa</span>', 'Type')}${dk('mark', ic('bookmark'), s.mark ? 'Marked' : 'Bookmark')}</div>`;
    if (s.panel === 'text') h += `<div class="sheet ${this.anim === 'text' ? 'anim-up' : ''}" style="bottom:0;padding-bottom:${g.H - g.bottom}px">${this.typeRowsB(c)}</div>`;
    if (s.panel === 'toc') h += this.tocB(g, g.H * 0.82);
    return h;
  }
  typeRowsB(c, closeBtn = true) {
    const s = this.s, sz = SIZES[this.form];
    return `${this.plat === 'desktop' ? '' : '<div class="grab"></div>'}
      <div class="sh"><h3>Type</h3>${closeBtn ? `<button class="ib" data-act="tab" data-arg="text" aria-label="Close type">${ic('close', 20)}</button>` : ''}</div>
      <div class="krow"><span class="lbl">Font size<small>${sz[s.size]} px · ${c.total} pages in chapter</small></span><div class="toggle">${[0, 1, 2].map(k => `<button data-act="size" data-arg="${k}" aria-pressed="${s.size === k}" style="font-size:${13 + k * 4}px">Aa</button>`).join('')}</div></div>
      <div class="krow"><span class="lbl">Font</span><div class="toggle">${['L', 'N'].map(f => `<button class="fambtn" data-act="fam" data-arg="${f}" aria-pressed="${s.fam === f}" aria-label="${FAMS[f]}"><img class="swatch" src="${DATA.swatches[f]}" alt="" data-src="engine">${FAMS[f]}</button>`).join('')}</div></div>
      <div class="krow" data-src="sim"><span class="lbl">Theme</span><div class="toggle">${THEMES.map(([k, l]) => `<button data-act="theme" data-arg="${k}" aria-pressed="${s.theme === k}" style="font-family:var(--ui);font-size:13px">${l}</button>`).join('')}</div></div>`;
  }
  chromeBDesk(g, c) {
    const s = this.s;
    let h = `<div class="topbar" style="top:${g.top}px;height:30px;gap:4px;padding:0 14px;border-bottom:0;background:transparent;backdrop-filter:none">
      <button class="back" data-act="lib" style="height:30px;font-size:13.5px">${ic('back', 18)}Library</button>
      <button class="ib" style="width:34px;height:30px" data-act="tab" data-arg="toc" aria-label="Contents" aria-pressed="${s.panel === 'toc'}">${ic('toc', 18)}</button>
      <div class="ttl"><b style="display:inline;font-size:13px">War and Peace</b> <span>· Chapter II</span></div>
      <button class="ib" style="width:34px;height:30px" data-act="mark" aria-label="Bookmark" data-src="sim">${ic('bookmark', 18)}</button>
      <button class="ib" style="width:40px;height:30px;font:600 15px var(--serif)" data-act="tab" data-arg="text" aria-label="Type">Aa</button></div>`;
    if (s.panel === 'text') h += `<div class="sheet anim-pop" style="top:${g.top + 34}px;right:16px;left:auto;width:380px;border-radius:14px;border:1px solid var(--line);padding-bottom:6px">${this.typeRowsB(c)}</div>`;
    if (s.panel === 'toc') h += this.tocB(g, null);
    return h;
  }
  noteB(g, c) {
    const m = c.marker, k = m.page - this.s.page, d = this.plat === 'desktop';
    const bodyH = c.note.h * this.k;
    const left = d ? g.lefts[k] : 0, w = d ? g.pageW : g.W;
    const bottom = d ? g.H - (g.pageTop + g.pageH) : g.H - g.footTop - g.footH;
    return `<div class="scrim" data-act="zone"></div>
      <div class="notesheet ${this.anim === 'note' ? 'anim-up' : ''}" role="dialog" aria-label="Note" style="left:${left}px;width:${w}px;bottom:${bottom}px;padding-bottom:${d ? 6 : g.H - g.bottom + 6 - (g.H - g.footTop - g.footH) + 0}px">
        <div class="nh"><span class="t">Note</span><button class="ctx" data-act="follow">${ic('link', 17)} Read in context</button><button class="ib" data-act="closenote" aria-label="Close note">${ic('close', 20)}</button></div>
        <div class="nb" data-src="engine"><img class="note-img" src="${c.note.src}" alt="${esc(c.note.text)}" style="width:${c.note.w * this.k}px;height:${bodyH}px"></div>
        <div class="hint">${d ? 'Esc or click the page to close' : 'Swipe down to close · swipe up to read in context'}</div>
      </div>`;
  }
  tocB(g, height) {
    const d = this.plat === 'desktop';
    const rows = TOC.map(e => e.head ? `<button class="trow head" data-act="toc" data-arg="${e.i}">${esc(nice(e.label))}</button>`
      : `<button class="trow${e.i === CUR_TOC ? ' cur' : ''}" data-act="toc" data-arg="${e.i}"><span>${esc(nice(e.label))}</span><span class="pgn">${e.i === CUR_TOC ? `Reading · ${this.s.page + 1}/${this.cfg().total}` : ''}</span></button>`).join('');
    if (d) return `<div class="sheet anim-pop" style="top:${g.top + 34}px;bottom:0;left:0;width:340px;border-radius:0 14px 0 0;display:flex;flex-direction:column" data-src="engine"><div class="sh" style="padding-top:12px"><h3>Contents</h3><button class="ib" data-act="tab" data-arg="toc" aria-label="Close contents">${ic('close', 20)}</button></div><div class="search" data-src="sim">${ic('search', 17)} Search ${TOC.length} headings</div><div class="tlist">${rows}</div></div>`;
    return `<div class="scrim" data-act="tab" data-arg="toc" style="background:rgba(0,0,0,.18);z-index:58"></div><div class="sheet ${this.anim === 'toc' ? 'anim-up' : ''}" style="bottom:0;height:${height}px;display:flex;flex-direction:column;padding-bottom:${g.H - g.bottom}px" data-src="engine"><div class="grab"></div><div class="sh"><h3>Contents</h3><button class="ib" data-act="tab" data-arg="toc" aria-label="Close contents">${ic('close', 20)}</button></div><div class="search" data-src="sim">${ic('search', 17)} Search ${TOC.length} headings</div><div class="tlist">${rows}</div></div>`;
  }

  // ---------- Library ----------
  coverA(b) {
    if (b.cover) return `<div class="cv"><img src="${DATA.covers[b.cover]}" alt="${esc(b.t)} cover"></div>`;
    return `<div class="cv"><div class="plain">${esc(b.t)}<small>${esc(b.a)}</small></div></div>`;
  }
  coverB(b) {
    if (b.cover) return `<img src="${DATA.covers[b.cover]}" alt="${esc(b.t)} cover">`;
    return `<div class="plainb" style="background:${b.c}">${esc(b.t)}</div>`;
  }
  progA(b) {
    if (b.st === 'done') return `<div class="prog"><i style="width:100%"></i></div><div class="done">${ic('check', 13)} DONE</div>`;
    if (b.st === 'new') return `<div class="done">NEW</div>`;
    return `<div class="prog"><i style="width:${Math.max(3, b.p * 100)}%"></i></div>`;
  }
  library(g) {
    return this.dir === 'A' ? this.libA(g) : this.libB(g);
  }
  libA(g) {
    const s = this.s, d = this.plat === 'desktop', v = s.libView;
    const vcell = (id, icon) => `<button class="cell" data-act="libview" data-arg="${id}" aria-pressed="${v === id}" aria-label="${id} view">${ic(icon, 20)}</button>`;
    let body = '';
    if (v === 'grid') body = `<div class="grid" style="grid-template-columns:repeat(${d ? 6 : 3},1fr)">${BOOKS.map(b => `<button class="book" data-act="open" data-arg="${b.id}" style="text-align:left">${this.coverA(b)}${this.progA(b)}</button>`).join('')}</div>`;
    if (v === 'home') body = `<div class="grid" style="grid-template-columns:repeat(${d ? 4 : 2},1fr)">${BOOKS.filter(b => b.st === 'reading').map(b => `<button class="book" data-act="open" data-arg="${b.id}" style="text-align:left">${this.coverA(b)}<div class="prog"><i style="width:${Math.max(3, b.p * 100)}%"></i></div><div class="done">${Math.round(b.p * 100)}% · ${esc(b.at)}</div></button>`).join('')}</div>`;
    if (v === 'list') body = BOOKS.slice(0, d ? 8 : 7).map(b => `<button class="lrow2" data-act="open" data-arg="${b.id}">${this.coverA(b)}<div class="meta"><b>${esc(b.t)}</b><span>${esc(b.a)}</span></div><div class="pct">${b.st === 'done' ? 'DONE' : b.st === 'new' ? 'NEW' : Math.round(b.p * 100) + '%'}${b.st === 'reading' ? `<div class="prog"><i style="width:${Math.max(3, b.p * 100)}%"></i></div>` : ''}</div></button>`).join('');
    return `<div class="lib" style="top:${g.top}px;bottom:${g.H - g.bottom}px" data-src="sample">
      <div class="bar top" style="position:relative"><span class="cell grow">Library <span style="font:600 12px var(--mono);margin-left:8px">${BOOKS.length}</span></span><button class="cell" data-act="sim" data-arg="Search is not part of this prototype." aria-label="Search">${ic('search')}</button><button class="cell" data-act="sim" data-arg="More is not part of this prototype." aria-label="More">${ic('more')}</button></div>
      <div class="sub"><button class="sort" data-act="sim" data-arg="Sorting is not part of this prototype.">${v === 'home' ? 'Now reading' : 'Recently opened ▾'}</button>${vcell('home', 'home')}${vcell('list', 'list')}${vcell('grid', 'grid')}</div>
      <div style="flex:1;overflow:hidden">${body}</div>
      <div class="pager"><button disabled aria-label="Previous page">‹</button><span class="pc">1 / 1</span><button disabled aria-label="Next page">›</button></div></div>`;
  }
  libB(g) {
    const d = this.plat === 'desktop', wp = BOOKS[0], c = this.cfg();
    const hero = `<button class="hero" data-act="open" data-arg="warpeace"><img src="${DATA.covers.warpeace}" alt="War and Peace cover"><div class="m"><span class="k">Continue reading</span><b>War and Peace</b><span>Leo Tolstoy</span><span data-src="engine">Chapter II · page ${this.s.page + 1} of ${c.total}</span><div class="ptrack"><i style="width:${(this.s.page + 1) / c.total * 100}%"></i></div><span class="resume">Resume</span></div></button>`;
    const chip = b => b.st === 'done' ? '<span class="chip">Finished</span>' : b.st === 'new' ? '<span class="chip new">New</span>' : `<span class="chip">${Math.round(b.p * 100)}%</span>`;
    if (d) {
      return `<div class="side" style="top:${g.top}px;bottom:0" data-src="sample"><a class="on">${ic('books', 18)} Library</a><a>${ic('clock', 18)} Reading now</a><a>${ic('check', 18)} Finished</a><a>${ic('list', 18)} Collections</a></div>
        <div class="lib" style="top:${g.top}px;left:220px" data-src="sample"><div style="display:flex;align-items:center;padding:16px 28px 0"><div class="bigt" style="margin:0;flex:1">Library</div><div class="search" style="margin:0;width:260px">${ic('search', 17)} Search title or author</div></div>
        <div style="max-width:560px">${hero.replace('class="hero"', 'class="hero" style="margin:16px 28px"')}</div>
        <div class="sect" style="margin:0 28px 12px">All books · ${BOOKS.length}</div>
        <div class="bgrid">${BOOKS.map(b => `<button data-act="open" data-arg="${b.id}" style="text-align:left"><div class="cvb">${this.coverB(b)}</div><div class="bt">${esc(b.t)}</div><div class="ba">${esc(b.a)} · ${b.st === 'done' ? 'Finished' : b.st === 'new' ? 'New' : Math.round(b.p * 100) + '%'}</div></button>`).join('')}</div></div>`;
    }
    const head = this.plat === 'ios'
      ? `<div style="display:flex;justify-content:flex-end;gap:2px;padding:4px 8px 0"><button class="ib" data-act="sim" data-arg="Search is not part of this prototype." aria-label="Search">${ic('search')}</button><button class="ib" data-act="sim" data-arg="More is not part of this prototype." aria-label="More">${ic('more')}</button></div><div class="bigt">Library</div>`
      : `<div style="display:flex;align-items:center;padding:6px 6px 0 2px"><div class="bigt" style="flex:1;margin:10px 16px">Library</div><button class="ib" data-act="sim" data-arg="Search is not part of this prototype." aria-label="Search">${ic('search')}</button><button class="ib" data-act="sim" data-arg="More is not part of this prototype." aria-label="More">${ic('more')}</button></div>`;
    return `<div class="lib" style="top:${g.top}px;bottom:${g.H - g.bottom}px" data-src="sample">${head}${hero}<div class="sect">All books · ${BOOKS.length}</div>
      ${BOOKS.slice(1).map(b => `<button class="brow" data-act="open" data-arg="${b.id}"><div class="cvb">${this.coverB(b)}</div><div class="m"><b>${esc(b.t)}</b><span>${esc(b.a)}</span>${b.st === 'reading' ? `<div class="ptrack" style="max-width:150px"><i style="width:${b.p * 100}%"></i></div>` : ''}</div>${chip(b)}</button>`).join('')}</div>`;
  }
}

// ---------- Prototype shell ----------
const UI = { dir: 'A', plat: 'ios', src: false };
let APPS = [];
function build() {
  const stage = document.getElementById('stage');
  stage.innerHTML = '';
  APPS = [];
  const dirs = UI.dir === 'AB' ? ['A', 'B'] : [UI.dir];
  for (const d of dirs) {
    const col = document.createElement('div'); col.className = 'dev-col';
    const wrap = document.createElement('div'); wrap.className = 'dev-wrap';
    const dev = document.createElement('div'); dev.className = `device ${UI.plat}`;
    wrap.appendChild(dev); col.appendChild(wrap);
    const cap = document.createElement('div'); cap.className = 'dev-cap';
    cap.innerHTML = d === 'A' ? '<b>A · Ink</b> — Kobalt lineage: paged, heavy rules, no motion' : '<b>B · Paper</b> — KOReader lineage: warm paper, sheets, gestures';
    col.appendChild(cap);
    stage.appendChild(col);
    const name = `${d}/${UI.plat}`;
    const app = new App(dev, d, UI.plat, name);
    app.wrap = wrap; app.dev = dev;
    APPS.push(app);
  }
  window.__apps = APPS; window.__active = APPS[0];
  fit();
  document.querySelectorAll('#c-dir button').forEach(b => b.setAttribute('aria-pressed', b.dataset.v === UI.dir));
  document.querySelectorAll('#c-plat button').forEach(b => b.setAttribute('aria-pressed', b.dataset.v === UI.plat));
  document.getElementById('shell').classList.toggle('show-src', UI.src);
}
function fit() {
  const stage = document.getElementById('stage');
  const avail = stage.clientWidth;
  const n = APPS.length;
  for (const a of APPS) {
    const W = a.dev.offsetWidth, H = a.dev.offsetHeight;
    const side = (avail - (n - 1) * 22) / n / W, stack = avail / W;
    // Side by side while each device keeps 60% of its size; otherwise stack them at full width.
    let sc = Math.min(1, n > 1 && side < 0.6 ? stack : side);
    if (a.plat !== 'desktop') sc = Math.min(sc, Math.max(0.6, (window.innerHeight - 40) / H));
    a.dev.style.transform = `scale(${sc})`;
    a.wrap.style.width = W * sc + 'px'; a.wrap.style.height = H * sc + 'px';
  }
}
function notes() {
  const cf = DATA.configs;
  const ev = ['phone', 'desk'].map(f => ['L', 'N'].map(fam => [0, 1, 2].map(k => {
    const c = cf[`${f}-${fam}-${k}`];
    return `<tr><td>${f === 'phone' ? 'Phone' : 'Desktop'} · ${FAMS[fam]} · ${SIZES[f][k]} px</td><td>${c.total}</td><td>${c.pages.length}</td><td>${c.marker.page + 1}</td><td>${c.returned ? 'yes' : 'NO'}</td></tr>`;
  }).join('')).join('')).join('');
  document.getElementById('notes').innerHTML = `
  <div class="card"><h2>Try this</h2><ol>
    <li>Open <b>War and Peace</b> from the library.</li>
    <li>Turn pages: tap the right or left third, swipe, or use the arrow keys.</li>
    <li>Tap the <b>*</b> after <i>Pétersbourg</i> to open the note. Close it with ×, a tap on the page, Esc, Android Back or (B) a swipe down. The page does not move.</li>
    <li>Choose <b>Go to note</b> / <b>Read in context</b>, then return. Sanguine restores the same page.</li>
    <li>Tap the middle of the page for the menu. Change font and size in <b>Text</b> / <b>Type</b>. The passage stays in view.</li>
    <li>Open <b>Contents</b>. It is the book's real table of contents. Chapter II opens; other chapters are not rendered.</li>
    <li>Switch to <b>Compare</b> to use both directions side by side.</li></ol></div>
  <div class="card"><h2>What is real</h2><table>
    <tr><td><span class="sw engine"></span>Sanguine</td><td>Page images, line breaks, hyphens, page counts, the note body, the followed note page, the return to the same pixels, the contents list, font swatches.</td></tr>
    <tr><td><span class="sw sample"></span>Sample</td><td>Library books, progress and plain covers. Two covers come from their EPUB files.</td></tr>
    <tr><td><span class="sw sim"></span>Simulated</td><td>Sepia and night tints (CSS over gray pages), clock, battery, Search, Settings, bookmarks, Android Back.</td></tr>
    <tr><td>Edited</td><td>The sample book links its one <b>*</b> to its note so Sanguine's note path runs. The Gutenberg edition prints the note as a plain paragraph.</td></tr></table></div>
  <div class="card"><h2>Two directions, one language</h2><table>
    <tr><th></th><th>A · Ink</th><th>B · Paper</th></tr>
    <tr><td>From</td><td>Kobalt: full-width bars, heavy rules, mono tab labels, inverted selection</td><td>KOReader: footnote panel with a thick top rule, Aa size toggles, status line</td></tr>
    <tr><td>Note</td><td>Card anchored to the reference, with a notch</td><td>Panel from the bottom; swipe down to close, up to read in context</td></tr>
    <tr><td>Type</td><td>Stepper with snap marks, font swatches</td><td>Rows of segmented toggles</td></tr>
    <tr><td>Lists</td><td>Paged, no scrolling (e-ink friendly)</td><td>Scrolling sheet</td></tr>
    <tr><td>Library</td><td>Home, list and cover grid with outlined progress bars</td><td>Continue-reading card and list</td></tr>
    <tr><td>Motion, color</td><td>None; black and white</td><td>Short slides; warm paper, sanguine red accent</td></tr>
    <tr><td>Shared</td><td colspan="2">Same nouns (Library, Contents, Note), tap thirds (back · menu · forward), the note never moves the page, numbers from the engine, UI sans with book serif</td></tr></table></div>
  <div class="card"><h2>Platform adaptation</h2><table>
    <tr><td>iOS</td><td>Status bar and home indicator, "‹ Library" back, sheets with a grabber, floating dock in B.</td></tr>
    <tr><td>Android</td><td>Status bar and gesture bar, ← back arrow, system Back closes the top layer first, bottom navigation in B.</td></tr>
    <tr><td>Desktop</td><td>Two-page spread, keyboard (← → Esc + − T C N M), note as a popover (A) or a panel docked to its page (B), contents sidebar in B.</td></tr></table></div>
  <div class="card" style="grid-column:1/-1"><details><summary>Engine evidence: 12 settings, every note found, every return pixel-exact</summary><table><tr><th>Setting</th><th>Chapter II pages (Sanguine count)</th><th>Pages in sample</th><th>Note on page</th><th>Follow and return kept every pixel</th></tr>${ev}</table></details></div>
  <div class="card" style="grid-column:1/-1"><details open><summary>Interaction log</summary><div class="log" id="log">Use the prototype; actions appear here.</div></details></div>`;
}

function fromHash() {
  const [d, p] = location.hash.slice(1).split('/');
  UI.dir = ['A', 'B', 'AB'].includes(d) ? d : 'A';
  UI.plat = ['ios', 'android', 'desktop'].includes(p) ? p : 'ios';
}
function go() { const h = `#${UI.dir}/${UI.plat}`; if (location.hash !== h) history.replaceState(null, '', h); build(); }
document.getElementById('c-dir').addEventListener('click', e => { const b = e.target.closest('button'); if (b) { UI.dir = b.dataset.v; go(); } });
document.getElementById('c-plat').addEventListener('click', e => { const b = e.target.closest('button'); if (b) { UI.plat = b.dataset.v; go(); } });
window.addEventListener('hashchange', () => { fromHash(); build(); });
document.getElementById('c-src').addEventListener('change', e => { UI.src = e.target.checked; document.getElementById('shell').classList.toggle('show-src', UI.src); });
document.getElementById('c-reset').addEventListener('click', () => build());
document.addEventListener('keydown', e => { const a = window.__active; if (a && a.key(e)) e.preventDefault(); });
window.addEventListener('resize', fit);
notes();
fromHash();
build();
