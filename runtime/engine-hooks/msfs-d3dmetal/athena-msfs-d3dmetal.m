// Athena Patch -- Lazy D3DMetal 4 runtime fixes for Microsoft Flight Simulator 2024 (AppID 2537590).
//
// Armed inside athena-engine.dylib only for AppID 2537590, and performs ZERO Metal or Objective-C
// initialization in the dyld constructor. Waits for D3DMetal.framework to load via NotProton's
// plugin-host API, so steam.exe, Wine helper processes, and vkd3d-proton + MoltenVK sessions are
// completely untouched.
//
// Fixes applied when D3DMetal.framework loads:
//   1. BC -> uncompressed texture view aliasing (ATHENA_MSFS_D3DM_BC_ALIAS, default 1):
//      D3DMetal 4.0b4's validateCastableFormats accepts BC1 -> R16G16B16A16_UINT (8B == 8B) even
//      though Metal rejects BC1_RGBA -> RGBA16Uint texture views with a fatal assertion on "Start
//      flight" (NetBingObj). Replaces those views with zero-copy MTLHeap placement aliasing at the
//      exact same heapOffset (128x128 BC1_RGBA -> 32x32 RGBA16Uint, identical 8192B / 128B align).
//   2. Cross-queue shared 4K video texture sync (ATHENA_MSFS_D3DM_VIDEO_SYNC, default 1):
//      MSFS 2024's Media Foundation video player (D3D11) blits 3840x2160 BGRA8 frames at 60 fps
//      into a single-buffered shareable AGX lossless-compressed texture while D3D12 reads its
//      shared handle concurrently on MTL4CommandQueue, tearing compression metadata into flickering
//      pink squares. Strictly orders D3D11 shared-video writer commits against D3D12 commits with
//      a single GPU-to-GPU MTLSharedEvent, auto-disabling 1.5s after the last 4K shared-video blit
//      (zero overhead once in-sim).
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import <unistd.h>

#include "../../common/notproton_plugin.h"

#define TAG "athena-msfs-d3dm"

#define ENV_BC_ALIAS "ATHENA_MSFS_D3DM_BC_ALIAS"
#define ENV_VIDEO_SYNC "ATHENA_MSFS_D3DM_VIDEO_SYNC"
#define ENV_FORCE_ARM "ATHENA_MSFS_D3DM_FORCE_ARM"

static const struct np_plugin_api *g_api = NULL;
static _Atomic bool g_armed = false;
static _Atomic uint32_t g_bc_view_hits = 0;

static bool g_bc_alias_enabled = true;
static bool g_video_sync_enabled = true;
static bool g_mtl3_mode = false;

static IMP g_orig_newViewFull = NULL;
static IMP g_orig_copyTexToTex = NULL;
static IMP g_orig_cb_commit = NULL;
static IMP g_orig_mtl4_commit_opts = NULL;
static IMP g_orig_mtl4_commit = NULL;

// Cross-queue D3D11 -> D3D12 shared 4K video texture synchronization state.
static os_unfair_lock g_vid_sync_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLSharedEvent> g_vid_event = nil;
static uint64_t g_vid_seq = 0;
static _Atomic uint64_t g_last_vid_copy_ns = 0;
static _Atomic uintptr_t g_vid_writer_queue = 0;
static _Atomic uint32_t g_sync_writer_commits = 0;
static _Atomic uint32_t g_sync_reader_commits = 0;
static void *g_writer_cbs[64];
static uint32_t g_writer_cb_count = 0;

static void d3dm_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void d3dm_log(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (g_api && g_api->log) {
        g_api->log(TAG, "%s", buf);
    } else {
        fprintf(stderr, "[%s] %s\n", TAG, buf);
        fflush(stderr);
    }
}

static bool env_flag_enabled(const char *name, bool default_value) {
    const char *v = getenv(name);
    if (!v || !*v) return default_value;
    if (strcmp(v, "0") == 0 || strcasecmp(v, "false") == 0 ||
        strcasecmp(v, "off") == 0 || strcasecmp(v, "no") == 0) {
        return false;
    }
    return true;
}

static bool is_bc_mtl_format(MTLPixelFormat fmt) {
    return (fmt >= 130 && fmt <= 153);
}

