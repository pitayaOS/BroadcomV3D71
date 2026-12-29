// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// past: pictures that the CPU puts past a texture's rows into the copy that the GPU samples, and takes out of it (-movePastRows:...). A model on the CPU says what each has to
// have. Beside the plain way there and back: a program that writes over its memory as soon as the call returns; parts, 3D, formats of 1 to 16 bytes, lines with room between them;
// buffers and blits; a pass that draws on top; levels, copies and fillings after it; views; two textures over the same bytes of a heap; and another thread's jobs meanwhile.
//   past [<rounds of the threads>]
//   tools/past.sh runs it with the GPU in software, also with rows full of 0xee until somebody asks for them (V3DROWS=2) and with small textures too (V3DSTRAIGHT=2)
#import <Metal/Metal.h>
#include <pthread.h>

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;
static id<MTLComputePipelineState> turn[2];
static int failed, tried;

struct Kind { MTLPixelFormat format; NSUInteger bytes; };
static const struct Kind kinds[] = {{MTLPixelFormatR8Uint, 1}, {MTLPixelFormatRG8Uint, 2}, {MTLPixelFormatR16Uint, 2}, {MTLPixelFormatRGBA8Uint, 4}, {MTLPixelFormatR32Uint, 4},
                                    {MTLPixelFormatRGBA16Uint, 8}, {MTLPixelFormatRG32Uint, 8}, {MTLPixelFormatRGBA32Uint, 16}};
enum { kKinds = sizeof(kinds) / sizeof(kinds[0]) };

static void
says(bool right, NSString *what)
{
    tried++;
    if (!right) {
        failed++;
        printf("FAILED: %s\n", what.UTF8String);
    }
}

static NSMutableData *
noise(NSUInteger bytes, uint32_t seed)
{
    NSMutableData *data = [NSMutableData dataWithLength:bytes];
    uint8_t *to = data.mutableBytes;
    uint32_t x = seed * 2654435761u + 1;
    for (NSUInteger i = 0; i < bytes; i++) {
        x = x * 1664525u + 1013904223u;
        to[i] = (uint8_t)(x >> 24);
    }
    return data;
}

static NSMutableData *
other(NSData *data)
{
    NSMutableData *all = [data mutableCopy];
    uint8_t *to = all.mutableBytes;
    for (NSUInteger i = 0; i < all.length; i++) {
        to[i] = (uint8_t)~to[i];
    }
    return all;
}

static id<MTLTexture>
texture(struct Kind kind, NSUInteger w, NSUInteger h, NSUInteger d, NSUInteger levels, id<MTLHeap> heap)
{
    MTLTextureDescriptor *how = [MTLTextureDescriptor new];
    how.textureType = d > 1 ? MTLTextureType3D : MTLTextureType2D;
    how.pixelFormat = kind.format;
    how.width = w;
    how.height = h;
    how.depth = d;
    how.mipmapLevelCount = levels;
    how.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | (d == 1 ? MTLTextureUsageRenderTarget : 0) | MTLTextureUsagePixelFormatView;
    how.storageMode = heap != nil ? heap.storageMode : MTLStorageModeShared;
    how.hazardTrackingMode = MTLHazardTrackingModeTracked;
    return heap != nil ? [heap newTextureWithDescriptor:how] : [device newTextureWithDescriptor:how];
}

static void
put(id<MTLTexture> t, struct Kind kind, NSData *pixels, NSUInteger room)
{
    // out of memory that is written over as soon as the call is back, and is not there any more after that
    const NSUInteger line = t.width * kind.bytes, row = line + room * kind.bytes, image = row * t.height;
    uint8_t *lines = malloc(image * t.depth);
    for (NSUInteger y = 0; y < t.height * t.depth; y++) {
        memcpy(lines + y * row, (const uint8_t *)pixels.bytes + y * line, line);
    }
    if (t.depth > 1) {
        [t replaceRegion:MTLRegionMake3D(0, 0, 0, t.width, t.height, t.depth) mipmapLevel:0 slice:0 withBytes:lines bytesPerRow:row bytesPerImage:image];
    } else {
        [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 withBytes:lines bytesPerRow:row];
    }
    memset(lines, 0x55, image * t.depth);
    free(lines);
}

