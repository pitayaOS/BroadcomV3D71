// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fours.m
//
//  fours <folder, or - for none> [<case>...]: passes of four samples a pixel (and lines, also of one), read again sample by sample, and every sample's colour, depth and stencil against what is worked out here. The rule
//  for which samples a triangle covers is written down here a second time, from the places in Mesa's v3d_get_sample_position(), so that neither the driver nor tools/soft/softgpu.c is its own
//  judge. "--list": the cases. With the device that tools/programs/pretend.m gives: tools/fours.sh runs it with our plug-in and the V3D in software, tools/visit/plan.txt has the cases for a real one.
//  The cases called wide are larger than 4096 pixels a side, which the driver refuses without V3DWIDEFOUR=1; "refused" is that it does.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <math.h>

extern id<MTLDevice> pretendDevice(void);

/// Along x and down, in 64ths of a pixel
static const int kPlaces[4][2] = {{24, 8}, {56, 24}, {8, 40}, {40, 56}}, kMiddle[2] = {32, 32};

struct Corner { float x, y, z, w, colour[4]; }; // in pixels
enum How { kFlat, kSmooth, kEach, kCentroid, kMask, kAlpha, kDeep, kKinds };
static NSString *const kFunctions[kKinds] = {@"f_flat", @"f_smooth", @"f_each", @"f_centroid", @"f_mask", @"f_alpha", @"f_deep"};
enum { MOST = 8 };

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static int gWrong;
static const char *gName;
static NSMutableData *gGot; // what goes to the folder

/// What the pictures have to be, four samples for each pixel
struct Model { int width, height; float (*colour)[4]; float *depth; uint8_t *stencil; uint8_t *unsure; };

static struct Model modelOf(int width, int height, const float clear[4])
{
    const size_t count = 4ul * (size_t)width * (size_t)height;
    struct Model m = {width, height, calloc(count, 16), calloc(count, 4), calloc(count, 1), calloc(count, 1)};
    for (size_t k = 0; k < count; k++) {
        memcpy(m.colour[k], clear, 16);
        m.depth[k] = 1;
    }
    return m;
}

static void letGo(struct Model *m)
{
    free(m->colour), free(m->depth), free(m->stencil), free(m->unsure);
}

/// One triangle: the samples within its sides, those on an upper or a left side too, that are not deeper than what is there
static void modelTriangle(struct Model *m, const struct Corner c[3], enum How how, BOOL tests)
{
    double x[3], y[3];
    for (int k = 0; k < 3; k++) {
        x[k] = rint(64.0 * c[k].x), y[k] = rint(64.0 * c[k].y); // (the GPU counts corners in 64ths)
    }
    const double all = (x[1] - x[0]) * (y[2] - y[0]) - (y[1] - y[0]) * (x[2] - x[0]);
    if (all == 0) {
        return;
    }
    const int turn = all < 0 ? -1 : 1;
    const int left = (int)fmax(0, floor(fmin(fmin(x[0], x[1]), x[2]) / 64)), right = (int)fmin(m->width - 1, ceil(fmax(fmax(x[0], x[1]), x[2]) / 64));
    const int top = (int)fmax(0, floor(fmin(fmin(y[0], y[1]), y[2]) / 64)), bottom = (int)fmin(m->height - 1, ceil(fmax(fmax(y[0], y[1]), y[2]) / 64));
    for (int py = top; py <= bottom; py++) {
        for (int px = left; px <= right; px++) {
            int covered = 0;
            for (int s = 0; s < 4; s++) {
                const double qx = 64.0 * px + kPlaces[s][0], qy = 64.0 * py + kPlaces[s][1];
                BOOL in = YES;
                for (int k = 0; k < 3; k++) {
                    const int a = turn > 0 ? k : 2 - k, b = turn > 0 ? (k + 1) % 3 : (4 - k) % 3; // the sides, clockwise on the screen
                    const double dx = x[b] - x[a], dy = y[b] - y[a], v = dx * (qy - y[a]) - dy * (qx - x[a]);
                    in &= v > 0 || (v == 0 && (dy < 0 || (dy == 0 && dx > 0)));
                }
                covered |= in ? 1 << s : 0;
            }
            if (covered == 0) {
                continue;
            }
            const BOOL opposite = (covered & 9) == 9 || (covered & 6) == 6;
            const int *centroid = opposite ? kMiddle : kPlaces[covered & 1 ? 0 : covered & 4 ? 2 : covered & 2 ? 1 : 3];
            for (int s = 0; s < 4; s++) {
                if ((covered >> s & 1) == 0) {
                    continue;
                }
                double z = 0, value[4] = {0, 0, 0, 0};
                for (int pass = 0; pass < 2; pass++) { // the depth at the sample; the colour where the function takes it
                    const int *at = pass == 0 || how == kEach ? kPlaces[s] : how == kCentroid ? centroid : kMiddle;
                    const double qx = 64.0 * px + at[0], qy = 64.0 * py + at[1];
                    double share[3], sum = 0;
                    for (int k = 0; k < 3; k++) {
                        const int a = (k + 1) % 3, b = (k + 2) % 3;
                        share[k] = ((x[b] - x[a]) * (qy - y[a]) - (y[b] - y[a]) * (qx - x[a])) / all;
                        z += pass == 0 ? share[k] * c[k].z : 0;
                        sum += share[k] / c[k].w;
                    }
                    for (int k = 0; k < 3 && pass == 1; k++) {
                        for (int n = 0; n < 4; n++) {
                            value[n] += share[k] / c[k].w / sum * c[k].colour[n];
                        }
                    }
                }
                const size_t spot = 4ul * ((size_t)py * (size_t)m->width + (size_t)px) + (size_t)s;
                if (how == kFlat || how == kMask || how == kAlpha || how == kDeep) {
                    for (int n = 0; n < 4; n++) {
                        value[n] = c[0].colour[n];
                    }
                }
                if (how == kEach) {
                    value[3] = s / 3.0;
                }
                if (how == kMask) { // the samples 0 and 2 alone; and how many of the pixel's the function was told of
                    if (s % 2 != 0) {
                        continue;
                    }
                    value[3] = __builtin_popcount((unsigned)covered) / 4.0;
                }
                if (how == kDeep) {
                    z = c[0].colour[3];
                }
                if (tests) {
                    m->unsure[spot] |= fabs(z - m->depth[spot]) < 1e-6 && z != m->depth[spot];
                    if (z >= m->depth[spot]) {
                        continue;
                    }
                    m->depth[spot] = (float)z;
                }
                m->stencil[spot]++;
                for (int n = 0; n < 4; n++) {
                    m->colour[spot][n] = (float)value[n];
                }
            }
        }
    }
}

