// The Sanguine iPhone app: Blood UI's UIKit adapter, the host calls that the
// adapter leaves to the app, and the scene that shows it. build.sh copies the
// adapter next to this file. It is included here so these calls can borrow the
// surface that is running an event, as the adapter's own calls do.
#import "BloodApp.h"
// The adapter opens the app and sends it events. Its calls are renamed so the
// workers start with the app and the app can ask for the Files picker.
static __typeof__(blood_ios_open) sanguine_open;
static __typeof__(blood_ios_event) sanguine_event;
#define blood_ios_open sanguine_open
#define blood_ios_event sanguine_event
#import "BloodViewController.m"
#undef blood_ios_open
#undef blood_ios_event
#include <errno.h>
#include <string.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Page counts, sync and downloads run from one thread until the app closes;
// blood_ios_work returns then. Secondary threads get 512 KB of stack by
// default, so the workers' thread gets the 8 MB of the main thread.
static uint64_t sanguine_open(const uint8_t *snapshot, size_t len) {
    uint64_t h = blood_ios_open(snapshot, len);
    // Page turns put off their save. Leaving the foreground saves them,
    // before iOS can end the app. A memory warning frees what the reader can
    // rebuild. Neither runs inside an event the app is handling.
    if (h) {
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note;
            if ([activeSurfaces() objectForKey:@(h)] == nil) blood_ios_save(h);
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note;
            if ([activeSurfaces() objectForKey:@(h)] == nil) blood_ios_trim(h);
        }];
    }
    uint64_t mail = h ? blood_ios_mail(h) : 0;
    if (mail) {
        NSThread *workers = [[NSThread alloc] initWithBlock:^{ blood_ios_work(mail); }];
        workers.name = @"Sanguine workers";
        workers.stackSize = 8u << 20;
        workers.qualityOfService = NSQualityOfServiceUserInitiated;
        [workers start];
    }
    return h;
}

// Triangles, SF Symbols and haptics. The adapter reports accessibility and
// the keyboard itself, so A11Y and IME stay off.
uint64_t blood_ui_capabilities(void) { return 1u | 2u | 8u; }
// The same clock as the event times the adapter sends.
uint64_t blood_ui_now_ns(void) { return (uint64_t)(CACurrentMediaTime() * 1e9); }

// The app's second window draws on the adapter's surface.
uint64_t blood_ui_adopt(uint64_t h) { return h; }

uint64_t blood_ui_font(uint64_t h, uint64_t face, const uint8_t *spec, uint64_t len, uint64_t weight) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || face > 255u) return 0;
    return ui_metal_register_face(s.renderer, (uint32_t)face, spec, len, (uint32_t)(weight > 3u ? 3u : weight)) ? 1 : 0;
}

uint64_t blood_ui_font_features(uint64_t h, uint64_t face, const uint8_t *features, uint64_t len) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || face > 255u || (len && !features)) return 0;
    return ui_metal_set_face_features(s.renderer, (uint32_t)face, features, len) ? 1 : 0;
}

uint64_t blood_ui_field_offsets(uint64_t h, const uint8_t *text, uint64_t len, float size, uint64_t face,
                                const uint64_t *bytes, uint64_t count, float *out, uint64_t cap) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer) return 0;
    return ui_metal_field_offsets(s.renderer, text, len, size, face, bytes, count, out, cap);
}

uint64_t blood_ui_image(uint64_t h, uint64_t image, const uint8_t *rgba, uint64_t len, uint64_t w, uint64_t ht) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || image > UINT32_MAX || w > UINT32_MAX || ht > UINT32_MAX) return 0;
    CFTimeInterval t0 = CACurrentMediaTime();
    uint64_t ok = ui_metal_upload_image(s.renderer, (uint32_t)image, rgba, len, (uint32_t)w, (uint32_t)ht);
