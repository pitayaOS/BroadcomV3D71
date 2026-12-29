// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  formatchecks.h
//
//  Checks of tools/calls.m, which includes this: pictures that the CPU puts together for V3D's texture unit, compared with what functions read of the same
//  bytes on this Mac's GPU, and each of Metal's pixel formats. Public calls of Metal alone run on this Mac's GPU, in jobs of a few thousand pixels.
//

/// Every pixel of a texture as this Mac's GPU gives it to a function: four floats each, all levels of all slices one after the other
static NSData *readByApples(id<MTLTexture> texture)
{
    static id<MTLComputePipelineState> flat, layered, deep;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSError *error = nil;
        id<MTLLibrary> library = [gApples newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "struct what { uint level, slice; };\n"
            "kernel void flat(texture2d<float> from [[texture(0)]], device float4 *to [[buffer(0)]], constant what &w [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {\n"
            "    to[at.y * from.get_width(w.level) + at.x] = from.read(at, w.level); }\n"
            "kernel void layered(texture2d_array<float> from [[texture(0)]], device float4 *to [[buffer(0)]], constant what &w [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {\n"
            "    to[at.y * from.get_width(w.level) + at.x] = from.read(at, w.slice, w.level); }\n"
            "kernel void deep(texture3d<float> from [[texture(0)]], device float4 *to [[buffer(0)]], constant what &w [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {\n"
            "    to[at.y * from.get_width(w.level) + at.x] = from.read(uint3(at, w.slice), w.level); }\n" options:nil error:&error];
        flat = [gApples newComputePipelineStateWithFunction:[library newFunctionWithName:@"flat"] error:&error];
        layered = [gApples newComputePipelineStateWithFunction:[library newFunctionWithName:@"layered"] error:&error];
        deep = [gApples newComputePipelineStateWithFunction:[library newFunctionWithName:@"deep"] error:&error];
    });
    NSMutableData *all = [NSMutableData data];
    const BOOL cube = texture.textureType == MTLTextureTypeCube, volume = texture.textureType == MTLTextureType3D;
    id<MTLTexture> from = cube ? [texture newTextureViewWithPixelFormat:texture.pixelFormat textureType:MTLTextureType2DArray levels:NSMakeRange(0, texture.mipmapLevelCount)
                                                                 slices:NSMakeRange(0, 6)] : texture;
    for (NSUInteger level = 0; level < texture.mipmapLevelCount; level++) {
        const NSUInteger width = MAX(texture.width >> level, 1u), height = MAX(texture.height >> level, 1u);
        for (NSUInteger slice = 0; slice < (volume ? MAX(texture.depth >> level, 1u) : from.arrayLength); slice++) {
            id<MTLBuffer> to = [gApples newBufferWithLength:width * height * 16 options:MTLResourceStorageModeShared];
            const uint64_t what = level | (uint64_t)slice << 32;
            run(gApples, ^(id<MTLCommandBuffer> buffer) {
                id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
                [encoder setComputePipelineState:volume ? deep : from.textureType == MTLTextureType2DArray ? layered : flat];
                [encoder setTexture:from atIndex:0];
                [encoder setBuffer:to offset:0 atIndex:0];
                [encoder setBytes:&what length:sizeof(what) atIndex:1];
                [encoder dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                [encoder endEncoding];
            });
            [all appendBytes:to.contents length:to.length];
        }
    }
    return all;
}

/// Light as sRGB writes it
static double encoded(double light)
{
    return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055;
}

/// How many pixels of the copy that our GPU samples are others than `floats`, as pixels of `as`, a format of plain memory that the texture unit reads the same
/// way. NSNotFound: there is no copy, or one of another size.
static NSUInteger othersInCopy(id<MTLTexture> ours, MTLPixelFormat as, NSData *floats)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = ours.textureType;
    d.pixelFormat = as;
    d.width = ours.width;
    d.height = ours.height;
    d.depth = ours.depth;
    d.arrayLength = ours.arrayLength;
    d.mipmapLevelCount = ours.mipmapLevelCount;
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> plain = [gOurs newTextureWithDescriptor:d];
    sampleOnce(ours);
    sampleOnce(plain);
    id<MTLBuffer> one = [(id)ours sampledMemory], two = [(id)plain sampledMemory];
    if (one == nil || two == nil) {
        return NSNotFound;
    }
    memcpy(two.contents, one.contents, MIN(one.length, two.length));
    [(id)plain takeSampledBack];
    NSUInteger others = 0;
    const float *want = floats.bytes;
    const NSUInteger bytes = as == MTLPixelFormatRGBA16Float ? 8 : 4;
    const BOOL curved = as == MTLPixelFormatRGBA8Unorm_sRGB;
    for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
        const NSUInteger width = MAX(d.width >> level, 1u), height = MAX(d.height >> level, 1u);
        const BOOL volume = d.textureType == MTLTextureType3D;
        for (NSUInteger slice = 0; slice < (volume ? MAX(d.depth >> level, 1u) : d.textureType == MTLTextureTypeCube ? 6 : d.arrayLength); slice++) {
            NSMutableData *got = [NSMutableData dataWithLength:width * height * bytes];
            [plain getBytes:got.mutableBytes bytesPerRow:width * bytes bytesPerImage:0 fromRegion:MTLRegionMake3D(0, 0, volume ? slice : 0, width, height, 1)
                mipmapLevel:level slice:volume ? 0 : slice];
            for (NSUInteger i = 0; i < width * height; i++, want += 4) {
                if (as == MTLPixelFormatRGBA16Float) {
                    const _Float16 *half = (const _Float16 *)got.bytes + 4 * i;
                    BOOL same = YES;
                    for (int c = 0; c < 4; c++) {
                        same = same && (half[c] == (_Float16)want[c] || (isnan(want[c]) && half[c] != half[c]));
                    }
                    others += !same;
                    continue;
                }
                const uint32_t pixel = ((const uint32_t *)got.bytes)[i];
                BOOL same = YES;
                // (that a function gets 1 for the alpha of PVRTC's RGB formats is in the texture unit's record: tools/formats.sh)
                for (int c = 0; c < (ours.pixelFormat >= 160 && ours.pixelFormat < 164 ? 3 : 4); c++) {
                    const uint32_t bits = as != MTLPixelFormatRGB10A2Unorm ? 8 : c < 3 ? 10 : 2, most = (1u << bits) - 1;
                    same = same && (pixel >> (bits == 2 ? 30 : bits * (uint32_t)c) & most) == (uint32_t)lround(curved && c < 3 ? encoded(want[c]) * most : (double)want[c] * most);
                }
                others += !same;
            }
        }
    }
    return others;
}

/// A surface of video in two planes, full of random bytes
static IOSurfaceRef newVideo(uint32_t kind, NSUInteger width, NSUInteger height, NSUInteger bytes, NSUInteger across, NSUInteger down)
{
    const NSUInteger row = (width * bytes + 63) / 64 * 64 + 64, w = (width + across - 1) / across, h = (height + down - 1) / down, beside = (w * 2 * bytes + 63) / 64 * 64 + 128;
    const NSUInteger colours = (row * height + 16383) / 16384 * 16384;
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{
        (id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfacePixelFormat : @(kind), (id)kIOSurfaceAllocSize : @(colours + beside * h),
        (id)kIOSurfacePlaneInfo : @[
            @{(id)kIOSurfacePlaneWidth : @(width), (id)kIOSurfacePlaneHeight : @(height), (id)kIOSurfacePlaneBytesPerElement : @(bytes),
              (id)kIOSurfacePlaneBytesPerRow : @(row), (id)kIOSurfacePlaneOffset : @0, (id)kIOSurfacePlaneSize : @(row * height)},
            @{(id)kIOSurfacePlaneWidth : @(w), (id)kIOSurfacePlaneHeight : @(h), (id)kIOSurfacePlaneBytesPerElement : @(2 * bytes),
              (id)kIOSurfacePlaneBytesPerRow : @(beside), (id)kIOSurfacePlaneOffset : @(colours), (id)kIOSurfacePlaneSize : @(beside * h)}]});
    NSData *some = noise(planesOf(surface).length, NO);
    setPlanes(surface, some);
    return surface;
}

