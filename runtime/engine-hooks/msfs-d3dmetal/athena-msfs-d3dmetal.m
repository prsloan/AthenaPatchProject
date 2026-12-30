// Athena Patch -- Lazy D3DMetal 4 runtime fixes for Microsoft Flight Simulator 2024 (AppID 2537590).
//
// Armed inside athena-engine.dylib only for AppID 2537590. The library does not link Metal or
// Foundation: both are looked up at run time, so no other game's processes load them because of
// this file. Nothing is hooked until D3DMetal.framework loads (NotProton's plugin-host API says
// when), so steam.exe, Wine helper processes and vkd3d-proton + MoltenVK sessions keep Metal's own
// methods. Metal itself is loaded early only when the profile selects D3DMetal
// (CX_GRAPHICS_BACKEND=d3dmetal), so its initializers have already run before the image-add
// callback fires.
//
// Fixes applied when D3DMetal.framework loads:
//   1. BC -> uncompressed texture view aliasing (ATHENA_MSFS_D3DM_BC_ALIAS, default 1):
//      D3DMetal 4.0b4's validateCastableFormats accepts BC1 -> R16G16B16A16_UINT (8B == 8B) even
//      though Metal rejects BC1_RGBA -> RGBA16Uint texture views with a fatal assertion on "Start
//      flight" (NetBingObj). Such a view is answered with a zero-copy MTLHeap placement alias at
//      the source's own heapOffset (128x128 BC1_RGBA -> 32x32 RGBA16Uint, identical 8192B / 128B
//      align), and a real Metal view of that alias when a slice range or a swizzle is asked for.
//
//      The alias is made only where the two layouts are known to match: a single-mip source on a
//      placement heap, a view format whose texel is as wide as the source's block, and an alias
//      that Metal says fits in the source's allocation. (With more than one mip level the two
//      formats are laid out differently: 128x128 BC1 with 6 levels takes 11392B, 32x32 RGBA16Uint
//      with 6 levels 11136B.) Every other request is logged with its reason and passed to Metal's
//      own method, which fails as it does without this fix. ATHENA_MSFS_D3DM_BC_DETACHED=1 answers
//      those with a separate, uninitialized texture instead: no failure, but the view and the
//      source no longer share their contents.
//
//      Metal accepts no BC -> uncompressed view at all, so on a D3DMetal that no longer asks for
//      one this fix does nothing; that is why it is not tied to a D3DMetal version. The version
//      and the backend are logged when the fixes arm.
//   2. Cross-queue shared video texture sync (ATHENA_MSFS_D3DM_VIDEO_SYNC, default 1):
//      MSFS 2024's Media Foundation video player (D3D11) blits 3840x2160 BGRA8 frames at 60 fps
//      into a single-buffered shareable AGX lossless-compressed texture while D3D12 reads its
//      shared handle concurrently on MTL4CommandQueue, tearing compression metadata into flickering
//      pink squares. D3D11 shared-video writer commits and D3D12 commits are put in one order with
//      a single GPU-to-GPU MTLSharedEvent: each waits for the value before its own and signals its
//      own.
//
//      A writer is any BGRA8 blit of 1920x1080 or more into a shareable texture, which is wider
//      than the one video texture it is for. The sync switches off 1.5s after the last such blit;
//      each time it switches on or off is logged ("VID_SYNC on" / "VID_SYNC idle"), so a session
//      where something keeps it on shows in the log.
//
//      A value nobody signals would hold every later commit for good, as the GPU's wait has no
//      timeout. A watchdog thread signals the event itself when its value has not moved for one
//      second while a value is owed ("VID_SYNC stalled"); the cost is one unordered commit.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdarg.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <strings.h>
#import <time.h>
#import <unistd.h>

#include "../../common/notproton_plugin.h"
#include "athena-msfs-d3dmetal.h"

#define TAG "athena-msfs-d3dm"

#define ENV_BC_ALIAS "ATHENA_MSFS_D3DM_BC_ALIAS"
#define ENV_BC_DETACHED "ATHENA_MSFS_D3DM_BC_DETACHED"
#define ENV_VIDEO_SYNC "ATHENA_MSFS_D3DM_VIDEO_SYNC"
#define ENV_FORCE_ARM "ATHENA_MSFS_D3DM_FORCE_ARM"

#define METAL_PATH "/System/Library/Frameworks/Metal.framework/Metal"

// How long after the last shared-video blit the commits are still put in order.
#define VID_SYNC_WINDOW_NS 1500000000ULL
// How long a command buffer that took a shared-video blit is remembered before its commit.
#define VID_WRITER_TTL_NS 2000000000ULL
// How long the event's value may stand still, with a value owed, before the watchdog signals it.
#define VID_STALL_NS 1000000000ULL
// How long an already-enqueued writer waits on the CPU for the value before its own.
#define VID_ENQUEUED_WAIT_NS 50000000ULL
#define WRITER_SLOTS 64

