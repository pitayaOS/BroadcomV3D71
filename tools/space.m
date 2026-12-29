// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  space.m
//
//  space <plug-in bundle> <scenes.metallib>: what a program takes of the GPU's 4 GiB of addresses, with the device that pretends
//  (V3DPRETEND). The surfaces of a 4K video alone can use them all up in WindowServer. Checks:
//
//  1. Frames of such a video, from a few surfaces with new textures for each: never more memory in use than for a few of them, and
//     some seconds later no more than before.
//  2. A surface that is only sampled is not mapped for the GPU, which reads the copy of it; one that is drawn into is.
//  3. A copy that is given up while a command buffer holds it stays the texture's, and is not made twice. Without one it goes,
//     and the next draw makes it again.
//
//  4. The memory of jobs is taken again by the next ones: frames make none after the first. Two that are in use at once are never
//     the same, one much larger than asked for is not given, no more than 64 MB waits, and nothing after ten seconds without a job.
//  5. Textures over one plane of a surface share a copy, also one after the other within two seconds. It is made anew when something
//     wrote into the surface, and only then: for a pass that stores into the copy too, not even then. A copy that waits for the
//     next texture does not make the surface count as in use, and goes after some seconds.
//  6. A draw into one texture of a heap leaves the copies of the others as they are, but for those that have the same bytes.
//
//  Exit 0 when all hold.
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

@interface NSObject (TheDriversOwn)
- (id)memory;
- (BOOL)mapped;
- (id)sampledMemory;
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds;
- (BOOL)updateSampled;
- (id)pool;
- (id)copies;
- (NSUInteger)waiting;
- (NSUInteger)made;
- (NSUInteger)reused;
@end

@interface NSObject (AndItsClassesOwn)
+ (id)memoryForJobWithLength:(NSUInteger)length device:(id)device;
- (void *)contents;
@end

static id<MTLDevice> gDevice;
static int gFailed;

static void check(BOOL holds, const char *what)
{
    printf("space: %s%s\n", holds ? "" : "FAILED: ", what);
    gFailed += !holds;
}