/// A region as the program gets it is what `all` has there, and what lies between its lines is left alone
static bool
has(id<MTLTexture> t, struct Kind kind, NSData *all, MTLRegion r)
{
    const NSUInteger line = r.size.width * kind.bytes, row = line + 3 * kind.bytes, image = row * r.size.height;
    uint8_t *got = malloc(image * r.size.depth);
    memset(got, 0xa7, image * r.size.depth);
    if (t.depth > 1) {
        [t getBytes:got bytesPerRow:row bytesPerImage:image fromRegion:r mipmapLevel:0 slice:0];
    } else {
        [t getBytes:got bytesPerRow:row fromRegion:r mipmapLevel:0];
    }
    bool right = true;
    for (NSUInteger z = 0; z < r.size.depth; z++) {
        for (NSUInteger y = 0; y < r.size.height && right; y++) {
            const uint8_t *want = (const uint8_t *)all.bytes + (((r.origin.z + z) * t.height + r.origin.y + y) * t.width + r.origin.x) * kind.bytes, *is = got + z * image + y * row;
            right = memcmp(want, is, line) == 0;
            for (NSUInteger x = line; x < row && right && !(z + 1 == r.size.depth && y + 1 == r.size.height); x++) {
                right = is[x] == 0xa7;
            }
        }
    }
    free(got);
    return right;
}

static bool
hasAll(id<MTLTexture> t, struct Kind kind, NSData *all)
{
    return has(t, kind, all, MTLRegionMake3D(0, 0, 0, t.width, t.height, t.depth));
}

static bool
run(void (^work)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    work(commands);
    [commands commit];
    [commands waitUntilCompleted];
    return commands.error == nil;
}

static void
turnInto(id<MTLCommandBuffer> commands, id<MTLTexture> in, id<MTLTexture> out)
{
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    [encoder setComputePipelineState:turn[in.depth > 1]];
    [encoder setTexture:in atIndex:0];
    [encoder setTexture:out atIndex:1];
    const MTLPixelFormat format = in.pixelFormat;
    const uint32_t most = format == MTLPixelFormatR32Uint || format == MTLPixelFormatRG32Uint || format == MTLPixelFormatRGBA32Uint ? 0xffffffff
        : format == MTLPixelFormatR16Uint || format == MTLPixelFormatRGBA16Uint ? 0xffff : 0xff;
    [encoder setBytes:&most length:sizeof(most) atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(in.width, in.height, in.depth) threadsPerThreadgroup:MTLSizeMake(4, 4, 1)];
    [encoder endEncoding];
}

