// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* blocks.c: see blocks.h.
 *
 * A mistake that the driver and its test have in common is not seen. So nothing here is the driver's: not where the blocks are (BroadcomV3D71Tiling.m; this is written from Mesa's descriptions,
 * v3d_setup_slices() in v3d_resource.c and v3d_tiling.c), and not what is in them. BC1 to BC3 are written from Microsoft's description of block compression ("Texture Block Compression in
 * Direct3D"), ETC2 and EAC from the Khronos Data Format Specification 1.3, chapters 21 and 22. Of ASTC some parts are the driver's functions, which it uses for blocks of high range alone: those
 * of ordinary range it gives to the GPU, so the two do not hide each other's mistakes.
 *
 * It is what the formats' descriptions say. A V3D calculates the colours between the two of a block of BC1 to BC3 with fewer bits (up to 0.013 apart, as measured): not here. */
#include "blocks.h"
#include <string.h>
#include "../../BroadcomV3D71MTLDriver/BroadcomV3D71ASTC.c"

/* ---- the kinds */
enum { ETC_COLOUR = 32, ETC_ONE_BIT, EAC_ONE, EAC_ONE_SIGNED, EAC_TWO, EAC_TWO_SIGNED, ETC_ALPHA, BC1 = 48, BC2, BC3, ASTC = 64, ASTC_LAST = 77 };

bool block_kind(uint32_t type, uint32_t *across, uint32_t *down, uint32_t *bytes)
{
	static const uint8_t sizes[14][2] = { { 4, 4 }, { 5, 4 }, { 5, 5 }, { 6, 5 }, { 6, 6 }, { 8, 5 }, { 8, 6 }, { 8, 8 }, { 10, 5 }, { 10, 6 }, { 10, 8 }, { 10, 10 }, { 12, 10 }, { 12, 12 } };
	*across = *down = 4; *bytes = 16;
	if (type >= ASTC && type <= ASTC_LAST) { *across = sizes[type - ASTC][0]; *down = sizes[type - ASTC][1]; return true; }
	if (type == ETC_COLOUR || type == ETC_ONE_BIT || type == EAC_ONE || type == EAC_ONE_SIGNED || type == BC1) *bytes = 8;
	return (type >= ETC_COLOUR && type <= ETC_ALPHA) || (type >= BC1 && type <= BC3);
}

/* ---- where a block is */
static uint32_t up_to(uint32_t v, uint32_t step) { return (v + step - 1) / step * step; }
static uint32_t halved(uint32_t v, unsigned level) { return v >> level > 1 ? v >> level : 1; }
static uint32_t power_above(uint32_t v) { uint32_t p = 1; while (p < v) p *= 2; return p; }
/* From the third level on a side is that of the next power of two above the second level's, counted in blocks there */
static uint32_t side_of(uint32_t whole, uint32_t block, unsigned level)
{
	if (level < 2) return (halved(whole, level) + block - 1) / block;
	const uint32_t second = power_above((halved(whole, 1) + block - 1) / block) * block; /* pixels again */
	return (halved(2 * second, level) + block - 1) / block;
}

enum order { IN_LINE, ONE_COLUMN, TWO_COLUMNS, FOUR_COLUMNS, FOUR_TURNED };
struct laid { uint32_t across, down, bytes; enum order order; };

