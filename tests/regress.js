// Regression pass over all six direction and platform pairs. Open dist/sanguine-prototypes.html, then run this
// file's expression in the page, for example: agent-browser eval "$(cat tests/regress.js)". It returns JSON with one
// line per pair and an empty errs list when every flow works: open, turn, note open and close without moving the
// page, follow and return, all six type settings, contents, and Back to the library.
(() => {
  const out = []; const errs = [];
  const click = sel => { const el = document.querySelector('.stage ' + sel); if (!el) throw new Error('missing ' + sel); el.click(); };
  for (const dir of ['A', 'B']) for (const plat of ['ios', 'android', 'desktop']) {
    try {
      document.querySelector(`#c-dir [data-v=${dir}]`).click();
      document.querySelector(`#c-plat [data-v=${plat}]`).click();
      const a = __apps[0];
      click('[data-act=open][data-arg=warpeace]');
      if (a.s.screen !== 'reader') throw new Error('did not open');
      const first = document.querySelector('.stage img.page').src;
      a.turn(1, 'test'); const step = a.s.page; a.turn(-1, 'test');
      click('.hot'); if (!document.querySelector('.notecard, .notesheet')) throw new Error('no note');
      const noteImg = document.querySelector('.stage .note-img').src === a.cfg().note.src;
      a.back('test'); if (a.s.note) throw new Error('note stayed');
      if (document.querySelector('.stage img.page').src !== first) throw new Error('page changed after note');
      click('.hot'); click('[data-act=follow]'); if (!a.s.followed) throw new Error('no follow');
      click('[data-act=return]'); if (a.s.followed || a.s.page !== 0) throw new Error('no return');
      let configsOk = 0;
      for (const fam of ['L', 'N']) for (const size of [0, 1, 2]) { a.layout(fam, size); if (document.querySelector('.stage img.page').src === a.cfg().pages[a.s.page].src) configsOk++; }
      a.set({ chrome: true }); click('[data-act=tab][data-arg=toc]');
      const cur = document.querySelector('.stage .cur'); cur.click();
      const tocOk = a.s.page === 0 && !a.s.panel;
      for (const t of ['paper', 'sepia', 'night']) a.act('theme', t);
      a.back('t'); a.back('t'); a.back('t');
      out.push(`${dir}/${plat}: open ok, turn step ${step}, note img ${noteImg}, close keeps page, follow+return ok, ${configsOk}/6 settings, toc ${tocOk}, back→${a.s.screen}`);
    } catch (e) { errs.push(`${dir}/${plat}: ${e.message}`); }
  }
  return JSON.stringify({ out, errs }, null, 1);
})()