/// Video over a whole surface (MTLPixelFormatYCBCR8_420_2P and its five siblings, 540 to 545), which VideoToolbox asks for: what our GPU samples is what this
/// Mac's gives to a function, for random bytes, also of odd sizes and after another program's change. What the formats are not for is refused.
static void checkVideo(void)
{
    static const struct { uint32_t kind; NSUInteger bytes, across, down; } kinds[] = {
        {'420f', 1, 2, 2}, {'422f', 1, 2, 1}, {'444f', 1, 1, 1}, {'x420', 2, 2, 2}, {'x422', 2, 2, 1}, {'x444', 2, 1, 1},
    };
    static const NSUInteger sizes[][2] = {{64, 32}, {66, 34}, {33, 21}, {1, 1}, {2, 2}, {510, 70}, {31, 130}};
    int right = 0, all = 0;
    NSMutableString *wrong = [NSMutableString string];
    for (NSUInteger k = 0; k < 6; k++) {
        const MTLPixelFormat as = k < 3 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatRGB10A2Unorm;
        for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) @autoreleasepool {
            IOSurfaceRef surface = newVideo(kinds[k].kind, sizes[s][0], sizes[s][1], kinds[k].bytes, kinds[k].across, kinds[k].down);
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)(540 + k) width:sizes[s][0] height:sizes[s][1] mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> ours = [gOurs newTextureWithDescriptor:d iosurface:surface plane:0], apples = [gApples newTextureWithDescriptor:d iosurface:surface plane:0];
            for (int round = 0; round < 2; round++) {
                const NSUInteger others = ours == nil || apples == nil ? NSNotFound : othersInCopy(ours, as, readByApples(apples));
                all++;
                right += others == 0;
                if (others != 0) {
                    [wrong appendFormat:@" %lu of %lu x %lu: %ld others;", (unsigned long)(540 + k), (unsigned long)sizes[s][0], (unsigned long)sizes[s][1], (long)others];
                }
                setPlanes(surface, noise(planesOf(surface).length, NO)); // as another program does, and the copy is made anew
            }
            CFRelease(surface);
        }
    }
    check(right == all, [NSString stringWithFormat:@"video over a surface, formats 540 to 545: %d of %d pictures of random bytes are sampled as this Mac's GPU reads them%@",
                                                   right, all, wrong]);
    // no texture of it without a surface, with a mark of another kind, or with a surface of one plane; no copy of its pixels, and no view as other pixels
    IOSurfaceRef surface = newVideo('444f', 64, 32, 1, 1, 1), plain = newSurface(64, 32);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)542 width:64 height:32 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> one = [gOurs newTextureWithDescriptor:d iosurface:surface plane:0], other = picture(gOurs, MTLPixelFormatR8Unorm, 64, 32);
    id<MTLCommandBuffer> copied = blit(gOurs, ^(id<MTLBlitCommandEncoder> encoder) { [encoder copyFromTexture:one toTexture:other]; });
    check(one != nil && [gOurs newTextureWithDescriptor:d] == nil && [gOurs newTextureWithDescriptor:d iosurface:plain plane:0] == nil
              && [gOurs newTextureWithDescriptor:d iosurface:surface plane:1] == nil && [one newTextureViewWithPixelFormat:MTLPixelFormatR8Unorm] == nil && copied.error != nil,
          @"video is no texture without a surface of two planes, nor seen as other pixels, and a copy of its pixels is refused with a message");
    // what a picture of it costs: the CPU puts it together when a job samples it and something has written it
    IOSurfaceRef large = newVideo('420f', 1920, 1080, 1, 2, 2);
    d.pixelFormat = (MTLPixelFormat)540;
    d.width = 1920;
    d.height = 1080;
    id<MTLTexture> video = [gOurs newTextureWithDescriptor:d iosurface:large plane:0];
    sampleOnce(video);
    uint64_t best = UINT64_MAX;
    for (int i = 0; i < 10; i++) {
        IOSurfaceLock(large, 0, NULL);
        *(uint8_t *)IOSurfaceGetBaseAddress(large) = (uint8_t)i;
        IOSurfaceUnlock(large, 0, NULL);
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const BOOL made = sampleOnce(video);
        best = made ? MIN(best, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) : best;
    }
    check(best != UINT64_MAX, [NSString stringWithFormat:@"a picture of 1920 x 1080 of kind '420f' is put together in %.2f ms on this Mac", (double)best / 1e6]);
    CFRelease(large);
    CFRelease(surface);
    CFRelease(plain);
}

