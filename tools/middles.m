// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// middles <library> [<group>]...: where between two pixels a GPU puts a place. A lookup with linear filters counts it in 1/256 of a pixel, to the nearest one, as this Mac's GPU does. V3D's texture
// unit cuts it, so that a place that is a hair before the middle of a pixel has 1/256 of the pixel before that one in its mix, which is seen if that one is an infinity: so our programs help it
// (place_nearest() in compiler/mixing.c). Here every second pixel is an infinity, no number, or 65,504, and every other one a small number; places are middles, the next float before and after
// one, some between. What should come out is worked out here from the place as it is given, so this can be asked of any GPU, a Pi's too (cp it there with its library): tools/middles.sh asks this
// Mac's as well.
// And a place that the vertices hand on as it is has its 1/512 of a pixel from them (compiler/carried.c), whatever the format: there 8 and 10 bits are judged as strictly as halves, and a window that
// is drawn as large as it is has to come out bit for bit.
// The groups: linear, wraps, nearest, functions, formats, levels, slices, deep, faces, drawn, kept, vertices, handed, window. Without one, all.
// The last lines count by kinds. What must be 0 on any GPU: places at which one pixel is alone and another has a part all the same (that was the fault), mixes that are off, infinities that are
// something else. Apart from these: a pixel that is no number. IEEE's rules and an Apple GPU give no number for a mix with it; V3D's texture unit gives an infinity, for that pixel alone, too
// (measured on a V3D 7.1.10, 43,385 of 43,385). Metal does not say what should come, so for a V3D that is right, and for another GPU it is not.
// middles <library> unlike: a table of what the unit makes of two pixels that are infinite or no numbers, for tools/soft/softgpu.c, which does as the chip does. Nothing is judged.
#import <Metal/Metal.h>

enum { MOST = 4096 };

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static unsigned long gAsked, gWrong, gCases;
static BOOL gInfinities; // this GPU's filter gives an infinity for a pixel that is no number
enum Group { kAlone, kMixed, kInfinite, kNoNumber, kGroups }; // one pixel, a finite one; a mix that is finite; an infinity; no number
static unsigned long gOf[kGroups], gNot[kGroups], gAsInfinity;

// ---- the pictures

enum Kind { kHalves, kSmall, kShared, kFloats, kBytes }; // 16-bit floats; 11, 11 and 10 bits; 9 bits with an exponent for all; 32 bits; 8 bits from 0 to 1

static enum Kind kindOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatRG11B10Float ? kSmall : format == MTLPixelFormatRGB9E5Float ? kShared : format == MTLPixelFormatRGBA32Float ? kFloats
        : format == MTLPixelFormatRGBA8Unorm || format == MTLPixelFormatRGB10A2Unorm ? kBytes : kHalves;
}

static int channelsOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatR16Float ? 1 : format == MTLPixelFormatRG16Float ? 2 : format == MTLPixelFormatRG11B10Float || format == MTLPixelFormatRGB9E5Float ? 3 : 4;
}

/// What the pixels of number `k` along the picture's axis have. Every second one is wild; `tame`: none is. `level` and `slice` have others
static float pixelOf(MTLPixelFormat format, long k, int channel, int level, int slice, BOOL tame)
{
    const enum Kind kind = kindOf(format);
    if (k % 2 != 0 && !tame) {
        const int which = (int)(k / 2 + level + slice) % 5;
        switch (kind) {
        case kHalves: return (const float[]){INFINITY, -INFINITY, NAN, 65504, -65504}[which];
        case kFloats: return (const float[]){INFINITY, -INFINITY, NAN, 1e30f, -1e30f}[which];
        case kSmall: return (const float[]){INFINITY, 64512, NAN, INFINITY, 64512}[which]; // (without a sign; the greatest that all three have)
        case kShared: return 65408;
        case kBytes: return 1;
        }
    }
    const float plain = (float)((k / 2 * 3 + channel * 2 + level + slice * 5) % 8 + 1) / 8;
    return kind == kBytes ? 0 : plain;
}

static uint32_t bits11(float v, int digits) // a small float of 5 bits of exponent and so many digits, of a number that it has
{
    const int all = 31 << digits;
    if (isnan(v)) return (uint32_t)all | 1;
    if (isinf(v)) return (uint32_t)all;
    int e; const float f = frexpf(v, &e); // f from 1/2 to 1
    return v == 0 ? 0 : (uint32_t)((e + 14) << digits) | (uint32_t)((f * 2 - 1) * (float)(1 << digits));
}

static size_t bytesOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatRGBA32Float ? 16 : format == MTLPixelFormatRGBA16Float ? 8 : format == MTLPixelFormatR16Float ? 2 : 4;
}

static void put(uint8_t *to, MTLPixelFormat format, const float v[4])
{
    switch (kindOf(format)) {
    case kHalves: for (int c = 0; c < channelsOf(format); c++) { const __fp16 half = (__fp16)v[c]; memcpy(to + 2 * c, &half, 2); } break;
    case kFloats: memcpy(to, v, 16); break;
    case kBytes: // (0 or 1)
        if (format == MTLPixelFormatRGB10A2Unorm) { const uint32_t w = (uint32_t)(v[0] * 1023) | (uint32_t)(v[1] * 1023) << 10 | (uint32_t)(v[2] * 1023) << 20 | (uint32_t)(v[3] * 3) << 30; memcpy(to, &w, 4); break; }
        for (int c = 0; c < 4; c++) to[c] = (uint8_t)lroundf(v[c] * 255);
        break;
    case kSmall: { const uint32_t w = bits11(v[0], 6) | bits11(v[1], 6) << 11 | bits11(v[2], 5) << 22; memcpy(to, &w, 4); break; }
    case kShared: { // one exponent for the three: that of the greatest
        const float most = fmaxf(v[0], fmaxf(v[1], v[2])); int e; frexpf(most, &e); const float one = ldexpf(1, e - 9);
        const uint32_t w = (uint32_t)lroundf(v[0] / one) | (uint32_t)lroundf(v[1] / one) << 9 | (uint32_t)lroundf(v[2] / one) << 18 | (uint32_t)(e + 15) << 27; memcpy(to, &w, 4); break; }
    }
}

