// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pixels.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Pixels.h"

#pragma mark A colour as a pixel

/// A number from 0 to 1 as a whole one of so many bits. What is no number is 0.
static uint32_t unorm(double v, uint32_t bits)
{
    const double most = (double)((1ull << bits) - 1);
    return v > 0 ? (uint32_t)floor(fmin(v, 1) * most + 0.5) : 0;
}

static uint32_t snorm(double v, uint32_t bits)
{
    const double most = (double)((1u << (bits - 1)) - 1);
    return isnan(v) ? 0 : (uint32_t)(int32_t)lrint(fmin(fmax(v, -1), 1) * most) & (uint32_t)((1ull << bits) - 1);
}

static uint32_t whole(double v, uint32_t bits)
{
    return v > 0 ? (uint32_t)fmin(v, (double)((1ull << bits) - 1)) : 0;
}

static uint32_t wholeSigned(double v, uint32_t bits)
{
    const double most = (double)((1ull << (bits - 1)) - 1);
    return isnan(v) ? 0 : (uint32_t)(int32_t)fmin(fmax(v, -most - 1), most) & (uint32_t)((1ull << bits) - 1);
}

static uint32_t half(double v)
{
    const _Float16 h = (_Float16)v;
    uint16_t bits;
    memcpy(&bits, &h, sizeof(bits));
    return bits;
}

static uint32_t single(double v)
{
    const float f = (float)v;
    uint32_t bits;
    memcpy(&bits, &f, sizeof(bits));
    return bits;
}

/// A float without a sign, of 5 bits of exponent and `mantissa` bits after it: those of a half, rounded
static uint32_t small(double v, uint32_t mantissa)
{
    if (isnan(v)) {
        return (1u << (5 + mantissa)) - 1;
    }
    if (v <= 0) {
        return 0;
    }
    const uint32_t infinite = 31u << mantissa;
    int exponent;
    const double fraction = frexp(v, &exponent); // from a half to one
    if (isinf(v)) {
        return infinite;
    }
    if (exponent < -13) { // smaller than any with an exponent
        return (uint32_t)lrint(ldexp(v, 14 + (int)mantissa));
    }
    const uint32_t bits = ((uint32_t)(exponent + 13) << mantissa) + (uint32_t)lrint(ldexp(fraction, (int)mantissa + 1));
    return MIN(bits, infinite - 1); // the greatest, not infinity
}

/// Three floats with one exponent, of 9 bits each and 5 (as GL_EXT_texture_shared_exponent describes it). What lies between two steps goes to
/// the one that `rounded` says.
static uint32_t sharedExponent(double (*rounded)(double), const double v[3])
{
    double c[3], most = 0;
    for (int i = 0; i < 3; i++) {
        c[i] = v[i] > 0 ? fmin(v[i], 65408) : 0;
        most = fmax(most, c[i]);
    }
    if (most == 0) {
        return 0;
    }
    int exponent = 0;
    frexp(most, &exponent);
    exponent = MAX(exponent + 15, 0);
    if (rounded(ldexp(most, 24 - exponent)) == 512) {
        exponent++;
    }
    uint32_t bits = (uint32_t)exponent << 27;
    for (int i = 0; i < 3; i++) {
        bits |= (uint32_t)rounded(ldexp(c[i], 24 - exponent)) << (9 * i);
    }
    return bits;
}

uint32_t BroadcomV3D71SharedExponent(const double v[3], BOOL rounds)
{
    return sharedExponent(rounds ? round : trunc, v);
}

double BroadcomV3D71HalfOfMean(double mean)
{
    int exponent;
    frexp(mean, &exponent);
    const int step = MAX(exponent, -13) - 11; // 11 bits of the number, or what is left of them below the least that has an exponent
    return ldexp(floor(ldexp(mean, -step) + 0.5), step);
}

/// From light to what an sRGB format keeps
static double encoded(double v)
{
    return !(v > 0) ? 0 : v <= 0.0031308 ? v * 12.92 : v >= 1 ? 1 : 1.055 * pow(v, 1 / 2.4) - 0.055;
}

double BroadcomV3D71Curved(double light)
{
    return encoded(light);
}

/// Measured on an Apple M4: 510 steps from 0 to 1, and 384 of them below 0. The curve of sRGB goes on above 1, and is the same below 0.
uint32_t BroadcomV3D71PlaneStep(double v, BOOL curved)
{
    if (curved) {
        const double size = fabs(v), kept = size <= 0.0031308 ? size * 12.92 : 1.055 * pow(size, 1 / 2.4) - 0.055;
        v = v < 0 ? -kept : kept;
    }
    return isnan(v) ? 384 : (uint32_t)fmin(fmax(rint(v * 510 + 384), 0), 1023);
}

