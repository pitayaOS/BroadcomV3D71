// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Tiles.cpp
//
//  Which tiles of a drawing are rendered.
//

#include "Sharing.h"
#include <cstring>
#include <memory>
#include <random>
#include <vector>
#include "Model.h"
#include "V3DTiles.h"
#include "../BroadcomV3D71MTLDriver/BroadcomV3D71Drawn.h"

namespace {

constexpr uint32_t kBase = 0x02100000;
constexpr uint8_t kEmpty = 18, kDrawn = 56; // the first command of a tile's list: return, or the format of its primitives

/// A pass over 1920 x 1080 in tiles of 64 x 64, two of them in a group, as the plug-in lays it out
struct Pass {
    std::vector<uint8_t> memory = std::vector<uint8_t>(0x20000, 0xa5);
    BroadcomV3D71Draw draw = {};

    Pass()
    {
        draw = { .binStart = kBase, .binEnd = kBase + 100, .tileState = 0, .tileLists = kBase + 0x4000, .tileListsBytes = 0x1c000,
                 .renderStart = kBase + 0x200, .renderEnd = kBase + 0x300 + 3 * 255 + 1, .milliseconds = 0, .handle = 1, .tilesAcross = 30,
                 .tilesDown = 17, .tileListBytes = 128, .groupWidth = 2, .groupHeight = 1, .left = 0, .top = 0, .right = 15, .bottom = 17,
                 .coordinates = kBase + 0x300 };
    }
    bool open(V3DTiles *tiles) { return tiles->open(draw, memory.data(), kBase, static_cast<uint32_t>(memory.size())); }
    uint8_t &list(uint32_t x, uint32_t y) { return memory[0x4000 + 128 * (y * draw.tilesAcross + x)]; }
    /// What the binner leaves when nothing is drawn
    void
    sort()
    {
        for (uint32_t i = 0; i < uint32_t(draw.tilesAcross) * draw.tilesDown; i++) {
            memory[0x4000 + 128 * i] = kEmpty;
        }
    }
    bool names(const std::vector<uint8_t> &commands) const { return memcmp(memory.data() + 0x300, commands.data(), commands.size()) == 0; }
};

/// What the plug-in reads from the list afterwards
bool
reads(const Pass &p, uint32_t count, uint32_t left, uint32_t top, uint32_t right, uint32_t bottom)
{
    const BroadcomV3D71DrawnGroups d = BroadcomV3D71GroupsDrawn(p.memory.data() + 0x300, uint32_t(p.draw.right - p.draw.left) * (p.draw.bottom - p.draw.top));
    return d.count == count && d.left == left && d.top == top && d.right == right && d.bottom == bottom;
}

} // namespace

void
onlyTilesWithSomethingAreNamed()
{
    Pass p;
    V3DTiles tiles;
    uint32_t end = 0;
    CHECK(!tiles.isOpen() && p.open(&tiles) && tiles.isOpen());
    // the binner has written nothing yet, or it is not to be seen: all are drawn
    CHECK(tiles.shorten(&end) == 255 && end == p.draw.renderEnd && p.names({ 23, 0, 0, 23, 1, 0 }) && reads(p, 255, 0, 0, 15, 17));
    p.sort();
    CHECK(tiles.shorten(&end) == 0 && end == p.draw.coordinates + 1 && p.names({ 13 }) && reads(p, 0, 0, 0, 0, 0));
    p.list(10, 7) = p.list(11, 8) = p.list(29, 16) = kDrawn; // a caret over two tiles, and the last corner
    CHECK(tiles.shorten(&end) == 3 && end == p.draw.coordinates + 10 && p.names({ 23, 5, 7, 23, 5, 8, 23, 14, 16, 13 }) && reads(p, 3, 5, 7, 15, 17));
    // what is outside the groups that the pass names stays outside
    p.draw.left = 5;
    p.draw.right = 6;
    p.draw.top = 8;
    CHECK(p.open(&tiles));
    p.sort();
    p.list(10, 7) = p.list(11, 8) = p.list(29, 16) = kDrawn;
    CHECK(tiles.shorten(&end) == 1 && p.names({ 23, 5, 8, 13 }) && reads(p, 1, 5, 8, 6, 9));
    // an odd number of tiles: the last group is half outside, where the next row's first tile must not count
    Pass odd;
    odd.draw.tilesAcross = 29;
    CHECK(odd.open(&tiles));
    odd.sort();
    odd.list(0, 4) = kDrawn;
    CHECK(tiles.shorten(&end) == 1 && odd.names({ 23, 0, 4, 13 }));
}

