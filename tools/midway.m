// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  midway.m
//
//  midway: a program that reads what a command buffer wrote, and writes what it reads next, while the command buffer waits in its middle for an event: by a kernel, a draw and a blit, in memory of the
//  program's own, in a surface and in memory of the driver's. What was brought out of the processor's caches for the first half is brought again for the second. And the same with two queues, of which one
//  waits for the other. With the V3D in software that does not see the processor's caches: see tools/midway.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <Metal/Metal.h>

enum { kSide = 64, kNumbers = kSide * kSide };
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLComputePipelineState> gCopies, gToPicture, gFromPicture;
static id<MTLRenderPipelineState> gDraws;
static unsigned gWrong;

/// A buffer, or a picture of kSide x kSide numbers, and where the processor has it
struct Memory {
    __strong id<MTLBuffer> buffer;
    __strong id<MTLTexture> picture;
    IOSurfaceRef surface;
    NSUInteger row;
};

static struct Memory make(int kind) // 0: the driver's; 1: the program's; 2: the program's, as a picture; 3: a surface
{
    struct Memory m = {.row = kSide * 4};
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    if (kind == 3) {
        m.surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(kSide), (id)kIOSurfaceHeight : @(kSide), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        m.row = IOSurfaceGetBytesPerRow(m.surface);
        m.picture = [gDevice newTextureWithDescriptor:d iosurface:m.surface plane:0];
        return m;
    }
    if (kind == 0) {
        m.buffer = [gDevice newBufferWithLength:kNumbers * 4 options:0];
        return m;
    }
    mach_vm_address_t pages = 0;
    mach_vm_allocate(mach_task_self(), &pages, kNumbers * 4, VM_FLAGS_ANYWHERE);
    m.buffer = [gDevice newBufferWithBytesNoCopy:(void *)pages length:kNumbers * 4 options:0 deallocator:nil];
    m.picture = kind == 2 ? [m.buffer newTextureWithDescriptor:d offset:0 bytesPerRow:kSide * 4] : nil;
    return m;
}

static uint32_t *lines(struct Memory m, BOOL writes, void (^with)(uint32_t *bytes))
{
    m.surface != NULL ? IOSurfaceLock(m.surface, writes ? 0 : kIOSurfaceLockReadOnly, NULL) : 0;
    with(m.surface != NULL ? IOSurfaceGetBaseAddress(m.surface) : m.buffer.contents);
    m.surface != NULL ? IOSurfaceUnlock(m.surface, writes ? 0 : kIOSurfaceLockReadOnly, NULL) : 0;
    return NULL;
}

static uint32_t number(int time, uint32_t k)
{
    return (uint32_t)time * 100000 + k * 3;
}

static void fill(struct Memory m, int time)
{
    lines(m, YES, ^(uint32_t *bytes) {
        for (uint32_t k = 0; k < kNumbers; k++) {
            bytes[k / kSide * m.row / 4 + k % kSide] = number(time, k);
        }
    });
}

static void look(struct Memory m, int time, NSString *what)
{
    lines(m, NO, ^(uint32_t *bytes) {
        for (uint32_t k = 0; k < kNumbers; k++) {
            const uint32_t is = bytes[k / kSide * m.row / 4 + k % kSide];
            if (is != number(time, k) + 1) {
                gWrong++;
                printf("midway: WRONG: %s: number %u is %u, not %u\n", what.UTF8String, k, is, number(time, k) + 1);
                return;
            }
        }
    });
}

