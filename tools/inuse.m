// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  inuse.m
//
//  inuse <plug-in bundle>: what another program sees of memory that a command buffer reads, between its commit and its end,
//  without a kext (V3DPRETEND: jobs are said to be done). With V3DSLOWJOBS=<ms> each command buffer waits so long first, so
//  that there is a between to look at. Four checks:
//
//  1. An IOSurface that a committed command buffer reads (a blit from its texture) is in use (IOSurfaceIsInUse) until the buffer's
//     work is done: a program that draws windows takes a surface that is not in use for its next frame. A Mac's driver holds the
//     surfaces of every waiting command buffer. On a Raspberry Pi 5, with command buffers run apart from the committing
//     thread (V3DASYNC=1), WindowServer's windows lost their contents for a frame.
//  2. A texture alone does not hold its surface in use, nor does a command buffer that is done. A Mac's driver has it so. While a
//     texture did, WindowServer's display streams, which make a texture for each of their surfaces and take one that is not in
//     use for each frame, gave no frame: screen sharing was black.
//  3. After a command buffer that wrote into a surface its seed (IOSurfaceGetSeed) is one more, by which other programs see that it
//     changed; after one that only read it, the same. As a Mac's driver has it.
//  4. A buffer over the program's own memory (newBufferWithBytesNoCopy) that a blit copies from, released by the program right
//     after commit: its memory may go only when the command buffer no longer needs it (its deallocator), and the copy has the
//     bytes. On a Raspberry Pi 5 WindowServer fell in such a copy whose memory was gone.
//
//  Exit 0 when all hold.
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <mach/mach.h>
#import <stdatomic.h>
#import <unistd.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (id<MTLBuffer>)newBufferWithIOSurface:(IOSurfaceRef)surface;
- (BOOL)commitAndWaitUntilSubmitted;
@end

static _Atomic int gFreed;   // the deallocator ran
static _Atomic int gCopiedAtCompletion = -1, gCopiedAtSchedule = -1, gCompletedEarly = 0;