static id<MTLTexture> make_aliased_uncompressed_texture(
    id<MTLTexture> src,
    MTLPixelFormat viewFmt,
    MTLTextureType viewType,
    NSRange levels,
    NSRange slices
) {
    NSUInteger baseLevel = levels.location < src.mipmapLevelCount ? levels.location : 0;
    NSUInteger mipCount = levels.length > 0 ? levels.length : 1;
    if (baseLevel + mipCount > src.mipmapLevelCount) {
        mipCount = src.mipmapLevelCount > baseLevel ? (src.mipmapLevelCount - baseLevel) : 1;
    }

    NSUInteger levelW = src.width >> baseLevel;
    NSUInteger levelH = src.height >> baseLevel;
    if (levelW < 1) levelW = 1;
    if (levelH < 1) levelH = 1;

    NSUInteger blockW = (levelW + 3) / 4;
    NSUInteger blockH = (levelH + 3) / 4;
    if (blockW < 1) blockW = 1;
    if (blockH < 1) blockH = 1;

    NSUInteger maxDim = blockW > blockH ? blockW : blockH;
    NSUInteger maxValidMips = 1;
    while ((maxDim >> maxValidMips) > 0) maxValidMips++;
    if (mipCount > maxValidMips) mipCount = maxValidMips;

    MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
    td.textureType = (viewType == MTLTextureType2D || viewType == MTLTextureType2DArray ||
                      viewType == MTLTextureTypeCube || viewType == MTLTextureTypeCubeArray)
                         ? viewType
                         : MTLTextureType2D;
    td.pixelFormat = viewFmt;
    td.width = blockW;
    td.height = blockH;
    td.depth = 1;
    td.mipmapLevelCount = mipCount;
    if (td.textureType == MTLTextureType2DArray || td.textureType == MTLTextureTypeCubeArray) {
        NSUInteger sliceLen = slices.length > 0 ? slices.length : 1;
        if (td.textureType == MTLTextureTypeCubeArray) {
            sliceLen = (sliceLen + 5) / 6;
            if (sliceLen < 1) sliceLen = 1;
        }
        td.arrayLength = sliceLen;
    } else {
        td.arrayLength = 1;
    }
    td.storageMode = src.storageMode;
    td.hazardTrackingMode = src.hazardTrackingMode;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;

    id<MTLTexture> out = nil;
    const char *how = "device";

    id<MTLHeap> heap = src.heap;
    if (heap && heap.type == MTLHeapTypePlacement && baseLevel == 0 && mipCount == src.mipmapLevelCount) {
        out = [heap newTextureWithDescriptor:td offset:src.heapOffset];
        if (out) how = "heap-alias";
    }
    if (!out) {
        out = [src.device newTextureWithDescriptor:td];
    }
    [td release];

    uint32_t hit = atomic_fetch_add(&g_bc_view_hits, 1) + 1;
    if (hit <= 10 || (hit % 100) == 0) {
        d3dm_log(
            "BC->UNCOMPRESSED #%u (%s): src(fmt=%lu %lux%lu mips=%lu heap=%p+0x%lx) -> dst(%p fmt=%lu %lux%lu mips=%lu)",
            hit, how,
            (unsigned long)src.pixelFormat, (unsigned long)src.width, (unsigned long)src.height,
            (unsigned long)src.mipmapLevelCount, (void *)heap, (unsigned long)src.heapOffset,
            (void *)out, (unsigned long)viewFmt, (unsigned long)blockW, (unsigned long)blockH,
            (unsigned long)mipCount
        );
    }
    return out; // +1 retained
}

static id swizzled_newViewFull(
    id self, SEL _cmd,
    MTLPixelFormat viewFmt, MTLTextureType viewType, NSRange levels, NSRange slices, MTLTextureSwizzleChannels swizzle
) {
    id<MTLTexture> src = (id<MTLTexture>)self;
    if (g_bc_alias_enabled && is_bc_mtl_format(src.pixelFormat) && !is_bc_mtl_format(viewFmt)) {
        return make_aliased_uncompressed_texture(src, viewFmt, viewType, levels, slices);
    }
    return ((id (*)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange, MTLTextureSwizzleChannels))g_orig_newViewFull)(
        self, _cmd, viewFmt, viewType, levels, slices, swizzle
    );
}

