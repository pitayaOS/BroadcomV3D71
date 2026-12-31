// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  jobcorners.c
//
//  For tools/jobcorners.py: the corners of a draw as the driver finds them, by the driver's own code (COVERED names the BroadcomV3D71Covered.c, whose static functions this needs).
//
#include COVERED

/// Three numbers for each vertex: across and down in 64ths of a pixel from the viewport's middle, and whether nothing of its triangles is cut off there. Returns how many vertices, or 0: they are not known
int32_t BroadcomV3D71JobCorners(const struct BroadcomV3D71Reach *draw, BroadcomV3D71Look look, void *who, int32_t *out, uint32_t most)
{
    const uint8_t *record = draw->attributes <= 16 && draw->count <= most ? look(who, draw->record, 32 + 16u * draw->attributes) : NULL;
    if (record == NULL) {
        return 0;
    }
    uint8_t copied[32 + 16 * 16];
    memcpy(copied, record, 32 + 16u * draw->attributes);
    struct Reading reading = {.look = look, .who = who};
    struct Program programs[2];
    for (uint32_t i = 0; i < 2; i++) {
        uint32_t words[2];
        memcpy(words, copied + (i == 0 ? 24 : 16), 8);
        readProgram(&reading, words[0], i == 0 ? draw->binInstructions : draw->vertexInstructions, words[1], &programs[i]);
        if (programs[i].code == NULL) {
            return 0;
        }
    }
    for (uint32_t i = 0; i < draw->count; i++) {
        uint32_t vertex = draw->first + i;
        if (draw->indexBytes != 0) {
            const uint8_t *const index = look(who, draw->indices + i * draw->indexBytes, draw->indexBytes);
            if (index == NULL) {
                return 0;
            }
            vertex = 0;
            memcpy(&vertex, index, draw->indexBytes);
            vertex += (uint32_t)draw->baseVertex;
        }
        struct Corner corner;
        if (!cornerOf(draw, copied, programs, vertex, &reading, &corner)) {
            return 0;
        }
        out[3 * i] = corner.across, out[3 * i + 1] = corner.down, out[3 * i + 2] = corner.inside;
    }
    return (int32_t)draw->count;
}

size_t BroadcomV3D71ReachBytes(void) { return sizeof(struct BroadcomV3D71Reach); }
