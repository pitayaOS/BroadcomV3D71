// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  formats.m
//
//  formats <file> [<part of a name>...]: each of Metal's pixel formats in the hands of functions and passes, on the device that tools/programs/pretend.m gives: our plug-in with the V3D in
//  software behind it, or this Mac's GPU (V3DREAL=1), whose numbers go into the file. Ours are compared with those in it. A line for each format and thing that is done with it.
//  Public calls of Metal alone, in small jobs. tools/formats.sh runs it twice.
//
//  written: a kernel writes numbers in and out of the format's range.             changed: a kernel reads each pixel and writes another one there (access::read_write).
//  elements: the same of a buffer's elements (texture_buffer), written and read.   drawn: a pass clears it, and a triangle covers a part, each pixel another colour.
//  blended: a second triangle on top, mixed by its alpha.                          resolved: of four samples a pixel some get another colour; mixed into one.
//  samples: those four, copied into a buffer and back into a texture.               read: every pixel as a function gets it, of random bytes or of the program's own numbers.
//  between: by a linear filter, between the pixels.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;

enum { kWide = 48, kHigh = 32 };
enum Kind { kUnorm, kSnorm, kFloat, kUint, kSint, kExtended }; // what a function gets and gives
enum { kDraws = 1, kBlends = 2, kWrites = 4, kChanges = 8, kElements = 16, kMixes = 32, kFilters = 64 };
enum { kAll = kDraws | kBlends | kWrites | kChanges | kElements | kMixes | kFilters, kWhole = kDraws | kWrites | kChanges | kElements };
/// The formats that a function or a pass has to do with, how their bytes are to be read (the bits of each number from the lowest on; `floats`: they are floats) and what is tried
static const struct Format {
    NSUInteger format;
    enum Kind kind;
    uint8_t bytes, bits[4];
    BOOL floats;
    unsigned tried;
} kFormats[] = {
    {1, kUnorm, 1, {8}, NO, kAll & ~kElements}, {10, kUnorm, 1, {8}, NO, kAll}, {11, kUnorm, 1, {8}, NO, kAll & ~kElements}, {12, kSnorm, 1, {8}, NO, kAll}, {13, kUint, 1, {8}, NO, kWhole}, {14, kSint, 1, {8}, NO, kWhole},
    {20, kUnorm, 2, {16}, NO, kAll}, {22, kSnorm, 2, {16}, NO, kAll}, {23, kUint, 2, {16}, NO, kWhole}, {24, kSint, 2, {16}, NO, kWhole}, {25, kFloat, 2, {16}, YES, kAll},
    {30, kUnorm, 2, {8, 8}, NO, kAll}, {31, kUnorm, 2, {8, 8}, NO, kAll & ~kElements}, {32, kSnorm, 2, {8, 8}, NO, kAll}, {33, kUint, 2, {8, 8}, NO, kWhole}, {34, kSint, 2, {8, 8}, NO, kWhole},
    {40, kUnorm, 2, {5, 6, 5}, NO, kDraws | kBlends | kMixes | kFilters}, {41, kUnorm, 2, {1, 5, 5, 5}, NO, kDraws | kBlends | kMixes | kFilters}, {42, kUnorm, 2, {4, 4, 4, 4}, NO, kDraws | kBlends | kMixes | kFilters},
    {43, kUnorm, 2, {5, 5, 5, 1}, NO, kDraws | kBlends | kMixes | kFilters},
    {53, kUint, 4, {32}, NO, kWhole}, {54, kSint, 4, {32}, NO, kWhole}, {55, kFloat, 4, {32}, YES, kWhole | kBlends}, {60, kUnorm, 4, {16, 16}, NO, kAll}, {62, kSnorm, 4, {16, 16}, NO, kAll},
    {63, kUint, 4, {16, 16}, NO, kWhole}, {64, kSint, 4, {16, 16}, NO, kWhole}, {65, kFloat, 4, {16, 16}, YES, kAll},
    {70, kUnorm, 4, {8, 8, 8, 8}, NO, kAll}, {71, kUnorm, 4, {8, 8, 8, 8}, NO, kAll & ~kElements}, {72, kSnorm, 4, {8, 8, 8, 8}, NO, kAll}, {73, kUint, 4, {8, 8, 8, 8}, NO, kWhole}, {74, kSint, 4, {8, 8, 8, 8}, NO, kWhole},
    {80, kUnorm, 4, {8, 8, 8, 8}, NO, kAll}, {81, kUnorm, 4, {8, 8, 8, 8}, NO, kAll & ~kElements},
    {90, kUnorm, 4, {10, 10, 10, 2}, NO, kAll}, {91, kUint, 4, {10, 10, 10, 2}, NO, kWhole}, {92, kFloat, 4, {11, 11, 10}, YES, kAll}, {93, kFloat, 4, {9, 9, 9, 5}, YES, kAll}, {94, kUnorm, 4, {10, 10, 10, 2}, NO, kAll},
    {103, kUint, 8, {32, 32}, NO, kWhole}, {104, kSint, 8, {32, 32}, NO, kWhole}, {105, kFloat, 8, {32, 32}, YES, kWhole | kBlends},
    {110, kUnorm, 8, {16, 16, 16, 16}, NO, kAll}, {112, kSnorm, 8, {16, 16, 16, 16}, NO, kAll}, {113, kUint, 8, {16, 16, 16, 16}, NO, kWhole}, {114, kSint, 8, {16, 16, 16, 16}, NO, kWhole},
    {115, kFloat, 8, {16, 16, 16, 16}, YES, kAll}, {123, kUint, 16, {32, 32, 32, 32}, NO, kWhole}, {124, kSint, 16, {32, 32, 32, 32}, NO, kWhole}, {125, kFloat, 16, {32, 32, 32, 32}, YES, kWhole | kBlends},
    {552, kExtended, 8, {16, 16, 16, 16}, NO, kAll}, {553, kExtended, 8, {16, 16, 16, 16}, NO, kAll}, {554, kExtended, 4, {10, 10, 10, 2}, NO, kAll}, {555, kExtended, 4, {10, 10, 10, 2}, NO, kAll},
};

