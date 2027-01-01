// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  copies.m
//
//  What a texture holds is written down here beside the GPU, pixel by pixel, while passes, kernels, blits and the processor write textures of all kinds and read them: by the texture itself, a view, another texture
//  over the same surface, buffer or place of a heap, a new one made since. So it does not matter where the driver has the pixels at any time, in the texture's rows, in its copy for sampling or in both: whoever
//  reads finds what was written last. Between that, copies are given back. tools/copies.sh says how it is run.
//
//  copies random <seed> <first group> <how many> [<steps, 40>]    each group in textures of its own; of one that goes wrong the steps are left out that it does not need, and the others said
//  COPIESONLY="heap surface": these kinds of memory alone. COPIESSAYS=1: each step, of all groups. COPIESTHREADS=4: so many groups at a time. COPIESBESIDE=1: another
//  thread looks at the same textures all the time. COPIESWAITS=1: now and then several passes go on with one picture, and others sample it between them. COPIESLARGE=1: large ones alone. COPIESFAILS=1: now and then a job of the GPU fails, before it has drawn anything or after it, or for want of memory
//
//  The driver has a number for what a texture holds (-contentsNumber): the same one again means the same pixels. It is asked when all is done, when something is encoded that has not run, between two jobs of a command
//  buffer, in the name of a pass when its turn has come, and by the other thread before and after it reads. Whenever a number comes again, what is written down has to be what it was.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <simd/simd.h>
#import <objc/runtime.h>
#import <stdatomic.h>

@interface NSObject (Driver)
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds; // the driver's device
@property (readonly, nonatomic) uint64_t contentsNumber; // its textures
@end

/// What the driver asks of a handle for another program's texture
@interface Given : NSObject
@property (nonatomic) IOSurfaceRef ioSurface;
@end
@implementation Given
@end

#pragma mark Chance

static __thread uint64_t gChance;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}
static BOOL in(uint32_t many) { return oneOf(many) == 0; }
static uint32_t someWord(void) { return oneOf(1 << 16) << 16 | oneOf(1 << 16); }

#pragma mark What is written down

enum { kMostSlices = 4, kMostLevels = 3, kMostHandles = 5 };
enum Class { kColours, kDepths, kStencils };

/// One picture of a memory: words, and whether anybody knows them
struct Plane {
    uint32_t *words;
    uint8_t *known;
    NSUInteger stride, width, height; // pixels
};

/// A texture, and which planes of its memory it has
@interface Seen : NSObject {
@public
    id<MTLTexture> texture;
    NSString *name;
    enum Class sort;
    NSUInteger slices, levels, slice, level, x, y; // the first slice and level that it has, and the first pixel of each
    BOOL draws, writes, cpu, wide; // what may be done with it; `wide`: read as whole numbers
    BOOL shut;                     // nobody knows how its bytes are to be made: no buffer goes into it or comes from it
    id<MTLTexture> (^again)(void); // another one over the same memory, or nil
}
@end
@implementation Seen
@end

@interface Place : NSObject {
@public
    struct Plane planes[2][kMostSlices][kMostLevels]; // the second: a stencil
    uint32_t *words;
    uint8_t *known;
    NSMutableArray<Seen *> *handles;
    IOSurfaceRef surface;
    id<MTLBuffer> buffer; // whose words are the first plane's
    NSString *name;
    BOOL ends; // all channels are 0 or 1, which are the same with sRGB's curve and without it: some of its textures have the one, some the other
    NSUInteger count; // of all words
    BOOL written; // since it was made
}
@end
@implementation Place
- (void)dealloc
{
    free(words);
    free(known);
    if (surface != NULL) {
        CFRelease(surface);
    }
}
@end

static struct Plane planeOf(Place *p, Seen *h, NSUInteger slice, NSUInteger level)
{
    struct Plane one = p->planes[h->sort == kStencils][h->slice + slice][h->level + level];
    one.words += h->y * one.stride + h->x;
    one.known += h->y * one.stride + h->x;
    one.width = MAX(h->texture.width >> level, (NSUInteger)1);
    one.height = MAX(h->texture.height >> level, (NSUInteger)1);
    return one;
}

#pragma mark Numbers for what a texture holds

/// Asks for a texture's number when its turn comes: as an event between two jobs, or in the name of the pass that draws into `into`
@interface Asker : NSObject {
@public
    id<MTLTexture> texture;
    uint64_t number;
    NSData *held; // what is written down for that moment
}
- (void)setSignaledValue:(uint64_t)value;
@end
@implementation Asker
- (void)setSignaledValue:(uint64_t)value
{
    number = [(NSObject *)texture contentsNumber];
}
@end

static struct {
    _Atomic uint64_t asked, none, again, turns, out, beside;
} gAsked;
static NSMapTable<id, Asker *> *gInto;                    // who asks when the pass into this picture has its turn
static NSMutableDictionary<NSNumber *, NSString *> *gWhose; // whose picture a number was given for
static NSCountedSet<NSString *> *gKinds;                  // of whose textures numbers were asked, and what came
static NSError *(*gDrawPass)(id, SEL);
static ptrdiff_t gIsReady;

/// In the place of the driver's own -drawPass, which it calls when a job's turn has come (one that is made of several was asked when each of them had its own)
static NSError *drawPass(id job, SEL name)
{
    Asker *asker = nil;
    if (!*((const BOOL *)(__bridge const void *)job + gIsReady)) {
        @synchronized (gInto) {
            for (id texture in [job valueForKey:@"written"]) {
                asker = asker ?: [gInto objectForKey:texture];
            }
        }
    }
    if (asker != nil && asker->number == 0) {
        [asker setSignaledValue:1];
        atomic_fetch_add(&gAsked.turns, asker->number != 0);
    }
    return gDrawPass(job, name);
}

static void listensToJobs(void)
{
    gInto = [NSMapTable weakToStrongObjectsMapTable];
    gWhose = [NSMutableDictionary dictionary];
    gKinds = [NSCountedSet set];
    Class const jobs = NSClassFromString(@"BroadcomV3D71Job");
    Method const method = class_getInstanceMethod(jobs, NSSelectorFromString(@"drawPass"));
    const Ivar ready = class_getInstanceVariable(jobs, "_isReady");
    if (method == NULL || ready == NULL) {
        printf("copies: FAILED: the driver has no -drawPass any more, or no _isReady\n");
        exit(2);
    }
    gIsReady = ivar_getOffset(ready);
    gDrawPass = (NSError * (*)(id, SEL))method_setImplementation(method, (IMP)drawPass);
}

/// The words of a texture that are written down now, and behind them which of them anybody knows
static NSData *heldBy(Place *p, Seen *h)
{
    NSUInteger count = 0, at = 0;
    for (NSUInteger s = 0; s < h->slices; s++) {
        for (NSUInteger l = 0; l < h->levels; l++) {
            const struct Plane plane = planeOf(p, h, s, l);
            count += plane.width * plane.height;
        }
    }
    NSMutableData *all = [NSMutableData dataWithLength:count * 5];
    uint32_t *const words = all.mutableBytes;
    uint8_t *const known = (uint8_t *)(words + count);
    for (NSUInteger s = 0; s < h->slices; s++) {
        for (NSUInteger l = 0; l < h->levels; l++) {
            const struct Plane plane = planeOf(p, h, s, l);
            for (NSUInteger y = 0; y < plane.height; y++, at += plane.width) {
                memcpy(words + at, plane.words + y * plane.stride, plane.width * 4);
                memcpy(known + at, plane.known + y * plane.stride, plane.width);
            }
        }
    }
    return all;
}

/// The first pixel that both know and that is another one, or NSNotFound
static NSUInteger differs(NSData *a, NSData *b)
{
    const NSUInteger count = a.length / 5;
    const uint32_t *const one = a.bytes, *const other = b.bytes;
    const uint8_t *const known = (const uint8_t *)(one + count), *const too = (const uint8_t *)(other + count);
    if (a.length != b.length) {
        return 0;
    }
    for (NSUInteger i = 0; i < count; i++) {
        if (one[i] != other[i] && known[i] && too[i]) {
            return i;
        }
    }
    return NSNotFound;
}

struct Box { NSUInteger x, y, w, h; };

static uint32_t turned(uint32_t c) { return (c & 0xff00ff00) | (c >> 16 & 0xff) | (c & 0xff) << 16; }
/// What a function's red, green, blue and alpha (red in the lowest byte) are in the memory of such a texture, and the other way round
/// (of formats that are not four bytes a pixel the words are what a function reads, of eight bits a channel)
static uint32_t in4(MTLPixelFormat format, uint32_t rgba)
{
    switch (format) {
    case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: return turned(rgba);
    case MTLPixelFormatR8Unorm: return (rgba & 0xff) | 0xff000000;
    case MTLPixelFormatRG8Unorm: return (rgba & 0xffff) | 0xff000000;
    case MTLPixelFormatRGB10A2Unorm: return (rgba & 0xffffff) | ((rgba >> 24) * 3 + 127) / 255 * 85 << 24;
    default: return rgba;
    }
}
/// What is left of a word that goes into such a texture by its bytes
static uint32_t kept(MTLPixelFormat format, uint32_t word)
{
    return format == MTLPixelFormatR8Unorm || format == MTLPixelFormatRG8Unorm || format == MTLPixelFormatRGB10A2Unorm ? in4(format, word) : word;
}
static NSUInteger bytesOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatR8Unorm ? 1 : format == MTLPixelFormatRG8Unorm ? 2 : format == MTLPixelFormatRGBA16Float ? 8 : format == MTLPixelFormatRGBA32Float ? 16 : 4;
}
/// Words into pixels as a program has them in its memory, and back
static void packs(MTLPixelFormat format, const uint32_t *words, NSUInteger count, void *to)
{
    for (NSUInteger k = 0; k < count; k++) {
        const uint32_t c = words[k];
        for (int i = 0; i < 4; i++) {
            const float f = (c >> 8 * i & 0xff) / 255.0f;
            if (format == MTLPixelFormatRGBA16Float) {
                ((__fp16 *)to)[4 * k + i] = (__fp16)f;
            } else if (format == MTLPixelFormatRGBA32Float) {
                ((float *)to)[4 * k + i] = f;
            } else if (format == MTLPixelFormatRGB10A2Unorm) {
                uint32_t *const one = (uint32_t *)to + k;
                *one = (i == 0 ? 0 : *one) | (uint32_t)lrintf(f * (i < 3 ? 1023 : 3)) << 10 * i;
            } else if ((NSUInteger)i < bytesOf(format)) {
                ((uint8_t *)to)[bytesOf(format) * k + (NSUInteger)i] = (uint8_t)(c >> 8 * i);
            }
        }
    }
}
static void unpacks(MTLPixelFormat format, const void *from, NSUInteger count, uint32_t *words)
{
    for (NSUInteger k = 0; k < count; k++) {
        uint32_t c = 0;
        for (int i = 0; i < 4; i++) {
            const NSUInteger bytes = bytesOf(format);
            const float f = format == MTLPixelFormatRGBA16Float ? (float)((const __fp16 *)from)[4 * k + i] : format == MTLPixelFormatRGBA32Float ? ((const float *)from)[4 * k + i]
                : format == MTLPixelFormatRGB10A2Unorm ? (float)(((const uint32_t *)from)[k] >> 10 * i & (i < 3 ? 1023 : 3)) / (i < 3 ? 1023 : 3)
                : (NSUInteger)i < bytes ? ((const uint8_t *)from)[bytes * k + (NSUInteger)i] / 255.0f : i == 3 ? 1 : 0;
            c |= (uint32_t)MIN(MAX(lrintf(f * 255), 0), 255) << 8 * i; // (what is no number at all is 0 or 255)
        }
        words[k] = c;
    }
}
static uint32_t pattern(uint32_t c, NSUInteger x, NSUInteger y, NSUInteger z) { return c + (uint32_t)x * 0x00010307u + (uint32_t)y * 0x00050b0du + (uint32_t)z * 0x11131719u; }
/// A word that may be in such a memory
static uint32_t fit(Place *p, uint32_t word) { return p->ends ? (word >> 7 & 0x01010101u) * 255 : word; }