static id<MTLTexture> plane(IOSurfaceRef surface, int p)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:p == 0 ? MTLPixelFormatR16Unorm : MTLPixelFormatRG16Unorm
                                                                                  width:3840 >> p height:2160 >> p mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d iosurface:surface plane:(NSUInteger)p];
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "space <plug-in bundle> <scenes.metallib>\n");
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        [[NSBundle bundleWithPath:@(argv[1])] load];
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        gDevice = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)gDevice _setAcceleratorService:nil];
        [(id)gDevice initLimits];
        [(id)gDevice initFeatureQueries];
        [(id)gDevice initWorkarounds];
        id<MTLLibrary> library = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:nil];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"scene_vertex"];
        d.fragmentFunction = [library newFunctionWithName:@"scene_sample"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        v.attributes[0].format = MTLVertexFormatFloat3;
        v.attributes[1].format = MTLVertexFormatFloat4;
        v.attributes[1].offset = 12;
        v.layouts[0].stride = 28;
        d.vertexDescriptor = v;
        NSError *error = nil;
        id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (state == nil) {
            printf("space: FAILED: no pipeline: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        id<MTLBuffer> vertices = [gDevice newBufferWithLength:28 * 3 options:0];
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:640 height:360 mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> target = [gDevice newTextureWithDescriptor:t];
        IOSurfaceRef surfaces[4], *const pool = surfaces;
        for (int i = 0; i < 4; i++) {
            pool[i] = IOSurfaceCreate((__bridge CFDictionaryRef) @{
                (id)kIOSurfaceWidth : @3840, (id)kIOSurfaceHeight : @2160, (id)kIOSurfacePixelFormat : @((uint32_t)'x420'),
                (id)kIOSurfacePlaneInfo : @[
                    @{(id)kIOSurfacePlaneWidth : @3840, (id)kIOSurfacePlaneHeight : @2160, (id)kIOSurfacePlaneBytesPerElement : @2},
                    @{(id)kIOSurfacePlaneWidth : @1920, (id)kIOSurfacePlaneHeight : @1080, (id)kIOSurfacePlaneBytesPerElement : @4}]});
        }
        // a command buffer that samples the textures, encoded and not committed
        id<MTLCommandBuffer> (^encode)(NSArray<id<MTLTexture>> *) = ^(NSArray<id<MTLTexture>> *textures) {
            id<MTLCommandBuffer> c = [queue commandBuffer];
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = target;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
            [e setRenderPipelineState:state];
            [e setVertexBuffer:vertices offset:0 atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            for (id<MTLTexture> texture in textures) {
                [e setFragmentTexture:texture atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [e endEncoding];
            return c;
        };
        void (^frame)(int) = ^(int f) {
            @autoreleasepool {
                id<MTLCommandBuffer> c = encode(@[plane(pool[f % 4], 0), plane(pool[f % 4], 1)]);
                [c commit];
                [c waitUntilCompleted];
            }
        };
        const NSUInteger before = gDevice.currentAllocatedSize;
        NSUInteger most = 0;
        for (int f = 0; f < 12; f++) {
            frame(f);
            most = MAX(most, gDevice.currentAllocatedSize);
        }
        for (int i = 0; i < 600 && gDevice.currentAllocatedSize > before; i++) {
            usleep(10000); // the copies of the last surfaces wait two seconds for the next frame
        }
        const NSUInteger after = gDevice.currentAllocatedSize;
        printf("space: %.1f MB before 12 frames of 4K video, %.1f MB at most, %.1f MB some seconds after\n", before / 1e6, most / 1e6, after / 1e6);
        check(most <= before + (64 << 20) + (32 << 20), "a video's frames take the copies of its last surfaces, 64 MB, and the frame's own");
        check(after <= before + 16384, "and leave nothing behind"); // but one page, of the programs that the first draw makes

        @autoreleasepool {
            id<MTLTexture> sampled = plane(pool[0], 0), drawn = plane(pool[1], 0);
            __weak id copy = nil;
            @autoreleasepool { // which lets go what the checks themselves were given
                id<MTLCommandBuffer> c = encode(@[sampled]);
                check(![[(id)sampled memory] mapped], "a surface that is only sampled is not mapped for the GPU");
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = drawn;
                pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                [[c renderCommandEncoderWithDescriptor:pass] endEncoding];
                check([[(id)drawn memory] mapped], "a surface that is drawn into is mapped");

                @autoreleasepool {
                    copy = [(id)sampled sampledMemory];
                    check(copy != nil, "a sampled surface has a copy");
                    [(id)gDevice dropCopiesUnusedFor:0];
                    check(copy != nil && [(id)sampled sampledMemory] == copy, "a copy that is given up under a command buffer stays the texture's");
                }
                [(id)gDevice dropCopiesUnusedFor:0];
                [c commit];
                [c waitUntilCompleted];
                check([(id)sampled sampledMemory] == copy, "and is the one that the command buffer brought up to date");
            }
            [(id)gDevice dropCopiesUnusedFor:0];
            for (int i = 0; i < 100 && copy != nil; i++) {
                usleep(10000);
            }
            check(copy == nil, "without a command buffer it goes");
            id<MTLCommandBuffer> c = encode(@[sampled]);
            check([(id)sampled sampledMemory] != nil, "and the next draw makes one again");
            [c commit];
            [c waitUntilCompleted];
        }
        // draws into `into`, with or without a clear
        void (^draw)(id<MTLTexture>) = ^(id<MTLTexture> into) {
            @autoreleasepool {
                id<MTLCommandBuffer> c = [queue commandBuffer];
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = into;
                pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                [[c renderCommandEncoderWithDescriptor:pass] endEncoding];
                [c commit];
                [c waitUntilCompleted];
            }
        };
        void (^sample)(NSArray<id<MTLTexture>> *) = ^(NSArray<id<MTLTexture>> *textures) {
            @autoreleasepool {
                id<MTLCommandBuffer> c = encode(textures);
                [c commit];
                [c waitUntilCompleted];
            }
        };
        IOSurfaceRef shared = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @640, (id)kIOSurfaceHeight : @480,
                                                                         (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        MTLTextureDescriptor *window = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:640 height:480 mipmapped:NO];
        window.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        window.storageMode = MTLStorageModeShared;
        id<MTLTexture> (^over)(void) = ^{
            return [gDevice newTextureWithDescriptor:window iosurface:shared plane:0];
        };
        void *copyAt = NULL;
        @autoreleasepool {
            id<MTLTexture> one = over(), other = over();
            sample(@[one, other]);
            copyAt = (__bridge void *)[(id)one sampledMemory];
            check(copyAt != NULL && copyAt == (__bridge void *)[(id)other sampledMemory], "two textures over one surface share a copy");
            check(![(id)one updateSampled] && ![(id)other updateSampled], "which is made once");
            IOSurfaceLock(shared, 0, NULL);
            IOSurfaceUnlock(shared, 0, NULL);
            check([(id)other updateSampled] && ![(id)one updateSampled], "and made anew, once, when a program wrote into the surface");
            draw(one);
            check(![(id)other updateSampled] && ![(id)one updateSampled], "a pass that stores into the copy as well leaves it as it is");
            [one replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:"abcd" bytesPerRow:4];
            check([(id)other updateSampled], "a write by the CPU does not");
        }
        for (int i = 0; i < 100 && [[(id)gDevice copies] waiting] == 0; i++) {
            usleep(10000);
        }
        check([[(id)gDevice copies] waiting] != 0 && !IOSurfaceIsInUse(shared), "the copy waits for the next texture, and the surface is not in use");
        @autoreleasepool {
            id<MTLTexture> next = over();
            check((__bridge void *)[(id)next sampledMemory] == copyAt && ![(id)next updateSampled], "which has it, and copies nothing");
            id<MTLTexture> narrow = nil;
            MTLTextureDescriptor *half = [window copy];
            half.width = 320;
            narrow = [gDevice newTextureWithDescriptor:half iosurface:shared plane:0];
            sample(@[narrow]);
            check((__bridge void *)[(id)narrow sampledMemory] != copyAt && ![(id)narrow updateSampled], "a texture of another size has a copy of its own");
            draw(narrow);
            check([(id)next updateSampled], "and a pass into the one makes the other's old");
        }
        @autoreleasepool {
            MTLHeapDescriptor *h = [MTLHeapDescriptor new];
            h.type = MTLHeapTypePlacement;
            h.storageMode = MTLStorageModePrivate;
            h.size = 8 << 20;
            id<MTLHeap> heap = [gDevice newHeapWithDescriptor:h];
            MTLTextureDescriptor *place = [window copy];
            place.storageMode = MTLStorageModePrivate;
            const NSUInteger size = [gDevice heapTextureSizeAndAlignWithDescriptor:place].size;
            id<MTLTexture> a = [heap newTextureWithDescriptor:place offset:0], b = [heap newTextureWithDescriptor:place offset:(size + 65535) / 65536 * 65536],
                           onA = [heap newTextureWithDescriptor:place offset:65536];
            sample(@[b, onA]);
            check([(id)b sampledMemory] != nil && ![(id)b updateSampled] && ![(id)onA updateSampled], "textures of a heap have copies");
            draw(a);
            check(![(id)b updateSampled], "a draw into one leaves the others as they are");
            check([(id)onA updateSampled], "but for one that has the same bytes");
        }
        id waiting = [(id)gDevice pool];
        id<MTLTexture> small = plane(pool[2], 1);
        NSUInteger (^waitingBytes)(void) = ^{
            return [[waiting valueForKey:@"bytes"] unsignedIntegerValue];
        };
        for (int f = 0; f < 44; f++) {
            static NSUInteger made;
            if (f == 4) {
                made = [waiting made];
            }
            @autoreleasepool {
                id<MTLCommandBuffer> c = encode(@[small]);
                [c commit];
                [c waitUntilCompleted];
            }
            usleep(2000);
            if (f == 43) {
                printf("space: 40 frames made %lu memories for their jobs; %lu taken again so far\n", (unsigned long)([waiting made] - made),
                       (unsigned long)[waiting reused]);
                check([waiting made] - made <= 4, "frames take their jobs' memory again"); // some: Metal lets go on a thread of its own
            }
        }
        // Core Animation's way: a picture of 20 passes in one command buffer, each into a new texture that the next one samples
        NSUInteger madeBefore = 0;
        const int kPictures = 30, kPasses = 20;
        MTLTextureDescriptor *own = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:48 mipmapped:NO];
        own.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        own.storageMode = MTLStorageModePrivate;
        for (int f = 0; f < kPictures; f++) {
            if (f == 5) {
                madeBefore = [waiting made];
            }
            @autoreleasepool {
                id<MTLCommandBuffer> c = [queue commandBuffer];
                id<MTLTexture> last = small;
                for (int p = 0; p < kPasses; p++) {
                    id<MTLTexture> next = [gDevice newTextureWithDescriptor:own];
                    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.colorAttachments[0].texture = next;
                    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
                    [e setRenderPipelineState:state];
                    [e setVertexBuffer:vertices offset:0 atIndex:0];
                    [e setFragmentSamplerState:sampler atIndex:0];
                    [e setFragmentTexture:last atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [e endEncoding];
                    last = next;
                }
                [c commit];
                [c waitUntilCompleted];
            }
            usleep(2000);
        }
        const NSUInteger madeSince = [waiting made] - madeBefore;
        printf("space: %d pictures of %d passes made %lu memories for their jobs\n", kPictures - 5, kPasses, (unsigned long)madeSince);
        check(madeSince <= 25, "pictures of many passes take their jobs' memory again");
        Class memory = NSClassFromString(@"BroadcomV3D71Memory");
        @autoreleasepool {
            void *first = NULL;
            @autoreleasepool {
                id a = [memory memoryForJobWithLength:300000 device:gDevice], b = [memory memoryForJobWithLength:300000 device:gDevice];
                first = [a contents];
                check(first != NULL && [b contents] != first, "two in use at once are not the same");
                b = nil;
            }
            id small = [memory memoryForJobWithLength:200000 device:gDevice];
            const NSUInteger before = [waiting reused];
            id again = [memory memoryForJobWithLength:290000 device:gDevice];
            check([small length] < 250000 + 32768, "one much larger than asked for is not given");
            check([waiting reused] == before + 1 && [again length] >= 290000, "one that is let go is taken again");
            NSMutableArray *many = [NSMutableArray array];
            for (int i = 0; i < 100; i++) {
                [many addObject:[memory memoryForJobWithLength:1 << 20 device:gDevice]];
            }
            [many removeAllObjects];
        }
        printf("space: %.1f MB wait for jobs\n", waitingBytes() / 1e6);
        check(waitingBytes() != 0 && waitingBytes() <= 64 << 20, "no more than 64 MB waits");
        for (int i = 0; i < 110 && waitingBytes() != 0; i++) {
            usleep(100000);
        }
        check(waitingBytes() == 0, "and nothing after ten seconds without a job");
        check([[(id)gDevice copies] waiting] == 0, "nor a copy of a surface without textures");
        printf("space: %s\n", gFailed == 0 ? "all hold" : "FAILED");
        return gFailed != 0;
    }
}
