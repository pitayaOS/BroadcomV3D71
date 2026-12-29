// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  tiles.m
//
//  tiles <tiles.metal> <folder> [<case>...]: passes with functions of tiles, with data of functions' own in the tile and with threadgroup memory, each picture into <folder>/<case>[-<n>].raw,
//  with the device that tools/programs/pretend.m gives. tools/tiles.sh runs it with this Mac's GPU and with ours, and compares.
//  tiles <tiles.metal> --says: what a device answers to what cannot be, or what this driver does not have, a line each: the pipelines' errors and the command buffers'.
//  All is done by public calls, and every pass is small.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static NSString *gFolder;
static BOOL gFailed;

struct Box { float from[2], to[2], depth, w, pad[2], colour[4]; };
_Static_assert(sizeof(struct Box) == 48, "as Metal has it");
static struct Box rect(float left, float top, float right, float bottom, float depth, float r, float g, float b, float a)
{
    return (struct Box){{left, top}, {right, bottom}, depth, 1, {0}, {r, g, b, a}};
}

static const MTLPixelFormat kNone[8];
static const MTLPixelFormat kOne[8] = {MTLPixelFormatRGBA8Unorm};

static id<MTLFunction> function(NSString *name) { return [gLibrary newFunctionWithName:name]; }

static void failed(NSString *what, NSError *error)
{
    fprintf(stderr, "tiles: %s: %s\n", what.UTF8String, error.localizedDescription.UTF8String);
    gFailed = YES;
}

struct How { BOOL blends; MTLPixelFormat depth; NSUInteger layers; MTLColorWriteMask unwritten; };
static id<MTLRenderPipelineState> drawn(NSString *vertex, NSString *fragment, const MTLPixelFormat *formats, struct How how, NSError **why)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = function(vertex);
    d.fragmentFunction = function(fragment);
    for (int i = 0; i < 8; i++) {
        if (formats[i] == MTLPixelFormatInvalid) {
            continue;
        }
        d.colorAttachments[i].pixelFormat = formats[i];
        d.colorAttachments[i].writeMask = MTLColorWriteMaskAll & ~how.unwritten;
        d.colorAttachments[i].blendingEnabled = how.blends;
        d.colorAttachments[i].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        d.colorAttachments[i].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    d.depthAttachmentPixelFormat = how.depth;
    d.inputPrimitiveTopology = how.layers > 1 ? MTLPrimitiveTopologyClassTriangle : MTLPrimitiveTopologyClassUnspecified;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil && why == NULL) {
        failed(fragment, error);
    } else if (why != NULL) {
        *why = error;
    }
    return state;
}

static id<MTLRenderPipelineState> tiled(NSString *name, const MTLPixelFormat *formats, NSUInteger samples, NSError **why)
{
    MTLTileRenderPipelineDescriptor *d = [MTLTileRenderPipelineDescriptor new];
    d.tileFunction = function(name);
    d.threadgroupSizeMatchesTileSize = YES;
    d.rasterSampleCount = samples;
    for (int i = 0; i < 8; i++) {
        if (formats[i] != MTLPixelFormatInvalid) {
            d.colorAttachments[i].pixelFormat = formats[i];
        }
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithTileDescriptor:d options:MTLPipelineOptionNone reflection:NULL error:&error];
    if (state == nil && why == NULL) {
        failed(name, error);
    } else if (why != NULL) {
        *why = error;
    }
    return state;
}

static id<MTLTexture> textureOf(MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger layers, MTLStorageMode mode)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = mode == MTLStorageModeMemoryless ? MTLTextureUsageRenderTarget : MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = mode;
    if (layers > 1) {
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = layers;
    }
    return [gDevice newTextureWithDescriptor:d];
}
static id<MTLTexture> picture(MTLPixelFormat format, NSUInteger w, NSUInteger h) { return textureOf(format, w, h, 1, MTLStorageModeShared); }

static NSUInteger bytesOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatRGBA32Uint || format == MTLPixelFormatRGBA32Float ? 16 : format == MTLPixelFormatRGBA16Float ? 8 : 4;
}