static void mark_video_writer_cb(id cb) {
    if (!cb) return;
    os_unfair_lock_lock(&g_vid_sync_lock);
    bool exists = false;
    for (uint32_t i = 0; i < g_writer_cb_count; i++) {
        if (g_writer_cbs[i] == (void *)cb) { exists = true; break; }
    }
    if (!exists && g_writer_cb_count < 64) {
        g_writer_cbs[g_writer_cb_count++] = (void *)cb;
    }
    os_unfair_lock_unlock(&g_vid_sync_lock);
    atomic_store(&g_last_vid_copy_ns, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
}

static bool take_video_writer_cb(id cb) {
    if (!cb) return false;
    bool found = false;
    os_unfair_lock_lock(&g_vid_sync_lock);
    for (uint32_t i = 0; i < g_writer_cb_count; i++) {
        if (g_writer_cbs[i] == (void *)cb) {
            g_writer_cbs[i] = g_writer_cbs[--g_writer_cb_count];
            found = true;
            break;
        }
    }
    os_unfair_lock_unlock(&g_vid_sync_lock);
    return found;
}

static void swizzled_copyTexToTex(
    id self, SEL _cmd,
    id<MTLTexture> src, NSUInteger srcSlice, NSUInteger srcLevel, MTLOrigin srcOrigin, MTLSize srcSize,
    id<MTLTexture> dst, NSUInteger dstSlice, NSUInteger dstLevel, MTLOrigin dstOrigin
) {
    if (g_video_sync_enabled && src && dst &&
        src.pixelFormat == MTLPixelFormatBGRA8Unorm &&
        srcSize.width >= 1920 && srcSize.height >= 1080 &&
        dst.isShareable) {
        SEL cbSel = sel_registerName("commandBuffer");
        if ([self respondsToSelector:cbSel]) {
            id cb = ((id (*)(id, SEL))objc_msgSend)(self, cbSel);
            if (cb) {
                atomic_store(&g_vid_writer_queue, (uintptr_t)((id<MTLCommandBuffer>)cb).commandQueue);
                mark_video_writer_cb(cb);
            }
        }
    }
    ((void (*)(id, SEL, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id<MTLTexture>, NSUInteger, NSUInteger, MTLOrigin))g_orig_copyTexToTex)(
        self, _cmd, src, srcSlice, srcLevel, srcOrigin, srcSize, dst, dstSlice, dstLevel, dstOrigin
    );
}

static void swizzled_cb_commit(id self, SEL _cmd) {
    if (g_video_sync_enabled && g_vid_event) {
        if (take_video_writer_cb(self)) {
            id<MTLCommandBuffer> cb = (id<MTLCommandBuffer>)self;
            MTLCommandBufferStatus st = cb.status;
            uint64_t wait_val = 0;
            uint64_t sig_val = 0;
            bool used_pre = false;

            os_unfair_lock_lock(&g_vid_sync_lock);
            wait_val = g_vid_seq;
            if (st == MTLCommandBufferStatusNotEnqueued) {
                if (wait_val > 0) {
                    id<MTLCommandBuffer> pre = [cb.commandQueue commandBufferWithUnretainedReferences];
                    if (pre) {
                        [pre encodeWaitForEvent:g_vid_event value:wait_val];
                        ((void (*)(id, SEL))g_orig_cb_commit)(pre, @selector(commit));
                        used_pre = true;
                    }
                }
                sig_val = ++g_vid_seq;
                [cb encodeSignalEvent:g_vid_event value:sig_val];
                ((void (*)(id, SEL))g_orig_cb_commit)(self, _cmd);
                os_unfair_lock_unlock(&g_vid_sync_lock);
            } else {
                os_unfair_lock_unlock(&g_vid_sync_lock);
                if (wait_val > 0) {
                    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 50000000ULL;
                    while (g_vid_event.signaledValue < wait_val &&
                           clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < deadline) {
                        usleep(100);
                    }
                }
                os_unfair_lock_lock(&g_vid_sync_lock);
                sig_val = ++g_vid_seq;
                [cb encodeSignalEvent:g_vid_event value:sig_val];
                ((void (*)(id, SEL))g_orig_cb_commit)(self, _cmd);
                os_unfair_lock_unlock(&g_vid_sync_lock);
            }

            uint32_t wc = atomic_fetch_add(&g_sync_writer_commits, 1) + 1;
            if (wc <= 3) {
                d3dm_log("VID_SYNC writer #%u: cb=%p status=%lu pre=%d wait=%llu sig=%llu",
                         wc, (void *)cb, (unsigned long)st, (int)used_pre,
                         (unsigned long long)wait_val, (unsigned long long)sig_val);
            }
            return;
        }

        // Metal 3 fallback (ONLY when D3DM_MTL4=0): on Metal 4, non-writer Metal 3 CBs belong to
        // overlay_shim's present_composited bridge (which waits on MTL4), so never serialize them!
        uint64_t last_ns = g_mtl3_mode ? atomic_load(&g_last_vid_copy_ns) : 0;
        uintptr_t wq = atomic_load(&g_vid_writer_queue);
        if (last_ns != 0 && wq != 0) {
            id<MTLCommandBuffer> cb = (id<MTLCommandBuffer>)self;
            if ((uintptr_t)cb.commandQueue != wq &&
                clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - last_ns <= 1500000000ULL) {
                MTLCommandBufferStatus st = cb.status;
                os_unfair_lock_lock(&g_vid_sync_lock);
                uint64_t wait_val = g_vid_seq;
                if (st == MTLCommandBufferStatusNotEnqueued && wait_val > 0) {
                    id<MTLCommandBuffer> pre = [cb.commandQueue commandBufferWithUnretainedReferences];
                    if (pre) {
                        [pre encodeWaitForEvent:g_vid_event value:wait_val];
                        ((void (*)(id, SEL))g_orig_cb_commit)(pre, @selector(commit));
                    }
                }
                uint64_t sig_val = ++g_vid_seq;
                [cb encodeSignalEvent:g_vid_event value:sig_val];
                ((void (*)(id, SEL))g_orig_cb_commit)(self, _cmd);
                os_unfair_lock_unlock(&g_vid_sync_lock);

                uint32_t rc = atomic_fetch_add(&g_sync_reader_commits, 1) + 1;
                if (rc <= 3) {
                    d3dm_log("VID_SYNC reader(mtl3) #%u: cb=%p wait=%llu sig=%llu",
                             rc, (void *)cb, (unsigned long long)wait_val, (unsigned long long)sig_val);
                }
                return;
            }
        }
    }
    ((void (*)(id, SEL))g_orig_cb_commit)(self, _cmd);
}

static void swizzled_mtl4_commit_opts(id self, SEL _cmd, id *cbs, NSUInteger count, id opts) {
    uint64_t last_ns = atomic_load(&g_last_vid_copy_ns);
    if (g_video_sync_enabled && g_vid_event && last_ns != 0) {
        uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now_ns - last_ns <= 1500000000ULL) {
            os_unfair_lock_lock(&g_vid_sync_lock);
            uint64_t wait_val = g_vid_seq;
            if (wait_val > 0) {
                ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(
                    self, sel_registerName("waitForEvent:value:"), g_vid_event, wait_val
                );
            }
            ((void (*)(id, SEL, id *, NSUInteger, id))g_orig_mtl4_commit_opts)(self, _cmd, cbs, count, opts);
            uint64_t sig_val = ++g_vid_seq;
            ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(
                self, sel_registerName("signalEvent:value:"), g_vid_event, sig_val
            );
            os_unfair_lock_unlock(&g_vid_sync_lock);

            uint32_t rc = atomic_fetch_add(&g_sync_reader_commits, 1) + 1;
            if (rc <= 3) {
                d3dm_log("VID_SYNC reader(mtl4-opts) #%u: q4=%p count=%lu wait=%llu sig=%llu",
                         rc, (void *)self, (unsigned long)count,
                         (unsigned long long)wait_val, (unsigned long long)sig_val);
            }
            return;
        }
    }
    ((void (*)(id, SEL, id *, NSUInteger, id))g_orig_mtl4_commit_opts)(self, _cmd, cbs, count, opts);
}

