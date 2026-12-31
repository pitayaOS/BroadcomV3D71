// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  filmpaths.m
//
//  filmpaths <filmpaths.metallib> <folder> [<case>]: a film whose numbers somebody changes between the encoding of its draw, when they are compared with those that a program was made for, and
//  its job: every way that Metal allows. A line for each case and picture with the sum of its bytes, and with <folder> named the pictures as they are. tools/filmpaths.sh compares them with
//  those of the driver without such programs.
//
//  In each case the buffer holds old numbers when the draw is encoded, for which there is a program after the first picture, and others from the third picture on when the job runs.
//
//  COVER=1: over the middle of each film lies an opaque rectangle, 2: over all of it, and the passes keep what was there. The driver leaves out what is hidden so just when it decides which program the film gets.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>

enum { kWide = 208, kHigh = 120, kPictures = 6 };
struct Matrix { float red[3], green[3], blue[3], add[3]; };
struct Curve { float until[4], slope[4], start[4], scale[4], shift[4], power[4], add[4]; };
struct Film { struct Matrix yuv; struct Curve toLight; struct Matrix screen; struct Curve toScreen; };

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue, gOther;
static id<MTLLibrary> gLibrary;
static id<MTLTexture> gPlanes[2];
static id<MTLSamplerState> gSampler;

static struct Curve curve(float until, float slope, float scale, float shift, float power, float add)
{
    struct Curve c;
    for (int i = 0; i < 4; i++) {
        c.until[i] = until; c.slope[i] = slope; c.start[i] = 0; c.scale[i] = scale; c.shift[i] = shift; c.power[i] = power; c.add[i] = add;
    }
    return c;
}

static struct Film numbers(int kind)
{
    const float some = 0.02f * (float)kind;
    return (struct Film){.yuv = {{1.1644f, 1.1644f, 1.1644f}, {0, -0.2132f - some, 2.1124f}, {1.7927f - some, -0.5329f, 0}, {-0.9729f + some, 0.3015f, -1.1334f}},
                         .toLight = curve(0.081f + some, 1 / 4.5f, 1 / 1.099f, 0.099f / 1.099f, 1 / 0.45f + some, 0),
                         .screen = {{0.8225f - some, 0.0332f, 0.0171f}, {0.1774f + some, 0.9669f, 0.0724f}, {0, 0, 0.9108f - some}, {some / 4, 0, 0}},
                         .toScreen = curve(0.0031308f, 12.92f, powf(1.055f, 2.4f), 0, 1 / 2.4f, -0.055f + some / 8)};
}

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment, MTLPixelFormat format, BOOL spare, BOOL listed)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = format;
    d.colorAttachments[1].pixelFormat = spare ? MTLPixelFormatRGBA16Float : MTLPixelFormatInvalid;
    d.supportIndirectCommandBuffers = listed;
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        printf("filmpaths: FAILED: no pipeline of %s: %s\n", fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

static id<MTLComputePipelineState> kernel(NSString *name)
{
    return [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:NULL];
}

static id<MTLTexture> target(MTLPixelFormat format, BOOL memory)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kWide height:kHigh mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = memory ? MTLStorageModeShared : MTLStorageModeMemoryless;
    return [gDevice newTextureWithDescriptor:t];
}