struct Picture {
    __unsafe_unretained id<MTLTexture> texture;
    MTLPixelFormat format;
    int axis;       // along which the pixels are others: 0 across, 1 down, 2 deep
    long size[3];   // of level 0
    BOOL tame;
};

/// Its pixels are others along one axis alone
static id<MTLTexture> pictureOf(struct Picture *p, MTLTextureType type, MTLPixelFormat format, long width, long height, long depth, int levels, int slices, int axis, BOOL tame)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type; d.pixelFormat = format; d.width = (NSUInteger)width; d.height = (NSUInteger)height; d.depth = (NSUInteger)depth;
    d.mipmapLevelCount = (NSUInteger)levels; d.arrayLength = (NSUInteger)slices; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d];
    const size_t bytes = bytesOf(format);
    const int faces = type == MTLTextureTypeCube ? 6 : slices;
    for (int level = 0; level < levels; level++) {
        const long w = MAX(width >> level, 1), h = MAX(height >> level, 1), deep = MAX(depth >> level, 1);
        uint8_t *all = calloc((size_t)(w * h * deep), bytes);
        for (int slice = 0; slice < faces; slice++) {
            for (long z = 0; z < deep; z++) for (long y = 0; y < h; y++) for (long x = 0; x < w; x++) {
                float v[4];
                for (int c = 0; c < 4; c++) v[c] = pixelOf(format, axis == 0 ? x : axis == 1 ? y : z, c, level, slice, tame);
                put(all + (size_t)((z * h + y) * w + x) * bytes, format, v);
            }
            const MTLRegion region = type == MTLTextureType1D ? MTLRegionMake1D(0, (NSUInteger)w) : MTLRegionMake3D(0, 0, 0, (NSUInteger)w, (NSUInteger)h, (NSUInteger)deep);
            [texture replaceRegion:region mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice withBytes:all bytesPerRow:type == MTLTextureType1D ? 0 : (NSUInteger)w * bytes
                     bytesPerImage:type == MTLTextureType3D ? (NSUInteger)(w * h) * bytes : 0];
        }
        free(all);
    }
    *p = (struct Picture){.texture = texture, .format = format, .axis = axis, .size = {width, height, depth}, .tame = tame};
    return texture;
}

// ---- what should come out

/// Which pixel is there for one that may be outside; -1: none, but zeros
static long wrapped(long i, long size, MTLSamplerAddressMode mode)
{
    const long twice = 2 * size, in = ((i % twice) + twice) % twice;
    switch (mode) {
    case MTLSamplerAddressModeRepeat: return in % size;
    case MTLSamplerAddressModeMirrorRepeat: return in < size ? in : twice - 1 - in;
    case MTLSamplerAddressModeClampToZero: return i < 0 || i >= size ? -1 : i;
    default: return MIN(MAX(i, 0), size - 1);
    }
}

struct Want { float v[4]; BOOL doubtful, alone; };

/// `at`: along the axis, in pixels of the level. doubtful: so near to the border of two 256ths that the last digits of a float decide
static struct Want wanted(const struct Picture *p, double at, int level, int slice, MTLSamplerAddressMode mode, BOOL linear)
{
    struct Want w = {{0}, NO, NO};
    const long size = MAX(p->size[p->axis] >> level, 1);
    long low = (long)floor(at), next = low;
    double part = 0;
    if (linear) {
        const double steps = (at - 0.5) * 256, whole = rint(steps);
        w.doubtful = fabs(fabs(steps - whole) - 0.5) < 256.0 / 4096;
        // On a smaller level our programs help by less, 1/512 of a pixel of level 0: a hair before the middle is put right there, too, but a place in the upper half of a 256th is cut, but for its
        // last part. That is 1/256 of a mix, as it was everywhere before; an Apple GPU rounds each level by itself
        const double over = steps - floor(steps);
        w.doubtful |= level > 0 && over > 0.5 && over < 1 - 0.5 / (1 << level) + 256.0 / 4096;
        low = (long)floor(whole / 256); part = whole / 256 - (double)low; next = low + 1;
    } else {
        w.doubtful = fabs(at - rint(at)) < 1.0 / 4096;
    }
    w.alone = part == 0;
    low = wrapped(low, size, mode); next = wrapped(next, size, mode);
    for (int c = 0; c < 4; c++) {
        const double a = low < 0 ? 0 : pixelOf(p->format, low, c, level, slice, p->tame), b = next < 0 ? 0 : pixelOf(p->format, next, c, level, slice, p->tame);
        w.v[c] = (float)(part == 0 ? a : (1 - part) * a + part * b); // (a pixel that has no part does not count, whatever it holds)
    }
    return w;
}

static BOOL alike(float is, float should, float leeway)
{
    return isnan(should) ? isnan(is) : isinf(should) ? is == should : isfinite(is) && fabsf(is - should) <= leeway + fabsf(should) / 400;
}