#pragma mark The GPU

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static NSMutableDictionary<NSString *, id> *gMade;
static NSString *const kFunctions = @
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct V { float4 at [[position]]; float2 uv; };\n"
"struct Quad { float4 to, from; float z; };\n" // left, top, right, bottom, of the frame and of the picture, from 0 to 1
"vertex V corner(uint k [[vertex_id]], constant Quad &q [[buffer(0)]]) { float2 c = float2(k == 1 || k == 2 || k == 4, k == 2 || k == 4 || k == 5); V v; float2 p = mix(q.to.xy, q.to.zw, c);"
" v.at = float4(p.x * 2 - 1, 1 - p.y * 2, q.z, 1); v.uv = mix(q.from.xy, q.from.zw, c); return v; }\n"
"struct Corner { float2 at, from; };\n" // the same as a list, as Core Animation draws: of these the driver knows where a pass looks before it runs
"vertex V corners(uint k [[vertex_id]], constant Corner *all [[buffer(0)]]) { V v; v.at = float4(all[k].at, 0, 1); v.uv = all[k].from; return v; }\n"
"fragment float4 paint(constant float4 &c [[buffer(0)]]) { return c; }\n"
"struct Two { float4 a [[color(0)]]; float4 b [[color(1)]]; };\n"
"fragment Two paint2(constant float4 *c [[buffer(0)]]) { return {c[0], c[1]}; }\n"
"constexpr sampler s(coord::normalized, filter::nearest, mip_filter::nearest);\n"
"struct Where { uint slice, level; float deep; };\n"
"fragment float4 copy2(V v [[stage_in]], texture2d<float> t [[texture(0)]], constant Where &w [[buffer(0)]]) { return t.sample(s, v.uv, level(w.level)); }\n"
"fragment float4 copyA(V v [[stage_in]], texture2d_array<float> t [[texture(0)]], constant Where &w [[buffer(0)]]) { return t.sample(s, v.uv, w.slice, level(w.level)); }\n"
"fragment float4 copy3(V v [[stage_in]], texture3d<float> t [[texture(0)]], constant Where &w [[buffer(0)]]) { return t.sample(s, float3(v.uv, w.deep), level(w.level)); }\n"
"fragment uint copyU(V v [[stage_in]], texture2d<uint> t [[texture(0)]], constant Where &w [[buffer(0)]]) { return t.sample(s, v.uv, level(w.level)).x; }\n"
"fragment float copyD(V v [[stage_in]], depth2d<float> t [[texture(0)]], constant Where &w [[buffer(0)]]) { return t.sample(s, v.uv, level(w.level)); }\n"
"struct Fill { uint4 rect; uint colour, slice, level, ends; };\n"
"static float4 pattern(constant Fill &f, uint x, uint y, uint z) { uint w = f.colour + x * 0x00010307u + y * 0x00050b0du + z * 0x11131719u;"
" return unpack_unorm4x8_to_float(f.ends != 0 ? (w >> 7 & 0x01010101u) * 255 : w); }\n"
"kernel void fill2(texture2d<float, access::write> t [[texture(0)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { uint2 p = at + f.rect.xy; t.write(pattern(f, p.x, p.y, 0), p); }\n"
"struct Writes { texture2d<float, access::write> t [[id(0)]]; };\n"
"kernel void fillB(constant Writes &w [[buffer(2)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { uint2 p = at + f.rect.xy; w.t.write(pattern(f, p.x, p.y, 0), p); }\n"
"kernel void fillBoth(texture2d<float, access::write> t [[texture(0)]], texture2d<float, access::write> u [[texture(1)]], constant Fill *f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
" uint2 p = at + f[0].rect.xy; t.write(pattern(f[0], p.x, p.y, 0), p); if (all(at < f[1].rect.zw)) { u.write(pattern(f[1], at.x, at.y, 0), at); } }\n"
"kernel void inverts(texture2d<float, access::read_write> t [[texture(0)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { uint2 p = at + f.rect.xy; t.write(1 - t.read(p), p); }\n"
"kernel void fillA(texture2d_array<float, access::write> t [[texture(0)]], constant Fill &f [[buffer(0)]], uint3 at [[thread_position_in_grid]]) { uint2 p = at.xy + f.rect.xy;"
" t.write(pattern(f, p.x, p.y, at.z), p, at.z); }\n"
"kernel void fill3(texture3d<float, access::write> t [[texture(0)]], constant Fill &f [[buffer(0)]], uint3 at [[thread_position_in_grid]]) { uint2 p = at.xy + f.rect.xy;"
" t.write(pattern(f, p.x, p.y, at.z), uint3(p, at.z)); }\n"
"kernel void take2(texture2d<float> t [[texture(1)]], texture2d<float, access::write> to [[texture(0)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { uint2 p = at + f.rect.xy;"
" to.write(t.read(p, f.level), p); }\n"
"kernel void read2(texture2d<float> t [[texture(0)]], device uint *to [[buffer(1)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
" to[at.y * f.rect.z + at.x] = pack_float_to_unorm4x8(t.read(at + f.rect.xy, f.level)); }\n"
"struct Held { texture2d<float> t [[id(0)]]; };\n" // in an argument buffer
"kernel void readB(constant Held &h [[buffer(2)]], device uint *to [[buffer(1)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
" to[at.y * f.rect.z + at.x] = pack_float_to_unorm4x8(h.t.read(at + f.rect.xy, f.level)); }\n"
"fragment float4 copyB(V v [[stage_in]], constant Held &h [[buffer(2)]], constant Where &w [[buffer(0)]]) { return h.t.sample(s, v.uv, level(w.level)); }\n"
"kernel void readA(texture2d_array<float> t [[texture(0)]], device uint *to [[buffer(1)]], constant Fill &f [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
" to[at.y * f.rect.z + at.x] = pack_float_to_unorm4x8(t.read(at + f.rect.xy, f.slice, f.level)); }\n"
"kernel void words(device uint *to [[buffer(1)]], constant Fill &f [[buffer(0)]], uint at [[thread_position_in_grid]]) { to[at] = f.colour + at * 0x00010307u; }\n"
"fragment float4 both(V v [[stage_in]], texture2d<float, access::write> t [[texture(0)]], constant Fill &f [[buffer(0)]], constant float4 &c [[buffer(1)]]) { uint2 p = uint2(v.at.xy);"
" if (all(p < f.rect.zw)) { t.write(pattern(f, p.x, p.y, 0), p); } return c; }\n";

struct Quad { simd_float4 to, from; float z; };
struct Corner { simd_float2 at, from; };
struct Where { uint32_t slice, level; float deep; };
struct Fill { simd_uint4 rect; uint32_t colour, slice, level, ends; };

/// `function`: the fragment function; with a + before it the corners come as a list
static id<MTLRenderPipelineState> drawing(NSString *function, MTLPixelFormat first, MTLPixelFormat second, MTLPixelFormat depth, MTLPixelFormat stencil, NSUInteger samples)
{
    @synchronized (gMade) {
    NSString *key = [NSString stringWithFormat:@"%@ %lu %lu %lu %lu %lu", function, (unsigned long)first, (unsigned long)second, (unsigned long)depth, (unsigned long)stencil, (unsigned long)samples];
    if (gMade[key] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        const BOOL listed = [function hasPrefix:@"+"];
        d.vertexFunction = [gLibrary newFunctionWithName:listed ? @"corners" : @"corner"];
        d.fragmentFunction = function == nil ? nil : [gLibrary newFunctionWithName:listed ? [function substringFromIndex:1] : function];
        d.colorAttachments[0].pixelFormat = first;
        d.colorAttachments[1].pixelFormat = second;
        d.depthAttachmentPixelFormat = depth;
        d.stencilAttachmentPixelFormat = stencil;
        d.rasterSampleCount = samples;
        NSError *error = nil;
        gMade[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (gMade[key] == nil) {
            printf("copies: FAILED: no pipeline %s: %s\n", key.UTF8String, error.description.UTF8String);
            exit(2);
        }
    }
    return gMade[key];
    }
}

static id<MTLComputePipelineState> kernel(NSString *function)
{
    @synchronized (gMade) {
    if (gMade[function] == nil) {
        NSError *error = nil;
        gMade[function] = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:function] error:&error];
        if (gMade[function] == nil) {
            printf("copies: FAILED: no kernel %s: %s\n", function.UTF8String, error.description.UTF8String);
            exit(2);
        }
    }
    return gMade[function];
    }
}

#pragma mark A group

@interface World : NSObject {
@public
    id<MTLCommandQueue> queue;
    NSMutableArray<Place *> *places;
    NSMutableArray<id<MTLCommandBuffer>> *waiting; // encoded, not committed
    NSMutableArray<NSMutableArray<void (^)(void)> *> *does; // of each of these what it does to what is written down, and what it reads of it: they may be committed in another order than they were encoded in
    id<MTLCommandBuffer> open;                     // is being encoded
    NSMutableArray<void (^)(void)> *opens;         // the same of this one
    NSMutableArray<BOOL (^)(void)> *looks;         // when all is done: whether what was read is right
    NSMutableArray<NSString *> *steps;
    NSMutableString *wrong;
    BOOL drops;                                    // what is encoded now is never committed, and nothing of it is written down
    int holds;                                     // so many command buffers are encoded before one is committed
    NSUInteger width, height;
    MTLPixelFormat often;                          // half of its textures have this format, as a blit goes only from one to another of the same
    Place *near; // what the step before this one was about, or this one
    BOOL chosen;
    Seen *last;                                    // what a kernel or the processor wrote just now
    Seen *meanwhile;                               // the picture that passes go on with around the one that is encoded now, and its place
    Place *goneOnWith;
    NSMutableDictionary<NSString *, NSData *> *numbers; // what a texture held when it had this number
    NSMutableString *elsewhere;                    // what was wrong on the other thread
}
@end

static __thread struct Box gNarrow; // for the next pass
static __thread NSUInteger gLayers;

static struct Box someRect(NSUInteger w, NSUInteger h)
{
    if (in(3)) {
        return (struct Box){0, 0, w, h};
    }
    struct Box r = {oneOf((uint32_t)w), oneOf((uint32_t)h), 0, 0};
    r.w = 1 + oneOf((uint32_t)MIN(w - r.x, in(2) ? 40 : w));
    r.h = 1 + oneOf((uint32_t)MIN(h - r.y, in(2) ? 40 : h));
    return r;
}

static MTLRegion regionOf(struct Box r) { return MTLRegionMake2D(r.x, r.y, r.w, r.h); }
static simd_float4 part(struct Box r, NSUInteger w, NSUInteger h) { return simd_make_float4((float)r.x / w, (float)r.y / h, (float)(r.x + r.w) / w, (float)(r.y + r.h) / h); }
static simd_float4 floats(uint32_t rgba) { return simd_make_float4((rgba & 0xff) / 255.0f, (rgba >> 8 & 0xff) / 255.0f, (rgba >> 16 & 0xff) / 255.0f, (rgba >> 24) / 255.0f); }
static float depthOf(uint32_t c) { return (float)(c % 257) / 256; }
static uint32_t bitsOf(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

@implementation World

- (void)says:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2)
{
    va_list list;
    va_start(list, format);
    [steps addObject:[[NSString alloc] initWithFormat:format arguments:list]];
    va_end(list);
    if (getenv("COPIESSAYS") != NULL) {
        fprintf(stderr, "    %s%s\n", drops ? "(never committed) " : "", steps.lastObject.UTF8String);
    }
}

- (Place *)place:(NSString *)name words:(NSUInteger)count
{
    Place *p = [Place new];
    p->name = name;
    p->words = calloc(count, 4);
    p->known = calloc(count, 1);
    p->count = count;
    p->handles = [NSMutableArray array];
    [places addObject:p];
    return p;
}

/// Planes one after the other, each without a gap between its rows
- (Place *)place:(NSString *)name width:(NSUInteger)w height:(NSUInteger)h slices:(NSUInteger)slices levels:(NSUInteger)levels stencil:(BOOL)stencil
{
    Place *p = [self place:name words:w * h * slices * 2 * (stencil ? 2 : 1)];
    NSUInteger at = 0;
    for (int kind = 0; kind <= stencil; kind++) {
        for (NSUInteger s = 0; s < slices; s++) {
            for (NSUInteger l = 0; l < levels; l++) {
                const NSUInteger across = MAX(w >> l, (NSUInteger)1), down = MAX(h >> l, (NSUInteger)1);
                p->planes[kind][s][l] = (struct Plane){p->words + at, p->known + at, across, across, down};
                at += across * down;
            }
        }
    }
    return p;
}

- (Seen *)handle:(NSString *)name of:(Place *)p texture:(id<MTLTexture>)texture sort:(enum Class)sort again:(id<MTLTexture> (^)(void))again
{
    if (texture == nil) {
        printf("copies: FAILED: no texture %s %s\n", p->name.UTF8String, name.UTF8String);
        exit(2);
    }
    Seen *h = [Seen new];
    h->texture = texture;
    h->name = [NSString stringWithFormat:@"%@.%@", p->name, name];
    h->sort = sort;
    h->slices = texture.textureType == MTLTextureType3D ? texture.depth : texture.arrayLength;
    h->levels = texture.mipmapLevelCount;
    h->draws = (texture.usage & MTLTextureUsageRenderTarget) != 0 && sort != kStencils;
    h->writes = (texture.usage & MTLTextureUsageShaderWrite) != 0;
    h->cpu = texture.storageMode == MTLStorageModeShared && sort != kStencils;
    h->again = again;
    @synchronized (self) {
        [p->handles addObject:h];
    }
    return h;
}

/// What nobody has written is zeros (of a heap's memory nobody knows)
- (void)zeros:(Place *)p as:(MTLPixelFormat)format
{
    for (int kind = 0; kind < 2; kind++) {
        for (int s = 0; s < kMostSlices; s++) {
            for (int l = 0; l < kMostLevels; l++) {
                const struct Plane plane = p->planes[kind][s][l];
                [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:^(NSUInteger x, NSUInteger y) { return in4(format, 0); }];
            }
        }
    }
    p->written = NO;
}

- (void)isWritten:(struct Plane)plane
{
    for (Place *p in places) {
        p->written |= plane.words >= p->words && plane.words < p->words + p->count;
    }
}

static MTLTextureDescriptor *descriptor(MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger slices, NSUInteger levels, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.textureType = slices > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    d.arrayLength = slices;
    d.mipmapLevelCount = levels;
    d.usage = usage;
    d.storageMode = MTLStorageModeShared;
    return d;
}

/// Views of one slice and level, that kernels and passes take for a plain texture
- (void)view:(Seen *)of in:(Place *)p slice:(NSUInteger)slice level:(NSUInteger)level format:(MTLPixelFormat)format
{
    id<MTLTexture> const whole = of->texture;
    id<MTLTexture> (^again)(void) = ^id<MTLTexture> {
        return [whole newTextureViewWithPixelFormat:format textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(slice, 1)];
    };
    Seen *h = [self handle:[NSString stringWithFormat:@"view%lu%lu", (unsigned long)slice, (unsigned long)level] of:p texture:again() sort:kColours again:again];
    h->slice = slice;
    h->level = level;
    h->wide = format == MTLPixelFormatR32Uint;
    h->shut = of->shut;
    h->cpu &= !h->shut;
    h->draws &= !h->wide;
    h->writes &= !h->wide;
}

