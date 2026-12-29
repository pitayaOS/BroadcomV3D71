// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  mtlprobe.m
//
//  mtlprobe            prints the Metal devices that this system has, as any program gets them.
//  mtlprobe --objects makes and uses one of each object that the system's default device can make, if that is ours: with the kext,
//                      so its memory is the GPU's.
//  mtlprobe <bundle>   loads our plug-in itself, takes its device through what Metal does when it adds one, and makes and uses
//                      one of each object that the device can make. That runs on any Mac, without the kext and without a GPU, and
//                      so shows a mistake in the classes before a boot does. With --missing it lists the methods that are missing.
//  --lists <file>      at the end of either of the two: writes the GPU's lists of the render pass that was tried, for tools/lists.py.
//

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import "BroadcomV3D71Interface.h"
#import "pipeline.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (id)initWithAcceleratorPort:(io_registry_entry_t)port;
- (void)_setAcceleratorService:(id)service;
- (const struct v3dc_keys *)keys;                                    // BroadcomV3D71RenderPipelineState's
- (const struct v3dc_pipeline *const *)drawingForContents:(NSData *)contents wide:(uint64_t)wide; // its struct BroadcomV3D71Drawing starts with the programs
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (BOOL)_registerInterestNotification;
- (id)newFence;
- (BOOL)doesAliasResource:(id)resource;
- (void)setCompletionQueue:(dispatch_queue_t)queue;
- (const struct BroadcomV3D71Info *)info;
- (NSArray *)jobs;
- (NSString *)dump;
- (struct BroadcomV3D71Draw)draw;
@end

/// Adds the methods that a protocol requires, and the protocols that it includes require, and this object lacks
static void collect(id object, Protocol *protocol, NSMutableSet<NSString *> *lacking)
{
    unsigned count = 0;
    if (protocol == nil || protocol_isEqual(protocol, @protocol(NSObject))) {
        return;
    }
    struct objc_method_description *methods = protocol_copyMethodDescriptionList(protocol, YES, YES, &count);
    for (unsigned i = 0; i < count; i++) {
        // A method that is a block is the plug-in's answer to what is not written: it does nothing.
        if (![object respondsToSelector:methods[i].name] || imp_getBlock([object methodForSelector:methods[i].name]) != nil) {
            [lacking addObject:[NSString stringWithFormat:@"%s  %s", sel_getName(methods[i].name), methods[i].types]];
        }
    }
    free(methods);
    Protocol *__unsafe_unretained *parents = protocol_copyProtocolList(protocol, &count);
    for (unsigned i = 0; i < count; i++) {
        collect(object, parents[i], lacking);
    }
    free(parents);
}

