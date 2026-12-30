// The width of a run with right-to-left letters, shaped as shape_linux.h draws it.
// Blood UI measures with fonts of its own, apart from the ones it draws with.
#include "runs_linux.h"

static double ink_width(hb_buffer_t *buf, const MeasureSizedFont *f, const MeasureSizedFont *fb, const uint8_t *s, uint32_t len) {
    const InkPart *part = NULL;
    uint32_t parts = ink_cut(s, len, &part);
    double w = 0.0;
    for (uint32_t k = 0; k < parts; k++) {
        bool whole = ink_whole(f->ft, fb ? fb->ft : NULL, s, len, part[k]);
        const MeasureSizedFont *own = whole ? fb : f, *other = whole ? f : fb;
        hb_buffer_clear_contents(buf);
        hb_buffer_add_utf8(buf, (const char *)s, (int)len, part[k].a, (int)(part[k].b - part[k].a));
        hb_buffer_set_direction(buf, part[k].rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
        hb_buffer_guess_segment_properties(buf);
        hb_shape(own->hb, buf, NULL, 0);
        unsigned int count = 0;
        const hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &count);
        const hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, &count);
        for (unsigned int i = 0; i < count; i++) {
            FT_UInt g = info[i].codepoint == 0u && other ? FT_Get_Char_Index(other->ft, ui_utf8_scalar_at(s, len, info[i].cluster)) : 0u;
            bool swap = g && FT_Load_Glyph(other->ft, g, FT_LOAD_DEFAULT | FT_LOAD_TARGET_LIGHT) == 0;
            w += swap ? (double)other->ft->glyph->advance.x / 64.0 : (double)pos[i].x_advance / 64.0;
        }
    }
    return w;
}
