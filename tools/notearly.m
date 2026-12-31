// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  notearly.m
//
//  Command buffers with and without what speaks against a commit that returns while the GPU still draws: each reason of enum BroadcomV3D71NotEarly (BroadcomV3D71CommandQueue.h). tools/notearly.sh runs it on the
//  V3D in software, and compares what the recorder of BroadcomV3D71Pace.h told with what is noted here.
//
//  notearly <functions> <notes>    The file that V3DPICTURE names is written here. Notes: a line for each command buffer, in the order of their commits: <case> <the reason, 0: none> <the surface of the display's
//  name that it draws into first, 0: none> <whether it works with one> <its thread, 0: the main one> <times that memory went back before it, -1: any number>
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <pthread.h>
#import <sys/stat.h>

@interface NSObject (Private)
- (void)setCommitSynchronously:(BOOL)does;
- (void)encodeSignalEventScheduled:(id<MTLEvent>)event value:(uint64_t)value;
@end

// The numbers of enum BroadcomV3D71NotEarly
enum { kEarly, kNotAlone, kNotDraws, kNotReady, kNotOurs, kNotShown, kOverSurface, kInPlace, kLacksTiles, kHasEvent, kHasSet, kHasSample };
enum { kSide = 512, kSmall = 64 };
static id<MTLDevice> gDevice;
static id<MTLRenderPipelineState> gColour, gPlaced, gShows, gElements, gSamples; // one colour; by corners out of a buffer, from the base vertex on; a texture; a buffer's elements; the samples of a pixel
static id<MTLComputePipelineState> gFills;
static FILE *gNotes;

static void ask(const char *text)
{
    [@(text) writeToFile:@(getenv("V3DPICTURE")) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static id<MTLCommandQueue> newQueue(void)
{
    MTLCommandQueueDescriptor *d = [MTLCommandQueueDescriptor new];
    [(id)d setCommitSynchronously:YES]; // as WindowServer's
    return [gDevice newCommandQueueWithDescriptor:d];
}

static MTLTextureDescriptor *descriptorOf(NSUInteger side)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:side height:side mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return d;
}

static id<MTLTexture> surfaceNamed(NSString *name, NSUInteger side)
{
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(side), (id)kIOSurfaceHeight: @(side), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'), (id)kIOSurfaceName: name});
    return [gDevice newTextureWithDescriptor:descriptorOf(side) iosurface:surface plane:0];
}

/// As another program draws into its surface
static void changes(id<MTLTexture> texture)
{
    static int value;
    IOSurfaceLock(texture.iosurface, 0, NULL);
    memset(IOSurfaceGetBaseAddress(texture.iosurface), ++value, IOSurfaceGetAllocSize(texture.iosurface));
    IOSurfaceUnlock(texture.iosurface, 0, NULL);
}

static MTLRenderPassDescriptor *passInto(id<MTLTexture> into)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    return d;
}

static void draw(id<MTLCommandBuffer> buffer, MTLRenderPassDescriptor *pass, id<MTLRenderPipelineState> with, id<MTLTexture> texture)
{
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:with];
    [encoder setFragmentTexture:texture atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
}

/// Before the commit: the notes are in the order of the commits
static void note(const char *name, int reason, id<MTLTexture> page, BOOL touches, int given)
{
    uint64_t thread;
    pthread_threadid_np(NULL, &thread);
    fprintf(gNotes, "%s %d %u %d %llu %d\n", name, reason, page != nil ? IOSurfaceGetID(page.iosurface) : 0, touches, pthread_main_np() != 0 ? 0 : thread, given);
}

/// One command buffer that `encodes`; `page`: it draws into that before
static void buffer(id<MTLCommandQueue> queue, const char *name, int reason, id<MTLTexture> page, int given, void (^encodes)(id<MTLCommandBuffer> buffer))
{
    @autoreleasepool {
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        if (page != nil) {
            draw(buffer, passInto(page), gColour, nil);
        }
        if (encodes != nil) {
            encodes(buffer);
        }
        note(name, reason, page, page != nil || strstr(name, "-touches") != NULL, given);
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.error != nil) {
            fprintf(stderr, "notearly: %s: WRONG: %s\n", name, buffer.error.localizedDescription.UTF8String);
            exit(1);
        }
    }
}

static void *runs(void *block)
{
    @autoreleasepool {
        ((__bridge void (^)(void))block)();
    }
    return NULL;
}

