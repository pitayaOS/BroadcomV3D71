// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Texture.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Pixels.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Rests.h"
#import "BroadcomV3D71Together.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71KnownDraws.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Tiling.h"
#import "BroadcomV3D71Unpacked.h"
#import <stdatomic.h>
#import <os/lock.h>
#import <sys/sysctl.h>
#import <unistd.h>

NSUInteger BroadcomV3D71BytesPerPixel(MTLPixelFormat format)
{
    switch (BroadcomV3D71WithAlpha(format)) {
    case MTLPixelFormatA8Unorm: case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatR8Snorm:
    case MTLPixelFormatR8Uint: case MTLPixelFormatR8Sint: case MTLPixelFormatStencil8:
        return 1;
    case MTLPixelFormatR16Unorm: case MTLPixelFormatR16Snorm: case MTLPixelFormatR16Uint: case MTLPixelFormatR16Sint:
    case MTLPixelFormatR16Float: case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Unorm_sRGB: case MTLPixelFormatRG8Snorm:
    case MTLPixelFormatRG8Uint: case MTLPixelFormatRG8Sint: case MTLPixelFormatB5G6R5Unorm: case MTLPixelFormatA1BGR5Unorm:
    case MTLPixelFormatABGR4Unorm: case MTLPixelFormatBGR5A1Unorm: case MTLPixelFormatDepth16Unorm:
        return 2;
    case MTLPixelFormatR32Uint: case MTLPixelFormatR32Sint: case MTLPixelFormatR32Float: case MTLPixelFormatRG16Unorm:
    case MTLPixelFormatRG16Snorm: case MTLPixelFormatRG16Uint: case MTLPixelFormatRG16Sint: case MTLPixelFormatRG16Float:
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatRGBA8Snorm: case MTLPixelFormatRGBA8Uint:
    case MTLPixelFormatRGBA8Sint: case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatRGB10A2Unorm:
    case MTLPixelFormatRGB10A2Uint: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float: case MTLPixelFormatBGR10A2Unorm:
    case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB: case MTLPixelFormatDepth32Float:
    case MTLPixelFormatDepth24Unorm_Stencil8: case MTLPixelFormatX24_Stencil8:
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved: // of the colour, which is what Metal calls a pixel here
        return 4;
    case MTLPixelFormatRG32Uint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA16Unorm:
    case MTLPixelFormatRGBA16Snorm: case MTLPixelFormatRGBA16Uint: case MTLPixelFormatRGBA16Sint: case MTLPixelFormatRGBA16Float:
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: case MTLPixelFormatDepth32Float_Stencil8:
    case MTLPixelFormatX32_Stencil8:
        return 8;
    case MTLPixelFormatRGBA32Uint: case MTLPixelFormatRGBA32Sint: case MTLPixelFormatRGBA32Float:
        return 16;
    default: {
        const struct BroadcomV3D71Video *video = BroadcomV3D71VideoOf(format);
        return video != NULL ? video->bytes : 0; // of the brightness
    }
    }
}

/// What of the kinds below is unpacked here (BroadcomV3D71Unpacked.h), behind those of compiler/unpack.c
enum { kPairs = 64, kPairsColourFirst, kTwoBits, kFourBits, kHighRange }; // the last three: PVRTC with so many bits a pixel, and ASTC

/// The compressed formats, and those that have one colour for two pixels. Those that the GPU's texture unit has not are unpacked when the copy for sampling is
/// made (`unpacked`: the bytes of a pixel then, and `kind`: which one it is to compiler/unpack.c or here).
static const struct Compressed {
    MTLPixelFormat format, sRGB; // 0: there is none
    uint8_t bytes, width, height, unpacked, kind;
} kCompressed[] = {
    {MTLPixelFormatBC1_RGBA, MTLPixelFormatBC1_RGBA_sRGB, 8, 4, 4, 0, 0},
    {MTLPixelFormatBC2_RGBA, MTLPixelFormatBC2_RGBA_sRGB, 16, 4, 4, 0, 0},
    {MTLPixelFormatBC3_RGBA, MTLPixelFormatBC3_RGBA_sRGB, 16, 4, 4, 0, 0},
    {MTLPixelFormatBC4_RUnorm, 0, 8, 4, 4, 1, V3DC_BC4},
    {MTLPixelFormatBC4_RSnorm, 0, 8, 4, 4, 1, V3DC_BC4_SIGNED},
    {MTLPixelFormatBC5_RGUnorm, 0, 16, 4, 4, 2, V3DC_BC5},
    {MTLPixelFormatBC5_RGSnorm, 0, 16, 4, 4, 2, V3DC_BC5_SIGNED},
    {MTLPixelFormatBC6H_RGBUfloat, 0, 16, 4, 4, 8, V3DC_BC6H},
    {MTLPixelFormatBC6H_RGBFloat, 0, 16, 4, 4, 8, V3DC_BC6H_SIGNED},
    {MTLPixelFormatBC7_RGBAUnorm, MTLPixelFormatBC7_RGBAUnorm_sRGB, 16, 4, 4, 4, V3DC_BC7},
    {MTLPixelFormatGBGR422, 0, 4, 2, 1, 4, kPairs},
    {MTLPixelFormatBGRG422, 0, 4, 2, 1, 4, kPairsColourFirst},
    {MTLPixelFormatEAC_R11Unorm, 0, 8, 4, 4, 0, 0},
    {MTLPixelFormatEAC_R11Snorm, 0, 8, 4, 4, 0, 0},
    {MTLPixelFormatEAC_RG11Unorm, 0, 16, 4, 4, 0, 0},
    {MTLPixelFormatEAC_RG11Snorm, 0, 16, 4, 4, 0, 0},
    {MTLPixelFormatEAC_RGBA8, MTLPixelFormatEAC_RGBA8_sRGB, 16, 4, 4, 0, 0},
    {MTLPixelFormatETC2_RGB8, MTLPixelFormatETC2_RGB8_sRGB, 8, 4, 4, 0, 0},
    {MTLPixelFormatETC2_RGB8A1, MTLPixelFormatETC2_RGB8A1_sRGB, 8, 4, 4, 0, 0},
    {MTLPixelFormatASTC_4x4_LDR, MTLPixelFormatASTC_4x4_sRGB, 16, 4, 4, 0, 0},
    {MTLPixelFormatASTC_5x4_LDR, MTLPixelFormatASTC_5x4_sRGB, 16, 5, 4, 0, 0},
    {MTLPixelFormatASTC_5x5_LDR, MTLPixelFormatASTC_5x5_sRGB, 16, 5, 5, 0, 0},
    {MTLPixelFormatASTC_6x5_LDR, MTLPixelFormatASTC_6x5_sRGB, 16, 6, 5, 0, 0},
    {MTLPixelFormatASTC_6x6_LDR, MTLPixelFormatASTC_6x6_sRGB, 16, 6, 6, 0, 0},
    {MTLPixelFormatASTC_8x5_LDR, MTLPixelFormatASTC_8x5_sRGB, 16, 8, 5, 0, 0},
    {MTLPixelFormatASTC_8x6_LDR, MTLPixelFormatASTC_8x6_sRGB, 16, 8, 6, 0, 0},
    {MTLPixelFormatASTC_8x8_LDR, MTLPixelFormatASTC_8x8_sRGB, 16, 8, 8, 0, 0},
    {MTLPixelFormatASTC_10x5_LDR, MTLPixelFormatASTC_10x5_sRGB, 16, 10, 5, 0, 0},
    {MTLPixelFormatASTC_10x6_LDR, MTLPixelFormatASTC_10x6_sRGB, 16, 10, 6, 0, 0},
    {MTLPixelFormatASTC_10x8_LDR, MTLPixelFormatASTC_10x8_sRGB, 16, 10, 8, 0, 0},
    {MTLPixelFormatASTC_10x10_LDR, MTLPixelFormatASTC_10x10_sRGB, 16, 10, 10, 0, 0},
    {MTLPixelFormatASTC_12x10_LDR, MTLPixelFormatASTC_12x10_sRGB, 16, 12, 10, 0, 0},
    {MTLPixelFormatASTC_12x12_LDR, MTLPixelFormatASTC_12x12_sRGB, 16, 12, 12, 0, 0},
    {(MTLPixelFormat)160, (MTLPixelFormat)161, 8, 8, 4, 4, kTwoBits}, // PVRTC without alpha; the headers call the eight names deprecated, so here are the numbers
    {(MTLPixelFormat)162, (MTLPixelFormat)163, 8, 4, 4, 4, kFourBits},
    {(MTLPixelFormat)164, (MTLPixelFormat)165, 8, 8, 4, 4, kTwoBits}, // and with it
    {(MTLPixelFormat)166, (MTLPixelFormat)167, 8, 4, 4, 4, kFourBits},
    {MTLPixelFormatASTC_4x4_HDR, 0, 16, 4, 4, 8, kHighRange},
    {MTLPixelFormatASTC_5x4_HDR, 0, 16, 5, 4, 8, kHighRange},
    {MTLPixelFormatASTC_5x5_HDR, 0, 16, 5, 5, 8, kHighRange},
    {MTLPixelFormatASTC_6x5_HDR, 0, 16, 6, 5, 8, kHighRange},
    {MTLPixelFormatASTC_6x6_HDR, 0, 16, 6, 6, 8, kHighRange},
    {MTLPixelFormatASTC_8x5_HDR, 0, 16, 8, 5, 8, kHighRange},
    {MTLPixelFormatASTC_8x6_HDR, 0, 16, 8, 6, 8, kHighRange},
    {MTLPixelFormatASTC_8x8_HDR, 0, 16, 8, 8, 8, kHighRange},
    {MTLPixelFormatASTC_10x5_HDR, 0, 16, 10, 5, 8, kHighRange},
    {MTLPixelFormatASTC_10x6_HDR, 0, 16, 10, 6, 8, kHighRange},
    {MTLPixelFormatASTC_10x8_HDR, 0, 16, 10, 8, 8, kHighRange},
    {MTLPixelFormatASTC_10x10_HDR, 0, 16, 10, 10, 8, kHighRange},
    {MTLPixelFormatASTC_12x10_HDR, 0, 16, 12, 10, 8, kHighRange},
    {MTLPixelFormatASTC_12x12_HDR, 0, 16, 12, 12, 8, kHighRange},
};

static BOOL isPairs(const struct Compressed *c)
{
    return c != NULL && c->width == 2;
}

/// PVRTC, whose blocks are not in rows in memory. To the rest of this file a level of it is one row of blocks, which is copied whole: Metal has it so, too
static BOOL isInTurns(const struct Compressed *c)
{
    return c != NULL && (c->kind == kTwoBits || c->kind == kFourBits);
}

static const struct Compressed *compressed(MTLPixelFormat format)
{
    for (size_t i = 0; i < sizeof(kCompressed) / sizeof(kCompressed[0]) && format >= MTLPixelFormatBC1_RGBA; i++) {
        if (kCompressed[i].format == format || kCompressed[i].sRGB == format) {
            return &kCompressed[i];
        }
    }
    return NULL;
}

struct BroadcomV3D71Block BroadcomV3D71BlockOf(MTLPixelFormat format)
{
    const struct Compressed *c = compressed(format);
    return c != NULL ? (struct BroadcomV3D71Block){c->bytes, c->width, c->height}
        : (struct BroadcomV3D71Block){(uint32_t)BroadcomV3D71BytesPerPixel(format), 1, 1};
}

/// Where the pixels of a texture are. A view of a texture has its parent's, and counts its levels and slices from its own first.
struct Layout {
    MTLPixelFormat format; // the texture's that has the memory: a view keeps its parent's layout
    NSUInteger pixelBytes, width, height, depth, levels, slices, samples;
    NSUInteger blockWidth, blockHeight; // of a compressed format, whose blocks take the place of pixels in memory (`pixelBytes`); or 1
    BOOL inTurns; // PVRTC: see isInTurns()
    NSUInteger rowBytes; // of the first level; the others have no more than the pixels need
    NSUInteger alphaAt, alphaRow; // of a surface with the alpha apart, or the colours of video: where that is after the colour, and its lines. 0: directly after it, without gaps
};

static NSUInteger sampledBytes(NSUInteger width, NSUInteger height, NSUInteger pixelBytes, uint32_t *blockRows);

/// A stencil is kept in the GPU's own order of blocks: stored line after line it stops the GPU of a Pi.
/// Stencil8 is that alone; a depth of 32-bit floats with a stencil has the depth line after line, and the stencil's
/// blocks after it, at a multiple of 4 KiB.
static BOOL hasStencilBlocks(const struct Layout *l)
{
    return l->format == MTLPixelFormatStencil8 || l->format == MTLPixelFormatDepth32Float_Stencil8 || l->format == MTLPixelFormatX32_Stencil8;
}

/// A colour with its alpha in a picture of its own, which comes after it in each slice of a level
static BOOL hasAlphaApart(const struct Layout *l)
{
    return BroadcomV3D71HasPlanes(l->format);
}

/// One whose copy for the texture unit has 16-bit floats that the CPU makes of its pixels, and that has a second one for views with sRGB's curve where the
/// texture has none, or the other way round
static BOOL isExtended(const struct Layout *l)
{
    return BroadcomV3D71IsExtended(l->format);
}

/// Video in two planes of a surface, which the CPU puts together for the texture unit. Nothing writes into it through a texture, and Metal has no texture of it
/// without a surface. NULL: it is none.
static const struct BroadcomV3D71Video *videoIn(const struct Layout *l)
{
    return BroadcomV3D71VideoOf(l->format);
}

/// The bytes of the depth part of a pixel, and of the whole pixel for any other format
static NSUInteger partBytes(const struct Layout *l)
{
    return l->format == MTLPixelFormatStencil8 ? 1 : hasStencilBlocks(l) ? 4 : l->pixelBytes;
}

static NSUInteger align64(NSUInteger bytes)
{
    return (bytes + 63) / 64 * 64;
}

static NSUInteger align4096(NSUInteger bytes)
{
    return (bytes + 4095) / 4096 * 4096;
}

/// PVRTC's rows and columns of blocks: two of each at least, which Metal's memory has, though a smaller level is made of fewer
static NSUInteger turnsAcross(const struct Layout *l, NSUInteger level)
{
    return MAX((l->width >> level) / l->blockWidth, (NSUInteger)2);
}

static NSUInteger turnsDown(const struct Layout *l, NSUInteger level)
{
    return MAX((l->height >> level) / l->blockHeight, (NSUInteger)2);
}

/// How many pixels, or blocks of them, a level has in a line, and how many lines of them
static NSUInteger acrossLevel(const struct Layout *l, NSUInteger level)
{
    if (l->inTurns) {
        return turnsAcross(l, level) * turnsDown(l, level);
    }
    return (MAX(l->width >> level, (NSUInteger)1) + l->blockWidth - 1) / l->blockWidth;
}

static NSUInteger downLevel(const struct Layout *l, NSUInteger level)
{
    if (l->inTurns) {
        return 1;
    }
    return (MAX(l->height >> level, (NSUInteger)1) + l->blockHeight - 1) / l->blockHeight;
}

/// A region of a level in the pixels, or the blocks of them, that memory has
static MTLRegion inBlocks(const struct Layout *l, MTLRegion r, NSUInteger level)
{
    if (l->inTurns) {
        return MTLRegionMake2D(0, 0, acrossLevel(l, level), 1); // (-hasRegion: has seen that it is all of the level)
    }
    const NSUInteger w = l->blockWidth, h = l->blockHeight;
    return MTLRegionMake3D(r.origin.x / w, r.origin.y / h, r.origin.z, (r.origin.x + r.size.width + w - 1) / w - r.origin.x / w,
                           (r.origin.y + r.size.height + h - 1) / h - r.origin.y / h, r.size.depth);
}

static NSUInteger leastRowBytes(const struct Layout *l, NSUInteger width)
{
    return hasStencilBlocks(l) ? align64(width * partBytes(l)) : width * l->pixelBytes * l->samples;
}

static NSUInteger rowBytes(const struct Layout *l, NSUInteger level)
{
    return level == 0 ? l->rowBytes : leastRowBytes(l, acrossLevel(l, level));
}

static NSUInteger alphaRowBytes(const struct Layout *l, NSUInteger level)
{
    return level == 0 && l->alphaRow != 0 ? l->alphaRow : acrossLevel(l, level);
}

/// One slice of a level, and where its stencil's blocks or its alpha start in it (0: it has neither)
static NSUInteger sliceBytesAndStencil(const struct Layout *l, NSUInteger level, NSUInteger *stencilAt)
{
    const NSUInteger width = MAX(l->width >> level, (NSUInteger)1), height = MAX(l->height >> level, (NSUInteger)1);
    uint32_t rows;
    *stencilAt = 0;
    if (l->samples > 1) {
        // the GPU's pictures of four samples in blocks, 2 x 2 pixels of each for each pixel
        const NSUInteger first = sampledBytes(2 * width, 2 * height, partBytes(l), &rows);
        if (l->format == MTLPixelFormatDepth32Float_Stencil8 || l->format == MTLPixelFormatX32_Stencil8) {
            *stencilAt = align4096(first);
            return *stencilAt + sampledBytes(2 * width, 2 * height, 1, &rows);
        }
        return first;
    }
    if (l->format == MTLPixelFormatStencil8) {
        return sampledBytes(width, height, 1, &rows);
    }
    const NSUInteger lines = rowBytes(l, level) * downLevel(l, level) * MAX(l->depth >> level, (NSUInteger)1);
    if (hasStencilBlocks(l)) {
        *stencilAt = align4096(lines);
        return *stencilAt + sampledBytes(width, height, 1, &rows);
    }
    if (hasAlphaApart(l)) {
        *stencilAt = l->alphaAt != 0 ? l->alphaAt : align64(lines);
        return *stencilAt + alphaRowBytes(l, level) * height;
    }
    if (videoIn(l) != NULL && l->alphaAt != 0) {
        return l->alphaAt + l->alphaRow * ((height + videoIn(l)->down - 1u) / videoIn(l)->down);
    }
    return lines;
}

/// The bytes of one slice of a level: its lines, for each step of its depth
static NSUInteger sliceBytes(const struct Layout *l, NSUInteger level)
{
    NSUInteger stencilAt;
    return sliceBytesAndStencil(l, level, &stencilAt);
}

/// Where a level starts: after all slices of the levels before it. With `level` = levels, the bytes of all. Each level of a 3D texture has room for as
/// many planes as the first: so a 2D array of as many slices over the same memory of a heap has the same planes at the same places, as on Apple's GPUs.
/// MoltenVK draws into 3D textures through such an array.
static NSUInteger levelOffset(const struct Layout *l, NSUInteger level)
{
    NSUInteger offset = 0;
    for (NSUInteger i = 0; i < level; i++) {
        offset += sliceBytes(l, i) / MAX(l->depth >> i, (NSUInteger)1) * l->depth * l->slices;
    }
    return offset;
}

/// Formats that have a place in memory and nothing else: the GPU draws into none of them, and samples none
static BOOL onlyCopied(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatDepth24Unorm_Stencil8: case MTLPixelFormatX24_Stencil8:
        return YES;
    default:
        return NO;
    }
}

NSUInteger BroadcomV3D71MostPixelsOfFour(void)
{
    static NSUInteger most;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *text = getenv("V3DWIDEFOUR");
        most = text != NULL && atoi(text) != 0 ? kBroadcomV3D71MostPixels : 4096;
    });
    return most;
}

/// How many pixels a texture that is of use to the GPU has across and down
static NSUInteger mostPixels(MTLTextureType type, NSUInteger samples, BOOL drawn)
{
    const BOOL flat = type == MTLTextureType1D || type == MTLTextureType1DArray || type == MTLTextureType2D || type == MTLTextureType2DArray;
    // V3D 7.1.10 samples and writes up to 16384, which is 0 in its record (tools/scenes.m "wide"). V3DWIDE=0: as if it could not
    static BOOL larger;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *text = getenv("V3DWIDE");
        larger = text == NULL || atoi(text) != 0;
    });
    return samples > 1 ? BroadcomV3D71MostPixelsOfFour() : flat && !drawn && larger ? kBroadcomV3D71MostSampledPixels : kBroadcomV3D71MostPixels;
}

/// Whether a pass may draw into it, as far as its program says
static BOOL isDrawnInto(MTLTextureDescriptor *d)
{
    return d.usage == MTLTextureUsageUnknown || (d.usage & MTLTextureUsageRenderTarget) != 0;
}

static BOOL layoutFor(MTLTextureDescriptor *d, NSUInteger firstRowBytes, struct Layout *l)
{
    const MTLTextureType type = d.textureType;
    const BOOL cube = type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
    const struct BroadcomV3D71Block block = BroadcomV3D71BlockOf(d.pixelFormat);
    *l = (struct Layout){
        .format = d.pixelFormat, .pixelBytes = block.bytes, .blockWidth = block.width, .blockHeight = block.height, .width = d.width, .height = d.height, .depth = type == MTLTextureType3D ? d.depth : 1,
        .inTurns = isInTurns(compressed(d.pixelFormat)),
        .levels = d.mipmapLevelCount, .slices = (cube ? 6 : 1) * MAX(d.arrayLength, (NSUInteger)1), .samples = d.sampleCount == 2 ? 4 : MAX(d.sampleCount, (NSUInteger)1), /* two are four to the GPU */
    };
    if (d.placementSparsePageSize != 0) {
        return NO; // one that gets its memory page by page, later: made whole, a program would take it for that and map pages into it
    }
    if (type == MTLTextureTypeTextureBuffer) {
        // a line of a buffer's elements, which the GPU reads and writes where they are. Its record of them has 28 bits for how many there are
        l->rowBytes = firstRowBytes != 0 ? firstRowBytes : leastRowBytes(l, l->width);
        return l->pixelBytes != 0 && l->width != 0 && l->width < 1u << 28 && l->height == 1 && l->depth == 1 && l->levels == 1 && l->slices == 1 && l->samples == 1
            && !hasStencilBlocks(l) && !hasAlphaApart(l) && videoIn(l) == NULL && l->blockWidth == 1 && l->rowBytes >= leastRowBytes(l, l->width);
    }
    if ((hasAlphaApart(l) && (l->samples != 1 || type == MTLTextureType3D))
        // PVRTC is square, and each side a power of two; and it is nobody's lines
        || (l->inTurns && (l->width != l->height || (l->width & (l->width - 1)) != 0 || firstRowBytes != 0 || (type != MTLTextureType2D && type != MTLTextureType2DArray && !cube)))
        || (isPairs(compressed(l->format)) && (type != MTLTextureType2D || l->levels != 1 || l->width % 2 != 0))
        || (videoIn(l) != NULL && (type != MTLTextureType2D || l->levels != 1 || l->samples != 1 || firstRowBytes == 0))) {
        return NO; // as Metal has it
    }
    // 16384 is the limit of the Mac's feature sets and of V3D's texture unit, and keeps the sums below from overflowing
    if (l->pixelBytes == 0 || l->width == 0 || l->height == 0 || l->depth == 0 || l->levels == 0 || l->levels > 15 || l->width > 16384
        || l->height > 16384 || l->depth > 2048 || l->slices > 2048 * 6 || (l->samples != 1 && l->samples != 4)
        || ((block.width > 1 || videoIn(l) != NULL) && (l->samples > 1 || (d.usage & MTLTextureUsageRenderTarget) != 0))
        || (l->samples > 1 && (l->levels != 1 || l->depth != 1 || firstRowBytes != 0))) {
        return NO;
    }
    // A texture that is of no use to the GPU is none for a program, which finds out here and not from its first command buffer. macOS's
    // frameworks and WindowServer have it, as they copy into some and out of them, and what they do without is not known.
    const NSUInteger most = mostPixels(type, l->samples, isDrawnInto(d));
    if ((l->width > most || l->height > most || onlyCopied(d.pixelFormat)) && BroadcomV3D71TellsCaller()) {
        return NO;
    }
    const NSUInteger least = leastRowBytes(l, acrossLevel(l, 0));
    l->rowBytes = firstRowBytes != 0 ? firstRowBytes : least;
    // however long the lines are: a tile that Core Animation cuts out of a wide picture has the whole picture's
    return l->rowBytes >= least && (l->rowBytes <= 16384 * 16 * 4 || l->inTurns);
}

/// The bytes of one of our resources; NO for anything else
static BOOL bytesOf(id<MTLResource> resource, BroadcomV3D71Memory *__strong *memory, NSUInteger *offset, NSUInteger *length)
{
    if ([resource isKindOfClass:[BroadcomV3D71Buffer class]]) {
        BroadcomV3D71Buffer *buffer = (BroadcomV3D71Buffer *)resource;
        *memory = buffer.memory;
        *offset = buffer.memoryOffset;
        *length = buffer.length;
        return YES;
    }
    if ([resource isKindOfClass:[BroadcomV3D71Texture class]]) {
        BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)resource;
        *memory = texture.memory;
        *offset = texture.memoryOffset;
        *length = texture.memoryLength;
        return YES;
    }
    return NO;
}

BOOL BroadcomV3D71Overlap(id<MTLResource> one, id<MTLResource> other)
{
    BroadcomV3D71Memory *a = nil, *b = nil;
    NSUInteger aOffset = 0, aLength = 0, bOffset = 0, bLength = 0;
    if (!bytesOf(one, &a, &aOffset, &aLength) || !bytesOf(other, &b, &bOffset, &bLength)) {
        return NO;
    }
    if (a != b && a.programs && b.programs) { // the program's memory may be held twice: as a surface's and as a buffer's, or by two textures over one surface that was made for other programs
        aOffset += (uintptr_t)a.contents;
        bOffset += (uintptr_t)b.contents;
        a = b;
    }
    return a == b && aOffset < bOffset + bLength && bOffset < aOffset + aLength;
}

static BOOL isDepthOrStencil(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatDepth16Unorm: case MTLPixelFormatDepth32Float: case MTLPixelFormatStencil8: case MTLPixelFormatDepth24Unorm_Stencil8:
    case MTLPixelFormatDepth32Float_Stencil8: case MTLPixelFormatX32_Stencil8: case MTLPixelFormatX24_Stencil8:
        return YES;
    default:
        return NO;
    }
}