typedef id (*view_swizzle_fn)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange, MTLTextureSwizzleChannels);
typedef id (*view_ranged_fn)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange);
typedef id (*view_format_fn)(id, SEL, MTLPixelFormat);
typedef void (*copy_tex_fn)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                            MTLOrigin);
typedef void (*commit_fn)(id, SEL);
typedef void (*q4_commit_fn)(id, SEL, id *, NSUInteger);
typedef void (*q4_commit_opts_fn)(id, SEL, id *, NSUInteger, id);
typedef void (*q4_event_fn)(id, SEL, id, uint64_t);

static const struct np_plugin_api *g_api = NULL;
static _Atomic bool g_armed = false;
static _Atomic uint32_t g_armed_mask = 0;

static bool g_bc_alias_enabled = true;
static bool g_bc_detached = false;
static bool g_video_sync_enabled = true;
static bool g_mtl3_mode = false;

static Class g_texdesc_cls = Nil;
static _Atomic uint32_t g_bc_aliased = 0;
static _Atomic uint32_t g_bc_unaliasable = 0;

static view_swizzle_fn g_orig_view_swizzle = NULL;
static view_ranged_fn g_orig_view_ranged = NULL;
static view_format_fn g_orig_view_format = NULL;
static copy_tex_fn g_orig_copy_tex = NULL;
static commit_fn g_orig_cb_commit = NULL;
static q4_commit_fn g_orig_q4_commit = NULL;
static q4_commit_opts_fn g_orig_q4_commit_opts = NULL;

static SEL g_sel_encoder_cb = NULL;
static SEL g_sel_q4_wait = NULL;
static SEL g_sel_q4_signal = NULL;

// Cross-queue D3D11 -> D3D12 shared video texture synchronization state. The lock orders the
// values: whoever holds it takes the next one and commits before letting go.
static os_unfair_lock g_vid_sync_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLSharedEvent> g_vid_event = nil;
static uint64_t g_vid_seq = 0;
static _Atomic uint64_t g_last_vid_copy_ns = 0;
static _Atomic uintptr_t g_vid_writer_queue = 0;
static _Atomic bool g_sync_active = false;
static _Atomic uint32_t g_sync_activations = 0;
static _Atomic uint32_t g_sync_writer_commits = 0;
static _Atomic uint32_t g_sync_reader_commits = 0;
static _Atomic uint32_t g_sync_forced_signals = 0;

// Command buffers that took a shared-video blit and are not committed yet. Not retained: an entry
// is dropped at its commit, and reused once it is older than VID_WRITER_TTL_NS.
static struct writer_slot {
    void *cb;
    uint64_t ns;
} g_writers[WRITER_SLOTS];
static _Atomic uint32_t g_writers_live = 0;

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

static uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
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

// Replaces `sel` of `cls` with `replacement`. The method's own implementation is stored in `*orig`
// before the swap, so a call on another thread that arrives during it finds one to call.
static bool swap_method(Class cls, SEL sel, IMP replacement, IMP *orig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return false;
    IMP current = method_getImplementation(m);
    if (!current) return false;
    if (current == replacement) return true;
    *orig = current;
    method_setImplementation(m, replacement);
    return true;
}

// MARK: - BC -> uncompressed views

// The bytes of one 4x4 block, or 0 when `fmt` is not a BC format.
static NSUInteger bc_block_bytes(MTLPixelFormat fmt) {
    switch (fmt) {
        case MTLPixelFormatBC1_RGBA:
        case MTLPixelFormatBC1_RGBA_sRGB:
        case MTLPixelFormatBC4_RUnorm:
        case MTLPixelFormatBC4_RSnorm:
            return 8;
        case MTLPixelFormatBC2_RGBA:
        case MTLPixelFormatBC2_RGBA_sRGB:
        case MTLPixelFormatBC3_RGBA:
        case MTLPixelFormatBC3_RGBA_sRGB:
        case MTLPixelFormatBC5_RGUnorm:
        case MTLPixelFormatBC5_RGSnorm:
        case MTLPixelFormatBC6H_RGBFloat:
        case MTLPixelFormatBC6H_RGBUfloat:
        case MTLPixelFormatBC7_RGBAUnorm:
        case MTLPixelFormatBC7_RGBAUnorm_sRGB:
            return 16;
        default:
            return 0;
    }
}

// The bytes of one texel of the uncompressed formats Direct3D lets a BC texture be cast to, or 0.
static NSUInteger castable_texel_bytes(MTLPixelFormat fmt) {
    switch (fmt) {
        case MTLPixelFormatRGBA16Unorm:
        case MTLPixelFormatRGBA16Snorm:
        case MTLPixelFormatRGBA16Uint:
        case MTLPixelFormatRGBA16Sint:
        case MTLPixelFormatRGBA16Float:
        case MTLPixelFormatRG32Uint:
        case MTLPixelFormatRG32Sint:
        case MTLPixelFormatRG32Float:
            return 8;
        case MTLPixelFormatRGBA32Uint:
        case MTLPixelFormatRGBA32Sint:
        case MTLPixelFormatRGBA32Float:
            return 16;
        default:
            return 0;
    }
}