- (void)makes:(NSString *)kind
{
    const MTLTextureUsage draws = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, all = draws | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
    const NSUInteger w = width, h = height;
    const MTLPixelFormat rgba = MTLPixelFormatRGBA8Unorm, bgra = MTLPixelFormatBGRA8Unorm, others[] = {MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA32Float, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm},
                         one = in(2) ? often : in(3) ? others[oneOf(5)] : in(2) ? rgba : bgra;
    const BOOL plain = one == rgba || one == bgra;
    if ([kind isEqual:@"own"] || [kind isEqual:@"private"]) {
        Place *p = [self place:kind width:w height:h slices:1 levels:1 stencil:NO];
        MTLTextureDescriptor *d = descriptor(one, w, h, 1, 1, in(3) ? draws | MTLTextureUsagePixelFormatView : all);
        d.storageMode = [kind isEqual:@"own"] ? MTLStorageModeShared : MTLStorageModePrivate;
        Seen *t = [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:d] sort:kColours again:nil];
        if (in(2)) {
            [self view:t in:p slice:0 level:0 format:!plain ? one : in(2) ? MTLPixelFormatR32Uint : one == rgba ? bgra : rgba];
        }
    } else if ([kind isEqual:@"curved"] || [kind isEqual:@"extended"]) { // one that has sRGB's curve and one that has not. An extended one has a copy for each of the two
        Place *p = [self place:kind width:w height:h slices:1 levels:1 stencil:NO];
        const BOOL extended = [kind isEqual:@"extended"], first = in(2);
        const MTLPixelFormat formats[2] = {extended ? MTLPixelFormatBGRA10_XR : plain ? one : bgra, extended ? MTLPixelFormatBGRA10_XR_sRGB : one == rgba ? MTLPixelFormatRGBA8Unorm_sRGB : MTLPixelFormatBGRA8Unorm_sRGB};
        p->ends = YES;
        Seen *t = [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:descriptor(formats[first], w, h, 1, 1, all)] sort:kColours again:nil];
        t->shut = extended;
        t->cpu &= !extended;
        [self view:t in:p slice:0 level:0 format:formats[!first]];
    } else if ([kind isEqual:@"filled"]) { // no pass draws into it: its rows may never be made
        Place *p = [self place:kind width:w height:h slices:1 levels:1 stencil:NO];
        [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:descriptor(one, w, h, 1, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)] sort:kColours again:nil];
    } else if ([kind isEqual:@"array"] || [kind isEqual:@"levels"]) {
        const NSUInteger slices = [kind isEqual:@"array"] ? 3 : 1, levels = slices == 1 || in(2) ? 3 : 1;
        Place *p = [self place:kind width:w height:h slices:slices levels:levels stencil:NO];
        Seen *t = [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:descriptor(one, w, h, slices, levels, all)] sort:kColours again:nil];
        t->writes &= levels == 1 || slices > 1;
        [self view:t in:p slice:oneOf((uint32_t)slices) level:oneOf((uint32_t)levels) format:one];
        [self view:t in:p slice:oneOf((uint32_t)slices) level:oneOf((uint32_t)levels) format:one];
    } else if ([kind isEqual:@"deep"]) {
        Place *p = [self place:kind width:w height:h slices:3 levels:1 stencil:NO];
        MTLTextureDescriptor *d = descriptor(one, w, h, 1, 1, all);
        d.textureType = MTLTextureType3D;
        d.depth = 3;
        [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:d] sort:kColours again:nil];
    } else if ([kind isEqual:@"heap"] || [kind isEqual:@"heaparray"]) {
        const NSUInteger slices = [kind isEqual:@"heap"] ? 1 : 3, levels = in(3) ? 3 : 1;
        Place *p = [self place:kind width:w height:h slices:slices levels:levels stencil:NO];
        MTLTextureDescriptor *d = descriptor(one, w, h, slices, levels, all);
        const MTLSizeAndAlign needs = [gDevice heapTextureSizeAndAlignWithDescriptor:d];
        MTLHeapDescriptor *room = [MTLHeapDescriptor new];
        room.type = MTLHeapTypePlacement;
        room.storageMode = MTLStorageModeShared;
        room.hazardTrackingMode = MTLHazardTrackingModeTracked;
        room.size = needs.size + 65536;
        id<MTLHeap> heap = [gDevice newHeapWithDescriptor:room];
        MTLTextureDescriptor *deep = [d copy]; // (MoltenVK draws into the planes of a texture of three dimensions by an array over the same memory)
        if (slices > 1 && levels == 1 && in(2)) {
            deep.arrayLength = 1;
            deep.textureType = MTLTextureType3D;
            deep.depth = slices;
        }
        id<MTLTexture> (^again)(void) = ^id<MTLTexture> { return [heap newTextureWithDescriptor:d offset:0]; };
        id<MTLTexture> (^other)(void) = ^id<MTLTexture> { return [heap newTextureWithDescriptor:deep offset:0]; };
        Seen *t = [self handle:@"one" of:p texture:again() sort:kColours again:again];
        [self handle:deep.textureType == MTLTextureType3D ? @"deep" : @"two" of:p texture:other() sort:kColours again:other];
        if (slices > 1) {
            [self view:t in:p slice:oneOf(3) level:0 format:one];
        }
    } else if ([kind isEqual:@"shared"] || [kind isEqual:@"sharedstencil"]) { // for other programs: two textures over one surface, each with all levels and slices
        const BOOL both = [kind isEqual:@"sharedstencil"];
        const NSUInteger slices = !both && in(2) ? 3 : 1, levels = !both && in(2) ? 3 : 1;
        Place *p = [self place:kind width:w height:h slices:slices levels:levels stencil:both];
        MTLTextureDescriptor *d = descriptor(both ? MTLPixelFormatDepth32Float_Stencil8 : one, w, h, slices, levels, both ? draws | MTLTextureUsagePixelFormatView : all);
        d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> const first = [gDevice newSharedTextureWithDescriptor:d];
        id<MTLTexture> (^again)(void) = ^id<MTLTexture> { 
            Given *handle = [Given new]; // (Metal's own finds no device that is not in the kernel)
            handle.ioSurface = first.iosurface;
            return [gDevice newSharedTextureWithHandle:(MTLSharedTextureHandle *)(id)handle];
        };
        for (int k = 0; k < 2; k++) {
            Seen *t = [self handle:k == 0 ? @"one" : @"two" of:p texture:k == 0 ? first : again() sort:both ? kDepths : kColours again:k == 0 ? nil : again];
            if (both) {
                Seen *s = [self handle:k == 0 ? @"numbers" : @"numbers2" of:p texture:[t->texture newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8] sort:kStencils again:nil];
                s->wide = YES;
            } else {
                [self view:t in:p slice:oneOf((uint32_t)slices) level:oneOf((uint32_t)levels) format:one];
            }
        }
    } else if ([kind isEqual:@"surfacewide"]) { // each of the two has a copy with the curve and one without it, and they share these
        const NSUInteger stride = (w * 8 + 63) / 64 * 8 + 8;
        const IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @8, (id)kIOSurfaceBytesPerRow : @(stride * 8),
                                                                                  (id)kIOSurfacePixelFormat : @((unsigned)'w40a')});
        Place *p = [self place:kind width:w height:h slices:1 levels:1 stencil:NO];
        p->ends = YES;
        const BOOL halves = in(3);
        const MTLPixelFormat formats[2] = {halves ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA10_XR, halves ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA10_XR_sRGB};
        for (int k = 0; k < 2; k++) {
            const MTLPixelFormat format = formats[k];
            id<MTLTexture> (^again)(void) = ^id<MTLTexture> { return [gDevice newTextureWithDescriptor:descriptor(format, w, h, 1, 1, all) iosurface:surface plane:0]; };
            Seen *t = [self handle:k == 0 ? @"one" : @"two" of:p texture:again() sort:kColours again:again];
            t->shut = !halves;
            t->cpu &= halves;
            [self view:t in:p slice:0 level:0 format:formats[in(2)]];
        }
        p->surface = surface;
    } else if ([kind isEqual:@"surface"]) {
        const NSUInteger stride = (w * 4 + 63) / 64 * 16 + 16;
        const IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfaceBytesPerRow : @(stride * 4),
                                                                                  (id)kIOSurfacePixelFormat : @((unsigned)'BGRA')});
        Place *p = [self place:kind words:stride * h];
        p->planes[0][0][0] = (struct Plane){p->words, p->known, stride, w, h};
        p->surface = surface;
        id<MTLTexture> (^again)(MTLPixelFormat, NSUInteger, MTLTextureUsage) = ^(MTLPixelFormat format, NSUInteger across, MTLTextureUsage usage) {
            return [gDevice newTextureWithDescriptor:descriptor(format, across, h, 1, 1, usage) iosurface:surface plane:0];
        };
        [self handle:@"one" of:p texture:again(bgra, w, all) sort:kColours again:^{ return again(bgra, w, all); }];
        p->ends = in(3);
        const MTLPixelFormat its = p->ends ? MTLPixelFormatBGRA8Unorm_sRGB : bgra;
        [self handle:@"two" of:p texture:again(its, w, draws) sort:kColours again:^{ return again(its, w, draws); }];
        if (in(2)) {
            [self handle:@"narrow" of:p texture:again(bgra, w - 7, all) sort:kColours again:^{ return again(bgra, w - 7, all); }];
        } else {
            Seen *n = [self handle:@"numbers" of:p texture:again(MTLPixelFormatR32Uint, w, MTLTextureUsageShaderRead) sort:kColours again:^{ return again(MTLPixelFormatR32Uint, w, MTLTextureUsageShaderRead); }];
            n->wide = YES;
        }
        if (in(2) && !p->ends) { // and the surface's memory as a buffer, with a texture over that
            id<MTLBuffer> bytes = [gDevice newBufferWithBytesNoCopy:IOSurfaceGetBaseAddress(surface) length:IOSurfaceGetAllocSize(surface) options:MTLResourceStorageModeShared deallocator:nil];
            p->buffer = bytes;
            if (bytes != nil) {
                id<MTLTexture> (^over)(void) = ^{ return [bytes newTextureWithDescriptor:descriptor(bgra, w, h, 1, 1, draws) offset:0 bytesPerRow:stride * 4]; };
                [self handle:@"over" of:p texture:over() sort:kColours again:over];
            }
        }
    } else if ([kind isEqual:@"buffer"]) {
        const NSUInteger stride = (w * 4 + 255) / 256 * 64, skipped = in(2) ? 0 : 5;
        const MTLPixelFormat flat = plain ? one : bgra;
        Place *p = [self place:kind words:stride * h];
        p->planes[0][0][0] = (struct Plane){p->words, p->known, stride, w, h};
        id<MTLBuffer> bytes = nil;
        if (in(2)) {
            MTLHeapDescriptor *room = [MTLHeapDescriptor new];
            room.storageMode = MTLStorageModeShared;
            room.hazardTrackingMode = MTLHazardTrackingModeTracked;
            room.size = stride * h * 4 + 65536;
            bytes = [[gDevice newHeapWithDescriptor:room] newBufferWithLength:stride * h * 4 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked];
        } else {
            bytes = [gDevice newBufferWithLength:stride * h * 4 options:MTLResourceStorageModeShared];
        }
        p->buffer = bytes;
        [self handle:@"one" of:p texture:[bytes newTextureWithDescriptor:descriptor(flat, w, h, 1, 1, all & ~MTLTextureUsagePixelFormatView) offset:0 bytesPerRow:stride * 4] sort:kColours again:^{
            return [bytes newTextureWithDescriptor:descriptor(flat, w, h, 1, 1, all & ~MTLTextureUsagePixelFormatView) offset:0 bytesPerRow:stride * 4];
        }];
        id<MTLTexture> (^again)(void) = ^{ return [bytes newTextureWithDescriptor:descriptor(flat, w, h - skipped, 1, 1, all & ~MTLTextureUsagePixelFormatView) offset:skipped * stride * 4 bytesPerRow:stride * 4]; };
        Seen *t = [self handle:@"two" of:p texture:again() sort:kColours again:again];
        t->y = skipped;
    } else if ([kind isEqual:@"depth"] || [kind isEqual:@"stencil"]) {
        const BOOL both = [kind isEqual:@"stencil"];
        Place *p = [self place:kind width:w height:h slices:1 levels:1 stencil:both];
        MTLTextureDescriptor *d = descriptor(both ? MTLPixelFormatDepth32Float_Stencil8 : MTLPixelFormatDepth32Float, w, h, 1, 1, draws | MTLTextureUsagePixelFormatView);
        d.storageMode = MTLStorageModePrivate;
        Seen *t = [self handle:@"it" of:p texture:[gDevice newTextureWithDescriptor:d] sort:kDepths again:nil];
        if (both) {
            Seen *s = [self handle:@"numbers" of:p texture:[t->texture newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8] sort:kStencils again:nil];
            s->wide = YES;
        }
    }
}

- (void)makesSome:(NSString *)kind
{
    [self makes:kind];
    Place *const p = places.lastObject;
    if (![kind hasPrefix:@"heap"] && !p->handles[0]->shut) {
        [self zeros:p as:p->handles[0]->texture.pixelFormat];
    }
}

/// A texture had this number when it held that
- (void)number:(uint64_t)number of:(Seen *)h in:(Place *)p is:(NSData *)held when:(NSString *)when
{
    NSString *const key = [NSString stringWithFormat:@"%p %llu", h, number];
    NSData *const before = number != 0 ? numbers[key] : nil;
    atomic_fetch_add(&gAsked.asked, 1);
    @synchronized (gKinds) {
        [gKinds addObject:[NSString stringWithFormat:@"%@ %@: %@", h->name, when, number == 0 ? @"not known" : before != nil ? @"as before" : @"new"]];
    }
    if (number == 0 || held == nil) {
        atomic_fetch_add(&gAsked.none, 1);
        return;
    }
    const NSUInteger at = before != nil ? differs(before, held) : NSNotFound;
    if (at != NSNotFound) {
        [wrong appendFormat:@"%@ %@: number %llu again, but pixel %lu is 0x%08x and was 0x%08x; ", h->name, when, number, (unsigned long)at, ((const uint32_t *)held.bytes)[at], ((const uint32_t *)before.bytes)[at]];
    }
    atomic_fetch_add(&gAsked.again, before != nil);
    numbers[key] = before ?: held;
    NSString *const whose = [NSString stringWithFormat:@"%p", p];
    @synchronized (gWhose) {
        NSString *const first = gWhose[@(number)];
        if (first != nil && ![first isEqual:whose]) {
            [wrong appendFormat:@"%@ %@: number %llu is another texture's; ", h->name, when, number];
        }
        gWhose[@(number)] = whose;
    }
}

