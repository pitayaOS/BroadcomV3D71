// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  borders.m
//
//  borders <folder, or - for none> [<case>...]: textures of 4 x 4 pixels looked at from two pixels before each edge to two behind it, by samplers whose border has a colour of the program's
//  own (what Apple's OpenGL sets for GL_CLAMP_TO_BORDER, by names that Metal's header does not have). Each case once in a pass and once in a kernel, and every number that comes out is compared
//  with one that is worked out here. "--list": the cases. With the device that tools/programs/pretend.m gives; tools/borders.sh runs it with our plug-in and the V3D in software, and
//  tools/visit/plan.txt has the cases for a real one. Never for this Mac's own GPU, which would be asked for something private.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <math.h>

extern id<MTLDevice> pretendDevice(void);

@interface MTLSamplerDescriptor (WhatOpenGLSets)
- (void)setBorderColorSPI:(NSUInteger)kind;
- (void)setCustomBorderColorValue_0:(uint32_t)word;
- (void)setCustomBorderColorValue_1:(uint32_t)word;
- (void)setCustomBorderColorValue_2:(uint32_t)word;
- (void)setCustomBorderColorValue_3:(uint32_t)word;
- (void)setPixelFormat:(MTLPixelFormat)format;
@end

enum { SIDE = 4, ACROSS = 16, DOWN = 16, MOST = 5 }; // pixels of a texture; of what is looked at, half a pixel each; pictures of a case
enum { kSwizzled = 1, kLinear = 2, kHeld = 4, kCompared = 8, kNobodySaid = 16, kWhite = 32 };

struct Look { MTLPixelFormat format; int how; };
static const struct Case { const char *name; struct Look looks[MOST]; } kCases[] = {
    // the orders of channels, in one pass: each sampler has to come with its own words, also where the one before had another order
    {"orders", {{MTLPixelFormatRGBA8Unorm, 0}, {MTLPixelFormatBGRA8Unorm, 0}, {MTLPixelFormatRGBA8Unorm, kSwizzled}, {MTLPixelFormatBGRA8Unorm, kSwizzled}, {MTLPixelFormatRGBA8Unorm, kLinear}}},
    {"channels", {{MTLPixelFormatR8Unorm, 0}, {MTLPixelFormatA8Unorm, 0}, {MTLPixelFormatRG8Unorm, kLinear}, {MTLPixelFormatBGR10A2Unorm, 0}, {MTLPixelFormatR8Unorm, kSwizzled}}},
    {"ranges", {{MTLPixelFormatRGBA8Snorm, kLinear}, {MTLPixelFormatRGBA16Float, kLinear}, {MTLPixelFormatRGBA16Float, kNobodySaid}, {MTLPixelFormatBGRA8Unorm_sRGB, 0}, {MTLPixelFormatBGRA8Unorm, kLinear}}},
    {"floats", {{MTLPixelFormatR32Float, kLinear}, {MTLPixelFormatRGBA32Float, kLinear}, {MTLPixelFormatRGBA32Float, kLinear | kSwizzled}, {MTLPixelFormatRGBA32Float, 0}, {MTLPixelFormatR32Float, 0}}},
    {"numbers", {{MTLPixelFormatRGBA8Uint, 0}, {MTLPixelFormatRGBA16Sint, 0}, {MTLPixelFormatRGBA32Uint, kSwizzled}, {MTLPixelFormatR32Sint, 0}, {MTLPixelFormatRGBA8Uint, kSwizzled}}},
    {"depths", {{MTLPixelFormatDepth32Float, 0}, {MTLPixelFormatDepth32Float, kCompared}, {MTLPixelFormatDepth16Unorm, kCompared | kLinear}, {MTLPixelFormatDepth16Unorm, 0}, {MTLPixelFormatDepth32Float, kCompared}}},
    {"held", {{MTLPixelFormatRGBA8Unorm, kHeld}, {MTLPixelFormatBGRA8Unorm, kHeld}, {MTLPixelFormatBGRA8Unorm, 0}, {MTLPixelFormatRGBA16Float, kHeld | kLinear}, {MTLPixelFormatR8Unorm, kHeld}}},
    // one of Metal's three colours between two of a program's own
    {"white", {{MTLPixelFormatBGRA8Unorm, 0}, {MTLPixelFormatBGRA8Unorm, kWhite}, {MTLPixelFormatBGRA8Unorm, 0}, {MTLPixelFormatR8Unorm, kWhite}, {MTLPixelFormatRGBA8Unorm, 0}}},
};
enum { kCaseCount = sizeof(kCases) / sizeof(kCases[0]) };

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static int gWrong;