static bool is_view_type(MTLTextureType type) {
    return type == MTLTextureType2D || type == MTLTextureType2DArray ||
           type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
}

static NSUInteger slice_count(id<MTLTexture> tex) {
    switch (tex.textureType) {
        case MTLTextureType2DArray: return tex.arrayLength;
        case MTLTextureTypeCube: return 6;
        case MTLTextureTypeCubeArray: return 6 * tex.arrayLength;
        default: return 1;
    }
}

static bool swizzle_is_identity(MTLTextureSwizzleChannels s) {
    return s.red == MTLTextureSwizzleRed && s.green == MTLTextureSwizzleGreen &&
           s.blue == MTLTextureSwizzleBlue && s.alpha == MTLTextureSwizzleAlpha;
}

// A texture of `fmt`, one texel a block, placed over all of `src`: +1 retained. nil, with the
// reason in `*why`, when the two are not known to be laid out alike.
static id<MTLTexture> new_block_alias(id<MTLTexture> src, MTLPixelFormat fmt, const char **why) {
    id<MTLHeap> heap = src.heap;
    if (!heap || heap.type != MTLHeapTypePlacement) {
        *why = "the source is not on a placement heap";
        return nil;
    }
    if (src.mipmapLevelCount != 1) {
        *why = "the source has more than one mip level";
        return nil;
    }
    if (!is_view_type(src.textureType) || src.depth != 1 || src.sampleCount != 1) {
        *why = "the source is not a plain 2D, cube or array texture";
        return nil;
    }
    NSUInteger texel = castable_texel_bytes(fmt);
    if (!texel || texel != bc_block_bytes(src.pixelFormat)) {
        *why = "the view format's texel is not as wide as the source's block";
        return nil;
    }

    MTLTextureDescriptor *td = [[g_texdesc_cls alloc] init];
    if (!td) {
        *why = "MTLTextureDescriptor is not available";
        return nil;
    }
    td.textureType = src.textureType;
    td.pixelFormat = fmt;
    td.width = (src.width + 3) / 4;
    td.height = (src.height + 3) / 4;
    td.depth = 1;
    td.mipmapLevelCount = 1;
    td.arrayLength = src.arrayLength;
    td.sampleCount = 1;
    td.storageMode = src.storageMode;
    td.cpuCacheMode = src.cpuCacheMode;
    td.hazardTrackingMode = src.hazardTrackingMode;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;

    id<MTLTexture> alias = nil;
    MTLSizeAndAlign need = [src.device heapTextureSizeAndAlignWithDescriptor:td];
    if (need.size == 0 || need.size > src.allocatedSize) {
        *why = "the alias does not fit in the source's allocation";
    } else if (need.align > 1 && src.heapOffset % need.align != 0) {
        *why = "the source's offset is not aligned for the alias";
    } else {
        alias = [heap newTextureWithDescriptor:td offset:src.heapOffset];
        if (!alias) *why = "the heap refused the alias";
    }
    [td release];
    return alias;
}

// What ATHENA_MSFS_D3DM_BC_DETACHED=1 answers with: a texture of its own, +1 retained.
static id<MTLTexture> new_detached_texture(id<MTLTexture> src, MTLPixelFormat fmt, MTLTextureType type) {
    MTLTextureDescriptor *td = [[g_texdesc_cls alloc] init];
    if (!td) return nil;
    td.textureType = is_view_type(type) ? type : MTLTextureType2D;
    td.pixelFormat = fmt;
    td.width = (src.width + 3) / 4;
    td.height = (src.height + 3) / 4;
    td.depth = 1;
    td.mipmapLevelCount = 1;
    if (td.textureType == MTLTextureType2DArray || td.textureType == MTLTextureTypeCubeArray) {
        td.arrayLength = src.arrayLength;
    }
    td.storageMode = src.storageMode;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
    id<MTLTexture> out = [src.device newTextureWithDescriptor:td];
    [td release];
    return out;
}

