// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  functions.m
//
//  functions --system <folder>, or functions <plug-in bundle> <folder>: the kernels of <folder>/functions.metallib, which
//  tools/functions.py made, each run once over 256 threads. With this Mac's GPU what they wrote goes to <folder>/reference; with the
//  plug-in the jobs go to <folder>/jobs (V3DLISTS), for tools/linux-gpu.sh, and a line for each says which job it is or why there is
//  none. With OWN in the environment the plug-in gets only the kernels that are there in two ways, t_<name> and s_<name> or r_<name>, whose line
//  says "=<name>".
//  functions --soft <folder>, linked with build/soft/soft.dylib: the plug-in with the V3D in software behind it, whose texture unit mixes pixels, knows cubes' seams, depths that are compared,
//  textures out of argument buffers, buffers as textures and blocks. What the kernels wrote goes to <folder>/whole, and a line "job 0 <name>" says so.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

enum { kThreads = 256 };

static uint32_t gRandom = 1;
static uint32_t any(void)
{
    gRandom = gRandom * 1664525 + 1013904223;
    return gRandom >> 8 ^ gRandom << 13;
}

/// The textures of the table in tools/functions.py, by their places there: each level of each slice filled with numbers of its own
static NSArray<id<MTLTexture>> *texturesOf(id<MTLDevice> device)
{
    const struct { MTLTextureType type; MTLPixelFormat format; NSUInteger bytes, width, height, depth, layers, levels, samples; } kinds[] = {
        {MTLTextureType1D, MTLPixelFormatRGBA8Unorm, 4, 32, 1, 1, 1, 1, 1},
        {MTLTextureType1DArray, MTLPixelFormatRGBA8Unorm, 4, 32, 1, 1, 5, 1, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 4, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm, 4, 16, 16, 1, 5, 3, 1},
        {MTLTextureType3D, MTLPixelFormatRGBA8Unorm, 4, 16, 8, 6, 1, 3, 1},
        {MTLTextureTypeCube, MTLPixelFormatRGBA8Unorm, 4, 16, 16, 1, 1, 3, 1},
        {MTLTextureTypeCubeArray, MTLPixelFormatRGBA8Unorm, 4, 16, 16, 1, 3, 3, 1},
        {MTLTextureType2D, MTLPixelFormatDepth32Float, 4, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2DArray, MTLPixelFormatDepth32Float, 4, 16, 16, 1, 5, 3, 1},
        {MTLTextureTypeCube, MTLPixelFormatDepth32Float, 4, 16, 16, 1, 1, 3, 1},
        {MTLTextureTypeCubeArray, MTLPixelFormatDepth32Float, 4, 16, 16, 1, 3, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA32Uint, 16, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA16Sint, 8, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA32Float, 16, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA16Uint, 8, 16, 24, 1, 1, 3, 1},
        {MTLTextureType3D, MTLPixelFormatRGBA8Uint, 4, 16, 8, 6, 1, 3, 1},
        {MTLTextureType2DMultisample, MTLPixelFormatRGBA8Unorm, 0, 16, 24, 1, 1, 1, 4},
        {MTLTextureType2DMultisample, MTLPixelFormatDepth32Float, 0, 16, 24, 1, 1, 1, 4},
        {MTLTextureType2D, MTLPixelFormatDepth16Unorm, 2, 16, 24, 1, 1, 3, 1},
        // of one kind each after the other, for arrays of them: 19 to 22, 23 and 24, 25 and 26, 27 and 28
        {MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 4, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA32Float, 16, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 4, 16, 32, 1, 1, 2, 1},
        {MTLTextureType2D, MTLPixelFormatBGRA8Unorm_sRGB, 4, 32, 24, 1, 1, 1, 1},
        {MTLTextureType2D, MTLPixelFormatDepth32Float, 4, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatDepth16Unorm, 2, 32, 24, 1, 1, 1, 1},
        {MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm, 4, 16, 16, 1, 5, 3, 1},
        {MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm, 4, 32, 16, 1, 5, 1, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA32Uint, 16, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA8Uint, 4, 16, 24, 1, 1, 1, 1},
        {MTLTextureType2DMultisampleArray, MTLPixelFormatRGBA8Unorm, 0, 16, 24, 1, 5, 1, 4},
        {MTLTextureType2DMultisampleArray, MTLPixelFormatDepth32Float, 0, 16, 24, 1, 5, 1, 4},
        // from place 32 on (31 stays without one): 32-bit floats in each shape, of which V3D's texture unit mixes no pixels
        {MTLTextureType1D, MTLPixelFormatR32Float, 4, 32, 1, 1, 1, 1, 1},
        {MTLTextureType1DArray, MTLPixelFormatRG32Float, 8, 32, 1, 1, 5, 1, 1},
        {MTLTextureType2DArray, MTLPixelFormatRGBA32Float, 16, 16, 16, 1, 5, 3, 1},
        {MTLTextureType3D, MTLPixelFormatRGBA32Float, 16, 16, 8, 6, 1, 3, 1},
        {MTLTextureTypeCube, MTLPixelFormatRG32Float, 8, 16, 16, 1, 1, 3, 1},
        {MTLTextureTypeCubeArray, MTLPixelFormatR32Float, 4, 16, 16, 1, 3, 3, 1},
        {MTLTextureType2D, MTLPixelFormatR32Float, 4, 13, 9, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRG32Float, 8, 8, 8, 1, 1, 3, 1}, // some pixels infinite, some as large as a float can be
        // at places 40 and 41: numbers from -1 to 1, and floats from -2 to 2 (tx_line_ has others there)
        {MTLTextureType2D, MTLPixelFormatRGBA8Snorm, 4, 16, 24, 1, 1, 3, 1},
        {MTLTextureType2D, MTLPixelFormatRGBA16Float, 8, 16, 24, 1, 1, 3, 1},
    };
    enum { kEndless = 38, kHalves = 40 };
    NSMutableArray *all = [NSMutableArray array];
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = kinds[k].type;
        d.pixelFormat = kinds[k].format;
        d.width = kinds[k].width;
        d.height = kinds[k].height;
        d.depth = kinds[k].depth;
        d.arrayLength = kinds[k].layers;
        d.mipmapLevelCount = kinds[k].levels;
        d.sampleCount = kinds[k].samples;
        d.usage = kinds[k].samples == 1 ? MTLTextureUsageShaderRead : MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        d.storageMode = kinds[k].samples == 1 ? MTLStorageModeShared : MTLStorageModePrivate;
        id<MTLTexture> t = [device newTextureWithDescriptor:d];
        if (t == nil) {
            printf("functions: FAILED: no texture %zu\n", k);
            exit(1);
        }
        const NSUInteger slices = kinds[k].samples != 1 ? 0 : kinds[k].layers * (kinds[k].type == MTLTextureTypeCube || kinds[k].type == MTLTextureTypeCubeArray ? 6 : 1);
        for (NSUInteger slice = 0; slice < slices; slice++) {
            for (NSUInteger level = 0; level < kinds[k].levels; level++) {
                const NSUInteger w = MAX(kinds[k].width >> level, 1u), h = MAX(kinds[k].height >> level, 1u), deep = MAX(kinds[k].depth >> level, 1u);
                NSMutableData *bytes = [NSMutableData dataWithLength:w * h * deep * kinds[k].bytes];
                const BOOL floats = kinds[k].format == MTLPixelFormatRGBA32Float || kinds[k].format == MTLPixelFormatDepth32Float || kinds[k].format == MTLPixelFormatR32Float
                    || kinds[k].format == MTLPixelFormatRG32Float;
                for (NSUInteger i = 0; i < bytes.length / 2; i++) {
                    ((uint16_t *)bytes.mutableBytes)[i] = (uint16_t)any();
                    if (k == kHalves) {
                        ((_Float16 *)bytes.mutableBytes)[i] = (_Float16)((float)(any() % 4001) / 1000 - 2);
                    }
                }
                for (NSUInteger i = 0; i < bytes.length / 4 && floats; i++) {
                    ((float *)bytes.mutableBytes)[i] = (float)(any() % 1000001) / 1000000;
                    if (k == kEndless) {
                        ((float *)bytes.mutableBytes)[i] = i % 3 == 0 ? INFINITY : i % 3 == 1 ? 3e38f : 1;
                    }
                }
                [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, deep) mipmapLevel:level slice:slice withBytes:bytes.bytes bytesPerRow:w * kinds[k].bytes
                    bytesPerImage:w * h * kinds[k].bytes];
            }
        }
        [all addObject:t];
    }
    return all;
}