double BroadcomV3D71PlaneValue(uint32_t step, BOOL curved)
{
    const double v = ((int)step - 384) / 510.0, size = fabs(v);
    if (!curved) {
        return v;
    }
    const double light = size <= 0.04045 ? size / 12.92 : pow((size + 0.055) / 1.055, 2.4);
    return v < 0 ? -light : light;
}

enum { kWithAlpha = 2, kWithoutAlpha = 4 }; // from the first of the formats

/// The ten bits of each channel, red first, and an alpha as a number
static void stepsOf(MTLPixelFormat format, const void *pixels, const uint8_t *alphas, NSUInteger i, uint32_t steps[3], double *alpha)
{
    const unsigned kind = (unsigned)(format - kBroadcomV3D71Planes) & ~1u;
    if (kind == kWithAlpha) {
        const uint16_t *words = (const uint16_t *)pixels + 4 * i;
        for (int k = 0; k < 3; k++) {
            steps[k] = words[2 - k] >> 6;
        }
        *alpha = fmin(fmax(BroadcomV3D71PlaneValue(words[3] >> 6, NO), 0), 1); // an M4 reads no other
        return;
    }
    const uint32_t word = ((const uint32_t *)pixels)[i];
    for (int k = 0; k < 3; k++) {
        steps[k] = word >> (20 - 10 * k) & 1023;
    }
    *alpha = kind == kWithoutAlpha || alphas == NULL ? 1 : alphas[i] / 255.0;
}

static void putSteps(MTLPixelFormat format, void *pixels, uint8_t *alphas, NSUInteger i, const uint32_t steps[3], double alpha)
{
    const unsigned kind = (unsigned)(format - kBroadcomV3D71Planes) & ~1u;
    if (kind == kWithAlpha) {
        uint16_t *words = (uint16_t *)pixels + 4 * i;
        for (int k = 0; k < 3; k++) {
            words[2 - k] = (uint16_t)(steps[k] << 6);
        }
        words[3] = (uint16_t)(BroadcomV3D71PlaneStep(isnan(alpha) ? 0 : fmin(fmax(alpha, 0), 1), NO) << 6);
        return;
    }
    ((uint32_t *)pixels)[i] = steps[2] | steps[1] << 10 | steps[0] << 20 | (kind == kWithoutAlpha ? 3u << 30 : 0);
    if (kind != kWithoutAlpha && alphas != NULL) {
        alphas[i] = (uint8_t)unorm(alpha, 8);
    }
}

void BroadcomV3D71FromExtended(MTLPixelFormat format, BOOL curved, uint16_t *halves, const void *pixels, const uint8_t *alphas, NSUInteger count)
{
    static uint16_t numbers[2][1024], ofAlpha[256], ofTen[1024];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t k = 0; k < 1024; k++) {
            numbers[0][k] = (uint16_t)half(BroadcomV3D71PlaneValue(k, NO));
            numbers[1][k] = (uint16_t)half(BroadcomV3D71PlaneValue(k, YES));
            ofTen[k] = (uint16_t)half(fmin(fmax(BroadcomV3D71PlaneValue(k, NO), 0), 1));
        }
        for (int k = 0; k < 256; k++) {
            ofAlpha[k] = (uint16_t)half(k / 255.0);
        }
    });
    const uint16_t *of = numbers[curved ? 1 : 0];
    const unsigned kind = (unsigned)(format - kBroadcomV3D71Planes) & ~1u;
    // The rows are mostly in memory that no cache holds, where each load goes to the memory, however little it fetches: so a piece of the line is fetched as a whole, and read here
    enum { kPiece = 256 };
    union { uint16_t words[4 * kPiece]; uint32_t colours[kPiece]; } piece;
    uint8_t own[kPiece];
    const NSUInteger bytes = kind == kWithAlpha ? 8 : 4;
    for (NSUInteger first = 0; first < count; first += kPiece) {
        const NSUInteger here = MIN(count - first, (NSUInteger)kPiece);
        memcpy(&piece, (const uint8_t *)pixels + first * bytes, here * bytes);
        if (kind == kWithAlpha) {
            for (NSUInteger i = 0; i < here; i++, halves += 4) {
                const uint16_t *words = piece.words + 4 * i;
                halves[0] = of[words[2] >> 6];
                halves[1] = of[words[1] >> 6];
                halves[2] = of[words[0] >> 6];
                halves[3] = ofTen[words[3] >> 6];
            }
            continue;
        }
        if (kind != kWithoutAlpha) {
            memcpy(own, alphas + first, here);
        }
        for (NSUInteger i = 0; i < here; i++, halves += 4) {
            const uint32_t word = piece.colours[i];
            halves[0] = of[word >> 20 & 1023];
            halves[1] = of[word >> 10 & 1023];
            halves[2] = of[word & 1023];
            halves[3] = kind == kWithoutAlpha ? 0x3c00 : ofAlpha[own[i]];
        }
    }
}

