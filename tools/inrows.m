// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Kernels that write textures lying over a program's buffer: v3dc_kernel.rows, V3DC_IMAGE_ROWS. A line for each format, size and kind of kernel with a sum of all the buffer's bytes, those
// between the rows and around the picture too, which nobody may touch. tools/inrows.sh runs it on this Mac's GPU and on ours, with the way straight into the rows and without.
@import Foundation;
@import Metal;
@import IOSurface;

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "float4 colour(uint2 p) { return float4(fract(float(p.x) * 0.0625f), fract(float(p.y) * 0.09375f), float((p.x ^ p.y) & 7) * 0.125f, float(p.x & 3) * 0.25f); }\n"
    "kernel void plain(texture2d<float, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(colour(p), p); }\n"
    "kernel void halves(texture2d<half, access::write> to [[texture(3)]], uint2 p [[thread_position_in_grid]]) { to.write(half4(colour(p)), p); }\n"
    // beyond each side, too: goes nowhere
    "kernel void beyond(texture2d<float, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(colour(p), p * 2 - 5); }\n"
    // half of the threads write nothing
    "kernel void some(texture2d<float, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { if ((p.x + p.y) % 3 != 0) to.write(colour(p), p); }\n"
    // several pixels for a thread, by a loop
    "kernel void many(texture2d<float, access::write> to [[texture(0)]], constant uint &n [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
    "  for (uint k = 0; k < n; k++) to.write(colour(p + k), uint2(p.x * n + k, p.y)); }\n"
    // of another texture, sampled and read, one of them over a buffer as well
    "kernel void from(texture2d<float, access::write> to [[texture(0)]], texture2d<float> of [[texture(1)]], uint2 p [[thread_position_in_grid]]) {\n"
    "  constexpr sampler s(coord::pixel, filter::nearest); to.write(of.read(p) * 0.5f + of.sample(s, float2(p.yx) + 0.5f) * 0.5f, p); }\n"
    // reads what it writes: stays with the copy
    "kernel void again(texture2d<float, access::read_write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(1 - to.read(p), p); }\n"
    // and asks for its size
    "kernel void size(texture2d<float, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(colour(uint2(to.get_width(), to.get_height()) - 1 - p), p); }\n"
    "kernel void whole(texture2d<uint, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(uint4(p.x * 3, p.y * 70, p.x * p.y, 90000), p); }\n"
    "kernel void sign(texture2d<int, access::write> to [[texture(0)]], uint2 p [[thread_position_in_grid]]) { to.write(int4(p.x * 3, p.y * 70, p.x * p.y, 90000) - 500, p); }\n";

static uint64_t sum(const uint8_t *bytes, NSUInteger count)
{
    uint64_t h = 1469598103934665603u;
    for (NSUInteger k = 0; k < count; k++) {
        h = (h ^ bytes[k]) * 1099511628211u;
    }
    return h;
}