/// The attachments of a scene: colours of four samples in formats that decide how large the tiles are, one picture for the mean of the first, a depth and a stencil
struct Scene {
    int width, height, colours;
    MTLPixelFormat formats[MOST];
    BOOL deep;
    id<MTLTexture> colour[MOST], mean, depth, stencil;
};

static id<MTLTexture> pictureOf(const struct Scene *s, MTLPixelFormat format, NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:(NSUInteger)s->width height:(NSUInteger)s->height mipmapped:NO];
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.sampleCount = samples;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = samples > 1 ? MTLStorageModePrivate : MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d];
}

static BOOL make(struct Scene *s)
{
    BOOL good = YES;
    for (int k = 0; k < s->colours; k++) {
        s->colour[k] = pictureOf(s, s->formats[k], 4);
        good &= s->colour[k] != nil;
    }
    s->mean = pictureOf(s, s->formats[0], 1);
    if (s->deep) {
        s->depth = pictureOf(s, MTLPixelFormatDepth32Float, 4);
        s->stencil = pictureOf(s, MTLPixelFormatStencil8, 4);
        good &= s->depth != nil && s->stencil != nil;
    }
    if (!good || s->mean == nil) {
        printf("%s: FAILED: no texture of %d x %d pixels of four samples\n", gName, s->width, s->height);
        gWrong++;
        return NO;
    }
    return YES;
}

static BOOL ended(id<MTLCommandBuffer> buffer)
{
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        printf("%s: FAILED: %s\n", gName, buffer.error.localizedDescription.UTF8String);
        gWrong++;
        return NO;
    }
    return YES;
}

/// One pass. `parts`: what is drawn, triangles that follow each other, each part with its function
struct Part { enum How how; int first, count; };
static BOOL drawPass(const struct Scene *s, const struct Corner *corners, int cornerCount, const struct Part *parts, int partCount, const float clear[4], BOOL loads)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    for (int k = 0; k < s->colours; k++) {
        MTLRenderPassColorAttachmentDescriptor *c = pass.colorAttachments[k];
        c.texture = s->colour[k];
        c.loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
        c.clearColor = MTLClearColorMake(clear[0], clear[1], clear[2], clear[3]);
        c.storeAction = k == 0 ? MTLStoreActionStoreAndMultisampleResolve : MTLStoreActionStore;
        c.resolveTexture = k == 0 ? s->mean : nil;
    }
    if (s->deep) {
        pass.depthAttachment.texture = s->depth;
        pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
        pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1;
        pass.stencilAttachment.texture = s->stencil;
    }
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    if (e == nil) {
        printf("%s: FAILED: no pass\n", gName);
        gWrong++;
        return NO;
    }
    if (s->deep) {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionLess;
        d.depthWriteEnabled = YES;
        d.frontFaceStencil.depthStencilPassOperation = d.backFaceStencil.depthStencilPassOperation = MTLStencilOperationIncrementClamp;
        [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:d]];
    }
    const float size[2] = {(float)s->width, (float)s->height};
    [e setVertexBuffer:[gDevice newBufferWithBytes:corners length:(NSUInteger)cornerCount * sizeof(*corners) options:0] offset:0 atIndex:0];
    [e setVertexBytes:size length:sizeof(size) atIndex:1];
    for (int k = 0; k < partCount; k++) {
        NSError *error = nil;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"v"];
        d.fragmentFunction = [gLibrary newFunctionWithName:kFunctions[parts[k].how]];
        d.rasterSampleCount = 4;
        d.alphaToCoverageEnabled = parts[k].how == kAlpha;
        for (int n = 0; n < s->colours; n++) {
            d.colorAttachments[n].pixelFormat = s->formats[n];
        }
        if (s->deep) {
            d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
            d.stencilAttachmentPixelFormat = MTLPixelFormatStencil8;
        }
        id<MTLRenderPipelineState> p = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (p == nil) {
            printf("%s: FAILED: %s\n", gName, error.localizedDescription.UTF8String);
            gWrong++;
            [e endEncoding];
            return NO;
        }
        [e setRenderPipelineState:p];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:(NSUInteger)parts[k].first vertexCount:(NSUInteger)parts[k].count];
    }
    [e endEncoding];
    return ended(buffer);
}

