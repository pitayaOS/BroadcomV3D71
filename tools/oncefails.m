// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  oncefails.m
//
//  After a job that failed in the middle of passes that wait (BroadcomV3D71Together.h; V3DSOFTFAIL): whatever is in the picture then, who samples it and who reads its memory have to see the same. The tiles that were
//  drawn early are in the copy for sampling alone, and the job that was to store them into the picture may never have run.
//
//  oncefails <functions, tools/once.metal>    three pictures; after each one the whole picture is sampled into another, pixel for pixel, and compared. The last line says how many command buffers failed.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { kWidth = 512, kHeight = 320 };
struct Corner { float at[2], from[2]; };
struct Said { float colour[4], by[4]; };

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [d newCommandQueue];
        id<MTLLibrary> library = [d newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        id<MTLSamplerState> sampler = [d newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]]; // the nearest
        id<MTLTexture> (^texture)(NSUInteger, NSUInteger) = ^(NSUInteger w, NSUInteger h) {
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            t.storageMode = MTLStorageModeShared;
            id<MTLTexture> made = [d newTextureWithDescriptor:t];
            NSMutableData *data = [NSMutableData dataWithLength:w * h * 4];
            for (NSUInteger i = 0; i < data.length; i++) {
                ((uint8_t *)data.mutableBytes)[i] = (uint8_t)(i * 13 + i / 511);
            }
            [made replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:data.bytes bytesPerRow:w * 4];
            return made;
        };
        id<MTLTexture> screen = texture(kWidth, kHeight), mirror = texture(kWidth, kHeight), small = texture(84, 84), icon = texture(64, 64);
        id<MTLRenderPipelineState> (^pipeline)(NSString *) = ^(NSString *name) {
            MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
            p.vertexFunction = [library newFunctionWithName:@"corners"];
            p.fragmentFunction = [library newFunctionWithName:name];
            p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            return [d newRenderPipelineStateWithDescriptor:p error:NULL];
        };
        id<MTLRenderPipelineState> paint = pipeline(@"paint"), take = pipeline(@"take");
        void (^pass)(id<MTLCommandBuffer>, id<MTLTexture>, id<MTLTexture>, const float *, const float *, BOOL) = ^(id<MTLCommandBuffer> b, id<MTLTexture> into, id<MTLTexture> from, const float *at, const float *where, BOOL takes) {
            MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor];
            r.colorAttachments[0].texture = into;
            r.colorAttachments[0].loadAction = into == screen ? MTLLoadActionLoad : MTLLoadActionDontCare;
            r.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:r];
            const float l = at[0] * 2 - 1, t = 1 - at[1] * 2, z = l + 2 * at[2], v = t - 2 * at[3], x = where[0], y = where[1], xx = x + where[2], yy = y + where[3];
            const struct Corner q[6] = {{{l, t}, {x, y}}, {{z, t}, {xx, y}}, {{l, v}, {x, yy}}, {{z, t}, {xx, y}}, {{z, v}, {xx, yy}}, {{l, v}, {x, yy}}};
            const struct Said said = {{0.9f, 0.8f, 1, 1}, {0}};
            [e setRenderPipelineState:takes ? take : paint];
            [e setVertexBytes:q length:sizeof(q) atIndex:0];
            [e setVertexBytes:&said length:sizeof(said) atIndex:1];
            [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e setFragmentTexture:from atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e endEncoding];
        };
        const float all[4] = {0, 0, 1, 1};
        int wrong = 0, failed = 0;
        for (int n = 0; n < 3; n++) {
            id<MTLCommandBuffer> b = [queue commandBuffer];
            for (int m = 0; m < 4; m++) {
                pass(b, screen, m % 2 ? small : icon, (float[4]){0.13f * (float)m, 0.1f * (float)((m + n) % 3), 0.45f, 0.6f}, all, NO);
                pass(b, small, screen, all, (float[4]){0.13f * (float)m + 0.1f, 0.3f, 0.17f, 0.25f}, YES);
            }
            pass(b, screen, small, (float[4]){0.6f, 0.6f, 0.3f, 0.3f}, all, NO);
            [b commit];
            [b waitUntilCompleted];
            failed += b.error != nil;
            id<MTLCommandBuffer> look = [queue commandBuffer];
            pass(look, mirror, screen, all, all, YES);
            [look commit];
            [look waitUntilCompleted];
            if (look.error != nil) {
                failed++;
                continue;
            }
            NSMutableData *a = [NSMutableData dataWithLength:kWidth * kHeight * 4], *c = [a mutableCopy];
            [screen getBytes:a.mutableBytes bytesPerRow:kWidth * 4 fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
            [mirror getBytes:c.mutableBytes bytesPerRow:kWidth * 4 fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
            int pixels = 0;
            for (int i = 0; i < kWidth * kHeight; i++) {
                pixels += ((const uint32_t *)a.bytes)[i] != ((const uint32_t *)c.bytes)[i];
            }
            if (pixels != 0) {
                printf("oncefails: picture %d: WRONG: %d pixels are sampled as they are not\n", n, pixels);
                wrong++;
            }
        }
        printf("oncefails: %d command buffers failed\n", failed);
        return wrong != 0;
    }
}