@implementation BroadcomV3D71Texture {
    BroadcomV3D71Device *_device;
    MTLTextureDescriptor *_descriptor; // what this object says it is
    struct Layout _layout;             // of the memory
    NSUInteger _firstLevel, _firstSlice;
    BroadcomV3D71Texture *_parent;
    BroadcomV3D71Buffer *_buffer;
    BroadcomV3D71Heap *_heap;
    NSUInteger _parentLevel, _parentSlice;
    IOSurfaceRef _surface;
    NSUInteger _plane;
    int _responsible;
    BOOL _aliasable;
    BOOL _shared;                      // `_surface` has no picture of its own: it is this texture's memory, which other programs may have too
    uint64_t _identifier;
    BroadcomV3D71Copy *_copy;          // for sampling: of the texture that has the memory, not of a view
    BroadcomV3D71Copy *_stencils;      // of a depth with a stencil: `_copy` has the depths, and this what X32_Stencil8 views sample. Of a colour with
                                       // its alpha apart: what views sample that have sRGB's curve where the texture has not, or the other way round
    uint32_t _number;                  // in argument buffers; 0: nobody asked for it yet
    // What -sampled: said last, as long as the copy has the memory with this number. With the copy's lock
    _Atomic(const void *) _sampledCopy; // which the texture that has the memory keeps as long as this one is there
    uint64_t _sampledNumber;
    struct BroadcomV3D71Sampled _sampledAs;
    _Atomic MTLPurgeableState _purgeable;
    _Atomic uint8_t _ofDisplay;        // 0: nobody asked, 1: no, 2: yes
}

+ (void)load
{
    // The third has nothing in it: Metal's checks for developers (MTL_DEBUG_LAYER=1) end a program that draws into a texture without it
    static const char *const names[] = {"MTLTextureSPI", "MTLResourceSPI", "MTLTextureImplementation"};
    BroadcomV3D71AddProtocols(self, names, 3);
    BroadcomV3D71AnswerMissing(self);
}

enum { kSharedPlane = 1000 }; // for the copies' names

+ (NSUInteger)bytesForDescriptor:(MTLTextureDescriptor *)descriptor bytesPerRow:(NSUInteger)bytesPerRow
{
    struct Layout layout;
    return layoutFor(descriptor, bytesPerRow, &layout) ? levelOffset(&layout, layout.levels) : 0;
}

+ (NSString *)whyNot:(MTLTextureDescriptor *)descriptor
{
    if (descriptor.placementSparsePageSize != 0) {
        return @": it asks for sparse pages, and this GPU's textures have all of their memory";
    }
    const NSUInteger larger = MAX(descriptor.width, descriptor.height);
    if (descriptor.sampleCount > 1 && larger > BroadcomV3D71MostPixelsOfFour() && larger <= kBroadcomV3D71MostPixels) {
        return @": with several samples a pixel it has 4096 pixels a side at most, as more is untried on a V3D (V3DWIDEFOUR=1 allows 7680)";
    }
    if (larger > kBroadcomV3D71MostPixels && larger <= mostPixels(descriptor.textureType, descriptor.sampleCount, NO)) {
        return isDrawnInto(descriptor) ? @": the GPU draws into 7680 pixels a side at most, and a larger texture is only for functions, by its usage" : @"";
    }
    return @"";
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor memory:(BroadcomV3D71Memory *)memory
                        offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow limit:(NSUInteger)limit
{
    return [self initWithDevice:device descriptor:descriptor memory:memory offset:offset bytesPerRow:bytesPerRow limit:limit alphaAt:0 bytesPerRow:0];
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor memory:(BroadcomV3D71Memory *)memory
                        offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow limit:(NSUInteger)limit alphaAt:(NSUInteger)alphaAt
                   bytesPerRow:(NSUInteger)alphaRow
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    static _Atomic uint64_t textures;
    _identifier = atomic_fetch_add_explicit(&textures, 1, memory_order_relaxed) + 1;
    _device = device;
    _copy = [BroadcomV3D71Copy new];
    _descriptor = [descriptor copy];
    if (!layoutFor(_descriptor, bytesPerRow, &_layout) || ((hasAlphaApart(&_layout) || videoIn(&_layout) != NULL) && bytesPerRow != 0 && alphaRow == 0)) { // lines of a buffer have no second plane
        [device say:[NSString stringWithFormat:@"no texture of format %lu, type %lu, %lux%lux%lu, %lu levels, %lu samples, lines of %lu bytes%@",
                     (unsigned long)descriptor.pixelFormat, (unsigned long)descriptor.textureType, (unsigned long)descriptor.width,
                     (unsigned long)descriptor.height, (unsigned long)descriptor.depth, (unsigned long)descriptor.mipmapLevelCount,
                     (unsigned long)descriptor.sampleCount, (unsigned long)bytesPerRow, [BroadcomV3D71Texture whyNot:descriptor]]];
        return nil;
    }
    _layout.alphaAt = alphaAt;
    _layout.alphaRow = alphaRow;
    _memoryLength = levelOffset(&_layout, _layout.levels);
    if ((hasStencilBlocks(&_layout) && _layout.format != MTLPixelFormatStencil8) || isExtended(&_layout)) {
        _stencils = [BroadcomV3D71Copy new];
    }
    if (memory == nil && descriptor.storageMode == MTLStorageModeMemoryless) {
        _memoryless = YES;
        return self;
    }
    if (memory == nil) {
        memory = [self rowsAreForNobody] ? [BroadcomV3D71Memory memoryForProgramLaterWithLength:_memoryLength device:device]
                                         : [BroadcomV3D71Memory memoryForProgramWithLength:_memoryLength written:0 device:device];
        offset = 0;
        limit = memory.length;
    }
    if (memory == nil || _memoryLength > limit) {
        return nil;
    }
    _memory = memory;
    _memory.hasPicture = YES;
    _memoryOffset = offset;
    return self;
}

static dispatch_block_t laterRows(BroadcomV3D71Texture *root);

/// The bytes of a surface's plane, for a texture whose lines have `line` bytes; 0: it ends before its last line does. The last line may be shorter than the others,
/// which have some bytes behind their pixels: Core Image has its noise in a surface of 1040 bytes a line, of which the last has 1032.
static NSUInteger planeBytes(IOSurfaceRef surface, size_t plane, NSUInteger line)
{
    const NSUInteger stride = IOSurfaceGetBytesPerRowOfPlane(surface, plane), lines = IOSurfaceGetHeightOfPlane(surface, plane), all = IOSurfaceGetAllocSize(surface);
    const NSUInteger at = (NSUInteger)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, plane) - (uint8_t *)IOSurfaceGetBaseAddress(surface));
    const NSUInteger element = MAX(IOSurfaceGetElementWidthOfPlane(surface, plane), (size_t)1);
    const NSUInteger own = MIN((IOSurfaceGetWidthOfPlane(surface, plane) + element - 1) / element * IOSurfaceGetBytesPerElementOfPlane(surface, plane), stride);
    return lines == 0 || at > all || stride * (lines - 1) + MAX(own, line) > all - at ? 0 : MIN(stride * lines, all - at);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor surface:(IOSurfaceRef)surface
                         plane:(NSUInteger)plane
{
    if (surface == NULL || plane >= MAX(IOSurfaceGetPlaneCount(surface), (size_t)1)) {
        return nil;
    }
    void *bytes = IOSurfaceGetBaseAddressOfPlane(surface, plane);
    const NSUInteger stride = IOSurfaceGetBytesPerRowOfPlane(surface, plane);
    if (descriptor.height > IOSurfaceGetHeightOfPlane(surface, plane)
        || descriptor.mipmapLevelCount != 1 || descriptor.arrayLength > 1 || descriptor.textureType != MTLTextureType2D) {
        [device say:[NSString stringWithFormat:@"no texture of a surface of %zux%zu as %lux%lu, type %lu, %lu levels",
                     IOSurfaceGetWidthOfPlane(surface, plane), IOSurfaceGetHeightOfPlane(surface, plane), (unsigned long)descriptor.width,
                     (unsigned long)descriptor.height, (unsigned long)descriptor.textureType, (unsigned long)descriptor.mipmapLevelCount]];
        return nil;
    }
    // The lines of the surface are taken for lines of the texture's pixels, whatever the surface's own have: this is all that Metal asks, as on a
    // Mac. Video of the kinds '2vuy' and 'yuvs' has two pixels in four bytes, which a program takes for pixels of two bytes or for half as many of
    // four; and macOS's login window takes a window's four pixels for one of 16 bytes.
    const BOOL pairs = isPairs(compressed(descriptor.pixelFormat));
    const NSUInteger pixel = pairs ? 2 : BroadcomV3D71BytesPerPixel(descriptor.pixelFormat); // 0: a compressed format
    NSUInteger length = planeBytes(surface, plane, descriptor.width * pixel);
    // a surface whose lines are not in memory as they are: Apple's GPUs compress some, and a texture of one would reach past its end
    if (pixel == 0 || descriptor.width > stride / pixel || isDepthOrStencil(descriptor.pixelFormat)
        || IOSurfaceGetElementHeightOfPlane(surface, plane) > 1 || length == 0) {
        const uint32_t kind = CFSwapInt32HostToBig(IOSurfaceGetPixelFormat(surface));
        [device say:[NSString stringWithFormat:@"no texture of format %lu, %lu wide, of a surface of kind '%.4s', plane %lu: %zu bytes for %zu x %zu pixels, "
                                               @"%lu bytes a line, %zu in all", (unsigned long)descriptor.pixelFormat, (unsigned long)descriptor.width, (const char *)&kind,
                     (unsigned long)plane, IOSurfaceGetBytesPerElementOfPlane(surface, plane), IOSurfaceGetElementWidthOfPlane(surface, plane),
                     IOSurfaceGetElementHeightOfPlane(surface, plane), (unsigned long)stride, IOSurfaceGetAllocSize(surface)]];
        return nil;
    }
    NSUInteger alphaAt = 0, alphaRow = 0;
    if (BroadcomV3D71HasPlanes(descriptor.pixelFormat)) {
        // The alpha is the surface's second plane, a byte a pixel
        const size_t planes = IOSurfaceGetPlaneCount(surface);
        uint8_t *alpha = planes > 1 ? IOSurfaceGetBaseAddressOfPlane(surface, 1) : NULL;
        alphaRow = planes > 1 ? IOSurfaceGetBytesPerRowOfPlane(surface, 1) : 0;
        const NSUInteger down = planes > 1 ? IOSurfaceGetHeightOfPlane(surface, 1) : 0;
        if (plane != 0 || planes < 2 || alpha < (uint8_t *)bytes + length || alphaRow < descriptor.width || down < descriptor.height
            || IOSurfaceGetBytesPerElementOfPlane(surface, 1) != 1 || planeBytes(surface, 1, descriptor.width) == 0) {
            const uint32_t kind = CFSwapInt32HostToBig(IOSurfaceGetPixelFormat(surface));
            [device say:[NSString stringWithFormat:@"no texture of format %lu of plane %lu of a surface of kind '%.4s', %zu planes: its alpha is not in the second of them",
                         (unsigned long)descriptor.pixelFormat, (unsigned long)plane, (const char *)&kind, planes]];
            return nil;
        }
        alphaAt = (NSUInteger)(alpha - (uint8_t *)bytes);
        length = alphaAt + planeBytes(surface, 1, descriptor.width);
    }
    const struct BroadcomV3D71Video *video = BroadcomV3D71VideoOf(descriptor.pixelFormat);
    if (video != NULL) {
        // The colours are the surface's second plane, a pair of numbers each for some pixels
        const size_t planes = IOSurfaceGetPlaneCount(surface);
        uint8_t *colours = planes > 1 ? IOSurfaceGetBaseAddressOfPlane(surface, 1) : NULL;
        alphaRow = planes > 1 ? IOSurfaceGetBytesPerRowOfPlane(surface, 1) : 0;
        const NSUInteger line = (descriptor.width + video->across - 1) / video->across * 2 * video->bytes, lines = (descriptor.height + video->down - 1) / video->down;
        if (plane != 0 || planes < 2 || colours < (uint8_t *)bytes + length || alphaRow < line || IOSurfaceGetHeightOfPlane(surface, 1) < lines
            || IOSurfaceGetElementHeightOfPlane(surface, 1) > 1 || planeBytes(surface, 1, line) == 0) {
            const uint32_t kind = CFSwapInt32HostToBig(IOSurfaceGetPixelFormat(surface));
            [device say:[NSString stringWithFormat:@"no texture of format %lu of plane %lu of a surface of kind '%.4s', %zu planes: its colours are not in the second of them",
                         (unsigned long)descriptor.pixelFormat, (unsigned long)plane, (const char *)&kind, planes]];
            return nil;
        }
        alphaAt = (NSUInteger)(colours - (uint8_t *)bytes);
        length = alphaAt + planeBytes(surface, 1, line);
    }
    // The surface stays as long as its memory is held. It counts as in use only while a command buffer works with it
    // (BroadcomV3D71CommandBuffer): programs look for one that is not in use for their next frame, among surfaces that have
    // textures all the time. WindowServer's display streams (screen sharing, screen recordings) give no frame while a texture
    // alone keeps its surface in use.
    BroadcomV3D71Memory *memory = [device.surfaces memoryOfSurface:surface bytes:bytes length:length device:device];
    if (memory == nil) {
        return nil;
    }
    // (the limit counts whole lines, and the last may be short, as looked at above)
    self = [self initWithDevice:device descriptor:descriptor memory:memory offset:0 bytesPerRow:stride limit:length + MAX(stride, alphaRow) alphaAt:alphaAt bytesPerRow:alphaRow];
    if (self == nil) {
        [device.surfaces leave:memory];
    } else {
        _memoryLength = MIN(_memoryLength, length);
        _surface = surface;
        _plane = plane;
        // (a copy with other pixels in it is no other texture's of the same plane: it has the format in the place of a pixel's bytes)
        const BOOL extended = isExtended(&_layout), other = extended || pairs || video != NULL;
        _copy = [device.copies copyOfSurface:surface plane:plane width:_layout.width height:_layout.height pixelBytes:other ? _layout.format : _layout.pixelBytes];
        if (extended) {
            _stencils = [device.copies copyOfSurface:surface plane:plane width:_layout.width height:_layout.height
                                          pixelBytes:_layout.format ^ 1];
        }
    }
    return self;
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor shared:(IOSurfaceRef)surface
{
    BroadcomV3D71Memory *memory = nil;
    if (surface != NULL) {
        CFRetain(surface);
        memory = [BroadcomV3D71Memory memoryForLaterWithBytes:IOSurfaceGetBaseAddress(surface) length:IOSurfaceGetAllocSize(surface) device:device done:^{
            CFRelease(surface);
        }];
        if (memory == nil) {
            CFRelease(surface);
            return nil;
        }
        memory.uncached = BroadcomV3D71SurfaceIsUncached(surface);
    }
    // (without a surface only for what the log then says of the descriptor)
    self = [self initWithDevice:device descriptor:descriptor memory:memory offset:0 bytesPerRow:0 limit:memory.length];
    if (self == nil || surface == NULL) {
        return nil;
    }
    _surface = surface;
    _shared = YES;
    // The program may open a handle of its own: both have one copy. (No other texture of a surface is of this plane.)
    _copy = [device.copies copyOfSurface:surface plane:kSharedPlane width:_layout.width height:_layout.height pixelBytes:_layout.pixelBytes];
    if (_stencils != nil) {
        _stencils = [device.copies copyOfSurface:surface plane:kSharedPlane + 1 width:_layout.width height:_layout.height pixelBytes:_layout.pixelBytes];
    }
    return self;
}

- (void)dealloc
{
    [_device.numbers takeBack:_number];
    if (_surface != NULL && _parent == nil) {
        [_device.surfaces leave:_memory];
        [_device.copies leave:_copy];
        if (_stencils != nil) {
            [_device.copies leave:_stencils];
        }
    } else if (_heap != nil && _parent == nil) {
        [_heap leave:_copy owing:atomic_load(&_copy->_owes) && atomic_load(&_copy->_beside) ? laterRows(self) : nil];
        if (_stencils != nil) {
            [_heap leave:_stencils owing:nil];
        }
    }
    if (_parent == nil && _buffer == nil && !_aliasable) { // or the place was given back already, and may be another's by now
        [_heap giveBack:_memoryOffset];
    }
}

#pragma mark What the GPU samples

// The GPU samples from memory in its own order ("UIF"), as Mesa's v3d_tiling.c describes it: pixels in pieces of 64 bytes
// ("utiles", 4 x 4 pixels of 4 bytes) line after line, four of them in a block (upper left, upper right, lower left, lower
// right), the blocks in columns four wide, the columns from the left to the right. The texture's record says that its first
// level is in this order whatever its size, and has nothing between the columns ("pad") and no "XOR", which Mesa adds for speed.

static uint32_t utileWidth(NSUInteger pixelBytes)
{
    return pixelBytes <= 2 ? 8 : pixelBytes <= 8 ? 4 : 2;
}

static uint32_t utileHeight(NSUInteger pixelBytes)
{
    return pixelBytes == 1 ? 8 : pixelBytes <= 4 ? 4 : 2;
}

/// The bytes of a copy of a picture of that size, and its height in blocks
static NSUInteger sampledBytes(NSUInteger width, NSUInteger height, NSUInteger pixelBytes, uint32_t *blockRows)
{
    const uint32_t blockWidth = 2 * utileWidth(pixelBytes), blockHeight = 2 * utileHeight(pixelBytes);
    const NSUInteger columns = (width + 4 * blockWidth - 1) / (4 * blockWidth), rows = (height + blockHeight - 1) / blockHeight;
    *blockRows = (uint32_t)rows;
    return columns * 4 * rows * 256;
}


/// How the texture unit reads a format, as Mesa's table of formats for V3D 7.1 (v3dx_format_table.c): its TEXTURE_DATA_FORMAT_,
/// the swizzle to what a function gets, whether it gives back 32 bits a channel, and whether it filters
struct Sampling {
    MTLPixelFormat format;
    uint8_t type;
    uint8_t swizzle[4];
    BOOL sRGB, wide, filters;
};

enum { kZero, kOne, kRed, kGreen, kBlue, kAlpha };
#define RGBA {kRed, kGreen, kBlue, kAlpha}
#define BGRA {kBlue, kGreen, kRed, kAlpha}
#define R001 {kRed, kZero, kZero, kOne}
#define RG01 {kRed, kGreen, kZero, kOne}
#define RGB1 {kRed, kGreen, kBlue, kOne}
#define RRR1 {kRed, kRed, kRed, kOne}
#define BGR1 {kBlue, kGreen, kRed, kOne}
#define A000 {kZero, kZero, kZero, kRed}

static const struct Sampling kSamplings[] = {
    {MTLPixelFormatRGBA8Unorm, 4, RGBA, NO, NO, YES},
    {MTLPixelFormatRGBA8Unorm_sRGB, 4, RGBA, YES, NO, YES},
    {MTLPixelFormatBGRA8Unorm, 4, BGRA, NO, NO, YES},
    {MTLPixelFormatBGRA8Unorm_sRGB, 4, BGRA, YES, NO, YES},
    {MTLPixelFormatRGBA8Snorm, 5, RGBA, NO, NO, YES},
    {MTLPixelFormatR8Unorm, 0, R001, NO, NO, YES},
    {MTLPixelFormatR8Unorm_sRGB, 0, R001, YES, NO, YES},
    {MTLPixelFormatR8Snorm, 1, R001, NO, NO, YES},
    {MTLPixelFormatA8Unorm, 0, A000, NO, NO, YES},
    {MTLPixelFormatRG8Unorm, 2, RG01, NO, NO, YES},
    {MTLPixelFormatRG8Unorm_sRGB, 2, RG01, YES, NO, YES},
    {MTLPixelFormatRG8Snorm, 3, RG01, NO, NO, YES},
    {MTLPixelFormatB5G6R5Unorm, 6, RGB1, NO, NO, YES},
    {MTLPixelFormatABGR4Unorm, 7, RGBA, NO, NO, YES},
    {MTLPixelFormatA1BGR5Unorm, 8, RGBA, NO, NO, YES},
    {MTLPixelFormatBGR5A1Unorm, 115, BGRA, NO, NO, YES},
    {MTLPixelFormatRGB10A2Unorm, 9, RGBA, NO, NO, YES},
    {MTLPixelFormatBGR10A2Unorm, 9, BGRA, NO, NO, YES},
    {MTLPixelFormatR16Float, 16, R001, NO, NO, YES},
    {MTLPixelFormatRG16Float, 17, RG01, NO, NO, YES},
    {MTLPixelFormatRGBA16Float, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatRG11B10Float, 19, RGB1, NO, NO, YES},
    {(MTLPixelFormat)kBroadcomV3D71Planes, 18, RGBA, NO, NO, YES}, // unpacked, both: halves of light
    {(MTLPixelFormat)kBroadcomV3D71PlanesCurved, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatBGRA10_XR, 18, RGBA, NO, NO, YES}, // these too
    {MTLPixelFormatBGRA10_XR_sRGB, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatBGR10_XR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatBGR10_XR_sRGB, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatRGB9E5Float, 20, RGB1, NO, NO, YES},
    {MTLPixelFormatR16Unorm, 10, R001, NO, YES, YES},
    {MTLPixelFormatR16Snorm, 11, R001, NO, YES, YES},
    {MTLPixelFormatRG16Unorm, 12, RG01, NO, YES, YES},
    {MTLPixelFormatRG16Snorm, 13, RG01, NO, YES, YES},
    {MTLPixelFormatRGBA16Unorm, 14, RGBA, NO, YES, YES},
    {MTLPixelFormatRGBA16Snorm, 15, RGBA, NO, YES, YES},
    {MTLPixelFormatR32Float, 29, R001, NO, YES, NO},
    {MTLPixelFormatRG32Float, 30, RG01, NO, YES, NO},
    {MTLPixelFormatRGBA32Float, 31, RGBA, NO, YES, NO},
    {MTLPixelFormatR8Sint, 96, R001, NO, NO, NO},
    {MTLPixelFormatR8Uint, 97, R001, NO, NO, NO},
    {MTLPixelFormatRG8Sint, 98, RG01, NO, NO, NO},
    {MTLPixelFormatRG8Uint, 99, RG01, NO, NO, NO},
    {MTLPixelFormatRGBA8Sint, 100, RGBA, NO, NO, NO},
    {MTLPixelFormatRGBA8Uint, 101, RGBA, NO, NO, NO},
    {MTLPixelFormatR16Sint, 102, R001, NO, NO, NO},
    {MTLPixelFormatR16Uint, 103, R001, NO, NO, NO},
    {MTLPixelFormatRG16Sint, 104, RG01, NO, NO, NO},
    {MTLPixelFormatRG16Uint, 105, RG01, NO, NO, NO},
    {MTLPixelFormatRGBA16Sint, 106, RGBA, NO, NO, NO},
    {MTLPixelFormatRGBA16Uint, 107, RGBA, NO, NO, NO},
    {MTLPixelFormatR32Sint, 108, R001, NO, YES, NO},
    {MTLPixelFormatR32Uint, 109, R001, NO, YES, NO},
    {MTLPixelFormatRG32Sint, 110, RG01, NO, YES, NO},
    {MTLPixelFormatRG32Uint, 111, RG01, NO, YES, NO},
    {MTLPixelFormatRGBA32Sint, 112, RGBA, NO, YES, NO},
    {MTLPixelFormatRGBA32Uint, 113, RGBA, NO, YES, NO},
    {MTLPixelFormatRGB10A2Uint, 114, RGBA, NO, NO, NO},
    {MTLPixelFormatDepth32Float, 23, RRR1, NO, YES, NO},
    {MTLPixelFormatDepth16Unorm, 10, RRR1, NO, YES, YES}, // as R16Unorm; see comparedType
    {MTLPixelFormatDepth32Float_Stencil8, 23, RRR1, NO, YES, NO}, // its depth
    {MTLPixelFormatX32_Stencil8, 97, R001, NO, NO, NO},           // a view of the same, its stencil
    {MTLPixelFormatStencil8, 97, R001, NO, NO, NO},
    {(MTLPixelFormat)540, 4, RGB1, NO, NO, YES}, // video of 8 bits and of 10, put together
    {(MTLPixelFormat)541, 4, RGB1, NO, NO, YES},
    {(MTLPixelFormat)542, 4, RGB1, NO, NO, YES},
    {(MTLPixelFormat)543, 9, RGB1, NO, NO, YES},
    {(MTLPixelFormat)544, 9, RGB1, NO, NO, YES},
    {(MTLPixelFormat)545, 9, RGB1, NO, NO, YES},
    {MTLPixelFormatGBGR422, 4, RGB1, NO, NO, YES},
    {MTLPixelFormatBGRG422, 4, RGB1, NO, NO, YES},
    {MTLPixelFormatBC1_RGBA, 48, RGBA, NO, NO, YES},
    {MTLPixelFormatBC2_RGBA, 49, RGBA, NO, NO, YES},
    {MTLPixelFormatBC3_RGBA, 50, RGBA, NO, NO, YES},
    {MTLPixelFormatBC4_RUnorm, 0, R001, NO, NO, YES},       // unpacked, as the next six
    {MTLPixelFormatBC4_RSnorm, 1, R001, NO, NO, YES},
    {MTLPixelFormatBC5_RGUnorm, 2, RG01, NO, NO, YES},
    {MTLPixelFormatBC5_RGSnorm, 3, RG01, NO, NO, YES},
    {MTLPixelFormatBC6H_RGBUfloat, 18, RGB1, NO, NO, YES},
    {MTLPixelFormatBC6H_RGBFloat, 18, RGB1, NO, NO, YES},
    {MTLPixelFormatBC7_RGBAUnorm, 4, RGBA, NO, NO, YES},
    {MTLPixelFormatEAC_R11Unorm, 34, R001, NO, NO, YES},
    {MTLPixelFormatEAC_R11Snorm, 35, R001, NO, NO, YES},
    {MTLPixelFormatEAC_RG11Unorm, 36, RG01, NO, NO, YES},
    {MTLPixelFormatEAC_RG11Snorm, 37, RG01, NO, NO, YES},
    {MTLPixelFormatEAC_RGBA8, 38, RGBA, NO, NO, YES},
    {MTLPixelFormatETC2_RGB8, 32, RGB1, NO, NO, YES},
    {MTLPixelFormatETC2_RGB8A1, 33, RGBA, NO, NO, YES},
    {(MTLPixelFormat)160, 4, RGB1, NO, NO, YES},   // unpacked, as all that follow but one
    {(MTLPixelFormat)162, 4, RGB1, NO, NO, YES},
    {(MTLPixelFormat)164, 4, RGBA, NO, NO, YES},
    {(MTLPixelFormat)166, 4, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_4x4_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_5x4_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_5x5_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_6x5_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_6x6_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_8x5_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_8x6_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_8x8_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_10x5_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_10x6_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_10x8_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_10x10_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_12x10_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_12x12_HDR, 18, RGBA, NO, NO, YES},
    {MTLPixelFormatASTC_4x4_LDR, 64, RGBA, NO, NO, YES},    // and the thirteen after it, in samplingOf()
};

/// NO: the GPU cannot sample the format
static BOOL samplingOf(MTLPixelFormat format, struct Sampling *how)
{
    const struct Compressed *c = compressed(format);
    const BOOL astc = c != NULL && c->format >= MTLPixelFormatASTC_4x4_LDR && c->format <= MTLPixelFormatASTC_12x12_LDR;
    const MTLPixelFormat plain = astc ? MTLPixelFormatASTC_4x4_LDR : c != NULL ? c->format : BroadcomV3D71WithAlpha(format);
    for (size_t i = 0; i < sizeof(kSamplings) / sizeof(kSamplings[0]); i++) {
        if (kSamplings[i].format == plain) {
            *how = kSamplings[i];
            how->sRGB |= c != NULL && c->sRGB == format;
            how->swizzle[3] = c == NULL && plain != format ? kOne : how->swizzle[3];
            // the kinds of ASTC have their numbers in one order, there and here
            for (const struct Compressed *k = c; astc && k->format != MTLPixelFormatASTC_4x4_LDR; k--) {
                how->type++;
            }
            return YES;
        }
    }
    return NO;
}

/// The texture unit puts a border's words through the texture's four swizzle fields like a pixel's channels, as Mesa has it for them (v3d_upload_sampler_state_variant() in v3dx_state.c
/// changes red and blue for a texture of BGRA beforehand; v3dvx_device.c, encode_border_color(), says so of the fields that turn the channels of a V3D 7.1 round). So each word goes to the
/// channel that the format's swizzle fetches it from; the program's own swizzle comes on top of that, as for a pixel. The range is the format's, as there. It is untried on a V3D.
void BroadcomV3D71BorderWords(MTLPixelFormat format, const uint32_t asked[4], uint32_t words[4])
{
    struct Sampling how;
    if (!samplingOf(format, &how)) {
        memcpy(words, asked, 4 * sizeof(*words));
        return;
    }
    memset(words, 0, 4 * sizeof(*words));
    const uint8_t type = how.type; // TEXTURE_DATA_FORMAT_
    const BOOL sign = type == 1 || type == 3 || type == 5 || type == 11 || type == 13 || type == 15 || type == 35 || type == 37;
    const BOOL floats = (type >= 16 && type <= 20) || type == 23 || (type >= 29 && type <= 31);
    // whole numbers: by turns with a sign and without, of 8, 16 and 32 bits
    const BOOL whole = type >= 96 && type <= 114, wholeSign = whole && type < 114 && type % 2 == 0;
    for (int i = 3; i >= 0; i--) { // (red last: a depth is fetched for green and blue as well)
        if (how.swizzle[i] < kRed) {
            continue;
        }
        const int bits = type == 114 ? (i < 3 ? 10 : 2) : type < 102 ? 8 : type < 108 ? 16 : 32;
        uint32_t word = asked[i];
        if (wholeSign && bits < 32) {
            const int32_t most = (1 << (bits - 1)) - 1;
            word = (uint32_t)MIN(MAX((int32_t)word, -most - 1), most);
        } else if (whole && bits < 32) {
            word = MIN(word, (1u << bits) - 1);
        } else if (!whole && !floats) {
            float v;
            memcpy(&v, &word, sizeof(v));
            v = v > (sign ? -1 : 0) ? MIN(v, 1) : sign ? -1 : 0;
            memcpy(&word, &v, sizeof(v));
        }
        words[how.swizzle[i] - kRed] = word;
    }
}

- (BroadcomV3D71Texture *)root
{
    BroadcomV3D71Texture *root = self;
    while (root->_parent != nil) {
        root = root->_parent;
    }
    return root;
}

/// What of the texture that has the memory is sampled through this one, and its copy for that
static enum BroadcomV3D71PartKind sampledPart(BroadcomV3D71Texture *texture)
{
    const MTLPixelFormat format = texture->_descriptor.pixelFormat;
    return format == MTLPixelFormatStencil8 || format == MTLPixelFormatX32_Stencil8 ? kBroadcomV3D71Stencil
        : hasStencilBlocks(&texture->_layout) ? kBroadcomV3D71Depth : kBroadcomV3D71Pixels;
}

/// (Retained, so that it never waits in the caller's autorelease pool with its memory.)
static BroadcomV3D71Copy *copyOf(BroadcomV3D71Texture *texture) NS_RETURNS_RETAINED;
static BroadcomV3D71Copy *copyOf(BroadcomV3D71Texture *texture)
{
    BroadcomV3D71Texture *root = [texture root];
    if (isExtended(&root->_layout)) {
        return texture->_descriptor.pixelFormat == root->_layout.format ? root->_copy : root->_stencils;
    }
    return root->_stencils != nil && sampledPart(texture) == kBroadcomV3D71Stencil ? root->_stencils : root->_copy;
}

/// Memory that several textures share, a surface or a part of a heap: the copies of all are old. WindowServer draws a window's shadow
/// through one texture of a surface and composites it through another.
static void writtenForOthers(BroadcomV3D71Texture *root)
{
    BroadcomV3D71Copy *copy = root->_copy;
    const NSRange range = NSMakeRange(root->_memoryOffset, root->_memoryLength);
    if (root->_surface != NULL) {
        [root->_device.copies surface:root->_surface changedBeside:copy];
    } else if (root->_buffer != nil) {
        [root->_buffer memory:range changedBeside:copy]; // which may be of a heap or a surface as well
    } else if (root->_heap != nil) {
        [root->_heap bytes:range changedBeside:copy];
    } else if (root->_memory.programs) {
        [root->_device.copies bytes:(const uint8_t *)root->_memory.contents + range.location length:range.length];
    }
}

- (void)writtenWithCopy:(BOOL)with
{
    BROADCOMV3D71_PACE(Written);
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *copy = root->_copy;
    writtenForOthers(root);
    atomic_store_explicit(&copy->_writer, kBroadcomV3D71Pass, memory_order_relaxed);
    if (!with) {
        atomic_fetch_add(&copy->_changes, 1);
        if (root->_stencils != nil) {
            atomic_fetch_add(&root->_stencils->_changes, 1);
        }
    } else {
        atomic_fetch_add(&copy->_stored, 1);
    }
    if (root->_surface == NULL) {
        return;
    }
    os_unfair_lock_lock(&copy->_lock);
    const struct BroadcomV3D71Writes before = BroadcomV3D71WritesOf(root->_surface);
    BroadcomV3D71SurfaceChanged(root->_surface);
    const struct BroadcomV3D71Writes now = BroadcomV3D71WritesOf(root->_surface);
    // one step further, unless another program's change came between: then the copy is to be made anew
    if (with && BroadcomV3D71SameWrites(copy->_writes, before) && BroadcomV3D71OneWrite(before, now)) {
        copy->_writes = now;
    }
    os_unfair_lock_unlock(&copy->_lock);
}

- (void)contentsChanged
{
    [self writtenWithCopy:NO];
}

/// Writes into surfaces that run now. Two textures over one may have a copy each (another plane, another format), which do not know of each other
static _Atomic int gIntoSurfaces;

- (void)writes:(BOOL)begins
{
    BroadcomV3D71Texture *const root = [self root];
    const int by = begins ? 1 : -1;
    if (root->_copy != nil) {
        atomic_fetch_add(&root->_copy->_writing, by);
    }
    if (root->_surface != NULL) {
        atomic_fetch_add(&gIntoSurfaces, by);
    }
    [root->_heap writes:begins]; // whose other textures may have the same bytes
}

- (void)waits:(BOOL)begins
{
    atomic_fetch_add(&[self root]->_copy->_writing, begins ? 1 : -1);
}

- (uint64_t)contentsNumber
{
    BroadcomV3D71Texture *const root = [self root];
    BroadcomV3D71Copy *const own = root->_copy;
    // (what a program writes by an address nobody is told; the last few are none that anybody has asked for)
    if (own == nil || root->_buffer != nil || (root->_memory.programs && root->_surface == NULL && root->_heap == nil) || root->_stencils != nil || root->_layout.samples > 1 || root.memoryless || isExtended(&root->_layout)) {
        return 0;
    }
    // First whether something writes there, then the counts: they go up before that is over. So who sees the old ones here asked before it began
    if (atomic_load(&own->_writing) != 0 || (root->_surface != NULL && atomic_load(&gIntoSurfaces) != 0)) {
        return 0;
    }
    struct BroadcomV3D71Contents now = {.heap = root->_heap != nil ? [root->_heap renewalsFor:own] : 0};
    if (now.heap == kBroadcomV3D71NotKnown) {
        return 0;
    }
    os_unfair_lock_lock(&own->_lock);
    now.changes = atomic_load(&own->_changes);
    now.stored = atomic_load(&own->_stored);
    now.writes = BroadcomV3D71WritesOf(root->_surface);
    // What nobody has written: zeros, or whatever the heap had there
    const BOOL empty = root->_surface == NULL && now.changes == 0 && atomic_load_explicit(&own->_writer, memory_order_relaxed) == kBroadcomV3D71Nobody;
    const uint64_t number = empty || (root->_surface != NULL && !BroadcomV3D71IsAtRest(now.writes)) ? 0 : [own numberFor:&now];
    os_unfair_lock_unlock(&own->_lock);
    return number;
}

- (void)contentsChangedIn:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice
{
    [self contentsChangedIn:region level:level slice:slice by:kBroadcomV3D71Pass];
}

- (void)contentsChangedIn:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice by:(enum BroadcomV3D71Writer)writer
{
    BROADCOMV3D71_PACE(Written);
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *copy = root->_copy;
    if (root->_stencils != nil) {
        [self contentsChanged]; // of the depths or of the stencils: both copies are made anew
        atomic_store_explicit(&copy->_writer, writer, memory_order_relaxed);
        return;
    }
    atomic_store_explicit(&copy->_writer, writer, memory_order_relaxed);
    region = _layout.inTurns ? MTLRegionMake2D(0, 0, 1, 1) : inBlocks(&_layout, region, _firstLevel + level); // (its blocks may be more than 16 bits count: copyPart())
    const struct BroadcomV3D71Written part = {
        .level = (uint16_t)(_firstLevel + level), .slice = (uint16_t)(_firstSlice + slice),
        .x = (uint16_t)region.origin.x, .y = (uint16_t)region.origin.y, .z = (uint16_t)region.origin.z,
        .width = (uint16_t)region.size.width, .height = (uint16_t)region.size.height, .depth = (uint16_t)region.size.depth,
    };
    writtenForOthers(root);
    os_unfair_lock_lock(&copy->_lock);
    const uint64_t before = atomic_fetch_add(&copy->_changes, 1);
    const struct BroadcomV3D71Writes then = BroadcomV3D71WritesOf(root->_surface);
    if (root->_surface != NULL) {
        BroadcomV3D71SurfaceChanged(root->_surface);
    }
    const struct BroadcomV3D71Writes now = BroadcomV3D71WritesOf(root->_surface);
    [copy wrote:part after:before writes:then to:now alone:root->_surface == NULL || BroadcomV3D71OneWrite(then, now)];
    os_unfair_lock_unlock(&copy->_lock);
}

static BOOL isDeep(BroadcomV3D71Texture *root)
{
    return root->_layout.depth > 1 || root->_descriptor.textureType == MTLTextureType3D;
}

/// The program's own swizzle on top of the format's: both count zero, one, red, green, blue, alpha. A view's takes the place of its parent's.
static void swizzled(struct BroadcomV3D71Sampled *s, const struct Sampling *how, MTLTextureSwizzleChannels program)
{
    const uint8_t asked[4] = {program.red, program.green, program.blue, program.alpha};
    for (int i = 0; i < 4; i++) {
        s->swizzle[i] = asked[i] < MTLTextureSwizzleRed ? asked[i] : how->swizzle[MIN(asked[i], MTLTextureSwizzleAlpha) - MTLTextureSwizzleRed];
    }
}

- (BOOL)sampledInPlace
{
    return (_descriptor.textureType == MTLTextureTypeTextureBuffer && !isExtended(&_layout)) || _layout.samples > 1;
}

static __thread BOOL gCopyLacksMemory; // the last -sampled: of this thread that gave nothing

BOOL BroadcomV3D71CopyLacksMemory(void)
{
    return gCopyLacksMemory;
}

- (BOOL)sampledKind:(struct BroadcomV3D71Sampled *)sampled
{
    struct Sampling how;
    if (!samplingOf(_descriptor.pixelFormat, &how)) {
        *sampled = (struct BroadcomV3D71Sampled){0};
        return NO;
    }
    const BOOL alone = _descriptor.textureType == MTLTextureTypeTextureBuffer || _layout.samples > 1; // of which nothing is mixed
    *sampled = (struct BroadcomV3D71Sampled){.type = how.type, .wide = how.wide, .filters = how.filters && !alone};
    return YES;
}

- (BroadcomV3D71Memory *)sampled:(struct BroadcomV3D71Sampled *)sampled
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    // Each pass asks for each texture that it samples, twice. All of it stays as it was but for the memory of the copy.
    __unsafe_unretained BroadcomV3D71Copy *const before = (__bridge BroadcomV3D71Copy *)atomic_load_explicit(&_sampledCopy, memory_order_relaxed);
    if (before != nil) {
        const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        BroadcomV3D71Memory *memory = nil;
        os_unfair_lock_lock(&before->_lock);
        if (before->_memory != nil && before->_number == _sampledNumber) {
            memory = before->_memory;
            before->_used = now;
            before->_early = NO;
            *sampled = _sampledAs;
        }
        os_unfair_lock_unlock(&before->_lock);
        if (memory != nil) {
            return memory;
        }
    }
    gCopyLacksMemory = NO;
    const MTLTextureType type = _descriptor.textureType;
    struct Sampling how;
    const BOOL cube = type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
    const BOOL known = samplingOf(_descriptor.pixelFormat, &how);
    const BOOL line = type == MTLTextureTypeTextureBuffer;
    if (known && line && !isExtended(&_layout)) {
        // No copy: the texture's own memory, line after line, which is what the GPU takes from a program that gives it one coordinate. The
        // record has the upper bits of the width in the height's place, as Mesa's v3dvx_image.c describes it.
        const uint64_t address = _memory.gpuAddress + _memoryOffset;
        const struct BroadcomV3D71Block block = BroadcomV3D71BlockOf(_descriptor.pixelFormat);
        if (_memory.gpuAddress == 0 || address % 64 != 0 || block.width != 1 || _layout.pixelBytes != block.bytes) {
            return nil;
        }
        struct BroadcomV3D71Sampled s = {
            .address = (uint32_t)address, .width = (uint32_t)_layout.width, .height = (uint32_t)(_layout.width >> 14), .depth = 1, .line = YES,
            .type = how.type, .comparedType = how.type, .sRGB = how.sRGB, .wide = how.wide,
        };
        memcpy(s.swizzle, how.swizzle, sizeof(s.swizzle));
        *sampled = s;
        return _memory;
    }
    // depths and stencils are not colours, whatever a view of them says
    const MTLPixelFormat format = _descriptor.pixelFormat;
    const BOOL blocks = format == MTLPixelFormatStencil8 || format == MTLPixelFormatDepth32Float_Stencil8 || format == MTLPixelFormatX32_Stencil8;
    const BOOL many = type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray;
    if (!known || blocks != hasStencilBlocks(&_layout) || _layout.pixelBytes != BroadcomV3D71BlockOf(_descriptor.pixelFormat).bytes
        || many != (_layout.samples > 1) || (!line && MAX(_layout.width, _layout.height) > mostPixels(type, _layout.samples, NO))
        || _firstLevel >= kBroadcomV3D71MostLevels || _layout.depth > 2048 || self.memoryless) {
        return nil;
    }
    if (many) {
        // (an XR format's samples lie there as whole numbers of ten bits. The texture unit cannot make floats of them, and there is no copy in which the CPU did: BroadcomV3D71WhyNotSampled() says it)
        if (isExtended(&_layout)) {
            return nil;
        }
        // No copy: a pass leaves the samples in UIF blocks without XOR and without padding, which the record says, and the texture unit reads
        // them as the pixels of a picture twice as wide and high.
        NSUInteger stencilAt;
        const NSUInteger slice = sliceBytesAndStencil(&_layout, 0, &stencilAt);
        const uint64_t address = _memory.gpuAddress + _memoryOffset + slice * _firstSlice + (sampledPart(self) == kBroadcomV3D71Stencil ? stencilAt : 0);
        if (_memory.gpuAddress == 0 || MAX(_layout.width, _layout.height) > BroadcomV3D71MostPixelsOfFour()) {
            return nil;
        }
        struct BroadcomV3D71Sampled s = {
            .address = (uint32_t)address, .width = 2 * (uint32_t)_layout.width, .height = 2 * (uint32_t)_layout.height,
            .depth = (uint32_t)MAX(_descriptor.arrayLength, (NSUInteger)1), .arrayStride = (uint32_t)slice, .four = YES, .uif = YES,
            .type = how.type, .comparedType = how.type, .sRGB = how.sRGB, .wide = how.wide,
        };
        swizzled(&s, &how, _descriptor.swizzle);
        *sampled = s;
        return _memory;
    }
    // the copy is the root's: of all its levels and slices; a view names its own of them
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = copyOf(self);
    os_unfair_lock_lock(&own->_lock);
    own->_used = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    own->_early = NO;
    BOOL made = NO;
    if ([own held] == nil) {
        const struct Layout *l = &root->_layout;
        const struct Compressed *c = compressed(l->format);
        // a stencil's bytes, a depth's without its stencil, the pixels of blocks that the GPU does not know, the blocks that it knows, pixels
        const struct BroadcomV3D71Block block = sampledPart(self) == kBroadcomV3D71Stencil ? (struct BroadcomV3D71Block){1, 1, 1}
            : hasStencilBlocks(l) ? (struct BroadcomV3D71Block){(uint32_t)partBytes(l), 1, 1}
            : isExtended(l) ? (struct BroadcomV3D71Block){8, 1, 1} : videoIn(l) != NULL ? (struct BroadcomV3D71Block){4, 1, 1} : c != NULL && c->unpacked != 0 ? (struct BroadcomV3D71Block){c->unpacked, 1, 1} : BroadcomV3D71BlockOf(l->format);
        if (line) { // elements as 16-bit floats, one after the other like those of any other buffer
            const uint32_t bytes = (uint32_t)l->width * 8;
            own->_tree = (struct BroadcomV3D71Miptree){.pixelBytes = 8, .levels = 1, .layers = 1, .layerStride = bytes, .bytes = bytes,
                                                       .level[0] = {.width = (uint32_t)l->width, .height = 1, .depth = 1, .stride = bytes, .paddedHeight = 1, .size = bytes}};
        }
        if (line || BroadcomV3D71MiptreeMake((uint32_t)l->width, (uint32_t)l->height, (uint32_t)l->depth, (uint32_t)l->levels, (uint32_t)l->slices,
                                     isDeep(root), block, &own->_tree)) {
            // like a job's memory: all that is sampled of it is written before
            BOOL used = YES;
            [own getsMemory:!line && [root rowsAreForNobody] ? [BroadcomV3D71Memory memoryForPictureWithLength:own->_tree.bytes device:_device used:&used]
                                              : [BroadcomV3D71Memory memoryForJobWithLength:own->_tree.bytes own:NO device:_device used:&used]];
            own->_zeros = !used;
            own->_memory.hasPicture = YES;
            made = own->_memory != nil;
            gCopyLacksMemory = !made;
        }
    }
    BroadcomV3D71Memory *copy = own->_memory;
    const struct BroadcomV3D71Miptree tree = own->_tree;
    const uint64_t number = own->_number;
    os_unfair_lock_unlock(&own->_lock);
    if (copy == nil) {
        return nil;
    }
    if (made) {
        [_device.copies hasMemory:own ofDevice:_device];
    }
    const struct BroadcomV3D71Level *zero = &tree.level[0];
    struct BroadcomV3D71Sampled s = {
        .address = (uint32_t)copy.gpuAddress + BroadcomV3D71MiptreeOffset(&tree, 0, tree.deep ? 0 : (uint32_t)_firstSlice, 0),
        .width = (uint32_t)root->_layout.width, .height = (uint32_t)root->_layout.height,
        // slices, each cube of six: a program reads the pixels of a cube's faces as those of an array, up to this many, and keeps
        // the number of a cube that it samples inside the array itself (compiler/air.c)
        .depth = tree.deep ? zero->depth : (cube ? 6 : 1) * (uint32_t)MAX(_descriptor.arrayLength, (NSUInteger)1),
        .arrayStride = tree.layerStride,
        .baseLevel = (uint8_t)_firstLevel, .maxLevel = (uint8_t)MIN(_firstLevel + _descriptor.mipmapLevelCount, (NSUInteger)kBroadcomV3D71MostLevels) - 1,
        .deep = tree.deep, .cube = cube,
        .uif = zero->tiling == kBroadcomV3D71UIF || zero->tiling == kBroadcomV3D71UIFXor, .xor = zero->tiling == kBroadcomV3D71UIFXor,
        .ubPad = (uint8_t)zero->ubPad, .type = how.type,
        .comparedType = _descriptor.pixelFormat == MTLPixelFormatDepth16Unorm ? 21 : how.type, .sRGB = how.sRGB, .wide = how.wide, .filters = how.filters,
    };
    swizzled(&s, &how, _descriptor.swizzle);
    if (line) {
        s = (struct BroadcomV3D71Sampled){
            .address = (uint32_t)copy.gpuAddress, .width = (uint32_t)_layout.width, .height = (uint32_t)(_layout.width >> 14), .depth = 1, .line = YES,
            .type = how.type, .comparedType = how.type, .sRGB = how.sRGB, .wide = how.wide,
        };
        memcpy(s.swizzle, how.swizzle, sizeof(s.swizzle));
    }
    *sampled = s;
    os_unfair_lock_lock(&own->_lock);
    _sampledAs = s;
    _sampledNumber = number;
    atomic_store_explicit(&_sampledCopy, (__bridge const void *)own, memory_order_relaxed);
    os_unfair_lock_unlock(&own->_lock);
    return copy;
}

