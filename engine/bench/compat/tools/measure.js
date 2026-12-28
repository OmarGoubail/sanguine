// Injected into a reference page. Records each drawn character with its box and computed style, then stores the
// list as base64 JSON in <script id="compat-out">, which chrome --dump-dom prints.
(function () {
  function styleOf(el) {
    var cs = getComputedStyle(el);
    return [parseFloat(cs.fontSize), cs.fontStyle !== "normal" ? 1 : 0, parseInt(cs.fontWeight, 10) >= 600 ? 1 : 0,
      cs.fontFamily, cs.textTransform, cs.visibility];
  }
  function transform(ch, how, first) {
    if (how === "uppercase") return ch.toUpperCase();
    if (how === "lowercase") return ch.toLowerCase();
    if (how === "capitalize" && first) return ch.toUpperCase();
    return ch;
  }
  var out = [];
  function push(ch, r, st) {
    out.push([ch, r.left, r.right, r.top, r.bottom, st[0], st[1], st[2], st[3]]);
  }
  function generated(el, which) {
    var cs = getComputedStyle(el, which);
    var c = cs.content;
    var text;
    if (c === "open-quote") text = "\u201c";
    else if (c === "close-quote") text = "\u201d";
    else if (c && c[0] === '"') text = c.slice(1, -1);
    else return;
    var rects = el.getClientRects();
    if (!rects.length) return;
    var r = which === "::before" ? rects[0] : rects[rects.length - 1];
    var st = [parseFloat(cs.fontSize), cs.fontStyle !== "normal" ? 1 : 0, parseInt(cs.fontWeight, 10) >= 600 ? 1 : 0, cs.fontFamily];
    var step = 0.5 * st[0];
    var x = which === "::before" ? r.left : r.right;
    for (var ch of text) {
      if (/\s/.test(ch)) { x += step; continue; }
      push(ch, { left: x, right: x + step, top: r.top, bottom: r.bottom }, st);
      x += step;
    }
  }
  function walk(node) {
    if (node.nodeType === 3) {
      var el = node.parentElement;
      if (!el) return;
      var st = styleOf(el);
      if (st[5] !== "visible") return;
      var t = node.data;
      var wordStart = true;
      for (var i = 0; i < t.length;) {
        var cp = t.codePointAt(i);
        var len = cp > 0xffff ? 2 : 1;
        var ch = String.fromCodePoint(cp);
        if (/\s/.test(ch)) { wordStart = true; i += len; continue; }
        var range = document.createRange();
        range.setStart(node, i);
        range.setEnd(node, i + len);
        var rects = range.getClientRects();
        var r = null;
        for (var k = 0; k < rects.length; k++) { if (rects[k].width > 0 || rects[k].height > 0) { r = rects[k]; break; } }
        if (r) push(transform(ch, st[4], wordStart), r, st);
        wordStart = false;
        i += len;
      }
      return;
    }
    if (node.nodeType !== 1) return;
    var name = node.localName;
    // Text that is not drawn, such as an SVG title, has no boxes and drops out by itself.
    if (name === "script" || name === "style" || name === "head") return;
    generated(node, "::before");
    for (var c = node.firstChild; c; c = c.nextSibling) walk(c);
    generated(node, "::after");
  }
  function finish() {
    walk(document.body || document.documentElement);
    var json = JSON.stringify({ width: innerWidth, height: innerHeight, items: out });
    var bytes = new TextEncoder().encode(json);
    var bin = "";
    for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    var holder = document.createElementNS(document.documentElement.namespaceURI, "script");
    holder.setAttribute("id", "compat-out");
    holder.setAttribute("type", "text/plain");
    holder.textContent = btoa(bin);
    document.documentElement.appendChild(holder);
  }
  if (location.search.indexOf("shot") >= 0) return;
  (document.fonts ? document.fonts.ready : Promise.resolve()).then(function () { setTimeout(finish, 50); });
})();
