// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// uploads <functions>: pictures that the program or a kernel has put into textures, which owe their rows then, and passes that sample them or draw into them. Every pixel is compared; and the processor may bring rows only
// for what is drawn into, or read by the program: a browser uploads each picture of a film, and nobody but a pass's lookups wants it. tools/uploads.sh runs it with the V3D in software, and with mistakes.
#import <Foundation/Foundation.h>
#import "fillformats.h"

enum { kWidth = 1920, kHeight = 1080 };

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gShows, gTurns, gReads;
static id<MTLComputePipelineState> gWrites;
static int gFailed;

static void failed(NSString *what)
{
    gFailed++;
    printf("FAILED: %s\n", what.UTF8String);
}

/// Bytes that the processor has brought back into rows
static uint64_t brought(void)
{
    const Tells tell = driverTells("BroadcomV3D71RowsBrought");
    uint64_t counts[1] = {0};
    if (tell == NULL) {
        failed(@"the driver has no BroadcomV3D71RowsBrought");
    } else {
        tell(counts);
    }
    return counts[0];
}

static id<MTLTexture> texture(NSUInteger width, NSUInteger height, NSUInteger levels)
{
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
    d.mipmapLevelCount = levels;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d];
}

/// What the kernel writes with this salt
static uint32_t written(NSUInteger x, NSUInteger y, uint32_t salt) { return (uint32_t)(x % 251) | (uint32_t)(y % 241) << 8 | (uint32_t)((x + y + salt) % 239) << 16 | 0xff000000; }

/// The same by the program, all of it at once
static void uploads(id<MTLTexture> to, uint32_t salt)
{
    static uint32_t *pixels;
    pixels = pixels ?: malloc(kWidth * kHeight * 4);
    for (NSUInteger y = 0; y < to.height; y++) {
        for (NSUInteger x = 0; x < to.width; x++) {
            pixels[y * to.width + x] = written(x, y, salt);
        }
    }
    [to replaceRegion:MTLRegionMake2D(0, 0, to.width, to.height) mipmapLevel:0 withBytes:pixels bytesPerRow:to.width * 4];
}

static void kernelWrites(id<MTLTexture> to, NSUInteger level, uint32_t salt)
{
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> const encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:gWrites];
    [encoder setTexture:[to newTextureViewWithPixelFormat:to.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(0, 1)] atIndex:0];
    [encoder setBytes:&salt length:4 atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(((to.width >> level) + 7) / 8, ((to.height >> level) + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
}

/// One draw within a window of the target, which else keeps what it has
static void draws(id<MTLRenderPipelineState> how, id<MTLTexture> into, NSUInteger level, id<MTLTexture> from, MTLScissorRect window)
{
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].level = level;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:how];
    [encoder setScissorRect:window];
    [encoder setFragmentTexture:from atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        failed([NSString stringWithFormat:@"a pass failed: %@", buffer.error.localizedDescription]);
    }
}

/// A pass that loads `from` and stores nothing into it: its function reads it in the tile, and `beside` as a texture, and all goes into `into`
static void readsInTile(id<MTLTexture> from, id<MTLTexture> beside, id<MTLTexture> into)
{
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = from;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionDontCare;
    pass.colorAttachments[1].texture = into;
    pass.colorAttachments[1].loadAction = MTLLoadActionClear;
    pass.colorAttachments[1].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:gReads];
    [encoder setFragmentTexture:beside atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        failed([NSString stringWithFormat:@"a pass failed: %@", buffer.error.localizedDescription]);
    }
}

static void has(NSString *what, id<MTLTexture> texture, NSUInteger level, uint32_t (^right)(NSUInteger x, NSUInteger y))
{
    const NSUInteger width = texture.width >> level, height = texture.height >> level;
    uint32_t *const pixels = malloc(width * height * 4);
    [texture getBytes:pixels bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:level];
    NSUInteger others = 0;
    for (NSUInteger i = 0; i < width * height; i++) {
        others += pixels[i] != right(i % width, i / width);
    }
    free(pixels);
    printf("%s: %lu of %lu pixels are others\n", what.UTF8String, others, width * height);
    if (others != 0) {
        failed([NSString stringWithFormat:@"%@: pixels are others", what]);
    }
}