/// A block that its format has a meaning for: the same bytes for both GPUs
static void block(MTLPixelFormat format, uint8_t *to, NSUInteger bytes)
{
    for (NSUInteger i = 0; i < bytes; i++) {
        to[i] = (uint8_t)any();
    }
    if (format >= MTLPixelFormatASTC_4x4_sRGB) {
        if (to[0] & 1) { // one colour
            const uint8_t start[8] = {0xfc, 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff};
            memcpy(to, start, sizeof(start));
        } else { // 4 x 4 weights of two bits, one pair of colours with alpha, eight bits each
            uint32_t low;
            memcpy(&low, to, 4);
            low = (low & ~0x1ffffu) | 0x042 | 12u << 13;
            memcpy(to, &low, 4);
        }
    } else if (format == MTLPixelFormatBC7_RGBAUnorm || format == MTLPixelFormatBC7_RGBAUnorm_sRGB) {
        const unsigned mode = any() % 8;
        to[0] = (uint8_t)((to[0] & ~((2u << mode) - 1)) | 1u << mode);
    } else if (format == MTLPixelFormatBC6H_RGBFloat || format == MTLPixelFormatBC6H_RGBUfloat) {
        // the kinds 0, 1, and those of five bits that end in 10 or 11 and are not kept for later
        static const uint8_t kinds[] = {0, 1, 2, 6, 10, 14, 18, 22, 26, 30, 3, 7, 11, 15};
        const uint8_t kind = kinds[any() % 14];
        to[0] = (uint8_t)(kind < 2 ? (to[0] & ~3) | kind : (to[0] & ~31) | kind);
    }
}

/// The texture of a line of the table of compressed formats, bx_<format>_<shape>_...
static id<MTLTexture> compressedTexture(id<MTLDevice> device, NSString *name)
{
    NSArray<NSString *> *words = [name componentsSeparatedByString:@"_"];
    const MTLPixelFormat format = (MTLPixelFormat)words[1].integerValue;
    NSString *shape = words[2];
    static const uint8_t astc[15][2] = {{4, 4}, {5, 4}, {5, 5}, {6, 5}, {6, 6}, {1, 1}, {8, 5}, {8, 6}, {8, 8}, {10, 5}, {10, 6}, {10, 8}, {10, 10}, {12, 10}, {12, 12}};
    const NSUInteger number = format - (format >= MTLPixelFormatASTC_4x4_LDR ? MTLPixelFormatASTC_4x4_LDR : MTLPixelFormatASTC_4x4_sRGB);
    const BOOL isASTC = format >= MTLPixelFormatASTC_4x4_sRGB;
    const NSUInteger across = isASTC ? astc[number][0] : 4, down = isASTC ? astc[number][1] : 4;
    const BOOL small = format <= MTLPixelFormatBC1_RGBA_sRGB || format == MTLPixelFormatBC4_RUnorm || format == MTLPixelFormatBC4_RSnorm || format == MTLPixelFormatEAC_R11Unorm
        || format == MTLPixelFormatEAC_R11Snorm || (format >= MTLPixelFormatETC2_RGB8 && format <= MTLPixelFormatETC2_RGB8A1_sRGB);
    const NSUInteger bytes = small ? 8 : 16;
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = format;
    d.textureType = [shape isEqual:@"array"] ? MTLTextureType2DArray : [shape isEqual:@"cube"] ? MTLTextureTypeCube : [shape isEqual:@"deep"] ? MTLTextureType3D : MTLTextureType2D;
    // sizes that are no multiples of a block; the large one has the GPU's order of large pictures
    d.width = [shape isEqual:@"large"] ? 700 : [shape isEqual:@"cube"] ? 40 : 45;
    d.height = [shape isEqual:@"large"] ? 530 : [shape isEqual:@"cube"] ? 40 : 27;
    d.depth = d.textureType == MTLTextureType3D ? 7 : 1;
    d.arrayLength = d.textureType == MTLTextureType2DArray ? 5 : 1;
    d.mipmapLevelCount = 4;
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    gRandom = (uint32_t)format * 977 + (uint32_t)d.width;
    for (NSUInteger slice = 0; slice < d.arrayLength * (d.textureType == MTLTextureTypeCube ? 6 : 1); slice++) {
        for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
            const NSUInteger w = MAX(d.width >> level, 1u), h = MAX(d.height >> level, 1u), deep = MAX(d.depth >> level, 1u);
            const NSUInteger row = (w + across - 1) / across, rows = (h + down - 1) / down;
            NSMutableData *data = [NSMutableData dataWithLength:row * rows * deep * bytes];
            for (NSUInteger i = 0; i < row * rows * deep; i++) {
                block(format, (uint8_t *)data.mutableBytes + i * bytes, bytes);
            }
            [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, deep) mipmapLevel:level slice:slice withBytes:data.bytes bytesPerRow:row * bytes
                bytesPerImage:row * rows * bytes];
        }
    }
    return t;
}

