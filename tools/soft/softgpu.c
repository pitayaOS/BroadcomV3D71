// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* softgpu.c: a V3D 7.1 in software, for tests on a Mac: whole passes and dispatches as the plug-in hands them to the kext, on the memory of this process.
 * tools/soft/soft.m puts it where the kext would be, so a program gets its pictures, and what later passes and the program itself read of them.
 *
 * What it does itself: reads the binner's list and the renderer's (by Mesa's packet descriptions), fetches vertices, cuts triangles off behind the eye,
 * finds the pixels that they cover, depth, stencil, blending, the loads and stores of tiles, and samples textures with filters. The programs run
 * in tools/qpu-run.c, which is a part of this file.
 *
 * It keeps to the rule of the tools here: what it does not know ends the job with a message, and is never drawn otherwise in silence. Not known: the place across a line.
 * Compressed textures are read by blocks.c, which has the blocks' places and what is in them for itself and not from the driver.
 * Of passes with four samples a pixel each rule says beside it where it is from: Mesa, or pictures of a V3D that are as another GPU's. The mean of four samples may be a step from a V3D's.
 * One thing is drawn otherwise, and it says so once: anisotropic filters (left out). And it does not know what a real V3D minds that draws the right picture here: early tests of depth
 * in the wrong direction, a cache that was not flushed, jobs in a wrong order, sizes of the vertices' memory.
 * It keeps no time, and it is no proof of what the real GPU does where Mesa's descriptions and this file are wrong together. */
#define SOFTGPU 1
#include "../qpu-run.c"
#include <pthread.h>
#include <stdarg.h>
#include <sys/mman.h>
#include "softgpu.h"
#include "blocks.h"
#define __gen_user_data void
#define __gen_address_type uint32_t
#define __gen_address_offset(a) (*(a))
#define __gen_emit_reloc(data, a)
#define __gen_unpack_address(cl, s, e) ((uint32_t)(__gen_unpack_uint(cl, s, e) << (31 - ((e) - (s)))))
#include "broadcom/cle/v3d_packet_v71_pack.h"

#define LEAST(a, b) ((a) < (b) ? (a) : (b))
#define MOST(a, b) ((a) > (b) ? (a) : (b))

/* ---- memory */
enum { PAGE = 14 };
static uint8_t *s_pages[1u << (32 - PAGE)];
void softgpu_map(uint32_t address, void *host, uint64_t bytes)
{
	for (uint64_t k = 0; k < bytes; k += 1u << PAGE) s_pages[(address + k) >> PAGE & ((1u << (32 - PAGE)) - 1)] = host == NULL ? NULL : (uint8_t *)host + k;
}
/* For softgpu_watch(): what a page held before the job came to it. Nothing here knows a page's end: so whoever takes an address says how far it goes */
static uint8_t **s_before; static bool s_watches;
static void watched(uint32_t a, uint64_t bytes)
{
	for (uint64_t k = a >> PAGE; k <= (a + (bytes == 0 ? 0 : bytes - 1)) >> PAGE && k < 1u << (32 - PAGE); k++) {
		if (s_before[k] != NULL || s_pages[k] == NULL) continue;
		s_before[k] = malloc(1u << PAGE); memcpy(s_before[k], s_pages[k], 1u << PAGE);
	}
}
void softgpu_watch(void) { s_watches = true; if (s_before == NULL) s_before = calloc(1u << (32 - PAGE), sizeof(*s_before)); }
void softgpu_watched(void (*tell)(void *with, uint32_t address, const uint8_t *before, const uint8_t *after, uint32_t bytes), void *with)
{
	for (uint32_t k = 0; s_watches && k < 1u << (32 - PAGE); k++) {
		if (s_before[k] == NULL) continue;
		tell(with, k << PAGE, s_before[k], s_pages[k], 1u << PAGE); free(s_before[k]); s_before[k] = NULL;
	}
	s_watches = false;
}
static uint8_t *at(uint32_t a, unsigned bytes)
{
	if (s_watches) watched(a, bytes);
	uint8_t *page = s_pages[a >> PAGE];
	if (page == NULL || s_pages[(a + bytes - 1) >> PAGE] == NULL) { if (!strayed) stray = a; strayed = true; memset(outside, 0, sizeof(outside)); return outside; }
	return page + (a & ((1u << PAGE) - 1));
}
/* The processor's caches (V3DSOFTCACHES of soft.m): a bit for each line of 64 bytes of a program's memory that they may have. `s_clean`: the line was written out for the job that comes; `s_wrote`: a tile was
 * stored there. Only what the tiles of a pass load and store is looked at. What programs read and write (at()) is not: the driver has the caches written out for that once for a command buffer */
static uint8_t *s_clean[1u << (32 - PAGE)], *s_wrote[1u << (32 - PAGE)]; static bool s_unclean; static uint32_t s_unclean_at;
void softgpu_lines(uint32_t address, uint8_t *clean, uint8_t *wrote, uint64_t bytes)
{
	for (uint64_t k = 0; k < bytes; k += 1u << PAGE) {
		const uint32_t page = (uint32_t)((address + k) >> PAGE) & ((1u << (32 - PAGE)) - 1);
		s_clean[page] = clean == NULL ? NULL : clean + k / 512; s_wrote[page] = wrote == NULL ? NULL : wrote + k / 512;
	}
}
bool softgpu_unclean(uint32_t *address) { const bool was = s_unclean; *address = s_unclean_at; s_unclean = false; return was; }
/* A tile's pixel is loaded from here, or stored: a line that is stored into has to be out of the caches, too, or it comes over that later */
static void tile_at(uint32_t a, unsigned bytes, bool stores)
{
	for (uint32_t k = a >> 6; k <= (a + bytes - 1) >> 6; k++) {
		const uint32_t page = k >> (PAGE - 6), byte = (k & ((1u << (PAGE - 6)) - 1)) >> 3; const uint8_t bit = (uint8_t)(1u << (k & 7));
		if (s_clean[page] == NULL) continue;
		if ((s_clean[page][byte] & bit) == 0 && !s_unclean) { s_unclean = true; s_unclean_at = k << 6; }
		if (stores) s_wrote[page][byte] |= bit;
	}
}
/* What each byte that a job writes into a buffer is, by the instruction that made it (enum number), and 128 if this job wrote it; and the pictures that it writes into. For
 * softgpu_told(), which says it to whoever compares the bytes with another GPU's */
static uint8_t *s_numbers[1u << (32 - PAGE)];
static struct picture { uint32_t address, bytes, type; bool image; struct BroadcomV3D71Level level; } *s_pictures; static uint32_t s_picture_count, s_picture_room;
static void numbers_at(uint32_t a, unsigned bytes, enum number what)
{
	if (!s_watches) return;
	for (unsigned k = 0; k < bytes; k++) {
		uint8_t **page = &s_numbers[(a + k) >> PAGE];
		if (*page == NULL) *page = calloc(1, 1u << PAGE);
		(*page)[(a + k) & ((1u << PAGE) - 1)] = (uint8_t)what | 128;
	}
}
static enum number number_at(uint32_t a) { const uint8_t *page = s_numbers[a >> PAGE]; return page == NULL ? BITS : page[a & ((1u << PAGE) - 1)] & 127; }
static void note_picture(uint32_t a, uint32_t bytes, uint32_t type, bool image, const struct BroadcomV3D71Level *m)
{
	if (!s_watches) return;
	for (uint32_t k = 0; k < s_picture_count; k++) if (s_pictures[k].address == a && s_pictures[k].type == type && s_pictures[k].image == image && s_pictures[k].bytes == bytes) return;
	if (s_picture_count == s_picture_room) { s_picture_room = 2 * s_picture_room + 16; s_pictures = realloc(s_pictures, s_picture_room * sizeof(*s_pictures)); }
	s_pictures[s_picture_count++] = (struct picture){ .address = a, .bytes = bytes, .type = type, .image = image, .level = *m };
}
static void picture_at(uint32_t a, const struct BroadcomV3D71Level *m, uint32_t type) { note_picture(a, m->size, type, false, m); }
static char s_why[400];
#define UNKNOWN(...) do { if (s_why[0] == 0) snprintf(s_why, sizeof(s_why), __VA_ARGS__); return false; } while (0)
#undef DIE /* from here on what goes wrong is told to whoever asked for the job. (The programs' own messages go to the error output) */
#define DIE UNKNOWN

/* ---- numbers of pixels: a format's bytes, its channels, and how they are kept */
enum kind { UNORM, SNORM, FLOAT, UINT, SINT, PACKED565, PACKED1010102, PACKED1010102UI, PACKED111110, SHARED, CURVED, DEPTH24S8, PACKED4444, PACKED5551, PACKED1555, BLOCKS };
struct format { uint8_t type, bytes, channels, kind; };
static const struct format s_textures[] = {
	{ 0, 1, 1, UNORM }, { 1, 1, 1, SNORM }, { 2, 2, 2, UNORM }, { 3, 2, 2, SNORM }, { 4, 4, 4, UNORM }, { 5, 4, 4, SNORM }, { 6, 2, 3, PACKED565 }, { 7, 2, 4, PACKED4444 }, { 8, 2, 4, PACKED5551 }, { 115, 2, 4, PACKED1555 }, { 9, 4, 4, PACKED1010102 },
	{ 10, 2, 1, UNORM }, { 11, 2, 1, SNORM }, { 12, 4, 2, UNORM }, { 13, 4, 2, SNORM }, { 14, 8, 4, UNORM }, { 15, 8, 4, SNORM }, { 16, 2, 1, FLOAT }, { 17, 4, 2, FLOAT },
	{ 18, 8, 4, FLOAT }, { 19, 4, 3, PACKED111110 }, { 20, 4, 3, SHARED }, { 21, 2, 1, UNORM }, { 23, 4, 1, FLOAT }, { 24, 4, 1, DEPTH24S8 }, { 29, 4, 1, FLOAT }, { 30, 8, 2, FLOAT },
	{ 31, 16, 4, FLOAT }, { 96, 1, 1, SINT }, { 97, 1, 1, UINT }, { 98, 2, 2, SINT }, { 99, 2, 2, UINT }, { 100, 4, 4, SINT }, { 101, 4, 4, UINT }, { 102, 2, 1, SINT }, { 103, 2, 1, UINT },
	{ 104, 4, 2, SINT }, { 105, 4, 2, UINT }, { 106, 8, 4, SINT }, { 107, 8, 4, UINT }, { 108, 4, 1, SINT }, { 109, 4, 1, UINT }, { 110, 8, 2, SINT }, { 111, 8, 2, UINT },
	{ 112, 16, 4, SINT }, { 113, 16, 4, UINT }, { 114, 4, 4, PACKED1010102UI },
#define B(type) { type, 16, 4, BLOCKS }
	B(32), B(33), B(34), B(35), B(36), B(37), B(38), B(48), B(49), B(50), B(64), B(65), B(66), B(67), B(68), B(69), B(70), B(71), B(72), B(73), B(74), B(75), B(76), B(77) };
#undef B
static const struct format s_images[] = { /* of the tile buffer's loads and stores (V3D_OUTPUT_IMAGE_FORMAT_...) */
	{ 0, 4, 4, CURVED }, { 2, 4, 4, PACKED1010102UI }, { 3, 4, 4, PACKED1010102 }, { 4, 2, 4, PACKED5551 }, { 6, 2, 4, PACKED4444 }, { 45, 2, 4, PACKED1555 }, { 7, 2, 3, PACKED565 }, { 8, 4, 3, PACKED111110 }, { 9, 16, 4, FLOAT }, { 10, 8, 2, FLOAT },
	{ 11, 4, 1, FLOAT }, { 12, 16, 4, SINT }, { 13, 8, 2, SINT }, { 14, 4, 1, SINT }, { 15, 16, 4, UINT }, { 16, 8, 2, UINT }, { 17, 4, 1, UINT }, { 18, 8, 4, FLOAT }, { 19, 4, 2, FLOAT },
	{ 20, 2, 1, FLOAT }, { 21, 8, 4, SINT }, { 22, 4, 2, SINT }, { 23, 2, 1, SINT }, { 24, 8, 4, UINT }, { 25, 4, 2, UINT }, { 26, 2, 1, UINT }, { 27, 4, 4, UNORM }, { 29, 2, 2, UNORM },
	{ 30, 1, 1, UNORM }, { 31, 4, 4, SINT }, { 32, 2, 2, SINT }, { 33, 1, 1, SINT }, { 34, 4, 4, UINT }, { 35, 2, 2, UINT }, { 36, 1, 1, UINT }, { 40, 4, 1, FLOAT }, { 42, 2, 1, UNORM },
	{ 43, 4, 1, DEPTH24S8 }, { 44, 1, 1, UINT } };
#define FORMAT_OF(table, number) format_of(table, sizeof(table) / sizeof(table[0]), number)
static const struct format *format_of(const struct format *table, size_t count, uint32_t type)
{
	for (size_t k = 0; k < count; k++) if (table[k].type == type) return &table[k];
	return NULL;
}
/* The lines of a job's file that say what is in the memory that it writes:
 * "picture <address> <bytes> <width> <height> <bytes of a pixel> <tiling> <bytes of a line> <lines with padding> <kind> <channels>", and for the rest "numbers <kind> <address> <bytes>" */
void softgpu_told(FILE *to)
{
	static const char *const kinds[] = { "unorm", "snorm", "f", "uint", "sint", "unorm565", "unorm1010102", "uint1010102", "float111110", "float9995", "curved", "depth24s8", "unorm4444", "unorm5551", "unorm1555" };
	static const char *const numbers[] = { "", "f32", "f16", "unorm8", "unorm1010102", "float111110" };
	for (uint32_t k = 0; k < s_picture_count; k++) {
		const struct picture *p = &s_pictures[k]; const struct format *f = p->image ? FORMAT_OF(s_images, p->type) : FORMAT_OF(s_textures, p->type);
		if (f == NULL) continue;
		char bits[12] = ""; if (f->kind <= SINT || f->kind == CURVED) snprintf(bits, sizeof(bits), "%u", 8u * f->bytes / f->channels);
		fprintf(to, "picture %x %x %x %x %x %x %x %x %s%s %u\n", p->address, p->bytes, p->level.width, p->level.height, f->bytes, (unsigned)p->level.tiling, p->level.stride, p->level.paddedHeight,
			kinds[f->kind], bits, f->channels);
	}
	s_picture_count = 0;
	uint8_t last = BITS; uint32_t from = 0;
	for (uint32_t k = 0; k < 1u << (32 - PAGE); k++) {
		uint8_t *page = s_numbers[k]; if (page == NULL && last == BITS) continue;
		for (uint32_t i = 0; i < 1u << PAGE; i++) {
			const uint8_t now = page != NULL && page[i] & 128 ? page[i] & 127 : BITS;
			if (page != NULL) page[i] &= 127;
			if (now == last) continue;
			if (last != BITS) fprintf(to, "numbers %s %x %x\n", numbers[last], from, (k << PAGE) + i - from);
			last = now; from = (k << PAGE) + i;
		}
	}
}

static float to_line(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static float to_curve(float v) { return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }
static float small_float(uint32_t bits, int mantissa) /* 5 bits of exponent, no sign */
{
	const uint32_t e = bits >> mantissa, m = bits & ((1u << mantissa) - 1);
	return e == 0 ? ldexpf((float)m, -14 - mantissa) : e == 31 ? (m != 0 ? NAN : INFINITY) : ldexpf((float)(m | 1u << mantissa), (int)e - 15 - mantissa);
}
static uint32_t to_small(float v, int mantissa) { return !(v > 0) ? (isnan(v) ? 31u << mantissa | 1 : 0) : (to_half(v) & 0x7fff) >> (10 - mantissa); }

/* The numbers of a pixel in memory, as 32-bit floats or whole numbers; channels that it has not are 0, 0, 0, 1 */
static void unpacked(const struct format *f, const uint8_t *from, uint32_t c[4])
{
	const unsigned each = f->bytes / f->channels;
	uint32_t w = 0; memcpy(&w, from, LEAST(f->bytes, 4u));
	const bool whole = f->kind == UINT || f->kind == SINT || f->kind == PACKED1010102UI;
	c[0] = c[1] = c[2] = 0; c[3] = whole ? 1 : u32(1);
	switch ((enum kind)f->kind) {
	case PACKED565: c[2] = u32((float)(w & 31) / 31); c[1] = u32((float)(w >> 5 & 63) / 63); c[0] = u32((float)(w >> 11 & 31) / 31); return;
	case PACKED4444: for (int k = 0; k < 4; k++) c[k] = u32((float)(w >> (12 - 4 * k) & 15) / 15); return; /* (from the alpha in the low bits on) */
	case PACKED5551: for (int k = 0; k < 3; k++) c[k] = u32((float)(w >> (11 - 5 * k) & 31) / 31); c[3] = u32((float)(w & 1)); return; /* likewise */
	case PACKED1555: for (int k = 0; k < 3; k++) c[k] = u32((float)(w >> 5 * k & 31) / 31); c[3] = u32((float)(w >> 15)); return;
	case PACKED1010102: for (int k = 0; k < 4; k++) c[k] = u32(k < 3 ? (float)(w >> 10 * k & 1023) / 1023 : (float)(w >> 30) / 3); return;
	case PACKED1010102UI: for (int k = 0; k < 4; k++) c[k] = w >> 10 * k & (k < 3 ? 1023 : 3); return;
	case PACKED111110: c[0] = u32(small_float(w & 2047, 6)); c[1] = u32(small_float(w >> 11 & 2047, 6)); c[2] = u32(small_float(w >> 22, 5)); return;
	case SHARED: for (int k = 0; k < 3; k++) c[k] = u32(ldexpf((float)(w >> 9 * k & 511), (int)(w >> 27) - 24)); return;
	case DEPTH24S8: c[0] = u32((float)((double)(w >> 8) / 16777215)); return;
	default: break;
	}
	for (unsigned k = 0; k < f->channels; k++) {
		uint32_t n = 0; memcpy(&n, from + k * each, each);
		const int32_t sign = each == 1 ? (int8_t)n : each == 2 ? (int16_t)n : (int32_t)n;
		const float top = (float)((1ull << (8 * each)) - 1), half = (float)((1ull << (8 * each - 1)) - 1);
		c[k] = f->kind == FLOAT ? (each == 2 ? u32(half_of(n)) : n) : f->kind == UINT ? n : f->kind == SINT ? (uint32_t)sign : f->kind == SNORM ? u32(fmaxf((float)sign / half, -1)) : u32((float)n / top);
		if (f->kind == CURVED && k < 3) c[k] = u32(to_line(f32(c[k])));
	}
}
static uint32_t steps(float v, float most) { if (isnan(v) && (s_odd & ODD_SIGNS) && !(u32(v) >> 31)) return (uint32_t)most; return (uint32_t)floorf((v > 0 ? LEAST(v, 1) : 0) * most + 0.5f); }
static void packed_into(const struct format *f, const uint32_t c[4], uint8_t *to)
{
	const unsigned each = f->bytes / f->channels;
	uint32_t w = 0;
	switch ((enum kind)f->kind) {
	case PACKED565: w = steps(f32(c[2]), 31) | steps(f32(c[1]), 63) << 5 | steps(f32(c[0]), 31) << 11; memcpy(to, &w, 2); return;
	case PACKED4444: for (int k = 0; k < 4; k++) w |= steps(f32(c[k]), 15) << (12 - 4 * k); memcpy(to, &w, 2); return;
	case PACKED5551: for (int k = 0; k < 4; k++) w |= steps(f32(c[k]), k < 3 ? 31 : 1) << (k < 3 ? 11 - 5 * k : 0); memcpy(to, &w, 2); return;
	case PACKED1555: for (int k = 0; k < 4; k++) w |= steps(f32(c[k]), k < 3 ? 31 : 1) << 5 * k; memcpy(to, &w, 2); return;
	case PACKED1010102: w = steps(f32(c[0]), 1023) | steps(f32(c[1]), 1023) << 10 | steps(f32(c[2]), 1023) << 20 | steps(f32(c[3]), 3) << 30; memcpy(to, &w, 4); return;
	case PACKED1010102UI: w = (c[0] & 1023u) | (c[1] & 1023u) << 10 | (c[2] & 1023u) << 20 | c[3] << 30; /* the low bits of what the tile holds: measured on a 7.1.10 */ memcpy(to, &w, 4); return;
	case PACKED111110: w = to_small(f32(c[0]), 6) | to_small(f32(c[1]), 6) << 11 | to_small(f32(c[2]), 5) << 22; memcpy(to, &w, 4); return;
	default: break;
	}
	for (unsigned k = 0; k < f->channels; k++) {
		uint32_t n = c[k];
		if (f->kind == FLOAT && each == 2) n = to_half(f32(n));
		else if (f->kind == UNORM) n = steps(f32(n), (float)((1ull << (8 * each)) - 1));
		else if (f->kind == CURVED) n = steps(k < 3 ? to_curve(f32(n)) : f32(n), 255);
		memcpy(to + k * each, &n, each);
	}
}

/* ---- the texture unit */
/* V3DSOFTBREAK, to see that a comparison fails: 1: what blends takes the place of what was there, 2: no texture is filtered; 3: the first dispatch ends with an error */
static int s_breaks;
struct sampled { /* of a compressed texture `tree` has the levels' sizes in pixels and nothing else that counts */ struct V3D71_TEXTURE_SHADER_STATE t; const struct format *f; struct BroadcomV3D71Miptree tree; uint32_t size[3], layers; bool deep; };
/* The numbers that the texture unit has of a pixel, as a V3D 7.1.10 has them (tools/visit): a channel of 8 bits is exact, k / 255 to the last bit of a 32-bit float; but
 * one of 4, 5, 6 or 10 bits, or on sRGB's curve, is the 16-bit float nearest to it, also for a program that asks for 32 bits */
static bool in_halves(const struct sampled *x)
{
	return x->t.transfer_func == TRANSFER_FUNC_SRGB || x->f->kind == PACKED565 || x->f->kind == PACKED4444 || x->f->kind == PACKED5551 || x->f->kind == PACKED1555 || x->f->kind == PACKED1010102;
}
/* And what it makes of several pixels (on the same chip, bit for bit in Core Image's blurs and in CIBumpDistortion): of channels of 8 bits the nearest number of 16 bits, n / 65535, or the even one of
 * two; of 16-bit floats, and of what it has as such, a 16-bit float, cut. Not known: 16 bits without a fraction's point, and with a sign: nothing is rounded there */
static uint32_t of_several(const struct sampled *x, float v)
{
	if (in_halves(x) || (x->f->kind == FLOAT && x->f->bytes / x->f->channels == 2) || x->f->kind == PACKED111110 || x->f->kind == SHARED) {
		const uint32_t h = to_half(v); return u32(half_of(fabsf(half_of(h)) > fabsf(v) ? h - 1 : h));
	}
	return x->f->kind == UNORM && x->f->bytes == x->f->channels ? u32((float)(rint(rint((double)v * 65280) * 257 / 256) / 65535)) : u32(v); /* (255 * 256 parts there are) */
}
/* V3DREADS=<file>: which pixels of its textures each draw reads, for tools/regions.sh: after each pass a line for each run of them, "read <the draw's record> <the texture's address> <level>
 * <line> <first> <one past the last>". What the pixels beside a triangle look up, which run along for the others of their squares of four, is among them, and the pixels that a filter fetches and then gives
 * no share. The plug-in writes into the same file what it has said of the draws before */
static struct noted { uint32_t record, base, level, width, height; uint8_t *lines; } *s_noted; static uint32_t s_noted_count; static uint32_t s_record; static const char *s_reads;
static void note_read(uint32_t base, uint32_t level, uint32_t width, uint32_t height, int32_t x, int32_t y)
{
	static uint32_t last; /* the same texture as before, nearly always */
	if (s_reads == NULL || x < 0 || y < 0 || (uint32_t)x >= width || (uint32_t)y >= height) return;
#define IS(n) (n->record == s_record && n->base == base && n->level == level && n->width == width && n->height == height)
	struct noted *n = last < s_noted_count ? &s_noted[last] : NULL;
	if (n == NULL || !IS(n)) {
		for (last = 0; last < s_noted_count && !IS((&s_noted[last])); last++) {}
		if (last == s_noted_count) {
			s_noted = realloc(s_noted, sizeof(*s_noted) * ++s_noted_count);
			s_noted[last] = (struct noted){ s_record, base, level, width, height, calloc(height, (width + 7) / 8) };
		}
		n = &s_noted[last];
	}
#undef IS
	n->lines[(uint32_t)y * ((width + 7) / 8) + (uint32_t)x / 8] |= (uint8_t)(1 << (x & 7));
}
static void tell_reads(void)
{
	FILE *to = s_noted_count != 0 ? fopen(s_reads, "a") : NULL;
	for (uint32_t k = 0; k < s_noted_count; k++) {
		const struct noted *n = &s_noted[k];
		for (uint32_t y = 0; y < n->height && to != NULL; y++) {
			const uint8_t *line = n->lines + y * ((n->width + 7) / 8); uint32_t first = UINT32_MAX;
			for (uint32_t x = 0; x <= n->width; x++) {
				const bool is = x < n->width && line[x / 8] >> (x & 7) & 1;
				if (is && first == UINT32_MAX) first = x;
				if (!is && first != UINT32_MAX) { fprintf(to, "read %x %x %u %u %u %u\n", n->record, n->base, n->level, y, first, x); first = UINT32_MAX; }
			}
		}
		free(n->lines);
	}
	if (to != NULL) fclose(to);
	s_noted_count = 0;
}
/* One pixel of a level: i[2] is the step of depth, or the layer */
static bool pixel_of(const struct sampled *x, uint32_t level, const int32_t i[3], uint32_t layer, const struct V3D71_SAMPLER_STATE *s, uint32_t out[4])
{
	const bool whole = x->f->kind == UINT || x->f->kind == SINT || x->f->kind == PACKED1010102UI;
	uint32_t c[4] = { 0, 0, 0, whole ? 1 : u32(1) };
	if (i[0] < 0 || i[1] < 0 || i[2] < 0) {
		const uint32_t mode = s == NULL ? 0 : s->border_color_mode;
		if (mode > 2 && mode != V3D_BORDER_COLOR_FOLLOWS) UNKNOWN("a border of the kind %u", mode);
		/* A colour of its own takes the way of a pixel from here on, through r_b_swap and the four swizzle fields, and has no curve of sRGB's: so Mesa has it. v3d_upload_sampler_state_variant() of
		 * v3dx_state.c gives the words of a BGRA texture with red and blue changed, whose swizzle then changes them back; encode_border_color() of v3dvx_device.c says that r_b_swap and reverse count
		 * for the border on 7.x. The words are 32-bit floats for every format that is no whole number (v3dx_state.c: "always takes 32-bit floats"). No picture of a V3D shows any of this */
		const uint32_t own[4] = { s == NULL ? 0 : s->border_color_word_0, s == NULL ? 0 : s->border_color_word_1, s == NULL ? 0 : s->border_color_word_2, s == NULL ? 0 : s->border_color_word_3 };
		for (int k = 0; k < 4; k++) c[k] = mode == V3D_BORDER_COLOR_FOLLOWS ? own[k] : mode == 2 || (mode == 1 && k == 3) ? u32(1) : 0;
	} else if (x->f->kind == BLOCKS) {
		/* where it is and what it is: blocks.c. (What a V3D gives a program that asks for 32 bits a channel is not known: it is not rounded here) */
		const struct block_texture b = { .type = x->t.texture_type, .width = x->size[0], .height = x->size[1], .depth = x->size[2], .layer_bytes = x->t.array_stride_64_byte_aligned * 64,
			.levels = x->t.max_level + 1, .deep = x->deep, .uif = x->t.level_0_is_strictly_uif, .turned = x->t.level_0_xor_enable, .pad = x->t.level_0_ub_pad };
		uint32_t across, down, bytes; const char *why = NULL; float v[4];
		if (!block_kind(b.type, &across, &down, &bytes)) UNKNOWN("a compressed texture of the type %u", b.type);
		const uint32_t from = (uint32_t)((x->t.texture_base_pointer & ~63u) + block_place(&b, level, x->deep ? (uint32_t)i[2] : layer, (uint32_t)i[0], (uint32_t)i[1]));
		if (!block_pixel(b.type, at(from, bytes), (uint32_t)i[0] % across, (uint32_t)i[1] % down, x->t.transfer_func == TRANSFER_FUNC_SRGB, v, &why)) UNKNOWN("%s: %u", why, b.type);
		const bool line = x->t.transfer_func == TRANSFER_FUNC_SRGB && (s == NULL || !s->srgb_disable);
		if (x->t.transfer_func > TRANSFER_FUNC_SRGB) UNKNOWN("a texture with a curve that is not written: %u", x->t.transfer_func);
		for (int k = 0; k < 4; k++) c[k] = u32(line && k < 3 ? half_of(to_half(to_line(v[k]))) : v[k]);
	} else {
		const struct BroadcomV3D71Level *m = &x->tree.level[level];
		const uint32_t from = (x->t.texture_base_pointer & ~63u) - x->tree.level[0].offset + m->offset
			+ (x->deep ? (uint32_t)i[2] * m->size : layer * x->t.array_stride_64_byte_aligned * 64);
		uint8_t *picture = s_pages[from >> PAGE], raw[16];
		if (picture == NULL) { at(from, 1); return true; }
		if (s_watches) watched(from, m->size);
		move_one(m, x->f->bytes, (uint32_t)i[0], (uint32_t)i[1], raw, picture + (from & ((1u << PAGE) - 1)), false);
		unpacked(x->f, raw, c);
		if (x->t.transfer_func == TRANSFER_FUNC_SRGB && (s == NULL || !s->srgb_disable)) for (int k = 0; k < 3; k++) c[k] = u32(to_line(f32(c[k])));
		else if (x->t.transfer_func > TRANSFER_FUNC_SRGB) UNKNOWN("a texture with a curve that is not written: %u", x->t.transfer_func);
		if (in_halves(x)) for (int k = 0; k < 4; k++) c[k] = u32(half_of(to_half(f32(c[k]))));
	}
	if (x->t.r_b_swap) { const uint32_t r = c[0]; c[0] = c[2]; c[2] = r; }
	const uint32_t which[4] = { x->t.swizzle_r, x->t.swizzle_g, x->t.swizzle_b, x->t.swizzle_a };
	for (int k = 0; k < 4; k++) out[k] = which[k] == 0 ? 0 : which[k] == 1 ? (whole ? 1 : u32(1)) : c[(which[k] - 2) & 3];
	return true;
}

static const bool s_orders[8][3] = { { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 1, 1, 0 }, { 0, 0, 1 }, { 1, 0, 1 }, { 0, 1, 1 }, { 1, 1, 1 } }; /* less, the same, greater */
static bool holds_for(uint32_t how, float a, float b) { return how == 7 || (!isnan(a) && !isnan(b) && s_orders[how & 7][a < b ? 0 : a == b ? 1 : 2]); }

/* Which face of a cube a direction meets, and where there, from 0 to 1. The faces: along x, -x, y, -y, z, -z; and which way across and down each looks, as cube maps have it everywhere */
static uint32_t face_of(const float d[3], float at_[2])
{
	const float ax = fabsf(d[0]), ay = fabsf(d[1]), az = fabsf(d[2]);
	const int axis = ax >= ay && ax >= az ? 0 : ay >= az ? 1 : 2; const bool under = signbit(d[axis]);
	const float across = axis == 0 ? (under ? d[2] : -d[2]) : axis == 1 ? d[0] : under ? -d[0] : d[0], down = axis == 1 ? (under ? -d[2] : d[2]) : -d[1], far = fabsf(d[axis]);
	at_[0] = (across / far + 1) / 2; at_[1] = (down / far + 1) / 2;
	return (uint32_t)(2 * axis + under);
}
/* A pixel beside a face is one of the face beyond the edge: `i` and the layer become that one's */
static void over_edge(int32_t i[3], int32_t side, uint32_t *layer)
{
	const float a = (2 * (float)i[0] + 1) / (float)side - 1, b = (2 * (float)i[1] + 1) / (float)side - 1; const uint32_t face = *layer % 6;
	const float d[6][3] = { { 1, -b, -a }, { -1, -b, a }, { a, 1, b }, { a, -1, -b }, { a, -b, 1 }, { -a, -b, -1 } }; float to[2];
	*layer += face_of(d[face], to) - face;
	for (int k = 0; k < 2; k++) i[k] = LEAST((int32_t)(to[k] * (float)side), side - 1);
}

/* A place of a level, mixed of the pixels around it or the nearest one. `cube`: over the edges of its faces too. `gathers`: that channel of the four pixels around it */
static bool filtered(const struct sampled *x, const struct V3D71_SAMPLER_STATE *s, uint32_t level, const float place[3], const int32_t by[3], uint32_t layer, bool cube, bool exact, bool nearest,
	int gathers, const float *compares, uint32_t out[4])
{
	const struct BroadcomV3D71Level *m = &x->tree.level[level];
	const int32_t sizes[3] = { (int32_t)m->width, (int32_t)m->height, (int32_t)m->depth };
	const uint32_t wraps[3] = { s->wrap_s, s->wrap_t, s->wrap_r };
	const int axes = x->deep ? 3 : 2;
	int32_t low[3] = { 0, 0, 0 }; float part[3] = { 0, 0, 0 };
	for (int k = 0; k < axes; k++) {
		/* A place from 0 to 1 loses its last bits on the way, so that 1.5 / 10 * 10 is less than 1.5: how many is not known, only that the bits of 1 / 2^23 are the last that can stay */
		float p = exact ? place[k] : nearest || !isfinite(place[k]) ? place[k] * (float)sizes[k] : (float)(floor((double)place[k] * 0x1p23) * 0x1p-23 * sizes[k]);
		p = isfinite(p) ? LEAST(MOST(p, -1e8f), 1e8f) : 0;
		if (nearest || s_breaks == 2) low[k] = (int32_t)floorf(p) + by[k];
		else {
			/* the unit counts the parts between two pixels in 256ths, and leaves out what is less */
			p = floorf((p - 0.5f) * 256) / 256;
			low[k] = (int32_t)floorf(p) + by[k]; part[k] = p - floorf(p);
		}
	}
	/* the share of the last pixel of a square is counted in 256ths too, and what is less left out; the other three have what remains */
	const float last = floorf(part[0] * part[1] * 256) / 256, square[4] = { 1 - part[0] - part[1] + last, part[0] - last, part[1] - last, last };
	float sum[4] = { 0, 0, 0, 0 }, corner = 0, three[4] = { 0, 0, 0, 0 };
	for (int n = 0; n < (nearest && gathers < 0 ? 1 : gathers >= 0 ? 4 : 1 << axes); n++) {
		const int c = n; /* (a gather gives its four in this order too: left, right, and those below. Mesa turns them round in the program) */
		int32_t i[3] = { 0, 0, 0 }; float share = 1;
		for (int k = 0; k < axes; k++) { const int more = c >> k & 1; i[k] = cube ? low[k] + more : wrapped(low[k] + more, sizes[k], wraps[k]); share *= more ? part[k] : 1 - part[k]; }
		if (!nearest && !x->deep) share = square[n];
		uint32_t one[4], from = layer;
		if (cube) {
			const bool out[2] = { i[0] < 0 || i[0] >= sizes[0], i[1] < 0 || i[1] >= sizes[0] };
			if (out[0] && out[1] && gathers < 0) { corner = share; continue; } /* three faces meet there and no pixel is left for a fourth: the mean of the other three */
			if (out[0] && out[1]) i[1] = LEAST(MOST(i[1], 0), sizes[0] - 1);
			if (out[0] || out[1]) over_edge(i, sizes[0], &from);
		}
		if (!cube) note_read(x->t.texture_base_pointer & ~63u, level, m->width, m->height, i[0], i[1]);
		if (share == 0 && gathers < 0 && !nearest && !cube) continue;
		if (!pixel_of(x, level, i, from, s, one)) return false;
		if (compares != NULL) { one[0] = u32(holds_for(s->depth_compare_function, *compares, f32(one[0]))); one[1] = one[2] = one[0]; one[3] = u32(1); }
		if (nearest && gathers < 0) { memcpy(out, one, 16); return true; }
		if (gathers >= 0) out[n] = one[compares != NULL ? 0 : gathers]; else for (int k = 0; k < 4; k++) { if (share != 0) sum[k] += share * f32(one[k]); three[k] += f32(one[k]); }
	}
	if (gathers < 0) for (int k = 0; k < 4; k++) out[k] = of_several(x, sum[k] + (corner != 0 ? corner * three[k] / 3 : 0));
	return true;
}

static void one_level(const uint8_t *record, uint32_t bytes, struct BroadcomV3D71Miptree *tree)
{
	struct V3D71_TEXTURE_SHADER_STATE t; V3D71_TEXTURE_SHADER_STATE_unpack(record, &t);
	if (!t.level_0_is_strictly_uif) return;
	const uint32_t high = bytes == 1 ? 16 : bytes <= 4 ? 8 : 4; /* a UIF block's lines */
	tree->level[0].tiling = t.level_0_xor_enable ? kBroadcomV3D71UIFXor : kBroadcomV3D71UIF;
	tree->level[0].paddedHeight = (tree->level[0].height + high - 1) / high * high + t.level_0_ub_pad * high;
}

static bool sample(struct batch *t, unsigned waddr, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES])
{
	const uint32_t p0 = t->tmuc[0], p1 = t->tmucs > 1 ? t->tmuc[1] : 4, p2 = t->tmucs > 2 ? t->tmuc[2] : 0xf00000, given = t->placed;
	const bool cube = waddr == V3D_QPU_WADDR_TMUSCM, read = waddr == V3D_QPU_WADDR_TMUSF, wide = p1 & 1, masked = p1 & 4, layered = given & 4, offsets = given & 32;
	const bool gathers = p2 & 0x80, compares = given & 16, asks = p2 & 1u << 24, slopes = (waddr == V3D_QPU_WADDR_TMUS || cube) && !(p2 & 2); /* (a gather has no use for a level, and says so) */
	if (t->tmucs == 0 || t->tmucs > 3) UNKNOWN("a sample with %u words that say of what", t->tmucs);
	t->placed = 0; t->tmucs = 0;
	if ((p2 & ~0x10fffe2u) != 0xf00000 || (gathers && read)) UNKNOWN("a sample of a kind that is not written: %08x", p2);
	if (slopes && !t->paints) UNKNOWN("a sample without a level");
	/* (a question for a level of an array's texture has the layer in both places, so Mesa's compiler: v3d_tex.c, non_array_components. It has no depth all the same) */
	struct sampled x = { .deep = !cube && (given & 2) && !(asks && layered) };
	if ((p0 & ~31u) == 0) {
		/* No record: the GPU has one of its own, of nothing. Mesa counts on that (write_tmu_p0() in v3d_uniforms.c), and the driver too: kernels with
		 * something that is not bound are right on a V3D */
		unsigned n = 0; for (unsigned k = 0; k < 4; k++) n += p0 >> k & 1;
		if (t->last - t->first + n > FIFO) UNKNOWN("too many results wait");
		EACH for (unsigned k = 0; k < n; k++) { t->fifo[(t->last + k) % FIFO][l] = 0; t->un_fifo[(t->last + k) % FIFO][l] = 0; }
		t->last += n; return true;
	}
	V3D71_TEXTURE_SHADER_STATE_unpack(at(p0 & ~31u, 24), &x.t);
	struct V3D71_SAMPLER_STATE sampler = { .wrap_s = 3, .wrap_t = 3, .wrap_r = 3 };
	if ((p1 & ~31u) != 0) V3D71_SAMPLER_STATE_unpack(at(p1 & ~31u, 24), &sampler); else if (!read) UNKNOWN("a sample without a sampler");
	x.f = FORMAT_OF(s_textures, x.t.texture_type);
	if (x.f == NULL) UNKNOWN("a texture of a type that is not written: %u", x.t.texture_type);
	if (x.deep && layered) UNKNOWN("layers of three dimensions");
	if (x.t.reverse) UNKNOWN("a texture with its channels turned round");
	static bool told; /* (not refused: nearly every SceneKit picture asks for it, and it changes few pixels) */
	if (slopes && sampler.anisotropy_enable && !told) { told = true; fprintf(stderr, "softgpu: anisotropic filters are asked for; the textures are filtered WITHOUT them\n"); }
	x.size[0] = x.t.image_width; x.size[1] = x.t.image_height; if (cube || (given & 1)) for (int k = 0; k < 2; k++) if (x.size[k] == 0) x.size[k] = 16384; /* (14 bits: as a V3D takes it, tools/scenes.m "wide"; but of a buffer's elements they are the upper bits) */ x.size[2] = x.deep ? x.t.image_depth : 1; x.layers = x.deep ? 1 : x.t.image_depth;
	if (!cube && !(given & 1)) { x.size[0] = line_of(&x.tree, x.size[0], x.size[1], x.f->bytes); x.size[1] = 1; }
	else if (!BroadcomV3D71MiptreeMake(x.size[0], x.size[1], x.size[2], x.t.max_level + 1, 1, x.deep, (struct BroadcomV3D71Block){ x.f->bytes, 1, 1 }, &x.tree)) UNKNOWN("a texture that has no layout");
	if (x.f->kind == BLOCKS && !cube && !(given & 1)) UNKNOWN("a line of compressed blocks");
	if (cube || (given & 1)) one_level(at(p0 & ~31u, 24), x.f->bytes, &x.tree);
	unsigned words = 0; for (unsigned k = 0; k < 4; k++) words += p0 >> k & 1;
	if (t->last - t->first + words > FIFO) UNKNOWN("too many results wait");
	if (s_trace != NULL) { /* V3DSOFTTRACE */
		bool on[LANES]; uint32_t more[1 + 2 * LANES] = { p0 & ~31u };
		EACH { on[l] = masked ? active[l] : t->square[l]; more[1 + l] = s[l]; more[1 + LANES + l] = given & 1 ? t->place[0][l] : 0; }
		trace_ask(3u << 28 | words << 20, on, more, 1 + 2 * LANES);
	}
	const uint32_t top = x.t.max_level - LEAST(x.t.base_level, x.t.max_level);
	const bool whole = x.f->kind == UINT || x.f->kind == SINT || x.f->kind == PACKED1010102UI;
	float places[LANES][3]; EACH { places[l][0] = f32(s[l]); places[l][1] = given & 1 ? f32(t->place[0][l]) : 0; places[l][2] = (x.deep || cube) && (given & 2) ? f32(t->place[1][l]) : 0; }
	EACH {
		uint32_t got[4] = { noise(), noise(), noise(), noise() };
		if (masked ? active[l] : t->square[l]) {
			int32_t by[3]; for (int k = 0; k < 3; k++) by[k] = (int32_t)((offsets ? t->place[5][l] >> 4 * k : p2 >> (8 + 4 * k)) << 28) >> 28;
			uint32_t layer = !layered ? 0 : read ? t->place[2][l] : (uint32_t)fmaxf(rintf(f32(t->place[2][l])), 0), out[4];
			if (read) {
				const uint32_t level = x.t.base_level + (uint32_t)LEAST(MOST(given & 8 ? (int32_t)t->place[3][l] : 0, 0), (int32_t)top);
				const struct BroadcomV3D71Level *m = &x.tree.level[level];
				const int32_t sizes[3] = { (int32_t)m->width, (int32_t)m->height, (int32_t)m->depth };
				int32_t i[3] = { (int32_t)s[l] + by[0], (int32_t)(given & 1 ? t->place[0][l] : 0) + by[1], x.deep ? (int32_t)t->place[1][l] + by[2] : 0 };
				for (int k = 0; k < 3; k++) i[k] = wrapped(i[k], sizes[k], 3);
				note_read(x.t.texture_base_pointer & ~63u, level, m->width, m->height, i[0], i[1]);
				if (!pixel_of(&x, level, i, LEAST(layer, x.layers - 1), NULL, out)) return false;
			} else {
				float place[3] = { places[l][0], places[l][1], places[l][2] }, level = given & 8 ? f32(t->place[3][l]) : 0;
				const int32_t sizes[3] = { (int32_t)x.size[0], (int32_t)x.size[1], (int32_t)x.size[2] };
				/* level_of() takes places from 0 to 1 */
				if (slopes) { float unit[LANES][3]; EACH for (int k = 0; k < 3; k++) unit[l][k] = p1 & 2 && !cube ? places[l][k] / (float)sizes[k] : places[l][k]; level += level_of(t, l, (const float (*)[3])unit, sizes, x.deep || cube ? 3 : 2, cube); }
				/* (a gather takes the first level, whatever the sampler says of the least: Vulkan has it so, Mesa hands the sampler on as it is, and this Mac's GPU does it. What a V3D does is not known) */
				const float cut = gathers ? 0 : fminf(fmaxf(level + sampler.fixed_bias, sampler.min_level_of_detail), sampler.max_level_of_detail);
				if (asks) {
					/* with a sampler that takes the nearest level, that one: so all scenes "asked" are right on a V3D */
					const float held = fminf(fmaxf(cut, 0), (float)top), both[2] = { sampler.mip_filter_nearest ? ceilf(held - 0.5f) : held, level };
					/* (in the form of the texture's other numbers: Mesa's compiler unpacks two halves of a word where it asked for 16 bits) */
					if (!wide) got[0] = to_half(both[0]) | to_half(both[1]) << 16;
					else { unsigned w = 0; for (unsigned k = 0; k < 2; k++) if (p0 >> k & 1) got[w++] = u32(both[k]); }
					goto told;
				}
				bool exact = p1 & 2;
				if (cube) {
					const uint32_t most = x.layers / 6 - 1;
					float to[2]; layer = LEAST(layer, most) * 6 + face_of(place, to);
					place[0] = to[0]; place[1] = to[1]; exact = false;
					if (x.size[0] != x.size[1]) UNKNOWN("a cube whose faces are no squares");
				}
				layer = LEAST(layer, x.layers - 1);
				const float reference = compares ? f32(t->place[4][l]) : 0;
				const bool nearest = whole || (cut <= 0 ? sampler.mag_filter_nearest : sampler.min_filter_nearest);
				const float down = fminf(fmaxf(cut, 0), (float)top);
				const uint32_t low = (uint32_t)(sampler.mip_filter_nearest ? ceilf(down - 0.5f) : floorf(down));
				const float mix = sampler.mip_filter_nearest ? 0 : floorf((down - (float)low) * 256) / 256;
				if (!filtered(&x, &sampler, x.t.base_level + low, place, by, layer, cube, exact, gathers ? false : nearest, gathers ? (int)(p2 >> 5 & 3) : -1, compares ? &reference : NULL, out)) return false;
				if (mix > 0 && !gathers && !whole) {
					uint32_t next[4];
					if (!filtered(&x, &sampler, x.t.base_level + low + 1, place, by, layer, cube, exact, nearest, -1, compares ? &reference : NULL, next)) return false;
					for (int k = 0; k < 4; k++) out[k] = u32(f32(out[k]) * (1 - mix) + f32(next[k]) * mix);
				}
			}
			unsigned w = 0;
			for (unsigned k = 0; k < 4; k++) if (p0 >> k & 1) {
				if (wide) got[w++] = out[k];
				else got[w++] = k > 1 ? 0 : whole ? (out[2 * k] & 0xffff) | out[2 * k + 1] << 16 : to_half(f32(out[2 * k])) | to_half(f32(out[2 * k + 1])) << 16;
			}
		}
told:
		(void)un;
		for (unsigned w = 0; w < words; w++) { t->fifo[(t->last + w) % FIFO][l] = got[w]; t->un_fifo[(t->last + w) % FIFO][l] = 0; }
	}
	t->last += words;
	return true;
}

/* ---- running programs */
static void fresh(struct batch *t)
{
	memset(t, 0, sizeof(*t));
	for (int r = 0; r < 64; r++) EACH t->rf[r][l] = noise();
	EACH { t->a[l] = noise() & 1; t->b[l] = noise() & 1; }
	t->to_switch = t->to_jump = -1;
}
static unsigned long s_steps; /* instructions of the last batch, or until something went wrong */
static bool finish(struct batch *t, uint32_t program, uint32_t uniforms, bool single, const char *of)
{
	t->ip = program; t->up = uniforms; t->locked = single; s_steps = 0;
	/* V3DSOFTTRACE: only what fragment programs do goes there */
	static FILE *trace; static bool asked_for; if (!asked_for) { asked_for = true; if (getenv("V3DSOFTTRACE") != NULL) trace = fopen(getenv("V3DSOFTTRACE"), "wb"); }
	s_trace = t->paints ? trace : NULL;
	if (s_trace != NULL) {
		if (s_traced == NULL || s_trace_from != program) { free(s_traced); s_traced = calloc(TRACED, 1); s_trace_from = program; }
		uint32_t squares = 0, more[1 + LANES] = { program }; EACH { squares += l % 4 == 0 && t->square[l]; more[1 + l] = (uint32_t)t->px[l] | (uint32_t)t->py[l] << 16; }
		trace_ask(1u << 28 | squares << 20, t->on, more, 1 + LANES);
	}
	for (unsigned long n = 0; !t->done; n++, s_steps++) if (!step(t) || t->waits || n > 20000000) { if (s_why[0] == 0) snprintf(s_why, sizeof(s_why), "a %s program at %x does not end well", of, program); return false; }
	if (s_trace != NULL) { const uint32_t through = 4u << 28; fwrite(&through, 4, 1, s_trace); fflush(s_trace); }
	return true;
}

/* ---- drawing */
struct state { /* what the binner's list has set when it comes to a draw */
	struct V3D71_CFG_BITS bits; struct V3D71_CLIP_WINDOW window; struct V3D71_VIEWPORT_OFFSET offset; struct V3D71_CLIPPER_XY_SCALING scale; struct V3D71_CLIPPER_Z_SCALE_AND_OFFSET depth;
	struct V3D71_CLIPPER_Z_MIN_MAX_CLIPPING_PLANES planes; struct V3D71_BLEND_CFG blend[8]; struct V3D71_BLEND_CONSTANT_COLOR constant; struct V3D71_STENCIL_CFG stencil[2]; struct V3D71_DEPTH_OFFSET slope;
	uint32_t blends, unwritten, record, attributes, indices, index_bytes, counter, samples; float width /* of lines */; uint64_t flat, linear, centroid; /* `samples`: those of a pixel that may be drawn at all */
	struct V3D71_BASE_VERTEX_BASE_INSTANCE base; float between[2]; /* the depths that let a pixel be drawn, if a draw asks for that */
};
struct corner { float x, y, z, w, sx, sy, sz; }; /* where it is before the division, and in 64ths of a pixel */
struct triangle { struct corner c[3]; uint32_t values, state, number, implicit; bool forward, line; }; /* `line`: from corner 0 to corner 1 */ /* `values`: of the first corner's in s_values. `implicit`: two before the function's own, of points */
static struct state *s_states; static uint32_t s_state_count;
/* V3DSOFTPAINTS=1: what each job's draws made the GPU do, counted where it is done and not by what the driver thinks of them; 2: each draw too. `squares`: of four pixels, for all four of which the
 * program runs; `tiles`: with a pixel of the draw; `steps`: instructions for these squares */
static struct paint { uint64_t pixels, squares, tiles, steps; uint32_t vertices, last; } *s_paints;
static struct triangle *s_triangles; static uint32_t s_triangle_count, s_triangle_room;
static float *s_values; static uint32_t s_value_count, s_value_room;

static uint32_t values_for(uint32_t count)
{
	if (s_value_count + count > s_value_room) { s_value_room = 2 * (s_value_count + count); s_values = realloc(s_values, 4ul * s_value_room); }
	const uint32_t first = s_value_count; s_value_count += count; return first;
}

/* An attribute's words for one element, as the GPU puts them into the memory for vertices */
static bool fetch(const struct V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD *a, uint32_t index, uint32_t out[4])
{
	const uint8_t *from = at(a->address + index * a->stride, 1);
	const unsigned size = a->vec_size == 0 ? 4 : a->vec_size;
	uint32_t w; memcpy(&w, from, 4);
	out[0] = out[1] = out[2] = 0; out[3] = a->read_as_int_uint ? 1 : u32(1);
	if (a->type == ATTRIBUTE_INT2_10_10_10) {
		for (int k = 0; k < 4; k++) {
			const int bits = k < 3 ? 10 : 2; int32_t n = (int32_t)(w >> 10 * k & (k < 3 ? 1023 : 3));
			if (a->signed_int_type) n = (int32_t)((uint32_t)n << (32 - bits)) >> (32 - bits);
			out[k] = u32(a->normalized_int_type ? fmaxf((float)n / (float)((1 << (bits - a->signed_int_type)) - 1), -1) : (float)n);
		}
		return true;
	}
	const unsigned each = a->type == ATTRIBUTE_FLOAT || a->type == ATTRIBUTE_INT ? 4 : a->type == ATTRIBUTE_HALF_FLOAT || a->type == ATTRIBUTE_SHORT ? 2 : a->type == ATTRIBUTE_BYTE ? 1 : 0;
	if (each == 0) UNKNOWN("an attribute of the type %u", a->type);
	for (unsigned k = 0; k < size; k++) {
		uint32_t n = 0; memcpy(&n, from + k * each, each);
		if (each == 4 && (a->type == ATTRIBUTE_FLOAT || a->read_as_int_uint)) out[k] = n;
		/* (Mesa draws with R32_SSCALED, _USCALED, _SNORM and _UNORM so: v3d_screen.c, v3dx_state.c) */
		else if (each == 4) { const double v = a->signed_int_type ? (double)(int32_t)n : (double)n; out[k] = u32(a->normalized_int_type ? (float)fmax(v / (a->signed_int_type ? 0x7fffffffu : 0xffffffffu), -1) : (float)v); }
		else if (a->type == ATTRIBUTE_HALF_FLOAT) out[k] = u32(half_of(n));
		else {
			const int32_t sign = !a->signed_int_type ? (int32_t)n : each == 1 ? (int8_t)n : (int16_t)n;
			out[k] = a->read_as_int_uint ? (uint32_t)sign : u32(a->normalized_int_type ? fmaxf((float)sign / (float)((1 << (8 * each - a->signed_int_type)) - 1), -1) : (float)sign);
		}
	}
	return true;
}

struct shaded { struct corner c; uint32_t values; float size; };
/* A pipeline's record. V3D 7.1.10 has the same fields in other places: */
static int s_revision = 7;
void softgpu_revision(int patch) { s_revision = patch; }
#define FIELDS(F) \
	F(point_size_in_shaded_vertex_data) F(disable_implicit_point_line_varyings) F(enable_sample_rate_shading) F(insert_primitive_id_as_first_varying_to_fragment_shader) F(fragment_shader_does_z_writes) \
	F(turn_off_early_z_test) F(number_of_varyings_in_fragment_shader) F(vertex_id_read_by_coordinate_shader) F(instance_id_read_by_coordinate_shader) \
	F(base_instance_id_read_by_coordinate_shader) F(vertex_id_read_by_vertex_shader) F(instance_id_read_by_vertex_shader) F(base_instance_id_read_by_vertex_shader) \
	F(coordinate_shader_code_address) F(coordinate_shader_uniforms_address) F(coordinate_shader_start_in_final_thread_section) F(vertex_shader_code_address) \
	F(vertex_shader_uniforms_address) F(vertex_shader_start_in_final_thread_section) F(fragment_shader_code_address) F(fragment_shader_uniforms_address) \
	F(fragment_shader_start_in_final_thread_section)
static void record_of(uint32_t address, struct V3D71_GL_SHADER_STATE_RECORD *r)
{
	const uint8_t *from = at(address, 32);
	if (s_revision < 10) { V3D71_GL_SHADER_STATE_RECORD_unpack(from, r); return; }
	struct V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX x; V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX_unpack(from, &x);
	memset(r, 0, sizeof(*r));
#define COPY(field) r->field = x.field;
	FIELDS(COPY)
}

/* V3DSOFTCORNERS=256, to see whether a picture differs only as this Mac's GPU puts corners on 256ths of a pixel and a V3D on 64ths: then a corner is where the numbers before the
 * division say, to that part, and not where the vertex program puts it */
static int s_parts;
static float corner_at(float v, float w, float half, float otherwise)
{
	const float at_ = v / w * half * (float)s_parts / 64;
	return s_parts == 0 || !(w > 0) || !(fabsf(at_) < 1e9f) ? otherwise : roundf(at_) * 64 / (float)s_parts;
}
/* The two programs for `count` vertices of an instance */
static bool shade(const struct state *s, const uint32_t *vertices, uint32_t count, uint32_t instance, uint32_t base_instance, struct shaded *to)
{
	struct V3D71_GL_SHADER_STATE_RECORD r;
	record_of(s->record, &r);
	static struct batch batch;
	s_record = s->record;
	const float half[2] = { s->scale.viewport_half_width_in_1_64th_of_pixel, s->scale.viewport_half_height_in_1_64th_of_pixel };
	const float middle[2] = { 64 * (s->offset.fine_x + 64 * (float)s->offset.coarse_x), 64 * (s->offset.fine_y + 64 * (float)s->offset.coarse_y) };
	for (uint32_t first = 0; first < count; first += LANES) for (int draws = 0; draws < 2; draws++) {
		struct batch *t = &batch; fresh(t);
		EACH t->square[l] = t->on[l] = first + (uint32_t)l < count;
		uint32_t row = 0;
		if (draws ? r.instance_id_read_by_vertex_shader : r.instance_id_read_by_coordinate_shader) { EACH t->in[row][l] = instance; row++; }
		if (draws ? r.base_instance_id_read_by_vertex_shader : r.base_instance_id_read_by_coordinate_shader) { EACH t->in[row][l] = base_instance; row++; }
		if (draws ? r.vertex_id_read_by_vertex_shader : r.vertex_id_read_by_coordinate_shader) { EACH t->in[row][l] = t->on[l] ? vertices[first + (uint32_t)l] : 0; row++; }
		for (uint32_t n = 0; n < s->attributes; n++) {
			struct V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD a; V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD_unpack(at(s->record + 32 + 16 * n, 16), &a);
			const uint32_t words = draws ? a.number_of_values_read_by_vertex_shader : a.number_of_values_read_by_coordinate_shader;
			if (row + words > ROWS) UNKNOWN("more words for a vertex than %d", ROWS);
			EACH {
				uint32_t w[4] = { 0 };
				const uint32_t index = !t->on[l] ? 0 : a.instance_divisor == 0 ? vertices[first + (uint32_t)l] : base_instance + instance / a.instance_divisor;
				if (words != 0 && t->on[l] && (index <= a.maximum_index || a.stride == 0) && !fetch(&a, index, w)) return false;
				for (uint32_t k = 0; k < words; k++) t->in[row + k][l] = w[k];
			}
			row += words;
		}
		t->in_rows = MOST(row, 1u); t->out_rows = ROWS;
		if (!finish(t, draws ? r.vertex_shader_code_address : r.coordinate_shader_code_address, draws ? r.vertex_shader_uniforms_address : r.coordinate_shader_uniforms_address,
			draws ? r.vertex_shader_start_in_final_thread_section : r.coordinate_shader_start_in_final_thread_section, draws ? "vertex" : "sorting")) return false;
		EACH if (t->on[l]) {
			struct shaded *v = &to[first + (uint32_t)l];
			if (!draws) { v->c.x = f32(t->out[0][l]); v->c.y = f32(t->out[1][l]); v->c.z = f32(t->out[2][l]); v->c.w = f32(t->out[3][l]); continue; }
			v->c.sx = corner_at(v->c.x, v->c.w, half[0], (float)(int32_t)t->out[0][l]) + middle[0]; v->c.sy = corner_at(v->c.y, v->c.w, half[1], (float)(int32_t)t->out[1][l]) + middle[1]; v->c.sz = f32(t->out[2][l]);
			v->size = r.point_size_in_shaded_vertex_data ? f32(t->out[4][l]) : 1;
			for (uint32_t k = 0; k < r.number_of_varyings_in_fragment_shader; k++) s_values[v->values + k] = f32(t->out[4 + r.point_size_in_shaded_vertex_data + k][l]);
		}
	}
	return true;
}

static struct triangle *next_triangle(void)
{
	if (s_triangle_count == s_triangle_room) { s_triangle_room = MOST(1024u, 2 * s_triangle_room); s_triangles = realloc(s_triangles, sizeof(*s_triangles) * s_triangle_room); }
	return &s_triangles[s_triangle_count++];
}
/* A point is a square around its place, two triangles that no facing leaves out. The function's first two numbers are the place in it, from the left and from below */
static void add_point(uint32_t number, uint32_t varyings, bool placed, const struct shaded *v)
{
	if (!isfinite(v->c.x + v->c.y + v->c.z + v->c.w) || v->c.w <= 0 || !(v->size > 0)) return; /* (with its middle outside of the picture it is drawn, as Apple's GPUs do; what a V3D does, tools/visit asks) */
	static const float corners[2][3][2] = { { { 0, 0 }, { 1, 0 }, { 1, 1 } }, { { 0, 0 }, { 1, 1 }, { 0, 1 } } };
	const uint32_t implicit = placed ? 2 : 0, all = varyings + implicit;
	for (int half = 0; half < 2; half++) {
		const uint32_t values = values_for(4 * all);
		struct triangle *t = next_triangle();
		*t = (struct triangle){ .values = values, .state = s_state_count - 1, .number = number, .implicit = implicit, .forward = true };
		for (int q = 0; q < 4; q++) {
			const float *c = corners[half][q % 3];
			if (q < 3) { t->c[q] = v->c; t->c[q].sx += (c[0] - .5f) * 64 * v->size; t->c[q].sy += (c[1] - .5f) * 64 * v->size; }
			if (placed) { s_values[values + (uint32_t)q * all] = c[0]; s_values[values + (uint32_t)q * all + 1] = 1 - c[1]; }
			for (uint32_t k = 0; k < varyings; k++) s_values[values + (uint32_t)q * all + implicit + k] = s_values[v->values + k];
		}
	}
}
/* What is a part of the way from one vertex to another, before the division by w */
static struct shaded between(const struct state *s, const struct shaded *a, const struct shaded *b, float f, uint32_t varyings)
{
	struct shaded m = { .size = 1 };
	m.c.x = a->c.x + f * (b->c.x - a->c.x); m.c.y = a->c.y + f * (b->c.y - a->c.y); m.c.z = a->c.z + f * (b->c.z - a->c.z); m.c.w = a->c.w + f * (b->c.w - a->c.w);
	const float half[2] = { s->scale.viewport_half_width_in_1_64th_of_pixel, s->scale.viewport_half_height_in_1_64th_of_pixel };
	m.c.sx = corner_at(m.c.x, m.c.w, half[0], roundf(m.c.x / m.c.w * half[0])) + 64 * (s->offset.fine_x + 64 * (float)s->offset.coarse_x);
	m.c.sy = corner_at(m.c.y, m.c.w, half[1], roundf(m.c.y / m.c.w * half[1])) + 64 * (s->offset.fine_y + 64 * (float)s->offset.coarse_y);
	m.c.sz = m.c.z / m.c.w * s->depth.viewport_z_scale_zc_to_zs + s->depth.viewport_z_offset_zc_to_zs;
	m.values = values_for(varyings);
	for (uint32_t q = 0; q < varyings; q++) s_values[m.values + q] = s_values[a->values + q] + f * (s_values[b->values + q] - s_values[a->values + q]);
	return m;
}
/* The near plane, if the draw cuts there: at a depth of 0, or as OpenGL has it at -w (Mesa's v3dvx_pipeline.c, negative_one_to_one). And how far before it a corner is */
static bool cuts(const struct state *s) { return s->bits.z_clipping_mode == V3D_Z_CLIP_MODE_ZERO_TO_ONE || s->bits.z_clipping_mode == V3D_Z_CLIP_MODE_MIN_ONE_TO_ONE; }
static float beyond_near(const struct state *s, const struct corner *c) { return s->bits.z_clipping_mode == V3D_Z_CLIP_MODE_MIN_ONE_TO_ONE ? c->z + c->w : c->z; }
/* A line, or a side of a triangle that is drawn so: `flat` is the vertex whose numbers count for what does not change along it */
static void add_line(const struct state *s, uint32_t number, uint32_t varyings, const struct shaded *a, const struct shaded *b, const struct shaded *flat, bool forward)
{
	const bool plane = cuts(s); float from = 0, to = 1;
	if (!isfinite(a->c.x + a->c.y + a->c.z + a->c.w) || !isfinite(b->c.x + b->c.y + b->c.z + b->c.w)) return;
	for (int p = 0; p < 1 + plane; p++) {
		const float da = p == 0 ? a->c.w - 1e-6f : beyond_near(s, &a->c), db = p == 0 ? b->c.w - 1e-6f : beyond_near(s, &b->c);
		if (da < 0 && db < 0) return;
		if (da < 0) from = MOST(from, da / (da - db)); else if (db < 0) to = LEAST(to, da / (da - db));
	}
	if (from >= to) return;
	const struct shaded first = from > 0 ? between(s, a, b, from, varyings) : *a, last = to < 1 ? between(s, a, b, to, varyings) : *b;
	if (first.c.sx == last.c.sx && first.c.sy == last.c.sy) return; /* no diamond is left by one of no length */
	const uint32_t values = values_for(4 * varyings);
	struct triangle *t = next_triangle();
	*t = (struct triangle){ .c = { first.c, last.c, first.c }, .values = values, .state = s_state_count - 1, .number = number, .forward = forward, .line = true };
	const uint32_t of[4] = { first.values, last.values, first.values, flat->values };
	for (uint32_t q = 0; q < 4; q++) memcpy(&s_values[values + q * varyings], &s_values[of[q]], 4 * varyings);
}
static void add_triangle(const struct state *s, uint32_t number, uint32_t varyings, const struct shaded v[3], bool swaps)
{
	/* what is before the eye alone: against w, and against the near plane if the depth is not clamped */
	struct shaded cut[5]; unsigned count = 0;
	float nearest[3]; bool all = true;
	const bool plane = cuts(s);
	for (int k = 0; k < 3; k++) { nearest[k] = LEAST(v[k].c.w - 1e-6f, plane ? beyond_near(s, &v[k].c) : INFINITY); all &= nearest[k] >= 0; if (!isfinite(v[k].c.x + v[k].c.y + v[k].c.z + v[k].c.w)) return; }
	if (all) { memcpy(cut, v, 3 * sizeof(*v)); count = 3; }
	else {
		/* one plane after the other */
		struct shaded in[5]; memcpy(in, v, 3 * sizeof(*v)); unsigned n = 3;
		for (int p = 0; p < 1 + plane; p++) {
			count = 0;
			for (unsigned k = 0; k < n; k++) {
				const struct shaded *a = &in[k], *b = &in[(k + 1) % n];
				const float da = p == 0 ? a->c.w - 1e-6f : beyond_near(s, &a->c), db = p == 0 ? b->c.w - 1e-6f : beyond_near(s, &b->c);
				if (da >= 0) cut[count++] = *a;
				if ((da >= 0) == (db >= 0) || count == 5) continue;
				cut[count++] = between(s, a, b, da / (da - db), varyings);
			}
			memcpy(in, cut, sizeof(in)); n = count;
		}
	}
	for (unsigned k = 2; k < count; k++) {
		const struct shaded *c[3] = { &cut[0], &cut[k - 1], &cut[k] };
		const double area = ((double)c[1]->c.sx - c[0]->c.sx) * ((double)c[2]->c.sy - c[0]->c.sy) - ((double)c[1]->c.sy - c[0]->c.sy) * ((double)c[2]->c.sx - c[0]->c.sx);
		if (area == 0 || !isfinite(area)) continue;
		const bool forward = ((area < 0) != swaps) == s->bits.clockwise_primitives;
		if (!(forward ? s->bits.enable_forward_facing_primitive : s->bits.enable_reverse_facing_primitive)) continue;
		if (s->bits.direct3d_wireframe_triangles_mode) {
			/* its sides as lines, each once; not those where it was cut off (Vulkan's polygon mode of lines, for which Mesa sets this bit: v3dvx_pipeline.c) */
			for (int q = 0; q < 3; q++) add_line(s, number, varyings, &v[q], &v[(q + 1) % 3], &v[s->bits.direct3d_provoking_vertex ? 0 : 2], forward);
			return;
		}
		struct triangle *t = next_triangle();
		/* the numbers of the corners behind each other, and of the first corner of the primitive as a fourth */
		t->values = values_for(4 * varyings); t->state = s_state_count - 1; t->number = number; t->forward = forward; t->line = false; t->implicit = 0;
		for (int q = 0; q < 3; q++) { const struct shaded *o = c[area < 0 && q != 0 ? 3 - q : q]; t->c[q] = o->c; memcpy(&s_values[t->values + (uint32_t)q * varyings], &s_values[o->values], 4 * varyings); }
		memcpy(&s_values[t->values + 3 * varyings], &s_values[v[s->bits.direct3d_provoking_vertex ? 0 : 2].values], 4 * varyings);
	}
}

/* One draw: its vertices in order (after the base was added), restarts as UINT32_MAX */
static bool draw(const struct state *now, uint32_t mode, const uint32_t *order, uint32_t count, uint32_t instances, uint32_t base_instance)
{
	if (count == 0 || instances == 0) return true;
	const bool lines = mode >= 1 && mode <= 3, sides = mode >= 4 && now->bits.direct3d_wireframe_triangles_mode;
	if (mode > 6) UNKNOWN("a draw of the kind %u", mode);
	if ((lines || sides) && now->bits.enable_depth_offset) UNKNOWN("lines with a depth offset");
	if (sides && now->bits.direct3d_point_fill_mode) UNKNOWN("the corners of triangles");
	if (now->bits.rasterizer_oversample_mode > 1) UNKNOWN("a draw with samples of the kind %u", now->bits.rasterizer_oversample_mode);
	struct V3D71_GL_SHADER_STATE_RECORD r; record_of(now->record, &r);
	if (lines && !r.disable_implicit_point_line_varyings) UNKNOWN("the place across a line");
	if (r.insert_primitive_id_as_first_varying_to_fragment_shader && mode == 0 && !r.disable_implicit_point_line_varyings) UNKNOWN("a primitive's number and the place in a point");
	if (r.number_of_varyings_in_fragment_shader + r.insert_primitive_id_as_first_varying_to_fragment_shader > 64) UNKNOWN("more than 64 numbers for a fragment");
	const uint32_t varyings = r.number_of_varyings_in_fragment_shader;
	s_states = realloc(s_states, sizeof(*s_states) * ++s_state_count); s_states[s_state_count - 1] = *now;
	s_paints = realloc(s_paints, sizeof(*s_paints) * s_state_count); s_paints[s_state_count - 1] = (struct paint){ .last = UINT32_MAX };
	/* what is left over of a list has no primitive, and its vertices are not shaded: the vertex function of the scene storeindexed counts them (58 indices of triangles), and is
	 * right on a V3D */
	bool anew = false; for (uint32_t k = 0; k < count; k++) anew |= order[k] == UINT32_MAX;
	if (!anew && (mode == 1 || mode == 4)) count -= count % (mode == 1 ? 2 : 3);
	if (count == 0) return true;
	/* each vertex once */
	uint32_t low = UINT32_MAX, high = 0;
	for (uint32_t k = 0; k < count; k++) if (order[k] != UINT32_MAX) { low = LEAST(low, order[k]); high = MOST(high, order[k]); }
	if (low > high) return true;
	if (high - low > 1u << 26) UNKNOWN("indices that are %u apart", high - low);
	uint32_t *slot = calloc(high - low + 1ul, 4), *once = malloc(4ul * count), different = 0;
	for (uint32_t k = 0; k < count; k++) if (order[k] != UINT32_MAX && slot[order[k] - low] == 0) { once[different] = order[k]; slot[order[k] - low] = ++different; }
	s_paints[s_state_count - 1].vertices = different * instances;
	struct shaded *shades = malloc(sizeof(*shades) * different);
	bool good = true;
	for (uint32_t n = 0; n < instances && good; n++) {
		const uint32_t first = values_for(different * varyings);
		for (uint32_t k = 0; k < different; k++) shades[k].values = first + k * varyings;
		good = shade(now, once, different, n, base_instance, shades);
		uint32_t start = 0, number = 0;
		for (uint32_t k = 0; k < count && good; k++) {
			if (order[k] == UINT32_MAX) { start = k + 1; continue; }
			const uint32_t place = k - start;
			if (mode == 0) { add_point(number++, varyings, !r.disable_implicit_point_line_varyings, &shades[slot[order[k] - low] - 1]); continue; }
			if (lines) {
				if (place < 1 || (mode == 1 && place % 2 != 1)) continue;
				const struct shaded *a = &shades[slot[order[k - 1] - low] - 1], *b = &shades[slot[order[k] - low] - 1];
				add_line(&s_states[s_state_count - 1], number++, varyings, a, b, now->bits.direct3d_provoking_vertex ? a : b, true);
				if (mode == 2 && (k + 1 == count || order[k + 1] == UINT32_MAX)) { /* a loop, back to where it began */
					a = b; b = &shades[slot[order[start] - low] - 1]; add_line(&s_states[s_state_count - 1], number++, varyings, a, b, now->bits.direct3d_provoking_vertex ? a : b, true);
				}
				continue;
			}
			if (place < 2 || (mode == 4 && place % 3 != 2)) continue;
			const uint32_t corners[3] = { mode == 6 ? start : k - 2, k - 1, k };
			struct shaded v[3]; for (int q = 0; q < 3; q++) v[q] = shades[slot[order[corners[q]] - low] - 1];
			add_triangle(&s_states[s_state_count - 1], number++, varyings, v, mode == 5 && place % 2 == 1);
		}
	}
	free(slot); free(once); free(shades);
	return good;
}

static uint64_t flags_with(uint64_t now, uint32_t offset, uint32_t bits, uint32_t lower, uint32_t higher)
{
	const uint32_t low = 24 * offset; const uint64_t below = low >= 64 ? ~0ull : (1ull << low) - 1, own = low >= 64 ? 0 : 0xffffffull << low, above = ~(below | own);
	if (lower == 1) now &= ~below; else if (lower == 2) now |= below;
	if (higher == 1) now &= ~above; else if (higher == 2) now |= above;
	return (now & ~own) | (low >= 64 ? 0 : (uint64_t)bits << low);
}

/* The frame that the binner is told of: width, height, the tiles. Its lists of the tiles are in rows of that, so the renderer has to be told of the same; and where the clip window goes on past it
 * the binner would put triangles into tiles that there are not (Mesa's v3dx_emit.c: "that controls where the binner tries to put things") */
static uint32_t s_frame[4];

/* The binner's list: every draw's triangles into s_triangles, in their order */
static bool sort(uint32_t from, uint32_t end)
{
	memset(s_frame, 0, sizeof(s_frame));
	struct state now = { .samples = 15, .width = 1 };
	for (uint32_t a = from, n = 0; a != end; n++) {
		const uint8_t *cl = at(a, 24);
		if (strayed || n > 1u << 22) UNKNOWN("the binner's list has no command at %x", a);
#define CASE(name) case V3D71_##name##_opcode: { struct V3D71_##name p; V3D71_##name##_unpack(cl, &p); a += V3D71_##name##_length;
#define END } break;
#define SKIP(name) case V3D71_##name##_opcode: a += V3D71_##name##_length; break;
		switch (cl[0]) {
		SKIP(NOP) SKIP(FLUSH) SKIP(NUMBER_OF_LAYERS) SKIP(FLUSH_VCD_CACHE) SKIP(START_TILE_BINNING) SKIP(VCM_CACHE_SIZE) SKIP(POINT_SIZE)
		SKIP(TRANSFORM_FEEDBACK_SPECS)
		CASE(BRANCH) a = p.address; END
		CASE(OCCLUSION_QUERY_COUNTER) now.counter = p.address; END
		CASE(CFG_BITS) now.bits = p; END
		CASE(TILE_BINNING_MODE_CFG) s_frame[0] = p.width_in_pixels; s_frame[1] = p.height_in_pixels; s_frame[2] = 8u << p.log2_tile_width; s_frame[3] = 8u << p.log2_tile_height; END
		CASE(CLIP_WINDOW) now.window = p;
			if (p.clip_window_left_pixel_coordinate + p.clip_window_width_in_pixels > s_frame[0] || p.clip_window_bottom_pixel_coordinate + p.clip_window_height_in_pixels > s_frame[1])
				UNKNOWN("a clip window that ends at %u, %u in a frame of %u x %u", p.clip_window_left_pixel_coordinate + p.clip_window_width_in_pixels, p.clip_window_bottom_pixel_coordinate + p.clip_window_height_in_pixels, s_frame[0], s_frame[1]); END
		CASE(DEPTH_BOUNDS_TEST_LIMITS) now.between[0] = p.lower_test_limit; now.between[1] = p.upper_test_limit; END
		CASE(VIEWPORT_OFFSET) now.offset = p; END
		CASE(CLIPPER_XY_SCALING) now.scale = p; END
		CASE(CLIPPER_Z_SCALE_AND_OFFSET) now.depth = p; END
		CASE(CLIPPER_Z_SCALE_AND_OFFSET_NO_GUARDBAND) now.depth.viewport_z_scale_zc_to_zs = p.viewport_z_scale_zc_to_zs; now.depth.viewport_z_offset_zc_to_zs = p.viewport_z_offset_zc_to_zs; END
		CASE(CLIPPER_Z_MIN_MAX_CLIPPING_PLANES) now.planes = p; END
		CASE(BLEND_ENABLES) now.blends = p.mask; END
		CASE(BLEND_CFG) for (int k = 0; k < 8; k++) if (p.render_target_mask >> k & 1) now.blend[k] = p; END
		CASE(BLEND_CONSTANT_COLOR) now.constant = p; END
		CASE(COLOR_WRITE_MASKS) now.unwritten = p.mask; END
		CASE(STENCIL_CFG) if (p.front_config) now.stencil[0] = p; if (p.back_config) now.stencil[1] = p; END
		CASE(DEPTH_OFFSET) now.slope = p; END
		CASE(LINE_WIDTH) now.width = p.line_width; END
		CASE(SAMPLE_STATE) if (p.coverage != 1) UNKNOWN("a draw that covers %g of each pixel", (double)p.coverage); now.samples = p.mask & 15; END /* (Mesa's v3dx_emit.c: a coverage is a mask too) */
		CASE(GL_SHADER_STATE) now.record = p.address; now.attributes = p.number_of_attribute_arrays; END
		CASE(INDEX_BUFFER_SETUP) now.indices = p.address; now.index_bytes = p.size; END
		CASE(BASE_VERTEX_BASE_INSTANCE) now.base = p; END
		CASE(FLAT_SHADE_FLAGS) now.flat = flags_with(now.flat, p.varying_offset_v0, p.flat_shade_flags_for_varyings_v024, p.action_for_flat_shade_flags_of_lower_numbered_varyings, p.action_for_flat_shade_flags_of_higher_numbered_varyings); END
		CASE(NON_PERSPECTIVE_FLAGS) now.linear = flags_with(now.linear, p.varying_offset_v0, p.non_perspective_flags_for_varyings_v024, p.action_for_non_perspective_flags_of_lower_numbered_varyings, p.action_for_non_perspective_flags_of_higher_numbered_varyings); END
		CASE(CENTROID_FLAGS) now.centroid = flags_with(now.centroid, p.varying_offset_v0, p.centroid_flags_for_varyings_v024, p.action_for_centroid_flags_of_lower_numbered_varyings, p.action_for_centroid_flags_of_higher_numbered_varyings); END
		case V3D71_ZERO_ALL_CENTROID_FLAGS_opcode: now.centroid = 0; a += V3D71_ZERO_ALL_CENTROID_FLAGS_length; break;
		case V3D71_ZERO_ALL_FLAT_SHADE_FLAGS_opcode: now.flat = 0; a += V3D71_ZERO_ALL_FLAT_SHADE_FLAGS_length; break;
		case V3D71_ZERO_ALL_NON_PERSPECTIVE_FLAGS_opcode: now.linear = 0; a += V3D71_ZERO_ALL_NON_PERSPECTIVE_FLAGS_length; break;
		case V3D71_VERTEX_ARRAY_PRIMS_opcode: case V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_opcode: case V3D71_INDEXED_PRIM_LIST_opcode: case V3D71_INDEXED_INSTANCED_PRIM_LIST_opcode:
		case V3D71_INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS_opcode: case V3D71_INDIRECT_INDEXED_INSTANCED_PRIM_LIST_opcode: {
			uint32_t mode, count, instances = 1, first = 0, each = 0, base = now.base.base_vertex, base_instance = now.base.base_instance, draws = 1, table = 0, apart = 0; bool restarts = false;
			if (cl[0] == V3D71_VERTEX_ARRAY_PRIMS_opcode) { struct V3D71_VERTEX_ARRAY_PRIMS p; V3D71_VERTEX_ARRAY_PRIMS_unpack(cl, &p); mode = p.mode; count = p.length; first = p.index_of_first_vertex; a += V3D71_VERTEX_ARRAY_PRIMS_length; }
			else if (cl[0] == V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_opcode) { struct V3D71_VERTEX_ARRAY_INSTANCED_PRIMS p; V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_unpack(cl, &p); mode = p.mode; count = p.instance_length; instances = p.number_of_instances; first = p.index_of_first_vertex; a += V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_length; }
			else if (cl[0] == V3D71_INDEXED_PRIM_LIST_opcode) { struct V3D71_INDEXED_PRIM_LIST p; V3D71_INDEXED_PRIM_LIST_unpack(cl, &p); mode = p.mode; count = p.length; first = p.index_offset; each = 1u << p.index_type; restarts = p.enable_primitive_restarts; a += V3D71_INDEXED_PRIM_LIST_length; }
			else if (cl[0] == V3D71_INDEXED_INSTANCED_PRIM_LIST_opcode) { struct V3D71_INDEXED_INSTANCED_PRIM_LIST p; V3D71_INDEXED_INSTANCED_PRIM_LIST_unpack(cl, &p); mode = p.mode; count = p.instance_length; instances = p.number_of_instances; first = p.index_offset; each = 1u << p.index_type; restarts = p.enable_primitive_restarts; a += V3D71_INDEXED_INSTANCED_PRIM_LIST_length; }
			else if (cl[0] == V3D71_INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS_opcode) { struct V3D71_INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS p; V3D71_INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS_unpack(cl, &p); mode = p.mode; draws = p.number_of_draw_indirect_array_records; table = p.address; apart = 4 * p.stride_in_multiples_of_4_bytes; a += V3D71_INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS_length; }
			else { struct V3D71_INDIRECT_INDEXED_INSTANCED_PRIM_LIST p; V3D71_INDIRECT_INDEXED_INSTANCED_PRIM_LIST_unpack(cl, &p); mode = p.mode; draws = p.number_of_draw_indirect_indexed_records; table = p.address; apart = 4 * p.stride_in_multiples_of_4_bytes; each = 1u << p.index_type; restarts = p.enable_primitive_restarts; a += V3D71_INDIRECT_INDEXED_INSTANCED_PRIM_LIST_length; }
			for (uint32_t d = 0; d < draws; d++) {
				if (table != 0) {
					uint32_t w[5]; memcpy(w, at(table + d * apart, 20), each != 0 ? 20 : 16);
					count = w[0]; instances = w[1]; first = each != 0 ? w[2] * each : w[2]; if (each != 0) base = w[3]; base_instance = w[each != 0 ? 4 : 3];
				}
				if (count > 1u << 24) UNKNOWN("a draw of %u vertices", count);
				uint32_t *order = malloc(4ul * count + 4);
				if (each != 0 && first + (uint64_t)count * each > now.index_bytes) { free(order); UNKNOWN("indices behind the end of their buffer"); }
				for (uint32_t k = 0; k < count; k++) {
					uint32_t v = 0; if (each == 0) v = first + k; else memcpy(&v, at(now.indices + first + k * each, each), each);
					order[k] = each == 0 ? v : restarts && v == (each == 4 ? UINT32_MAX : (1u << 8 * each) - 1) ? UINT32_MAX : v + base;
				}
				const bool good = draw(&now, mode & 15, order, count, instances, base_instance);
				free(order);
				if (!good) return false;
			}
			memset(&now.base, 0, sizeof(now.base)); /* for the next draw alone, as Mesa has it (v3dx_draw.c) */
		} break;
		default: UNKNOWN("the binner's list has the command %u at %x, which is not written", cl[0], a);
		}
	}
	return true;
}

/* ---- tiles */
enum { SIDE = 64 };
static struct { uint32_t colour[8][SIDE * SIDE][4][4]; float depth[SIDE * SIDE][4]; uint8_t stencil[SIDE * SIDE][4]; } s_tile; /* (for each of a pixel's four samples; in a pass of one, the first) */
static struct { uint32_t samples, width, height, tile[2], targets, held[8], depth_type; uint32_t clear[8][4]; float z; uint8_t s; } s_pass;

static float kept_depth(float z)
{
	const double most = s_pass.depth_type == V3D_INTERNAL_TYPE_DEPTH_16 ? 65535 : 16777215;
	return s_pass.depth_type == V3D_INTERNAL_TYPE_DEPTH_32F ? z : (float)(floor((z > 0 ? LEAST(z, 1) : 0) * most + 0.5) / most);
}

/* A colour as the tile keeps it */
static void kept(uint32_t held, uint32_t c[4])
{
	for (int k = 0; k < 4; k++) {
		const float v = f32(c[k]);
		if (held == V3D_RENDER_TARGET_TYPE_CLAMP_8) c[k] = u32((float)steps(v, 255) / 255);
		else if (held == V3D_RENDER_TARGET_TYPE_CLAMP_16F) c[k] = u32(half_of(to_half(v)));
		else if (held == V3D_RENDER_TARGET_TYPE_CLAMP_16F_CLAMP_NORM) c[k] = u32(half_of(to_half(v > 0 ? LEAST(v, 1) : 0)));
		else if (held == 20 || held == 21) c[k] = LEAST(c[k], held == 20 ? 255u : 65535u);
		else if (held == 16 || held == 17) { const int32_t most = held == 16 ? 127 : 32767; c[k] = (uint32_t)MOST(LEAST((int32_t)c[k], most), -most - 1); }
		else if (held == 1) c[k] = (uint32_t)(int32_t)(int16_t)c[k];
	}
}

static float factor(enum V3D71_Blend_Factor f, int k, const float s[4], const float d[4], const float c[4])
{
	switch (f) {
	case V3D_BLEND_FACTOR_ZERO: return 0;
	case V3D_BLEND_FACTOR_ONE: return 1;
	case V3D_BLEND_FACTOR_SRC_COLOR: return s[k];
	case V3D_BLEND_FACTOR_INV_SRC_COLOR: return 1 - s[k];
	case V3D_BLEND_FACTOR_DST_COLOR: return d[k];
	case V3D_BLEND_FACTOR_INV_DST_COLOR: return 1 - d[k];
	case V3D_BLEND_FACTOR_SRC_ALPHA: return s[3];
	case V3D_BLEND_FACTOR_INV_SRC_ALPHA: return 1 - s[3];
	case V3D_BLEND_FACTOR_DST_ALPHA: return d[3];
	case V3D_BLEND_FACTOR_INV_DST_ALPHA: return 1 - d[3];
	case V3D_BLEND_FACTOR_CONST_COLOR: return c[k];
	case V3D_BLEND_FACTOR_INV_CONST_COLOR: return 1 - c[k];
	case V3D_BLEND_FACTOR_CONST_ALPHA: return c[3];
	case V3D_BLEND_FACTOR_INV_CONST_ALPHA: return 1 - c[3];
	case V3D_BLEND_FACTOR_SRC_ALPHA_SATURATE: return k == 3 ? 1 : LEAST(s[3], 1 - d[3]);
	}
	return 0;
}
static float mixed(enum V3D71_Blend_Mode how, float s, float d, float fs, float fd)
{
	return how == V3D_BLEND_MODE_ADD ? s * fs + d * fd : how == V3D_BLEND_MODE_SUB ? s * fs - d * fd : how == V3D_BLEND_MODE_RSUB ? d * fd - s * fs : how == V3D_BLEND_MODE_MIN ? fminf(s, d) : fmaxf(s, d);
}

static uint8_t stencil_of(enum V3D71_Stencil_Op op, uint8_t now, const struct V3D71_STENCIL_CFG *c)
{
	uint8_t v = now;
	switch (op) {
	case V3D_STENCIL_OP_ZERO: v = 0; break;
	case V3D_STENCIL_OP_KEEP: return now;
	case V3D_STENCIL_OP_REPLACE: v = (uint8_t)c->stencil_ref_value; break;
	case V3D_STENCIL_OP_INCR: v = now == 255 ? now : now + 1; break;
	case V3D_STENCIL_OP_DECR: v = now == 0 ? now : now - 1; break;
	case V3D_STENCIL_OP_INVERT: v = (uint8_t)~now; break;
	case V3D_STENCIL_OP_INCWRAP: v = now + 1; break;
	case V3D_STENCIL_OP_DECWRAP: v = now - 1; break;
	}
	return (uint8_t)((now & ~c->stencil_write_mask) | (v & c->stencil_write_mask));
}
/* Whether a pixel passes; `changes`: and what the tests leave there */
static bool passes(const struct state *s, const struct triangle *t, uint32_t spot, uint32_t sample, float z, bool changes)
{
	float *depth = &s_tile.depth[spot][sample]; uint8_t *stencil = &s_tile.stencil[spot][sample];
	if (s->bits.depth_bounds_test_enable && !(*depth >= s->between[0] && *depth <= s->between[1])) return false;
	const struct V3D71_STENCIL_CFG *c = &s->stencil[!t->forward]; const uint8_t was = *stencil;
	const bool by_stencil = !s->bits.stencil_enable || holds_for(c->stencil_test_function, (float)(c->stencil_ref_value & c->stencil_test_mask), (float)(was & c->stencil_test_mask));
	const bool by_depth = holds_for(s->bits.depth_test_function, z, *depth);
	if (changes && s->bits.stencil_enable) *stencil = stencil_of(!by_stencil ? c->stencil_test_fail_op : !by_depth ? c->depth_test_fail_op : c->stencil_pass_op, was, c);
	if (changes && by_stencil && by_depth && s->bits.z_updates_enable) *depth = z;
	return by_stencil && by_depth;
}

/* Where in a pixel, in 64ths, a number of [[centroid_perspective]] is taken if these of the four samples are covered: ntq_get_barycentric_centroid() of Mesa's nir_to_vir.c, which has it from the chip's */
static const int *centroid_of(uint32_t covered)
{
	static const int middle[2] = { 32, 32 };
	return covered == 0 || (covered & 9) == 9 || (covered & 6) == 6 ? middle : s_places[covered & 1 ? 0 : covered & 4 ? 2 : covered & 2 ? 1 : 3];
}

static void counted(const struct state *s, uint32_t samples)
{
	if (s->counter == 0) return;
	const uint32_t c = word(s->counter) + samples; memcpy(at(s->counter, 4), &c, 4);
}

/* Up to four squares of four pixels of one triangle: `x`, `y` in the picture, and which samples of each pixel are covered, four bits for each (in a pass of one sample all or none).
 * `own`: the program runs for that sample alone, counted from 1 (what the shader record calls sample rate shading); 0: for all samples of a pixel at once */
static bool shade_squares(const struct triangle *t, const struct state *s, const struct V3D71_GL_SHADER_STATE_RECORD *r, const double side[3][3], double area, const uint32_t squares[4][3], unsigned count,
	uint32_t left, uint32_t top, int own)
{
	static struct batch batch; struct batch *b = &batch; fresh(b);
	s_record = s->record;
	b->paints = true; b->facing = t->forward ? 1 : 2;
	b->many = s_pass.samples == 4; b->own = own;
	const uint32_t first_own = t->implicit, varyings = r->number_of_varyings_in_fragment_shader + first_own;
	const float *values = &s_values[t->values]; uint32_t spot[LANES] = { 0 }; float z[LANES][4]; uint32_t in[LANES] = { 0 }; bool any = false;
	/* The tests come before the program, and what they leave in depth and stencil is there whatever the program then gives up: "Z buffer writes are implicit using the Z values produced from FEP" unless
	 * the program writes them itself (emit_frag_end() of Mesa's nir_to_vir.c, which so does functions with early tests) */
	const bool first = !r->turn_off_early_z_test && !r->fragment_shader_does_z_writes; uint32_t passed[LANES] = { 0 };
	const bool apart = b->many && s->bits.rasterizer_oversample_mode != 0; /* (0 in a pass of four: all its samples are where the pixel's middle is) */
	EACH {
		const unsigned q = (unsigned)l / 4; if (q >= count) continue;
		b->px[l] = (int32_t)squares[q][0] + (l & 1); b->py[l] = (int32_t)squares[q][1] + (l >> 1 & 1);
		in[l] = squares[q][2] >> 4 * (l & 3) & 15; if (own != 0) in[l] &= 1u << (own - 1);
		double steep = 0;
		if (s->bits.enable_depth_offset) {
			double d[2] = { 0, 0 }; for (int k = 0; k < 3; k++) for (int n = 0; n < 2; n++) d[n] += 64 * side[k][n] / area * t->c[k].sz;
			steep = MOST(fabs(d[0]), fabs(d[1]));
		}
		/* the numbers at a place of the pixel: how much each corner counts, over its w and not, and w itself */
		struct at { double e[3], over[3]; float w; } at_[3]; const int half[2] = { 32, 32 }, *centroid = apart ? centroid_of(in[l]) : half;
		/* where the numbers are taken from the corners: 0: the pixel's middle, or the sample that the program runs for; 1: the centroid */
		const int *const where[2] = { own != 0 && apart ? s_places[own - 1] : half, own != 0 && apart ? s_places[own - 1] : centroid };
#define TAKE(to, place) do { double sum = 0; \
			for (int k = 0; k < 3; k++) { (to).e[k] = (side[k][0] * (64.0 * b->px[l] + (place)[0]) + side[k][1] * (64.0 * b->py[l] + (place)[1]) + side[k][2]) / area; (to).over[k] = (to).e[k] / t->c[k].w; sum += (to).over[k]; } \
			(to).w = (float)(1 / sum); } while (0)
		TAKE(at_[0], where[0]); if (where[1] == where[0]) at_[1] = at_[0]; else TAKE(at_[1], where[1]);
		spot[l] = (uint32_t)(b->py[l] - (int32_t)top) * SIDE + (uint32_t)(b->px[l] - (int32_t)left);
		/* each sample's own depth, at its own place, as sampledepth4 of tools/scenes.m is right on a V3D 7.1.10; the last one is what the program is told */
		float told = 0; uint32_t may = 0;
		for (uint32_t n = 0; n <= s_pass.samples; n++) {
			if (n < s_pass.samples && !(in[l] >> n & 1)) { z[l][n] = 0; continue; }
			const struct at *p = &at_[0];
			if (n < s_pass.samples && apart) { TAKE(at_[2], s_places[n]); p = &at_[2]; }
			float d = t->c[0].sz == t->c[1].sz && t->c[0].sz == t->c[2].sz ? t->c[0].sz : (float)(p->e[0] * t->c[0].sz + p->e[1] * t->c[1].sz + p->e[2] * t->c[2].sz);
			if (s->bits.enable_depth_offset) {
				const float unit = s_pass.depth_type == V3D_INTERNAL_TYPE_DEPTH_32F ? ldexpf(1, ilogbf(fmaxf(fmaxf(t->c[0].sz, t->c[1].sz), t->c[2].sz)) - 23) : 1 / 16777215.0f;
				/* (of the slope the chip takes 5 digits, the first and four behind it, and leaves out the rest: V3D 7.1.10 in SceneKit's shadow) */
				const double digit = steep > 0 ? ldexp(1, ilogb(steep) - 4) : 1;
				float by = (float)(floor(steep / digit) * digit) * s->slope.depth_offset_factor + unit * s->slope.depth_offset_units;
				if (s->slope.limit != 0) by = s->slope.limit > 0 ? LEAST(by, s->slope.limit) : MOST(by, s->slope.limit);
				d += by;
			}
			/* beyond the depths of the viewport */
			const float c = s->depth.viewport_z_offset_zc_to_zs + s->depth.viewport_z_scale_zc_to_zs, a = s->depth.viewport_z_offset_zc_to_zs - (s->bits.z_clipping_mode == V3D_Z_CLIP_MODE_MIN_ONE_TO_ONE ? s->depth.viewport_z_scale_zc_to_zs : 0);
			if (n < s_pass.samples && cuts(s) && (d < LEAST(a, c) - 1e-6f || d > MOST(a, c) + 1e-6f)) in[l] &= ~(1u << n);
			if (s->bits.z_clamp_mode) d = fminf(fmaxf(d, s->planes.minimum_zw), s->planes.maximum_zw);
			d = kept_depth(d);
			if (n == s_pass.samples) told = d; else { z[l][n] = d; if ((in[l] >> n & 1) && (!first || passes(s, t, spot[l], n, d, true))) may |= 1u << n; }
		}
		/* a pixel of which no sample passes needs no program; of one with some the program is told all that are covered */
		passed[l] = may; if (first && may == 0) in[l] = 0;
		/* Early tests count their samples too, whatever the program gives up later: Vulkan wants it so of functions with early tests (dEQP-VK.fragment_operations.early_fragment.sample_count_*,
		 * which is not among what fails on a Pi 5: broadcom-rpi5-fails.txt of Mesa), and this Mac's GPU does it. No picture of ours from a V3D shows it */
		if (first) counted(s, (uint32_t)__builtin_popcount(may));
		if (s_pass.samples == 1) in[l] = in[l] & 1 ? 15 : 0;
		b->on[l] = in[l] != 0; b->bare[l] = ~in[l] & 15; any |= in[l] != 0;
		b->rf[3][l] = u32(at_[0].w); b->rf[1][l] = u32(at_[1].w); b->rf[2][l] = u32(told);
		for (uint32_t k = 0; k < varyings; k++) {
			const float v[3] = { values[k], values[varyings + k], values[2 * varyings + k] }, whole = values[3 * varyings + k];
			const uint32_t nth = k - first_own; const bool of_function = k >= first_own;
			if (of_function && s->flat >> nth & 1) { b->vary[k][0][l] = 0; b->vary[k][1][l] = u32(whole); continue; }
			const struct at *p = &at_[of_function && s->centroid >> nth & 1];
			/* from the first corner's number on, as the sum is nearer then */
			double part = 0; for (int n = 1; n < 3; n++) part += (of_function && s->linear >> nth & 1 ? p->e[n] : p->over[n]) * ((double)v[n] - v[0]);
			b->vary[k][0][l] = u32((float)part); b->vary[k][1][l] = u32(v[0]);
		}
#undef TAKE
	}
	/* The primitive's number in its draw, or in an instance of it, comes before all others: a whole number, which the program takes as what it is after "times w and the rest added" (Mesa's nir_to_vir.c,
	 * emit_fragment_varying() without a variable) */
	const uint32_t numbered = r->insert_primitive_id_as_first_varying_to_fragment_shader;
	if (numbered) { memmove(b->vary[1], b->vary[0], varyings * sizeof(b->vary[0])); EACH { b->vary[0][0][l] = 0; b->vary[0][1][l] = t->number; } }
	if (!any) return true;
	EACH b->square[l] = (unsigned)l / 4 < count && (b->on[l & ~3] || b->on[(l & ~3) + 1] || b->on[(l & ~3) + 2] || b->on[(l & ~3) + 3]);
	b->varies = varyings + numbered;
	memset(s_tiles, 0, sizeof(s_tiles)); s_tiled = true;
	for (uint32_t n = 0; n < 8; n++) if (n < s_pass.targets && s_pass.held[n] != 255) { s_tiles[n].bits = 1; EACH for (uint32_t q = 0; q < s_pass.samples; q++) for (int k = 0; k < 4; k++) b->held[n][q][k][l] = b->on[l] ? s_tile.colour[n][spot[l]][q][k] : 0; }
	if (!finish(b, r->fragment_shader_code_address, r->fragment_shader_uniforms_address, r->fragment_shader_start_in_final_thread_section, "fragment")) return false;
	s_paints[t->state].steps += s_steps * count;
	EACH {
		if (!b->on[l] || b->gone[l]) continue;
		/* the samples that were covered and that the program has left */
		const uint32_t left_ = in[l] & ~b->bare[l] & 15;
		for (uint32_t q = 0; q < s_pass.samples; q++) {
		if (s_pass.samples == 4 && !(left_ >> q & 1)) continue;
		if (b->is_deep) z[l][q] = kept_depth(f32(b->z[l]));
		if (first ? !(passed[l] >> q & 1) : !passes(s, t, spot[l], q, z[l][q], true)) continue;
		/* (each sample counts: Mesa hands the number on as Vulkan's count of samples, v3dv_query.c) */
		/* (and has counters 4 bytes apart: the packet's address has all of its bits) */
		if (!first) counted(s, 1);
		for (uint32_t n = 0; n < s_pass.targets; n++) {
			if (!b->is_made[n]) continue;
			uint32_t new[4], *old = s_tile.colour[n][spot[l]][q]; const uint32_t held = s_pass.held[n];
			for (int k = 0; k < 4; k++) new[k] = b->made[n][q][k][l];
			if (s->bits.blend_enable && s->blends >> n & 1 && s_breaks != 1) {
				float a[4], d[4]; const float c[4] = { half_of(s->constant.red_f16), half_of(s->constant.green_f16), half_of(s->constant.blue_f16), half_of(s->constant.alpha_f16) };
				const struct V3D71_BLEND_CFG *m = &s->blend[n];
				for (int k = 0; k < 4; k++) { a[k] = f32(new[k]); d[k] = f32(old[k]); if (held == V3D_RENDER_TARGET_TYPE_CLAMP_8 || held == V3D_RENDER_TARGET_TYPE_CLAMP_16F_CLAMP_NORM) a[k] = fminf(fmaxf(a[k], 0), 1); }
				for (int k = 0; k < 3; k++) new[k] = u32(mixed(m->color_blend_mode, a[k], d[k], factor(m->color_blend_src_factor, k, a, d, c), factor(m->color_blend_dst_factor, k, a, d, c)));
				new[3] = u32(mixed(m->alpha_blend_mode, a[3], d[3], factor(m->alpha_blend_src_factor, 3, a, d, c), factor(m->alpha_blend_dst_factor, 3, a, d, c)));
			}
			kept(held, new);
			for (int k = 0; k < 4; k++) if (!(s->unwritten >> (4 * n + (uint32_t)k) & 1)) old[k] = new[k];
		}
		}
	}
	return true;
}

