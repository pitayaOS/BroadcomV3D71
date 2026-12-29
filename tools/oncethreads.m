// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  oncethreads.m
//
//  Four threads with a queue each: every one draws passes into a picture of its own that are joined or wait (BroadcomV3D71Together.h), takes corners out of it, and samples the pictures of the others, which they draw
//  meanwhile. What comes out of the others' is nobody's business, but nobody may wait for ever, and what goes into the own picture only by the own passes is the same for every number of threads: a number
//  for each thread. To be run with the thread sanitizer too (once-machine.sh).
//
//  oncethreads <functions, tools/once.metal> <pictures> <threads> [<pixels a side, 480>]    (from 1088 on the GPU's groups of tiles are more than one each: who makes some tiles writes others too)
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { kMost = 8 };
static int kSide = 480;
struct Corner { float at[2], from[2]; };
struct Said { float colour[4], by[4]; };
static id<MTLTexture> gOwn[kMost];
static id<MTLTexture> gIcon;

int main(int argc, char **argv)
{
    if (argc < 4) {
        return 2;
    }
    kSide = argc > 4 ? atoi(argv[4]) : kSide;
    const int pictures = atoi(argv[2]), threads = MIN(atoi(argv[3]), kMost);
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    id<MTLLibrary> library = [d newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
    id<MTLSamplerState> sampler = [d newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    id<MTLTexture> (^texture)(NSUInteger) = ^(NSUInteger side) {
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:side height:side mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        t.storageMode = MTLStorageModeShared;
        id<MTLTexture> made = [d newTextureWithDescriptor:t];
        NSMutableData *data = [NSMutableData dataWithLength:side * side * 4];
        for (NSUInteger i = 0; i < data.length; i++) {
            ((uint8_t *)data.mutableBytes)[i] = (uint8_t)(i * 7 + i / 977);
        }
        [made replaceRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:0 withBytes:data.bytes bytesPerRow:side * 4];
        return made;
    };
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [library newFunctionWithName:@"corners"];
    p.fragmentFunction = [library newFunctionWithName:@"paint"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> pipeline = [d newRenderPipelineStateWithDescriptor:p error:NULL];
    for (int k = 0; k < threads; k++) {
        gOwn[k] = texture(kSide);
    }
    gIcon = texture(64);
    dispatch_group_t group = dispatch_group_create();
    for (int k = 0; k < threads; k++) {
        dispatch_group_enter(group);
        [NSThread detachNewThreadWithBlock:^{
            id<MTLCommandQueue> queue = [d newCommandQueue];
            id<MTLTexture> small = texture(84), thrown = texture(200);
            void (^pass)(id<MTLCommandBuffer>, id<MTLTexture>, id<MTLTexture>, float, float, float, float, float, MTLLoadAction) = ^(id<MTLCommandBuffer> b, id<MTLTexture> into, id<MTLTexture> from, float x, float y, float w,
                                                                                                                             float where, float much, MTLLoadAction load) {
                MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor];
                r.colorAttachments[0].texture = into;
                r.colorAttachments[0].loadAction = load;
                r.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:r];
                const float l = x * 2 - 1, t = 1 - y * 2, z = l + 2 * w, v = t - 2 * w, f = where, g = where + much;
                const struct Corner q[6] = {{{l, t}, {f, f}}, {{z, t}, {g, f}}, {{l, v}, {f, g}}, {{z, t}, {g, f}}, {{z, v}, {g, g}}, {{l, v}, {f, g}}};
                const struct Said said = {{0.9f, 0.8f, 1, 1}, {0}};
                [e setRenderPipelineState:pipeline];
                [e setVertexBytes:q length:sizeof(q) atIndex:0];
                [e setVertexBytes:&said length:sizeof(said) atIndex:1];
                [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentTexture:from atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                [e endEncoding];
            };
            for (int n = 0; n < pictures; n++) {
                @autoreleasepool {
                    id<MTLCommandBuffer> b = [queue commandBuffer];
                    for (int m = 0; m < 5; m++) {
                        const float x = 0.05f * (float)((n + 3 * m) % 11);
                        pass(b, gOwn[k], m % 2 ? small : gIcon, x, 0.1f * (float)m, 0.4f, 0, 0.17f, MTLLoadActionLoad);
                        pass(b, small, gOwn[k], 0, 0, 1, x, 0.06f, MTLLoadActionDontCare);
                        if (m % 2 == 0) {
                            pass(b, thrown, gOwn[(k + 1 + m) % threads], 0, 0, 1, 0, 1, MTLLoadActionDontCare); // another thread draws there now
                        }
                    }
                    pass(b, gOwn[k], small, 0.5f, 0.5f, 0.3f, 0, 0.17f, MTLLoadActionLoad);
                    [b commit];
                    if (n % 3 == k % 3) {
                        [b waitUntilCompleted];
                    }
                    if (b.error != nil) {
                        fprintf(stderr, "oncethreads: FAILED: %s\n", b.error.description.UTF8String);
                    }
                }
            }
            id<MTLCommandBuffer> last = [queue commandBuffer];
            [last commit];
            [last waitUntilCompleted];
            dispatch_group_leave(group);
        }];
    }
    if (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_SEC)) != 0) {
        fprintf(stderr, "oncethreads: FAILED: a thread waits for ever\n");
        return 1;
    }
    for (int k = 0; k < threads; k++) {
        NSMutableData *data = [NSMutableData dataWithLength:kSide * kSide * 4];
        [gOwn[k] getBytes:data.mutableBytes bytesPerRow:kSide * 4 fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
        uint64_t sum = 1469598103934665603u;
        for (NSUInteger i = 0; i < data.length / 8; i++) {
            sum = (sum ^ ((const uint64_t *)data.bytes)[i]) * 1099511628211u;
            sum ^= sum >> 29;
        }
        printf("oncethreads: thread %d: %016llx\n", k, sum);
    }
    return 0;
}