void BroadcomV3D71ToExtended(MTLPixelFormat format, BOOL curved, void *pixels, uint8_t *alphas, const uint16_t *halves, NSUInteger count)
{
    for (NSUInteger i = 0; i < count; i++, halves += 4) {
        _Float16 v[4];
        memcpy(v, halves, sizeof(v));
        const uint32_t steps[3] = {BroadcomV3D71PlaneStep(v[0], curved), BroadcomV3D71PlaneStep(v[1], curved), BroadcomV3D71PlaneStep(v[2], curved)};
        putSteps(format, pixels, alphas, i, steps, v[3]);
    }
}

void BroadcomV3D71MixExtended(MTLPixelFormat format, void *pixels, const void *upper, const void *lower, NSUInteger count)
{
    const BOOL curved = BroadcomV3D71IsCurved(format);
    static double numbers[1024]; // of light
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t k = 0; k < 1024; k++) {
            numbers[k] = BroadcomV3D71PlaneValue(k, YES);
        }
    });
    for (NSUInteger i = 0; i < count; i++) {
        double sum[4] = {0, 0, 0, 0};
        uint32_t whole[3] = {0, 0, 0}, steps[3];
        for (int s = 0; s < 4; s++) {
            double alpha;
            stepsOf(format, s < 2 ? upper : lower, NULL, 2 * i + (s & 1), steps, &alpha);
            for (int k = 0; k < 3; k++) {
                sum[k] += numbers[steps[k]];
                whole[k] += steps[k];
            }
            sum[3] += alpha;
        }
        for (int k = 0; k < 3; k++) {
            steps[k] = curved ? BroadcomV3D71PlaneStep(sum[k] / 4, YES) : (whole[k] + 2) >> 2;
        }
        putSteps(format, pixels, NULL, i, steps, sum[3] / 4);
    }
}