/// What an object lacks of its protocol, and of Metal's second protocol of the same name with "SPI"
static unsigned missing(id object, const char *name, BOOL print)
{
    NSMutableSet<NSString *> *lacking = [NSMutableSet new];
    collect(object, objc_getProtocol(name), lacking);
    collect(object, objc_getProtocol([NSString stringWithFormat:@"%sSPI", name].UTF8String), lacking);
    for (NSString *method in [lacking.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        if (print) {
            printf("mtlprobe:     %s\n", method.UTF8String);
        }
    }
    return (unsigned)lacking.count;
}

static int failures;

/// Whether two resources share bytes: a method that Metal's second protocols have
static BOOL aliases(id a, id b)
{
    return [a doesAliasResource:b];
}

#define CHECK(condition)                                                      \
    do {                                                                      \
        if (!(condition)) {                                                   \
            printf("mtlprobe: FAILED at line %d: %s\n", __LINE__, #condition); \
            failures++;                                                       \
        }                                                                     \
    } while (0)

/// An object of the device: there, of its protocols, and how much of them it still lacks, which is no failure
static void complete(id object, const char *name, BOOL list)
{
    if (object == nil) {
        printf("mtlprobe: FAILED: no %s\n", name + 3);
        failures++;
        return;
    }
    Protocol *public = objc_getProtocol(name), *private = objc_getProtocol([NSString stringWithFormat:@"%sSPI", name].UTF8String);
    const unsigned lacking = missing(object, name, list);
    printf("mtlprobe:   %s: class %s, %u methods missing or not written\n", name, class_getName([object class]), lacking);
    CHECK([object conformsToProtocol:public] && (private == nil || [object conformsToProtocol:private]));
}

/// Makes one of each thing that the device can make and uses it as a program would, without a GPU.
static const char *listsPath;

/// A render pass that clears a picture and stores it. With a GPU that works the picture must then be of the clear colour; without
/// one, the command buffer must fail and say so. A draw without a pipeline must not end the program, and the command buffer must say it.
static void pass(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL list)
{
    @autoreleasepool {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:200 height:100 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> picture = [device newTextureWithDescriptor:d];
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = picture;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        p.colorAttachments[0].clearColor = MTLClearColorMake(1.0, 0.5, 0.25, 1.0);
        id<MTLCommandBuffer> work = [queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [work renderCommandEncoderWithDescriptor:p];
        CHECK(encoder != nil && encoder.device == device);
        if (encoder == nil) {
            return;
        }
        complete(encoder, "MTLRenderCommandEncoder", list);
        encoder.label = @"a pass that clears";
        [encoder pushDebugGroup:@"nothing drawn"];
        [encoder setViewport:(MTLViewport){0, 0, 200, 100, 0, 1}];
        [encoder setCullMode:MTLCullModeBack];
        [encoder popDebugGroup];
        [encoder endEncoding];
        NSArray *jobs = [(id)work jobs];
        CHECK(jobs.count == 1);
        if (listsPath != NULL && jobs.count == 1) {
            NSString *text = [jobs[0] dump];
            [text writeToFile:@(listsPath) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
        [work commit];
        [work waitUntilCompleted];
        if (work.status == MTLCommandBufferStatusCompleted) {
            uint32_t pixels[2] = {0, 0};
            [picture getBytes:&pixels[0] bytesPerRow:4 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
            [picture getBytes:&pixels[1] bytesPerRow:4 fromRegion:MTLRegionMake2D(199, 99, 1, 1) mipmapLevel:0];
            const BOOL right = pixels[0] == 0xffff8040 && pixels[1] == 0xffff8040; // A R G B from the highest byte
            printf("mtlprobe:   a render pass that clears: drawn, %s (0x%08x, 0x%08x)\n", right ? "and right" : "and WRONG", pixels[0], pixels[1]);
            CHECK(right);
        } else {
            printf("mtlprobe:   a render pass that clears: not drawn: %s\n", work.error.localizedDescription.UTF8String);
            // -device's info says whether there is a GPU that has to draw it
            CHECK(work.status == MTLCommandBufferStatusError && work.error != nil && ([(id)device info]->works & kBroadcomV3D71Works) == 0);
        }
        work = [queue commandBuffer];
        encoder = [work renderCommandEncoderWithDescriptor:p];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [encoder endEncoding];
        [work commit];
        [work waitUntilCompleted];
        CHECK(work.status == MTLCommandBufferStatusError && work.error != nil);
    }
}

/// Copies between buffers and textures, which need no GPU, and an event that gets its value when they are done. A copy that cannot be made is
/// the command buffer's error, and the others are made all the same.
static void copies(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL list)
{
    @autoreleasepool {
        uint32_t numbers[64 * 4];
        for (uint32_t i = 0; i < 256; i++) {
            numbers[i] = i * 0x01010101u;
        }
        id<MTLBuffer> from = [device newBufferWithBytes:numbers length:sizeof(numbers) options:0];
        id<MTLBuffer> to = [device newBufferWithLength:sizeof(numbers) options:0], back = [device newBufferWithLength:4096 options:0];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:4 mipmapped:NO];
        d.storageMode = MTLStorageModePrivate; // the program cannot read it: only a copy shows what is in it
        id<MTLTexture> hidden = [device newTextureWithDescriptor:d];
        d.storageMode = MTLStorageModeShared;
        d.width = 16;
        d.height = 2;
        id<MTLTexture> part = [device newTextureWithDescriptor:d];
        id<MTLSharedEvent> event = [device newSharedEvent];
        id<MTLCommandBuffer> work = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [work blitCommandEncoder];
        CHECK(blit != nil && hidden != nil && part != nil);
        if (blit == nil) {
            return;
        }
        complete(blit, "MTLBlitCommandEncoder", list);
        [blit copyFromBuffer:from sourceOffset:16 toBuffer:to destinationOffset:0 size:1000];
        [blit copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:64 * 4 sourceBytesPerImage:0 sourceSize:MTLSizeMake(64, 4, 1) toTexture:hidden
            destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit copyFromTexture:hidden sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(40, 2, 0) sourceSize:MTLSizeMake(16, 2, 1) toTexture:part
             destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit copyFromTexture:part sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 1, 0) sourceSize:MTLSizeMake(16, 1, 1) toBuffer:back
            destinationOffset:128 destinationBytesPerRow:64 destinationBytesPerImage:64];
        [blit endEncoding];
        if (event != nil) {
            [work encodeSignalEvent:event value:7];
        }
        [work commit];
        [work waitUntilCompleted];
        CHECK(work.status == MTLCommandBufferStatusCompleted && work.error == nil);
        CHECK(memcmp(to.contents, (char *)numbers + 16, 1000) == 0 && ((char *)to.contents)[1000] == 0);
        uint32_t pixels[16];
        [part getBytes:pixels bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 1) mipmapLevel:0];
        CHECK(memcmp(pixels, &numbers[2 * 64 + 40], sizeof(pixels)) == 0);
        CHECK(memcmp((char *)back.contents + 128, &numbers[3 * 64 + 40], 64) == 0 && ((char *)back.contents)[127] == 0);
        CHECK(event != nil && event.signaledValue == 7);

        work = [queue commandBuffer];
        blit = [work blitCommandEncoder];
        [blit copyFromBuffer:from sourceOffset:1000 toBuffer:to destinationOffset:0 size:1000]; // past the end
        [blit copyFromBuffer:from sourceOffset:0 toBuffer:back destinationOffset:0 size:64];
        [blit endEncoding];
        [work commit];
        [work waitUntilCompleted];
        CHECK(work.status == MTLCommandBufferStatusError && work.error != nil);
        CHECK(memcmp(to.contents, (char *)numbers + 16, 1000) == 0 && memcmp(back.contents, numbers, 64) == 0);
    }
}

static void objects(id<MTLDevice> device, BOOL list)
{
    // buffers
    id<MTLBuffer> buffer = [device newBufferWithLength:5000 options:MTLResourceStorageModeShared];
    complete(buffer, "MTLBuffer", list);
    CHECK(buffer.length == 5000 && buffer.contents != NULL && ((char *)buffer.contents)[4999] == 0 && buffer.storageMode == MTLStorageModeShared);
    CHECK(buffer.device == device && buffer.heap == nil && buffer.allocatedSize >= 5000 && device.currentAllocatedSize >= 5000);
    buffer.label = @"five thousand";
    CHECK([buffer.label isEqual:@"five thousand"]);
    const uint32_t words[4] = {1, 2, 3, 4};
    id<MTLBuffer> copy = [device newBufferWithBytes:words length:sizeof(words) options:0];
    CHECK(copy != nil && memcmp(copy.contents, words, sizeof(words)) == 0 && !aliases(copy, buffer) && aliases(copy, copy));
    __block BOOL gone = NO;
    void *pages = NULL;
    posix_memalign(&pages, 16384, 32768);
    @autoreleasepool {
        id<MTLBuffer> wrapped = [device newBufferWithBytesNoCopy:pages length:32768 options:0 deallocator:^(void *bytes, NSUInteger length) {
            gone = bytes == pages && length == 32768;
            free(bytes);
        }];
        CHECK(wrapped != nil && wrapped.contents == pages && !gone);
    }
    CHECK(gone);
    CHECK([device newBufferWithLength:5000 options:MTLResourceStorageModePrivate].contents == NULL);

    // a texture: pixels in, pixels out, by level and slice
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:100 height:60 mipmapped:YES];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 3;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d];
    complete(texture, "MTLTexture", list);
    CHECK(texture.width == 100 && texture.height == 60 && texture.depth == 1 && texture.mipmapLevelCount == 7 && texture.arrayLength == 3);
    CHECK(texture.pixelFormat == MTLPixelFormatBGRA8Unorm && texture.textureType == MTLTextureType2DArray && texture.sampleCount == 1);
    uint32_t in[12 * 7], out[12 * 7] = {0};
    for (unsigned i = 0; i < 12 * 7; i++) {
        in[i] = 0xff000000 | i * 0x010203;
    }
    [texture replaceRegion:MTLRegionMake2D(13, 8, 12, 7) mipmapLevel:1 slice:2 withBytes:in bytesPerRow:48 bytesPerImage:0];
    [texture getBytes:out bytesPerRow:48 bytesPerImage:0 fromRegion:MTLRegionMake2D(13, 8, 12, 7) mipmapLevel:1 slice:2];
    CHECK(memcmp(in, out, sizeof(in)) == 0);
    uint32_t pixel = 1;
    [texture getBytes:&pixel bytesPerRow:4 bytesPerImage:0 fromRegion:MTLRegionMake2D(13, 8, 1, 1) mipmapLevel:1 slice:1];
    CHECK(pixel == 0); // the slice before is untouched
    [texture getBytes:&pixel bytesPerRow:4 bytesPerImage:0 fromRegion:MTLRegionMake2D(24, 14, 1, 1) mipmapLevel:1 slice:2];
    CHECK(pixel == in[12 * 6 + 11]);
    pixel = 7;
    [texture getBytes:&pixel bytesPerRow:4 bytesPerImage:0 fromRegion:MTLRegionMake2D(50, 30, 1, 1) mipmapLevel:1 slice:2];
    CHECK(pixel == 7); // level 1 is 50 by 30: there is no such pixel, and nothing is read

    // a view of one slice and the levels from the second on sees the same pixels
    id<MTLTexture> view = [texture newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB textureType:MTLTextureType2D
                                                          levels:NSMakeRange(1, 3) slices:NSMakeRange(2, 1)];
    CHECK(view != nil && view.width == 50 && view.height == 30 && view.mipmapLevelCount == 3 && view.arrayLength == 1);
    CHECK(view.parentTexture == texture && view.parentRelativeLevel == 1 && view.parentRelativeSlice == 2);
    [view getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(24, 14, 1, 1) mipmapLevel:0];
    CHECK(pixel == in[12 * 6 + 11]);
    CHECK([texture newTextureViewWithPixelFormat:MTLPixelFormatR8Unorm] == nil); // pixels of another size

    // blocks of a compressed format come back as they went in, and a format that the GPU has not is refused
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA width:64 height:64 mipmapped:NO];
    id<MTLTexture> blocks = [device newTextureWithDescriptor:d];
    [blocks replaceRegion:MTLRegionMake2D(8, 4, 8, 8) mipmapLevel:0 withBytes:in bytesPerRow:16];
    memset(out, 0, sizeof(out));
    [blocks getBytes:out bytesPerRow:16 fromRegion:MTLRegionMake2D(8, 4, 8, 8) mipmapLevel:0];
    CHECK(blocks != nil && memcmp(in, out, 32) == 0 && out[8] == 0);
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth24Unorm_Stencil8 width:64 height:64 mipmapped:NO];
    CHECK([device newTextureWithDescriptor:d] == nil);

    // a texture of a buffer's bytes, with lines longer than the pixels
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:10 height:4 mipmapped:NO];
    id<MTLTexture> lines = [buffer newTextureWithDescriptor:d offset:256 bytesPerRow:16];
    uint8_t *bytes = buffer.contents;
    bytes[256 + 16 * 3 + 9] = 99;
    uint8_t last = 0;
    [lines getBytes:&last bytesPerRow:1 fromRegion:MTLRegionMake2D(9, 3, 1, 1) mipmapLevel:0];
    CHECK(lines != nil && last == 99 && lines.buffer == buffer && lines.bufferOffset == 256 && lines.bufferBytesPerRow == 16);
    CHECK([buffer newTextureWithDescriptor:d offset:4990 bytesPerRow:16] == nil); // past the end

    // a texture of a surface is the surface's memory
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @32, (id)kIOSurfaceBytesPerElement: @4,
                                                                         (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:32 mipmapped:NO];
    @autoreleasepool {
        id<MTLTexture> window = [device newTextureWithDescriptor:d iosurface:surface plane:0];
        CHECK(window != nil && window.iosurface == surface && !IOSurfaceIsInUse(surface)); // in use is what a command buffer works with
        pixel = 0x11223344;
        [window replaceRegion:MTLRegionMake2D(63, 31, 1, 1) mipmapLevel:0 withBytes:&pixel bytesPerRow:4];
        const uint32_t *row = (const uint32_t *)((const char *)IOSurfaceGetBaseAddress(surface) + 31 * IOSurfaceGetBytesPerRow(surface));
        CHECK(row[63] == 0x11223344);
    }
    CHECK(!IOSurfaceIsInUse(surface));
    CFRelease(surface);

    // a heap gives each place once, and takes it back
    MTLHeapDescriptor *h = [MTLHeapDescriptor new];
    h.size = 1 << 20;
    h.storageMode = MTLStorageModeShared;
    id<MTLHeap> heap = [device newHeapWithDescriptor:h];
    complete(heap, "MTLHeap", list);
    CHECK(heap.size == 1 << 20 && heap.usedSize == 0 && heap.storageMode == MTLStorageModeShared && heap.type == MTLHeapTypeAutomatic);
    CHECK([heap maxAvailableSizeWithAlignment:4096] == 1 << 20);
    @autoreleasepool {
        id<MTLBuffer> a = [heap newBufferWithLength:1000 options:MTLResourceStorageModeShared], b = [heap newBufferWithLength:1000 options:MTLResourceStorageModeShared];
        d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:128 height:128 mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [heap newTextureWithDescriptor:d];
        CHECK(a != nil && b != nil && a.heap == heap && a.heapOffset == 0 && b.heapOffset == 1024);
        @autoreleasepool { // which keeps a buffer whose contents are asked for
            CHECK((char *)b.contents == (char *)a.contents + 1024);
        }
        CHECK(t != nil && t.heap == heap && t.heapOffset == 4096 && heap.usedSize == 2048 + 128 * 128 * 8);
        CHECK(!aliases(a, b) && !aliases(t, a) && [device heapTextureSizeAndAlignWithDescriptor:d].size == 128 * 128 * 8);
        CHECK([heap newBufferWithLength:1 << 20 options:0] == nil); // no room
        a = nil;
        CHECK(heap.usedSize == 1024 + 128 * 128 * 8 && [heap newBufferWithLength:500 options:0].heapOffset == 0);
    }
    CHECK(heap.usedSize == 0 && [heap maxAvailableSizeWithAlignment:256] == 1 << 20);
    h.type = MTLHeapTypePlacement;
    id<MTLHeap> placed = [device newHeapWithDescriptor:h];
    CHECK([placed newBufferWithLength:4096 options:0 offset:8192].heapOffset == 8192 && [placed newBufferWithLength:4096 options:0 offset:(1 << 20) - 4095] == nil);
    CHECK([placed newBufferWithLength:100 options:0] == nil);
    h.type = MTLHeapTypeSparse;
    CHECK([device newHeapWithDescriptor:h] == nil);

    // states
    MTLSamplerDescriptor *sampler = [MTLSamplerDescriptor new];
    sampler.minFilter = MTLSamplerMinMagFilterLinear;
    sampler.label = @"smooth";
    id<MTLSamplerState> smooth = [device newSamplerStateWithDescriptor:sampler];
    complete(smooth, "MTLSamplerState", list);
    CHECK(smooth.device == device && [smooth.label isEqual:@"smooth"]);
    MTLDepthStencilDescriptor *depth = [MTLDepthStencilDescriptor new];
    depth.depthCompareFunction = MTLCompareFunctionLess;
    depth.depthWriteEnabled = YES;
    id<MTLDepthStencilState> less = [device newDepthStencilStateWithDescriptor:depth];
    complete(less, "MTLDepthStencilState", list);
    CHECK(less.device == device);
    complete([(id)device newFence], "MTLFence", list);

    // a command buffer with nothing in it is done when it is committed, and says so
    id<MTLCommandQueue> queue = [device newCommandQueue];
    complete(queue, "MTLCommandQueue", list);
    CHECK(queue.device == device);
    dispatch_queue_t told = dispatch_queue_create("mtlprobe.completions", DISPATCH_QUEUE_SERIAL);
    static int key;
    dispatch_queue_set_specific(told, &key, &key, NULL);
    [(id)queue setCompletionQueue:told];
    @autoreleasepool {
        id<MTLCommandBuffer> work = [queue commandBuffer];
        complete(work, "MTLCommandBuffer", list);
        __block int scheduled = 0, completed = 0;
        [work addScheduledHandler:^(id<MTLCommandBuffer> b) {
            scheduled++;
        }];
        [work addCompletedHandler:^(id<MTLCommandBuffer> b) {
            completed += b.status == MTLCommandBufferStatusCompleted && b.error == nil && dispatch_get_specific(&key) == &key; // on the queue asked for
        }];
        CHECK(work.device == device && work.commandQueue == queue && work.status == MTLCommandBufferStatusNotEnqueued);
        [work commit];
        [work waitUntilCompleted];
        CHECK(work.status == MTLCommandBufferStatusCompleted && scheduled == 1 && completed == 1);
    }
    pass(device, queue, list);
    copies(device, queue, list);
    buffer = nil, copy = nil, texture = nil, view = nil, lines = nil, heap = nil, placed = nil, queue = nil;
}