/// Every sample of a texture of four, by a kernel
static NSData *samplesOf(id<MTLTexture> t, NSString *kernel, NSUInteger each)
{
    NSError *error = nil;
    id<MTLComputePipelineState> p = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:kernel] error:&error];
    id<MTLBuffer> out = [gDevice newBufferWithLength:t.width * t.height * 4 * each options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    const uint32_t width = (uint32_t)t.width;
    [e setComputePipelineState:p];
    [e setTexture:t atIndex:0];
    [e setBuffer:out offset:0 atIndex:0];
    [e setBytes:&width length:4 atIndex:1];
    [e dispatchThreads:MTLSizeMake(t.width, t.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    if (!ended(buffer)) {
        return nil;
    }
    [gGot appendBytes:out.contents length:out.length];
    return [NSData dataWithBytes:out.contents length:out.length];
}

static void told(const char *what, int wrong, long of, NSString *first)
{
    if (wrong != 0) {
        printf("%s: FAILED: %s: %d of %ld are wrong, the first %s\n", gName, what, wrong, of, first.UTF8String);
        gWrong++;
    }
}

/// The colours of the first attachment, their mean, the depths and the stencils. `step`: how far a number may be from the right one
static void compare(const struct Scene *s, const struct Model *m, double step)
{
    const long count = 4l * s->width * s->height;
    NSData *colours = samplesOf(s->colour[0], @"samples", 16);
    const float *c = colours.bytes;
    int wrong = 0;
    NSString *first = nil;
    for (long k = 0; k < count && c != NULL; k++) {
        BOOL bad = NO;
        for (int n = 0; n < 4; n++) {
            bad |= !(fabs(c[4 * k + n] - m->colour[k][n]) <= step);
        }
        if (bad && !m->unsure[k] && wrong++ == 0) {
            first = [NSString stringWithFormat:@"sample %ld of pixel %ld, %ld: %g %g %g %g, not %g %g %g %g", k % 4, k / 4 % s->width, k / 4 / s->width, c[4 * k], c[4 * k + 1], c[4 * k + 2],
                                               c[4 * k + 3], m->colour[k][0], m->colour[k][1], m->colour[k][2], m->colour[k][3]];
        }
    }
    told("colours", wrong, count, first);
    // the mean, which the GPU makes in the tile; half a step of 8 bits more than each sample's own error
    if (s->formats[0] == MTLPixelFormatRGBA8Unorm || s->formats[0] == MTLPixelFormatRGBA16Float || s->formats[0] == MTLPixelFormatRGBA32Float) {
        const NSUInteger each = s->formats[0] == MTLPixelFormatRGBA8Unorm ? 4 : s->formats[0] == MTLPixelFormatRGBA16Float ? 8 : 16;
        NSMutableData *mean = [NSMutableData dataWithLength:(NSUInteger)(s->width * s->height) * each];
        [s->mean getBytes:mean.mutableBytes bytesPerRow:(NSUInteger)s->width * each fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)s->width, (NSUInteger)s->height) mipmapLevel:0];
        [gGot appendData:mean];
        wrong = 0;
        for (long k = 0; k < count / 4; k++) {
            BOOL bad = NO, unsure = NO;
            double got[4], want[4];
            for (int n = 0; n < 4; n++) {
                const long at = 4 * k + n;
                got[n] = each == 4 ? ((const uint8_t *)mean.bytes)[at] / 255.0 : each == 8 ? ((const __fp16 *)mean.bytes)[at] : ((const float *)mean.bytes)[at];
                want[n] = 0;
                for (int q = 0; q < 4; q++) {
                    want[n] += m->colour[4 * k + q][n] / 4.0;
                    unsure |= m->unsure[4 * k + q];
                }
                bad |= !(fabs(got[n] - want[n]) <= step + (each == 4 ? 1 / 255.0 : 0.001));
            }
            if (bad && !unsure && wrong++ == 0) {
                first = [NSString stringWithFormat:@"pixel %ld, %ld: %g %g %g %g, not %g %g %g %g", k % s->width, k / s->width, got[0], got[1], got[2], got[3], want[0], want[1], want[2], want[3]];
            }
        }
        told("means of four", wrong, count / 4, first);
    }
    if (!s->deep) {
        return;
    }
    const float *z = samplesOf(s->depth, @"depths", 4).bytes;
    wrong = 0;
    for (long k = 0; k < count && z != NULL; k++) {
        if (!m->unsure[k] && !(fabsf(z[k] - m->depth[k]) <= 1e-6f) && wrong++ == 0) {
            first = [NSString stringWithFormat:@"sample %ld of pixel %ld, %ld: %g, not %g", k % 4, k / 4 % s->width, k / 4 / s->width, z[k], m->depth[k]];
        }
    }
    told("depths", wrong, count, first);
    const uint32_t *stencil = samplesOf(s->stencil, @"stencils", 4).bytes;
    wrong = 0;
    for (long k = 0; k < count && stencil != NULL; k++) {
        if (!m->unsure[k] && stencil[k] != m->stencil[k] && wrong++ == 0) {
            first = [NSString stringWithFormat:@"sample %ld of pixel %ld, %ld: %u, not %u", k % 4, k / 4 % s->width, k / 4 / s->width, stencil[k], m->stencil[k]];
        }
    }
    told("stencils", wrong, count, first);
}

static uint32_t gNoise;
static uint32_t noise(uint32_t below)
{
    gNoise = gNoise * 1664525 + 1013904223;
    return (gNoise >> 8) % below;
}

/// Triangles of any shape, their corners in 64ths of a pixel, some just on a sample's place or on a pixel's edge; flat ones have one depth
static void triangles(struct Corner *c, int count, int width, int height, int across, BOOL perspective)
{
    for (int k = 0; k < count; k++) {
        const int x = (int)noise((uint32_t)width), y = (int)noise((uint32_t)height);
        const float z = 0.1f + (float)noise(1000) / 1250;
        float colour[4] = {(float)noise(256) / 255, (float)noise(256) / 255, (float)noise(256) / 255, (float)noise(256) / 255};
        for (int n = 0; n < 3; n++) {
            struct Corner *to = &c[3 * k + n];
            to->x = (float)x + (float)((int)noise((uint32_t)(128 * across)) - 64 * across) / 64;
            to->y = (float)y + (float)((int)noise((uint32_t)(128 * across)) - 64 * across) / 64;
            if (noise(3) == 0) {
                const int s = (int)noise(4);
                to->x = floorf(to->x) + (float)kPlaces[s][0] / 64, to->y = floorf(to->y) + (float)kPlaces[s][1] / 64;
            }
            to->z = k % 3 == 0 ? z : z + (float)noise(100) / 1000;
            to->w = perspective ? 0.5f + (float)noise(6) / 4 : 1;
            for (int q = 0; q < 4; q++) {
                to->colour[q] = perspective ? (float)noise(256) / 255 : colour[q];
            }
        }
    }
}

static const float kClear[4] = {51 / 255.0f, 102 / 255.0f, 0, 1};

/// Two passes, the second on what the first has stored, and how all samples have to be
static void twoPasses(struct Scene *s, enum How how, int count, int across, uint32_t seed, double step)
{
    if (!make(s)) {
        return;
    }
    gNoise = seed;
    struct Corner *c = calloc((size_t)(6 * count), sizeof(*c));
    triangles(c, 2 * count, s->width, s->height, across, how == kSmooth || how == kEach || how == kCentroid);
    struct Model m = modelOf(s->width, s->height, kClear);
    for (int pass = 0; pass < 2; pass++) {
        const struct Part part = {how, 3 * count * pass, 3 * count};
        for (int k = 0; k < count; k++) {
            modelTriangle(&m, &c[3 * (count * pass + k)], how, s->deep);
        }
        if (!drawPass(s, c, 6 * count, &part, 1, kClear, pass != 0)) {
            break;
        }
    }
    compare(s, &m, step);
    letGo(&m);
    free(c);
}

