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

// Environment switches (see the header comment for what each one does).
#define ATH_ENV_FIX_KEY_TIME "ATHENA_WINEMAC_FIX_KEY_TIME"
#define ATH_ENV_DEDUP_DISPLAYS "ATHENA_WINEMAC_DEDUP_DISPLAYS"
#define ATH_ENV_FAST_KEYS "ATHENA_WINEMAC_FAST_KEYS"
#define ATH_ENV_TEST_MODE "ATHENA_WINEMAC_TEST_MODE"

// The winemac.so Objective-C classes whose methods are swizzled.
#define ATH_APP_CONTROLLER_CLASS "WineApplicationController"
#define ATH_WINDOW_CLASS "WineWindow"

enum {
    // More online displays than this are not compared; the re-sync is then always forwarded.
    ATH_MAX_DISPLAYS = 32,
    // Log the first filtered re-sync, then one in every this many.
    ATH_SKIPPED_SYNC_LOG_INTERVAL = 50,
    // Log only this many forwarded re-syncs.
    ATH_FORWARDED_SYNC_LOG_LIMIT = 4,
    // The deferred arm thread polls for winemac.so's classes this often, for 5 seconds in all.
    ATH_CLASS_POLL_INTERVAL_USEC = 1000,
    ATH_CLASS_POLL_ATTEMPTS = 5000,
};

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

static bool ath_env_flag_enabled(const char *name, bool default_value) {
    const char *value = getenv(name);
    if (!value || !*value) return default_value;
    if (strcmp(value, "0") == 0 || strcasecmp(value, "false") == 0 ||
        strcasecmp(value, "off") == 0 || strcasecmp(value, "no") == 0) {
        return false;
    }
    return true;
}

// The instance method `selector_name` of `class_name`, or NULL while winemac.so has not
// registered that class yet.
static Method ath_instance_method(const char *class_name, const char *selector_name) {
    Class cls = objc_getClass(class_name);
    return cls ? class_getInstanceMethod(cls, sel_registerName(selector_name)) : NULL;
}

// Points `method` at `replacement`. The current implementation is saved to `*original` first,
// so the replacement can never run before it has an original to call.
static void ath_swizzle(Method method, IMP replacement, IMP *original) {
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
}

// ---------------------------------------------------------------------------
// 1. Monotonic keyboard event timestamps
// ---------------------------------------------------------------------------

typedef void (*post_key_imp_t)(id, SEL, uint16_t, BOOL, NSUInteger, id);
typedef double (*ticks_imp_t)(id, SEL, double);

static IMP g_orig_post_key = NULL;
static IMP g_orig_ticks_for_event_time = NULL;
// How many postKey:pressed:modifiers:event: calls are on this thread's stack.
static _Thread_local int g_post_key_depth = 0;
static atomic_uint_fast64_t g_clamped_key_events = 0;

static void ath_post_key(id self, SEL _cmd, uint16_t keyCode, BOOL pressed,
                         NSUInteger modifiers, id theEvent) {
    g_post_key_depth++;
    @try {
        ((post_key_imp_t)g_orig_post_key)(self, _cmd, keyCode, pressed, modifiers, theEvent);
    } @finally {
        g_post_key_depth--;
    }
}

static double ath_ticks_for_event_time(id self, SEL _cmd, double eventTime) {
    if (g_post_key_depth > 0) {
        uint64_t clamped_count =
            atomic_fetch_add_explicit(&g_clamped_key_events, 1, memory_order_relaxed) + 1;
        if (clamped_count == 1) {
            ath_log("monotonic key timestamps active (clamped first key event to server clock)");
        }
        return 0.0;
    }
    return ((ticks_imp_t)g_orig_ticks_for_event_time)(self, _cmd, eventTime);
}

// ---------------------------------------------------------------------------
// 2. No-op display re-sync / EDR storm filter (Recall PR #89 / @Seglats)
// ---------------------------------------------------------------------------

typedef void (*send_displays_changed_imp_t)(id, SEL, BOOL);

static IMP g_orig_send_displays_changed = NULL;
static os_unfair_lock g_display_lock = OS_UNFAIR_LOCK_INIT;
// What the display modes and work areas were when a re-sync was last forwarded to Wine.
static NSData *g_last_forwarded_display_modes = nil;
static NSData *g_last_forwarded_work_areas = nil;
static uint64_t g_skipped_display_syncs = 0;
static uint64_t g_forwarded_display_syncs = 0;