/// Two pixels with one colour (GBGR422, BGRG422): plain ones, over a surface as video has them, and over a buffer, written in parts; sampled as on this Mac's GPU
static void checkPairsOfPixels(void)
{
    int right = 0, all = 0;
    NSMutableString *wrong = [NSMutableString string];
    static const NSUInteger sizes[][2] = {{64, 32}, {2, 1}, {66, 35}, {510, 70}, {30, 131}};
    for (int k = 0; k < 2; k++) {
        const MTLPixelFormat format = k == 0 ? MTLPixelFormatGBGR422 : MTLPixelFormatBGRG422;
        for (size_t s = 0; s < 3 * sizeof(sizes) / sizeof(sizes[0]); s++) @autoreleasepool {
            const NSUInteger width = sizes[s / 3][0], height = sizes[s / 3][1], row = (width * 2 + 255) / 256 * 256;
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> made[2];
            IOSurfaceRef surface = s % 3 != 1 ? NULL : IOSurfaceCreate((__bridge CFDictionaryRef)@{
                (id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfaceElementWidth : @2, (id)kIOSurfaceBytesPerRow : @(row),
                (id)kIOSurfacePixelFormat : @(k == 0 ? (uint32_t)'yuvs' : (uint32_t)'2vuy')});
            for (int who = 0; who < 2; who++) {
                id<MTLDevice> device = who == 0 ? gOurs : gApples;
                made[who] = surface != NULL ? [device newTextureWithDescriptor:d iosurface:surface plane:0] : s % 3 == 0 ? [device newTextureWithDescriptor:d]
                    : [[device newBufferWithLength:row * height options:MTLResourceStorageModeShared] newTextureWithDescriptor:d offset:0 bytesPerRow:row];
            }
            BOOL good = made[0] != nil && made[1] != nil;
            for (int round = 0; round < 4 && good; round++) {
                const NSUInteger x = round == 0 ? 0 : anyOf(width / 2), y = round == 0 ? 0 : anyOf(height);
                const NSUInteger w = round == 0 ? width / 2 : 1 + anyOf(width / 2 - x), h = round == 0 ? height : 1 + anyOf(height - y);
                NSData *bytes = noise(w * 4 * h, NO);
                for (int who = 0; who < 2; who++) {
                    [made[who] replaceRegion:MTLRegionMake2D(2 * x, y, 2 * w, h) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:4 * w];
                }
                const NSUInteger others = othersInCopy(made[0], MTLPixelFormatRGBA8Unorm, readByApples(made[1]));
                NSMutableData *back = [NSMutableData dataWithLength:bytes.length];
                [made[0] getBytes:back.mutableBytes bytesPerRow:4 * w fromRegion:MTLRegionMake2D(2 * x, y, 2 * w, h) mipmapLevel:0];
                good = others == 0 && [back isEqual:bytes];
                if (!good) {
                    [wrong appendFormat:@" %lu, way %lu, of %lu x %lu, round %d: %ld others;", (unsigned long)format, (unsigned long)(s % 3), (unsigned long)width,
                                        (unsigned long)height, round, (long)others];
                }
            }
            all++;
            right += good;
            if (surface != NULL) {
                CFRelease(surface);
            }
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatGBGR422 width:64 height:64 mipmapped:YES];
    const BOOL levels = [gOurs newTextureWithDescriptor:d] == nil;
    d.mipmapLevelCount = 1;
    d.width = 63;
    check(right == all && levels && [gOurs newTextureWithDescriptor:d] == nil,
          [NSString stringWithFormat:@"pairs of pixels with one colour (4:2:2 in one plane): %d of %d textures, written in parts, over a surface and over a buffer, are sampled as "
                                     @"this Mac's GPU reads them; none has levels or an odd width%@", right, all, wrong]);
}

static NSUInteger placeOfSample(NSUInteger bytes, NSUInteger high, NSUInteger x, NSUInteger y, NSUInteger sample); // tools/calls.m

/// All samples of a texture from a buffer and into another one (each pixel's one after the other, in the order that functions number them by), and formats
/// with sRGB's curve on one or two channels mixed from four samples, as light
static void checkSamplesInBuffers(void)
{
    enum { kWide = 37, kHigh = 23 };
    NSError *error = nil;
    id<MTLLibrary> library = [gApples newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void all(texture2d_ms<float> from [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
        "    const uint n = from.get_num_samples();\n"
        "    for (uint s = 0; s < n; s++) to[n * (at.y * from.get_width() + at.x) + s] = from.read(at, s); }\n" options:nil error:&error];
    id<MTLComputePipelineState> state = [gApples newComputePipelineStateWithFunction:[library newFunctionWithName:@"all"] error:&error];
    const MTLPixelFormat formats[] = {MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGBA32Float, MTLPixelFormatDepth32Float};
    NSMutableString *wrong = [NSMutableString string];
    int kinds = 0;
    const MTLSize size = {kWide, kHigh, 1};
    const MTLOrigin zero = {0, 0, 0};
    for (size_t k = 0; k < sizeof(formats) / sizeof(formats[0]); k++) {
        for (NSUInteger samples = 2; samples <= 4; samples += 2, kinds++) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[k] width:kWide height:kHigh mipmapped:NO];
            d.textureType = MTLTextureType2DMultisample;
            d.sampleCount = samples;
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModePrivate;
            const NSUInteger bytes = bytesOf(formats[k]), row = kWide * samples * bytes + 64;
            NSData *some = noise(row * kHigh, bytes == 16 || formats[k] == MTLPixelFormatDepth32Float);
            NSData *back[2];
            BOOL right = YES;
            for (int who = 0; who < 2; who++) {
                id<MTLDevice> device = who == 0 ? gOurs : gApples;
                id<MTLTexture> t = [device newTextureWithDescriptor:d];
                id<MTLBuffer> from = [device newBufferWithBytes:some.bytes length:some.length options:0], to = [device newBufferWithLength:some.length options:0];
                memset(to.contents, 0xa5, some.length);
                right = right && succeeded(blit(device, ^(id<MTLBlitCommandEncoder> e) {
                    [e copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * kHigh sourceSize:size toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:zero];
                    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(5, 3, 0) sourceSize:MTLSizeMake(21, 11, 1) toBuffer:to destinationOffset:0
                        destinationBytesPerRow:row destinationBytesPerImage:row * 11];
                }));
                back[who] = [NSData dataWithBytes:to.contents length:some.length];
                if (who == 0) {
                    const uint8_t *memory = memoryOf(t);
                    for (NSUInteger i = 0; right && i < kWide * kHigh * 4; i++) {
                        const NSUInteger x = i / 4 % kWide, y = i / 4 / kWide, sample = i % 4;
                        right = memcmp(memory + placeOfSample(bytes, kHigh, x, y, sample), (const uint8_t *)some.bytes + y * row + (x * samples + sample % samples) * bytes, bytes) == 0;
                    }
                } else if (formats[k] != MTLPixelFormatDepth32Float) { // the order of the samples is the one of their numbers
                    id<MTLBuffer> floats = [gApples newBufferWithLength:kWide * kHigh * samples * 16 options:0];
                    run(gApples, ^(id<MTLCommandBuffer> buffer) {
                        id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
                        [e setComputePipelineState:state];
                        [e setTexture:t atIndex:0];
                        [e setBuffer:floats offset:0 atIndex:0];
                        [e dispatchThreads:size threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                        [e endEncoding];
                    });
                    for (NSUInteger i = 0; right && i < kWide * kHigh * samples; i++) {
                        const uint8_t *pixel = (const uint8_t *)some.bytes + i / (kWide * samples) * row + i % (kWide * samples) * bytes;
                        const float got = ((const float *)floats.contents)[4 * i], want = bytes == 16 ? *(const float *)(const void *)pixel : bytes == 8 ? *(const uint16_t *)(const void *)pixel / 65535.0f : pixel[0] / 255.0f;
                        right = fabsf(got - want) < 1e-6f;
                    }
                }
            }
            if (!right || ![back[0] isEqual:back[1]]) {
                [wrong appendFormat:@" format %lu of %lu%s", (unsigned long)formats[k], (unsigned long)samples, right ? " into a buffer" : ""];
            }
        }
    }
    check(wrong.length == 0, [NSString stringWithFormat:@"a blit moves all samples between a buffer and a texture in the order of their numbers, as on this Mac's GPU, in %d kinds: wrong are%@",
                                                        kinds, wrong.length != 0 ? wrong : @" none"]);

    [wrong setString:@""];
    NSUInteger most = 0;
    for (NSUInteger format = 11; format <= 31; format += 20) {
        const NSUInteger bytes = format == 11 ? 1 : 2, row = kWide * 4 * bytes;
        NSData *some = noise(row * kHigh, NO);
        NSMutableData *mixed[2];
        for (int who = 0; who < 2; who++) {
            id<MTLDevice> device = who == 0 ? gOurs : gApples;
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)format width:kWide height:kHigh mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> one = [device newTextureWithDescriptor:d];
            d.textureType = MTLTextureType2DMultisample;
            d.sampleCount = 4;
            d.storageMode = MTLStorageModePrivate;
            id<MTLTexture> four = [device newTextureWithDescriptor:d];
            id<MTLBuffer> from = [device newBufferWithBytes:some.bytes length:some.length options:0];
            const BOOL done = one != nil && four != nil && succeeded(run(device, ^(id<MTLCommandBuffer> buffer) {
                id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
                [e copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * kHigh sourceSize:size toTexture:four destinationSlice:0 destinationLevel:0 destinationOrigin:zero];
                [e endEncoding];
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = four;
                pass.colorAttachments[0].resolveTexture = one;
                pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
                pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
            }));
            mixed[who] = [NSMutableData dataWithLength:kWide * kHigh * bytes];
            [one getBytes:mixed[who].mutableBytes bytesPerRow:kWide * bytes fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
            if (!done) {
                [wrong appendFormat:@" format %lu is an error with %s", (unsigned long)format, who == 0 ? "ours" : "this Mac's"];
            }
        }
        for (NSUInteger i = 0; i < mixed[0].length; i++) {
            const NSUInteger away = (NSUInteger)abs(((const uint8_t *)mixed[0].bytes)[i] - ((const uint8_t *)mixed[1].bytes)[i]);
            most = MAX(most, away);
        }
    }
    check(wrong.length == 0 && most <= 1, [NSString stringWithFormat:@"R8Unorm_sRGB and RG8Unorm_sRGB are mixed from four samples as light, %lu steps from this Mac's GPU at most%@", (unsigned long)most, wrong]);
}

/// -fillTexture:, which programs of the system call, of depths and stencils: red is the depth, or the stencil. What such a fill gives is written down here, for
/// it is not a call of Metal's that this Mac's GPU is asked for
static void checkDepthFills(void)
{
    enum { kSide = 40 };
    NSMutableString *wrong = [NSMutableString string];
    const MTLPixelFormat formats[] = {MTLPixelFormatDepth32Float, MTLPixelFormatDepth16Unorm, MTLPixelFormatStencil8};
    for (size_t k = 0; k < 3; k++) {
        const NSUInteger bytes = k == 0 ? 4 : k == 1 ? 2 : 1;
        id<MTLTexture> t = picture(gOurs, formats[k], kSide, kSide);
        id<MTLBuffer> out = [gOurs newBufferWithLength:kSide * kSide * bytes options:0];
        const BOOL done = succeeded(blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
            [(id)e fillTexture:t level:0 slice:0 region:MTLRegionMake2D(0, 0, kSide, kSide) color:MTLClearColorMake(k == 2 ? 200 : 0.25, 0, 0, 0)];
            [(id)e fillTexture:t level:0 slice:0 region:MTLRegionMake2D(3, 5, 21, 17) color:MTLClearColorMake(k == 2 ? 7 : 0.75, 0, 0, 0)];
            [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kSide, kSide, 1) toBuffer:out destinationOffset:0
                destinationBytesPerRow:kSide * bytes destinationBytesPerImage:kSide * kSide * bytes];
        }));
        NSUInteger others = 0;
        for (NSUInteger i = 0; i < kSide * kSide; i++) {
            const BOOL inside = i % kSide >= 3 && i % kSide < 24 && i / kSide >= 5 && i / kSide < 22;
            const uint8_t *p = (const uint8_t *)out.contents + i * bytes;
            others += k == 0 ? *(const float *)(const void *)p != (inside ? 0.75f : 0.25f) : k == 1 ? *(const uint16_t *)(const void *)p != (inside ? 49151 : 16384) : p[0] != (inside ? 7 : 200);
        }
        if (!done || others != 0) {
            [wrong appendFormat:@" format %lu: %s, %lu others", (unsigned long)formats[k], done ? "done" : "refused", (unsigned long)others];
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:kSide height:kSide mipmapped:NO];
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget;
    NSMutableString *said = [NSMutableString string];
    for (id<MTLTexture> t in @[picture(gOurs, MTLPixelFormatDepth32Float_Stencil8, kSide, kSide), [gOurs newTextureWithDescriptor:d]]) {
        [said appendFormat:@" %@", blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
            [(id)e fillTexture:t level:0 slice:0 region:MTLRegionMake2D(0, 0, kSide, kSide) color:MTLClearColorMake(0.25, 0, 0, 0)];
        }).error.localizedDescription ?: @"NO ERROR"];
    }
    check(wrong.length == 0 && ![said containsString:@"NO ERROR"],
          [NSString stringWithFormat:@"depths and stencils are filled:%@; and what nothing says how to fill is refused:%@", wrong.length != 0 ? wrong : @" all three", said]);
}