/// The same scene with other colours beside it, which make the tiles smaller, from 32 x 32 pixels through 32 x 16, 16 x 16 and 16 x 8 to 8 x 8: the same bytes
static void tiles(void)
{
    const struct { int colours; MTLPixelFormat others; } kinds[] = {{1, MTLPixelFormatRGBA8Unorm}, {2, MTLPixelFormatRGBA8Unorm}, {2, MTLPixelFormatRGBA16Float}, {4, MTLPixelFormatRGBA16Float}, {4, MTLPixelFormatRGBA32Float}, {8, MTLPixelFormatRGBA32Float}};
    NSData *before = nil;
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        struct Scene s = {.width = 100, .height = 75, .colours = kinds[k].colours, .deep = YES, .formats = {MTLPixelFormatRGBA8Unorm}};
        for (int n = 1; n < s.colours; n++) {
            s.formats[n] = kinds[k].others;
        }
        const NSUInteger at = gGot.length;
        twoPasses(&s, kFlat, 40, 30, 7, 0.001);
        NSData *now = [gGot subdataWithRange:NSMakeRange(at, gGot.length - at)];
        if (now.length == 0 || (before != nil && ![before isEqual:now])) {
            printf("%s: FAILED: other bytes with %d colours of format %lu\n", gName, kinds[k].colours, (unsigned long)kinds[k].others);
            gWrong++;
        }
        before = now;
    }
}

static void one(int width, int height, BOOL deep, MTLPixelFormat format, enum How how, int count, int across, double step)
{
    struct Scene s = {.width = width, .height = height, .colours = 1, .deep = deep, .formats = {format}};
    twoPasses(&s, how, count, across, (uint32_t)(width * 3 + height + (int)how), step);
}

/// The mean in other formats, against the samples as a function reads them: of sRGB as light. `step`: a step of the format, or for floats a share
static void means(void)
{
    static const struct { MTLPixelFormat format; double step; } kinds[] = {
        {MTLPixelFormatBGRA8Unorm, 1.01 / 255}, {MTLPixelFormatBGRA8Unorm_sRGB, 0.01}, {MTLPixelFormatRGB10A2Unorm, 1.01 / 3}, {MTLPixelFormatRG8Unorm, 1.01 / 255}, {MTLPixelFormatR8Unorm, 1.01 / 255},
        {MTLPixelFormatRGBA8Snorm, 1.01 / 127}, {MTLPixelFormatRGBA16Unorm, 1.01 / 65535}, {MTLPixelFormatRG16Float, 0.001}, {MTLPixelFormatRG11B10Float, 0.02},
    };
    for (size_t f = 0; f < sizeof(kinds) / sizeof(kinds[0]); f++) {
        struct Scene s = {.width = 40, .height = 30, .colours = 1, .formats = {kinds[f].format}};
        if (!make(&s)) {
            continue;
        }
        gNoise = 11;
        struct Corner c[90];
        triangles(c, 30, s.width, s.height, 16, NO);
        const struct Part part = {kFlat, 0, 90};
        if (!drawPass(&s, c, 90, &part, 1, kClear, NO)) {
            continue;
        }
        NSData *four = samplesOf(s.colour[0], @"samples", 16), *mean = samplesOf(s.mean, @"pixels", 4); // (a pixel's four numbers)
        const float *a = four.bytes, *b = mean.bytes;
        int wrong = 0, mixed = 0;
        NSString *first = nil;
        for (int k = 0; k < s.width * s.height && a != NULL && b != NULL; k++) {
            BOOL bad = NO, other = NO;
            for (int n = 0; n < 4; n++) {
                double sum = 0;
                for (int q = 0; q < 4; q++) {
                    sum += a[16 * k + 4 * q + n] / 4.0;
                    other |= a[16 * k + 4 * q + n] != a[16 * k + n];
                }
                const double off = kinds[f].format == MTLPixelFormatRGB10A2Unorm && n < 3 ? 1.01 / 1023 : kinds[f].step;
                if (fabs(b[4 * k + n] - sum) > off && !bad) {
                    bad = YES;
                    first = first ?: [NSString stringWithFormat:@"pixel %d, %d, number %d: %g, not %g", k % s.width, k / s.width, n, b[4 * k + n], sum];
                }
            }
            wrong += bad, mixed += other;
        }
        told([NSString stringWithFormat:@"means in the format %lu", (unsigned long)kinds[f].format].UTF8String, wrong, s.width * s.height, first);
        if (mixed < 100) {
            printf("%s: FAILED: only %d pixels of the format %lu have several colours\n", gName, mixed, (unsigned long)kinds[f].format);
            gWrong++;
        }
    }
}

/// How many samples an alpha covers. Which ones is the GPU's own choice, and where one more begins: so far from there, and by the mean
static void alphas(void)
{
    struct Scene s = {.width = 50, .height = 16, .colours = 1, .formats = {MTLPixelFormatRGBA8Unorm}};
    if (!make(&s)) {
        return;
    }
    static const float alphas[5] = {0, 0.25f, 0.48f, 0.73f, 1}, black[4] = {0, 0, 0, 0};
    struct Corner c[15];
    for (int k = 0; k < 15; k++) {
        c[k] = (struct Corner){(float)(10 * (k / 3) + (k % 3 == 1 ? 20 : 0)), k % 3 == 2 ? 32 : 0, 0, 1, {1, 1, 1, alphas[k / 3]}};
    }
    for (int k = 4; k >= 0; k--) { // (a pass each, as they reach over each other)
        const struct Part part = {kAlpha, 3 * k, 3};
        if (!drawPass(&s, c, 15, &part, 1, black, NO)) {
            return;
        }
        const float *got = samplesOf(s.colour[0], @"samples", 16).bytes;
        int covered = 0;
        for (int q = 0; q < 4 && got != NULL; q++) {
            covered += got[4 * (4 * (2 * s.width + 10 * k + 3) + q)] > 0.5f;
        }
        if (covered != k) {
            printf("%s: FAILED: an alpha of %g covers %d samples, not %d\n", gName, (double)alphas[k], covered, k);
            gWrong++;
        }
    }
}