static double smallFloat(uint32_t bits, int mantissa) // of five bits of exponent, without a sign
{
    const int exponent = (int)(bits >> mantissa);
    const double part = bits & ((1u << mantissa) - 1);
    return exponent == 0 ? ldexp(part, -14 - mantissa) : exponent == 31 ? (part == 0 ? INFINITY : NAN) : ldexp(part + (1 << mantissa), exponent - 15 - mantissa);
}

/// The numbers of a pixel: whole ones as they are in memory, floats by their value, those with a sign with it. How many
static int numbersOf(const struct Format *f, const uint8_t *pixel, double out[4])
{
    uint64_t halves[2] = {0, 0};
    memcpy(halves, pixel, f->bytes);
    int count = 0;
    unsigned at = 0;
    for (int c = 0; c < 4 && f->bits[c] != 0; c++, count++) {
        const unsigned bits = f->bits[c];
        const uint32_t v = (uint32_t)(halves[at / 64] >> (at % 64)) & (bits == 32 ? ~0u : (1u << bits) - 1);
        at += bits;
        if (f->format == 93) {
            const int exponent = (int)(halves[0] >> 27) & 31;
            out[c] = c == 3 ? 0 : ldexp(v, exponent - 24) * 128; // in the steps that such a pixel has beside a number from 2 to 4
        } else if (f->floats && bits == 32) {
            float value;
            memcpy(&value, &v, 4);
            out[c] = value;
        } else if (f->floats && bits == 16) {
            _Float16 value;
            const uint16_t w = (uint16_t)v;
            memcpy(&value, &w, 2);
            out[c] = (double)value;
        } else if (f->floats) {
            out[c] = smallFloat(v, (int)bits - 5);
        } else if (f->kind == kSnorm || f->kind == kSint) {
            const int32_t whole = (int32_t)(v << (32 - bits)) >> (32 - bits);
            out[c] = f->kind == kSnorm && whole == -(1 << (bits - 1)) ? whole + 1 : whole; // the two lowest are both -1
        } else {
            out[c] = f->bytes == 8 && f->kind == kExtended ? v >> 6 : v;
        }
    }
    return count;
}

#pragma mark The two runs

static NSMutableDictionary<NSString *, NSData *> *gNumbers; // doubles, by the thing's name
static BOOL gReal;
static int gRight, gWrong, gRefused;