/// Smaller levels of a colour that has its alpha in a plane of its own (550 and 551): the colours as this Mac's GPU mixes those of the same bits without an alpha
/// (554 and 555), and the alphas as it mixes A8Unorm's. (Its own levels of 550 are colours of no use)
static void checkLevelsWithAlpha(void)
{
    enum { kWide = 64, kHigh = 32 };
    NSMutableString *wrong = [NSMutableString string];
    NSUInteger most = 0;
    for (int kind = 0; kind < 2; kind++) {
        for (int way = 0; way < 2; way++) {
            IOSurfaceRef surface = newPlanes(kWide, kHigh, kind);
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)(550 + kind) width:kWide height:kHigh mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            id<MTLTexture> from = [gOurs newTextureWithDescriptor:d iosurface:surface plane:0];
            d.mipmapLevelCount = 6;
            d.storageMode = MTLStorageModePrivate;
            id<MTLTexture> levels = [gOurs newTextureWithDescriptor:d];
            // the same two pictures for this Mac's GPU
            d.storageMode = MTLStorageModeShared;
            d.pixelFormat = (MTLPixelFormat)(554 + kind);
            id<MTLTexture> colours = [gApples newTextureWithDescriptor:d];
            d.pixelFormat = MTLPixelFormatA8Unorm;
            id<MTLTexture> alphas = [gApples newTextureWithDescriptor:d];
            NSData *both = planesOf(surface);
            const size_t row = IOSurfaceGetBytesPerRowOfPlane(surface, 0), beside = IOSurfaceGetBytesPerRowOfPlane(surface, 1);
            [colours replaceRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0 withBytes:both.bytes bytesPerRow:row];
            [alphas replaceRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0 withBytes:(const uint8_t *)both.bytes + row * kHigh bytesPerRow:beside];
            blit(gApples, ^(id<MTLBlitCommandEncoder> e) { [e generateMipmapsForTexture:colours]; [e generateMipmapsForTexture:alphas]; });
            BOOL done = levels != nil && from != nil && succeeded(blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
                [e copyFromTexture:from sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kWide, kHigh, 1) toTexture:levels destinationSlice:0
                    destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
                if (way == 0) {
                    [e generateMipmapsForTexture:levels];
                }
            }));
            for (NSUInteger l = 1; way == 1 && l < 6; l++) {
                [(id)levels generateMipmapLevel:l slice:0];
            }
            for (NSUInteger l = 1; l < 6; l++) {
                const NSUInteger width = kWide >> l, height = kHigh >> l;
                IOSurfaceRef small = newPlanes(width, height, kind);
                d.pixelFormat = (MTLPixelFormat)(550 + kind);
                d.width = width;
                d.height = height;
                d.mipmapLevelCount = 1;
                id<MTLTexture> to = [gOurs newTextureWithDescriptor:d iosurface:small plane:0];
                done = done && to != nil && succeeded(blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
                    [e copyFromTexture:levels sourceSlice:0 sourceLevel:l sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(width, height, 1) toTexture:to destinationSlice:0
                        destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
                }));
                NSData *got = planesOf(small);
                const size_t its = IOSurfaceGetBytesPerRowOfPlane(small, 0), others = IOSurfaceGetBytesPerRowOfPlane(small, 1);
                NSMutableData *words = [NSMutableData dataWithLength:width * height * 4], *bytes = [NSMutableData dataWithLength:width * height];
                [colours getBytes:words.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:l];
                [alphas getBytes:bytes.mutableBytes bytesPerRow:width fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:l];
                for (NSUInteger i = 0; i < width * height; i++) {
                    const uint32_t a = *(const uint32_t *)(const void *)((const uint8_t *)got.bytes + i / width * its + i % width * 4), b = ((const uint32_t *)words.bytes)[i];
                    NSUInteger away = (NSUInteger)abs(((const uint8_t *)got.bytes)[its * height + i / width * others + i % width] - ((const uint8_t *)bytes.bytes)[i]);
                    for (int c = 0; c < 3; c++) {
                        away = MAX(away, (NSUInteger)abs((int)(a >> 10 * c & 1023) - (int)(b >> 10 * c & 1023)));
                    }
                    most = MAX(most, away);
                }
                CFRelease(small);
            }
            if (!done) {
                [wrong appendFormat:@" format %d, way %d, is refused", 550 + kind, way];
            }
            CFRelease(surface);
        }
    }
    check(wrong.length == 0 && most <= 2, [NSString stringWithFormat:@"smaller levels of colours that have their alpha apart, of both: %lu steps from what this Mac's GPU mixes of each at most%@",
                                                                     (unsigned long)most, wrong]);
}

@interface MTLSharedTextureHandle (Checks)
- (IOSurfaceRef)ioSurface;
- (instancetype)initWithIOSurface:(IOSurfaceRef)surface label:(NSString *)label;
- (mach_port_t)createMachPort;
- (instancetype)initWithMachPort:(mach_port_t)port;
@end

/// Metal's handle looks among the devices of the Mac for the one with the texture's number, and on this Mac ours is not among them: here it says that it is Apple's
static void takeApplesNumber(void)
{
    gApples = gApples ?: MTLCreateSystemDefaultDevice(); // (the other program has none yet)
    const uint64_t number = gApples.registryID;
    class_replaceMethod(object_getClass(gOurs), @selector(registryID), imp_implementationWithBlock(^uint64_t(id device) { (void)device; return number; }), "Q@:");
}

