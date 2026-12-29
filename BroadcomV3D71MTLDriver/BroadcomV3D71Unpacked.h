// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Unpacked.h
//  BroadcomV3D71MTLDriver
//
//  Pictures that V3D's texture unit cannot read, as pixels that it can: the CPU makes these when a texture's copy for sampling is made. Video with its
//  brightness and its colours in two planes, and pairs of pixels that have one colour.
//

#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// How Metal's formats for a whole surface of video are made (MTLPixelFormatYCBCR..._2P, 540 to 545, which no header of Apple's has; VideoToolbox asks for
/// them). Its first plane has the brightness, of `bytes` a pixel, and the second a pair of Cb and Cr, as large each, for `across` x `down` pixels.
struct BroadcomV3D71Video {
    uint8_t bytes, across, down;
};
enum { kBroadcomV3D71FirstVideo = 540, kBroadcomV3D71LastVideo = 545 };
/// NULL: the format is none of them
const struct BroadcomV3D71Video *BroadcomV3D71VideoOf(unsigned long format);

/// A line of such a picture, `width` pixels of four bytes: a function gets Cr as red, the brightness as green and Cb as blue, as numbers from 0 to 1 of 8 or
/// 10 bits, with no matrix, range or curve. `colours` are the line of pairs that the pixels lie in, and `beside` the one next to them above or below, which
/// of a picture with a pair for each line is not looked at. Between pairs an Apple M4 mixes, and so does this: 9, 3, 3 and 1 parts of 16, rounded half up.
/// `room` is for 4 x (width + 4) numbers.
void BroadcomV3D71VideoLine(const struct BroadcomV3D71Video *video, uint32_t *to, const void *brightness, const void *colours, const void *beside, uint32_t width,
                            uint16_t *room);

/// A line of `width` pixels in pairs, four bytes each: the two brightnesses and one Cb and Cr, mixed as above. `colourFirst`: Cb Y Cr Y (BGRG422), else
/// Y Cb Y Cr (GBGR422).
void BroadcomV3D71PairLine(bool colourFirst, uint32_t *to, const uint8_t *from, uint32_t width, uint16_t *room);

/// PVRTC: a level of `across` x `down` blocks of 8 bytes, each of 4 x 4 pixels or, with two bits a pixel, 8 x 4. (BroadcomV3D71PVRTC.c.) In memory the blocks are
/// not in rows: the bits of a block's place take turns in its number, that of the row first. NULL: there was no memory. The caller frees it.
struct BroadcomV3D71PVRTC;
struct BroadcomV3D71PVRTC *BroadcomV3D71PVRTCBegin(const uint8_t *from, uint32_t across, uint32_t down, int two);
/// A line of `width` pixels of it, red, green, blue and alpha in a byte each
void BroadcomV3D71PVRTCLine(const struct BroadcomV3D71PVRTC *all, uint8_t *to, uint32_t y, uint32_t width);
/// Such a level's blocks between the order in memory and rows; with `rowBytes` of 0 between that and the order with the bits of the column first
void BroadcomV3D71PVRTCRows(uint8_t *rows, uint8_t *turned, uint32_t across, uint32_t down, size_t rowBytes, int toRows);

/// Blocks of ASTC, of high range or low, as 16-bit floats: `across` x `down` pixels each, `width` x `height` in all (BroadcomV3D71ASTC.c)
void BroadcomV3D71ASTCRows(const uint8_t *from, size_t fromRow, uint8_t *to, size_t toRow, unsigned across, unsigned down, uint32_t width, uint32_t height);