// What the CPU does for the GPU's copies of textures, for V3DPERF (or the boot argument v3dperf=1): bytes and time, by why
enum { kMadeFirst, kMadeDrawn, kMadeSurface, kMadeBuffer, kTakenBack, kWrittenPast, kReadPast, kPerfKinds };
static _Atomic uint64_t perfBytes[kPerfKinds], perfNanoseconds[kPerfKinds], perfCount[kPerfKinds];
// The largest copy that was made anew, and how many of that size: which texture it is that costs the most. With perfPasses.lock
static struct {
    uint64_t bytes, count;
    NSUInteger width, height, format;
    unsigned kind;
    BOOL surface;
} perfLargest;
// Of what was made for the first time: whose pixels it was, and in textures of which sizes. With perfPasses.lock
static struct {
    uint64_t count, bytes;
} perfWriters[kBroadcomV3D71Writers];
static struct PerfFirst {
    uint64_t count, bytes;
    uint32_t width, height, format, levels;
    enum BroadcomV3D71Writer writer;
} perfFirst[32]; // more kinds than these are only among perfWriters

static BOOL perfWanted(void)
{
    const int way = BroadcomV3D71PerfWay();
    return way == 1 || way == 2;
}

int BroadcomV3D71PerfWay(void)
{
    static int way;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        // or the file /var/tmp/v3dperf when the program starts: a WindowServer restarted with it says, without a reboot
        const char *said = getenv("V3DPERF");
        const BOOL booted = sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0;
        // (in a start with v3dperf=3 one program can have 1, by V3DPERF=1 or that file: so the two can be compared without another start)
        way = said != NULL && atoi(said) == 3 ? 3
            : (said != NULL && atoi(said) == 2) || (booted && strstr(arguments, "v3dperf=2") != NULL) ? 2
            : said != NULL || access("/var/tmp/v3dperf", F_OK) == 0 ? 1
            : booted && strstr(arguments, "v3dperf=3") != NULL ? 3
            : booted && strstr(arguments, "v3dperf=1") != NULL;
    });
    return way;
}

// The passes, for the same: how many, how long their calls took, and what they drew of the largest surface among those that they drew into. A
// desktop that is still and draws all the same says by that how much of itself it draws, and where.
enum { kPassStarts, kPassLoadsAll, kPassNothing, kPassTo2, kPassTo10, kPassTo50, kPassMore, kPassKinds };
static struct {
    os_unfair_lock lock;
    uint64_t passes, nanoseconds, made;
    NSUInteger width, height;
    uint64_t into, keep, half, microseconds; // of the passes into the surface: all, those that keep what was there, those that drew half or more
    double share;
    struct BroadcomV3D71PerfPass last;
    // the same passes by how they came to the GPU, and the GPU's time for each kind
    uint64_t kinds[kPassKinds], kindMicroseconds[kPassKinds];
    // of those that keep what is there and draw something: what a display that copies only what is new would have to copy
    struct { uint64_t passes, wide; double share, box, spans, rows; } around;
    // of all of them: what they are made of
    struct { uint64_t sorting, draws, small, more, without, idle, dropped, tiles; } made_of;
} perfPasses = {.lock = OS_UNFAIR_LOCK_INIT};

// For each kind of command buffer, by the surfaces that it wrote: how many, and how long they took. "Kind" is the surfaces' names, sizes and formats
static __thread CFMutableSetRef perfWrote; // of the command buffer that runs on this thread; NULL outside of one
static __thread uint64_t perfCommitBegan;
static os_unfair_lock perfCommitLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *perfCommits; // count, nanoseconds
static uint64_t perfCommitsSaid;

/// "name" and size: sizes to the next power of two but for the screen's own, or each window is a kind of its own
static NSString *perfKindOf(IOSurfaceRef surface)
{
    id name = CFBridgingRelease(IOSurfaceCopyValue(surface, CFSTR("IOSurfaceName")));
    const size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
    size_t area = 1;
    while (area < w * h) {
        area *= 2;
    }
    NSString *size = w >= 1280 && h >= 720 ? [NSString stringWithFormat:@"%zux%zu", w, h] : [NSString stringWithFormat:@"<=%zuK", area >> 10];
    return [NSString stringWithFormat:@"\"%@\" %@ %08x", [name isKindOfClass:[NSString class]] ? name : @"", size, IOSurfaceGetPixelFormat(surface)];
}

// The surfaces that the GPU got since the program began, each once by its number, and the kinds of those without the CPU's caches. With perfCommitLock
static NSMutableIndexSet *perfSurfaces, *perfUncached;
static NSCountedSet<NSString *> *perfUncachedKinds;

void BroadcomV3D71PerfMapped(IOSurfaceRef surface, BOOL uncached)
{
    if (!perfWanted() || surface == NULL) {
        return;
    }
    BROADCOMV3D71_PACE(Measures);
    const NSUInteger number = IOSurfaceGetID(surface);
    NSString *kind = uncached ? perfKindOf(surface) : nil;
    os_unfair_lock_lock(&perfCommitLock);
    perfSurfaces = perfSurfaces ?: [NSMutableIndexSet indexSet];
    perfUncached = perfUncached ?: [NSMutableIndexSet indexSet];
    perfUncachedKinds = perfUncachedKinds ?: [NSCountedSet set];
    [perfSurfaces addIndex:number];
    if (uncached && ![perfUncached containsIndex:number]) {
        [perfUncached addIndex:number];
        [perfUncachedKinds addObject:perfUncachedKinds.count < 32 || [perfUncachedKinds containsObject:kind] ? kind : @"others"];
    }
    os_unfair_lock_unlock(&perfCommitLock);
}

