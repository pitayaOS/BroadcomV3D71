// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Tessellation.h
//  BroadcomV3D71MTLDriver
//
//  A draw of patches as draws of instances. Patches with the same factors are divided in the same way: into one pattern of points and
//  triangles, which is drawn once for each of them. This works out from a draw's factors which patterns there are, writes them, and
//  says which patches follow each other with one pattern: a run, for the GPU one draw whose instances are patches. Here are numbers
//  alone, nothing of Metal's and nothing of the GPU's: it can be tried without a GPU (tools/tessellation.sh).
//
//  How a patch is divided was learned from what an Apple M4 Max draws, and is the same in every bit for the 15,318 patches compared.
//  Only the order of a pattern's triangles is another one.
//

#ifndef BROADCOMV3D71TESSELLATION_H
#define BROADCOMV3D71TESSELLATION_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// A draw of patches. Each number may come from a buffer that anything has written: any value is allowed in every field but `partition` and `step`
struct BroadcomV3D71Patches {
    bool quads;                              // or triangles
    bool counterclockwise;                   // how a pattern's triangles turn, with v upwards
    uint8_t partition;                       // MTLTessellationPartitionMode: 0 powers of two, 1 whole numbers, 2 fractional odd, 3 fractional even
    uint8_t step;                            // MTLTessellationFactorStepFunction: 0 one set of factors for all, 1 by patch, 2 by instance, 3 by both
    uint32_t largest;                        // the pipeline's largest factor; held between 1 and 64
    float scale;                             // for all factors; 1 if the pipeline takes no scale
    const void *factors;                     // halves: 6 for a quad (u = 0, v = 0, u = 1, v = 1, inside u, inside v), 4 for a triangle; NULL: no buffer
    size_t factorBytes;                      // from there to the buffer's end
    size_t instanceStride;
    const void *patchIndices;                // 32 bits for each patch, counted from patch 0; NULL: none
    size_t patchIndexBytes;                  // from there to the buffer's end
    uint32_t firstPatch, patchCount;
    uint32_t baseInstance, instances;
    uint64_t mostBytes;                      // that points, indices, records and runs may take together
};

/// What a vertex function is told about its patch, once for each patch and instance: the GPU reads it as an attribute that steps by instance
struct BroadcomV3D71PatchRecord {
    uint32_t patch;                          // [[patch_id]]
    uint32_t primitive;                      // the fragment function's [[primitive_id]]: the patch's number without the list of patches
    uint32_t instance;                       // [[instance_id]]
    uint32_t step;                           // the instance counted from 0
};

/// One way to divide a patch. A point is two floats, u and v (a triangle's w is 1 - u - v, exactly); an index has 16 bits and counts from the pattern's first point
struct BroadcomV3D71Pattern {
    float factors[6];                        // as they count: scaled, in the range, and whole if the partition wants it. Those that are not there are 0
    uint32_t firstPoint, firstIndex;         // among those of all patterns
    uint16_t points, triangles;              // at most 4,225 and 8,192
};

/// One draw: `count` instances of a pattern, whose records follow each other
struct BroadcomV3D71PatchRun {
    uint32_t pattern, firstRecord, count;
};

struct BroadcomV3D71Divided {
    struct BroadcomV3D71Pattern *patterns;
    struct BroadcomV3D71PatchRecord *records; // to be copied to where the GPU reads them
    struct BroadcomV3D71PatchRun *runs;       // in the order in which they have to be drawn
    uint32_t patternCount, recordCount, runCount;
    uint32_t pointCount, indexCount;          // of all patterns together
    bool quads, counterclockwise;
    uint8_t partition;
};

enum BroadcomV3D71Division {
    kBroadcomV3D71Divided,                   // also if nothing is to be drawn: then there are no runs
    kBroadcomV3D71LacksFactors,              // no buffer, or it ends before the last factors that the draw reads
    kBroadcomV3D71LacksPatchIndices,         // the list of patches ends too early
    kBroadcomV3D71TooManyPatches,            // more than kBroadcomV3D71MostRecords
    kBroadcomV3D71TooManyBytes,              // more than the draw's mostBytes, or more points than kBroadcomV3D71MostRecords
    kBroadcomV3D71NoMemoryToDivide,
};

enum {
    kBroadcomV3D71PointBytes = 8,
    kBroadcomV3D71IndexBytes = 2,
    kBroadcomV3D71RunBytes = 23,             // what a run is in the GPU's list: the two commands for its first point and record, and for drawing
    kBroadcomV3D71MostRecords = 0xffffff,    // how far the GPU counts in an array of attributes
};

/// Reads the factors, once, and finds the patterns, records and runs. With any other answer than kBroadcomV3D71Divided nothing is there and nothing has to be freed
enum BroadcomV3D71Division BroadcomV3D71DividePatches(const struct BroadcomV3D71Patches *patches, struct BroadcomV3D71Divided *divided);

/// Writes the points and indices of all patterns, pointCount x 8 and indexCount x 2 bytes, nearly all in the order of the memory, and reads nothing back: it may be
/// the GPU's. `points` lies at a multiple of 4, `indices` of 2
void BroadcomV3D71WritePatterns(const struct BroadcomV3D71Divided *divided, void *points, void *indices);

void BroadcomV3D71FreeDivided(struct BroadcomV3D71Divided *divided);

#endif
