// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/*
 * unpack.c
 *
 * The compressed formats that a Mac has and V3D's texture unit has not, as pixels that it has: BC4 to BC7. Mesa's library knows the
 * two large ones; the compiler has it linked, so the plug-in asks here.
 */
#include <string.h>
#include "pipeline.h"
#include "util/format/u_format_bptc.h"
#include "util/half_float.h"

/* The eight numbers of a block of one channel, from its two ends: six between them, or four and the least and the greatest */
static void
one_channel(const uint8_t *block, bool negative, uint8_t *to, size_t row, unsigned step, unsigned width, unsigned height)
{
	int ends[8];
	ends[0] = negative ? MAX2((int8_t)block[0], -127) : block[0];
	ends[1] = negative ? MAX2((int8_t)block[1], -127) : block[1];
	const bool six = negative ? (int8_t)block[0] > (int8_t)block[1] : block[0] > block[1];
	const int parts = six ? 7 : 5;
	for (int k = 1; k < parts; k++) {
		const int sum = (parts - k) * ends[0] + k * ends[1];
		ends[k + 1] = (sum + (sum < 0 ? -parts / 2 : parts / 2)) / parts;
	}
	if (!six) {
		ends[6] = negative ? -127 : 0;
		ends[7] = negative ? 127 : 255;
	}
	uint64_t which = 0;
	for (int k = 0; k < 6; k++)
		which |= (uint64_t)block[2 + k] << (8 * k);
	for (unsigned y = 0; y < height; y++)
		for (unsigned x = 0; x < width; x++)
			to[y * row + x * step] = (uint8_t)ends[which >> (3 * (4 * y + x)) & 7];
}

void
v3dc_unpack(enum v3dc_packed kind, void *to, size_t to_row, const void *from, size_t from_row, unsigned width, unsigned height)
{
	const unsigned bytes = kind == V3DC_BC4 || kind == V3DC_BC4_SIGNED ? 8 : 16;
	for (unsigned y = 0; y < height; y += 4) {
		const uint8_t *blocks = (const uint8_t *)from + y / 4 * from_row;
		uint8_t *lines = (uint8_t *)to + y * to_row;
		const unsigned high = MIN2(4, height - y);
		for (unsigned x = 0; x < width; x += 4, blocks += bytes) {
			const unsigned wide = MIN2(4, width - x);
			switch (kind) {
			case V3DC_BC4: case V3DC_BC4_SIGNED:
				one_channel(blocks, kind == V3DC_BC4_SIGNED, lines + x, to_row, 1, wide, high);
				break;
			case V3DC_BC5: case V3DC_BC5_SIGNED:
				one_channel(blocks, kind == V3DC_BC5_SIGNED, lines + 2 * x, to_row, 2, wide, high);
				one_channel(blocks + 8, kind == V3DC_BC5_SIGNED, lines + 2 * x + 1, to_row, 2, wide, high);
				break;
			case V3DC_BC6H: case V3DC_BC6H_SIGNED: {
				float pixels[16][4];
				if (kind == V3DC_BC6H)
					util_format_bptc_rgb_ufloat_unpack_rgba_float(pixels, 4 * sizeof(pixels[0]), blocks, 16, 4, 4);
				else
					util_format_bptc_rgb_float_unpack_rgba_float(pixels, 4 * sizeof(pixels[0]), blocks, 16, 4, 4);
				for (unsigned j = 0; j < high; j++) {
					uint16_t *line = (uint16_t *)(lines + j * to_row) + 4 * x;
					for (unsigned i = 0; i < 4 * wide; i++)
						line[i] = _mesa_float_to_half(pixels[4 * j + i / 4][i % 4]);
				}
				break;
			}
			case V3DC_BC7: {
				uint8_t pixels[16][4];
				util_format_bptc_rgba_unorm_unpack_rgba_8unorm(pixels[0], 4 * sizeof(pixels[0]), blocks, 16, 4, 4);
				for (unsigned j = 0; j < high; j++)
					memcpy(lines + j * to_row + 4 * x, pixels[4 * j], 4 * wide);
				break;
			}
			}
		}
	}
}
