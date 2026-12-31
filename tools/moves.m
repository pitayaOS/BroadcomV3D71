// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// moves: pictures that lie in a program's own memory, row by row, and are read by a kernel: what makes the GPU's copy of them, the CPU or the GPU's copy unit, is the driver's to choose.
// Every pixel is compared.
//   moves                 all sizes of pixels and many shapes
//   moves edges           pictures that are the CPU's: of a shape that the unit does not take, small ones in large memory, surfaces that are only sampled; and two of the unit's between them
//   moves times           256 KB to 85 MB: milliseconds from the commit to the end of a small kernel that reads the picture, after its memory has changed; the least and the middle of nine
// V3DMOVES=0: the CPU copies.  A number above 1: the unit does from so many bytes on.
//   xcrun metal -mmacosx-version-min=26.0 -o moves.metallib tools/moves.metal
//   xcrun clang -arch arm64 -mmacosx-version-min=26.0 -fobjc-arc -fmodules -framework Metal -framework Foundation -o moves tools/moves.m      (moves.metallib beside it)
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include <sys/mman.h>

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> readsAll, readsSome;
static id<MTLRenderPipelineState> draws;

static const struct Kind { MTLPixelFormat format; uint32_t bytes, channels; const char *name; } kinds[] = {
    {MTLPixelFormatR8Uint, 1, 1, "R8"}, {MTLPixelFormatRG8Uint, 2, 2, "RG8"}, {MTLPixelFormatR16Uint, 2, 1, "R16"}, {MTLPixelFormatRGBA8Uint, 4, 4, "RGBA8"}, {MTLPixelFormatR32Uint, 4, 1, "R32"},
    {MTLPixelFormatRGBA16Uint, 8, 4, "RGBA16"}, {MTLPixelFormatRG32Uint, 8, 2, "RG32"}, {MTLPixelFormatRGBA32Uint, 16, 4, "RGBA32"},
};

static uint32_t channel(const uint8_t *pixel, const struct Kind *k, uint32_t c)
{
    uint32_t v = 0;
    if (c >= k->channels) {
        return c == 3;
    }
    memcpy(&v, pixel + c * (k->bytes / k->channels), k->bytes / k->channels);
    return v;
}

static double run(id<MTLComputePipelineState> state, id<MTLTexture> t, id<MTLBuffer> out, MTLSize size)
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:state];
    [e setTexture:t atIndex:0];
    [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreads:size threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        printf("%s\n", c.error.localizedDescription.UTF8String);
        exit(1);
    }
    return (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6;
}