static void describe(id<MTLDevice> device)
{
    printf("mtlprobe: device \"%s\", registry ID 0x%llx, class %s\n", device.name.UTF8String, device.registryID, class_getName([(id)device class]));
    printf("mtlprobe:   families:%s%s%s%s%s; largest buffer %lu MiB; argument buffers tier %lu\n",
           [device supportsFamily:MTLGPUFamilyCommon1] ? " Common1" : "", [device supportsFamily:MTLGPUFamilyCommon2] ? " Common2" : "",
           [device supportsFamily:MTLGPUFamilyCommon3] ? " Common3" : "", [device supportsFamily:MTLGPUFamilyMac2] ? " Mac2" : "",
           [device supportsFamily:MTLGPUFamilyMetal3] ? " Metal3" : "", (unsigned long)(device.maxBufferLength >> 20),
           (unsigned long)device.argumentBuffersSupport + 1);
}

/// A function of a library, with zero for each constant that it has to be given
static id<MTLFunction> functionOf(id<MTLLibrary> library, NSString *name)
{
    id<MTLFunction> function = [library newFunctionWithName:name];
    if (function.functionConstantsDictionary.count == 0) {
        return function;
    }
    static const uint64_t zero[2]; // as large as any constant's type
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    for (MTLFunctionConstant *constant in function.functionConstantsDictionary.allValues) {
        [values setConstantValue:zero type:constant.type atIndex:constant.index];
    }
    return [library newFunctionWithName:name constantValues:values error:NULL];
}