/// The textures of the rows tx_line_..., from place 40 on: five over the buffers that the rows read, one of more elements than a picture's line
/// can have, and new ones, all zeros, that they write
static void setLines(id<MTLDevice> device, id<MTLComputeCommandEncoder> encoder, NSArray<id<MTLBuffer>> *buffers)
{
    const struct { MTLPixelFormat format; NSUInteger buffer, offset, count, bytes; } over[] = {
        {MTLPixelFormatRGBA8Unorm, 3, 0, 1024, 4}, {MTLPixelFormatR32Float, 0, 0, 1024, 4}, {MTLPixelFormatRGBA32Float, 1, 0, 256, 16},
        {MTLPixelFormatR16Uint, 4, 256, 1000, 2}, {MTLPixelFormatRG16Snorm, 5, 0, 1024, 4},
    };
    for (NSUInteger k = 0; k < sizeof(over) / sizeof(over[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:over[k].format width:over[k].count
                                                                                resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead];
        [encoder setTexture:[buffers[over[k].buffer] newTextureWithDescriptor:d offset:over[k].offset bytesPerRow:over[k].count * over[k].bytes] atIndex:40 + k];
    }
    id<MTLBuffer> many = [device newBufferWithLength:40000 options:MTLResourceStorageModeShared];
    for (uint32_t i = 0; i < 40000; i++) {
        ((uint8_t *)many.contents)[i] = (uint8_t)((i * 2654435761u) >> 24);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatR8Uint width:40000 resourceOptions:MTLResourceStorageModeShared
                                                                                     usage:MTLTextureUsageShaderRead];
    [encoder setTexture:[many newTextureWithDescriptor:d offset:0 bytesPerRow:40000] atIndex:45];
    const struct { MTLTextureType type; MTLPixelFormat format; NSUInteger bytes, width, height, depth, slices; } written[] = {
        {MTLTextureTypeTextureBuffer, MTLPixelFormatRGBA32Uint, 16, 256, 1, 1, 1}, {MTLTextureTypeTextureBuffer, MTLPixelFormatRGBA16Float, 8, 256, 1, 1, 1},
        {MTLTextureType2D, MTLPixelFormatR32Uint, 4, 16, 16, 1, 1}, {MTLTextureType2DArray, MTLPixelFormatR32Sint, 4, 8, 8, 1, 4},
        {MTLTextureType3D, MTLPixelFormatR32Uint, 4, 8, 8, 4, 1}, {MTLTextureType1D, MTLPixelFormatR32Uint, 4, 256, 1, 1, 1},
        {MTLTextureTypeTextureBuffer, MTLPixelFormatR32Uint, 4, 256, 1, 1, 1},
        {MTLTextureType2D, MTLPixelFormatR32Uint, 4, 16, 16, 1, 1}, {MTLTextureType2D, MTLPixelFormatR32Uint, 4, 16, 16, 1, 1},
        {MTLTextureType2D, MTLPixelFormatR32Uint, 4, 64, 32, 1, 1}, {MTLTextureType2D, MTLPixelFormatR32Uint, 4, 32, 64, 1, 1}, // with levels
    };
    NSMutableData *none = [NSMutableData dataWithLength:16384];
    static NSMutableArray *all; // they stay, so that none has the memory of one before: tools/gpu-linux.py would think that it is that one
    all = all ?: [NSMutableArray array];
    for (NSUInteger k = 0; k < sizeof(written) / sizeof(written[0]); k++) {
        MTLTextureDescriptor *w = [MTLTextureDescriptor new];
        w.textureType = written[k].type;
        w.pixelFormat = written[k].format;
        w.width = written[k].width;
        w.height = written[k].height;
        w.depth = written[k].depth;
        w.arrayLength = written[k].slices;
        w.mipmapLevelCount = k < 9 ? 1 : 3;
        w.storageMode = MTLStorageModeShared;
        w.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | (written[k].bytes == 4 ? MTLTextureUsageShaderAtomic : 0);
        id<MTLTexture> t = [device newTextureWithDescriptor:w];
        if (t == nil) {
            printf("functions: FAILED: no written texture %lu\n", (unsigned long)k);
            exit(1);
        }
        const NSUInteger row = written[k].type == MTLTextureTypeTextureBuffer || written[k].type == MTLTextureType1D ? 0 : written[k].width * written[k].bytes;
        for (NSUInteger slice = 0; slice < written[k].slices && written[k].type != MTLTextureTypeTextureBuffer; slice++) {
            for (NSUInteger level = 0; level < w.mipmapLevelCount; level++) {
                [t replaceRegion:MTLRegionMake3D(0, 0, 0, written[k].width >> level, MAX(written[k].height >> level, 1u), written[k].depth) mipmapLevel:level slice:slice
                       withBytes:none.bytes bytesPerRow:row bytesPerImage:written[k].depth > 1 ? row * written[k].height : 0];
            }
        }
        [all addObject:t];
        [encoder setTexture:t atIndex:46 + k];
    }
}

/// The image block's size, which the names of the rows tx_block_<width>x<height>_... have, a threadgroup buffer, and at places 40 to 48, 50 and 51 the
/// textures that the slices are written to, all zeros
static void setBlock(id<MTLDevice> device, id<MTLComputeCommandEncoder> encoder, NSString *name)
{
    NSArray<NSString *> *size = [[name componentsSeparatedByString:@"_"][2] componentsSeparatedByString:@"x"];
    [encoder setImageblockWidth:size[0].integerValue height:size[1].integerValue];
    [encoder setThreadgroupMemoryLength:64 * sizeof(uint32_t) atIndex:0];
    static const MTLPixelFormat formats[] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA32Float, MTLPixelFormatR32Float, MTLPixelFormatRGBA32Uint,
                                             MTLPixelFormatRGBA32Sint, MTLPixelFormatR32Sint, MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Float, MTLPixelFormatInvalid,
                                             MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Float};
    NSMutableData *none = [NSMutableData dataWithLength:32 * 32 * 16];
    static NSMutableArray *all; // they stay, as those of setLines()
    all = all ?: [NSMutableArray array];
    for (NSUInteger k = 0; k < sizeof(formats) / sizeof(formats[0]); k++) {
        if (formats[k] == MTLPixelFormatInvalid) {
            continue;
        }
        const NSUInteger side = k == 8 ? 32 : 16;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[k] width:side height:side mipmapped:NO];
        d.textureType = k == 7 ? MTLTextureType2DArray : MTLTextureType2D;
        d.arrayLength = k == 7 ? 4 : 1;
        d.mipmapLevelCount = k == 8 ? 2 : 1;
        d.storageMode = MTLStorageModeShared;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> t = [device newTextureWithDescriptor:d];
        for (NSUInteger part = 0; part < MAX(d.arrayLength, d.mipmapLevelCount); part++) {
            const NSUInteger level = k == 8 ? part : 0;
            [t replaceRegion:MTLRegionMake2D(0, 0, side >> level, side >> level) mipmapLevel:level slice:k == 7 ? part : 0 withBytes:none.bytes
                  bytesPerRow:side * 16 bytesPerImage:0];
        }
        [all addObject:t];
        [encoder setTexture:t atIndex:40 + k];
    }
}

