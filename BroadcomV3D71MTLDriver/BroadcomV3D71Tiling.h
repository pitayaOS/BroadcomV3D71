// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Tiling.h
//  BroadcomV3D71MTLDriver
//
//  How the GPU's texture unit finds the pixels of a texture: every level of every slice in an order of its own, which the unit
//  works out from the sizes alone. So the layout has to be the one it works out: that of Mesa's v3d_setup_slices()
//  (src/gallium/drivers/v3d/v3d_resource.c), and the order of pixels within a level that of Mesa's v3d_tiling.c. Both are
//  there under the MIT licence, and this follows them: see CREDITS.md.
//

#import <Foundation/Foundation.h>

enum BroadcomV3D71Tiling {
    kBroadcomV3D71Raster,
    kBroadcomV3D71LinearTile,      // utiles one after the other along a single row or column
    kBroadcomV3D71UBLinear1,       // UIF blocks, one column of them
    kBroadcomV3D71UBLinear2,       // two columns
    kBroadcomV3D71UIF,             // columns of four UIF blocks
    kBroadcomV3D71UIFXor,          // and every other column's blocks moved by a page
};

/// The GPU's copy of a texture for sampling: every level, every slice
struct BroadcomV3D71Miptree {
    // Of a compressed texture a "pixel" here is a block of them: its bytes, and the levels' sizes in blocks
    uint32_t pixelBytes, levels, layers;   // layers: of an array or cube (6 a cube); 1 for a texture of three dimensions
    BOOL deep;                             // of three dimensions
    struct BroadcomV3D71Level {
        uint32_t offset;                   // from the start of the copy, of the first layer
        uint32_t width, height, depth;     // of the level's pixels
        uint32_t stride, paddedHeight;     // of the level in memory: bytes of a line, and its lines with padding
        uint32_t size;                     // of one picture of the level: stride x padded height
        uint32_t ubPad;                    // UIF blocks of padding below the picture
        enum BroadcomV3D71Tiling tiling;
    } level[15];
    uint32_t layerStride;                  // from a layer to the next, all of its levels (64 bytes aligned)
    uint32_t bytes;                        // of the whole copy
};

/// Some pixels that are kept together: `width` x `height` of them in `bytes`; 1 x 1 but in a compressed texture
struct BroadcomV3D71Block {
    uint32_t bytes, width, height;
};

/// The layout of a texture of these sizes in pixels and these blocks, as Mesa lays out a tiled texture. NO: it cannot be made.
BOOL BroadcomV3D71MiptreeMake(uint32_t width, uint32_t height, uint32_t depth, uint32_t levels, uint32_t layers, BOOL deep,
                              struct BroadcomV3D71Block block, struct BroadcomV3D71Miptree *tree);

/// Where a picture of the copy is: a level of a layer, and a step of its depth for a texture of three dimensions
uint32_t BroadcomV3D71MiptreeOffset(const struct BroadcomV3D71Miptree *tree, uint32_t level, uint32_t layer, uint32_t z);

/// Part of a picture
struct BroadcomV3D71Rect {
    uint32_t x, y, width, height;
};

/// The pixels of a part of a level's picture, in one direction or the other: `raster` is the part's first pixel, its lines `rowBytes`
/// apart; `picture` is the start of the whole picture, in the order of `level->tiling`. The part is inside the picture.
void BroadcomV3D71MoveRect(const struct BroadcomV3D71Level *level, uint32_t pixelBytes, struct BroadcomV3D71Rect rect, uint8_t *raster,
                           NSUInteger rowBytes, uint8_t *picture, BOOL toPicture);
/// The same; `cached`: the CPU's caches hold the memory that is read, so that one core is as fast as four
void BroadcomV3D71MoveRectOf(const struct BroadcomV3D71Level *level, uint32_t pixelBytes, struct BroadcomV3D71Rect rect, uint8_t *raster,
                             NSUInteger rowBytes, uint8_t *picture, BOOL toPicture, BOOL cached);
/// The same for a picture in memory that the CPU caches and the GPU does not look into: what is written is in the memory afterwards, and what is read comes from there. `past`: from the
/// CPU's bytes to the GPU's, 0 but for tools. NULL: as above
void BroadcomV3D71MoveRectPast(const struct BroadcomV3D71Level *level, uint32_t pixelBytes, struct BroadcomV3D71Rect rect, uint8_t *raster,
                               NSUInteger rowBytes, uint8_t *picture, BOOL toPicture, BOOL cached, const ptrdiff_t *past);

/// A whole picture of the copy at `copy` (the copy's start), line after line, `rowBytes` apart
void BroadcomV3D71Untile(const struct BroadcomV3D71Miptree *tree, uint32_t level, uint32_t layer, uint32_t z, const uint8_t *copy,
                         uint8_t *to, NSUInteger rowBytes);