/* Tiles of 64 bytes, of `w` x `h` blocks of the format: four of them are a larger one of 256 bytes, and those are in one column, in two, or in columns of four */
static struct laid level_of_blocks(const struct block_texture *t, unsigned level, uint32_t bytes, uint32_t across, uint32_t down)
{
	const uint32_t w = bytes == 8 ? 4 : 2, h = 2;
	struct laid l = { side_of(t->width, across, level), side_of(t->height, down, level), 0, FOUR_COLUMNS };
	const bool said = level == 0 && t->uif;
	if (!said && (l.across <= w || l.down <= h)) { l.order = IN_LINE; l.across = up_to(l.across, w); l.down = up_to(l.down, h); }
	else if (!said && l.across <= 4 * w) { l.order = l.across <= 2 * w ? ONE_COLUMN : TWO_COLUMNS; l.across = up_to(l.across, l.order == ONE_COLUMN ? 2 * w : 4 * w); l.down = up_to(l.down, 2 * h); }
	else {
		l.across = up_to(l.across, 8 * w); l.down = up_to(l.down, 2 * h);
		/* 32 rows of such tiles fill the cache for pages, and 4 a page: a column that would begin beside the same place of the one before it is moved by at least half a page, or by a whole
		 * turn, which the hardware then takes back in every other column */
		uint32_t rows = l.down / (2 * h);
		if (said) rows += t->pad;
		else {
			const uint32_t over = rows % 32;
			if (over != 0 && over < 6 && rows >= 32) rows += 6 - over; else if (over > 26) rows += 32 - over;
		}
		l.down = rows * 2 * h; l.order = (said ? t->turned : rows % 32 == 0) ? FOUR_TURNED : FOUR_COLUMNS;
	}
	l.bytes = l.across * bytes * l.down;
	return l;
}

int64_t block_place(const struct block_texture *t, unsigned level, uint32_t slice, uint32_t x, uint32_t y)
{
	uint32_t across, down, bytes; if (!block_kind(t->type, &across, &down, &bytes)) return 0;
	const uint32_t w = bytes == 8 ? 4 : 2, h = 2;
	const struct laid l = level_of_blocks(t, level, bytes, across, down);
	/* the levels between this one and the first, this one with them, end where the first begins */
	int64_t at = 0;
	for (unsigned k = level; k >= 1; k--) {
		const struct laid one = k == level ? l : level_of_blocks(t, k, bytes, across, down);
		int64_t all = (int64_t)one.bytes * (t->deep ? halved(2 * power_above(halved(t->depth, 1)), k) : 1);
		if (k == 1 && one.across > 8 * w && one.down > 26 * 2 * h) all = (all + 4095) / 4096 * 4096;
		at -= all;
	}
	at += (int64_t)slice * (t->deep ? l.bytes : t->layer_bytes);
	const uint32_t bx = x / across, by = y / down, tx = bx / w, ty = by / h, inside = (by % h * w + bx % w) * bytes;
	if (l.order == IN_LINE) return at + 64 * (tx + ty) + inside;
	const uint32_t quarter = 64 * (tx & 1) + 128 * (ty & 1), qx = tx / 2, rows = l.down / (2 * h); uint32_t qy = ty / 2;
	if (l.order == ONE_COLUMN || l.order == TWO_COLUMNS) return at + 256 * (qy * (l.order == ONE_COLUMN ? 1 : 2) + qx) + quarter + inside;
	if (l.order == FOUR_TURNED && qx / 4 % 2 == 1) qy ^= 16;
	return at + 256 * (int64_t)((qx / 4 * rows + qy) * 4 + qx % 4) + quarter + inside;
}

/* ---- BC1 to BC3: two colours of 5, 6 and 5 bits, and two bits for each pixel, row after row from the lowest bit on */
static void bc_colour(const uint8_t *b, unsigned n, bool four, float out[4])
{
	const unsigned c[2] = { b[0] | b[1] << 8, b[2] | b[3] << 8 }, which = b[4 + n / 4] >> 2 * (n % 4) & 3;
	float ends[2][3];
	for (int k = 0; k < 2; k++) { ends[k][0] = (float)(c[k] >> 11) / 31; ends[k][1] = (float)(c[k] >> 5 & 63) / 63; ends[k][2] = (float)(c[k] & 31) / 31; }
	four |= c[0] > c[1]; /* else there are one colour between the two, and black without alpha */
	const float share = which < 2 ? (float)which : four ? (float)(which - 1) / 3 : 0.5f;
	const bool none = !four && which == 3;
	for (int k = 0; k < 3; k++) out[k] = none ? 0 : ends[0][k] * (1 - share) + ends[1][k] * share;
	out[3] = none ? 0 : 1;
}
static float bc_alpha(const uint8_t *b, unsigned n)
{
	uint64_t bits = 0; for (int k = 0; k < 6; k++) bits |= (uint64_t)b[2 + k] << 8 * k;
	const unsigned which = bits >> 3 * n & 7; const float first = b[0] / 255.0f, second = b[1] / 255.0f;
	if (which < 2) return which == 0 ? first : second;
	if (b[0] > b[1]) return (first * (float)(8 - which) + second * (float)(which - 1)) / 7;
	return which == 6 ? 0 : which == 7 ? 1 : (first * (float)(6 - which) + second * (float)(which - 1)) / 5;
}