static void keeps(NSString *name, id<MTLTexture> t, NSUInteger layer)
{
    const NSUInteger row = t.width * bytesOf(t.pixelFormat);
    NSMutableData *data = [NSMutableData dataWithLength:row * t.height];
    [t getBytes:data.mutableBytes bytesPerRow:row bytesPerImage:row * t.height fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 slice:layer];
    // the first number says how to compare: 0 is bytes that may be 2 apart, 1 words that are the same, 2 half floats, 3 floats
    const uint32_t head[4] = {t.pixelFormat == MTLPixelFormatRGBA32Uint ? 1 : t.pixelFormat == MTLPixelFormatRGBA16Float ? 2 : t.pixelFormat == MTLPixelFormatRGBA32Float ? 3 : 0,
                              (uint32_t)t.width, (uint32_t)t.height, (uint32_t)bytesOf(t.pixelFormat)};
    NSMutableData *file = [NSMutableData dataWithBytes:head length:sizeof(head)];
    [file appendData:data];
    [file writeToFile:[NSString stringWithFormat:@"%@/%@.raw", gFolder, name] atomically:YES];
}

/// `w` x `h` pixels, tiles of `tw` x `th`, `own` bytes of data, and what of threadgroup memory
static MTLRenderPassDescriptor *passOf(NSArray<id<MTLTexture>> *colours, NSUInteger tw, NSUInteger th, NSUInteger own, NSUInteger lent)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    for (NSUInteger i = 0; i < colours.count; i++) {
        id<MTLTexture> t = (id)colours[i] != [NSNull null] ? colours[i] : nil;
        if (t == nil) {
            continue;
        }
        d.colorAttachments[i].texture = t;
        d.colorAttachments[i].loadAction = MTLLoadActionClear;
        d.colorAttachments[i].storeAction = t.storageMode == MTLStorageModeMemoryless ? MTLStoreActionDontCare : MTLStoreActionStore;
        d.colorAttachments[i].clearColor = t.pixelFormat == MTLPixelFormatRGBA32Uint ? MTLClearColorMake(1, 2, 3, 4) : MTLClearColorMake(0.1, 0.2, 0.3, 0.6);
    }
    d.tileWidth = tw;
    d.tileHeight = th;
    d.imageblockSampleLength = own;
    d.threadgroupMemoryLength = lent;
    return d;
}

static void rects(id<MTLRenderCommandEncoder> e, const struct Box *r, NSUInteger count, NSUInteger w, NSUInteger h)
{
    const float size[2] = {(float)w, (float)h};
    [e setVertexBytes:r length:count * sizeof(*r) atIndex:0];
    [e setVertexBytes:size length:sizeof(size) atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:count];
}

static void done(NSString *name, id<MTLCommandBuffer> b)
{
    [b commit];
    [b waitUntilCompleted];
    if (b.error != nil) {
        failed(name, b.error);
    }
}

static MTLSize tileOf(id<MTLRenderCommandEncoder> e) { return MTLSizeMake(e.tileWidth, e.tileHeight, 1); }

/// How many bytes of its own a pass needs for `state`, whatever else this GPU counts (Apple's count the colours, ours has them apart)
static NSUInteger ownOf(id<MTLRenderPipelineState> state) { return state.imageblockSampleLength; }

// ---- cases

