// de-0 iOS spike probe. Not product code. Build: ./build.sh  Run: ./probe <mode> ...
// Screen: CoreSimulator SimDeviceIO -> ioPorts -> descriptor (SimDisplayIOSurfaceRenderable) -> IOSurface + damage callbacks.
// Touch:  SimulatorKit SimDeviceLegacyHIDClient (kept open) + IndigoHIDMessageForMouseNSEvent.
// Today:  `axe stream-video` (same args as SimSession) + one `axe tap`/`axe swipe` process per input.
// Everything is measured in memory; no frame is written to disk.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <libproc.h>
#import <sys/resource.h>

static NSString *UDID = @"000BA2AE-04FB-42B0-A7CE-1CC4FCC3C163";
static NSString *AXE = @"/opt/homebrew/bin/axe";
static double PT_W = 390, PT_H = 844;   // iPhone 16e points; checked against the surface size at start

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// ---- grid comparator: 24x48 samples over y in [8%,100%) (skips the status bar clock) ----
#define GW 24
#define GH 48
typedef struct { uint8_t p[GW*GH][3]; } Grid;
static int grid_diff(const Grid *a, const Grid *b) { // cells that changed by >24 in some channel
  int n = 0;
  for (int i = 0; i < GW*GH; i++)
    for (int c = 0; c < 3; c++) if (abs((int)a->p[i][c] - (int)b->p[i][c]) > 24) { n++; break; }
  return n;
}
static BOOL grid_changed(const Grid *a, const Grid *b) { return grid_diff(a, b) >= 6; } // ~0.5% of cells

static void grid_from_surface(IOSurfaceRef s, Grid *g) {
  IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
  size_t w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), bpr = IOSurfaceGetBytesPerRow(s);
  const uint8_t *base = IOSurfaceGetBaseAddress(s);
  for (int y = 0; y < GH; y++) for (int x = 0; x < GW; x++) {
    size_t px = (size_t)((x + 0.5) / GW * w), py = (size_t)((0.08 + 0.92 * (y + 0.5) / GH) * h);
    const uint8_t *q = base + py * bpr + px * 4; // BGRA
    g->p[y*GW+x][0] = q[2]; g->p[y*GW+x][1] = q[1]; g->p[y*GW+x][2] = q[0];
  }
  IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
}
static BOOL grid_from_jpeg(NSData *d, Grid *g) {
  CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
  if (!src) return NO;
  CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL); CFRelease(src);
  if (!img) return NO;
  size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  uint8_t *buf = calloc(w * h, 4);
  CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
  for (int y = 0; y < GH; y++) for (int x = 0; x < GW; x++) {
    size_t px = (size_t)((x + 0.5) / GW * w), py = (size_t)((0.08 + 0.92 * (y + 0.5) / GH) * h);
    const uint8_t *q = buf + py * w * 4 + px * 4; // RGBA, row 0 = top
    memcpy(g->p[y*GW+x], q, 3);
  }
  CGContextRelease(ctx); CGColorSpaceRelease(cs); CGImageRelease(img); free(buf);
  return YES;
}

// ---- shared frame state: latest grid + time, from either source ----
static dispatch_queue_t stateQ;
static Grid lastGrid; static uint64_t lastFrameNs; static uint64_t frameCount;
static Grid waitBase; static uint64_t waitT0; static BOOL waiting; static uint64_t waitHit;
static dispatch_semaphore_t hitSem;

static void on_frame_nocount(const Grid *g, uint64_t t) { // poller; counts content changes as frames
  if (grid_diff(g, &lastGrid) > 0) frameCount++;
  lastGrid = *g; lastFrameNs = t;
  if (waiting && grid_changed(g, &waitBase)) { waiting = NO; waitHit = t; dispatch_semaphore_signal(hitSem); }
}
static void on_frame(const Grid *g, uint64_t t) { // call on stateQ
  lastGrid = *g; lastFrameNs = t; frameCount++;
  if (waiting && grid_changed(g, &waitBase)) { waiting = NO; waitHit = t; dispatch_semaphore_signal(hitSem); }
}

// ---- embedded screen (CoreSimulator) ----
static id device; static id display; static NSUUID *screenUUID; static IOSurfaceRef surface; static uint64_t damageCount, surfaceChanges;
static id msg(id o, const char *sel) { return ((id(*)(id, SEL))objc_msgSend)(o, sel_registerName(sel)); }