/* ---- ETC2 and EAC: 64 bits with the highest first, the pixels column after column */
static uint64_t from_the_top(const uint8_t *b) { uint64_t v = 0; for (int k = 0; k < 8; k++) v = v << 8 | b[k]; return v; }
static int bits(uint64_t v, unsigned high, unsigned low) { return (int)(v >> low & ((1ull << (high - low + 1)) - 1)); }
static int byte_of(int v) { return v < 0 ? 0 : v > 255 ? 255 : v; }
static int widen(int v, int from) { return v << (8 - from) | v >> (2 * from - 8); }

static void etc_colour(const uint8_t *b, unsigned x, unsigned y, bool one_bit, float out[4])
{
	static const int near_far[8][2] = { { 2, 8 }, { 5, 17 }, { 9, 29 }, { 13, 42 }, { 18, 60 }, { 24, 80 }, { 33, 106 }, { 47, 183 } }, distances[8] = { 3, 6, 11, 16, 23, 32, 41, 64 };
	const uint64_t v = from_the_top(b); const unsigned n = 4 * x + y, which = (unsigned)(v >> (16 + n) & 1) << 1 | (unsigned)(v >> n & 1);
	const bool difference = bits(v, 33, 33), solid = !one_bit || difference; /* with one bit of alpha the bit says whether all is solid, and the colours are always one and a difference */
	int c[3] = { 0, 0, 0 }; bool none = false;
	int first[3], more[3]; for (int k = 0; k < 3; k++) { first[k] = bits(v, 63 - 8 * k, 59 - 8 * k); more[k] = bits(v, 58 - 8 * k, 56 - 8 * k); more[k] -= more[k] > 3 ? 8 : 0; }
	int over = 3; /* which colour's sum is no number of five bits: that is how a block says that it is of another way */
	for (int k = 2; k >= 0; k--) if (first[k] + more[k] < 0 || first[k] + more[k] > 31) over = k;
	if ((!difference && !one_bit) || over == 3) {
		/* two halves, side by side or one over the other, each a colour that every pixel makes lighter or darker in all three by one number */
		const bool second = bits(v, 32, 32) ? y >= 2 : x >= 2; const int table = second ? bits(v, 36, 34) : bits(v, 39, 37);
		int by = near_far[table][which & 1]; if (which & 2) by = -by;
		if (!solid && !(which & 1)) { by = 0; none = which == 2; }
		for (int k = 0; k < 3; k++) {
			const int base = !difference && !one_bit ? widen(second ? bits(v, 59 - 8 * k, 56 - 8 * k) : bits(v, 63 - 8 * k, 60 - 8 * k), 4) : widen(second ? first[k] + more[k] : first[k], 5);
			c[k] = byte_of(base + by);
		}
	} else if (over < 2) {
		/* "T": one colour alone, and another with two beside it; or "H": two colours, each with one lighter and one darker */
		const bool h = over == 1; int one[3], two[3], far;
		if (!h) {
			one[0] = bits(v, 60, 59) << 2 | bits(v, 57, 56); one[1] = bits(v, 55, 52); one[2] = bits(v, 51, 48); for (int k = 0; k < 3; k++) two[k] = bits(v, 47 - 4 * k, 44 - 4 * k);
			far = bits(v, 35, 34) << 1 | bits(v, 32, 32);
		} else {
			one[0] = bits(v, 62, 59); one[1] = bits(v, 58, 56) << 1 | bits(v, 52, 52); one[2] = bits(v, 51, 51) << 3 | bits(v, 49, 47); for (int k = 0; k < 3; k++) two[k] = bits(v, 46 - 4 * k, 43 - 4 * k);
			far = bits(v, 34, 34) << 2 | bits(v, 32, 32) << 1 | ((one[0] << 8 | one[1] << 4 | one[2]) >= (two[0] << 8 | two[1] << 4 | two[2]));
		}
		const int d = distances[far], by = h ? (which & 1 ? -d : d) : which == 1 ? d : which == 3 ? -d : 0;
		const int *const of = h ? (which & 2 ? two : one) : which == 0 ? one : two;
		none = !solid && which == 2;
		for (int k = 0; k < 3; k++) c[k] = byte_of(widen(of[k], 4) + by);
	} else {
		/* a plane: the colour of the corner, of the one that would be four to the right, and of the one four below. Always solid */
		const int o[3] = { widen(bits(v, 62, 57), 6), widen(bits(v, 56, 56) << 6 | bits(v, 54, 49), 7), widen(bits(v, 48, 48) << 5 | bits(v, 44, 43) << 3 | bits(v, 41, 39), 6) };
		const int right[3] = { widen(bits(v, 38, 34) << 1 | bits(v, 32, 32), 6), widen(bits(v, 31, 25), 7), widen(bits(v, 24, 19), 6) }, below[3] = { widen(bits(v, 18, 13), 6), widen(bits(v, 12, 6), 7), widen(bits(v, 5, 0), 6) };
		for (int k = 0; k < 3; k++) c[k] = byte_of(((int)x * (right[k] - o[k]) + (int)y * (below[k] - o[k]) + 4 * o[k] + 2) >> 2);
	}
	for (int k = 0; k < 3; k++) out[k] = none ? 0 : (float)c[k] / 255;
	out[3] = none ? 0 : 1;
}

