#pragma once
#include <ft2build.h>
#include FT_FREETYPE_H
#include <stdlib.h>
// Right-to-left text on Linux. Blood UI shapes a whole run with one font and
// takes each missing glyph from the fallback face alone, so Arabic letters
// from the fallback never join. A run with such letters comes here instead: it
// is cut into left-to-right and right-to-left parts, and each part is shaped
// whole by the face that has its letters. Other runs keep Blood UI's own path.
static bool ink_rtl(uint32_t c) {
    return c == 0x200Fu || (c >= 0x590u && c <= 0x8FFu && !(c >= 0x660u && c <= 0x669u) && !(c >= 0x6F0u && c <= 0x6F9u)) ||
        (c >= 0xFB1Du && c <= 0xFDFFu) || (c >= 0xFE70u && c <= 0xFEFCu);
}

// The marks U+200E and U+200F set a direction and draw nothing. Digits count as left to right. Spaces and marks between words have no direction of their own.
static bool ink_ltr(uint32_t c) {
    return c == 0x200Eu || (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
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

typedef struct { uint32_t a, b; bool rtl; } InkPart;

// Cuts a run into parts of one direction, in reading order, and answers how many. The
// list belongs to this function until its next call. Each caller has one thread at a time.
static uint32_t ink_cut(const uint8_t *s, uint32_t len, const InkPart **out) {
    static InkPart *part;
    static uint32_t room;
    bool base = ink_strong(s, len, 0) == 1;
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
        if (parts && part[parts - 1u].rtl == rtl) part[parts - 1u].b = next;
        else {
            if (parts == room) {
                InkPart *more = realloc(part, (room + 64u) * sizeof(*part));
                if (!more) break;
                part = more;
                room += 64u;
            }
            part[parts++] = (InkPart){ i, next, rtl };
        }
        last = rtl;
        i = next;
    }
    *out = part;
    return parts;
}

// Whether the fallback face must shape the whole part, because the first face lacks one of its letters.
static bool ink_whole(FT_Face f, FT_Face fb, const uint8_t *s, uint32_t len, InkPart p) {
    for (uint32_t i = p.a; p.rtl && fb && i < p.b; i = ink_next(s, len, i)) {
        uint32_t c = ui_utf8_scalar_at(s, len, i);
        if (ink_rtl(c) && c != 0x200Fu && !FT_Get_Char_Index(f, c) && FT_Get_Char_Index(fb, c)) return true;
    }
    return false;
}