static void
thereAndBack(struct Kind kind, NSUInteger w, NSUInteger h, NSUInteger d)
{
    NSString *what = [NSString stringWithFormat:@"%lu bytes a pixel, %lu x %lu x %lu", (unsigned long)kind.bytes, (unsigned long)w, (unsigned long)h, (unsigned long)d];
    const NSUInteger bytes = w * h * d * kind.bytes;
    id<MTLTexture> in = texture(kind, w, h, d, 1, nil), out = texture(kind, w, h, d, 1, nil);
    for (uint32_t round = 0; round < 3; round++) {
        NSData *first = noise(bytes, 7 * round + 1), *second = noise(bytes, 7 * round + 2);
        put(in, kind, first, round);
        put(out, kind, second, 0);
        says(round == 1 || hasAll(out, kind, second), [what stringByAppendingString:@": read at once"]);
        says(run(^(id<MTLCommandBuffer> c) { turnInto(c, in, out); }), what);
        NSData *want = other(first);
        // parts first, more of them than the whole: from the copy, then out of the rows
        for (NSUInteger k = 0; k < 6 && round != 2; k++) {
            const NSUInteger x = k * w / 7, y = k * h / 9, z = d > 1 ? k * d / 8 : 0;
            const MTLRegion part = MTLRegionMake3D(x, y, z, MAX((w - x) / (k + 1), 1u), MAX((h - y) * 2 / (k + 2), 1u), MAX((d - z) / 2, 1u));
            says(has(out, kind, want, part), [what stringByAppendingFormat:@": part %lu, round %u", (unsigned long)k, round]);
        }
        says(hasAll(out, kind, want), [what stringByAppendingFormat:@": the result, round %u", round]);
        says(hasAll(in, kind, first), [what stringByAppendingFormat:@": what was read, round %u", round]);
        // a part on top of it, which goes by the rows, and through the kernel again
        if (d == 1) {
            const MTLRegion part = MTLRegionMake2D(w / 3, h / 4, MAX(w / 2, 1u), MAX(h / 2, 1u));
            NSData *some = noise(part.size.width * part.size.height * kind.bytes, 99 + round);
            [out replaceRegion:part mipmapLevel:0 withBytes:some.bytes bytesPerRow:part.size.width * kind.bytes];
            NSMutableData *now = [want mutableCopy];
            for (NSUInteger y = 0; y < part.size.height; y++) {
                memcpy((uint8_t *)now.mutableBytes + ((part.origin.y + y) * w + part.origin.x) * kind.bytes, (const uint8_t *)some.bytes + y * part.size.width * kind.bytes, part.size.width * kind.bytes);
            }
            says(run(^(id<MTLCommandBuffer> c) { turnInto(c, out, in); }), what);
            says(hasAll(in, kind, other(now)) && hasAll(out, kind, now), [what stringByAppendingFormat:@": a part on top, round %u", round]);
        }
    }
}

/// By buffers: a staging buffer into a texture, the kernel, and its result into a buffer. The staging buffer is written over after the commit
static void
byBuffers(struct Kind kind, NSUInteger w, NSUInteger h, bool same)
{
    NSString *what = [NSString stringWithFormat:@"by buffers, %lu bytes a pixel, %lu x %lu", (unsigned long)kind.bytes, (unsigned long)w, (unsigned long)h];
    const NSUInteger line = w * kind.bytes, row = (line + 255) / 256 * 256;
    id<MTLTexture> in = texture(kind, w, h, 1, 1, nil), out = texture(kind, w, h, 1, 1, nil), third = texture(kind, w, h, 1, 1, nil);
    for (uint32_t round = 0; round < 2; round++) {
        NSData *first = noise(line * h, round + 40);
        id<MTLBuffer> from = [device newBufferWithLength:row * h + 16 options:MTLResourceStorageModeShared], to = [device newBufferWithLength:row * h + 16 options:MTLResourceStorageModeShared];
        for (NSUInteger y = 0; y < h; y++) {
            memcpy((uint8_t *)from.contents + 16 + y * row, (const uint8_t *)first.bytes + y * line, line);
        }
        memset(to.contents, 0xa7, to.length);
        const MTLSize size = MTLSizeMake(w, h, 1);
        const MTLOrigin zero = MTLOriginMake(0, 0, 0);
        const bool ran = run(^(id<MTLCommandBuffer> c) {
            id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
            [blit copyFromBuffer:from sourceOffset:16 sourceBytesPerRow:row sourceBytesPerImage:0 sourceSize:size toTexture:in destinationSlice:0 destinationLevel:0 destinationOrigin:zero];
            if (same) { // the same encoder goes on with it: the rows are wanted
                [blit copyFromTexture:in sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:size toTexture:third destinationSlice:0 destinationLevel:0 destinationOrigin:zero];
                [blit copyFromTexture:third sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:MTLSizeMake(w / 2, h / 2, 1) toTexture:in destinationSlice:0 destinationLevel:0
                    destinationOrigin:zero];
            }
            [blit endEncoding];
            turnInto(c, same ? third : in, out);
            blit = [c blitCommandEncoder];
            [blit copyFromTexture:out sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:size toBuffer:to destinationOffset:16 destinationBytesPerRow:row destinationBytesPerImage:0];
            [blit endEncoding];
        });
        memset(from.contents, 0x33, from.length);
        NSData *want = other(first);
        bool right = ran;
        for (NSUInteger y = 0; y < h && right; y++) {
            const uint8_t *is = (const uint8_t *)to.contents + 16 + y * row;
            right = memcmp(is, (const uint8_t *)want.bytes + y * line, line) == 0;
            for (NSUInteger x = line; x < row && right; x++) {
                right = is[x] == 0xa7;
            }
        }
        says(right, [what stringByAppendingFormat:@": the result, round %u%s", round, same ? ", with a copy between" : ""]);
        says(hasAll(in, kind, first) && hasAll(out, kind, want), [what stringByAppendingFormat:@": the textures, round %u%s", round, same ? ", with a copy between" : ""]);
    }
}