/// Layers of data of their own, then a function that makes a colour of them: `how` 0 a draw over all, 1 a function of tiles for fragments, 2 one of threads; and a draw after it, for which
/// everything that was set still has to be there
static void deferred(NSString *name, int how, NSUInteger w, NSUInteger h, NSUInteger tw, NSUInteger th, BOOL nowhere, BOOL parted)
{
    // (`albedo` nowhere: a second attachment that is in the tile alone)
    MTLPixelFormat formats[8] = {MTLPixelFormatRGBA8Unorm};
    if (nowhere) {
        formats[1] = MTLPixelFormatRGBA16Float;
    }
    const struct How none = {.depth = MTLPixelFormatDepth32Float};
    id<MTLRenderPipelineState> first = drawn(@"rects", @"first", formats, none, NULL), lamp = drawn(@"rects", @"lamp", formats, none, NULL),
        show = drawn(@"rects", how == 0 ? @"show" : @"plain", formats, (struct How){.depth = MTLPixelFormatDepth32Float, .blends = how != 0}, NULL),
        tile = how == 0 ? nil : tiled(how == 1 ? @"lit" : @"litkernel", formats, 1, NULL);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, w, h);
    MTLRenderPassDescriptor *d = passOf(nowhere ? @[into, textureOf(MTLPixelFormatRGBA16Float, w, h, 1, MTLStorageModeMemoryless)] : @[into], tw, th, MAX(ownOf(lamp), ownOf(tile)), 0);
    d.depthAttachment.texture = textureOf(MTLPixelFormatDepth32Float, w, h, 1, MTLStorageModePrivate);
    d.depthAttachment.loadAction = MTLLoadActionClear;
    d.depthAttachment.clearDepth = 1;
    id<MTLBuffer> counts = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
    memset(counts.contents, 0xff, 64);
    d.visibilityResultBuffer = counts;
    MTLDepthStencilDescriptor *t = [MTLDepthStencilDescriptor new];
    t.depthCompareFunction = MTLCompareFunctionLess;
    t.depthWriteEnabled = YES;
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLParallelRenderCommandEncoder> all = parted ? [b parallelRenderCommandEncoderWithDescriptor:d] : nil;
    id<MTLRenderCommandEncoder> e = parted ? [all renderCommandEncoder] : [b renderCommandEncoderWithDescriptor:d], last = parted ? [all renderCommandEncoder] : e;
    const struct Box whole[] = {rect(0, 0, w, h, 0.9f, 0.5f, 0.75f, 1, 1), rect(20, 30, w - 40, h - 50, 0.5f, 1, 0.5f, 0.25f, 1)};
    const struct Box lamps[] = {rect(10, 10, 150, 120, 0.8f, 0.9f, 0.1f, 0.2f, 1), rect(60, 40, 220, 170, 0.4f, 0.1f, 0.8f, 0.3f, 1), rect(100, 20, 180, 190, 0.3f, 0.2f, 0.3f, 0.9f, 1)};
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:t]];
    [e setRenderPipelineState:first];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
    rects(e, whole, 2, w, h);
    [e setRenderPipelineState:lamp];
    for (int i = 0; i < 3; i++) {
        rects(e, &lamps[i], 1, w, h);
    }
    if (how != 0) {
        const float tone[4] = {0.5f, 1, 0.75f, 0}, other[4] = {9, 9, 9, 9};
        [e setScissorRect:(MTLScissorRect){30, 30, 90, 60}]; // which goes for draws alone
        [e setViewport:(MTLViewport){10, 5, w - 20, h - 10, 0.25, 0.75}];
        [e setCullMode:MTLCullModeFront];
        [e setFragmentBytes:other length:sizeof(other) atIndex:3];
        [e setTileBytes:tone length:sizeof(tone) atIndex:3];
        [e setRenderPipelineState:tile];
        [e dispatchThreadsPerTile:tileOf(e)];
        [e setRenderPipelineState:show];
        const struct Box over = rect(0, 0, w, h, 0.1f, 1, 0, 0, 0.5f), out = rect(0, 0, w, h, 0.99f, 0, 1, 0, 1);
        rects(e, &out, 1, w, h);
        [e setCullMode:MTLCullModeNone];
        rects(e, &out, 1, w, h); // behind what is there
        rects(e, &over, 1, w, h);
    } else {
        const struct Box over = rect(0, 0, w, h, 0.01f, 0, 0, 0, 1);
        [e setRenderPipelineState:show];
        rects(e, &over, 1, w, h);
    }
    if (last != e) { // the state of a part is its own
        const struct Box corner = rect(0, 0, 40, 40, 0.05f, 0, 0, 1, 1);
        [last setRenderPipelineState:show];
        rects(last, &corner, 1, w, h);
        [last endEncoding];
    }
    [e endEncoding];
    [all endEncoding];
    done(name, b);
    keeps(name, into, 0);
    id<MTLTexture> seen = picture(MTLPixelFormatRGBA32Uint, 1, 1); // how many samples it counted, as another picture
    const uint32_t number[4] = {(uint32_t)((uint64_t *)counts.contents)[1], 0, 0, 0};
    [seen replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:number bytesPerRow:16];
    keeps([name stringByAppendingString:@"-counted"], seen, 0);
}

/// Several colours in the block of a function that lays out nothing: three of them, or (Metal wants one layout for all of a pass's functions) the last alone, twice
static void colours(NSString *name, NSUInteger tile, BOOL last)
{
    enum { W = 200, H = 130 };
    const MTLPixelFormat formats[8] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, 0, MTLPixelFormatRGBA8Unorm};
    id<MTLRenderPipelineState> three = drawn(@"rects", @"three", formats, (struct How){0}, NULL), mixes = tiled(@"mixes", formats, 1, NULL), halves = tiled(@"halves", formats, 1, NULL);
    NSArray *into = @[picture(formats[0], W, H), picture(formats[1], W, H), [NSNull null], picture(formats[3], W, H)];
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passOf(into, tile, tile, 0, 0)];
    const struct Box r[] = {rect(5, 5, 120, 90, 0, 1, 0.5f, 0.25f, 0.5f), rect(70, 60, 190, 128, 0, 0.25f, 0.5f, 1, 1)};
    [e setRenderPipelineState:three];
    rects(e, r, 2, W, H);
    for (int i = 0; i < 2; i++) {
        [e setRenderPipelineState:last ? halves : mixes];
        [e dispatchThreadsPerTile:tileOf(e)];
    }
    [e endEncoding];
    done(name, b);
    for (NSUInteger i = 0; i < 4; i++) {
        if (i != 2) {
            keeps([NSString stringWithFormat:@"%@-%lu", name, (unsigned long)i], into[i], 0);
        }
    }
}

