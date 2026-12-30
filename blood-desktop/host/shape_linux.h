// Right-to-left text on Linux. Blood UI shapes a whole run with one font and
// takes each missing glyph from the fallback face alone, so Arabic letters
// from the fallback never join. A run with such letters comes here instead: it
// is cut into left-to-right and right-to-left parts, and each part is shaped
// whole by the face that has its letters. Other runs keep Blood UI's own path.
static bool ink_rtl(uint32_t c) {
    return (c >= 0x590u && c <= 0x8FFu && !(c >= 0x660u && c <= 0x669u) && !(c >= 0x6F0u && c <= 0x6F9u)) ||
        (c >= 0xFB1Du && c <= 0xFDFFu) || (c >= 0xFE70u && c <= 0xFEFCu);
}

// Digits count as left to right. Spaces and marks between words have no direction of their own.
static bool ink_ltr(uint32_t c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
        (c >= 0x660u && c <= 0x669u) || (c >= 0x6F0u && c <= 0x6F9u) ||
        (c >= 0xC0u && c < 0x590u) || (c >= 0x900u && c < 0x2000u) || (c >= 0x3040u && c < 0xFB00u);
}

static uint32_t ink_next(const uint8_t *s, uint32_t len, uint32_t i) {
    do i++; while (i < len && (s[i] & 0xC0u) == 0x80u);
    return i;
}

// The direction of the first letter that has one: 1 right to left, 0 left to right, -1 none.
static int ink_strong(const uint8_t *s, uint32_t len, uint32_t i) {
    for (; i < len; i = ink_next(s, len, i)) {
        uint32_t c = ui_utf8_scalar_at(s, len, i);
        if (ink_rtl(c)) return 1;
        if (ink_ltr(c)) return 0;
    }
    return -1;
}

static bool ink_has_rtl(const uint8_t *s, uint32_t len) {
    for (uint32_t i = 0; i < len; i = ink_next(s, len, i)) {
        // Every right-to-left letter starts with a byte of 0xD6 or more.
        if (s[i] >= 0xD6u && ink_rtl(ui_utf8_scalar_at(s, len, i))) return true;
    }
    return false;
}

// Appends the part [a, b), already in visual order, after n shaped glyphs.
static uint32_t ink_part(UiText *t, SizedFont *f, SizedFont *fb, const uint8_t *s, uint32_t len, uint32_t a, uint32_t b, bool rtl, uint32_t n, float *w) {
    bool whole = false;
    for (uint32_t i = a; rtl && fb && !whole && i < b; i = ink_next(s, len, i)) {
        uint32_t c = ui_utf8_scalar_at(s, len, i);
        if (ink_rtl(c)) whole = !FT_Get_Char_Index(f->ft, c) && FT_Get_Char_Index(fb->ft, c);
    }
    SizedFont *own = whole ? fb : f;
    hb_buffer_clear_contents(t->buf);
    hb_buffer_add_utf8(t->buf, (const char *)s, (int)len, a, (int)(b - a));
    hb_buffer_set_direction(t->buf, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
    hb_buffer_guess_segment_properties(t->buf);
    hb_shape(own->hb, t->buf, NULL, 0);
    unsigned int count = 0;
    const hb_glyph_info_t *info = hb_buffer_get_glyph_infos(t->buf, &count);
    const hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(t->buf, &count);
    uint32_t end = ensure_shaped(t, n + (uint32_t)count);
    for (uint32_t i = 0; n < end; i++, n++) {
        Shaped g = {
            .gid = info[i].codepoint, .cluster = info[i].cluster, .adv = (float)pos[i].x_advance / 64.0f,
            .dx = (float)pos[i].x_offset / 64.0f, .dy = (float)pos[i].y_offset / 64.0f, .fb = whole,
        };
        SizedFont *other = whole ? f : fb;
        if (g.gid == 0 && other) {
            FT_UInt id = FT_Get_Char_Index(other->ft, ui_utf8_scalar_at(s, len, g.cluster));
            if (id && FT_Load_Glyph(other->ft, id, FT_LOAD_DEFAULT | FT_LOAD_TARGET_LIGHT) == 0)
                g = (Shaped){ .gid = id, .cluster = g.cluster, .adv = (float)other->ft->glyph->advance.x / 64.0f, .fb = !whole };
        }
        t->shaped[n] = g;
        *w += g.adv;
    }
    return n;
}

#define INK_PARTS 64u
static uint32_t ink_shape(UiText *t, SizedFont *f, SizedFont *fb, const uint8_t *s, uint32_t len, float *w) {
    bool base = ink_strong(s, len, 0) == 1;
    struct { uint32_t a, b; bool rtl; } part[INK_PARTS];
    uint32_t parts = 0;
    bool last = base;
    for (uint32_t i = 0; i < len;) {
        uint32_t next = ink_next(s, len, i);
        uint32_t c = ui_utf8_scalar_at(s, len, i);
        bool rtl = base;
        if (ink_rtl(c)) rtl = true;
        else if (ink_ltr(c)) rtl = false;
        else {
            // A space or mark joins two parts of one direction; between two directions it follows the line.
            int ahead = ink_strong(s, len, next);
            if (ahead >= 0 && (ahead == 1) == last) rtl = last;
        }
        if (parts && (part[parts - 1u].rtl == rtl || parts == INK_PARTS)) part[parts - 1u].b = next;
        else { part[parts].a = i; part[parts].b = next; part[parts++].rtl = rtl; }
        last = rtl;
        i = next;
    }
    uint32_t n = 0;
    for (uint32_t k = 0; k < parts; k++) {
        uint32_t j = base ? parts - 1u - k : k;
        n = ink_part(t, f, fb, s, len, part[j].a, part[j].b, part[j].rtl, n, w);
    }
    return n;
}

// A wrapped right-to-left paragraph. Its glyphs are in visual order, so its first
// line is the end of them. False when the box is full.
static bool ink_wrap(UiText *t, Emit *em, SizedFont *f, SizedFont *fb, const Shaped *g, uint32_t n, const uint8_t *s, float x, float room, float bottom, float pitch, float *base, uint32_t *lines) {
    while (n > 0) {
        if (*base + f->descent_px > bottom + 0.5f || *lines >= MAX_LINES) return false;
        float w = 0.0f;
        uint32_t i = n, brk = UINT32_MAX;
        while (i > 0) {
            float a = g[i - 1u].adv;
            bool space = s[g[i - 1u].cluster] == ' ';
            if (w + a > room && i < n) { if (space) brk = i - 1u; break; }
            if (space) brk = i - 1u;
            w += a;
            i--;
        }
        uint32_t from = i, next = i;
        if (i > 0 && brk != UINT32_MAX && brk < n) { from = brk + 1u; next = brk; }
        emit_range(t, em, f, fb, g, from, n, x, *base);
        (*lines)++;
        *base += pitch;
        n = next;
    }
    return true;
}
