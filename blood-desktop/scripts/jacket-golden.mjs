// Writes the jacket compiler golden cases from the Studio compiler, the design's reference implementation.
// Run from blood-desktop/: node scripts/jacket-golden.mjs ../prototypes/studio/agents.html > Fixtures/jackets.json
// The Blood tests compare the jacket compiler with every case: the error pointer and code, or the spec hash,
// the shape count and the SHA-256 of the SVG bytes in one theme.
import { readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'

const html = readFileSync(process.argv[2], 'utf8')
const src = html.slice(html.indexOf('// COMPILER START'), html.indexOf('// COMPILER END'))
const { checkJacket, compileJacket } = new Function(`${src}; return { checkJacket, compileJacket }`)()
const THEMES = { Blood: ['#fff8f0', '#261518', '#991b32'], Ink: ['#ffffff', '#101010'], Linen: ['#f6e7c9', '#392416'], Sage: ['#d8e6d7', '#142f28'],
  Slate: ['#dfe8f5', '#152d50'], Ember: ['#311a19', '#ffd6b6'], Night: ['#111519', '#e0e5ea'] }
const edition = createHash('sha256').update('golden edition').digest('hex')
const base = { format: 'sanguine-jacket/1', edition, seenRevision: 4 }
const ART = {
  steppe: { ground: 'paper', title: 'accent', shapes: [{ kind: 'circle', cx: 98, cy: 36, r: 22, fill: 'accent' },
    { kind: 'polygon', points: [[0, 112], [0, 78], [30, 66], [62, 80], [96, 62], [140, 76], [140, 112]], fill: 'ink' },
    { kind: 'repeat', count: 7, dx: 16, shape: { kind: 'line', x1: 14, y1: 104, x2: 30, y2: 40, stroke: 'accent', width: 2 } }] },
  whale: { ground: 'paper', title: 'accent', shapes: [{ kind: 'path', d: 'M 14 62 Q 56 30 108 52 L 128 38 L 123 60 L 134 74 L 110 66 Q 66 86 14 62 Z', fill: 'ink' },
    { kind: 'circle', cx: 34, cy: 58, r: 2, fill: 'paper' },
    { kind: 'repeat', count: 5, dy: 6, shape: { kind: 'path', d: 'M 0 84 Q 17.5 76 35 84 Q 52.5 92 70 84 Q 87.5 76 105 84 Q 122.5 92 140 84', stroke: 'accent', width: 2.5 } }] },
  orbit: { ground: 'paper', title: 'ink', shapes: [{ kind: 'repeat', count: 9, rotate: 20, cx: 70, cy: 56, shape: { kind: 'ellipse', cx: 70, cy: 56, rx: 54, ry: 13, stroke: 'accent', width: 1.5 } },
    { kind: 'circle', cx: 70, cy: 56, r: 8, fill: 'ink' }] },
  every: { ground: 'accent', title: 'paper', shapes: [{ kind: 'rect', x: 10.004, y: 8.125, w: 40, h: 30, fill: 'ink', stroke: 'paper', width: 1.255 },
    { kind: 'polyline', points: [[0, 100], [35.5, 60.25], [70, 100], [140, 40]], stroke: 'ink', width: 3 },
    { kind: 'ellipse', cx: 100, cy: 30, rx: 20, ry: 10, fill: 'accent', stroke: 'ink' },
    { kind: 'line', x1: -10, y1: 0, x2: 150, y2: 112, stroke: 'accent' },
    { kind: 'path', d: 'M 10 10 H 50 V 40 C 60 50 70 50 80 40 Z', fill: 'paper' },
    { kind: 'repeat', count: 3, dx: -12.5, dy: 4, rotate: -15, cx: 120, cy: 90, shape: { kind: 'rect', x: 110, y: 80, w: 10, h: 10, fill: 'accent' } }] },
}
const books = { steppe: ['War and Peace', ['Leo Tolstoy']], whale: ['Moby-Dick; or, The Whale', ['Herman Melville']],
  orbit: ['Middlemarch: A Study of Provincial Life', ['George Eliot']], every: ['Extraordinarily <Long> & "Quoted" Titles Wrap', ['Ann Example', 'Bob Q. Writer-Longname']] }
const cases = []
const ok = (name, art, theme) => cases.push({ name, body: JSON.stringify({ ...base, ...ART[art] }), title: books[art][0], authors: books[art][1], theme })
for (const t of Object.keys(THEMES)) ok(`steppe in ${t}`, 'steppe', t)
for (const t of ['Blood', 'Ink', 'Ember']) { ok(`whale in ${t}`, 'whale', t); ok(`orbit in ${t}`, 'orbit', t); ok(`every shape in ${t}`, 'every', t) }
const bad = (name, mutate, raw) => {
  const s = JSON.parse(JSON.stringify({ ...base, ...ART.steppe }))
  cases.push({ name, body: raw ?? JSON.stringify(mutate(s)), title: 'War and Peace', authors: ['Leo Tolstoy'], theme: 'Blood' })
}
bad('script in a path', s => { s.shapes[0] = { kind: 'path', d: 'M 0 0 L 10 10 <script>alert(1)</script>', fill: 'ink' }; return s })
bad('href', s => { s.shapes[0].href = 'https://evil.example/p.png'; return s })
bad('style', s => { s.shapes[1].style = 'fill:red'; return s })
bad('__proto__', null, JSON.stringify({ ...base, ...ART.steppe }).replace('"ground"', '"__proto__":{"x":1},"ground"'))
bad('agent text', s => ({ ...s, text: 'BUY NOW' }))
bad('NaN', null, JSON.stringify({ ...base, ...ART.steppe }).replace('"cx":98', '"cx":NaN'))
bad('1e309', null, JSON.stringify({ ...base, ...ART.steppe }).replace('"cx":98', '"cx":1e309'))
bad('25 repeats', s => { s.shapes[2].count = 25; return s })
bad('401 shapes', s => { s.shapes = Array.from({ length: 17 }, () => ({ kind: 'repeat', count: 24, shape: { kind: 'circle', cx: 1, cy: 1, r: 1, fill: 'ink' } })); return s })
bad('49 shapes', s => { s.shapes = Array.from({ length: 49 }, () => ({ kind: 'circle', cx: 1, cy: 1, r: 1, fill: 'ink' })); return s })
bad('lowercase path command', s => { s.shapes[0] = { kind: 'path', d: 'M 0 0 l 10 10', fill: 'ink' }; return s })
bad('e notation in a path', s => { s.shapes[0] = { kind: 'path', d: 'M 0 0 L 1e2 10', fill: 'ink' }; return s })
bad('17 KiB body', s => { s.shapes[0].cx = 98; return s }, JSON.stringify({ ...base, ...ART.steppe }) + ' '.repeat(17 * 1024))
bad('raw colour', s => { s.shapes[0].fill = '#00ff00'; return s })
bad('title equals ground', s => { s.title = 'paper'; return s })
bad('no shapes', s => { s.shapes = []; return s })
bad('width without stroke', s => { s.shapes[0].width = 2; return s })
bad('line without stroke', s => { delete s.shapes[2].shape.stroke; delete s.shapes[2].shape.width; return s })
bad('repeat in a repeat', s => { s.shapes[2].shape = { kind: 'repeat', count: 2, shape: { kind: 'circle', cx: 1, cy: 1, r: 1, fill: 'ink' } }; return s })
bad('number out of range', s => { s.shapes[1].points[2][1] = 181; return s })
bad('radius over 120', s => { s.shapes[0].r = 121; return s })
bad('boolean as number', s => { s.shapes[0].cx = true; return s })
bad('wrong format', s => { s.format = 'sanguine-jacket/2'; return s })
bad('upper-case edition', s => { s.edition = s.edition.toUpperCase(); return s })
bad('fractional revision', s => { s.seenRevision = 1.5; return s })
bad('two unknown keys', s => ({ zeta: 1, ...s, alpha: 2 }))
bad('not JSON', null, '{"format":')
for (const c of cases) {
  const r = checkJacket(c.body, null)
  if (r.ok) {
    const svg = compileJacket(r.spec, { t: c.title, a: c.authors }, THEMES[c.theme])
    Object.assign(c, { ok: true, hash: r.hash, shapes: r.shapes, svgSHA256: createHash('sha256').update(svg).digest('hex'), svgBytes: Buffer.byteLength(svg) })
  } else Object.assign(c, { ok: false, error: r.error })
}
// The server validator's War and Peace spec (server/draft_tests.blood), so the app and the server pin the same bytes.
{
  const ed = 'c856e9e16693084763aa3fd68f1b1b6dbc41123db6c1e5bb48af78302f2f921e'
  const shapes = '{"kind":"rect","x":-1,"y":2,"w":130,"h":16,"fill":"ink"},{"kind":"circle","cx":98,"cy":36,"r":22,"fill":"accent"},' +
    '{"kind":"ellipse","cx":10,"cy":30,"rx":7,"ry":18,"stroke":"ink"},{"kind":"polygon","points":[[0,112],[30,66],[140,112]],"fill":"ink"},' +
    '{"kind":"polyline","points":[[0,0],[1,2]],"stroke":"paper","width":0.5},{"kind":"path","d":"M 1 0 L 2 3 H 9 V 8 Q 1 2 3 4 C 5 6 7 8 9 10 Z","fill":"accent"},' +
    '{"kind":"repeat","count":7,"dx":16,"shape":{"kind":"line","x1":14,"y1":104,"x2":30,"y2":40,"stroke":"accent","width":2}}'
  const body = `{"format":"sanguine-jacket/1","edition":"${ed}","seenRevision":4,"ground":"paper","title":"accent","shapes":[${shapes}]}`
  const r = checkJacket(body, null)
  for (const t of Object.keys(THEMES)) {
    const svg = compileJacket(r.spec, { t: 'War and Peace', a: ['Leo Tolstoy'] }, THEMES[t])
    cases.push({ name: `server validator spec in ${t}`, body, title: 'War and Peace', authors: ['Leo Tolstoy'], theme: t, ok: true,
      hash: r.hash, shapes: r.shapes, svgSHA256: createHash('sha256').update(svg).digest('hex'), svgBytes: Buffer.byteLength(svg) })
  }
}
// One edition check against a named book.
{
  const body = JSON.stringify({ ...base, ...ART.steppe })
  const r = checkJacket(body, { edition: createHash('sha256').update('another edition').digest('hex') })
  cases.push({ name: 'edition of another book', body, title: 'War and Peace', authors: ['Leo Tolstoy'], theme: 'Blood',
    bookEdition: createHash('sha256').update('another edition').digest('hex'), ok: false, error: r.error })
}
process.stdout.write(JSON.stringify({ source: 'prototypes/studio/agents.html', edition, cases }, null, 1) + '\n')