/// Whether two answers for what one texture holds may stand beside each other, with nothing that writes there between them: the same number, always. But for a surface nobody knows it while a pass or a kernel
/// writes into any surface of the process, which another group's may do at any moment: then one of them may be 0. Never two that are both a number: that would be two contents
static BOOL agree(id<MTLTexture> texture, uint64_t one, uint64_t other)
{
    const BOOL others = texture.iosurface != NULL && getenv("COPIESTHREADS") != NULL && (one == 0 || other == 0);
    atomic_fetch_add(&gAsked.beside, one != other && others);
    return one == other || others;
}

/// Of every texture, with nothing that runs
- (void)numbersOfAll:(NSString *)when
{
    // Of these it is always known, once somebody has written there. (Not of a buffer's, of one with a stencil or of a format that has a part of its own; and of a heap's not while another one owes it rows)
    static NSSet<NSString *> *always;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ always = [NSSet setWithObjects:@"own", @"private", @"curved", @"filled", @"array", @"levels", @"deep", @"depth", @"shared", @"surface", nil]; });
    NSMutableSet<NSString *> *const now = [NSMutableSet set];
    for (Place *p in places) {
        for (Seen *h in p->handles) {
            NSObject *const texture = (NSObject *)h->texture;
            const uint64_t number = [texture contentsNumber];
            [self number:number of:h in:p is:number != 0 ? heldBy(p, h) : nil when:when];
            const uint64_t parents = h->texture.parentTexture != nil && h->texture.buffer == nil ? [(NSObject *)h->texture.parentTexture contentsNumber] : number, again = [texture contentsNumber];
            if (!agree(h->texture, number, parents)) {
                [wrong appendFormat:@"%@ %@: a view has another number than its parent, %llu and not %llu; ", h->name, when, number, parents];
            }
            if (!agree(h->texture, number, again)) {
                [wrong appendFormat:@"%@ %@: asked twice, two numbers, %llu and %llu; ", h->name, when, number, again];
            }
            // (Of a surface's not while another group's pass draws into any surface, nor where the ends of its writes are not seen)
            const BOOL maybe = h->texture.iosurface != NULL && (getenv("V3DSEEDONLY") != NULL || getenv("COPIESTHREADS") != NULL);
            if (number == 0 && p->written && [always containsObject:p->name] && h->texture.buffer == nil && !maybe) {
                [wrong appendFormat:@"%@ %@: nobody writes there, and what it holds is not known; ", h->name, when];
            }
            [now addObject:[NSString stringWithFormat:@"%p %llu", h, number]];
        }
    }
    for (NSString *key in numbers.allKeys) { // (no number ever comes back)
        if (![now containsObject:key]) {
            numbers[key] = nil;
        }
    }
}

/// Between the jobs that are encoded now and those that come next
- (void)numberInBetween
{
    if (open == nil || drops) {
        return;
    }
    Place *const p = places[oneOf((uint32_t)places.count)];
    Seen *const h = p->handles[oneOf((uint32_t)p->handles.count)];
    Asker *const asker = [Asker new];
    asker->texture = h->texture;
    [open encodeSignalEvent:(id)asker value:1];
    [self says:@"  and the number of %@ is asked between two jobs", h->name];
    [self asks:asker of:h in:p when:@"between two jobs"];
}

- (void)asks:(Asker *)asker of:(Seen *)h in:(Place *)p when:(NSString *)when
{
    World *const world = self; // (which has these blocks until all is done, and no longer)
    [self later:^{ asker->held = heldBy(p, h); }];
    if (!drops) {
        [looks addObject:^BOOL {
            [world number:asker->number of:h in:p is:asker->held when:when];
            return YES;
        }];
    }
}

- (id<MTLCommandBuffer>)now
{
    if (open == nil) {
        open = [queue commandBuffer];
        opens = [NSMutableArray array];
    }
    return open;
}

/// What the command buffer that is encoded now does to what is written down; without one: now
- (void)later:(void (^)(void))block
{
    if (!drops) {
        open != nil ? [opens addObject:block] : block();
    }
}

/// The command buffer that is encoded ends, and all that wait are committed if there are enough
- (void)closes:(BOOL)all
{
    if (open != nil) {
        if (!drops) {
            [waiting addObject:open];
            [does addObject:opens];
        }
        open = nil;
        opens = nil;
    }
    if (all || (int)waiting.count > holds) {
        if (waiting.count > 1 && in(3)) {
            const NSUInteger k = oneOf((uint32_t)waiting.count - 1);
            [waiting exchangeObjectAtIndex:k withObjectAtIndex:waiting.count - 1];
            [does exchangeObjectAtIndex:k withObjectAtIndex:does.count - 1];
            [self says:@"  of %lu command buffers that wait, the last is committed in the place of number %lu, and that one last", waiting.count, k];
        }
        if (waiting.count != 0) {
            [self numbersOfAll:@"with something encoded that has not run"];
        }
        for (NSUInteger k = 0; k < waiting.count; k++) {
            for (void (^one)(void) in does[k]) {
                one();
            }
            [waiting[k] commit];
        }
        [does removeAllObjects];
        BOOL failed = NO;
        for (id<MTLCommandBuffer> b in waiting) {
            [b waitUntilCompleted];
            if (b.status != MTLCommandBufferStatusCompleted && getenv("COPIESFAILS") != NULL) {
                failed = YES;
            } else if (b.status != MTLCommandBufferStatusCompleted) {
                [wrong appendFormat:@"a command buffer failed: %@; ", b.error.localizedDescription];
            }
        }
        [waiting removeAllObjects];
        if (failed) { // nobody knows what is anywhere, until it is written again
            [self says:@"  a job failed"];
            const BOOL dropped = drops; // (what is encoded now)
            drops = NO;
            for (Place *p in places) {
                for (NSUInteger i = 0; i < 2 * kMostSlices * kMostLevels; i++) {
                    const struct Plane plane = p->planes[i / (kMostSlices * kMostLevels)][i / kMostLevels % kMostSlices][i % kMostLevels];
                    [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:nil];
                }
            }
            drops = dropped;
        }
        if (failed) {
            [numbers removeAllObjects]; // (what is written down is that nobody knows, and some of it nobody has touched)
            for (Place *p in places) {
                p->written = NO;
            }
        }
        for (BOOL (^look)(void) in failed ? nil : looks) {
            look();
        }
        [looks removeAllObjects];
        [self numbersOfAll:@"when all is done"];
    }
}

/// Writes down pixels, unless what writes them is never committed
- (void)writes:(struct Plane)plane rect:(struct Box)r by:(uint32_t (^)(NSUInteger x, NSUInteger y))word
{
    [self later:^{
        word != nil ? [self isWritten:plane] : (void)0; // (else it may only have been thrown away)
        for (NSUInteger y = r.y; y < r.y + r.h; y++) {
            for (NSUInteger x = r.x; x < r.x + r.w; x++) {
                const NSUInteger at = y * plane.stride + x;
                plane.known[at] = word != nil;
                plane.words[at] = word != nil ? word(x, y) : 0;
            }
        }
    }];
}

/// Pixels go from one to another, as such words
- (void)copies:(struct Plane)from rect:(struct Box)f into:(struct Plane)to at:(struct Box)r as:(uint32_t (^)(uint32_t))word
{
    [self later:^{
        [self isWritten:to];
        for (NSUInteger y = 0; y < r.h; y++) {
            for (NSUInteger x = 0; x < r.w; x++) {
                const NSUInteger into = (r.y + y) * to.stride + r.x + x, at = (f.y + y) * from.stride + f.x + x;
                to.words[into] = word != nil ? word(from.words[at]) : from.words[at];
                to.known[into] = from.known[at];
            }
        }
    }];
}

/// `words` has `stride` words a row and is to be, when all is done, what is written down of the rectangle now
- (void)expects:(struct Plane)plane rect:(struct Box)r by:(NSString *)what as:(uint32_t (^)(uint32_t))seen in:(const uint32_t * (^)(void))words stride:(NSUInteger)stride
{
    NSMutableString *said = wrong;
    const NSUInteger step = steps.count;
    [self later:^{
    NSMutableData *right = [NSMutableData dataWithLength:r.w * r.h * 5];
    uint32_t *all = right.mutableBytes;
    uint8_t *known = (uint8_t *)(all + r.w * r.h);
    for (NSUInteger y = 0; y < r.h; y++) {
        for (NSUInteger x = 0; x < r.w; x++) {
            const NSUInteger at = (r.y + y) * plane.stride + r.x + x;
            all[y * r.w + x] = seen != nil ? seen(plane.words[at]) : plane.words[at];
            known[y * r.w + x] = plane.known[at];
        }
    }
    [self->looks addObject:^BOOL {
        const uint32_t *got = words(), *want = right.bytes;
        const uint8_t *is = (const uint8_t *)(want + r.w * r.h);
        NSUInteger count = 0, firstX = 0, firstY = 0;
        uint32_t has = 0, should = 0;
        for (NSUInteger y = 0; y < r.h; y++) {
            for (NSUInteger x = 0; x < r.w; x++) {
                if (is[y * r.w + x] && got[y * stride + x] != want[y * r.w + x] && count++ == 0) {
                    firstX = x, firstY = y, has = got[y * stride + x], should = want[y * r.w + x];
                }
            }
        }
        if (count != 0) {
            [said appendFormat:@"step %lu, %@: %lu of %lu pixels are wrong, the first at %lu, %lu: %08x and not %08x; ", (unsigned long)step, what, (unsigned long)count, (unsigned long)(r.w * r.h),
                               (unsigned long)(r.x + firstX), (unsigned long)(r.y + firstY), has, should];
        }
        return count == 0;
    }];
    }];
}

- (Seen *)some:(BOOL (^)(Seen *))can of:(Place *__strong *)place
{
    NSMutableArray<NSArray *> *all = [NSMutableArray array];
    for (Place *p in places) {
        for (Seen *h in p->handles) {
            if (can(h)) {
                [all addObject:@[p, h]];
            }
        }
    }
    if (all.count == 0) {
        return nil;
    }
    NSArray *one = all[oneOf((uint32_t)all.count)];
    for (int tries = near != nil && !chosen && in(2) ? 8 : 0; tries > 0 && one[0] != near; tries--) { // the memory that the step before this one was about: what one leaves behind the next one finds
        one = all[oneOf((uint32_t)all.count)];
    }
    near = chosen ? near : one[0];
    chosen = YES;
    *place = one[0];
    return one[1];
}

- (id<MTLRenderCommandEncoder>)into:(Seen *)h slice:(NSUInteger)slice level:(NSUInteger)level load:(MTLLoadAction)load clear:(uint32_t)rgba
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *a = p.colorAttachments[0];
    const simd_float4 c = floats(rgba);
    a.texture = h->texture;
    a.level = level;
    h->texture.textureType == MTLTextureType3D ? (a.depthPlane = slice) : (a.slice = slice);
    a.loadAction = load;
    a.storeAction = MTLStoreActionStore;
    a.clearColor = MTLClearColorMake(c.x, c.y, c.z, c.w);
    p.renderTargetWidth = gNarrow.w; // 0: all of it
    p.renderTargetHeight = gNarrow.h;
    p.renderTargetArrayLength = gLayers;
    gNarrow = (struct Box){0};
    gLayers = 0;
    return [[self now] renderCommandEncoderWithDescriptor:p];
}

