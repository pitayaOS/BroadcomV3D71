// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  places.m
//
//  places: resources of a heap that lie at the same place, one after the other or together, as a program places them itself or has made them aliasable. What is written through one texture
//  is in another of the same bytes, as MoltenVK counts on: it draws into a texture of three dimensions through one of several slices over the same memory. The first time that the other is
//  sampled, later, and after its copy for sampling was given back. And a texture that a kernel wrote, whose place was given to something else, leaves that alone.
//  With the V3D in software: see tools/places.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <Metal/Metal.h>

@interface NSObject (WhatTheDriverHas)
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds;
- (void)bringRows;
@end

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static unsigned gWrong;
enum { kSide = 48, kDeep = 4, kPlace = 1 << 20 };

static id<MTLHeap> heapOf(MTLHeapType type, NSUInteger size)
{
    MTLHeapDescriptor *d = [MTLHeapDescriptor new];
    d.type = type;
    d.size = size;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newHeapWithDescriptor:d];
}

static MTLTextureDescriptor *described(MTLTextureType type, NSUInteger many)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = kSide;
    d.depth = type == MTLTextureType3D ? many : 1;
    d.arrayLength = type == MTLTextureType2DArray ? many : 1;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModeShared;
    return d;
}

/// The colour of a slice at a time
static MTLClearColor colour(int time, NSUInteger slice)
{
    return MTLClearColorMake((time * 16 + slice) / 255.0, 0.2 * slice, 1 - 0.2 * slice, 1);
}

static id<MTLComputePipelineState> kernel(NSString *name);

/// By passes, or by a kernel
static void clear(id<MTLTexture> t, int time, BOOL drawn)
{
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const NSUInteger slices = MAX(t.arrayLength, t.depth);
    if (!drawn) {
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:kernel(t.textureType == MTLTextureType3D ? @"fills_deep" : t.textureType == MTLTextureType2DArray ? @"fills_sliced" : @"fills_flat")];
        [e setTexture:t atIndex:0];
        const float now = time;
        [e setBytes:&now length:4 atIndex:0];
        [e dispatchThreads:MTLSizeMake(kSide, kSide, slices) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        [c commit];
        [c waitUntilCompleted];
        return;
    }
    for (NSUInteger s = 0; s < slices; s++) {
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = t;
        t.textureType == MTLTextureType3D ? (p.colorAttachments[0].depthPlane = s) : (p.colorAttachments[0].slice = s);
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        p.colorAttachments[0].clearColor = colour(time, s);
        [[c renderCommandEncoderWithDescriptor:p] endEncoding];
    }
    [c commit];
    [c waitUntilCompleted];
}

static id<MTLComputePipelineState> kernel(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> k = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error];
    if (k == nil) {
        printf("places: FAILED: %s\n", error.description.UTF8String);
        exit(1);
    }
    return k;
}

/// What a kernel reads of it is as `clear` left it: these slices of what that wrote, from `first` on; time < 0: the bytes 0x3c
static void checkFrom(id<MTLTexture> t, int time, NSUInteger first, const char *what)
{
    const NSUInteger slices = MAX(t.arrayLength, t.depth);
    id<MTLBuffer> to = [gDevice newBufferWithLength:kSide * kSide * slices * 4 options:0];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(t.textureType == MTLTextureType3D ? @"deep" : t.textureType == MTLTextureType2DArray ? @"sliced" : @"flat")];
    [e setTexture:t atIndex:0];
    [e setBuffer:to offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(kSide, kSide, slices) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    const uint8_t *bytes = to.contents;
    for (NSUInteger s = 0; s < slices; s++) {
        const MTLClearColor k = colour(time, first + s);
        const uint8_t of[4] = {(uint8_t)lround(k.red * 255), (uint8_t)lround(k.green * 255), (uint8_t)lround(k.blue * 255), 255}, filled[4] = {0x3c, 0x3c, 0x3c, 0x3c}, *const want = time < 0 ? filled : of;
        for (NSUInteger i = 0; i < kSide * kSide; i++, bytes += 4) {
            if (memcmp(bytes, want, 4) != 0) {
                gWrong++;
                printf("places: WRONG: %s: slice %lu, pixel %lu, %lu: %02x%02x%02x%02x, not %02x%02x%02x%02x\n", what, (unsigned long)s, (unsigned long)i % kSide, (unsigned long)i / kSide, bytes[0], bytes[1],
                       bytes[2], bytes[3], want[0], want[1], want[2], want[3]);
                return;
            }
        }
    }
}

static void check(id<MTLTexture> t, int time, const char *what)
{
    checkFrom(t, time, 0, what);
}