/// `off`: how far apart two numbers may be, in the format's whole steps, or for floats a share of the number. `more`: so much for each number besides, or nil
static void compareWith(NSString *name, NSData *numbers, double off, NSData *more, NSError *error)
{
    if (gReal) {
        gNumbers[name] = numbers ?: [NSData data];
        if (error != nil) {
            printf("formats: %s: NOT on this Mac's GPU: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        }
        return;
    }
    if (error != nil || numbers == nil) {
        printf("formats: %s: FAILED: refused: %s\n", name.UTF8String, error.localizedDescription.UTF8String ?: "no reason");
        gRefused++;
        gWrong++;
        return;
    }
    NSData *theirs = gNumbers[name];
    const double *a = numbers.bytes, *b = theirs.bytes, *besides = more.bytes;
    const NSUInteger count = numbers.length / sizeof(double);
    NSUInteger others = 0, far = 0, first = 0;
    double most = 0;
    for (NSUInteger i = 0; i < count && theirs.length == numbers.length; i++) {
        if (a[i] == b[i] || (isnan(a[i]) && isnan(b[i]))) {
            continue;
        }
        const double apart = fabs(a[i] - b[i]);
        others++;
        most = MAX(most, apart);
        const double may = off < 0.9 ? off * MAX(fabs(a[i]), fabs(b[i])) + off / 16 : off;
        const double all = may + (besides != NULL && isfinite(besides[i]) ? besides[i] : 0);
        if (!(apart <= all)) {
            first = far++ == 0 ? i : first;
        }
    }
    const BOOL right = theirs.length == numbers.length && count != 0 && far == 0;
    printf("formats: %s: %s%lu numbers, %lu not the same, %g apart at most", name.UTF8String, right ? "" : "FAILED: ", (unsigned long)count, (unsigned long)others, most);
    if (far != 0) {
        printf(", %lu too far, the first is number %lu: %g, not %g", (unsigned long)far, (unsigned long)first, a[first], b[first]);
    }
    printf("%s\n", theirs.length == numbers.length ? "" : ", another count than this Mac's GPU has");
    gRight += right;
    gWrong += !right;
}

static void compare(NSString *name, NSData *numbers, double off, NSError *error)
{
    compareWith(name, numbers, off, nil, error);
}

static NSData *numbersIn(const struct Format *f, const uint8_t *bytes, NSUInteger count)
{
    NSMutableData *all = [NSMutableData data];
    for (NSUInteger i = 0; i < count; i++) {
        double n[4] = {0, 0, 0, 0};
        const int many = numbersOf(f, bytes + i * f->bytes, n);
        [all appendBytes:n length:(NSUInteger)many * sizeof(double)];
    }
    return all;
}

static id<MTLTexture> made(NSUInteger format, MTLTextureUsage usage, NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)format width:kWide height:kHigh mipmapped:NO];
    d.usage = usage;
    d.storageMode = samples > 1 ? MTLStorageModePrivate : MTLStorageModeShared;
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.sampleCount = samples;
    return [gDevice newTextureWithDescriptor:d];
}

static NSError *run(void (^encode)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    encode(buffer);
    [buffer commit];
    [buffer waitUntilCompleted];
    return buffer.error;
}

static NSData *bytesOf(id<MTLTexture> t, NSUInteger pixel)
{
    NSMutableData *all = [NSMutableData dataWithLength:kWide * kHigh * pixel];
    [t getBytes:all.mutableBytes bytesPerRow:kWide * pixel fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
    return all;
}

static NSError *missing(NSString *what)
{
    return [NSError errorWithDomain:@"formats" code:1 userInfo:@{NSLocalizedDescriptionKey : what}];
}

static NSError *dispatch(NSString *function, NSArray<id<MTLTexture>> *textures, NSArray<id<MTLBuffer>> *buffers)
{
    NSError *error = nil;
    static NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *states;
    states = states ?: [NSMutableDictionary dictionary];
    id<MTLComputePipelineState> state = states[function] ?: [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:function] error:&error];
    if (state == nil) {
        return error ?: missing(@"no pipeline");
    }
    states[function] = state;
    return run(^(id<MTLCommandBuffer> buffer) {
        id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
        [encoder setComputePipelineState:state];
        for (NSUInteger i = 0; i < textures.count; i++) {
            [encoder setTexture:textures[i] atIndex:i];
        }
        for (NSUInteger i = 0; i < buffers.count; i++) {
            [encoder setBuffer:buffers[i] offset:0 atIndex:i];
        }
        [encoder dispatchThreads:MTLSizeMake(kWide, kHigh, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [encoder endEncoding];
    });
}

static id<MTLRenderPipelineState> pipeline(NSString *fragment, NSUInteger format, BOOL blends, NSUInteger samples, NSError **error)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:@"half_of_it"];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.rasterSampleCount = samples;
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = (MTLPixelFormat)format;
    c.blendingEnabled = blends;
    c.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    c.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    c.sourceAlphaBlendFactor = MTLBlendFactorOne;
    c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    return [gDevice newRenderPipelineStateWithDescriptor:d error:error];
}

