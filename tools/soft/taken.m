// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  taken.m
//
//  taken <folder> <seed> <cases>: textures by chance, on the device that tools/programs/pretend.m gives: our plug-in with the V3D in software behind it, or this Mac's GPU (V3DREAL=1), which
//  writes its numbers into the folder; ours are compared with them. A line for each case that differs. Public calls of Metal alone, in small jobs, none with a loop. tools/taken.sh runs it twice.
//
//  A case: a format, compressed or not, a kind (2D, with layers, cube, cubes, 3D), a size, levels, and how the pixels come in: line after line by the CPU, by a copy out of a buffer or out of
//  another texture, whole or a part, before and after a function has read it. Then every pixel of every level is read by a function, some between the pixels by a filter, all of it once more
//  by a view (other levels, layers, curve, order of the channels), and the bytes come back by a copy and by the CPU. Every fourth case: atomic operations of many threads on few pixels.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static BOOL gReal;

/* ---- chance, the same on both sides: nothing that a device answers may change how often it is asked */
static uint64_t gState;
static uint32_t any(void)
{
    gState = gState * 6364136223846793005ull + 1442695040888963407ull;
    uint32_t x = (uint32_t)((gState >> 18 ^ gState) >> 27);
    const uint32_t by = gState >> 59;
    return x >> by | x << (-by & 31);
}
static NSUInteger upTo(NSUInteger most) { return any() % (most + 1); }
static NSUInteger between(NSUInteger least, NSUInteger most) { return least + any() % (most - least + 1); }