/// The lines about them, of what the lock keeps
static NSString *perfMappedSaid(void)
{
    if (perfSurfaces.count == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *kind in [perfUncachedKinds.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        [parts addObject:[NSString stringWithFormat:@"%lu of %@", (unsigned long)[perfUncachedKinds countForObject:kind], kind]];
    }
    return [NSString stringWithFormat:@"v3dperf: %lu surfaces so far, %lu of them without the CPU's caches%@%@", (unsigned long)perfSurfaces.count,
                                      (unsigned long)perfUncached.count, parts.count != 0 ? @": " : @"", [parts componentsJoinedByString:@", "]];
}

void BroadcomV3D71PerfWrote(IOSurfaceRef surface)
{
    if (perfWrote != NULL && surface != NULL) {
        BROADCOMV3D71_PACE(Measures);
        CFSetAddValue(perfWrote, surface);
    }
}

void BroadcomV3D71PerfCommitBegins(void)
{
    if (perfWanted() && perfWrote == NULL) { // a handler can commit again on this thread: that one counts for the first
        perfWrote = CFSetCreateMutable(NULL, 0, &kCFTypeSetCallBacks);
        perfCommitBegan = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
}

void BroadcomV3D71PerfCommitEnds(BroadcomV3D71Device *device, uint64_t now)
{
    if (perfWrote == NULL) {
        return;
    }
    NSSet *wrote = CFBridgingRelease(perfWrote);
    perfWrote = NULL;
    NSCountedSet<NSString *> *kinds = [NSCountedSet set];
    for (id each in wrote) {
        [kinds addObject:perfKindOf((__bridge IOSurfaceRef)each)];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *kind in [kinds.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        [parts addObject:[kinds countForObject:kind] > 1 ? [NSString stringWithFormat:@"%lu of %@", (unsigned long)[kinds countForObject:kind], kind] : kind];
    }
    NSString *key = parts.count == 0 ? @"none" : [parts componentsJoinedByString:@" + "];
    NSDictionary<NSString *, NSArray<NSNumber *> *> *all = nil;
    NSString *mapped = nil;
    os_unfair_lock_lock(&perfCommitLock);
    perfCommits = perfCommits ?: [NSMutableDictionary dictionary];
    if (perfCommits[key] == nil && perfCommits.count >= 48) {
        key = @"others";
    }
    NSMutableArray<NSNumber *> *sum = perfCommits[key] ?: [NSMutableArray arrayWithObjects:@0, @0, nil];
    sum[0] = @(sum[0].unsignedLongLongValue + 1);
    sum[1] = @(sum[1].unsignedLongLongValue + now - perfCommitBegan);
    perfCommits[key] = sum;
    if (perfCommitsSaid == 0) {
        perfCommitsSaid = now;
    } else if (now - perfCommitsSaid > 20000000000ull) {
        perfCommitsSaid = now;
        all = perfCommits;
        perfCommits = nil;
        mapped = perfMappedSaid();
    }
    os_unfair_lock_unlock(&perfCommitLock);
    if (mapped != nil) {
        [device note:mapped.length > 900 ? [[mapped substringToIndex:880] stringByAppendingString:@"..."] : mapped];
    }
    NSArray<NSString *> *order = [all keysSortedByValueUsingComparator:^(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) { return [b[1] compare:a[1]]; }];
    for (NSString *each in [order subarrayWithRange:NSMakeRange(0, MIN(order.count, 12ul))]) {
        NSString *line = [NSString stringWithFormat:@"v3dperf: commits that write %@: %@ times, %.2f ms each", each, all[each][0],
                                                    all[each][1].doubleValue / all[each][0].doubleValue / 1e6];
        [device note:line.length > 900 ? [[line substringToIndex:880] stringByAppendingString:@"..."] : line];
    }
    if (order.count > 12) {
        [device note:[NSString stringWithFormat:@"v3dperf: and %lu kinds of commits more, which took less", (unsigned long)order.count - 12]];
    }
}

BOOL BroadcomV3D71PerfWanted(void)
{
    return perfWanted();
}

static void perfSays(BroadcomV3D71Device *device, uint64_t now);
static NSString *fillsText(double seconds);

void BroadcomV3D71PerfCount(id<MTLTexture> into, const struct BroadcomV3D71PerfPass *pass)
{
    os_unfair_lock_lock(&perfPasses.lock);
    perfPasses.passes++;
    perfPasses.nanoseconds += pass->nanoseconds;
    if (into.iosurface != NULL && into.width * into.height >= perfPasses.width * perfPasses.height) {
        if (into.width != perfPasses.width || into.height != perfPasses.height) {
            perfPasses.width = into.width;
            perfPasses.height = into.height;
            perfPasses.into = perfPasses.keep = perfPasses.half = perfPasses.microseconds = 0;
            perfPasses.share = 0;
            memset(perfPasses.kinds, 0, sizeof(perfPasses.kinds));
            memset(perfPasses.kindMicroseconds, 0, sizeof(perfPasses.kindMicroseconds));
            memset(&perfPasses.around, 0, sizeof(perfPasses.around));
            memset(&perfPasses.made_of, 0, sizeof(perfPasses.made_of));
        }
        const int kind = !pass->keeps ? (pass->loads ? kPassLoadsAll : kPassStarts) : pass->share <= 0 ? kPassNothing : pass->share <= 0.02 ? kPassTo2
            : pass->share <= 0.1 ? kPassTo10 : pass->share <= 0.5 ? kPassTo50 : kPassMore;
        perfPasses.kinds[kind]++;
        perfPasses.kindMicroseconds[kind] += pass->microseconds;
        perfPasses.into++;
        perfPasses.keep += pass->keeps;
        perfPasses.half += pass->share >= 0.5;
        perfPasses.microseconds += pass->microseconds;
        perfPasses.share += pass->share;
        perfPasses.last = *pass;
        perfPasses.made_of.sorting += pass->sorting;
        perfPasses.made_of.draws += pass->draws;
        perfPasses.made_of.small += pass->tilePixels < 64 * 64;
        perfPasses.made_of.more += pass->targets > 1;
        perfPasses.made_of.without += pass->without != 0;
        perfPasses.made_of.idle += pass->idle != 0;
        perfPasses.made_of.dropped += pass->dropped != 0;
        perfPasses.made_of.tiles += pass->frameTiles;
        if (pass->keeps && pass->share > 0) {
            perfPasses.around.passes++;
            perfPasses.around.wide += pass->box > 2 * pass->share;
            perfPasses.around.share += pass->share;
            perfPasses.around.box += pass->box;
            perfPasses.around.spans += pass->spans;
            perfPasses.around.rows += pass->rows;
        }
    }
    os_unfair_lock_unlock(&perfPasses.lock);
    if ([(id)into.device isKindOfClass:BroadcomV3D71Device.class]) {
        perfSays((BroadcomV3D71Device *)into.device, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    }
}

static const char *const kWriters[kBroadcomV3D71Writers] = {
    "nobody", "the program's bytes", "a blit from a buffer", "a blit from a texture", "a blit's filling or levels",
    "a pass that loads, a depth or a resolve", "a pass into one of several slices or shared memory", "a pass, not for sampling by its usage",
    "a pass, the first sampled of this size", "a pass, the last of this size was not sampled"};

/// Whose pixels a texture has whose copy is made for the first time now. One that has the program's own memory or a surface has the program's.
static enum BroadcomV3D71Writer writerOf(BroadcomV3D71Texture *root)
{
    BroadcomV3D71Copy *copy = root->_copy;
    const enum BroadcomV3D71Writer writer = atomic_load_explicit(&copy->_writer, memory_order_relaxed), none = atomic_load_explicit(&copy->_noneEarly, memory_order_relaxed);
    return writer == kBroadcomV3D71Pass && none != kBroadcomV3D71Nobody ? none
        : writer == kBroadcomV3D71Nobody && (root->_surface != NULL || root->_buffer != nil || root->_memory.programs) ? kBroadcomV3D71Program : writer;
}

/// With perfPasses.lock
static void perfNoteFirst(BroadcomV3D71Texture *root, uint64_t bytes)
{
    const struct PerfFirst one = {1, bytes, (uint32_t)root.width, (uint32_t)root.height, (uint32_t)root.pixelFormat, (uint32_t)root.mipmapLevelCount, writerOf(root)};
    perfWriters[one.writer].count++;
    perfWriters[one.writer].bytes += bytes;
    for (size_t i = 0; i < sizeof(perfFirst) / sizeof(perfFirst[0]); i++) {
        struct PerfFirst *f = &perfFirst[i];
        if (f->count == 0) {
            *f = one;
            return;
        }
        if (f->width == one.width && f->height == one.height && f->format == one.format && f->levels == one.levels && f->writer == one.writer) {
            f->count++;
            f->bytes += bytes;
            return;
        }
    }
}

/// Two lines of the log, or none: whose the pixels of the first copies were, and the eight kinds of textures with the most. With perfPasses.lock
static NSArray<NSString *> *perfFirstLines(double seconds)
{
    NSMutableString *whose = [NSMutableString string], *which = [NSMutableString string];
    for (int k = 0; k < kBroadcomV3D71Writers; k++) {
        if (perfWriters[k].count != 0) {
            [whose appendFormat:@" %s: %llu times, %.1f MB/s;", kWriters[k], perfWriters[k].count, (double)perfWriters[k].bytes / seconds / 1e6];
        }
    }
    for (int n = 0; n < 8; n++) {
        struct PerfFirst *most = &perfFirst[0];
        for (size_t i = 1; i < sizeof(perfFirst) / sizeof(perfFirst[0]); i++) {
            most = perfFirst[i].bytes > most->bytes ? &perfFirst[i] : most;
        }
        if (most->count == 0) {
            break;
        }
        [which appendFormat:@" %llu times %llu KB of %u x %u, format %u, %u level%s (%s);", most->count, (most->bytes / most->count) >> 10, most->width, most->height,
                            most->format, most->levels, most->levels == 1 ? "" : "s", kWriters[most->writer]];
        *most = (struct PerfFirst){0};
    }
    memset(perfWriters, 0, sizeof(perfWriters));
    memset(perfFirst, 0, sizeof(perfFirst));
    return whose.length == 0 ? @[] : @[[@"v3dperf: copies made for the first time, by who wrote the texture:" stringByAppendingString:whose],
                                       [@"v3dperf: the most of them:" stringByAppendingString:which]];
}

/// Every 5 seconds or more: what the CPU did for the GPU's copies since the last time, in the log
static void perfNote(BroadcomV3D71Device *device, unsigned kind, uint64_t bytes, uint64_t began, BroadcomV3D71Texture *root)
{
    if (!perfWanted()) {
        return;
    }
    BROADCOMV3D71_PACE(Measures);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (getenv("V3DPERFEACH") != NULL) { // for tools: each copy
        static const char *const why[kPerfKinds] = {"first", "drawn", "surface", "buffer", "back", "written past the rows", "read past the rows"};
        [device note:[NSString stringWithFormat:@"v3dperf: a copy, %s: %llu bytes of %lu x %lu, format %lu, %lu levels%s, by %s", why[kind], bytes,
                                                (unsigned long)root.width, (unsigned long)root.height, (unsigned long)root.pixelFormat,
                                                (unsigned long)root.mipmapLevelCount, root.iosurface != NULL ? ", a surface" : "", kWriters[writerOf(root)]]];
    }
    if (kind == kMadeFirst) {
        os_unfair_lock_lock(&perfPasses.lock);
        perfNoteFirst(root, bytes);
        os_unfair_lock_unlock(&perfPasses.lock);
    }
    if (kind != kMadeFirst) {
        os_unfair_lock_lock(&perfPasses.lock);
        if (bytes > perfLargest.bytes) {
            perfLargest.bytes = bytes;
            perfLargest.count = 0;
            perfLargest.width = root.width;
            perfLargest.height = root.height;
            perfLargest.format = root.pixelFormat;
            perfLargest.kind = kind;
            perfLargest.surface = root.iosurface != NULL;
        }
        perfLargest.count += bytes == perfLargest.bytes;
        os_unfair_lock_unlock(&perfPasses.lock);
    }
    atomic_fetch_add(&perfBytes[kind], bytes);
    atomic_fetch_add(&perfNanoseconds[kind], now - began);
    atomic_fetch_add(&perfCount[kind], 1);
    perfSays(device, now);
}

/// The line of all this, every 5 seconds at most: after a copy, or after a pass, as a film whose pictures all have their copies makes no more of them
static void perfSays(BroadcomV3D71Device *device, uint64_t now)
{
    static _Atomic uint64_t last;
    uint64_t then = atomic_load(&last);
    if (then == 0) {
        atomic_compare_exchange_strong(&last, &then, now);
        return;
    }
    if (now - then < 5000000000ull || !atomic_compare_exchange_strong(&last, &then, now)) {
        return;
    }
    const double seconds = (double)(now - then) / 1e9;
    static const char *const names[kPerfKinds] = {"made for the first time", "made anew after a draw or a write", "made anew from a surface another program changed",
                                                  "made anew from a buffer", "taken back after a kernel", "written past the rows", "read past the rows"};
    NSMutableString *text = [NSMutableString stringWithFormat:@"v3dperf: CPU work for the GPU's copies of textures in %.1f s:", seconds];
    for (unsigned k = 0; k < kPerfKinds; k++) {
        const uint64_t b = atomic_exchange(&perfBytes[k], 0), ns = atomic_exchange(&perfNanoseconds[k], 0), n = atomic_exchange(&perfCount[k], 0);
        if (n != 0) {
            [text appendFormat:@" %s: %llu times, %.1f MB/s, %.0f%% of a core;", names[k], n, (double)b / seconds / 1e6,
                               (double)ns / (seconds * 1e9) * 100.0];
        }
    }
    const uint64_t units = atomic_exchange(&unitCount, 0), unit = atomic_exchange(&unitBytes, 0), took = atomic_exchange(&unitNanoseconds, 0);
    if (units != 0) { // (their time is in the numbers above, though no core was busy with it)
        [text appendFormat:@" of these by the GPU's copy unit: %llu times, %.1f MB, %.2f ms each;", units, (double)unit / 1e6, (double)took / (double)units / 1e6];
    }
    NSMutableString *ways = [NSMutableString string]; // a line of its own: the log cuts one off after 1024 bytes
    NSString *around = nil, *madeOf = nil;
    const uint64_t made = device.pool.made;
    os_unfair_lock_lock(&perfPasses.lock);
    [text appendFormat:@" and %llu passes, %.0f%% of the time in their calls, for which %llu memories were made new;", perfPasses.passes,
                       (double)perfPasses.nanoseconds / (seconds * 1e9) * 100.0, made - perfPasses.made];
    if (perfPasses.into != 0) {
        const double into = (double)perfPasses.into;
        const struct BroadcomV3D71PerfPass *last = &perfPasses.last;
        [text appendFormat:@" %llu into surfaces of %lu x %lu, of which %llu keep what was there; they drew %.1f%% of its tiles on average, %llu of them half or"
                           @" more, in %.2f ms of the GPU each; the last one drew %.1f%%, between (%u, %u) and (%u, %u);", perfPasses.into,
                           (unsigned long)perfPasses.width, (unsigned long)perfPasses.height, perfPasses.keep, perfPasses.share / into * 100.0,
                           perfPasses.half, (double)perfPasses.microseconds / into / 1000.0, last->share * 100.0, last->left, last->top, last->right,
                           last->bottom];
        static const char *const kinds[kPassKinds] = {"start anew", "load all of it (no short list of tiles)", "keep it and draw nothing", "keep it and draw up to 2% of the tiles",
                                                      "2 to 10%", "10 to 50%", "more than half"};
        for (int k = 0; k < kPassKinds; k++) {
            if (perfPasses.kinds[k] != 0) {
                [ways appendFormat:@" %llu times: %s, %.2f ms each;", perfPasses.kinds[k], kinds[k], (double)perfPasses.kindMicroseconds[k] / (double)perfPasses.kinds[k] / 1000.0];
            }
        }
    }
    if (perfPasses.around.passes != 0) {
        const double n = (double)perfPasses.around.passes / 100;
        around = [NSString stringWithFormat:@"v3dperf: around the tiles of %llu passes: %.1f%% drawn, %.1f%% from the first to the last of each row, %.1f%% in one"
                                            @" box, %.1f%% in whole rows; the box is more than twice the tiles in %llu", perfPasses.around.passes,
                                            perfPasses.around.share / n, perfPasses.around.spans / n, perfPasses.around.box / n, perfPasses.around.rows / n,
                                            perfPasses.around.wide];
    }
    if (perfPasses.into != 0) {
        const double n = (double)perfPasses.into;
        madeOf = [NSString stringWithFormat:@"v3dperf: %llu passes into the largest surface: sorting %.2f ms and drawing %.2f ms each, %.1f draws; tiles smaller than 64 x 64 in %llu; more than one"
                                            @" colour in %llu, one without memory of its own in %llu, one of those that no draw writes in %llu, and left out in %llu; sorted into %.0f tiles each", perfPasses.into,
                                            (double)perfPasses.made_of.sorting / n / 1000, (double)(perfPasses.microseconds - perfPasses.made_of.sorting) / n / 1000,
                                            (double)perfPasses.made_of.draws / n, perfPasses.made_of.small, perfPasses.made_of.more, perfPasses.made_of.without, perfPasses.made_of.idle, perfPasses.made_of.dropped,
                                            (double)perfPasses.made_of.tiles / n];
    }
    memset(&perfPasses.made_of, 0, sizeof(perfPasses.made_of));
    memset(&perfPasses.around, 0, sizeof(perfPasses.around));
    memset(perfPasses.kinds, 0, sizeof(perfPasses.kinds));
    memset(perfPasses.kindMicroseconds, 0, sizeof(perfPasses.kindMicroseconds));
    perfPasses.passes = perfPasses.nanoseconds = 0;
    perfPasses.into = perfPasses.keep = perfPasses.half = perfPasses.microseconds = 0;
    perfPasses.share = 0;
    perfPasses.width = perfPasses.height = 0;
    perfPasses.made = made;
    NSString *largest = nil;
    if (perfLargest.count != 0) {
        largest = [NSString stringWithFormat:@"v3dperf: the largest copy not made for the first time: %llu KB, %llu times, of %lu x %lu, format %lu%s, %s", perfLargest.bytes >> 10,
                                             perfLargest.count, (unsigned long)perfLargest.width, (unsigned long)perfLargest.height, (unsigned long)perfLargest.format,
                                             perfLargest.surface ? ", a surface" : "", names[perfLargest.kind]];
    }
    memset(&perfLargest, 0, sizeof(perfLargest));
    NSArray<NSString *> *first = perfFirstLines(seconds);
    NSString *const together = BroadcomV3D71TogetherText(), *const hidden = BroadcomV3D71HiddenText();
    os_unfair_lock_unlock(&perfPasses.lock);
    [device note:text];
    NSString *const filled = fillsText(seconds);
    if (filled != nil) {
        [device note:filled];
    }
    for (NSString *line in first) {
        [device note:line];
    }
    if (largest != nil) {
        [device note:largest];
    }
    if (ways.length != 0) {
        [device note:[@"v3dperf: the passes into the largest surface:" stringByAppendingString:ways]];
    }
    if (around != nil) {
        [device note:around];
    }
    if (madeOf != nil) {
        [device note:madeOf];
    }
    if (together != nil) {
        [device note:together];
    }
    if (hidden != nil) {
        [device note:hidden];
    }
    NSString *const failed = BroadcomV3D71FailureText(), *const known = BroadcomV3D71KnownDrawsText();
    if (failed != nil) {
        [device note:failed];
    }
    if (known != nil) {
        [device note:known];
    }
}

/// Blocks that the GPU's texture unit does not know, as pixels: `from` is the first of the part, whose places and sizes are in blocks
static void unpackPart(BroadcomV3D71Texture *root, const struct Compressed *c, const struct BroadcomV3D71Level *l, uint8_t *picture,
                       struct BroadcomV3D71Written part, const uint8_t *from, NSUInteger row)
{
    const uint32_t w = c->width, h = c->height;
    // 64 lines of pixels at a time, or 16 rows of larger blocks, on as many cores as there are: BC7 takes the CPU a while
    const uint32_t bands = (part.height + 15u) / 16;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        const uint32_t y = (uint32_t)band * 16;
        struct BroadcomV3D71Rect rect = {w * part.x, h * (part.y + y), w * part.width, h * MIN(16u, part.height - y)};
        rect.width = MIN(rect.width, l->width - rect.x);
        rect.height = MIN(rect.height, l->height - rect.y);
        const NSUInteger line = (NSUInteger)rect.width * c->unpacked;
        uint8_t *lines = malloc(line * rect.height);
        if (lines != NULL && c->kind == kHighRange) {
            BroadcomV3D71ASTCRows(from + y * row, row, lines, line, w, h, rect.width, rect.height);
            BroadcomV3D71MoveRect(l, c->unpacked, rect, lines, line, picture, YES);
        } else if (lines != NULL && BroadcomV3D71Unpack(root->_device, c->kind, lines, line, from + y * row, row, rect.width, rect.height)) {
            BroadcomV3D71MoveRect(l, c->unpacked, rect, lines, line, picture, YES);
        }
        free(lines);
    });
}

/// All of a level of PVRTC, whose pixels are mixed of the blocks around them
static void unpackTurns(const struct Layout *layout, const struct Compressed *c, NSUInteger level, const struct BroadcomV3D71Level *l, uint8_t *picture, const uint8_t *from)
{
    struct BroadcomV3D71PVRTC *all = BroadcomV3D71PVRTCBegin(from, MAX(l->width / c->width, 1u), MAX(l->height / c->height, 1u), c->kind == kTwoBits);
    if (all == NULL) {
        return;
    }
    const uint32_t width = l->width, height = l->height;
    dispatch_apply((height + 63) / 64, DISPATCH_APPLY_AUTO, ^(size_t band) {
        const uint32_t y = (uint32_t)band * 64, high = MIN(64u, height - y);
        const size_t line = (size_t)width * 4;
        uint8_t *lines = malloc(line * high);
        for (uint32_t k = 0; lines != NULL && k < high; k++) {
            BroadcomV3D71PVRTCLine(all, lines + k * line, y + k, width);
        }
        if (lines != NULL) {
            BroadcomV3D71MoveRect(l, 4, (struct BroadcomV3D71Rect){0, y, width, high}, lines, line, picture, YES);
        }
        free(lines);
    });
    free(all);
}

/// Lines of pixels of four bytes that are put together of others: `line` makes one, of the whole width, and has room for what it works with
static void putTogether(const struct Layout *layout, const struct BroadcomV3D71Level *l, uint8_t *picture, NSUInteger first, NSUInteger count,
                        void (^line)(uint32_t *to, NSUInteger y, uint16_t *room))
{
    const uint32_t width = (uint32_t)layout->width;
    const NSUInteger row = (NSUInteger)width * 4;
    dispatch_apply((count + 63) / 64, DISPATCH_APPLY_AUTO, ^(size_t band) {
        const NSUInteger y = first + band * 64, rows = MIN((NSUInteger)64, first + count - y);
        uint8_t *lines = malloc(row * rows);
        uint16_t *room = malloc(((NSUInteger)width + 4) * 4 * sizeof(room[0]));
        for (NSUInteger k = 0; k < rows && lines != NULL && room != NULL; k++) {
            line((uint32_t *)(void *)(lines + k * row), y + k, room);
        }
        if (lines != NULL && room != NULL) {
            BroadcomV3D71MoveRect(l, 4, (struct BroadcomV3D71Rect){0, (uint32_t)y, width, (uint32_t)rows}, lines, row, picture, YES);
        }
        free(room);
        free(lines);
    });
}

/// The lines of a surface's video from `first` on. The colours of a line lie between those of two lines of pairs, of which the upper and the lower edge have one.
static void putVideo(BroadcomV3D71Texture *root, const struct BroadcomV3D71Level *l, uint8_t *picture, NSUInteger first, NSUInteger count)
{
    const struct Layout *layout = &root->_layout;
    const struct BroadcomV3D71Video *video = videoIn(layout);
    const uint8_t *brightness = (const uint8_t *)root->_memory.bytes + root->_memoryOffset, *colours = brightness + layout->alphaAt;
    const NSUInteger last = (layout->height + video->down - 1u) / video->down - 1;
    putTogether(layout, l, picture, first, count, ^(uint32_t *to, NSUInteger y, uint16_t *room) {
        const NSUInteger own = y / video->down, beside = video->down == 1 ? own : y % 2 == 0 ? own - (own != 0) : MIN(own + 1, last);
        BroadcomV3D71VideoLine(video, to, brightness + y * layout->rowBytes, colours + own * layout->alphaRow, colours + beside * layout->alphaRow, (uint32_t)layout->width, room);
    });
}

/// Between the pixels of a texture of the extended formats and the 16-bit floats of its copy, whose picture that is of the part's `z`
static void moveExtended(BroadcomV3D71Texture *root, BOOL curved, const struct BroadcomV3D71Level *l, uint8_t *picture, struct BroadcomV3D71Written part, BOOL toCopy)
{
    struct BroadcomV3D71Part colours, alphas = {0};
    const MTLRegion region = MTLRegionMake3D(part.x, part.y, part.z, part.width, part.height, 1);
    const MTLPixelFormat format = root->_layout.format;
    if (![root part:&colours kind:kBroadcomV3D71Pixels region:region level:part.level slice:part.slice]
        || (hasAlphaApart(&root->_layout) && ![root part:&alphas kind:kBroadcomV3D71Alpha region:region level:part.level slice:part.slice])) {
        return;
    }
    const NSUInteger line = (NSUInteger)part.width * 8;
    dispatch_apply((part.height + 63u) / 64, DISPATCH_APPLY_AUTO, ^(size_t band) {
        const uint32_t y = (uint32_t)band * 64, rows = MIN(64u, part.height - y);
        const struct BroadcomV3D71Rect rect = {part.x, part.y + y, part.width, rows};
        uint8_t *lines = malloc(line * rows);
        if (lines != NULL && !toCopy) {
            BroadcomV3D71MoveRect(l, 8, rect, lines, line, picture, NO);
        }
        for (uint32_t k = 0; k < rows && lines != NULL; k++) {
            uint16_t *halves = (uint16_t *)(void *)(lines + k * line);
            uint8_t *colour = colours.bytes + (y + k) * colours.rowBytes, *alpha = alphas.bytes == NULL ? NULL : alphas.bytes + (y + k) * alphas.rowBytes;
            if (toCopy) {
                BroadcomV3D71FromExtended(format, curved, halves, colour, alpha, part.width);
            } else {
                BroadcomV3D71ToExtended(format, curved, colour, alpha, halves, part.width);
            }
        }
        if (lines != NULL && toCopy) {
            BroadcomV3D71MoveRect(l, 8, rect, lines, line, picture, YES);
        }
        free(lines);
    });
}

/// The elements of a buffer in such a format, all of them, between the buffer and the copy
static uint64_t moveElements(BroadcomV3D71Texture *root, BOOL curved, uint8_t *copy, BOOL toCopy)
{
    enum { kElements = 65536 };
    const struct Layout *l = &root->_layout;
    uint8_t *elements = root->_memory.bytes + root->_memoryOffset;
    dispatch_apply((l->width + kElements - 1) / kElements, DISPATCH_APPLY_AUTO, ^(size_t part) {
        const NSUInteger first = part * kElements, count = MIN((NSUInteger)kElements, l->width - first);
        uint16_t *halves = (uint16_t *)(void *)copy + 4 * first;
        uint8_t *own = elements + first * l->pixelBytes;
        if (toCopy) {
            BroadcomV3D71FromExtended(l->format, curved, halves, own, NULL, count);
        } else {
            BroadcomV3D71ToExtended(l->format, curved, own, NULL, halves, count);
        }
    });
    return (uint64_t)l->width * 8;
}

static _Atomic uint64_t unitCount, unitBytes, unitNanoseconds; // for perfNote()

/// From how many bytes on the GPU's own unit copies a picture, if the kext has the call; 0: never. V3DMOVES=0: never; more than 1: from so many bytes on.
static NSUInteger unitsLeast(BroadcomV3D71Device *device)
{
    static NSUInteger least;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DMOVES");
        const long number = said != NULL ? atol(said) : 1;
        least = number == 1 ? 1 << 20 : number > 1 ? (NSUInteger)number : 0; // the CPU is quicker below
    });
    return device.connection != IO_OBJECT_NULL && (device.info->works & kBroadcomV3D71Moves) != 0 ? least : 0;
}