/* Whether a line covers a place, in 64ths of a pixel. Mesa's v3dvx_pipeline.c says which rule is which: "diamond exit" is Vulkan's line of Bresenham's kind, "perp end caps" its rectangular one.
 * Diamond exit: the pixels whose diamond around the middle the line meets and does not end in, moved by next to nothing up and to the left where it goes through a corner of one; a wide line is
 * moved half its width less a half across the way that it mostly goes, and has as many pixels there as it is wide (Vulkan 1.3, "Bresenham Line Segment Rasterization"). The scene linespoints of
 * tools/scenes.m, 96 lines of width 1, is right on a V3D 7.1.10; of wide ones that is not known. Perp end caps: the rectangle around the line, whose ends are square to it */
static bool leaves_diamond(double ax, double ay, double bx, double by, double x, double y)
{
	const double e = 0x1p-12, dx = bx - ax, dy = by - ay; ax -= x + e; bx -= x + e; ay -= y + e * e; by -= y + e * e;
	if (fabs(bx) + fabs(by) < 32) return false;
	double nearest = fabs(ax) + fabs(ay);
	if (dx != 0 && ax * bx < 0) nearest = fmin(nearest, fabs(ay - ax * dy / dx));
	if (dy != 0 && ay * by < 0) nearest = fmin(nearest, fabs(ax - ay * dx / dy));
	return nearest < 32;
}
static bool on_line(const struct state *s, const struct corner *a, const struct corner *b, double x, double y)
{
	const double dx = (double)b->sx - a->sx, dy = (double)b->sy - a->sy;
	if (s->bits.line_rasterization == V3D_LINE_RASTERIZATION_PERP_END_CAPS) {
		const double all = dx * dx + dy * dy, along = (x - a->sx) * dx + (y - a->sy) * dy, across = (x - a->sx) * dy - (y - a->sy) * dx, half = 32 * s->width * sqrt(all);
		return along >= 0 && along < all && across >= -half && across < half;
	}
	const int wide = (int)MOST(1, floorf(s->width + 0.5f)); const bool lies = fabs(dx) >= fabs(dy); const double by = 32 * (wide - 1);
	for (int k = 0; k < wide; k++) if (leaves_diamond(a->sx - (lies ? 0 : by), a->sy - (lies ? by : 0), b->sx - (lies ? 0 : by), b->sy - (lies ? by : 0), x - (lies ? 0 : 64 * k), y - (lies ? 64 * k : 0))) return true;
	return false;
}