static void judge(const char *what, const struct Picture *p, const float *is, unsigned count, float leeway, struct Want (^want)(unsigned i), double (^place)(unsigned i))
{
    gCases++;
    unsigned wrong = 0;
    for (unsigned i = 0; i < count; i++) {
        const struct Want w = want(i);
        if (w.doubtful) {
            continue;
        }
        gAsked++;
        const enum Group group = isnan(w.v[0]) ? kNoNumber : isinf(w.v[0]) ? kInfinite : w.alone ? kAlone : kMixed; // (all channels of a wild pixel are of one kind)
        gOf[group]++;
        if (group == kNoNumber && gInfinities && kindOf(p->format) != kFloats && isinf(is[4 * i])) {
            gAsInfinity++;
            continue;
        }
        for (int c = 0; c < channelsOf(p->format); c++) {
            if (!alike(is[4 * i + (unsigned)c], w.v[c], leeway)) {
                gNot[group]++;
                if (wrong++ < 2) {
                    printf("WRONG: %s, format %lu, %ld x %ld: at %.6f the channel %d is %g and should be %g\n", what, (unsigned long)p->format, p->size[0], p->size[1], place(i), c,
                           (double)is[4 * i + (unsigned)c], (double)w.v[c]);
                }
                break;
            }
        }
    }
    gWrong += wrong;
}

// ---- the places

struct Places { unsigned count; float at[MOST]; }; // along the axis, from 0 to 1 (or in pixels)

static void add(struct Places *all, double at)
{
    if (all->count < MOST) {
        all->at[all->count++] = (float)at;
    }
}

/// Around the middle of pixel `k` of `size`. `least`: of the hairs, how much of a pixel at most (a smaller level is put right by less)
static void around(struct Places *all, long k, long size, double least, BOOL inPixels)
{
    const double one = inPixels ? 1 : 1.0 / (double)size, middle = ((double)k + 0.5) * one;
    add(all, middle);
    add(all, nextafterf((float)middle, -INFINITY));
    add(all, nextafterf((float)middle, INFINITY));
    // as who works in pixels and keeps to the next float before the middle, by the one way of dividing and the other
    const float hair = nextafterf((float)k + 0.5f, -INFINITY);
    add(all, inPixels ? hair : hair / (float)size);
    add(all, inPixels ? hair : hair * (1.0f / (float)size));
    for (int s = -1; s <= 1; s += 2) {
        add(all, middle + s * least / 1024 * one);
        add(all, middle + s * least / 700 * one);
        add(all, middle + s * one / 400); // here the pixel beside it counts 1/256
        for (int j = 1; j < 128; j += 9) {
            add(all, middle + s * one * (j + 0.2) / 256);
        }
    }
}

static struct Places placesOf(long size, BOOL outside, double least, BOOL inPixels)
{
    struct Places all = {0};
    const long some[] = {0, 1, 2, size / 2, size / 2 + 1, size - 2, size - 1, size / 3, size * 2 / 3};
    for (unsigned i = 0; i < sizeof(some) / sizeof(some[0]); i++) {
        if (some[i] >= 0 && some[i] < size) {
            around(&all, some[i], size, least, inPixels);
        }
    }
    const long beyond[] = {-1, -2, -size / 2, -size, size, size + 1, size + size / 2, 2 * size - 1, 2 * size, 2 * size + 1};
    for (unsigned i = 0; outside && i < sizeof(beyond) / sizeof(beyond[0]); i++) {
        around(&all, beyond[i], size, least, inPixels);
    }
    return all;
}

// ---- asking

static id<MTLSamplerState> samplerOf(BOOL linear, MTLSamplerAddressMode mode, MTLSamplerMipFilter mip, BOOL argued)
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    d.sAddressMode = d.tAddressMode = d.rAddressMode = mode;
    d.mipFilter = mip;
    d.supportArgumentBuffers = argued;
    return [gDevice newSamplerStateWithDescriptor:d];
}

static id<MTLBuffer> gPlaces, gOut;

static const float *dispatch(NSString *name, id<MTLTexture> texture, id<MTLSamplerState> sampler, unsigned count, id<MTLBuffer> argued)
{
    static NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *pipelines;
    pipelines = pipelines ?: [NSMutableDictionary new];
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = pipelines[name] ?: [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error];
    if (pipeline == nil) {
        printf("WRONG: no pipeline for %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        gWrong++;
        return NULL;
    }
    pipelines[name] = pipeline;
    memset(gOut.contents, 0xee, gOut.length);
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    if (argued != nil) {
        [encoder setBuffer:argued offset:0 atIndex:2];
        [encoder useResource:texture usage:MTLResourceUsageRead];
    } else {
        [encoder setTexture:texture atIndex:0];
        [encoder setSamplerState:sampler atIndex:0];
    }
    [encoder setBuffer:gPlaces offset:0 atIndex:0];
    [encoder setBuffer:gOut offset:0 atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(MIN(32u, pipeline.maxTotalThreadsPerThreadgroup), 1, 1)];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("WRONG: %s: %s\n", name.UTF8String, buffer.error.localizedDescription.UTF8String);
        gWrong++;
        return NULL;
    }
    return gOut.contents;
}