/// Lines from the middle of a pixel to that of another, and strips of them. Of one sample: a pixel for each step along the longer way, in the row or column that the line is nearest to, without
/// the last one, which the next line of a strip begins with. Of four: the samples within a rectangle one pixel wide, whose ends are square to the line
static void lines(NSUInteger samples)
{
    enum { kLines = 40, kSide = 64 };
    struct Scene s = {.width = kSide, .height = kSide, .colours = 1, .formats = {MTLPixelFormatRGBA8Unorm}};
    if (!make(&s)) {
        return;
    }
    gNoise = 5 + (uint32_t)samples;
    struct Corner c[2 * kLines];
    for (int k = 0; k < 2 * kLines; k++) {
        c[k] = (struct Corner){(float)noise(kSide) + 0.5f, (float)noise(kSide) + 0.5f, 0, 1, {(float)(k + 1) / 100, 1, 0, 1}};
        if (k % 16 == 1) { c[k].x = c[k - 1].x; }          // straight down or up
        if (k % 16 == 3) { c[k].y = c[k - 1].y; }          // straight across
        if (k % 16 == 5) { c[k].x = c[k - 1].x + (c[k].y - c[k - 1].y); } // at 45 degrees, also out of the picture
    }
    for (int strip = 0; strip < 2; strip++) {
        NSError *error = nil;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"v"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"f_flat"];
        d.rasterSampleCount = samples;
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = samples == 1 ? s.mean : s.colour[0];
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        const float size[2] = {kSide, kSide};
        id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:[gDevice newRenderPipelineStateWithDescriptor:d error:&error]];
        [e setVertexBytes:c length:sizeof(c) atIndex:0];
        [e setVertexBytes:size length:sizeof(size) atIndex:1];
        [e drawPrimitives:strip ? MTLPrimitiveTypeLineStrip : MTLPrimitiveTypeLine vertexStart:0 vertexCount:2 * kLines];
        [e endEncoding];
        if (!ended(buffer)) {
            return;
        }
        NSData *all = samplesOf(pass.colorAttachments[0].texture, samples == 1 ? @"pixels" : @"samples", samples == 1 ? 4 : 16);
        const float *got = all.bytes;
        float want[kSide * kSide * 4] = {0};
        BOOL unsure[kSide * kSide * 4] = {NO};
        for (int k = 0; k + 1 < 2 * kLines; k += strip ? 1 : 2) {
            const double ax = c[k].x, ay = c[k].y, dx = c[k + 1].x - ax, dy = c[k + 1].y - ay, long_ = fmax(fabs(dx), fabs(dy));
            const float colour = c[k].colour[0];
            if (long_ == 0) {
                continue;
            }
            for (int n = 0; samples == 1 && n < (int)long_; n++) {
                const BOOL across = fabs(dx) >= fabs(dy);
                const double x = ax + dx * n / long_, y = ay + dy * n / long_, of = across ? y : x; // (in the middle of a pixel in the longer way)
                const int px = (int)floor(x + 1e-9), py = (int)floor(y + 1e-9);
                if (px < 0 || py < 0 || px >= kSide || py >= kSide) {
                    continue;
                }
                if (fabs(of - rint(of)) < 1e-6) { // midway between two rows: either
                    const int other = across ? px + kSide * MAX(py - 1, 0) : MAX(px - 1, 0) + kSide * py;
                    unsure[4 * other] = unsure[4 * (px + kSide * py)] = YES;
                    continue;
                }
                want[4 * (px + kSide * py)] = colour;
                unsure[4 * (px + kSide * py)] = NO;
            }
            for (int at = 0; samples == 4 && at < 4 * kSide * kSide; at++) {
                const double x = at / 4 % kSide + kPlaces[at % 4][0] / 64.0 - ax, y = at / 4 / kSide + kPlaces[at % 4][1] / 64.0 - ay, length = hypot(dx, dy);
                const double along = (x * dx + y * dy) / length, off = fabs(x * dy - y * dx) / length;
                if (fabs(along) < 1e-6 || fabs(along - length) < 1e-6 || fabs(off - 0.5) < 1e-6) { // (which side of the rectangle counts nobody has said)
                    unsure[at] |= off < 0.6 && along > -0.1 && along < length + 0.1;
                } else if (along > 0 && along < length && off < 0.5) {
                    want[at] = colour;
                    unsure[at] = NO;
                }
            }
        }
        int wrong = 0, drawn = 0;
        NSString *first = nil;
        for (int at = 0; at < 4 * kSide * kSide && got != NULL; at += samples == 1 ? 4 : 1) {
            const float is = got[samples == 1 ? at : 4 * at];
            drawn += want[at] != 0;
            if (!unsure[at] && fabsf(is - want[at]) > 0.003f && wrong++ == 0) {
                first = [NSString stringWithFormat:@"sample %d of pixel %d, %d: line %g, not %g", at % 4, at / 4 % kSide, at / 4 / kSide, is * 100, want[at] * 100];
            }
        }
        told(strip ? "a strip of lines" : "lines", wrong, drawn, first);
    }
}

/// The samples that a triangle covers, pixel by pixel, and their depths. `area`: more than 0 if its corners go clockwise on the screen
static void eachCovered(const struct Corner c[3], int width, int height, void (^at)(int px, int py, int covered, const double z[4], long area))
{
    long x[3], y[3];
    for (int k = 0; k < 3; k++) {
        x[k] = lrint(64.0 * c[k].x), y[k] = lrint(64.0 * c[k].y);
    }
    const long area = (x[1] - x[0]) * (y[2] - y[0]) - (y[1] - y[0]) * (x[2] - x[0]);
    const int second = area < 0 ? 2 : 1, order[3] = {0, second, 3 - second}; // clockwise
    for (int py = 0; area != 0 && py < height; py++) {
        for (int px = 0; px < width; px++) {
            int covered = 0;
            double z[4] = {0};
            for (int s = 0; s < 4; s++) {
                const long qx = 64 * px + kPlaces[s][0], qy = 64 * py + kPlaces[s][1];
                BOOL in = YES;
                for (int k = 0; k < 3; k++) {
                    const int a = order[(k + 1) % 3], b = order[(k + 2) % 3];
                    const long dx = x[b] - x[a], dy = y[b] - y[a], v = dx * (qy - y[a]) - dy * (qx - x[a]);
                    in &= v > 0 || (v == 0 && (dy < 0 || (dy == 0 && dx > 0)));
                    z[s] += (double)v / (double)labs(area) * c[order[k]].z;
                }
                covered |= in ? 1 << s : 0;
            }
            if (covered != 0) {
                at(px, py, covered, z, area);
            }
        }
    }
}