/// The rows of so many bytes and no more
static void rows(NSString *what, uint64_t before, uint64_t most)
{
    const uint64_t now = brought() - before;
    printf("%s: %llu bytes brought into rows\n", what.UTF8String, now);
    if (now > most) {
        failed([NSString stringWithFormat:@"%@: %llu bytes brought into rows, and only %llu are needed", what, now, most]);
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        gDevice = MTLCreateSystemDefaultDevice();
        printf("on %s\n", gDevice.name.UTF8String);
        NSError *error = nil;
        id<MTLLibrary> const library = argc == 2 && [gDevice.name containsString:@"V3D"] ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        id<MTLRenderPipelineState> (^const pipeline)(NSString *) = ^id<MTLRenderPipelineState>(NSString *name) {
            MTLRenderPipelineDescriptor *const d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:@"corner"];
            d.fragmentFunction = [library newFunctionWithName:name];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            d.colorAttachments[1].pixelFormat = [name isEqual:@"reads"] ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatInvalid;
            return d.fragmentFunction != nil ? [gDevice newRenderPipelineStateWithDescriptor:d error:NULL] : nil;
        };
        gShows = pipeline(@"shows");
        gTurns = pipeline(@"turns");
        gReads = pipeline(@"reads");
        gWrites = library != nil ? [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:@"writes"] error:&error] : nil;
        gQueue = [gDevice newCommandQueue];
        if (gShows == nil || gTurns == nil || gReads == nil || gWrites == nil) {
            printf("uploads: FAILED: no V3D, or no functions: %s\n", error.localizedDescription.UTF8String ?: "uploads <functions>");
            return 2;
        }
        const MTLScissorRect whole = {0, 0, kWidth, kHeight}, part = {100, 200, 300, 64};
        const uint64_t bytes = kWidth * kHeight * 4;
        id<MTLTexture> const film = texture(kWidth, kHeight, 1), screen = texture(kWidth, kHeight, 1);
        // a film: each picture is uploaded and drawn
        uint64_t before = brought();
        for (uint32_t n = 1; n <= 4; n++) {
            uploads(film, n);
            draws(gShows, screen, 0, film, whole);
        }
        rows(@"four pictures of a film", before, 0);
        has(@"the last of them", screen, 0, ^uint32_t(NSUInteger x, NSUInteger y) { return written(x, y, 4); });
        has(@"the film's texture, read by the program", film, 0, ^uint32_t(NSUInteger x, NSUInteger y) { return written(x, y, 4); });
        // a kernel's picture that is sampled, and another that is drawn into
        id<MTLTexture> const into = texture(kWidth, kHeight, 1);
        kernelWrites(film, 0, 7);
        kernelWrites(into, 0, 9);
        before = brought();
        draws(gShows, into, 0, film, part);
        rows(@"a kernel's picture drawn into another one's", before, bytes);
        has(@"of these the one that was drawn into", into, 0, ^uint32_t(NSUInteger x, NSUInteger y) {
            return written(x, y, x >= part.x && x < part.x + part.width && y >= part.y && y < part.y + part.height ? 7 : 9);
        });
        // both at once: a level is made from the one above it, of the same texture. What is not drawn of it stays
        id<MTLTexture> const levels = texture(kWidth, kHeight, 2);
        kernelWrites(levels, 0, 11);
        kernelWrites(levels, 1, 13);
        draws(gTurns, levels, 1, levels, part);
        has(@"a level made from the one above it", levels, 1, ^uint32_t(NSUInteger x, NSUInteger y) {
            const BOOL drawn = x >= part.x && x < part.x + part.width && y >= part.y && y < part.y + part.height;
            return drawn ? written(2 * x, 2 * y, 11) ^ 0xffffffff : written(x, y, 13);
        });
        has(@"and that one", levels, 0, ^uint32_t(NSUInteger x, NSUInteger y) { return written(x, y, 11); });
        // what is loaded, read in the tile and not stored; and the same when the function looks into it as a texture as well
        for (int k = 0; k < 2; k++) {
            kernelWrites(into, 0, 15 + (uint32_t)k);
            kernelWrites(film, 0, 15 + (uint32_t)k);
            readsInTile(into, k == 0 ? film : into, screen);
            has(k == 0 ? @"what is loaded and not stored" : @"what is loaded, not stored, and sampled too", screen, 0, ^uint32_t(NSUInteger x, NSUInteger y) { return written(x, y, 15 + (uint32_t)k); });
        }
        printf(gFailed == 0 ? "uploads: ok\n" : "uploads: FAILED\n");
        return gFailed != 0;
    }
}