/// The textures that go from one program to the other
static NSArray<MTLTextureDescriptor *> *handedDescriptors(void)
{
    NSMutableArray<MTLTextureDescriptor *> *all = [NSMutableArray array];
    const struct { MTLPixelFormat format; MTLTextureType type; NSUInteger levels, layers, samples; } kinds[] = {
        {MTLPixelFormatBGRA8Unorm, MTLTextureType2D, 1, 1, 1}, {MTLPixelFormatRGBA16Float, MTLTextureType2DArray, 4, 3, 1}, {MTLPixelFormatR8Unorm, MTLTextureTypeCube, 6, 1, 1},
        {MTLPixelFormatRGBA8Unorm, MTLTextureType2DMultisample, 1, 1, 4}, {MTLPixelFormatDepth32Float, MTLTextureType2D, 1, 1, 1}, {MTLPixelFormatASTC_4x4_LDR, MTLTextureType2D, 3, 1, 1},
    };
    for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = kinds[i].type;
        d.pixelFormat = kinds[i].format;
        d.width = d.height = 64;
        d.mipmapLevelCount = kinds[i].levels;
        d.arrayLength = kinds[i].layers;
        d.sampleCount = kinds[i].samples;
        d.usage = MTLTextureUsageShaderRead | (kinds[i].format == MTLPixelFormatASTC_4x4_LDR ? 0 : MTLTextureUsageRenderTarget);
        d.storageMode = MTLStorageModePrivate;
        [all addObject:d];
    }
    return all;
}

/// Bytes that both programs know, one buffer into the last level and slice of a texture, or out of it
static BOOL moveHanded(id<MTLTexture> t, NSUInteger seed, BOOL in)
{
    const NSUInteger level = t.mipmapLevelCount - 1, slice = (t.textureType == MTLTextureTypeCube ? 6 : t.arrayLength) - 1, side = 64 >> level;
    const BOOL blocks = t.pixelFormat == MTLPixelFormatASTC_4x4_LDR;
    const NSUInteger row = blocks ? side / 4 * 16 : side * t.sampleCount * bytesOf(t.pixelFormat), length = row * (blocks ? side / 4 : side);
    id<MTLBuffer> buffer = [gOurs newBufferWithLength:length options:MTLResourceStorageModeShared];
    uint8_t *bytes = buffer.contents;
    for (NSUInteger i = 0; in && i < length; i++) {
        bytes[i] = (uint8_t)((i + seed) * 167 + i / 251) & 0x3f;
    }
    const MTLSize size = MTLSizeMake(side, side, 1);
    const MTLOrigin zero = MTLOriginMake(0, 0, 0);
    BOOL right = succeeded(blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
        if (in) {
            [e copyFromBuffer:buffer sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:length sourceSize:size toTexture:t destinationSlice:slice destinationLevel:level destinationOrigin:zero];
        } else {
            [e copyFromTexture:t sourceSlice:slice sourceLevel:level sourceOrigin:zero sourceSize:size toBuffer:buffer destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:length];
        }
    }));
    for (NSUInteger i = 0; !in && right && i < length; i++) {
        right = bytes[i] == ((uint8_t)((i + seed) * 167 + i / 251) & 0x3f);
    }
    return right;
}

/// The other program: it has three textures at a time by their ports, looks at what is in them and writes something else
static void childHanded(void)
{
    takeApplesNumber();
    mach_port_array_t ports = NULL;
    mach_msg_type_number_t count = 0;
    int right = 0;
    if (mach_ports_lookup(mach_task_self(), &ports, &count) == KERN_SUCCESS) {
        for (mach_msg_type_number_t i = 0; i < count; i++) {
            MTLSharedTextureHandle *handle = ports[i] == MACH_PORT_NULL ? nil : [[MTLSharedTextureHandle alloc] initWithMachPort:ports[i]];
            id<MTLTexture> t = handle == nil ? nil : [gOurs newSharedTextureWithHandle:handle];
            right += t != nil && t.isShareable && t.storageMode == MTLStorageModePrivate && moveHanded(t, i, NO) && moveHanded(t, i + 100, YES);
        }
    }
    printf("handed %d\n", right);
}

static void checkHandedOver(void)
{
    takeApplesNumber();
    NSArray<MTLTextureDescriptor *> *all = handedDescriptors();
    NSMutableString *wrong = [NSMutableString string];
    int right = 0;
    for (NSUInteger first = 0; first < all.count; first += 3) @autoreleasepool {
        mach_port_t ports[3] = {MACH_PORT_NULL, MACH_PORT_NULL, MACH_PORT_NULL};
        NSMutableArray<id<MTLTexture>> *textures = [NSMutableArray array];
        for (NSUInteger i = 0; i < 3; i++) {
            id<MTLTexture> t = [gOurs newSharedTextureWithDescriptor:all[first + i]];
            t.label = @"handed over";
            MTLSharedTextureHandle *handle = [t newSharedTextureHandle];
            if (t == nil || handle == nil || !moveHanded(t, i, YES)) {
                [wrong appendFormat:@" format %lu: no %s;", (unsigned long)all[first + i].pixelFormat, t == nil ? "texture" : handle == nil ? "handle" : "blit"];
                continue;
            }
            [textures addObject:t];
            ports[i] = [handle createMachPort];
            // and the same program may open it too: a texture that says of itself what the first does
            id<MTLTexture> again = [gOurs newSharedTextureWithHandle:handle];
            if (again == nil || !moveHanded(again, i, NO) || again.textureType != t.textureType || again.mipmapLevelCount != t.mipmapLevelCount || again.usage != t.usage
                || ![handle.label isEqual:@"handed over"]) {
                [wrong appendFormat:@" format %lu is not opened again;", (unsigned long)t.pixelFormat];
            }
        }
        mach_ports_register(mach_task_self(), ports, 3); // what is started now has them
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@(gProgram)];
        task.arguments = @[@(gBundle), @"child:handed"];
        NSPipe *pipe = [NSPipe pipe];
        task.standardOutput = pipe;
        [task launchAndReturnError:nil];
        NSString *said = [[NSString alloc] initWithData:[pipe.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
        [task waitUntilExit];
        mach_port_t none[3] = {MACH_PORT_NULL, MACH_PORT_NULL, MACH_PORT_NULL};
        mach_ports_register(mach_task_self(), none, 3);
        int back = 0;
        for (NSUInteger i = 0; i < textures.count; i++) {
            back += moveHanded(textures[i], i + 100, NO);
        }
        if (![said containsString:@"handed 3"] || back != 3) {
            [wrong appendFormat:@" the other program says \"%@\", and %d came back;", [said stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], back];
        }
        right += back;
    }
    // what is not one
    MTLTextureDescriptor *shared = [all[0] copy];
    shared.storageMode = MTLStorageModeShared;
    IOSurfaceRef plain = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @64, (id)kIOSurfaceHeight : @64, (id)kIOSurfaceBytesPerElement : @4, @"kMetalRegistryID" : @(gApples.registryID)});
    MTLSharedTextureHandle *odd = [[MTLSharedTextureHandle alloc] initWithIOSurface:plain label:@"odd"];
    const BOOL refuses = [gOurs newSharedTextureWithDescriptor:shared] == nil && [gApples newSharedTextureWithDescriptor:shared] == nil && odd != nil && [gOurs newSharedTextureWithHandle:odd] == nil
        && ![picture(gOurs, MTLPixelFormatBGRA8Unorm, 8, 8) isShareable] && [picture(gOurs, MTLPixelFormatBGRA8Unorm, 8, 8) newSharedTextureHandle] == nil;
    CFRelease(plain);
    // a surface that is smaller than its numbers say
    NSMutableDictionary *numbers = [NSMutableDictionary dictionary];
    id<MTLTexture> t = [gOurs newSharedTextureWithDescriptor:all[0]];
    IOSurfaceRef its = [t newSharedTextureHandle].ioSurface;
    [numbers addEntriesFromDictionary:its == NULL ? @{} : CFBridgingRelease(IOSurfaceCopyValue(its, CFSTR("CreationProperties"))) ?: @{}];
    numbers[@"kMetalTextureWidth"] = @4096;
    IOSurfaceRef small = IOSurfaceCreate((__bridge CFDictionaryRef)numbers);
    MTLSharedTextureHandle *lies = small == NULL ? nil : [[MTLSharedTextureHandle alloc] initWithIOSurface:small label:@"small"];
    const BOOL looks = lies != nil && [gOurs newSharedTextureWithHandle:lies] == nil;
    if (small != NULL) {
        CFRelease(small);
    }
    check(wrong.length == 0 && right == (int)all.count && refuses && looks,
          [NSString stringWithFormat:@"textures for other programs: %d of %d kinds were written here, read and written by a second program and read here; one that is not private, a surface "
                                     @"that is no texture and one too small for its numbers are %s%@", right, (int)all.count, refuses && looks ? "refused" : "NOT refused", wrong]);
}