/// All the data that a pixel can have beside a colour, as a stack, and colours that are left alone where a function says nothing of them
static void stack(NSString *name, NSUInteger tile)
{
    enum { W = 90, H = 70 };
    const struct How how = {0};
    id<MTLRenderPipelineState> none = drawn(@"rects", @"none", kOne, how, NULL), push = drawn(@"rects", @"push", kOne, how, NULL), more = drawn(@"rects", @"more", kOne, how, NULL),
        sum = drawn(@"rects", @"sum", kOne, how, NULL), plain = drawn(@"rects", @"plain", kOne, (struct How){.blends = YES}, NULL);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, W, H);
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passOf(@[into], tile, tile, ownOf(push), 0)];
    const struct Box whole = rect(0, 0, W, H, 0, 0, 0, 0, 0), over = rect(0, 0, W, H, 0, 0, 0.5f, 1, 0.5f), part = rect(0, 0, W - 7, H, 0, 0, 0, 0, 0);
    [e setRenderPipelineState:none];
    rects(e, &whole, 1, W, H);
    [e setRenderPipelineState:push];
    for (int i = 0; i < 9; i++) {
        const struct Box r = rect(i * 5, i * 3, W - i, H - i * 2, 0, i / 16.0f, 0, 0, 0);
        rects(e, &r, 1, W, H);
        if (i % 3 == 2) {
            const struct Box few = rect(20, 20, 60, 50, 0, 0, 0, 0, 0);
            [e setRenderPipelineState:more];
            rects(e, &few, 1, W, H);
            [e setRenderPipelineState:push];
        }
    }
    [e setRenderPipelineState:sum];
    rects(e, &part, 1, W, H);
    [e setRenderPipelineState:plain];
    rects(e, &over, 1, W, H);
    [e endEncoding];
    done(name, b);
    keeps(name, into, 0);
}

static void placesOf(NSString *name, NSUInteger w, NSUInteger h, NSUInteger tw, NSUInteger th, NSUInteger layers, BOOL asked)
{
    const MTLPixelFormat formats[8] = {MTLPixelFormatRGBA32Uint};
    id<MTLRenderPipelineState> state = asked ? drawn(@"rects", @"asked", formats, (struct How){0}, NULL) : tiled(@"places", formats, 1, NULL);
    id<MTLTexture> into = textureOf(formats[0], w, h, layers, MTLStorageModeShared);
    MTLRenderPassDescriptor *d = passOf(@[into], tw, th, 0, 0);
    d.renderTargetArrayLength = layers > 1 ? layers : 0;
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:state];
    if (asked) {
        const struct Box r[] = {rect(3, 4, w - 5, h - 6, 0, 0, 0, 0, 0)};
        rects(e, r, 1, w, h);
    } else {
        [e dispatchThreadsPerTile:tileOf(e)];
    }
    [e endEncoding];
    done(name, b);
    for (NSUInteger i = 0; i < layers; i++) {
        keeps(layers > 1 ? [NSString stringWithFormat:@"%@-%lu", name, (unsigned long)i] : name, into, i);
    }
}

