// Native Metal checks for the MSFS 2024 D3DMetal fixes inside athena-engine.dylib, which run.sh
// injects with ATHENA_MSFS_D3DM_FORCE_ARM=1. One mode a run:
//
//   alias-and-sync  the BC -> uncompressed heap alias (its placement, and that both textures share
//                   their bytes), then the shared-video sync: its order, its watchdog, its idle.
//   detached        ATHENA_MSFS_D3DM_BC_DETACHED=1: a view that cannot be aliased is a texture of
//                   its own.
//   stock           the same view without that: it is passed to Metal, which refuses it. The
//                   refusal is an abort, answered here with exit status 42.
//
// Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
// SPDX-License-Identifier: GPL-3.0-or-later

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#include "athena-msfs-d3dmetal.h"

#define CHECK(cond)                                                              \
    do {                                                                         \
        if (!(cond)) {                                                           \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);      \
            exit(1);                                                             \
        }                                                                        \
    } while (0)

static void (*read_stats)(struct athena_msfs_d3dmetal_stats *);

static struct athena_msfs_d3dmetal_stats stats(void) {
    struct athena_msfs_d3dmetal_stats s;
    read_stats(&s);
    return s;
}

static id<MTLHeap> placement_heap(id<MTLDevice> dev, MTLStorageMode storage) {
    MTLHeapDescriptor *hd = [[MTLHeapDescriptor alloc] init];
    hd.type = MTLHeapTypePlacement;
    hd.storageMode = storage;
    hd.size = 1024 * 1024;
    return [dev newHeapWithDescriptor:hd];
}

static MTLTextureDescriptor *bc1_descriptor(MTLStorageMode storage, NSUInteger mips, NSUInteger slices) {
    MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
    td.textureType = slices > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    td.pixelFormat = MTLPixelFormatBC1_RGBA;
    td.width = 128;
    td.height = 128;
    td.mipmapLevelCount = mips;
    td.arrayLength = slices;
    td.storageMode = storage;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    return td;
}

// 128x128 BC1 is 32x32 blocks of 8 bytes, as 32x32 RGBA16Uint is 32x32 texels of 8 bytes.
enum { ROW_BYTES = 32 * 8, IMAGE_BYTES = 32 * ROW_BYTES };

static void fill(uint8_t *bytes, uint8_t seed) {
    for (int i = 0; i < IMAGE_BYTES; i++) bytes[i] = (uint8_t)(i * 31 + i / 251 + seed);
}

// What is written to slice `slice` of `bc` is read from `view`, and the other way round.
static void check_shared_bytes(id<MTLTexture> bc, NSUInteger slice, id<MTLTexture> view) {
    static uint8_t wrote[IMAGE_BYTES], got[IMAGE_BYTES];
    fill(wrote, (uint8_t)(17 + slice));
    [bc replaceRegion:MTLRegionMake2D(0, 0, 128, 128) mipmapLevel:0 slice:slice withBytes:wrote
          bytesPerRow:ROW_BYTES bytesPerImage:IMAGE_BYTES];
    memset(got, 0, sizeof(got));
    [view getBytes:got bytesPerRow:ROW_BYTES bytesPerImage:IMAGE_BYTES fromRegion:MTLRegionMake2D(0, 0, 32, 32)
       mipmapLevel:0 slice:0];
    CHECK(memcmp(wrote, got, IMAGE_BYTES) == 0);

    fill(wrote, (uint8_t)(101 + slice));
    [view replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 slice:0 withBytes:wrote
            bytesPerRow:ROW_BYTES bytesPerImage:IMAGE_BYTES];
    memset(got, 0, sizeof(got));
    [bc getBytes:got bytesPerRow:ROW_BYTES bytesPerImage:IMAGE_BYTES fromRegion:MTLRegionMake2D(0, 0, 128, 128)
     mipmapLevel:0 slice:slice];
    CHECK(memcmp(wrote, got, IMAGE_BYTES) == 0);
}