int main(int count, const char **arguments)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
        if (library == nil || queue == nil) {
            printf("no library: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        fprintf(stderr, "on %s\n", device.name.UTF8String);
        static const struct { MTLPixelFormat format; unsigned bytes; int kind; } formats[] = {
            {MTLPixelFormatRGBA8Unorm, 4, 0}, {MTLPixelFormatBGRA8Unorm, 4, 0}, {MTLPixelFormatR8Unorm, 1, 0}, {MTLPixelFormatRG8Unorm, 2, 0}, {MTLPixelFormatRGBA16Float, 8, 0},
            {MTLPixelFormatRG16Float, 4, 0}, {MTLPixelFormatR16Float, 2, 0}, {MTLPixelFormatRGBA32Float, 16, 0}, {MTLPixelFormatRG32Float, 8, 0}, {MTLPixelFormatR32Float, 4, 0},
            {MTLPixelFormatRGB10A2Unorm, 4, 0}, {MTLPixelFormatRGBA8Snorm, 4, 0}, {MTLPixelFormatRGBA16Unorm, 8, 0}, {MTLPixelFormatRG11B10Float, 4, 0},
            {MTLPixelFormatRGBA8Uint, 4, 1}, {MTLPixelFormatR8Uint, 1, 1}, {MTLPixelFormatRG16Uint, 4, 1}, {MTLPixelFormatRGBA16Uint, 8, 1}, {MTLPixelFormatR32Uint, 4, 1}, {MTLPixelFormatRGBA32Uint, 16, 1},
            {MTLPixelFormatRGBA8Sint, 4, 2}, {MTLPixelFormatRG16Sint, 4, 2}, {MTLPixelFormatRGBA32Sint, 16, 2},
        };
        static const struct { NSUInteger width, height, groupX, groupY; } sizes[] = {{64, 32, 16, 1}, {61, 37, 8, 8}, {200, 9, 32, 4}};
        NSArray<NSArray<NSString *> *> *kernels = @[@[@"plain", @"halves", @"beyond", @"some", @"many", @"from", @"again", @"size"], @[@"whole"], @[@"sign"]];
        for (size_t f = 0; f < sizeof(formats) / sizeof(formats[0]); f++) {
            for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
                const NSUInteger w = sizes[s].width, h = sizes[s].height;
                for (NSString *name in kernels[(NSUInteger)formats[f].kind]) {
                    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[f].format width:w height:h mipmapped:NO];
                    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
                    d.storageMode = MTLStorageModeShared;
                    const NSUInteger least = [device minimumLinearTextureAlignmentForPixelFormat:formats[f].format], row = (w * formats[f].bytes + 2 * least - 1) / least * least, start = 4 * MAX(least, 256u);
                    id<MTLBuffer> buffer = [device newBufferWithLength:start + row * h + 512 options:MTLResourceStorageModeShared], other = [device newBufferWithLength:buffer.length options:0];
                    for (NSUInteger k = 0; k < buffer.length; k++) {
                        ((uint8_t *)buffer.contents)[k] = (uint8_t)(k * 7 + 1);
                        ((uint8_t *)other.contents)[k] = formats[f].format == 70 || formats[f].format == 80 || formats[f].format == 10 || formats[f].format == 30 ? (uint8_t)(k * 13 + (k >> 8)) : 0;
                    }
                    id<MTLTexture> to = [buffer newTextureWithDescriptor:d offset:start bytesPerRow:row], of = [other newTextureWithDescriptor:d offset:start bytesPerRow:row];
                    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
                    if (to == nil || of == nil || state == nil) {
                        printf("format %lu %s: none\n", (unsigned long)formats[f].format, name.UTF8String);
                        continue;
                    }
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    for (int round = 0; round < 2; round++) { // the second one changes a part of it, in the same command buffer
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        const uint32_t n = 3;
                        [encoder setComputePipelineState:state];
                        [encoder setTexture:to atIndex:0];
                        [encoder setTexture:of atIndex:1];
                        [encoder setTexture:to atIndex:3];
                        [encoder setBytes:&n length:sizeof(n) atIndex:0];
                        const NSUInteger across = [name isEqual:@"many"] ? w / 3 + 1 : w, down = round == 0 ? h : h / 2;
                        [encoder dispatchThreads:MTLSizeMake(across, down, 1) threadsPerThreadgroup:MTLSizeMake(sizes[s].groupX, sizes[s].groupY, 1)];
                        [encoder endEncoding];
                    }
                    // and what a blit sees of the buffer, and a kernel of the texture, after it
                    id<MTLBuffer> seen = [device newBufferWithLength:buffer.length options:0];
                    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
                    [blit copyFromTexture:to sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:seen destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
                    [blit endEncoding];
                    [commands commit];
                    [commands waitUntilCompleted];
                    printf("format %lu %s %lux%lu: %016llx %016llx%s\n", (unsigned long)formats[f].format, name.UTF8String, (unsigned long)w, (unsigned long)h, sum(buffer.contents, buffer.length),
                           sum(seen.contents, row * h - (row - w * formats[f].bytes)), commands.error != nil ? commands.error.localizedDescription.UTF8String : "");
                    if (count > 1) {
                        [[NSData dataWithBytes:buffer.contents length:buffer.length]
                            writeToFile:[NSString stringWithFormat:@"%s/%lu-%@-%lu.raw", arguments[1], (unsigned long)formats[f].format, name, (unsigned long)w] atomically:NO];
                    }
                }
            }
        }
        // the same with textures of a surface, as a camera's or a film's pictures are
        static const struct { MTLPixelFormat format; unsigned bytes; uint32_t name; } surfaces[] = {{MTLPixelFormatBGRA8Unorm, 4, 'BGRA'}, {MTLPixelFormatRGBA16Float, 8, 'RGhA'}, {MTLPixelFormatR8Unorm, 1, 'L008'}};
        for (size_t f = 0; f < 3; f++) {
            for (NSString *name in @[@"plain", @"beyond", @"some", @"again"]) {
                const NSUInteger w = 131, h = 70;
                NSDictionary *what = @{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @(surfaces[f].bytes), (id)kIOSurfaceBytesPerRow : @(1280),
                                       (id)kIOSurfacePixelFormat : @(surfaces[f].name)};
                IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)what);
                MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:surfaces[f].format width:w height:h mipmapped:NO];
                d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
                id<MTLTexture> to = surface == NULL ? nil : [device newTextureWithDescriptor:d iosurface:surface plane:0];
                id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
                if (to == nil || state == nil) {
                    printf("surface %lu %s: none\n", (unsigned long)surfaces[f].format, name.UTF8String);
                    continue;
                }
                uint64_t sums[2];
                for (int round = 0; round < 2; round++) { // the CPU changes it in between
                    IOSurfaceLock(surface, 0, NULL);
                    for (NSUInteger y = 0; y < h; y++) {
                        memset((uint8_t *)IOSurfaceGetBaseAddress(surface) + y * IOSurfaceGetBytesPerRow(surface), (int)(y + 1) * (round + 3), IOSurfaceGetBytesPerRow(surface));
                    }
                    IOSurfaceUnlock(surface, 0, NULL);
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                    [encoder setComputePipelineState:state];
                    [encoder setTexture:to atIndex:0];
                    [encoder dispatchThreads:MTLSizeMake(w, h / 2, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                    [encoder endEncoding];
                    [commands commit];
                    [commands waitUntilCompleted];
                    IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
                    sums[round] = sum(IOSurfaceGetBaseAddress(surface), IOSurfaceGetBytesPerRow(surface) * h);
                    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
                }
                printf("surface %lu %s: %016llx %016llx\n", (unsigned long)surfaces[f].format, name.UTF8String, sums[0], sums[1]);
                CFRelease(surface);
            }
        }
        printf("end\n");
    }
    return 0;
}