NSUInteger BroadcomV3D71PixelOfColour(MTLPixelFormat format, MTLClearColor colour, uint8_t pixel[16])
{
    double c[4] = {(float)colour.red, (float)colour.green, (float)colour.blue, (float)colour.alpha}; // as a program of the GPU has them
    if (BroadcomV3D71WithAlpha(format) != format) {
        format = BroadcomV3D71WithAlpha(format);
        c[3] = 1;
    }
    switch (format) {
    case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatRG8Unorm_sRGB: case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB:
        for (int i = 0; i < 3; i++) {
            c[i] = encoded(c[i]);
        }
        break;
    default:
        break;
    }
    // most formats: so many channels of so many bits, each alike
    uint32_t (*channel)(double, uint32_t) = NULL;
    uint32_t channels = 0, bits = 0, word = 0;
    switch (format) {
    case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Unorm_sRGB: channel = unorm; channels = 1; bits = 8; break;
    case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Unorm_sRGB: channel = unorm; channels = 2; bits = 8; break;
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB: channel = unorm; channels = 4; bits = 8; break;
    case MTLPixelFormatR16Unorm: channel = unorm; channels = 1; bits = 16; break;
    case MTLPixelFormatRG16Unorm: channel = unorm; channels = 2; bits = 16; break;
    case MTLPixelFormatRGBA16Unorm: channel = unorm; channels = 4; bits = 16; break;
    case MTLPixelFormatR8Snorm: channel = snorm; channels = 1; bits = 8; break;
    case MTLPixelFormatRG8Snorm: channel = snorm; channels = 2; bits = 8; break;
    case MTLPixelFormatRGBA8Snorm: channel = snorm; channels = 4; bits = 8; break;
    case MTLPixelFormatR16Snorm: channel = snorm; channels = 1; bits = 16; break;
    case MTLPixelFormatRG16Snorm: channel = snorm; channels = 2; bits = 16; break;
    case MTLPixelFormatRGBA16Snorm: channel = snorm; channels = 4; bits = 16; break;
    case MTLPixelFormatR8Uint: channel = whole; channels = 1; bits = 8; break;
    case MTLPixelFormatRG8Uint: channel = whole; channels = 2; bits = 8; break;
    case MTLPixelFormatRGBA8Uint: channel = whole; channels = 4; bits = 8; break;
    case MTLPixelFormatR16Uint: channel = whole; channels = 1; bits = 16; break;
    case MTLPixelFormatRG16Uint: channel = whole; channels = 2; bits = 16; break;
    case MTLPixelFormatRGBA16Uint: channel = whole; channels = 4; bits = 16; break;
    case MTLPixelFormatR32Uint: channel = whole; channels = 1; bits = 32; break;
    case MTLPixelFormatRG32Uint: channel = whole; channels = 2; bits = 32; break;
    case MTLPixelFormatRGBA32Uint: channel = whole; channels = 4; bits = 32; break;
    case MTLPixelFormatR8Sint: channel = wholeSigned; channels = 1; bits = 8; break;
    case MTLPixelFormatRG8Sint: channel = wholeSigned; channels = 2; bits = 8; break;
    case MTLPixelFormatRGBA8Sint: channel = wholeSigned; channels = 4; bits = 8; break;
    case MTLPixelFormatR16Sint: channel = wholeSigned; channels = 1; bits = 16; break;
    case MTLPixelFormatRG16Sint: channel = wholeSigned; channels = 2; bits = 16; break;
    case MTLPixelFormatRGBA16Sint: channel = wholeSigned; channels = 4; bits = 16; break;
    case MTLPixelFormatR32Sint: channel = wholeSigned; channels = 1; bits = 32; break;
    case MTLPixelFormatRG32Sint: channel = wholeSigned; channels = 2; bits = 32; break;
    case MTLPixelFormatRGBA32Sint: channel = wholeSigned; channels = 4; bits = 32; break;
    case MTLPixelFormatR16Float: channels = 1; bits = 16; break;
    case MTLPixelFormatRG16Float: channels = 2; bits = 16; break;
    case MTLPixelFormatRGBA16Float: channels = 4; bits = 16; break;
    case MTLPixelFormatR32Float: channels = 1; bits = 32; break;
    case MTLPixelFormatRG32Float: channels = 2; bits = 32; break;
    case MTLPixelFormatRGBA32Float: channels = 4; bits = 32; break;
    // the others: what is in the pixel from the lowest bit on
    case MTLPixelFormatA8Unorm:
        pixel[0] = (uint8_t)unorm(c[3], 8);
        return 1;
    case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB:
        word = unorm(c[2], 8) | unorm(c[1], 8) << 8 | unorm(c[0], 8) << 16 | unorm(c[3], 8) << 24;
        break;
    case MTLPixelFormatB5G6R5Unorm: word = unorm(c[2], 5) | unorm(c[1], 6) << 5 | unorm(c[0], 5) << 11; bits = 16; break;
    case MTLPixelFormatA1BGR5Unorm: word = unorm(c[3], 1) | unorm(c[2], 5) << 1 | unorm(c[1], 5) << 6 | unorm(c[0], 5) << 11; bits = 16; break;
    case MTLPixelFormatABGR4Unorm: word = unorm(c[3], 4) | unorm(c[2], 4) << 4 | unorm(c[1], 4) << 8 | unorm(c[0], 4) << 12; bits = 16; break;
    case MTLPixelFormatBGR5A1Unorm: word = unorm(c[2], 5) | unorm(c[1], 5) << 5 | unorm(c[0], 5) << 10 | unorm(c[3], 1) << 15; bits = 16; break;
    case MTLPixelFormatRGB10A2Unorm: word = unorm(c[0], 10) | unorm(c[1], 10) << 10 | unorm(c[2], 10) << 20 | unorm(c[3], 2) << 30; break;
    case MTLPixelFormatBGR10A2Unorm: word = unorm(c[2], 10) | unorm(c[1], 10) << 10 | unorm(c[0], 10) << 20 | unorm(c[3], 2) << 30; break;
    case MTLPixelFormatRGB10A2Uint: word = whole(c[0], 10) | whole(c[1], 10) << 10 | whole(c[2], 10) << 20 | whole(c[3], 2) << 30; break;
    case MTLPixelFormatRG11B10Float: word = small(c[0], 6) | small(c[1], 6) << 11 | small(c[2], 5) << 22; break;
    case MTLPixelFormatRGB9E5Float: word = BroadcomV3D71SharedExponent(c, YES); break;
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved: // its alpha is no part of the pixel
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB: {
        const BOOL curved = BroadcomV3D71IsCurved(format);
        const uint32_t steps[3] = {BroadcomV3D71PlaneStep(c[0], curved), BroadcomV3D71PlaneStep(c[1], curved), BroadcomV3D71PlaneStep(c[2], curved)};
        uint64_t whole = 0;
        putSteps(format, &whole, NULL, 0, steps, c[3]);
        whole &= format == MTLPixelFormatBGR10_XR || format == MTLPixelFormatBGR10_XR_sRGB ? 0x3fffffff : UINT64_MAX; // an M4 fills with 0 there, and draws 3
        const NSUInteger bytes = format == MTLPixelFormatBGRA10_XR || format == MTLPixelFormatBGRA10_XR_sRGB ? 8 : 4;
        memcpy(pixel, &whole, bytes);
        return bytes;
    }
    default:
        return 0;
    }
    if (channels == 0) {
        const NSUInteger bytes = bits == 16 ? 2 : 4;
        memcpy(pixel, &word, bytes); // the CPU's and the GPU's lowest byte first
        return bytes;
    }
    for (uint32_t i = 0; i < channels; i++) {
        const uint32_t value = channel != NULL ? channel(c[i], bits) : bits == 16 ? half(c[i]) : single(c[i]);
        memcpy(pixel + i * bits / 8, &value, bits / 8);
    }
    return channels * bits / 8;
}

