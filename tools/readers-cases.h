// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// readers-cases.h: a part of readers.m: one trap each. Six times, or READERSROUNDS=<n>: the first has no copies yet, and in the last ones it is known who reads them.

typedef void (^Steps)(World *w, int round);

static const struct Part kAll = {0, 0, 1, 1}, kMiddle = {0.1f, 0.1f, 0.7f, 0.75f}, kLow = {0.55f, 0.5f, 0.4f, 0.45f}, kThere = {0.25f, 0.28f, 0.2f, 0.2f}, kElsewhere = {0.7f, 0.7f, 0.2f, 0.2f};

/// One draw into a texture. `vertex` nil: corners with the call
static void one(World *w, id<MTLRenderCommandEncoder> e, int into, int second, NSString *vertex, NSString *fragment, struct Part at, int from, struct Part where, struct Said said, uint32_t how)
{
    struct Corner q[6];
    two(q, at, where);
    if (vertex == nil) {
        [e setVertexBytes:q length:sizeof(q) atIndex:0];
    } else {
        [e setVertexBuffer:w->drawn offset:0 atIndex:0];
    }
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
    [e setFragmentSamplerState:w->samplers[0] atIndex:0];
    [e setFragmentTexture:from >= 0 ? w->all[from] : nil atIndex:0];
    [e setRenderPipelineState:[w pipeline:vertex ?: @"corners" with:fragment into:w->all[into].pixelFormat second:second >= 0 ? w->tile[second].pixelFormat : MTLPixelFormatInvalid depth:NO samples:1 how:how]];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

static id<MTLRenderCommandEncoder> begins(World *w, id<MTLCommandBuffer> b, int into, MTLLoadAction load)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = w->all[into];
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    return [b renderCommandEncoderWithDescriptor:p];
}

static const struct Said kPlainly = {{1, 1, 1, 1}, {0.01f, 0, 0, 0.02f}};
static struct Said coloured(float red) { return (struct Said){{red, 0.6f, 0.3f, 0.7f}, {0.01f, 0, 0, 0.02f}}; }

static void paint(World *w, id<MTLCommandBuffer> b, int into, struct Part at, int from, float red)
{
    id<MTLRenderCommandEncoder> e = begins(w, b, into, MTLLoadActionLoad);
    one(w, e, into, -1, nil, from < 0 ? @"plain" : @"mixed", at, from, kAll, coloured(red), 1);
    [e endEncoding];
}
static void take(World *w, id<MTLCommandBuffer> b, int from, int into, struct Part where)
{
    id<MTLRenderCommandEncoder> e = begins(w, b, into, MTLLoadActionDontCare);
    one(w, e, into, -1, nil, @"take", kAll, from, where, kPlainly, 0);
    [e endEncoding];
}

/// Does something while another thread samples a texture, whole, by a queue of its own
static void withReader(World *w, int which, id<MTLRenderPipelineState> takes, id<MTLTexture> aside, void (^does)(void))
{
    dispatch_group_t const reading = dispatch_group_create();
    _Atomic BOOL done = NO, *const over = &done;
    dispatch_group_async(reading, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        while (!atomic_load(over)) {
            @autoreleasepool {
                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                p.colorAttachments[0].texture = aside;
                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                struct Corner q[6];
                two(q, kAll, kAll);
                id<MTLCommandBuffer> own = [w->other commandBuffer];
                id<MTLRenderCommandEncoder> e = [own renderCommandEncoderWithDescriptor:p];
                [e setVertexBytes:q length:sizeof(q) atIndex:0];
                [e setVertexBytes:&kPlainly length:sizeof(kPlainly) atIndex:1];
                [e setFragmentSamplerState:w->samplers[0] atIndex:0];
                [e setFragmentTexture:w->all[which] atIndex:0];
                [e setRenderPipelineState:takes];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                [e endEncoding];
                [own commit];
                [own waitUntilCompleted];
            }
        }
    });
    does();
    atomic_store(over, YES);
    dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
}