static void cases(void)
{
    id<MTLCommandQueue> queue = newQueue();
    id<MTLTexture> page = surfaceNamed(@"CA Framebuffer", kSide), other = surfaceNamed(@"CA Framebuffer", kSide), small = surfaceNamed(@"CA Framebuffer", kSmall), capture = surfaceNamed(@"SL.1:CaptureSurface", kSide);
    id<MTLTexture> photo = surfaceNamed(@"a window", kSide), window = surfaceNamed(@"another window", kSide), own = [gDevice newTextureWithDescriptor:descriptorOf(kSide)];
    id<MTLBuffer> bytes = [gDevice newBufferWithLength:kSide * kSide * 4 options:MTLResourceStorageModeShared];
    ask("pace");
    [[queue commandBuffer] commit]; // after which the plug-in looks whether somebody asked

    // Nothing speaks against these
    buffer(queue, "plain", kEarly, page, -1, nil);
    changes(photo);
    buffer(queue, "window-changed", kEarly, page, -1, ^(id<MTLCommandBuffer> b) { // what an old copy that notes nothing gets is known before the first job
        const float corners[12] = {0};
        [b addScheduledHandler:^(id<MTLCommandBuffer> done) {}];
        [b addCompletedHandler:^(id<MTLCommandBuffer> done) {}];
        draw(b, passInto(own), gShows, photo);
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passInto(page)];
        [e setRenderPipelineState:gPlaced];
        [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        draw(b, passInto(page), gShows, own);
    });

    id<MTLCommandBuffer> first = [queue commandBuffer], second = [queue commandBuffer];
    [first enqueue];
    [second enqueue];
    draw(first, passInto(page), gColour, nil);
    draw(second, passInto(page), gColour, nil);
    note("second-of-two", kNotAlone, page, YES, -1);
    [second commit]; // which waits for the first
    note("first-of-two", kNotAlone, page, YES, -1);
    [first commit];
    [second waitUntilCompleted];

    buffer(queue, "blit", kNotDraws, page, -1, ^(id<MTLCommandBuffer> b) {
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
        [e fillBuffer:bytes range:NSMakeRange(0, 256) value:1];
        [e endEncoding];
    });
    buffer(queue, "kernel", kNotDraws, page, -1, ^(id<MTLCommandBuffer> b) {
        id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
        [e setComputePipelineState:gFills];
        [e setBuffer:bytes offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
    });
    buffer(queue, "counts", kNotDraws, page, -1, ^(id<MTLCommandBuffer> b) {
        MTLRenderPassDescriptor *d = passInto(page);
        d.visibilityResultBuffer = bytes;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
        [e setRenderPipelineState:gColour];
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    });

    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDraw;
    l.inheritPipelineState = l.inheritBuffers = YES;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:MTLResourceStorageModeShared];
    [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0];
    buffer(queue, "list", kNotReady, page, -1, ^(id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passInto(page)];
        [e setRenderPipelineState:gPlaced];
        [e setVertexBuffer:bytes offset:0 atIndex:0];
        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
        [e endEncoding];
    });
    const MTLDrawIndexedPrimitivesIndirectArguments arguments = {.indexCount = 3, .instanceCount = 1, .baseVertex = 1};
    id<MTLBuffer> indirect = [gDevice newBufferWithBytes:&arguments length:sizeof(arguments) options:MTLResourceStorageModeShared];
    buffer(queue, "base-vertex", kNotReady, page, -1, ^(id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passInto(page)];
        [e setRenderPipelineState:gPlaced];
        [e setVertexBuffer:bytes offset:0 atIndex:0];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:bytes indexBufferOffset:0 indirectBuffer:indirect indirectBufferOffset:0];
        [e endEncoding];
    });

    buffer(queue, "capture-beside", kNotOurs, page, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(capture), gColour, nil);
    });
    buffer(queue, "small-page", kNotOurs, small, -1, nil); // the name alone does not do
    id<MTLBuffer> rows = [gDevice newBufferWithLength:kSmall * kSmall * 4 options:MTLResourceStorageModeShared];
    id<MTLTexture> overBuffer = [rows newTextureWithDescriptor:descriptorOf(kSmall) offset:0 bytesPerRow:kSmall * 4];
    buffer(queue, "into-a-buffer", kNotOurs, page, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(overBuffer), gColour, nil);
    });

    buffer(queue, "own-alone", kNotShown, nil, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(own), gColour, nil);
    });
    buffer(queue, "page-read-touches", kNotShown, nil, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(own), gShows, page);
    });

    // (the plug-in knows a surface by a texture that it has or had)
    id<MTLBuffer> over = [gDevice newBufferWithBytesNoCopy:IOSurfaceGetBaseAddress(photo.iosurface) length:16384 options:MTLResourceStorageModeShared deallocator:nil];
    void *memory = NULL;
    posix_memalign(&memory, 16384, 16384);
    memset(memory, 0, 16384);
    for (int i = 0; i < 2; i++) {
        id<MTLBuffer> corners = i == 0 ? over : [gDevice newBufferWithBytesNoCopy:memory length:16384 options:MTLResourceStorageModeShared deallocator:nil];
        buffer(queue, i == 0 ? "buffer-over-surface" : "programs-memory", i == 0 ? kOverSurface : kEarly, page, -1, ^(id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passInto(page)];
            [e setRenderPipelineState:gPlaced];
            [e setVertexBuffer:corners offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e endEncoding];
        });
    }

    MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1024 resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead];
    id<MTLTexture> elements = [bytes newTextureWithDescriptor:d offset:0 bytesPerRow:4096];
    buffer(queue, "buffers-elements", kInPlace, page, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(page), gElements, elements);
    });
    d = descriptorOf(kSmall);
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> four = [gDevice newTextureWithDescriptor:d];
    buffer(queue, "four-samples", kInPlace, page, -1, ^(id<MTLCommandBuffer> b) {
        draw(b, passInto(page), gSamples, four);
    });

    // Each gets a copy, and then a pass that does not store what it draws there (V3DCOPIED=2): from then on the copy notes what it lacks
    for (int i = 0; i < 2; i++) {
        id<MTLTexture> const from = i == 0 ? window : other;
        buffer(queue, i == 0 ? "window-gets-copy" : "page-gets-copy-touches", kNotShown, nil, -1, ^(id<MTLCommandBuffer> b) {
            draw(b, passInto(own), gShows, from);
        });
        buffer(queue, i == 0 ? "into-window" : "into-other-page", i == 0 ? kNotOurs : kEarly, i == 0 ? nil : other, -1, i != 0 ? nil : ^(id<MTLCommandBuffer> b) {
            draw(b, passInto(window), gColour, nil);
        });
        changes(from);
        buffer(queue, i == 0 ? "window-lacks" : "page-lacks", i == 0 ? kLacksTiles : kEarly, page, -1, ^(id<MTLCommandBuffer> b) {
            draw(b, passInto(page), gShows, from);
        });
        buffer(queue, "made-right", kEarly, page, -1, ^(id<MTLCommandBuffer> b) { // by the one before
            draw(b, passInto(page), gShows, from);
        });
    }

    id<MTLSharedEvent> event = [gDevice newSharedEvent];
    event.signaledValue = 1;
    buffer(queue, "waits", kHasEvent, page, -1, ^(id<MTLCommandBuffer> b) {
        [b encodeWaitForEvent:event value:1];
    });
    buffer(queue, "signals", kHasEvent, page, -1, ^(id<MTLCommandBuffer> b) {
        [b encodeSignalEvent:event value:2];
    });
    buffer(queue, "signals-scheduled", kHasEvent, page, -1, ^(id<MTLCommandBuffer> b) {
        [(id)b encodeSignalEventScheduled:event value:3];
    });
    buffer(queue, "blit-and-event", kNotDraws, page, -1, ^(id<MTLCommandBuffer> b) { // the first of the two reasons
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
        [e fillBuffer:bytes range:NSMakeRange(0, 256) value:0];
        [e endEncoding];
        [b encodeSignalEvent:event value:4];
    });

    id<MTLResidencySet> set = [gDevice newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
    [set addAllocation:bytes];
    [set commit];
    buffer(queue, "set", kHasSet, page, -1, ^(id<MTLCommandBuffer> b) {
        [b useResidencySet:set];
    });
    id<MTLCommandQueue> withSet = newQueue();
    [withSet addResidencySet:set];
    buffer(withSet, "queues-set", kHasSet, page, -1, nil);

    MTLCounterSampleBufferDescriptor *c = [MTLCounterSampleBufferDescriptor new];
    c.counterSet = gDevice.counterSets.firstObject;
    c.sampleCount = 4;
    c.storageMode = MTLStorageModeShared;
    id<MTLCounterSampleBuffer> times = [gDevice newCounterSampleBufferWithDescriptor:c error:NULL];
    for (int i = 0; i < 2; i++) { // before the last pass, and behind it
        buffer(queue, i == 0 ? "time-before" : "time-behind", kHasSample, page, -1, ^(id<MTLCommandBuffer> b) {
            MTLRenderPassDescriptor *p = passInto(page);
            MTLRenderPassSampleBufferAttachmentDescriptor *s = p.sampleBufferAttachments[0];
            s.sampleBuffer = times;
            s.startOfVertexSampleIndex = i == 0 ? 0 : MTLCounterDontSample;
            s.endOfFragmentSampleIndex = i == 0 ? MTLCounterDontSample : 1;
            s.endOfVertexSampleIndex = s.startOfFragmentSampleIndex = MTLCounterDontSample;
            draw(b, p, gColour, nil);
        });
    }

    // Another thread's
    pthread_t thread;
    pthread_create(&thread, NULL, runs, (__bridge void *)^{
        buffer(queue, "threads-picture", kEarly, page, -1, nil);
        buffer(queue, "threads-other", kNotShown, nil, -1, ^(id<MTLCommandBuffer> b) {
            draw(b, passInto(own), gColour, nil);
        });
    });
    pthread_join(thread, NULL);

    // Two pieces of the program's memory that the GPU had go back while the next picture is prepared, which takes V3DSOFTFREES microseconds each. And nothing before the one after that
    buffer(queue, "before-giving", kEarly, page, -1, nil);
    @autoreleasepool {
        id<MTLBuffer> gone[2];
        for (int i = 0; i < 2; i++) {
            gone[i] = [gDevice newBufferWithBytesNoCopy:memory length:16384 options:MTLResourceStorageModeShared deallocator:nil];
        }
        id<MTLBuffer> const one = gone[0], another = gone[1];
        buffer(queue, "has-them", kEarly, page, -1, ^(id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passInto(page)];
            [e setRenderPipelineState:gPlaced];
            for (int i = 0; i < 2; i++) {
                [e setVertexBuffer:i == 0 ? one : another offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [e endEncoding];
        });
    }
    buffer(queue, "gave-back", kEarly, page, 2, nil);
    buffer(queue, "gave-nothing", kEarly, page, 0, nil);

    // How many go into one page before another is drawn into
    for (const char *at = "baabaaab"; *at != 0; at++) {
        buffer(queue, "pages", kEarly, *at == 'a' ? page : other, -1, nil);
    }
    ask("pace end");
    buffer(queue, "empty", kNotShown, nil, -1, nil);
}

/// The log's thread begins 0.2 s after the end and is slow: until nothing came for a second. (The error output is a file)
static void untilTold(void)
{
    off_t last = -1;
    for (int quiet = 0, all = 0; quiet < 10 && all < 600; all++) {
        struct stat now = {0};
        usleep(100000);
        fstat(STDERR_FILENO, &now);
        quiet = now.st_size == last ? quiet + 1 : 0;
        last = now.st_size;
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gNotes = argc > 2 ? fopen(argv[2], "w") : NULL;
        if (gDevice == nil || gNotes == NULL || ![gDevice.name containsString:@"V3D"]) {
            fprintf(stderr, "notearly: FAILED: no V3D, or no place for the notes\n");
            return 2;
        }
        id<MTLLibrary> library = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        id<MTLRenderPipelineState> __strong *const pipelines[] = {&gColour, &gPlaced, &gShows, &gElements, &gSamples};
        NSString *const functions[][2] = {{@"corner", @"colour"}, {@"placed", @"colour"}, {@"corner", @"shows"}, {@"corner", @"elements"}, {@"corner", @"samples"}};
        NSError *error = nil;
        for (int i = 0; i < 5; i++) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:functions[i][0]];
            d.fragmentFunction = [library newFunctionWithName:functions[i][1]];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            d.supportIndirectCommandBuffers = i == 1;
            *pipelines[i] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
            if (*pipelines[i] == nil) {
                fprintf(stderr, "notearly: FAILED: no pipeline: %s\n", error.localizedDescription.UTF8String);
                return 1;
            }
        }
        gFills = [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:@"fills"] error:&error];
        cases();
        untilTold();
        fclose(gNotes);
        return 0;
    }
}
