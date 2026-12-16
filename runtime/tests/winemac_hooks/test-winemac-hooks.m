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

static int g_display_sync_calls = 0;
static CGRect g_mock_frame = {{0, 0}, {1512, 982}};
static CGRect g_mock_visible = {{0, 0}, {1512, 945}};

@interface NSScreen : NSObject
+ (NSArray *)screens;
- (CGRect)frame;
- (CGRect)visibleFrame;
@end

@implementation NSScreen
+ (NSArray *)screens {
    static NSScreen *s = nil;
    if (!s) s = [[NSScreen alloc] init];
    return @[s];
}
- (CGRect)frame { return g_mock_frame; }
- (CGRect)visibleFrame { return g_mock_visible; }
@end

@interface WineApplicationController : NSObject
+ (instancetype)sharedController;
- (double)ticksForEventTime:(NSTimeInterval)eventTime;
- (void)sendDisplaysChanged:(BOOL)activating;
@end

@implementation WineApplicationController
+ (instancetype)sharedController {
    static WineApplicationController *c = nil;
    if (!c) c = [[WineApplicationController alloc] init];
    return c;
}
- (double)ticksForEventTime:(NSTimeInterval)eventTime {
    return (eventTime + 100.0) * 1000.0;
}
- (void)sendDisplaysChanged:(BOOL)activating {
    (void)activating;
    g_display_sync_calls++;
}
@end

@interface WineWindow : NSObject
@property (nonatomic) double lastKeyTicks;
- (void)postKey:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(NSUInteger)modifiers event:(id)theEvent;
@end

@implementation WineWindow
- (void)postKey:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(NSUInteger)modifiers event:(id)theEvent {
    (void)keyCode; (void)pressed; (void)modifiers; (void)theEvent;
    self.lastKeyTicks = [[WineApplicationController sharedController] ticksForEventTime:42.5];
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

        void *h = dlopen(argv[1], RTLD_NOW);
        CHECK(h != NULL, dlerror());

        typedef int (*arm_fn_t)(void);
        arm_fn_t arm = (arm_fn_t)dlsym(h, "athena_winemac_arm_current_runtime");
        CHECK(arm != NULL, "athena_winemac_arm_current_runtime symbol missing");

        int hooked = arm();
        CHECK(hooked == 2, "expected 2 hook groups armed");

        // 1. Key events get 0.0 (server clock), while mouse/direct calls keep real timestamp.
        WineApplicationController *ctrl = [WineApplicationController sharedController];
        WineWindow *win = [[WineWindow alloc] init];

        double mouseBefore = [ctrl ticksForEventTime:42.5];
        CHECK(mouseBefore > 142000.0, "mouse ticksForEventTime should preserve hardware timestamp");

        [win postKey:13 pressed:YES modifiers:0 event:nil];
        CHECK(win.lastKeyTicks == 0.0, "key press ticksForEventTime must be clamped to 0.0");

        [win postKey:13 pressed:NO modifiers:0 event:nil];
        CHECK(win.lastKeyTicks == 0.0, "key release ticksForEventTime must be clamped to 0.0");

        double mouseAfter = [ctrl ticksForEventTime:42.5];
        CHECK(mouseAfter > 142000.0, "mouse ticksForEventTime after key event must remain intact");

        // 2. Display sync filter: first call forwards, identical calls are skipped, real change forwards.
        [ctrl sendDisplaysChanged:NO];
        CHECK(g_display_sync_calls == 1, "first sendDisplaysChanged must forward");

        [ctrl sendDisplaysChanged:NO];
        [ctrl sendDisplaysChanged:YES];
        CHECK(g_display_sync_calls == 1, "unchanged sendDisplaysChanged calls must be filtered");

        g_mock_visible = CGRectMake(0, 0, 1512, 920);
        [ctrl sendDisplaysChanged:NO];
        CHECK(g_display_sync_calls == 2, "work-area change must forward sendDisplaysChanged");

        [ctrl sendDisplaysChanged:NO];
        CHECK(g_display_sync_calls == 2, "subsequent unchanged call after change must be filtered");

        // 3. Fast keys default registration.
        NSNumber *cycle = [[NSUserDefaults standardUserDefaults] objectForKey:@"NSApplicationUpdateCycleEnabled"];
        CHECK(cycle != nil && ![cycle boolValue], "NSApplicationUpdateCycleEnabled should be registered NO");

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