/// What the kext's V3DCopy::make() takes. A picture of another shape is the CPU's, and says nothing about the unit.
static BOOL unitTakes(const struct BroadcomV3D71Level *l, uint32_t pixelBytes, uint64_t lines, NSUInteger rowBytes)
{
    const uint32_t across = pixelBytes <= 2 ? 16 : pixelBytes <= 8 ? 8 : 4; // of a block, in pixels
    return l->width < 16384 && l->height < 16384 && l->width > 2 * across && rowBytes % pixelBytes == 0 && rowBytes / pixelBytes <= 0xffff && rowBytes / pixelBytes >= l->width
        && lines % pixelBytes == 0;
}

/// Whether the GPU has the rows already, or may be given them for this. A surface that is only sampled stays unmapped: WindowServer's would take all of its addresses (tools/space.m).
/// And before a copy the CPU's caches are written back for the whole of the program's memory: not for a small picture in a large piece.
static BOOL unitReaches(BroadcomV3D71Texture *root, NSUInteger bytes)
{
    BroadcomV3D71Memory *memory = root->_memory;
    return (memory.mapped || root->_buffer != nil) && (!memory.programs || memory.uncached || memory.length / 4 <= bytes);
}

/// A whole level from its rows into the copy, by the GPU's unit for that. NO: nothing has been done, and the CPU has to. The caller has seen to it that pixels
/// are the same in both.
static BOOL unitCopies(BroadcomV3D71Texture *root, const struct BroadcomV3D71Miptree *tree, BroadcomV3D71Memory *held, struct BroadcomV3D71Written part, const struct BroadcomV3D71Part *from)
{
    static _Atomic BOOL failed, told;
    const uint32_t rank = BroadcomV3D71Rank(); // (whoever else needs this copy waits for its lock, not in the kext's line, where his rank would count: never a low one)
    BroadcomV3D71Device *device = root->_device;
    const struct BroadcomV3D71Level *l = &tree->level[part.level];
    const NSUInteger least = unitsLeast(device), bytes = (NSUInteger)l->width * l->height * tree->pixelBytes;
    const uint8_t *const own = root->_memory.bytes;
    if (least == 0 || bytes < least || atomic_load(&failed) || (l->tiling != kBroadcomV3D71UIF && l->tiling != kBroadcomV3D71UIFXor) || part.x != 0 || part.y != 0 || part.z != 0
        || part.depth != 1 || part.width != l->width || part.height != l->height || held.past != 0 || root->_memory.past != 0 || from->bytes < own
        || from->bytes >= own + root->_memory.length || !unitReaches(root, bytes)) {
        return NO;
    }
    const uint64_t lines = root->_memory.gpuAddress + (uint64_t)(from->bytes - own), picture = held.gpuAddress + BroadcomV3D71MiptreeOffset(tree, part.level, part.slice, 0);
    if (root->_memory.gpuAddress == 0 || held.gpuAddress == 0 || lines > UINT32_MAX || picture > UINT32_MAX || picture % 4096 != 0 || !unitTakes(l, tree->pixelBytes, lines, from->rowBytes)) {
        return NO;
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    [root->_memory syncWritten:NO]; // what the CPU's caches have of the rows goes to the memory, where the unit reads
    [root->_memory cpuWrote:NSMakeRange((NSUInteger)(from->bytes - own), MIN(from->rowBytes * l->height, root->_memory.length - (NSUInteger)(from->bytes - own)))];
    const struct BroadcomV3D71Move move = {
        .from = (uint32_t)lines, .to = (uint32_t)picture, .width = l->width, .height = l->height, .rowBytes = (uint32_t)from->rowBytes, .paddedHeight = l->paddedHeight,
        .pixelBytes = (uint8_t)tree->pixelBytes, .layout = l->tiling == kBroadcomV3D71UIF ? kBroadcomV3D71MoveUIF : kBroadcomV3D71MoveUIFTurned, .milliseconds = rank == kBroadcomV3D71RankLow ? kBroadcomV3D71RankOrdinary : rank,
    };
    struct BroadcomV3D71DrawResult result = {0};
    const kern_return_t called = BroadcomV3D71RunOnGPU(device, kBroadcomV3D71Move, &move, sizeof(move), &result);
    if (called == KERN_SUCCESS && result.failed == kBroadcomV3D71DrawDone) {
        atomic_fetch_add(&unitCount, 1);
        atomic_fetch_add(&unitBytes, bytes);
        atomic_fetch_add(&unitNanoseconds, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began);
        BroadcomV3D71PaceCounts(kPaceCopiedBytes, bytes);
        return YES;
    }
    // Refused by a sandbox, or by the kext, or it failed: the CPU copies, from now on all of this program's. But one that is refused for what it asks (unitTakes() should have known) is
    // the only one
    const BOOL shape = called == KERN_SUCCESS && result.result == (uint32_t)kIOReturnBadArgument;
    if (shape ? !atomic_exchange(&told, YES) : !atomic_exchange(&failed, YES)) {
        [device say:[NSString stringWithFormat:@"the GPU's copy unit did not take a picture of %u x %u, %u bytes a pixel (0x%x, 0x%x): the CPU copies %s", l->width, l->height,
                                               tree->pixelBytes, called, result.result, shape ? "it" : "from now on"]];
    }
    return NO;
}

/// A part of the pixels (of a compressed texture: the blocks) into the copy's memory, by who makes the copy. The bytes that it is: none of what a job writes there now, which the
/// pixels do not have yet and would be lost.
static uint64_t copyPart(BroadcomV3D71Texture *root, BroadcomV3D71Copy *copy, enum BroadcomV3D71PartKind kind, const struct BroadcomV3D71Miptree *tree,
                         BroadcomV3D71Memory *held, struct BroadcomV3D71Written part)
{
    uint8_t *const memory = held.contents;
    const NSUInteger w = root->_layout.blockWidth, h = root->_layout.blockHeight;
    const struct Compressed *c = compressed(root->_layout.format);
    if (videoIn(&root->_layout) != NULL) {
        putVideo(root, &tree->level[0], memory + BroadcomV3D71MiptreeOffset(tree, 0, 0, 0), part.y, part.height);
        return (uint64_t)root->_layout.width * part.height * tree->pixelBytes;
    }
    if (root->_layout.inTurns) {
        const NSUInteger level = part.level, bytes = sliceBytes(&root->_layout, level);
        if ([copy isWritingLevel:part.level slice:part.slice]) {
            return 0;
        }
        unpackTurns(&root->_layout, c, level, &tree->level[level], memory + BroadcomV3D71MiptreeOffset(tree, part.level, part.slice, 0),
                    root->_memory.bytes + root->_memoryOffset + levelOffset(&root->_layout, level) + bytes * part.slice);
        return (uint64_t)tree->level[level].width * tree->level[level].height * tree->pixelBytes;
    }
    if (isPairs(c)) {
        part.x = 0; // the pixels beside a pair have some of its colour
        part.width = (uint16_t)acrossLevel(&root->_layout, 0);
    }
    const MTLRegion region = MTLRegionMake3D(part.x * w, part.y * h, part.z, part.width * w, part.height * h, part.depth);
    struct BroadcomV3D71Part from;
    if (tree->level[0].tiling == kBroadcomV3D71Raster) { // a buffer's elements: the part has no room for how many there may be
        return [copy isWritingLevel:0 slice:0] ? 0 : moveElements(root, BroadcomV3D71IsCurved(root->_layout.format) == (copy == root->_copy), memory, YES);
    }
    if ([copy isWritingLevel:part.level slice:part.slice] || ![root part:&from kind:kind region:region level:part.level slice:part.slice]) {
        return 0;
    }
    if (isExtended(&root->_layout)) {
        const BOOL curved = BroadcomV3D71IsCurved(root->_layout.format) == (copy == root->_copy);
        struct BroadcomV3D71Written plane = part;
        plane.depth = 1;
        for (uint32_t z = 0; z < part.depth; z++) {
            plane.z = (uint16_t)(part.z + z);
            moveExtended(root, curved, &tree->level[part.level], memory + BroadcomV3D71MiptreeOffset(tree, part.level, part.slice, plane.z), plane, YES);
        }
        return (uint64_t)part.width * part.height * part.depth * tree->pixelBytes;
    }
    uint8_t *lines = NULL;
    if (from.blockRows != 0) {
        // a stencil's blocks are not in the places that a copy's are
        lines = malloc(from.width * from.height * from.pixelBytes);
        if (lines == NULL) {
            return 0;
        }
        const struct BroadcomV3D71Part between = {.bytes = lines, .pixelBytes = from.pixelBytes, .rowBytes = from.width * from.pixelBytes,
                                                  .width = from.width, .height = from.height, .depth = 1};
        BroadcomV3D71CopyPart(&between, &from);
        from = between;
    }
    if (isPairs(c)) {
        const struct BroadcomV3D71Part pairs = from;
        const NSUInteger first = part.y;
        putTogether(&root->_layout, &tree->level[0], memory + BroadcomV3D71MiptreeOffset(tree, 0, 0, 0), first, part.height, ^(uint32_t *to, NSUInteger y, uint16_t *room) {
            BroadcomV3D71PairLine(c->kind == kPairsColourFirst, to, pairs.bytes + (y - first) * pairs.rowBytes, (uint32_t)root->_layout.width, room);
        });
        return (uint64_t)root->_layout.width * part.height * tree->pixelBytes;
    }
    if (lines == NULL && c == NULL && unitCopies(root, tree, held, part, &from)) {
        return (uint64_t)part.width * part.height * tree->pixelBytes;
    }
    const struct BroadcomV3D71Rect rect = {part.x, part.y, part.width, part.height};
    const BOOL cached = root->_memory.programs && !root->_memory.uncached;
    for (uint32_t z = 0; z < part.depth; z++) {
        if (c != NULL && c->unpacked != 0) {
            unpackPart(root, c, &tree->level[part.level], memory + BroadcomV3D71MiptreeOffset(tree, part.level, part.slice, part.z + z), part,
                       from.bytes + z * from.imageBytes, from.rowBytes);
            continue;
        }
        BroadcomV3D71MoveRectOf(&tree->level[part.level], tree->pixelBytes, rect, from.bytes + z * from.imageBytes, from.rowBytes,
                                memory + BroadcomV3D71MiptreeOffset(tree, part.level, part.slice, part.z + z), YES, cached);
    }
    free(lines);
    return (uint64_t)part.width * part.height * part.depth * tree->pixelBytes;
}

/// Whether a texture is one level of one slice
static BOOL isWhole(BroadcomV3D71Texture *root)
{
    return root->_layout.levels == 1 && root->_layout.slices == 1;
}

/// Before the bytes of a heap's texture are read or written: what others over the same bytes have in their copies alone
static void bringBeside(BroadcomV3D71Texture *root, BOOL covered)
{
    if (root->_heap != nil && root->_copy != nil && atomic_load(&root->_copy->_beside)) {
        [root->_heap bringRowsBeside:root->_copy covered:covered];
    }
}

/// A number, for BroadcomV3D71LearnShape, of textures like this one that the CPU fills past their rows
static uint32_t straightShape(BroadcomV3D71Texture *root)
{
    return BroadcomV3D71ShapeOf(root->_layout.width, root->_layout.height, root->_descriptor.pixelFormat, 64 + root->_layout.depth);
}

- (BOOL)updateSampled
{
    return [self updateSampledIn:NULL];
}

- (BroadcomV3D71Copy *)copyForSampling
{
    return copyOf(self);
}

- (BOOL)hasMemoryAlone
{
    BroadcomV3D71Texture *root = [self root];
    return root->_buffer == nil && root->_heap == nil && root->_surface == NULL;
}

- (BOOL)lacksByCells
{
    BroadcomV3D71Texture *root = [self root];
    const struct Layout *l = &root->_layout;
    return root->_copy != nil && root->_stencils == nil && root->_buffer == nil && !root.memoryless && l->levels == 1 && l->slices == 1 && l->samples == 1 && l->blockWidth <= 1 && !l->inTurns
        && videoIn(l) == NULL && !isExtended(l) && !isDeep(root) && root->_descriptor.textureType != MTLTextureTypeTextureBuffer
        && MAX(l->width, l->height) <= kBroadcomV3D71MostCells * kBroadcomV3D71Cell;
}

/// With both locks: the cells that are old of a copy that notes what it lacks, and those that it lacks already
static struct BroadcomV3D71Cells oldCells(BroadcomV3D71Texture *root, BroadcomV3D71Copy *own, uint64_t changes, struct BroadcomV3D71Writes writes, BOOL doubtful)
{
    struct BroadcomV3D71Cells old = own->_lacking->lacks;
    if (!doubtful && [own lacksPartsOf:changes writes:writes]) {
        for (unsigned i = 0; i < own->_written.count; i++) {
            const struct BroadcomV3D71Written *part = &own->_written.parts[i];
            BroadcomV3D71AddCells(&old, part->x, part->y, (uint32_t)part->x + part->width, (uint32_t)part->y + part->height);
        }
    } else {
        BroadcomV3D71AddCells(&old, 0, 0, (uint32_t)root->_layout.width, (uint32_t)root->_layout.height);
    }
    return old;
}

/// With both locks: these count as lacking from here on
static void takesOldAsLacking(BroadcomV3D71Texture *root, BroadcomV3D71Copy *own, uint64_t changes, struct BroadcomV3D71Writes writes, BOOL doubtful)
{
    const struct BroadcomV3D71Cells old = oldCells(root, own, changes, writes, doubtful);
    if (own->_made == UINT64_MAX && own->_drawn) {
        own->_drawn = NO;
        BroadcomV3D71LearnShape(own->_shape, YES);
    }
    own->_zeros = NO;
    [own makesParts:NO of:changes writes:writes];
    own->_lacking->lacks = old;
}

/// With both locks: is there anything that a job would have to make?
static BOOL isOld(BroadcomV3D71Texture *root, BroadcomV3D71Copy *own, uint64_t *changes, struct BroadcomV3D71Writes *writes, BOOL *doubtful)
{
    *changes = atomic_load(&own->_changes);
    *writes = BroadcomV3D71WritesOf(root->_surface);
    *doubtful = [own isDoubtful];
    return own->_made != *changes || !BroadcomV3D71SameWrites(own->_writes, *writes) || *doubtful;
}

- (BOOL)copyIsCurrent
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = copyOf(self);
    uint64_t changes;
    struct BroadcomV3D71Writes writes;
    BOOL doubtful;
    os_unfair_lock_lock(&own->_making);
    os_unfair_lock_lock(&own->_lock);
    const BOOL current = [own held] != nil && root->_buffer == nil && !isOld(root, own, &changes, &writes, &doubtful) && (own->_lacking == NULL || BroadcomV3D71NoCells(&own->_lacking->lacks));
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
    return current;
}

- (uint64_t)oldBytesIn:(const struct BroadcomV3D71Cells *)cells
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = copyOf(self);
    uint64_t changes, bytes = 0;
    struct BroadcomV3D71Writes writes;
    BOOL doubtful;
    os_unfair_lock_lock(&own->_making);
    os_unfair_lock_lock(&own->_lock);
    const BOOL held = [own held] != nil, old = isOld(root, own, &changes, &writes, &doubtful);
    if (held && own->_lacking != NULL && own == root->_copy) { // as -makesRight:of:
        struct BroadcomV3D71Cells get = old ? oldCells(root, own, changes, writes, doubtful) : own->_lacking->lacks;
        if (cells != NULL) {
            BroadcomV3D71MeetCells(&get, cells);
        }
        bytes = (uint64_t)BroadcomV3D71CountCells(&get) * kBroadcomV3D71Cell * kBroadcomV3D71Cell * root->_layout.pixelBytes;
    } else if (held && (old || root->_buffer != nil)) {
        if (root->_buffer == nil && !doubtful && [own lacksPartsOf:changes writes:writes]) {
            for (unsigned i = 0; i < own->_written.count; i++) {
                const struct BroadcomV3D71Written *part = &own->_written.parts[i];
                bytes += (uint64_t)part->width * part->height * part->depth * root->_layout.pixelBytes;
            }
        } else {
            bytes = own->_tree.bytes;
        }
    }
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
    return bytes;
}

- (BOOL)notesWhatItLacks
{
    BroadcomV3D71Copy *own = copyOf(self);
    os_unfair_lock_lock(&own->_lock);
    const BOOL notes = own->_lacking != NULL;
    os_unfair_lock_unlock(&own->_lock);
    return notes;
}

- (BOOL)oldIsLacking
{
    BROADCOMV3D71_PACE(Tracks);
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_copy;
    uint64_t changes;
    struct BroadcomV3D71Writes writes;
    BOOL doubtful;
    os_unfair_lock_lock(&own->_making);
    os_unfair_lock_lock(&own->_lock);
    const BOOL can = [own beginsToLack];
    if (can && isOld(root, own, &changes, &writes, &doubtful)) {
        takesOldAsLacking(root, own, changes, writes, doubtful);
    }
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
    return can;
}

- (void)drew:(const struct BroadcomV3D71Cells *)cells whole:(const struct BroadcomV3D71Cells *)whole by:(uint32_t)parts stored:(BOOL)stored asked:(BOOL)asked
{
    BROADCOMV3D71_PACE(Drew);
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    struct BroadcomV3D71Lacking *l = own->_lacking;
    if (stored) {
        BroadcomV3D71TakeCells(&l->lacks, whole);
    } else {
        BroadcomV3D71JoinCells(&l->lacks, cells);
    }
    BroadcomV3D71TakeCells(&l->left, cells);
    if (asked) {
        BroadcomV3D71TakeCells(&l->now, cells);
    } else {
        BroadcomV3D71JoinCells(&l->now, cells);
    }
    l->passes += parts;
    l->drawn += BroadcomV3D71CountCells(cells) * 2 * parts / (parts + 1); // as if each of them drew half of what the one before did, and as much beside it
    if (l->passes >= 64) { // the last ones count more
        l->passes /= 2;
        l->drawn /= 2;
    }
    os_unfair_lock_unlock(&own->_lock);
}

- (BOOL)isAheadIn:(const struct BroadcomV3D71Cells *)cells
{
    BROADCOMV3D71_PACE(Tracks);
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_making); // not while another thread still makes them
    os_unfair_lock_lock(&own->_lock);
    const BOOL can = [own beginsToLack];
    if (can && cells != NULL) {
        own->_lacking->ahead = *cells;
        BroadcomV3D71JoinCells(&own->_lacking->lacks, cells);
    } else if (can) {
        memset(&own->_lacking->ahead, 0, sizeof(own->_lacking->ahead));
    }
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
    return can;
}

/// V3DCOPIED=2, for tools: from the first command buffer on
- (BOOL)sparesCopy
{
    enum { kLeast = 3 }; // pictures
    static BOOL always;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DCOPIED");
        always = said != NULL && atoi(said) == 2;
    });
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    const BOOL spares = own->_lacking != NULL && own->_lacking->pictures >= kLeast && own->_lacking->won > 0;
    os_unfair_lock_unlock(&own->_lock);
    return always || spares;
}

- (uint32_t)cellsOfPass
{
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    const uint32_t cells = own->_lacking != NULL && own->_lacking->passes != 0 ? own->_lacking->drawn / own->_lacking->passes : 0;
    os_unfair_lock_unlock(&own->_lock);
    return cells;
}

- (void)passes:(uint32_t)parts took:(uint32_t)microseconds
{
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    own->_passTook = MAX(MAX(microseconds / parts, own->_passTook - own->_passTook / 4), 1u); // soon more, and slowly less
    os_unfair_lock_unlock(&own->_lock);
}

- (uint32_t)timeOfPass
{
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    const uint32_t took = own->_passTook;
    os_unfair_lock_unlock(&own->_lock);
    return took;
}

// What a buffer left is judged when the next one that drew into the texture ends: until then others have read what they wanted of it
- (void)bufferEnds
{
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    struct BroadcomV3D71Lacking *l = own->_lacking;
    if (l != NULL) {
        if (l->storing > 0) {
            // No more than four pictures count: what is read changes, as when somebody begins to record the screen
            l->won = MAX(MIN(l->won + l->storing - l->missed, 4 * l->storing), -4 * l->storing);
            l->pictures++;
        }
        l->storing = BroadcomV3D71TakesToStore(&l->now);
        l->missed = 0;
        BroadcomV3D71JoinCells(&l->left, &l->now);
        memset(&l->now, 0, sizeof(l->now));
    }
    os_unfair_lock_unlock(&own->_lock);
}

/// With both locks, of which it leaves one, of a copy that notes what it lacks: makes right what a job reads. YES: there was something
- (BOOL)makesRight:(const struct BroadcomV3D71Cells *)cells of:(BroadcomV3D71Copy *)own
{
    uint64_t changes;
    struct BroadcomV3D71Writes writes;
    BOOL doubtful;
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (isOld(self, own, &changes, &writes, &doubtful)) {
        takesOldAsLacking(self, own, changes, writes, doubtful);
    }
    struct BroadcomV3D71Lacking *l = own->_lacking;
    struct BroadcomV3D71Cells get = l->lacks, missed = l->left;
    if (cells != NULL) {
        BroadcomV3D71MeetCells(&get, cells);
        BroadcomV3D71MeetCells(&missed, cells);
    }
    l->missed += BroadcomV3D71TakesToMake(self, &missed);
    BroadcomV3D71TakeCells(&l->left, &missed);
    // The GPU makes whole groups of tiles: not where it would spoil what only the copy has
    const BOOL byGroups = BroadcomV3D71NoCells(&l->ahead) && own->_runningCount == 0;
    BroadcomV3D71TakeCells(&get, &l->ahead);
    if (BroadcomV3D71NoCells(&get)) {
        os_unfair_lock_unlock(&own->_lock);
        return NO;
    }
    BroadcomV3D71TakeCells(&l->lacks, &get);
    own->_madeMeanwhile = own->_madeMeanwhile || own->_storing != 0;
    BroadcomV3D71Memory *copy = [own held];
    const struct BroadcomV3D71Miptree tree = own->_tree;
    os_unfair_lock_unlock(&own->_lock);
    // (With _making held until it is done, as when the CPU does it: another thread that is about to draw some of the copy early, or to write it with a kernel, waits)
    const uint32_t areas = BroadcomV3D71CountCells(&get);
    const uint64_t processor = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const char *why = byGroups ? BroadcomV3D71WhyLate(self, &get) : "busy";
    if (why == NULL && BroadcomV3D71MakesByGPU(self, &get)) {
        os_unfair_lock_lock(&own->_lock);
        own->_seenNow = NO;
        os_unfair_lock_unlock(&own->_lock);
        BroadcomV3D71SaysCopy(self, YES, "sooner", (uint64_t)areas * kBroadcomV3D71Cell * kBroadcomV3D71Cell * tree.pixelBytes, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - processor);
        return YES;
    }
    why = why ?: BroadcomV3D71WhyNotByGPU(self, &get);
    if (_surface != NULL) {
        IOSurfaceLock(_surface, kIOSurfaceLockReadOnly, NULL);
    }
    [own cpuBegins];
    uint64_t copied = 0;
    const uint32_t width = (uint32_t)_layout.width, height = (uint32_t)_layout.height;
    for (struct BroadcomV3D71Box box; BroadcomV3D71NextCells(&get, &box);) {
        if (box.left < width && box.top < height) {
            copied += copyPart(self, own, kBroadcomV3D71Pixels, &tree, copy, (struct BroadcomV3D71Written){
                .x = box.left, .y = box.top, .width = (uint16_t)(MIN(box.right, width) - box.left), .height = (uint16_t)(MIN(box.bottom, height) - box.top), .depth = 1});
        }
    }
    [copy cpuWrote:NSMakeRange(0, tree.bytes)];
    if (_surface != NULL) {
        IOSurfaceUnlock(_surface, kIOSurfaceLockReadOnly, NULL);
    }
    const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - processor;
    BroadcomV3D71CopiedByProcessor(self, areas, took);
    BroadcomV3D71SaysCopy(self, NO, why, copied, took);
    BroadcomV3D71PaceCounts(kPaceCopied, copied);
    perfNote(_device, kMadeDrawn, copied, began, self);
    return YES;
}

// What another program drew into a surface, or a decoder, and what the program itself put into the rows of a texture: the GPU makes the copy for sampling of it, by a pass without a draw that loads the rows and stores the copy. (The processor
// takes 11 us for 64 x 64 pixels and is busy with it, the GPU 2.7.) For that the surface's memory gets an address for the GPU, which it otherwise has only if it is drawn into. The pass
// is waited for here, before the one that samples the copy, and the command buffer counts the surface as in use until it is done.
enum FillNot { kFillOff, kFillSmall, kFillShape, kFillRows, kFillParts, kFillBusy, kFillMost, kFillNoAddress, kFillFailed, kFillLate, kFillNots };
static _Atomic uint64_t fillCount, fillBytes, fillNanoseconds, fillWorked, fillMaps, fillMapNanoseconds, fillGone; // for perfSays()
static _Atomic uint64_t fillNotCount[kFillNots], fillNotBytes[kFillNots];