#ifdef SANGUINE_DEBUG
    // With SANGUINE_TRACE=1, each upload's time goes beside the app's EVENT lines.
    static int trace = -1;
    if (trace < 0) trace = getenv("SANGUINE_TRACE") && !strcmp(getenv("SANGUINE_TRACE"), "1");
    if (trace) fprintf(stderr, "UPLOAD %llux%llu %.0f us\n", w, ht, (CACurrentMediaTime() - t0) * 1e6);
#else
    (void)t0;
#endif
    return ok;
}

uint64_t blood_ui_image_release(uint64_t h, uint64_t image) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || !image || image > UINT32_MAX) return 0;
    ui_metal_release_image(s.renderer, (uint32_t)image);
    return 1;
}

uint64_t blood_ui_clipboard_read(uint64_t h, uint8_t *out, uint64_t cap) {
    if (!surface(h)) return 0;
    NSString *str = UIPasteboard.generalPasteboard.string;
    NSUInteger n = [str lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (!cap || !out) return n;
    if (!n || n > cap) return 0;
    return [str getBytes:out maxLength:cap usedLength:NULL encoding:NSUTF8StringEncoding
                 options:0 range:NSMakeRange(0, str.length) remainingRange:NULL] ? n : 0;
}

uint64_t blood_ui_clipboard_write(uint64_t h, const uint8_t *text, uint64_t len) {
    if (!surface(h) || (len && !text)) return 0;
    NSString *str = len ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : @"";
    if (!str) return 0;
    UIPasteboard.generalPasteboard.string = str;
    return 1;
}

uint64_t blood_ui_haptic(uint64_t h, uint64_t kind) {
    if (!surface(h)) return 0;
    if (kind == 0) [[UISelectionFeedbackGenerator new] selectionChanged];
    else [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    return 1;
}

// The rest are desktop window calls. A phone has one full-screen window.
static uint64_t none(void) { errno = ENOSYS; return 0; }
uint64_t blood_ui_open(uint64_t w, uint64_t h, const uint8_t *t, uint64_t n, uint64_t k) { (void)w; (void)h; (void)t; (void)n; (void)k; return none(); }
uint64_t blood_ui_close(uint64_t h) { (void)h; return 0; }
uint64_t blood_ui_set_visible(uint64_t h, uint64_t v) { (void)h; (void)v; return none(); }
uint64_t blood_ui_set_title(uint64_t h, const uint8_t *t, uint64_t n) { (void)h; (void)t; (void)n; return none(); }
uint64_t blood_ui_set_theme(uint64_t h, uint64_t light) { (void)h; (void)light; return none(); }
uint64_t blood_ui_set_window_level(uint64_t h, uint64_t l) { (void)h; (void)l; return none(); }
void blood_ui_set_logical_size(uint64_t h, uint32_t w, uint32_t ht) { (void)h; (void)w; (void)ht; errno = ENOSYS; }
uint64_t blood_ui_set_min_size(uint64_t h, float w, float ht) { (void)h; (void)w; (void)ht; return none(); }
uint64_t blood_ui_set_cursor(uint64_t h, uint32_t k) { (void)h; (void)k; return none(); }
uint64_t blood_ui_set_overlay_hits(uint64_t h, const ClipRect *r, uint64_t n, uint64_t b) { (void)h; (void)r; (void)n; (void)b; return none(); }
uint64_t blood_ui_post_event(uint64_t h, uint64_t k, uint64_t m, int64_t a, int64_t b) { (void)h; (void)k; (void)m; (void)a; (void)b; return 0; }
uint64_t blood_ui_poll(uint64_t h, uint64_t w, HostEvent *e, uint64_t n) { (void)h; (void)w; (void)e; (void)n; return 0; }
uint64_t blood_ui_poll_live(uint64_t h, uint64_t w, HostEvent *e, uint64_t n, UiLiveEventFn f, uint64_t c) { (void)h; (void)w; (void)e; (void)n; (void)f; (void)c; return 0; }
void blood_ui_wait(uint64_t ms) { (void)ms; }
uint64_t blood_ui_gpu_fence(uint64_t h, uint64_t t) { (void)h; (void)t; return 0; }
uint64_t blood_ui_screenshot(uint64_t h, const uint8_t *p, uint64_t n) { (void)h; (void)p; (void)n; return 0; }
uint64_t blood_ui_read_pixels(uint64_t h, uint8_t *p, uint64_t n) { (void)h; (void)p; (void)n; return none(); }
uint64_t blood_ui_display_at_pointer(uint64_t h, DisplayMetrics *o, uint64_t n) { (void)h; (void)o; (void)n; return 0; }
uint64_t blood_ui_window_display(uint64_t h, DisplayMetrics *o, uint64_t n) { (void)h; (void)o; (void)n; return 0; }
uint64_t blood_ui_set_ui_scale(uint64_t h, uint64_t s) { (void)h; (void)s; return 0; }
float blood_ui_ui_scale(uint64_t h) { (void)h; return 1.0f; }
uint64_t blood_ui_register_hotkey(uint64_t h, uint64_t i, uint64_t k, uint64_t m) { (void)h; (void)i; (void)k; (void)m; return 0; }
uint64_t blood_ui_unregister_hotkey(uint64_t h, uint64_t i) { (void)h; (void)i; return 0; }
uint64_t blood_ui_set_glass(uint64_t h, const GlassKnobs *k, uint64_t n) { (void)h; (void)k; (void)n; return 0; }
uint64_t blood_ui_upload_external_pixels(uint64_t h, uint64_t s, const uint8_t *p, uint64_t n, uint64_t w, uint64_t ht, uint64_t r, uint64_t o) {
    (void)h; (void)s; (void)p; (void)n; (void)w; (void)ht; (void)r; (void)o; return 0;
}
uint64_t blood_ui_clear_external_texture(uint64_t h, uint64_t s) { (void)h; (void)s; return 0; }
uint64_t blood_ui_evict_icon(uint64_t h, const uint8_t *k, uint64_t n) { (void)h; (void)k; (void)n; return 0; }
uint64_t blood_ui_set_screen_share_private(uint64_t h, uint64_t v) { (void)h; (void)v; return 0; }
uint64_t blood_ui_set_dock_icon_visible(uint64_t h, uint64_t v) { (void)h; (void)v; return 0; }
uint64_t blood_ui_panel_has_key_focus(uint64_t h) { (void)h; return 0; }
uint64_t blood_ui_panel_origin(uint64_t h, float *xy, uint64_t n) { (void)h; (void)xy; (void)n; return 0; }
uint64_t blood_ui_set_panel_origin(uint64_t h, float x, float y) { (void)h; (void)x; (void)y; return 0; }
uint64_t blood_ui_hide_to_app(uint64_t h, int32_t p) { (void)h; (void)p; return 0; }
int32_t blood_ui_launch_prev_pid(uint64_t h) { (void)h; return 0; }
uint64_t blood_ui_reload_shaders(uint64_t h, const uint8_t *m, uint64_t n) { (void)h; (void)m; (void)n; return 0; }
uint64_t blood_ui_shader_reload_status(uint64_t h, uint8_t *m, uint64_t n) { (void)h; (void)m; (void)n; return 0; }
uint64_t blood_ui_ime_preedit(uint64_t h, uint8_t *o, uint64_t n) { (void)h; (void)o; (void)n; return none(); }
uint64_t blood_ui_ime_commit(uint64_t h, uint8_t *o, uint64_t n) { (void)h; (void)o; (void)n; return none(); }
uint64_t blood_ui_watch_fd(uint64_t h, int32_t fd, uint32_t k) { (void)h; (void)fd; (void)k; return 0; }
uint64_t blood_ui_rearm_fd(uint64_t w) { (void)w; return 0; }
uint64_t blood_ui_unwatch_fd(uint64_t w) { (void)w; return 0; }

// Files dropped on the desktop window. The phone imports through the Files picker instead.
uint64_t ink_take_drop(void *out, size_t cap) { (void)out; (void)cap; return 0; }

// An app command. The Files picker sends "import PATH". Debug builds
// (build.sh with DEBUG=1) also send automation commands, such as "jump 4" or
// "edit Natasha", and only they take them.
enum { Command = 4096 };

#ifdef SANGUINE_DEBUG
@interface BloodSurface (Sanguine)
- (void)point:(uint32_t)kind at:(CGPoint)p;
@end

@interface SanguineBench : NSObject
@property(nonatomic, weak) BloodSurface *surface;
@property(nonatomic) NSMutableString *log;
@property(nonatomic) CADisplayLink *link;
@property(nonatomic) NSMutableArray<NSNumber *> *sends, *gaps;
@property(nonatomic) CFTimeInterval last;
@property(nonatomic) NSInteger frames, target;
@property(nonatomic, copy) void (^done)(void);
@end
#endif

static BloodSurface *findSurface(UIView *view) {
    if ([view isKindOfClass:BloodSurface.class]) return (BloodSurface *)view;
    for (UIView *child in view.subviews) {
        BloodSurface *s = findSurface(child);
        if (s) return s;
    }
    return nil;
}

// The app asks for the Files picker with this bit of an event's requests. The
// adapter reads the bits above 8 as the field size, so it never sees it.
enum { PickFiles = 1u << 31 };

static UIViewController *sanguine_root(void) {
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.allObjects.firstObject;
    return scene.windows.firstObject.rootViewController;
}

@interface SanguinePicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation SanguinePicker
// The picker hands over copies, which the library copies again. The app opens
// the last book it adds.
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    BloodSurface *surface = findSurface(sanguine_root().view);
    for (NSURL *url in urls) {
        NSString *command = [@"import " stringByAppendingString:url.path];
        [surface send:Command mods:0 a:0 b:0 text:[command dataUsingEncoding:NSUTF8StringEncoding]];
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    }
}
@end

static void sanguine_pick(void) {
    static SanguinePicker *delegate;
    if (!delegate) delegate = [SanguinePicker new];
    UIViewController *root = sanguine_root();
    if (!root || root.presentedViewController) return;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeEPUB] asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = delegate;
    [root presentViewController:picker animated:YES completion:nil];
}