#pragma mark A texture's smaller levels

enum Channel { kNoChannel, kByte, kByteOfLight, kSignedByte, kWord, kSignedWord, kHalf, kFloat, kPacked };

/// What the channels of a format are, if levels are made of it, and how many
static enum Channel channelsOf(MTLPixelFormat format, NSUInteger *count)
{
    switch (BroadcomV3D71WithAlpha(format)) {
    case MTLPixelFormatR8Unorm: case MTLPixelFormatA8Unorm:
        *count = 1;
        return kByte;
    case MTLPixelFormatRG8Unorm:
        *count = 2;
        return kByte;
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm:
        *count = 4;
        return kByte;
    case MTLPixelFormatR8Unorm_sRGB:
        *count = 1;
        return kByteOfLight;
    case MTLPixelFormatRG8Unorm_sRGB:
        *count = 2;
        return kByteOfLight;
    case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB:
        *count = 4;
        return kByteOfLight;
    case MTLPixelFormatR16Float:
        *count = 1;
        return kHalf;
    case MTLPixelFormatRG16Float:
        *count = 2;
        return kHalf;
    case MTLPixelFormatRGBA16Float:
        *count = 4;
        return kHalf;
    case MTLPixelFormatR32Float:
        *count = 1;
        return kFloat;
    case MTLPixelFormatRG32Float:
        *count = 2;
        return kFloat;
    case MTLPixelFormatRGBA32Float:
        *count = 4;
        return kFloat;
    case MTLPixelFormatR8Snorm:
        *count = 1;
        return kSignedByte;
    case MTLPixelFormatRG8Snorm:
        *count = 2;
        return kSignedByte;
    case MTLPixelFormatRGBA8Snorm:
        *count = 4;
        return kSignedByte;
    case MTLPixelFormatR16Unorm:
        *count = 1;
        return kWord;
    case MTLPixelFormatRG16Unorm:
        *count = 2;
        return kWord;
    case MTLPixelFormatRGBA16Unorm:
        *count = 4;
        return kWord;
    case MTLPixelFormatR16Snorm:
        *count = 1;
        return kSignedWord;
    case MTLPixelFormatRG16Snorm:
        *count = 2;
        return kSignedWord;
    case MTLPixelFormatRGBA16Snorm:
        *count = 4;
        return kSignedWord;
    case MTLPixelFormatB5G6R5Unorm: case MTLPixelFormatA1BGR5Unorm: case MTLPixelFormatABGR4Unorm: case MTLPixelFormatBGR5A1Unorm:
    case MTLPixelFormatRGB10A2Unorm: case MTLPixelFormatBGR10A2Unorm: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float:
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB:
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved: // the colours: their alpha is a picture of its own, of bytes
        *count = 4;
        return kPacked;
    default:
        return kNoChannel;
    }
}