static bool s_reached; /* some triangle covers a pixel of the tile */
static bool draw_tile(uint32_t left, uint32_t top)
{
	for (uint32_t n = 0; n < s_triangle_count; n++) {
		const struct triangle *t = &s_triangles[n]; const struct state *s = &s_states[t->state]; const struct corner *c = t->c;
		const uint32_t window[4] = { MOST(left, s->window.clip_window_left_pixel_coordinate), MOST(top, s->window.clip_window_bottom_pixel_coordinate),
			LEAST(LEAST(left + s_pass.tile[0], s_pass.width), s->window.clip_window_left_pixel_coordinate + s->window.clip_window_width_in_pixels),
			LEAST(LEAST(top + s_pass.tile[1], s_pass.height), s->window.clip_window_bottom_pixel_coordinate + s->window.clip_window_height_in_pixels) };
		float least[2] = { fminf(fminf(c[0].sx, c[1].sx), c[2].sx) / 64, fminf(fminf(c[0].sy, c[1].sy), c[2].sy) / 64 }, most[2] = { fmaxf(fmaxf(c[0].sx, c[1].sx), c[2].sx) / 64, fmaxf(fmaxf(c[0].sy, c[1].sy), c[2].sy) / 64 };
		const float more = t->line ? s->width + 1 : 0; least[0] -= more; least[1] -= more; most[0] += more; most[1] += more;
		if (window[0] >= window[2] || window[1] >= window[3] || most[0] < (float)window[0] || most[1] < (float)window[1] || least[0] > (float)window[2] || least[1] > (float)window[3]) continue;
		const uint32_t x0 = (uint32_t)MOST((float)window[0], floorf(least[0])) & ~1u, y0 = (uint32_t)MOST((float)window[1], floorf(least[1])) & ~1u;
		const uint32_t x1 = (uint32_t)LEAST((float)window[2], ceilf(most[0]) + 1), y1 = (uint32_t)LEAST((float)window[3], ceilf(most[1]) + 1);
		/* what each side is at a place, positive within; a pixel's middle on a side counts if it is an upper or a left one. (Sums of products of whole numbers: exact in doubles) */
		double side[3][3]; bool counts[3];
		for (int k = 0; k < 3; k++) {
			const struct corner *p = &c[(k + 1) % 3], *q = &c[(k + 2) % 3]; const double dx = (double)q->sx - p->sx, dy = (double)q->sy - p->sy;
			side[k][0] = -dy; side[k][1] = dx; side[k][2] = dy * p->sx - dx * p->sy; counts[k] = dy < 0 || (dy == 0 && dx > 0);
		}
		if (t->line) {
			/* how far along it a place is, square to it: the shares of its two ends */
			const double dx = (double)c[1].sx - c[0].sx, dy = (double)c[1].sy - c[0].sy, before = dx * c[0].sx + dy * c[0].sy;
			memset(side, 0, sizeof(side)); side[1][0] = dx; side[1][1] = dy; side[1][2] = -before; side[0][0] = -dx; side[0][1] = -dy; side[0][2] = dx * dx + dy * dy + before;
		}
		const double area = side[0][0] * c[0].sx + side[0][1] * c[0].sy + side[0][2];
		struct V3D71_GL_SHADER_STATE_RECORD r; record_of(s->record, &r);
		uint32_t squares[4][3]; unsigned count = 0; const bool apart = s->bits.rasterizer_oversample_mode != 0; const int middle[2] = { 32, 32 };
		if (apart && s_pass.samples != 4) UNKNOWN("a draw with four samples in a pass of one");
		const bool each = r.enable_sample_rate_shading && s_pass.samples == 4;
		for (uint32_t y = y0; y < y1; y += 2) for (uint32_t x = x0; x < x1; x += 2) {
			uint32_t covered = 0;
			for (uint32_t k = 0; k < 4; k++) {
				const uint32_t px = x + (k & 1), py = y + (k >> 1); if (px < window[0] || px >= window[2] || py < window[1] || py >= window[3]) continue;
				/* each sample by itself, by the rule for the pixel's middle: the edges of samples4 and flat4 of tools/scenes.m are pixel for pixel so on a V3D 7.1.10 */
				for (uint32_t n = 0; n < (apart ? 4 : 1); n++) {
					const int *place = apart ? s_places[n] : middle; bool in = true;
					if (t->line) in = on_line(s, &c[0], &c[1], 64.0 * px + place[0], 64.0 * py + place[1]);
					else for (int e = 0; e < 3 && in; e++) { const double v = side[e][0] * (64.0 * px + place[0]) + side[e][1] * (64.0 * py + place[1]) + side[e][2]; in = v > 0 || (v == 0 && counts[e]); }
					covered |= (in ? (apart ? 1u << n : 15u) & (s_pass.samples == 4 ? s->samples : 15u) : 0u) << 4 * k;
				}
			}
			if (covered == 0) continue;
			s_reached = true;
			struct paint *const paint = &s_paints[t->state]; const uint32_t here = top << 16 | left;
			paint->squares++; for (uint32_t k = 0; k < 4; k++) paint->pixels += (covered >> 4 * k & 15) != 0;
			paint->tiles += paint->last != here; paint->last = here;
			squares[count][0] = x; squares[count][1] = y; squares[count++][2] = covered;
			if (count < 4) continue;
			for (int own = each; own <= (each ? 4 : 0); own++) if (!shade_squares(t, s, &r, (const double (*)[3])side, area, (const uint32_t (*)[3])squares, count, left, top, own)) return false;
			count = 0;
		}
		for (int own = each; count != 0 && own <= (each ? 4 : 0); own++) if (!shade_squares(t, s, &r, (const double (*)[3])side, area, (const uint32_t (*)[3])squares, count, left, top, own)) return false;
	}
	return true;
}

