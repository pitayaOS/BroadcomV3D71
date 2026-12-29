// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// tilestakes.cpp: which groups of tiles the kext leaves out, as nothing was sorted into them: its own V3DTiles, for soft.m
#include "V3DTiles.h"

static V3DTiles tiles;

/// Before the binner, as BroadcomV3D71UserClient's draw. false: the job is refused
extern "C" bool
softTilesOpen(const BroadcomV3D71Draw *draw, void *memory, uint32_t address, uint32_t bytes)
{
    tiles = V3DTiles();
    return draw->handle == 0 || tiles.open(*draw, memory, address, bytes);
}

extern "C" bool
softTilesCan()
{
    return tiles.canShorten();
}

/// After it: how many groups there are to draw, and where the list ends then
extern "C" uint32_t
softTilesShorten(uint32_t *end)
{
    return tiles.shorten(end);
}