static void load_frameworks(void) {
  if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) { fprintf(stderr, "CoreSimulator: %s\n", dlerror()); exit(2); }
  if (!dlopen("/Applications/Xcode.app/Contents/Developer/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit", RTLD_NOW)) { fprintf(stderr, "SimulatorKit: %s\n", dlerror()); exit(2); }
  NSError *e = nil;
  id ctx = ((id(*)(id, SEL, id, NSError**))objc_msgSend)(NSClassFromString(@"SimServiceContext"), sel_registerName("sharedServiceContextForDeveloperDir:error:"), @"/Applications/Xcode.app/Contents/Developer", &e);
  id set = ((id(*)(id, SEL, NSError**))objc_msgSend)(ctx, sel_registerName("defaultDeviceSetWithError:"), &e);
  device = [msg(set, "devicesByUDID") objectForKey:[[NSUUID alloc] initWithUUIDString:UDID]];
  if (!device) { fprintf(stderr, "device not found: %s\n", e.description.UTF8String); exit(2); }
}

static BOOL attach_screen(BOOL verbose) {
  id io = msg(device, "io");
  if (verbose) printf("device.io: %s\n", NSStringFromClass([io class]).UTF8String);
  Protocol *renderable = NSProtocolFromString(@"SimDisplayIOSurfaceRenderable");
  for (id port in msg(io, "ioPorts")) {
    id desc = msg(port, "descriptor");
    BOOL isR = [desc conformsToProtocol:renderable];
    CGSize sz = isR ? ((CGSize(*)(id, SEL))objc_msgSend)(desc, sel_registerName("displaySize")) : CGSizeZero; long cls = sz.width;
    if (verbose) printf("  port %s desc=%s renderable=%d displaySize.width=%ld\n", NSStringFromClass([port class]).UTF8String, NSStringFromClass([desc class]).UTF8String, isR, cls);
    if (isR && cls > 720 && !display) display = desc; // main LCD (1170 wide); the 720x480 renderable is the external/CarPlay port
  }
  if (!display) return NO;
  if ([display conformsToProtocol:NSProtocolFromString(@"SimScreen")]) { // Xcode 26 API
    if (verbose) printf("screenProperties: %s\n", [[msg(display, "screenProperties") description] UTF8String]);
    ((void(*)(id, SEL, id, id, id, id, id))objc_msgSend)(display, sel_registerName("registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:"), (screenUUID = [NSUUID UUID]), stateQ,
      // frameCallback/propertiesChanged args are not objects: SimRenderServer forwards them with OUR block signature
      // (ROCKBlockProxy) and segfaulted in objc_retain when this was ^(id,id). Zero-arg blocks read nothing.
      ^{ damageCount++; },
      ^(id a, id b) { if (verbose) printf("surfacesChanged(%s, %s)\n", NSStringFromClass([a class]).UTF8String, NSStringFromClass([b class]).UTF8String);
        id obj = [a isKindOfClass:NSClassFromString(@"IOSurface")] ? a : ([b isKindOfClass:NSClassFromString(@"IOSurface")] ? b : msg(display, "framebufferSurface"));
        surfaceChanges++; if (obj) { if (surface) CFRelease(surface); surface = (__bridge_retained IOSurfaceRef)obj; } },
      ^{ if (verbose) printf("propertiesChanged\n"); });
  }
  NSUUID *u = [NSUUID UUID];
  if (!screenUUID) {
  // The surface may only exist once a consumer registers: take it from the callback (arg is the IOSurface, or nil).
  ((void(*)(id, SEL, id, id))objc_msgSend)(display, sel_registerName("registerCallbackWithUUID:ioSurfacesChangeCallback:"), u, ^(id s) {
    if (verbose) printf("ioSurfacesChange arg: %s\n", NSStringFromClass([s class]).UTF8String);
    id obj = [s isKindOfClass:NSClassFromString(@"IOSurface")] ? s : msg(display, "framebufferSurface");
    IOSurfaceRef ns = (__bridge_retained IOSurfaceRef)obj;
    dispatch_async(stateQ, ^{ surfaceChanges++; if (ns) { if (surface) CFRelease(surface); surface = ns; } });
  });
  ((void(*)(id, SEL, id, id))objc_msgSend)(display, sel_registerName("registerCallbackWithUUID:damageRectanglesCallback:"), u, ^(id rects) {
    uint64_t t = now_ns();
    dispatch_async(stateQ, ^{ damageCount++; if (!surface) return; Grid g; grid_from_surface(surface, &g); on_frame(&g, t); });
  });
  }
  for (int i = 0; i < 40; i++) {
    __block BOOL have; dispatch_sync(stateQ, ^{ have = surface != NULL; });
    if (have) break;
    IOSurfaceRef q = (__bridge_retained IOSurfaceRef)msg(display, "framebufferSurface");
    if (q) dispatch_sync(stateQ, ^{ if (!surface) surface = q; else CFRelease(q); });
    usleep(50000);
  }
  __block IOSurfaceRef s0; dispatch_sync(stateQ, ^{ s0 = surface; });
  if (!s0) return NO;
  if (verbose) printf("framebufferSurface: %zux%zu fmt=%.4s\n", IOSurfaceGetWidth(s0), IOSurfaceGetHeight(s0), (char*)&(OSType){CFSwapInt32HostToBig(IOSurfaceGetPixelFormat(s0))});
  PT_W = IOSurfaceGetWidth(s0) / 3.0; PT_H = IOSurfaceGetHeight(s0) / 3.0;
  dispatch_sync(stateQ, ^{ Grid g; grid_from_surface(surface, &g); lastGrid = g; });
  // Detection reads the IOSurface every 4 ms (what a panel would do on its display link), independent of callbacks.
  dispatch_source_t tm = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, stateQ);
  dispatch_source_set_timer(tm, DISPATCH_TIME_NOW, 4 * NSEC_PER_MSEC, NSEC_PER_MSEC);
  dispatch_source_set_event_handler(tm, ^{ if (!surface) return; Grid g; grid_from_surface(surface, &g); on_frame_nocount(&g, now_ns()); });
  dispatch_resume(tm); static dispatch_source_t keep; keep = tm;
  return YES;
}