static const struct Format {
    uint16_t format, curved; // the one with sRGB's curve, or 0
    uint8_t across, down, bytes;
    BOOL deep; // Metal has it in three dimensions
    float off; // how far apart two GPUs may be. Below 0: a share of the number, of the high range
} kFormats[] = {
    {130, 131, 4, 4, 8, YES, 0.015f}, {132, 133, 4, 4, 16, YES, 0.015f}, {134, 135, 4, 4, 16, YES, 0.015f}, // (a V3D was measured to be up to 0.013 apart)
    {140, 0, 4, 4, 8, YES, 0.009f}, {143, 0, 4, 4, 16, YES, 0.022f}, {152, 153, 4, 4, 16, YES, 0.002f},   // (BC4 and BC5: tools/soft/formats.m says why)
    {170, 0, 4, 4, 8, NO, 0.002f}, {172, 0, 4, 4, 8, NO, 0.002f}, {174, 0, 4, 4, 16, NO, 0.002f}, {176, 0, 4, 4, 16, NO, 0.002f}, {178, 179, 4, 4, 16, NO, 0.002f}, {180, 181, 4, 4, 8, NO, 0.002f}, {182, 183, 4, 4, 8, NO, 0.002f},
    {204, 186, 4, 4, 16, YES, 0.002f}, {205, 187, 5, 4, 16, YES, 0.002f}, {206, 188, 5, 5, 16, YES, 0.002f}, {207, 189, 6, 5, 16, YES, 0.002f}, {208, 190, 6, 6, 16, YES, 0.002f}, {210, 192, 8, 5, 16, YES, 0.002f},
    {211, 193, 8, 6, 16, YES, 0.002f}, {212, 194, 8, 8, 16, YES, 0.002f}, {213, 195, 10, 5, 16, YES, 0.002f}, {214, 196, 10, 6, 16, YES, 0.002f}, {215, 197, 10, 8, 16, YES, 0.002f}, {216, 198, 10, 10, 16, YES, 0.002f},
    {217, 199, 12, 10, 16, YES, 0.002f}, {218, 200, 12, 12, 16, YES, 0.002f},
    {150, 0, 4, 4, 16, YES, -0.002f}, {151, 0, 4, 4, 16, YES, -0.002f}, {222, 0, 4, 4, 16, YES, -0.002f}, {225, 0, 6, 5, 16, YES, -0.002f}, {230, 0, 8, 8, 16, YES, -0.002f}, {236, 0, 12, 12, 16, YES, -0.002f},
    {10, 0, 1, 1, 1, YES, 0.002f}, {20, 0, 1, 1, 2, YES, 0.002f}, {30, 0, 1, 1, 2, YES, 0.002f}, {70, 71, 1, 1, 4, YES, 0.002f}, {80, 81, 1, 1, 4, YES, 0.002f}, {110, 0, 1, 1, 8, YES, 0.002f}, {90, 0, 1, 1, 4, YES, 0.002f},
};
enum { kFormatCount = sizeof(kFormats) / sizeof(kFormats[0]), kCompressedCount = 33 };

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
"struct How { uint level, width, height, slices, at, wanted; };\n"
"#define EACH_PIXEL(name, type, get) kernel void name(type t [[texture(0)]], constant How &h [[buffer(0)]], device half4 *out [[buffer(1)]], uint3 p [[thread_position_in_grid]]) \\\n"
"{ out[h.at + (p.z * h.height + p.y) * h.width + p.x] = half4(get); }\n"
"EACH_PIXEL(r_2d, texture2d<float>, t.read(p.xy, h.level))\n"
"EACH_PIXEL(r_layers, texture2d_array<float>, t.read(p.xy, p.z, h.level))\n"
"EACH_PIXEL(r_cube, texturecube<float>, t.read(p.xy, p.z, h.level))\n"
"EACH_PIXEL(r_cubes, texturecube_array<float>, t.read(p.xy, p.z % 6, p.z / 6, h.level))\n"
"EACH_PIXEL(r_3d, texture3d<float>, t.read(p, h.level))\n"
"constexpr sampler s(filter::linear, address::repeat, mip_filter::nearest);\n"
"static float3 spot(uint3 p, constant How &h) { return (float3(p * uint3(7, 5, 3)) * 0.375f + 0.125f) / float3(h.width, h.height, h.slices); }\n"
"EACH_PIXEL(f_2d, texture2d<float>, t.sample(s, spot(p, h).xy, level(float(h.level))))\n"
"EACH_PIXEL(f_layers, texture2d_array<float>, t.sample(s, spot(p, h).xy, p.z, level(float(h.level))))\n"
"EACH_PIXEL(f_3d, texture3d<float>, t.sample(s, spot(p, h), level(float(h.level))))\n"
"constexpr sampler low(filter::nearest, address::clamp_to_edge, mip_filter::nearest, lod_clamp(1.0f, 9.0f));\n" // (a gather takes the first level all the same. An M4 Max forgets the shift where a sampler repeats or mirrors)
"static float2 beside(uint3 p, uint w, uint h) { return (float2(p.xy * uint2(7, 5)) * 0.375f + 0.1875f) / float2(w, h); }\n"
"EACH_PIXEL(g_2d, texture2d<float>, h.level & 1 ? t.gather(low, beside(p, t.get_width(), t.get_height()), int2(3, -2), component::w) : t.gather(low, beside(p, t.get_width(), t.get_height()), int2(0), component::y))\n"
"EACH_PIXEL(g_layers, texture2d_array<float>, h.level & 1 ? t.gather(low, beside(p, t.get_width(), t.get_height()), p.z, int2(-1, 5), component::z) : t.gather(low, beside(p, t.get_width(), t.get_height()), p.z))\n"
"static uint mixed(uint v) { v ^= v >> 16; v *= 0x7feb352du; v ^= v >> 15; v *= 0x846ca68bu; return v ^ v >> 16; }\n"
"struct Asked { uint width, height, slices, operation, seed; };\n"
"#define CHANGES(name, type, number, place) kernel void name(type t [[texture(0)]], constant Asked &a [[buffer(0)]], device atomic_uint *sums [[buffer(1)]], uint n [[thread_position_in_grid]]) { \\\n"
"    const uint r = mixed(n + a.seed), v = mixed(r); const uint3 p = uint3(r % a.width, (r >> 8) % a.height, (r >> 16) % a.slices); number was = 0; const number by = number(v); \\\n"
"    switch (a.operation) { case 0: was = t.atomic_fetch_add(place, by).x; break; case 1: was = t.atomic_fetch_sub(place, by).x; break; case 2: t.atomic_fetch_min(place, by); break; case 3: t.atomic_fetch_max(place, by); break; \\\n"
"    case 4: t.atomic_fetch_and(place, by | number(0x0f0f0f0f << (v & 3))); break; case 5: t.atomic_fetch_or(place, by & number(0x11111111 << (v & 3))); break; case 6: t.atomic_fetch_xor(place, by); break; \\\n"
"    case 7: was = t.atomic_fetch_add(place, 1).x; break; case 8: t.atomic_store(vec<number, 4>(number(p.x * 100 + p.y * 10 + p.z)), place); break; \\\n"
"    default: { vec<number, 4> e = vec<number, 4>(number(p.x)); t.atomic_compare_exchange_weak(place, &e, number(p.x + 1000)); } } \\\n"
"    if (a.operation == 7) atomic_fetch_add_explicit(sums, uint(was), memory_order_relaxed); }\n"
"template <typename n> using X2D = texture2d<n, access::read_write>;\ntemplate <typename n> using XLAYERS = texture2d_array<n, access::read_write>;\n"
"template <typename n> using X3D = texture3d<n, access::read_write>;\ntemplate <typename n> using XLINE = texture_buffer<n, access::read_write>;\n"
"CHANGES(u_2d, X2D<uint>, uint, p.xy)\nCHANGES(i_2d, X2D<int>, int, p.xy)\n"
"#define LAYER p.xy, p.z\nCHANGES(u_layers, XLAYERS<uint>, uint, LAYER)\nCHANGES(i_layers, XLAYERS<int>, int, LAYER)\n"
"CHANGES(u_3d, X3D<uint>, uint, p)\nCHANGES(i_3d, X3D<int>, int, p)\n"
"CHANGES(u_line, XLINE<uint>, uint, p.x)\nCHANGES(i_line, XLINE<int>, int, p.x)\n";