static void runCases(World *first, FILE *out, int asked, char **names)
{
    void (^with)(NSString *, Steps) = ^(NSString *name, Steps steps) {
        BOOL wanted = asked == 0;
        for (int i = 0; i < asked; i++) {
            wanted |= [name isEqualToString:@(names[i])];
        }
        if (!wanted) {
            return;
        }
        gChance = 4711;
        World *w = [World new];
        const int rounds = getenv("READERSROUNDS") != NULL ? atoi(getenv("READERSROUNDS")) : [name hasPrefix:@"channels"] ? 2 : 6;
        for (int round = 0; round < rounds; round++) {
            @autoreleasepool {
                gWhat = [NSMutableString string];
                readsOf(w);
                steps(w, round);
                [w putInto:out name:[name stringByAppendingFormat:@".%d", round] error:nil];
            }
        }
    };
    void (^now)(id<MTLCommandBuffer>) = ^(id<MTLCommandBuffer> b) {
        [b commit];
        [b waitUntilCompleted];
        if (b.error != nil) {
            fprintf(stderr, "readers: %s\n", b.error.localizedDescription.UTF8String);
        }
    };
    // What a pass samples is drawn by a command buffer that has not run when this one is encoded, so nothing is noted of it yet; and its second draw samples something that is
    with(@"encodedbefore", ^(World *w, int round) {
        id<MTLCommandBuffer> a = [w->queue commandBuffer], b = [w->queue commandBuffer];
        paint(w, a, kWhole, kMiddle, -1, 0.3f * (float)round);
        paint(w, a, kWhole, kLow, -1, 0.9f);
        paint(w, b, kScreen, kLow, -1, 0.8f);
        id<MTLRenderCommandEncoder> e = begins(w, b, kSmall, MTLLoadActionDontCare);
        one(w, e, kSmall, -1, nil, @"take", kAll, kWhole, kAll, kPlainly, 0);
        one(w, e, kSmall, -1, nil, @"take", kLow, kScreen, kThere, kPlainly, 0);
        [e endEncoding];
        now(a);
        now(b);
    });
    // The one that reads is encoded first, so there is a copy when the other is encoded, in which nothing is yet
    with(@"readerfirst", ^(World *w, int round) {
        id<MTLCommandBuffer> a = [w->queue commandBuffer], b = [w->queue commandBuffer];
        paint(w, b, kScreen, kLow, -1, 0.8f);
        id<MTLRenderCommandEncoder> e = begins(w, b, kSmall, MTLLoadActionDontCare);
        one(w, e, kSmall, -1, nil, @"take", kAll, kWhole, kAll, kPlainly, 0);
        one(w, e, kSmall, -1, nil, @"take", kLow, kScreen, kThere, kPlainly, 0);
        [e endEncoding];
        paint(w, a, kWhole, kLow, -1, 0.3f * (float)round);
        now(a);
        now(b);
    });
    // The same with a pass that is half encoded when that happens
    with(@"halfencoded", ^(World *w, int round) {
        id<MTLCommandBuffer> a = [w->queue commandBuffer], b = [w->queue commandBuffer];
        paint(w, a, kWhole, kMiddle, -1, 0.3f * (float)round);
        paint(w, a, kWhole, kLow, -1, 0.9f);
        id<MTLRenderCommandEncoder> e = begins(w, b, kSmall, MTLLoadActionDontCare);
        one(w, e, kSmall, -1, nil, @"take", kAll, kWhole, kAll, kPlainly, 0);
        now(a);
        one(w, e, kSmall, -1, nil, @"take", kLow, kPattern, kThere, kPlainly, 0);
        [e endEncoding];
        now(b);
    });
    // The processor writes all of a texture of a heap, which may stay where the GPU samples it; a pass reads it by that texture and by another one over the same memory, whose copy lacks tiles
    with(@"rowslater", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        paint(w, b, kOver, kMiddle, -1, 0.7f);
        paint(w, b, kOver, kLow, -1, 0.3f * (float)round);
        take(w, b, kOver, kTiny, kThere);
        now(b);
        [w write:kOwn region:MTLRegionMake2D(0, 0, gWidth, gHeight)];
        b = [w->queue commandBuffer];
        id<MTLRenderCommandEncoder> e = begins(w, b, kSmall, MTLLoadActionDontCare);
        one(w, e, kSmall, -1, nil, @"take", kAll, kOver, kAll, kPlainly, 0);
        one(w, e, kSmall, -1, nil, @"take", kLow, kOwn, kThere, kPlainly, 0);
        [e endEncoding];
        now(b);
    });
    // Where a pass looks is drawn by the one before it, into a texture over a buffer
    with(@"drawncorners", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        for (int k = 0; k < 2; k++) {
            paint(w, b, kScreen, kMiddle, -1, 0.3f * (float)round + 0.2f * (float)k);
            [w drawsCorners:b];
            id<MTLRenderCommandEncoder> e = begins(w, b, kSmall, MTLLoadActionLoad);
            one(w, e, kSmall, -1, @"drawn", @"take", kAll, kScreen, kThere, kPlainly, 0);
            [e endEncoding];
            paint(w, b, kScreen, kLow, kSmall, 1);
        }
        now(b);
    });
    // or it is written into a buffer by the pass that draws the picture
    with(@"storedcorners", ^(World *w, int round) {
        id<MTLBuffer> const corners = [gDevice newBufferWithLength:6 * 16 options:MTLResourceStorageModeShared];
        [w->keep addObject:corners];
        for (int k = 0; k < 6; k++) { // until then: the first pixel
            const float right = k % 3 == 1 || k == 4, below = k > 1 && k != 3;
            const float one[4] = {right, below, 0.01f * right, 0.01f * below};
            memcpy((uint8_t *)corners.contents + 16 * k, one, sizeof(one));
        }
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        paint(w, b, kScreen, kAll, -1, 0.7f);
        paint(w, b, kScreen, kAll, kSmall, 0.4f);
        for (int k = 0; k < 2; k++) {
            id<MTLRenderCommandEncoder> e = begins(w, b, kScreen, MTLLoadActionLoad);
            [e setFragmentBuffer:corners offset:0 atIndex:3];
            one(w, e, kScreen, -1, nil, @"stores", kAll, -1, kAll, (struct Said){{0.1f * (float)(k + round), 0.6f, 0.3f, 1}, {0.3f + 0.2f * (float)k, 0.4f, 0.3f, 0.3f}}, 0);
            [e endEncoding];
            e = begins(w, b, k ? kSmall : kTiny, MTLLoadActionLoad);
            [e setVertexBuffer:corners offset:0 atIndex:0];
            const struct Said said = kPlainly;
            [e setVertexBytes:&said length:sizeof(said) atIndex:1];
            [e setFragmentSamplerState:w->samplers[0] atIndex:0];
            [e setFragmentTexture:w->all[kScreen] atIndex:0];
            [e setRenderPipelineState:[w pipeline:@"drawn" with:@"take" into:w->all[k ? kSmall : kTiny].pixelFormat second:MTLPixelFormatInvalid depth:NO samples:1 how:0]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e endEncoding];
        }
        paint(w, b, kScreen, kLow, kSmall, 1);
        now(b);
    });
    // and a pass that waits has its corners there, which are drawn again
    with(@"cornersagain", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        for (int k = 0; k < 3; k++) {
            id<MTLRenderCommandEncoder> e = begins(w, b, kScreen, MTLLoadActionLoad);
            one(w, e, kScreen, -1, @"drawn", @"mixed", kAll, kPattern, kThere, coloured(0.2f * (float)(k + round)), 1);
            [e endEncoding];
            [w drawsCorners:b];
        }
        paint(w, b, kScreen, kLow, -1, 1);
        now(b);
    });
    // What a format does not hold: the next pass reads it as 1 or 0, to blend with it or in its function
    const int few[] = {kRed, kRedGreen, kRedHalf};
    for (int k = 0; k < 3; k++) {
        const int into = few[k];
        for (uint32_t how = 0; how < 8; how++) { // (7: a function that reads the tile)
            with([NSString stringWithFormat:@"channels-%@-%@", kNames[into], how == 7 ? @"tile" : how == 4 ? @"alpha" : @(how)], ^(World *w, int round) {
                id<MTLCommandBuffer> b = [w->queue commandBuffer];
                id<MTLRenderCommandEncoder> e = begins(w, b, into, MTLLoadActionLoad);
                one(w, e, into, -1, nil, @"plain", kMiddle, -1, kAll, (struct Said){{0.2f, 0.3f, 0.4f, 0.25f}, {0}}, 0);
                [e endEncoding];
                e = begins(w, b, into, MTLLoadActionLoad);
                one(w, e, into, -1, nil, how == 7 ? @"over" : @"plain", kLow, -1, kAll, (struct Said){{0.6f, 0.5f, 0.7f, 0.5f}, {0}}, how % 7);
                [e endEncoding];
                now(b);
            });
        }
    }
    // A waiting pass has the texture that is written again by an argument buffer, or by its number
    with(@"givenagain", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        take(w, b, kScreen, kSmall, kElsewhere);
        for (int k = 0; k < 3; k++) {
            id<MTLBuffer> arguments = [w arguments:w->all[kSmall]];
            [w->keep addObject:arguments];
            id<MTLRenderCommandEncoder> e = begins(w, b, kScreen, MTLLoadActionLoad);
            [e setFragmentBuffer:arguments offset:0 atIndex:2];
            [e useResource:w->all[kSmall] usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            one(w, e, kScreen, -1, nil, @"given", (struct Part){0.2f * (float)k, 0.1f, 0.4f, 0.5f}, -1, kAll, coloured(1), 1);
            [e endEncoding];
            take(w, b, kScreen, kSmall, kThere);
        }
        paint(w, b, kScreen, kLow, kSmall, 1);
        now(b);
    });
    with(@"numberagain", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        take(w, b, kScreen, kSmall, kElsewhere);
        for (int k = 0; k < 3; k++) {
            id<MTLRenderCommandEncoder> e = begins(w, b, kScreen, MTLLoadActionLoad);
            for (NSUInteger i = 0; i < 4; i++) {
                [e setFragmentTexture:i == 2 ? w->all[kSmall] : w->all[kPattern] atIndex:4 + i];
            }
            one(w, e, kScreen, -1, nil, @"oneof", (struct Part){0.2f * (float)k, 0.1f, 0.4f, 0.5f}, -1, kAll, (struct Said){{1, 1, 1, 1}, {0, 0, 0, 0.6f}}, 1);
            [e endEncoding];
            take(w, b, kScreen, kSmall, kThere);
        }
        paint(w, b, kScreen, kLow, kSmall, 1);
        now(b);
    });
    // The program lets go of what a waiting pass samples as soon as it is encoded; and writes what it samples before the commit
    with(@"letgo", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        id<MTLTexture> const before = w->all[kSmall];
        for (int k = 0; k < 3; k++) {
            @autoreleasepool {
                w->all[kSmall] = [w texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil];
                take(w, b, kScreen, kSmall, kThere);
                paint(w, b, kScreen, (struct Part){0.2f * (float)k, 0.1f, 0.4f, 0.5f}, kSmall, 1);
                w->all[kSmall] = nil;
            }
        }
        w->all[kSmall] = before;
        now(b);
    });
    with(@"writtenbefore", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        paint(w, b, kScreen, kMiddle, kSmall, 0.3f);
        take(w, b, kScreen, kSmall, kThere);
        paint(w, b, kScreen, kLow, kSmall, 1);
        [w write:kSmall region:MTLRegionMake2D(0, 0, 84, 84)];
        IOSurfaceLock(w->surface, 0, NULL);
        memset((uint8_t *)IOSurfaceGetBaseAddress(w->surface) + IOSurfaceGetBytesPerRow(w->surface) * 40, 0x35 + round, IOSurfaceGetBytesPerRow(w->surface) * 50);
        IOSurfaceUnlock(w->surface, 0, NULL);
        now(b);
        b = [w->queue commandBuffer];
        paint(w, b, kScreen, kMiddle, kSmall, 0.3f);
        now(b);
    });
    // A pass samples behind a barrier what it has drawn before it, and goes on with what it laid in the tiles' second colour
    with(@"barrier", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        for (int k = 0; k < 3; k++) {
            paint(w, b, kScreen, kMiddle, kSmall, 0.2f * (float)(k + round));
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
            p.colorAttachments[0].texture = w->all[kScreen];
            p.colorAttachments[0].loadAction = MTLLoadActionLoad;
            p.colorAttachments[0].storeAction = MTLStoreActionStore;
            p.colorAttachments[1].texture = w->tile[k % 2];
            p.colorAttachments[1].loadAction = k == 1 ? MTLLoadActionClear : MTLLoadActionDontCare;
            p.colorAttachments[1].clearColor = MTLClearColorMake(0.7, 0.2, 0.4, 1);
            p.colorAttachments[1].storeAction = MTLStoreActionDontCare;
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            one(w, e, kScreen, k % 2, nil, @"both", (struct Part){0, 0.5f, 1, 0.4f}, -1, kAll, coloured(0.9f), 0);
            [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
            one(w, e, kScreen, k % 2, nil, @"take", (struct Part){0.1f * (float)k, 0, 0.5f, 0.3f}, kScreen, (struct Part){0.3f, 0.55f, 0.3f, 0.3f}, kPlainly, 0);
            one(w, e, kScreen, k % 2, nil, @"use", (struct Part){0.2f, 0.6f, 0.5f, 0.25f}, -1, kAll, coloured(0.5f), 1);
            [e endEncoding];
            take(w, b, kScreen, kSmall, kThere);
        }
        paint(w, b, kScreen, kLow, kSmall, 1);
        now(b);
    });
    // The same picture is the second colour of a pass between the others, or both are read
    with(@"second", ^(World *w, int round) {
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        for (int k = 0; k < 4; k++) {
            paint(w, b, kScreen, (struct Part){0.1f * (float)k, 0.1f, 0.5f, 0.5f}, kSmall, 0.2f * (float)(k + round));
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
            for (NSUInteger i = 0; i < 2; i++) {
                p.colorAttachments[i].texture = w->all[(i == 0) == (k % 2 == 0) ? kWhole : kScreen];
                p.colorAttachments[i].loadAction = MTLLoadActionLoad;
                p.colorAttachments[i].storeAction = MTLStoreActionStore;
            }
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            one(w, e, kScreen, 0, nil, @"both", kLow, -1, kAll, coloured(0.9f), 0);
            [e endEncoding];
            take(w, b, k % 2 == 0 ? kScreen : kWhole, kSmall, kThere);
            take(w, b, k % 2 == 0 ? kWhole : kScreen, kTiny, kElsewhere);
            paint(w, b, kScreen, kThere, kTiny, 0.7f);
        }
        now(b);
    });
    // A waiting pass samples a depth, which is drawn again
    with(@"depthagain", ^(World *w, int round) {
        id<MTLTexture> const deep = [w texture:MTLPixelFormatDepth32Float width:84 height:84 usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil], target = [w texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil];
        id<MTLTexture> const before = w->all[kSmall];
        [w->keep addObject:deep];
        for (int n = 0; n < 2; n++) {
            id<MTLCommandBuffer> b = [w->queue commandBuffer];
            for (int k = 0; k < 4; k++) {
                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                p.colorAttachments[0].texture = target;
                p.colorAttachments[0].loadAction = MTLLoadActionClear;
                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                p.depthAttachment.texture = deep;
                p.depthAttachment.loadAction = MTLLoadActionClear;
                p.depthAttachment.clearDepth = 0.2 + 0.15 * k + 0.1 * round + 0.05 * n;
                p.depthAttachment.storeAction = MTLStoreActionStore;
                [[b renderCommandEncoderWithDescriptor:p] endEncoding];
                w->all[kSmall] = deep;
                paint(w, b, kScreen, (struct Part){0.15f * (float)k, 0.1f, 0.5f, 0.5f}, kSmall, 1);
                w->all[kSmall] = before;
                take(w, b, kScreen, kTiny, kThere);
                paint(w, b, kScreen, kLow, kTiny, 1);
            }
            now(b);
        }
    });
    // Its place in a heap is given to another texture as soon as the pass that samples it is encoded
    with(@"aliasable", ^(World *w, int round) {
        MTLHeapDescriptor *d = [MTLHeapDescriptor new];
        d.storageMode = MTLStorageModeShared;
        d.size = 1 << 20;
        id<MTLHeap> const heap = [gDevice newHeapWithDescriptor:d];
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:84 height:84 mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        t.storageMode = MTLStorageModeShared;
        id<MTLTexture> const before = w->all[kSmall];
        id<MTLCommandBuffer> b = [w->queue commandBuffer];
        for (int k = 0; k < 5; k++) {
            w->all[kSmall] = [heap newTextureWithDescriptor:t];
            [w->keep addObject:w->all[kSmall]];
            take(w, b, kScreen, kSmall, (struct Part){0.15f * (float)k, 0.3f, 0.2f, 0.2f});
            paint(w, b, kScreen, (struct Part){0.15f * (float)k, 0.1f, 0.5f, 0.5f}, kSmall, 1);
            [w->all[kSmall] makeAliasable];
        }
        w->all[kSmall] = before;
        now(b);
    });
    // Another thread that only reads the picture, somewhere else, may not change what the waiting passes come to. (READERSSIZE large enough that the GPU draws groups of several tiles)
    with(@"thread", ^(World *w, int round) {
        NSMutableArray<id<MTLCommandBuffer>> *const several = [NSMutableArray array];
        for (int n = 0; n < 8; n++) {
            id<MTLCommandBuffer> b = [w->queue commandBuffer];
            [several addObject:b];
            for (int k = 0; k < 4; k++) {
                paint(w, b, kScreen, (struct Part){0.05f * (float)(k + n), 0.02f * (float)k, 0.3f, 0.3f}, kSmall, 0.05f * (float)(k + round + n));
                take(w, b, kScreen, kSmall, (struct Part){0.05f * (float)(k + n), 0.1f, 0.06f, 0.06f});
            }
            paint(w, b, kScreen, kLow, kSmall, 1);
        }
        id<MTLRenderPipelineState> const takes = [w pipeline:@"corners" with:@"take" into:MTLPixelFormatBGRA8Unorm second:MTLPixelFormatInvalid depth:NO samples:1 how:0];
        id<MTLTexture> const aside = [w texture:MTLPixelFormatBGRA8Unorm width:32 height:32 usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil];
        withReader(w, kScreen, takes, aside, ^{
            for (int n = 0; n < 8; n++) {
                now(several[(NSUInteger)n]);
            }
        });
    });
    // The same thread reads what a waiting pass has sampled, when another texture over the same memory was drawn into
    with(@"threadagain", ^(World *w, int round) {
        NSMutableArray<id<MTLCommandBuffer>> *const several = [NSMutableArray array];
        for (int n = 0; n < 12; n++) {
            id<MTLCommandBuffer> b = [w->queue commandBuffer];
            [several addObject:b];
            paint(w, b, kScreen, kMiddle, kSecond, 0.3f + 0.05f * (float)n);
            take(w, b, kPlain, kFirst, (struct Part){0.05f * (float)n, 0.1f, 0.3f, 0.3f});
            for (int k = 0; k < 6; k++) { // (that takes a while)
                paint(w, b, kPlain, kAll, kPattern, 0.1f * (float)k);
            }
            paint(w, b, kScreen, kLow, -1, 0.5f);
        }
        id<MTLRenderPipelineState> const takes = [w pipeline:@"corners" with:@"take" into:MTLPixelFormatBGRA8Unorm second:MTLPixelFormatInvalid depth:NO samples:1 how:0];
        id<MTLTexture> const aside = [w texture:MTLPixelFormatBGRA8Unorm width:32 height:32 usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil];
        withReader(w, kSecond, takes, aside, ^{
            for (int n = 0; n < 12; n++) {
                now(several[(NSUInteger)n]);
            }
        });
    });
    // A pass whose draws end within a group of the GPU's tiles: its frame ends with the last tile that they reach, and so does what it stores into the copy for sampling. Three colours of 4, 8 and 8 bytes make
    // tiles of 32 x 32, two of which are a group in 1024 x 1024 pixels; of tiles of 64 x 64 two are one in 2400 x 512. What the processor wrote beside the draws, the copy lacks
    for (int wide = 0; wide < 2; wide++) {
        with(wide ? @"framewide" : @"frame", ^(World *w, int round) {
            const NSUInteger across = wide ? 2400 : 1024, down = wide ? 512 : 1024, ends = wide ? 2200 : 470, beside = wide ? 2240 : 448;
            NSString *const key = wide ? @"frame one" : @"frame three", *const picture = [key stringByAppendingString:@" picture"];
            NSMutableArray<id<MTLTexture>> *colours = w->made[picture];
            if (colours == nil) {
                colours = w->made[picture] = [NSMutableArray array];
                [colours addObject:[w texture:MTLPixelFormatBGRA8Unorm width:across height:down usage:0 at:NSNotFound mode:MTLStorageModeShared with:nil]];
                for (int k = 1; k < (wide ? 1 : 3); k++) {
                    [colours addObject:[w texture:MTLPixelFormatRGBA16Float width:across height:down usage:0 at:NSNotFound mode:MTLStorageModeMemoryless
                                             with:^(MTLTextureDescriptor *t) { t.usage = MTLTextureUsageRenderTarget; }]];
                }
                NSMutableData *all = [NSMutableData dataWithLength:across * down * 4];
                memset(all.mutableBytes, 0x33, all.length);
                [colours[0] replaceRegion:MTLRegionMake2D(0, 0, across, down) mipmapLevel:0 withBytes:all.bytes bytesPerRow:across * 4];
                MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
                p.vertexFunction = [gLibrary newFunctionWithName:@"corners"];
                p.fragmentFunction = [gLibrary newFunctionWithName:wide ? @"plain" : @"three"];
                for (NSUInteger k = 0; k < colours.count; k++) {
                    p.colorAttachments[k].pixelFormat = colours[k].pixelFormat;
                }
                w->made[key] = [gDevice newRenderPipelineStateWithDescriptor:p error:NULL];
            }
            id<MTLTexture> const before = w->all[kSmall];
            w->all[kSmall] = colours[0];
            id<MTLCommandBuffer> b = [w->queue commandBuffer];
            if (round == 0) { // (so that there is a copy)
                take(w, b, kSmall, kWhole, kAll);
                now(b);
                b = [w->queue commandBuffer];
            }
            NSMutableData *strip = [NSMutableData dataWithLength:64 * down * 4];
            memset(strip.mutableBytes, 0x80 + 7 * round, strip.length);
            [colours[0] replaceRegion:MTLRegionMake2D(beside, 0, 64, down) mipmapLevel:0 withBytes:strip.bytes bytesPerRow:64 * 4];
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
            for (NSUInteger k = 0; k < colours.count; k++) {
                p.colorAttachments[k].texture = colours[k];
                p.colorAttachments[k].loadAction = k == 0 ? MTLLoadActionLoad : MTLLoadActionDontCare;
                p.colorAttachments[k].storeAction = k == 0 ? MTLStoreActionStore : MTLStoreActionDontCare;
            }
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            struct Corner q[6];
            two(q, (struct Part){0, 0, (float)ends / (float)across, 1}, kAll);
            const struct Said said = coloured(0.15f * (float)round);
            [e setVertexBytes:q length:sizeof(q) atIndex:0];
            [e setVertexBytes:&said length:sizeof(said) atIndex:1];
            [e setRenderPipelineState:w->made[key]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e endEncoding];
            take(w, b, kSmall, kWhole, kAll);
            now(b);
            w->all[kSmall] = before;
        });
    }
    readsOf(nil);
    fclose(out);
}