static void check_alias(id<MTLDevice> dev) {
    uint32_t before = stats().bc_aliased;

    // The view MSFS 2024 asks for, by each of the three methods that make a view.
    id<MTLHeap> heap = placement_heap(dev, MTLStorageModePrivate);
    CHECK(heap != nil);
    id<MTLTexture> bc = [heap newTextureWithDescriptor:bc1_descriptor(MTLStorageModePrivate, 1, 1) offset:0x10000];
    CHECK(bc != nil);

    id<MTLTexture> views[3] = {
        [bc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                              textureType:MTLTextureType2D
                                   levels:NSMakeRange(0, 1)
                                   slices:NSMakeRange(0, 1)
                                  swizzle:MTLTextureSwizzleChannelsDefault],
        [bc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                              textureType:MTLTextureType2D
                                   levels:NSMakeRange(0, 1)
                                   slices:NSMakeRange(0, 1)],
        [bc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint],
    };
    for (int i = 0; i < 3; i++) {
        CHECK(views[i] != nil);
        CHECK(views[i].pixelFormat == MTLPixelFormatRGBA16Uint);
        CHECK(views[i].width == 32 && views[i].height == 32 && views[i].mipmapLevelCount == 1);
        CHECK(views[i].heap == heap);
        CHECK(views[i].heapOffset == bc.heapOffset);
    }

    // A swizzle is a real view of the alias.
    MTLTextureSwizzleChannels bgra = MTLTextureSwizzleChannelsMake(
        MTLTextureSwizzleBlue, MTLTextureSwizzleGreen, MTLTextureSwizzleRed, MTLTextureSwizzleAlpha);
    id<MTLTexture> swizzled = [bc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                                                    textureType:MTLTextureType2D
                                                         levels:NSMakeRange(0, 1)
                                                         slices:NSMakeRange(0, 1)
                                                        swizzle:bgra];
    CHECK(swizzled != nil && swizzled.width == 32);
    CHECK(swizzled.swizzle.red == MTLTextureSwizzleBlue && swizzled.swizzle.blue == MTLTextureSwizzleRed);
    CHECK(swizzled.parentTexture != nil && swizzled.parentTexture.heap == heap);
    CHECK(swizzled.parentTexture.heapOffset == bc.heapOffset);

    // A view Metal makes itself is left to Metal.
    id<MTLTexture> srgb = [bc newTextureViewWithPixelFormat:MTLPixelFormatBC1_RGBA_sRGB];
    CHECK(srgb != nil && srgb.parentTexture == bc && srgb.width == 128);
    CHECK(stats().bc_aliased == before + 4);

    // The alias and its source are the same bytes. Read and written from the CPU, so on a heap
    // whose storage the CPU reaches.
    id<MTLHeap> shared = placement_heap(dev, MTLStorageModeShared);
    if (!shared) {
        printf("note: no shared placement heap on this device, the shared bytes are not checked\n");
    } else {
        id<MTLTexture> sbc = [shared newTextureWithDescriptor:bc1_descriptor(MTLStorageModeShared, 1, 1)
                                                       offset:0x20000];
        CHECK(sbc != nil);
        id<MTLTexture> sview = [sbc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint];
        CHECK(sview != nil && sview.heap == shared);
        check_shared_bytes(sbc, 0, sview);

        // One slice of an array, which is a view of the alias of the whole array.
        id<MTLTexture> array = [shared newTextureWithDescriptor:bc1_descriptor(MTLStorageModeShared, 1, 4)
                                                         offset:0x40000];
        CHECK(array != nil);
        id<MTLTexture> slice2 = [array newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                                                         textureType:MTLTextureType2D
                                                              levels:NSMakeRange(0, 1)
                                                              slices:NSMakeRange(2, 1)];
        CHECK(slice2 != nil && slice2.textureType == MTLTextureType2D && slice2.width == 32);
        CHECK(slice2.parentTexture != nil && slice2.parentTexture.heap == shared);
        CHECK(slice2.parentTexture.arrayLength == 4);
        check_shared_bytes(array, 2, slice2);
    }
    CHECK(stats().bc_unaliasable == 0);
}

// A view of a BC texture with a full mip chain, which has no alias.
static id<MTLTexture> view_of_mipmapped(id<MTLDevice> dev) {
    id<MTLHeap> heap = placement_heap(dev, MTLStorageModePrivate);
    CHECK(heap != nil);
    id<MTLTexture> bc = [heap newTextureWithDescriptor:bc1_descriptor(MTLStorageModePrivate, 8, 1) offset:0x10000];
    CHECK(bc != nil);
    return [bc newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                                 textureType:MTLTextureType2D
                                      levels:NSMakeRange(0, 1)
                                      slices:NSMakeRange(0, 1)
                                     swizzle:MTLTextureSwizzleChannelsDefault];
}

