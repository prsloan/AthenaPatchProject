// Athena Patch -- Universal (arm64 + x86_64) NotProton plugin for Wine's winemac.so.
//
// Hooks Wine's Cocoa driver at runtime through NotProton's plugin-host.dylib using standard
// Objective-C runtime swizzling (no Wine binary rebuilds and no brittle byte offsets):
//
//   1. Monotonic keyboard event timestamps (ATHENA_WINEMAC_FIX_KEY_TIME, default 1):
//      Original Athena Patch fix. Wine's winemac.drv stamps key press/release events with
//      [NSEvent timestamp] (hardware time, 6-8 ms stale behind AppKit's display-synced event
//      loop), whereas wineserver stamps synthetic WM_KEYDOWN repeats with get_tick_count().
//      Releasing a held key within ~6-8 ms before a 500 ms / 70 ms repeat boundary yields
//      KEYUP.time < KEYDOWN_REPEAT.time, leaving keys stuck down in games that order input
//      by message timestamp (e.g. Overwatch). Returning 0 from ticksForEventTime: during
//      postKey:pressed:modifiers:event: makes wineserver stamp press, repeat, and release
//      from its single monotonic clock while leaving mouse event timestamps untouched.
//
//   2. No-op display re-sync / EDR storm filter (ATHENA_WINEMAC_DEDUP_DISPLAYS, default 1):
//      Adapted from AsherJN/recall (https://github.com/AsherJN/recall) PR #89 by @Seglats
//      and Josh (AsherJN). On MacBook Pro XDR displays, macOS fires
//      NSApplicationDidChangeScreenParametersNotification 10-20x/sec while EDR headroom
//      ramps, and Wine also re-syncs displays on every activation / Cmd-Tab return. Each
//      redundant sendDisplaysChanged: forces explorer.exe to rebuild display devices under
//      win32u's display lock (30-120 ms stalls on NtUserPeekMessage). Skipping redundant
//      calls when online display modes and NSScreen work areas are unchanged eliminates
//      those stalls across all CrossOver/NotProton titles.
//
//   3. AppKit display-synced event loop toggle (ATHENA_WINEMAC_FAST_KEYS, default 0):
//      Adapted from AsherJN/recall (@Seglats). Registers NSApplicationUpdateCycleEnabled = NO
//      before NSApplication initializes so key events are delivered as they arrive instead
//      of waiting for the next display refresh. Kept opt-in because high-polling-rate mice
//      (4000+ Hz) can increase main-thread CPU load in menus.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#include "../common/notproton_plugin.h"

#define TAG "athena-winemac"

// Proxy protocol for NSScreen so we never link AppKit statically (avoiding AppKit init in
// headless Wine helper processes) while still letting the compiler emit the exact platform
// ABI (objc_msgSend_stret on x86_64, objc_msgSend on arm64) for CGRect-returning selectors.
@interface ATHNSScreenProxy : NSObject
+ (NSArray *)screens;
- (CGRect)frame;
- (CGRect)visibleFrame;
@end

static const struct np_plugin_api *g_api = NULL;

static void ath_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void ath_log(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (g_api && g_api->log) {
        g_api->log(TAG, "%s", buf);
    } else {
        fprintf(stderr, "%s: %s\n", TAG, buf);
        fflush(stderr);
    }
}

static bool env_flag_enabled(const char *name, bool default_value) {
    const char *v = getenv(name);
    if (!v || !*v) return default_value;
    if (strcmp(v, "0") == 0 || strcasecmp(v, "false") == 0 || strcasecmp(v, "off") == 0 ||
        strcasecmp(v, "no") == 0) {
        return false;
    }
    return true;
}

// ---------------------------------------------------------------------------
// 1. Monotonic keyboard event timestamps
// ---------------------------------------------------------------------------

typedef void (*post_key_imp_t)(id, SEL, uint16_t, BOOL, NSUInteger, id);
typedef double (*ticks_imp_t)(id, SEL, double);

static post_key_imp_t g_orig_post_key = NULL;
static ticks_imp_t g_orig_ticks_for_event_time = NULL;
static _Thread_local int g_in_post_key = 0;
static atomic_uint_fast64_t g_clamped_key_events = 0;

static void ath_post_key(id self, SEL _cmd, uint16_t keyCode, BOOL pressed,
                         NSUInteger modifiers, id theEvent) {
    g_in_post_key++;
    g_orig_post_key(self, _cmd, keyCode, pressed, modifiers, theEvent);
    g_in_post_key--;
}

static double ath_ticks_for_event_time(id self, SEL _cmd, double eventTime) {
    if (g_in_post_key > 0) {
        uint64_t n = atomic_fetch_add_explicit(&g_clamped_key_events, 1, memory_order_relaxed) + 1;
        if (n == 1) {
            ath_log("monotonic key timestamps active (clamped first key event to server clock)");
        }
        return 0.0;
    }
    return g_orig_ticks_for_event_time(self, _cmd, eventTime);
}