// ---- direct touch (SimulatorKit) ----
typedef void *(*IndigoMouseFn)(CGPoint *, CGPoint *, uint32_t, NSEventType, long, CGSize);
static IndigoMouseFn indigoMouse; static id hid;
static BOOL attach_hid(void) {
  indigoMouse = dlsym(RTLD_DEFAULT, "IndigoHIDMessageForMouseNSEvent");
  NSError *e = nil;
  hid = ((id(*)(id, SEL, id, NSError**))objc_msgSend)([NSClassFromString(@"_TtC12SimulatorKit24SimDeviceLegacyHIDClient") alloc], sel_registerName("initWithDevice:error:"), device, &e);
  if (!hid) fprintf(stderr, "HID client: %s\n", e.description.UTF8String);
  return hid && indigoMouse;
}
static BOOL hid_mouse(NSEventType type, double xpt, double ypt) { // points
  CGPoint p = CGPointMake(xpt, ypt);
  void *m = indigoMouse(&p, NULL, 0x32, type, 0, CGSizeMake(PT_W, PT_H));
  if (!m) return NO; // dragged events closer than 16 ms are dropped by SimulatorKit
  ((void(*)(id, SEL, void *, BOOL, id, id))objc_msgSend)(hid, sel_registerName("sendWithMessage:freeWhenDone:completionQueue:completion:"), m, YES, nil, nil);
  return YES;
}

// ---- today's stream: axe stream-video MJPEG parsed in memory ----
static NSTask *streamTask; static NSMutableData *mj;
static void start_axe_stream(void) {
  streamTask = [NSTask new]; streamTask.executableURL = [NSURL fileURLWithPath:AXE];
  streamTask.arguments = @[@"stream-video", @"--format", @"mjpeg", @"--fps", @"15", @"--quality", @"70", @"--scale", @"0.5", @"--udid", UDID];
  NSPipe *p = [NSPipe pipe]; streamTask.standardOutput = p; streamTask.standardError = [NSFileHandle fileHandleWithNullDevice];
  mj = [NSMutableData data];
  p.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
    NSData *d = h.availableData; uint64_t t = now_ns();
    if (!d.length) return;
    [mj appendData:d];
    for (;;) { // cut complete JPEGs (FFD8 ... FFD9)
      const uint8_t *b = mj.bytes; NSUInteger n = mj.length, s = NSNotFound, e = NSNotFound;
      for (NSUInteger i = 0; i + 1 < n; i++) if (b[i] == 0xFF && b[i+1] == 0xD8) { s = i; break; }
      if (s == NSNotFound) { if (n > 1) [mj replaceBytesInRange:NSMakeRange(0, n - 1) withBytes:NULL length:0]; break; }
      for (NSUInteger i = s + 2; i + 1 < n; i++) if (b[i] == 0xFF && b[i+1] == 0xD9) { e = i + 2; break; }
      if (e == NSNotFound) { if (s) [mj replaceBytesInRange:NSMakeRange(0, s) withBytes:NULL length:0]; break; }
      NSData *jpg = [mj subdataWithRange:NSMakeRange(s, e - s)];
      [mj replaceBytesInRange:NSMakeRange(0, e) withBytes:NULL length:0];
      Grid g; if (grid_from_jpeg(jpg, &g)) dispatch_async(stateQ, ^{ on_frame(&g, t); });
    }
  };
  [streamTask launchAndReturnError:nil];
}
static void run_axe(NSArray *args) { // fire and forget, like SimSession's queue (one process per input)
  NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:AXE];
  t.arguments = [args arrayByAddingObjectsFromArray:@[@"--udid", UDID]];
  t.standardOutput = t.standardError = [NSFileHandle fileHandleWithNullDevice];
  [t launchAndReturnError:nil];
}