/* ---- what a case leaves: pieces of numbers with how far they may be apart, or of bytes */
struct Piece { uint32_t count; float off, share; char what[52]; };
static NSMutableData *gOut;
static void piece(NSString *what, float off, const void *bytes, NSUInteger count) // off -1: bytes, that have to be the same; else half4s, and below 0 a share of the number
{
    struct Piece p = {.count = (uint32_t)count, .off = off > -1 && off < 0 ? 0.001f : off, .share = off > -1 && off < 0 ? -off : 0};
    strlcpy(p.what, what.UTF8String, sizeof(p.what));
    [gOut appendBytes:&p length:sizeof(p)];
    [gOut appendBytes:bytes length:count];
}

static NSData *noise(NSUInteger count)
{
    NSMutableData *d = [NSMutableData dataWithLength:(count + 3) / 4 * 4];
    uint32_t *w = d.mutableBytes;
    for (NSUInteger i = 0; i < (count + 3) / 4; i++) {
        w[i] = any();
    }
    return d;
}
/// Blocks that mean something: of ASTC most random ones are none at all, so three of four get a mode that is one, with two dimensions of a grid that fits into all sizes
static NSData *blocksOf(const struct Format *f, NSUInteger count)
{
    NSMutableData *d = [noise(count) mutableCopy];
    uint8_t *b = d.mutableBytes;
    for (NSUInteger i = 0; ((f->format >= 204 && f->format <= 218) || f->format >= 222) && i + 16 <= count; i += 16) {
        const uint32_t r = any();
        if ((r & 3) != 0) { // a grid of 4 x 4 with three to six bits of weights; one or two parts; colours of the ordinary range
            static const uint16_t modes[] = {0x042, 0x052, 0x043, 0x053, 0x041, 0x051};
            const uint32_t parts = r >> 2 & 1, kind = f->format >= 222 ? r >> 8 & 15 : (uint32_t[]){0, 1, 4, 5, 6, 8, 9, 10, 12, 13}[(r >> 8) % 10];
            uint64_t low;
            memcpy(&low, b + i, 8);
            low = (low & ~0x1ffffull) | modes[(r >> 4) % 6] | parts << 11 | (parts ? 0 : kind << 13);
            if (parts) {
                low = (low & ~(0x3full << 23) & ~(0x3ull << 13)) | (uint64_t)(kind << 2) << 23 | (uint64_t)(r >> 16 & 3) << 13;
            }
            memcpy(b + i, &low, 8);
        }
    }
    return d;
}

static NSUInteger levelOf(NSUInteger v, NSUInteger level) { return MAX(v >> level, (NSUInteger)1); }

static BOOL finished(id<MTLCommandBuffer> c, NSString *what)
{
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        printf("taken: %s: FAILED: %s\n", what.UTF8String, c.error.localizedDescription.UTF8String);
    }
    return c.error == nil;
}