/// A kernel wrote a texture of slices, and it is let go of before anybody has looked. A texture over one of its slices has what was there; and a buffer that is made there then is the program's to write
static void gone(void)
{
    const NSUInteger slice = [gDevice heapTextureSizeAndAlignWithDescriptor:described(MTLTextureType2DArray, 3)].size - [gDevice heapTextureSizeAndAlignWithDescriptor:described(MTLTextureType2DArray, 2)].size;
    for (int filled = 0; filled < 2; filled++) {
        for (NSUInteger which = 0; which < 3; which += 2) {
            id<MTLHeap> heap = heapOf(MTLHeapTypePlacement, kPlace);
            id<MTLTexture> all = [heap newTextureWithDescriptor:described(MTLTextureType2DArray, 3) offset:0], one = [heap newTextureWithDescriptor:described(MTLTextureType2D, 1) offset:which * slice];
            @autoreleasepool {
                clear(all, 6, NO);
            }
            all = nil;
            id<MTLBuffer> buffer = filled ? [heap newBufferWithLength:slice options:0 offset:which * slice] : nil;
            if (one == nil || (filled && buffer == nil)) {
                printf("places: FAILED: nothing over slice %lu\n", (unsigned long)which);
                exit(1);
            }
            memset(buffer.contents, 0x3c, buffer.length);
            char text[200];
            snprintf(text, sizeof(text), "a texture over slice %lu of one that a kernel wrote and that is gone%s", (unsigned long)which, filled ? ", after the processor filled a buffer there" : "");
            checkFrom(one, filled ? -1 : 6, which, text);
            for (NSUInteger k = 0; k < buffer.length; k++) {
                if (((const uint8_t *)buffer.contents)[k] != 0x3c) {
                    gWrong++;
                    printf("places: WRONG: a texture that is gone wrote over the buffer in its place, byte %lu\n", (unsigned long)k);
                    break;
                }
            }
        }
    }
}

/// `one` is sampled, `other` written, both over the same bytes of a heap
static void together(MTLTextureType one, MTLTextureType other, NSUInteger many, BOOL drawn, const char *how)
{
    char text[300], what[200];
    snprintf(what, sizeof(what), "%s, by %s", how, drawn ? "passes" : "kernels");
    id<MTLHeap> heap = heapOf(MTLHeapTypePlacement, kPlace);
    id<MTLTexture> a = [heap newTextureWithDescriptor:described(one, many) offset:0], b = [heap newTextureWithDescriptor:described(other, many) offset:0];
    snprintf(text, sizeof(text), "%s, sampled for the first time", what);
    clear(b, 1, drawn);
    check(a, 1, text);
    snprintf(text, sizeof(text), "%s, sampled again after it was written again", what);
    clear(b, 2, drawn);
    check(a, 2, text);
    snprintf(text, sizeof(text), "%s, sampled after its copy was given back", what);
    [(id)gDevice dropCopiesUnusedFor:0];
    check(a, 2, text);
    snprintf(text, sizeof(text), "%s, written while it had no copy", what);
    [(id)gDevice dropCopiesUnusedFor:0];
    clear(b, 3, drawn);
    check(a, 3, text);
    snprintf(text, sizeof(text), "%s, sampled by a texture that was made after it was written", what);
    a = nil;
    a = [heap newTextureWithDescriptor:described(one, many) offset:0];
    check(a, 3, text);
    snprintf(text, sizeof(text), "%s, the other way round", what);
    clear(a, 4, drawn);
    check(b, 4, text);
}