/// Fragments that count into the memory of their tile, a function that tells of it, and fragments that read it: the pass goes on in other jobs between them. `own`: with data in the tile, too
static void lent(NSString *name, BOOL own)
{
    enum { W = 160, H = 96 };
    const struct How none = {0};
    id<MTLRenderPipelineState> counts = drawn(@"rects", @"counts", kOne, none, NULL), clears = tiled(@"clears", kOne, 1, NULL), tells = tiled(own ? @"tellskept" : @"tells", kOne, 1, NULL),
        shares = drawn(@"rects", @"shares", kOne, none, NULL), first = drawn(@"rects", @"first", kOne, none, NULL), lamp = drawn(@"rects", @"lamp", kOne, none, NULL),
        lit = tiled(@"litkernel", kOne, 1, NULL);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, W, H);
    enum { kLent = 16 + 4112 };
    // (Metal's tiles have 32 KB for a pixel's data and the threadgroup memory together: with both they are smaller)
    MTLRenderPassDescriptor *d = passOf(@[into], own ? 16 : 32, own ? 16 : 32, own ? MAX(ownOf(lamp), ownOf(lit)) : 0, kLent);
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    const struct Box r[] = {rect(10, 10, 110, 80, 0, 0.5f, 0.75f, 1, 1), rect(50, 30, 140, 90, 0, 0.75f, 0.5f, 0.25f, 1)}, whole = rect(0, 0, W, H, 0, 0.5f, 1, 0.5f, 1), corner = rect(90, 0, W, 50, 0, 0, 0, 0, 1);
    [e setThreadgroupMemoryLength:4112 offset:16 atIndex:1];
    if (own) {
        [e setRenderPipelineState:first];
        rects(e, &whole, 1, W, H);
        [e setRenderPipelineState:lamp];
        rects(e, r, 2, W, H);
    }
    [e setRenderPipelineState:clears];
    [e dispatchThreadsPerTile:tileOf(e)];
    [e setRenderPipelineState:counts];
    rects(e, r, 2, W, H);
    [e setRenderPipelineState:tells];
    [e dispatchThreadsPerTile:tileOf(e)];
    if (own) {
        const float tone[4] = {1, 1, 1, 1};
        [e setTileBytes:tone length:sizeof(tone) atIndex:3];
        [e setRenderPipelineState:lit];
        [e dispatchThreadsPerTile:tileOf(e)];
    }
    [e setRenderPipelineState:shares];
    rects(e, &corner, 1, W, H);
    [e endEncoding];
    done(name, b);
    keeps(name, into, 0);
}

/// A function of tiles that leaves what it finds in a buffer, which a draw after it reads, and one that reads and writes textures
static void memory(NSString *name, BOOL textures)
{
    enum { W = 128, H = 64 };
    const struct How none = {0};
    id<MTLRenderPipelineState> plain = drawn(@"rects", @"plain", kOne, none, NULL), tile = tiled(textures ? @"paints" : @"leaves", kOne, 1, NULL),
        after = drawn(@"rects", textures ? @"sees" : @"takes", kOne, none, NULL);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, W, H), of = picture(MTLPixelFormatRGBA8Unorm, 8, 8), to = picture(MTLPixelFormatRGBA8Unorm, W, H);
    uint8_t pixels[8][8][4];
    for (int y = 0; y < 8; y++) {
        for (int x = 0; x < 8; x++) {
            const uint8_t p[4] = {(uint8_t)(x * 36), (uint8_t)(y * 36), (uint8_t)((x + y) * 18), 255};
            memcpy(pixels[y][x], p, 4);
        }
    }
    [of replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:pixels bytesPerRow:32];
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.sAddressMode = MTLSamplerAddressModeRepeat;
    id<MTLBuffer> buffer = [gDevice newBufferWithLength:256 + W * H * 16 options:MTLResourceStorageModeShared];
    const uint32_t wide = W;
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passOf(@[into], 16, 16, 0, 0)];
    const struct Box r[] = {rect(10, 10, 90, 50, 0, 1, 0.75f, 0.5f, 1), rect(60, 0, 100, 64, 0, 0.25f, 0.5f, 1, 1)}, right = rect(64, 0, W, H, 0, 0, 0, 0, 0);
    [e setRenderPipelineState:plain];
    rects(e, r, 2, W, H);
    [e setTileBuffer:buffer offset:0 atIndex:4];
    [e setTileBufferOffset:256 atIndex:4];
    [e setTileBytes:&wide length:4 atIndex:5];
    [e setTileTexture:of atIndex:2];
    [e setTileTexture:to atIndex:5];
    [e setTileSamplerState:[gDevice newSamplerStateWithDescriptor:s] atIndex:1];
    [e setRenderPipelineState:tile];
    [e dispatchThreadsPerTile:tileOf(e)];
    // (no barrier: what follows a dispatch over the tiles waits for it, and Apple's GPUs know no barrier after fragments)
    [e setFragmentBuffer:buffer offset:256 atIndex:4];
    [e setFragmentBytes:&wide length:4 atIndex:5];
    [e setFragmentTexture:to atIndex:5];
    [e setRenderPipelineState:after];
    rects(e, &right, 1, W, H);
    [e endEncoding];
    done(name, b);
    keeps(name, into, 0);
    if (textures) {
        keeps([name stringByAppendingString:@"-painted"], to, 0);
    }
}