static void
others(void)
{
    const struct Kind kind = kinds[3], wide = kinds[4];
    enum { W = 200, H = 136 };
    const NSUInteger bytes = W * H * 4;
    NSData *first = noise(bytes, 77);
    // a pass draws on top of it
    id<MTLTexture> t = texture(kind, W, H, 1, 1, nil), out = texture(kind, W, H, 1, 1, nil);
    MTLRenderPipelineDescriptor *how = [MTLRenderPipelineDescriptor new];
    how.vertexFunction = [library newFunctionWithName:@"corner"];
    how.fragmentFunction = [library newFunctionWithName:@"seven"];
    how.colorAttachments[0].pixelFormat = kind.format;
    id<MTLRenderPipelineState> draws = [device newRenderPipelineStateWithDescriptor:how error:NULL];
    put(t, kind, first, 0);
    says(draws != nil && run(^(id<MTLCommandBuffer> c) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = t;
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> encoder = [c renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:draws];
        const float box[4] = {-1, 0, 0, 1}; // the upper left quarter
        [encoder setVertexBytes:box length:sizeof(box) atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        [encoder endEncoding];
        turnInto(c, t, out);
    }), @"a pass on top");
    NSMutableData *drawn = [first mutableCopy];
    for (NSUInteger y = 0; y < H / 2; y++) {
        memset((uint8_t *)drawn.mutableBytes + y * W * 4, 7, W / 2 * 4);
    }
    says(hasAll(t, kind, drawn) && hasAll(out, kind, other(drawn)), @"a pass on top: the pictures");
    // written once more, and by another format's view; read by one
    NSData *second = noise(bytes, 78);
    id<MTLTexture> view = [t newTextureViewWithPixelFormat:wide.format];
    put(view, wide, second, 5);
    says(run(^(id<MTLCommandBuffer> c) { turnInto(c, t, out); }), @"a view");
    says(hasAll([out newTextureViewWithPixelFormat:wide.format], wide, other(second)) && hasAll(t, kind, second), @"a view: the pictures");
    // from texture to texture, into the middle of a larger one with levels
    id<MTLTexture> large = texture(kind, 256, 256, 1, 3, nil);
    NSMutableData *all = noise(256 * 256 * 4, 79);
    put(large, kind, all, 0);
    put(t, kind, first, 1);
    says(run(^(id<MTLCommandBuffer> c) {
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1) toTexture:large destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(20, 31, 0)];
        [blit endEncoding];
    }), @"a copy into a larger one");
    for (NSUInteger y = 0; y < H; y++) {
        memcpy((uint8_t *)all.mutableBytes + ((y + 31) * 256 + 20) * 4, (const uint8_t *)first.bytes + y * W * 4, W * 4);
    }
    says(hasAll(large, kind, all), @"a copy into a larger one: the picture");
    // two textures over the same bytes of a heap: the second one's picture is there, whatever the first one owed
    MTLHeapDescriptor *room = [MTLHeapDescriptor new];
    room.storageMode = MTLStorageModeShared;
    room.size = 1 << 20;
    id<MTLHeap> heap = [device newHeapWithDescriptor:room];
    for (uint32_t round = 0; round < 3; round++) {
        id<MTLTexture> one = texture(kind, W, H, 1, 1, heap);
        if (one == nil) {
            printf("(no texture of a shared heap: that part is left out)\n");
            break;
        }
        put(one, kind, first, 0);
        if (round == 1) {
            says(run(^(id<MTLCommandBuffer> c) { turnInto(c, one, out); }), @"a heap");
        }
        [one makeAliasable];
        id<MTLTexture> two = texture(kind, W, H, 1, 1, heap);
        NSData *its = noise(bytes, 90 + round);
        put(two, kind, its, 0);
        says(run(^(id<MTLCommandBuffer> c) { turnInto(c, two, out); }), @"a heap");
        says(hasAll(two, kind, its) && hasAll(out, kind, other(its)), [NSString stringWithFormat:@"a heap: the second texture, round %u", round]);
        [two makeAliasable];
    }
}