static NSError *draw(id<MTLTexture> to, id<MTLTexture> resolved, NSArray<id<MTLRenderPipelineState>> *states)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = to;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = resolved != nil ? MTLStoreActionStoreAndMultisampleResolve : MTLStoreActionStore;
    pass.colorAttachments[0].resolveTexture = resolved;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.3, 0.6, 0.1, 0.7);
    return run(^(id<MTLCommandBuffer> buffer) {
        id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
        for (NSUInteger i = 0; i < states.count; i++) {
            [encoder setRenderPipelineState:states[i]];
            const uint32_t which = (uint32_t)i;
            [encoder setVertexBytes:&which length:4 atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [encoder endEncoding];
    });
}

static NSString *source(void)
{
    NSMutableString *s = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "static float4 some(uint2 at, float least, float most) { // numbers all over a range, the same on every GPU: steps of a 4096th\n"
        "    const uint4 n = (uint4(at.x, at.y, at.x + at.y, at.x * 3 + 7) * uint4(277, 409, 173, 91) + uint4(at.y * 31, at.x * 87, at.y * 53, at.y * 119)) & 1023;\n"
        "    return least + float4(n) / 1024.0f * (most - least); }\n"
        "vertex float4 half_of_it(uint i [[vertex_id]], constant uint &which [[buffer(0)]]) {\n"
        "    return which == 0 ? float4(i & 1 ? 1.4f : -1, i & 2 ? 1.4f : -1, 0, 1) : float4(i & 1 ? -1.4f : 1, i & 2 ? 1.4f : -1, 0, 1); }\n"
        "struct samples { float4 colour [[color(0)]]; uint mask [[sample_mask]]; };\n"
        "fragment samples f_masked(float4 at [[position]]) { return {some(uint2(at.xy), 0, 1), (uint(at.x) + 5 * uint(at.y)) & 15}; }\n"
        "fragment float4 f_unorm(float4 at [[position]]) { return some(uint2(at.xy), -0.1f, 1.1f); }\n"
        "fragment float4 f_snorm(float4 at [[position]]) { return some(uint2(at.xy), -1.1f, 1.1f); }\n"
        "fragment float4 f_float(float4 at [[position]]) { return some(uint2(at.xy), 0, 3); }\n"
        "fragment float4 f_extended(float4 at [[position]]) { return some(uint2(at.xy), -0.8f, 1.3f); }\n"
        "fragment uint4 f_uint(float4 at [[position]]) { return uint4(some(uint2(at.xy), 0, 70000)); }\n"
        "fragment int4 f_sint(float4 at [[position]]) { return int4(some(uint2(at.xy), -40000, 40000)); }\n"
        "fragment float4 f_mixed(float4 at [[position]]) { return some(uint2(at.xy) + 3, 0, 1); }\n"
        "kernel void k_gather(texture2d<float> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { to[at.y * 48 + at.x] = from.read(at); }\n"
        "kernel void k_between(texture2d<float> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
        "    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::pixel);\n"
        "    to[at.y * 48 + at.x] = from.sample(s, float2(at) * float2(from.get_width(), from.get_height()) / float2(48, 32) + float2(at.yx & 3) / 4, level(0)); }\n"
        // how far the four pixels lie apart that k_between mixes
        "kernel void k_contrast(texture2d<float> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
        "    const float2 size = float2(from.get_width(), from.get_height()), p = float2(at) * size / float2(48, 32) + float2(at.yx & 3) / 4 - 0.5f;\n"
        "    float4 least = INFINITY, most = -INFINITY;\n"
        "    for (int k = 0; k < 4; k++) { const float4 v = from.read(uint2(clamp(floor(p) + float2(k & 1, k >> 1), 0.0f, size - 1))); least = min(least, v); most = max(most, v); }\n"
        "    to[at.y * 48 + at.x] = most - least; }\n"
        "kernel void k_samples(texture2d_ms<float> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
        "    for (uint s = 0; s < 4; s++) to[4 * (at.y * 48 + at.x) + s] = from.read(at, s); }\n"];
    static const struct { const char *name, *type, *value; } kinds[] = {
        {"unorm", "float", "some(at, -0.1f, 1.1f)"}, {"snorm", "float", "some(at, -1.1f, 1.1f)"}, {"float", "float", "some(at, 0, 3)"}, {"extended", "float", "some(at, -0.8f, 1.3f)"},
        {"uint", "uint", "uint4(some(at, 0, 70000))"}, {"sint", "int", "int4(some(at, -40000, 40000))"},
    };
    for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++) {
        const char *n = kinds[i].name, *t = kinds[i].type, *v = kinds[i].value;
        const BOOL whole = i >= 4;
        [s appendFormat:@"kernel void w_%s(texture2d<%s, access::write> to [[texture(0)]], uint2 at [[thread_position_in_grid]]) { to.write(%s, at); }\n", n, t, v];
        [s appendFormat:@"kernel void c_%s(texture2d<%s, access::read_write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { const auto old = t.read(at); t.write(%s, at); }\n", n, t,
                        whole ? "old.wxyz / 2 + 3" : "old.wxyz * 0.5f + old * 0.25f"];
        [s appendFormat:@"kernel void e_%s(texture_buffer<%s, access::write> to [[texture(0)]], uint2 at [[thread_position_in_grid]]) { to.write(%s, at.y * 48 + at.x); }\n", n, t, v];
        [s appendFormat:@"kernel void g_%s(texture_buffer<%s, access::read> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { to[at.y * 48 + at.x] = "
                         "float4(from.read(at.y * 48 + at.x)); }\n", n, t];
    }
    return s;
}

static NSData *floatsAsNumbers(id<MTLBuffer> buffer, NSUInteger count, double scale)
{
    NSMutableData *all = [NSMutableData dataWithLength:count * sizeof(double)];
    for (NSUInteger i = 0; i < count; i++) {
        ((double *)all.mutableBytes)[i] = (double)((const float *)buffer.contents)[i] * scale;
    }
    return all;
}

static BOOL gAsked(NSArray<NSString *> *asked, NSString *name)
{
    for (NSString *part in asked) {
        if ([name containsString:part]) {
            return YES;
        }
    }
    return asked.count == 0;
}