void
numbersOfTilesThatMakeNoSenseAreRefused()
{
    const auto refuses = [](void (*breaks)(BroadcomV3D71Draw &)) {
        Pass p;
        breaks(p.draw);
        const std::vector<uint8_t> before = p.memory;
        V3DTiles tiles;
        return !p.open(&tiles) && !tiles.isOpen() && p.memory == before;
    };
    CHECK(refuses([](auto &d) { d.binEnd = d.binStart; }));   // nothing is sorted: the lists are not made
    CHECK(refuses([](auto &d) { d.tilesAcross = 0; }));
    CHECK(refuses([](auto &d) { d.tilesDown = 0xffff; }));
    CHECK(refuses([](auto &d) { d.tileListBytes = 0; }));
    CHECK(refuses([](auto &d) { d.groupWidth = 0; }));
    CHECK(refuses([](auto &d) { d.right = 0; }));
    CHECK(refuses([](auto &d) { d.right = 16; }));            // a group beyond the picture
    CHECK(refuses([](auto &d) { d.bottom = 18; }));
    CHECK(refuses([](auto &d) { d.tileLists = kBase - 128; }));
    CHECK(refuses([](auto &d) { d.tileLists = kBase + 0x20000 - 128 * 30 * 17 + 1; }));
    CHECK(refuses([](auto &d) { d.coordinates = d.renderStart - 1; }));
    CHECK(refuses([](auto &d) { d.coordinates += 1; }));      // the list would end after its end
    CHECK(refuses([](auto &d) { d.renderEnd = kBase + 0x20001; }));
    CHECK(refuses([](auto &d) { d.coordinates = d.renderEnd = 0xffffffff; }));

    // A good drawing of which some numbers are broken: refused, or nothing outside the memory is touched, which AddressSanitizer watches
    std::mt19937 random(1);
    unsigned opened = 0;
    for (int i = 0; i < 200000; i++) {
        const uint32_t bytes = 4096;
        const auto memory = std::make_unique<uint8_t[]>(bytes);
        BroadcomV3D71Draw d = { .binStart = 0, .binEnd = 1, .tileLists = kBase + 1024, .renderStart = kBase, .renderEnd = kBase + 512, .tilesAcross = 6,
                                .tilesDown = 4, .tileListBytes = 128, .groupWidth = 2, .groupHeight = 1, .right = 3, .bottom = 4, .coordinates = kBase + 64 };
        const auto any = [&](uint32_t good) { // a little off, a power of two, or anything
            const uint32_t how = random() % 4;
            return how == 0 ? good + random() % 5 - 2 : how == 1 ? 1u << random() % 32 : how == 2 ? good + (random() % 8192 - 4096) : random();
        };
        for (uint32_t broken = random() % 4; broken > 0; broken--) {
            switch (random() % 13) {
            case 0: d.tileLists = any(d.tileLists); break;
            case 1: d.renderStart = any(d.renderStart); break;
            case 2: d.renderEnd = any(d.renderEnd); break;
            case 3: d.tilesAcross = static_cast<uint16_t>(any(d.tilesAcross)); break;
            case 4: d.tilesDown = static_cast<uint16_t>(any(d.tilesDown)); break;
            case 5: d.tileListBytes = static_cast<uint16_t>(any(d.tileListBytes)); break;
            case 6: d.groupWidth = static_cast<uint8_t>(any(d.groupWidth)); break;
            case 7: d.groupHeight = static_cast<uint8_t>(any(d.groupHeight)); break;
            case 8: d.left = static_cast<uint8_t>(any(d.left)); break;
            case 9: d.top = static_cast<uint8_t>(any(d.top)); break;
            case 10: d.right = static_cast<uint8_t>(any(d.right)); break;
            case 11: d.bottom = static_cast<uint8_t>(any(d.bottom)); break;
            default: d.coordinates = any(d.coordinates); break;
            }
        }
        V3DTiles tiles;
        if (tiles.open(d, memory.get(), kBase, bytes)) {
            uint32_t end = 0;
            opened++;
            for (int k = 0; k < 8; k++) {
                memory[random() % bytes] = kEmpty;
            }
            tiles.shorten(&end);
            CHECK(end > d.coordinates && end <= d.renderEnd);
        }
    }
    CHECK(opened > 50000 && opened < 180000);
}
