// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DTiles.cpp
//  BroadcomV3D71
//

#include "V3DTiles.h"

namespace {

// Commands of the GPU's lists, and how long the one for a group is
constexpr uint8_t kEndOfRendering = 13, kReturnFromSubList = 18, kSupertileCoordinates = 23;
constexpr uint32_t kCoordinatesBytes = 3;
constexpr uint8_t kNotSorted = 0; // "halt", with which no tile's list begins

} // namespace

bool
V3DTiles::open(const BroadcomV3D71Draw &d, void *memory, uint32_t address, uint32_t bytes)
{
    const uint32_t tiles = uint32_t(d.tilesAcross) * d.tilesDown;
    if (memory == nullptr || d.binStart == d.binEnd || tiles == 0 || tiles > kMostTiles || d.tileListBytes < 64 || d.groupWidth == 0
        || d.groupHeight == 0 || d.left >= d.right || d.top >= d.bottom || uint32_t(d.right - 1) * d.groupWidth >= d.tilesAcross
        || uint32_t(d.bottom - 1) * d.groupHeight >= d.tilesDown) {
        return false;
    }
    const uint64_t end = uint64_t(address) + bytes, groups = uint64_t(d.right - d.left) * (d.bottom - d.top);
    if (d.tileLists < address || d.tileLists + uint64_t(tiles) * d.tileListBytes > end || d.coordinates < address || d.coordinates < d.renderStart
        || d.coordinates + groups * kCoordinatesBytes + 1 > d.renderEnd || d.renderEnd > end) {
        return false;
    }
    _lists = static_cast<uint8_t *>(memory) + (d.tileLists - address);
    _coordinates = static_cast<uint8_t *>(memory) + (d.coordinates - address);
    _draw = d;
    for (uint32_t i = 0; i < tiles; i++) {
        _lists[i * d.tileListBytes] = kNotSorted;
    }
    return true;
}

bool
V3DTiles::isEmpty(uint32_t column, uint32_t row) const
{
    const auto least = [](uint32_t a, uint32_t b) { return a < b ? a : b; };
    const uint32_t endX = least((column + 1) * _draw.groupWidth, _draw.tilesAcross), endY = least((row + 1) * _draw.groupHeight, _draw.tilesDown);
    for (uint32_t y = row * _draw.groupHeight; y < endY; y++) {
        for (uint32_t x = column * _draw.groupWidth; x < endX; x++) {
            if (_lists[(y * _draw.tilesAcross + x) * _draw.tileListBytes] != kReturnFromSubList) {
                return false;
            }
        }
    }
    return true;
}

uint32_t
V3DTiles::shorten(uint32_t *end) const
{
    uint32_t groups = 0;
    for (uint32_t row = _draw.top; row < _draw.bottom; row++) {
        for (uint32_t column = _draw.left; column < _draw.right; column++) {
            if (!isEmpty(column, row)) {
                volatile uint8_t *command = _coordinates + kCoordinatesBytes * groups++;
                command[0] = kSupertileCoordinates;
                command[1] = static_cast<uint8_t>(column);
                command[2] = static_cast<uint8_t>(row);
            }
        }
    }
    _coordinates[kCoordinatesBytes * groups] = kEndOfRendering;
    *end = _draw.coordinates + kCoordinatesBytes * groups + 1;
    return groups;
}