// Answers a view of the BC texture `src` in an uncompressed format. Returns true with the view in
// `*result` (+1 retained), or false when the request is one for Metal's own method.
static bool bc_view(
    id<MTLTexture> src,
    MTLPixelFormat fmt,
    MTLTextureType type,
    NSRange slices,
    MTLTextureSwizzleChannels swizzle,
    id *result
) {
    const char *why = NULL;
    id<MTLTexture> alias = new_block_alias(src, fmt, &why);
    id<MTLTexture> out = alias;

    if (alias) {
        // The alias has one mip level, so the level range can only be that one. A slice range the
        // alias does not have is read as the nearest it does have.
        NSUInteger total = slice_count(alias);
        if (!is_view_type(type)) type = alias.textureType;
        if (slices.location >= total) slices.location = 0;
        if (slices.length == 0 || slices.length > total - slices.location) {
            slices.length = total - slices.location;
        }
        bool whole = type == alias.textureType && slices.location == 0 && slices.length == total &&
                     swizzle_is_identity(swizzle);
        if (!whole) {
            // The alias is uncompressed, so this is a view Metal makes itself; it keeps the alias.
            out = [alias newTextureViewWithPixelFormat:fmt
                                           textureType:type
                                                levels:NSMakeRange(0, 1)
                                                slices:slices
                                               swizzle:swizzle];
            [alias release];
            if (!out) why = "Metal refused the view of the alias";
        }
    }

    if (out) {
        uint32_t hit = atomic_fetch_add(&g_bc_aliased, 1) + 1;
        if (hit <= 10 || (hit % 100) == 0) {
            d3dm_log(
                "BC->UNCOMPRESSED #%u (heap-alias): src(fmt=%lu %lux%lu slices=%lu heap=%p+0x%lx) -> "
                "dst(%p fmt=%lu %lux%lu)",
                hit,
                (unsigned long)src.pixelFormat, (unsigned long)src.width, (unsigned long)src.height,
                (unsigned long)slice_count(src), (void *)src.heap, (unsigned long)src.heapOffset,
                (void *)out, (unsigned long)fmt, (unsigned long)out.width, (unsigned long)out.height
            );
        }
        *result = out;
        return true;
    }

    uint32_t miss = atomic_fetch_add(&g_bc_unaliasable, 1) + 1;
    if (miss <= 20 || (miss % 100) == 0) {
        d3dm_log(
            "WARNING: BC->UNCOMPRESSED view #%u not aliased, %s: src(fmt=%lu %lux%lu mips=%lu type=%lu "
            "heap=%p) view(fmt=%lu type=%lu) -> %s",
            miss, why ? why : "unknown reason",
            (unsigned long)src.pixelFormat, (unsigned long)src.width, (unsigned long)src.height,
            (unsigned long)src.mipmapLevelCount, (unsigned long)src.textureType, (void *)src.heap,
            (unsigned long)fmt, (unsigned long)type,
            g_bc_detached ? "a separate texture (" ENV_BC_DETACHED "=1)" : "Metal's own method"
        );
    }
    if (!g_bc_detached) return false;
    *result = new_detached_texture(src, fmt, type);
    return *result != nil;
}

static bool wants_bc_view(id<MTLTexture> src, MTLPixelFormat fmt) {
    return g_bc_alias_enabled && bc_block_bytes(src.pixelFormat) != 0 && bc_block_bytes(fmt) == 0;
}

static id swizzled_view_swizzle(
    id self, SEL _cmd,
    MTLPixelFormat fmt, MTLTextureType type, NSRange levels, NSRange slices, MTLTextureSwizzleChannels swizzle
) {
    id view = nil;
    if (wants_bc_view(self, fmt) && bc_view(self, fmt, type, slices, swizzle, &view)) return view;
    return g_orig_view_swizzle(self, _cmd, fmt, type, levels, slices, swizzle);
}

static id swizzled_view_ranged(
    id self, SEL _cmd, MTLPixelFormat fmt, MTLTextureType type, NSRange levels, NSRange slices
) {
    id view = nil;
    if (wants_bc_view(self, fmt) && bc_view(self, fmt, type, slices, MTLTextureSwizzleChannelsDefault, &view)) {
        return view;
    }
    return g_orig_view_ranged(self, _cmd, fmt, type, levels, slices);
}

static id swizzled_view_format(id self, SEL _cmd, MTLPixelFormat fmt) {
    id view = nil;
    if (wants_bc_view(self, fmt)) {
        MTLTextureType type = ((id<MTLTexture>)self).textureType;
        if (bc_view(self, fmt, type, NSMakeRange(0, 0), MTLTextureSwizzleChannelsDefault, &view)) return view;
    }
    return g_orig_view_format(self, _cmd, fmt);
}

// MARK: - Shared video texture sync

static bool vid_sync_window_open(void) {
    uint64_t last = atomic_load(&g_last_vid_copy_ns);
    return last != 0 && now_ns() - last <= VID_SYNC_WINDOW_NS;
}

static void mark_video_writer_cb(id cb) {
    os_unfair_lock_lock(&g_vid_sync_lock);
    uint64_t now = now_ns();
    struct writer_slot *match = NULL, *vacant = NULL, *oldest = &g_writers[0];
    for (uint32_t i = 0; i < WRITER_SLOTS; i++) {
        struct writer_slot *s = &g_writers[i];
        if (s->cb == (void *)cb) {
            match = s;
            break;
        }
        // A command buffer that was dropped without a commit must not hold its slot, nor pass its
        // address on to the next one made there.
        if (s->cb && now > s->ns && (now - s->ns) > VID_WRITER_TTL_NS) {
            s->cb = NULL;
            atomic_fetch_sub(&g_writers_live, 1);
        }
        if (!s->cb && !vacant) vacant = s;
        if (s->ns < oldest->ns) oldest = s;
    }
    struct writer_slot *slot = match ? match : vacant ? vacant : oldest;
    if (!slot->cb) atomic_fetch_add(&g_writers_live, 1);
    slot->cb = (void *)cb;
    slot->ns = now;
    os_unfair_lock_unlock(&g_vid_sync_lock);
    atomic_store(&g_last_vid_copy_ns, now);
}