/// to = from + 1, by one of the ways. The blit adds nothing: a kernel does it after that, in memory of its own
static void half(id<MTLCommandBuffer> c, struct Memory from, struct Memory to, int way)
{
    if (way == 2) {
        id<MTLBuffer> middle = [gDevice newBufferWithLength:kNumbers * 4 options:0], after = [gDevice newBufferWithLength:kNumbers * 4 options:0];
        id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
        const MTLSize all = MTLSizeMake(kSide, kSide, 1);
        from.picture == nil ? [b copyFromBuffer:from.buffer sourceOffset:0 toBuffer:middle destinationOffset:0 size:kNumbers * 4]
            : [b copyFromTexture:from.picture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:all toBuffer:middle destinationOffset:0 destinationBytesPerRow:kSide * 4 destinationBytesPerImage:0];
        [b endEncoding];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:gCopies];
        [e setBuffer:middle offset:0 atIndex:0];
        [e setBuffer:after offset:0 atIndex:1];
        [e dispatchThreads:MTLSizeMake(kNumbers, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [e endEncoding];
        b = [c blitCommandEncoder];
        to.picture == nil ? [b copyFromBuffer:after sourceOffset:0 toBuffer:to.buffer destinationOffset:0 size:kNumbers * 4]
            : [b copyFromBuffer:after sourceOffset:0 sourceBytesPerRow:kSide * 4 sourceBytesPerImage:kNumbers * 4 sourceSize:all toTexture:to.picture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [b endEncoding];
        return;
    }
    id<MTLBuffer> with = from.buffer;
    if (from.picture != nil) {
        with = [gDevice newBufferWithLength:kNumbers * 4 options:0];
        id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
        [e setComputePipelineState:gFromPicture];
        [e setTexture:from.picture atIndex:0];
        [e setBuffer:with offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(kSide, kSide, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
    }
    if (way == 1 && to.picture != nil) {
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = to.picture;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
        [e setRenderPipelineState:gDraws];
        [e setFragmentBuffer:with offset:0 atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        return;
    }
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:to.picture != nil ? gToPicture : gCopies];
    [e setBuffer:with offset:0 atIndex:0];
    if (to.picture != nil) {
        [e setTexture:to.picture atIndex:0];
        [e dispatchThreads:MTLSizeMake(kSide, kSide, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    } else {
        [e setBuffer:to.buffer offset:0 atIndex:1];
        [e dispatchThreads:MTLSizeMake(kNumbers, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    }
    [e endEncoding];
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        gDevice = anyV3D();
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "kernel void copies(const device uint *from [[buffer(0)]], device uint *to [[buffer(1)]], uint k [[thread_position_in_grid]]) { to[k] = from[k] + 1; }"
            "kernel void to_picture(texture2d<uint, access::write> to [[texture(0)]], const device uint *from [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { to.write(from[at.x + 64 * at.y] + 1, at); }"
            "kernel void from_picture(texture2d<uint> from [[texture(0)]], device uint *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { to[at.x + 64 * at.y] = from.read(at).x; }"
            "vertex float4 all(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }"
            "fragment uint draws(float4 p [[position]], const device uint *from [[buffer(0)]]) { return from[uint(p.x) + 64 * uint(p.y)] + 1; }" options:nil error:&error];
        gCopies = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"copies"] error:&error];
        gToPicture = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"to_picture"] error:&error];
        gFromPicture = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"from_picture"] error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"all"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"draws"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint;
        gDraws = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (gCopies == nil || gToPicture == nil || gFromPicture == nil || gDraws == nil) {
            printf("midway: FAILED: %s\n", error == nil ? "no V3D" : error.description.UTF8String);
            return 1;
        }
        static const char *const kinds[] = {"the driver's memory", "the program's memory", "a picture over the program's memory", "a surface"}, *const ways[] = {"a kernel", "a draw", "a blit"};
        for (int kind = 0; kind < 4; kind++) {
            for (int way = 0; way < 3; way++) {
                for (int queues = 1; queues <= 2; queues++) {
                    @autoreleasepool {
                        struct Memory from = make(kind), to = make(kind);
                        id<MTLSharedEvent> event = [gDevice newSharedEvent];
                        id<MTLCommandBuffer> first = [[gDevice newCommandQueue] commandBuffer], second = queues == 1 ? first : [[gDevice newCommandQueue] commandBuffer];
                        fill(from, 1);
                        fill(to, 9); // which is in the caches when the GPU writes
                        half(first, from, to, way);
                        [first encodeSignalEvent:event value:1];
                        [second encodeWaitForEvent:event value:2];
                        half(second, from, to, way);
                        [first commit];
                        queues == 2 ? [second commit] : (void)0;
                        NSString *what = [NSString stringWithFormat:@"%s, by %s, %d queues", kinds[kind], ways[way], queues];
                        if (![event waitUntilSignaledValue:1 timeoutMS:5000]) {
                            gWrong++;
                            printf("midway: WRONG: %s: the event does not come\n", what.UTF8String);
                        }
                        look(to, 1, [what stringByAppendingString:@", what the first half wrote"]);
                        fill(from, 2);
                        fill(to, 8);
                        event.signaledValue = 2;
                        [second waitUntilCompleted];
                        if (first.error != nil || second.error != nil) {
                            gWrong++;
                            printf("midway: WRONG: %s: %s\n", what.UTF8String, (first.error ?: second.error).localizedDescription.UTF8String);
                        }
                        look(to, 2, [what stringByAppendingString:@", what the second half wrote"]);
                        from.surface != NULL ? CFRelease(from.surface) : (void)0;
                        to.surface != NULL ? CFRelease(to.surface) : (void)0;
                    }
                }
            }
        }
        printf("midway: %s\n", gWrong == 0 ? "ok" : "WRONG");
        return gWrong != 0;
    }
}
