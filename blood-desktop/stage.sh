#!/bin/bash
# Run in a private build directory. Use the workspace form of Blood's own
# UI host: its ELF .deplibs directives need local-package assembly on Linux.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
revision=f3fc22cb0beab5bef698feaf274a7d472deb61af
mkdir -p ui/tools/ink/lib
if [[ ! -f ui/pkg/ui/package.blood ]]; then
  if [[ -n ${BLOOD_SOURCE:-} ]]; then
    git -C "$BLOOD_SOURCE" archive "$revision" LICENSE THIRD-PARTY-NOTICES.md pkg/{ui,abi,verify,html,http,tls,schedule} | tar -x -C ui
  else
    curl -fsSL "https://codeload.github.com/anomalyco/blood/tar.gz/$revision" -o blood.tgz
    echo 'c60354962c04f70e8a442c07977edf244d5383e2d626469df023f9e4fc55b4f9  blood.tgz' | shasum -a 256 -c -
    tar -xzf blood.tgz -C ui --strip-components=1 \
      "blood-$revision/LICENSE" "blood-$revision/THIRD-PARTY-NOTICES.md" \
      "blood-$revision/pkg/"{ui,abi,verify,html,http,tls,schedule}
  fi
fi
cat > ui/workspace.blood <<'EOF'
Workspace {
    members: ["pkg/*", "pkg/ui/authority", "pkg/ui/doc", "pkg/ui/handoff", "pkg/ui/render_plan", "pkg/ui/tokens", "pkg/tls/io", "tools/desk", "tools/ink"]
    toolchain: "0.0.23"
}
EOF
cp -R "$root/engine/pkg/." ui/pkg/
cp -R "$root/engine/tools/desk" ui/tools/
cp "$root"/blood-desktop/ink/*.blood ui/tools/ink/
awk '/LockedDep \{/ {block=$0; next} block {block=block "\n" $0; if (/^    }/) {if (block ~ /name: "(image|zip|xml|brotli)"/) print block; block=""}; next} {print}' "$root/engine/package.lock" > ui/package.lock
ln -s "$root/engine/assets" ui/assets
mkdir -p blood-desktop
ln -s "$root/blood-desktop/Fixtures" blood-desktop/Fixtures
(cd ui && patch -p1 < "$root/blood-desktop/tls.patch")
if [[ $(uname) == Linux ]]; then
  cp -R wgpu/include/webgpu ui/pkg/ui/linux/
  cp wgpu/lib/libwgpu_native.so ui/tools/ink/lib/
  cd ui/pkg/ui/linux
  cp "$root"/blood-desktop/host/{drop_x11,drop_wayland,drop_host,rtl,runs_linux,shape_linux,measure_linux}.h .
  echo '#include "drop_host.h"' >> shell_linux.c
  awk '
    /^static void x11_set_identity/ {print "#include \"drop_x11.h\""; hooks++}
    {print}
    /x11_set_identity\(s\);/ {print "    ink_x11_init(s);"; hooks++}
    /\*cm = .*xcb_client_message_event_t/ {print "            ink_x11_message(s,cm);"; hooks++}
    /\*sn = .*xcb_selection_notify_event_t/ {print "            ink_x11_selection(s,sn);"; hooks++}
    END {if (hooks != 4) exit 1}
  ' x11_linux.c > x11.new
  mv x11.new x11_linux.c
  awk '
    /typedef struct WlClip(Offer|State) \{/ {print; print "    bool ink_uri;"; hooks++; next}
    /wl_clip_record_mime\(cs->pending_offers/ {print "            if (mime && !strcmp(mime,\"text/uri-list\")) cs->pending_offers[i].ink_uri=true;"; hooks++}
    /wl_clip_take_pending\(cs, id, NULL, NULL\)/ {
        print "        cs->ink_uri=false;"
        print "        for (size_t i=0;i<WL_CLIP_PENDING_CAP;i++) if (cs->pending_offers[i].offer==id) cs->ink_uri=cs->pending_offers[i].ink_uri;"
        hooks++
    }
    /wl_data_offer_accept\(id, ser, NULL\)/ {
        print "        wl_data_offer_accept(id, ser, cs->ink_uri ? \"text/uri-list\" : NULL);"
        print "        if (cs->ink_uri && cs->mgr_ver>=3) wl_data_offer_set_actions(id,WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY,WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);"
        hooks++; next
    }
    /^static void wl_clip_dd_drop\(/ {print "#include \"drop_wayland.h\""; hooks++; next}
    {print}
    END {if (hooks != 6) exit 1}
  ' wayland_linux.c > wayland.new
  mv wayland.new wayland_linux.c
  # Join Arabic letters and keep right-to-left words and lines in order.
  awk '
    /^static uint32_t shape\(UiText/ {
        print "static bool ink_has_rtl(const uint8_t *s, uint32_t len);"
        print "static float ink_reach(UiText *t, const TextRun *tr, const uint8_t *s, uint32_t len, bool end);"
        print "static uint32_t ink_shape(UiText *t, SizedFont *f, SizedFont *fb, const uint8_t *s, uint32_t len, float *w);"
        inside=1; hooks++
    }
    /^static void emit_line\(/ {print "#include \"shape_linux.h\""; hooks++}
    inside && /for \(uint32_t i = 0; i < n; i\+\+\)/ {
        print "    bool ink = ink_has_rtl(s, len);"
        print "    if (ink) { n = ink_shape(t, f, fb, s, len, &w); count = n; }"
        sub(/i = 0/, "i = ink ? n : 0u"); inside=0; hooks++
    }
    # A letter such as J can reach left of its own start, so the clip of that run leaves it room.
    /float cx = tr->rect\[0\] \+ shift_x, cy = / {
        print "        float ink_l = ink_reach(t, tr, text_bytes + tr->byte_off, tr->byte_len, false);"
        print "        float ink_r = ink_reach(t, tr, text_bytes + tr->byte_off, tr->byte_len, true);"
        sub(/shift_x, cy/, "shift_x - ink_l, cy"); sub(/cw = tr->rect\[2\]/, "cw = tr->rect[2] + ink_l + ink_r"); hooks++
    }
    {print}
    /uint32_t n = p1 > p0 \? shape\(/ {
        print "        if (n && ink_strong(s + p0, p1 - p0, 0) == 1) {"
        print "            if (!ink_wrap(t, em, f, fb, shaped, n, s + p0, box_x, box_w, bottom, pitch, &base, &lines)) return;"
        print "            if (p1 >= len) break;"
        print "            p0 = p1 + 1; continue;"
        print "        }"
        hooks++
    }
    END {if (hooks != 5) exit 1}
  ' text_linux.c > text.new
  mv text.new text_linux.c
  # Blood UI measures text apart from drawing it, so joined letters need their width here too.
  awk '
    /^float ui_text_measure\(/ && !hooks {print "#include \"measure_linux.h\""; hooks++}
    {print}
    /^    double w_px = 0.0;/ && hooks == 1 {print "    if (ink_has_rtl(text, (uint32_t)text_len)) { w_px = ink_width(g_measure.buf, f, fb, text, (uint32_t)text_len); count = 0; }"; hooks++}
    END {if (hooks != 2) exit 1}
  ' wgpu_linux.c > wgpu.new
  mv wgpu.new wgpu_linux.c
else
  cd ui/pkg/ui/mac
  cp "$root"/blood-desktop/host/{drop_mac,drop_host,rtl}.h .
  echo '#include "drop_host.h"' >> shell_mac.m
  # The reader has controls at the top left. Put the native traffic lights
  # above the content instead of drawing them over the Library button.
  awk '
    /^@implementation UiMetalView$/ {print "#include \"drop_mac.h\""; hooks++; next}
    /win = \[\[NSWindow alloc\] initWithContentRect:rect styleMask:mask / {print "            mask &= ~NSWindowStyleMaskFullSizeContentView;"; hooks++}
    /win.titlebarAppearsTransparent = YES;/ {sub(/YES/, "NO"); hooks++}
    {print}
    /^@implementation UiAppDelegate$/ {print "- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls { (void)app; ink_open_urls(urls); }"; hooks++}
    /UiMetalView \*mv = .*initWithFrame:rect/ {print "        [mv registerForDraggedTypes:@[NSPasteboardTypeFileURL]];"; hooks++}
    END {if (hooks != 5) exit 1}
  ' shell_mac.m > shell.new
  mv shell.new shell_mac.m
  # CoreText leaves out a last line that is taller than its share of the box, as Arabic from
  # a fallback face is. Half a line more under the box keeps it and never admits another line.
  # Text with no right-to-left letters keeps the box Blood UI gives it.
  awk '
    /^static CTFrameRef txb_frame_cache_lookup\(/ {print "#include \"rtl.h\""; hooks++}
    /CTFrameRef frame = txb_frame_cache_lookup\(/ {
        print "            double ink_line = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font);"
        print "            float ink_room = ink_line > 0.0 && isfinite(ink_line) && ink_has_rtl(run_text, run_len) ? (float)((floor((double)tr->rect[3] / ink_line + 0.01) + 0.5) * ink_line) : tr->rect[3];"
        hooks++
    }
    /CGPathAddRect\(path, NULL, CGRectMake\(0, 0, tr->rect\[2\], tr->rect\[3\]\)\)/ {sub(/tr->rect\[3\]/, "ink_room"); hooks++}
    /float by = tr->rect\[1\] \+ tr->rect\[3\] - \(float\)origins\[li\]\.y;/ {sub(/tr->rect\[3\]/, "ink_room"); hooks++}
    {print}
    END {if (hooks != 4) exit 1}
  ' metal_mac.m > metal.new
  mv metal.new metal_mac.m
fi