/// One draw into cleared pictures, black, 1 and 100, with what `piped` and `set` change of it. Returns how many samples the GPU has counted
static uint64_t drawOnce(const struct Scene *s, const struct Corner *corners, int count, MTLPrimitiveType type, NSString *vertex, NSString *fragment, void (^piped)(MTLRenderPipelineDescriptor *),
                         void (^set)(id<MTLRenderCommandEncoder>))
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.rasterSampleCount = s->colour[0].sampleCount;
    d.colorAttachments[0].pixelFormat = s->formats[0];
    pass.colorAttachments[0].texture = s->colour[0];
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    if (s->deep) {
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        d.stencilAttachmentPixelFormat = MTLPixelFormatStencil8;
        pass.depthAttachment.texture = s->depth;
        pass.stencilAttachment.texture = s->stencil;
        pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1;
        pass.stencilAttachment.clearStencil = 100;
    }
    id<MTLBuffer> counted = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
    pass.visibilityResultBuffer = counted;
    if (piped != nil) {
        piped(d);
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> p = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    if (p == nil || e == nil) {
        printf("%s: FAILED: no pass or no pipeline: %s\n", gName, error.localizedDescription.UTF8String);
        gWrong++;
        [e endEncoding];
        return 0;
    }
    const float size[2] = {(float)s->width, (float)s->height};
    [e setVertexBuffer:[gDevice newBufferWithBytes:corners length:(NSUInteger)count * sizeof(*corners) options:0] offset:0 atIndex:0];
    [e setVertexBytes:size length:sizeof(size) atIndex:1];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
    [e setRenderPipelineState:p];
    if (set != nil) {
        set(e);
    }
    [e drawPrimitives:type vertexStart:0 vertexCount:(NSUInteger)count];
    [e endEncoding];
    return ended(buffer) ? *(const uint64_t *)counted.contents : 0;
}

/// What each covered sample goes through by itself: the depth and a stencil that counts up where it passes and down where it does not, of a front side alone; and how many the GPU counts that
/// pass. So, with a function that gives up every other pixel, within a scissor's rectangle, without the back sides, and with two of the samples left out by the pipeline
static void tests(void)
{
    enum { kPlain, kGivenUp, kScissored, kCulled, kMasked, kWays, kCount = 60 };
    static NSString *const ways[kWays] = {@"", @", every other pixel given up", @", within a scissor's rectangle", @", back sides left out", @", two samples left out"};
    static const float black[4] = {0, 0, 0, 0};
    const MTLScissorRect part = {7, 5, 41, 30};
    for (int way = 0; way < kWays; way++) {
        struct Scene s = {.width = 61, .height = 47, .colours = 1, .deep = YES, .formats = {MTLPixelFormatRGBA8Unorm}};
        if (!make(&s)) {
            return;
        }
        gNoise = 77 + (uint32_t)way;
        struct Corner c[3 * kCount];
        triangles(c, kCount, s.width, s.height, 20, NO);
        const struct Model m = modelOf(s.width, s.height, black);
        memset(m.stencil, 100, 4ul * (size_t)(s.width * s.height));
        __block uint64_t passed = 0;
        for (int k = 0; k < kCount; k++) {
            const struct Corner *now = &c[3 * k];
            eachCovered(now, s.width, s.height, ^(int px, int py, int covered, const double z[4], long area) {
                const BOOL inside = px >= (int)part.x && py >= (int)part.y && px < (int)(part.x + part.width) && py < (int)(part.y + part.height);
                if ((way == kGivenUp && (px + py) % 2 != 0) || (way == kScissored && !inside) || (way == kCulled && area < 0)) {
                    return;
                }
                for (int q = 0; q < 4; q++) {
                    const size_t spot = 4ul * (size_t)(py * m.width + px) + (size_t)q;
                    if (((way == kMasked ? covered & 6 : covered) >> q & 1) == 0) {
                        continue;
                    }
                    m.unsure[spot] |= fabs(z[q] - m.depth[spot]) < 1e-6 && z[q] != m.depth[spot];
                    if (z[q] >= m.depth[spot]) {
                        m.stencil[spot] -= area > 0;
                        continue;
                    }
                    m.stencil[spot] += area > 0;
                    m.depth[spot] = (float)z[q];
                    memcpy(m.colour[spot], now->colour, sizeof(m.colour[spot]));
                    passed++;
                }
            });
        }
        const uint64_t counted = drawOnce(&s, c, 3 * kCount, MTLPrimitiveTypeTriangle, @"v", way == kGivenUp ? @"f_some" : @"f_flat", ^(MTLRenderPipelineDescriptor *d) {
            if (way == kMasked) {
                [d setValue:@6 forKey:@"sampleMask"]; // (not in Metal's header)
            }
        }, ^(id<MTLRenderCommandEncoder> e) {
            MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
            d.depthCompareFunction = MTLCompareFunctionLess;
            d.depthWriteEnabled = YES;
            d.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationIncrementWrap;
            d.frontFaceStencil.depthFailureOperation = MTLStencilOperationDecrementWrap;
            [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:d]];
            [e setFrontFacingWinding:MTLWindingClockwise];
            [e setCullMode:way == kCulled ? MTLCullModeBack : MTLCullModeNone];
            if (way == kScissored) {
                [e setScissorRect:part];
            }
        });
        s.formats[0] = MTLPixelFormatInvalid; // (nothing was resolved)
        const int before = gWrong;
        compare(&s, &m, 0.001);
        told([@"samples counted" stringByAppendingString:ways[way]].UTF8String, counted != passed, 1, [NSString stringWithFormat:@"%llu, not %llu", counted, passed]);
        if (gWrong != before) {
            printf("%s: the last were with%s\n", gName, way == kPlain ? " nothing more" : ways[way].UTF8String + 1);
        }
        struct Model all = m;
        letGo(&all);
    }
}

