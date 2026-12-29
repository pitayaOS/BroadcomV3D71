// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  itself.m
//
//  A pass that samples the picture it draws into. The GPU draws tile after tile, each with all draws, so a tile must not find in the picture what a later draw put into the tiles before it. Each case: a picture with
//  known pixels, of which a pass that loads it copies one half into the other and then, behind a barrier, paints over the half that was read. The copied half has to have what was there before.
//  The same with a texture or a buffer that is no attachment: a draw reads all of it, and behind a barrier the function of another draw writes there.
//  tools/itself.sh runs it with the V3D in software.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import "anyv3d.h"

static NSString *const kFunctions = @
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct V { float4 at [[position]]; };\n"
"vertex V corner(uint k [[vertex_id]], constant float4 &r [[buffer(0)]]) { float2 c = float2(k == 1 || k == 2 || k == 4, k == 2 || k == 4 || k == 5), p = mix(r.xy, r.zw, c); return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1)}; }\n"
"fragment float4 beside(V v [[stage_in]], texture2d<float> t [[texture(0)]], constant int2 &by [[buffer(0)]]) { return t.read(uint2(int2(v.at.xy) + by)); }\n"
"fragment float4 leveled(V v [[stage_in]], texture2d<float> t [[texture(0)]], constant int2 &by [[buffer(0)]]) { return t.read(uint2(int2(v.at.xy) + by), 1); }\n"
"fragment float4 four(V v [[stage_in]], texture2d_ms<float> t [[texture(0)]], constant int2 &by [[buffer(0)]]) { return t.read(uint2(int2(v.at.xy) + by), 0); }\n"
"fragment float4 across(V v [[stage_in]], texture2d<float> t [[texture(0)]], device const float4 *b [[buffer(0)]], constant uint2 &size [[buffer(1)]]) { uint2 p = uint2(v.at.xy); p.x = size.x - 1 - p.x;"
" return p.y < 100 ? t.read(p) : b[p.y * size.x + p.x]; }\n"
"fragment void fillTexture(V v [[stage_in]], texture2d<float, access::write> t [[texture(0)]]) { t.write(float4(1, 0, 1, 1), uint2(v.at.xy)); }\n"
"fragment void fillBuffer(V v [[stage_in]], device float4 *b [[buffer(0)]], constant uint2 &size [[buffer(1)]]) { uint2 p = uint2(v.at.xy); b[p.y * size.x + p.x] = float4(1, 0, 1, 1); }\n"
"fragment void fillBufferByTexture(V v [[stage_in]], texture_buffer<float, access::write> t [[texture(1)]], constant uint2 &size [[buffer(1)]]) { uint2 p = uint2(v.at.xy); t.write(float4(1, 0, 1, 1), p.y * size.x + p.x); }\n"
"vertex V fillBufferEarly(uint k [[vertex_id]], device float4 *b [[buffer(1)]]) { b[k] = float4(1, 0, 1, 1); return {float4(5, 5, 0, 1)}; }\n"
"vertex V fillTextureEarly(uint k [[vertex_id]], texture2d<float, access::write> t [[texture(0)]]) { t.write(float4(1, 0, 1, 1), uint2(k % t.get_width(), k / t.get_width())); return {float4(5, 5, 0, 1)}; }\n"
"struct C { float4 at [[position]]; float4 c; };\n"
"vertex C coloured(uint k [[vertex_id]], constant float4 &r [[buffer(0)]], device const float4 *b [[buffer(1)]]) { float2 c = float2(k == 1 || k == 2 || k == 4, k == 2 || k == 4 || k == 5), p = mix(r.xy, r.zw, c); return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), b[k]}; }\n"
"fragment float4 itsColour(C v [[stage_in]]) { return v.c; }\n"
"fragment float4 paint(constant float4 &c [[buffer(0)]]) { return c; }\n";

enum How { kFirst, kPainted, kView, kLevel, kWhole, kFour, kHows };
static const char *const kNames[] = {"the first draw reads it", "something is painted before", "it is read by a view", "it is a level that is read by a view", "it is a level, and read by the texture that has all", "it has four samples a pixel"};