- (void)draw:(id<MTLRenderCommandEncoder>)e rect:(struct Box)r of:(struct Plane)plane from:(struct Box)f of:(struct Plane)other z:(float)z
{
    const struct Quad q = {part(r, plane.width, plane.height), other.width != 0 ? part(f, other.width, other.height) : simd_make_float4(0, 0, 0, 0), z};
    [e setVertexBytes:&q length:sizeof(q) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

/// Whether a job that writes this slice and level of the one may read the other: of another memory, or other slices and levels
static BOOL apart(Place *p, Seen *h, NSUInteger slice, NSUInteger level, Place *q, Seen *from)
{
    const NSUInteger s = h->slice + slice, l = h->level + level;
    return p != q || (([p->name isEqual:@"array"] || [p->name isEqual:@"levels"]) && (s < from->slice || s >= from->slice + from->slices || l < from->level || l >= from->level + from->levels));
}

static NSString *copying(Seen *h)
{
    return h->sort == kDepths ? @"copyD" : h->wide ? @"copyU" : h->texture.textureType == MTLTextureType3D ? @"copy3" : h->texture.textureType == MTLTextureType2DArray ? @"copyA" : @"copy2";
}
static MTLPixelFormat seenAs(Seen *h) { return h->sort == kDepths ? MTLPixelFormatR32Float : h->wide ? MTLPixelFormatR32Uint : MTLPixelFormatRGBA8Unorm; }

- (void)samples:(Seen *)h slice:(NSUInteger)slice level:(NSUInteger)level by:(id<MTLRenderCommandEncoder>)e
{
    const struct Where where = {(uint32_t)slice, (uint32_t)level, ((float)slice + 0.5f) / h->slices};
    [e setFragmentTexture:h->texture atIndex:0];
    [e setFragmentBytes:&where length:sizeof(where) atIndex:0];
}

/// An argument buffer with this texture in it; now and then only just before the command buffer is committed, and with another one until then
- (id<MTLBuffer>)argumentsWith:(id<MTLTexture>)texture of:(NSString *)function
{
    id<MTLArgumentEncoder> e = [[gLibrary newFunctionWithName:function] newArgumentEncoderWithBufferIndex:2];
    id<MTLBuffer> buffer = [gDevice newBufferWithLength:MAX(e.encodedLength, (NSUInteger)16) options:MTLResourceStorageModeShared];
    [e setArgumentBuffer:buffer offset:0];
    if (in(3)) {
        [self says:@"  (which is put into its argument buffer when it is committed)"];
        [e setTexture:[gDevice newTextureWithDescriptor:descriptor(texture.pixelFormat, 8, 8, 1, 1, texture.usage)] atIndex:0];
        [self later:^{ [e setTexture:texture atIndex:0]; }];
    } else {
        [e setTexture:texture atIndex:0];
    }
    return buffer;
}

/// A pass draws some of it into a picture of its own
- (void)looksAt:(Seen *)h of:(Place *)p slice:(NSUInteger)slice level:(NSUInteger)level rect:(struct Box)r
{
    const struct Plane plane = planeOf(p, h, slice, level), frame = {.width = r.w, .height = r.h};
    MTLTextureDescriptor *d = descriptor(seenAs(h), r.w, r.h, 1, 1, MTLTextureUsageRenderTarget);
    id<MTLTexture> const to = [gDevice newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = to;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [[self now] renderCommandEncoderWithDescriptor:pass];
    const BOOL held = [copying(h) isEqual:@"copy2"] && in(4);
    NSString *const function = held ? @"copyB" : copying(h);
    [e setRenderPipelineState:drawing(meanwhile != nil ? [@"+" stringByAppendingString:function] : function, seenAs(h), 0, 0, 0, 1)];
    if (held) {
        const struct Where where = {(uint32_t)slice, (uint32_t)level, 0.5f};
        [e setFragmentBytes:&where length:sizeof(where) atIndex:0];
        [e setFragmentBuffer:[self argumentsWith:h->texture of:@"readB"] offset:0 atIndex:2];
        [e useResource:h->texture usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
    } else {
        [self samples:h slice:slice level:level by:e];
    }
    if (meanwhile != nil) {
        const simd_float4 from = part(r, plane.width, plane.height);
        struct Corner list[6];
        for (int k = 0; k < 6; k++) {
            const float x = k == 1 || k == 2 || k == 4, y = k == 2 || k == 4 || k == 5;
            list[k] = (struct Corner){{x * 2 - 1, 1 - y * 2}, {x != 0 ? from.z : from.x, y != 0 ? from.w : from.y}};
        }
        [e setVertexBytes:list length:sizeof(list) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    } else {
        [self draw:e rect:(struct Box){0, 0, r.w, r.h} of:frame from:r of:plane z:0];
    }
    [e endEncoding];
    Asker *const asker = [Asker new];
    Seen *const whose = meanwhile ?: h; // (of the picture that others go on with nobody knows it until they have drawn)
    asker->texture = whose->texture;
    @synchronized (gInto) {
        [gInto setObject:asker forKey:to];
    }
    [self asks:asker of:whose in:meanwhile != nil ? goneOnWith : p when:meanwhile != nil ? @"when the turn of a pass came between those that go on with it" : @"when the turn of a pass came that samples it"];
    const MTLPixelFormat format = h->texture.pixelFormat;
    NSMutableData *bytes = [NSMutableData dataWithLength:r.w * r.h * 4];
    [self expects:plane rect:r by:[h->name stringByAppendingString:@" as a pass samples it"] as:^(uint32_t word) { return in4(format, word); } in:^{
        [to getBytes:bytes.mutableBytes bytesPerRow:r.w * 4 fromRegion:MTLRegionMake2D(0, 0, r.w, r.h) mipmapLevel:0];
        return (const uint32_t *)bytes.bytes;
    } stride:r.w];
}

/// Several passes go on with one picture, and between them others sample it or have nothing to do with it: so the first ones wait for the last
- (void)goesOn
{
    Place *p = nil;
    Seen *const h = [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours && t->slices == 1 && t->levels == 1 && (t->texture.usage & MTLTextureUsageShaderRead) != 0); } of:&p];
    if (h == nil) {
        return;
    }
    const struct Plane plane = planeOf(p, h, 0, 0);
    const MTLPixelFormat format = h->texture.pixelFormat;
    for (uint32_t k = 2 + oneOf(3), first = k; k > 0; k--) {
        const BOOL clears = k == first && in(3);
        uint32_t colour = fit(p, someWord());
        id<MTLRenderCommandEncoder> e = [self into:h slice:0 level:0 load:clears ? MTLLoadActionClear : MTLLoadActionLoad clear:colour];
        [self says:@"a pass goes on with %@%s", h->name, clears ? ", cleared" : ""];
        if (clears) {
            [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:^(NSUInteger x, NSUInteger y) { return in4(format, colour); }];
        }
        for (uint32_t draws = 1 + oneOf(2); draws > 0; draws--) {
            const struct Box r = someRect(plane.width, plane.height);
            const uint32_t c = fit(p, someWord());
            const simd_float4 paint = floats(c);
            [e setRenderPipelineState:drawing(@"paint", format, 0, 0, 0, 1)];
            [e setFragmentBytes:&paint length:sizeof(paint) atIndex:0];
            [self draw:e rect:r of:plane from:r of:(struct Plane){0} z:0];
            [self says:@"  paints %lu %lu %lu %lu", r.x, r.y, r.w, r.h];
            [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return in4(format, c); }];
        }
        [e endEncoding];
        for (uint32_t others = k > 1 ? 1 + oneOf(2) : 0; others > 0; others--) {
            Place *q = nil;
            Seen *const other = in(3) ? [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && (t->texture.usage & MTLTextureUsageShaderRead) != 0); } of:&q] : h;
            q = q ?: p;
            const NSUInteger s = oneOf((uint32_t)other->slices), l = oneOf((uint32_t)other->levels);
            const struct Plane its = planeOf(q, other, s, l);
            const struct Box r = someRect(its.width, its.height);
            meanwhile = h;
            goneOnWith = p;
            [self looksAt:other of:q slice:s level:l rect:r];
            meanwhile = nil;
            [self says:@"  meanwhile a pass samples %lu %lu %lu %lu of %@", r.x, r.y, r.w, r.h, other->name];
        }
    }
}