static void blit_frame(id<MTLCommandBuffer> cb, id<MTLTexture> staging, id<MTLTexture> shared) {
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromTexture:staging sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(3840, 2160, 1)
                toTexture:shared destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
}

static void q4_commit(id q4, id cb4, id allocator) {
    ((void (*)(id, SEL, id))objc_msgSend)(cb4, sel_registerName("beginCommandBufferWithAllocator:"), allocator);
    ((void (*)(id, SEL))objc_msgSend)(cb4, sel_registerName("endCommandBuffer"));
    id one[1] = { cb4 };
    ((void (*)(id, SEL, id *, NSUInteger, id))objc_msgSend)(q4, sel_registerName("commit:count:options:"), one, 1, nil);
}

// Waits until the Metal 4 queue has run everything committed to it so far, at most `seconds`.
static bool q4_drained(id<MTLDevice> dev, id q4, int seconds) {
    id<MTLSharedEvent> done = [dev newSharedEvent];
    ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(q4, sel_registerName("signalEvent:value:"), done, 1);
    for (int t = 0; t < seconds * 200 && done.signaledValue < 1; t++) usleep(5000);
    return done.signaledValue == 1;
}

// Cross-queue MTLSharedEvent video sync (D3D11 blit -> shareable 4K BGRA8 <-> MTL4 queue).
static void check_video_sync(id<MTLDevice> dev) {
    MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:3840
                                                                                 height:2160
                                                                              mipmapped:NO];
    sd.storageMode = MTLStorageModeShared;
    id<MTLTexture> staging = [dev newTextureWithDescriptor:sd];
    CHECK(staging != nil);

    MTLTextureDescriptor *shd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                   width:3840
                                                                                  height:2160
                                                                               mipmapped:NO];
    shd.storageMode = MTLStorageModePrivate;
    shd.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
    id<MTLTexture> sharedTex = [dev newSharedTextureWithDescriptor:shd];
    CHECK(sharedTex != nil && sharedTex.isShareable);

    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    SEL q4Sel = sel_registerName("newMTL4CommandQueue");
    id q4 = [dev respondsToSelector:q4Sel] ? ((id (*)(id, SEL))objc_msgSend)(dev, q4Sel) : nil;
    id allocator = q4 ? ((id (*)(id, SEL))objc_msgSend)(dev, sel_registerName("newCommandAllocator")) : nil;
    id cb4 = q4 ? ((id (*)(id, SEL))objc_msgSend)(dev, sel_registerName("newCommandBuffer")) : nil;
    bool metal4 = q4 && allocator && cb4;

    uint32_t armed = stats().armed;
    CHECK(armed & ATHENA_MSFS_D3DM_ARMED_BLIT);
    CHECK(armed & ATHENA_MSFS_D3DM_ARMED_COMMIT);
    CHECK(armed & ATHENA_MSFS_D3DM_ARMED_WATCHDOG);
    if (metal4) CHECK(armed & ATHENA_MSFS_D3DM_ARMED_MTL4_COMMIT_OPTS);
    CHECK(stats().sync_active == 0);

    // Four frames, every other one from a command buffer that is already enqueued, each followed
    // by a commit on the Metal 4 queue.
    for (int i = 0; i < 4; i++) {
        id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
        if (i % 2 == 1) [cb3 enqueue];
        blit_frame(cb3, staging, sharedTex);
        [cb3 commit];
        if (metal4) q4_commit(q4, cb4, allocator);
        [cb3 waitUntilCompleted];
        CHECK(cb3.status == MTLCommandBufferStatusCompleted);
    }
    if (metal4) CHECK(q4_drained(dev, q4, 5));

    // Each commit took a value, in turn, and every value was signalled without the watchdog.
    struct athena_msfs_d3dmetal_stats s = stats();
    CHECK(s.sync_active == 1 && s.sync_activations == 1);
    CHECK(s.writer_commits == 4);
    CHECK(s.reader_commits == (metal4 ? 4u : 0u));
    CHECK(s.sequence == (metal4 ? 8u : 4u));
    for (int t = 0; t < 200 && stats().signaled < s.sequence; t++) usleep(5000);
    CHECK(stats().signaled == s.sequence);
    CHECK(stats().forced_signals == 0);

    // A writer that never gets to signal its value: it waits on an event of its own first. What
    // is committed behind it runs once the watchdog signals in its place.
    id<MTLSharedEvent> never = [dev newSharedEvent];
    id<MTLCommandQueue> stalledQueue = [dev newCommandQueue];
    id<MTLCommandBuffer> stalled = [stalledQueue commandBuffer];
    [stalled encodeWaitForEvent:never value:1];
    blit_frame(stalled, staging, sharedTex);
    [stalled commit];

    if (metal4) {
        q4_commit(q4, cb4, allocator);
        CHECK(q4_drained(dev, q4, 5));
    } else {
        id<MTLCommandBuffer> behind = [q3 commandBuffer];
        blit_frame(behind, staging, sharedTex);
        [behind commit];
        [behind waitUntilCompleted];
        CHECK(behind.status == MTLCommandBufferStatusCompleted);
    }
    CHECK(stats().forced_signals >= 1);
    CHECK(stalled.status != MTLCommandBufferStatusCompleted);
    never.signaledValue = 1;
    [stalled waitUntilCompleted];
    CHECK(stalled.status == MTLCommandBufferStatusCompleted);

    // With no more frames, the sync goes idle and a commit takes no value.
    for (int t = 0; t < 60 && stats().sync_active; t++) usleep(50000);
    CHECK(stats().sync_active == 0);
    uint64_t sequence = stats().sequence;
    if (metal4) {
        q4_commit(q4, cb4, allocator);
        CHECK(q4_drained(dev, q4, 5));
    }
    id<MTLCommandBuffer> plain = [q3 commandBuffer];
    [plain commit];
    [plain waitUntilCompleted];
    CHECK(stats().sequence == sequence);
}

