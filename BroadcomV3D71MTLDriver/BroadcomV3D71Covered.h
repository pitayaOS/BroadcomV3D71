// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Covered.h
//  BroadcomV3D71MTLDriver
//
//  Which pixels of a pass its draws write whatever was there, known before the GPU draws: tiles that lie wholly in them need not be loaded. A tile that does not load begins with
//  what the tile before it left in the GPU's memory, so one pixel too many here is a wrong pixel on the screen. Where something is not certain the answer is "not covered".
//
//  The certainty comes from the vertices. When a job is about to run, all that was committed before it has run, so what its vertex programs will read is in memory. For a draw of a few
//  triangles the two programs that the GPU will run (for sorting, for drawing) are followed here, instruction by instruction, with the uniforms and attributes that it will have. Only what
//  such functions are mostly made of is known: numbers from buffers that are multiplied and added. Anything else makes a value unknown, and a place that depends on one is unknown.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

/// Pixels: right and bottom are past the last
struct BroadcomV3D71Box {
    uint16_t left, top, right, bottom;
    uint8_t covers; // the colour attachments, a bit for each, of which every pixel here and every sample is written whatever it was; 0: a draw may reach these pixels
    bool drawn;     // with 0: it surely draws something there
};

/// A draw, as far as this has to know it
struct BroadcomV3D71Reach {
    uint32_t record;                             // the GPU's address of its shader record; 0: its vertices are not looked at, and it may reach all of its window
    uint32_t binInstructions, vertexInstructions;
    uint8_t attributes, binOwn, vertexOwn;       // how many; and which numbers the GPU gives a program itself: 1 instance, 2 base instance, 4 vertex
    uint8_t indexBytes;                          // 0: none
    bool strip, samples4;                        // else a list of triangles
    bool lines;                                  // of its triangles only the sides are drawn, as lines, which go a little past the corners
    uint8_t covers;                              // the attachments that its pixels cover
    bool afterReader;                            // a draw before it in its pass may read what the tile holds: so nobody sees what it covers, but the tile has to be loaded all the same
    uint16_t left, top, right, bottom;           // its window: viewport and scissor
    float port[4];                               // the viewport: x, y, width and height, which may be below zero
    uint32_t first, count, indices, indicesEnd;  // the first vertex, or the GPU's address of the first index, and past the last that there may be
    int32_t baseVertex;
    uint32_t baseInstance, instances;            // what is covered is only known of one instance
};

/// `bytes` of the GPU's memory at `address` as they are now, or NULL: they are nowhere to be seen
typedef const uint8_t *(*BroadcomV3D71Look)(void *who, uint32_t address, uint32_t bytes);

/// Whether BroadcomV3D71Boxes() follows the vertices of such a draw at all, unless it finds something that it does not know: all else costs next to nothing
bool BroadcomV3D71Follows(const struct BroadcomV3D71Reach *draw);

/// The boxes of a draw, `most` at most (2 at least): all pixels that it may reach are in them, and those with `covers` it covers. Returns how many. A rectangle of two triangles reaches just the pixels
/// whose middle it may have, so that one with its edges on whole pixels is told as what it is; of all else it is a pixel or two more on each side
uint32_t BroadcomV3D71Boxes(const struct BroadcomV3D71Reach *draw, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Box *boxes, uint32_t most);

/// The vertices of a draw's triangles as its program for drawing gives them: where the GPU puts each, in 64ths of a pixel from the viewport's middle, 1 over its w, and the first numbers that it
/// hands on to the pixels, in the order in which the program puts them behind the place; `is` has a bit for each of these that is known. All instances, one after the other. Returns how many
/// there are; 0: something is not known, or they are more than `most`
enum { kBroadcomV3D71MostHanded = 32 };
struct BroadcomV3D71Vertex {
    int32_t across, down;
    float over;
    uint32_t is;
    float handed[kBroadcomV3D71MostHanded];
};
uint32_t BroadcomV3D71Vertices(const struct BroadcomV3D71Reach *draw, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Vertex *vertices, uint32_t most);

/// Whether the boxes that cover `attachment` have every pixel of this one between them
bool BroadcomV3D71Covers(const struct BroadcomV3D71Box *boxes, uint32_t count, uint32_t attachment, struct BroadcomV3D71Box pixels);

/// What a fragment program does that decides whether its pixels cover: some samples may not be written (a pixel that is thrown away, a mask from the function, alpha to coverage), or it
/// reads what the tile holds (the function does, or blends or a logic operation is a part of it). Both are there to be seen in its instructions.
enum { kBroadcomV3D71DropsSamples = 1, kBroadcomV3D71ReadsTile = 2 };
uint8_t BroadcomV3D71PixelsOf(const uint64_t *code, uint32_t instructions);

/// Whether a fragment program asks which place its pixel has in the group of 16 that the GPU shades at a time, or what others of these have (Metal's functions for SIMD groups and for squares of four):
/// which pixels come together is the GPU's affair, and may be another if a draw goes through windows
bool BroadcomV3D71AsksItsGroup(const uint64_t *code, uint32_t instructions);

/// Which colour attachments a fragment program reads in the tile, a bit for each, as its instructions and uniforms have it, whatever is said of it: it may come out of a file. All, where that
/// cannot be told from them.
struct v3dc_uniform;
uint8_t BroadcomV3D71TileReadsOf(const uint64_t *code, uint32_t instructions, const struct v3dc_uniform *uniforms, uint32_t count);
