// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* copywords.c: the words that V3DCopy (the kext) makes for the GPU's copy unit against those of Mesa's own v3dx_tfu.c (MIT), which is compiled in here as it is; only the call that
 * hands them to the system is ours. Started by copywords.sh. */
#include "drivers/v3d/v3dx_tfu.c"
#include "drivers/v3d/v3d_format_table.h"
#include <stdio.h>

bool made(uint32_t width, uint32_t height, uint32_t stride, uint32_t padded, uint32_t cpp, uint32_t layout, uint32_t from, uint32_t to, uint32_t words[6]);

static struct drm_v3d_submit_tfu given;

uint32_t v3d_mesa_debug;
void mesa_log(enum mesa_log_level level, const char *tag, const char *format, ...) { (void)level; (void)tag; (void)format; }
uint32_t v3d_get_tex_format(const struct v3d_device_info *devinfo, enum pipe_format f) { (void)devinfo; return v3d71_get_format_desc(f)->tex_type; } /* as in v3d_formats.c, by Mesa's own table */
int drmIoctl(int fd, unsigned long request, void *arg) { (void)fd; (void)request; given = *(struct drm_v3d_submit_tfu *)arg; return 0; }
void v3d_flush_jobs_writing_resource(struct v3d_context *v3d, struct pipe_resource *p, enum v3d_flush_cond c, bool compute) { (void)v3d; (void)p; (void)c; (void)compute; }
void v3d_flush_jobs_reading_resource(struct v3d_context *v3d, struct pipe_resource *p, enum v3d_flush_cond c, bool compute) { (void)v3d; (void)p; (void)c; (void)compute; }
uint32_t v3d_layer_offset(struct pipe_resource *p, uint32_t level, uint32_t layer) { (void)p; (void)level; (void)layer; return 0; }

int main(void)
{
	uint32_t seed = 1, bad = 0, count = 0;
#define NEXT(n) (((seed = seed * 1103515245u + 12345u) >> 8) % (n))
	for (int i = 0; i < 2000; i++) {
		static const enum pipe_format formats[] = { PIPE_FORMAT_R8_UNORM, PIPE_FORMAT_R16_FLOAT, PIPE_FORMAT_R32_FLOAT, PIPE_FORMAT_R16G16B16A16_FLOAT, PIPE_FORMAT_R32G32B32A32_FLOAT };
		const uint32_t which = NEXT(5), cpp = 1u << which, down = 2 * v3d_utile_height(cpp);
		const uint32_t width = 33 + NEXT(16000), stride = width + NEXT(64), turned = NEXT(2), height = 1 + NEXT(MIN2(16000u, 1300000000u / (stride * cpp)));
		const uint32_t padded = turned ? align(height, 32 * down) : align(height, down) + NEXT(20) * down;
		struct v3d_bo bos[2] = { { .handle = 1, .offset = 0x01000000 + 4096 * NEXT(1000) }, { .handle = 2, .offset = 0x80000000 + 64 * NEXT(1000) } };
		struct v3d_screen screen = { .devinfo = { .ver = 71 } };
		struct v3d_context v3d = { .screen = &screen };
		struct v3d_resource dst = { .bo = &bos[0], .cpp = cpp, .tiled = true }, src = { .bo = &bos[1], .cpp = cpp };
		dst.base.width0 = src.base.width0 = width;
		dst.base.height0 = src.base.height0 = height;
		dst.base.format = src.base.format = formats[which];
		dst.slices[0].tiling = turned ? V3D_TILING_UIF_XOR : V3D_TILING_UIF_NO_XOR;
		dst.slices[0].padded_height = padded;
		src.slices[0].tiling = V3D_TILING_RASTER;
		src.slices[0].stride = stride * cpp;
		if (!v3d71_tfu(&v3d.base, &dst.base, &src.base, 0, 0, 0, 0, 0, false))
			return printf("copywords: Mesa refused %u x %u\n", width, height), 1;
		uint32_t ours[6] = { 0 };
		const uint32_t theirs[6] = { given.icfg | 1, given.iia, given.iis, given.ioa, given.v71.ioc, given.ios }; /* (1: the interrupt, which the system adds) */
		const bool good = made(width, height, stride * cpp, padded, cpp, dst.slices[0].tiling - V3D_TILING_LINEARTILE + 3, bos[1].offset, bos[0].offset, ours)
			&& memcmp(ours, theirs, sizeof(ours)) == 0 && given.ica == 0 && given.iua == 0 && given.coef[0] == 0;
		if (!good && bad++ < 4)
			printf("%u x %u of %u bytes, %s: ours %x %x %x %x %x %x, Mesa's %x %x %x %x %x %x\n", width, height, cpp, turned ? "turned" : "plain", ours[0], ours[1], ours[2], ours[3], ours[4],
			       ours[5], theirs[0], theirs[1], theirs[2], theirs[3], theirs[4], theirs[5]);
		count++;
	}
	printf("copywords: %s, %u of %u pictures with Mesa's words\n", bad == 0 ? "ok" : "FAILED", count - bad, count);
	return bad != 0;
}