/// A picture of its own pages: `own`: made by the program, else by Metal. *bytes: its rows
static id<MTLTexture> picture(const struct Kind *k, uint32_t width, uint32_t height, NSUInteger row, NSUInteger offset, BOOL own, uint8_t **bytes)
{
    const NSUInteger length = (offset + row * height + 16383) / 16384 * 16384;
    id<MTLBuffer> b;
    if (own) {
        void *pages = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        b = [device newBufferWithBytesNoCopy:pages length:length options:MTLResourceStorageModeShared deallocator:^(void *p, NSUInteger n) { munmap(p, n); }];
    } else {
        b = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:k->format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    *bytes = (uint8_t *)b.contents + offset;
    return [b newTextureWithDescriptor:d offset:offset bytesPerRow:row];
}

static uint32_t next(uint32_t *seed) { return (*seed = *seed * 1664525u + 1013904223u) >> 7; }

static int check(void)
{
    unsigned count = 0, bad = 0;
    uint32_t seed = 7;
    static const uint32_t shapes[][2] = {{1024, 256}, {1000, 250}, {333, 777}, {65, 4000}, {2047, 129}, {4000, 65}, {640, 512}, {131, 1024}};
    for (size_t n = 0; n < sizeof(kinds) / sizeof(kinds[0]) * 8; n++) {
        const struct Kind *k = &kinds[n / 8];
        const uint32_t width = shapes[n % 8][0], height = shapes[n % 8][1];
        const NSUInteger align = [device minimumLinearTextureAlignmentForPixelFormat:k->format], row = (width * k->bytes + align - 1) / align * align + align * (next(&seed) % 3), offset = align * (next(&seed) % 5);
        uint8_t *rows;
        id<MTLTexture> t = picture(k, width, height, row, offset, n % 2, &rows);
        id<MTLBuffer> out = [device newBufferWithLength:(NSUInteger)width * height * 16 options:MTLResourceStorageModeShared];
        for (int round = 0; round < 2; round++) { // the second time the program has written other pixels, and nobody tells the driver
            for (NSUInteger i = 0; i < row * height; i++) {
                rows[i] = (uint8_t)(i * 2654435761u >> (13 + round));
            }
            run(readsAll, t, out, MTLSizeMake(width, height, 1));
            const uint32_t *got = out.contents;
            uint32_t wrong = 0, atX = 0, atY = 0;
            for (uint32_t y = 0; y < height; y++) {
                for (uint32_t x = 0; x < width; x++) {
                    for (uint32_t c = 0; c < 4; c++) {
                        if (got[4 * (y * width + x) + c] != channel(rows + y * row + x * k->bytes, k, c)) {
                            atX = wrong == 0 ? x : atX;
                            atY = wrong == 0 ? y : atY;
                            wrong++;
                        }
                    }
                }
            }
            count++;
            if (wrong != 0 && bad++ < 8) {
                printf("%s %u x %u, rows of %lu bytes from %lu on, round %d: %u numbers WRONG, first at %u, %u\n", k->name, width, height, (unsigned long)row, (unsigned long)offset, round, wrong, atX, atY);
            }
        }
    }
    printf("moves: %s, %u of %u pictures right\n", bad == 0 ? "ok" : "FAILED", count - bad, count);
    return bad != 0;
}

@interface NSObject (Ours)
- (id)memory;
- (BOOL)mapped;
@end

/// One picture of RGBA8 through the kernel that reads all of it
static unsigned one(const struct Kind *k, id<MTLTexture> t, const uint8_t *rows, NSUInteger row, const char *what)
{
    const NSUInteger width = t.width, height = t.height;
    id<MTLBuffer> out = [device newBufferWithLength:width * height * 16 options:MTLResourceStorageModeShared];
    run(readsAll, t, out, MTLSizeMake(width, height, 1));
    const uint32_t *got = out.contents;
    unsigned wrong = 0;
    for (NSUInteger i = 0; i < width * height * 4; i++) {
        wrong += got[i] != channel(rows + i / 4 / width * row + i / 4 % width * k->bytes, k, (uint32_t)(i % 4));
    }
    printf("%-46s %lu x %lu, rows of %lu bytes: %u numbers wrong\n", what, (unsigned long)width, (unsigned long)height, (unsigned long)row, wrong);
    return wrong != 0;
}

static void fill(uint8_t *rows, NSUInteger bytes, uint32_t seed)
{
    for (NSUInteger i = 0; i < bytes; i++) {
        rows[i] = (uint8_t)(i * 2654435761u >> (11 + seed));
    }
}

/// The same through a drawing: a kernel has every texture's rows mapped, a drawing has only those that it draws into
static unsigned drawn(id<MTLTexture> t, const uint8_t *rows, NSUInteger row)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint width:t.width height:t.height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> into = [device newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:draws];
    [e setFragmentTexture:t atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    NSMutableData *got = [NSMutableData dataWithLength:t.width * t.height * 4];
    [into getBytes:got.mutableBytes bytesPerRow:t.width * 4 fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
    unsigned wrong = c.error != nil;
    for (NSUInteger y = 0; y < t.height; y++) {
        wrong += memcmp((const uint8_t *)got.bytes + y * t.width * 4, rows + y * row, t.width * 4) != 0;
    }
    printf("a surface, drawn: %u rows wrong\n", wrong);
    return wrong != 0;
}

static int edges(void)
{
    static const struct { uint32_t kind, width, height; NSUInteger row, offset; const char *what; } them[] = {
        {3, 1024, 1024, 4096, 0, "the unit's"}, {3, 16384, 64, 65536, 0, "as wide as a texture may be"}, {3, 64, 16384, 256, 0, "as high"}, {0, 65536 / 4, 128, 65536, 0, "rows of 65536 pixels"},
        {3, 1024, 256, 262144, 0, "a tile of a wide picture"}, {3, 512, 512, 2048, 32 << 20, "a small one in large memory"}, {3, 1024, 1024, 4096, 0, "the unit's again"},
    };
    unsigned bad = 0;
    for (size_t i = 0; i < sizeof(them) / sizeof(them[0]); i++) {
        uint8_t *rows;
        id<MTLTexture> t = picture(&kinds[them[i].kind], them[i].width, them[i].height, them[i].row, them[i].offset, YES, &rows);
        if (t == nil) {
            printf("%s: no texture\n", them[i].what);
            bad++;
            continue;
        }
        fill(rows, them[i].row * them[i].height, (uint32_t)i % 3);
        bad += one(&kinds[them[i].kind], t, rows, them[i].row, them[i].what);
    }
    for (uint32_t i = 0; i < 3; i++) {
        IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @1024, (id)kIOSurfaceHeight: @512, (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
        IOSurfaceLock(s, 0, NULL);
        fill(IOSurfaceGetBaseAddress(s), IOSurfaceGetBytesPerRow(s) * 512, i);
        IOSurfaceUnlock(s, 0, NULL);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint width:1024 height:512 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [device newTextureWithDescriptor:d iosurface:s plane:0];
        const BOOL before = [[(id)t memory] mapped];
        bad += drawn(t, IOSurfaceGetBaseAddress(s), IOSurfaceGetBytesPerRow(s));
        const BOOL filled = getenv("V3DFILL") == NULL || atoi(getenv("V3DFILL")) != 0; // the GPU copies such a surface by a pass, for which it gets an address
        if (!before && [[(id)t memory] mapped] != filled) {
            printf("a surface that is only sampled was %s the GPU\n", filled ? "not given to" : "given to");
            bad++;
        }
        CFRelease(s);
    }
    printf("moves: %s, edges\n", bad == 0 ? "ok" : "FAILED");
    return bad != 0;
}

static int compareDoubles(const void *a, const void *b) { return *(const double *)a < *(const double *)b ? -1 : *(const double *)a > *(const double *)b; }

static int times(void)
{
    static const uint32_t sizes[][2] = {{256, 256}, {512, 256}, {512, 384}, {512, 512}, {768, 512}, {1024, 512}, {1024, 1024}, {1920, 1080}, {2448, 3264}, {3840, 2160}, {3884, 2576}, {3884, 5616}};
    BOOL bad = NO;
    printf("on %s\n%-14s %10s %12s %12s\n", device.name.UTF8String, "RGBA8", "KB", "ms, least", "middle");
    for (size_t n = 0; n < sizeof(sizes) / sizeof(sizes[0]); n++) {
        @autoreleasepool {
            const uint32_t width = sizes[n][0], height = sizes[n][1];
            const NSUInteger row = (width * 4 + 255) / 256 * 256;
            uint8_t *rows;
            id<MTLTexture> t = picture(&kinds[3], width, height, row, 0, NO, &rows);
            id<MTLBuffer> out = [device newBufferWithLength:64 * 16 options:MTLResourceStorageModeShared];
            double took[9];
            for (int i = 0; i < 9; i++) {
                for (NSUInteger at = 0; at < row * height; at += 64) {
                    *(uint32_t *)(void *)(rows + at) = (uint32_t)at * 31u + (uint32_t)i;
                }
                for (uint32_t x = 0; x < 64; x++) { // what the kernel reads, in the last row: another number each time
                    *(uint32_t *)(void *)(rows + (height - 1) * row + (x * (width / 64) + x % 7) * 4) = x * 0x01020304u + (uint32_t)i;
                }
                took[i] = run(readsSome, t, out, MTLSizeMake(64, 1, 1));
                for (uint32_t x = 0; x < 64; x++) {
                    const uint32_t *got = (const uint32_t *)out.contents + 4 * x, want = *(uint32_t *)(void *)(rows + (height - 1) * row + (x * (width / 64) + x % 7) * 4);
                    bad |= (got[0] | got[1] << 8 | got[2] << 16 | got[3] << 24) != want;
                }
            }
            qsort(took, 9, sizeof(took[0]), compareDoubles);
            printf("%5u x %-6u %10u %12.3f %12.3f%s\n", width, height, width * height / 256, took[0], took[4], bad ? "  WRONG" : "");
        }
    }
    printf(bad ? "moves: FAILED\n" : "moves: ok\n");
    return bad;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *e = nil;
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueue];
        id<MTLLibrary> lib = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"moves.metallib"] error:&e];
        readsAll = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"all"] error:&e];
        readsSome = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"sum"] error:&e];
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [lib newFunctionWithName:@"whole"];
        p.fragmentFunction = [lib newFunctionWithName:@"shows"];
        p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Uint;
        draws = [device newRenderPipelineStateWithDescriptor:p error:&e];
        if (readsAll == nil || readsSome == nil || draws == nil) {
            printf("moves: FAILED: %s\n", e.localizedDescription.UTF8String);
            return 1;
        }
        return argc > 1 ? strcmp(argv[1], "edges") == 0 ? edges() : times() : check();
    }
}