enum Kind { kLight, kWholes, kSignedWholes, kDepths };
static enum Kind kindOf(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatRGBA8Uint: case MTLPixelFormatRGBA32Uint: return kWholes;
    case MTLPixelFormatRGBA16Sint: case MTLPixelFormatR32Sint: return kSignedWholes;
    case MTLPixelFormatDepth32Float: case MTLPixelFormatDepth16Unorm: return kDepths;
    default: return kLight;
    }
}

/// A format's pixel `n` in memory, and what a function has to get of it. The numbers are picked so that a V3D has them exactly, in 16-bit floats too
static NSUInteger pixel(MTLPixelFormat format, int n, uint8_t *to, double c[4])
{
    static const uint8_t bytes[4] = {0, 255, 51, 204}; // (fifths, whose 16-bit floats are near enough)
    const uint8_t b[4] = {bytes[n % 4], bytes[(n / 4 + 1) % 4], bytes[(n + n / 4 + 2) % 4], bytes[(3 * n + 1) % 4]};
    c[0] = c[1] = c[2] = 0, c[3] = 1;
    switch (format) {
    case MTLPixelFormatRGBA8Unorm: memcpy(to, b, 4); for (int k = 0; k < 4; k++) { c[k] = b[k] / 255.0; } return 4;
    case MTLPixelFormatBGRA8Unorm: memcpy(to, b, 4); c[0] = b[2] / 255.0, c[1] = b[1] / 255.0, c[2] = b[0] / 255.0, c[3] = b[3] / 255.0; return 4;
    case MTLPixelFormatBGRA8Unorm_sRGB: memcpy(to, b, 4); for (int k = 0; k < 4; k++) { const double v = b[k == 3 ? 3 : 2 - k] / 255.0; c[k] = k == 3 ? v : v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); } return 4;
    case MTLPixelFormatR8Unorm: to[0] = b[0]; c[0] = b[0] / 255.0; return 1;
    case MTLPixelFormatA8Unorm: to[0] = b[0]; c[3] = b[0] / 255.0; return 1;
    case MTLPixelFormatRG8Unorm: memcpy(to, b, 2); c[0] = b[0] / 255.0, c[1] = b[1] / 255.0; return 2;
    case MTLPixelFormatBGR10A2Unorm: {
        const uint32_t v[4] = {n % 2 ? 1023 : 0, n / 4 % 2 ? 1023 : 0, n / 2 % 2 ? 1023 : 0, (uint32_t)n % 4}, w = v[2] | v[1] << 10 | v[0] << 20 | v[3] << 30;
        memcpy(to, &w, 4); for (int k = 0; k < 4; k++) { c[k] = v[k] / (k < 3 ? 1023.0 : 3.0); } return 4;
    }
    case MTLPixelFormatRGBA8Snorm: for (int k = 0; k < 4; k++) { const int8_t s = (int8_t)((n >> k & 1 ? 1 : -1) * (n * (k + 1) % 5 == 0 ? 0 : 127)); to[k] = (uint8_t)s; c[k] = s / 127.0; } return 4;
    case MTLPixelFormatRGBA16Float: for (int k = 0; k < 4; k++) { const __fp16 h = (__fp16)((n * (k + 3) % 17 - 8) / 4.0f); memcpy(to + 2 * k, &h, 2); c[k] = h; } return 8;
    case MTLPixelFormatR32Float: case MTLPixelFormatDepth32Float: { const float f = (float)(n * 5 % 16) / 16; memcpy(to, &f, 4); c[0] = f; return 4; }
    case MTLPixelFormatDepth16Unorm: { const uint16_t h = (uint16_t)(n * 5 % 16 * 4369); memcpy(to, &h, 2); c[0] = h / 65535.0; return 2; }
    case MTLPixelFormatRGBA32Float: for (int k = 0; k < 4; k++) { const float f = (float)(n * (k + 3) % 17 - 8) / 4; memcpy(to + 4 * k, &f, 4); c[k] = f; } return 16;
    case MTLPixelFormatRGBA8Uint: for (int k = 0; k < 4; k++) { to[k] = (uint8_t)(n * 16 + k); c[k] = to[k]; } return 4;
    case MTLPixelFormatRGBA16Sint: for (int k = 0; k < 4; k++) { const int16_t s = (int16_t)(1000 * k - 100 * n); memcpy(to + 2 * k, &s, 2); c[k] = s; } return 8;
    case MTLPixelFormatRGBA32Uint: for (int k = 0; k < 4; k++) { const uint32_t w = 70000u * (uint32_t)(n + k); memcpy(to + 4 * k, &w, 4); c[k] = w; } return 16;
    case MTLPixelFormatR32Sint: { const int32_t s = -70000 * n; memcpy(to, &s, 4); c[0] = s; return 4; }
    default: printf("FAILED: a format without pixels here: %lu\n", (unsigned long)format); exit(1);
    }
}