/// Colours that are added to what each sample has: by the GPU's mixing, and by a function that reads the sample's colour itself
static void added(void)
{
    enum { kCount = 40 };
    static const float black[4] = {0, 0, 0, 0};
    for (int reads = 0; reads < 2; reads++) {
        struct Scene s = {.width = 50, .height = 40, .colours = 1, .formats = {MTLPixelFormatRGBA16Float}};
        if (!make(&s)) {
            return;
        }
        gNoise = 5;
        struct Corner c[3 * kCount];
        triangles(c, kCount, s.width, s.height, 20, NO);
        struct Model m = modelOf(s.width, s.height, black);
        const struct Model there = m;
        for (int k = 0; k < kCount; k++) {
            for (int n = 0; n < 12; n++) {
                c[3 * k + n / 4].colour[n % 4] = (float)(k % 5 + n % 4) / 8;
            }
            const struct Corner *now = &c[3 * k];
            eachCovered(now, s.width, s.height, ^(int px, int py, int covered, __unused const double z[4], __unused long area) {
                for (int n = 0; n < 16; n++) {
                    there.colour[4 * (py * there.width + px) + n / 4][n % 4] += covered >> n / 4 & 1 ? now->colour[n % 4] : 0;
                }
            });
        }
        drawOnce(&s, c, 3 * kCount, MTLPrimitiveTypeTriangle, @"v", reads ? @"f_adds" : @"f_flat", ^(MTLRenderPipelineDescriptor *d) {
            MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[0];
            a.blendingEnabled = !reads;
            a.sourceRGBBlendFactor = a.destinationRGBBlendFactor = a.sourceAlphaBlendFactor = a.destinationAlphaBlendFactor = MTLBlendFactorOne;
        }, nil);
        s.formats[0] = MTLPixelFormatInvalid;
        compare(&s, &m, 0.001);
        letGo(&m);
    }
}

