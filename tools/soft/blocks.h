// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* blocks.h: compressed textures as a V3D 7.1 has them, for tools/soft/softgpu.c: where a block is, by what the texture's record says, and what a pixel of it is (blocks.c) */
#include <stdbool.h>
#include <stdint.h>

/* What the texture's record says of it: the number of its kind (TEXTURE_DATA_FORMAT_...), its sizes in pixels, and how its first level lies in memory */
struct block_texture {
	uint32_t type, width, height, depth, layer_bytes; /* depth: 1 but for three dimensions; layer_bytes: from a layer to the next */
	unsigned levels; bool deep, uif, turned /* XOR */; uint32_t pad; /* of the first level, in blocks of 256 bytes, if it is `uif` */
};
/* false: it is no compressed kind that a V3D reads */
bool block_kind(uint32_t type, uint32_t *across, uint32_t *down, uint32_t *bytes);
/* Where the block with a pixel is, from the address in the record on, which is that of the first level: the smaller ones come before it. `slice`: the layer, or the step of depth */
int64_t block_place(const struct block_texture *t, unsigned level, uint32_t slice, uint32_t x, uint32_t y);
/* Red, green, blue and alpha of the pixel x, y of a block; `curved`: its texture has sRGB's curve, which is not taken away here. false: `why` says what is not known */
bool block_pixel(uint32_t type, const uint8_t *block, uint32_t x, uint32_t y, bool curved, float out[4], const char **why);