static bool take_video_writer_cb(id cb) {
    if (atomic_load(&g_writers_live) == 0) return false;
    bool found = false;
    os_unfair_lock_lock(&g_vid_sync_lock);
    uint64_t now = now_ns();
    for (uint32_t i = 0; i < WRITER_SLOTS; i++) {
        struct writer_slot *s = &g_writers[i];
        if (s->cb != (void *)cb) continue;
        found = (now <= s->ns) || ((now - s->ns) <= VID_WRITER_TTL_NS);
        s->cb = NULL;
        atomic_fetch_sub(&g_writers_live, 1);
        break;
    }
    os_unfair_lock_unlock(&g_vid_sync_lock);
    return found;
}

static void swizzled_copy_tex(
    id self, SEL _cmd,
    id<MTLTexture> src, NSUInteger srcSlice, NSUInteger srcLevel, MTLOrigin srcOrigin, MTLSize srcSize,
    id<MTLTexture> dst, NSUInteger dstSlice, NSUInteger dstLevel, MTLOrigin dstOrigin
) {
    if (g_video_sync_enabled && g_vid_event && src && dst &&
        src.pixelFormat == MTLPixelFormatBGRA8Unorm &&
        srcSize.width >= 1920 && srcSize.height >= 1080 &&
        dst.isShareable && [self respondsToSelector:g_sel_encoder_cb]) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = ((id (*)(id, SEL))objc_msgSend)(self, g_sel_encoder_cb);
            if (cb) {
                atomic_store(&g_vid_writer_queue, (uintptr_t)cb.commandQueue);
                mark_video_writer_cb(cb);
                if (!atomic_exchange(&g_sync_active, true)) {
                    uint32_t n = atomic_fetch_add(&g_sync_activations, 1) + 1;
                    if (n <= 8 || (n % 50) == 0) {
                        d3dm_log("VID_SYNC on #%u: %lux%lu BGRA8 blit -> shareable %lux%lu texture %p",
                                 n, (unsigned long)srcSize.width, (unsigned long)srcSize.height,
                                 (unsigned long)dst.width, (unsigned long)dst.height, (void *)dst);
                    }
                }
            }
        }
    }
    g_orig_copy_tex(self, _cmd, src, srcSlice, srcLevel, srcOrigin, srcSize, dst, dstSlice, dstLevel, dstOrigin);
}

// Commits `cb` in the order: behind the value before its own, signalling its own. `writer` says
// whether it is a shared-video writer or, on Metal 3, a command buffer of another queue.
static void commit_in_order(id<MTLCommandBuffer> cb, SEL _cmd, bool writer) {
    MTLCommandBufferStatus st = cb.status;
    // A command buffer that is not enqueued yet can have one put before it on its queue to do the
    // waiting. Made before the lock is taken: a queue that is at its limit of command buffers
    // makes its caller wait here.
    id<MTLCommandBuffer> pre = nil;
    if (st == MTLCommandBufferStatusNotEnqueued) {
        pre = [cb.commandQueue commandBufferWithUnretainedReferences];
    }
    bool used_pre = false;

    uint64_t wait_val = 0, sig_val = 0;
    os_unfair_lock_lock(&g_vid_sync_lock);
    bool lock_held = true;
    @try {
        wait_val = g_vid_seq;
        if (wait_val > 0) {
            if (pre) {
                [pre encodeWaitForEvent:g_vid_event value:wait_val];
                g_orig_cb_commit(pre, @selector(commit));
                used_pre = true;
            } else if (writer) {
                // Already enqueued, so nothing can go before it: wait a moment on the CPU instead.
                lock_held = false;
                os_unfair_lock_unlock(&g_vid_sync_lock);
                uint64_t deadline = now_ns() + VID_ENQUEUED_WAIT_NS;
                while (g_vid_event.signaledValue < wait_val && now_ns() < deadline) usleep(100);
                os_unfair_lock_lock(&g_vid_sync_lock);
                lock_held = true;
            }
        }
        sig_val = ++g_vid_seq;
        [cb encodeSignalEvent:g_vid_event value:sig_val];
        g_orig_cb_commit(cb, _cmd);
    } @finally {
        if (lock_held) os_unfair_lock_unlock(&g_vid_sync_lock);
    }

    if (writer) {
        uint32_t wc = atomic_fetch_add(&g_sync_writer_commits, 1) + 1;
        if (wc <= 3) {
            d3dm_log("VID_SYNC writer #%u: cb=%p status=%lu pre=%d wait=%llu sig=%llu",
                     wc, (void *)cb, (unsigned long)st, (int)used_pre,
                     (unsigned long long)wait_val, (unsigned long long)sig_val);
        }
    } else {
        uint32_t rc = atomic_fetch_add(&g_sync_reader_commits, 1) + 1;
        if (rc <= 3) {
            d3dm_log("VID_SYNC reader(mtl3) #%u: cb=%p wait=%llu sig=%llu",
                     rc, (void *)cb, (unsigned long long)wait_val, (unsigned long long)sig_val);
        }
    }
}