// ---------------------------------------------------------------------------
// 2. No-op display re-sync / EDR storm filter (Recall PR #89 / @Seglats)
// ---------------------------------------------------------------------------

typedef void (*send_displays_changed_imp_t)(id, SEL, BOOL);

static send_displays_changed_imp_t g_orig_send_displays_changed = NULL;
static os_unfair_lock g_display_lock = OS_UNFAIR_LOCK_INIT;
static NSData *g_synced_displays = nil;
static NSData *g_synced_work_areas = nil;
static uint64_t g_skipped_display_syncs = 0;
static uint64_t g_forwarded_display_syncs = 0;

struct ath_display_entry {
    CGDirectDisplayID display;
    CGDirectDisplayID mirrors;
    CGRect bounds;
    size_t width;
    size_t height;
    size_t pixel_width;
    size_t pixel_height;
    double refresh;
    uint32_t flags;
    uint32_t reserved;
};

static NSData *ath_display_configuration(void) {
    CGDirectDisplayID displays[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, displays, &count) != kCGErrorSuccess) {
        return nil;
    }

    NSMutableData *data = [NSMutableData dataWithCapacity:count * sizeof(struct ath_display_entry)];
    for (uint32_t i = 0; i < count; i++) {
        struct ath_display_entry entry;
        memset(&entry, 0, sizeof(entry));
        entry.display = displays[i];
        entry.mirrors = CGDisplayMirrorsDisplay(displays[i]);
        entry.bounds = CGDisplayBounds(displays[i]);

        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displays[i]);
        if (mode) {
            entry.width = CGDisplayModeGetWidth(mode);
            entry.height = CGDisplayModeGetHeight(mode);
            entry.pixel_width = CGDisplayModeGetPixelWidth(mode);
            entry.pixel_height = CGDisplayModeGetPixelHeight(mode);
            entry.refresh = CGDisplayModeGetRefreshRate(mode);
            entry.flags = CGDisplayModeGetIOFlags(mode);
            CGDisplayModeRelease(mode);
        }
        [data appendBytes:&entry length:sizeof(entry)];
    }
    return data;
}

static NSData *ath_work_areas(void) {
    Class screen_cls = objc_getClass("NSScreen");
    if (!screen_cls) return nil;

    NSArray *screens = [(Class)screen_cls screens];
    if (!screens) return nil;

    NSMutableData *data = [NSMutableData dataWithCapacity:screens.count * 2 * sizeof(CGRect)];
    for (id screen in screens) {
        CGRect rects[2];
        memset(rects, 0, sizeof(rects));
        rects[0] = [(ATHNSScreenProxy *)screen frame];
        rects[1] = [(ATHNSScreenProxy *)screen visibleFrame];
        [data appendBytes:rects length:sizeof(rects)];
    }
    return data;
}

static void ath_send_displays_changed(id self, SEL _cmd, BOOL activating) {
    @autoreleasepool {
        NSData *displays = ath_display_configuration();
        NSData *work = ath_work_areas();

        bool unchanged = false;
        uint64_t skipped = 0;
        uint64_t forwarded = 0;

        os_unfair_lock_lock(&g_display_lock);
        if (displays && work &&
            g_synced_displays && g_synced_work_areas &&
            [displays isEqualToData:g_synced_displays] &&
            [work isEqualToData:g_synced_work_areas]) {
            unchanged = true;
            skipped = ++g_skipped_display_syncs;
        } else {
            if (displays) g_synced_displays = [displays copy];
            if (work) g_synced_work_areas = [work copy];
            forwarded = ++g_forwarded_display_syncs;
        }
        os_unfair_lock_unlock(&g_display_lock);

        if (unchanged) {
            if (skipped == 1 || (skipped % 50) == 0) {
                ath_log("filtered %llu redundant sendDisplaysChanged: call(s) (activating=%d)",
                        (unsigned long long)skipped, activating ? 1 : 0);
            }
            return;
        }

        if (forwarded <= 4) {
            ath_log("forwarding sendDisplaysChanged: #%llu (activating=%d)",
                    (unsigned long long)forwarded, activating ? 1 : 0);
        }
        g_orig_send_displays_changed(self, _cmd, activating);
    }
}

// ---------------------------------------------------------------------------
// 3. Fast keys / AppKit update cycle toggle (Recall / @Seglats)
// ---------------------------------------------------------------------------

static void ath_configure_fast_keys(void) {
    if (!env_flag_enabled("ATHENA_WINEMAC_FAST_KEYS", false)) {
        return;
    }
    @autoreleasepool {
        [[NSUserDefaults standardUserDefaults]
            registerDefaults:@{@"NSApplicationUpdateCycleEnabled": @NO}];
        ath_log("registered NSApplicationUpdateCycleEnabled=NO (ATHENA_WINEMAC_FAST_KEYS=1)");
    }
}

// ---------------------------------------------------------------------------
// Hook installation (exported for native arm64/x86_64 unit tests)
// ---------------------------------------------------------------------------