// ---- measuring helpers ----
static void wait_stable(double quietSec, double maxSec) { // no changed frame for quietSec
  uint64_t start = now_ns(); __block Grid ref; __block uint64_t since;
  dispatch_sync(stateQ, ^{ ref = lastGrid; }); since = now_ns();
  while ((now_ns() - start) / 1e9 < maxSec) {
    usleep(50000);
    __block Grid cur; dispatch_sync(stateQ, ^{ cur = lastGrid; });
    if (grid_changed(&cur, &ref)) { ref = cur; since = now_ns(); }
    else if ((now_ns() - since) / 1e9 >= quietSec) return;
  }
}
static double measure(void (^fire)(void), double timeout) { // ms from fire() to first changed frame, -1 on timeout
  dispatch_sync(stateQ, ^{ waitBase = lastGrid; waiting = YES; waitT0 = now_ns(); });
  fire();
  long r = dispatch_semaphore_wait(hitSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * 1e9)));
  __block double ms = -1;
  dispatch_sync(stateQ, ^{ if (r == 0) ms = (waitHit - waitT0) / 1e6; waiting = NO; });
  if (r != 0) dispatch_semaphore_wait(hitSem, DISPATCH_TIME_NOW);
  return ms;
}
static void stats(const char *label, NSArray<NSNumber *> *v) {
  NSArray *ok = [[v filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"doubleValue >= 0"]] sortedArrayUsingSelector:@selector(compare:)];
  if (!ok.count) { printf("%s: no samples\n", label); return; }
  double med = [ok[ok.count / 2] doubleValue], p95 = [ok[MIN(ok.count - 1, (NSUInteger)ceil(ok.count * 0.95) - 1)] doubleValue];
  printf("RESULT %s: n=%lu timeouts=%lu median=%.1f ms p95=%.1f ms min=%.1f max=%.1f\n", label, (unsigned long)ok.count, (unsigned long)(v.count - ok.count), med, p95, [ok.firstObject doubleValue], [ok.lastObject doubleValue]);
  printf("RAW %s: %s\n", label, [[v componentsJoinedByString:@","] UTF8String]);
}
static mach_timebase_info_data_t tb;
static void usage(const char *label, pid_t pid, void (^body)(void)) { // CPU% and footprint of pid over body()
  struct rusage_info_v2 a, b; proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&a);
  uint64_t t0 = now_ns(), f0; __block uint64_t frames0, frames1; dispatch_sync(stateQ, ^{ frames0 = frameCount; }); f0 = frames0;
  body();
  proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&b);
  dispatch_sync(stateQ, ^{ frames1 = frameCount; });
  double wall = (now_ns() - t0) / 1e9;
  double cpu = ((b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time)) * tb.numer / (double)tb.denom / 1e9;
  printf("RESULT usage %s: pid=%d cpu=%.1f%% footprint=%.1f MB frames=%.1f/s over %.1fs\n", label, pid, 100 * cpu / wall, b.ri_phys_footprint / 1048576.0, (frames1 - f0) / wall, wall);
}
static void detach_all(void) { // unregister before exit: a client vanishing with live callbacks is suspect (see RESULTADO)
  if (display && screenUUID) ((void(*)(id, SEL, id))objc_msgSend)(display, sel_registerName("unregisterScreenCallbacksWithUUID:"), screenUUID);
  hid = nil; usleep(300000);
}
static void load(void) { double l[3]; getloadavg(l, 3); printf("LOAD %.2f %.2f %.2f\n", l[0], l[1], l[2]); }