/// The samplers of tools/functions.py: at places 0 to 2 of the nearest pixel, from 3 on such that mix
static NSArray<id<MTLSamplerState>> *samplersOf(id<MTLDevice> device)
{
    NSMutableArray *all = [NSMutableArray array];
    const MTLSamplerAddressMode modes[] = {MTLSamplerAddressModeRepeat, MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeMirrorRepeat};
    for (int k = 0; k < 3; k++) {
        MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
        d.sAddressMode = d.tAddressMode = d.rAddressMode = modes[k];
        d.mipFilter = k == 1 ? MTLSamplerMipFilterNotMipmapped : MTLSamplerMipFilterNearest;
        d.supportArgumentBuffers = YES;
        [all addObject:[device newSamplerStateWithDescriptor:d]];
    }
    const struct { MTLSamplerMinMagFilter mag, min; MTLSamplerMipFilter mip; MTLSamplerAddressMode mode; float least, greatest, bias; BOOL pixels; } mixing[] = {
        {MTLSamplerMinMagFilterLinear, MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, MTLSamplerAddressModeRepeat, 0, 1000, 0, NO},
        {MTLSamplerMinMagFilterLinear, MTLSamplerMinMagFilterNearest, MTLSamplerMipFilterNearest, MTLSamplerAddressModeClampToEdge, 0, 1.25f, 0, NO},
        {MTLSamplerMinMagFilterNearest, MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, MTLSamplerAddressModeMirrorRepeat, 0, 1000, 0.625f, NO},
        {MTLSamplerMinMagFilterNearest, MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToBorderColor, 0, 1000, 0, NO},
        {MTLSamplerMinMagFilterNearest, MTLSamplerMinMagFilterNearest, MTLSamplerMipFilterLinear, MTLSamplerAddressModeClampToZero, 0.375f, 1000, -0.25f, NO},
        {MTLSamplerMinMagFilterLinear, MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToEdge, 0, 1000, 0, YES},
    };
    for (size_t k = 0; k < sizeof(mixing) / sizeof(mixing[0]); k++) {
        MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
        d.sAddressMode = d.tAddressMode = d.rAddressMode = mixing[k].mode;
        d.magFilter = mixing[k].mag;
        d.minFilter = mixing[k].min;
        d.mipFilter = mixing[k].mip;
        d.lodMinClamp = mixing[k].least;
        d.lodMaxClamp = mixing[k].greatest;
        d.lodBias = mixing[k].bias;
        d.normalizedCoordinates = !mixing[k].pixels;
        if (mixing[k].mode == MTLSamplerAddressModeClampToBorderColor) {
            d.borderColor = MTLSamplerBorderColorOpaqueWhite; // (which this Mac's GPU takes for ClampToZero too)
        }
        d.supportArgumentBuffers = YES;
        [all addObject:[device newSamplerStateWithDescriptor:d]];
    }
    // 9: a side that is zero and one of a colour. 10 and 11: the least and the greatest of the pixels. 12 to 14: bicubic (2, which the header does not have)
    enum { kNear = MTLSamplerMinMagFilterNearest, kLinear = MTLSamplerMinMagFilterLinear, kBicubic = 2 };
    const struct { NSUInteger mag, min; MTLSamplerMipFilter mip; MTLSamplerAddressMode s, t; float least, greatest; MTLSamplerReductionMode takes; BOOL pixels; } others[] = {
        {kNear, kNear, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToZero, MTLSamplerAddressModeClampToBorderColor, 0, 1000, MTLSamplerReductionModeWeightedAverage, NO},
        {kLinear, kLinear, MTLSamplerMipFilterLinear, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeRepeat, 0, 1000, MTLSamplerReductionModeMinimum, NO},
        {kLinear, kLinear, MTLSamplerMipFilterLinear, MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeClampToEdge, 0.5f, 1.25f, MTLSamplerReductionModeMaximum, NO},
        {kBicubic, kBicubic, MTLSamplerMipFilterNearest, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeRepeat, 0, 1000, MTLSamplerReductionModeWeightedAverage, NO},
        {kBicubic, kLinear, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToBorderColor, MTLSamplerAddressModeRepeat, 0, 1000, MTLSamplerReductionModeWeightedAverage, NO},
        {kBicubic, kBicubic, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeClampToEdge, 0, 1000, MTLSamplerReductionModeMinimum, YES},
    };
    for (size_t k = 0; k < sizeof(others) / sizeof(others[0]); k++) {
        MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
        d.sAddressMode = d.rAddressMode = others[k].s;
        d.tAddressMode = others[k].t;
        d.magFilter = (MTLSamplerMinMagFilter)others[k].mag;
        d.minFilter = (MTLSamplerMinMagFilter)others[k].min;
        d.mipFilter = others[k].mip;
        d.lodMinClamp = others[k].least;
        d.lodMaxClamp = others[k].greatest;
        d.reductionMode = others[k].takes;
        d.normalizedCoordinates = !others[k].pixels;
        d.borderColor = others[k].t == MTLSamplerAddressModeClampToBorderColor || others[k].s == MTLSamplerAddressModeClampToBorderColor ? MTLSamplerBorderColorOpaqueWhite : MTLSamplerBorderColorTransparentBlack;
        d.supportArgumentBuffers = YES;
        [all addObject:[device newSamplerStateWithDescriptor:d]];
    }
    return all;
}