/// Triangles drawn as their sides against the same sides drawn as lines, with four samples and with one
static void sides(void)
{
    enum { kCount = 25 };
    for (int one = 0; one < 2; one++) {
        struct Scene s = {.width = 64, .height = 48, .colours = 1, .formats = {MTLPixelFormatRGBA8Unorm}};
        if (!make(&s)) {
            return;
        }
        s.colour[0] = one ? s.mean : s.colour[0];
        gNoise = 19;
        struct Corner c[3 * kCount], lines[6 * kCount];
        triangles(c, kCount, s.width, s.height, 24, NO);
        for (int k = 0; k < 3 * kCount; k++) {
            lines[2 * k] = c[k], lines[2 * k + 1] = c[k / 3 * 3 + (k + 1) % 3];
        }
        NSData *drawn[2];
        for (int k = 0; k < 2; k++) {
            drawOnce(&s, k == 0 ? c : lines, (k == 0 ? 3 : 6) * kCount, k == 0 ? MTLPrimitiveTypeTriangle : MTLPrimitiveTypeLine, @"v", @"f_flat", nil, ^(id<MTLRenderCommandEncoder> e) {
                [e setTriangleFillMode:k == 0 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
            });
            drawn[k] = samplesOf(s.colour[0], one ? @"pixels" : @"samples", one ? 4 : 16);
        }
        const float *a = drawn[0].bytes, *b = drawn[1].bytes;
        int wrong = 0, some = 0;
        for (NSUInteger k = 0; k < drawn[0].length / 16; k++) {
            wrong += memcmp(a + 4 * k, b + 4 * k, 16) != 0;
            some += b[4 * k + 3] != 0;
        }
        told(one ? "pixels of triangles' sides" : "samples of triangles' sides", wrong + (some < 500), some, @"not as with lines");
    }
}

/// All samples of a picture copied into another picture and into a buffer, where a pixel has its four one after the other
static void copies(int width, int height, MTLPixelFormat format, NSUInteger each)
{
    struct Scene s = {.width = width, .height = height, .colours = 1, .formats = {format}};
    if (!make(&s)) {
        return;
    }
    enum { kCount = 200 };
    gNoise = 51;
    struct Corner c[3 * kCount];
    triangles(c, kCount, width, height, 40, NO);
    drawOnce(&s, c, 3 * kCount, MTLPrimitiveTypeTriangle, @"v", @"f_flat", nil, nil);
    const NSUInteger row = 4 * each * (NSUInteger)width;
    const MTLSize size = MTLSizeMake((NSUInteger)width, (NSUInteger)height, 1);
    id<MTLTexture> other = pictureOf(&s, format, 4);
    id<MTLBuffer> bytes = [gDevice newBufferWithLength:row * size.height options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
    [e copyFromTexture:s.colour[0] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toTexture:other destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [e copyFromTexture:s.colour[0] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:bytes destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * size.height];
    [e endEncoding];
    if (!ended(buffer)) {
        return;
    }
    NSData *drawn = samplesOf(s.colour[0], @"samples", 16), *copied = samplesOf(other, @"samples", 16);
    told("a copy", drawn == nil || ![drawn isEqual:copied], 1, @"other samples in the other picture");
    const float *want = drawn.bytes;
    int wrong = 0, some = 0;
    for (long k = 0; want != NULL && k < 16l * width * height; k++) {
        const float got = each == 4 ? ((const uint8_t *)bytes.contents)[k] / 255.0f : ((const float *)bytes.contents)[k];
        wrong += fabsf(got - want[k]) > 1e-4f;
        some += got != 0;
    }
    told("a buffer's numbers", wrong + (some < 1000), 16l * width * height, @"not those of the picture");
}

/// Without the switch there is neither a texture nor a pass beyond 4096
static void refused(void)
{
    const BOOL on = getenv("V3DWIDEFOUR") != NULL && atoi(getenv("V3DWIDEFOUR")) != 0;
    for (int k = 0; k < 3; k++) {
        const struct Scene s = {.width = k == 0 ? 4096 : k == 1 ? 4097 : 16, .height = k == 2 ? 7681 : 16};
        const BOOL made = pictureOf(&s, MTLPixelFormatRGBA8Unorm, 4) != nil, wanted = k == 0 || (k == 1 && on);
        if (made != wanted) {
            printf("%s: FAILED: %d x %d pixels of four samples are %s\n", gName, s.width, s.height, made ? "made" : "refused");
            gWrong++;
        }
    }
}

static const struct { const char *name; void (^draws)(void); } kCases[] = {
    {"flat", ^{ one(64, 64, YES, MTLPixelFormatRGBA8Unorm, kFlat, 60, 24, 0.001); }},
    {"small", ^{ one(37, 29, YES, MTLPixelFormatRGBA8Unorm, kFlat, 400, 2, 0.001); }}, // (triangles of about a pixel)
    {"tiles", ^{ tiles(); }},
    {"smooth", ^{ one(64, 64, NO, MTLPixelFormatRGBA32Float, kSmooth, 30, 30, 0.004); }},
    {"each", ^{ one(64, 64, YES, MTLPixelFormatRGBA32Float, kEach, 30, 30, 0.004); }},
    {"centroid", ^{ one(64, 64, NO, MTLPixelFormatRGBA16Float, kCentroid, 60, 12, 0.004); }},
    {"mask", ^{ one(64, 64, NO, MTLPixelFormatRGBA8Unorm, kMask, 40, 24, 0.003); }},
    {"deep", ^{ one(64, 64, YES, MTLPixelFormatRGBA8Unorm, kDeep, 40, 24, 0.001); }},
    {"means", ^{ means(); }},
    {"alpha", ^{ alphas(); }},
    {"tests", ^{ tests(); }},
    {"added", ^{ added(); }},
    {"copies", ^{ copies(100, 60, MTLPixelFormatRGBA8Unorm, 4); }},
    {"copies16", ^{ copies(50, 60, MTLPixelFormatRGBA32Float, 16); }},
    {"sides", ^{ sides(); }},
    {"lines", ^{ lines(1); }},
    {"lines4", ^{ lines(4); }},
    {"refused", ^{ refused(); }},
    {"wide7680", ^{ one(7680, 64, YES, MTLPixelFormatRGBA8Unorm, kFlat, 300, 60, 0.001); }},
    {"high7680", ^{ one(64, 7680, YES, MTLPixelFormatRGBA8Unorm, kFlat, 300, 60, 0.001); }},
    {"widecopies", ^{ copies(7680, 40, MTLPixelFormatRGBA8Unorm, 4); }},
    {"highcopies", ^{ copies(24, 7680, MTLPixelFormatRGBA32Float, 16); }},
    {"wide4100", ^{ one(4100, 36, NO, MTLPixelFormatRGBA16Float, kFlat, 200, 30, 0.001); }},
};
enum { kCaseCount = sizeof(kCases) / sizeof(kCases[0]) };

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
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "struct Corner { packed_float2 at; float z, w; packed_float4 colour; };\n"
            "struct V { float4 p [[position]]; float4 flat_ [[flat]]; float4 smooth_ [[center_perspective]]; float4 each [[sample_perspective]]; float4 centroid [[centroid_perspective]]; };\n"
            "vertex V v(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant float2 &size [[buffer(1)]]) {\n"
            "    const Corner k = c[i]; const float2 u = float2(k.at) / size * 2 - 1; const float4 colour = k.colour;\n"
            "    return {float4(u.x * k.w, -u.y * k.w, k.z * k.w, k.w), colour, colour, colour, colour}; }\n"
            "struct Out { float4 a [[color(0)]]; };\n"
            "struct Masked { float4 a [[color(0)]]; uint m [[sample_mask]]; };\n"
            "struct Deep { float4 a [[color(0)]]; float z [[depth(any)]]; };\n"
            "fragment float4 f_flat(V i [[stage_in]]) { return i.flat_; }\n"
            "fragment float4 f_some(V i [[stage_in]]) { if ((int(i.p.x) + int(i.p.y)) % 2 != 0) { discard_fragment(); } return i.flat_; }\n"
            "fragment float4 f_adds(V i [[stage_in]], float4 was [[color(0)]]) { return was + i.flat_; }\n"
            "fragment float4 f_alpha(V i [[stage_in]]) { return i.flat_; }\n"
            "fragment float4 f_smooth(V i [[stage_in]]) { return i.smooth_; }\n"
            "fragment float4 f_centroid(V i [[stage_in]]) { return i.centroid; }\n"
            "fragment float4 f_each(V i [[stage_in]], uint s [[sample_id]]) { return float4(i.each.xyz, s / 3.0f); }\n"
            "fragment Masked f_mask(V i [[stage_in]], uint m [[sample_mask]]) { return {float4(i.flat_.xyz, popcount(m) / 4.0f), 5}; }\n"
            "fragment Deep f_deep(V i [[stage_in]]) { return {i.flat_, i.flat_.w}; }\n"
            "kernel void samples(uint2 p [[thread_position_in_grid]], texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], constant uint &width [[buffer(1)]])\n"
            "{ for (uint s = 0; s < 4; s++) { out[4 * (p.y * width + p.x) + s] = t.read(p, s); } }\n"
            "kernel void pixels(uint2 p [[thread_position_in_grid]], texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], constant uint &width [[buffer(1)]])\n"
            "{ out[p.y * width + p.x] = t.read(p); }\n"
            "kernel void depths(uint2 p [[thread_position_in_grid]], depth2d_ms<float> t [[texture(0)]], device float *out [[buffer(0)]], constant uint &width [[buffer(1)]])\n"
            "{ for (uint s = 0; s < 4; s++) { out[4 * (p.y * width + p.x) + s] = t.read(p, s); } }\n"
            "kernel void stencils(uint2 p [[thread_position_in_grid]], texture2d_ms<uint> t [[texture(0)]], device uint *out [[buffer(0)]], constant uint &width [[buffer(1)]])\n"
            "{ for (uint s = 0; s < 4; s++) { out[4 * (p.y * width + p.x) + s] = t.read(p, s).x; } }\n" options:nil error:&error];
        if (gLibrary == nil) {
            printf("fours: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        int cases = 0, bad = 0;
        const BOOL wide = getenv("V3DWIDEFOUR") != NULL && atoi(getenv("V3DWIDEFOUR")) != 0;
        for (int k = 0; k < kCaseCount; k++) {
            BOOL asked = argc == 2 && (wide || (strncmp(kCases[k].name, "wide", 4) != 0 && strncmp(kCases[k].name, "high", 4) != 0));
            for (int i = 2; i < argc; i++) {
                asked |= strcmp(argv[i], kCases[k].name) == 0;
            }
            if (!asked) {
                continue;
            }
            @autoreleasepool {
                gName = kCases[k].name;
                gGot = [NSMutableData data];
                const int before = gWrong;
                kCases[k].draws();
                cases++, bad += gWrong != before;
                if (strcmp(argv[1], "-") != 0) {
                    [gGot writeToFile:[NSString stringWithFormat:@"%s/%s.raw", argv[1], gName] atomically:NO];
                }
            }
        }
        printf("fours: %d cases, %d wrong\n", cases, bad);
        return bad != 0 || cases == 0;
    }
}
