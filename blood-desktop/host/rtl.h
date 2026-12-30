// Which text has right-to-left letters. Each desktop sends only that text off Blood UI's own path.
#pragma once
#include "../ui_ime.h"

static bool ink_rtl(uint32_t c) {
    return c == 0x200Fu || (c >= 0x590u && c <= 0x8FFu && !(c >= 0x660u && c <= 0x669u) && !(c >= 0x6F0u && c <= 0x6F9u)) ||
        (c >= 0xFB1Du && c <= 0xFDFFu) || (c >= 0xFE70u && c <= 0xFEFCu);
}

static uint32_t ink_next(const uint8_t *s, uint32_t len, uint32_t i) {
    do i++; while (i < len && (s[i] & 0xC0u) == 0x80u);
    return i;
}

static bool ink_has_rtl(const uint8_t *s, uint32_t len) {
    for (uint32_t i = 0; i < len; i = ink_next(s, len, i)) {
        // Every right-to-left letter starts with a byte of 0xD6 or more.
        if (s[i] >= 0xD6u && ink_rtl(ui_utf8_scalar_at(s, len, i))) return true;
    }
    return false;
}
