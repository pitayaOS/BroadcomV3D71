// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* layouts-ours.m: our side of tools/layouts.c */
#import "BroadcomV3D71Tiling.h"

struct theirs { uint32_t bytes, layers_apart; struct { uint32_t offset, stride, padded, size, tiling; } level[15]; };

bool ours(uint32_t width, uint32_t height, uint32_t depth, uint32_t levels, uint32_t layers, bool deep, uint32_t bytes, uint32_t bw, uint32_t bh, struct theirs *out)
{
    struct BroadcomV3D71Miptree tree;
    if (!BroadcomV3D71MiptreeMake(width, height, deep ? depth : 1, levels, layers, deep, (struct BroadcomV3D71Block){bytes, bw, bh}, &tree)) {
        return false;
    }
    *out = (struct theirs){.bytes = tree.bytes, .layers_apart = tree.layerStride};
    for (uint32_t i = 0; i < levels; i++) {
        const struct BroadcomV3D71Level *l = &tree.level[i];
        out->level[i].offset = l->offset, out->level[i].stride = l->stride, out->level[i].padded = l->paddedHeight, out->level[i].size = l->size, out->level[i].tiling = l->tiling;
    }
    return true;
}