/// Kernels: the places along the picture's axis, the middle along the others
static void asks(const char *what, NSString *function, const struct Picture *p, BOOL linear, MTLSamplerAddressMode mode, MTLSamplerMipFilter mip, int level, int slice, float leeway)
{
    const BOOL inPixels = [function isEqual:@"pixels"], argued = [function isEqual:@"argued"], own = inPixels || [function isEqual:@"own"];
    const long size = MAX(p->size[p->axis] >> level, 1);
    const double least = 1.0 / (1 << level);
    static struct Places all; // (large)
    all = linear ? placesOf(size, mode != MTLSamplerAddressModeClampToEdge || !own, least, inPixels) : (struct Places){0};
    for (long k = 1; !linear && k < size; k += MAX(size / 9, 1)) { // the nearest pixel changes on the border of two, and not 1/512 before it
        for (int s = -1; s <= 1; s += 2) {
            add(&all, ((double)k + s / 1024.0) / (double)size);
            add(&all, ((double)k + s / 700.0) / (double)size);
            add(&all, ((double)k + s / 3.0) / (double)size);
        }
    }
    float (*at)[4] = gPlaces.contents;
    for (unsigned i = 0; i < all.count; i++) {
        for (int c = 0; c < 3; c++) {
            const double middle = 0.5 * (inPixels ? (double)p->size[c] : 1);
            at[i][c] = c == p->axis ? all.at[i] : (float)middle;
        }
        at[i][2] = p->axis == 2 ? at[i][2] : slice >= 0 ? (float)slice : 0.5f;
        at[i][3] = (float)level;
    }
    id<MTLSamplerState> sampler = own ? nil : samplerOf(linear, mode, mip, argued);
    id<MTLBuffer> arguments = nil;
    if (argued) {
        id<MTLArgumentEncoder> encoder = [[gLibrary newFunctionWithName:function] newArgumentEncoderWithBufferIndex:2];
        arguments = [gDevice newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared];
        [encoder setArgumentBuffer:arguments offset:0];
        [encoder setTexture:p->texture atIndex:0];
        [encoder setSamplerState:sampler atIndex:1];
    }
    const float *is = dispatch(function, p->texture, sampler, all.count, arguments);
    if (is == NULL) {
        return;
    }
    double (^place)(unsigned) = ^double(unsigned i) { return (double)all.at[i] * (inPixels ? 1 : (double)size); };
    judge(what, p, is, all.count, leeway, ^struct Want(unsigned i) { return wanted(p, place(i), level, MAX(slice, 0), mode, linear); }, place);
}

// ---- draws

static id<MTLRenderPipelineState> pipelineOf(NSString *vertex, NSString *fragment)
{
    static NSMutableDictionary<NSString *, id<MTLRenderPipelineState>> *pipelines;
    pipelines = pipelines ?: [NSMutableDictionary new];
    NSString *name = [vertex stringByAppendingString:fragment];
    if (pipelines[name] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:vertex];
        d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        NSError *error = nil;
        id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (made == nil) {
            printf("WRONG: no pipeline for %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
            gWrong++;
            return nil;
        }
        pipelines[name] = made;
    }
    return pipelines[name];
}

/// The numbers of a target of 16-bit floats, as floats, row after row
static float *targetOf(unsigned width, unsigned height, void (^draws)(id<MTLRenderCommandEncoder> encoder))
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [gDevice newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(-7, -7, -7, -7);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    draws(encoder);
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("WRONG: a draw: %s\n", buffer.error.localizedDescription.UTF8String);
        gWrong++;
    }
    __fp16 *halves = malloc((size_t)width * height * 8);
    float *all = malloc((size_t)width * height * 16);
    [target getBytes:halves bytesPerRow:width * 8 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
    for (size_t i = 0; i < (size_t)width * height * 4; i++) all[i] = halves[i];
    free(halves);
    return all;
}