/// Another thread's jobs read one texture while this thread fills another and reads its own: nobody's picture has anything of another one's
struct Other { __unsafe_unretained id<MTLTexture> in, out; NSData *__unsafe_unretained want; int rounds; bool right; };
static void *
reads(void *of)
{
    struct Other *o = of;
    for (int k = 0; k < o->rounds && o->right; k++) {
        @autoreleasepool {
            o->right = run(^(id<MTLCommandBuffer> c) { turnInto(c, o->in, o->out); }) && hasAll(o->out, kinds[3], o->want);
        }
    }
    return NULL;
}

static void
threads(int rounds)
{
    const struct Kind kind = kinds[3];
    enum { W = 160, H = 120, THREADS = 3 };
    id<MTLTexture> in[THREADS], out[THREADS];
    NSData *first[THREADS], *want[THREADS];
    struct Other others[THREADS];
    pthread_t ids[THREADS];
    for (int k = 0; k < THREADS; k++) {
        in[k] = texture(kind, W, H, 1, 1, nil);
        out[k] = texture(kind, W, H, 1, 1, nil);
        first[k] = noise(W * H * 4, 200 + (uint32_t)k);
        want[k] = other(first[k]);
        put(in[k], kind, first[k], 0);
        others[k] = (struct Other){in[k], out[k], want[k], rounds, true};
        pthread_create(&ids[k], NULL, reads, &others[k]);
    }
    id<MTLTexture> mine = texture(kind, W, H, 1, 1, nil), result = texture(kind, W, H, 1, 1, nil);
    bool right = true;
    for (int k = 0; k < rounds && right; k++) {
        @autoreleasepool {
            NSData *now = noise(W * H * 4, 300 + (uint32_t)k);
            put(mine, kind, now, 0);
            right = run(^(id<MTLCommandBuffer> c) { turnInto(c, mine, result); }) && hasAll(result, kind, other(now)) && hasAll(mine, kind, now);
        }
    }
    says(right, @"threads: this one's pictures");
    for (int k = 0; k < THREADS; k++) {
        pthread_join(ids[k], NULL);
        says(others[k].right, @"threads: another one's pictures");
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueue];
        library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"past.metallib"] error:NULL];
        turn[0] = library == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"turned2"] error:NULL];
        turn[1] = library == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"turned3"] error:NULL];
        if (queue == nil || turn[0] == nil || turn[1] == nil) {
            printf("past: FAILED: no device, or no program\n");
            return 1;
        }
        for (int k = 0; k < kKinds; k++) {
            @autoreleasepool {
                thereAndBack(kinds[k], 61, 47, 1);
                thereAndBack(kinds[k], 5, 3, 1);
                byBuffers(kinds[k], 77, 35, k % 2 != 0);
            }
        }
        thereAndBack(kinds[3], 300, 260, 1); // more than 64 KB: past the rows without being asked to
        thereAndBack(kinds[7], 256, 64, 1);
        thereAndBack(kinds[3], 1, 1, 1);
        thereAndBack(kinds[3], 33, 21, 9);
        thereAndBack(kinds[0], 40, 40, 5);
        byBuffers(kinds[3], 300, 260, false);
        byBuffers(kinds[3], 300, 260, true);
        others();
        threads(argc > 1 ? atoi(argv[1]) : 40);
        printf("on %s: %d checks, %d of them failed\npast: %s\n", device.name.UTF8String, tried, failed, failed == 0 ? "ok" : "FAILED");
        return failed != 0;
    }
}