/* A channel by itself: a number, and for each pixel one of eight steps times a factor. As 8 bits, or as 11 with a sign or without */
static float eac(const uint8_t *b, unsigned x, unsigned y, bool eleven, bool sign)
{
	static const int8_t steps[16][8] = { { -3, -6, -9, -15, 2, 5, 8, 14 }, { -3, -7, -10, -13, 2, 6, 9, 12 }, { -2, -5, -8, -13, 1, 4, 7, 12 }, { -2, -4, -6, -13, 1, 3, 5, 12 },
		{ -3, -6, -8, -12, 2, 5, 7, 11 }, { -3, -7, -9, -11, 2, 6, 8, 10 }, { -4, -7, -8, -11, 3, 6, 7, 10 }, { -3, -5, -8, -11, 2, 4, 7, 10 },
		{ -2, -6, -8, -10, 1, 5, 7, 9 }, { -2, -5, -8, -10, 1, 4, 7, 9 }, { -2, -4, -8, -10, 1, 3, 7, 9 }, { -2, -5, -7, -10, 1, 4, 6, 9 },
		{ -3, -4, -7, -10, 2, 3, 6, 9 }, { -1, -2, -3, -10, 0, 1, 2, 9 }, { -4, -6, -8, -9, 3, 5, 7, 8 }, { -3, -5, -7, -9, 2, 4, 6, 8 } };
	const uint64_t v = from_the_top(b); const int base = bits(v, 63, 56), times = bits(v, 55, 52), step = steps[bits(v, 51, 48)][v >> (45 - 3 * (4 * x + y)) & 7];
	if (!eleven) return (float)byte_of(base + step * times) / 255;
	const int by = times == 0 ? step : step * times * 8;
	if (!sign) { const int n = base * 8 + 4 + by; return (float)(n < 0 ? 0 : n > 2047 ? 2047 : n) / 2047; }
	const int centre = (int8_t)base == -128 ? -127 : (int8_t)base, n = centre * 8 + by;
	return (float)(n < -1023 ? -1023 : n > 1023 ? 1023 : n) / 1023;
}

/* ---- ASTC of ordinary range (chapter 23): a grid of weights, and one to four pairs of colours. The digits, the colours and the parts are read by the driver's functions; what is put together of them
 * is here, as ordinary range has its own rules: with sRGB's curve only 8 bits count and the two colours are widened otherwise, and what is wrong is magenta. That a colour of high range spoils the pixels
 * of its own part alone is how this Mac's GPU has it; nobody has seen it of a V3D */