/// The structure Arguments of tools/functions.py, as Metal lays it out: an address or a number of 64 bits for what is not numbers
struct More {
    float k[4];
    uint64_t p, next;
};

struct Arguments {
    float k[4];
    uint64_t p, q, t, s, many[4];
    float odd[2];
    uint64_t none, d, samplers[3], pointers[3];
    struct {
        _Alignas(16) float k[4];
        uint64_t t, unused;
    } parts[3];
    uint64_t nowhere, next;
    __fp16 h;
    _Alignas(16) float m[3][4];
    float floats[3];
};

/// Two of them, with the same in them: written by an encoder of Metal's, and by hand. What they lead to goes into `used`.
static NSArray<id<MTLBuffer>> *argumentsOf(id<MTLDevice> device, id<MTLFunction> function, NSArray<id<MTLBuffer>> *buffers, NSArray<id<MTLTexture>> *textures,
                                           NSArray<id<MTLSamplerState>> *samplers, NSMutableArray<id<MTLResource>> *used)
{
    id<MTLBuffer> more = [device newBufferWithLength:4 * sizeof(struct More) options:MTLResourceStorageModeShared];
    struct More *chain = more.contents; // each to the next, and the last to the first
    for (uint32_t i = 0; i < 4; i++) {
        chain[i] = (struct More){.k = {i + 0.5f, -1, 2, i * 3}, .p = buffers[i % 3].gpuAddress + 16 * i, .next = more.gpuAddress + sizeof(struct More) * ((i + 1) % 4)};
    }
    id<MTLArgumentEncoder> encoder = [function newArgumentEncoderWithBufferIndex:8];
    id<MTLBuffer> encoded = [device newBufferWithLength:encoder.encodedLength + 256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> written = [device newBufferWithLength:sizeof(struct Arguments) options:MTLResourceStorageModeShared];
    if (encoder == nil || encoded == nil || encoder.encodedLength != sizeof(struct Arguments)) {
        printf("functions: FAILED: an encoder for %lu bytes, not %zu\n", (unsigned long)encoder.encodedLength, sizeof(struct Arguments));
        return nil;
    }
    struct Arguments *w = written.contents;
    const float k[4] = {1.5f, -2, 0.25f, 100}, odd[2] = {-3, 7}, floats[3] = {9, -8, 0.125f};
    const __fp16 h = 0.75f;
    memcpy(w->k, k, sizeof(k));
    memcpy(w->odd, odd, sizeof(odd));
    memcpy(w->floats, floats, sizeof(floats));
    w->h = h;
    for (int c = 0; c < 9; c++) {
        w->m[c / 3][c % 3] = c * 0.5f - 2;
    }
    w->p = buffers[0].gpuAddress;
    w->q = buffers[3].gpuAddress;
    w->t = textures[19].gpuResourceID._impl;
    w->s = samplers[0].gpuResourceID._impl;
    w->d = textures[23].gpuResourceID._impl;
    w->next = more.gpuAddress;
    [encoder setArgumentBuffer:encoded offset:256];
    memcpy([encoder constantDataAtIndex:0], k, sizeof(k));
    // the indices that Metal gives the members: one for each number, address, texture and sampler, an array one for each of its elements
    [encoder setBuffer:buffers[0] offset:0 atIndex:1];
    [encoder setBuffer:buffers[3] offset:0 atIndex:2];
    [encoder setTexture:textures[19] atIndex:3];
    [encoder setSamplerState:samplers[0] atIndex:4];
    for (NSUInteger i = 0; i < 4; i++) {
        w->many[i] = textures[19 + i].gpuResourceID._impl;
        const id<MTLTexture> one = textures[19 + i];
        [encoder setTextures:&one withRange:NSMakeRange(5 + i, 1)];
    }
    memcpy([encoder constantDataAtIndex:9], odd, sizeof(odd));
    [encoder setTexture:nil atIndex:10];
    [encoder setTexture:textures[23] atIndex:11];
    for (NSUInteger i = 0; i < 3; i++) {
        w->samplers[i] = samplers[i].gpuResourceID._impl;
        w->pointers[i] = buffers[i].gpuAddress + 16;
        [encoder setSamplerState:samplers[i] atIndex:12 + i];
        [encoder setBuffer:buffers[i] offset:16 atIndex:15 + i];
        const float part[4] = {i + 1, -(float)i, 0.5f * i, 0};
        memcpy(w->parts[i].k, part, sizeof(part));
        w->parts[i].t = textures[21 - i].gpuResourceID._impl;
        memcpy([encoder constantDataAtIndex:18 + 2 * i], part, 12);
        [encoder setTexture:textures[21 - i] atIndex:19 + 2 * i];
    }
    [encoder setBuffer:nil offset:0 atIndex:24];
    [encoder setBuffer:more offset:0 atIndex:25];
    memcpy([encoder constantDataAtIndex:26], &h, sizeof(h));
    memcpy([encoder constantDataAtIndex:27], w->m, sizeof(w->m));
    memcpy([encoder constantDataAtIndex:28], floats, sizeof(floats));
    [used addObject:more];
    return @[encoded, written];
}

/// The attributes of the row fetched_past_the_end, chosen by the indices 0 to 4 in turn. The first has 4 bytes of its 16 in a buffer that ends where the
/// recorded job has no memory more; of the second there are three elements.
static MTLStageInputOutputDescriptor *attributesPastTheEnd(void)
{
    MTLStageInputOutputDescriptor *a = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
    a.attributes[0].format = MTLAttributeFormatFloat4;
    a.attributes[1].format = MTLAttributeFormatFloat2;
    for (NSUInteger k = 0; k < 2; k++) {
        a.attributes[k].bufferIndex = 10 + k;
        a.layouts[10 + k].stride = k == 0 ? 16 : 8;
        a.layouts[10 + k].stepFunction = MTLStepFunctionThreadPositionInGridXIndexed;
    }
    a.indexBufferIndex = 12;
    a.indexType = MTLIndexTypeUInt16;
    return a;
}

static void setAttributesPastTheEnd(id<MTLDevice> device, id<MTLComputeCommandEncoder> encoder)
{
    enum { kPage = 1 << 16 }; // of build/qpu-run
    static NSMutableArray *all; // they stay, as those of setLines(), and nobody binds what is between them
    all = all ?: [NSMutableArray array];
    for (NSUInteger k = 0; k < 2; k++) {
        id<MTLBuffer> buffer = nil;
        for (int again = 0; again < 8 && (buffer == nil || (buffer.gpuAddress + buffer.length) % kPage != 0); again++) {
            buffer = [device newBufferWithLength:16384 options:MTLResourceStorageModeShared];
            [all addObject:buffer];
        }
        [all addObject:[device newBufferWithLength:2 * kPage options:MTLResourceStorageModeShared]];
        const NSUInteger bytes = k == 0 ? 4 : 24;
        float *last = (float *)((uint8_t *)buffer.contents + buffer.length - bytes);
        const float numbers[6] = {1, 0, 2, -1, 3, -2};
        memcpy(last, numbers, bytes);
        [encoder setBuffer:buffer offset:buffer.length - bytes atIndex:10 + k];
    }
    uint16_t indices[kThreads];
    for (uint32_t i = 0; i < kThreads; i++) {
        indices[i] = (uint16_t)(i * 7 % 5);
    }
    [encoder setBytes:indices length:sizeof(indices) atIndex:12];
    [encoder setStageInRegion:MTLRegionMake1D(0, kThreads)];
}

/// The functions that a kernel's pipeline is given to link: "a,-b,c=d,*e", as tools/functions.py says in links.txt
static MTLLinkedFunctions *linkedFunctions(id<MTLLibrary> library, NSString *given)
{
    NSMutableArray<id<MTLFunction>> *shown = [NSMutableArray array], *hidden = [NSMutableArray array], *binary = [NSMutableArray array];
    for (NSString *one in [given componentsSeparatedByString:@","]) {
        const unichar first = [one characterAtIndex:0];
        NSArray<NSString *> *names = [[one stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-*"]] componentsSeparatedByString:@"="];
        MTLFunctionDescriptor *descriptor = [MTLFunctionDescriptor functionDescriptor];
        descriptor.name = names[0];
        descriptor.specializedName = names.count > 1 ? names[1] : nil;
        descriptor.options = first == '*' ? MTLFunctionOptionCompileToBinary : MTLFunctionOptionNone;
        NSError *error = nil;
        id<MTLFunction> function = [library newFunctionWithDescriptor:descriptor error:&error];
        if (function == nil) {
            printf("functions: no function %s to link: %s\n", one.UTF8String, error.localizedDescription.UTF8String);
            continue;
        }
        [first == '-' ? hidden : first == '*' ? binary : shown addObject:function];
    }
    MTLLinkedFunctions *linked = [MTLLinkedFunctions linkedFunctions];
    linked.functions = shown;
    linked.privateFunctions = hidden;
    linked.binaryFunctions = binary.count != 0 ? binary : nil;
    return linked;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "functions --system | --soft <folder>, or functions <plug-in bundle> <folder>\n");
            return 2;
        }
        const BOOL system = strcmp(argv[1], "--system") == 0, soft = strcmp(argv[1], "--soft") == 0;
        id<MTLDevice> device = nil;
        if (system || soft) {
            device = MTLCreateSystemDefaultDevice();
            if (soft && ![device isKindOfClass:NSClassFromString(@"BroadcomV3D71Device") ?: [NSNull class]]) {
                printf("functions: FAILED: the device is %s and not ours\n", device.name.UTF8String);
                return 1;
            }
        } else {
            NSError *error = nil;
            Class class = [[NSBundle bundleWithPath:@(argv[1])] loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
            const uint32_t patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 7;
            const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                                   .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
            device = class != Nil ? [[class alloc] initWithInfo:&info] : nil;
            [(id)device _setAcceleratorService:nil];
            [(id)device initLimits];
            [(id)device initFeatureQueries];
            [(id)device initWorkarounds];
            setenv("V3DLISTS", [NSString stringWithFormat:@"%s/jobs", argv[2]].UTF8String, 1);
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:[@(argv[2]) stringByAppendingString:@"/functions.metallib"]] error:&error];
        NSString *names = [NSString stringWithContentsOfFile:[@(argv[2]) stringByAppendingString:@"/functions.txt"] encoding:NSUTF8StringEncoding error:NULL];
        if (library == nil || names == nil) {
            printf("functions: FAILED: no device, or not made: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        NSMutableDictionary<NSString *, NSString *> *links = [NSMutableDictionary dictionary];
        for (NSString *line in [[NSString stringWithContentsOfFile:[@(argv[2]) stringByAppendingString:@"/links.txt"] encoding:NSUTF8StringEncoding error:NULL]
                 componentsSeparatedByString:@"\n"]) {
            NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
            links[words[0]] = words.count > 1 ? words[1] : nil;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        // three of floats and three of whole numbers, the same for both GPUs
        NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray array];
        static const float plain[] = {0, 1, -1, 0.5f, -0.5f, 2, -2, 1.5f, -1.5f, 2.5f, -2.5f, 10, -10, 0.001f, -0.001f, 3};
        static const uint32_t ends[] = {0, 1, 0xffffffff, 0x7fffffff, 0x80000000, 0x80000001, 0xffff, 0x8000, 0x7fff, 0xff, 0x80, 0x7f, 2, 0xfffffffe, 0x10000, 0xff00ff00};
        for (int b = 0; b < 6; b++) {
            id<MTLBuffer> buffer = [device newBufferWithLength:kThreads * 16 options:MTLResourceStorageModeShared];
            for (uint32_t k = 0; k < 4 * kThreads; k++) {
                const uint32_t number = any();
                if (b < 3) {
                    ((float *)buffer.contents)[k] = k < 128 ? plain[number % 16] : (float)(int32_t)(number % 2000001) / 100000 - 10;
                } else {
                    ((uint32_t *)buffer.contents)[k] = k < 256 ? ends[number % 16] : k < 512 ? number % 256 : number;
                }
            }
            [buffers addObject:buffer];
        }
        NSArray *textures = texturesOf(device), *samplers = samplersOf(device);
        int job = 0, refused = 0;
        NSMutableArray<NSString *> *lines = [[names componentsSeparatedByString:@"\n"] mutableCopy];
        if (!system && getenv("OWN") != NULL) {
            NSSet<NSString *> *all = [NSSet setWithArray:library.functionNames];
            [lines removeAllObjects];
            for (NSString *line in [names componentsSeparatedByString:@"\n"]) {
                NSString *name = [line componentsSeparatedByString:@" "].firstObject;
                if ([all containsObject:[@"s_" stringByAppendingString:name]] || [all containsObject:[@"r_" stringByAppendingString:name]]) {
                    [lines addObjectsFromArray:@[name, [@"=" stringByAppendingString:name]]];
                }
            }
        }
        for (NSString *line in lines) {
            NSString *const listed = [line componentsSeparatedByString:@" "].firstObject;
            const BOOL other = [listed hasPrefix:@"="];
            NSString *const name = other ? [listed substringFromIndex:1] : listed;
            if (name.length == 0) {
                continue;
            }
            @autoreleasepool {
                // (r_: what this Mac's GPU does not do as asked, worked out by hand on it: tools/functions.py)
                id<MTLFunction> function = (other ? [library newFunctionWithName:[@"s_" stringByAppendingString:name]] : nil)
                    ?: (system || other ? [library newFunctionWithName:[@"r_" stringByAppendingString:name]] : nil)
                    ?: [library newFunctionWithName:[@"t_" stringByAppendingString:name]];
                MTLComputePipelineDescriptor *pipeline = [MTLComputePipelineDescriptor new];
                pipeline.computeFunction = function;
                if (links[name] != nil) {
                    pipeline.linkedFunctions = linkedFunctions(library, links[name]);
                }
                const BOOL fetches = !system && [name isEqualToString:@"fetched_past_the_end"]; // (what Apple's GPU has past an end nobody says)
                if (fetches) {
                    pipeline.stageInputDescriptor = attributesPastTheEnd();
                }
                const NSRange said = [name rangeOfString:@"_of[0-9]+$" options:NSRegularExpressionSearch];
                const NSUInteger together = said.location != NSNotFound ? (NSUInteger)[name substringFromIndex:said.location + 3].integerValue : 64;
                if (together > 256) {
                    pipeline.maxTotalThreadsPerThreadgroup = together; // (this GPU's pipelines have so many where it is asked for)
                }
                id<MTLComputePipelineState> state = function == nil ? nil
                    : links[name] == nil && !fetches && together <= 256              ? [device newComputePipelineStateWithFunction:function error:&error]
                                                                    : [device newComputePipelineStateWithDescriptor:pipeline options:MTLPipelineOptionNone reflection:NULL error:&error];
                if (state == nil) {
                    printf("refused %s: %s\n", listed.UTF8String, function != nil ? error.localizedDescription.UTF8String : "no such function");
                    refused++;
                    continue;
                }
                const NSUInteger threads = together > 256 ? 1024 / together * together : kThreads / together * together;
                id<MTLBuffer> out = [device newBufferWithLength:MAX(threads, (NSUInteger)kThreads) * 16 options:MTLResourceStorageModeShared];
                id<MTLBuffer> words = [device newBufferWithLength:MAX(threads, (NSUInteger)kThreads) * 4 options:MTLResourceStorageModeShared];
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                for (NSUInteger b = 0; b < 6; b++) {
                    [encoder setBuffer:buffers[b] offset:0 atIndex:b];
                }
                for (NSUInteger k = 0; k < textures.count && [name hasPrefix:@"tx_"]; k++) {
                    [encoder setTexture:textures[k] atIndex:k + (k >= 31)]; // (none is at 31)
                }
                if ([name hasPrefix:@"bx_"]) {
                    [encoder setTexture:compressedTexture(device, name) atIndex:0];
                }
                for (NSUInteger k = 0; k < samplers.count && [name hasPrefix:@"tx_"]; k++) {
                    [encoder setSamplerState:samplers[k] atIndex:k];
                }
                if ([name hasPrefix:@"tx_args_"]) {
                    NSMutableArray<id<MTLResource>> *used = [NSMutableArray array];
                    NSArray<id<MTLBuffer>> *arguments = argumentsOf(device, function, buffers, textures, samplers, used);
                    [encoder setBuffer:arguments[0] offset:256 atIndex:8];
                    [encoder setBuffer:arguments[1] offset:0 atIndex:9];
                    if ([name isEqualToString:@"tx_args_chosen_whole"]) {
                        // two that differ: the second has other textures and numbers in some of its places
                        id<MTLBuffer> second = [device newBufferWithLength:sizeof(struct Arguments) options:MTLResourceStorageModeShared];
                        struct Arguments *w = second.contents;
                        memcpy(w, arguments[1].contents, sizeof(*w));
                        w->k[0] = 40;
                        w->t = w->many[1];
                        w->many[0] = w->many[2];
                        w->samplers[1] = w->samplers[2];
                        [encoder setBuffer:arguments[1] offset:0 atIndex:10];
                        [encoder setBuffer:second offset:0 atIndex:11];
                    }
                    for (id<MTLResource> resource in [used arrayByAddingObjectsFromArray:[textures arrayByAddingObjectsFromArray:buffers]]) {
                        [encoder useResource:resource usage:MTLResourceUsageRead];
                    }
                }
                if ([name hasPrefix:@"tx_mixed_"]) {
                    // the structure MixedHere: three textures of two dimensions, one of three, and all the samplers
                    id<MTLBuffer> mixed = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
                    uint64_t *numbers = mixed.contents;
                    const NSUInteger named[] = {37, 20, 13, 34};
                    for (NSUInteger k = 0; k < 4; k++) {
                        numbers[k] = ((id<MTLTexture>)textures[named[k]]).gpuResourceID._impl;
                        [encoder useResource:textures[named[k]] usage:MTLResourceUsageRead];
                    }
                    for (NSUInteger k = 0; k < samplers.count; k++) {
                        numbers[4 + k] = ((id<MTLSamplerState>)samplers[k]).gpuResourceID._impl;
                    }
                    [encoder setBuffer:mixed offset:0 atIndex:8];
                }
                if ([name hasPrefix:@"tx_line_"]) {
                    setLines(device, encoder, buffers);
                }
                if ([name hasPrefix:@"tx_block_"]) {
                    setBlock(device, encoder, name);
                }
                if ([name hasPrefix:@"tx_place_"]) {
                    for (NSUInteger k = 0; k < 4; k++) {
                        [encoder setTexture:textures[19 + k] atIndex:60 + k];
                    }
                    [encoder setTexture:textures[21] atIndex:127];
                }
                if ([name isEqualToString:@"ln_waits"] || [name isEqualToString:@"outside_shared"]) {
                    [encoder setThreadgroupMemoryLength:64 * sizeof(uint32_t) atIndex:0];
                }
                if (fetches) {
                    setAttributesPastTheEnd(device, encoder);
                }
                [encoder setBuffer:out offset:0 atIndex:6];
                [encoder setBuffer:words offset:0 atIndex:7];
                if ([name isEqualToString:@"region_by_buffer"]) {
                    const MTLStageInRegionIndirectArguments region = {.stageInOrigin = {9, 8, 70007}, .stageInSize = {600, 5, 4}};
                    id<MTLBuffer> told = [device newBufferWithLength:64 options:MTLResourceStorageModeShared];
                    memcpy((uint8_t *)told.contents + 16, &region, sizeof(region));
                    [encoder setStageInRegionWithIndirectBuffer:told indirectBufferOffset:16];
                } else if ([name hasPrefix:@"region_"]) {
                    [encoder setStageInRegion:MTLRegionMake3D(3, 70001, 5, 70, 11, 70013)];
                }
                if ([name hasPrefix:@"fold_cut_"]) {
                    [encoder dispatchThreads:MTLSizeMake(threads - 37, 1, 1) threadsPerThreadgroup:MTLSizeMake(together, 1, 1)];
                } else {
                    [encoder dispatchThreadgroups:MTLSizeMake(threads / together, 1, 1) threadsPerThreadgroup:MTLSizeMake(together, 1, 1)];
                }
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                // without the kext every job ends with an error: what counts is whether the plug-in wrote one
                // (with V3DPART in the environment one dispatch is several jobs, of which the last has all the numbers)
                const int parts = system || getenv("V3DPART") == NULL ? 1 : MAX(kThreads / MAX(atoi(getenv("V3DPART")), 64), 1);
                NSString *file = [NSString stringWithFormat:@"%s/jobs/compute-%03d.txt", argv[2], job + parts - 1];
                if (system || soft ? commands.error != nil : ![NSFileManager.defaultManager fileExistsAtPath:file]) {
                    printf("refused %s: %s\n", listed.UTF8String, commands.error.localizedDescription.UTF8String);
                    refused++;
                } else if (system) {
                    [[NSData dataWithBytes:out.contents length:out.length] writeToFile:[NSString stringWithFormat:@"%s/reference/%@.raw", argv[2], name] atomically:YES];
                } else if (soft) {
                    [[NSData dataWithBytes:out.contents length:out.length] writeToFile:[NSString stringWithFormat:@"%s/whole/%@.raw", argv[2], name] atomically:YES];
                    printf("job 0 %s\n", listed.UTF8String);
                } else {
                    printf("job %d %s\n", job + parts - 1, listed.UTF8String);
                    job += parts;
                }
            }
        }
        return system && refused != 0;
    }
}