/// The border's words, another colour for each picture of a case, and what a function has to get where the place is outside: within the format's range, 0 or 1 in a channel that it has not
static void border(MTLPixelFormat format, int turn, BOOL white, uint32_t words[4], double c[4])
{
    const enum Kind kind = kindOf(format);
    const float light[4] = {turn % 2 ? 0.25f : 1.25f, 0.5f, turn % 2 ? 0.75f : -0.25f, 0.625f};
    const uint32_t wholes[4] = {300, (uint32_t)turn, 40000, 7}, signs[4] = {(uint32_t)-40000, (uint32_t)-turn, 40000, 7};
    memcpy(words, kind == kWholes ? wholes : kind == kSignedWholes ? signs : (const uint32_t *)light, 16);
    int channels = 4;
    double least = -INFINITY, most = INFINITY;
    switch (format) {
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatA8Unorm: case MTLPixelFormatBGR10A2Unorm: least = 0, most = 1; break;
    case MTLPixelFormatR8Unorm: case MTLPixelFormatDepth16Unorm: channels = 1, least = 0, most = 1; break;
    case MTLPixelFormatRG8Unorm: channels = 2, least = 0, most = 1; break;
    case MTLPixelFormatRGBA8Snorm: least = -1, most = 1; break;
    case MTLPixelFormatRGBA8Uint: least = 0, most = 255; break;
    case MTLPixelFormatRGBA16Sint: least = -32768, most = 32767; break;
    case MTLPixelFormatR32Float: case MTLPixelFormatDepth32Float: case MTLPixelFormatR32Sint: channels = 1; break;
    default: break;
    }
    for (int k = 0; k < 4; k++) {
        const double v = white ? 1 : kind == kWholes ? wholes[k] : kind == kSignedWholes ? (int32_t)signs[k] : light[k];
        c[k] = k < channels ? fmin(fmax(v, least), most) : k == 3 ? 1 : 0;
    }
    if (format == MTLPixelFormatA8Unorm) {
        c[0] = c[1] = c[2] = 0;
    }
}

static const float kReference = 0.45f;

/// What a function has to get at a place that is counted in the texture's pixels
static void wanted(const struct Look *look, int turn, double x, double y, double out[4])
{
    const BOOL linear = (look->how & kLinear) != 0, compared = (look->how & kCompared) != 0;
    uint32_t words[4];
    double beside[4], sum[4] = {0};
    border(look->format, turn, (look->how & kWhite) != 0, words, beside);
    const double fx = linear ? x - 0.5 : x, fy = linear ? y - 0.5 : y;
    for (int n = 0; n < (linear ? 4 : 1); n++) {
        const int i = (int)floor(fx) + (n & 1), j = (int)floor(fy) + (n >> 1);
        const double part = !linear ? 1 : (n & 1 ? fx - floor(fx) : 1 - fx + floor(fx)) * (n >> 1 ? fy - floor(fy) : 1 - fy + floor(fy));
        double c[4];
        uint8_t raw[16];
        memcpy(c, beside, sizeof(c));
        if (i >= 0 && i < SIDE && j >= 0 && j < SIDE) {
            pixel(look->format, i + SIDE * j, raw, c);
        }
        if (compared) {
            c[0] = kReference <= c[0];
        }
        for (int k = 0; k < 4; k++) {
            sum[k] += part * c[k];
        }
    }
    memcpy(out, sum, sizeof(sum));
    if (kindOf(look->format) == kDepths) { // one number, which the function hands on so
        out[1] = 0, out[2] = 0, out[3] = 1;
    } else if ((look->how & kSwizzled) != 0) {
        out[0] = sum[2], out[1] = 1, out[2] = sum[0], out[3] = sum[3];
    }
}

static id<MTLTexture> textureOf(const struct Look *look)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:look->format width:SIDE height:SIDE mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    uint8_t bytes[16 * SIDE * SIDE];
    NSUInteger each = 0;
    double c[4];
    for (int n = 0; n < SIDE * SIDE; n++) {
        uint8_t raw[16];
        each = pixel(look->format, n, raw, c);
        memcpy(bytes + each * (NSUInteger)n, raw, each);
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0 withBytes:bytes bytesPerRow:each * SIDE];
    if ((look->how & kSwizzled) != 0) {
        t = [t newTextureViewWithPixelFormat:look->format textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 1)
                                     swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleBlue, MTLTextureSwizzleOne, MTLTextureSwizzleRed, MTLTextureSwizzleAlpha)];
    }
    return t;
}