// One online display's mode. Snapshots are compared byte for byte, so every entry is zeroed
// before it is filled and `reserved` keeps the layout free of implicit padding.
struct ath_display_mode {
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

// One NSScreen's full frame and the part of it left once the menu bar and Dock are taken out.
struct ath_work_area {
    CGRect frame;
    CGRect visible_frame;
};

static NSData *ath_snapshot_display_modes(void) {
    uint32_t total = 0;
    if (CGGetOnlineDisplayList(0, NULL, &total) != kCGErrorSuccess || total > ATH_MAX_DISPLAYS) {
        return nil;
    }

    CGDirectDisplayID displays[ATH_MAX_DISPLAYS];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(ATH_MAX_DISPLAYS, displays, &count) != kCGErrorSuccess) {
        return nil;
    }

    NSMutableData *snapshot =
        [NSMutableData dataWithCapacity:count * sizeof(struct ath_display_mode)];
    for (uint32_t i = 0; i < count; i++) {
        struct ath_display_mode entry;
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
        [snapshot appendBytes:&entry length:sizeof(entry)];
    }
    return snapshot;
}

static NSData *ath_snapshot_work_areas(void) {
    Class screen_class = objc_getClass("NSScreen");
    if (!screen_class) return nil;

    NSArray *screens = [screen_class screens];
    if (!screens) return nil;

    NSMutableData *snapshot =
        [NSMutableData dataWithCapacity:screens.count * sizeof(struct ath_work_area)];
    for (id screen in screens) {
        struct ath_work_area entry;
        memset(&entry, 0, sizeof(entry));
        entry.frame = [(ATHNSScreenProxy *)screen frame];
        entry.visible_frame = [(ATHNSScreenProxy *)screen visibleFrame];
        [snapshot appendBytes:&entry length:sizeof(entry)];
    }
    return snapshot;
}

static void ath_send_displays_changed(id self, SEL _cmd, BOOL activating) {
    @autoreleasepool {
        NSData *display_modes = ath_snapshot_display_modes();
        NSData *work_areas = ath_snapshot_work_areas();

        bool unchanged = false;
        uint64_t skipped = 0;
        uint64_t forwarded = 0;

        os_unfair_lock_lock(&g_display_lock);
        if (display_modes && work_areas &&
            g_last_forwarded_display_modes && g_last_forwarded_work_areas &&
            [display_modes isEqualToData:g_last_forwarded_display_modes] &&
            [work_areas isEqualToData:g_last_forwarded_work_areas]) {
            unchanged = true;
            skipped = ++g_skipped_display_syncs;
        } else {
            g_last_forwarded_display_modes = display_modes ? [display_modes copy] : nil;
            g_last_forwarded_work_areas = work_areas ? [work_areas copy] : nil;
            forwarded = ++g_forwarded_display_syncs;
        }
        os_unfair_lock_unlock(&g_display_lock);

        if (unchanged) {
            if (skipped == 1 || (skipped % ATH_SKIPPED_SYNC_LOG_INTERVAL) == 0) {
                ath_log("filtered %llu redundant sendDisplaysChanged: call(s) (activating=%d)",
                        (unsigned long long)skipped, activating ? 1 : 0);
            }
            return;
        }

        if (forwarded <= ATH_FORWARDED_SYNC_LOG_LIMIT) {
            ath_log("forwarding sendDisplaysChanged: #%llu (activating=%d)",
                    (unsigned long long)forwarded, activating ? 1 : 0);
        }
        ((send_displays_changed_imp_t)g_orig_send_displays_changed)(self, _cmd, activating);
    }
}

// ---------------------------------------------------------------------------
// 3. Fast keys / AppKit update cycle toggle (Recall / @Seglats)
// ---------------------------------------------------------------------------

static void ath_configure_fast_keys(void) {
    if (!ath_env_flag_enabled(ATH_ENV_FAST_KEYS, false)) {
        return;
    }
    @autoreleasepool {
        [[NSUserDefaults standardUserDefaults]
            registerDefaults:@{@"NSApplicationUpdateCycleEnabled": @NO}];
        ath_log("registered NSApplicationUpdateCycleEnabled=NO (" ATH_ENV_FAST_KEYS "=1)");
    }
}

// ---------------------------------------------------------------------------
// Hook installation (exported for native arm64/x86_64 unit tests)
// ---------------------------------------------------------------------------

static os_unfair_lock g_arm_lock = OS_UNFAIR_LOCK_INIT;
static bool g_fast_keys_configured = false;
static bool g_key_time_armed = false;
static bool g_display_dedup_armed = false;
static atomic_bool g_deferred_arm_started = false;