/// Everything that somebody writes: each step has chances of its own, so that others may be left out
- (void)step
{
    Place *p = nil, *q = nil;
    chosen = NO;
    if (in(8)) {
        [self closes:NO];
    }
    if (last != nil && last->again != nil && in(4)) { // it goes with what it has, and is there for the others
        id<MTLTexture> const made = last->again();
        @synchronized (self) {
            last->texture = made;
        }
        [self says:@"%@ is a new texture at once", last->name];
    }
    last = nil;
    if (getenv("COPIESWAITS") != NULL && in(8)) {
        [self goesOn];
        return;
    }
    const uint32_t what = oneOf(100);
    uint32_t colour = someWord();
    if (what < 24) { // a pass, of rectangles or whole
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours); } of:&p];
        if (h == nil) {
            return;
        }
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const MTLPixelFormat format = h->texture.pixelFormat;
        const struct Box whole = {0, 0, plane.width, plane.height};
        const uint32_t load = oneOf(4);
        colour = fit(p, colour);
        if (h->slices > 1 && h->texture.textureType == MTLTextureType2DArray && load == 0 && in(2)) {
            gLayers = h->slices;
            [[self into:h slice:0 level:level load:MTLLoadActionClear clear:colour] endEncoding];
            [self says:@"a pass clears all slices of %@ level %lu", h->name, (unsigned long)level];
            for (NSUInteger s = 0; s < h->slices; s++) {
                [self writes:planeOf(p, h, s, level) rect:whole by:^(NSUInteger x, NSUInteger y) { return in4(format, colour); }];
            }
            return;
        }
        gNarrow = load == 0 && in(4) ? (struct Box){0, 0, 1 + oneOf((uint32_t)plane.width), 1 + oneOf((uint32_t)plane.height)} : (struct Box){0};
        const struct Box narrow = gNarrow;
        id<MTLRenderCommandEncoder> e = [self into:h slice:slice level:level load:load == 0 ? MTLLoadActionClear : load == 1 && in(2) ? MTLLoadActionDontCare : MTLLoadActionLoad clear:colour];
        [self says:@"a pass into %@ slice %lu level %lu, %s", h->name, (unsigned long)slice, (unsigned long)level, load == 0 ? "cleared" : "loaded or not"];
        if (narrow.w != 0) { // a pass that is smaller than the picture: nobody knows what is beyond it as far as its last tiles go, but that is as it was
            const struct Box tiles = {0, 0, MIN((narrow.w + 63) / 64 * 64, plane.width), MIN((narrow.h + 63) / 64 * 64, plane.height)};
            [self says:@"  no more than %lu x %lu of it", narrow.w, narrow.h];
            [self writes:plane rect:tiles by:nil];
            [self writes:plane rect:narrow by:^(NSUInteger x, NSUInteger y) { return in4(format, colour); }];
            [e endEncoding];
            return;
        }
        if (load == 0) {
            [self writes:plane rect:whole by:^(NSUInteger x, NSUInteger y) { return in4(format, colour); }];
        } else if (load == 1) {
            // (loaded or not: it draws all of it)
        }
        const BOOL itself = load != 1 && in(3) && h->slices == 1 && h->levels == 1 && !h->wide && h->texture.textureType == MTLTextureType2D && plane.width > 60 && (h->texture.usage & MTLTextureUsageShaderRead) != 0;
        for (uint32_t k = load == 1 ? 1 : oneOf(4); k > 0; k--) {
            struct Box r = load == 1 ? whole : someRect(plane.width, plane.height);
            if (itself && in(2)) { // the left half of it into the right one, or the other way round
                const NSUInteger half = plane.width / 2;
                r.w = MIN(r.w, half);
                r.x = r.x % (half - r.w + 1);
                struct Box f = r;
                in(2) ? (f.x += half) : (r.x += half);
                [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets | MTLBarrierScopeTextures afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                Seen *by = p->handles[oneOf((uint32_t)p->handles.count)]; // by itself, or by another texture that has the same pixels
                const MTLPixelFormat its = by->texture.pixelFormat;
                if (by->slice != h->slice || by->level != h->level || by->slices != 1 || by->levels != 1 || by->wide || by->sort != kColours || by->texture.textureType != MTLTextureType2D || by->y != h->y || by->texture.width != h->texture.width || by->texture.height != h->texture.height
                    || (by->texture.usage & MTLTextureUsageShaderRead) == 0 || (p->ends == NO && in4(its, 0x00ff0001) != in4(format, 0x00ff0001))) {
                    by = h;
                }
                [e setRenderPipelineState:drawing(@"copy2", format, 0, 0, 0, 1)];
                [self samples:by slice:0 level:0 by:e];
                [self draw:e rect:r of:plane from:f of:plane z:0];
                // (and one more: without it Metal does not say whether this draw reads what the next one writes there)
                [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets | MTLBarrierScopeTextures afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                [self says:@"  draws %lu %lu %lu %lu of its own %lu %lu, by %@, between barriers", r.x, r.y, r.w, r.h, f.x, f.y, by->name];
                [self copies:plane rect:f into:plane at:r as:^(uint32_t word) { return in4(format, in4(format, word)); }];
                continue;
            }
            Seen *from = in(2) ? [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && !t->wide && (t->texture.usage & MTLTextureUsageShaderRead) != 0); } of:&q] : nil;
            if (from != nil && apart(p, h, slice, level, q, from) && (q->ends || !p->ends)) {
                const NSUInteger s = oneOf((uint32_t)from->slices), l = oneOf((uint32_t)from->levels);
                const struct Plane other = planeOf(q, from, s, l);
                if (r.w <= other.width && r.h <= other.height) {
                    const struct Box f = {oneOf((uint32_t)(other.width - r.w + 1)), oneOf((uint32_t)(other.height - r.h + 1)), r.w, r.h};
                    [e setRenderPipelineState:drawing(copying(from), format, 0, 0, 0, 1)];
                    [self samples:from slice:s level:l by:e];
                    [self draw:e rect:r of:plane from:f of:other z:0];
                    [self says:@"  draws %lu %lu %lu %lu of %@ slice %lu level %lu", r.x, r.y, r.w, r.h, from->name, s, l];
                    const MTLPixelFormat its = from->texture.pixelFormat;
                    [self copies:other rect:f into:plane at:r as:^(uint32_t word) { return in4(format, in4(its, word)); }];
                    continue;
                }
            }
            const uint32_t c = fit(p, someWord());
            const simd_float4 paint = floats(c);
            [e setRenderPipelineState:drawing(@"paint", format, 0, 0, 0, 1)];
            [e setFragmentBytes:&paint length:sizeof(paint) atIndex:0];
            [self draw:e rect:r of:plane from:whole of:(struct Plane){0} z:0];
            [self says:@"  paints %lu %lu %lu %lu", r.x, r.y, r.w, r.h];
            [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return in4(format, c); }];
        }
        [e endEncoding];
    } else if (what < 40) { // a kernel
        Seen *h = [self some:^(Seen *t) { return t->writes; } of:&p];
        if (h == nil) {
            return;
        }
        last = h;
        const BOOL deep = h->texture.textureType == MTLTextureType3D, many = h->texture.textureType == MTLTextureType2DArray;
        const struct Plane plane = planeOf(p, h, 0, 0);
        const struct Box r = someRect(plane.width, plane.height);
        const MTLPixelFormat format = h->texture.pixelFormat;
        const NSUInteger slices = h->slices;
        struct Fill fill = {{(uint32_t)r.x, (uint32_t)r.y, (uint32_t)r.w, (uint32_t)r.h}, colour, 0, 0, p->ends};
        id<MTLComputeCommandEncoder> e = [[self now] computeCommandEncoder];
        Seen *from = !deep && !many && in(3) ? [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && !t->wide && t->texture.textureType == MTLTextureType2D); } of:&q] : nil;
        const struct Plane other = from != nil ? planeOf(q, from, 0, 0) : (struct Plane){0};
        const BOOL takes = from != nil && apart(p, h, 0, 0, q, from) && (q->ends || !p->ends) && r.x + r.w <= other.width && r.y + r.h <= other.height;
        Seen *second = !takes && !deep && !many && in(4) ? [self some:^(Seen *t) { return (BOOL)(t->writes && t->texture.textureType == MTLTextureType2D); } of:&q] : nil;
        if (second != nil && apart(p, h, 0, 0, q, second)) {
            const struct Plane two = planeOf(q, second, 0, 0);
            const struct Box one = {r.x, r.y, r.w, r.h}, other = {0, 0, MIN(r.w, two.width), MIN(r.h, two.height)};
            const struct Fill fills[2] = {fill, {{0, 0, (uint32_t)other.w, (uint32_t)other.h}, ~colour, 0, 0, q->ends}};
            const MTLPixelFormat its = second->texture.pixelFormat;
            Place *const its2 = q;
            [self says:@"a kernel fills two: %lu %lu %lu %lu of %@ and %lu x %lu of %@", r.x, r.y, r.w, r.h, h->name, other.w, other.h, second->name];
            [e setComputePipelineState:kernel(@"fillBoth")];
            [e setTexture:h->texture atIndex:0];
            [e setTexture:second->texture atIndex:1];
            [e setBytes:fills length:sizeof(fills) atIndex:0];
            [e dispatchThreads:MTLSizeMake(r.w, r.h, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
            [e endEncoding];
            [self writes:plane rect:one by:^(NSUInteger x, NSUInteger y) { return in4(format, fit(p, pattern(colour, x, y, 0))); }];
            [self writes:two rect:other by:^(NSUInteger x, NSUInteger y) { return in4(its, fit(its2, pattern(~colour, x, y, 0))); }];
            return;
        }
        if (!takes && !deep && !many && (format == MTLPixelFormatRGBA8Unorm || format == MTLPixelFormatBGRA8Unorm) && in(4)) {
            [self says:@"a kernel inverts %lu %lu %lu %lu of %@", r.x, r.y, r.w, r.h, h->name];
            [e setComputePipelineState:kernel(@"inverts")];
            [e setTexture:h->texture atIndex:0];
            [e setBytes:&fill length:sizeof(fill) atIndex:0];
            [e dispatchThreads:MTLSizeMake(r.w, r.h, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
            [e endEncoding];
            [self copies:plane rect:r into:plane at:r as:^(uint32_t word) { return ~word; }];
            return;
        }
        const BOOL held = !takes && !deep && !many && in(3);
        [self says:@"a kernel %@ %lu %lu %lu %lu of %@", takes ? [@"copies from " stringByAppendingString:from->name] : held ? @"fills by an argument buffer" : @"fills", r.x, r.y, r.w, r.h, h->name];
        [e setComputePipelineState:kernel(takes ? @"take2" : deep ? @"fill3" : many ? @"fillA" : held ? @"fillB" : @"fill2")];
        if (held) {
            [e setBuffer:[self argumentsWith:h->texture of:@"fillB"] offset:0 atIndex:2];
            [e useResource:h->texture usage:MTLResourceUsageWrite];
        } else {
            [e setTexture:h->texture atIndex:0];
        }
        if (takes) {
            [e setTexture:from->texture atIndex:1];
        }
        [e setBytes:&fill length:sizeof(fill) atIndex:0];
        [e dispatchThreads:MTLSizeMake(r.w, r.h, slices) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
        [e endEncoding];
        for (NSUInteger s = 0; s < slices; s++) {
            const struct Plane one = planeOf(p, h, s, 0);
            if (takes) {
                const MTLPixelFormat its = from->texture.pixelFormat;
                [self copies:other rect:r into:one at:r as:^(uint32_t word) { return in4(format, in4(its, word)); }];
            } else {
                [self writes:one rect:r by:^(NSUInteger x, NSUInteger y) { return in4(format, fit(p, pattern(colour, x, y, s))); }];
            }
        }
    } else if (what < 43) { // a pass whose function writes one texture while it draws into another
        Seen *image = [self some:^(Seen *t) { return (BOOL)(t->writes && t->texture.textureType == MTLTextureType2D); } of:&p];
        Seen *h = image == nil ? nil : [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours); } of:&q];
        if (h == nil || !apart(q, h, 0, 0, p, image)) {
            return;
        }
        const struct Plane to = planeOf(q, h, 0, 0), plane = planeOf(p, image, 0, 0);
        const struct Box r = {0, 0, MIN(to.width, plane.width), MIN(to.height, plane.height)};
        const struct Fill fill = {{0, 0, (uint32_t)r.w, (uint32_t)r.h}, colour, 0, 0, p->ends};
        const uint32_t c = fit(q, someWord());
        const simd_float4 paint = floats(c);
        const MTLPixelFormat format = h->texture.pixelFormat, its = image->texture.pixelFormat;
        id<MTLRenderCommandEncoder> e = [self into:h slice:0 level:0 load:in(2) ? MTLLoadActionLoad : MTLLoadActionClear clear:0];
        [self says:@"a pass into %@ whose function writes %@", h->name, image->name];
        [e setRenderPipelineState:drawing(@"both", format, 0, 0, 0, 1)];
        [e setFragmentTexture:image->texture atIndex:0];
        [e setFragmentBytes:&fill length:sizeof(fill) atIndex:0];
        [e setFragmentBytes:&paint length:sizeof(paint) atIndex:1];
        [self draw:e rect:(struct Box){0, 0, to.width, to.height} of:to from:r of:(struct Plane){0} z:0];
        [e endEncoding];
        [self writes:to rect:(struct Box){0, 0, to.width, to.height} by:^(NSUInteger x, NSUInteger y) { return in4(format, c); }];
        [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return in4(its, fit(p, pattern(colour, x, y, 0))); }];
    } else if (what < 46) { // four samples a pixel, resolved into it
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours); } of:&p];
        if (h == nil) {
            return;
        }
        const NSUInteger slice = h->texture.textureType == MTLTextureType3D ? 0 : oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const MTLPixelFormat format = h->texture.pixelFormat;
        if (format == MTLPixelFormatRGBA32Float || h->shut) { // too large for the tiles, or not to be mixed
            return;
        }
        colour = fit(p, colour);
        MTLTextureDescriptor *d = descriptor(format, plane.width, plane.height, 1, 1, MTLTextureUsageRenderTarget);
        d.textureType = MTLTextureType2DMultisample;
        d.sampleCount = 4;
        d.storageMode = MTLStorageModePrivate;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        const simd_float4 c = floats(colour);
        pass.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:d];
        pass.colorAttachments[0].resolveTexture = h->texture;
        pass.colorAttachments[0].resolveSlice = slice;
        pass.colorAttachments[0].resolveLevel = level;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(c.x, c.y, c.z, c.w);
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        id<MTLRenderCommandEncoder> e = [[self now] renderCommandEncoderWithDescriptor:pass];
        const struct Box r = someRect(plane.width, plane.height);
        const uint32_t other = fit(p, someWord());
        const simd_float4 paint = floats(other);
        [e setRenderPipelineState:drawing(@"paint", format, 0, 0, 0, 4)];
        [e setFragmentBytes:&paint length:sizeof(paint) atIndex:0];
        [self draw:e rect:r of:plane from:r of:(struct Plane){0} z:0];
        [e endEncoding];
        [self says:@"four samples resolved into %@ slice %lu level %lu", h->name, slice, level];
        [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:^(NSUInteger x, NSUInteger y) { return in4(format, colour); }];
        [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return in4(format, other); }];
    } else if (what < 49) { // two at once
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours); } of:&p], *k = [self some:^(Seen *t) { return (BOOL)(t->draws && t->sort == kColours); } of:&q];
        if (h == nil || k == nil) {
            return;
        }
        if (h->texture.pixelFormat == MTLPixelFormatRGBA32Float || k->texture.pixelFormat == MTLPixelFormatRGBA32Float) {
            return;
        }
        colour = p->ends || q->ends ? (colour >> 7 & 0x01010101u) * 255 : colour;
        const NSUInteger s = oneOf((uint32_t)h->slices), l = oneOf((uint32_t)h->levels), s2 = oneOf((uint32_t)k->slices), l2 = oneOf((uint32_t)k->levels);
        const struct Plane one = planeOf(p, h, s, l), two = planeOf(q, k, s2, l2);
        if (one.width != two.width || one.height != two.height || (p == q && (p->surface != NULL || p->buffer != nil || (h->slice + s == k->slice + s2 && h->level + l == k->level + l2)))) {
            return;
        }
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        const BOOL loads = in(2);
        const simd_float4 c = floats(colour);
        for (int i = 0; i < 2; i++) {
            MTLRenderPassColorAttachmentDescriptor *a = pass.colorAttachments[i];
            Seen *t = i == 0 ? h : k;
            a.texture = t->texture;
            a.level = i == 0 ? l : l2;
            t->texture.textureType == MTLTextureType3D ? (a.depthPlane = i == 0 ? s : s2) : (a.slice = i == 0 ? s : s2);
            a.loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
            a.clearColor = MTLClearColorMake(c.x, c.y, c.z, c.w);
            a.storeAction = MTLStoreActionStore;
        }
        id<MTLRenderCommandEncoder> e = [[self now] renderCommandEncoderWithDescriptor:pass];
        const MTLPixelFormat f1 = h->texture.pixelFormat, f2 = k->texture.pixelFormat;
        const uint32_t c1 = fit(p, someWord()), c2 = fit(q, someWord());
        const simd_float4 paint[2] = {floats(c1), floats(c2)};
        const struct Box r = someRect(one.width, one.height), whole = {0, 0, one.width, one.height};
        [e setRenderPipelineState:drawing(@"paint2", f1, f2, 0, 0, 1)];
        [e setFragmentBytes:paint length:sizeof(paint) atIndex:0];
        [self draw:e rect:r of:one from:r of:(struct Plane){0} z:0];
        [e endEncoding];
        [self says:@"a pass into two: %@ slice %lu level %lu and %@ slice %lu level %lu, %s, %lu %lu %lu %lu", h->name, s, l, k->name, s2, l2, loads ? "loaded" : "cleared", r.x, r.y, r.w, r.h];
        if (!loads) {
            [self writes:one rect:whole by:^(NSUInteger x, NSUInteger y) { return in4(f1, colour); }];
            [self writes:two rect:whole by:^(NSUInteger x, NSUInteger y) { return in4(f2, colour); }];
        }
        [self writes:one rect:r by:^(NSUInteger x, NSUInteger y) { return in4(f1, c1); }];
        [self writes:two rect:r by:^(NSUInteger x, NSUInteger y) { return in4(f2, c2); }];
    } else if (what < 53) { // a depth, and its stencil
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->sort == kDepths); } of:&p];
        if (h == nil) {
            return;
        }
        const BOOL stencil = h->texture.pixelFormat == MTLPixelFormatDepth32Float_Stencil8, loads = in(2), loadsStencil = in(2);
        const struct Plane plane = planeOf(p, h, 0, 0);
        struct Plane other = plane;
        if (stencil) {
            other = p->planes[1][0][0];
        }
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.depthAttachment.texture = h->texture;
        pass.depthAttachment.loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = depthOf(colour);
        if (stencil) {
            pass.stencilAttachment.texture = h->texture;
            pass.stencilAttachment.loadAction = loadsStencil ? MTLLoadActionLoad : MTLLoadActionClear;
            pass.stencilAttachment.storeAction = MTLStoreActionStore;
            pass.stencilAttachment.clearStencil = colour >> 8 & 0xff;
        }
        const struct Box whole = {0, 0, plane.width, plane.height}, r = someRect(plane.width, plane.height);
        id<MTLRenderCommandEncoder> e = [[self now] renderCommandEncoderWithDescriptor:pass];
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionAlways;
        d.depthWriteEnabled = YES;
        if (stencil) {
            MTLStencilDescriptor *s = [MTLStencilDescriptor new];
            s.depthStencilPassOperation = MTLStencilOperationReplace;
            d.frontFaceStencil = d.backFaceStencil = s;
        }
        const uint32_t c = someWord();
        [e setRenderPipelineState:drawing(nil, 0, 0, h->texture.pixelFormat, stencil ? h->texture.pixelFormat : 0, 1)];
        [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:d]];
        [e setStencilReferenceValue:c >> 8 & 0xff];
        [self draw:e rect:r of:plane from:r of:(struct Plane){0} z:depthOf(c)];
        [e endEncoding];
        [self says:@"a pass into %@, %s, %lu %lu %lu %lu", h->name, loads ? "loaded" : "cleared", r.x, r.y, r.w, r.h];
        if (!loads) {
            [self writes:plane rect:whole by:^(NSUInteger x, NSUInteger y) { return bitsOf(depthOf(colour)); }];
        }
        [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return bitsOf(depthOf(c)); }];
        if (stencil) {
            if (!loadsStencil) {
                [self writes:other rect:whole by:^(NSUInteger x, NSUInteger y) { return colour >> 8 & 0xff; }];
            }
            [self writes:other rect:r by:^(NSUInteger x, NSUInteger y) { return c >> 8 & 0xff; }];
        }
    } else if (what < 61) { // a blit into it: from a buffer, or from another texture
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && !t->wide); } of:&p];
        if (h == nil) {
            return;
        }
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const struct Box r = someRect(plane.width, plane.height);
        const BOOL deep = h->texture.textureType == MTLTextureType3D;
        const MTLPixelFormat format = h->texture.pixelFormat;
        const MTLOrigin to = {r.x, r.y, deep ? slice : 0};
        Seen *from = in(3) ? nil : [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && !t->wide && t->texture.pixelFormat == h->texture.pixelFormat && ![p->handles containsObject:t]); } of:&q];
        id<MTLBlitCommandEncoder> e = nil;
        if (from == nil && h->shut) {
            return;
        }
        if (from != nil && apart(p, h, slice, level, q, from)) {
            const NSUInteger s = oneOf((uint32_t)from->slices), l = oneOf((uint32_t)from->levels);
            const struct Plane other = planeOf(q, from, s, l);
            if ((p->ends && !q->ends) || r.w > other.width || r.h > other.height) {
                return;
            }
            const struct Box f = {oneOf((uint32_t)(other.width - r.w + 1)), oneOf((uint32_t)(other.height - r.h + 1)), r.w, r.h};
            const BOOL its = from->texture.textureType == MTLTextureType3D;
            e = [[self now] blitCommandEncoder];
            [e copyFromTexture:from->texture sourceSlice:its ? 0 : s sourceLevel:l sourceOrigin:MTLOriginMake(f.x, f.y, its ? s : 0) sourceSize:MTLSizeMake(r.w, r.h, 1) toTexture:h->texture destinationSlice:deep ? 0 : slice
                destinationLevel:level destinationOrigin:to];
            [self says:@"a blit from %@ slice %lu level %lu into %lu %lu %lu %lu of %@ slice %lu level %lu", from->name, s, l, r.x, r.y, r.w, r.h, h->name, slice, level];
            [self copies:other rect:f into:plane at:r as:nil];
        } else {
            if (h->shut) {
                return;
            }
            const NSUInteger pixel = bytesOf(format);
            id<MTLBuffer> bytes = [gDevice newBufferWithLength:r.w * r.h * pixel options:MTLResourceStorageModeShared];
            uint32_t *words = malloc(r.w * r.h * 4);
            for (NSUInteger y = 0; y < r.h; y++) {
                for (NSUInteger x = 0; x < r.w; x++) {
                    words[y * r.w + x] = fit(p, pattern(colour, r.x + x, r.y + y, 0));
                }
            }
            packs(format, words, r.w * r.h, bytes.contents);
            free(words);
            e = [[self now] blitCommandEncoder];
            [e copyFromBuffer:bytes sourceOffset:0 sourceBytesPerRow:r.w * pixel sourceBytesPerImage:r.w * r.h * pixel sourceSize:MTLSizeMake(r.w, r.h, 1) toTexture:h->texture destinationSlice:deep ? 0 : slice destinationLevel:level
                destinationOrigin:to];
            [self says:@"a blit from a buffer into %lu %lu %lu %lu of %@ slice %lu level %lu", r.x, r.y, r.w, r.h, h->name, slice, level];
            [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return kept(format, fit(p, pattern(colour, x, y, 0))); }];
        }
        [e endEncoding];
    } else if (what < 63) { // levels, made of a level that has one colour
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->levels > 1 && t->draws); } of:&p];
        if (h == nil) {
            return;
        }
        const MTLPixelFormat format = h->texture.pixelFormat;
        for (NSUInteger s = 0; s < h->slices; s++) {
            [[self into:h slice:s level:0 load:MTLLoadActionClear clear:colour + (uint32_t)s] endEncoding];
            for (NSUInteger l = 0; l < h->levels; l++) {
                const struct Plane plane = planeOf(p, h, s, l);
                [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:^(NSUInteger x, NSUInteger y) { return in4(format, colour + (uint32_t)s); }];
            }
        }
        id<MTLBlitCommandEncoder> e = [[self now] blitCommandEncoder];
        [e generateMipmapsForTexture:h->texture];
        [e endEncoding];
        [self says:@"the levels of %@ are made", h->name];
    } else if (what < 66) { // the words of a buffer, by the GPU
        NSMutableArray<Place *> *all = [NSMutableArray array];
        for (Place *one in places) {
            one->buffer != nil ? [all addObject:one] : (void)0;
        }
        if (all.count == 0) {
            return;
        }
        p = all[oneOf((uint32_t)all.count)];
        const struct Plane plane = p->planes[0][0][0];
        const NSUInteger y = oneOf((uint32_t)plane.height), rows = 1 + oneOf((uint32_t)(plane.height - y)), first = y * plane.stride, count = rows * plane.stride;
        const BOOL fills = in(2);
        const uint32_t byte = colour & 0xff;
        if (fills) {
            id<MTLBlitCommandEncoder> e = [[self now] blitCommandEncoder];
            [e fillBuffer:p->buffer range:NSMakeRange(first * 4, count * 4) value:(uint8_t)byte];
            [e endEncoding];
        } else {
            const struct Fill fill = {.colour = colour};
            id<MTLComputeCommandEncoder> e = [[self now] computeCommandEncoder];
            [e setComputePipelineState:kernel(@"words")];
            [e setBytes:&fill length:sizeof(fill) atIndex:0];
            [e setBuffer:p->buffer offset:first * 4 atIndex:1];
            [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
            [e endEncoding];
        }
        [self says:@"%s %lu rows from %lu of the buffer of %@", fills ? "a blit fills" : "a kernel writes", rows, y, p->name];
        [self writes:(struct Plane){plane.words + first, plane.known + first, count, count, 1} rect:(struct Box){0, 0, count, 1} by:^(NSUInteger x, NSUInteger n) { return fills ? byte * 0x01010101u : colour + (uint32_t)x * 0x00010307u; }];
    } else if (what < 74) { // the processor, which waits for all that was encoded
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->cpu && t->sort == kColours); } of:&p];
        if (h == nil) {
            return;
        }
        [self closes:YES];
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const struct Box r = someRect(plane.width, plane.height);
        const BOOL deep = h->texture.textureType == MTLTextureType3D, direct = ([p->name isEqual:@"surface"] || p->buffer != nil) && in(2);
        const MTLPixelFormat format = h->texture.pixelFormat;
        const NSUInteger pixel = bytesOf(format);
        uint32_t *words = malloc(r.w * r.h * 4);
        void *pixels = malloc(r.w * r.h * pixel);
        for (NSUInteger k = 0; k < r.w * r.h; k++) {
            words[k] = fit(p, pattern(colour, r.x + k % r.w, r.y + k / r.w, 1));
        }
        packs(format, words, r.w * r.h, pixels);
        if (direct) {
            if (p->surface != NULL) {
                IOSurfaceLock(p->surface, 0, NULL);
                for (Seen *one in p->handles) {
                    if ([(NSObject *)one->texture contentsNumber] != 0) {
                        [wrong appendFormat:@"%@: a surface that is open for writing has a number; ", one->name];
                    }
                }
            }
            uint32_t *base = p->surface != NULL ? IOSurfaceGetBaseAddress(p->surface) : p->buffer.contents;
            for (NSUInteger y = 0; y < r.h; y++) {
                memcpy(base + (h->y + r.y + y) * plane.stride + r.x, words + y * r.w, r.w * 4);
            }
            if (p->surface != NULL) {
                IOSurfaceUnlock(p->surface, 0, NULL);
            }
        } else {
            [h->texture replaceRegion:deep ? MTLRegionMake3D(r.x, r.y, slice, r.w, r.h, 1) : regionOf(r) mipmapLevel:level slice:deep ? 0 : slice withBytes:pixels bytesPerRow:r.w * pixel bytesPerImage:r.w * r.h * pixel];
        }
        free(words);
        free(pixels);
        [self says:@"the processor writes %lu %lu %lu %lu of %@ slice %lu level %lu%s", r.x, r.y, r.w, r.h, h->name, slice, level, direct ? ", by its address" : ""];
        last = h;
        const BOOL dropped = drops;
        drops = NO;
        [self writes:plane rect:r by:^(NSUInteger x, NSUInteger y) { return kept(format, fit(p, pattern(colour, x, y, 1))); }];
        drops = dropped;
    } else if (what < 77) { // another texture over the same memory
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->again != nil); } of:&p];
        if (h != nil && [p->name isEqual:@"surface"] && in(3)) {
            // none is there for a while
            [self says:@"all textures of %@ are new", p->name];
            in(2) ? [self closes:YES] : (void)0;
            NSMutableArray<Seen *> *others = [NSMutableArray array];
            @synchronized (self) {
                for (Seen *one in p->handles) {
                    one->again != nil ? (one->texture = nil) : (void)0;
                    one->again != nil ? [others addObject:one] : (void)0;
                }
            }
            for (Seen *one in others) {
                id<MTLTexture> const made = one->again();
                @synchronized (self) {
                    one->texture = made;
                }
            }
        } else if (h != nil) {
            id<MTLTexture> const made = h->again();
            @synchronized (self) {
                h->texture = made;
            }
            [self says:@"%@ is a new texture", h->name];
        }
    } else if (what < 80) { // copies given back
        const BOOL done = in(2);
        done ? [self closes:YES] : (void)0;
        [(NSObject *)gDevice dropCopiesUnusedFor:0];
        [self says:done ? @"copies are given back" : @"copies are given back while command buffers wait"];
    } else if (what < 82) { // it may be thrown away, and is not
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->texture.parentTexture == nil && t->texture.heap == nil && t->texture.buffer == nil); } of:&p];
        if (h != nil) {
            [self closes:YES];
            const BOOL empty = in(3);
            const uint64_t number = [(NSObject *)h->texture contentsNumber];
            [h->texture setPurgeableState:empty ? MTLPurgeableStateEmpty : MTLPurgeableStateVolatile];
            [h->texture setPurgeableState:MTLPurgeableStateNonVolatile];
            if (empty && number != 0 && [(NSObject *)h->texture contentsNumber] == number) {
                [wrong appendFormat:@"%@ was thrown away and has its number still; ", h->name];
            }
            [self says:@"%@ was %s", h->name, empty ? "empty" : "volatile"];
            for (int kind = 0; empty && kind < 2; kind++) {
                for (int s = 0; s < kMostSlices; s++) {
                    for (int l = 0; l < kMostLevels; l++) {
                        const struct Plane plane = p->planes[kind][s][l];
                        const BOOL dropped = drops;
                        drops = NO;
                        [self writes:plane rect:(struct Box){0, 0, plane.width, plane.height} by:nil];
                        drops = dropped;
                    }
                }
            }
        }
    } else if (what < 85) { // from here on something else is encoded
        [self closes:NO];
        drops = in(3);
        [self says:drops ? @"a command buffer that is never committed" : @"a new command buffer"];
    } else if (what < 93) {
        Seen *h = [self some:^(Seen *t) { return YES; } of:&p];
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const struct Box r = someRect(plane.width, plane.height);
        [self says:@"a pass samples %lu %lu %lu %lu of %@ slice %lu level %lu", r.x, r.y, r.w, r.h, h->name, slice, level];
        [self looksAt:h of:p slice:slice level:level rect:r];
    } else if (what < 96) { // a kernel reads it, or a blit
        Seen *h = [self some:^(Seen *t) { return (BOOL)(t->sort == kColours && !t->wide && t->texture.textureType != MTLTextureType3D); } of:&p];
        if (h == nil) {
            return;
        }
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const struct Box r = someRect(plane.width, plane.height);
        const BOOL blit = in(2) && !h->shut, held = !blit && h->texture.textureType == MTLTextureType2D && in(2);
        const MTLPixelFormat format = h->texture.pixelFormat;
        const NSUInteger pixel = blit ? bytesOf(format) : 4;
        id<MTLBuffer> to = [gDevice newBufferWithLength:r.w * r.h * pixel options:MTLResourceStorageModeShared];
        [self says:@"a %s reads %lu %lu %lu %lu of %@ slice %lu level %lu", blit ? "blit" : held ? "kernel, by an argument buffer," : "kernel", r.x, r.y, r.w, r.h, h->name, slice, level];
        if (blit) {
            id<MTLBlitCommandEncoder> e = [[self now] blitCommandEncoder];
            [e copyFromTexture:h->texture sourceSlice:slice sourceLevel:level sourceOrigin:MTLOriginMake(r.x, r.y, 0) sourceSize:MTLSizeMake(r.w, r.h, 1) toBuffer:to destinationOffset:0 destinationBytesPerRow:r.w * pixel
                destinationBytesPerImage:r.w * r.h * pixel];
            [e endEncoding];
        } else {
            const struct Fill fill = {{(uint32_t)r.x, (uint32_t)r.y, (uint32_t)r.w, (uint32_t)r.h}, 0, (uint32_t)slice, (uint32_t)level, 0};
            id<MTLComputeCommandEncoder> e = [[self now] computeCommandEncoder];
            [e setComputePipelineState:kernel(h->texture.textureType == MTLTextureType2DArray ? @"readA" : held ? @"readB" : @"read2")];
            if (held) {
                id<MTLBuffer> const arguments = [self argumentsWith:h->texture of:@"readB"];
                [e setBuffer:arguments offset:0 atIndex:2];
                [e useResource:h->texture usage:MTLResourceUsageRead];
            } else {
                [e setTexture:h->texture atIndex:0];
            }
            [e setBuffer:to offset:0 atIndex:1];
            [e setBytes:&fill length:sizeof(fill) atIndex:0];
            [e dispatchThreads:MTLSizeMake(r.w, r.h, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
            [e endEncoding];
        }
        NSMutableData *words = blit ? [NSMutableData dataWithLength:r.w * r.h * 4] : nil;
        [self expects:plane rect:r by:[h->name stringByAppendingString:blit ? @" as a blit reads it" : @" as a kernel reads it"] as:^(uint32_t word) { return blit ? word : in4(format, word); }
                   in:^{
            if (blit) {
                unpacks(format, to.contents, r.w * r.h, words.mutableBytes);
            }
            return blit ? (const uint32_t *)words.bytes : (const uint32_t *)to.contents;
        } stride:r.w];
    } else { // the processor reads it
        Seen *h = [self some:^(Seen *t) { return t->cpu; } of:&p];
        if (h == nil) {
            return;
        }
        [self closes:YES];
        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
        const struct Plane plane = planeOf(p, h, slice, level);
        const struct Box r = someRect(plane.width, plane.height);
        [self says:@"the processor reads %lu %lu %lu %lu of %@ slice %lu level %lu", r.x, r.y, r.w, r.h, h->name, slice, level];
        [self processorReads:h of:p slice:slice level:level rect:r];
    }
}

- (void)processorReads:(Seen *)h of:(Place *)p slice:(NSUInteger)slice level:(NSUInteger)level rect:(struct Box)r
{
    const MTLPixelFormat format = h->texture.pixelFormat;
    const NSUInteger pixel = bytesOf(format);
    NSMutableData *bytes = [NSMutableData dataWithLength:r.w * r.h * 4], *pixels = [NSMutableData dataWithLength:r.w * r.h * pixel];
    const BOOL deep = h->texture.textureType == MTLTextureType3D, dropped = drops;
    [h->texture getBytes:pixels.mutableBytes bytesPerRow:r.w * pixel bytesPerImage:r.w * r.h * pixel fromRegion:deep ? MTLRegionMake3D(r.x, r.y, slice, r.w, r.h, 1) : regionOf(r) mipmapLevel:level slice:deep ? 0 : slice];
    unpacks(format, pixels.bytes, r.w * r.h, bytes.mutableBytes);
    drops = NO;
    [self expects:planeOf(p, h, slice, level) rect:r by:[h->name stringByAppendingString:@" as the processor reads it"] as:nil in:^{ return (const uint32_t *)bytes.bytes; } stride:r.w];
    drops = dropped;
}

/// Of another thread, with a queue of its own: samples what the group's textures hold at that moment, whatever it is, by passes, kernels and the processor, and gives copies back
- (void)looksOnUntil:(_Atomic BOOL *)over
{
    id<MTLCommandQueue> const own = [gDevice newCommandQueue];
    // What it read of a texture between twice the same number: the next time with that number it has to be the same
    NSMutableDictionary<NSString *, NSData *> *const seen = [NSMutableDictionary dictionary];
    void (^const read)(Seen *, id<MTLTexture>, uint64_t, NSString *, NSData *) = ^(Seen *h, id<MTLTexture> texture, uint64_t number, NSString *how, NSData *bytes) {
        if (number == 0 || [(NSObject *)texture contentsNumber] != number) {
            return;
        }
        NSString *const key = [NSString stringWithFormat:@"%p %llu %@", texture, number, how];
        atomic_fetch_add(&gAsked.out, seen[key] != nil);
        if (seen[key] != nil && ![seen[key] isEqual:bytes]) {
            @synchronized (self->numbers) {
                [self->elsewhere appendFormat:@"%@ read %@ by another thread: number %llu before it and after it, and another time other pixels; ", h->name, how, number];
            }
        }
        seen[key] = bytes;
        if (seen.count > 200) {
            [seen removeAllObjects];
        }
    };
    gChance = 77;
    while (!atomic_load(over)) {
        @autoreleasepool {
            Seen *h = nil;
            id<MTLTexture> texture = nil;
            @synchronized (self) {
                Place *const p = places[oneOf((uint32_t)places.count)];
                h = p->handles[oneOf((uint32_t)p->handles.count)];
                texture = h->texture;
            }
            if (texture == nil) {
                continue;
            }
            const uint32_t how = oneOf(8);
            if (how == 0) {
                [(NSObject *)gDevice dropCopiesUnusedFor:0];
            } else if (how < 3 && h->cpu) {
                NSMutableData *pixels = [NSMutableData dataWithLength:texture.width * texture.height * 16];
                const uint64_t number = [(NSObject *)texture contentsNumber];
                [texture getBytes:pixels.mutableBytes bytesPerRow:texture.width * 16 bytesPerImage:pixels.length fromRegion:MTLRegionMake2D(0, 0, texture.width, texture.height) mipmapLevel:0 slice:0];
                read(h, texture, number, @"by the processor", pixels);
            } else {
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:descriptor(seenAs(h), 64, 64, 1, 1, MTLTextureUsageRenderTarget)];
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLCommandBuffer> b = [own commandBuffer];
                id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
                const struct Where where = {0, 0, 0.5f};
                const struct Box all = {0, 0, 64, 64};
                const struct Plane frame = {.width = 64, .height = 64};
                [e setRenderPipelineState:drawing(copying(h), seenAs(h), 0, 0, 0, 1)];
                [e setFragmentTexture:texture atIndex:0];
                [e setFragmentBytes:&where length:sizeof(where) atIndex:0];
                [self draw:e rect:all of:frame from:all of:frame z:0];
                [e endEncoding];
                const uint64_t number = [(NSObject *)texture contentsNumber];
                [b commit];
                [b waitUntilCompleted];
                if (b.status == MTLCommandBufferStatusCompleted) {
                    NSMutableData *const pixels = [NSMutableData dataWithLength:64 * 64 * 4];
                    [pass.colorAttachments[0].texture getBytes:pixels.mutableBytes bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
                    read(h, texture, number, @"by a pass", pixels);
                }
            }
        }
    }
}

/// A buffer lies over a heap's texture for a while, and nobody is told what the program does with it
- (void)buffersCome
{
    for (Place *p in places) {
        for (Seen *h in p->handles) {
            id<MTLHeap> const heap = h->texture.heap;
            const uint64_t number = heap.type == MTLHeapTypePlacement ? [(NSObject *)h->texture contentsNumber] : 0;
            if (number == 0) {
                continue;
            }
            @autoreleasepool {
                id<MTLBuffer> const over = [heap newBufferWithLength:256 options:h->texture.resourceOptions offset:h->texture.heapOffset];
                if (over == nil || [(NSObject *)h->texture contentsNumber] != 0) {
                    [wrong appendFormat:@"%@ has a number below a buffer%s; ", h->name, over == nil ? " (there is none)" : ""];
                }
            }
            if ([(NSObject *)h->texture contentsNumber] == number) {
                [wrong appendFormat:@"%@ has its number still when a buffer is gone that lay over it; ", h->name];
            }
        }
    }
    [numbers removeAllObjects];
}

/// Everything, by every texture
- (void)ends
{
    [self closes:YES];
    [self buffersCome];
    drops = NO;
    for (int round = 0; round < 2; round++) {
        [self says:round == 0 ? @"all of it, by each texture" : @"all of it once more, when copies were given back"];
        for (Place *p in places) {
            for (Seen *h in p->handles) {
                for (NSUInteger s = 0; s < h->slices; s++) {
                    for (NSUInteger l = 0; l < h->levels; l++) {
                        const struct Plane plane = planeOf(p, h, s, l);
                        [self looksAt:h of:p slice:s level:l rect:(struct Box){0, 0, plane.width, plane.height}];
                    }
                }
            }
        }
        [self closes:YES];
        [(NSObject *)gDevice dropCopiesUnusedFor:0];
    }
    for (Place *p in places) {
        for (Seen *h in p->handles) {
            for (NSUInteger s = 0; h->cpu && s < h->slices; s++) {
                for (NSUInteger l = 0; l < h->levels; l++) {
                    const struct Plane plane = planeOf(p, h, s, l);
                    [self processorReads:h of:p slice:s level:l rect:(struct Box){0, 0, plane.width, plane.height}];
                }
            }
        }
    }
    [self closes:YES];
}

@end

static uint64_t mixed(uint64_t a, uint64_t b, uint64_t c)
{
    uint64_t all = a * 0x9e3779b97f4a7c15u ^ (b + 1) * 0xbf58476d1ce4e5b9u ^ (c + 1) * 0x94d049bb133111ebu;
    all = (all ^ all >> 30) * 0xbf58476d1ce4e5b9u;
    return all ^ all >> 27;
}

/// What went wrong, or nil. `left`: the steps that are left out
static NSString *play(uint64_t seed, uint32_t group, uint32_t steps, NSIndexSet *left, NSArray<NSString *> *__strong *said)
{
    @autoreleasepool {
        static NSString *const kinds[] = {@"own", @"private", @"curved", @"extended", @"filled", @"array", @"levels", @"deep", @"heap", @"heap", @"heaparray", @"surface", @"surfacewide", @"shared", @"sharedstencil", @"buffer", @"depth", @"stencil"};
        enum { kKinds = sizeof(kinds) / sizeof(kinds[0]) };
        const char *only = getenv("COPIESONLY");
        NSArray<NSString *> *names = only != NULL ? [@(only) componentsSeparatedByString:@" "] : [NSArray arrayWithObjects:kinds count:kKinds];
        gChance = mixed(seed, group, 0);
        uint32_t (*const jobs)(void) = (uint32_t (*)(void))dlsym(RTLD_DEFAULT, "softJobs"); // of the V3D in software
        if (getenv("COPIESFAILS") != NULL && jobs != NULL) {
            NSMutableString *which = [NSMutableString string];
            for (uint32_t n = 1 + oneOf(20); n < 200; n += 2 + oneOf(60)) {
                [which appendFormat:@"%s%u:%s", which.length != 0 ? "," : "", jobs() + n, (const char *[]){"late", "full", "none"}[oneOf(3)]];
            }
            setenv("V3DSOFTFAIL", which.UTF8String, 1);
        }
        World *w = [World new];
        w->queue = [gDevice newCommandQueue];
        w->places = [NSMutableArray array];
        w->waiting = [NSMutableArray array];
        w->does = [NSMutableArray array];
        w->looks = [NSMutableArray array];
        w->steps = [NSMutableArray array];
        w->wrong = [NSMutableString string];
        w->numbers = [NSMutableDictionary dictionary];
        w->elsewhere = [NSMutableString string];
        const NSUInteger sizes[4][2] = {{300, 220}, {130, 70}, {64, 64}, {21, 13}};
        const uint32_t size = oneOf(8);
        w->width = sizes[size < 3 ? 0 : size < 6 ? 1 : size - 4][0];
        w->height = sizes[size < 3 ? 0 : size < 6 ? 1 : size - 4][1];
        if (in(30) || getenv("COPIESLARGE") != NULL) { // more than a megabyte: such a texture's rows are made when somebody asks for them
            w->width = 620;
            w->height = 530;
        }
        w->holds = in(2) ? 0 : 1 + (int)oneOf(3);
        w->often = in(3) ? MTLPixelFormatRGBA16Float : in(2) ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm;
        for (uint32_t k = 2 + oneOf(2); k > 0; k--) {
            [w makesSome:names[oneOf((uint32_t)names.count)]];
        }
        _Atomic BOOL over = NO, *const isOver = &over;
        dispatch_group_t const beside = dispatch_group_create();
        if (getenv("COPIESBESIDE") != NULL) {
            dispatch_group_async(beside, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [w looksOnUntil:isOver]; });
        }
        for (uint32_t k = 0; k < steps; k++) {
            gChance = mixed(seed, group, k + 1);
            if (![left containsIndex:k]) {
                @autoreleasepool {
                    const NSUInteger before = w->steps.count;
                    [w step];
                    if (w->near != nil && in(4)) { // what it left is looked at before the next one covers it
                        Seen *h = w->near->handles[oneOf((uint32_t)w->near->handles.count)];
                        const NSUInteger slice = oneOf((uint32_t)h->slices), level = oneOf((uint32_t)h->levels);
                        const struct Plane plane = planeOf(w->near, h, slice, level);
                        [w says:@"  and a pass samples %@ slice %lu level %lu", h->name, (unsigned long)slice, (unsigned long)level];
                        [w looksAt:h of:w->near slice:slice level:level rect:(struct Box){0, 0, plane.width, plane.height}];
                    }
                    if (in(4)) {
                        [w numberInBetween];
                    }
                    if (w->steps.count != before && !w->drops) {
                        w->steps[before] = [NSString stringWithFormat:@"%u: %@", k, w->steps[before]];
                    }
                }
            }
        }
        [w ends];
        atomic_store(&over, YES);
        dispatch_group_wait(beside, DISPATCH_TIME_FOREVER);
        [w->wrong appendString:w->elsewhere];
        if (said != NULL) {
            *said = w->steps;
        }
        return w->wrong.length != 0 ? [w->wrong copy] : nil;
    }
}

