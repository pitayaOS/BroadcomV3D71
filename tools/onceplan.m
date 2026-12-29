// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  onceplan.m
//
//  What the processor has to do for command buffers like those of a window server, beside the GPU: a screen of 3840 x 2160, into which rounds of passes draw, with small passes between them that read some of it
//  (BroadcomV3D71Together.h). With V3DSOFTBREAK=5 the V3D in software draws nothing, so what is counted is the driver's own. Compared with V3DCOPIED=0 V3DJOINED=0 it is what the planning costs.
//
//  onceplan <functions, tools/once.metal> <rounds in a buffer> <draws in a pass into the screen> <pictures> [screen | new | apart]    each round: one pass into the screen, the corners taken out of it, and a glass of one
//  more pass.
//  `new`: every picture has another surface and other small textures, as when windows come and go: does anything grow?
//  `apart`: three passes for each round, each into a texture of its own that it keeps, which nobody reads: there is nothing to win, and that has to be found out quickly
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <libproc.h>

enum { kWidth = 3840, kHeight = 2160, kScreens = 3 };
struct Corner { float at[2], from[2]; };
struct Said { float colour[4], by[4]; };
static id<MTLRenderPipelineState> pipelines[2];
static id<MTLTexture> screens[kScreens], icons[4];

static id<MTLTexture> small(id<MTLDevice> d, NSUInteger w, NSUInteger h)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    t.storageMode = MTLStorageModeShared;
    return [d newTextureWithDescriptor:t];
}