/// A part of a picture on `width` x `height` pixels: `x0` and `x1` are where its left and its right edge are, in the picture's pixels, `y0` and `y1` its upper and its lower one. `turned`: what goes
/// down in the picture goes across in the target
static void draws(const char *what, const struct Picture *p, unsigned width, unsigned height, double x0, double y0, double x1, double y1, BOOL turned, const float *part, MTLSamplerMipFilter mip, int level)
{
    float corner[4][4];
    const BOOL inPixels = part != NULL;
    for (int i = 0; i < 4; i++) {
        const int right = i & 1, down = i >> 1;
        const double u = turned ? (down ? x1 : x0) : (right ? x1 : x0), v = turned ? (right ? y1 : y0) : (down ? y1 : y0);
        corner[i][0] = right ? 1 : -1;
        corner[i][1] = down ? -1 : 1;
        corner[i][2] = (float)(inPixels ? u : u / (double)p->size[0]);
        corner[i][3] = (float)(inPixels ? v : v / (double)p->size[1]);
    }
    id<MTLRenderPipelineState> pipeline = pipelineOf(@"corners", part != NULL ? @"kept" : @"drawn");
    if (pipeline == nil) {
        return;
    }
    const float (*const all)[4] = corner;
    float *is = targetOf(width, height, ^(id<MTLRenderCommandEncoder> encoder) {
        [encoder setRenderPipelineState:pipeline];
        [encoder setVertexBytes:all length:sizeof(corner) atIndex:0];
        [encoder setFragmentTexture:p->texture atIndex:0];
        [encoder setFragmentSamplerState:samplerOf(YES, MTLSamplerAddressModeClampToEdge, mip, NO) atIndex:0];
        if (part != NULL) {
            [encoder setFragmentBytes:part length:16 atIndex:0];
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    });
    double (^place)(unsigned) = ^double(unsigned i) {
        const double x = i % width + 0.5, y = i / width + 0.5, across = (turned ? y / height : x / width), down = (turned ? x / width : y / height);
        double at = p->axis == 0 ? x0 + (x1 - x0) * across : y0 + (y1 - y0) * down;
        if (part != NULL) {
            at = fmin(fmax(at, (double)part[p->axis]), (double)part[2 + p->axis]);
        }
        return at / (1 << level);
    };
    judge(what, p, is, width * height, 0.0002f, ^struct Want(unsigned i) { return wanted(p, place(i), level, 0, MTLSamplerAddressModeClampToEdge, YES); }, place);
    free(is);
}

// ---- places as the vertices hand them on

struct Hand {
    const char *what;
    const struct Picture *p;
    double from, to;        // where the target's first and last edge are along the picture's axis, in its pixels
    double tilt;            // how many times nearer the last edge is than the first; 1: no perspective
    BOOL turned, linear;
    __unsafe_unretained NSString *fragment;
};

enum { kHandWidth = 160, kHandHeight = 40 }; // of each

/// Draws of one pass with one pipeline where they have the same functions, each into a band of its own: what is set for one must not stay for the next
static void hands(const struct Hand *all, int count, const struct Picture *other)
{
    float *const is = targetOf(kHandWidth, (unsigned)(kHandHeight * count), ^(id<MTLRenderCommandEncoder> encoder) {
        NSString *last = nil;
        for (int k = 0; k < count; k++) {
            const struct Hand *const h = &all[k];
            const BOOL inPixels = [h->fragment isEqual:@"handed_pixels"];
            float corner[4][5];
            for (int i = 0; i < 4; i++) {
                const int right = i & 1, down = i >> 1;
                const int along = h->turned ? (h->p->axis == 0 ? down : right) : (h->p->axis == 0 ? right : down); // the picture's axis goes along x or y of the target
                const double size = inPixels ? 1 : (double)h->p->size[h->p->axis], across = 0.5 * (inPixels ? (double)h->p->size[!h->p->axis] : 1);
                corner[i][0] = right ? 1 : -1;
                corner[i][1] = (float)(1 - 2.0 * (k + down) / count);
                corner[i][2 + h->p->axis] = (float)((along ? h->to : h->from) / size);
                corner[i][2 + !h->p->axis] = (float)across;
                corner[i][4] = along ? (float)(1 / h->tilt) : 1;
            }
            if (![last isEqual:h->fragment]) {
                [encoder setRenderPipelineState:pipelineOf(@"tilted", h->fragment)];
                last = h->fragment;
            }
            [encoder setVertexBytes:corner length:sizeof(corner) atIndex:0];
            [encoder setFragmentTexture:h->p->texture atIndex:0];
            if (other != NULL) [encoder setFragmentTexture:other->texture atIndex:1];
            [encoder setFragmentSamplerState:samplerOf(h->linear, MTLSamplerAddressModeClampToEdge, MTLSamplerMipFilterNotMipmapped, NO) atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
    });
    for (int k = 0; k < count; k++) {
        const struct Hand *const h = &all[k];
        const BOOL downwards = h->turned ? h->p->axis == 0 : h->p->axis == 1;
        const BOOL shares = [h->fragment isEqual:@"handed_two"] || [h->fragment isEqual:@"handed_shown"];
        double (^place)(unsigned) = ^double(unsigned i) {
            const double t = downwards ? (i / kHandWidth + 0.5) / kHandHeight : (i % kHandWidth + 0.5) / kHandWidth; // (each band is as high as it is)
            return (h->from * (1 - t) + h->to * h->tilt * t) / (1 - t + h->tilt * t);
        };
        struct Want (^want)(unsigned) = ^struct Want(unsigned i) {
            struct Want w = wanted(h->p, place(i), 0, 0, MTLSamplerAddressModeClampToEdge, h->linear);
            // (what an interpolated place loses is more than a kernel's)
            if (h->linear) { const double steps = (place(i) - 0.5) * 256; w.doubtful |= fabs(fabs(steps - rint(steps)) - 0.5) < 256.0 / 1000; } else w.doubtful |= fabs(place(i) - rint(place(i))) < 1.0 / 1500;
            return w;
        };
        float *mine = is + (size_t)k * kHandWidth * kHandHeight * 4, *both = NULL;
        if (shares) { // only the first two numbers are the picture's, or the first
            both = malloc((size_t)kHandWidth * kHandHeight * 16);
            const int own = [h->fragment isEqual:@"handed_two"] ? 2 : 1;
            for (unsigned i = 0; i < kHandWidth * kHandHeight; i++) for (int c = 0; c < 4; c++) both[4 * i + (unsigned)c] = c < own ? mine[4 * i + (unsigned)c] : want(i).v[c];
        }
        judge(h->what, h->p, both ?: mine, kHandWidth * kHandHeight, shares && kindOf(h->p->format) == kBytes ? 1.6f / 256 : 0.0015f, want, place);
        if ([h->fragment isEqual:@"handed_shown"]) { // and the place that is shown is the one that was handed on: its part behind the point, in which a half shows 1/2048 of a pixel
            unsigned moved = 0;
            for (unsigned i = 0; i < kHandWidth * kHandHeight; i++) {
                const double shown = (double)mine[4 * i + 1 + (unsigned)h->p->axis], should = place(i) - floor(place(i));
                moved += fabs(shown - should) > 0.0012 && should > 0.01 && should < 0.99;
            }
            if (moved != 0) { gWrong++; printf("WRONG: %s: a place that is a colour, too, was moved in %u pixels\n", h->what, moved); }
        }
        free(both);
    }
    free(is);
}

/// A window of any colours in 8 bits, drawn as large as it is, somewhere in a larger target: every byte
static void window(MTLPixelFormat format, BOOL noise)
{
    enum { kWidth = 1510, kHeight = 947, kLeft = 213, kTop = 121, kAcross = 1920, kDown = 1200 };
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kWidth height:kHeight mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> from = [gDevice newTextureWithDescriptor:d];
    d.width = kAcross; d.height = kDown; d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> to = [gDevice newTextureWithDescriptor:d];
    uint32_t *const own = malloc(kWidth * kHeight * 4), *const got = malloc(kAcross * kDown * 4);
    uint32_t seed = 1;
    for (int i = 0; i < kWidth * kHeight; i++) { seed = seed * 1664525 + 1013904223; own[i] = noise ? seed ^ seed >> 15 : (i ^ i / kWidth) & 1 ? 0xffffffff : 0; }
    [from replaceRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0 withBytes:own bytesPerRow:kWidth * 4];
    MTLRenderPipelineDescriptor *r = [MTLRenderPipelineDescriptor new];
    r.vertexFunction = [gLibrary newFunctionWithName:@"tilted"]; r.fragmentFunction = [gLibrary newFunctionWithName:@"handed_bound"]; r.colorAttachments[0].pixelFormat = format;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = to; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:[gDevice newRenderPipelineStateWithDescriptor:r error:NULL]];
    [encoder setFragmentTexture:from atIndex:0];
    [encoder setFragmentSamplerState:samplerOf(YES, MTLSamplerAddressModeClampToEdge, MTLSamplerMipFilterNotMipmapped, NO) atIndex:0];
    float corner[4][5];
    for (int i = 0; i < 4; i++) {
        const int x = i & 1, y = i >> 1;
        const float all[5] = {(float)((kLeft + x * kWidth) * 2.0 / kAcross - 1), (float)(1 - (kTop + y * kHeight) * 2.0 / kDown), (float)x, (float)y, 1};
        memcpy(corner[i], all, sizeof(all));
    }
    [encoder setVertexBytes:corner length:sizeof(corner) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    [to getBytes:got bytesPerRow:kAcross * 4 fromRegion:MTLRegionMake2D(0, 0, kAcross, kDown) mipmapLevel:0];
    unsigned long other = 0;
    for (int y = 0; y < kHeight; y++) for (int x = 0; x < kWidth; x++) other += got[(y + kTop) * kAcross + x + kLeft] != own[y * kWidth + x];
    gCases++; gAsked += kWidth * kHeight; gOf[kAlone] += kWidth * kHeight; gNot[kAlone] += other; gWrong += other;
    printf("%sa window of %s, format %lu, as large as it is: %lu of %d pixels are not its own\n", other != 0 ? "WRONG: " : "", noise ? "any colours" : "black and white", (unsigned long)format, other, kWidth * kHeight);
    free(own); free(got);
}

// ---- infinities and no numbers, as they come

/// What comes of two pixels side by side, by the halves' own bits, at places from the middle of the first to that of the second; in the nearest pixel, too
static int unlike(void)
{
    static const uint16_t bits[] = {0x3c00, 0xbc00, 0x7bff, 0x7c00, 0xfc00, 0x7e00, 0xfe00, 0x7c01, 0x0000}; // 1, -1, 65504, the two infinities, three no numbers, 0
    enum { MANY = sizeof(bits) / sizeof(bits[0]), PLACES = 6 };
    static const double parts[PLACES] = {0, 1.0 / 256, 0.25, 0.5, 0.75, 1};
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:2 height:MANY * MANY mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d];
    uint16_t pixels[MANY * MANY][2][4];
    for (int k = 0; k < MANY * MANY; k++) for (int c = 0; c < 4; c++) { pixels[k][0][c] = bits[k / MANY]; pixels[k][1][c] = bits[k % MANY]; }
    [texture replaceRegion:MTLRegionMake2D(0, 0, 2, MANY * MANY) mipmapLevel:0 withBytes:pixels bytesPerRow:16];
    float (*at)[4] = gPlaces.contents;
    for (int linear = 1; linear >= 0; linear--) {
        const int places = linear ? PLACES : 2;
        for (int k = 0; k < MANY * MANY; k++) for (int p = 0; p < places; p++) {
            const double part = linear ? parts[p] : p;
            at[k * places + p][0] = (float)((0.5 + part) / 2); at[k * places + p][1] = (float)((k + 0.5) / (MANY * MANY)); at[k * places + p][2] = at[k * places + p][3] = 0;
        }
        const float *is = dispatch(@"bound", texture, samplerOf(linear, MTLSamplerAddressModeClampToEdge, MTLSamplerMipFilterNotMipmapped, NO), (unsigned)(MANY * MANY * places), nil);
        if (is == NULL) return 1;
        printf(linear ? "two linear filters; the second pixel's part is 0, 1/256, 1/4, 1/2, 3/4, 1\n" : "the nearest pixel: the first, the second\n");
        for (int k = 0; k < MANY * MANY; k++) {
            printf("%04x %04x:", bits[k / MANY], bits[k % MANY]);
            for (int p = 0; p < places; p++) { uint32_t word; memcpy(&word, &is[4 * (k * places + p)], 4); printf(" %08x", word); }
            printf("\n");
        }
    }
    return 0;
}

// ---- the groups

static BOOL asked(int count, char **names, const char *name)
{
    BOOL any = count == 0;
    for (int i = 0; i < count; i++) any |= strcmp(names[i], name) == 0;
    return any;
}

int main(int count, char **arguments)
{
    @autoreleasepool {
        if (count < 2) {
            fprintf(stderr, "middles <library> [<group>]...\n");
            return 2;
        }
        setvbuf(stdout, NULL, _IOLBF, 0);
        NSError *error = nil;
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(arguments[1])] error:&error];
        gQueue = [gDevice newCommandQueue];
        gPlaces = [gDevice newBufferWithLength:MOST * 16 options:MTLResourceStorageModeShared];
        gOut = [gDevice newBufferWithLength:MOST * 16 options:MTLResourceStorageModeShared];
        if (gLibrary == nil) {
            printf("middles: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        printf("%s\n", gDevice.name.UTF8String);
        gInfinities = [gDevice.name containsString:@"V3D"];
        const MTLSamplerAddressMode edge = MTLSamplerAddressModeClampToEdge;
        const MTLSamplerMipFilter none = MTLSamplerMipFilterNotMipmapped;
        if (count == 3 && strcmp(arguments[2], "unlike") == 0) {
            return unlike();
        }
        const MTLPixelFormat halves = MTLPixelFormatRGBA16Float;
        const long sizes[][2] = {{446, 239}, {692, 210}, {87, 87}, {64, 64}, {5, 3}, {1000, 7}, {33, 517}};
#define GROUP(name) if (asked(count - 2, arguments + 2, name))
#define PICTURE(p, ...) struct Picture p; id<MTLTexture> p##Texture __attribute__((objc_precise_lifetime)) = pictureOf(&p, __VA_ARGS__); (void)p##Texture

        GROUP("linear") for (unsigned i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, sizes[i][0], sizes[i][1], 1, 1, 1, axis, NO);
            asks("linear", @"bound", &p, YES, edge, none, 0, -1, 0.0002f);
        }
        GROUP("wraps") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 60, 26, 1, 1, 1, axis, NO);
            asks("clamp to zero", @"bound", &p, YES, MTLSamplerAddressModeClampToZero, none, 0, -1, 0.0002f);
            asks("repeat", @"bound", &p, YES, MTLSamplerAddressModeRepeat, none, 0, -1, 0.0002f);
            asks("mirrored", @"bound", &p, YES, MTLSamplerAddressModeMirrorRepeat, none, 0, -1, 0.0002f);
        }
        GROUP("nearest") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 446, 239, 1, 1, 1, axis, NO);
            asks("the nearest pixel", @"bound", &p, NO, edge, none, 0, -1, 0.0002f);
        }
        GROUP("functions") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 446, 239, 1, 1, 1, axis, NO);
            asks("a sampler of the function's own", @"own", &p, YES, edge, none, 0, -1, 0.002f);
            asks("places in pixels", @"pixels", &p, YES, edge, none, 0, -1, 0.0002f);
            asks("an argument buffer", @"argued", &p, YES, edge, none, 0, -1, 0.0002f);
        }
        GROUP("formats") @autoreleasepool {
            const MTLPixelFormat formats[] = {MTLPixelFormatR16Float, MTLPixelFormatRG16Float, MTLPixelFormatRG11B10Float, MTLPixelFormatRGB9E5Float};
            for (unsigned i = 0; i < sizeof(formats) / sizeof(formats[0]); i++) {
                PICTURE(p, MTLTextureType2D, formats[i], 130, 70, 1, 1, 1, (int)(i % 2), NO);
                asks("a format", @"bound", &p, YES, edge, none, 0, -1, 0.004f);
            }
            if (gDevice.supports32BitFloatFiltering) {
                PICTURE(p, MTLTextureType2D, MTLPixelFormatRGBA32Float, 130, 70, 1, 1, 1, 0, NO);
                asks("32-bit floats", @"bound", &p, YES, edge, none, 0, -1, 0.0002f);
            }
            PICTURE(p, MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 130, 70, 1, 1, 1, 0, NO); // where nobody sees it the unit cuts as it always did
            asks("8 bits", @"bound", &p, YES, edge, none, 0, -1, 1.6f / 256);
        }
        GROUP("levels") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 192, 128, 1, 6, 1, axis, NO);
            for (int level = 0; level < 6; level++) {
                asks("a level", @"bound", &p, YES, edge, MTLSamplerMipFilterNearest, level, -1, 0.0002f);
                asks("a level, and nothing of the next", @"bound", &p, YES, edge, MTLSamplerMipFilterLinear, level, -1, 0.0002f);
            }
        }
        GROUP("slices") for (int slice = 0; slice < 3; slice++) @autoreleasepool {
            PICTURE(p, MTLTextureType2DArray, halves, 100, 61, 1, 2, 3, slice % 2, NO);
            asks("a slice", @"slices", &p, YES, edge, MTLSamplerMipFilterNearest, slice % 2, slice, 0.0002f);
            PICTURE(q, MTLTextureType1D, halves, 99, 1, 1, 1, 1, 0, NO);
            asks("one dimension", @"line", &q, YES, edge, none, 0, -1, 0.0002f);
        }
        GROUP("deep") for (int axis = 0; axis < 3; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType3D, halves, 37, 22, 15, 1, 1, axis, NO);
            asks("three dimensions", @"deep", &p, YES, edge, none, 0, -1, 0.0002f);
        }
        // A cube's place is a direction, and stays as it is: the pixels are tame, and one 256th for each axis is let go
        GROUP("faces") @autoreleasepool {
            PICTURE(p, MTLTextureTypeCube, halves, 16, 16, 1, 1, 1, 0, YES);
            float (*at)[4] = gPlaces.contents;
            for (int x = 1; x < 15; x++) {
                at[x - 1][0] = (float)((x + 0.5) / 8 - 1); at[x - 1][1] = 0.0625f; at[x - 1][2] = 1; at[x - 1][3] = 0; // the face along z, whose pixels go across as x does
            }
            const float *is = dispatch(@"faces", p.texture, samplerOf(YES, edge, none, NO), 14, nil);
            if (is != NULL) {
                const struct Picture *of = &p;
                double (^place)(unsigned) = ^double(unsigned i) { return i + 1.5; };
                judge("a cube", of, is, 14, 2.0f / 256, ^struct Want(unsigned i) { return wanted(of, place(i), 0, 4, edge, YES); }, place);
            }
        }
        GROUP("drawn") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 446, 239, 1, 1, 1, axis, NO);
            draws("1 : 1", &p, 208, 200, 238, 11, 446, 211, NO, NULL, none, 0);
            draws("1 : 1, the other way round", &p, 208, 200, 446, 211, 238, 11, NO, NULL, none, 0);
            draws("1 : 1, turned", &p, 200, 208, 238, 11, 446, 211, YES, NULL, none, 0);
            draws("a third of the size", &p, 60, 50, 3, 4, 183, 154, NO, NULL, none, 0);
            draws("three times the size", &p, 180, 150, 3, 4, 63, 54, NO, NULL, none, 0);
            PICTURE(q, MTLTextureType2D, halves, 256, 128, 1, 4, 1, axis, NO);
            draws("half the size, from the level for it", &q, 128, 64, 0, 0, 256, 128, NO, NULL, MTLSamplerMipFilterNearest, 1);
        }
        // The right part of a large picture, smaller, kept to that part by a hair before the middles of its first and its last pixels. What is beside the part is wild; in the part all is tame
        GROUP("kept") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 446, 446, 1, 1, 1, axis, NO);
            const float low = nextafterf(238.5f, 0), high = nextafterf(440.5f, 0);
            const float part[4] = {low, low, high, high};
            draws("a part, kept to", &p, 87, 87, 237.2, 237.2, 442.1, 442.1, NO, part, none, 0);
        }
        GROUP("vertices") @autoreleasepool {
            PICTURE(p, MTLTextureType2D, halves, 446, 239, 1, 1, 1, 0, NO);
            const struct Places all = placesOf(446, NO, 1, NO);
            const unsigned many = MIN(all.count, 400u);
            float (*at)[4] = gPlaces.contents;
            for (unsigned i = 0; i < many; i++) { at[i][0] = all.at[i]; at[i][1] = 0.5f; at[i][2] = at[i][3] = 0; }
            id<MTLRenderPipelineState> pipeline = pipelineOf(@"asks", @"handed");
            if (pipeline != nil) {
                float *is = targetOf(many, 1, ^(id<MTLRenderCommandEncoder> encoder) {
                    [encoder setRenderPipelineState:pipeline];
                    [encoder setVertexTexture:p.texture atIndex:0];
                    [encoder setVertexSamplerState:samplerOf(YES, edge, none, NO) atIndex:0];
                    [encoder setVertexBuffer:gPlaces offset:0 atIndex:0];
                    [encoder setVertexBytes:&many length:4 atIndex:1];
                    [encoder drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:many];
                });
                const struct Picture *of = &p;
                const float (*const given)[4] = at;
                double (^place)(unsigned) = ^double(unsigned i) { return (double)given[i][0] * 446; };
                judge("a vertex function", of, is, many, 0.0002f, ^struct Want(unsigned i) { return wanted(of, place(i), 0, 0, edge, YES); }, place);
                free(is);
            }
        }
        printf("one pixel alone, finite, beside wild ones: %lu, of which another one has a part in %lu\n", gOf[kAlone], gNot[kAlone]);
        printf("mixes of finite numbers: %lu, of which %lu are off\n", gOf[kMixed], gNot[kMixed]);
        printf("infinities: %lu, of which %lu are something else\n", gOf[kInfinite], gNot[kInfinite]);
        printf("no numbers: %lu, of which %lu are infinities as V3D's unit has them, and %lu something else\n", gOf[kNoNumber], gAsInfinity, gNot[kNoNumber]);
        GROUP("handed") for (int axis = 0; axis < 2; axis++) @autoreleasepool {
            const MTLPixelFormat formats[] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGBA16Float};
            for (int f = 0; f < 3; f++) {
                PICTURE(p, MTLTextureType2D, formats[f], axis == 0 ? 446 : 90, axis == 0 ? 90 : 446, 1, 1, 1, axis, NO);
                PICTURE(q, MTLTextureType2D, formats[f], axis == 0 ? 101 : 60, axis == 0 ? 60 : 101, 1, 1, 1, axis, NO);
                const double many = axis == 0 ? kHandWidth : kHandHeight, turned = axis == 0 ? kHandHeight : kHandWidth, hair = 1.0 / 1024;
                for (int function = 0; function < 5; function++) {
                    NSString *const name = @[@"handed_bound", @"handed_own", @"handed_pixels", @"handed_two", @"handed_shown"][(NSUInteger)function];
                    const BOOL can = function != 1 && function != 2; // (their samplers are linear, whatever is bound)
                    const struct Hand all[] = {
                        {"handed on, 1 : 1", &p, 238, 238 + many, 1, NO, YES, name},
                        {"handed on, 1 : 1, another texture then", &q, 11, 11 + many / 2, 1, NO, YES, name},
                        {"handed on, 1 : 1, the other way round", &p, 238 + many, 238, 1, NO, YES, name},
                        {"handed on, turned", &p, 100, 100 + turned, 1, YES, YES, name},
                        {"handed on, a third of the size", &p, 1, 1 + 3 * MIN(many, 100), 1, NO, YES, name},
                        {"handed on, three times the size", &p, 60, 60 + many / 3, 1, NO, YES, name},
                        {"handed on, with a perspective", &p, 20, 420, 2.5, NO, YES, name},
                        {"handed on, with a steep one, turned", &q, 90, 7, 0.2, YES, YES, name},
                        {"handed on, the nearest pixel, a hair before its border", &p, 238.5 - hair, 238.5 - hair + many, 1, NO, can ? NO : YES, name}, // (at each pixel's middle a border less a hair)
                        {"handed on, the nearest pixel, a hair behind it", &p, 238.5 + hair, 238.5 + hair + many, 1, NO, can ? NO : YES, name},
                        {"handed on, 1 : 1, linear again", &p, 5, 5 + many, 1, NO, YES, name},
                    };
                    hands(all, sizeof(all) / sizeof(all[0]), function == 3 ? &q : NULL);
                }
            }
        }
        GROUP("window") {
            window(MTLPixelFormatBGRA8Unorm, YES);
            window(MTLPixelFormatBGRA8Unorm, NO);
            window(MTLPixelFormatRGB10A2Unorm, YES);
        }
        if (gWrong != 0 || gAsked == 0) {
            printf("middles: FAILED: %lu of %lu lookups are wrong, %lu of them in what must be 0\n", gWrong, gAsked, gNot[kAlone] + gNot[kMixed] + gNot[kInfinite]);
            return 1;
        }
        printf("middles: %lu lookups in %lu cases, all right\n", gAsked, gCases);
    }
    return 0;
}