int main(int count, char **arguments)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")] load];
        gDevice = soft != NULL ? soft() : MTLCreateSystemDefaultDevice();
        if (count < 5 || [gDevice.name rangeOfString:@"V3D"].location == NSNotFound) {
            printf("copies: FAILED: %s\n", count < 5 ? "random <seed> <first group> <how many> [<steps>]" : "no V3D");
            return 2;
        }
        NSError *error = nil;
        gMade = [NSMutableDictionary dictionary];
        gLibrary = [gDevice newLibraryWithSource:kFunctions options:nil error:&error];
        if (gLibrary == nil) {
            printf("copies: FAILED: %s\n", error.description.UTF8String);
            return 2;
        }
        const uint64_t seed = strtoull(arguments[2], NULL, 0);
        const uint32_t first = (uint32_t)atoi(arguments[3]), many = (uint32_t)atoi(arguments[4]), steps = count > 5 ? (uint32_t)atoi(arguments[5]) : 40;
        listensToJobs();
        // Several threads, each with groups of its own: what one of them gives back is everybody's
        static _Atomic int bad;
        static _Atomic uint32_t next;
        const uint32_t threads = (uint32_t)MAX(atoi(getenv("COPIESTHREADS") ?: "1"), 1);
        dispatch_apply(threads, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t thread) {
        for (uint32_t group; (group = first + atomic_fetch_add(&next, 1)) < first + many;) {
            if (getenv("COPIESSAYS") != NULL) {
                fprintf(stderr, "group %u\n", group);
            }
            NSString *wrong = play(seed, group, steps, nil, NULL);
            if (wrong == nil) {
                continue;
            }
            printf("group %u: WRONG: %s\n", group, [wrong substringToIndex:MIN(wrong.length, (NSUInteger)400)].UTF8String);
            if (atomic_fetch_add(&bad, 1) >= 3) {
                continue;
            }
            NSMutableIndexSet *left = [NSMutableIndexSet indexSet];
            for (uint32_t size = steps / 2; size > 0; size /= 2) {
                for (uint32_t k = 0; k < steps; k += size) {
                    NSMutableIndexSet *more = [left mutableCopy];
                    [more addIndexesInRange:NSMakeRange(k, size)];
                    if (more.count != left.count && play(seed, group, steps, more, NULL) != nil) {
                        left = more;
                    }
                }
            }
            NSArray<NSString *> *said = nil;
            wrong = play(seed, group, steps, left, &said);
            wrong = wrong ?: @"(right this time)"; // (with threads it may come and go)
            printf("  with only these steps: %s\n    %s\n", [wrong substringToIndex:MIN(wrong.length, (NSUInteger)400)].UTF8String, [said componentsJoinedByString:@"\n    "].UTF8String);
        }
        });
        uint64_t (*const back)(void) = (uint64_t (*)(void))dlsym(RTLD_DEFAULT, "BroadcomV3D71CopiesGivenBack");
        printf("copies: %u groups of %u steps, %d wrong; %llu copies were given back; %llu numbers asked, %llu not known, %llu there before, %llu when a pass had its turn, %llu of what another thread had read before; %llu times nobody knew a surface's for a moment\n", many, steps,
               atomic_load(&bad), back != NULL ? back() : 0, atomic_load(&gAsked.asked), atomic_load(&gAsked.none), atomic_load(&gAsked.again), atomic_load(&gAsked.turns), atomic_load(&gAsked.out), atomic_load(&gAsked.beside));
        for (NSString *kind in getenv("COPIESNUMBERS") != NULL ? [gKinds.allObjects sortedArrayUsingSelector:@selector(compare:)] : nil) {
            printf("  %s, %lu times\n", kind.UTF8String, (unsigned long)[gKinds countForObject:kind]);
        }
        return bad != 0;
    }
}