static void swizzled_cb_commit(id self, SEL _cmd) {
    if (g_video_sync_enabled && g_vid_event) {
        if (take_video_writer_cb(self)) {
            @autoreleasepool {
                commit_in_order(self, _cmd, true);
            }
            return;
        }
        // Metal 3 fallback (ONLY when D3DM_MTL4=0): on Metal 4, non-writer Metal 3 CBs belong to
        // overlay_shim's present_composited bridge (which waits on MTL4), so never serialize them!
        uintptr_t wq = g_mtl3_mode ? atomic_load(&g_vid_writer_queue) : 0;
        if (wq != 0 && vid_sync_window_open()) {
            bool other_queue;
            @autoreleasepool {
                other_queue = (uintptr_t)((id<MTLCommandBuffer>)self).commandQueue != wq;
                if (other_queue) commit_in_order(self, _cmd, false);
            }
            if (other_queue) return;
        }
    }
    g_orig_cb_commit(self, _cmd);
}

static _Thread_local int g_q4_commit_depth = 0;

// Starts an ordered commit on the Metal 4 queue `q4`: with the lock held, the queue is told to
// wait for the value before. False, with nothing done, when the sync is off or re-entered.
static bool q4_order_begin(id q4, uint64_t *wait_val) {
    if (g_q4_commit_depth > 0) return false;
    if (!g_video_sync_enabled || !g_vid_event || !vid_sync_window_open()) return false;
    os_unfair_lock_lock(&g_vid_sync_lock);
    *wait_val = g_vid_seq;
    if (*wait_val > 0) ((q4_event_fn)objc_msgSend)(q4, g_sel_q4_wait, g_vid_event, *wait_val);
    return true;
}

// Ends it, after the commit: the queue signals its own value, and the lock is released.
static void q4_order_end(id q4, const char *kind, NSUInteger count, uint64_t wait_val, bool committed) {
    uint64_t sig_val = 0;
    if (committed) {
        sig_val = ++g_vid_seq;
        ((q4_event_fn)objc_msgSend)(q4, g_sel_q4_signal, g_vid_event, sig_val);
    }
    os_unfair_lock_unlock(&g_vid_sync_lock);

    if (committed) {
        uint32_t rc = atomic_fetch_add(&g_sync_reader_commits, 1) + 1;
        if (rc <= 3) {
            d3dm_log("VID_SYNC reader(%s) #%u: q4=%p count=%lu wait=%llu sig=%llu",
                     kind, rc, (void *)q4, (unsigned long)count,
                     (unsigned long long)wait_val, (unsigned long long)sig_val);
        }
    }
}

static void swizzled_q4_commit_opts(id self, SEL _cmd, id *cbs, NSUInteger count, id opts) {
    uint64_t wait_val = 0;
    bool ordered = q4_order_begin(self, &wait_val);
    bool committed = false;
    g_q4_commit_depth++;
    @try {
        g_orig_q4_commit_opts(self, _cmd, cbs, count, opts);
        committed = true;
    } @finally {
        g_q4_commit_depth--;
        if (ordered) q4_order_end(self, "mtl4-opts", count, wait_val, committed);
    }
}

static void swizzled_q4_commit(id self, SEL _cmd, id *cbs, NSUInteger count) {
    uint64_t wait_val = 0;
    bool ordered = q4_order_begin(self, &wait_val);
    bool committed = false;
    g_q4_commit_depth++;
    @try {
        g_orig_q4_commit(self, _cmd, cbs, count);
        committed = true;
    } @finally {
        g_q4_commit_depth--;
        if (ordered) q4_order_end(self, "mtl4", count, wait_val, committed);
    }
}