/// Each of Metal's formats and what can be done with it here. The letters: m made; b its bytes from a buffer and into one; r its bytes from the program and to it; s sampled (there is
/// a copy for the texture unit, or its memory serves); f filled with a colour (-fillTexture:); w written by a function; c changed by one (read_write); d drawn into; x mixed with what is
/// there; v over a buffer's lines; e a buffer's elements; l smaller levels made. What a letter is missing for ends in a nil or an error that says why, never in silence.
static const struct { NSUInteger format; const char *can; } kCan[] = {
#include "formats.inc"
};

static NSString *whatIsDone(NSUInteger number, NSMutableString *reasons)
{
    const MTLPixelFormat format = (MTLPixelFormat)number;
    enum { kSide = 64 };
    NSMutableString *can = [NSMutableString string];
    void (^say)(const char *, NSString *) = ^(const char *what, NSString *why) { [reasons appendFormat:@" %s: %@;", what, why ?: @"NOTHING IS SAID"]; };
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSide height:kSide mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
    if (t == nil) {
        return @"";
    }
    [can appendString:@"m"];
    const MTLSize size = MTLSizeMake(kSide, kSide, 1);
    const MTLOrigin zero = MTLOriginMake(0, 0, 0);
    static const struct { NSUInteger first, last, across, bytes; } blocks[] = {
        {130, 131, 4, 8}, {132, 135, 4, 16}, {140, 141, 4, 8}, {142, 143, 4, 16}, {150, 153, 4, 16}, {160, 161, 8, 8}, {162, 163, 4, 8}, {164, 165, 8, 8}, {166, 167, 4, 8}, {170, 172, 4, 8}, {174, 176, 4, 16},
        {178, 179, 4, 16}, {180, 183, 4, 8}, {240, 241, 2, 4},
    };
    static const uint8_t sizes12[15][2] = {{4, 4}, {5, 4}, {5, 5}, {6, 5}, {6, 6}, {0, 0}, {8, 5}, {8, 6}, {8, 8}, {10, 5}, {10, 6}, {10, 8}, {10, 10}, {12, 10}, {12, 12}}; // of ASTC, from 186, 204 and 222 on
    NSUInteger row = 0, rows = kSide;
    for (size_t i = 0; i < sizeof(blocks) / sizeof(blocks[0]); i++) {
        if (number >= blocks[i].first && number <= blocks[i].last) {
            row = kSide / blocks[i].across * blocks[i].bytes;
            rows = number >= 240 ? kSide : kSide / 4;
        }
    }
    if (number >= 186 && number <= 236) {
        const uint8_t *block = sizes12[(number - 186) % 18];
        row = (kSide + block[0] - 1u) / block[0] * 16;
        rows = (kSide + block[1] - 1u) / block[1];
    }
    const BOOL deep = number == 255 || number == 260, turns = number >= 160 && number <= 167, compressedOne = row != 0 && number < 240;
    static const struct { NSUInteger last; uint8_t bytes; } sizes[] = {{14, 1}, {43, 2}, {94, 4}, {115, 8}, {125, 16}, {250, 2}, {252, 4}, {253, 1}};
    for (size_t i = 0; row == 0 && i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        row = number <= sizes[i].last ? kSide * sizes[i].bytes : 0;
    }
    row = row != 0 ? row : number == 552 || number == 553 ? kSide * 8 : kSide * 4;
    NSData *some = noise(row * rows, YES);
    id<MTLBuffer> from = [gOurs newBufferWithBytes:some.bytes length:some.length options:0], to = [gOurs newBufferWithLength:some.length options:0];
    const MTLBlitOption option = deep ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone;
    NSError *error = blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
        [e copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:0 sourceSize:size toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:zero options:option];
        [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:size toBuffer:to destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:0 options:option];
    }).error;
    error == nil && memcmp(to.contents, some.bytes, some.length) == 0 ? [can appendString:@"b"] : say("b", error.localizedDescription);
    NSMutableData *back = [NSMutableData dataWithLength:some.length];
    [t replaceRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0 withBytes:some.bytes bytesPerRow:turns ? 0 : row];
    [t getBytes:back.mutableBytes bytesPerRow:turns ? 0 : row fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
    [back isEqual:some] ? [can appendString:@"r"] : say("r", nil);
    sampleOnce(t) ? [can appendString:@"s"] : say("s", nil);
    error = compressedOne || (number >= 240 && number <= 241) ? nil : blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
        [(id)e fillTexture:t level:0 slice:0 region:MTLRegionMake2D(0, 0, kSide, kSide) color:MTLClearColorMake(0.5, 0.5, 0.5, 0.5)];
    }).error;
    !compressedOne && !(number >= 240 && number <= 241) && error == nil ? [can appendString:@"f"] : say("f", error.localizedDescription ?: @"a block has no colour");

    // functions: of numbers, of whole ones with a sign and without
    static NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *kernels;
    static id<MTLLibrary> library;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableString *source = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "vertex float4 all(uint i [[vertex_id]]) { return float4(i & 1 ? 3 : -1, i & 2 ? 3 : -1, 0, 1); }\n"];
        for (NSString *type in @[@"float", @"uint", @"int"]) {
            [source appendFormat:@"kernel void w_%@(texture2d<%@, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(%@4(1), at); }\n"
                                  "kernel void c_%@(texture2d<%@, access::read_write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(t.read(at).yzwx, at); }\n"
                                  "kernel void e_%@(texture_buffer<%@, access::read_write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(t.read(at.x).yzwx, at.x); }\n"
                                  "fragment %@4 d_%@() { return 1; }\n", type, type, type, type, type, type, type, type, type];
        }
        library = [gOurs newLibraryWithSource:source options:nil error:NULL];
        kernels = [NSMutableDictionary dictionary];
        for (NSString *name in library.functionNames) {
            if ([name characterAtIndex:1] == '_' && [name characterAtIndex:0] != 'd') {
                kernels[name] = [gOurs newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:NULL];
            }
        }
    });
    static const uint8_t unsigneds[] = {13, 23, 33, 53, 63, 73, 91, 103, 113, 123, 253, 255, 0}, signeds[] = {14, 24, 34, 54, 64, 74, 104, 114, 124, 0};
    NSString *type = number < 256 && strchr((const char *)unsigneds, (int)number) != NULL ? @"uint" : number < 256 && strchr((const char *)signeds, (int)number) != NULL ? @"int" : @"float";
    NSError *(^dispatched)(NSString *, id<MTLTexture>) = ^(NSString *kernel, id<MTLTexture> into) {
        return run(gOurs, ^(id<MTLCommandBuffer> buffer) {
            id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
            [e setComputePipelineState:kernels[[kernel stringByAppendingString:type]]];
            [e setTexture:into atIndex:0];
            [e dispatchThreads:size threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [e endEncoding];
        }).error;
    };
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> written = [gOurs newTextureWithDescriptor:d];
    for (NSString *kernel in @[@"w_", @"c_"]) {
        error = written == nil ? nil : dispatched(kernel, written);
        written != nil && error == nil ? [can appendString:[kernel substringToIndex:1]] : say(kernel.UTF8String, written == nil ? @"no texture with that usage" : error.localizedDescription);
    }
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> target = [gOurs newTextureWithDescriptor:d];
    const BOOL depths = number == 250 || number == 252 || number == 260, stencils = number == 253 || number == 260;
    for (int mixes = 0; mixes < (depths || stencils ? 1 : 2); mixes++) {
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [library newFunctionWithName:@"all"];
        p.fragmentFunction = depths || stencils ? nil : [library newFunctionWithName:[@"d_" stringByAppendingString:type]];
        p.colorAttachments[0].pixelFormat = depths || stencils ? MTLPixelFormatInvalid : format;
        p.colorAttachments[0].blendingEnabled = mixes;
        p.colorAttachments[0].destinationRGBBlendFactor = mixes ? MTLBlendFactorOneMinusSourceAlpha : MTLBlendFactorZero;
        p.depthAttachmentPixelFormat = depths ? format : MTLPixelFormatInvalid;
        p.stencilAttachmentPixelFormat = stencils ? format : MTLPixelFormatInvalid;
        error = nil;
        id<MTLRenderPipelineState> state = target == nil ? nil : [gOurs newRenderPipelineStateWithDescriptor:p error:&error];
        error = state == nil ? error : run(gOurs, ^(id<MTLCommandBuffer> buffer) {
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = depths || stencils ? nil : target;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.depthAttachment.texture = depths ? target : nil;
            pass.stencilAttachment.texture = stencils ? target : nil;
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
            [e setRenderPipelineState:state];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e endEncoding];
        }).error;
        state != nil && error == nil ? [can appendString:mixes ? @"x" : @"d"] : say(mixes ? "x" : "d", target == nil ? @"no texture with that usage" : error.localizedDescription);
    }
    d.usage = MTLTextureUsageShaderRead;
    id<MTLBuffer> lines = [gOurs newBufferWithLength:(row + 255) / 256 * 256 * kSide options:0];
    [lines newTextureWithDescriptor:d offset:0 bytesPerRow:(row + 255) / 256 * 256] != nil ? [can appendString:@"v"] : say("v", @"nil");
    MTLTextureDescriptor *b = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:format width:kSide resourceOptions:0 usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite];
    id<MTLTexture> elements = compressedOne ? nil : [lines newTextureWithDescriptor:b offset:0 bytesPerRow:(row + 255) / 256 * 256];
    error = elements == nil ? nil : dispatched(@"e_", elements);
    elements != nil && error == nil ? [can appendString:@"e"] : say("e", elements == nil ? @"nil" : error.localizedDescription);
    d.mipmapLevelCount = 3;
    id<MTLTexture> levels = [gOurs newTextureWithDescriptor:d];
    error = levels == nil ? nil : blit(gOurs, ^(id<MTLBlitCommandEncoder> e) { [e generateMipmapsForTexture:levels]; }).error;
    levels != nil && error == nil ? [can appendString:@"l"] : say("l", levels == nil ? @"no texture with levels" : error.localizedDescription);
    return can;
}