static uint32_t sanguine_event(uint64_t h, uint32_t kind, uint32_t mods, int32_t a, int32_t b, uint64_t now, bool reduce,
                               const uint8_t *text, size_t len) {
    uint32_t requests = blood_ios_event(h, kind, mods, a, b, now, reduce, text, len);
    // Present after this event returns, outside the adapter's event call.
    if (requests & PickFiles) dispatch_async(dispatch_get_main_queue(), ^{ sanguine_pick(); });
    return requests & ~(uint32_t)PickFiles;
}

#ifdef SANGUINE_DEBUG
static double percentile(NSArray<NSNumber *> *values, double p) {
    if (!values.count) return 0;
    NSArray *sorted = [values sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger i = (NSUInteger)lround(p * (double)(sorted.count - 1));
    return [sorted[i] doubleValue];
}

// SANGUINE_BENCH=1 drives the app with the same events UIKit sends and times
// each one: from the event to the frame it drew, submitted to Metal.
@implementation SanguineBench
- (double)command:(NSString *)text {
    CFTimeInterval t0 = CACurrentMediaTime();
    [_surface send:Command mods:0 a:0 b:0 text:[text dataUsingEncoding:NSUTF8StringEncoding]];
    return (CACurrentMediaTime() - t0) * 1000;
}
- (double)point:(uint32_t)kind at:(CGPoint)p {
    CFTimeInterval t0 = CACurrentMediaTime();
    [_surface point:kind at:p];
    return (CACurrentMediaTime() - t0) * 1000;
}
- (void)note:(NSString *)line {
    NSLog(@"BENCH %@", line);
    [_log appendFormat:@"%@\n", line];
}
- (void)summary:(NSString *)name of:(NSArray<NSNumber *> *)values {
    [self note:[NSString stringWithFormat:@"%@ n=%lu p50=%.2f p95=%.2f max=%.2f ms", name, (unsigned long)values.count,
        percentile(values, 0.5), percentile(values, 0.95), percentile(values, 1.0)]];
}
- (void)after:(double)seconds run:(void (^)(void))block {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}
// A finger rests 80 ms on the glass, as in a quick tap. The page turns when
// it lifts, so the lift's time is the tap's time to the next page.
- (void)turns:(NSInteger)left at:(CGPoint)p downs:(NSMutableArray *)downs ups:(NSMutableArray *)ups then:(void (^)(void))next {
    if (left == 0) { next(); return; }
    [downs addObject:@([self point:Down at:p])];
    [self after:0.08 run:^{
        [ups addObject:@([self point:Up at:p])];
        [self after:0.3 run:^{ [self turns:left - 1 at:p downs:downs ups:ups then:next]; }];
    }];
}
- (void)scrollFrames:(NSInteger)count then:(void (^)(void))next {
    _sends = [NSMutableArray array];
    _gaps = [NSMutableArray array];
    _frames = 0;
    _target = count;
    _last = 0;
    _done = next;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
// A finger pushes the page up 12 points a frame, in strokes of 40 frames, as
// UIKit reports a drag that started on the page.
- (void)tick:(CADisplayLink *)link {
    if (_last > 0) [_gaps addObject:@((link.timestamp - _last) * 1000)];
    _last = link.timestamp;
    CGSize size = _surface.bounds.size;
    NSInteger step = _frames % 40;
    CGFloat x = size.width * 0.5, top = size.height * 0.8;
    if (step == 0) [_surface point:Down at:CGPointMake(x, top)];
    CFTimeInterval t0 = CACurrentMediaTime();
    [_surface point:Move at:CGPointMake(x, top - 12 * (step + 1))];
    [_sends addObject:@((CACurrentMediaTime() - t0) * 1000)];
    if (step == 39) [_surface point:Up at:CGPointMake(x, top - 12 * (step + 1))];
    if (++_frames < _target) return;
    [_surface point:Up at:CGPointMake(x, top - 12 * (step + 1))];
    [_link invalidate];
    _link = nil;
    _done();
}
- (void)run {
    _surface = findSurface(UIApplication.sharedApplication.connectedScenes.allObjects.firstObject
        ? ((UIWindowScene *)UIApplication.sharedApplication.connectedScenes.allObjects.firstObject).windows.firstObject : nil);
    if (!_surface) { NSLog(@"BENCH no surface"); return; }
    _log = [NSMutableString string];
    CGSize size = _surface.bounds.size;
    [self note:[NSString stringWithFormat:@"surface %.0fx%.0f pt at %.0fx", size.width, size.height, _surface.window.screen.scale]];
    CGPoint right = CGPointMake(size.width * 0.85, size.height * 0.5);
    NSMutableArray *downs = [NSMutableArray array], *ups = [NSMutableArray array];
    [self note:[NSString stringWithFormat:@"open chapter %.2f ms", [self command:@"jump 4"]]];
    [self after:1.0 run:^{
        [self command:@"state"];
        [self turns:40 at:right downs:downs ups:ups then:^{
            [self command:@"state"];
            [self summary:@"finger down" of:downs];
            [self summary:@"finger up to next page" of:ups];
            [self note:[NSString stringWithFormat:@"scroll mode %.2f ms", [self command:@"flow"]]];
            [self after:1.0 run:^{
                [self command:@"state"];
                [self scrollFrames:180 then:^{
                    [self command:@"state"];
                    [self summary:@"finger move to frame" of:self.sends];
                    [self summary:@"scroll display interval" of:self.gaps];
                    [self command:@"flow"];
                    [self note:[NSString stringWithFormat:@"search tab %.2f ms", [self command:@"tab Search"]]];
                    [self after:1.0 run:^{
                        for (NSString *q in @[@"Natasha", @"Bezukhov", @"the"])
                        {
                            [self note:[NSString stringWithFormat:@"search %@ %.2f ms", q, [self command:[@"edit " stringByAppendingString:q]]]];
                            [self command:@"state"];
                        }
                        NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
                        [self.log writeToURL:[docs URLByAppendingPathComponent:@"bench.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                        [self note:@"done"];
                    }];
                }];
            }];
        }];
    }];
}
@end

static void sendCommands(NSArray<NSString *> *lines, NSUInteger i, double wait, UIWindow *window) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (NSUInteger j = i; j < lines.count; j++) {
            NSString *line = lines[j];
            if ([line hasPrefix:@"sleep "]) { sendCommands(lines, j + 1, [line substringFromIndex:6].doubleValue, window); return; }
            if (line.length) [findSurface(window) send:Command mods:0 a:0 b:0 text:[line dataUsingEncoding:NSUTF8StringEncoding]];
        }
    });
}
#endif

@interface SanguineScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
#ifdef SANGUINE_DEBUG
@property(nonatomic) SanguineBench *bench;
#endif
@end

@implementation SanguineScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    NSString *resources = NSBundle.mainBundle.resourcePath;
#ifdef SANGUINE_DEBUG
    // The app takes automation commands and SANGUINE_TRACE only in debug builds.
    setenv("SANGUINE_DEBUG", "1", 1);
#endif
    setenv("SANGUINE_FONT", [resources stringByAppendingPathComponent:@"fonts/Literata"].UTF8String, 1);
    // Pages render at the screen's pixel density, 3 on most iPhones.
    setenv("SANGUINE_DPR", [NSString stringWithFormat:@"%.0f", ((UIWindowScene *)scene).screen.scale].UTF8String, 1);
    // Test builds carry fixture books and add them at launch.
    NSString *books = [resources stringByAppendingPathComponent:@"books"];
    NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:books error:nil] sortedArrayUsingSelector:@selector(compare:)];
    if (names.count && !getenv("SANGUINE_IMPORT")) {
        NSMutableArray *paths = [NSMutableArray array];
        for (NSString *name in names) [paths addObject:[books stringByAppendingPathComponent:name]];
        setenv("SANGUINE_IMPORT", [paths componentsJoinedByString:@"\n"].UTF8String, 1);
    }
    NSURL *support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                                                 appropriateForURL:nil create:YES error:nil];
    // The pairing token lives in blood-access. Files there cannot be read
    // after a restart until the phone is first unlocked, and stay out of
    // backups. Complete protection would also lock them each time the phone
    // locks, and a sync that finishes then could not read the token. Blood requires both
    // folders to be private (mode 700), as the app would create them.
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *root = [support URLByAppendingPathComponent:@"Sanguine Blood"];
    NSURL *access = [root URLByAppendingPathComponent:@"blood-access"];
    [files createDirectoryAtURL:root withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    [files createDirectoryAtURL:access withIntermediateDirectories:YES
                     attributes:@{NSFilePosixPermissions: @0700, NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil];
    for (NSString *name in [files contentsOfDirectoryAtPath:access.path error:nil] ?: @[]) {
        [files setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} ofItemAtPath:[access.path stringByAppendingPathComponent:name] error:nil];
    }
    [files setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} ofItemAtPath:access.path error:nil];
    [access setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    window.rootViewController = [[BloodViewController alloc] initWithSnapshotURL:[support URLByAppendingPathComponent:@"Sanguine.snapshot"]];
    self.window = window;
    [window makeKeyAndVisible];
#ifdef SANGUINE_DEBUG
    NSString *wait = NSProcessInfo.processInfo.environment[@"SANGUINE_BENCH"];
    if (wait.doubleValue > 0) {
        _bench = [SanguineBench new];
        [_bench after:wait.doubleValue run:^{ [self.bench run]; }];
    }
    // SANGUINE_COMMANDS sends app commands, one per line, from 3 s after
    // launch, so a script can show a state such as "browse" for a screenshot.
    // A "sleep SECONDS" line waits before the next one.
    NSString *commands = NSProcessInfo.processInfo.environment[@"SANGUINE_COMMANDS"];
    if (commands.length) sendCommands([commands componentsSeparatedByString:@"\n"], 0, 3, window);
#endif
}
@end

@interface SanguineApp : UIResponder <UIApplicationDelegate>
@end
@implementation SanguineApp
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(SanguineApp.class));
    }
}