/* The mean of a pixel's four samples in the numbers that the tile holds: colours of sRGB as light, as Metal wants it and as R8 with that curve is made by the driver itself. A V3D's pictures of
 * such stores (samples4, resolves of tools/scenes.m) are within one step of an Apple GPU's: how the last half step is rounded is not known. Here to the nearest, by the format's packing */
static void mean_of(const uint32_t samples[4][4], uint32_t c[4])
{
	for (int k = 0; k < 4; k++) c[k] = u32((float)(((double)f32(samples[0][k]) + f32(samples[1][k]) + f32(samples[2][k]) + f32(samples[3][k])) / 4));
}
static bool s_only; /* V3DSOFTTILES=2: tiles are only counted, and nothing is drawn */
static uint64_t s_moved[3]; /* pixels of this job that tiles got out of a picture, gave to one in rows, and to one in blocks */
/* A tile's pixels from a picture in memory, or into it. `turned` (Flip Y): the pass's line y is at the address less y rows, whatever the packet's height says, as a V3D 7.1.10 does it:
 * tools/visit, scenes flip-... Not known: a picture in blocks, and whether the lines of a last tile that the pass has not are left out (middle-flip asks) */
static bool move_tile(bool loads, uint32_t buffer, uint32_t address, uint32_t how, uint32_t format, uint32_t stride_or_blocks, uint32_t decimate, bool swaps, bool turned, uint32_t left, uint32_t top)
{
	if (buffer == NONE) return true;
	if (turned && how != V3D_MEMORY_FORMAT_RASTER) UNKNOWN("a picture in blocks upside down");
	const struct format *f = FORMAT_OF(s_images, format);
	s_moved[loads ? 0 : how == V3D_MEMORY_FORMAT_RASTER ? 1 : 2] += (left < s_pass.width ? LEAST(s_pass.tile[0], s_pass.width - left) : 0) * (top < s_pass.height ? LEAST(s_pass.tile[1], s_pass.height - top) : 0);
	if (s_only) return true;
	if (f == NULL || (how != V3D_MEMORY_FORMAT_RASTER && how != V3D_MEMORY_FORMAT_UIF_NO_XOR && how != V3D_MEMORY_FORMAT_UIF_XOR && how > 3)) UNKNOWN("a %s of the format %u, memory %u, samples %u", loads ? "load" : "store", format, how, decimate);
	/* All samples: a picture twice as wide and high in blocks, sample k at 2 x + k % 2, 2 y + k / 2, as Mesa's v3d_nir_lower_txf_ms.c reads it. Sample 0: a store takes the first, as the driver
	 * resolves depths (resolvedeep of tools/scenes.m, right on a V3D 7.1.10); a load of one into four Mesa never asks for. 4X: a colour's mean */
	const bool all = decimate == V3D_DECIMATE_MODE_ALL_SAMPLES, mean = decimate == V3D_DECIMATE_MODE_4X; const uint32_t twice = all ? 2 : 1;
	if ((all || mean) != (s_pass.samples == 4) && !(s_pass.samples == 4 && !loads && decimate == V3D_DECIMATE_MODE_SAMPLE_0)) UNKNOWN("a %s with the samples %u in a pass of %u", loads ? "load" : "store", decimate, s_pass.samples);
	if ((all && (how == V3D_MEMORY_FORMAT_RASTER || turned)) || (mean && (loads || buffer >= 8 || f->kind == UINT || f->kind == SINT || f->kind == PACKED1010102UI))) UNKNOWN("a %s with the samples %u of the format %u, memory %u", loads ? "load" : "store", decimate, format, how);
	if (turned && how != V3D_MEMORY_FORMAT_RASTER) UNKNOWN("a %s from below of a picture in blocks", loads ? "load" : "store");
	const uint32_t b = f->bytes, high = b == 1 ? 8 : b <= 4 ? 4 : 2;
	const struct BroadcomV3D71Level level = { .width = twice * s_pass.width, .height = twice * s_pass.height, .stride = stride_or_blocks, .paddedHeight = how >= 2 ? stride_or_blocks * 2 * high : twice * s_pass.height,
		.tiling = how == 0 ? kBroadcomV3D71Raster : how == 1 ? kBroadcomV3D71LinearTile : how == 2 ? kBroadcomV3D71UBLinear1 : how == 3 ? kBroadcomV3D71UBLinear2 : how == 4 ? kBroadcomV3D71UIF : kBroadcomV3D71UIFXor };
	if (!loads) {
		/* (a picture of several utiles or blocks is whole ones) */
		const uint32_t wide = (b <= 2 ? 8 : b <= 8 ? 4 : 2) * (how == 1 ? 1u : how == 2 ? 2u : how == 3 ? 4u : 8u), tall = how == 1 ? high : 2 * high;
		const uint32_t line = how == 0 ? stride_or_blocks : (level.width + wide - 1) / wide * wide * b, lines = how == 0 ? level.height : how >= 4 ? level.paddedHeight : (level.height + tall - 1) / tall * tall;
		note_picture(address, line * lines, f->type, true, &level);
	}
	for (uint32_t y = 0; y < s_pass.tile[1] && top + y < s_pass.height; y++) for (uint32_t x = 0; x < s_pass.tile[0] && left + x < s_pass.width; x++) for (uint32_t q = 0; q < (all ? 4 : 1); q++) {
		uint8_t raw[16], *to = raw; const uint32_t spot = y * SIDE + x, line = twice * (top + y) + (q >> 1), across = twice * (left + x) + (q & 1);
		if (how == 0) { const uint32_t pixel = (turned ? address - line * stride_or_blocks : address + line * stride_or_blocks) + across * b; to = at(pixel, b); tile_at(pixel, b, !loads); }
		else {
			to = at(address, b); if (strayed) return true;
			if (loads) BroadcomV3D71MoveRect(&level, b, (struct BroadcomV3D71Rect){ across, line, 1, 1 }, raw, 16, to, false);
		}
		uint32_t c[4], w;
		if (loads) {
			const uint8_t *from = how == 0 ? to : raw;
			if (buffer == STENCIL || buffer == ZSTENCIL) s_tile.stencil[spot][q] = from[0];
			if (buffer == STENCIL) continue;
			unpacked(f, from, c);
			if (buffer == Z || buffer == ZSTENCIL) { s_tile.depth[spot][q] = f32(c[0]); continue; }
			if (swaps) { w = c[0]; c[0] = c[2]; c[2] = w; }
			memcpy(s_tile.colour[buffer][spot][q], c, 16);
			continue;
		}
		uint8_t *into = how == 0 ? to : raw;
		if (buffer < 8) { if (mean) mean_of(s_tile.colour[buffer][spot], c); else memcpy(c, s_tile.colour[buffer][spot][q], 16); if (swaps) { w = c[0]; c[0] = c[2]; c[2] = w; } packed_into(f, c, into); }
		else if (f->kind == DEPTH24S8) { if (how != 0) UNKNOWN("a depth with its stencil in blocks"); memcpy(&w, into, 4); if (buffer != STENCIL) w = (w & 255) | (uint32_t)floor((double)s_tile.depth[spot][q] * 16777215 + 0.5) << 8; if (buffer != Z) w = (w & ~255u) | s_tile.stencil[spot][q]; memcpy(into, &w, 4); }
		else if (buffer == Z) { c[0] = u32(s_tile.depth[spot][q]); packed_into(f, c, into); }
		else into[0] = s_tile.stencil[spot][q];
		if (how != 0) BroadcomV3D71MoveRect(&level, b, (struct BroadcomV3D71Rect){ across, line, 1, 1 }, raw, 16, to, true);
	}
	return true;
}