struct mode { unsigned range, wide, high, two; };
static bool mode_of(unsigned m, struct mode *to)
{
	const unsigned a = m >> 5 & 3, b = m >> 7 & 3, better = m >> 9 & 1; unsigned r = m >> 4 & 1, d = m >> 10 & 1, h = better;
	if ((m & 3) != 0) {
		static const uint8_t add[3][2] = { { 4, 2 }, { 8, 2 }, { 2, 8 } }; const unsigned way = m >> 2 & 3; r |= (m & 3) << 1;
		if (way < 2) { to->wide = b + add[way][0]; to->high = a + add[way][1]; } else if (way == 2) { to->wide = a + 2; to->high = b + 8; }
		else if (b < 2) { to->wide = a + 2; to->high = b + 6; } else { to->wide = b; to->high = a + 2; }
	} else {
		r |= (m >> 2 & 3) << 1;
		if (b == 0) { to->wide = 12; to->high = a + 2; } else if (b == 1) { to->wide = a + 2; to->high = 12; } else if (b == 2) { to->wide = a + 6; to->high = (m >> 9 & 3) + 6; d = h = 0; }
		else if (a < 2) { to->wide = a ? 10 : 6; to->high = a ? 6 : 10; } else return false;
	}
	to->two = d; to->range = r + 6 * h;
	return r >= 2;
}

static void astc(const uint8_t *from, unsigned across, unsigned down, bool curved, float to[][4])
{
	for (unsigned k = 0; k < across * down; k++) { to[k][0] = to[k][2] = to[k][3] = 1; to[k][1] = 0; }
	Bits b; memcpy(&b, from, sizeof(b));
	if (some(b, 0, 9) == 0x1fc) { /* one colour, and four numbers that say how far around it is the same; all ones: nothing is said */
		uint32_t reach[4]; for (int k = 0; k < 4; k++) reach[k] = some(b, 12 + 13 * (unsigned)k, 13);
		const bool silent = (reach[0] & reach[1] & reach[2] & reach[3]) == 0x1fff;
		if (some(b, 9, 1) || some(b, 10, 2) != 3 || (!silent && (reach[0] >= reach[1] || reach[2] >= reach[3]))) return;
		for (unsigned k = 0; k < across * down; k++) for (int c = 0; c < 4; c++) { const uint32_t v = b.high >> 16 * c & 0xffff; to[k][c] = curved ? (float)(v >> 8) / 255 : (float)v / 65535; }
		return;
	}
	struct mode g; if (!mode_of(some(b, 0, 11), &g)) return;
	const unsigned count = g.wide * g.high * (1 + g.two), parts = some(b, 11, 2) + 1; const struct Kind weights = kKinds[g.range - 2];
	if (count > 64 || g.wide > across || g.high > down || (parts == 4 && g.two)) return;
	const unsigned taken = bitsOf(weights, count); if (taken < 24 || taken > 96) return;
	unsigned kinds[4] = { some(b, 13, 4) }, first = 17, end = 128 - taken, alone = 4, numbers = 0;
	if (parts > 1) {
		const uint32_t said = some(b, 23, 6); first = 29;
		if ((said & 3) == 0) for (unsigned p = 0; p < parts; p++) kinds[p] = said >> 2;
		else {
			end -= 3 * parts - 4; const uint32_t rest = said >> 2 | some(b, end, 3 * parts - 4) << 4;
			for (unsigned p = 0; p < parts; p++) kinds[p] = ((said & 3) - 1 + (rest >> p & 1)) * 4 + (rest >> (parts + 2 * p) & 3);
		}
	}
	if (g.two) { end -= 2; alone = some(b, end, 2); }
	for (unsigned p = 0; p < parts; p++) numbers += 2 * (kinds[p] / 4 + 1);
	if (numbers > 18 || end < first || end - first < (13 * numbers + 4) / 5) return;
	int best = kKindCount - 1; while (bitsOf(kKinds[best], numbers) > end - first) best--;
	uint8_t low[64], digit[64], values[18], grid[2][12 * 12 + 13] = { { 0 } }; struct Pair pairs[4];
	numbersIn(b, first, kKinds[best], numbers, low, digit); for (unsigned k = 0; k < numbers; k++) values[k] = (uint8_t)colourOf(kKinds[best], low[k], digit[k]);
	for (unsigned p = 0, k = 0; p < parts; k += 2 * (kinds[p] / 4 + 1), p++) pairOf(kinds[p], values + k, &pairs[p]);
	numbersIn((Bits){ turned(b.high), turned(b.low) }, 0, weights, count, low, digit); for (unsigned k = 0; k < count; k++) grid[g.two ? k % 2 : 0][k >> g.two] = (uint8_t)weightOf(weights, low[k], digit[k]);
	const struct Seeds seeds = seedsOf(some(b, 13, 10), parts); const uint32_t spoilt = 1u << 2 | 1u << 3 | 1u << 7 | 1u << 11 | 1u << 14 | 1u << 15;
	for (unsigned y = 0; y < down; y++) for (unsigned x = 0; x < across; x++) {
		const unsigned p = parts == 1 ? 0 : partAt(&seeds, x, y, parts, across * down < 31); if (spoilt >> kinds[p] & 1) continue;
		const unsigned s = ((1024 + across / 2) / (across - 1) * x * (g.wide - 1) + 32) >> 6, t = ((1024 + down / 2) / (down - 1) * y * (g.high - 1) + 32) >> 6, fs = s & 15, ft = t & 15, at = s / 16 + t / 16 * g.wide;
		const unsigned both = (fs * ft + 8) >> 4, shares[4] = { 16 - fs - ft + both, fs - both, ft - both, both }, places[4] = { at, at + 1, at + g.wide, at + g.wide + 1 };
		for (unsigned c = 0; c < 4; c++) {
			const uint8_t *of = grid[c == alone]; unsigned w = 8; for (int k = 0; k < 4; k++) if (shares[k] != 0) w += shares[k] * of[places[k]];
			w >>= 4;
			const uint32_t one = (uint32_t)pairs[p].c[0][c], two = (uint32_t)pairs[p].c[1][c], v = ((one << 8 | (curved ? 128 : one)) * (64 - w) + (two << 8 | (curved ? 128 : two)) * w + 32) >> 6;
			to[y * across + x][c] = curved ? (float)(v >> 8) / 255 : (float)v / 65535;
		}
	}
}

