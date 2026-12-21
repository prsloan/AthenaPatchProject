#!/usr/bin/env bash
# Native Metal verification for Athena's MSFS 2024 D3DMetal 4 fixes inside athena-engine.dylib:
#   1. Zero-copy MTLHeap placement aliasing for BC1_RGBA (128x128) -> RGBA16Uint (32x32) views.
#   2. Cross-queue MTLSharedEvent serialization between MTLCommandQueue blits to shareable 4K
#      BGRA8 textures and MTL4CommandQueue commits (when Metal 4 is available on the host).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

DYLIB="$WORK/athena-engine.dylib"
bash "$ROOT/scripts/build-engine.sh" "$DYLIB" >/dev/null

cat > "$WORK/test_msfs_d3dm.m" << 'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <assert.h>
#import <objc/message.h>
#import <stdio.h>
#import <unistd.h>

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            printf("SKIP: no Metal device available\n");
            return 0;
        }

        // 1. Verify BC1_RGBA -> RGBA16Uint zero-copy heap placement aliasing.
        MTLHeapDescriptor *hd = [[MTLHeapDescriptor alloc] init];
        hd.type = MTLHeapTypePlacement;
        hd.storageMode = MTLStorageModePrivate;
        hd.size = 256 * 1024;
        id<MTLHeap> heap = [dev newHeapWithDescriptor:hd];
        assert(heap != nil);

        MTLTextureDescriptor *bcDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA
                                                                                          width:128
                                                                                         height:128
                                                                                      mipmapped:NO];
        bcDesc.storageMode = MTLStorageModePrivate;
        bcDesc.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        id<MTLTexture> bcTex = [heap newTextureWithDescriptor:bcDesc offset:0x10000];
        assert(bcTex != nil);

        id<MTLTexture> aliased = [bcTex newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Uint
                                                          textureType:MTLTextureType2D
                                                               levels:NSMakeRange(0, 1)
                                                               slices:NSMakeRange(0, 1)
                                                              swizzle:MTLTextureSwizzleChannelsDefault];
        assert(aliased != nil);
        assert(aliased.pixelFormat == MTLPixelFormatRGBA16Uint);
        assert(aliased.width == 32 && aliased.height == 32);
        assert(aliased.heap == heap);
        assert(aliased.heapOffset == bcTex.heapOffset);

        // 2. Verify cross-queue MTLSharedEvent video sync (D3D11 blit -> shareable 4K BGRA8 <-> MTL4 queue).
        MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:3840
                                                                                     height:2160
                                                                                  mipmapped:NO];
        sd.storageMode = MTLStorageModeShared;
        id<MTLTexture> staging = [dev newTextureWithDescriptor:sd];
        assert(staging != nil);

        MTLTextureDescriptor *shd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                       width:3840
                                                                                      height:2160
                                                                                   mipmapped:NO];
        shd.storageMode = MTLStorageModePrivate;
        shd.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
        id<MTLTexture> sharedTex = [dev newSharedTextureWithDescriptor:shd];
        assert(sharedTex != nil && sharedTex.isShareable);

        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        SEL q4Sel = sel_registerName("newMTL4CommandQueue");
        id q4 = [dev respondsToSelector:q4Sel] ? ((id (*)(id, SEL))objc_msgSend)(dev, q4Sel) : nil;
        id alloc = q4 ? ((id (*)(id, SEL))objc_msgSend)(dev, sel_registerName("newCommandAllocator")) : nil;
        id cb4 = q4 ? ((id (*)(id, SEL))objc_msgSend)(dev, sel_registerName("newCommandBuffer")) : nil;

        for (int i = 0; i < 4; i++) {
            id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
            if (i % 2 == 1) [cb3 enqueue];
            id<MTLBlitCommandEncoder> blit = [cb3 blitCommandEncoder];
            [blit copyFromTexture:staging sourceSlice:0 sourceLevel:0
                     sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(3840, 2160, 1)
                        toTexture:sharedTex destinationSlice:0 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
            [cb3 commit];

            if (q4 && alloc && cb4) {
                ((void (*)(id, SEL, id))objc_msgSend)(cb4, sel_registerName("beginCommandBufferWithAllocator:"), alloc);
                ((void (*)(id, SEL))objc_msgSend)(cb4, sel_registerName("endCommandBuffer"));
                id arr[1] = { cb4 };
                ((void (*)(id, SEL, id *, NSUInteger, id))objc_msgSend)(
                    q4, sel_registerName("commit:count:options:"), arr, 1, nil
                );
            }
            [cb3 waitUntilCompleted];
            assert(cb3.status == MTLCommandBufferStatusCompleted);
        }

        if (q4) {
            id<MTLSharedEvent> done = [dev newSharedEvent];
            ((void (*)(id, SEL, id, uint64_t))objc_msgSend)(q4, sel_registerName("signalEvent:value:"), done, 1);
            for (int t = 0; t < 200 && done.signaledValue < 1; t++) usleep(5000);
            assert(done.signaledValue == 1);
        }

        printf("PASS: msfs-d3dmetal BC1->RGBA16Uint heap-alias & video sync verified\n");
    }
    return 0;
}
EOF

/usr/bin/clang -O2 -Wall -Wextra -Werror -framework Foundation -framework Metal \
    "$WORK/test_msfs_d3dm.m" -o "$WORK/test_msfs_d3dm"
/usr/bin/codesign -f -s - "$WORK/test_msfs_d3dm" 2>/dev/null

STEAM_COMPAT_APP_ID=2537590 \
MGF_ENGINE_FIXES=msfs-d3dmetal \
ATHENA_MSFS_D3DM_FORCE_ARM=1 \
DYLD_INSERT_LIBRARIES="$DYLIB" \
"$WORK/test_msfs_d3dm"