typedef void (^Case)(NSString *);
static NSDictionary<NSString *, Case> *cases(void)
{
    return @{
        @"data" : ^(NSString *n) { deferred(n, 0, 250, 200, 0, 0, NO, NO); },
        @"data-16" : ^(NSString *n) { deferred(n, 0, 250, 200, 16, 16, NO, NO); },
        @"lit" : ^(NSString *n) { deferred(n, 1, 250, 200, 0, 0, NO, NO); },
        @"lit-kernel" : ^(NSString *n) { deferred(n, 2, 250, 200, 0, 0, NO, NO); },
        @"lit-kernel-16" : ^(NSString *n) { deferred(n, 2, 251, 201, 32, 16, NO, NO); },
        @"lit-nowhere" : ^(NSString *n) { deferred(n, 2, 250, 200, 0, 0, YES, NO); },
        @"lit-parted" : ^(NSString *n) { deferred(n, 2, 250, 200, 0, 0, NO, YES); },
        @"lit-large" : ^(NSString *n) { deferred(n, 1, 1000, 600, 0, 0, NO, NO); },
        @"colours" : ^(NSString *n) { colours(n, 32, NO); },
        @"colours-16" : ^(NSString *n) { colours(n, 16, NO); },
        @"colours-last" : ^(NSString *n) { colours(n, 32, YES); },
        @"stack" : ^(NSString *n) { stack(n, 0); },
        @"stack-16" : ^(NSString *n) { stack(n, 16); },
        @"places" : ^(NSString *n) { placesOf(n, 100, 70, 0, 0, 1, NO); },
        @"places-16" : ^(NSString *n) { placesOf(n, 100, 70, 16, 16, 1, NO); },
        @"places-32x16" : ^(NSString *n) { placesOf(n, 100, 70, 32, 16, 1, NO); },
        @"places-layers" : ^(NSString *n) { placesOf(n, 70, 50, 0, 0, 2, NO); },
        @"asked" : ^(NSString *n) { placesOf(n, 100, 70, 0, 0, 1, YES); },
        @"asked-32x16" : ^(NSString *n) { placesOf(n, 100, 70, 32, 16, 1, YES); },
        @"lent" : ^(NSString *n) { lent(n, NO); },
        @"lent-data" : ^(NSString *n) { lent(n, YES); },
        @"leaves" : ^(NSString *n) { memory(n, NO); },
        @"paints" : ^(NSString *n) { memory(n, YES); },
    };
}

// ---- what is said

static void line(NSString *what, NSString *said) { printf("%s: %s\n", what.UTF8String, said.UTF8String); }

/// What the command buffer of a pass says in which `draws` does something
static NSString *told(MTLRenderPassDescriptor *d, void (^draws)(id<MTLRenderCommandEncoder>))
{
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    if (e == nil) {
        return @"no encoder";
    }
    draws(e);
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    return b.error.localizedDescription ?: @"nothing";
}

/// The same with four samples a pixel: a draw with data of its own, and a function of tiles
static NSString *four(MTLRenderPassDescriptor *d)
{
    id<MTLTexture> into = d.colorAttachments[0].texture;
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:into.pixelFormat width:into.width height:into.height mipmapped:NO];
    t.textureType = MTLTextureType2DMultisample;
    t.sampleCount = 4;
    t.storageMode = MTLStorageModePrivate;
    t.usage = MTLTextureUsageRenderTarget;
    d.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:t];
    d.colorAttachments[0].resolveTexture = into;
    d.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = function(@"rects");
    p.fragmentFunction = function(@"first");
    p.colorAttachments[0].pixelFormat = into.pixelFormat;
    p.rasterSampleCount = 4;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:p error:&error];
    if (state == nil) {
        return error.localizedDescription;
    }
    return told(d, ^(id<MTLRenderCommandEncoder> e) {
        const struct Box whole = rect(0, 0, into.width, into.height, 0, 1, 1, 1, 1);
        [e setRenderPipelineState:state];
        rects(e, &whole, 1, into.width, into.height);
    });
}