/// The pixels that are one number of 16 or 32 bits: how many bits each channel has, from the lowest on. Whole numbers but for two formats of
/// floats, whose channels have five bits of exponent each, or together.
static const uint8_t *fieldsOf(MTLPixelFormat format)
{
    static const uint8_t k565[4] = {5, 6, 5, 0}, k1555[4] = {1, 5, 5, 5}, k4444[4] = {4, 4, 4, 4}, k5551[4] = {5, 5, 5, 1}, k1010102[4] = {10, 10, 10, 2},
                         k111110[4] = {11, 11, 10, 0};
    switch (format) {
    case MTLPixelFormatB5G6R5Unorm: return k565;
    case MTLPixelFormatA1BGR5Unorm: return k1555;
    case MTLPixelFormatABGR4Unorm: return k4444;
    case MTLPixelFormatBGR5A1Unorm: return k5551;
    case MTLPixelFormatRG11B10Float: return k111110;
    default: return k1010102;
    }
}

/// Adds a line of packed pixels, `weight` times, to `sum`, four channels each: whole numbers as they are, floats by their value
static void addPacked(MTLPixelFormat format, const uint8_t *line, NSUInteger pixels, float weight, float *sum)
{
    if (BroadcomV3D71IsExtended(format)) { // the light, or the steps themselves
        for (NSUInteger x = 0; x < pixels; x++) {
            uint32_t steps[3];
            double alpha;
            stepsOf(format, line, NULL, x, steps, &alpha);
            for (int c = 0; c < 3; c++) {
                sum[4 * x + c] += weight * (BroadcomV3D71IsCurved(format) ? (float)BroadcomV3D71PlaneValue(steps[c], YES) : (float)steps[c]);
            }
            sum[4 * x + 3] += weight * (float)alpha;
        }
        return;
    }
    const uint8_t *const bits = fieldsOf(format);
    const uint32_t at[4] = {0, bits[0], bits[0] + bits[1], bits[0] + bits[1] + bits[2]};
    const BOOL small = at[3] + bits[3] == 16;
    for (NSUInteger x = 0; x < pixels; x++) {
        const uint32_t word = small ? ((const uint16_t *)line)[x] : ((const uint32_t *)line)[x];
        if (format == MTLPixelFormatRGB9E5Float) {
            const float one = weight * ldexpf(1, (int)(word >> 27) - 24);
            for (int c = 0; c < 3; c++) {
                sum[4 * x + c] += one * (float)(word >> (9 * c) & 511);
            }
        } else if (format == MTLPixelFormatRG11B10Float) {
            for (int c = 0; c < 3; c++) { // the upper bits of a half without its sign
                const uint16_t half = (uint16_t)((word >> at[c] & ((1u << bits[c]) - 1)) << (15 - bits[c]));
                _Float16 value;
                memcpy(&value, &half, sizeof(value));
                sum[4 * x + c] += weight * (float)value;
            }
        } else {
            for (int c = 0; c < 4; c++) {
                sum[4 * x + c] += weight * (float)(word >> at[c] & ((1u << bits[c]) - 1));
            }
        }
    }
}

static void putPacked(MTLPixelFormat format, const float *sum, NSUInteger pixels, uint8_t *line)
{
    if (BroadcomV3D71IsExtended(format)) {
        for (NSUInteger x = 0; x < pixels; x++) {
            uint32_t steps[3];
            for (int c = 0; c < 3; c++) {
                steps[c] = BroadcomV3D71IsCurved(format) ? BroadcomV3D71PlaneStep(sum[4 * x + c], YES) : (uint32_t)rintf(sum[4 * x + c]);
            }
            putSteps(format, line, NULL, x, steps, sum[4 * x + 3]);
        }
        return;
    }
    const uint8_t *const bits = fieldsOf(format);
    const uint32_t at[4] = {0, bits[0], bits[0] + bits[1], bits[0] + bits[1] + bits[2]};
    const BOOL narrow = at[3] + bits[3] == 16;
    for (NSUInteger x = 0; x < pixels; x++) {
        const float *const v = &sum[4 * x];
        uint32_t word = 0;
        if (format == MTLPixelFormatRGB9E5Float) {
            // through halves, and then cut off: to the bit what an Apple M4 makes of each four pixels
            word = sharedExponent(trunc, (const double[3]){BroadcomV3D71HalfOfMean(v[0]), BroadcomV3D71HalfOfMean(v[1]), BroadcomV3D71HalfOfMean(v[2])});
        } else if (format == MTLPixelFormatRG11B10Float) {
            word = small(v[0], 6) | small(v[1], 6) << 11 | small(v[2], 5) << 22;
        } else {
            for (int c = 0; c < 4; c++) {
                word |= (uint32_t)rintf(v[c]) << at[c]; // halfway the even one, as for bytes
            }
        }
        if (narrow) {
            ((uint16_t *)line)[x] = (uint16_t)word;
        } else {
            ((uint32_t *)line)[x] = word;
        }
    }
}

