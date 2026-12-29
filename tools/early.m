// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  early.m
//
//  early <plug-in bundle>: a commit returns before the work is done, as Metal's base class hands the buffer to the driver on a thread of its own.
//  Without a kext (V3DPRETEND), with copies that the CPU makes. The tool sets V3DSLOWJOBS=5: each command buffer waits so long first.
//
//  1. Order: 60 rounds of command buffers on one queue, each reading what the one before it wrote, some with an IOSurface among them.
//  2. A plain commit returns early. The private commitAndWaitUntilSubmitted of Core Animation does not, but with V3DASYNC=1.
//  3. That a buffer is scheduled is said before that it is done, in the buffers' order, and a handler may commit another.
//  4. Two threads commit to a queue each, and none stands still.
//  5. A queue that is let go right after its last commit: the work is done all the same.
//
//  Exit 0 when all hold; it ends by SIGALRM if something stands still.
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <stdatomic.h>
#import <unistd.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (BOOL)commitAndWaitUntilSubmitted;
@end

enum { kBytes = 64 * 64 * 4 };
static int gFailed;

static void check(BOOL holds, NSString *what)
{
    printf("early: %s%s\n", holds ? "" : "FAILED: ", what.UTF8String);
    gFailed += !holds;
}

static double milliseconds(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static id<MTLTexture> plain(id<MTLDevice> device, IOSurfaceRef *surface)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    if (surface == NULL) {
        return [device newTextureWithDescriptor:d];
    }
    *surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{
        (id)kIOSurfaceWidth : @64, (id)kIOSurfaceHeight : @64, (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    return [device newTextureWithDescriptor:d iosurface:*surface plane:0];
}

/// A committed buffer that copies one texture into another
static id<MTLCommandBuffer> copy(id<MTLCommandQueue> queue, id<MTLTexture> from, id<MTLTexture> to)
{
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
    [blit copyFromTexture:from toTexture:to];
    [blit endEncoding];
    return buffer;
}

/// `rounds` times: bytes of the round's own go through a chain of textures, a surface among them, into a place of the round's own
static NSUInteger chain(id<MTLDevice> device, id<MTLCommandQueue> queue, unsigned rounds)
{
    IOSurfaceRef surface;
    id<MTLTexture> a = plain(device, NULL), b = plain(device, NULL), shown = plain(device, &surface), c = plain(device, NULL);
    id<MTLBuffer> into = [device newBufferWithLength:rounds * kBytes options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> last;
    for (unsigned k = 0; k < rounds; k++) {
        @autoreleasepool {
            id<MTLBuffer> source = [device newBufferWithLength:kBytes options:MTLResourceStorageModeShared];
            memset(source.contents, (int)(k * 37 + 11) & 255, kBytes);
            id<MTLCommandBuffer> first = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [first blitCommandEncoder];
            [blit copyFromBuffer:source sourceOffset:0 sourceBytesPerRow:256 sourceBytesPerImage:kBytes sourceSize:MTLSizeMake(64, 64, 1) toTexture:a
                 destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
            [first commit];
            [copy(queue, a, b) commit];
            const BOOL seen = k % 3 != 1;
            if (seen) {
                [copy(queue, b, shown) commit];
                [copy(queue, shown, c) commit];
            } else {
                [copy(queue, b, c) commit];
            }
            last = [queue commandBuffer];
            blit = [last blitCommandEncoder];
            [blit copyFromTexture:c sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:into
                destinationOffset:k * kBytes destinationBytesPerRow:256 destinationBytesPerImage:kBytes];
            [blit endEncoding];
            [last commit];
        }
    }
    [last waitUntilCompleted];
    NSUInteger wrong = 0;
    for (NSUInteger i = 0; i < rounds * kBytes; i++) {
        wrong += ((const uint8_t *)into.contents)[i] != (uint8_t)((i / kBytes) * 37 + 11);
    }
    CFRelease(surface);
    return wrong;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "early <plug-in bundle>\n");
            return 2;
        }
        alarm(60);
        setenv("V3DPRETEND", "1", 1);
        setenv("V3DSLOWJOBS", "5", 1);
        const BOOL waits = getenv("V3DASYNC") == NULL;
        [[NSBundle bundleWithPath:@(argv[1])] load];
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)device _setAcceleratorService:nil];
        [(id)device initLimits];
        [(id)device initFeatureQueries];
        [(id)device initWorkarounds];
        id<MTLCommandQueue> queue = [device newCommandQueue];

        const NSUInteger wrong = chain(device, queue, 60);
        check(wrong == 0, [NSString stringWithFormat:@"60 rounds of buffers with and without a surface, %lu bytes wrong", (unsigned long)wrong]);

        IOSurfaceRef surface;
        id<MTLTexture> a = plain(device, NULL), b = plain(device, NULL), shown = plain(device, &surface);
        double began = milliseconds();
        id<MTLCommandBuffer> buffer = copy(queue, a, b);
        [buffer commit];
        const double unseen = milliseconds() - began;
        [buffer waitUntilCompleted];
        const double whole = milliseconds() - began;
        check(unseen < 3 && whole >= 5,
              [NSString stringWithFormat:@"a commit returned after %.2f ms, its work took %.2f", unseen, whole]);
        [copy(queue, a, b) commit]; // which the next has to wait for
        began = milliseconds();
        buffer = copy(queue, b, shown);
        const BOOL submitted = [(id)buffer commitAndWaitUntilSubmitted];
        const double seen = milliseconds() - began;
        const BOOL done = !IOSurfaceIsInUse(surface);
        [buffer waitUntilCompleted];
        check(submitted && (waits ? seen >= 5 && done : seen < 3),
              [NSString stringWithFormat:@"commitAndWaitUntilSubmitted returned after %.2f ms, the surface %s", seen, done ? "free" : "in use"]);

        NSMutableArray<NSString *> *told = [NSMutableArray array], *expected = [NSMutableArray array];
        dispatch_group_t all = dispatch_group_create();
        for (int k = 0; k < 8; k++) {
            buffer = copy(queue, k % 4 == 3 ? shown : a, b);
            [expected addObjectsFromArray:@[[NSString stringWithFormat:@"%d scheduled", k], [NSString stringWithFormat:@"%d done", k]]];
            dispatch_group_enter(all);
            [buffer addScheduledHandler:^(id<MTLCommandBuffer> one) {
                @synchronized(told) {
                    [told addObject:[NSString stringWithFormat:@"%d scheduled", k]];
                }
                if (k == 1) {
                    [copy(queue, b, shown) commit];
                }
            }];
            [buffer addCompletedHandler:^(id<MTLCommandBuffer> one) {
                @synchronized(told) {
                    [told addObject:[NSString stringWithFormat:@"%d done", k]];
                }
                if (k == 2) {
                    [copy(queue, b, shown) commit];
                }
                dispatch_group_leave(all);
            }];
            [buffer commit];
        }
        dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
        BOOL ordered = told.count == expected.count;
        for (int k = 0; k < 8 && ordered; k++) {
            const NSUInteger one = [told indexOfObject:expected[2 * k]], two = [told indexOfObject:expected[2 * k + 1]];
            ordered = one < two && two != NSNotFound && (k == 0 || [told indexOfObject:expected[2 * k - 1]] < two);
        }
        check(ordered, [NSString stringWithFormat:@"8 buffers told of, scheduled before done and in order%@", ordered ? @"" : [@": " stringByAppendingString:[told componentsJoinedByString:@", "]]]);

        __block _Atomic NSUInteger bad = 0;
        dispatch_apply(2, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t which) {
            atomic_fetch_add(&bad, chain(device, [device newCommandQueue], 40));
        });
        check(atomic_load(&bad) == 0, [NSString stringWithFormat:@"two threads with a queue each, %lu bytes wrong", (unsigned long)atomic_load(&bad)]);

        id<MTLBuffer> from = [device newBufferWithLength:kBytes options:MTLResourceStorageModeShared], to = [device newBufferWithLength:kBytes options:MTLResourceStorageModeShared];
        memset(from.contents, 0x5a, kBytes);
        dispatch_semaphore_t gone = dispatch_semaphore_create(0);
        @autoreleasepool {
            id<MTLCommandQueue> brief = [device newCommandQueue];
            id<MTLCommandBuffer> one = [brief commandBuffer];
            id<MTLBlitCommandEncoder> blit = [one blitCommandEncoder];
            [blit copyFromBuffer:from sourceOffset:0 toBuffer:to destinationOffset:0 size:kBytes];
            [blit endEncoding];
            [one addCompletedHandler:^(id<MTLCommandBuffer> finished) {
                dispatch_semaphore_signal(gone);
            }];
            [one commit];
            brief = nil;
        }
        dispatch_semaphore_wait(gone, DISPATCH_TIME_FOREVER);
        check(memcmp(from.contents, to.contents, kBytes) == 0, @"a queue let go right after its commit: the copy is made");
        CFRelease(surface);
        printf("early: %s\n", gFailed == 0 ? "all hold" : "FAILED");
        return gFailed == 0 ? 0 : 1;
    }
}