static void says(void)
{
    enum { W = 100, H = 70 };
    NSError *error = nil;
    id<MTLRenderPipelineState> state;
    for (NSString *name in @[@"neighbour", @"waits"]) {
        state = tiled(name, kOne, 1, &error);
        line([@"pipeline " stringByAppendingString:name], state != nil ? @"made" : error.localizedDescription);
    }
    state = tiled(@"halves", (const MTLPixelFormat[8]){0, 0, 0, MTLPixelFormatRGBA8Unorm}, 4, &error);
    line(@"pipeline of four samples", state != nil ? @"made" : error.localizedDescription);
    state = drawn(@"rects", @"large", kNone, (struct How){0}, &error);
    line(@"pipeline large", state != nil ? @"made" : error.localizedDescription);
    for (NSString *name in @[@"inorder", @"lentinorder"]) {
        state = drawn(@"rects", name, kOne, (struct How){0}, &error);
        line([@"pipeline " stringByAppendingString:name], state != nil ? @"made" : error.localizedDescription);
    }
    state = tiled(@"rects", kOne, 1, &error);
    line(@"pipeline of a vertex function", state != nil ? @"made" : error.localizedDescription);

    const struct How none = {0};
    id<MTLRenderPipelineState> plain = drawn(@"rects", @"plain", kOne, none, NULL), first = drawn(@"rects", @"first", kOne, none, NULL), lit = tiled(@"lit", kOne, 1, NULL),
        clears = tiled(@"clears", kOne, 1, NULL), counts = drawn(@"rects", @"counts", kOne, none, NULL);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, W, H), even = picture(MTLPixelFormatRGBA8Unorm, 64, 64);
    const struct Box whole = rect(0, 0, W, H, 0, 1, 1, 1, 1);
    const NSUInteger own = ownOf(lit);
    line(@"right", told(passOf(@[into], 0, 0, own, 0), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:first]; rects(e, &whole, 1, W, H); [e setRenderPipelineState:lit]; [e setTileBytes:&whole length:16 atIndex:3]; [e dispatchThreadsPerTile:tileOf(e)]; }));
    line(@"no room for the data", told(passOf(@[into], 0, 0, 16, 0), ^(id<MTLRenderCommandEncoder> e) { [e setRenderPipelineState:first]; rects(e, &whole, 1, W, H); }));
    line(@"a draw with a pipeline for tiles", told(passOf(@[into], 0, 0, own, 0), ^(id<MTLRenderCommandEncoder> e) { [e setRenderPipelineState:lit]; rects(e, &whole, 1, W, H); }));
    line(@"a dispatch with a pipeline for draws", told(passOf(@[into], 0, 0, own, 0), ^(id<MTLRenderCommandEncoder> e) { [e setRenderPipelineState:plain]; [e dispatchThreadsPerTile:tileOf(e)]; }));
    line(@"one thread for each tile", told(passOf(@[into], 0, 0, own, 0), ^(id<MTLRenderCommandEncoder> e) { [e setRenderPipelineState:lit]; [e dispatchThreadsPerTile:MTLSizeMake(1, 1, 1)]; }));
    line(@"memory written over the edge", told(passOf(@[into], 0, 0, 0, 8192), ^(id<MTLRenderCommandEncoder> e) {
        [e setThreadgroupMemoryLength:4112 offset:0 atIndex:1]; [e setRenderPipelineState:clears]; [e dispatchThreadsPerTile:tileOf(e)]; }));
    line(@"no threadgroup memory", told(passOf(@[even], 0, 0, 0, 8192), ^(id<MTLRenderCommandEncoder> e) { [e setRenderPipelineState:counts]; rects(e, &whole, 1, 64, 64); }));
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    id<MTLParallelRenderCommandEncoder> all = [b parallelRenderCommandEncoderWithDescriptor:passOf(@[even], 0, 0, 0, 8192)];
    id<MTLRenderCommandEncoder> part = [all renderCommandEncoder];
    [part setThreadgroupMemoryLength:4112 offset:0 atIndex:1];
    [part setRenderPipelineState:counts];
    rects(part, &whole, 1, 64, 64);
    [part endEncoding];
    [all endEncoding];
    [b commit];
    [b waitUntilCompleted];
    line(@"threadgroup memory of a part", b.error.localizedDescription ?: @"nothing");
    line(@"four samples", four(passOf(@[into], 0, 0, own, 0)));
    line(@"too much threadgroup memory", told(passOf(@[even], 0, 0, 0, 4096), ^(id<MTLRenderCommandEncoder> e) {
        [e setThreadgroupMemoryLength:4112 offset:0 atIndex:1]; [e setRenderPipelineState:counts]; rects(e, &whole, 1, 64, 64); }));
}