static BOOL isCurved(const struct Format *f)
{
    return f->format == 11 || f->format == 31 || f->format == 71 || f->format == 81;
}

/// Which of red, green, blue and alpha each number of a pixel is, from the lowest bit on
static const int *channelsOf(const struct Format *f)
{
    static const int plain[4] = {0, 1, 2, 3}, blueFirst[4] = {2, 1, 0, 3}, alphaFirst[4] = {3, 2, 1, 0}, alphaAlone[4] = {3, 0, 1, 2};
    return f->format == 1 ? alphaAlone : f->format == 41 || f->format == 42 ? alphaFirst : f->format == 40 || f->format == 43 || f->format == 80 || f->format == 81 || f->format == 94 ? blueFirst : plain;
}

static double toLine(double v)
{
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

/// V3D has a channel of 1, 4, 5, 6 or 10 bits, and one with sRGB's curve, as the 16-bit float nearest to it: half of its last digit, of numbers up to 255
static BOOL isHalves(const struct Format *f)
{
    return isCurved(f) || (f->bits[0] != 8 && f->bits[0] != 16);
}
static const double kHalfDigit = 255 / 4096.;

/// How far a function may read a sample apart from another GPU's, of 255: a step of the channel. Of a format with sRGB's curve that is the way along the curve to the next of 256 numbers there: 0.08
/// at the lower end and 2.3 at the upper. Of formats of 8 bits and more, without a curve, it is as it always was here, 256 / 255
static NSData *stepsOf(const struct Format *f, NSData *read)
{
    const int *of = channelsOf(f);
    double step[4] = {0, 0, 0, 0};
    for (int k = 0; k < 4 && f->bits[k] != 0; k++) {
        step[of[k]] = f->bits[k] >= 8 || f->bits[0] >= 8 ? 256 / 255. + (isCurved(f) ? kHalfDigit : 0) : 255. / ((1 << f->bits[k]) - 1) + kHalfDigit;
    }
    NSMutableData *all = [read mutableCopy];
    double *each = all.mutableBytes;
    for (NSUInteger i = 0; i < all.length / sizeof(double); i++) {
        if (isCurved(f) && i % 4 < 3 && step[i % 4] != 0) {
            const double v = MAX(MIN(each[i] / 255, 1), 0), c = 255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055);
            each[i] = 255 * MAX(toLine(MIN(c + 1, 255) / 255) - v, v - toLine(MAX(c - 1, 0) / 255)) + 2 * kHalfDigit;
        } else {
            each[i] = step[i % 4];
        }
    }
    return all;
}

/// What a function read of samples against the bytes that lie there, which a copy brought into a buffer: nothing apart but what the 16-bit floats lose
static void readOf(NSString *name, const struct Format *f, const uint8_t *bytes, NSData *read)
{
    const int *of = channelsOf(f);
    const double *got = read.bytes, off = isHalves(f) ? 2 * kHalfDigit : 0.001;
    NSUInteger far = 0, first = 0;
    double wanted = 0;
    for (NSUInteger i = 0; i < read.length / sizeof(double) / 4; i++) {
        double n[4] = {0, 0, 0, 0}, c[4] = {0, 0, 0, 255};
        const int count = numbersOf(f, bytes + i * f->bytes, n);
        for (int k = 0; k < count; k++) {
            const double v = n[k] / ((1 << (f->bits[k] - (f->kind == kSnorm))) - 1);
            c[of[k]] = 255 * (isCurved(f) && of[k] < 3 ? toLine(v) : v);
        }
        for (NSUInteger k = 0; k < 4; k++) {
            if (!(fabs(got[4 * i + k] - c[k]) <= off) && far++ == 0) {
                first = 4 * i + k;
                wanted = c[k];
            }
        }
    }
    printf("formats: %s: %s%lu numbers", name.UTF8String, far != 0 ? "FAILED: " : "", (unsigned long)(read.length / sizeof(double)));
    if (far != 0) {
        printf(", %lu are not what lies there, the first is number %lu: %g, not %g", (unsigned long)far, (unsigned long)first, got[first], wanted);
    }
    printf("\n");
    gRight += far == 0;
    gWrong += far != 0;
}