static void checkFormats(void)
{
    static const NSUInteger formats[] = {
        1, 10, 11, 12, 13, 14, 20, 22, 23, 24, 25, 30, 31, 32, 33, 34, 40, 41, 42, 43, 53, 54, 55, 60, 62, 63, 64, 65, 70, 71, 72, 73, 74, 80, 81, 90, 91, 92, 93, 94, 103, 104, 105, 110, 112, 113, 114,
        115, 123, 124, 125, 130, 131, 132, 133, 134, 135, 140, 141, 142, 143, 150, 151, 152, 153, 160, 161, 162, 163, 164, 165, 166, 167, 170, 172, 174, 176, 178, 179, 180, 181, 182, 183, 186, 187,
        188, 189, 190, 192, 193, 194, 195, 196, 197, 198, 199, 200, 204, 205, 206, 207, 208, 210, 211, 212, 213, 214, 215, 216, 217, 218, 222, 223, 224, 225, 226, 228, 229, 230, 231, 232, 233, 234, 235, 236,
        240, 241, 250, 252, 253, 255, 260, 550, 551, 552, 553, 554, 555,
    };
    NSMutableString *wrong = [NSMutableString string], *silent = [NSMutableString string], *lacking = [NSMutableString string];
    const BOOL shows = getenv("V3DFORMATS") != NULL; // the table, for formats.inc, and why each letter is not there
    int right = 0;
    for (size_t i = 0; i < sizeof(formats) / sizeof(formats[0]); i++) @autoreleasepool {
        NSMutableString *reasons = [NSMutableString string];
        NSString *can = whatIsDone(formats[i], reasons);
        const char *want = NULL;
        for (size_t k = 0; k < sizeof(kCan) / sizeof(kCan[0]); k++) {
            want = kCan[k].format == formats[i] ? kCan[k].can : want;
        }
        if (shows) {
            printf("    {%lu, \"%s\"}, //%s\n", (unsigned long)formats[i], can.UTF8String, reasons.UTF8String);
        }
        if (formats[i] != MTLPixelFormatDepth24Unorm_Stencil8 && can.length == 0) { // which no Mac with Apple's chip has
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)formats[i] width:64 height:64 mipmapped:NO];
            [gApples newTextureWithDescriptor:d] != nil ? [lacking appendFormat:@" %lu", (unsigned long)formats[i]] : (void)0;
        }
        if (want != NULL && strcmp(want, can.UTF8String) == 0) {
            right++;
        } else {
            [wrong appendFormat:@" %lu %@, not %s:%@", (unsigned long)formats[i], can, want ?: "in the table", reasons];
        }
        if ([reasons containsString:@"NOTHING IS SAID"]) {
            [silent appendFormat:@" %lu:%@", (unsigned long)formats[i], reasons];
        }
    }
    check(wrong.length == 0, [NSString stringWithFormat:@"what can be done with each of Metal's formats is as in tools/formats.inc, %d of %d%@", right, (int)(sizeof(formats) / sizeof(formats[0])), wrong]);
    check(silent.length == 0, [NSString stringWithFormat:@"and what cannot is refused with a reason:%@", silent.length != 0 ? silent : @" all"]);
    check(lacking.length == 0, [NSString stringWithFormat:@"formats that this Mac's GPU makes textures of and ours does not:%@", lacking.length != 0 ? lacking : @" none"]);
}

/// A texture of random blocks in all its levels and slices, the same with both devices, by the program's bytes or by a buffer; and whether each pixel is as this Mac's GPU reads it
static NSUInteger othersOfBlocks(MTLTextureDescriptor *d, NSUInteger blockWidth, NSUInteger blockHeight, NSUInteger blockBytes, BOOL byBuffer, void (^change)(uint8_t *, NSUInteger), MTLPixelFormat as,
                                 NSString *__strong *why)
{
    const BOOL turns = d.pixelFormat >= 160 && d.pixelFormat <= 167; // PVRTC
    const BOOL volume = d.textureType == MTLTextureType3D;
    id<MTLTexture> made[2] = {[gOurs newTextureWithDescriptor:d], [gApples newTextureWithDescriptor:d]};
    if (made[0] == nil || made[1] == nil) {
        *why = [NSString stringWithFormat:@"%@ makes none", made[0] == nil ? @"ours" : @"this Mac's"];
        return NSNotFound;
    }
    for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
        const NSUInteger width = MAX(d.width >> level, 1u), height = MAX(d.height >> level, 1u);
        const NSUInteger across = MAX((width + blockWidth - 1) / blockWidth, turns ? 2u : 1u), down = MAX((height + blockHeight - 1) / blockHeight, turns ? 2u : 1u);
        for (NSUInteger number = 0; number < (volume ? MAX(d.depth >> level, 1u) : slicesOf(made[1])); number++) {
            const NSUInteger slice = volume ? 0 : number, z = volume ? number : 0; // of a volume each plane
            NSMutableData *blocks = [noise(across * down * blockBytes, NO) mutableCopy];
            for (NSUInteger i = 0; change != nil && i < across * down; i++) {
                change((uint8_t *)blocks.mutableBytes + i * blockBytes, i);
            }
            const NSUInteger row = turns ? 0 : across * blockBytes;
            for (int who = 0; who < 2; who++) {
                if (!byBuffer) {
                    [made[who] replaceRegion:MTLRegionMake3D(0, 0, z, width, height, 1) mipmapLevel:level slice:slice withBytes:blocks.bytes bytesPerRow:row bytesPerImage:0];
                    continue;
                }
                id<MTLDevice> device = who == 0 ? gOurs : gApples;
                id<MTLTexture> to = made[who];
                id<MTLBuffer> from = [device newBufferWithBytes:blocks.bytes length:blocks.length options:0];
                // PVRTC in rows, too, which is another picture of the same bytes
                const MTLBlitOption option = turns && slice % 2 == 0 ? MTLBlitOptionRowLinearPVRTC : MTLBlitOptionNone;
                NSError *error = blit(device, ^(id<MTLBlitCommandEncoder> e) {
                    [e copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:option != MTLBlitOptionNone ? across * blockBytes : row sourceBytesPerImage:0 sourceSize:MTLSizeMake(width, height, 1)
                            toTexture:to destinationSlice:slice destinationLevel:level destinationOrigin:MTLOriginMake(0, 0, z) options:option];
                }).error;
                if (error != nil) {
                    *why = [NSString stringWithFormat:@"%s: %@", who == 0 ? "ours" : "this Mac's", error.localizedDescription];
                    return NSNotFound;
                }
            }
            NSMutableData *back = [NSMutableData dataWithLength:blocks.length];
            [made[0] getBytes:back.mutableBytes bytesPerRow:row bytesPerImage:0 fromRegion:MTLRegionMake3D(0, 0, z, width, height, 1) mipmapLevel:level slice:slice];
            if (!byBuffer && ![back isEqual:blocks]) {
                *why = @"other bytes come back";
                return NSNotFound;
            }
            if (byBuffer) {
                id<MTLBuffer> to = [gOurs newBufferWithLength:blocks.length options:0];
                id<MTLTexture> ours = made[0];
                const NSError *error = blit(gOurs, ^(id<MTLBlitCommandEncoder> e) {
                    [e copyFromTexture:ours sourceSlice:slice sourceLevel:level sourceOrigin:MTLOriginMake(0, 0, z) sourceSize:MTLSizeMake(width, height, 1) toBuffer:to destinationOffset:0
                         destinationBytesPerRow:turns && slice % 2 == 0 ? across * blockBytes : row destinationBytesPerImage:0];
                }).error;
                if (error != nil || memcmp(to.contents, blocks.bytes, blocks.length) != 0) {
                    *why = @"a blit takes other bytes back";
                    return NSNotFound;
                }
            }
        }
    }
    return othersInCopy(made[0], as, readByApples(made[1]));
}