BOOL BroadcomV3D71CanMakeLevels(MTLPixelFormat format)
{
    NSUInteger count;
    return channelsOf(format, &count) != kNoChannel;
}

enum { kLightSteps = 4096 };
static float lightOf[256];               // of each byte of an sRGB format, from 0 to 1
static float lightAbove[256];            // from here on the next byte is nearer
static uint8_t byteAt[kLightSteps + 1];  // of the light at each step. From one step to the next there is no more than one byte.

static double lightOfByte(double byte)
{
    const double v = byte / 255;
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

static void makeLight(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int i = 0; i < 256; i++) {
            lightOf[i] = (float)lightOfByte(i);
            lightAbove[i] = i == 255 ? INFINITY : (float)lightOfByte(i + 0.5);
        }
        for (int i = 0, byte = 0; i <= kLightSteps; i++) {
            while ((float)i / kLightSteps >= lightAbove[byte]) {
                byte++;
            }
            byteAt[i] = (uint8_t)byte;
        }
    });
}

static uint8_t byteOfLight(float light)
{
    const float v = light > 0 ? MIN(light, 1.0f) : 0;
    const uint8_t byte = byteAt[(int)(v * kLightSteps)];
    return byte + (v >= lightAbove[byte]);
}

void BroadcomV3D71MixCurved(uint8_t *pixels, const uint8_t *upper, const uint8_t *lower, NSUInteger count, NSUInteger channels)
{
    makeLight();
    for (NSUInteger i = 0; i < count * channels; i++) {
        const NSUInteger at = i / channels * 2 * channels + i % channels;
        pixels[i] = byteOfLight(0.25f * (lightOf[upper[at]] + lightOf[upper[at + channels]] + lightOf[lower[at]] + lightOf[lower[at + channels]]));
    }
}

/// Adds a line of `n` channels, `weight` times, to `sum`. The line is in memory of the program's own that a core has in its cache.
static void addLine(enum Channel kind, NSUInteger count, const uint8_t *line, NSUInteger n, float weight, float *sum)
{
    switch (kind) {
    case kByte:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * line[i];
        }
        break;
    case kByteOfLight:
        for (NSUInteger i = 0; i < n; i++) {
            // the alpha is no light
            sum[i] += weight * (count == 4 && i % 4 == 3 ? line[i] : lightOf[line[i]]);
        }
        break;
    case kSignedByte:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * MAX((float)((const int8_t *)line)[i], -127.0f); // -128 is -1 as -127 is
        }
        break;
    case kWord:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * ((const uint16_t *)line)[i];
        }
        break;
    case kSignedWord:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * MAX((float)((const int16_t *)line)[i], -32767.0f);
        }
        break;
    case kHalf:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * (float)((const _Float16 *)line)[i];
        }
        break;
    default:
        for (NSUInteger i = 0; i < n; i++) {
            sum[i] += weight * ((const float *)line)[i];
        }
        break;
    }
}

/// The channels of a line as the format has them. Halfway between two bytes the even one: always the larger one would make each level
/// a little lighter than the one above.
static void putLine(enum Channel kind, NSUInteger count, const float *sum, NSUInteger n, uint8_t *line)
{
    switch (kind) {
    case kByte:
        for (NSUInteger i = 0; i < n; i++) {
            line[i] = (uint8_t)rintf(sum[i]);
        }
        break;
    case kByteOfLight:
        for (NSUInteger i = 0; i < n; i++) {
            line[i] = count == 4 && i % 4 == 3 ? (uint8_t)rintf(sum[i]) : byteOfLight(sum[i]);
        }
        break;
    case kSignedByte:
        for (NSUInteger i = 0; i < n; i++) {
            ((int8_t *)line)[i] = (int8_t)rintf(sum[i]);
        }
        break;
    case kWord:
        for (NSUInteger i = 0; i < n; i++) {
            ((uint16_t *)line)[i] = (uint16_t)rintf(sum[i]);
        }
        break;
    case kSignedWord:
        for (NSUInteger i = 0; i < n; i++) {
            ((int16_t *)line)[i] = (int16_t)rintf(sum[i]);
        }
        break;
    case kHalf:
        for (NSUInteger i = 0; i < n; i++) {
            ((_Float16 *)line)[i] = (_Float16)sum[i];
        }
        break;
    default:
        memcpy(line, sum, n * 4);
        break;
    }
}

