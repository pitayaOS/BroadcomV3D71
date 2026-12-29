// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* layouts.c: where the levels of a texture lie, by BroadcomV3D71MiptreeMake() and by Mesa's v3d_setup_slices(), which is taken as it is out of Mesa's source (MIT). The texture unit works that out by itself
 * from the sizes alone, and the V3D in software asks our function: so nothing else here would see a mistake in it. tools/layouts.sh compiles this against Mesa's headers. */
#include "v3d_resource.c"
#include <stdio.h>
#include <objc/objc.h>

/* The other side is in tools/layouts-ours.m: its header needs Foundation, which does not go together with Mesa's */
struct theirs { uint32_t bytes, layers_apart; struct { uint32_t offset, stride, padded, size, tiling; } level[15]; };
bool ours(uint32_t width, uint32_t height, uint32_t depth, uint32_t levels, uint32_t layers, bool deep, uint32_t bytes, uint32_t bw, uint32_t bh, struct theirs *out);

static uint64_t s_state = 20261228;
static uint32_t any(uint32_t n) { s_state = s_state * 6364136223846793005ull + 1442695040888963407ull; return (uint32_t)(s_state >> 33) % n; }

static const char *const kNames[] = { "raster", "utiles in a line", "one column", "two columns", "UIF", "UIF, moved" };
static unsigned tried, refused, wrong, deepest, seen[6];

static void compare(uint32_t w, uint32_t h, uint32_t d, uint32_t levels, uint32_t layers, bool deep, const struct { enum pipe_format format; uint32_t bytes, w, h; } *f)
{
	struct v3d_screen screen = { 0 }; struct v3d_resource r; memset(&r, 0, sizeof(r));
	r.base.width0 = w; r.base.height0 = h; r.base.depth0 = deep ? d : 1; r.base.array_size = deep ? 1 : layers; r.base.last_level = levels - 1; r.base.format = f->format;
	r.base.target = deep ? PIPE_TEXTURE_3D : layers > 1 ? PIPE_TEXTURE_2D_ARRAY : PIPE_TEXTURE_2D; r.cpp = f->bytes; r.tiled = true;
	struct theirs o;
	if (!ours(w, h, d, levels, layers, deep, f->bytes, f->w, f->h, &o)) { refused++; return; }
	v3d_setup_slices(&screen, &r, 0, false);
	tried++; if (levels > deepest) deepest = levels;
	static const enum v3d_tiling_mode modes[] = { V3D_TILING_RASTER, V3D_TILING_LINEARTILE, V3D_TILING_UBLINEAR_1_COLUMN, V3D_TILING_UBLINEAR_2_COLUMN, V3D_TILING_UIF_NO_XOR, V3D_TILING_UIF_XOR };
	bool same = true; uint32_t at = 0;
	for (uint32_t i = 0; i < levels && same; i++) {
		const struct v3d_resource_slice *s = &r.slices[i]; at = i; seen[o.level[i].tiling]++;
		same = s->offset == o.level[i].offset && (uint32_t)s->stride == o.level[i].stride && s->padded_height == o.level[i].padded && s->size == o.level[i].size && s->tiling == modes[o.level[i].tiling];
	}
	const bool whole = same && (layers == 1 || deep || r.cube_map_stride == o.layers_apart) && r.size == o.bytes;
	if (whole) return;
	if (wrong++ < 5) {
		const struct v3d_resource_slice *s = &r.slices[at];
		printf("layouts: OTHER: %u x %u x %u, %u levels, %u layers, blocks of %u x %u in %u bytes: ", w, h, deep ? d : 1, levels, layers, f->w, f->h, f->bytes);
		if (same) printf("the whole is %u bytes, layers %u apart; Mesa: %u, %u\n", o.bytes, o.layers_apart, (unsigned)r.size, r.cube_map_stride);
		else printf("level %u at %u, line %u, %u lines, %s; Mesa: at %u, line %u, %u lines, %d\n", at, o.level[at].offset, o.level[at].stride, o.level[at].padded, kNames[o.level[at].tiling], s->offset, (unsigned)s->stride, s->padded_height, s->tiling);
	}
}

int main(int argc, char **argv)
{
	const unsigned many = argc > 1 ? (unsigned)atoi(argv[1]) : 200000;
	static const struct { enum pipe_format format; uint32_t bytes, w, h; } formats[] = { { PIPE_FORMAT_R8_UNORM, 1, 1, 1 }, { PIPE_FORMAT_R8G8_UNORM, 2, 1, 1 }, { PIPE_FORMAT_R8G8B8A8_UNORM, 4, 1, 1 }, { PIPE_FORMAT_R16G16B16A16_FLOAT, 8, 1, 1 },
		{ PIPE_FORMAT_R32G32B32A32_FLOAT, 16, 1, 1 }, { PIPE_FORMAT_ETC2_RGB8, 8, 4, 4 }, { PIPE_FORMAT_ETC2_RGBA8, 16, 4, 4 }, { PIPE_FORMAT_ASTC_4x4, 16, 4, 4 }, { PIPE_FORMAT_ASTC_8x5, 16, 8, 5 }, { PIPE_FORMAT_ASTC_6x6, 16, 6, 6 }, { PIPE_FORMAT_ASTC_12x12, 16, 12, 12 } };
	const unsigned n = sizeof(formats) / sizeof(formats[0]);
	/* the sizes of screens and films and what lies beside them, and each edge: powers of two and one more or less */
	static const uint32_t usual[] = { 3840, 2160, 1920, 1080, 2560, 1440, 1280, 720, 800, 600, 500, 340, 84, 7680, 4320 };
	for (unsigned k = 0; k < many; k++) {
		uint32_t size[3];
		for (int i = 0; i < 3; i++) {
			const uint32_t kind = any(4), two = 1u << any(i == 2 ? 8 : 13);
			size[i] = kind == 0 ? usual[any(15)] : kind == 1 ? two + any(3) - 1 : kind == 2 ? 1 + any(64) : 1 + any(i == 2 ? 200 : 4096);
			if (size[i] == 0) size[i] = 1;
		}
		const bool deep = any(5) == 0; if (deep) { size[0] = 1 + size[0] % 512; size[1] = 1 + size[1] % 512; size[2] = 1 + size[2] % 200; }
		const uint32_t f = any(deep ? 5 : n);
		uint32_t largest = size[0] > size[1] ? size[0] : size[1], levels = 1; if (deep && size[2] > largest) largest = size[2];
		while (largest >> levels != 0 && levels < 14) levels++;
		levels = any(3) == 0 ? 1 : any(3) == 0 ? levels : 1 + any(levels);
		compare(size[0], size[1], size[2], levels, deep || any(2) ? 1 : 1 + any(12), deep, (const void *)&formats[f]);
	}
	printf("layouts: %u textures, up to %u levels, levels by kind: %u %u %u %u %u; %u that we refuse\n", tried, deepest, seen[1], seen[2], seen[3], seen[4], seen[5], refused);
	for (int k = 1; k < 6; k++) if (seen[k] < 1000 && many >= 100000) { printf("layouts: FAILED: hardly any level of the kind \"%s\"\n", kNames[k]); return 1; }
	if (wrong != 0 || tried < many / 2) { printf("layouts: FAILED: %u are not as Mesa has them\n", wrong); return 1; }
	printf("layouts: ok\n");
	return 0;
}