static void checkPVRTC(void)
{
    NSMutableString *wrong = [NSMutableString string];
    int right = 0, all = 0;
    for (NSUInteger format = 160; format < 168; format++) {
        const NSUInteger blockWidth = (format & 2) == 0 ? 8 : 4;
        for (int kind = 0; kind < 6; kind++, all++) {
            const NSUInteger side = kind == 0 ? 64 : kind == 1 ? 8 : kind == 2 ? 256 : 32;
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)format width:side height:side mipmapped:kind > 2];
            d.textureType = kind == 4 ? MTLTextureType2DArray : kind == 5 ? MTLTextureTypeCube : MTLTextureType2D;
            d.arrayLength = kind == 4 ? 3 : 1;
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            NSString *why = nil;
            const NSUInteger others = othersOfBlocks(d, blockWidth, 4, 8, format & 1, nil, format & 1 ? MTLPixelFormatRGBA8Unorm_sRGB : MTLPixelFormatRGBA8Unorm, &why);
            right += others == 0;
            if (others != 0) {
                [wrong appendFormat:@" %lu, kind %d: %ld others %@;", (unsigned long)format, kind, (long)others, why ?: @""];
            }
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)166 width:1024 height:1024 mipmapped:NO];
    id<MTLTexture> large = [gOurs newTextureWithDescriptor:d];
    NSData *blocks = noise(256 * 256 * 8, NO);
    double least = 1e9;
    for (int i = 0; i < 4; i++) {
        [large replaceRegion:MTLRegionMake2D(0, 0, 1024, 1024) mipmapLevel:0 withBytes:blocks.bytes bytesPerRow:0];
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        sampleOnce(large);
        least = MIN(least, (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6);
    }
    check(right == all, [NSString stringWithFormat:@"PVRTC: %d of %d textures of random blocks are sampled as this Mac's GPU reads them, with levels, arrays and cubes; 1024 x 1024 pixels are "
                                                             @"unpacked in %.2f ms on this Mac%@", right, all, least, wrong]);
}

/// Blocks of ASTC that are good: random bits make a grid of weights that is none in most
static void goodBlock(uint8_t *block, NSUInteger number)
{
    if (number % 4 == 0) {
        return; // as the bits come
    }
    uint16_t head;
    memcpy(&head, block, 2);
    if (number % 32 == 1) { // one colour for all, in halves or in 65536ths, for the whole picture
        memset(block, 0xff, 8);
        head = (uint16_t)(number % 64 < 32 ? 0xfffc : 0xfdfc);
        for (int c = 0; c < 4 && number % 64 < 32; c++) {
            block[9 + 2 * c] &= 0x7b; // no number that is none
        }
        if (number == 33) {
            memcpy(block + 8, (const uint16_t[4]){0, 1, 3, 4}, 8); // the least of 65536ths
        }
    } else {
        // grids of 4 x 4 weights with few values, so that there is room for the colours; and all kinds of these
        const uint16_t grids[] = {0x042, 0x052, 0x051, 0x041, 0x442, 0x053, 0x252, 0x0c2};
        head = (uint16_t)((head & 0xf800) | grids[number / 4 % 8]);
        if (number % 4 != 3) {
            head &= 0xe7ff; // one part
        }
    }
    memcpy(block, &head, 2);
}

static void checkHighRange(void)
{
    static const uint8_t sizes[14][2] = {{4, 4}, {5, 4}, {5, 5}, {6, 5}, {6, 6}, {8, 5}, {8, 6}, {8, 8}, {10, 5}, {10, 6}, {10, 8}, {10, 10}, {12, 10}, {12, 12}};
    static const NSUInteger numbers[14] = {222, 223, 224, 225, 226, 228, 229, 230, 231, 232, 233, 234, 235, 236};
    NSMutableString *wrong = [NSMutableString string];
    int right = 0, all = 0;
    for (int size = 0; size < 14; size++) {
        for (int kind = 0; kind < 5; kind++, all++) {
            const NSUInteger w = sizes[size][0], h = sizes[size][1];
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)numbers[size] width:kind > 2 ? 50 : w * 32 height:kind > 2 ? 50 : h * 32 mipmapped:kind == 3];
            d.textureType = kind == 4 ? MTLTextureType3D : kind == 3 ? MTLTextureType2DArray : MTLTextureType2D;
            d.depth = kind == 4 ? 3 : 1;
            d.arrayLength = kind == 3 ? 2 : 1;
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            NSString *why = nil;
            const NSUInteger others = othersOfBlocks(d, w, h, 16, kind == 1, kind == 0 ? nil : ^(uint8_t *block, NSUInteger i) { goodBlock(block, i); }, MTLPixelFormatRGBA16Float, &why);
            right += others == 0;
            if (others != 0) {
                [wrong appendFormat:@" %lux%lu, kind %d: %ld others %@;", (unsigned long)w, (unsigned long)h, kind, (long)others, why ?: @""];
            }
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatASTC_6x6_HDR width:1024 height:1024 mipmapped:NO];
    id<MTLTexture> large = [gOurs newTextureWithDescriptor:d];
    NSMutableData *blocks = [noise(171 * 171 * 16, NO) mutableCopy];
    for (NSUInteger i = 0; i < 171 * 171; i++) {
        goodBlock((uint8_t *)blocks.mutableBytes + 16 * i, i | 2);
    }
    double least = 1e9;
    for (int i = 0; i < 4; i++) {
        [large replaceRegion:MTLRegionMake2D(0, 0, 1024, 1024) mipmapLevel:0 withBytes:blocks.bytes bytesPerRow:171 * 16];
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        sampleOnce(large);
        least = MIN(least, (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6);
    }
    check(right == all, [NSString stringWithFormat:@"ASTC of high range: %d of %d textures of random blocks, good and bad ones, are sampled as this Mac's GPU reads them; 1024 x 1024 pixels in blocks of 6 x 6 "
                                                   @"are unpacked in %.2f ms on this Mac%@", right, all, least, wrong]);
}