// Releases a wait nobody is going to end, and notes when the sync goes idle.
static void *vid_sync_watchdog(void *arg) {
    (void)arg;
    pthread_setname_np("athena-msfs-d3dm-watchdog");
    uint64_t last_sig = 0, stalled_since = 0;
    uint32_t idles = 0;
    for (;;) {
        bool busy;
        @autoreleasepool {
            uint64_t now = now_ns();
            bool window = vid_sync_window_open();

            uint64_t forced = 0;
            os_unfair_lock_lock(&g_vid_sync_lock);
            uint64_t seq = g_vid_seq;
            uint64_t sig = g_vid_event.signaledValue;
            bool owed = sig < seq;
            if (!owed) {
                stalled_since = 0;
            } else if (!stalled_since || sig != last_sig) {
                stalled_since = now;
            } else if (now - stalled_since >= VID_STALL_NS) {
                // Under the lock, so every value handed out after this one is higher.
                g_vid_event.signaledValue = seq;
                forced = seq;
                stalled_since = 0;
            }
            last_sig = sig;
            os_unfair_lock_unlock(&g_vid_sync_lock);

            if (forced) {
                uint32_t n = atomic_fetch_add(&g_sync_forced_signals, 1) + 1;
                if (n <= 10 || (n % 100) == 0) {
                    d3dm_log("WARNING: VID_SYNC stalled #%u: the event stood at %llu for 1s with %llu owed, "
                             "signalled by the watchdog",
                             n, (unsigned long long)sig, (unsigned long long)forced);
                }
            }
            if (!window && !owed && atomic_exchange(&g_sync_active, false)) {
                if (++idles <= 8 || (idles % 50) == 0) {
                    d3dm_log("VID_SYNC idle #%u: %u writer and %u reader commits put in order so far",
                             idles, atomic_load(&g_sync_writer_commits), atomic_load(&g_sync_reader_commits));
                }
            }
            busy = owed || window;
        }
        usleep(busy ? 100000 : 500000);
    }
    return NULL;
}

// MARK: - Arming

static void arm_bc_alias(id<MTLDevice> dev) {
    MTLTextureDescriptor *td = [g_texdesc_cls texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                           width:4
                                                                          height:4
                                                                       mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
    if (!tex) return;
    Class cls = object_getClass(tex);
    uint32_t mask = 0;
    if (swap_method(cls, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:),
                    (IMP)swizzled_view_swizzle, (IMP *)&g_orig_view_swizzle)) {
        mask |= ATHENA_MSFS_D3DM_ARMED_VIEW_SWIZZLE;
    }
    if (swap_method(cls, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:),
                    (IMP)swizzled_view_ranged, (IMP *)&g_orig_view_ranged)) {
        mask |= ATHENA_MSFS_D3DM_ARMED_VIEW_RANGED;
    }
    if (swap_method(cls, @selector(newTextureViewWithPixelFormat:),
                    (IMP)swizzled_view_format, (IMP *)&g_orig_view_format)) {
        mask |= ATHENA_MSFS_D3DM_ARMED_VIEW_FORMAT;
    }
    [tex release];
    atomic_fetch_or(&g_armed_mask, mask);
}

static void arm_video_sync(id<MTLDevice> dev) {
    g_sel_encoder_cb = sel_registerName("commandBuffer");
    g_sel_q4_wait = sel_registerName("waitForEvent:value:");
    g_sel_q4_signal = sel_registerName("signalEvent:value:");
    g_vid_event = [dev newSharedEvent]; // intentionally retained for process lifetime
    if (!g_vid_event) {
        d3dm_log("WARNING: no MTLSharedEvent, the video sync is off");
        return;
    }

    uint32_t mask = 0;
    id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    if (cb) {
        if (swap_method(object_getClass(cb), @selector(commit),
                        (IMP)swizzled_cb_commit, (IMP *)&g_orig_cb_commit)) {
            mask |= ATHENA_MSFS_D3DM_ARMED_COMMIT;
        }
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (blit) {
            SEL copy = @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:
                                       toTexture:destinationSlice:destinationLevel:destinationOrigin:);
            if (swap_method(object_getClass(blit), copy, (IMP)swizzled_copy_tex, (IMP *)&g_orig_copy_tex)) {
                mask |= ATHENA_MSFS_D3DM_ARMED_BLIT;
            }
            [blit endEncoding];
        }
    }
    [q release];

    SEL q4Sel = sel_registerName("newMTL4CommandQueue");
    if ([dev respondsToSelector:q4Sel]) {
        id q4 = ((id (*)(id, SEL))objc_msgSend)(dev, q4Sel);
        Class q4cls = q4 ? object_getClass(q4) : Nil;
        // Its commits are put in order only if the queue can wait for and signal an event.
        if (q4cls && class_respondsToSelector(q4cls, g_sel_q4_wait) &&
            class_respondsToSelector(q4cls, g_sel_q4_signal)) {
            if (swap_method(q4cls, sel_registerName("commit:count:options:"),
                            (IMP)swizzled_q4_commit_opts, (IMP *)&g_orig_q4_commit_opts)) {
                mask |= ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT_OPTS;
            }
            if (swap_method(q4cls, sel_registerName("commit:count:"),
                            (IMP)swizzled_q4_commit, (IMP *)&g_orig_q4_commit)) {
                mask |= ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT;
            }
        }
        [q4 release];
    }

    pthread_t thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&thread, &attr, vid_sync_watchdog, NULL) == 0) {
        mask |= ATHENA_MSFS_D3DM_ARMED_WATCHDOG;
    } else {
        d3dm_log("WARNING: the watchdog thread did not start, a stalled wait is not released");
    }
    pthread_attr_destroy(&attr);
    atomic_fetch_or(&g_armed_mask, mask);
}