/// The two pixels above that a pixel is made from, along one dimension, and how much the second counts
struct Between {
    NSUInteger first, second;
    float weight;
};

static struct Between between(NSUInteger at, NSUInteger size, NSUInteger above)
{
    // the centre of the pixel among the centres of those above, in halves of a `size`th so that no rounding is in it
    const NSUInteger centre = (2 * at + 1) * above - size, first = centre / (2 * size);
    const float weight = (float)(centre % (2 * size)) / (float)(2 * size);
    return (struct Between){first, weight == 0 ? first : first + 1, weight};
}

void BroadcomV3D71MakeLevel(MTLPixelFormat format, const struct BroadcomV3D71Part *to, const struct BroadcomV3D71Part *from)
{
    NSUInteger count = 0;
    const enum Channel kind = channelsOf(format, &count);
    if (kind == kNoChannel) {
        return;
    }
    makeLight();
    const NSUInteger rows = to->height * to->depth, channels = from->width * count, line = from->width * from->pixelBytes;
    const NSUInteger bands = line * from->height * from->depth >= 256 * 1024 ? MIN(8u, rows) : 1;
    // The memory of a texture is in no cache: a line is read and written as a whole, into and from this program's own
    struct Between *const columns = malloc(to->width * sizeof(*columns));
    uint8_t *const lines = malloc(bands * line);
    float *const sums = malloc(bands * channels * 2 * sizeof(float));
    for (NSUInteger x = 0; columns != NULL && x < to->width; x++) {
        columns[x] = between(x, to->width, from->width);
    }
    const BOOL halves = from->width == 2 * to->width;
    void (^band)(size_t) = ^(size_t b) {
        uint8_t *const own = lines + b * line;
        float *const sum = sums + b * 2 * channels, *const made = sum + channels;
        for (NSUInteger row = rows * b / bands; row < rows * (b + 1) / bands; row++) {
            const struct Between y = between(row % to->height, to->height, from->height), z = between(row / to->height, to->depth, from->depth);
            memset(sum, 0, channels * sizeof(float));
            for (int i = 0; i < 4; i++) {
                const float weight = ((i & 1) != 0 ? y.weight : 1 - y.weight) * ((i & 2) != 0 ? z.weight : 1 - z.weight);
                if (weight != 0) { // or a line that does not count, nor its infinities
                    memcpy(own, from->bytes + from->imageBytes * ((i & 2) != 0 ? z.second : z.first)
                           + from->rowBytes * ((i & 1) != 0 ? y.second : y.first), line);
                    if (kind == kPacked) {
                        addPacked(format, own, from->width, weight, sum);
                    } else {
                        addLine(kind, count, own, channels, weight, sum);
                    }
                }
            }
            if (halves && count == 4) {
                for (NSUInteger x = 0; x < to->width; x++) {
                    for (NSUInteger c = 0; c < 4; c++) {
                        made[4 * x + c] = 0.5f * (sum[8 * x + c] + sum[8 * x + 4 + c]);
                    }
                }
            } else {
                for (NSUInteger x = 0; x < to->width; x++) {
                    const struct Between between = columns[x];
                    for (NSUInteger c = 0; c < count; c++) {
                        const float one = sum[between.first * count + c];
                        made[x * count + c] = between.weight == 0 ? one : one * (1 - between.weight) + sum[between.second * count + c] * between.weight;
                    }
                }
            }
            if (kind == kPacked) {
                putPacked(format, made, to->width, own);
            } else {
                putLine(kind, count, made, to->width * count, own);
            }
            memcpy(to->bytes + to->imageBytes * (row / to->height) + to->rowBytes * (row % to->height), own, to->width * to->pixelBytes);
        }
    };
    if (columns != NULL && lines != NULL && sums != NULL) {
        if (bands > 1) {
            dispatch_apply(bands, DISPATCH_APPLY_AUTO, band);
        } else {
            band(0);
        }
    }
    free(columns);
    free(lines);
    free(sums);
}
