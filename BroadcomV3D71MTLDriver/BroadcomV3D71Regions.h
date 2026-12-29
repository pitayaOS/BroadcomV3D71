// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Regions.h
//  BroadcomV3D71MTLDriver
//
//  Which pixels of a texture a draw can read, known before the GPU draws: whoever has only these finished may let the draw begin. A pixel too few here is a wrong pixel on the screen, so what is
//  not certain is "unknown", and that is all of the texture.
//
//  The compiler says how a fragment program makes the place of each lookup, from numbers of the vertices, constants and words of buffers (struct v3dc_regions). The vertices are followed here as for
//  what a draw covers (BroadcomV3D71Covered.h). For each triangle the least and the greatest of each number is taken over its part in the window, and the same steps are gone with these. That is what a
//  lookup can ask for; with the pixels beside it that a filter takes, and what the sampler makes of places outside of the texture, it is a rectangle of its pixels.
//

#pragma once

#include "BroadcomV3D71Covered.h"
#include "pipeline.h"

/// What is bound for a lookup of the program (v3dc_regions.lookups), as far as this has to know it
struct BroadcomV3D71Asked {
    uint32_t width, height;   // of the texture's first level as the program sees it, and it sees no other
    uint8_t wrap[2];          // V3D's wrap modes, across and down
    bool pixels;              // the sampler counts places in pixels, not from 0 to 1
    bool understood;          // false: nothing is known of what it reads
};

struct BroadcomV3D71Looking {
    const struct v3dc_regions *regions;
    const uint32_t *flat, *noPerspective;             // v3dc_pipeline's: 24 numbers from the vertices a word
    struct { uint32_t address, length; } buffers[V3DC_PLACES]; // of the fragment stage; length 0: none is there
    struct BroadcomV3D71Asked asked[V3DC_LOOKUPS];
};

enum { kBroadcomV3D71MostRegions = 8, kBroadcomV3D71MostFollowed = 128 }; // rectangles; and vertices that are followed, more than which a draw may not have
#define kBroadcomV3D71Unknown UINT32_MAX

/// The pixels that the lookups `which` (a bit for each) of a draw may read, as at most kBroadcomV3D71MostRegions rectangles in the texture's first level; for what is in memory now: all jobs before the draw's
/// have run, and none writes what its vertices read. Returns how many, or kBroadcomV3D71Unknown
uint32_t BroadcomV3D71Regions(const struct BroadcomV3D71Reach *draw, const struct BroadcomV3D71Looking *looking, uint32_t which, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Box *boxes);
/// One rectangle more, or some of them larger: there are never more than kBroadcomV3D71MostRegions
uint32_t BroadcomV3D71AddRegion(struct BroadcomV3D71Box *boxes, uint32_t count, struct BroadcomV3D71Box box);