// Taps alternate between A (e.g. Settings "Geral" row) and B (its back button), so every tap changes the screen.
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 2) { fprintf(stderr, "usage: probe info | proto-tap N ax ay bx by | today-tap N ax ay bx by | proto-drag K x y1 y2 | today-drag K x y1 y2 | idle-usage SEC\n"); return 1; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    mach_timebase_info(&tb);
    stateQ = dispatch_queue_create("state", DISPATCH_QUEUE_SERIAL); hitSem = dispatch_semaphore_create(0);
    NSString *mode = @(argv[1]);
    NSMutableArray *a = [NSMutableArray array]; for (int i = 2; i < argc; i++) [a addObject:@(atof(argv[i]))];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
      load(); load_frameworks();
      BOOL today = [mode hasPrefix:@"today"], axeIn = today || [mode hasPrefix:@"hybrid"];
      if (today) { start_axe_stream(); sleep(3); }
      else if (!attach_screen([mode isEqual:@"info"])) { fprintf(stderr, "no IOSurface display\n"); exit(3); }
      if ([mode isEqual:@"info"]) {
        printf("HID: %s\n", attach_hid() ? "ok" : "FAILED");
        sleep(1); printf("damage callbacks in 1s idle: %llu surfaceChanges=%llu\n", damageCount, surfaceChanges); detach_all(); exit(0);
      }
      if (!axeIn && !attach_hid()) exit(4);
      pid_t reader = today ? streamTask.processIdentifier : getpid();
      if ([mode hasSuffix:@"-tap"]) {
        int n = [a[0] intValue]; NSMutableArray *v = [NSMutableArray array];
        usage(today ? "axe-stream-video(tap)" : "probe(tap)", reader, ^{
          for (int i = 0; i < n; i++) {
            double x = [a[(i % 2) ? 3 : 1] doubleValue], y = [a[(i % 2) ? 4 : 2] doubleValue];
            wait_stable(0.6, 5);
            double ms = measure(^{
              if (axeIn) run_axe(@[@"tap", @"-x", @((int)x).stringValue, @"-y", @((int)y).stringValue]);
              else { hid_mouse(NSEventTypeLeftMouseDown, x, y); usleep(30000); hid_mouse(NSEventTypeLeftMouseUp, x, y); }
            }, 12);
            [v addObject:@(ms)]; printf("tap %d -> %.1f ms\n", i, ms);
            if (i % 10 == 9) load();
          }
        });
        stats(today ? "today-tap (axe tap + axe stream-video)" : axeIn ? "hybrid-tap (axe tap + IOSurface)" : "proto-tap (HID client + IOSurface)", v);
      } else if ([mode hasSuffix:@"-drag"]) {
        int k = [a[0] intValue]; double x = [a[1] doubleValue], y1 = [a[2] doubleValue], y2 = [a[3] doubleValue];
        NSMutableArray *first = [NSMutableArray array], *moves = [NSMutableArray array];
        usage(today ? "axe-stream-video(drag)" : "probe(drag)", reader, ^{
          for (int i = 0; i < k; i++) {
            double from = (i % 2) ? y2 : y1, to = (i % 2) ? y1 : y2;
            wait_stable(0.8, 6);
            if (axeIn) {
              [first addObject:@(measure(^{ run_axe(@[@"swipe", @"--start-x", @((int)x).stringValue, @"--start-y", @((int)from).stringValue, @"--end-x", @((int)x).stringValue, @"--end-y", @((int)to).stringValue, @"--duration", @"0.5"]); }, 12))];
            } else { // live drag: down, then a move every 17 ms; per move: time to the next changed frame
              hid_mouse(NSEventTypeLeftMouseDown, x, from); usleep(50000);
              int steps = 30;
              for (int s = 1; s <= steps; s++) {
                double y = from + (to - from) * s / steps;
                double ms = measure(^{ hid_mouse(NSEventTypeLeftMouseDragged, x, y); }, 0.5);
                [(s == 1 ? first : moves) addObject:@(ms)];
                usleep(17000);
              }
              usleep(300000); hid_mouse(NSEventTypeLeftMouseUp, x, to); // hold before release: no fling
            }
            printf("drag %d done\n", i);
          }
        });
        load();
        stats(axeIn ? (today ? "today-drag first frame after axe swipe" : "hybrid-drag first frame after axe swipe") : "proto-drag first move", first);
        if (!axeIn) stats("proto-drag per move (move event -> next changed frame)", moves);
      } else if ([mode hasSuffix:@"idle-usage"]) {
        usage(today ? "axe-stream-video(idle)" : "probe(idle)", reader, ^{ sleep([a[0] intValue]); });
      }
      if (streamTask) { [streamTask terminate]; [streamTask waitUntilExit]; }
      detach_all(); load(); exit(0);
    });
    dispatch_main();
  }
}