/// From how many bytes on; 0: never. V3DFILL=0 or v3dfill=0: never; V3DFILL=n: from n bytes on. By itself from half a megabyte on, so that both planes of a film of 1920 x 1080 go by the GPU: its
/// colours, of 8 bits, are 960 x 540 pixels of two bytes, 1,036,800 bytes in 15 x 9 areas of 64 x 64 pixels. By the numbers of BroadcomV3D71Together.m these take the processor 135 x 11 us = 1.5 ms (less
/// if its time goes by the bytes, of which an area has half as many here as in a window), and the GPU 100 us + 135 x 2.75 us = 0.5 ms, in which the processor is free. The smallest picture of four bytes a
/// pixel, 512 x 256, has 32 areas: 0.35 ms and 0.19.
static NSUInteger fillsLeast(void)
{
    static NSUInteger least;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DFILL");
        const long number = said != NULL ? atol(said) : 1;
        least = !BroadcomV3D71IsOn("V3DFILL", "v3dfill=0") ? 0 : number > 1 ? (NSUInteger)number : 1 << 19;
    });
    return least;
}

/// How much of the program's own memory may have addresses for the GPU before a surface gets none for its copy, unless others give theirs back: what is drawn into must always find some of the 4 GiB, and the pages
/// are held in place
static NSUInteger fillsMost(void)
{
    static NSUInteger most;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DFILLMOST"); // for tools
        most = said != NULL ? (NSUInteger)atol(said) : (NSUInteger)MIN(1ull << 30, NSProcessInfo.processInfo.physicalMemory / 8);
    });
    return most;
}

/// The same in one word, for a picture that is told (BroadcomV3D71SaysCopy())
static const char *const kFillWords[kFillNots] = {"off", "small", "shape", "rows", "parts", "busy", "full", "unmapped", "failed", "late"};
static _Thread_local const char *gFillWord; // of the last one that the GPU did not make

static _Atomic uint64_t fillOwn, fillOwnBytes; // of the program's own textures, which else count nowhere here

static BOOL fillsNot(BroadcomV3D71Texture *root, enum FillNot why, uint64_t bytes)
{
    gFillWord = kFillWords[why];
    if (root->_surface == NULL) {
        return NO;
    }
    atomic_fetch_add_explicit(&fillNotCount[why], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&fillNotBytes[why], bytes, memory_order_relaxed);
    return NO;
}

/// Whether these parts of a texture are all of it: a program that writes all of its texture at once writes a part, too
static BOOL isAllOf(BroadcomV3D71Texture *root, const struct BroadcomV3D71Written *parts, unsigned count)
{
    const struct Layout *const l = &root->_layout;
    return count == 1 && l->levels == 1 && l->slices == 1 && parts[0].x == 0 && parts[0].y == 0 && parts[0].z == 0 && parts[0].width == l->width && parts[0].height == l->height && parts[0].depth == MAX(l->depth, 1u);
}

/// With the copy's _making and without its _lock, and after what changes the surface from here on counts for the next time. `parts`: only some of it is old. `busy`: a job writes some of
/// the copy now. NO: nothing has been done, or nothing that the processor does not write over
static BOOL fills(BroadcomV3D71Texture *root, BroadcomV3D71Copy *own, BOOL parts, BOOL busy)
{
    const uint64_t bytes = (uint64_t)root->_layout.width * root->_layout.height * root->_layout.pixelBytes;
    const NSUInteger least = fillsLeast();
    if (least == 0 || bytes < least) {
        return fillsNot(root, least == 0 ? kFillOff : kFillSmall, bytes);
    }
    if (own != root->_copy || !BroadcomV3D71CouldMakeByGPU(root)) {
        return fillsNot(root, kFillShape, bytes);
    }
    if (parts || busy) {
        return fillsNot(root, parts ? kFillParts : kFillBusy, bytes);
    }
    if (own->_noAddressUntil != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < own->_noAddressUntil) {
        return fillsNot(root, kFillNoAddress, bytes);
    }
    // Whoever made the surface chose where its planes begin and how far its rows are from each other. (Before there is an address, for which its pages would be held for nothing: that
    // begins as far behind a page as the bytes do)
    BroadcomV3D71Memory *const memory = root->_memory;
    const NSUInteger row = rowBytes(&root->_layout, 0);
    struct BroadcomV3D71Cells all = {0};
    BroadcomV3D71AddCells(&all, 0, 0, (uint32_t)root->_layout.width, (uint32_t)root->_layout.height);
    if (((uintptr_t)memory.contents + root->_memoryOffset) % 64 != 0 || row % root->_layout.pixelBytes != 0 || row >= 1 << 20) {
        return fillsNot(root, kFillRows, bytes);
    }
    const char *const late = BroadcomV3D71WhyLate(root, &all);
    if (late != NULL) {
        fillsNot(root, kFillLate, bytes);
        gFillWord = late;
        return NO;
    }
    const uint64_t maps = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const BOOL had = memory.mapped || !memory.programs; // (the driver's own memory has its address from the start, or gets it as it is asked for)
    if (!had) {
        NSUInteger gone = 0;
        const BOOL room = [root->_device.surfaces makesRoomFor:memory.length below:fillsMost() device:root->_device gone:&gone];
        atomic_fetch_add_explicit(&fillGone, gone, memory_order_relaxed);
        if (!room) {
            return fillsNot(root, kFillMost, bytes);
        }
    }
    const uint64_t address = [memory beginsCopying]; // and nobody else gets to know it
    if (address == 0) {
        // (each try is calls of the kext, and lets go of others' copies to make room: one a second)
        own->_noAddressUntil = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kRestSecond;
        return fillsNot(root, kFillNoAddress, bytes);
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (!had) {
        atomic_fetch_add_explicit(&fillMaps, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&fillMapNanoseconds, began - maps, memory_order_relaxed);
    }
    const BOOL reaches = address + root->_memoryOffset + row * root->_layout.height <= 1ull << 32, made = reaches && BroadcomV3D71MakesByGPU(root, &all);
    [memory endsCopying];
    if (!made) { // no memory for the job, for one: the next time it may go
        return fillsNot(root, reaches ? kFillFailed : kFillRows, bytes);
    }
    const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
    if (root->_surface != NULL) {
        atomic_fetch_add_explicit(&fillCount, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&fillBytes, bytes, memory_order_relaxed);
        atomic_fetch_add_explicit(&fillNanoseconds, took, memory_order_relaxed);
        atomic_fetch_add_explicit(&fillWorked, 1000ull * BroadcomV3D71BroughtIn(), memory_order_relaxed);
    } else {
        atomic_fetch_add_explicit(&fillOwn, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&fillOwnBytes, bytes, memory_order_relaxed);
    }
    BroadcomV3D71SaysCopy(root, YES, "sooner", bytes, took);
    return YES;
}

/// For the log: what the GPU copied of surfaces since the last time, and what it did not, and why. Nil: nothing
static NSString *fillsText(double seconds)
{
    static const char *const why[kFillNots] = {"it is off", "small", "a format or a shape that such a pass does not take", "rows that do not lie as the GPU needs them", "only parts were old", "a job wrote into the copy",
                                               "too much memory has addresses already", "the kext gave it no address", "the pass did not go", "the last ones took the GPU longer than the CPU"};
    const uint64_t n = atomic_exchange(&fillCount, 0), bytes = atomic_exchange(&fillBytes, 0), took = atomic_exchange(&fillNanoseconds, 0), worked = atomic_exchange(&fillWorked, 0), maps = atomic_exchange(&fillMaps, 0),
                   mapped = atomic_exchange(&fillMapNanoseconds, 0), gone = atomic_exchange(&fillGone, 0);
    NSMutableString *text = [NSMutableString stringWithFormat:@"v3dfill: surfaces copied by the GPU in %.1f s: %llu, %.1f MB/s, %.2f ms each, of which the GPU worked %.2f; %llu got an address, %.2f ms each, and %llu gave theirs back; by the CPU:",
                                                              seconds, n, (double)bytes / seconds / 1e6, n != 0 ? (double)took / (double)n / 1e6 : 0, n != 0 ? (double)worked / (double)n / 1e6 : 0, maps, maps != 0 ? (double)mapped / (double)maps / 1e6 : 0, gone];
    BOOL any = n != 0 || maps != 0 || gone != 0;
    uint64_t rests[3];
    BroadcomV3D71RestCounts(rests);
    if (rests[0] != 0) {
        any = YES;
        [text appendFormat:@" (since the program began: passes that failed %llu, copies by the CPU instead %llu, rests %llu)", rests[0], rests[1], rests[2]];
    }
    for (unsigned k = 0; k < kFillNots; k++) {
        const uint64_t count = atomic_exchange(&fillNotCount[k], 0), of = atomic_exchange(&fillNotBytes[k], 0);
        if (count != 0) {
            any = YES;
            [text appendFormat:@" %llu, %.1f MB/s (%s);", count, (double)of / seconds / 1e6, why[k]];
        }
    }
    const uint64_t mine = atomic_exchange(&fillOwn, 0), of = atomic_exchange(&fillOwnBytes, 0);
    if (mine != 0) {
        any = YES;
        [text appendFormat:@" beside these the GPU copied %llu of this program's own textures, %.1f MB/s;", mine, (double)of / seconds / 1e6];
    }
    double last[3];
    if (any && BroadcomV3D71SoonerLasts(last)) {
        [text appendFormat:@" the GPU's last ones waited %.2f ms and took %.1f us for 64 x 64 pixels", last[0] / 1e3, last[1]];
    }
    return any ? text : nil;
}

void BroadcomV3D71AddressCounts(uint64_t counts[2])
{
    counts[0] = atomic_load(&fillMaps);
    counts[1] = atomic_load(&fillGone);
}

void BroadcomV3D71FillCounts(uint64_t counts[10])
{
    _Static_assert(1 + kFillFailed + 1 == 10, "BroadcomV3D71Texture.h, tools/fill.m and tools/fillonpi.m have room for these. A later reason has a count of its own: BroadcomV3D71SoonerCounts()");
    counts[0] = atomic_load(&fillCount);
    for (unsigned k = 0; k <= kFillFailed; k++) {
        counts[1 + k] = atomic_load(&fillNotCount[k]);
    }
}

- (void)keepsCopy:(BOOL)begins
{
    BroadcomV3D71Copy *const own = copyOf(self);
    if (begins) {
        os_unfair_lock_lock(&own->_making);
        atomic_fetch_add(&own->_wanted, 1);
        os_unfair_lock_unlock(&own->_making);
    } else {
        atomic_fetch_add(&own->_wanted, -1);
    }
}

- (BOOL)updateSampledIn:(const struct BroadcomV3D71Cells *)cells
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = copyOf(self);
    const enum BroadcomV3D71PartKind kind = sampledPart(self);
    bringBeside(root, NO);
    os_unfair_lock_lock(&own->_making); // which waits for another thread that makes the copy: this job needs it too
    if (atomic_load(&own->_wanted) != 0) { // -keepsCopy:
        os_unfair_lock_unlock(&own->_making);
        return NO;
    }
    os_unfair_lock_lock(&own->_lock);
    // rows are read below: with what kernels wrote
    if (atomic_load(&own->_owes) && (own->_made != atomic_load(&own->_changes) || (own->_lacking != NULL && !BroadcomV3D71NoCells(&own->_lacking->lacks)))) {
        os_unfair_lock_unlock(&own->_lock);
        [root bringRowsOf:own];
        os_unfair_lock_lock(&own->_lock);
    }
    own->_straight = NO;
    BroadcomV3D71Memory *copy = [own held];
    if (copy != nil && own->_lacking != NULL && own == root->_copy) {
        const BOOL made = [root makesRight:cells of:own];
        os_unfair_lock_unlock(&own->_making);
        return made;
    }
    // Both from before the pixels are read: what changes them meanwhile counts for the next time. What another program does to a surface is
    // known by its locks; what a program writes into the buffer under a texture is not told, and that copy is made anew every time.
    const uint64_t changes = atomic_load(&own->_changes);
    const struct BroadcomV3D71Writes writes = BroadcomV3D71WritesOf(root->_surface);
    const BOOL doubtful = [own isDoubtful];
    if (copy == nil || (own->_made == changes && BroadcomV3D71SameWrites(own->_writes, writes) && !doubtful && root->_buffer == nil)) {
        os_unfair_lock_unlock(&own->_lock);
        os_unfair_lock_unlock(&own->_making);
        return NO;
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const unsigned why = own->_made == UINT64_MAX ? kMadeFirst : own->_made != changes ? kMadeDrawn : root->_buffer != nil ? kMadeBuffer : kMadeSurface;
    if (why == kMadeFirst && own->_drawn) {
        own->_drawn = NO;
        BroadcomV3D71LearnShape(own->_shape, YES);
    }
    if (why == kMadeFirst && isWhole(root)) { // such textures are sampled after all: the next one is written past its rows again
        const uint8_t writer = atomic_load_explicit(&own->_writer, memory_order_relaxed);
        const uint32_t shape = straightShape(root);
        if ((writer == kBroadcomV3D71Program || writer == kBroadcomV3D71FromBuffer) && BroadcomV3D71WasUnused(shape)) {
            BroadcomV3D71LearnShape(shape, YES);
        }
    }
    // A glyph into an atlas of 4 MB: the glyph, if that is all that changed since the copy was made
    const BOOL parts = root->_buffer == nil && !doubtful && [own lacksPartsOf:changes writes:writes];
    struct BroadcomV3D71Written lacks[sizeof(own->_written.parts) / sizeof(own->_written.parts[0])];
    const unsigned lacking = parts ? own->_written.count : 0;
    memcpy(lacks, own->_written.parts, lacking * sizeof(lacks[0]));
    const struct BroadcomV3D71Miptree tree = own->_tree;
    // Nobody has written the texture: zeros, and of a heap's whatever is there, as Metal says. No rows are read for that. (Not so if something at the same place of the heap was written since, or may have been before:
    // MoltenVK draws into a texture of three dimensions through one of several slices over the same memory.)
    // (By who wrote it, not by the changes alone: a pass that stores into the copy as well changes nothing for it, and when that copy is given back, as nobody has sampled it for five seconds,
    // the next one is made here. A window at rest that Core Animation keeps as one picture would be transparent from then on.)
    const BOOL blank = why == kMadeFirst && canOweRows(root) && own->_runningCount == 0
        && atomic_load_explicit(&own->_writer, memory_order_relaxed) == kBroadcomV3D71Nobody && changes == 0 && !atomic_load(&own->_beside);
    const BOOL zeros = own->_zeros || root->_heap != nil;
    own->_zeros = NO;
    const BOOL busy = own->_runningCount != 0 || own->_storing != 0;
    [own makesParts:parts of:changes writes:writes];
    os_unfair_lock_unlock(&own->_lock);

    if (blank) {
        if (!zeros) {
            memset(copy.contents, 0, tree.bytes);
            [copy cpuWrote:NSMakeRange(0, tree.bytes)];
        }
        os_unfair_lock_unlock(&own->_making);
        return YES;
    }
    if (fills(root, own, parts && !isAllOf(root, lacks, lacking), busy)) {
        os_unfair_lock_lock(&own->_lock);
        own->_seenNow = NO; // what the CPU's caches have of the copy is older
        os_unfair_lock_unlock(&own->_lock);
        os_unfair_lock_unlock(&own->_making);
        return YES;
    }
    // also of a texture over a buffer that is a surface's memory: a camera or a decoder may have written it, past this CPU's caches
    const IOSurfaceRef surface = root->_surface ?: ((BroadcomV3D71Buffer *)root->_buffer).iosurface;
    const uint64_t processor = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (surface != NULL) {
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    }
    uint64_t copied = 0;
    [own cpuBegins];
    for (unsigned i = 0; i < lacking; i++) {
        copied += copyPart(root, own, kind, &tree, copy, lacks[i]);
    }
    for (uint32_t level = 0; !parts && level < tree.levels; level++) {
        const uint32_t across = (uint32_t)acrossLevel(&root->_layout, level), down = (uint32_t)downLevel(&root->_layout, level), deep = tree.level[level].depth;
        for (uint32_t layer = 0; layer < tree.layers; layer++) {
            copied += copyPart(root, own, kind, &tree, copy, (struct BroadcomV3D71Written){
                .level = (uint16_t)level, .slice = (uint16_t)layer, .width = (uint16_t)across, .height = (uint16_t)down, .depth = (uint16_t)deep});
        }
    }
    [copy cpuWrote:NSMakeRange(0, tree.bytes)];
    if (surface != NULL) {
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    }
    const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - processor;
    if (!parts && root.lacksByCells) { // all of one that the GPU may make as well
        BroadcomV3D71CopiedByProcessor(root, (uint32_t)((root->_layout.width + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell * ((root->_layout.height + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell)), took);
    }
    os_unfair_lock_unlock(&own->_making);
    BroadcomV3D71SaysCopy(root, NO, gFillWord, copied, took);
    BroadcomV3D71PaceCounts(kPaceCopied, copied);
    perfNote(_device, why, copied, began, root);
    return YES;
}

/// Which of the root's levels and slices are this texture's: all, or a view's. A 3D texture has one slice, whose depth halves with
/// the levels.
- (struct BroadcomV3D71Range)range
{
    const BOOL deep = isDeep([self root]);
    return (struct BroadcomV3D71Range){
        .level = (uint32_t)_firstLevel, .levels = (uint32_t)_descriptor.mipmapLevelCount, .slice = deep ? 0 : (uint32_t)_firstSlice,
        .slices = (uint32_t)self.ownSlices,
    };
}

- (BOOL)isJustLevel:(NSUInteger)level slice:(NSUInteger)slice of:(BroadcomV3D71Texture *)target
{
    if (self.copyForSampling != target.copyForSampling || isDeep([self root])) {
        return NO;
    }
    const struct BroadcomV3D71Range own = [self range], its = [target range];
    return own.levels == 1 && own.slices == 1 && own.level == its.level + level && own.slice == its.slice + slice;
}

- (void)beginWriting
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_stencils != nil ? copyOf(self) : [self root]->_copy;
    os_unfair_lock_lock(&own->_making); // not while another thread still copies over them
    os_unfair_lock_lock(&own->_lock);
    [own beginsWriting:[self range]];
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
}

- (BOOL)isOnePicture
{
    BroadcomV3D71Texture *root = [self root];
    const struct Layout *l = &root->_layout;
    return root->_surface == NULL && root->_buffer == nil && root->_stencils == nil && l->samples == 1 && l->slices == 1
        && l->blockWidth <= 1 && !isDeep(root);
}

- (BOOL)getsCopyEarly
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    const MTLTextureUsage usage = root->_descriptor.usage;
    BroadcomV3D71Copy *own = root->_copy;
    const BOOL read = usage == MTLTextureUsageUnknown || (usage & MTLTextureUsageShaderRead) != 0;
    if (!read || ![self isOnePicture]) {
        atomic_store_explicit(&own->_noneEarly, read ? kBroadcomV3D71PassParts : kBroadcomV3D71PassUsage, memory_order_relaxed);
        return NO;
    }
    const uint32_t shape = BroadcomV3D71ShapeOf(root->_layout.width, root->_layout.height, root->_descriptor.pixelFormat, root->_layout.levels);
    os_unfair_lock_lock(&own->_lock);
    const BOOL has = [own held] != nil; // one that nothing samples any more
    own->_shape = shape;
    own->_drawn = own->_drawn || !has;
    os_unfair_lock_unlock(&own->_lock);
    struct BroadcomV3D71Sampled unused;
    if (has || !BroadcomV3D71IsSampledLater(shape) || [root sampled:&unused] == nil) {
        atomic_store_explicit(&own->_noneEarly, BroadcomV3D71WasUnused(shape) ? kBroadcomV3D71PassUnused : kBroadcomV3D71PassFirst, memory_order_relaxed);
        return NO;
    }
    os_unfair_lock_lock(&own->_lock);
    own->_early = YES;
    os_unfair_lock_unlock(&own->_lock);
    return YES;
}

- (BOOL)startsAfresh:(uint64_t *)changes
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_making); // not while another thread makes it
    os_unfair_lock_lock(&own->_lock);
    *changes = atomic_load(&own->_changes);
    const BOOL old = [own held] != nil && (own->_made != *changes || (own->_lacking != NULL && !BroadcomV3D71NoCells(&own->_lacking->lacks)));
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
    return old;
}

- (void)hasCopyOf:(uint64_t)changes width:(uint32_t)width height:(uint32_t)height level:(NSUInteger)level
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_copy;
    const uint16_t l = (uint16_t)(_firstLevel + level);
    const uint32_t across = (uint32_t)acrossLevel(&root->_layout, l), down = (uint32_t)downLevel(&root->_layout, l);
    const struct BroadcomV3D71Writes none = {0};
    os_unfair_lock_lock(&own->_lock);
    own->_drawn = NO;
    if (own->_lacking != NULL) { // (then there is one level, and no surface)
        if (own->_made != changes) {
            takesOldAsLacking(root, own, changes, none, NO);
        }
        struct BroadcomV3D71Cells has = {0};
        BroadcomV3D71AddCells(&has, 0, 0, width >= across ? width : width / kBroadcomV3D71Cell * kBroadcomV3D71Cell, height >= down ? height : height / kBroadcomV3D71Cell * kBroadcomV3D71Cell);
        BroadcomV3D71TakeCells(&own->_lacking->lacks, &has);
        os_unfair_lock_unlock(&own->_lock);
        return;
    }
    // A copy that lacked no more than parts still has the rest of the texture: strips beside the pass before this one, for instance. Without this the CPU
    // copies all but the corner that two passes have drawn, 4 MB for each picture of macOS's login window.
    if ([own lacksPartsOf:changes writes:none]) {
        [own hasPartsUpTo:width height:height level:l of:changes];
        os_unfair_lock_unlock(&own->_lock);
        return;
    }
    own->_made = changes;
    own->_written.count = 0;
    // a blur's levels are drawn one after the other: those that no pass has drawn yet
    for (uint16_t other = 0; other < root->_layout.levels; other++) {
        if (other != l) {
            const struct BroadcomV3D71Written all = {.level = other, .width = (uint16_t)acrossLevel(&root->_layout, other),
                                                     .height = (uint16_t)downLevel(&root->_layout, other), .depth = 1};
            [own wrote:all after:atomic_fetch_add(&own->_changes, 1) writes:none to:none alone:YES];
        }
    }
    if (width < across) {
        const struct BroadcomV3D71Written beside = {.level = l, .x = (uint16_t)width, .width = (uint16_t)(across - width), .height = (uint16_t)down, .depth = 1};
        [own wrote:beside after:atomic_fetch_add(&own->_changes, 1) writes:none to:none alone:YES];
    }
    if (height < down) {
        const struct BroadcomV3D71Written below = {.level = l, .y = (uint16_t)height, .width = (uint16_t)MIN(width, across), .height = (uint16_t)(down - height), .depth = 1};
        [own wrote:below after:atomic_fetch_add(&own->_changes, 1) writes:none to:none alone:YES];
    }
    os_unfair_lock_unlock(&own->_lock);
}

- (void)beginStoring
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_making); // not while another thread still makes it
    os_unfair_lock_lock(&own->_lock);
    own->_storing++;
    own->_seenNow = NO;
    os_unfair_lock_unlock(&own->_lock);
    os_unfair_lock_unlock(&own->_making);
}

// A thread that makes the copy for another queue's job meanwhile reads a few old pixels, the GPU stores the new ones into both, and the
// thread writes the old ones into the copy.
- (BOOL)endStoring
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Copy *own = [self root]->_copy;
    os_unfair_lock_lock(&own->_lock);
    const BOOL has = !own->_madeMeanwhile;
    if (--own->_storing == 0) {
        own->_madeMeanwhile = NO;
    }
    os_unfair_lock_unlock(&own->_lock);
    return has;
}

/// How a texture's rows get what a kernel wrote: V3DROWS=0: at once, always; 1: when they are asked for; 2, for tools: the same, and until then they are full
/// of 0xee, so that who forgets to ask is seen
static int rowsLater(void)
{
    static int how;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DROWS");
        how = BroadcomV3D71ListsFolder() != NULL ? 0 : said != NULL ? atoi(said) : 1; // (the files of jobs name the rows)
    });
    return how;
}

/// Whether the rows of a texture are its own alone (a heap's: until another texture is written there; and not where a buffer lies over them), pixel after pixel as the copy has them
static BOOL canOweRows(BroadcomV3D71Texture *root)
{
    const struct Layout *l = &root->_layout;
    return rowsLater() != 0 && root->_surface == NULL && root->_buffer == nil && !root->_memory.programs && root->_stencils == nil && l->samples == 1
        && l->blockWidth <= 1 && !l->inTurns && videoIn(l) == NULL && !isExtended(l) && root->_descriptor.textureType != MTLTextureTypeTextureBuffer
        && (root->_heap == nil || ![root->_heap hasBufferIn:NSMakeRange(root->_memoryOffset, root->_memoryLength)]);
}

/// These levels and slices from the copy into the rows; `erase`: 0xee into the rows. With the copy's _making
static uint64_t bring(BroadcomV3D71Texture *root, const struct BroadcomV3D71Miptree *tree, const uint8_t *copy, struct BroadcomV3D71Range range, BOOL erase)
{
    uint64_t taken = 0;
    for (uint32_t level = range.level; level < MIN(range.level + range.levels, tree->levels); level++) {
        const NSUInteger width = tree->level[level].width, height = tree->level[level].height, depth = tree->level[level].depth;
        for (uint32_t layer = range.slice; layer < MIN(range.slice + range.slices, tree->layers); layer++) {
            NSUInteger row = 0, image = 0;
            uint8_t *to = (uint8_t *)[root contentsOfRegion:MTLRegionMake3D(0, 0, 0, width, height, depth) level:level slice:layer rowBytes:&row
                                                 imageBytes:&image];
            for (uint32_t z = 0; to != NULL && z < depth; z++) {
                for (NSUInteger y = 0; erase && y < height; y++) {
                    memset(to + z * image + y * row, 0xee, width * tree->pixelBytes);
                }
                if (!erase) {
                    BroadcomV3D71Untile(tree, level, layer, z, copy, to + z * image, row);
                }
                taken += width * height * tree->pixelBytes;
            }
        }
    }
    return taken;
}

