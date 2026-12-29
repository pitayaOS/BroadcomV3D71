// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DTiles.h
//  BroadcomV3D71
//
//  A drawing loads every tile, draws what was sorted into it, and stores it. A tile in which nothing is drawn comes out as it went in, if
//  the pass loads all that it stores: a blinking caret would move the whole screen through the GPU, twice 8 MB, for two tiles. The
//  program says which such passes are; here, between the two halves, the renderer's list is shortened to the groups of tiles that have
//  something in them.
//
//  What tells them apart is the first byte of a tile's list. The binner ends the list of every tile, so that one without anything begins
//  with the command that returns from it (seen on V3D 7.1.7). Before the job that byte is set to one that no list begins with, so that
//  nothing old is taken for the binner's: whatever is not surely empty is drawn.
//

#pragma once

#include "BroadcomV3D71Interface.h"

class V3DTiles {
public:
    /// The program's numbers for its own memory, which the GPU has at `address`, and the kernel at `memory`. false: they do not make
    /// sense, and nothing was written. Else the lists are marked, and the binner has to run.
    bool open(const BroadcomV3D71Draw &draw, void *memory, uint32_t address, uint32_t bytes);
    bool isOpen() const { return _lists != nullptr; }
    /// Whether looking can leave anything out. Not of a single group: the look would keep the renderer waiting for a thread, only to find that the
    /// group is drawn. (With a few groups that would pay for the GPU too, but the plug-in copies again what it takes for drawn, and the
    /// processor takes longer for one tile of that than the GPU waits.)
    bool canShorten() const { return isOpen() && (_draw.right - _draw.left) * (_draw.bottom - _draw.top) > 1; }

    /// After the binner, once what it wrote is in memory: writes the commands for the groups that have something, and the end of the
    /// picture after them. Returns how many there are, and the address behind the list. For 0 there is nothing to render.
    uint32_t shorten(uint32_t *end) const;

    /// More tiles than of the largest picture, 4096 x 4096
    static constexpr uint32_t kMostTiles = 16384;

private:
    bool isEmpty(uint32_t column, uint32_t row) const;

    volatile uint8_t *_lists = nullptr;       // the tiles' lists, row by row from the top left
    volatile uint8_t *_coordinates = nullptr; // where the renderer's list names the groups
    BroadcomV3D71Draw _draw = {};
};