/// A picture that a kernel wrote, and one buffer over all of the heap, of which something else writes another part: as MoltenVK has it, whose memory is a heap with a buffer over all of it, which
/// Vulkan's buffers are parts of
static void beside(MTLHeapType type, int how)
{
    static const char *const ways[] = {"a kernel", "a kernel by an address", "a fill", "a copy", "a fragment function"};
    char text[300];
    id<MTLHeap> heap = heapOf(type, kPlace);
    id<MTLTexture> t;
    id<MTLBuffer> all;
    if (type == MTLHeapTypePlacement) {
        all = [heap newBufferWithLength:kPlace options:0 offset:0];
        t = [heap newTextureWithDescriptor:described(MTLTextureType2D, 1) offset:kPlace / 2];
    } else { // what was there before may be written no more, but a residency set or a program that is careful still names it
        all = [heap newBufferWithLength:kPlace options:0];
        [all makeAliasable];
        t = [heap newTextureWithDescriptor:described(MTLTextureType2D, 1)];
    }
    clear(t, 7, NO);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint64_t address = all.gpuAddress + kPlace - 4096;
    if (how < 2) {
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:kernel(how == 0 ? @"counts" : @"counts_there")];
        how == 0 ? [e setBuffer:all offset:kPlace - 4096 atIndex:0] : [e setBytes:&address length:8 atIndex:0];
        [e useResource:all usage:MTLResourceUsageWrite];
        [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [e endEncoding];
    } else if (how < 4) {
        id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
        how == 2 ? [b fillBuffer:all range:NSMakeRange(kPlace - 4096, 256) value:9] : [b copyFromBuffer:all sourceOffset:kPlace - 8192 toBuffer:all destinationOffset:kPlace - 4096 size:256];
        [b endEncoding];
    } else {
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        id<MTLTexture> other = [gDevice newTextureWithDescriptor:described(MTLTextureType2D, 1)];
        p.colorAttachments[0].texture = other;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"all"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"puts"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
        [e setRenderPipelineState:[gDevice newRenderPipelineStateWithDescriptor:d error:NULL]];
        [e setFragmentBuffer:all offset:kPlace - 4096 atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    }
    [c commit];
    [c waitUntilCompleted];
    snprintf(text, sizeof(text), "a texture that a kernel wrote%s, after %s wrote another part of a buffer over all of the heap", type == MTLHeapTypePlacement ? "" : " in the place of a buffer that was made aliasable", ways[how]);
    check(t, 7, text);
}

static void aliased(void) // a kernel's picture, whose place then is a buffer's
{
    id<MTLHeap> heap = heapOf(MTLHeapTypeAutomatic, kPlace);
    id<MTLTexture> t = [heap newTextureWithDescriptor:described(MTLTextureType2D, 1)];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"writes")];
    [e setTexture:t atIndex:0];
    [e dispatchThreads:MTLSizeMake(kSide, kSide, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    [t makeAliasable];
    id<MTLBuffer> b = [heap newBufferWithLength:kSide * kSide * 4 options:0];
    if (b == nil || b.heapOffset != t.heapOffset) {
        printf("places: FAILED: the place of a texture that is aliasable is not given again\n");
        exit(1);
    }
    memset(b.contents, 0x3c, b.length);
    [(id)gDevice dropCopiesUnusedFor:0];
    t = nil;
    c = nil;
    e = nil;
    [(id)gDevice dropCopiesUnusedFor:0];
    id<MTLBuffer> second = [heap newBufferWithLength:kSide * kSide * 4 options:0];
    if (second.heapOffset == b.heapOffset) {
        gWrong++;
        printf("places: WRONG: a place is given away twice\n");
    }
    for (NSUInteger k = 0; k < b.length; k++) {
        if (((const uint8_t *)b.contents)[k] != 0x3c) {
            gWrong++;
            printf("places: WRONG: a texture that was made aliasable wrote over the buffer in its place, byte %lu\n", (unsigned long)k);
            break;
        }
    }
}

int main(void)
{
    @autoreleasepool {
        gDevice = anyV3D();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "kernel void flat(texture2d<float> t [[texture(0)]], device uchar4 *to [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { to[k.x + 48 * k.y] = uchar4(round(t.read(k.xy) * 255)); }"
            "kernel void sliced(texture2d_array<float> t [[texture(0)]], device uchar4 *to [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { to[k.x + 48 * k.y + 2304 * k.z] = uchar4(round(t.read(k.xy, k.z) * 255)); }"
            "kernel void deep(texture3d<float> t [[texture(0)]], device uchar4 *to [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { to[k.x + 48 * k.y + 2304 * k.z] = uchar4(round(t.read(k) * 255)); }"
            "float4 at(float now, uint s) { return float4((now * 16 + s) / 255, 0.2f * s, 1 - 0.2f * s, 1); }"
            "kernel void fills_flat(texture2d<float, access::write> t [[texture(0)]], constant float &now [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { t.write(at(now, 0), k.xy); }"
            "kernel void fills_sliced(texture2d_array<float, access::write> t [[texture(0)]], constant float &now [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { t.write(at(now, k.z), k.xy, k.z); }"
            "kernel void fills_deep(texture3d<float, access::write> t [[texture(0)]], constant float &now [[buffer(0)]], uint3 k [[thread_position_in_grid]]) { t.write(at(now, k.z), k); }"
            "kernel void counts(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = k; }"
            "struct There { device uint *to; };"
            "kernel void counts_there(constant There &there [[buffer(0)]], uint k [[thread_position_in_grid]]) { there.to[k] = k; }"
            "vertex float4 all(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }"
            "fragment float4 puts(float4 p [[position]], device uint *to [[buffer(0)]]) { to[uint(p.x)] = 5; return 1; }"
            "kernel void writes(texture2d<float, access::write> t [[texture(0)]], uint2 k [[thread_position_in_grid]]) { t.write(float4(1, 0.5, k.x / 48.0, 1), k); }" options:nil error:&error];
        if (gLibrary == nil) {
            printf("places: FAILED: %s\n", error == nil ? "no V3D" : error.description.UTF8String);
            return 1;
        }
        for (int drawn = 1; drawn >= 0; drawn--) {
            together(MTLTextureType2D, MTLTextureType2D, 1, drawn, "a texture written through another one like it");
            together(MTLTextureType3D, MTLTextureType2DArray, kDeep, drawn, "a texture of three dimensions written through one of slices");
            together(MTLTextureType2DArray, MTLTextureType3D, kDeep, drawn, "a texture of slices written through one of three dimensions");
        }
        for (int how = 0; how < 5; how++) {
            beside(MTLHeapTypePlacement, how);
            beside(MTLHeapTypeAutomatic, how);
        }
        aliased();
        gone();
        printf("places: %s\n", gWrong == 0 ? "ok" : "WRONG");
        return gWrong != 0;
    }
}