static bool s_cleared; /* the tile now has the clear colour; else what is there is made loud */
static void clear_tile(void)
{
	for (uint32_t n = 0; n < SIDE * SIDE; n++) { for (uint32_t q = 0; q < s_pass.samples; q++) { for (uint32_t k = 0; k < s_pass.targets; k++) memcpy(s_tile.colour[k][n][q], s_pass.clear[k], 16); s_tile.depth[n][q] = kept_depth(s_pass.z); s_tile.stencil[n][q] = s_pass.s; } }
}

/* A field of more than 32 bits of a packet, from this bit on: __gen_unpack_uint() of Mesa's v3d_packet_helpers.h gives 0 for those of the clear colours (its mask has 32 bits) */
static uint64_t long_field(const uint8_t *cl, unsigned start, unsigned bits)
{
	uint64_t v = 0; for (unsigned k = 0; k < bits / 8; k++) v |= (uint64_t)cl[start / 8 + k] << 8 * k;
	return v;
}

static bool render(uint32_t from, uint32_t end)
{
	uint32_t bytes = 0; /* of a pixel, in all colours */
	uint32_t raw[8][4] = { { 0 } }, list = 0, group[2] = { 1, 1 }, tiles[2] = { 0, 0 };
	memset(&s_pass, 0, sizeof(s_pass)); memset(s_pass.held, 255, sizeof(s_pass.held)); for (int k = 0; k < 8; k++) s_pass.held[k] = 255;
	memset(s_moved, 0, sizeof(s_moved));
	bool begun = false, halves = false; uint32_t groups = 0, with = 0, drawn = 0, reached = 0; /* groups named, with something in them, the tiles of these, and those that have something themselves */
	for (uint32_t a = from, n = 0; a != end; n++) {
		const uint8_t *cl = at(a, 24);
		if (strayed || n > 1u << 20) UNKNOWN("the renderer's list has no command at %x", a);
		switch (cl[0]) {
		SKIP(NOP) SKIP(TILE_LIST_INITIAL_BLOCK_SIZE) SKIP(MULTICORE_RENDERING_TILE_LIST_SET_BASE) SKIP(TILE_COORDINATES) SKIP(END_OF_LOADS) SKIP(STORE_TILE_BUFFER_GENERAL) SKIP(CLEAR_RENDER_TARGETS)
		SKIP(END_OF_TILE_MARKER) SKIP(FLUSH_VCD_CACHE) SKIP(END_OF_RENDERING)
		CASE(MULTICORE_RENDERING_SUPERTILE_CFG) group[0] = p.supertile_width_in_tiles; group[1] = p.supertile_height_in_tiles; tiles[0] = p.total_frame_width_in_tiles; tiles[1] = p.total_frame_height_in_tiles; END
		CASE(START_ADDRESS_OF_GENERIC_TILE_LIST) list = p.start; END
		case V3D71_TILE_RENDERING_MODE_CFG_COMMON_opcode: { /* and its parts, by a number of their own */
			struct V3D71_TILE_RENDERING_MODE_CFG_COMMON p; V3D71_TILE_RENDERING_MODE_CFG_COMMON_unpack(cl, &p); a += V3D71_TILE_RENDERING_MODE_CFG_COMMON_length;
			const struct V3D71_TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES zs = { V3D71_TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES_header }; const struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1 one = { V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1_header };
			const struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART2 two = { V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART2_header }; const struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART3 three = { V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART3_header };
			if (p.sub_id == zs.sub_id) { struct V3D71_TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES q; V3D71_TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES_unpack(cl, &q); s_pass.z = q.z_clear_value; s_pass.s = (uint8_t)q.stencil_clear_value; }
			else if (p.sub_id == one.sub_id) { struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1 q; V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1_unpack(cl, &q); if (q.stride > 1 && q.render_target_number < 8) { s_pass.held[q.render_target_number] = q.internal_type_and_clamping; bytes += 4u << q.internal_bpp; raw[q.render_target_number][0] = q.clear_color_low_bits; } else if (q.stride > 1) UNKNOWN("attachment %u", q.render_target_number); }
			else if (p.sub_id == two.sub_id) { struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART2 q; V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART2_unpack(cl, &q); const uint64_t mid = long_field(cl, 32, 40); raw[q.render_target_number & 7][1] = (uint32_t)mid; raw[q.render_target_number & 7][2] |= (uint32_t)(mid >> 32) & 255; }
			else if (p.sub_id == three.sub_id) { struct V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART3 q; V3D71_TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART3_unpack(cl, &q); const uint64_t top = long_field(cl, 16, 56); raw[q.render_target_number & 7][2] |= (uint32_t)top << 8; raw[q.render_target_number & 7][3] = (uint32_t)(top >> 24); }
			else {
				s_pass.samples = p.multisample_mode_4x ? 4 : 1;
				s_pass.width = p.image_width_pixels; s_pass.height = p.image_height_pixels; s_pass.targets = LEAST(p.number_of_render_targets, 8u); s_pass.tile[0] = 8u << p.log2_tile_width; s_pass.tile[1] = 8u << p.log2_tile_height; s_pass.depth_type = p.internal_depth_type; halves = p.double_buffer_in_non_ms_mode;
				if (halves && p.multisample_mode_4x) UNKNOWN("tiles in two halves with four samples");
			}
		} break;
		CASE(SUPERTILE_COORDINATES)
			if (!begun) {
				begun = true;
				const uint32_t pixels = s_pass.tile[0] * s_pass.tile[1] * s_pass.samples * (halves ? 2 : 1); /* (in two halves two of them are there at once) as Mesa's v3d_choose_tile_size() has it: the memory for a tile's depths and that for its colours lend each other half */
				if (pixels * bytes > (pixels * 4 <= 8192 ? 32768u : 16384u)) UNKNOWN("tiles of %u x %u with %u bytes a pixel, which are too large", s_pass.tile[0], s_pass.tile[1], bytes);
				if (s_frame[0] != s_pass.width || s_frame[1] != s_pass.height || s_frame[2] != s_pass.tile[0] || s_frame[3] != s_pass.tile[1] || tiles[0] != (s_pass.width + s_pass.tile[0] - 1) / s_pass.tile[0] || tiles[1] != (s_pass.height + s_pass.tile[1] - 1) / s_pass.tile[1])
					UNKNOWN("the renderer has a frame of %u x %u in %u x %u tiles of %u x %u, the binner had one of %u x %u and tiles of %u x %u", s_pass.width, s_pass.height, tiles[0], tiles[1], s_pass.tile[0], s_pass.tile[1], s_frame[0], s_frame[1], s_frame[2], s_frame[3]);
				for (int k = 0; k < 8; k++) {
					const uint32_t h = s_pass.held[k];
					for (int c = 0; c < 4; c++) s_pass.clear[k][c] = h == V3D_RENDER_TARGET_TYPE_CLAMP_8 ? u32((float)(raw[k][0] >> 8 * c & 255) / 255) : h == 9 || h == 24 ? u32(half_of(raw[k][c / 2] >> 16 * (c % 2)))
						: h == 20 ? raw[k][0] >> 8 * c & 255 : h == 16 ? (uint32_t)(int32_t)(int8_t)(raw[k][0] >> 8 * c) : h == 21 ? raw[k][c / 2] >> 16 * (c % 2) & 65535 : h == 17 || h == 1 ? (uint32_t)(int32_t)(int16_t)(raw[k][c / 2] >> 16 * (c % 2)) : raw[k][c];
				}
				clear_tile(); s_cleared = true;
			}
			const uint32_t before = reached; uint32_t own = 0; groups++;
			for (uint32_t y = p.row_number_in_supertiles * group[1]; y < LEAST((p.row_number_in_supertiles + 1) * group[1], tiles[1]); y++) for (uint32_t x = p.column_number_in_supertiles * group[0]; x < LEAST((p.column_number_in_supertiles + 1) * group[0], tiles[0]); x++) {
				const uint32_t left = x * s_pass.tile[0], top = y * s_pass.tile[1];
				bool more = true;
				if (getenv("V3DSOFTPOISON") != NULL) { for (uint32_t q = 0; q < SIDE * SIDE; q++) for (uint32_t k = 0; k < s_pass.targets; k++) for (int c = 0; c < 16 && !s_cleared; c++) s_tile.colour[k][q][c / 4][c % 4] = u32(c % 2 == 1 ? 1.0f : 0.0f); }
				s_cleared = false;
				for (uint32_t a = list, m = 0; more; m++) {
					const uint8_t *cl = at(a, 24);
					if (strayed || m > 64) UNKNOWN("a tile's list has no command at %x", a);
					switch (cl[0]) {
					SKIP(TILE_COORDINATES_IMPLICIT) SKIP(END_OF_LOADS) SKIP(PRIM_LIST_FORMAT) SKIP(SET_INSTANCEID) SKIP(END_OF_TILE_MARKER) SKIP(NOP)
					case V3D71_RETURN_FROM_SUB_LIST_opcode: more = false; break;
					case V3D71_CLEAR_RENDER_TARGETS_opcode: clear_tile(); s_cleared = true; a += V3D71_CLEAR_RENDER_TARGETS_length; break;
					case V3D71_BRANCH_TO_IMPLICIT_TILE_LIST_opcode: s_reached = false; if (!s_only && !draw_tile(left, top)) return false; own++; reached += s_reached; a += V3D71_BRANCH_TO_IMPLICIT_TILE_LIST_length; break;
					CASE(LOAD_TILE_BUFFER_GENERAL) if (p.channel_reverse || p.force_alpha_1) UNKNOWN("a load with its channels turned round, or a forced alpha");
						if (!move_tile(true, p.buffer_to_load, p.address, p.memory_format, p.input_image_format, p.height_in_ub_or_stride, p.decimate_mode == V3D_DECIMATE_MODE_SAMPLE_0 ? 0 : p.decimate_mode, p.r_b_swap, p.flip_y, left, top)) return false; END
					CASE(STORE_TILE_BUFFER_GENERAL) if (p.channel_reverse || p.dither_mode != 0 || p.clear_buffer_being_stored) UNKNOWN("a store with its channels turned round, dithered, or that clears");
						if (!move_tile(false, p.buffer_to_store, p.address, p.memory_format, p.output_image_format, p.height_in_ub_or_stride, p.decimate_mode, p.r_b_swap, p.flip_y, left, top)) return false; END
					default: UNKNOWN("a tile's list has the command %u, which is not written", cl[0]);
					}
				}
			}
			with += reached != before; drawn += reached != before ? own : 0;
		END
		default: UNKNOWN("the renderer's list has the command %u at %x, which is not written", cl[0], a);
		}
	}
	/* For counting: what sorting goes by, and which tiles a kext that leaves out groups with nothing in them has drawn */
	if (getenv("V3DSOFTTILES") != NULL) fprintf(stderr, "softtiles: a frame of %u x %u, %u tiles of %u x %u in groups of %u x %u; %u groups named, %u with something, %u tiles in these, %u with something; %.1f areas of 64 x 64 loaded, %.1f stored in rows, %.1f in blocks\n", s_pass.width, s_pass.height,
		tiles[0] * tiles[1], s_pass.tile[0], s_pass.tile[1], group[0], group[1], groups, with, drawn, reached, (double)s_moved[0] / 4096, (double)s_moved[1] / 4096, (double)s_moved[2] / 4096);
	return true;
}