bool block_pixel(uint32_t type, const uint8_t *block, uint32_t x, uint32_t y, bool curved, float out[4], const char **why)
{
	uint32_t across, down, bytes; if (!block_kind(type, &across, &down, &bytes)) { *why = "a compressed texture of a kind that is not written"; return false; }
	const unsigned n = 4 * y + x;
	out[0] = out[1] = out[2] = 0; out[3] = 1;
	switch (type) {
	case BC1: bc_colour(block, n, false, out); return true;
	case BC2: bc_colour(block + 8, n, true, out); out[3] = (float)(block[n / 2] >> 4 * (n & 1) & 15) / 15; return true;
	case BC3: bc_colour(block + 8, n, true, out); out[3] = bc_alpha(block, n); return true;
	case ETC_COLOUR: case ETC_ONE_BIT: etc_colour(block, x, y, type == ETC_ONE_BIT, out); return true;
	case ETC_ALPHA: etc_colour(block + 8, x, y, false, out); out[3] = eac(block, x, y, false, false); return true;
	case EAC_ONE: case EAC_ONE_SIGNED: out[0] = eac(block, x, y, true, type == EAC_ONE_SIGNED); return true;
	case EAC_TWO: case EAC_TWO_SIGNED: for (int k = 0; k < 2; k++) out[k] = eac(block + 8 * k, x, y, true, type == EAC_TWO_SIGNED); return true;
	default: break;
	}
	/* the pixels around are asked for next, and all of a block costs as much as one */
	static __thread struct { uint32_t type; bool curved; uint8_t from[16]; float to[144][4]; } kept[64];
	uint64_t half[2]; memcpy(half, block, 16);
	__typeof__(kept[0]) *k = &kept[(half[0] ^ half[1] * 3 ^ type) * 0x9e3779b97f4a7c15ull >> 58];
	if (k->type != type || k->curved != curved || memcmp(k->from, block, 16) != 0) { k->type = type; k->curved = curved; memcpy(k->from, block, 16); astc(block, across, down, curved, k->to); }
	memcpy(out, k->to[y * across + x], 4 * sizeof(float));
	return true;
}
