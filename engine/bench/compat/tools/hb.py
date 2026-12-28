"""The system HarfBuzz through ctypes: the shaping reference for bench/compat.

shape(font_bytes, text, direction=None, script=None, language=None) returns glyphs in visual order, left to right,
as dicts with gid, cluster, x_advance, x_offset, y_offset in font units, and the font's units per em.
"""
import ctypes
import ctypes.util


class _Info(ctypes.Structure):
    _fields_ = [("codepoint", ctypes.c_uint32), ("mask", ctypes.c_uint32), ("cluster", ctypes.c_uint32),
                ("var1", ctypes.c_uint32), ("var2", ctypes.c_uint32)]


class _Pos(ctypes.Structure):
    _fields_ = [("x_advance", ctypes.c_int32), ("y_advance", ctypes.c_int32), ("x_offset", ctypes.c_int32),
                ("y_offset", ctypes.c_int32), ("var", ctypes.c_uint32)]


_lib = None


def _hb():
    global _lib
    if _lib is None:
        name = ctypes.util.find_library("harfbuzz") or "libharfbuzz.so.0"
        lib = ctypes.CDLL(name)
        vp = ctypes.c_void_p
        lib.hb_blob_create.restype = vp
        lib.hb_blob_create.argtypes = [ctypes.c_char_p, ctypes.c_uint, ctypes.c_int, vp, vp]
        lib.hb_face_create.restype = vp
        lib.hb_face_create.argtypes = [vp, ctypes.c_uint]
        lib.hb_face_get_upem.restype = ctypes.c_uint
        lib.hb_face_get_upem.argtypes = [vp]
        lib.hb_font_create.restype = vp
        lib.hb_font_create.argtypes = [vp]
        lib.hb_buffer_create.restype = vp
        lib.hb_buffer_add_utf8.argtypes = [vp, ctypes.c_char_p, ctypes.c_int, ctypes.c_uint, ctypes.c_int]
        lib.hb_buffer_set_direction.argtypes = [vp, ctypes.c_int]
        lib.hb_buffer_set_script.argtypes = [vp, ctypes.c_uint32]
        lib.hb_buffer_set_language.argtypes = [vp, vp]
        lib.hb_language_from_string.restype = vp
        lib.hb_language_from_string.argtypes = [ctypes.c_char_p, ctypes.c_int]
        lib.hb_script_from_string.restype = ctypes.c_uint32
        lib.hb_script_from_string.argtypes = [ctypes.c_char_p, ctypes.c_int]
        lib.hb_direction_from_string.restype = ctypes.c_int
        lib.hb_direction_from_string.argtypes = [ctypes.c_char_p, ctypes.c_int]
        lib.hb_buffer_guess_segment_properties.argtypes = [vp]
        lib.hb_shape.argtypes = [vp, vp, vp, ctypes.c_uint]
        lib.hb_buffer_get_glyph_infos.restype = ctypes.POINTER(_Info)
        lib.hb_buffer_get_glyph_infos.argtypes = [vp, ctypes.POINTER(ctypes.c_uint)]
        lib.hb_buffer_get_glyph_positions.restype = ctypes.POINTER(_Pos)
        lib.hb_buffer_get_glyph_positions.argtypes = [vp, ctypes.POINTER(ctypes.c_uint)]
        lib.hb_buffer_destroy.argtypes = [vp]
        lib.hb_font_destroy.argtypes = [vp]
        lib.hb_face_destroy.argtypes = [vp]
        lib.hb_blob_destroy.argtypes = [vp]
        lib.hb_version_string.restype = ctypes.c_char_p
        _lib = lib
    return _lib


def version():
    return _hb().hb_version_string().decode()


def shape(font_bytes, text, direction=None, script=None, language=None):
    lib = _hb()
    keep = ctypes.create_string_buffer(font_bytes, len(font_bytes))
    blob = lib.hb_blob_create(keep, len(font_bytes), 1, None, None)
    face = lib.hb_face_create(blob, 0)
    font = lib.hb_font_create(face)
    buf = lib.hb_buffer_create()
    data = text.encode("utf-8")
    lib.hb_buffer_add_utf8(buf, data, len(data), 0, len(data))
    if direction:
        lib.hb_buffer_set_direction(buf, lib.hb_direction_from_string(direction.encode(), -1))
    if script:
        lib.hb_buffer_set_script(buf, lib.hb_script_from_string(script.encode(), -1))
    if language:
        lib.hb_buffer_set_language(buf, lib.hb_language_from_string(language.encode(), -1))
    lib.hb_buffer_guess_segment_properties(buf)
    lib.hb_shape(font, buf, None, 0)
    n = ctypes.c_uint()
    infos = lib.hb_buffer_get_glyph_infos(buf, ctypes.byref(n))
    poss = lib.hb_buffer_get_glyph_positions(buf, ctypes.byref(n))
    out = [{"gid": infos[i].codepoint, "cluster": infos[i].cluster, "x_advance": poss[i].x_advance,
            "x_offset": poss[i].x_offset, "y_offset": poss[i].y_offset} for i in range(n.value)]
    upem = lib.hb_face_get_upem(face)
    lib.hb_buffer_destroy(buf)
    lib.hb_font_destroy(font)
    lib.hb_face_destroy(face)
    lib.hb_blob_destroy(blob)
    return out, upem


def width_em(font_bytes, text, **kw):
    glyphs, upem = shape(font_bytes, text, **kw)
    return sum(g["x_advance"] for g in glyphs) / upem
