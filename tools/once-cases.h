// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// once-cases.h: a part of once.m: command buffers with one trap each. Three pictures of each: the first has no copies yet, the second has them.

/// What is to come of it where everything is on: some of it is drawn early; passes are one, and nothing is drawn early; nothing of both; whatever
enum Expected { kEarly, kJoined, kApart, kWhatever };

typedef void (^Steps)(World *w, id<MTLCommandBuffer> b, int picture);

/// Over some of a picture. `from`: a small one, or nil: the pattern
static void paint(World *w, id<MTLCommandBuffer> b, id<MTLTexture> t, struct Part at, id<MTLTexture> from, float red, id<MTLTexture> second, MTLLoadAction secondLoads)
{
    MTLRenderPassDescriptor *p = [w passInto:t load:MTLLoadActionLoad];
    if (second != nil) {
        p.colorAttachments[1].texture = second;
        p.colorAttachments[1].loadAction = secondLoads;
        p.colorAttachments[1].clearColor = MTLClearColorMake(0.2, red, 0.9, 1);
        p.colorAttachments[1].storeAction = MTLStoreActionDontCare;
    }
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
    struct Corner q[6];
    const struct Said said = {{red, 0.8f, 0.4f, 0.7f}, {0.01f, 0, 0, 0.02f}};
    two(q, at, (struct Part){0, 0, 1, 1});
    [w on:e corners:q count:6 byCall:YES];
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
    [e setFragmentSamplerState:w->samplers[0] atIndex:0];
    [e setFragmentTexture:from ?: w->pattern atIndex:0];
    [e setRenderPipelineState:[w pipeline:@"corners" with:@"paint" into:t.pixelFormat second:second.pixelFormat depth:NO how:1]];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    if (second != nil) {
        if (secondLoads != MTLLoadActionClear) {
            [e setRenderPipelineState:[w pipeline:@"corners" with:@"lay" into:t.pixelFormat second:second.pixelFormat depth:NO how:0]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
        [e setRenderPipelineState:[w pipeline:@"corners" with:@"use" into:t.pixelFormat second:second.pixelFormat depth:NO how:1]];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    [e endEncoding];
}

static const struct Part kMiddle = {0.1f, 0.1f, 0.7f, 0.75f}, kLow = {0.55f, 0.5f, 0.4f, 0.45f}, kThere = {0.25f, 0.28f, 0.13f, 0.19f};

/// A into the picture, B some of it into a small one, C puts that somewhere else
static void three(World *w, id<MTLCommandBuffer> b, int picture, id<MTLTexture> t, id<MTLTexture> read, id<MTLTexture> little, int kind)
{
    paint(w, b, t, kMiddle, nil, 0.3f * (float)picture, nil, 0);
    [w take:read into:little level:0 kind:kind at:kThere on:b];
    paint(w, b, t, kLow, little, 1, nil, 0);
}

static void dispatch(World *w, id<MTLCommandBuffer> b, id<MTLTexture> from, id<MTLTexture> to)
{
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:[w kernel:@"tint"]];
    [e setTexture:from atIndex:0];
    [e setTexture:to atIndex:1];
    [e dispatchThreads:MTLSizeMake(80, 80, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
}

/// A pass into a small one whose functions get at the picture's memory by a buffer
static void byBuffer(World *w, id<MTLCommandBuffer> b, id<MTLBuffer> memory, NSUInteger offset, float across, id<MTLTexture> to)
{
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:[w passInto:to load:MTLLoadActionDontCare]];
    struct Corner q[6];
    const struct Said said = {{1, 1, 1, 1}, {across, kHeight, 0, 0}};
    two(q, (struct Part){0, 0, 1, 1}, (struct Part){0, 0, 0.9f, 0.9f});
    [w on:e corners:q count:6 byCall:YES];
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
    [e setFragmentBuffer:memory offset:offset atIndex:1];
    [e setRenderPipelineState:[w pipeline:@"corners" with:@"bytes" into:to.pixelFormat second:MTLPixelFormatInvalid depth:NO how:0]];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [e endEncoding];
}

static int runCases(World *w, FILE *out, int asked, char **names)
{
    const char *only = getenv("ONCEEXPECT");
    const BOOL expects = only != NULL;
    __block int wrong = 0;
    void (^one)(NSString *, enum Expected, Steps) = ^(NSString *name, enum Expected expected, Steps steps) {
        BOOL wanted = asked == 0;
        for (int i = 0; i < asked; i++) {
            wanted |= [name isEqualToString:@(names[i])];
        }
        if (!wanted) {
            return;
        }
        gChance = 4711;
        [w fill];
        uint64_t before[8], after[8];
        counts(before);
        for (int picture = 0; picture < (getenv("ONCEPICTURES") != NULL ? atoi(getenv("ONCEPICTURES")) : 3); picture++) { // (more, to see what takes the time)
            @autoreleasepool {
                gWhat = [NSMutableString string];
                MTLCommandBufferDescriptor *d = [MTLCommandBufferDescriptor new];
                d.errorOptions = getenv("ONCESTATES") != NULL ? MTLCommandBufferErrorOptionEncoderExecutionStatus : MTLCommandBufferErrorOptionNone;
                id<MTLCommandBuffer> b = [w->queue commandBufferWithDescriptor:d];
                steps(w, b, picture);
                [b commit];
                [b waitUntilCompleted];
                for (id<MTLCommandBufferEncoderInfo> info in b.error.userInfo[MTLCommandBufferEncoderInfoErrorKey]) {
                    says(@" %ld", (long)info.errorState);
                }
                [w putInto:out name:[name stringByAppendingFormat:@".%d", picture] all:YES error:b.error];
            }
        }
        counts(after);
        const uint64_t joined = after[0] - before[0], early = after[1] - before[1];
        fprintf(stderr, "once: %s: %llu passes drawn with the one before, %llu times some early, %llu set aside, %llu copies not stored\n", name.UTF8String, joined, early, after[3] - before[3], after[5] - before[5]);
        const BOOL right = expected == kEarly ? early != 0 && joined != 0 : expected == kJoined ? early == 0 && joined != 0 : expected == kApart ? early == 0 && joined == 0 : YES;
        if (expects && !right) {
            fprintf(stderr, "once: %s: UNEXPECTED: that was to be %s\n", name.UTF8String, expected == kEarly ? "drawn early in part, and together" : expected == kJoined ? "drawn together" : "drawn one after the other");
            wrong++;
        }
    };
    // Where it looks: known, or not
    for (int kind = 0; kind < kKinds; kind++) {
        one([NSString stringWithFormat:@"looks-%s", kNames[kind]], kind == kWave || kind == kVertices ? kApart : kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
            three(w, b, n, w->screen, w->screen, w->small[0], kind);
        });
    }
    // By which texture
    one(@"twin", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->screen, w->twin, w->small[0], kExact); });
    one(@"view", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->screen, w->view, w->small[0], kExact); });
    one(@"over", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->own, w->over, w->small[0], kExact); });
    one(@"twinwrites", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        paint(w, b, w->twin, kLow, nil, 1, nil, 0);
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:(struct Part){0.5f, 0.45f, 0.2f, 0.2f} on:b];
        paint(w, b, w->screen, (struct Part){0, 0, 0.3f, 0.3f}, w->small[0], 1, nil, 0);
    });
    one(@"overwrites", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->own, kMiddle, nil, 0.4f * (float)n, nil, 0);
        [w take:w->own into:w->small[0] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->over, kLow, nil, 1, nil, 0);
        [w take:w->own into:w->small[3] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->own, (struct Part){0, 0, 0.3f, 0.3f}, w->small[0], 1, nil, 0);
        paint(w, b, w->own, (struct Part){0.7f, 0, 0.3f, 0.3f}, w->small[3], 1, nil, 0);
    });
    one(@"buffer", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        byBuffer(w, b, w->ofSurface, 0, (float)(IOSurfaceGetBytesPerRow(w->surface) / 4), w->small[0]);
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    one(@"heapbuffer", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        id<MTLBuffer> memory = [w->heap newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared offset:0];
        paint(w, b, w->own, kMiddle, nil, 0.4f * (float)n, nil, 0);
        byBuffer(w, b, memory, 0, 512, w->small[0]);
        paint(w, b, w->own, kLow, w->small[0], 1, nil, 0);
    });
    one(@"useheap", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) { // the functions may read whatever is in the heap
        paint(w, b, w->own, kMiddle, nil, 0.4f * (float)n, nil, 0);
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:[w passInto:w->small[0] load:MTLLoadActionClear]];
        [e useHeap:w->heap stages:MTLRenderStageFragment];
        [w draw:e into:w->small[0] second:nil cleared:NO depth:NO reads:@[]];
        [e endEncoding];
        paint(w, b, w->own, kLow, w->small[0], 1, nil, 0);
    });
    one(@"argument", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        id<MTLArgumentEncoder> given = [[gLibrary newFunctionWithName:@"given"] newArgumentEncoderWithBufferIndex:2];
        id<MTLBuffer> arguments = [gDevice newBufferWithLength:MAX(given.encodedLength, 16) options:MTLResourceStorageModeShared];
        [given setArgumentBuffer:arguments offset:0];
        [given setTexture:w->pattern atIndex:0];
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:[w passInto:w->small[0] load:MTLLoadActionDontCare]];
        struct Corner q[6];
        const struct Said said = {{1, 1, 1, 1}, {0}};
        two(q, (struct Part){0, 0, 1, 1}, kThere);
        [w on:e corners:q count:6 byCall:YES];
        [e setVertexBytes:&said length:sizeof(said) atIndex:1];
        [e setFragmentSamplerState:w->samplers[0] atIndex:0];
        [e setFragmentBuffer:arguments offset:0 atIndex:2];
        [e useResource:w->screen usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [e useResource:w->pattern usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [e setRenderPipelineState:[w pipeline:@"corners" with:@"given" into:MTLPixelFormatBGRA8Unorm second:MTLPixelFormatInvalid depth:NO how:0]];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
        [given setTexture:w->screen atIndex:0]; // another by the time that it runs
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    // What the waiting pass samples is written again
    one(@"again", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:(struct Part){0, 0, 0.2f, 0.2f} on:b];
        paint(w, b, w->screen, kMiddle, w->small[0], 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
        [w take:w->screen into:w->small[0] level:0 kind:kFourCorners at:kThere on:b];
        paint(w, b, w->screen, (struct Part){0, 0, 0.3f, 0.3f}, w->small[0], 1, nil, 0);
    });
    one(@"againlarge", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, w->small[6], 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[6] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, kLow, w->small[6], 1, nil, 0);
    });
    one(@"aliased", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, w->small[1], 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[2] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, kLow, w->small[1], 1, nil, 0);
    });
    one(@"levels", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, w->small[4], 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[4] level:1 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, (struct Part){0.8f, 0.8f, 0.04f, 0.05f}, w->small[4], 1, nil, 0);
    });
    one(@"byprocessor", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
        [w write:w->small[0] region:MTLRegionMake2D(10, 10, 40, 50)]; // before the commit
        paint(w, b, w->screen, kMiddle, w->small[0], 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    // Long ones
    one(@"chain", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) {
        for (int k = 0; k < 12; k++) {
            const float x = 0.07f * (float)k;
            paint(w, b, w->screen, (struct Part){x, 0.05f * (float)(k % 5), 0.3f, 0.6f}, w->small[(k + 1) % 2 * 3], 0.1f * (float)(k + n), k % 3 == 1 ? w->memoryless[0] : nil, MTLLoadActionDontCare);
            [w take:w->screen into:w->small[k % 2 * 3] level:0 kind:k % 3 == 0 ? kFourCorners : kExact at:(struct Part){x, 0.1f, 0.12f, 0.2f} on:b];
            if (k % 4 == 3) {
                [w take:w->screen into:w->small[1] level:0 kind:kBeside at:(struct Part){0.8f - x, 0.6f, 0.12f, 0.2f} on:b];
            }
        }
        paint(w, b, w->screen, kLow, w->small[1], 1, nil, 0);
    });
    one(@"forty", kJoined, ^(World *w, id<MTLCommandBuffer> b, int n) {
        for (int k = 0; k < 40; k++) {
            paint(w, b, w->screen, (struct Part){0.02f * (float)k, 0.015f * (float)(k * 7 % 40), 0.2f, 0.3f}, nil, 0.1f * (float)(k % 10) + 0.05f * (float)n, nil, 0);
        }
    });
    one(@"hundreds", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) { // two pictures in turns, of which one goes into the other: each has to look at many that come after it
        for (int k = 0; k < 300; k++) {
            id<MTLTexture> const t = k % 2 ? w->plain : w->screen;
            paint(w, b, t, (struct Part){0.003f * (float)k, 0.1f, 0.1f, 0.1f}, k % 6 == 5 ? w->screen : w->small[k % 3 == 0 ? 3 : 0], 0.1f * (float)(k % 10) + 0.05f * (float)n, nil, 0);
        }
    });
    one(@"beside", kJoined, ^(World *w, id<MTLCommandBuffer> b, int n) { // others between them have nothing to do with it
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        paint(w, b, w->half, kMiddle, nil, 0.4f * (float)n, nil, 0);
        [w take:w->pattern into:w->small[0] level:0 kind:kExact at:kThere on:b];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    // Between them is something else than a pass
    one(@"kernel", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->plain, kMiddle, nil, 0.4f * (float)n, nil, 0);
        dispatch(w, b, w->plain, w->small[0]);
        paint(w, b, w->plain, kLow, w->small[0], 1, nil, 0);
    });
    one(@"kernelwrites", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->plain, kMiddle, nil, 0.4f * (float)n, nil, 0);
        dispatch(w, b, w->pattern, w->plain);
        paint(w, b, w->plain, kMiddle, nil, 1, nil, 0);
        dispatch(w, b, w->plain, w->small[0]);
    });
    one(@"copied", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
        [e copyFromTexture:w->screen sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(60, 40, 0) sourceSize:MTLSizeMake(84, 84, 1) toTexture:w->small[0] destinationSlice:0 destinationLevel:0
             destinationOrigin:MTLOriginMake(0, 0, 0)];
        [e endEncoding];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    one(@"event", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        id<MTLSharedEvent> event = [gDevice newSharedEvent];
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        [b encodeSignalEvent:event value:1];
        paint(w, b, w->screen, kLow, nil, 1, nil, 0);
    });
    // Other colours, and kinds of passes
    one(@"secondcleared", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, w->memoryless[0], MTLLoadActionDontCare);
        paint(w, b, w->screen, kLow, nil, 1, w->memoryless[0], MTLLoadActionClear);
    });
    one(@"secondlater", kJoined, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        paint(w, b, w->screen, kLow, nil, 1, w->memoryless[0], MTLLoadActionClear);
        paint(w, b, w->screen, kThere, nil, 1, w->memoryless[0], MTLLoadActionDontCare);
    });
    one(@"secondother", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, w->memoryless[0], MTLLoadActionDontCare);
        paint(w, b, w->screen, kLow, nil, 1, w->memoryless[1], MTLLoadActionDontCare);
    });
    one(@"half", kEarly, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->half, w->half, w->small[0], kExact); });
    one(@"ten", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->ten, w->ten, w->small[0], kExact); });
    one(@"curved", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) { three(w, b, n, w->curved, w->curved, w->small[0], kExact); });
    one(@"nothing", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) { // a pass without a draw
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        [[b renderCommandEncoderWithDescriptor:[w passInto:w->screen load:MTLLoadActionLoad]] endEncoding];
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:kThere on:b];
        [[b renderCommandEncoderWithDescriptor:[w passInto:w->small[0] load:MTLLoadActionClear]] endEncoding];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    one(@"cleared", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        [w take:w->screen into:w->small[0] level:0 kind:kExact at:kThere on:b];
        [[b renderCommandEncoderWithDescriptor:[w passInto:w->screen load:MTLLoadActionClear]] endEncoding];
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
    });
    one(@"counted", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        paint(w, b, w->screen, kMiddle, nil, 0.4f * (float)n, nil, 0);
        MTLRenderPassDescriptor *p = [w passInto:w->screen load:MTLLoadActionLoad];
        p.visibilityResultBuffer = w->visible;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:16];
        [w draw:e into:w->screen second:nil cleared:NO depth:NO reads:@[]];
        [e endEncoding];
        paint(w, b, w->screen, kLow, nil, 1, nil, 0);
    });
    // Whoever comes later
    one(@"later", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) { // reads in the next command buffer what this one drew last
        [w take:w->screen into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
    });
    one(@"laterwave", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        [w take:w->screen into:w->small[6] level:0 kind:kWave at:(struct Part){0, 0, 1, 1} on:b];
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
    });
    one(@"laterkernel", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        dispatch(w, b, w->screen, w->small[3]);
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
    });
    one(@"laterview", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        [w take:w->view into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
    });
    one(@"laterover", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        [w take:w->over into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
        three(w, b, n, w->own, w->own, w->small[0], kExact);
    });
    one(@"lastread", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) { // by the same buffer, behind the last pass into it
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
        [w take:w->screen into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
        [w take:w->screen into:w->small[3] level:0 kind:kWave at:(struct Part){0, 0, 1, 1} on:b];
    });
    one(@"otherqueue", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
        id<MTLCommandBuffer> before = [w->other commandBuffer]; // what the picture before left
        [w take:w->screen into:w->small[6] level:0 kind:kWave at:(struct Part){0, 0, 1, 1} on:before];
        [before commit];
        [before waitUntilCompleted];
    });
    // Another thread reads the picture all the time, by a queue of its own: what it gets is nobody's business, but what it has made of the copy may not stay there
    dispatch_group_t const reading = dispatch_group_create();
    id<MTLTexture> const aside = [w texture:MTLPixelFormatBGRA8Unorm width:200 height:180 levels:1 at:NSNotFound];
    id<MTLRenderPipelineState> const waves = [w pipeline:@"corners" with:@"wave" into:MTLPixelFormatBGRA8Unorm second:MTLPixelFormatInvalid depth:NO how:0];
    one(@"threads", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) {
        dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
        for (int k = 0; k < 6; k++) {
            paint(w, b, w->screen, (struct Part){0.1f * (float)k, 0.05f * (float)k, 0.4f, 0.5f}, w->small[0], 0.15f * (float)(k + n), nil, 0);
            [w take:w->screen into:w->small[0] level:0 kind:k % 2 ? kExact : kFourCorners at:(struct Part){0.1f * (float)k, 0.1f, 0.12f, 0.2f} on:b];
        }
        paint(w, b, w->screen, kLow, w->small[0], 1, nil, 0);
        [w take:w->screen into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
        dispatch_group_async(reading, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            for (int k = 0; k < 25; k++) {
                @autoreleasepool {
                    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                    p.colorAttachments[0].texture = aside;
                    p.colorAttachments[0].storeAction = MTLStoreActionStore;
                    struct Corner q[6];
                    const struct Said said = {{1, 1, 1, 1}, {0}};
                    two(q, (struct Part){0, 0, 1, 1}, (struct Part){0, 0, 1, 1});
                    id<MTLCommandBuffer> own = [w->other commandBuffer];
                    id<MTLRenderCommandEncoder> e = [own renderCommandEncoderWithDescriptor:p];
                    [e setVertexBytes:q length:sizeof(q) atIndex:0];
                    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
                    [e setFragmentSamplerState:w->samplers[0] atIndex:0];
                    [e setFragmentTexture:w->screen atIndex:0];
                    [e setRenderPipelineState:waves];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                    [e endEncoding];
                    [own commit];
                    [own waitUntilCompleted];
                }
            }
        });
    });
    dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
    one(@"rewritten", kWhatever, ^(World *w, id<MTLCommandBuffer> b, int n) { // the processor writes some of the picture between two command buffers
        [w write:w->screen region:MTLRegionMake2D(100, 70, 150, 90)];
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
        [w take:w->screen into:w->small[6] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:b];
    });
    one(@"residency", kApart, ^(World *w, id<MTLCommandBuffer> b, int n) {
        id<MTLResidencySet> set = [gDevice newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
        if (set == nil) {
            return;
        }
        [set addAllocation:w->corners];
        [set commit];
        [b useResidencySet:set];
        three(w, b, n, w->screen, w->screen, w->small[0], kExact);
    });
    fclose(out);
    return wrong != 0;
}