/// Whether the texture has the copy's bytes yet
static int copied(id<MTLTexture> t)
{
    uint8_t first[16];
    [t getBytes:first bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0];
    for (int i = 0; i < 16; i++) {
        if (first[i] != (uint8_t)(i * 7 + 3)) {
            return 0;
        }
    }
    return 1;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "inuse <plug-in bundle>\n");
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        [[NSBundle bundleWithPath:@(argv[1])] load];
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)device _setAcceleratorService:nil];
        [(id)device initLimits];
        [(id)device initFeatureQueries];
        [(id)device initWorkarounds];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int failed = 0;

        // 1. A surface read by a waiting command buffer
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{
            (id)kIOSurfaceWidth : @64, (id)kIOSurfaceHeight : @64, (id)kIOSurfaceBytesPerElement : @4,
            (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> fromSurface = [device newTextureWithDescriptor:d iosurface:surface plane:0];
        id<MTLBuffer> asBuffer = [(id)device newBufferWithIOSurface:surface];
        if (IOSurfaceIsInUse(surface)) {
            printf("inuse: FAILED: a surface is in use because it has a texture or a buffer over it\n");
            failed++;
        }
        if (asBuffer == nil) {
            printf("inuse: FAILED: no buffer over a surface\n");
            failed++;
        }
        asBuffer = nil;
        id<MTLTexture> into = [device newTextureWithDescriptor:d];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit copyFromTexture:fromSurface toTexture:into];
        [blit endEncoding];
        // known pixels in the surface, by which its copy is told
        IOSurfaceLock(surface, 0, NULL);
        for (int i = 0; i < 16; i++) {
            ((uint8_t *)IOSurfaceGetBaseAddress(surface))[i] = (uint8_t)(i * 7 + 3);
        }
        IOSurfaceUnlock(surface, 0, NULL);
        const uint32_t seed = IOSurfaceGetSeed(surface);
        // Metal gives a committed buffer to the driver from a thread of its own; Core Animation waits until it has, and so does this
        if (![(id)c commitAndWaitUntilSubmitted]) {
            [c waitUntilScheduled];
        }
        const BOOL inUse = IOSurfaceIsInUse(surface);
        const BOOL done = copied(into); // looked at after the use: a copy that is made in between is no failure
        [c waitUntilCompleted];
        if (!done && !inUse) {
            printf("inuse: FAILED: a surface that a waiting command buffer reads is not in use: its program would take it for its next frame\n");
            failed++;
        } else {
            printf("inuse: a surface read by a command buffer: %s\n", done ? "the copy was made when it was submitted" : "in use while it waits");
        }
        if (!copied(into)) {
            printf("inuse: FAILED: the surface's pixels were not copied\n");
            failed++;
        }
        if (IOSurfaceIsInUse(surface)) {
            printf("inuse: FAILED: the surface is still in use after the command buffer is done\n");
            failed++;
        }

        // the seed: the same after reading; one more after a pass that clears the surface, and after a copy into it
        if (IOSurfaceGetSeed(surface) != seed) {
            printf("inuse: FAILED: a surface that was only read has changed for other programs\n");
            failed++;
        }
        for (int k = 0; k < 2; k++) {
            const uint32_t before = IOSurfaceGetSeed(surface);
            @autoreleasepool {
                id<MTLCommandBuffer> writing = [queue commandBuffer];
                if (k == 0) {
                    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.colorAttachments[0].texture = fromSurface;
                    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    [[writing renderCommandEncoderWithDescriptor:pass] endEncoding];
                } else {
                    id<MTLBlitCommandEncoder> b = [writing blitCommandEncoder];
                    [b copyFromTexture:into toTexture:fromSurface];
                    [b endEncoding];
                }
                [writing commit];
                [writing waitUntilCompleted];
            }
            if (IOSurfaceGetSeed(surface) != before + 1) {
                printf("inuse: FAILED: after %s a surface other programs see %d changes of it, not 1\n", k == 0 ? "a pass that clears" : "a copy into",
                       (int)(IOSurfaceGetSeed(surface) - before));
                failed++;
            }
        }
        if (failed == 0) {
            printf("inuse: a surface is free with a texture over it, and changes once with each command buffer that writes it\n");
        }
        c = nil;
        blit = nil;
        fromSurface = nil;

        // 4. A buffer over the program's memory, released right after commit
        const NSUInteger bytes = 64 * 64 * 4;
        vm_address_t memory = 0;
        vm_allocate(mach_task_self(), &memory, bytes, VM_FLAGS_ANYWHERE);
        for (NSUInteger i = 0; i < bytes; i++) {
            ((uint8_t *)memory)[i] = (uint8_t)(i * 7 + 3);
        }
        id<MTLTexture> target = [device newTextureWithDescriptor:d];
        id<MTLCommandBuffer> c2 = [queue commandBuffer];
        @autoreleasepool {
            id<MTLBuffer> source = [device newBufferWithBytesNoCopy:(void *)memory length:bytes options:MTLResourceStorageModeShared
                                                       deallocator:^(void *pointer, NSUInteger length) {
                                                           atomic_store(&gFreed, 1);
                                                           vm_deallocate(mach_task_self(), (vm_address_t)pointer, length);
                                                       }];
            id<MTLBlitCommandEncoder> b2 = [c2 blitCommandEncoder];
            [b2 copyFromBuffer:source sourceOffset:0 sourceBytesPerRow:64 * 4 sourceBytesPerImage:bytes sourceSize:MTLSizeMake(64, 64, 1)
                     toTexture:target destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            [b2 endEncoding];
            // 3. When the program is told that the buffer is scheduled and done: done only once the copy is
            [c2 addScheduledHandler:^(id<MTLCommandBuffer> scheduled) {
                atomic_store(&gCopiedAtSchedule, copied(target));
            }];
            [c2 addCompletedHandler:^(id<MTLCommandBuffer> finished) {
                atomic_store(&gCopiedAtCompletion, copied(target));
            }];
            [c2 commit];
            if (c2.status == MTLCommandBufferStatusCompleted && !copied(target)) {
                atomic_store(&gCompletedEarly, 1);
            }
            source = nil; // the program lets go of it at once
        }
        [c2 waitUntilCompleted];
        NSMutableData *got = [NSMutableData dataWithLength:bytes];
        [target getBytes:got.mutableBytes bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
        BOOL same = YES;
        for (NSUInteger i = 0; i < bytes && same; i++) {
            same = ((const uint8_t *)got.bytes)[i] == (uint8_t)(i * 7 + 3);
        }
        // its memory may go as soon as the copy is done, before the completion handlers run (on their own queue)
        if (!same || atomic_load(&gFreed) != 1) {
            printf("inuse: FAILED: a buffer released after commit: %s\n", !same ? "the copy does not have its bytes" : "its memory was never given back");
            failed++;
        } else {
            printf("inuse: a buffer released after commit: copied, then its memory given back\n");
        }
        // the handlers run on the queue for completions: give them a moment
        for (int k = 0; k < 100 && atomic_load(&gCopiedAtCompletion) < 0; k++) {
            usleep(10000);
        }
        if (atomic_load(&gCopiedAtCompletion) != 1 || atomic_load(&gCompletedEarly)) {
            printf("inuse: FAILED: the program is told that the buffer is done before the copy is (handler %d, status %d)\n",
                   atomic_load(&gCopiedAtCompletion), atomic_load(&gCompletedEarly));
            failed++;
        } else {
            printf("inuse: done is said after the copy (when scheduled the copy was %s)\n", atomic_load(&gCopiedAtSchedule) == 1 ? "done" : "not yet done");
        }
        printf("inuse: %s\n", failed == 0 ? "all hold" : "FAILED");
        return failed == 0 ? 0 : 1;
    }
}