/// A pipeline of the first two functions of a library that are for vertices and for pixels: QuartzCore ends its program when the
/// device makes none.
static void pipeline(id<MTLDevice> device, id<MTLLibrary> library)
{
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    for (NSString *name in library.functionNames) {
        id<MTLFunction> function = functionOf(library, name);
        if (function.functionType == MTLFunctionTypeVertex && descriptor.vertexFunction == nil) {
            descriptor.vertexFunction = function;
        } else if (function.functionType == MTLFunctionTypeFragment && descriptor.fragmentFunction == nil) {
            descriptor.fragmentFunction = function;
        }
        if (descriptor.vertexFunction != nil && descriptor.fragmentFunction != nil) {
            break;
        }
    }
    // where its attributes are, without which there is no pipeline, on Apple's GPUs neither
    MTLVertexDescriptor *vertices = [MTLVertexDescriptor new];
    for (MTLVertexAttribute *attribute in descriptor.vertexFunction.vertexAttributes) {
        vertices.attributes[attribute.attributeIndex].format = MTLVertexFormatFloat4;
        vertices.layouts[0].stride = 16;
    }
    descriptor.vertexDescriptor = vertices;
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    descriptor.label = @"mtlprobe";
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    CHECK(descriptor.vertexFunction != nil && descriptor.fragmentFunction != nil);
    CHECK(state != nil && error == nil && [state.label isEqual:@"mtlprobe"] && state.device == device);
    if (state == nil) {
        printf("mtlprobe:   a pipeline of %s and %s: %s\n", descriptor.vertexFunction.name.UTF8String, descriptor.fragmentFunction.name.UTF8String,
               error.description.UTF8String);
    } else {
        complete(state, "MTLRenderPipelineState", NO);
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block id<MTLRenderPipelineState> later = nil;
    [device newRenderPipelineStateWithDescriptor:descriptor completionHandler:^(id<MTLRenderPipelineState> made, NSError *failure) {
        later = made;
        dispatch_semaphore_signal(done);
    }];
    CHECK(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0 && later != nil);
    descriptor.vertexFunction = nil;
    CHECK([device newRenderPipelineStateWithDescriptor:descriptor error:&error] == nil && error != nil);
}

/// Core Animation's general pair of functions, which are too large for the plug-in to compile whole. It compiles them for what is
/// in the fragment function's first buffer. Here that is made up: buffers whose bytes are all the same number.
static void general(id<MTLDevice> device, id<MTLLibrary> library)
{
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    if (![library.functionNames containsObject:@"VfxXg"]) {
        // QuartzCore's library has them under other names; tools/build-plugin.sh makes a library of the two as Core Animation
        // hands them to a device, beside this program. It is made of Apple's code on the Mac that builds this, and is not to be passed on
        NSString *beside = [[NSProcessInfo processInfo].arguments[0] stringByDeletingLastPathComponent];
        library = [device newLibraryWithURL:[NSURL fileURLWithPath:[beside stringByAppendingPathComponent:@"general.metallib"]] error:NULL];
    }
    descriptor.vertexFunction = [library newFunctionWithName:@"VfxXg"];
    // macOS 26.5 has Xgfc, macOS 27 several: A2Xgfc, A3Xgfc
    for (NSString *name in library.functionNames) {
        if ([name hasSuffix:@"Xgfc"]) {
            descriptor.fragmentFunction = [library newFunctionWithName:name];
        }
    }
    if (descriptor.vertexFunction == nil || descriptor.fragmentFunction == nil) {
        printf("mtlprobe:   no VfxXg and Xgfc here: Core Animation's general functions are not tried\n");
        return;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    CHECK(state != nil);
    const struct v3dc_keys *keys = [(id)state respondsToSelector:@selector(drawingForContents:wide:)] ? [(id)state keys] : NULL;
    CHECK(keys != NULL && keys->count != 0 && keys->size > 10000);
    if (keys == NULL) {
        return;
    }
    // (of the 256 that a byte can be, 65 and 67 gave the longest programs)
    static const uint8_t numbers[] = {0, 1, 65, 67};
    uint8_t first[64];
    for (size_t n = 0; n < sizeof(numbers); n++) {
        memset(first, numbers[n], sizeof(first));
        NSMutableData *contents = [NSMutableData data];
        for (uint32_t i = 0; i < keys->count; i++) {
            CHECK(keys->keys[i].buffer == 0 && keys->keys[i].offset + keys->keys[i].bytes <= sizeof(first));
            if (keys->keys[i].buffer == 0 && keys->keys[i].offset + keys->keys[i].bytes <= sizeof(first)) {
                [contents appendBytes:first + keys->keys[i].offset length:keys->keys[i].bytes];
            }
        }
        const struct v3dc_pipeline *const *drawing = [(id)state drawingForContents:contents wide:0];
        CHECK(drawing != NULL && *drawing != NULL && (*drawing)->fragment.instructions != 0 && (*drawing)->fragment.instructions < 1000);
        CHECK(drawing == [(id)state drawingForContents:[contents copy] wide:0]); // the same programs for the same contents
    }
    // and a draw with it: the first buffer's bytes with the call, zeros in the other buffers
    MTLTextureDescriptor *picture = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
    picture.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [device newTextureWithDescriptor:picture];
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    id<MTLBuffer> zeros = [device newBufferWithLength:262144 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:state];
    for (NSUInteger i = 0; i < 9; i++) {
        [encoder setVertexBuffer:zeros offset:0 atIndex:i];
        [encoder setFragmentBuffer:zeros offset:0 atIndex:i];
    }
    [encoder setFragmentBytes:first length:sizeof(first) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    CHECK(commands.status == MTLCommandBufferStatusCompleted || commands.error != nil);
}

/// What QuartzCore asks of a device when it starts to render with it, as WindowServer makes it do. In macOS 26.5
/// a device that lacks one of these ends WindowServer.
static void renderer(id<MTLDevice> device)
{
    static const char *const asked[] = {
        "minConstantBufferAlignmentBytes", "supportsMemorylessRenderTargets", "maxFragmentTextures", "maxFragmentSamplers", "maxTextureWidth2D",
        "maxTextureHeight2D", "maxColorAttachments", "isFramebufferReadSupported", "supportsRasterOrderGroups", "supportsYCBCRFormats12",
        "supportsYCBCRPackedFormats12", "requiredLinearTextureBytesPerRowForDescriptor:", "supportsNativeHardwareFP16", "supportsTileShaders",
        "supportsSIMDGroup", "supportsSIMDShuffleAndFill", "supportsSIMDReduction", "iosurfaceReadOnlyTextureAlignmentBytes", "supportsFamily:", "vendorName", "targetDeviceArchitecture", "architecture",
    };
    for (size_t i = 0; i < sizeof(asked) / sizeof(asked[0]); i++) {
        if (![(id)device respondsToSelector:sel_registerName(asked[i])]) {
            printf("mtlprobe: FAILED: the device has no %s\n", asked[i]);
            failures++;
        }
    }
    id target = [(id)device valueForKey:@"targetDeviceArchitecture"];
    CHECK(target != nil && [[target valueForKey:@"cpuType"] unsignedIntValue] != 0);
    CHECK(device.architecture != nil);

    // its shaders
    NSError *error = nil;
    NSURL *shaders = [[NSBundle bundleWithPath:@"/System/Library/Frameworks/QuartzCore.framework"] URLForResource:@"default" withExtension:@"metallib"];
    id<MTLLibrary> library = shaders != nil ? [device newLibraryWithURL:shaders error:&error] : nil;
    CHECK(shaders != nil && library != nil && library.functionNames.count > 100);
    pipeline(device, library);
    general(device, library);
    if (library == nil) {
        printf("mtlprobe:   QuartzCore's shaders: %s\n", error.description.UTF8String);
    }

    // an archive of compiled shaders that is not there yet, then one that is no archive
    MTLBinaryArchiveDescriptor *d = [MTLBinaryArchiveDescriptor new];
    NSString *folder = NSTemporaryDirectory();
    d.url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"mtlprobe-none.metallib"]];
    error = nil;
    id<MTLBinaryArchive> archive = [device newBinaryArchiveWithDescriptor:d error:&error];
    printf("mtlprobe:   an archive that is not there: %s\n", archive != nil ? "one is made" : error.localizedDescription.UTF8String);
    d.url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"mtlprobe-wrong.metallib"]];
    [[NSData dataWithBytes:"not an archive" length:14] writeToURL:d.url atomically:YES];
    error = nil;
    archive = [device newBinaryArchiveWithDescriptor:d error:&error];
    printf("mtlprobe:   an archive that is none: %s\n", archive != nil ? "one is made" : error.localizedDescription.UTF8String);
    [NSFileManager.defaultManager removeItemAtURL:d.url error:NULL];
    d.url = nil;
    error = nil;
    archive = [device newBinaryArchiveWithDescriptor:d error:&error];
    CHECK(archive != nil && archive.device == device);
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc >= 3 && strcmp(argv[argc - 2], "--lists") == 0) {
            listsPath = argv[argc - 1];
            argc -= 2;
        }
        if (argc == 2 && strcmp(argv[1], "--objects") == 0) {
            id<MTLDevice> device = MTLCreateSystemDefaultDevice();
            if (device == nil || strcmp(class_getName([(id)device class]), "BroadcomV3D71Device") != 0) {
                printf("mtlprobe: FAILED: the default device is %s\n", device != nil ? class_getName([(id)device class]) : "missing");
                return 1;
            }
            // Metal finds the device again by its number: VFX asks so, and the login window ended where the answer was nil
            extern id<MTLDevice> MTLCopyDeviceForRegistryID(uint64_t);
            CHECK(MTLCopyDeviceForRegistryID(device.registryID) == device);
            const NSUInteger before = device.currentAllocatedSize;
            @autoreleasepool {
                objects(device, NO);
                renderer(device);
            }
            CHECK(device.currentAllocatedSize == before);
            printf("mtlprobe: the objects of the system's device %s\n", failures == 0 ? "work" : "FAILED");
            return failures != 0;
        }
        if (argc < 2) {
            NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
            printf("mtlprobe: %lu Metal devices\n", (unsigned long)devices.count);
            for (id<MTLDevice> device in devices) {
                describe(device);
            }
            id<MTLDevice> preferred = MTLCreateSystemDefaultDevice();
            printf("mtlprobe: the default device is %s\n", preferred != nil ? preferred.name.UTF8String : "missing");
            return 0;
        }
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        NSError *error = nil;
        if (![bundle loadAndReturnError:&error]) {
            printf("mtlprobe: FAILED to load %s: %s\n", argv[1], error.description.UTF8String);
            return 1;
        }
        Class class = bundle.principalClass;
        if (class == Nil || ![class isSubclassOfClass:NSClassFromString(@"_MTLDevice")]) {
            printf("mtlprobe: FAILED: the principal class %s is no _MTLDevice\n", class != Nil ? class_getName(class) : "(none)");
            return 1;
        }
        // A Pi 5's GPU that ran no self-test
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        // Where the kext is not there, or does not let this program in, Metal has to get nil, and the program has to live
        CHECK([[class alloc] initWithAcceleratorPort:IO_OBJECT_NULL] == nil);
        id device = [[class alloc] initWithInfo:&info];
        if (device == nil || ![device conformsToProtocol:@protocol(MTLDevice)] || ![device conformsToProtocol:NSProtocolFromString(@"MTLDeviceSPI")]) {
            printf("mtlprobe: FAILED: %s\n", device == nil ? "no device" : "the device lacks the protocols MTLDevice and MTLDeviceSPI");
            return 1;
        }
        [device _setAcceleratorService:nil];
        [device initLimits];
        [device initFeatureQueries];
        [device initWorkarounds];
        printf("mtlprobe: Metal would %s the device\n", [device _registerInterestNotification] ? "add" : "NOT add");
        describe(device);
        BOOL list = argc > 2 && strcmp(argv[2], "--missing") == 0;
        const unsigned lacking = missing(device, "MTLDevice", list);
        printf("mtlprobe:   MTLDevice: %u methods missing%s\n", lacking, list || lacking == 0 ? "" : " (--missing lists them)");
        @autoreleasepool {
            objects(device, list);
            renderer(device);
        }
        CHECK([device currentAllocatedSize] == 0); // everything was given back
        printf("mtlprobe: the device's objects %s\n", failures == 0 ? "work" : "FAILED");
    }
    return failures != 0;
}