// Arms every wanted hook whose winemac.so class is registered by now, and returns how many hook
// groups this call armed. Safe to call again: an armed group is left alone.
__attribute__((visibility("default")))
int athena_winemac_arm_current_runtime(void) {
    os_unfair_lock_lock(&g_arm_lock);

    if (!g_fast_keys_configured) {
        g_fast_keys_configured = true;
        ath_configure_fast_keys();
    }

    int newly_armed = 0;

    if (!g_key_time_armed && ath_env_flag_enabled(ATH_ENV_FIX_KEY_TIME, true)) {
        Method post_key_method =
            ath_instance_method(ATH_WINDOW_CLASS, "postKey:pressed:modifiers:event:");
        Method ticks_method = ath_instance_method(ATH_APP_CONTROLLER_CLASS, "ticksForEventTime:");

        // The two swizzles only work as a pair, so neither is installed without the other.
        if (post_key_method && ticks_method) {
            ath_swizzle(post_key_method, (IMP)ath_post_key, &g_orig_post_key);
            ath_swizzle(ticks_method, (IMP)ath_ticks_for_event_time, &g_orig_ticks_for_event_time);
            g_key_time_armed = true;
            newly_armed++;
            ath_log("armed monotonic key-event timestamp fix on " ATH_WINDOW_CLASS
                    "/" ATH_APP_CONTROLLER_CLASS);
        }
    }

    if (!g_display_dedup_armed && ath_env_flag_enabled(ATH_ENV_DEDUP_DISPLAYS, true)) {
        Method displays_changed_method =
            ath_instance_method(ATH_APP_CONTROLLER_CLASS, "sendDisplaysChanged:");

        if (displays_changed_method) {
            ath_swizzle(displays_changed_method, (IMP)ath_send_displays_changed,
                        &g_orig_send_displays_changed);
            g_display_dedup_armed = true;
            newly_armed++;
            ath_log("armed display re-sync / EDR storm filter on " ATH_APP_CONTROLLER_CLASS);
        }
    }

    os_unfair_lock_unlock(&g_arm_lock);
    return newly_armed;
}

static bool ath_all_wanted_hooks_armed(void) {
    os_unfair_lock_lock(&g_arm_lock);
    bool want_key_time = ath_env_flag_enabled(ATH_ENV_FIX_KEY_TIME, true);
    bool want_display_dedup = ath_env_flag_enabled(ATH_ENV_DEDUP_DISPLAYS, true);
    bool all_armed = (!want_key_time || g_key_time_armed) &&
                     (!want_display_dedup || g_display_dedup_armed);
    os_unfair_lock_unlock(&g_arm_lock);
    return all_armed;
}

// dyld's add-image callback (used by plugin-host's on_first_image) can run before libobjc's
// map_images registers winemac.so's Objective-C classes. A brief one-shot watcher waits for
// WineApplicationController / WineWindow to appear (typically < 1 ms as dlopen finishes) and
// arms the swizzles immediately.
static void *ath_deferred_arm_thread(void *arg) {
    (void)arg;
    for (int attempt = 0; attempt < ATH_CLASS_POLL_ATTEMPTS; attempt++) {
        if (objc_getClass(ATH_APP_CONTROLLER_CLASS) != Nil) {
            athena_winemac_arm_current_runtime();
            if (ath_all_wanted_hooks_armed()) {
                return NULL;
            }
        }
        usleep(ATH_CLASS_POLL_INTERVAL_USEC);
    }
    os_unfair_lock_lock(&g_arm_lock);
    bool key_armed = g_key_time_armed;
    bool disp_armed = g_display_dedup_armed;
    os_unfair_lock_unlock(&g_arm_lock);
    ath_log("timed out waiting for winemac.so Objective-C classes (key_armed=%d disp_armed=%d)",
            key_armed ? 1 : 0, disp_armed ? 1 : 0);
    return NULL;
}

static void ath_on_winemac_loaded(const struct mach_header_64 *mh, intptr_t slide,
                                  const char *path) {
    (void)mh;
    (void)slide;
    ath_log("winemac.so loaded (%s)", path ? path : "unknown");
    athena_winemac_arm_current_runtime();
    if (!ath_all_wanted_hooks_armed()) {
        bool already_started = false;
        if (atomic_compare_exchange_strong(&g_deferred_arm_started, &already_started, true)) {
            pthread_t thread;
            if (pthread_create(&thread, NULL, ath_deferred_arm_thread, NULL) == 0) {
                pthread_detach(thread);
            }
        }
    }
}

__attribute__((constructor))
static void athena_winemac_init(void) {
    // Allow unit tests to invoke athena_winemac_arm_current_runtime() directly without plugin-host.
    if (getenv(ATH_ENV_TEST_MODE)) {
        return;
    }

    g_api = np_plugin_api();
    if (!g_api) {
        fprintf(stderr, "%s: NotProton plugin-host.dylib not found; hooks inactive\n", TAG);
        return;
    }

    // on_first_image returns 1 on success (watch registered), 0 on failure.
    if (!g_api->on_first_image("winemac.so", NULL, ath_on_winemac_loaded)) {
        ath_log("failed to register on_first_image watch for winemac.so");
    }
}