static void arm_d3dmetal_swizzles(void) {
    bool expected = false;
    if (!atomic_compare_exchange_strong(&g_armed, &expected, true)) return;

    // Ensure Metal's own initializers have run before calling MTLCreateSystemDefaultDevice.
    void *metal = dlopen(METAL_PATH, RTLD_NOW | RTLD_GLOBAL);
    id<MTLDevice> (*create_device)(void) = metal ? dlsym(metal, "MTLCreateSystemDefaultDevice") : NULL;
    g_texdesc_cls = objc_getClass("MTLTextureDescriptor");
    if (!create_device || !g_texdesc_cls) {
        d3dm_log("WARNING: Metal is not available (%s), nothing armed", metal ? "symbols missing" : dlerror());
        return;
    }

    @autoreleasepool {
        id<MTLDevice> dev = create_device();
        if (!dev) {
            d3dm_log("WARNING: MTLCreateSystemDefaultDevice returned nil");
            return;
        }
        if (g_bc_alias_enabled) arm_bc_alias(dev);
        if (g_video_sync_enabled) arm_video_sync(dev);

        uint32_t mask = atomic_load(&g_armed_mask);
        d3dm_log("armed on %s: bcView=%d/%d/%d copyTex=%d cbCommit=%d q4CommitOpts=%d q4Commit=%d watchdog=%d "
                 "mtl3=%d bcDetached=%d",
                 dev.name ? dev.name.UTF8String : "?",
                 !!(mask & ATHENA_MSFS_D3DM_ARMED_VIEW_SWIZZLE), !!(mask & ATHENA_MSFS_D3DM_ARMED_VIEW_RANGED),
                 !!(mask & ATHENA_MSFS_D3DM_ARMED_VIEW_FORMAT), !!(mask & ATHENA_MSFS_D3DM_ARMED_BLIT),
                 !!(mask & ATHENA_MSFS_D3DM_ARMED_COMMIT), !!(mask & ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT_OPTS),
                 !!(mask & ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT), !!(mask & ATHENA_MSFS_D3DM_ARMED_WATCHDOG),
                 (int)g_mtl3_mode, (int)g_bc_detached);
        [dev release];
    }
}

static void on_d3dmetal_image(const struct mach_header_64 *mh, intptr_t slide, const char *path) {
    (void)mh;
    (void)slide;
    char version[64] = "";
    if (path && g_api && g_api->bundle_short_version) g_api->bundle_short_version(path, version, sizeof(version));
    version[sizeof(version) - 1] = '\0';
    const char *backend = getenv("CX_GRAPHICS_BACKEND");
    d3dm_log("D3DMetal %s loaded (%s), CX_GRAPHICS_BACKEND=%s — arming lazy MSFS 2024 fixes "
             "(bc_alias=%d video_sync=%d)",
             version[0] ? version : "(version unknown)", path ? path : "?", backend ? backend : "(unset)",
             (int)g_bc_alias_enabled, (int)g_video_sync_enabled);
    arm_d3dmetal_swizzles();
}

void athena_msfs_d3dmetal_stats(struct athena_msfs_d3dmetal_stats *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    out->armed = atomic_load(&g_armed_mask);
    out->bc_aliased = atomic_load(&g_bc_aliased);
    out->bc_unaliasable = atomic_load(&g_bc_unaliasable);
    out->writer_commits = atomic_load(&g_sync_writer_commits);
    out->reader_commits = atomic_load(&g_sync_reader_commits);
    out->forced_signals = atomic_load(&g_sync_forced_signals);
    out->sync_activations = atomic_load(&g_sync_activations);
    out->sync_active = atomic_load(&g_sync_active) ? 1 : 0;
    if (!g_vid_event) return;
    os_unfair_lock_lock(&g_vid_sync_lock);
    out->sequence = g_vid_seq;
    out->signaled = g_vid_event.signaledValue;
    os_unfair_lock_unlock(&g_vid_sync_lock);
}

void athena_msfs_d3dmetal_start(void) {
    g_bc_alias_enabled = env_flag_enabled(ENV_BC_ALIAS, true);
    g_bc_detached = env_flag_enabled(ENV_BC_DETACHED, false);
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
        // A D3DMetal session will need Metal: load it now so its initializers have run before
        // the dyld image-add callback fires. Any other session never loads it here.
        const char *backend = getenv("CX_GRAPHICS_BACKEND");
        if (backend && strcasecmp(backend, "d3dmetal") == 0) dlopen(METAL_PATH, RTLD_NOW | RTLD_GLOBAL);
        g_api->on_first_image("D3DMetal", "D3DMetal.framework", on_d3dmetal_image);
    }
}