static void exit_42(int sig) {
    (void)sig;
    _exit(42);
}

int main(int argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "alias-and-sync";
    @autoreleasepool {
        read_stats = (void (*)(struct athena_msfs_d3dmetal_stats *))dlsym(RTLD_DEFAULT, "athena_msfs_d3dmetal_stats");
        CHECK(read_stats != NULL);

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            printf("SKIP (%s): no Metal device available\n", mode);
            return strcmp(mode, "stock") == 0 ? 42 : 0;
        }
        // A virtual machine's GPU (GitHub's runners) is not the one these fixes are for: the
        // library armed on it without failing, which is all that is checked there.
        if ([dev.name containsString:@"Paravirtual"] || !dev.supportsBCTextureCompression) {
            printf("SKIP (%s): %s is not an Apple GPU with BC textures, armed=0x%x\n",
                   mode, dev.name.UTF8String, stats().armed);
            return strcmp(mode, "stock") == 0 ? 42 : 0;
        }

        uint32_t views = ATHENA_MSFS_D3DM_ARMED_VIEW_SWIZZLE | ATHENA_MSFS_D3DM_ARMED_VIEW_RANGED |
                         ATHENA_MSFS_D3DM_ARMED_VIEW_FORMAT;
        CHECK((stats().armed & views) == views);

        if (strcmp(mode, "alias-and-sync") == 0) {
            check_alias(dev);
            check_video_sync(dev);
        } else if (strcmp(mode, "detached") == 0) {
            id<MTLTexture> view = view_of_mipmapped(dev);
            CHECK(view != nil && view.heap == nil);
            CHECK(view.pixelFormat == MTLPixelFormatRGBA16Uint && view.width == 32);
            CHECK(stats().bc_unaliasable == 1 && stats().bc_aliased == 0);
        } else if (strcmp(mode, "stock") == 0) {
            signal(SIGABRT, exit_42);
            id<MTLTexture> view = view_of_mipmapped(dev);
            fprintf(stderr, "FAIL: Metal made a BC1 -> RGBA16Uint view (%p)\n", (void *)view);
            return 1;
        } else {
            fprintf(stderr, "unknown mode %s\n", mode);
            return 2;
        }
        printf("PASS (%s)\n", mode);
    }
    return 0;
}