/// What brings the rows that a heap's texture owes when it is gone itself, and holds the copy until then. (Nothing here keeps the texture, which is just being let go of.) Nil: it owes none
static dispatch_block_t laterRows(BroadcomV3D71Texture *root)
{
    struct Piece { uint32_t level, layer, planes; uint8_t *to; NSUInteger row, image; };
    BroadcomV3D71Copy *const own = root->_copy;
    os_unfair_lock_lock(&own->_lock);
    const struct BroadcomV3D71Miptree tree = own->_tree;
    const BOOL has = [own held] != nil && !atomic_load(&own->_overwritten);
    NSMutableData *const pieces = has ? [NSMutableData data] : nil;
    for (unsigned k = 0; has && k < own->_owedCount; k++) {
        const struct BroadcomV3D71Range range = own->_owed[k];
        for (uint32_t level = range.level; level < MIN(range.level + range.levels, tree.levels); level++) {
            for (uint32_t layer = range.slice; layer < MIN(range.slice + range.slices, tree.layers); layer++) {
                struct Piece one = {level, layer, tree.level[level].depth, NULL, 0, 0};
                one.to = (uint8_t *)[root contentsOfRegion:MTLRegionMake3D(0, 0, 0, tree.level[level].width, tree.level[level].height, one.planes) level:level slice:layer rowBytes:&one.row
                                                imageBytes:&one.image];
                if (one.to != NULL) {
                    [pieces appendBytes:&one length:sizeof(one)];
                }
            }
        }
    }
    os_unfair_lock_unlock(&own->_lock);
    return pieces.length == 0 ? nil : ^{
        os_unfair_lock_lock(&own->_making);
        if (atomic_load(&own->_owes)) {
            os_unfair_lock_lock(&own->_lock);
            BroadcomV3D71Memory *const copy = atomic_load(&own->_overwritten) ? nil : [own held];
            os_unfair_lock_unlock(&own->_lock);
            if (copy != nil) {
                [own cpuBegins];
            }
            const struct Piece *const all = pieces.bytes;
            for (NSUInteger k = 0; copy != nil && k < pieces.length / sizeof(all[0]); k++) {
                for (uint32_t z = 0; z < all[k].planes; z++) {
                    BroadcomV3D71Untile(&tree, all[k].level, all[k].layer, z, copy.contents, all[k].to + z * all[k].image, all[k].row);
                }
            }
            atomic_store(&own->_owes, NO);
        }
        os_unfair_lock_unlock(&own->_making);
    };
}

- (void)bringRows
{
    [self bringRowsAllDrawn:NO];
}

- (void)bringRowsAllDrawn:(BOOL)all
{
    BroadcomV3D71Texture *root = [self root];
    bringBeside(root, all && isWhole(root) && !isDeep(root));
    [self bringOwnRows];
}

- (void)bringOwnRows
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_copy;
    if (own == nil || !atomic_load(&own->_owes)) {
        return;
    }
    os_unfair_lock_lock(&own->_making);
    [root bringRowsOf:own];
    os_unfair_lock_unlock(&own->_making);
}

- (void)bringRowsIfFree
{
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_copy;
    if (own != nil && os_unfair_lock_trylock(&own->_making)) {
        if (os_unfair_lock_trylock(&own->_lock)) { // with _making nobody has it for long; but this thread itself may have it
            os_unfair_lock_unlock(&own->_lock);
            [root bringRowsOf:own];
        }
        os_unfair_lock_unlock(&own->_making);
    }
}

static _Atomic uint64_t gRowsBrought; // bytes, for tools/uploads.m

void BroadcomV3D71RowsBrought(uint64_t counts[1])
{
    counts[0] = atomic_load(&gRowsBrought);
}

/// With the copy's _making, and without its _lock
- (void)bringRowsOf:(BroadcomV3D71Copy *)own
{
    struct BroadcomV3D71Range owed[sizeof(own->_owed) / sizeof(own->_owed[0])];
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *copy = [own held];
    const struct BroadcomV3D71Miptree tree = own->_tree;
    const unsigned count = atomic_exchange(&own->_overwritten, NO) || copy == nil ? 0 : own->_owedCount;
    memcpy(owed, own->_owed, sizeof(owed));
    own->_owedCount = 0;
    if (count != 0 && own->_straight) {
        BroadcomV3D71LearnShape(straightShape(self), NO); // its rows were wanted, and the copy was not
    }
    own->_straight = NO;
    os_unfair_lock_unlock(&own->_lock);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t taken = 0;
    if (count != 0) {
        [own cpuBegins];
    }
    for (unsigned k = 0; k < count; k++) {
        taken += bring(self, &tree, copy.contents, owed[k], NO);
    }
    atomic_store(&own->_owes, NO); // last: who sees it goes on without the lock
    if (taken != 0) {
        BroadcomV3D71PaceCounts(kPaceTaken, taken);
        atomic_fetch_add_explicit(&gRowsBrought, taken, memory_order_relaxed);
        perfNote(_device, kTakenBack, taken, began, self);
    }
}

/// Whether the CPU's own copies go past the rows: V3DSTRAIGHT=0 or the start argument v3dstraight=0: no; 2, for tools: also into small textures, and whatever became of the last one
static _Atomic BOOL gByRows; // for tools

+ (void)goByRows:(BOOL)rows
{
    atomic_store(&gByRows, rows);
}

static int goesPastRows(void)
{
    static int how;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DSTRAIGHT");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        how = said != NULL ? atoi(said) : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dstraight=0") == NULL;
    });
    return atomic_load_explicit(&gByRows, memory_order_relaxed) ? 0 : how;
}

BOOL BroadcomV3D71GoesPastRows(void)
{
    return goesPastRows() != 0;
}

/// Whether a new texture's rows are probably never touched: a large picture that functions read or write and no pass draws into. They are made when somebody asks for them
- (BOOL)rowsAreForNobody
{
    enum { kLeast = 1 << 20 }; // smaller memory comes from the pool
    const MTLTextureUsage usage = _descriptor.usage;
    return goesPastRows() != 0 && (_memoryLength > kLeast || goesPastRows() == 2) && (usage & (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)) != 0 && (usage & MTLTextureUsageRenderTarget) == 0
        && isWhole(self) && canOweRows(self) && _layout.blockWidth <= 1 && !hasStencilBlocks(&_layout) && compressed(_layout.format) == NULL;
}

// Without this a program's picture goes into the rows, from there into the copy when a kernel reads it, and what the kernel writes into the rows and from there to the program: four copies
// of each, two of them out of memory that no cache holds, and the rows of no use to anybody. In programs that filter photos a third of the time on a Raspberry Pi 5 is the CPU's copying then.
- (BOOL)movePastRows:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice lines:(const struct BroadcomV3D71Part *)lines cached:(BOOL)cached
           toTexture:(BOOL)toTexture by:(enum BroadcomV3D71Writer)writer
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    enum { kLeast = 65536 }; // bytes: a texture that small is written into its rows, whether it is sampled or not
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_copy;
    if (own == nil || (!toTexture && !atomic_load(&own->_owes)) || goesPastRows() == 0 || !canOweRows(root) || hasStencilBlocks(&root->_layout)
        || compressed(root->_layout.format) != NULL || lines->blockRows != 0 || lines->samples != 0 || lines->pixelBytes != root->_layout.pixelBytes
        || ![self hasRegion:region level:level slice:slice]) {
        return NO;
    }
    const struct BroadcomV3D71Rect rect = {(uint32_t)region.origin.x, (uint32_t)region.origin.y, (uint32_t)region.size.width, (uint32_t)region.size.height};
    const uint64_t bytes = (uint64_t)rect.width * rect.height * region.size.depth * lines->pixelBytes;
    const uint32_t l = (uint32_t)(_firstLevel + level), layer = isDeep(root) ? 0 : (uint32_t)(_firstSlice + slice);
    BOOL had = YES;
    if (toTexture) {
        const MTLTextureUsage usage = root->_descriptor.usage;
        const struct Layout *all = &root->_layout;
        if (!isWhole(root) || rect.x != 0 || rect.y != 0 || region.origin.z != 0 || rect.width != all->width || rect.height != all->height
            || region.size.depth != MAX(all->depth, (NSUInteger)1)) {
            return NO;
        }
        if (goesPastRows() != 2 && (bytes < kLeast || (usage != MTLTextureUsageUnknown && (usage & (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)) == 0)
                                    || BroadcomV3D71WasUnused(straightShape(root)))) {
            return NO;
        }
        os_unfair_lock_lock(&own->_lock);
        had = [own held] != nil;
        os_unfair_lock_unlock(&own->_lock);
        struct BroadcomV3D71Sampled unused;
        if ([root sampled:&unused] == nil) {
            return NO;
        }
        bringBeside(root, YES);
        writtenForOthers(root);
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&own->_making);
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *copy = [own held];
    const struct BroadcomV3D71Miptree tree = own->_tree;
    BOOL can = copy != nil && tree.level[0].tiling != kBroadcomV3D71Raster && tree.pixelBytes == lines->pixelBytes && l < tree.levels;
    if (can && toTexture) {
        // Not under a job that reads it now, which another thread has started: with the rows it keeps the picture that it began with. (One that starts from here on waits for _making.)
        can = canOweRows(root) && own->_runningCount == 0 && own->_storing == 0 && (own->_lacking == NULL || BroadcomV3D71NoCells(&own->_lacking->ahead)) && (!had || !BroadcomV3D71OthersRun());
        if (can) {
            own->_owedCount = 0; // all of it is new
            atomic_store(&own->_overwritten, NO);
            [own owesRows:(struct BroadcomV3D71Range){0, 1, 0, 1} of:root];
            [own makesParts:NO of:atomic_fetch_add(&own->_changes, 1) + 1 writes:BroadcomV3D71WritesOf(NULL)];
            own->_zeros = own->_drawn = NO;
            own->_straight = YES;
            atomic_store_explicit(&own->_writer, writer, memory_order_relaxed);
        }
    } else if (can) {
        const struct BroadcomV3D71Level *of = &tree.level[l];
        BOOL owed = NO;
        for (unsigned k = 0; k < own->_owedCount && !atomic_load(&own->_overwritten); k++) {
            const struct BroadcomV3D71Range r = own->_owed[k];
            owed = owed || (l >= r.level && l < r.level + r.levels && layer >= r.slice && layer < r.slice + r.slices);
        }
        can = owed && ![own isWritingLevel:l slice:layer] && own->_readPast + bytes <= (uint64_t)of->width * of->height * of->depth * tree.pixelBytes;
        own->_readPast += can ? bytes : 0;
    }
    os_unfair_lock_unlock(&own->_lock);
    const ptrdiff_t past = copy.past;
    for (NSUInteger z = 0; can && z < region.size.depth; z++) {
        BroadcomV3D71MoveRectPast(&tree.level[l], tree.pixelBytes, rect, lines->bytes + z * lines->imageBytes, lines->rowBytes,
                                (uint8_t *)copy.contents + BroadcomV3D71MiptreeOffset(&tree, l, layer, (uint32_t)(region.origin.z + z)), toTexture, cached && (toTexture || copy.cached),
                                  copy.cached ? &past : NULL);
    }
    if (can && toTexture && rowsLater() == 2) {
        bring(root, &tree, copy.contents, (struct BroadcomV3D71Range){0, 1, 0, 1}, YES);
    }
    os_unfair_lock_unlock(&own->_making);
    if (can) {
        perfNote(_device, toTexture ? kWrittenPast : kReadPast, bytes, began, root);
    }
    return can;
}

// The other levels and slices of the texture may have changed since the copy was made, and the texture has them as they are: a program
// loads one while a kernel writes another, or the pass that wrote this one has drawn into them. So they are not taken, and the copy does
// not count as having them: `_made` stays what it was before the job.
- (void)takeSampledBack
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Copy *own = root->_stencils != nil ? copyOf(self) : root->_copy;
    const struct BroadcomV3D71Range range = [self range];
    if (root->_layout.blockWidth > 1 || videoIn(&root->_layout) != NULL) {
        return; // nothing writes blocks, and the copy may have other bytes than they
    }
    os_unfair_lock_lock(&own->_making);
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *copy = [own held];
    const struct BroadcomV3D71Miptree itsTree = own->_tree, *const tree = &itsTree;
    [own endsWriting:range];
    // With the lock still held: a copy that owes nothing may be given up by another thread (-dropUnusedSince:), and then what the kernel wrote would be nowhere
    const BOOL later = copy != nil && tree->level[0].tiling != kBroadcomV3D71Raster && canOweRows(root) && [own owesRows:range of:root];
    os_unfair_lock_unlock(&own->_lock);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t taken = 0;
    if (later && rowsLater() == 2) {
        bring(root, tree, copy.contents, range, YES);
    }
    if (!later && copy != nil) {
        [own cpuBegins];
    }
    if (later) {
        // a filter's steps: the next one reads the copy, and nobody ever asks for the rows. They would be copied twice for each step, out of memory that no cache holds
    } else if (copy != nil && tree->level[0].tiling == kBroadcomV3D71Raster) {
        taken = moveElements(root, BroadcomV3D71IsCurved(_descriptor.pixelFormat), copy.contents, NO);
    } else if (copy != nil) {
        for (uint32_t level = range.level; level < MIN(range.level + range.levels, tree->levels); level++) {
            const NSUInteger width = tree->level[level].width, height = tree->level[level].height, depth = tree->level[level].depth;
            for (uint32_t layer = range.slice; layer < MIN(range.slice + range.slices, tree->layers); layer++) {
                if (isExtended(&root->_layout)) {
                    for (uint32_t z = 0; z < depth; z++) {
                        moveExtended(root, BroadcomV3D71IsCurved(_descriptor.pixelFormat), &tree->level[level],
                                     (uint8_t *)copy.contents + BroadcomV3D71MiptreeOffset(tree, level, layer, z),
                                     (struct BroadcomV3D71Written){.level = (uint16_t)level, .slice = (uint16_t)layer, .z = (uint16_t)z, .width = (uint16_t)width,
                                                                   .height = (uint16_t)height, .depth = 1}, NO);
                    }
                    taken += width * height * depth * tree->pixelBytes;
                    continue;
                }
                taken += bring(root, tree, copy.contents, (struct BroadcomV3D71Range){level, 1, layer, 1}, NO);
            }
        }
    }
    os_unfair_lock_unlock(&own->_making);
    if (_descriptor.textureType == MTLTextureTypeTextureBuffer) {
        [self writtenWithCopy:NO]; // there is none, but other textures may have the same memory
    }
    if (copy != nil) {
        [self writtenWithCopy:!isExtended(&root->_layout)]; // what the format does not hold is still in this copy
        if (!later) {
            BroadcomV3D71PaceCounts(kPaceTaken, taken);
            perfNote(_device, kTakenBack, taken, began, root);
        }
    }
}

- (BroadcomV3D71Memory *)sampledMemory
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    if (self.sampledInPlace) {
        return _memory;
    }
    BroadcomV3D71Copy *own = copyOf(self);
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *copy = [own held];
    os_unfair_lock_unlock(&own->_lock);
    return copy;
}

- (NSData *)sampledPixels:(NSString *__autoreleasing *)state
{
    BroadcomV3D71Texture *root = [self root];
    if (self.sampledInPlace) {
        *state = @"it has none: lookups read its own memory";
        return nil;
    }
    BroadcomV3D71Copy *own = copyOf(self);
    os_unfair_lock_lock(&own->_making); // (whoever makes the copy, or takes from it, is through)
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *const copy = [own held];
    const struct BroadcomV3D71Miptree tree = own->_tree;
    uint64_t changes;
    struct BroadcomV3D71Writes writes;
    BOOL doubtful;
    const BOOL old = isOld(root, own, &changes, &writes, &doubtful);
    const uint32_t lacks = own->_lacking != NULL ? BroadcomV3D71CountCells(&own->_lacking->lacks) : 0;
    os_unfair_lock_unlock(&own->_lock);
    const uint32_t level = (uint32_t)_firstLevel, slice = isDeep(root) ? 0 : (uint32_t)_firstSlice;
    const BOOL there = copy != nil && level < tree.levels && slice < tree.layers;
    NSMutableData *const pixels = there ? [NSMutableData dataWithLength:(NSUInteger)tree.level[level].width * tree.level[level].height * tree.pixelBytes] : nil;
    if (pixels != nil) {
        [own cpuBegins];
        BroadcomV3D71Untile(&tree, level, slice, 0, copy.contents, pixels.mutableBytes, (NSUInteger)tree.level[level].width * tree.pixelBytes);
    }
    os_unfair_lock_unlock(&own->_making);
    *state = pixels == nil ? @"there is none" : old ? @"which is OLDER than the texture" : lacks != 0 ? [NSString stringWithFormat:@"which LACKS %u areas of 64 x 64", lacks] : @"which is as the texture is";
    return pixels;
}

- (NSString *)sampledNote
{
    BroadcomV3D71Texture *root = [self root];
    BroadcomV3D71Memory *copy = self.sampledMemory;
    if (copy == nil || root->_descriptor.textureType == MTLTextureType3D || root.sampledInPlace
        || sampledPart(self) == kBroadcomV3D71Stencil) {
        return nil; // a stencil is not in lines
    }
    // every level of every slice: Core Animation's blurs draw into one level of a texture and sample the one above it
    NSMutableString *text = [NSMutableString string];
    const struct BroadcomV3D71Miptree *tree = &root->_copy->_tree;
    for (uint32_t layer = 0; layer < tree->layers; layer++) {
        for (uint32_t level = 0; level < tree->levels; level++) {
            struct BroadcomV3D71Picture picture;
            // the root's own levels and slices, not a view's
            const NSUInteger first = root->_firstLevel, slice = root->_firstSlice;
            if (first != 0 || slice != 0 || ![root picture:&picture atLevel:level slice:layer depthPlane:0]) {
                continue;
            }
            const struct BroadcomV3D71Level *l = &tree->level[level];
            [text appendFormat:@"sampled %llx %lx %lx %lx %lx %llx %x %x\n", picture.address, (unsigned long)picture.rowBytes,
                               (unsigned long)picture.width, (unsigned long)picture.height, (unsigned long)tree->pixelBytes,
                               copy.gpuAddress + BroadcomV3D71MiptreeOffset(tree, level, layer, 0), (unsigned)l->tiling,
                               l->paddedHeight];
        }
    }
    return text;
}

- (void)cutFromBuffer:(BroadcomV3D71Buffer *)buffer
{
    _buffer = buffer;
    _descriptor.resourceOptions = buffer.resourceOptions; // the buffer's memory, whatever was asked for: Apple's GPUs say so too
    [buffer hasCopy:_copy];
    [buffer hasCopy:_stencils]; // which one of the extended formats has for views with the other curve
}

- (void)cutFromHeap:(BroadcomV3D71Heap *)heap
{
    _heap = heap;
    [heap enter:_copy bytes:NSMakeRange(_memoryOffset, _memoryLength)];
    if (_stencils != nil) {
        [heap enter:_stencils bytes:NSMakeRange(_memoryOffset, _memoryLength)];
    }
}

#pragma mark The pixels

- (BroadcomV3D71Memory *)copyPicture:(uint64_t *)address format:(uint8_t *)format height:(uint32_t *)height bytes:(uint32_t *)bytes atLevel:(NSUInteger)level
              slice:(NSUInteger)slice depthPlane:(NSUInteger)plane
{
    BroadcomV3D71GivesBack(_device, kBroadcomV3D71GiveBackAlways);
    BroadcomV3D71Texture *root = [self root];
    // a buffer's texture is made anew for every job that samples it, as the program may write the buffer at any time
    // nor is one that the CPU unpacks stored into by a pass
    if (_layout.samples > 1 || level >= _descriptor.mipmapLevelCount || root->_buffer != nil || isExtended(&root->_layout)) {
        return nil;
    }
    BroadcomV3D71Copy *own = root->_copy;
    os_unfair_lock_lock(&own->_lock);
    BroadcomV3D71Memory *copy = [own held];
    const struct BroadcomV3D71Miptree tree = own->_tree;
    // one that nothing samples any more is not drawn: a screen of which somebody took a picture once
    const BOOL sampled = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - own->_used < 2000000000;
    os_unfair_lock_unlock(&own->_lock);
    const uint32_t l = (uint32_t)(_firstLevel + level);
    if (copy == nil || !sampled || l >= tree.levels) {
        return nil;
    }
    const BOOL deep = tree.deep;
    const uint32_t layer = deep ? 0 : (uint32_t)(_firstSlice + slice), z = deep ? (uint32_t)plane : 0;
    if (layer >= tree.layers || z >= MAX(tree.level[l].depth, 1u)) {
        return nil;
    }
    const struct BroadcomV3D71Level *at = &tree.level[l];
    const uint32_t cpp = (uint32_t)root->_layout.pixelBytes, utileHeight = cpp == 1 ? 8 : cpp <= 4 ? 4 : 2;
    *address = copy.gpuAddress + BroadcomV3D71MiptreeOffset(&tree, l, layer, z);
    *format = (uint8_t)at->tiling;
    *height = at->tiling == kBroadcomV3D71UIF || at->tiling == kBroadcomV3D71UIFXor ? at->paddedHeight / (2 * utileHeight)
        : at->tiling == kBroadcomV3D71Raster ? at->stride : 0;
    *bytes = at->size;
    return copy;
}

/// How many slices it has itself: a view may have fewer than the texture that has the memory. The planes of a 3D texture are one slice.
- (NSUInteger)ownSlices
{
    return _descriptor.textureType == MTLTextureType3D ? 1 : MAX(_descriptor.arrayLength, (NSUInteger)1) * self.numFaces;
}

- (BOOL)picture:(struct BroadcomV3D71Picture *)picture atLevel:(NSUInteger)level slice:(NSUInteger)slice depthPlane:(NSUInteger)plane
{
    if (level >= _descriptor.mipmapLevelCount || slice >= self.ownSlices || (_memory.gpuAddress == 0 && !_memoryless) || _layout.blockWidth > 1 || videoIn(&_layout) != NULL) {
        return NO; // nothing draws or writes into blocks
    }
    if (_layout.samples > 1) {
        if (hasStencilBlocks(&_layout) || plane != 0) {
            return NO;
        }
        uint32_t rows;
        const NSUInteger bytes = sampledBytes(2 * _layout.width, 2 * _layout.height, _layout.pixelBytes, &rows);
        *picture = (struct BroadcomV3D71Picture){.address = _memory.gpuAddress + _memoryOffset + sliceBytes(&_layout, 0) * (_firstSlice + slice),
                                                 .width = _layout.width, .height = _layout.height, .blockRows = rows, .bytes = bytes, .samples = 4};
        return YES;
    }
    level += _firstLevel;
    if (plane >= MAX(_layout.depth >> level, (NSUInteger)1)) {
        return NO;
    }
    const NSUInteger row = rowBytes(&_layout, level), height = MAX(_layout.height >> level, (NSUInteger)1);
    *picture = (struct BroadcomV3D71Picture){
        .address = _memory.gpuAddress + _memoryOffset + levelOffset(&_layout, level) + sliceBytes(&_layout, level) * (_firstSlice + slice)
            + row * height * plane,
        .rowBytes = row,
        .width = MAX(_layout.width >> level, (NSUInteger)1),
        .height = height,
        .samples = 1,
    };
    return YES;
}

- (BOOL)alphaPicture:(struct BroadcomV3D71Picture *)picture atLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    if (!hasAlphaApart(&_layout) || ![self picture:picture atLevel:level slice:slice depthPlane:0]) {
        return NO;
    }
    NSUInteger alphaAt;
    sliceBytesAndStencil(&_layout, level + _firstLevel, &alphaAt);
    picture->address += alphaAt;
    picture->rowBytes = alphaRowBytes(&_layout, level + _firstLevel);
    return YES;
}

- (BOOL)depth:(struct BroadcomV3D71Picture *)depth stencil:(struct BroadcomV3D71Picture *)stencil atLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    *depth = *stencil = (struct BroadcomV3D71Picture){0};
    if (level >= _descriptor.mipmapLevelCount || slice >= self.ownSlices || _descriptor.textureType == MTLTextureType3D
        || (_memory.gpuAddress == 0 && !_memoryless)) {
        return NO;
    }
    const MTLPixelFormat format = _layout.format;
    const BOOL hasDepth = format == MTLPixelFormatDepth32Float || format == MTLPixelFormatDepth16Unorm
        || format == MTLPixelFormatDepth32Float_Stencil8;
    if (!hasDepth && !hasStencilBlocks(&_layout)) {
        return NO; // Depth24Unorm_Stencil8 is not made by this device
    }
    level += _firstLevel;
    NSUInteger stencilAt;
    const NSUInteger slice_ = sliceBytesAndStencil(&_layout, level, &stencilAt);
    const uint64_t base = _memory.gpuAddress + _memoryOffset + levelOffset(&_layout, level) + slice_ * (_firstSlice + slice);
    const NSUInteger width = MAX(_layout.width >> level, (NSUInteger)1), height = MAX(_layout.height >> level, (NSUInteger)1);
    const uint8_t samples = (uint8_t)_layout.samples;
    const NSUInteger scale = samples > 1 ? 2 : 1; // four samples: a picture twice as wide and high, in blocks
    struct BroadcomV3D71Picture depthPicture = {.address = base, .width = width, .height = height, .samples = samples};
    if (samples > 1) {
        depthPicture.bytes = sampledBytes(scale * width, scale * height, partBytes(&_layout), &depthPicture.blockRows);
    } else {
        depthPicture.rowBytes = rowBytes(&_layout, level);
    }
    struct BroadcomV3D71Picture stencilPicture = {.address = base + stencilAt, .width = width, .height = height, .samples = samples};
    stencilPicture.bytes = sampledBytes(scale * width, scale * height, 1, &stencilPicture.blockRows);
    // a view of only the stencil of a texture with depth and stencil, X32_Stencil8, names its parent's stencil
    const BOOL stencilView = _descriptor.pixelFormat == MTLPixelFormatX32_Stencil8;
    if (hasDepth && !stencilView) {
        *depth = depthPicture;
    }
    if (hasStencilBlocks(&_layout)) {
        *stencil = stencilPicture;
    }
    return YES;
}

/// Whether the level and the slice are the texture's and the region is inside them
- (BOOL)hasRegion:(MTLRegion)r level:(NSUInteger)level slice:(NSUInteger)slice
{
    // the last blocks of a compressed picture may reach past its last pixels, and a region may take them whole
    const NSUInteger w = _layout.blockWidth, h = _layout.blockHeight;
    const NSUInteger width = (MAX(_descriptor.width >> level, (NSUInteger)1) + w - 1) / w * w;
    const NSUInteger height = (MAX(_descriptor.height >> level, (NSUInteger)1) + h - 1) / h * h;
    const NSUInteger depth = MAX(_layout.depth >> (_firstLevel + level), (NSUInteger)1);
    if (_layout.inTurns && (r.origin.x != 0 || r.origin.y != 0 || r.size.width < MAX(_descriptor.width >> level, (NSUInteger)1) || r.size.height < MAX(_descriptor.height >> level, (NSUInteger)1))) {
        return NO; // a part of a level
    }
    return level < _descriptor.mipmapLevelCount && slice < self.ownSlices && !_memoryless && r.origin.x <= width && r.size.width <= width - r.origin.x
        && r.origin.y <= height && r.size.height <= height - r.origin.y && r.origin.z <= depth && r.size.depth <= depth - r.origin.z;
}