static id<MTLTexture> screen(id<MTLDevice> d)
{
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{
        (id)kIOSurfaceWidth : @(kWidth), (id)kIOSurfaceHeight : @(kHeight), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfaceBytesPerRow : @(kWidth * 4), (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [d newTextureWithDescriptor:t iosurface:surface plane:0];
    CFRelease(surface);
    return texture;
}

/// Two triangles: pixels of the target, and of what is sampled
static NSUInteger put(struct Corner *q, const float at[4], const float from[4], float w, float h, float fw, float fh)
{
    const float l = at[0] / w * 2 - 1, r = (at[0] + at[2]) / w * 2 - 1, t = 1 - at[1] / h * 2, b = 1 - (at[1] + at[3]) / h * 2;
    const float x = from[0] / fw, y = from[1] / fh, z = (from[0] + from[2]) / fw, v = (from[1] + from[3]) / fh;
    const struct Corner a = {{l, t}, {x, y}}, c = {{r, t}, {z, y}}, d = {{l, b}, {x, v}}, e = {{r, b}, {z, v}};
    q[0] = a, q[1] = c, q[2] = d, q[3] = c, q[4] = e, q[5] = d;
    return 6;
}

static struct rusage_info_v4 used(void)
{
    struct rusage_info_v4 r = {0};
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r);
    return r;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 5) {
            fprintf(stderr, "onceplan <functions> <rounds> <draws> <pictures> [new]\n");
            return 2;
        }
        const int rounds = atoi(argv[2]), draws = atoi(argv[3]), pictures = atoi(argv[4]);
        const BOOL anew = argc > 5 && strcmp(argv[5], "new") == 0, apart = argc > 5 && strcmp(argv[5], "apart") == 0;
        NSMutableArray<id<MTLTexture>> *own = [NSMutableArray array];
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [d newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        id<MTLCommandQueue> queue = [d newCommandQueue];
        id<MTLSamplerState> sampler = [d newSamplerStateWithDescriptor:({ MTLSamplerDescriptor *s = [MTLSamplerDescriptor new]; s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear; s; })];
        for (int k = 0; k < 2; k++) {
            MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
            p.vertexFunction = [library newFunctionWithName:@"corners"];
            p.fragmentFunction = [library newFunctionWithName:k ? @"take" : @"paint"];
            p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            p.colorAttachments[0].blendingEnabled = k == 0;
            p.colorAttachments[0].destinationRGBBlendFactor = p.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            pipelines[k] = [d newRenderPipelineStateWithDescriptor:p error:NULL];
        }
        __block id<MTLTexture> corners, glass, glassed;
        void (^make)(void) = ^{
            corners = small(d, 84, 84);
            glass = small(d, 256, 704);
            glassed = small(d, 256, 704);
        };
        for (int k = 0; k < kScreens; k++) {
            screens[k] = screen(d);
        }
        for (int k = 0; k < 4; k++) {
            icons[k] = small(d, 200, 160);
            [icons[k] replaceRegion:MTLRegionMake2D(0, 0, 200, 160) mipmapLevel:0 withBytes:[NSMutableData dataWithLength:200 * 160 * 4].bytes bytesPerRow:800];
        }
        make();
        void (^pass)(id<MTLCommandBuffer>, id<MTLTexture>, MTLLoadAction, id<MTLTexture>, const struct Corner *, NSUInteger, int, int) = ^(id<MTLCommandBuffer> b, id<MTLTexture> into, MTLLoadAction load, id<MTLTexture> from,
                                                                                                                                   const struct Corner *q, NSUInteger count, int times, int pipeline) {
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
            p.colorAttachments[0].texture = into;
            p.colorAttachments[0].loadAction = load;
            p.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            const struct Said said = {{0.5f, 0.6f, 0.7f, 0.5f}, {0}};
            [e setRenderPipelineState:pipelines[pipeline]];
            [e setVertexBytes:&said length:sizeof(said) atIndex:1];
            [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            for (int k = 0; k < times; k++) {
                struct Corner own[24];
                for (NSUInteger i = 0; i < count; i++) {
                    own[i] = q[i];
                    own[i].at[0] += 0.002f * (float)(k % 40);
                }
                [e setVertexBytes:own length:count * sizeof(*q) atIndex:0];
                [e setFragmentTexture:k == 0 ? from : icons[k % 4] atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
            }
            [e endEncoding];
        };
        uint64_t instructions = 0, cycles = 0, nanoseconds = 0;
        const int warm = MIN(10, pictures / 2);
        for (int n = 0; n < pictures; n++) {
            @autoreleasepool {
                if (anew) {
                    screens[n % kScreens] = screen(d);
                    make();
                }
                id<MTLTexture> const t = screens[n % kScreens];
                id<MTLCommandBuffer> b = [queue commandBuffer];
                struct Corner q[24];
                for (int r = 0; r < 3 * rounds && apart; r++) {
                    if ((int)own.count <= r) {
                        [own addObject:small(d, 512, 512)];
                    }
                    put(q, (float[4]){20, 20, 400, 400}, (float[4]){0, 0, 84, 84}, 512, 512, 84, 84);
                    pass(b, own[r], MTLLoadActionLoad, icons[r % 4], q, 6, draws, 0);
                }
                for (int r = 0; r < rounds && !apart; r++) {
                    const float x = 300 + (float)(n * 14 % 900) + 40 * (float)(r % 8), y = 200 + (float)(n * 8 % 500), w = 1600 - 50 * (float)(r % 6), h = 1400;
                    put(q, (float[4]){x, y, w, h}, (float[4]){0, 0, 84, 84}, kWidth, kHeight, 84, 84);
                    pass(b, t, MTLLoadActionLoad, r % 2 ? corners : glassed, q, 6, draws, 0);
                    const float in[4][2] = {{x, y}, {x + w - 42, y}, {x, y + h - 42}, {x + w - 42, y + h - 42}};
                    NSUInteger count = 0;
                    for (int c = 0; c < 4; c++) {
                        count += put(q + count, (float[4]){42 * (float)(c % 2), 42 * (float)(c / 2), 42, 42}, (float[4]){in[c][0], in[c][1], 42, 42}, 84, 84, kWidth, kHeight);
                    }
                    pass(b, corners, MTLLoadActionDontCare, t, q, count, 1, 1);
                    if (r % 2 == 0) {
                        put(q, (float[4]){0, 0, 256, 704}, (float[4]){x + 20, y + 60, 512, 1408 - 100}, 256, 704, kWidth, kHeight);
                        pass(b, glass, MTLLoadActionDontCare, t, q, 6, 1, 1);
                    } else {
                        put(q, (float[4]){0, 0, 256, 704}, (float[4]){0, 0, 256, 704}, 256, 704, 256, 704);
                        pass(b, glassed, MTLLoadActionDontCare, glass, q, 6, 1, 1);
                    }
                }
                const struct rusage_info_v4 before = used();
                const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                [b commit];
                [b waitUntilCompleted];
                const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
                const struct rusage_info_v4 after = used();
                if (n >= warm) {
                    instructions += after.ri_instructions - before.ri_instructions;
                    cycles += after.ri_cycles - before.ri_cycles;
                    nanoseconds += took;
                }
                if (b.error != nil) {
                    fprintf(stderr, "onceplan: FAILED: %s\n", b.error.description.UTF8String);
                    return 1;
                }
                if (anew && (n + 1) % (pictures / 5) == 0) {
                    printf("onceplan: after %d pictures: %.1f MB, at most %.1f\n", n + 1, (double)after.ri_phys_footprint / 1048576, (double)after.ri_lifetime_max_phys_footprint / 1048576);
                }
            }
        }
        const double many = pictures - warm;
        printf("onceplan: %d jobs in a buffer, %d draws in a pass: from the commit to the end %.0f thousand instructions, %.0f thousand cycles, %.3f ms\n", 3 * rounds, draws, (double)instructions / many / 1e3, (double)cycles / many / 1e3,
               (double)nanoseconds / many / 1e6);
    }
    return 0;
}