static void ordinary(const struct Format *f, NSArray<NSString *> *asked)
{
    static NSString *const kinds[] = {@"unorm", @"snorm", @"float", @"uint", @"sint", @"extended"};
    NSString *const kind = kinds[f->kind];
    const BOOL curved = f->format == 11 || f->format == 31 || f->format == 71 || f->format == 81 || f->format == 553 || f->format == 555;
    NSString *(^name)(const char *) = ^(const char *what) { return [NSString stringWithFormat:@"%s-%lu", what, (unsigned long)f->format]; };
    NSData *(^now)(id<MTLTexture>) = ^(id<MTLTexture> t) { return t == nil ? nil : numbersIn(f, bytesOf(t, f->bytes).bytes, kWide * kHigh); };
    NSError *const none = missing(@"no texture");
    // A number midway between two steps may go to either; floats of ten and eleven bits are cut by some GPUs and rounded by others
    const double off = f->kind == kUint || f->kind == kSint ? 0 : !f->floats ? 1 : f->bits[0] == 32 ? 1e-5 : f->bits[0] == 16 ? 0.002 : f->format == 93 ? 1 : 0.034;
    const MTLTextureUsage both = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if ((f->tried & kWrites) != 0 && gAsked(asked, name("written"))) @autoreleasepool {
        id<MTLTexture> t = made(f->format, both, 1);
        NSError *error = t == nil ? none : dispatch([@"w_" stringByAppendingString:kind], @[t], @[]);
        compare(name("written"), now(t), off, error);
    }
    if ((f->tried & kChanges) != 0 && gAsked(asked, name("changed"))) @autoreleasepool {
        id<MTLTexture> t = made(f->format, both, 1);
        NSError *error = t == nil ? none : dispatch([@"w_" stringByAppendingString:kind], @[t], @[]) ?: dispatch([@"c_" stringByAppendingString:kind], @[t], @[]);
        compare(name("changed"), now(t), f->kind == kUint || f->kind == kSint ? 0 : f->floats ? 2 * off : curved && f->kind == kExtended ? 10 : 2, error); // (the curve is steep at 0: a half's last bit is ten steps there)
    }
    if ((f->tried & kElements) != 0 && gAsked(asked, name("elements"))) @autoreleasepool {
        const NSUInteger row = kWide * kHigh * f->bytes;
        id<MTLBuffer> memory = [gDevice newBufferWithLength:row options:MTLResourceStorageModeShared], out = [gDevice newBufferWithLength:kWide * kHigh * 16 options:MTLResourceStorageModeShared];
        MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:(MTLPixelFormat)f->format width:kWide * kHigh resourceOptions:MTLResourceStorageModeShared usage:both];
        id<MTLTexture> t = [memory newTextureWithDescriptor:d offset:0 bytesPerRow:row];
        NSError *error = t == nil ? none : dispatch([@"e_" stringByAppendingString:kind], @[t], @[]) ?: dispatch([@"g_" stringByAppendingString:kind], @[t], @[out]);
        compare(name("elements"), numbersIn(f, memory.contents, kWide * kHigh), off, error);
        // what the function gets of the same bytes, whatever wrote them: numbers of our own
        uint32_t seed = 77;
        for (NSUInteger i = 0; i < row; i++) {
            seed = seed * 1103515245 + 12345;
            ((uint8_t *)memory.contents)[i] = f->floats ? (uint8_t)(seed >> 16) & (i % 2 == 0 && f->bits[0] == 16 ? 0xff : 0x3b) : (uint8_t)(seed >> 16);
        }
        error = t == nil ? none : dispatch([@"g_" stringByAppendingString:kind], @[t], @[out]);
        compare(name("elements-read"), floatsAsNumbers(out, kWide * kHigh * 4, 1), 0.001, error);
    }
    NSError *error = nil;
    NSString *const fragment = [@"f_" stringByAppendingString:kind];
    if ((f->tried & kDraws) != 0 && gAsked(asked, name("drawn"))) @autoreleasepool {
        id<MTLTexture> t = made(f->format, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, 1);
        id<MTLRenderPipelineState> state = pipeline(fragment, f->format, NO, 1, &error);
        error = t == nil ? none : state == nil ? error : draw(t, nil, @[state]);
        compare(name("drawn"), now(t), off, error);
    }
    if ((f->tried & kBlends) != 0 && gAsked(asked, name("blended"))) @autoreleasepool {
        id<MTLTexture> t = made(f->format, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, 1);
        id<MTLRenderPipelineState> state = pipeline(f->kind == kExtended ? @"f_unorm" : fragment, f->format, NO, 1, &error), mixed = state == nil ? nil : pipeline(@"f_mixed", f->format, YES, 1, &error);
        error = t == nil ? none : mixed == nil ? error : draw(t, nil, @[state, mixed]);
        compare(name("blended"), now(t), f->floats ? 2 * off : curved ? (f->kind == kExtended ? 6 : 2) : 1, error);
    }
    if ((f->tried & kMixes) != 0 && (gAsked(asked, name("resolved")) || gAsked(asked, name("samples")) || gAsked(asked, name("samples-read")) || gAsked(asked, name("samples-own")))) @autoreleasepool {
        id<MTLTexture> four = made(f->format, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, 4), t = made(f->format, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, 1);
        id<MTLRenderPipelineState> state = pipeline(@"f_masked", f->format, NO, 4, &error);
        error = four == nil || t == nil ? none : state == nil ? error : draw(four, t, @[state]);
        compare(name("resolved"), now(t), f->floats ? 3 * off : 1, error);
        // the four samples of each pixel in a buffer, in the order of their numbers, and from there into another texture
        const NSUInteger row = kWide * 4 * f->bytes;
        id<MTLBuffer> memory = [gDevice newBufferWithLength:row * kHigh options:MTLResourceStorageModeShared], out = [gDevice newBufferWithLength:kWide * kHigh * 64 options:MTLResourceStorageModeShared];
        id<MTLTexture> other = made(f->format, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, 4);
        if (error == nil) {
            error = run(^(id<MTLCommandBuffer> buffer) {
                id<MTLBlitCommandEncoder> encoder = [buffer blitCommandEncoder];
                const MTLSize size = MTLSizeMake(kWide, kHigh, 1);
                [encoder copyFromTexture:four sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:memory destinationOffset:0
                    destinationBytesPerRow:row destinationBytesPerImage:row * kHigh];
                [encoder copyFromBuffer:memory sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * kHigh sourceSize:size toTexture:other destinationSlice:0 destinationLevel:0
                      destinationOrigin:MTLOriginMake(0, 0, 0)];
                [encoder endEncoding];
            });
        }
        compare(name("samples"), numbersIn(f, memory.contents, 4 * kWide * kHigh), off, error);
        error = error ?: dispatch(@"k_samples", @[other], @[out]);
        NSData *const got = floatsAsNumbers(out, kWide * kHigh * 16, 255);
        if (f->kind == kExtended && !gReal) {
            // these are refused, and with their own reason (BroadcomV3D71WhyNotSampled()): the samples lie there as whole numbers, which the texture unit cannot unpack
            const BOOL told = [error.localizedDescription containsString:@"whose single samples no function can read in this format"];
            printf("formats: %s: %s: %s\n", name("samples-read").UTF8String, told ? "refused, as it has to be" : "FAILED: it is not refused with its reason", error.localizedDescription.UTF8String ?: "no error");
            gRight += told;
            gWrong += !told;
        } else if (f->floats || f->kind == kExtended) {
            compare(name("samples-read"), got, f->floats ? 1 : curved ? 1.1 : 256.0 / 255, error);
        } else {
            // One step of the format besides, as the two GPUs may have rounded what lies there to either of two (that is what "samples" allows): how large that is each channel has for itself
            compareWith(name("samples-read"), got, 0, stepsOf(f, got), error);
            if (!gReal && error == nil) { // and what lies there itself, which a step of a channel with one bit says nothing of
                readOf(name("samples-own"), f, memory.contents, got);
            }
        }
    }
}

