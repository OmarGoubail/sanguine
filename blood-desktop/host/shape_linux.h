#include "runs_linux.h"

// Appends the part [a, b), already in visual order, after n shaped glyphs.
static uint32_t ink_part(UiText *t, SizedFont *f, SizedFont *fb, const uint8_t *s, uint32_t len, uint32_t a, uint32_t b, bool rtl, uint32_t n, float *w) {
    bool whole = ink_whole(f->ft, fb ? fb->ft : NULL, s, len, (InkPart){ a, b, rtl });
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

static uint32_t ink_shape(UiText *t, SizedFont *f, SizedFont *fb, const uint8_t *s, uint32_t len, float *w) {
    const InkPart *part = NULL;
    uint32_t parts = ink_cut(s, len, &part);
    bool base = ink_strong(s, len, 0) == 1;
    uint32_t n = 0;
    for (uint32_t k = 0; k < parts; k++) {
        uint32_t j = base ? parts - 1u - k : k;
        n = ink_part(t, f, fb, s, len, part[j].a, part[j].b, part[j].rtl, n, w);
    }
    return n;
}

// A wrapped right-to-left paragraph, set against the right edge. Its glyphs are in visual
// order, so its first line is the end of them. False when the box is full.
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
        float line = 0.0f;
        for (uint32_t k = from; k < n; k++) line += g[k].adv;
        emit_range(t, em, f, fb, g, from, n, x + fmaxf(0.0f, room - line), *base);
        (*lines)++;
        *base += pitch;
        n = next;
    }
    return true;
}

// How far, in points, the first or last letter of a run reaches outside its own advance,
// as an italic f does. The run's clip leaves that much room.
static float ink_reach(UiText *t, const TextRun *tr, const uint8_t *s, uint32_t len, bool end) {
    static struct { uint64_t key; float reach; } seen[256];
    uint32_t at = end ? len - 1u : 0u;
    while (at > 0 && (s[at] & 0xC0u) == 0x80u) at--;
    uint32_t c = ui_utf8_scalar_at(s, len, at);
    SizedFont *f = get_font(t, tr->face, tr->size_milli);
    if (!f || c <= ' ') return 0.0f;
    uint64_t key = ((uint64_t)f->key << 32) | (uint64_t)(c << 1) | (end ? 1u : 0u);
    uint32_t slot = (uint32_t)((key * 0x9E3779B97F4A7C15uLL) >> 56);
    if (seen[slot].key != key) {
        float reach = 0.0f;
        FT_UInt id = FT_Get_Char_Index(f->ft, c);
        if (id && FT_Load_Glyph(f->ft, id, FT_LOAD_DEFAULT | FT_LOAD_TARGET_LIGHT) == 0) {
            const FT_Glyph_Metrics *m = &f->ft->glyph->metrics;
            float over = (float)(end ? m->horiBearingX + m->width - m->horiAdvance : -m->horiBearingX) / 64.0f;
            if (over > 0.0f) reach = ceilf(over) + 1.0f;
        }
        seen[slot].key = key;
        seen[slot].reach = reach;
    }
    return seen[slot].reach / t->scale;
}