/// `from`'s numbers into `to` by a kernel, or by an address, or into the texture over it
static void copies(id<MTLCommandBuffer> b, id<MTLBuffer> to, id<MTLBuffer> from, BOOL far, id<MTLTexture> image)
{
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:kernel(image != nil ? @"copies_image" : far ? @"copies_far" : @"copies")];
    const uint64_t address = to.gpuAddress;
    if (far) {
        [e setBytes:&address length:sizeof(address) atIndex:0];
        [e useResource:to usage:MTLResourceUsageWrite];
    } else {
        [e setBuffer:to offset:0 atIndex:0];
    }
    [e setTexture:image atIndex:0];
    [e setBuffer:from offset:0 atIndex:1];
    if (image != nil) {
        [e dispatchThreads:MTLSizeMake(image.width, image.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
    } else {
        [e dispatchThreads:MTLSizeMake(sizeof(struct Film) / 4, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    }
    [e endEncoding];
}

static const float kCorners[4][4] = {{-1, 1, 0, 0}, {-1, -1, 0, 1}, {1, 1, 1, 0}, {1, -1, 1, 1}};

static void film(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, id<MTLBuffer> buffer, NSUInteger offset)
{
    [e setRenderPipelineState:state];
    [e setFragmentSamplerState:gSampler atIndex:0];
    [e setFragmentTexture:gPlanes[0] atIndex:0];
    [e setFragmentTexture:gPlanes[1] atIndex:1];
    [e setFragmentBuffer:buffer offset:offset atIndex:1];
    [e setVertexBytes:kCorners length:sizeof(kCorners) atIndex:0];
}

static void drawFilm(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, id<MTLBuffer> buffer)
{
    film(e, state, buffer, 0);
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

static id<MTLRenderPipelineState> gCovers[2]; // [1]: for passes with a second colour
static int gCover;

static void cover(id<MTLRenderCommandEncoder> e, BOOL spare)
{
    if (gCover == 0) {
        return;
    }
    const float x = gCover == 1 ? 0.5f : 1, corners[4][4] = {{-x, x}, {-x, -x}, {x, x}, {x, -x}};
    [e setViewport:(MTLViewport){0, 0, kWide, kHigh, 0, 1}];
    [e setRenderPipelineState:gCovers[spare]];
    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

/// A pass whose picture is kept for the next: only such ones are looked at
static void clears(id<MTLCommandBuffer> b, MTLRenderPassDescriptor *d)
{
    if (gCover != 0) {
        [[b renderCommandEncoderWithDescriptor:d] endEncoding];
        d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    }
}

/// How many draws the plug-in left out until now, how many it drew around what covers them, and the pixels that this spared
static void hidden(uint64_t counts[3])
{
    static void (*tell)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            tell = (void (*)(uint64_t *))dlsym(dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY), "BroadcomV3D71HiddenCounts");
        }
    }
    memset(counts, 0, 3 * sizeof(*counts));
    if (tell != NULL) {
        tell(counts);
    }
}

static const char *const kCases[] = {"kernel", "kernel-far", "before", "queue", "processor", "handler", "memory", "surface", "surface-draws", "image", "painted", "first", "first-far", "part", "part-after", "list",
                                     "list-late", "list-first", "pointed", "indirect", "loose", "gone", "twice", "offsets", "spare", "spare-late", "heap", "threads"};

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 3) {
            return 2;
        }
        setvbuf(stdout, NULL, _IOLBF, 0);
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        gOther = [gDevice newCommandQueue];
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        if (gLibrary == nil) {
            printf("filmpaths: FAILED: no library\n");
            return 1;
        }
        [NSFileManager.defaultManager createDirectoryAtPath:@(argv[2]) withIntermediateDirectories:YES attributes:nil error:NULL];
        for (int k = 0; k < 2; k++) {
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:k == 0 ? MTLPixelFormatR8Unorm : MTLPixelFormatRG8Unorm width:64 height:64 mipmapped:NO];
            gPlanes[k] = [gDevice newTextureWithDescriptor:t];
            uint8_t bytes[64 * 128];
            for (int i = 0; i < 64 * 128; i++) {
                bytes[i] = (uint8_t)(40 + (i % 128 * 3 + i / 128 * 2) % 180);
            }
            [gPlanes[k] replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:bytes bytesPerRow:128];
        }
        gSampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        gCover = getenv("COVER") != NULL ? atoi(getenv("COVER")) : 0;
        for (int k = 0; k < 2; k++) {
            gCovers[k] = pipeline(@"corners", @"covers", MTLPixelFormatBGRA8Unorm, k != 0, NO);
        }
        for (size_t c = 0; c < sizeof(kCases) / sizeof(kCases[0]); c++) @autoreleasepool {
            NSString *name = @(kCases[c]);
            if (argc > 3 && ![name isEqualToString:@(argv[3])]) {
                continue;
            }
            uint64_t were[3];
            hidden(were);
            BOOL (^is)(NSString *) = ^BOOL(NSString *one) { return [name isEqualToString:one]; };
            const BOOL spare = [name hasPrefix:@"spare"], lists = [name hasPrefix:@"list"], parts = [name hasPrefix:@"part"], surface = [name hasPrefix:@"surface"], first = [name hasPrefix:@"first"];
            __block id<MTLRenderPipelineState> state = pipeline(@"corners", spare ? @"film_spare" : is(@"pointed") ? @"film_pointed" : @"film", MTLPixelFormatBGRA8Unorm, spare, lists);
            id<MTLRenderPipelineState> paints = pipeline(@"whole", @"paints", MTLPixelFormatRGBA32Float, NO, NO), hands = pipeline(is(@"first-far") ? @"hands_far" : @"hands_first", @"nothing", MTLPixelFormatBGRA8Unorm, NO, NO);
            id<MTLSharedEvent> event = [gDevice newSharedEvent];
            // The buffer with the film's numbers, and another way to its memory
            id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0], also = to;
            id<MTLTexture> image = nil;
            IOSurfaceRef pages = NULL;
            id<MTLHeap> heap = nil;
            if (is(@"memory")) {
                vm_address_t at = 0;
                vm_allocate(mach_task_self(), &at, 16384, VM_FLAGS_ANYWHERE);
                to = [gDevice newBufferWithBytesNoCopy:(void *)at length:16384 options:0 deallocator:nil];
                also = [gDevice newBufferWithBytesNoCopy:(void *)at length:16384 options:0 deallocator:nil];
            } else if (surface) {
                pages = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @16, (id)kIOSurfaceHeight: @64, (id)kIOSurfaceBytesPerElement: @16, (id)kIOSurfaceBytesPerRow: @256, (id)kIOSurfacePixelFormat: @(0x52476641)});
                to = [gDevice newBufferWithBytesNoCopy:IOSurfaceGetBaseAddress(pages) length:16384 options:0 deallocator:nil];
                MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:16 height:64 mipmapped:NO];
                t.usage = MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
                image = [gDevice newTextureWithDescriptor:t iosurface:pages plane:0];
            } else if (is(@"image") || is(@"painted")) {
                MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:16 height:16 mipmapped:NO];
                t.usage = MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
                image = [to newTextureWithDescriptor:t offset:0 bytesPerRow:256];
            } else if (is(@"heap")) {
                MTLHeapDescriptor *h = [MTLHeapDescriptor new];
                h.type = MTLHeapTypePlacement;
                h.size = 65536;
                h.storageMode = MTLStorageModeShared;
                h.hazardTrackingMode = MTLHazardTrackingModeTracked;
                heap = [gDevice newHeapWithDescriptor:h];
                to = [heap newBufferWithLength:4096 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked offset:16384];
                also = [heap newBufferWithLength:4096 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked offset:16384];
            }
            if (to == nil || also == nil || ((surface || is(@"image") || is(@"painted")) && image == nil)) {
                printf("%s: FAILED: there is no such buffer here\n", name.UTF8String);
                continue;
            }
            id<MTLBuffer> small = [gDevice newBufferWithLength:4096 options:0];
            id<MTLTexture> into = target(MTLPixelFormatBGRA8Unorm, YES);
            id<MTLIndirectCommandBuffer> list = nil;
            if (lists) {
                MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
                d.commandTypes = MTLIndirectCommandTypeDraw;
                d.inheritBuffers = NO;
                d.inheritPipelineState = NO;
                d.maxVertexBufferBindCount = d.maxFragmentBufferBindCount = 4;
                list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:1 options:0];
                id<MTLIndirectRenderCommand> one = [list indirectRenderCommandAtIndex:0];
                memcpy((uint8_t *)small.contents + 1024, kCorners, sizeof(kCorners));
                [one setRenderPipelineState:state];
                [one setVertexBuffer:small offset:1024 atIndex:0];
                [one setFragmentBuffer:to offset:0 atIndex:1];
                [one drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:0];
            }
            for (int n = 0; n < kPictures; n++) @autoreleasepool {
                const int then = n < 2 ? 0 : n; // what the job finds; at the encoding there is 0
                id<MTLBuffer> from = [gDevice newBufferWithLength:4096 options:0];
                *(struct Film *)from.contents = numbers(then);
                *(struct Film *)to.contents = numbers(0);
                id<MTLCommandBuffer> ahead = nil, b = nil;
                const struct Matrix tint = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0, 0.02f, 0}};
                if (is(@"queue") || is(@"processor") || is(@"handler")) { // what the film's job waits for
                    b = [gQueue commandBuffer];
                    [b encodeWaitForEvent:event value:(uint64_t)n + 1];
                } else if (is(@"before")) {
                    ahead = [gQueue commandBuffer];
                    copies(ahead, also, from, NO, nil);
                    [ahead commit];
                    b = [gQueue commandBuffer];
                } else {
                    b = is(@"loose") ? [gQueue commandBufferWithUnretainedReferences] : [gQueue commandBuffer];
                }
                if (is(@"kernel") || is(@"kernel-far") || is(@"memory") || is(@"pointed") || is(@"list-late") || is(@"indirect") || is(@"heap") || is(@"loose") || is(@"gone") || is(@"spare-late") || is(@"offsets")) {
                    copies(b, also, from, is(@"kernel-far"), nil);
                } else if (is(@"image") || is(@"surface")) {
                    copies(b, nil, from, NO, image);
                } else if (is(@"painted") || is(@"surface-draws")) {
                    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                    d.colorAttachments[0].texture = image;
                    d.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                    d.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:paints];
                    const uint32_t wide = 16;
                    [e setFragmentBuffer:from offset:0 atIndex:1];
                    [e setFragmentBytes:&wide length:4 atIndex:2];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [e endEncoding];
                }
                MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                d.colorAttachments[0].texture = into;
                d.colorAttachments[0].loadAction = MTLLoadActionClear;
                d.colorAttachments[0].clearColor = MTLClearColorMake(0.4, 0.2, 0.7, 1);
                d.colorAttachments[0].storeAction = MTLStoreActionStore;
                if (spare) {
                    d.colorAttachments[1].texture = target(MTLPixelFormatRGBA16Float, NO);
                    d.colorAttachments[1].loadAction = MTLLoadActionClear;
                    d.colorAttachments[1].clearColor = MTLClearColorMake(0.6, 0.1, 0.3, 1);
                    d.colorAttachments[1].storeAction = MTLStoreActionDontCare;
                    *(int *)small.contents = 0;
                }
                clears(b, d);
                if (parts) {
                    id<MTLParallelRenderCommandEncoder> all = [b parallelRenderCommandEncoderWithDescriptor:d];
                    id<MTLRenderCommandEncoder> one = [all renderCommandEncoder], two = [all renderCommandEncoder];
                    if (is(@"part-after")) {
                        [one setRenderPipelineState:hands];
                        [one setVertexBuffer:to offset:0 atIndex:1];
                        [one setVertexBuffer:from offset:0 atIndex:2];
                        [one drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
                        [one memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageVertex beforeStages:MTLRenderStageFragment];
                        drawFilm(two, state, to);
                    } else {
                        drawFilm(one, state, to);
                        [two setViewport:(MTLViewport){20, 20, 90, 70, 0, 1}];
                        drawFilm(two, state, from);
                    }
                    cover(two, NO);
                    [one endEncoding];
                    [two endEncoding];
                    [all endEncoding];
                } else {
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
                    if (is(@"list-first")) {
                        [e setRenderPipelineState:hands];
                        [e setVertexBuffer:to offset:0 atIndex:1];
                        [e setVertexBuffer:from offset:0 atIndex:2];
                        [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
                        [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageVertex beforeStages:MTLRenderStageFragment];
                    }
                    if (first) {
                        const uint64_t address = to.gpuAddress;
                        [e setRenderPipelineState:hands];
                        if (is(@"first-far")) {
                            [e setVertexBytes:&address length:8 atIndex:1];
                            [e useResource:to usage:MTLResourceUsageWrite stages:MTLRenderStageVertex];
                        } else {
                            [e setVertexBuffer:to offset:0 atIndex:1];
                        }
                        [e setVertexBuffer:from offset:0 atIndex:2];
                        [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
                        [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageVertex beforeStages:MTLRenderStageFragment];
                        drawFilm(e, state, to);
                    } else if (lists) {
                        [e setFragmentSamplerState:gSampler atIndex:0];
                        [e setFragmentTexture:gPlanes[0] atIndex:0];
                        [e setFragmentTexture:gPlanes[1] atIndex:1];
                        [e useResource:to usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
                        [e useResource:small usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
                        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
                    } else if (is(@"pointed")) {
                        film(e, state, small, 0);
                        *(uint64_t *)small.contents = to.gpuAddress;
                        [e setFragmentBytes:&tint length:sizeof(tint) atIndex:2];
                        [e useResource:to usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
                        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                    } else if (is(@"indirect")) {
                        film(e, state, to, 0);
                        *(MTLDrawPrimitivesIndirectArguments *)small.contents = (MTLDrawPrimitivesIndirectArguments){4, 1, 0, 0};
                        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip indirectBuffer:small indirectBufferOffset:0];
                    } else if (is(@"offsets")) { // three draws with one binding, and one with the numbers at another place of the same buffer
                        *(struct Film *)((uint8_t *)to.contents + 2048) = numbers(1);
                        for (int k = 0; k < 4; k++) {
                            [e setViewport:(MTLViewport){50.0 * k, 10, 45, 100, 0, 1}];
                            if (k == 0) {
                                film(e, state, to, 0);
                            }
                            [e setFragmentBufferOffset:k == 2 ? 2048 : 0 atIndex:1];
                            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                        }
                    } else if (spare) {
                        film(e, state, to, 0);
                        [e setFragmentBuffer:small offset:0 atIndex:2];
                        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                    } else {
                        drawFilm(e, state, to);
                    }
                    cover(e, spare);
                    [e endEncoding];
                }
                if (is(@"part") || is(@"list") || is(@"twice")) { // the processor, before the commit
                    *(struct Film *)to.contents = numbers(then);
                }
                if (spare && n % 2 != 0) { // now it reads the second colour too, which its pass may have left out by then
                    *(int *)small.contents = 1;
                }
                if (is(@"twice")) { // and once more in the same command buffer, with a kernel between
                    copies(b, to, from, NO, nil);
                    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
                    [e setViewport:(MTLViewport){20, 20, 90, 70, 0, 1}];
                    *(struct Film *)from.contents = numbers(then + 1);
                    drawFilm(e, state, to);
                    cover(e, NO);
                    [e endEncoding];
                }
                if (is(@"gone")) { // all that the draw was made with but its command buffer
                    state = nil;
                }
                if (is(@"threads")) { // four queues with one pipeline, whose buffers change until the commit; the sums in their order
                    NSMutableArray<NSString *> *sums = [NSMutableArray arrayWithArray:@[@"", @"", @"", @""]];
                    dispatch_apply(4, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t t) {
                        id<MTLCommandQueue> own = [gDevice newCommandQueue];
                        id<MTLBuffer> mine = [gDevice newBufferWithLength:4096 options:0];
                        id<MTLTexture> picture = target(MTLPixelFormatBGRA8Unorm, YES);
                        uint64_t sum = 0;
                        for (int k = 0; k < 12; k++) @autoreleasepool {
                            *(struct Film *)mine.contents = numbers((k + (int)t) % 3);
                            id<MTLCommandBuffer> its = [own commandBuffer];
                            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                            pass.colorAttachments[0].texture = picture;
                            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                            clears(its, pass);
                            id<MTLRenderCommandEncoder> e = [its renderCommandEncoderWithDescriptor:pass];
                            drawFilm(e, state, mine);
                            cover(e, NO);
                            [e endEncoding];
                            *(struct Film *)mine.contents = numbers((k * 5 + (int)t) % 7);
                            [its commit];
                            [its waitUntilCompleted];
                            NSMutableData *pixels = [NSMutableData dataWithLength:kWide * kHigh * 4];
                            [picture getBytes:pixels.mutableBytes bytesPerRow:kWide * 4 fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
                            for (NSUInteger i = 0; i < pixels.length; i++) {
                                sum = (sum ^ ((const uint8_t *)pixels.bytes)[i]) * 0x100000001b3ull;
                            }
                        }
                        @synchronized(sums) {
                            sums[t] = [NSString stringWithFormat:@"%016llx", sum];
                        }
                    });
                    printf("threads-%d %s\n", n, [sums componentsJoinedByString:@" "].UTF8String);
                }
                if (is(@"handler")) { // somebody else's completion handler writes them
                    id<MTLCommandBuffer> before = [gOther commandBuffer];
                    [before addCompletedHandler:^(__unused id<MTLCommandBuffer> done) {
                        *(struct Film *)to.contents = numbers(then);
                        event.signaledValue = (uint64_t)n + 1;
                    }];
                    [b commit];
                    usleep(5000);
                    [before commit];
                } else if (is(@"processor")) {
                    [b commit];
                    usleep(20000);
                    *(struct Film *)to.contents = numbers(then);
                    event.signaledValue = (uint64_t)n + 1;
                } else if (is(@"queue")) {
                    [b commit];
                    usleep(5000);
                    id<MTLCommandBuffer> before = [gOther commandBuffer];
                    copies(before, to, from, NO, nil);
                    [before encodeSignalEvent:event value:(uint64_t)n + 1];
                    [before commit];
                } else {
                    [b commit];
                }
                [b waitUntilCompleted];
                if (is(@"gone")) {
                    state = pipeline(@"corners", @"film", MTLPixelFormatBGRA8Unorm, NO, NO);
                }
                NSMutableData *pixels = [NSMutableData dataWithLength:kWide * kHigh * 4];
                [into getBytes:pixels.mutableBytes bytesPerRow:kWide * 4 fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
                uint64_t sum = 0xcbf29ce484222325;
                for (NSUInteger i = 0; i < pixels.length; i++) {
                    sum = (sum ^ ((const uint8_t *)pixels.bytes)[i]) * 0x100000001b3ull;
                }
                printf("%s-%d %016llx%s%s\n", name.UTF8String, n, sum, b.error != nil ? " error: " : "", b.error.localizedDescription.UTF8String ?: "");
                [pixels writeToFile:[@(argv[2]) stringByAppendingFormat:@"/%@-%d.raw", name, n] atomically:YES];
            }
            uint64_t now[3];
            hidden(now);
            fprintf(stderr, "hidden %s %llu %llu\n", name.UTF8String, now[0] - were[0], now[1] - were[1]);
            fprintf(stderr, "case %s\n", name.UTF8String);
            if (pages != NULL) {
                CFRelease(pages);
            }
        }
    }
    return 0;
}
