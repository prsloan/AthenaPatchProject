// Native unit test for runtime/winemac-hooks/athena-winemac.m.
// Verifies Objective-C runtime swizzling on both arm64 and x86_64 using mock WineWindow,
// WineApplicationController, and NSScreen classes (no Wine or AppKit required).
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <stdio.h>
#import <stdlib.h>

static const NSTimeInterval kEventTime = 42.5;
// What the hook returns for a key event, telling wineserver to stamp it from its own clock.
static const double kServerClockTicks = 0.0;
static const uint16_t kKeyCodeW = 13;

// The ticks the mock controller gives an event time that reaches it unclamped.
static double unclamped_ticks(NSTimeInterval eventTime) {
    return (eventTime + 100.0) * 1000.0;
}

static int g_forwarded_display_syncs = 0;
static CGRect g_mock_frame = {{0, 0}, {1512, 982}};
static CGRect g_mock_visible_frame = {{0, 0}, {1512, 945}};

@interface NSScreen : NSObject
+ (NSArray *)screens;
- (CGRect)frame;
- (CGRect)visibleFrame;
@end

@implementation NSScreen
+ (NSArray *)screens {
    static NSScreen *mainScreen = nil;
    if (!mainScreen) mainScreen = [[NSScreen alloc] init];
    return @[mainScreen];
}
- (CGRect)frame { return g_mock_frame; }
- (CGRect)visibleFrame { return g_mock_visible_frame; }
@end

@interface WineApplicationController : NSObject
+ (instancetype)sharedController;
- (double)ticksForEventTime:(NSTimeInterval)eventTime;
- (void)sendDisplaysChanged:(BOOL)activating;
@end

@implementation WineApplicationController
+ (instancetype)sharedController {
    static WineApplicationController *controller = nil;
    if (!controller) controller = [[WineApplicationController alloc] init];
    return controller;
}
- (double)ticksForEventTime:(NSTimeInterval)eventTime {
    return unclamped_ticks(eventTime);
}
- (void)sendDisplaysChanged:(BOOL)activating {
    (void)activating;
    g_forwarded_display_syncs++;
}
@end

@interface WineWindow : NSObject
@property (nonatomic) double lastKeyTicks;
- (void)postKey:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(NSUInteger)modifiers event:(id)theEvent;
@end

@implementation WineWindow
- (void)postKey:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(NSUInteger)modifiers event:(id)theEvent {
    (void)keyCode; (void)pressed; (void)modifiers; (void)theEvent;
    self.lastKeyTicks = [[WineApplicationController sharedController] ticksForEventTime:kEventTime];
}
@end

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", msg); \
        return 1; \
    } \
} while (0)

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: %s <path-to-athena-winemac.dylib>\n", argv[0]);
            return 2;
        }
        setenv("ATHENA_WINEMAC_TEST_MODE", "1", 1);
        setenv("ATHENA_WINEMAC_FAST_KEYS", "1", 1);

        void *hooksDylib = dlopen(argv[1], RTLD_NOW);
        CHECK(hooksDylib != NULL, dlerror());

        typedef int (*arm_fn_t)(void);
        arm_fn_t armHooks = (arm_fn_t)dlsym(hooksDylib, "athena_winemac_arm_current_runtime");
        CHECK(armHooks != NULL, "athena_winemac_arm_current_runtime symbol missing");

        int armedHookGroups = armHooks();
        CHECK(armedHookGroups == 2, "expected 2 hook groups armed");

        // 1. Key events get 0.0 (server clock), while mouse/direct calls keep real timestamp.
        WineApplicationController *controller = [WineApplicationController sharedController];
        WineWindow *window = [[WineWindow alloc] init];

        double mouseTicksBefore = [controller ticksForEventTime:kEventTime];
        CHECK(mouseTicksBefore == unclamped_ticks(kEventTime), "mouse ticksForEventTime should preserve hardware timestamp");

        [window postKey:kKeyCodeW pressed:YES modifiers:0 event:nil];
        CHECK(window.lastKeyTicks == kServerClockTicks, "key press ticksForEventTime must be clamped to 0.0");

        [window postKey:kKeyCodeW pressed:NO modifiers:0 event:nil];
        CHECK(window.lastKeyTicks == kServerClockTicks, "key release ticksForEventTime must be clamped to 0.0");

        double mouseTicksAfter = [controller ticksForEventTime:kEventTime];
        CHECK(mouseTicksAfter == unclamped_ticks(kEventTime), "mouse ticksForEventTime after key event must remain intact");

        // 2. Display sync filter: first call forwards, identical calls are skipped, real change forwards.
        [controller sendDisplaysChanged:NO];
        CHECK(g_forwarded_display_syncs == 1, "first sendDisplaysChanged must forward");

        [controller sendDisplaysChanged:NO];
        [controller sendDisplaysChanged:YES];
        CHECK(g_forwarded_display_syncs == 1, "unchanged sendDisplaysChanged calls must be filtered");

        g_mock_visible_frame = CGRectMake(0, 0, 1512, 920);
        [controller sendDisplaysChanged:NO];
        CHECK(g_forwarded_display_syncs == 2, "work-area change must forward sendDisplaysChanged");

        [controller sendDisplaysChanged:NO];
        CHECK(g_forwarded_display_syncs == 2, "subsequent unchanged call after change must be filtered");

        // 3. Fast keys default registration.
        NSNumber *updateCycleEnabled =
            [[NSUserDefaults standardUserDefaults] objectForKey:@"NSApplicationUpdateCycleEnabled"];
        CHECK(updateCycleEnabled != nil && ![updateCycleEnabled boolValue],
              "NSApplicationUpdateCycleEnabled should be registered NO");

        printf("PASS (%s): all winemac hook tests passed!\n",
#if defined(__aarch64__)
               "arm64"
#else
               "x86_64"
#endif
        );
        return 0;
    }
}
