// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pixels.h
//  BroadcomV3D71MTLDriver
//
//  What the CPU does with pixels for the blit encoder: a colour in the bytes of a pixel format, and a texture's smaller levels.
//

#import "BroadcomV3D71Texture.h"

/// The bytes of one pixel of a colour, as a clear of a render pass would leave them. Returns how many; 0: the format has no colours
/// (a depth, a stencil, a compressed one).
NSUInteger BroadcomV3D71PixelOfColour(MTLPixelFormat format, MTLClearColor colour, uint8_t pixel[16]);

/// A word of RGB9E5: what is below 0 or not a number is 0. As on an Apple M4 a pass's clear cuts off what is between two steps, as a function
/// that gives floats does; a blit's fill and a resolve of four samples round it, half a step up.
uint32_t BroadcomV3D71SharedExponent(const double colour[3], BOOL rounds);

/// What an sRGB format keeps of light, from 0 to 1; what is not a number is 0
double BroadcomV3D71Curved(double light);

/// The four samples of each pixel, two in a line and two in the next, as one: `channels` bytes each with sRGB's curve, mixed as light
void BroadcomV3D71MixCurved(uint8_t *pixels, const uint8_t *upper, const uint8_t *lower, NSUInteger count, NSUInteger channels);

/// The half next to a number that is not below 0, and of two that are as near the greater: how an Apple M4 has a mean of RGB9E5 before it packs
/// it. To the even one, as the processor makes halves, every third mean of the darkest colours would be a step off.
double BroadcomV3D71HalfOfMean(double mean);

/// Metal's own names for colours without an alpha in pixels as large as if they had one (MTLPixelFormatGetName). OpenGL ES makes its textures of three channels so. The bits left
/// over are nobody's: a texture reads as 1 there, and what draws into one leaves them set
enum { kBroadcomV3D71RGBX8Unorm = 300, kBroadcomV3D71RGBX8Unorm_sRGB = 301, kBroadcomV3D71RGBX8Snorm = 302, kBroadcomV3D71RGBX8Uint = 303, kBroadcomV3D71RGBX8Sint = 304,
       kBroadcomV3D71RGBX16Uint = 313, kBroadcomV3D71RGBX16Sint = 314, kBroadcomV3D71RGBX16Float = 315, kBroadcomV3D71RGBX32Uint = 323, kBroadcomV3D71RGBX32Sint = 324,
       kBroadcomV3D71RGBX32Float = 325 };

/// The format with an alpha that has the same bytes; any other is itself
static inline MTLPixelFormat BroadcomV3D71WithAlpha(MTLPixelFormat format)
{
    switch ((NSUInteger)format) {
    case kBroadcomV3D71RGBX8Unorm: return MTLPixelFormatRGBA8Unorm;
    case kBroadcomV3D71RGBX8Unorm_sRGB: return MTLPixelFormatRGBA8Unorm_sRGB;
    case kBroadcomV3D71RGBX8Snorm: return MTLPixelFormatRGBA8Snorm;
    case kBroadcomV3D71RGBX8Uint: return MTLPixelFormatRGBA8Uint;
    case kBroadcomV3D71RGBX8Sint: return MTLPixelFormatRGBA8Sint;
    case kBroadcomV3D71RGBX16Uint: return MTLPixelFormatRGBA16Uint;
    case kBroadcomV3D71RGBX16Sint: return MTLPixelFormatRGBA16Sint;
    case kBroadcomV3D71RGBX16Float: return MTLPixelFormatRGBA16Float;
    case kBroadcomV3D71RGBX32Uint: return MTLPixelFormatRGBA32Uint;
    case kBroadcomV3D71RGBX32Sint: return MTLPixelFormatRGBA32Sint;
    case kBroadcomV3D71RGBX32Float: return MTLPixelFormatRGBA32Float;
    default: return format;
    }
}

/// The formats of 10 bits a channel of -0.75 to 1.25 with 8 bits of alpha in a picture of their own (MTLPixelFormatRGB10A8_2P_XR10, and _sRGB,
/// which no header of Apple's has)
enum { kBroadcomV3D71Planes = 550, kBroadcomV3D71PlanesCurved = 551 };
static inline BOOL BroadcomV3D71HasPlanes(MTLPixelFormat format)
{
    return format == (MTLPixelFormat)kBroadcomV3D71Planes || format == (MTLPixelFormat)kBroadcomV3D71PlanesCurved;
}

/// Those and Metal's own of the same steps (XR): with the alpha in ten bits too and each channel in the upper ones of 16 (BGRA10_XR), and without an alpha
/// (BGR10_XR). The GPU knows none of them. The two of a pair, without sRGB's curve and with it, are neighbours, and views of each other alone.
static inline BOOL BroadcomV3D71IsExtended(MTLPixelFormat format)
{
    return format >= (MTLPixelFormat)kBroadcomV3D71Planes && format <= MTLPixelFormatBGR10_XR_sRGB;
}
static inline BOOL BroadcomV3D71IsCurved(MTLPixelFormat extended)
{
    return (extended & 1) != 0;
}

/// One of their channels as a whole number from 0 to 1023, and what it stands for
uint32_t BroadcomV3D71PlaneStep(double v, BOOL curved);
double BroadcomV3D71PlaneValue(uint32_t step, BOOL curved);
/// A line of pixels of such a format as four 16-bit floats each, and back. `alphas`: of those that have them apart, else not looked at. A view may have
/// the curve where the texture has not: `curved`.
void BroadcomV3D71FromExtended(MTLPixelFormat format, BOOL curved, uint16_t *halves, const void *pixels, const uint8_t *alphas, NSUInteger count);
void BroadcomV3D71ToExtended(MTLPixelFormat format, BOOL curved, void *pixels, uint8_t *alphas, const uint16_t *halves, NSUInteger count);
/// The four samples of each pixel, two in a line and two in the next, as one
void BroadcomV3D71MixExtended(MTLPixelFormat format, void *pixels, const void *upper, const void *lower, NSUInteger count);

/// Whether the smaller levels of a texture of this format can be made: every colour format that is filtered and drawn into,
/// and RGB9E5; not whole numbers
BOOL BroadcomV3D71CanMakeLevels(MTLPixelFormat format);

/// One level of such a texture from the one above it, both line after line, on several cores if it is large. Each pixel is what a
/// linear filter finds above at the pixel's centre, as Metal's own GPUs make it: the mean of 2 x 2 pixels (2 x 2 x 2 of a texture of
/// three dimensions) where the sizes halve, and of an odd size, whose half is rounded down, the two nearest by their distance. Colours
/// of an sRGB format are averaged as light.
void BroadcomV3D71MakeLevel(MTLPixelFormat format, const struct BroadcomV3D71Part *to, const struct BroadcomV3D71Part *from);
