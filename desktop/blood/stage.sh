#!/bin/bash
# Run in a private build directory. Use the workspace form of Blood's own
# UI host: its ELF .deplibs directives need local-package assembly on Linux.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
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
cp "$root"/engine/tools/ink/*.blood ui/tools/ink/
awk '/LockedDep \{/ {block=$0; next} block {block=block "\n" $0; if (/^    }/) {if (block ~ /name: "(image|zip|xml|brotli)"/) print block; block=""}; next} {print}' "$root/engine/package.lock" > ui/package.lock
ln -s "$root/engine/assets" ui/assets
ln -s "$root/prototypes" prototypes
ln -s "$root/desktop" desktop
sed -E -e '/name: "(ui|ui.tokens|http|tls|tls.io|schedule|verify)"/s/, source: .Blood//g' -e 's/, allow_callbacks: \["blood_ui_live_relayout_cb"\]//' "$root/engine/tools/ink/package.blood" > ui/tools/ink/package.blood
(cd ui && patch -p1 < "$root/desktop/blood/tls.patch")
if [[ $(uname) == Linux ]]; then
  cp -R wgpu/include/webgpu ui/pkg/ui/linux/
  cp wgpu/lib/libwgpu_native.so ui/tools/ink/lib/
  cd ui/pkg/ui/linux
  cp "$root"/desktop/blood/host/drop_{x11,wayland,host}.h .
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
else
  cd ui/pkg/ui/mac
  cp "$root"/desktop/blood/host/drop_{mac,host}.h .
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
fi