static os_unfair_lock g_arm_lock = OS_UNFAIR_LOCK_INIT;
static bool g_fast_keys_done = false;
static bool g_key_time_armed = false;
static bool g_display_dedup_armed = false;
static atomic_bool g_watcher_started = false;

__attribute__((visibility("default")))
int athena_winemac_arm_current_runtime(void) {
    os_unfair_lock_lock(&g_arm_lock);

    if (!g_fast_keys_done) {
        g_fast_keys_done = true;
        ath_configure_fast_keys();
    }

    int hooked = 0;

    if (!g_key_time_armed && env_flag_enabled("ATHENA_WINEMAC_FIX_KEY_TIME", true)) {
        Class win_cls = objc_getClass("WineWindow");
        Class app_cls = objc_getClass("WineApplicationController");
        Method m_post = win_cls ? class_getInstanceMethod(
            win_cls, sel_registerName("postKey:pressed:modifiers:event:")) : NULL;
        Method m_ticks = app_cls ? class_getInstanceMethod(
            app_cls, sel_registerName("ticksForEventTime:")) : NULL;

        if (m_post && m_ticks) {
            g_orig_post_key = (post_key_imp_t)method_getImplementation(m_post);
            g_orig_ticks_for_event_time = (ticks_imp_t)method_getImplementation(m_ticks);
            method_setImplementation(m_post, (IMP)ath_post_key);
            method_setImplementation(m_ticks, (IMP)ath_ticks_for_event_time);
            g_key_time_armed = true;
            hooked++;
            ath_log("armed monotonic key-event timestamp fix on WineWindow/WineApplicationController");
        }
    }

    if (!g_display_dedup_armed && env_flag_enabled("ATHENA_WINEMAC_DEDUP_DISPLAYS", true)) {
        Class app_cls = objc_getClass("WineApplicationController");
        Method m_disp = app_cls ? class_getInstanceMethod(
            app_cls, sel_registerName("sendDisplaysChanged:")) : NULL;

        if (m_disp) {
            g_orig_send_displays_changed = (send_displays_changed_imp_t)method_getImplementation(m_disp);
            method_setImplementation(m_disp, (IMP)ath_send_displays_changed);
            g_display_dedup_armed = true;
            hooked++;
            ath_log("armed display re-sync / EDR storm filter on WineApplicationController");
        }
    }

    os_unfair_lock_unlock(&g_arm_lock);
    return hooked;
}

static bool all_wanted_hooks_armed(void) {
    os_unfair_lock_lock(&g_arm_lock);
    bool want_key = env_flag_enabled("ATHENA_WINEMAC_FIX_KEY_TIME", true);
    bool want_disp = env_flag_enabled("ATHENA_WINEMAC_DEDUP_DISPLAYS", true);
    bool done = (!want_key || g_key_time_armed) && (!want_disp || g_display_dedup_armed);
    os_unfair_lock_unlock(&g_arm_lock);
    return done;
}

// dyld's add-image callback (used by plugin-host's on_first_image) can run before libobjc's
// map_images registers winemac.so's Objective-C classes. A brief one-shot watcher waits for
// WineApplicationController / WineWindow to appear (typically < 1 ms as dlopen finishes) and
// arms the swizzles immediately.
static void *ath_deferred_arm_thread(void *arg) {
    (void)arg;
    for (int i = 0; i < 5000; i++) {
        if (objc_getClass("WineApplicationController") != Nil) {
            athena_winemac_arm_current_runtime();
            if (all_wanted_hooks_armed()) {
                return NULL;
            }
        }
        usleep(1000);
    }
    ath_log("timed out waiting for winemac.so Objective-C classes (key_armed=%d disp_armed=%d)",
            g_key_time_armed ? 1 : 0, g_display_dedup_armed ? 1 : 0);
    return NULL;
}

static void on_winemac_loaded(const struct mach_header_64 *mh, intptr_t slide, const char *path) {
    (void)mh;
    (void)slide;
    ath_log("winemac.so loaded (%s)", path ? path : "unknown");
    athena_winemac_arm_current_runtime();
    if (!all_wanted_hooks_armed()) {
        bool expected = false;
        if (atomic_compare_exchange_strong(&g_watcher_started, &expected, true)) {
            pthread_t tid;
            if (pthread_create(&tid, NULL, ath_deferred_arm_thread, NULL) == 0) {
                pthread_detach(tid);
            }
        }
    }
}

__attribute__((constructor))
static void athena_winemac_init(void) {
    // Allow unit tests to invoke athena_winemac_arm_current_runtime() directly without plugin-host.
    if (getenv("ATHENA_WINEMAC_TEST_MODE")) {
        return;
    }

    g_api = np_plugin_api();
    if (!g_api) {
        fprintf(stderr, "%s: NotProton plugin-host.dylib not found; hooks inactive\n", TAG);
        return;
    }

    // on_first_image returns 1 on success (watch registered), 0 on failure.
    if (!g_api->on_first_image("winemac.so", NULL, on_winemac_loaded)) {
        ath_log("failed to register on_first_image watch for winemac.so");
    }
}