/// V3D 7.1.10 cuts the place between two pixels to 256ths, and the share of the last of the four pixels too: the one moves a number by a 256th of what the four lie apart,
/// the other by two. An Apple GPU cuts in its own way.
static NSData *filterMayBeOff(id<MTLTexture> t)
{
    id<MTLBuffer> out = [gDevice newBufferWithLength:kWide * kHigh * 16 options:MTLResourceStorageModeShared];
    if (gReal || t == nil || dispatch(@"k_contrast", @[t], @[out]) != nil) {
        return nil;
    }
    NSMutableData *apart = [floatsAsNumbers(out, kWide * kHigh * 4, 1) mutableCopy];
    double *each = apart.mutableBytes;
    for (NSUInteger i = 0; i < apart.length / sizeof(double); i++) {
        each[i] *= 3 / 256.;
    }
    return apart;
}

/// What a function gets of a texture of random bytes, by read() and between the pixels: of the formats that are mixed, and of pictures in blocks.
/// `across` x `down`: the pixels of a block of `bytes`
static void readings(NSUInteger format, NSUInteger across, NSUInteger down, NSUInteger bytes, double off, NSArray<NSString *> *asked)
{
    enum { kSide = 64 };
    NSString *const read = [NSString stringWithFormat:@"read-%lu", (unsigned long)format], *const between = [NSString stringWithFormat:@"between-%lu", (unsigned long)format];
    if (!gAsked(asked, read) && !gAsked(asked, between)) {
        return;
    }
    const BOOL turns = format >= 160 && format <= 167; // PVRTC, whose lines are said to have no bytes
    const NSUInteger row = (kSide + across - 1) / across * bytes, rows = (kSide + down - 1) / down;
    NSMutableData *some = [NSMutableData dataWithLength:row * rows];
    uint32_t seed = (uint32_t)format;
    for (NSUInteger i = 0; i < row * rows; i++) {
        seed = seed * 1103515245 + 12345;
        // of 16-bit floats and of those with a shared exponent none is too large or none at all
        ((uint8_t *)some.mutableBytes)[i] = (uint8_t)(seed >> 16) & (format == 25 || format == 65 || format == 115 ? (i % 2 == 0 ? 0xff : 0xbb) : format == 92 ? 0x7d : 0xff);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)format width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    [t replaceRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0 withBytes:some.bytes bytesPerRow:turns ? 0 : row];
    for (int mixed = 0; mixed < 2; mixed++) {
        id<MTLBuffer> out = [gDevice newBufferWithLength:kWide * kHigh * 16 options:MTLResourceStorageModeShared];
        NSError *error = t == nil ? missing(@"no texture") : dispatch(mixed ? @"k_between" : @"k_gather", @[t], @[out]);
        NSMutableData *besides = [(mixed ? filterMayBeOff(t) : nil) mutableCopy] ?: [NSMutableData data];
        if (!gReal && format >= 130 && format < 136) { // BC1 to BC3: 0.013 is what a V3D had other than an Apple GPU, and tools/functions.py allows 0.015
            besides.length = kWide * kHigh * 4 * sizeof(double);
            for (NSUInteger i = 0; i < kWide * kHigh * 4; i++) {
                ((double *)besides.mutableBytes)[i] += 0.015;
            }
        }
        compareWith(mixed ? between : read, floatsAsNumbers(out, kWide * kHigh * 4, 1), mixed ? 4 * off : off, besides.length != 0 ? besides : nil, error);
    }
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc < 2) {
            fprintf(stderr, "formats: <file> [<part of a name>...]\n");
            return 2;
        }
        gReal = getenv("V3DREAL") != NULL;
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSURL *file = [NSURL fileURLWithPath:@(argv[1])];
        gNumbers = gReal ? [NSMutableDictionary dictionary] : [[NSDictionary dictionaryWithContentsOfURL:file error:nil] mutableCopy];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:source() options:nil error:&error];
        if (gLibrary == nil || gNumbers == nil) {
            printf("formats: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no numbers of this Mac's GPU");
            return 1;
        }
        NSMutableArray<NSString *> *asked = [NSMutableArray array];
        for (int i = 2; i < argc; i++) {
            [asked addObject:@(argv[i])];
        }
        for (size_t i = 0; i < sizeof(kFormats) / sizeof(kFormats[0]); i++) @autoreleasepool {
            ordinary(&kFormats[i], asked);
            if ((kFormats[i].tried & kFilters) != 0) {
                readings(kFormats[i].format, 1, 1, kFormats[i].bytes, 0.004, asked);
            }
        }
        // those that the CPU unpacks, and those that V3D's texture unit reads itself: BC1 to BC3, ETC2, EAC and ASTC of low range (tools/soft/blocks.c)
        static const struct { NSUInteger format; uint8_t across, down, bytes; } blocks[] = {
            {140, 4, 4, 8}, {143, 4, 4, 16}, {152, 4, 4, 16}, {153, 4, 4, 16}, {160, 8, 4, 8}, {161, 8, 4, 8}, {162, 4, 4, 8}, {163, 4, 4, 8}, {164, 8, 4, 8}, {165, 8, 4, 8}, {166, 4, 4, 8},
            {167, 4, 4, 8}, {222, 4, 4, 16}, {223, 5, 4, 16}, {226, 6, 6, 16}, {230, 8, 8, 16}, {236, 12, 12, 16}, {240, 2, 1, 4}, {241, 2, 1, 4},
            {130, 4, 4, 8}, {131, 4, 4, 8}, {132, 4, 4, 16}, {133, 4, 4, 16}, {134, 4, 4, 16}, {135, 4, 4, 16}, {170, 4, 4, 8}, {172, 4, 4, 8}, {174, 4, 4, 16}, {176, 4, 4, 16},
            {178, 4, 4, 16}, {179, 4, 4, 16}, {180, 4, 4, 8}, {181, 4, 4, 8}, {182, 4, 4, 8}, {183, 4, 4, 8}, {186, 4, 4, 16}, {190, 6, 6, 16}, {200, 12, 12, 16}, {204, 4, 4, 16}, {205, 5, 4, 16},
            {206, 5, 5, 16}, {207, 6, 5, 16}, {208, 6, 6, 16}, {210, 8, 5, 16}, {211, 8, 6, 16}, {212, 8, 8, 16}, {213, 10, 5, 16}, {214, 10, 6, 16}, {215, 10, 8, 16}, {216, 10, 10, 16},
            {217, 12, 10, 16}, {218, 12, 12, 16},
        };
        for (size_t i = 0; i < sizeof(blocks) / sizeof(blocks[0]); i++) @autoreleasepool {
            readings(blocks[i].format, blocks[i].across, blocks[i].down, blocks[i].bytes, blocks[i].format < 136 ? 0 : blocks[i].format < 150 ? 0.15 : 0.004, asked); // (BC4 and BC5: an M4 counts between a block's two values in 64ths, up to 1.6 steps of 8 bits off; ours are the nearest)
        }
        if (gReal) {
            [gNumbers writeToURL:file error:&error];
            printf("formats: %lu things have this Mac's numbers\n", (unsigned long)gNumbers.count);
            return error != nil;
        }
        printf("formats: %d as this Mac's GPU has them, %d wrong, %d refused, on %s\n", gRight, gWrong, gRefused, gDevice.name.UTF8String);
        return gWrong != 0 || gRight == 0;
    }
}