- (char *)contentsOfRegion:(MTLRegion)r level:(NSUInteger)level slice:(NSUInteger)slice rowBytes:(NSUInteger *)row imageBytes:(NSUInteger *)image
{
    if (![self hasRegion:r level:level slice:slice] || _layout.samples != 1 || hasStencilBlocks(&_layout) || videoIn(&_layout) != NULL) {
        return NULL;
    }
    level += _firstLevel;
    r = inBlocks(&_layout, r, level);
    *row = rowBytes(&_layout, level);
    *image = *row * downLevel(&_layout, level);
    return (char *)_memory.bytes + _memoryOffset + levelOffset(&_layout, level) + sliceBytes(&_layout, level) * (_firstSlice + slice)
        + *image * r.origin.z + *row * r.origin.y + _layout.pixelBytes * r.origin.x;
}

- (BOOL)part:(struct BroadcomV3D71Part *)part kind:(enum BroadcomV3D71PartKind)kind region:(MTLRegion)r level:(NSUInteger)level slice:(NSUInteger)slice
{
    const BOOL stencils = hasStencilBlocks(&_layout), depth = stencils && _layout.format != MTLPixelFormatStencil8
        && _descriptor.pixelFormat != MTLPixelFormatX32_Stencil8;
    if (![self hasRegion:r level:level slice:slice] || videoIn(&_layout) != NULL
        || (kind == kBroadcomV3D71Alpha ? !hasAlphaApart(&_layout) : kind == kBroadcomV3D71Pixels ? stencils : kind == kBroadcomV3D71Depth ? !depth : !stencils)) {
        return NO;
    }
    level += _firstLevel;
    r = inBlocks(&_layout, r, level);
    NSUInteger stencilAt;
    const NSUInteger bytes = sliceBytesAndStencil(&_layout, level, &stencilAt), scale = _layout.samples > 1 ? 2 : 1;
    const NSUInteger width = MAX(_layout.width >> level, (NSUInteger)1), height = MAX(_layout.height >> level, (NSUInteger)1);
    *part = (struct BroadcomV3D71Part){
        .bytes = _memory.bytes + _memoryOffset + levelOffset(&_layout, level) + bytes * (_firstSlice + slice),
        .pixelBytes = kind == kBroadcomV3D71Stencil ? 1 : partBytes(&_layout),
        .x = scale * r.origin.x, .y = scale * r.origin.y, .width = scale * r.size.width, .height = scale * r.size.height, .depth = r.size.depth,
    };
    if (kind == kBroadcomV3D71Stencil || scale > 1) {
        part->bytes += kind == kBroadcomV3D71Stencil ? stencilAt : 0;
        sampledBytes(scale * width, scale * height, part->pixelBytes, &part->blockRows);
        return YES;
    }
    part->rowBytes = rowBytes(&_layout, level);
    if (kind == kBroadcomV3D71Alpha) {
        part->bytes += stencilAt;
        part->pixelBytes = 1;
        part->rowBytes = alphaRowBytes(&_layout, level);
    }
    part->imageBytes = part->rowBytes * downLevel(&_layout, level);
    part->bytes += part->imageBytes * r.origin.z + part->rowBytes * r.origin.y + part->pixelBytes * r.origin.x;
    return YES;
}

/// Between a region in blocks and one line after line
static void copyBlocks(const struct BroadcomV3D71Part *blocks, uint8_t *lines, NSUInteger rowBytes, BOOL toBlocks)
{
    const uint32_t cpp = (uint32_t)blocks->pixelBytes;
    const struct BroadcomV3D71Level level = {.tiling = kBroadcomV3D71UIF, .paddedHeight = blocks->blockRows * 2 * utileHeight(cpp)};
    const struct BroadcomV3D71Rect rect = {(uint32_t)blocks->x, (uint32_t)blocks->y, (uint32_t)blocks->width, (uint32_t)blocks->height};
    BroadcomV3D71MoveRect(&level, cpp, rect, lines, rowBytes, blocks->bytes, toBlocks);
}

/// The samples of a region's pixels: a program has all samples of a pixel one after the other, in the order of their numbers, and the texture has them
/// as 2 x 2 pixels in blocks. Of two samples a pixel the first is the GPU's two on the left, and the second the two on the right.
static BOOL moveSamples(const struct BroadcomV3D71Part *blocks, uint8_t *pixels, NSUInteger row, BOOL two, BOOL toBlocks)
{
    const NSUInteger bytes = blocks->pixelBytes, line = blocks->width * bytes, samples = two ? 2 : 4;
    uint8_t *lines = malloc(line * blocks->height);
    if (lines == NULL) {
        return NO;
    }
    if (!toBlocks) {
        copyBlocks(blocks, lines, line, NO);
    }
    for (NSUInteger y = 0; y < blocks->height; y++) {
        for (NSUInteger x = 0; x < blocks->width; x++) {
            const NSUInteger sample = two ? x % 2 : x % 2 + 2 * (y % 2);
            uint8_t *one = lines + y * line + x * bytes, *program = pixels + y / 2 * row + (x / 2 * samples + sample) * bytes;
            if (toBlocks) {
                memcpy(one, program, bytes);
            } else if (y % 2 == 0 || !two) {
                memcpy(program, one, bytes);
            }
        }
    }
    if (toBlocks) {
        copyBlocks(blocks, lines, line, YES);
    }
    free(lines);
    return YES;
}

BOOL BroadcomV3D71CopyPart(const struct BroadcomV3D71Part *to, const struct BroadcomV3D71Part *from)
{
    const NSUInteger line = to->width * to->pixelBytes;
    if (line == 0 || to->height == 0 || to->depth == 0) {
        return YES;
    }
    if (from->samples != 0) {
        return moveSamples(to, from->bytes, from->rowBytes, from->samples == 2, YES);
    }
    if (to->samples != 0) {
        return moveSamples(from, to->bytes, to->rowBytes, to->samples == 2, NO);
    }
    if (to->blockRows != 0 && from->blockRows != 0) {
        uint8_t *lines = malloc(line * to->height);
        if (lines == NULL) {
            return NO;
        }
        copyBlocks(from, lines, line, NO);
        copyBlocks(to, lines, line, YES);
        free(lines);
    } else if (to->blockRows != 0) {
        copyBlocks(to, from->bytes, from->rowBytes, YES);
    } else if (from->blockRows != 0) {
        copyBlocks(from, to->bytes, to->rowBytes, NO);
    } else {
        for (NSUInteger z = 0; z < to->depth; z++) {
            for (NSUInteger y = 0; y < to->height; y++) {
                // the two may be of the same memory
                memmove(to->bytes + to->imageBytes * z + to->rowBytes * y, from->bytes + from->imageBytes * z + from->rowBytes * y, line);
            }
        }
    }
    return YES;
}

/// A region of one level and slice, between the texture and a program's lines. Of a depth with a stencil it is the depth, 4 bytes a pixel, as
/// Apple's GPUs have it, although Metal's layer for developers forbids it. It forbids private textures too, and there Apple's GPUs
/// write some and end the program with others. Here a private texture's memory is like any other: it is done, rather than left out without a word.
- (void)move:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice lines:(uint8_t *)pixels rowBytes:(NSUInteger)row
  imageBytes:(NSUInteger)image toTexture:(BOOL)toTexture
{
    BROADCOMV3D71_OWN_CALL;
    BROADCOMV3D71_WRITES_INTO(toTexture ? self : nil);
    const struct BroadcomV3D71Part program = {.bytes = pixels, .pixelBytes = _layout.pixelBytes, .rowBytes = row, .imageBytes = image};
    if ([self movePastRows:region level:level slice:slice lines:&program cached:YES toTexture:toTexture by:kBroadcomV3D71Program]) {
        return;
    }
    [self bringRows];
    struct BroadcomV3D71Part part;
    if (videoIn(&_layout) != NULL) {
        [_device say:[NSString stringWithFormat:@"the pixels of a texture of format %lu, a surface's video, are not copied: only functions read them",
                                                (unsigned long)_layout.format]];
        return;
    }
    if (![self part:&part kind:sampledPart(self) region:region level:level slice:slice]) {
        return;
    }
    if (_layout.samples > 1) {
        moveSamples(&part, pixels, row, _descriptor.sampleCount == 2, toTexture);
    } else {
        const struct BroadcomV3D71Part lines = {.bytes = pixels, .pixelBytes = part.pixelBytes, .rowBytes = row, .imageBytes = image,
                                                .width = part.width, .height = part.height, .depth = part.depth};
        BroadcomV3D71CopyPart(toTexture ? &part : &lines, toTexture ? &lines : &part);
    }
    if (toTexture) {
        [self contentsChangedIn:region level:level slice:slice by:kBroadcomV3D71Program];
    }
}

- (void)getBytes:(void *)pixels bytesPerRow:(NSUInteger)bytesPerRow bytesPerImage:(NSUInteger)bytesPerImage fromRegion:(MTLRegion)region
     mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    [self move:region level:level slice:slice lines:pixels rowBytes:bytesPerRow imageBytes:bytesPerImage toTexture:NO];
}

- (void)replaceRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice withBytes:(const void *)pixels
          bytesPerRow:(NSUInteger)bytesPerRow bytesPerImage:(NSUInteger)bytesPerImage
{
    [self move:region level:level slice:slice lines:(uint8_t *)pixels rowBytes:bytesPerRow imageBytes:bytesPerImage toTexture:YES];
}

- (void)getBytes:(void *)pixels bytesPerRow:(NSUInteger)bytesPerRow fromRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level
{
    [self getBytes:pixels bytesPerRow:bytesPerRow bytesPerImage:0 fromRegion:region mipmapLevel:level slice:0];
}

- (void)replaceRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level withBytes:(const void *)pixels bytesPerRow:(NSUInteger)bytesPerRow
{
    [self replaceRegion:region mipmapLevel:level slice:0 withBytes:pixels bytesPerRow:bytesPerRow bytesPerImage:0];
}

// What Apple's textures have beside the protocol, and macOS's OpenGL calls

- (void)copyFromPixels:(const void *)pixels rowBytes:(NSUInteger)row imageBytes:(NSUInteger)image toSlice:(NSUInteger)slice mipmapLevel:(NSUInteger)level
                origin:(MTLOrigin)origin size:(MTLSize)size
{
    [self move:(MTLRegion){origin, size} level:level slice:slice lines:(uint8_t *)pixels rowBytes:row imageBytes:image toTexture:YES];
}

- (void)copyFromSlice:(NSUInteger)slice mipmapLevel:(NSUInteger)level origin:(MTLOrigin)origin size:(MTLSize)size toPixels:(void *)pixels
             rowBytes:(NSUInteger)row imageBytes:(NSUInteger)image
{
    [self move:(MTLRegion){origin, size} level:level slice:slice lines:pixels rowBytes:row imageBytes:image toTexture:NO];
}

/// OpenGL makes small levels with the processor where this says YES. Apple's says NO, and then the command buffer makes them all at once.
- (BOOL)canGenerateMipmapLevels
{
    return NO;
}

/// One level of a slice from the one above it, now. The first has none above it.
- (void)generateMipmapLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    BROADCOMV3D71_OWN_CALL;
    BROADCOMV3D71_WRITES_INTO(self);
    [self bringRows];
    MTLRegion (^whole)(NSUInteger) = ^(NSUInteger l) {
        return MTLRegionMake3D(0, 0, 0, MAX(self.width >> l, (NSUInteger)1), MAX(self.height >> l, (NSUInteger)1), MAX(self.depth >> l, (NSUInteger)1));
    };
    struct BroadcomV3D71Part above, own;
    if (level == 0 || !BroadcomV3D71CanMakeLevels(_descriptor.pixelFormat)
        || ![self part:&above kind:kBroadcomV3D71Pixels region:whole(level - 1) level:level - 1 slice:slice]
        || ![self part:&own kind:kBroadcomV3D71Pixels region:whole(level) level:level slice:slice]) {
        [_device say:[NSString stringWithFormat:@"level %lu of slice %lu of a texture of format %lu with %lu levels is not made of the one above it", (unsigned long)level,
                                                (unsigned long)slice, (unsigned long)_descriptor.pixelFormat, (unsigned long)_descriptor.mipmapLevelCount]];
        return;
    }
    BroadcomV3D71MakeLevel(_descriptor.pixelFormat, &own, &above);
    struct BroadcomV3D71Part alphas[2];
    if ([self part:&alphas[0] kind:kBroadcomV3D71Alpha region:whole(level) level:level slice:slice]
        && [self part:&alphas[1] kind:kBroadcomV3D71Alpha region:whole(level - 1) level:level - 1 slice:slice]) {
        BroadcomV3D71MakeLevel(MTLPixelFormatA8Unorm, &alphas[0], &alphas[1]);
    }
    [self contentsChangedIn:whole(level) level:level slice:slice by:kBroadcomV3D71Filled];
}

/// The program has written the bytes that the texture lies over, by their address and not through Metal: the copy that the GPU samples
/// is older than they. Core Animation says so when the bytes of a layer's picture changed in place.
- (void)didModifyData
{
    BROADCOMV3D71_OWN_CALL;
    [self bringRows]; // (never of one that lies over the program's own bytes: that one's rows are never owed)
    [self contentsChanged];
    atomic_store_explicit(&[self root]->_copy->_writer, kBroadcomV3D71Program, memory_order_relaxed);
}

#pragma mark Views

- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format textureType:(MTLTextureType)type levels:(NSRange)levels
                                         slices:(NSRange)slices swizzle:(MTLTextureSwizzleChannels)swizzle
{
    BROADCOMV3D71_OWN_CALL;
    const BOOL cube = type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
    const BOOL many = type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray;
    // of a compressed texture only one with or without sRGB
    const struct BroadcomV3D71Block block = BroadcomV3D71BlockOf(format);
    if (block.bytes != _layout.pixelBytes || ((BroadcomV3D71IsExtended(format) || isExtended(&_layout)) && (format | 1) != (_layout.format | 1)) || compressed(format) != compressed(_layout.format) || BroadcomV3D71VideoOf(format) != videoIn(&_layout) || levels.length == 0 || NSMaxRange(levels) > _descriptor.mipmapLevelCount
        || slices.length == 0 || NSMaxRange(slices) > self.ownSlices || (cube && slices.length % 6 != 0)
        // the planes of a 3D texture are no slices, and one sample is no four: Metal has no such views
        || (type == MTLTextureType3D) != (_descriptor.textureType == MTLTextureType3D) || many != (_layout.samples > 1)
        || (onlyCopied(format) && BroadcomV3D71TellsCaller())) {
        return nil;
    }
    BroadcomV3D71Texture *view = [[BroadcomV3D71Texture alloc] init];
    if (view == nil) {
        return nil;
    }
    MTLTextureDescriptor *d = [_descriptor copy];
    d.pixelFormat = format;
    d.textureType = type;
    d.width = MAX(_descriptor.width >> levels.location, (NSUInteger)1);
    d.height = MAX(_descriptor.height >> levels.location, (NSUInteger)1);
    d.depth = MAX(_descriptor.depth >> levels.location, (NSUInteger)1);
    d.mipmapLevelCount = levels.length;
    d.arrayLength = cube ? slices.length / 6 : slices.length;
    d.swizzle = swizzle;
    view->_device = _device;
    view->_descriptor = d;
    view->_layout = _layout;
    view->_firstLevel = _firstLevel + levels.location;
    view->_firstSlice = _firstSlice + slices.location;
    view->_memory = _memory;
    view->_memoryless = _memoryless;
    view->_memoryOffset = _memoryOffset;
    view->_memoryLength = _memoryLength;
    view->_parent = self;
    view->_parentLevel = levels.location;
    view->_parentSlice = slices.location;
    view->_surface = _surface;
    view->_plane = _plane;
    view->_buffer = _buffer;
    view->_heap = _heap;
    return view;
}

- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format textureType:(MTLTextureType)type levels:(NSRange)levels slices:(NSRange)slices
{
    return [self newTextureViewWithPixelFormat:format textureType:type levels:levels slices:slices swizzle:_descriptor.swizzle];
}

- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)format
{
    return [self newTextureViewWithPixelFormat:format textureType:_descriptor.textureType levels:NSMakeRange(0, _descriptor.mipmapLevelCount)
                                        slices:NSMakeRange(0, self.ownSlices) swizzle:_descriptor.swizzle];
}

- (id<MTLTexture>)newTextureViewWithDescriptor:(MTLTextureViewDescriptor *)descriptor
{
    return [self newTextureViewWithPixelFormat:descriptor.pixelFormat textureType:descriptor.textureType levels:descriptor.levelRange
                                        slices:descriptor.sliceRange swizzle:descriptor.swizzle];
}

- (id<MTLTexture>)parentTexture
{
    return _parent;
}

- (NSUInteger)parentRelativeLevel
{
    return _parentLevel;
}

- (NSUInteger)parentRelativeSlice
{
    return _parentSlice;
}

/// The texture or buffer that has the memory, for one that was made of another. Metal's second protocol still asks for it.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (id<MTLResource>)rootResource
#pragma clang diagnostic pop
{
    BroadcomV3D71Texture *root = self;
    while (root->_parent != nil) {
        root = root->_parent;
    }
    return root->_buffer != nil ? (id<MTLResource>)root->_buffer : root != self ? root : nil;
}

#pragma mark What it is

- (id<MTLDevice>)device
{
    return _device;
}

- (MTLTextureType)textureType
{
    return _descriptor.textureType;
}

- (MTLPixelFormat)pixelFormat
{
    return _descriptor.pixelFormat;
}

- (NSUInteger)width
{
    return _descriptor.width;
}

- (NSUInteger)height
{
    return _descriptor.height;
}

- (NSUInteger)depth
{
    return _descriptor.textureType == MTLTextureType3D ? _descriptor.depth : 1;
}

- (NSUInteger)mipmapLevelCount
{
    return _descriptor.mipmapLevelCount;
}

- (NSUInteger)sampleCount
{
    return _layout.samples > 1 ? _descriptor.sampleCount : 1; // as it was asked for: 2, where the GPU has 4
}

- (NSUInteger)arrayLength
{
    return MAX(_descriptor.arrayLength, (NSUInteger)1);
}

- (NSUInteger)numFaces
{
    return _descriptor.textureType == MTLTextureTypeCube || _descriptor.textureType == MTLTextureTypeCubeArray ? 6 : 1;
}

/// Unknown is every use, and is told as that, as by Apple's devices
- (MTLTextureUsage)usage
{
    return _descriptor.usage ?: MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
}

- (MTLTextureSwizzleChannels)swizzle
{
    return _descriptor.swizzle;
}

/// The four channels in a number, a byte each
- (uint32_t)swizzleKey
{
    const MTLTextureSwizzleChannels s = _descriptor.swizzle;
    return (uint32_t)s.red | (uint32_t)s.green << 8 | (uint32_t)s.blue << 16 | (uint32_t)s.alpha << 24;
}

/// V3DINROWS=0 or the start argument v3dinrows=0: kernels write textures in rows by way of the GPU's copy
static BOOL writesInRows(void)
{
    static BOOL does;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DINROWS");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        does = said != NULL ? atoi(said) != 0 : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dinrows=0") == NULL;
    });
    return does;
}

- (BOOL)liesInRows:(struct BroadcomV3D71Picture *)rows
{
    BroadcomV3D71Texture *root = [self root];
    const struct Layout *l = &_layout;
    struct BroadcomV3D71Picture picture;
    if ((root->_buffer == nil && root->_surface == NULL) || !writesInRows() || _descriptor.textureType != MTLTextureType2D || l->samples != 1 || l->blockWidth > 1 || l->inTurns
        || videoIn(l) != NULL || isExtended(l) || hasStencilBlocks(l) || hasAlphaApart(l) || root->_stencils != nil || l->pixelBytes != root->_layout.pixelBytes
        || (root->_buffer == nil && BroadcomV3D71ListsFolder() != NULL) || ![self picture:&picture atLevel:0 slice:0 depthPlane:0]) {
        return NO;
    }
    if (picture.address % l->pixelBytes != 0 || picture.rowBytes % l->pixelBytes != 0 || picture.address + (uint64_t)picture.rowBytes * picture.height > 1ull << 32
        || picture.rowBytes >= 1 << 24) {
        return NO;
    }
    if (rows != NULL) {
        *rows = picture;
    }
    return YES;
}

- (void)rowsWritten
{
    [self writtenWithCopy:NO];
}

- (uint32_t)written
{
    const MTLTextureSwizzleChannels s = _descriptor.swizzle;
    return V3DC_IMAGE(_descriptor.pixelFormat, (uint32_t)s.red, (uint32_t)s.green, (uint32_t)s.blue, (uint32_t)s.alpha);
}

- (MTLStorageMode)storageMode
{
    return _descriptor.storageMode;
}

- (MTLCPUCacheMode)cpuCacheMode
{
    return _descriptor.cpuCacheMode;
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return BroadcomV3D71TrackingMode(_descriptor.resourceOptions);
}

- (MTLResourceOptions)resourceOptions
{
    return BroadcomV3D71ToldOptions(_descriptor.resourceOptions);
}

- (MTLResourceOptions)unfilteredResourceOptions
{
    return _descriptor.resourceOptions;
}

- (BOOL)allowGPUOptimizedContents
{
    return _descriptor.allowGPUOptimizedContents;
}

- (MTLTextureCompressionType)compressionType
{
    return MTLTextureCompressionTypeLossless; // nothing is lost: nothing is compressed
}

- (BOOL)isCompressed
{
    return NO;
}

- (NSInteger)compressionFeedback
{
    return 0;
}

- (BOOL)isFramebufferOnly
{
    return NO;
}

- (BOOL)isDrawable
{
    return NO;
}

- (NSUInteger)rotation
{
    return 0;
}

- (float)minLOD
{
    return 0;
}

/// The number that stands for the texture in an argument buffer: BroadcomV3D71Arguments.h
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[_device.numbers numberOf:self at:&_number]};
}

- (uint64_t)gpuHandle
{
    return _memory.gpuAddress + _memoryOffset + levelOffset(&_layout, _firstLevel) + sliceBytes(&_layout, _firstLevel) * _firstSlice;
}

- (NSUInteger)allocatedSize
{
    return _parent != nil ? 0 : _heap != nil || _buffer != nil || _surface != NULL ? _memoryLength : _memory.length;
}

#pragma mark Where it is from

- (id<MTLBuffer>)buffer
{
    return _buffer;
}

- (NSUInteger)bufferOffset
{
    return _buffer != nil ? _memoryOffset - _buffer.memoryOffset : 0;
}

- (NSUInteger)bufferBytesPerRow
{
    return _buffer != nil ? _layout.rowBytes : 0;
}

- (id<MTLHeap>)heap
{
    return _heap;
}

- (NSUInteger)heapOffset
{
    return _heap != nil ? _memoryOffset : 0;
}

- (IOSurfaceRef)iosurface
{
    return _surface;
}

- (NSUInteger)iosurfacePlane
{
    return _plane;
}

- (BOOL)isOfDisplay
{
    uint8_t is = atomic_load_explicit(&_ofDisplay, memory_order_relaxed);
    if (is == 0) { // once for each texture: the kernel has the name
        id const name = _surface != NULL ? CFBridgingRelease(IOSurfaceCopyValue(_surface, CFSTR("IOSurfaceName"))) : nil;
        is = [name isKindOfClass:[NSString class]] && [name isEqualToString:@"CA Framebuffer"] ? 2 : 1;
        atomic_store_explicit(&_ofDisplay, is, memory_order_relaxed);
    }
    return is == 2;
}

#pragma mark What this GPU has not

- (BOOL)isSparse
{
    return NO;
}

- (NSUInteger)firstMipmapInTail
{
    return 0;
}

- (NSUInteger)tailSizeInBytes
{
    return 0;
}

- (NSUInteger)sparseSurfaceDefaultValue
{
    return 0;
}

- (id<MTLTexture>)remoteStorageTexture
{
    return nil;
}

- (id<MTLTexture>)newRemoteTextureViewForDevice:(id<MTLDevice>)device
{
    return nil;
}

/// Those that were made for it: BroadcomV3D71Shared.m. Any other can be handed to another program as the surface it is over
- (BOOL)isShareable
{
    return _shared;
}

- (MTLSharedTextureHandle *)newSharedTextureHandle
{
    if (!_shared) {
        return nil;
    }
    MTLSharedTextureHandle *handle = [[MTLSharedTextureHandle alloc] initWithIOSurface:_surface label:self.label];
    if (handle == nil) {
        [_device say:@"no handle of a texture for other programs: Metal does not find this device by its number"];
    }
    return handle;
}

#pragma mark Housekeeping

/// Of a texture that has memory of its own, or a surface's: a view, a heap's and a buffer's have not, nor has one over bytes of the program
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    if (_parent != nil || _heap != nil || _buffer != nil || _memoryless || (_memory.programs && _surface == NULL)) {
        return MTLPurgeableStateNonVolatile;
    }
    const MTLPurgeableState before = BroadcomV3D71Purgeable(&_purgeable, state);
    if (state == MTLPurgeableStateEmpty) {
        [_copy drop]; // as much memory again as the texture, and nobody is to sample it now
        [_stencils drop];
    }
    return before;
}

- (BOOL)isPurgeable
{
    return [self setPurgeableState:MTLPurgeableStateKeepCurrent] != MTLPurgeableStateNonVolatile;
}

- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)token
{
    if (_memory == nil) { // a texture without memory
        return MACH_PORT_VALID(token) ? KERN_SUCCESS : kIOReturnBadArgument;
    }
    return [_memory handOnTo:token];
}

- (id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)descriptor offset:(NSUInteger)offset error:(NSError **)error
{
    return BroadcomV3D71Lacks(_device, @"tensors", error);
}

/// A number that no other texture of this process has, also none that is gone: Metal's layers for developers know textures by it
- (uint64_t)uniqueIdentifier
{
    return _identifier;
}

- (uint64_t)resourceIndex
{
    return _identifier;
}

- (int)responsibleProcess
{
    return _responsible;
}

- (void)setResponsibleProcess:(int)process
{
    _responsible = process;
}

- (NSUInteger)protectionOptions
{
    return 0;
}

/// Where the GPU has the texture's memory
- (uint64_t)virtualAddress
{
    return _memory.gpuAddress + _memoryOffset;
}

- (BOOL)isAliasable
{
    return _aliasable;
}

- (void)makeAliasable
{
    if (_heap != nil && _parent == nil && _buffer == nil && !_aliasable) {
        _aliasable = YES;
        [_heap givesUp:_copy];
        [_heap giveBack:_memoryOffset];
    }
}

- (BOOL)doesAliasResource:(id<MTLResource>)resource
{
    return BroadcomV3D71Overlap(self, resource);
}

- (BOOL)doesAliasAnyResources:(const id<MTLResource>[])resources count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        if ([self doesAliasResource:resources[i]]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)doesAliasAllResources:(const id<MTLResource>[])resources count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        if (![self doesAliasResource:resources[i]]) {
            return NO;
        }
    }
    return YES;
}

// The memory is there from the start: nothing is copied to the GPU that one could wait for.

- (BOOL)isComplete
{
    return YES;
}

- (BOOL)isWriteComplete
{
    return YES;
}

- (void)waitUntilComplete
{
}

@end