static void swizzled_mtl4_commit(id self, SEL _cmd, id *cbs, NSUInteger count) {
    uint64_t last_ns = atomic_load(&g_last_vid_copy_ns);
    if (g_video_sync_enabled && g_vid_event && last_ns != 0) {
        uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now_ns - last_ns <= 1500000000ULL) {
            os_unfair_lock_lock(&g_vid_sync_lock);
            uint64_t wait_val = g_vid_seq;
            if (wait_val > 0) {
                ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(
                    self, sel_registerName("waitForEvent:value:"), g_vid_event, wait_val
                );
            }
            ((void (*)(id, SEL, id *, NSUInteger))g_orig_mtl4_commit)(self, _cmd, cbs, count);
            uint64_t sig_val = ++g_vid_seq;
            ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(
                self, sel_registerName("signalEvent:value:"), g_vid_event, sig_val
            );
            os_unfair_lock_unlock(&g_vid_sync_lock);

            uint32_t rc = atomic_fetch_add(&g_sync_reader_commits, 1) + 1;
            if (rc <= 3) {
                d3dm_log("VID_SYNC reader(mtl4) #%u: q4=%p count=%lu wait=%llu sig=%llu",
                         rc, (void *)self, (unsigned long)count,
                         (unsigned long long)wait_val, (unsigned long long)sig_val);
            }
            return;
        }
    }
    ((void (*)(id, SEL, id *, NSUInteger))g_orig_mtl4_commit)(self, _cmd, cbs, count);
}

