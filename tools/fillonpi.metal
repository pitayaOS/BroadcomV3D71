// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/fillonpi.m: the bits of a texture's pixels as a function gets them, line after line into a buffer, in words of 32 bits. One for each size of a pixel, through a view of whole numbers of that size.
// Behind the last pixel of a line the word is filled up with 0. A number that is larger than its pixel would spoil the one beside it
#include <metal_stdlib>
using namespace metal;

struct How {
    uint width, height; // of the picture
    uint words;         // of a line in the buffer
};

kernel void bytes1(texture2d<uint, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x >= how.words || at.y >= how.height) {
        return;
    }
    uint word = 0;
    for (uint k = 0; k < 4; k++) {
        const uint x = 4 * at.x + k;
        if (x < how.width) {
            word |= from.read(uint2(x, at.y)).r << (8 * k);
        }
    }
    to[at.y * how.words + at.x] = word;
}

kernel void bytes2(texture2d<uint, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x >= how.words || at.y >= how.height) {
        return;
    }
    uint word = from.read(uint2(2 * at.x, at.y)).r;
    if (2 * at.x + 1 < how.width) {
        word |= from.read(uint2(2 * at.x + 1, at.y)).r << 16;
    }
    to[at.y * how.words + at.x] = word;
}

kernel void bytes4(texture2d<uint, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < how.width && at.y < how.height) {
        to[at.y * how.words + at.x] = from.read(at).r;
    }
}

kernel void bytes8(texture2d<uint, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < how.width && at.y < how.height) {
        const uint4 pixel = from.read(at);
        for (uint k = 0; k < 2; k++) {
            to[at.y * how.words + 2 * at.x + k] = pixel[k];
        }
    }
}

kernel void bytes16(texture2d<uint, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < how.width && at.y < how.height) {
        const uint4 pixel = from.read(at);
        for (uint k = 0; k < 4; k++) {
            to[at.y * how.words + 4 * at.x + k] = pixel[k];
        }
    }
}

// And of a texture in wide colours, whose pixels are no whole numbers of that size: the 16-bit floats that a function gets, red first
kernel void halves(texture2d<half, access::read> from [[texture(0)]], device uint *to [[buffer(0)]], constant How &how [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < how.width && at.y < how.height) {
        const uint2 pixel = as_type<uint2>(from.read(at));
        to[at.y * how.words + 2 * at.x] = pixel.x;
        to[at.y * how.words + 2 * at.x + 1] = pixel.y;
    }
}
