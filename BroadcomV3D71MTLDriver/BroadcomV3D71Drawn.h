// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Drawn.h
//  BroadcomV3D71MTLDriver
//
//  For what a copy for sampling lacks after a job, and for V3DPERF: which groups of tiles the GPU drew for a pass that keeps what was there. The kext shortens the renderer's list to those with
//  something in them (V3DTiles), so after the job the list says it. A pass's scissor does not: a caret may be drawn without one.
//

#pragma once

#include <stdint.h>

struct BroadcomV3D71DrawnGroups {
    uint32_t count, left, top, right, bottom; // the rectangle around them, in groups; right and bottom are past the last. All 0: none
    uint32_t rows, spans; // how many rows have one of them, and how many groups lie between the first and the last in each of those rows
};

/// `coordinates` is where the list names the first group, `most` how many it had before the job
static inline struct BroadcomV3D71DrawnGroups BroadcomV3D71GroupsDrawn(const volatile uint8_t *coordinates, uint32_t most)
{
    struct BroadcomV3D71DrawnGroups d = {0};
    uint8_t from[256] = {0}, to[256] = {0}; // of each row: its first, and one past its last; 0: nothing in it
    for (; d.count < most && coordinates[3 * d.count] == 23; d.count++) { // the command that names a group; another one ends them
        const uint32_t column = coordinates[3 * d.count + 1], row = coordinates[3 * d.count + 2];
        d.left = d.count == 0 || column < d.left ? column : d.left;
        d.top = d.count == 0 || row < d.top ? row : d.top;
        d.right = column + 1 > d.right ? column + 1 : d.right;
        d.bottom = row + 1 > d.bottom ? row + 1 : d.bottom;
        const uint32_t was = to[row] - from[row];
        from[row] = to[row] == 0 || column < from[row] ? (uint8_t)column : from[row];
        to[row] = column + 1 > to[row] ? (uint8_t)(column + 1) : to[row]; // there are at most 256 groups, so 255 columns only in one row
        d.rows += was == 0;
        d.spans += (uint32_t)(to[row] - from[row]) - was;
    }
    return d;
}