static id<MTLSamplerState> samplerOf(const struct Look *look, int turn)
{
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeClampToBorderColor;
    s.minFilter = s.magFilter = (look->how & kLinear) != 0 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    s.compareFunction = (look->how & kCompared) != 0 ? MTLCompareFunctionLessEqual : MTLCompareFunctionNever;
    s.supportArgumentBuffers = YES;
    uint32_t words[4];
    double c[4];
    border(look->format, turn, NO, words, c);
    if ((look->how & kWhite) != 0) {
        s.borderColor = MTLSamplerBorderColorOpaqueWhite;
    } else {
        [s setBorderColorSPI:3];
        [s setCustomBorderColorValue_0:words[0]];
        [s setCustomBorderColorValue_1:words[1]];
        [s setCustomBorderColorValue_2:words[2]];
        [s setCustomBorderColorValue_3:words[3]];
        if ((look->how & kNobodySaid) == 0) {
            [s setPixelFormat:look->format];
        }
    }
    return [gDevice newSamplerStateWithDescriptor:s];
}

static NSString *functionOf(const struct Look *look)
{
    const enum Kind kind = kindOf(look->format);
    return (look->how & kCompared) != 0 ? @"compared" : kind == kDepths ? @"deep" : kind == kWholes ? @"wholes" : kind == kSignedWholes ? @"signs" : (look->how & kHeld) != 0 ? @"held" : @"light";
}

static void compare(const char *name, const char *by, const struct Case *c, const float *got)
{
    for (int k = 0; k < MOST; k++) {
        int wrong = 0;
        char first[200] = "";
        for (int j = 0; j < DOWN; j++) {
            for (int i = 0; i < ACROSS; i++) {
                double want[4];
                wanted(&c->looks[k], k, (i + 0.5) / 2 - 2, (j + 0.5) / 2 - 2, want);
                const float *g = got + 4 * ((k * DOWN + j) * ACROSS + i);
                BOOL bad = NO;
                for (int n = 0; n < 4; n++) {
                    bad |= !(fabs(g[n] - want[n]) <= fmax(0.002, fabs(want[n]) * 1e-6)); // (a V3D's mix of 8 bits is of 16)
                }
                if (bad && wrong++ == 0) {
                    snprintf(first, sizeof(first), "%d, %d is %g %g %g %g, not %g %g %g %g", i, j, g[0], g[1], g[2], g[3], want[0], want[1], want[2], want[3]);
                }
            }
        }
        if (wrong != 0) {
            printf("%s: FAILED: by a %s, picture %d of format %lu: %d of %d places are wrong, the first %s\n", name, by, k, (unsigned long)c->looks[k].format, wrong, ACROSS * DOWN, first);
            gWrong++;
        }
    }
}

static void ended(id<MTLCommandBuffer> buffer, const char *name)
{
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        printf("%s: FAILED: %s\n", name, buffer.error.localizedDescription.UTF8String);
        gWrong++;
    }
}