/// What a pipeline says of itself, and what a function of tiles has bound: the same on both devices, but for what is in the image block's length
static void asked(void)
{
    MTLTileRenderPipelineDescriptor *d = [MTLTileRenderPipelineDescriptor new];
    d.label = @"painted";
    d.tileFunction = function(@"paints");
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.threadgroupSizeMatchesTileSize = YES;
    MTLRenderPipelineReflection *reflection = nil;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithTileDescriptor:d options:MTLPipelineOptionBindingInfo reflection:&reflection error:&error];
    NSMutableArray *names = [NSMutableArray array];
    for (id<MTLBinding> binding in reflection.tileBindings) {
        [names addObject:[NSString stringWithFormat:@"%@ %ld at %lu%@", binding.name, (long)binding.type, (unsigned long)binding.index, binding.used ? @"" : @", not used"]];
    }
    line(@"reflection", [names componentsJoinedByString:@"; "]);
    line(@"state", [NSString stringWithFormat:@"%@, %lu threads, %s", state.label, (unsigned long)state.maxTotalThreadsPerThreadgroup, state.threadgroupSizeMatchesTileSize ? "the tile's" : "others"]);
    dispatch_semaphore_t made = dispatch_semaphore_create(0);
    __block NSString *said = nil;
    [gDevice newRenderPipelineStateWithTileDescriptor:d options:MTLPipelineOptionNone completionHandler:^(id<MTLRenderPipelineState> one, MTLRenderPipelineReflection *r, NSError *why) {
        said = one != nil ? @"made" : why.localizedDescription;
        dispatch_semaphore_signal(made);
    }];
    dispatch_semaphore_wait(made, DISPATCH_TIME_FOREVER);
    line(@"by a handler", said);
    // and out of an archive that was written into a file
    MTLBinaryArchiveDescriptor *a = [MTLBinaryArchiveDescriptor new];
    id<MTLBinaryArchive> archive = [gDevice newBinaryArchiveWithDescriptor:a error:&error];
    const BOOL added = [archive addTileRenderPipelineFunctionsWithDescriptor:d error:&error];
    a.url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"tiles-%d.binarchive", getpid()]]];
    const BOOL wrote = added && [archive serializeToURL:a.url error:&error];
    archive = wrote ? [gDevice newBinaryArchiveWithDescriptor:a error:&error] : nil;
    d.binaryArchives = archive != nil ? @[archive] : nil;
    state = archive != nil ? [gDevice newRenderPipelineStateWithTileDescriptor:d options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL error:&error] : nil;
    line(@"out of an archive", state != nil ? @"made" : error.localizedDescription);
    d.tileFunction = function(@"litkernel");
    state = [gDevice newRenderPipelineStateWithTileDescriptor:d options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL error:&error];
    line(@"another, not in it", state != nil ? @"made" : @"none");
    [NSFileManager.defaultManager removeItemAtURL:a.url error:NULL];
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    for (NSNumber *side in @[@0, @16, @32]) {
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:passOf(@[picture(MTLPixelFormatRGBA8Unorm, 40, 40)], side.unsignedIntegerValue, side.unsignedIntegerValue, 0, 0)];
        line([NSString stringWithFormat:@"tiles of %@", side], [NSString stringWithFormat:@"%lu x %lu", (unsigned long)e.tileWidth, (unsigned long)e.tileHeight]);
        [e endEncoding];
    }
}

int main(int count, char **given)
{
    @autoreleasepool {
        if (count < 3) {
            fprintf(stderr, "tiles <tiles.metal> <folder> [<case>...], or --says, or --asked, or --list in the folder's place\n");
            return 2;
        }
        NSArray<NSString *> *names = [cases().allKeys sortedArrayUsingSelector:@selector(compare:)];
        if (strcmp(given[2], "--list") == 0) {
            printf("%s\n", [names componentsJoinedByString:@"\n"].UTF8String);
            return 0;
        }
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        gLibrary = [gDevice newLibraryWithSource:[NSString stringWithContentsOfFile:@(given[1]) encoding:NSUTF8StringEncoding error:NULL] options:options error:&error];
        if (gLibrary == nil) {
            failed(@"the functions", error);
            return 1;
        }
        fprintf(stderr, "tiles: on %s\n", gDevice.name.UTF8String);
        if (strcmp(given[2], "--says") == 0) {
            says();
        } else if (strcmp(given[2], "--asked") == 0) {
            asked();
        } else {
            gFolder = @(given[2]);
            [NSFileManager.defaultManager createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:NULL];
            NSMutableArray<NSString *> *wanted = [NSMutableArray array];
            for (int i = 3; i < count; i++) {
                [wanted addObject:@(given[i])];
            }
            for (NSString *name in wanted.count != 0 ? wanted : names) {
                @autoreleasepool {
                    Case one = cases()[name];
                    fprintf(stderr, "case %s\n", name.UTF8String);
                    if (one != nil) {
                        one(name);
                    } else {
                        failed(name, nil);
                    }
                }
            }
        }
        return gFailed;
    }
}