/// Nil, or what is wrong. `byVertices`: a vertex function reads it. `apart`: the two draws are in encoders of their own of a parallel one
static NSString *writesWhatWasRead(id<MTLDevice> device, id<MTLLibrary> library, NSString *writer, BOOL byVertices, BOOL apart)
{
    enum { W = 300, H = 220 };
    NSError *error = nil;
    id<MTLRenderPipelineState> states[2] = {nil};
    for (int k = 0; k < 2; k++) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        const BOOL early = k == 1 && [writer hasSuffix:@"Early"]; // a vertex function writes
        d.vertexFunction = [library newFunctionWithName:early ? writer : k == 0 && byVertices ? @"coloured" : @"corner"];
        d.fragmentFunction = [library newFunctionWithName:k == 0 ? (byVertices ? @"itsColour" : @"across") : early ? @"paint" : writer];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        states[k] = [device newRenderPipelineStateWithDescriptor:d error:&error];
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> into = [device newTextureWithDescriptor:d], read = [device newTextureWithDescriptor:d];
    id<MTLBuffer> bytes = [device newBufferWithLength:W * H * 16 options:MTLResourceStorageModeShared];
    NSMutableData *pixels = [NSMutableData dataWithLength:W * H * 4];
    uint32_t *words = pixels.mutableBytes;
    for (int i = 0; i < W * H; i++) {
        words[i] = 0xff00ff00;
        memcpy((float *)bytes.contents + 4 * i, (float[]){0, 1, 0, 1}, 16);
    }
    [read replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:words bytesPerRow:W * 4];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
    id<MTLParallelRenderCommandEncoder> parts = apart ? [buffer parallelRenderCommandEncoderWithDescriptor:p] : nil;
    id<MTLRenderCommandEncoder> const only = apart ? nil : [buffer renderCommandEncoderWithDescriptor:p], encoders[2] = {only ?: [parts renderCommandEncoder], only ?: [parts renderCommandEncoder]};
    const float all[4] = {0, 0, 1, 1};
    const uint32_t size[2] = {W, H};
    MTLTextureDescriptor *over = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:W * H resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderWrite];
    id<MTLTexture> const words4 = [bytes newTextureWithDescriptor:over offset:0 bytesPerRow:W * H * 16];
    const BOOL early = [writer hasSuffix:@"Early"];
    for (int k = 0; k < 2; k++) {
        id<MTLRenderCommandEncoder> const e = encoders[k];
        if (k == 1) {
            [e memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures afterStages:byVertices ? MTLRenderStageVertex : MTLRenderStageFragment
                         beforeStages:early ? MTLRenderStageVertex : MTLRenderStageFragment];
        }
        [e setVertexBytes:all length:sizeof(all) atIndex:0];
        [e setFragmentTexture:read atIndex:0];
        [e setFragmentBuffer:bytes offset:0 atIndex:0];
        [e setFragmentBytes:size length:sizeof(size) atIndex:1];
        [e setVertexBuffer:bytes offset:0 atIndex:1];
        [e setVertexTexture:read atIndex:0];
        [e setFragmentTexture:words4 atIndex:1];
        [e setRenderPipelineState:states[k]];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:k == 1 && early ? W * H : 6];
    }
    [encoders[0] endEncoding];
    [apart ? encoders[1] : nil endEncoding];
    [parts endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    [into getBytes:words bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    int bad = 0;
    for (int i = 0; i < W * H; i++) {
        bad += words[i] != 0xff00ff00;
    }
    return bad == 0 && buffer.error == nil ? nil : [NSString stringWithFormat:@"%@%s%s: %d of %d pixels%s%s", writer, apart ? " in another encoder of a parallel one" : "", byVertices ? ", what its vertex function reads" : "", bad, W * H, buffer.error != nil ? ", " : "", buffer.error.localizedDescription.UTF8String ?: ""];
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    int wrong = 0;
    @autoreleasepool {
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")] load];
        id<MTLDevice> const device = anyV3D();
        if (device == nil) {
            printf("itself: FAILED: no V3D\n");
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kFunctions options:nil error:&error];
        enum { kBeside, kPaint, kLeveled, kFourBeside, kFourPaint, kFourFrom, kStates };
        static NSString *const functions[kStates] = {@"beside", @"paint", @"leveled", @"four", @"paint", @"beside"};
        id<MTLRenderPipelineState> states[kStates] = {nil};
        for (int k = 0; k < kStates; k++) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:@"corner"];
            d.fragmentFunction = [library newFunctionWithName:functions[k]];
            d.rasterSampleCount = k >= kFourBeside ? 4 : 1;
            d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            states[k] = [device newRenderPipelineStateWithDescriptor:d error:&error];
        }
        for (NSString *writer in @[@"fillTexture", @"fillBuffer", @"fillBufferByTexture", @"fillTextureEarly", @"fillBufferEarly"]) {
            for (int k = 0; k < 2 * (1 + [writer hasPrefix:@"fillBuffer"]); k++) {
                NSString *said = writesWhatWasRead(device, library, writer, k > 1, k % 2);
                if (said != nil) {
                    printf("itself: WRONG: what a draw reads is written by a later one, behind a barrier, with %s\n", said.UTF8String);
                    wrong++;
                }
            }
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        for (int size = 0; size < 4; size++) {
            const BOOL apart = size == 3; // the draw that reads and the one that paints are in encoders of their own of a parallel one
            const NSUInteger w = (const NSUInteger[]){300, 130, 520, 300}[size], h = (const NSUInteger[]){220, 70, 260, 220}[size], half = w / 2;
            for (int how = 0; how < kHows; how++) {
                if (apart && how == kPainted) {
                    continue; // (what was painted before would be read in the same encoder, where a pass cannot be cut)
                }
                for (int back = 0; back < 2; back++) { // from the left into the right, or the other way round
                    for (int sampled = 0; sampled < 2; sampled++) { // whether it has a copy for sampling when the pass is encoded
                        const NSUInteger level = how == kLevel || how == kWhole;
                        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w << level height:h << level mipmapped:NO];
                        d.mipmapLevelCount = 1 + level;
                        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
                        d.storageMode = MTLStorageModeShared;
                        id<MTLTexture> t = [device newTextureWithDescriptor:d], read = how == kView || how == kLevel ? [t newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(0, 1)] : t;
                        uint32_t *was = malloc(w * h * 4), *is = malloc(w * h * 4);
                        for (NSUInteger i = 0; i < w * h; i++) {
                            was[i] = 0xff000000 | (uint32_t)(i * 2654435761u >> 8);
                        }
                        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level withBytes:was bytesPerRow:w * 4];
                        id<MTLCommandBuffer> buffer = [queue commandBuffer];
                        const float all[4] = {0, 0, 1, 1};
                        const int none[2] = {0, 0};
                        id<MTLTexture> const one = t;
                        if (how == kFour) { // which gets the pixels by a pass, and gives them to the other one at last
                            MTLTextureDescriptor *f = [d copy];
                            f.textureType = MTLTextureType2DMultisample;
                            f.sampleCount = 4;
                            f.storageMode = MTLStorageModePrivate;
                            t = read = [device newTextureWithDescriptor:f];
                            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                            p.colorAttachments[0].texture = t;
                            p.colorAttachments[0].storeAction = MTLStoreActionStore;
                            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                            [e setRenderPipelineState:states[kFourFrom]];
                            [e setVertexBytes:all length:sizeof(all) atIndex:0];
                            [e setFragmentBytes:none length:sizeof(none) atIndex:0];
                            [e setFragmentTexture:one atIndex:0];
                            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                            [e endEncoding];
                        }
                        const int reads = how == kFour ? kFourBeside : how == kWhole ? kLeveled : kBeside, paints = how == kFour ? kFourPaint : kPaint;
                        if (sampled && how != kFour) {
                            MTLTextureDescriptor *o = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
                            o.usage = MTLTextureUsageRenderTarget;
                            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                            p.colorAttachments[0].texture = [device newTextureWithDescriptor:o];
                            p.colorAttachments[0].storeAction = MTLStoreActionStore;
                            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                            [e setRenderPipelineState:states[reads]];
                            [e setVertexBytes:all length:sizeof(all) atIndex:0];
                            [e setFragmentBytes:none length:sizeof(none) atIndex:0];
                            [e setFragmentTexture:read atIndex:0];
                            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                            [e endEncoding];
                        }
                        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                        p.colorAttachments[0].texture = t;
                        p.colorAttachments[0].level = level;
                        p.colorAttachments[0].loadAction = MTLLoadActionLoad;
                        p.colorAttachments[0].storeAction = MTLStoreActionStore;
                        id<MTLParallelRenderCommandEncoder> parts = apart ? [buffer parallelRenderCommandEncoderWithDescriptor:p] : nil;
                        id<MTLRenderCommandEncoder> e = apart ? [parts renderCommandEncoder] : [buffer renderCommandEncoderWithDescriptor:p], next = [parts renderCommandEncoder];
                        const float left[4] = {0, 0, (float)half / w, 1}, right[4] = {(float)half / w, 0, (float)(2 * half) / w, 1}, line[4] = {0, 0, 1, 3.0f / h}, first[4] = {0.2f, 0.4f, 0.6f, 1}, second[4] = {1, 0, 1, 1};
                        const int by[2] = {back ? (int)half : -(int)half, 0};
                        if (how == kPainted) {
                            [e setRenderPipelineState:states[paints]];
                            [e setVertexBytes:line length:sizeof(line) atIndex:0];
                            [e setFragmentBytes:first length:sizeof(first) atIndex:0];
                            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                            for (NSUInteger i = 0; i < 3 * w; i++) {
                                was[i] = 0xff336699;
                            }
                        }
                        [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                        [e setRenderPipelineState:states[reads]];
                        [e setVertexBytes:back ? left : right length:sizeof(left) atIndex:0];
                        [e setFragmentBytes:by length:sizeof(by) atIndex:0];
                        [e setFragmentTexture:read atIndex:0];
                        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                        if (apart) {
                            [e endEncoding];
                            e = next;
                        }
                        [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                        [e setRenderPipelineState:states[paints]];
                        [e setVertexBytes:back ? right : left length:sizeof(left) atIndex:0];
                        [e setFragmentBytes:second length:sizeof(second) atIndex:0];
                        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                        [e endEncoding];
                        [parts endEncoding];
                        if (how == kFour) {
                            MTLRenderPassDescriptor *q = [MTLRenderPassDescriptor renderPassDescriptor];
                            q.colorAttachments[0].texture = t;
                            q.colorAttachments[0].loadAction = MTLLoadActionLoad;
                            q.colorAttachments[0].resolveTexture = t = one;
                            q.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                            [[buffer renderCommandEncoderWithDescriptor:q] endEncoding];
                        }
                        [buffer commit];
                        [buffer waitUntilCompleted];
                        [t getBytes:is bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level];
                        NSUInteger bad = 0;
                        for (NSUInteger y = 0; y < h; y++) {
                            for (NSUInteger x = 0; x < 2 * half; x++) {
                                const BOOL copied = back ? x < half : x >= half;
                                bad += is[y * w + x] != (copied ? was[y * w + (NSUInteger)((NSInteger)x + by[0])] : 0xffff00ff);
                            }
                        }
                        if (bad != 0 || buffer.status != MTLCommandBufferStatusCompleted) {
                            printf("itself: WRONG: %lu x %lu%s, %s, %s, %s: %lu of %lu pixels%s%s\n", (unsigned long)w, (unsigned long)h, apart ? ", in two encoders of a parallel one" : "", kNames[how], back ? "from the right" : "from the left", sampled ? "sampled before" : "not sampled before",
                                   (unsigned long)bad, (unsigned long)(2 * half * h), buffer.error != nil ? ", " : "", buffer.error.localizedDescription.UTF8String ?: "");
                            wrong++;
                        }
                        free(was);
                        free(is);
                    }
                }
            }
        }
    }
    printf("itself: %d of 108 passes are wrong\n", wrong);
    return wrong != 0;
}