static void run(const struct Case *c, const char *folder)
{
    NSError *error = nil;
    id<MTLTexture> textures[MOST];
    id<MTLSamplerState> samplers[MOST];
    id<MTLBuffer> holds[MOST], out = [gDevice newBufferWithLength:ACROSS * DOWN * MOST * 16 options:MTLResourceStorageModeShared];
    for (int k = 0; k < MOST; k++) {
        textures[k] = textureOf(&c->looks[k]);
        samplers[k] = samplerOf(&c->looks[k], k);
        holds[k] = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
        *(uint64_t *)holds[k].contents = samplers[k].gpuResourceID._impl;
        if (textures[k] == nil || samplers[k] == nil) {
            printf("%s: FAILED: no texture or no sampler for picture %d\n", c->name, k);
            gWrong++;
            return;
        }
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:ACROSS height:DOWN * MOST mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModeShared;
    id<MTLTexture> drawn = [gDevice newTextureWithDescriptor:t];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawn;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> draws = [buffer renderCommandEncoderWithDescriptor:pass];
    for (int k = 0; k < MOST; k++) {
        NSString *name = functionOf(&c->looks[k]);
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"all"];
        d.fragmentFunction = [gLibrary newFunctionWithName:[@"f_" stringByAppendingString:name]];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> p = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        const uint32_t top = (uint32_t)(k * DOWN);
        [draws setRenderPipelineState:p];
        [draws setScissorRect:(MTLScissorRect){0, top, ACROSS, DOWN}];
        [draws setFragmentTexture:textures[k] atIndex:0];
        [draws setFragmentSamplerState:samplers[k] atIndex:0];
        [draws setFragmentBytes:&top length:4 atIndex:1];
        [draws setFragmentBuffer:holds[k] offset:0 atIndex:2];
        [draws drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    [draws endEncoding];
    ended(buffer, c->name);
    NSMutableData *got = [NSMutableData dataWithLength:out.length];
    [drawn getBytes:got.mutableBytes bytesPerRow:ACROSS * 16 fromRegion:MTLRegionMake2D(0, 0, ACROSS, DOWN * MOST) mipmapLevel:0];
    compare(c->name, "pass", c, got.bytes);
    buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> kernels = [buffer computeCommandEncoder];
    for (int k = 0; k < MOST; k++) {
        id<MTLComputePipelineState> p = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:[@"k_" stringByAppendingString:functionOf(&c->looks[k])]] error:&error];
        [kernels setComputePipelineState:p];
        [kernels setTexture:textures[k] atIndex:0];
        [kernels setSamplerState:samplers[k] atIndex:0];
        [kernels setBuffer:out offset:(NSUInteger)k * ACROSS * DOWN * 16 atIndex:1];
        [kernels setBuffer:holds[k] offset:0 atIndex:2];
        [kernels dispatchThreads:MTLSizeMake(ACROSS, DOWN, 1) threadsPerThreadgroup:MTLSizeMake(ACROSS, 1, 1)];
    }
    [kernels endEncoding];
    ended(buffer, c->name);
    compare(c->name, "kernel", c, out.contents);
    if (strcmp(folder, "-") != 0) {
        [got appendBytes:out.contents length:out.length];
        [got writeToFile:[NSString stringWithFormat:@"%s/%s.raw", folder, c->name] atomically:NO];
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2 || strcmp(argv[1], "--list") == 0) {
            for (int k = 0; k < kCaseCount; k++) {
                puts(kCases[k].name);
            }
            return argc < 2;
        }
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        printf("on %s\n", gDevice.name.UTF8String);
        // (a place is counted in the texture's pixels, times 1/4: a binary fraction, of which nothing is lost)
        NSMutableString *source = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\nstruct Held { sampler s [[id(0)]]; };\n"
            "vertex float4 all(uint i [[vertex_id]]) { return float4(i & 1 ? 3 : -1, i & 2 ? 3 : -1, 0, 1); }\n"
            "static float2 at(float2 p) { return (p / 2 - 2) / 4; }\n"];
        const struct { const char *name, *texture, *value; } kinds[] = {
            {"light", "texture2d<float>", "t.sample(s, u, level(0))"}, {"held", "texture2d<float>", "t.sample(h.s, u, level(0))"}, {"wholes", "texture2d<uint>", "float4(t.sample(s, u, level(0)))"},
            {"signs", "texture2d<int>", "float4(t.sample(s, u, level(0)))"}, {"deep", "depth2d<float>", "float4(t.sample(s, u, level(0)), 0, 0, 1)"},
            {"compared", "depth2d<float>", "float4(t.sample_compare(s, u, 0.45f, level(0)), 0, 0, 1)"},
        };
        for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
            [source appendFormat:@"fragment float4 f_%s(float4 p [[position]], %s t [[texture(0)]], sampler s [[sampler(0)]], constant uint &top [[buffer(1)]], constant Held &h [[buffer(2)]])\n"
                                  "{ const float2 u = at(p.xy - float2(0, top)); return %s; }\n"
                                  "kernel void k_%s(uint2 p [[thread_position_in_grid]], %s t [[texture(0)]], sampler s [[sampler(0)]], device float4 *out [[buffer(1)]], constant Held &h [[buffer(2)]])\n"
                                  "{ const float2 u = at(float2(p) + 0.5f); out[p.x + %d * p.y] = %s; }\n",
                                 kinds[k].name, kinds[k].texture, kinds[k].value, kinds[k].name, kinds[k].texture, ACROSS, kinds[k].value];
        }
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:source options:nil error:&error];
        if (gLibrary == nil) {
            printf("borders: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        int cases = 0;
        for (int k = 0; k < kCaseCount; k++) {
            BOOL asked = argc == 2;
            for (int i = 2; i < argc; i++) {
                asked |= strcmp(argv[i], kCases[k].name) == 0;
            }
            if (asked) {
                run(&kCases[k], argv[1]);
                cases++;
            }
        }
        printf("borders: %d cases, %d wrong\n", cases, gWrong);
        return gWrong != 0 || cases == 0;
    }
}