static void arm_d3dmetal_swizzles(void) {
    bool expected = false;
    if (!atomic_compare_exchange_strong(&g_armed, &expected, true)) return;

    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            d3dm_log("WARNING: MTLCreateSystemDefaultDevice returned nil");
            return;
        }

        bool ok_bc = false, ok_tt = false, ok_cb = false, ok_q4_opts = false, ok_q4 = false;

        if (g_bc_alias_enabled) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:4
                                                                                         height:4
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
            if (tex) {
                Class tcls = object_getClass(tex);
                Method m = class_getInstanceMethod(
                    tcls,
                    @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:)
                );
                if (m) {
                    g_orig_newViewFull = method_setImplementation(m, (IMP)swizzled_newViewFull);
                    ok_bc = (g_orig_newViewFull != NULL);
                }
                [tex release];
            }
        }

        if (g_video_sync_enabled) {
            g_vid_event = [dev newSharedEvent]; // intentionally retained for process lifetime
            id<MTLCommandQueue> q = [dev newCommandQueue];
            if (q) {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                if (cb) {
                    Class cbcls = object_getClass(cb);
                    Method mc = class_getInstanceMethod(cbcls, @selector(commit));
                    if (mc) {
                        g_orig_cb_commit = method_setImplementation(mc, (IMP)swizzled_cb_commit);
                        ok_cb = (g_orig_cb_commit != NULL);
                    }
                    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
                    if (blit) {
                        Class bcls = object_getClass(blit);
                        Method mt = class_getInstanceMethod(
                            bcls,
                            @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:)
                        );
                        if (mt) {
                            g_orig_copyTexToTex = method_setImplementation(mt, (IMP)swizzled_copyTexToTex);
                            ok_tt = (g_orig_copyTexToTex != NULL);
                        }
                        [blit endEncoding];
                    }
                }
                [q release];
            }

            SEL q4Sel = sel_registerName("newMTL4CommandQueue");
            if ([dev respondsToSelector:q4Sel]) {
                id q4 = ((id (*)(id, SEL))objc_msgSend)(dev, q4Sel);
                if (q4) {
                    Class q4cls = object_getClass(q4);
                    Method m4o = class_getInstanceMethod(q4cls, sel_registerName("commit:count:options:"));
                    if (m4o) {
                        g_orig_mtl4_commit_opts = method_setImplementation(m4o, (IMP)swizzled_mtl4_commit_opts);
                        ok_q4_opts = (g_orig_mtl4_commit_opts != NULL);
                    }
                    Method m4 = class_getInstanceMethod(q4cls, sel_registerName("commit:count:"));
                    if (m4) {
                        g_orig_mtl4_commit = method_setImplementation(m4, (IMP)swizzled_mtl4_commit);
                        ok_q4 = (g_orig_mtl4_commit != NULL);
                    }
                    [q4 release];
                }
            }
        }

        d3dm_log("armed on %s: bcAlias=%d copyTex=%d cbCommit=%d q4CommitOpts=%d q4Commit=%d mtl3=%d",
                 dev.name ? dev.name.UTF8String : "?",
                 (int)ok_bc, (int)ok_tt, (int)ok_cb, (int)ok_q4_opts, (int)ok_q4, (int)g_mtl3_mode);
        [dev release];
    }
}

static void on_d3dmetal_image(const struct mach_header_64 *mh, intptr_t slide, const char *path) {
    (void)mh;
    (void)slide;
    d3dm_log("D3DMetal loaded (%s) — arming lazy MSFS 2024 fixes (bc_alias=%d video_sync=%d)",
             path ? path : "?", (int)g_bc_alias_enabled, (int)g_video_sync_enabled);
    arm_d3dmetal_swizzles();
}

void athena_msfs_d3dmetal_start(void) {
    g_bc_alias_enabled = env_flag_enabled(ENV_BC_ALIAS, true);
    g_video_sync_enabled = env_flag_enabled(ENV_VIDEO_SYNC, true);
    const char *m4 = getenv("D3DM_MTL4");
    g_mtl3_mode = (m4 && strcmp(m4, "0") == 0);

    if (!g_bc_alias_enabled && !g_video_sync_enabled) return;

    g_api = np_plugin_api();
    if (env_flag_enabled(ENV_FORCE_ARM, false)) {
        arm_d3dmetal_swizzles();
        return;
    }
    if (g_api && g_api->on_first_image) {
        g_api->on_first_image("D3DMetal", "D3DMetal.framework", on_d3dmetal_image);
    }
}