/* ---- jobs */
static bool ended(bool good, char *why, size_t room)
{
	if (strayed && s_why[0] == 0) snprintf(s_why, sizeof(s_why), "it reads or writes where the GPU has no memory: %x", stray);
	if (!good && s_why[0] == 0) snprintf(s_why, sizeof(s_why), "a program does something that is not written");
	snprintf(why, room, "%s", s_why);
	return s_why[0] == 0;
}
static void asked(void)
{
	s_only = getenv("V3DSOFTTILES") != NULL && atoi(getenv("V3DSOFTTILES")) == 2;
	s_breaks = getenv("V3DSOFTBREAK") != NULL ? atoi(getenv("V3DSOFTBREAK")) : 0;
	s_odd = getenv("V3DSOFTODD") != NULL ? (unsigned)atoi(getenv("V3DSOFTODD")) : 0; s_zeros_stay = s_odd & ODD_NOUGHTS; s_halves_cut = s_odd & ODD_HALVES;
	s_helpers = getenv("V3DSOFTHELPERS") != NULL && atoi(getenv("V3DSOFTHELPERS")); /* as QPURUN_HELPERS (tools/qpu-run.c): a pixel beside the edge gets what it asks for, too, where no other of its square asks */
	s_cuts = getenv("V3DSOFTCUT") != NULL && atoi(getenv("V3DSOFTCUT")); /* to see whether a picture differs only as Apple's GPUs cut the halves that they store */
}
/* For V3DSOFTPAINTS. Into how many tiles a triangle is sorted: by the rectangle around it, so of those that lie across more than a V3D has it */
static void tell_paints(int how)
{
	struct paint all = { 0 }; uint64_t *sorted = calloc(s_state_count + 1ul, 8), *triangles = calloc(s_state_count + 1ul, 8), sum[2] = { 0, 0 };
	for (uint32_t n = 0; n < s_triangle_count; n++) {
		const struct triangle *t = &s_triangles[n]; const struct V3D71_CLIP_WINDOW *w = &s_states[t->state].window; const struct corner *c = t->c;
		const float x0 = MOST(fminf(fminf(c[0].sx, c[1].sx), c[2].sx) / 64, (float)w->clip_window_left_pixel_coordinate), y0 = MOST(fminf(fminf(c[0].sy, c[1].sy), c[2].sy) / 64, (float)w->clip_window_bottom_pixel_coordinate);
		const float x1 = LEAST(fmaxf(fmaxf(c[0].sx, c[1].sx), c[2].sx) / 64, (float)(w->clip_window_left_pixel_coordinate + w->clip_window_width_in_pixels)), y1 = LEAST(fmaxf(fmaxf(c[0].sy, c[1].sy), c[2].sy) / 64, (float)(w->clip_window_bottom_pixel_coordinate + w->clip_window_height_in_pixels));
		triangles[t->state]++;
		if (x0 < x1 && y0 < y1 && s_frame[2] != 0 && s_frame[3] != 0) sorted[t->state] += ((uint64_t)ceilf(x1 / (float)s_frame[2]) - (uint64_t)(x0 / (float)s_frame[2])) * ((uint64_t)ceilf(y1 / (float)s_frame[3]) - (uint64_t)(y0 / (float)s_frame[3]));
	}
	for (uint32_t k = 0; k < s_state_count; k++) {
		const struct paint *p = &s_paints[k]; const struct V3D71_CLIP_WINDOW *w = &s_states[k].window;
		all.pixels += p->pixels; all.squares += p->squares; all.tiles += p->tiles; all.steps += p->steps; all.vertices += p->vertices; sum[0] += sorted[k]; sum[1] += triangles[k];
		if (how > 1) fprintf(stderr, "softpaint %u: record %x, window %u %u %u %u, %u vertices, %llu triangles in %llu tiles; %llu pixels, %llu squares, %llu tiles, %llu steps\n", k, s_states[k].record, w->clip_window_left_pixel_coordinate,
			w->clip_window_bottom_pixel_coordinate, w->clip_window_left_pixel_coordinate + w->clip_window_width_in_pixels, w->clip_window_bottom_pixel_coordinate + w->clip_window_height_in_pixels, p->vertices, triangles[k], sorted[k], p->pixels, p->squares, p->tiles, p->steps);
	}
	fprintf(stderr, "softpaints: a frame of %u x %u in tiles of %u x %u, %u draws, %u vertices, %llu triangles in %llu tiles; %llu pixels, %llu squares, %llu tiles, %llu steps\n", s_frame[0], s_frame[1], s_frame[2], s_frame[3], s_state_count, all.vertices,
		sum[1], sum[0], all.pixels, all.squares, all.tiles, all.steps);
	free(sorted); free(triangles);
}
uint32_t (*softgpu_between)(const struct BroadcomV3D71Draw *draw);
/* The first byte of each tile's list, by the rectangles around the triangles: a V3D sorts more finely, and puts none where none is */
static void mark_tiles(const struct BroadcomV3D71Draw *d)
{
	for (uint32_t i = 0; i < (uint32_t)d->tilesAcross * d->tilesDown; i++) at(d->tileLists + i * d->tileListBytes, 1)[0] = V3D71_RETURN_FROM_SUB_LIST_opcode;
	for (uint32_t n = 0; n < s_triangle_count; n++) {
		const struct triangle *t = &s_triangles[n]; const struct state *s = &s_states[t->state]; const struct corner *c = t->c; const float more = t->line ? s->width + 1 : 0;
		const float x0 = MOST(fminf(fminf(c[0].sx, c[1].sx), c[2].sx) / 64 - more, (float)s->window.clip_window_left_pixel_coordinate), y0 = MOST(fminf(fminf(c[0].sy, c[1].sy), c[2].sy) / 64 - more, (float)s->window.clip_window_bottom_pixel_coordinate);
		const float x1 = LEAST(fmaxf(fmaxf(c[0].sx, c[1].sx), c[2].sx) / 64 + more, (float)(s->window.clip_window_left_pixel_coordinate + s->window.clip_window_width_in_pixels)), y1 = LEAST(fmaxf(fmaxf(c[0].sy, c[1].sy), c[2].sy) / 64 + more, (float)(s->window.clip_window_bottom_pixel_coordinate + s->window.clip_window_height_in_pixels));
		if (!(x0 < x1 && y0 < y1)) continue;
		for (uint32_t y = (uint32_t)y0 / s_frame[3]; y < d->tilesDown && (float)(y * s_frame[3]) < y1; y++) for (uint32_t x = (uint32_t)x0 / s_frame[2]; x < d->tilesAcross && (float)(x * s_frame[2]) < x1; x++) at(d->tileLists + (y * d->tilesAcross + x) * d->tileListBytes, 1)[0] = V3D71_NOP_opcode;
	}
}
bool softgpu_draw(const struct BroadcomV3D71Draw *d, char *why, size_t room)
{
	asked();
	s_job = "a pass"; s_why[0] = 0; strayed = false; s_state_count = s_triangle_count = s_value_count = 0;
	s_reads = getenv("V3DREADS"); s_parts = getenv("V3DSOFTCORNERS") != NULL ? atoi(getenv("V3DSOFTCORNERS")) : 0;
	bool did = sort(d->binStart, d->binEnd); uint32_t end = d->renderEnd;
	if (did && softgpu_between != NULL) { mark_tiles(d); end = softgpu_between(d); }
	const bool good = ended(did && (end == 0 || render(d->renderStart, end)), why, room);
	if (s_reads != NULL) tell_reads();
	s_reads = NULL;
	if (getenv("V3DSOFTPAINTS") != NULL) tell_paints(atoi(getenv("V3DSOFTPAINTS")));
	return good;
}
bool softgpu_compute(const uint32_t cfg[7], char *why, size_t room)
{
	asked();
	s_job = "a dispatch"; s_why[0] = 0; strayed = false; s_tiled = false;
	static bool failed;
	if (s_breaks == 3 && !failed) { failed = true; snprintf(why, room, "an error on purpose"); return false; }
	return ended(run(cfg), why, room);
}

