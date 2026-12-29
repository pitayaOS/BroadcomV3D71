// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  tests.m
//
//  tests <folder> <seed> <cases>: passes by chance in which the tests of depth and stencil, what a function gives up, writes besides and says of its depth and its samples, early tests and the
//  counters of samples meet. On the device that tools/programs/pretend.m gives: our plug-in with the V3D in software behind it, or this Mac's GPU (V3DREAL=1), which writes its numbers into the
//  folder; ours are compared with them and have to be the same. Each draw is one triangle over everything with one depth, cut to a rectangle, so that no rule for edges counts. tools/taken.sh runs it twice.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);
static uint64_t gState;
static uint32_t any(void)
{
    gState = gState * 6364136223846793005ull + 1442695040888963407ull;
    uint32_t x = (uint32_t)((gState >> 18 ^ gState) >> 27);
    const uint32_t by = gState >> 59;
    return x >> by | x << (-by & 31);
}
static NSUInteger upTo(NSUInteger most) { return any() % (most + 1); }

enum { kSide = 32, kDraws = 12 };
static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
"struct Quad { float4 box; /* its first number: 1, or -1 for the back */ float z; uint pattern, mask, number; float4 colour; };\n"
"struct V { float4 at [[position]]; };\n"
"vertex V v(uint n [[vertex_id]], constant Quad &q [[buffer(0)]]) { V o; o.at = float4(n == 1 ? 3 * q.box.x : -q.box.x, n == 2 ? 3 : -1, q.z, 1); return o; }\n"
"static bool gone(float4 p, uint pattern) { const uint2 i = uint2(p.xy) & 3; return pattern >> (i.y * 4 + i.x) & 1; }\n"
"#define IN V in [[stage_in]], constant Quad &q [[buffer(0)]], device atomic_uint *sums [[buffer(1)]]\n"
"#define COUNT atomic_fetch_add_explicit(&sums[q.number], 1 + uint(in.at.x) * 64, memory_order_relaxed)\n"
"fragment float4 f0(IN) { return q.colour; }\n"
"fragment float4 f1(IN) { if (gone(in.at, q.pattern)) discard_fragment(); return q.colour; }\n"
"[[early_fragment_tests]] fragment float4 f2(IN) { if (gone(in.at, q.pattern)) discard_fragment(); return q.colour; }\n"
"fragment float4 f3(IN) { COUNT; return q.colour; }\n"
"[[early_fragment_tests]] fragment float4 f4(IN) { COUNT; return q.colour; }\n"
"fragment float4 f5(IN) { if (gone(in.at, q.pattern)) discard_fragment(); COUNT; return q.colour; }\n"
"[[early_fragment_tests]] fragment float4 f6(IN) { if (gone(in.at, q.pattern)) discard_fragment(); COUNT; return q.colour; }\n"
"fragment float4 f7(IN) { COUNT; if (gone(in.at, q.pattern)) discard_fragment(); return q.colour; }\n"
"struct D { float4 c [[color(0)]]; float z [[depth(any)]]; };\nstruct L { float4 c [[color(0)]]; float z [[depth(less)]]; };\nstruct G { float4 c [[color(0)]]; float z [[depth(greater)]]; };\n"
"fragment D f8(IN) { return { q.colour, gone(in.at, q.pattern) ? 0.25f : in.at.z }; }\n"
"fragment L f9(IN) { return { q.colour, gone(in.at, q.pattern) ? in.at.z * 0.5f : in.at.z }; }\n"
"fragment G f10(IN) { return { q.colour, gone(in.at, q.pattern) ? in.at.z * 0.5f + 0.5f : in.at.z }; }\n"
"struct M { float4 c [[color(0)]]; uint m [[sample_mask]]; };\n"
"fragment M f11(IN) { return { q.colour, gone(in.at, q.pattern) ? q.mask : 15u }; }\n"
"[[early_fragment_tests]] fragment M f12(IN) { return { q.colour, gone(in.at, q.pattern) ? q.mask : 15u }; }\n"
"fragment D f13(IN) { if (gone(in.at, q.pattern)) discard_fragment(); COUNT; return { q.colour, in.at.z + 0.125f }; }\n"
"fragment D f16(IN) { const float z = in.at.z * 4 - 1; return { q.colour, gone(in.at, q.pattern) ? as_type<float>(0x7fc00000u | q.number) : z }; }\n" // (from -1 to 3, and what is no number)
"struct S { float4 c [[color(0)]]; uint s [[stencil]]; };\n"
"fragment float4 f14(IN, uint m [[sample_mask]]) { atomic_fetch_add_explicit(&sums[q.number], m, memory_order_relaxed); return q.colour; }\n"
"fragment float4 f15(IN, float4 was [[color(0)]]) { if (gone(in.at, q.pattern)) discard_fragment(); return was.gbra * 0.5f + q.colour * 0.5f; }\n"
"kernel void samples(texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { for (uint s = 0; s < 4; s++) out[(p.y * 32 + p.x) * 4 + s] = t.read(p, s); }\n"
"kernel void depths(depth2d_ms<float> t [[texture(0)]], device float *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { for (uint s = 0; s < 4; s++) out[(p.y * 32 + p.x) * 4 + s] = t.read(p, s); }\n"
"kernel void stencils(texture2d_ms<uint> t [[texture(0)]], device uint *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { for (uint s = 0; s < 4; s++) out[(p.y * 32 + p.x) * 4 + s] = t.read(p, s).x; }\n"
"kernel void samples1(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[p.y * 32 + p.x] = t.read(p); }\n"
"kernel void depths1(depth2d<float> t [[texture(0)]], device float *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[p.y * 32 + p.x] = t.read(p); }\n"
"kernel void stencils1(texture2d<uint> t [[texture(0)]], device uint *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[p.y * 32 + p.x] = t.read(p).x; }\n";
enum { kFunctions = 17 };
struct Quad { float box[4]; float z; uint32_t pattern, mask, number; float colour[4]; };

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "tests <folder> <seed> <cases>\n");
            return 2;
        }
        setlinebuf(stdout);
        const BOOL real = getenv("V3DREAL") != NULL;
        id<MTLDevice> device = pretendDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
        if (library == nil) {
            printf("tests: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        const NSUInteger seed = (NSUInteger)atoi(argv[2]), cases = (NSUInteger)atoi(argv[3]);
        const char *one = getenv("CASE"), *some = getenv("DRAWS"); // that case alone; only its first draws
        NSMutableDictionary *pipelines = [NSMutableDictionary dictionary];
        NSUInteger right = 0, tried = 0;
        for (NSUInteger k = 0; k < cases; k++) @autoreleasepool {
            if (one != NULL && k != (NSUInteger)atoi(one)) {
                continue;
            }
            gState = seed * 7000003 + k;
            any();
            const NSUInteger samples = upTo(1) == 0 ? 1 : 4, kind = upTo(3); // a depth; a depth of 16 bits; both; a stencil
            const MTLPixelFormat deep = kind == 0 ? MTLPixelFormatDepth32Float : kind == 1 ? MTLPixelFormatDepth16Unorm : kind == 2 ? MTLPixelFormatDepth32Float_Stencil8 : MTLPixelFormatInvalid;
            const MTLPixelFormat marks = kind == 2 ? MTLPixelFormatDepth32Float_Stencil8 : kind == 3 ? MTLPixelFormatStencil8 : MTLPixelFormatInvalid;
            NSMutableString *said = [NSMutableString stringWithFormat:@"case %lu: %lu samples, depth %lu, stencil %lu", (unsigned long)k, (unsigned long)samples, (unsigned long)deep, (unsigned long)marks];
            MTLTextureDescriptor *t = [MTLTextureDescriptor new];
            t.textureType = samples == 4 ? MTLTextureType2DMultisample : MTLTextureType2D;
            t.sampleCount = samples;
            t.width = t.height = kSide;
            t.storageMode = MTLStorageModePrivate;
            t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            t.pixelFormat = MTLPixelFormatRGBA32Float;
            const BOOL halves = samples == 4 || upTo(1) == 0;
            t.pixelFormat = halves ? MTLPixelFormatRGBA16Float : MTLPixelFormatRGBA8Unorm;
            id<MTLTexture> colour = [device newTextureWithDescriptor:t], depth = nil, stencil = nil;
            if (deep != MTLPixelFormatInvalid) {
                t.pixelFormat = deep;
                depth = [device newTextureWithDescriptor:t];
            }
            if (marks != MTLPixelFormatInvalid) {
                t.pixelFormat = marks;
                stencil = marks == deep ? depth : [device newTextureWithDescriptor:t];
            }
            id<MTLBuffer> sums = [device newBufferWithLength:kDraws * 4 options:MTLResourceStorageModeShared], counts = [device newBufferWithLength:(kDraws + 1) * 8 options:MTLResourceStorageModeShared];
            memset(sums.contents, 0, sums.length);
            memset(counts.contents, 0, counts.length);
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
            p.colorAttachments[0].texture = colour;
            p.colorAttachments[0].loadAction = MTLLoadActionClear;
            p.colorAttachments[0].storeAction = MTLStoreActionStore;
            p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
            p.visibilityResultBuffer = counts;
            if (depth != nil) {
                p.depthAttachment.texture = depth;
                p.depthAttachment.loadAction = MTLLoadActionClear;
                p.depthAttachment.storeAction = MTLStoreActionStore;
                p.depthAttachment.clearDepth = (double)upTo(4) / 4;
            }
            if (stencil != nil) {
                p.stencilAttachment.texture = stencil;
                p.stencilAttachment.loadAction = MTLLoadActionClear;
                p.stencilAttachment.storeAction = MTLStoreActionStore;
                p.stencilAttachment.clearStencil = (uint32_t)upTo(255);
            }
            id<MTLCommandBuffer> c = [queue commandBuffer];
            id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
            BOOL good = YES;
            const uint32_t anew = (uint32_t)upTo(2 * kDraws); // there the pass ends, and another goes on with what it left
            for (uint32_t draw = 0; draw < kDraws; draw++) {
                if (draw == anew) {
                    [said appendString:@"\n   (another pass)"];
                    [e endEncoding];
                    p.colorAttachments[0].loadAction = MTLLoadActionLoad;
                    p.depthAttachment.loadAction = MTLLoadActionLoad;
                    p.stencilAttachment.loadAction = MTLLoadActionLoad;
                    e = [c renderCommandEncoderWithDescriptor:p];
                }
                const NSUInteger wished = upTo(kFunctions - 1), function = (depth == nil || kind == 1) && ((wished >= 8 && wished <= 10) || wished == 13 || wished == 16) ? 5 : wished, blends = upTo(2) == 0, mask = upTo(3) == 0 ? upTo(15) : 15;
                NSNumber *key = @(function | blends << 5 | mask << 6 | samples << 10 | kind << 14 | (NSUInteger)halves << 16);
                if (pipelines[key] == nil) {
                    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
                    d.vertexFunction = [library newFunctionWithName:@"v"];
                    d.fragmentFunction = [library newFunctionWithName:[NSString stringWithFormat:@"f%lu", (unsigned long)function]];
                    d.rasterSampleCount = samples;
                    d.colorAttachments[0].pixelFormat = colour.pixelFormat;
                    d.colorAttachments[0].writeMask = mask;
                    d.colorAttachments[0].blendingEnabled = blends;
                    d.colorAttachments[0].sourceRGBBlendFactor = d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
                    d.colorAttachments[0].sourceAlphaBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
                    d.depthAttachmentPixelFormat = deep;
                    d.stencilAttachmentPixelFormat = marks;
                    pipelines[key] = [device newRenderPipelineStateWithDescriptor:d error:&error] ?: (id)NSNull.null;
                    if (pipelines[key] == NSNull.null) {
                        printf("tests: f%lu: FAILED: no pipeline: %s\n", (unsigned long)function, error.localizedDescription.UTF8String);
                    }
                }
                MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
                NSUInteger compare = depth == nil ? 7 : upTo(3) == 0 ? upTo(7) : (NSUInteger[]){1, 3, 4, 6, 7}[upTo(4)]; // (a depth of 16 bits is one that these can say, k / 15: whether a GPU rounds the depth of a draw before it compares is its own affair.) Metal: 0 never, 1 less, 2 equal, 3 less or equal, 4 greater, 5 not equal, 6 greater or equal, 7 always
                const BOOL writes = depth != nil && upTo(3) != 0;
                if (function == 16 && (compare == 7 || compare == 5)) {
                    compare = 4; // (what is no number fails every test on an M4 Max, also "always" and "not equal". What a V3D does is not known; the software lets it pass those two)
                }
                s.depthCompareFunction = compare;
                s.depthWriteEnabled = writes;
                NSUInteger faces[2][6];
                for (int face = 0; face < 2; face++) {
                    MTLStencilDescriptor *f = [MTLStencilDescriptor new];
                    f.stencilCompareFunction = faces[face][0] = upTo(1) == 0 ? 7 : upTo(7);
                    f.stencilFailureOperation = faces[face][1] = upTo(7);
                    f.depthFailureOperation = faces[face][2] = upTo(7);
                    f.depthStencilPassOperation = faces[face][3] = upTo(7);
                    f.readMask = (uint32_t)(faces[face][4] = upTo(1) == 0 ? 255 : upTo(255));
                    f.writeMask = (uint32_t)(faces[face][5] = upTo(1) == 0 ? 255 : upTo(255));
                    if (stencil != nil) {
                        if (face == 0) {
                            s.frontFaceStencil = f;
                        } else {
                            s.backFaceStencil = f;
                        }
                    }
                }
                const NSUInteger x = upTo(kSide - 2), y = upTo(kSide - 2), w = 1 + upTo(kSide - x - 1), h = 1 + upTo(kSide - y - 1), turned = upTo(1), front = upTo(255), back = upTo(255), counted = upTo(2);
                struct Quad q = {.box = {turned ? -1 : 1}, .z = kind == 1 ? (float)upTo(15) / 15 : (float)upTo(16) / 16, .pattern = any(), .mask = (uint32_t)upTo(15), .number = draw,
                                 .colour = {(float)upTo(8) / 8, (float)upTo(8) / 8, (float)upTo(8) / 8, (float)upTo(8) / 8}};
                if (upTo(3) == 0) {
                    q.pattern = 0xffff;
                }
                // Where the depth lies in the viewport, and whether what is outside of it is clamped: exact in 32-bit floats. (With 16 bits, and with a function's own depth, no other viewport
                // while clamping: an M4 Max clamps such a depth to the viewport's, which ours does not)
                static const double ranges[][2] = {{0, 1}, {1, 0}, {0.25, 0.75}, {0.5, 1}, {0.75, 0.25}};
                const BOOL own_ = function == 8 || function == 9 || function == 10 || function == 13 || function == 16, clamps = upTo(2) == 0;
                const NSUInteger range = upTo(1) == 0 || (clamps && own_) ? 0 : upTo(kind == 1 ? 1 : 4);
                // (nor a depth outside of a smaller range: an M4 Max clamps it for a function that gives nothing up, and leaves it as it is where the function does, has early tests or a mask)
                if (upTo(7) == 0 && !own_ && !(clamps && range > 1)) { // (nor what a function is told of a depth that is clamped: an M4 Max says where it was, the software where it is, and what a V3D says is not known)
                    q.z = upTo(1) == 0 ? -0.25f : 1.25f;
                }
                if (samples == 1 && function == 12) {
                    q.mask |= 1; // (without it an M4 Max draws the pixel all the same where the tests come first, and with four samples or late tests it does not: not explained. A V3D leaves it out)
                }
                if (some != NULL && draw >= (uint32_t)atoi(some)) {
                    continue;
                }
                [said appendFormat:@"\n   %u: f%lu, %lu x %lu at %lu, %lu, %s, z %g, pattern %04x, mask %u; blends %lu, writes %lx; depth %lu%s, from %g to %g%s; counted %lu", draw, (unsigned long)function, (unsigned long)w, (unsigned long)h, (unsigned long)x, (unsigned long)y,
                                   turned ? "back" : "front", (double)q.z, q.pattern & 0xffff, q.mask, (unsigned long)blends, (unsigned long)mask, (unsigned long)compare, writes ? " written" : "", ranges[range][0], ranges[range][1], clamps ? ", clamped" : "", (unsigned long)counted];
                if (stencil != nil) {
                    const NSUInteger *f = faces[turned];
                    [said appendFormat:@"; stencil %lu: %lu, %lu, %lu, masks %lx and %lx, of %lx", (unsigned long)f[0], (unsigned long)f[1], (unsigned long)f[2], (unsigned long)f[3], (unsigned long)f[4], (unsigned long)f[5], (unsigned long)(turned ? back : front)];
                }
                if (pipelines[key] == NSNull.null) {
                    good = NO;
                    continue;
                }
                [e setRenderPipelineState:pipelines[key]];
                [e setDepthStencilState:[device newDepthStencilStateWithDescriptor:s]];
                [e setStencilFrontReferenceValue:(uint32_t)front backReferenceValue:(uint32_t)back];
                [e setFrontFacingWinding:MTLWindingCounterClockwise];
                [e setVisibilityResultMode:counted offset:counted == 0 ? 0 : 8 * (draw + 1)];
                [e setVertexBytes:&q length:sizeof(q) atIndex:0];
                [e setFragmentBytes:&q length:sizeof(q) atIndex:0];
                [e setFragmentBuffer:sums offset:0 atIndex:1];
                [e setViewport:(MTLViewport){0, 0, kSide, kSide, ranges[range][0], ranges[range][1]}];
                [e setDepthClipMode:clamps ? MTLDepthClipModeClamp : MTLDepthClipModeClip];
                [e setScissorRect:(MTLScissorRect){x, y, w, h}];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [e endEncoding];
            // what is there then, by functions
            id<MTLTexture> seen = stencil == nil ? nil : marks == MTLPixelFormatStencil8 ? stencil : [stencil newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
            NSMutableArray<id<MTLBuffer>> *outs = [NSMutableArray array];
            NSArray *of = @[colour, depth ?: (id)NSNull.null, seen ?: (id)NSNull.null], *names = @[@"samples", @"depths", @"stencils"];
            for (NSUInteger n = 0; n < 3; n++) {
                if (of[n] == NSNull.null) {
                    continue;
                }
                NSString *name = samples == 4 ? names[n] : [names[n] stringByAppendingString:@"1"];
                pipelines[name] = pipelines[name] ?: [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
                id<MTLBuffer> out = [device newBufferWithLength:kSide * kSide * samples * (n == 0 ? 16 : 4) options:MTLResourceStorageModeShared];
                id<MTLComputeCommandEncoder> r = [c computeCommandEncoder];
                [r setComputePipelineState:pipelines[name]];
                [r setTexture:of[n] atIndex:0];
                [r setBuffer:out offset:0 atIndex:0];
                [r dispatchThreads:MTLSizeMake(kSide, kSide, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                [r endEncoding];
                [outs addObject:out];
            }
            [c commit];
            [c waitUntilCompleted];
            tried++;
            if (c.error != nil || !good) {
                printf("tests: %s: FAILED: %s\n", said.UTF8String, c.error.localizedDescription.UTF8String ?: "a pipeline");
                continue;
            }
            [outs addObject:sums];
            [outs addObject:counts];
            NSMutableData *all = [NSMutableData data];
            for (id<MTLBuffer> b in outs) {
                [all appendBytes:b.contents length:b.length];
            }
            NSString *file = [NSString stringWithFormat:@"%s/tests-%lu-%lu.numbers", argv[1], (unsigned long)seed, (unsigned long)k];
            if (real) {
                [all writeToFile:file atomically:YES];
                right++;
                continue;
            }
            NSData *theirs = [NSData dataWithContentsOfFile:file];
            const uint8_t *a = all.bytes, *b = theirs.bytes;
            if (theirs.length != all.length) {
                printf("tests: %s: FAILED: nothing to compare with\n", said.UTF8String);
                continue;
            }
            NSMutableString *wrong = [NSMutableString string];
            NSUInteger at = 0;
            NSArray *words = depth != nil && stencil != nil ? @[@"colour", @"depth", @"stencil", @"sums", @"counts"] : depth != nil ? @[@"colour", @"depth", @"sums", @"counts"] : @[@"colour", @"stencil", @"sums", @"counts"];
            for (NSUInteger n = 0; n < outs.count; n++) {
                NSUInteger far = 0;
                const NSUInteger count = outs[n].length / 4;
                for (NSUInteger i = 0; i < count; i++) {
                    uint32_t x, y;
                    memcpy(&x, a + at + 4 * i, 4);
                    memcpy(&y, b + at + 4 * i, 4);
                    float fx, fy;
                    memcpy(&fx, &x, 4);
                    memcpy(&fy, &y, 4);
                    BOOL same = x == y;
                    if (!same && n + 2 < outs.count && ![words[n] isEqual:@"stencil"]) {
                        same = fabsf(fx - fy) <= ([words[n] isEqual:@"colour"] && !halves ? 1.01f / 255 : 1 / 16384.0f);
                    } else if (!same && n + 1 == outs.count && i % 2 == 0) { // Metal says of the mode "boolean" that it is not 0
                        uint32_t *mine = (uint32_t *)(a + at);
                        same = mine[i] != 0 && y != 0 && ([said containsString:@"counted 1"] && [said rangeOfString:[NSString stringWithFormat:@"\n   %lu: [^\n]*counted 1", (unsigned long)(i / 2 - 1)] options:NSRegularExpressionSearch].location != NSNotFound);
                    }
                    if (n + 2 == outs.count && samples == 4) {
                        continue; // (an M4 Max runs a function that writes into a buffer up to four times for a pixel of four samples, a V3D once; Metal does not say how often)
                    }
                    if (!same && far++ == 0) {
                        [wrong appendFormat:@" %@: number %lu is %g (%x), not %g (%x)", words[n], (unsigned long)i, (double)fx, x, (double)fy, y];
                    }
                }
                if (far != 0) {
                    [wrong appendFormat:@", %lu of %lu;", (unsigned long)far, (unsigned long)count];
                }
                at += outs[n].length;
            }
            if (wrong.length != 0) {
                printf("tests: %s\n   FAILED:%s\n", said.UTF8String, wrong.UTF8String);
            } else {
                right++;
            }
        }
        printf("tests: %lu of %lu cases as this Mac's GPU has them, on %s\n", (unsigned long)right, (unsigned long)tried, device.name.UTF8String);
        return right != tried;
    }
}