static id<MTLComputePipelineState> pipeline(NSString *name)
{
    static NSMutableDictionary *made;
    made = made ?: [NSMutableDictionary dictionary];
    if (made[name] == nil) {
        NSError *error = nil;
        made[name] = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error] ?: (id)NSNull.null;
        if (made[name] == NSNull.null) {
            printf("taken: %s: FAILED: no pipeline: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        }
    }
    return made[name] == NSNull.null ? nil : made[name];
}

static NSString *kindOf(MTLTextureType t)
{
    return t == MTLTextureType2D ? @"2d" : t == MTLTextureType2DArray ? @"layers" : t == MTLTextureTypeCube ? @"cube" : t == MTLTextureTypeCubeArray ? @"cubes" : t == MTLTextureType3D ? @"3d" : @"line";
}

static NSUInteger slicesOf(id<MTLTexture> t) // what a copy calls slices
{
    return t.arrayLength * (t.textureType == MTLTextureTypeCube || t.textureType == MTLTextureTypeCubeArray ? 6 : 1);
}

/// Every pixel of every level, by a function
static BOOL reads(id<MTLTexture> t, NSString *prefix, float off, NSString *what, BOOL keep)
{
    const BOOL deep = t.textureType == MTLTextureType3D;
    NSUInteger all = 0;
    struct { uint32_t level, width, height, slices, at, wanted; } how[16];
    for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
        how[l].level = (uint32_t)l;
        how[l].width = (uint32_t)levelOf(t.width, l);
        how[l].height = (uint32_t)levelOf(t.height, l);
        how[l].slices = (uint32_t)(deep ? levelOf(t.depth, l) : slicesOf(t));
        how[l].at = (uint32_t)all;
        how[l].wanted = 0;
        all += how[l].width * how[l].height * how[l].slices;
    }
    id<MTLBuffer> out = [gDevice newBufferWithLength:all * 8 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    id<MTLComputePipelineState> p = pipeline([prefix stringByAppendingString:kindOf(t.textureType)]);
    if (p == nil) {
        return NO;
    }
    [e setComputePipelineState:p];
    [e setTexture:t atIndex:0];
    [e setBuffer:out offset:0 atIndex:1];
    for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
        [e setBytes:&how[l] length:sizeof(how[l]) atIndex:0];
        [e dispatchThreads:MTLSizeMake(how[l].width, how[l].height, how[l].slices) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    }
    [e endEncoding];
    const BOOL done = finished(c, what);
    if (keep) {
        piece(what, off, out.contents, done ? all * 8 : 0);
    }
    return done;
}

/// A part of a level, or all of it: comes in by one of three ways
static void fills(id<MTLTexture> t, id<MTLTexture> other, const struct Format *f, NSUInteger level, NSUInteger slice, BOOL whole)
{
    const NSUInteger w = levelOf(t.width, level), h = levelOf(t.height, level), d = t.textureType == MTLTextureType3D ? levelOf(t.depth, level) : 1;
    const NSUInteger bw = (w + f->across - 1) / f->across, bh = (h + f->down - 1) / f->down;
    NSUInteger x = whole ? 0 : upTo(bw - 1), y = whole ? 0 : upTo(bh - 1), z = whole ? 0 : upTo(d - 1);
    const NSUInteger nx = whole ? bw : between(1, bw - x), ny = whole ? bh : between(1, bh - y), nz = whole ? d : between(1, d - z);
    const MTLRegion region = MTLRegionMake3D(x * f->across, y * f->down, z, MIN(nx * f->across, w - x * f->across), MIN(ny * f->down, h - y * f->down), nz);
    const NSUInteger way = upTo(3), more = f->across > 1 ? upTo(3) * f->bytes : upTo(3) * 16 / 4 * f->bytes, row = nx * f->bytes + more, image = row * (ny + upTo(2)), ahead = upTo(4) * 16;
    NSData *const d_ = blocksOf(f, ahead + image * nz);
    if (way == 0 && t.storageMode == MTLStorageModeShared) {
        [t replaceRegion:region mipmapLevel:level slice:slice withBytes:(const uint8_t *)d_.bytes + ahead bytesPerRow:row bytesPerImage:t.textureType == MTLTextureType3D ? image : 0];
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    id<MTLBuffer> from = [gDevice newBufferWithBytes:d_.bytes length:d_.length options:0];
    [e copyFromBuffer:from sourceOffset:ahead sourceBytesPerRow:row sourceBytesPerImage:image sourceSize:region.size toTexture:way < 3 ? t : other destinationSlice:slice destinationLevel:level destinationOrigin:region.origin];
    if (way == 3) { // by way of the other texture, which has the same places
        [e copyFromTexture:other sourceSlice:slice sourceLevel:level sourceOrigin:region.origin sourceSize:region.size toTexture:t destinationSlice:slice destinationLevel:level destinationOrigin:region.origin];
    }
    // whole blocks of it once more, from another level, slice and place of the other texture
    const NSUInteger l2 = upTo(t.mipmapLevelCount - 1), s2 = upTo(slicesOf(t) - 1), w2 = levelOf(t.width, l2) / f->across, h2 = levelOf(t.height, l2) / f->down, d2 = t.textureType == MTLTextureType3D ? levelOf(t.depth, l2) : 1;
    const NSUInteger mx = MIN(w / f->across, w2), my = MIN(h / f->down, h2), mz = MIN(d, d2), chance[9] = {any(), any(), any(), any(), any(), any(), any(), any(), any()};
    if (!whole && mx != 0 && my != 0) {
        const NSUInteger cx = 1 + chance[0] % mx, cy = 1 + chance[1] % my, cz = 1 + chance[2] % mz;
        [e copyFromTexture:other sourceSlice:t.textureType == MTLTextureType3D ? 0 : s2 sourceLevel:l2
              sourceOrigin:MTLOriginMake(chance[3] % (w2 - cx + 1) * f->across, chance[4] % (h2 - cy + 1) * f->down, chance[5] % (d2 - cz + 1)) sourceSize:MTLSizeMake(cx * f->across, cy * f->down, cz)
                 toTexture:t destinationSlice:slice destinationLevel:level
         destinationOrigin:MTLOriginMake(chance[6] % (w / f->across - cx + 1) * f->across, chance[7] % (h / f->down - cy + 1) * f->down, chance[8] % (d - cz + 1))];
    }
    [e endEncoding];
    finished(c, @"a copy into it");
}

static NSString *pixels(NSUInteger number)
{
    const struct Format *f = &kFormats[upTo(4) == 0 ? between(kCompressedCount, kFormatCount - 1) : upTo(kCompressedCount - 1)];
    static const MTLTextureType types[] = {MTLTextureType2D, MTLTextureType2D, MTLTextureType2DArray, MTLTextureTypeCube, MTLTextureTypeCubeArray, MTLTextureType3D};
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = types[upTo(5)];
    const NSUInteger large = upTo(5);
    if (!f->deep && d.textureType == MTLTextureType3D) {
        d.textureType = MTLTextureType2DArray;
    }
    const BOOL deep = d.textureType == MTLTextureType3D, cube = d.textureType == MTLTextureTypeCube || d.textureType == MTLTextureTypeCubeArray, flat = d.textureType == MTLTextureType2D;
    NSUInteger w = between(1, large < 2 ? 40 : 160), h = between(1, large < 2 ? 40 : 160);
    if (large == 4 && flat) { // columns of blocks that are longer than the cache of pages: where a level has to be moved, or turned
        const NSUInteger unit = f->across == 1 ? (f->bytes == 1 ? 16 : f->bytes < 8 ? 8 : 4) : 4 * f->down;
        w = between(16, 80) * f->across * (f->across == 1 ? 8 : 1); // (from 32 or 64 blocks on the second level is in such columns too, and ends at a whole page)
        h = unit * between(24, 70) - upTo(unit - 1);
        w = MIN(w, 400);
        h = MIN(h, 900);
    }
    if (deep) {
        w = between(1, 60);
        h = between(1, 60);
    }
    d.width = w;
    d.height = cube ? w : h;
    d.depth = deep ? between(1, 20) : 1;
    d.arrayLength = d.textureType == MTLTextureType2DArray ? between(1, 5) : d.textureType == MTLTextureTypeCubeArray ? between(1, 2) : 1;
    const BOOL curved = f->curved != 0 && upTo(2) == 0;
    d.pixelFormat = curved ? f->curved : f->format;
    NSUInteger levels = 1;
    while (MAX(MAX(d.width, d.height), d.depth) >> levels != 0) {
        levels++;
    }
    d.mipmapLevelCount = upTo(3) == 0 ? 1 : between(1, levels);
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    d.storageMode = upTo(3) == 0 ? MTLStorageModePrivate : MTLStorageModeShared;
    id<MTLHeap> heap = nil;
    if (upTo(3) == 0) {
        MTLHeapDescriptor *h = [MTLHeapDescriptor new];
        h.storageMode = d.storageMode;
        h.size = 2 * [gDevice heapTextureSizeAndAlignWithDescriptor:d].size + (1 << 20);
        heap = [gDevice newHeapWithDescriptor:h];
        [heap newBufferWithLength:between(1, 5000) options:d.resourceOptions]; // (gone at once: the place is free again)
    }
    id<MTLTexture> t = heap != nil ? [heap newTextureWithDescriptor:d] : [gDevice newTextureWithDescriptor:d], other = heap != nil && upTo(1) == 0 ? [heap newTextureWithDescriptor:d] : [gDevice newTextureWithDescriptor:d];
    NSString *said = [NSString stringWithFormat:@"case %lu: format %lu, %@, %lu x %lu x %lu, %lu of them, %lu levels%s", (unsigned long)number, (unsigned long)d.pixelFormat, kindOf(d.textureType), (unsigned long)d.width,
                                                (unsigned long)d.height, (unsigned long)d.depth, (unsigned long)d.arrayLength, (unsigned long)d.mipmapLevelCount, d.storageMode == MTLStorageModePrivate ? ", the GPU's alone" : ""];
    if (heap != nil) {
        said = [said stringByAppendingString:@", of a heap"];
    }
    const NSUInteger slices = deep ? 1 : cube ? 6 * d.arrayLength : d.arrayLength;
    for (NSUInteger l = 0; l < d.mipmapLevelCount; l++) {
        for (NSUInteger s = 0; s < slices; s++) {
            fills(t, other, f, l, s, YES);
            fills(other, t, f, l, s, YES);
        }
    }
    if (upTo(1) == 0) {
        reads(t, @"r_", 0, @"read in between", NO);
    }
    for (NSUInteger k = upTo(4); k > 0; k--) {
        fills(t, other, f, upTo(d.mipmapLevelCount - 1), upTo(slices - 1), NO);
        if (upTo(3) == 0) {
            reads(t, @"r_", 0, @"read in between", NO);
        }
    }
    const BOOL high = f->off < 0; // (between such numbers a filter is as far apart as they are)
    const float off = high ? f->off : f->off + (curved ? 0.001f : 0);
    const float between_ = f->format == 172 || f->format == 176 || f->format == 143 ? 0.024f : 0.012f; // three steps of the 256 that a filter counts in between -1 and 1, or 0 and 1
    reads(t, @"r_", off, @"every pixel", YES);
    if (!cube && !high) {
        reads(t, @"f_", off + between_, @"by a filter", YES);
    }
    if (!cube && !deep) {
        reads(t, @"g_", off, @"gathered", YES);
    }
    // a view of it
    const NSRange levelsOf = {upTo(d.mipmapLevelCount - 1), 0}, slicesOf_ = {deep ? 0 : cube ? upTo(d.arrayLength - 1) * 6 : upTo(slices - 1), 0};
    const NSRange lv = {levelsOf.location, between(1, d.mipmapLevelCount - levelsOf.location)};
    const BOOL asCube = cube && upTo(1) == 0;
    const NSRange sv = {slicesOf_.location, deep ? 1 : asCube ? 6 : between(1, slices - slicesOf_.location)};
    const MTLTextureType as = deep ? MTLTextureType3D : asCube ? MTLTextureTypeCube : sv.length == 1 && upTo(1) == 0 ? MTLTextureType2D : MTLTextureType2DArray;
    const MTLPixelFormat seen = f->curved != 0 && upTo(1) == 0 ? (curved ? f->format : f->curved) : d.pixelFormat;
    const uint32_t order = any();
    MTLTextureSwizzleChannels channels = MTLTextureSwizzleChannelsDefault;
    if ((order & 1) != 0) {
        channels = MTLTextureSwizzleChannelsMake(order >> 4 & 7, order >> 8 & 7, order >> 12 & 7, order >> 16 & 7);
        channels.red = MIN(channels.red, MTLTextureSwizzleAlpha);
        channels.green = MIN(channels.green, MTLTextureSwizzleAlpha);
        channels.blue = MIN(channels.blue, MTLTextureSwizzleAlpha);
        channels.alpha = MIN(channels.alpha, MTLTextureSwizzleAlpha);
    }
    id<MTLTexture> view = [t newTextureViewWithPixelFormat:seen textureType:as levels:lv slices:sv swizzle:channels];
    said = [said stringByAppendingFormat:@"; seen as %lu, %@, levels %lu + %lu, slices %lu + %lu, channels %u%u%u%u", (unsigned long)seen, kindOf(as), (unsigned long)lv.location, (unsigned long)lv.length, (unsigned long)sv.location,
                                         (unsigned long)sv.length, channels.red, channels.green, channels.blue, channels.alpha];
    if (view == nil) {
        printf("taken: %s: FAILED: no view\n", said.UTF8String);
    } else {
        reads(view, @"r_", high ? off : off + 0.001f, @"every pixel of a view", YES);
        if (!asCube && !high) {
            reads(view, @"f_", off + 0.001f + between_, @"a view by a filter", YES);
        }
    }
    // and the bytes of a part of it, by a copy and by the CPU
    const NSUInteger level = upTo(d.mipmapLevelCount - 1), slice = upTo(slices - 1), lw = levelOf(d.width, level), lh = levelOf(d.height, level), ld = levelOf(d.depth, level);
    const NSUInteger bw = (lw + f->across - 1) / f->across, bh = (lh + f->down - 1) / f->down, x = upTo(bw - 1), y = upTo(bh - 1), z = upTo(ld - 1);
    const MTLRegion part = MTLRegionMake3D(x * f->across, y * f->down, z, lw - x * f->across, lh - y * f->down, ld - z);
    const NSUInteger row = (bw - x) * f->bytes, image = row * (bh - y);
    id<MTLBuffer> back = [gDevice newBufferWithLength:image * (ld - z) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:slice sourceLevel:level sourceOrigin:part.origin sourceSize:part.size toBuffer:back destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:image];
    [e endEncoding];
    piece(@"its bytes by a copy", -1, back.contents, finished(c, @"a copy out of it") ? back.length : 0);
    if (d.storageMode == MTLStorageModeShared) {
        NSMutableData *own = [NSMutableData dataWithLength:back.length];
        [t getBytes:own.mutableBytes bytesPerRow:row bytesPerImage:deep ? image : 0 fromRegion:part mipmapLevel:level slice:slice];
        piece(@"its bytes by the CPU", -1, own.bytes, own.length);
    }
    return said;
}

static NSString *changes(NSUInteger number)
{
    const BOOL sign = upTo(1);
    static const MTLTextureType types[] = {MTLTextureType2D, MTLTextureType2DArray, MTLTextureType3D, MTLTextureTypeTextureBuffer};
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = types[upTo(3)];
    const BOOL line = d.textureType == MTLTextureTypeTextureBuffer, deep = d.textureType == MTLTextureType3D;
    d.pixelFormat = sign ? MTLPixelFormatR32Sint : MTLPixelFormatR32Uint;
    d.width = between(1, line ? 200 : 80);
    d.height = line ? 1 : between(1, 80);
    d.depth = deep ? between(1, 6) : 1;
    d.arrayLength = d.textureType == MTLTextureType2DArray ? between(1, 6) : 1;
    NSUInteger levels = 1;
    while (MAX(MAX(d.width, d.height), d.depth) >> levels != 0) {
        levels++;
    }
    d.mipmapLevelCount = line || upTo(1) == 0 ? 1 : between(1, levels);
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageShaderAtomic;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    const NSUInteger level = upTo(d.mipmapLevelCount - 1), slice = upTo(d.arrayLength - 1), w = levelOf(d.width, level), h = levelOf(d.height, level), n = levelOf(d.depth, level), operation = upTo(9);
    for (NSUInteger l = 0; l < d.mipmapLevelCount; l++) {
        for (NSUInteger s = 0; s < d.arrayLength; s++) {
            const NSUInteger lw = levelOf(d.width, l), lh = levelOf(d.height, l), ld = levelOf(d.depth, l);
            NSData *own = noise(lw * lh * ld * 4);
            if (operation == 9) { // (so that some are as they are compared)
                uint32_t *v = (uint32_t *)own.bytes;
                for (NSUInteger i = 0; i < lw * lh * ld; i++) {
                    v[i] = v[i] % 3 != 0 ? (uint32_t)(i % lw) : v[i];
                }
            } else if (operation == 7) {
                memset((void *)own.bytes, 0, own.length);
            }
            [t replaceRegion:MTLRegionMake3D(0, 0, 0, lw, lh, ld) mipmapLevel:l slice:s withBytes:own.bytes bytesPerRow:lw * 4 bytesPerImage:deep ? lw * lh * 4 : 0];
        }
    }
    const NSRange sv = {slice, d.textureType == MTLTextureType2DArray ? between(1, d.arrayLength - slice) : 1};
    const MTLTextureType as = d.textureType == MTLTextureType2DArray && sv.length == 1 && upTo(1) == 0 ? MTLTextureType2D : d.textureType;
    id<MTLTexture> of = line || (d.mipmapLevelCount == 1 && sv.length == d.arrayLength && as == d.textureType) ? t : [t newTextureViewWithPixelFormat:d.pixelFormat textureType:as levels:NSMakeRange(level, 1) slices:sv];
    const uint32_t threads = (uint32_t)between(1, 3000), asked[5] = {(uint32_t)MIN(w, (NSUInteger)256), (uint32_t)MIN(h, (NSUInteger)256), (uint32_t)(deep ? n : sv.length), (uint32_t)operation, any()};
    NSString *said = [NSString stringWithFormat:@"case %lu: atomic operation %lu of %u threads on format %lu, %@, %lu x %lu x %lu, %lu of them, %lu levels, level %lu, slices %lu + %lu", (unsigned long)number, (unsigned long)operation, threads,
                                                (unsigned long)d.pixelFormat, kindOf(as), (unsigned long)d.width, (unsigned long)d.height, (unsigned long)d.depth, (unsigned long)d.arrayLength, (unsigned long)d.mipmapLevelCount,
                                                (unsigned long)level, (unsigned long)sv.location, (unsigned long)sv.length];
    id<MTLComputePipelineState> p = pipeline([sign ? @"i_" : @"u_" stringByAppendingString:kindOf(as)]);
    id<MTLBuffer> sums = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    memset(sums.contents, 0, 16);
    if (of == nil || p == nil) {
        printf("taken: %s: FAILED: %s\n", said.UTF8String, of == nil ? "no view" : "no pipeline");
        return said;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:p];
    [e setTexture:of atIndex:0];
    [e setBytes:asked length:sizeof(asked) atIndex:0];
    [e setBuffer:sums offset:0 atIndex:1];
    [e dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    if (finished(c, said)) {
        piece(@"the numbers that were there", -1, sums.contents, 4);
    }
    for (NSUInteger l = 0; l < d.mipmapLevelCount; l++) {
        for (NSUInteger s = 0; s < d.arrayLength; s++) {
            const NSUInteger lw = levelOf(d.width, l), lh = levelOf(d.height, l), ld = levelOf(d.depth, l);
            NSMutableData *own = [NSMutableData dataWithLength:lw * lh * ld * 4];
            [t getBytes:own.mutableBytes bytesPerRow:lw * 4 bytesPerImage:deep ? lw * lh * 4 : 0 fromRegion:MTLRegionMake3D(0, 0, 0, lw, lh, ld) mipmapLevel:l slice:s];
            piece([NSString stringWithFormat:@"level %lu, slice %lu", (unsigned long)l, (unsigned long)s], -1, own.bytes, own.length);
        }
    }
    return said;
}

/// Both sides' pieces: how many cases differ
static BOOL same(NSString *said, NSData *ours, NSData *theirs)
{
    const uint8_t *a = ours.bytes, *b = theirs.bytes;
    if (ours.length != theirs.length) {
        printf("taken: %s: FAILED: %lu bytes of numbers, not %lu\n", said.UTF8String, (unsigned long)ours.length, (unsigned long)theirs.length);
        return NO;
    }
    for (NSUInteger at = 0; at < ours.length;) {
        struct Piece p;
        memcpy(&p, a + at, sizeof(p));
        at += sizeof(p);
        NSUInteger far = 0, first = 0;
        double most = 0;
        if (p.off < 0) {
            for (uint32_t i = 0; i < p.count; i++) {
                if (a[at + i] != b[at + i] && far++ == 0) {
                    first = i;
                }
            }
        } else {
            for (uint32_t i = 0; i < p.count / 2; i++) {
                _Float16 x, y;
                memcpy(&x, a + at + 2 * i, 2);
                memcpy(&y, b + at + 2 * i, 2);
                const double apart = fabs((double)x - (double)y);
                if (x != y && !(apart <= (double)p.off + (double)p.share * fabs((double)y)) && !(isnan((double)x) && isnan((double)y))) {
                    first = far++ == 0 ? i : first;
                    most = MAX(most, apart);
                }
            }
        }
        if (far != 0) {
            printf("taken: %s: FAILED: %s: %lu of %u apart, the first is number %lu, at most %g\n", said.UTF8String, p.what, (unsigned long)far, p.off < 0 ? p.count : p.count / 2, (unsigned long)first, most);
            return NO;
        }
        at += p.count;
    }
    return YES;
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "taken <folder> <seed> <cases>\n");
            return 2;
        }
        setlinebuf(stdout);
        gReal = getenv("V3DREAL") != NULL;
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_1;
        gLibrary = [gDevice newLibraryWithSource:kSource options:options error:&error];
        if (gLibrary == nil) {
            printf("taken: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        const NSUInteger seed = (NSUInteger)atoi(argv[2]), cases = (NSUInteger)atoi(argv[3]);
        const char *one = getenv("CASE"); // that case alone
        NSUInteger right = 0, tried = 0;
        for (NSUInteger k = 0; k < cases; k++) @autoreleasepool {
            if (one != NULL && k != (NSUInteger)atoi(one)) {
                continue;
            }
            gState = seed * 1000003 + k;
            any();
            gOut = [NSMutableData data];
            NSString *said = k % 4 == 3 ? changes(k) : pixels(k);
            NSString *file = [NSString stringWithFormat:@"%s/%lu-%lu.numbers", argv[1], (unsigned long)seed, (unsigned long)k];
            if (one != NULL) {
                printf("%s\n", said.UTF8String);
            }
            tried++;
            if (gReal) {
                [gOut writeToFile:file atomically:YES];
                right++;
            } else {
                right += same(said, gOut, [NSData dataWithContentsOfFile:file]);
            }
        }
        printf("taken: %lu of %lu cases as this Mac's GPU has them, on %s\n", (unsigned long)right, (unsigned long)tried, gDevice.name.UTF8String);
        return right != tried;
    }
}