/* ---- the copy unit: a pixel at a time, by Mesa's v3d_get_uif_pixel_offset() (src/broadcom/common/v3d_tiling.c, MIT) and not by what the plug-in has for its own copies */
bool softgpu_move(const struct BroadcomV3D71Move *m, char *why, size_t room)
{
	const uint32_t cpp = m->pixelBytes, w = cpp <= 2 ? 8 : cpp <= 8 ? 4 : 2, h = cpp == 1 ? 8 : cpp <= 4 ? 4 : 2, rows = m->paddedHeight / (2 * h);
	strayed = false;
	for (uint32_t y = 0; y < m->height; y++) {
		for (uint32_t x = 0; x < m->width; x++) {
			const uint32_t across = x / (2 * w), column = across / 4, down = y / (2 * h) ^ (m->layout == kBroadcomV3D71MoveUIFTurned && column % 2 == 1 ? 16 : 0);
			const uint32_t place = (column * rows * 4 + down * 4 + across % 4) * 256 + (y % (2 * h) >= h ? 128 : 0) + (x % (2 * w) >= w ? 64 : 0) + (y % h * w + x % w) * cpp;
			memcpy(at(m->to + place, cpp), at(m->from + y * m->rowBytes + x * cpp, cpp), cpp);
		}
	}
	if (strayed) snprintf(why, room, "a copy of %u x %u reaches 0x%x, where nothing is", m->width, m->height, stray);
	return !strayed;
}
