// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* qpu-run.c: qpu-run [-t<lane>] <suffix> <job>...: runs recorded compute jobs (V3DLISTS) on this Mac, one instruction of the V3D 7.1 after the other,
 * and writes what each stored to <job>.<suffix><name>.raw: a kernel's program tested without a Pi (tools/fuzz.sh sim). -t<lane>:
 * prints each instruction with what it wrote in that lane of 16.
 *
 * A vertex program for drawing or for sorting runs too, for so many vertices one after the other, 16 at a time. Its job says "vertices <how many>
 * <program> <uniforms> <1: one segment> <from> <words> <to> <words>", hexadecimal but for the first: what the GPU would put into the memory for
 * vertices on their way (VPM) is at <from>, so many words for each vertex, and what the program puts there goes to <to>. A word that it never
 * gives stays as the job has it. Both are the same words of that memory, as Mesa has it (separate_segments is false): who gives a word before he
 * reads the one that came in there reads his own. (tools/patches.m writes such jobs.)
 *
 * The threads of a SIMD group do together what V3D 7.1 has for it: a value of another thread, a bit from each, the first one's value, whether all have
 * the same one. Sums and the like Mesa's compiler makes of these.
 *
 * What it knows is what the programs of Mesa's compiler rely on. What a program may not rely on is made nonsense: registers and
 * flags at the start, results of a lookup in lanes that were off. (Flags and the hidden sum of a 32-bit product outlive a thread switch.) It keeps no time: an
 * instruction that reads a register too early is not found here. An instruction it does not know ends it.
 *
 * A fragment program runs for each pixel of a picture that is drawn over whole, 8 of 2 lines at a time, four squares of four. Its job says "pixels
 * <width> <height> <program> <uniforms> <1: one segment> <to>", and the four 32-bit floats that it gives for the first attachment go to <to>. (tools/drawjobs.py
 * writes such jobs, and those of vertices.) What comes in from the vertices is one line "varying <at> <across> <down>" for each number, in the order in which
 * the program asks for them: at pixel 0,0 and what a pixel to the right and one down add, three 32-bit floats as whole numbers in hexadecimal. As in the GPU the
 * number is a sum: what the signal brings, and what is in rf0 from the second instruction after it on.
 * And "depth <a 32-bit float>" is how deep all pixels are, for a program that asks.
 *
 * Instead, with a line "tile <render target> <8, 16, 32 or 116> <from> <to>" for each render target there is a tile: four 32-bit floats for each pixel at <from> are
 * what it holds first, as numbers from 0 to 1 of 8 bits or as 16-bit floats (116: four whole numbers of 16 bits; 32: four words as they are). The program may read them, and what it gives for the target goes to <to>.
 *
 * Of the texture unit there is what a program asks of it with a level given, or in a fragment program by the slopes in the square of four: the nearest pixel, of formats of 32-bit
 * floats and whole numbers, of RGBA8 (with a sign, too), RGBA16F and R16 (D16), wherever the sampler says that a place outside is, of 2, 3 dimensions, layers and cubes. It mixes no
 * pixels: of 32-bit floats the unit gives the nearest one too, whatever the sampler says (a V3D 7.1.10 does); of the other four, which it would
 * mix, that ends the job. Where a level's pixels are in memory is worked out by the driver's own BroadcomV3D71Tiling.m.
 * A kernel's pixels go into images of these formats too, of 2 dimensions and their layers.
 * QPURUN_EDGE=1: a picture is covered only where x >= y; the rest is left as it was. The pixels of a square of four that the edge goes through all run.
 * QPURUN_HELPERS=1: a lookup for whole squares is made for a pixel beside the edge too where it alone asks for it; without this it is not, as it is not
 * known which of the two a V3D does.
 * V3DSOFTTRACE=<file>, only with SOFTGPU: what each group of 16 pixels does, instruction by instruction: whole numbers of 32 bits, whose upper four bits say what they
 * are. 0: an instruction: which one from the program's start, and 1 << 20 if it lets another thread go on, << 21 if it takes a result, << 22 if it jumps, << 23 if it is a branch. Before it
 * what it asks for: 2: memory: 1 << 27 for a write, the words << 20, the lanes, and 16 addresses; 3: a texture: the words << 20, the lanes, the number of its record, and 16 places each across and down.
 * 1: a new group: how many squares of four, the program's address, the 16 pixels (x | y << 16), the lanes; 6: how an instruction looks that comes for the first time: 64 bits; 4: the group is through.
 * QPURUN_NAN=1: a line "NAN <x> <y>" whenever a pixel makes a float that is no number: what comes of that may differ from one program to another that is as right.
 * With SOFTGPU defined this file is a part of tools/soft/softgpu.c, which has the memory, the texture unit, the tile and
 * what comes in from the vertices.
 * With QPURUN_PART it is a part of another program (tools/late.c), which has the texture unit and main().
 * QPURUN_STRICT=1: says where an address or a word of the results was never defined, and where it came from, and where numbers are looked up at
 * a place that is no multiple of their size (here it works; what a V3D does is not known). */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "broadcom/common/v3d_device_info.h"
#include "broadcom/qpu/qpu_disasm.h"
#include "broadcom/qpu/qpu_instr.h"
#define shadow a_name_of_foundations /* which has one of the names here */
#include "BroadcomV3D71Tiling.h"
#undef shadow

enum { LANES = 16, FIFO = 64, ROWS = 128 };
#define EACH for (int l = 0; l < LANES; l++)
#define DIE(...) do { char why[500]; snprintf(why, sizeof(why), __VA_ARGS__); fprintf(stderr, "qpu-run: %s: %s\n", s_job, why); return false; } while (0) /* (in one piece: several run at a time) */
static const char *s_job;
#ifdef SOFTGPU
enum { STEPS = 1000000000 }; /* until a job is said to have no end: whole pictures */
#else
enum { STEPS = 20000000 };
#endif
static bool s_says, s_strict, s_edge, s_helpers; static int s_lane, s_undefined;
static const struct v3d_device_info device = { .ver = 71, .rev = 10, .qpu_count = 16, .has_accumulators = false };

static uint8_t outside[32];
static bool strayed; static uint32_t stray;
#ifdef SOFTGPU
static uint8_t *at(uint32_t a, unsigned bytes);
static uint32_t *shadow(uint32_t a) { static uint32_t none; (void)a; none = 0; return &none; }
#else
/* ---- the job's memory: 4 GB by pages of 64 KB */
static uint8_t *pages[65536];
static uint8_t *at(uint32_t a, unsigned bytes)
{
	if (pages[a >> 16] == NULL || (a & 0xffff) + bytes > 0x10000) { if (!strayed) stray = a; strayed = true; memset(outside, 0, 8); return outside; }
	return pages[a >> 16] + (a & 0xffff);
}
/* beside each word, where its value came from if nobody defined it; as in struct batch */
static uint32_t *shadows[65536], beside;
static uint32_t *shadow(uint32_t a)
{
	if (shadows[a >> 16] == NULL) shadows[a >> 16] = calloc(16384, 4);
	return shadows[a >> 16] != NULL ? &shadows[a >> 16][(a & 0xffff) / 4] : &beside;
}
#endif
static uint32_t word(uint32_t a) { uint32_t w; memcpy(&w, at(a, 4), 4); return w; }
/* What a word is, by the instruction that made it: for whoever compares two GPUs' results (tools/visit). BITS: whole numbers, or nobody knows */
enum number { BITS, FLOATS32, FLOATS16, UNORMS8, UNORMS1010102, FLOATS111110 };
#ifdef SOFTGPU
static void numbers_at(uint32_t a, unsigned bytes, enum number what); static enum number number_at(uint32_t a);
struct BroadcomV3D71Level;
static void picture_at(uint32_t a, const struct BroadcomV3D71Level *m, uint32_t type);
#else
static void numbers_at(uint32_t a, unsigned bytes, enum number what) { (void)a; (void)bytes; (void)what; }
static enum number number_at(uint32_t a) { (void)a; return BITS; }
#endif
static uint32_t noise(void) { static uint32_t x = 0x9e3779b9; x ^= x << 13; x ^= x >> 17; x ^= x << 5; return x; }

struct batch {
	uint32_t rf[64][LANES], rtop[LANES], fifo[FIFO][LANES], data[16][LANES], unifa, up, ip, tidx;
	bool a[LANES], b[LANES], on[LANES];
	/* where a value comes from that nobody defined: 0: it is defined; below 256: 1 + the register at the start; else the instruction that read
	 * a result of a lookup in a lane that was off */
	uint32_t un[64][LANES], un_up[64][LANES] /* the lower half of a register, and the upper one: an instruction may write one of them and leave the other */, un_a[LANES], un_b[LANES], un_top[LANES], un_fifo[FIFO][LANES], un_data[16][LANES];
	uint8_t of[64][LANES], of_data[16][LANES], of_fifo[FIFO][LANES], of_now[LANES]; /* enum number, beside each value; of_now: of what goes to a special register */
	unsigned first, last, datas;            /* of the fifo; words for the next store */
	int to_switch, to_jump, switches;       /* instructions until then, -1: none */
	bool locked, ends, meets, waits, done, was_switch;
	uint32_t jump_ip, jump_up;
	uint32_t tmuc[8]; unsigned tmucs;       /* what the next sample is of: up to three words */
	uint32_t place[8][LANES]; uint32_t placed; /* and where: a row for each of the registers from TMUT on, a bit if it is there */
	/* vertices: a row for each word, what comes in and what goes out; and the rows that there are */
	uint32_t in[ROWS][LANES], out[ROWS][LANES], un_out[ROWS][LANES]; bool given[ROWS][LANES];
	uint32_t in_rows, out_rows;
	/* a fragment program: where the lanes' pixels are, and the words that it gave for the tile */
	bool square[LANES];     /* `on`, and of a picture also a pixel beside an edge that runs along for the others of its square of four */
	/* and with a tile: what it held and what it gets, and the rest of what was asked for last, reading [0] and writing [1] */
	uint32_t held[8][4][4][LANES], made[8][4][4][LANES]; bool is_made[8]; uint32_t asked[2], asked_at[2], asked_words[2]; /* for each target, sample and channel; one sample: the first */
	bool gone[LANES];       /* given up by the program: the tile keeps what it has */
	/* a tile of four samples for each pixel; of which sample alone the program runs, less 1, or 0: of the pixel; and the samples of a lane that are not covered, or were given up, a bit for each */
	bool many; int own; uint8_t bare[LANES];
	/* numbers from the vertices: the part of each that goes with w, and the part that does not; how many there are and how many were asked for, and the second
	 * part on its way to rf0. And a depth of the program's own */
	uint32_t vary[64][2][LANES], c_now[LANES], c_next[LANES], z[LANES]; unsigned varies, varied; int c_waits; bool is_deep;
	int facing;             /* of a picture's triangle: 1 forward, 2 away, 0 if nobody said */
	bool paints; int32_t px[LANES], py[LANES]; uint32_t tile[4][LANES], un_tile[4][LANES], tiles;
};

/* Where a pixel's four samples are, in 64ths of it from its left upper corner: Mesa's v3d_get_sample_position() (v3d_context.c) and ntq_get_sample_offset() (nir_to_vir.c) */
static const int s_places[4][2] = { { 24, 8 }, { 56, 24 }, { 8, 40 }, { 40, 56 } };

static float f32(uint32_t x) { float f; memcpy(&f, &x, 4); return f; }
static uint32_t u32(float f) { uint32_t x; memcpy(&x, &f, 4); return x; }
static float half_of(uint32_t x) { uint16_t h = (uint16_t)x; _Float16 f; memcpy(&f, &h, 2); return (float)f; }
/* As an operand's unpacking makes a float of it: of every NaN the same one (measured on a V3D 7.1.10 with tools/halves.m; tools/widens.m says the same number of NaNs of a 7.1.7) */
static uint32_t widened(uint32_t x) { const float f = half_of(x); return f != f ? 0x7fc00000 : u32(f); }
/* A half float as one without a sign and with fewer digits, rounded to the nearest, to an even one between two */
static uint32_t small_of(uint32_t half, int digits)
{
	const uint32_t less = 10 - digits, h = half & 0x7fff, top = 31u << digits;
	if (h > 0x7c00) return top | 1;
	if (half & 0x8000) return 0;
	const uint32_t cut = h >> less, rest = h & ((1u << less) - 1), middle = 1u << (less - 1);
	return cut + (rest > middle || (rest == middle && (cut & 1)));
}
static bool s_halves_cut; /* V3DSOFTODD, ODD_HALVES */
static uint32_t to_half(float f) { _Float16 h = (_Float16)f; uint16_t x; memcpy(&x, &h, 2); return s_halves_cut && fabsf((float)h) > fabsf(f) ? x - 1u : x; }

static bool s_cuts; /* a number becomes a half as Apple's GPUs store a pixel, cut, and not the nearest one */
static uint32_t packed_half(float f)
{
	const uint32_t h = to_half(f);
	return s_cuts && fabsf(half_of(h)) > fabsf(f) ? h - 1 : h;
}

static bool s_zeros_stay; /* V3DSOFTODD, ODD_NOUGHTS */
static bool unpack(uint32_t *x, enum v3d_qpu_input_unpack how)
{
	const uint32_t v = *x;
	switch (how) {
	case V3D_QPU_UNPACK_NONE: return true;
	case V3D_QPU_UNPACK_ABS: *x = v & 0x7fffffff; return true;
	case V3D_QPU_UNPACK_L: *x = widened(v); return true;
	case V3D_QPU_UNPACK_H: *x = widened(v >> 16); return true;
	case V3D71_QPU_UNPACK_SAT: if (v == 0x80000000 && s_zeros_stay) return true; *x = u32(fminf(fmaxf(f32(v), 0), 1)); return true;
	case V3D71_QPU_UNPACK_NSAT: *x = u32(fminf(fmaxf(f32(v), -1), 1)); return true;
	case V3D71_QPU_UNPACK_MAX0: if (v == 0x80000000 && s_zeros_stay) return true; *x = u32(fmaxf(f32(v), 0)); return true;
	case V3D_QPU_UNPACK_REPLICATE_32F_16: *x = to_half(f32(v)) * 0x10001; return true;
	case V3D_QPU_UNPACK_REPLICATE_L_16: *x = (v & 0xffff) * 0x10001; return true;
	case V3D_QPU_UNPACK_REPLICATE_H_16: *x = (v >> 16) * 0x10001; return true;
	case V3D_QPU_UNPACK_SWAP_16: *x = v << 16 | v >> 16; return true;
	case V3D_QPU_UNPACK_UL: *x = v & 0xffff; return true;
	case V3D_QPU_UNPACK_UH: *x = v >> 16; return true;
	case V3D_QPU_UNPACK_IL: *x = (uint32_t)(int32_t)(int16_t)v; return true;
	case V3D_QPU_UNPACK_IH: *x = (uint32_t)((int32_t)v >> 16); return true;
	}
	return false;
}

/* V3DSOFTODD: a V3D that calculates otherwise than this one where a real one may too, a sum of these. Two programs that are to give the same bytes on any V3D give the same ones on each of them, so that a number
 * which a compiler has worked out beforehand on its own processor shows (tools/coversrandom.sh, ODD). ROOTS: logarithms, powers of two, reciprocals, roots and sines are a step off where the result is
 * not a float, by the number that goes in; and take subnormal numbers for 0, as measured. NOUGHTS: limits of an operand leave -0 as it is. ORDER: -0 is less than 0 in comparisons too. SMALL: comparisons
 * take subnormal numbers for 0. NANS: such a function of what is no number is that number with a sign. HALVES: a float becomes a half by cutting. WHOLE: a whole number becomes a float by cutting, too.
 * SIGNS: what is no number is stored as the most that a target holds, and as 0 if it has a sign; and it becomes the largest whole number, or the least */
enum { ODD_ROOTS = 1, ODD_NOUGHTS = 2, ODD_ORDER = 4, ODD_SMALL = 8, ODD_NANS = 16, ODD_HALVES = 32, ODD_WHOLE = 64, ODD_SIGNS = 128 };
static unsigned s_odd;
static uint32_t rough(uint32_t a, double (*right)(double))
{
	if ((s_odd & ODD_ROOTS) && (a & 0x7f800000) == 0) a &= 0x80000000;
	const double wanted = right(f32(a)); const float near = (float)wanted;
	if (near != near) return s_odd & ODD_NANS ? 0xffc00000 : u32(near);
	if (!(s_odd & ODD_ROOTS) || isinf(near) || (double)near == wanted || near == 0) return u32(near);
	return (a * 0x9e3779b1u >> 29 & 1) != 0 ? u32(nextafterf(near, wanted > near ? INFINITY : -INFINITY)) : u32(near);
}
static double one_by(double x) { return 1 / x; }
static double one_by_root(double x) { return 1 / sqrt(x); }
static double half_turns(double x) { return sin(x * 3.14159265358979); }
static int32_t ordered(uint32_t a) { return (a & 0x7fffffff) == 0 ? (a != 0 ? -1 : 0) : 0; } /* two zeros, one before the other */
static float cut(double whole) { const float f = (float)whole; return !(s_odd & ODD_WHOLE) || fabs((double)f) <= fabs(whole) ? f : nextafterf(f, 0); }
/* Where a register's value comes from if nobody defined it, for an operand that takes all of it or one half */
static uint32_t unknown_of(const struct batch *t, unsigned reg, int l, enum v3d_qpu_input_unpack how)
{
	const uint32_t low = t->un[reg & 63][l], up = t->un_up[reg & 63][l];
	switch (how) {
	case V3D_QPU_UNPACK_L: case V3D_QPU_UNPACK_REPLICATE_L_16: case V3D_QPU_UNPACK_UL: case V3D_QPU_UNPACK_IL: return low;
	case V3D_QPU_UNPACK_H: case V3D_QPU_UNPACK_REPLICATE_H_16: case V3D_QPU_UNPACK_UH: case V3D_QPU_UNPACK_IH: return up;
	default: return low != 0 ? low : up;
	}
}
static void all_known(struct batch *t, unsigned reg) { memset(t->un[reg & 63], 0, sizeof(t->un[0])); memset(t->un_up[reg & 63], 0, sizeof(t->un_up[0])); }

/* What an operation makes, and its carry */
struct made { uint32_t r; bool c, is_float; };
static bool s_nan;
static uint32_t float_to_int(float f) { return isnan(f) ? (s_odd & ODD_SIGNS ? 0x7fffffffu + (u32(f) >> 31) : 0) : f >= 2147483648.0f ? 0x7fffffff : f <= -2147483648.0f ? 0x80000000 : (uint32_t)(int32_t)f; }
static uint32_t float_to_uint(float f) { return isnan(f) && (s_odd & ODD_SIGNS) && u32(f) >> 31 == 0 ? 0xffffffff : isnan(f) || f <= 0 ? 0 : f >= 4294967296.0f ? 0xffffffff : (uint32_t)f; }

static bool add_op(const struct batch *t, enum v3d_qpu_add_op op, uint32_t a, uint32_t b, int l, struct made *m)
{
	const float x = f32(a), y = f32(b);
#define I(e) m->r = (uint32_t)(e); return true
#define F(e) m->r = u32(e); m->is_float = true; return true
#define N(e) do { const float n = (e); m->r = n != n ? 0x7fc00000 : u32(n); m->is_float = true; return true; } while (0) /* every NaN that is calculated is the same one too: not_written_in_parts of tools/halves.m on a 7.1.10 */
	switch (op) {
	case V3D_QPU_A_NOP: return true;
	case V3D_QPU_A_FADD: case V3D_QPU_A_FADDNF: N(x + y);
	case V3D_QPU_A_FSUB: N(x - y);
	case V3D_QPU_A_FMIN: F(isnan(x) ? y : isnan(y) ? x : fminf(x, y));
	case V3D_QPU_A_FMAX: F(isnan(x) ? y : isnan(y) ? x : fmaxf(x, y));
	case V3D_QPU_A_FCMP:
		if ((s_odd & (ODD_ORDER | ODD_SMALL)) != 0 && x == x && y == y) {
			const uint32_t p = s_odd & ODD_SMALL && (a & 0x7f800000) == 0 ? a & 0x80000000 : a, q = s_odd & ODD_SMALL && (b & 0x7f800000) == 0 ? b & 0x80000000 : b;
			const int d = f32(p) < f32(q) ? -1 : f32(p) > f32(q) ? 1 : s_odd & ODD_ORDER ? ordered(p) - ordered(q) : 0;
			m->c = d <= 0; m->r = d == 0 ? 0 : d < 0 ? 0xbf800000 : 0x3f800000; return true;
		}
		m->c = x <= y; m->r = x == y ? 0 : x < y ? 0xbf800000 : 0x3f800000; return true;
	case V3D_QPU_A_ADD: m->c = a + b < a; I(a + b);
	case V3D_QPU_A_SUB: m->c = a < b; I(a - b);
	case V3D_QPU_A_MIN: m->c = (int32_t)a > (int32_t)b; I((int32_t)a < (int32_t)b ? a : b);
	case V3D_QPU_A_MAX: m->c = (int32_t)a > (int32_t)b; I((int32_t)a > (int32_t)b ? a : b);
	case V3D_QPU_A_UMIN: m->c = a > b; I(a < b ? a : b);
	case V3D_QPU_A_UMAX: m->c = a > b; I(a > b ? a : b);
	case V3D_QPU_A_SHL: I(a << (b & 31));
	case V3D_QPU_A_SHR: I(a >> (b & 31));
	case V3D_QPU_A_ASR: I((int32_t)a >> (b & 31));
	case V3D_QPU_A_ROR: I((b & 31) == 0 ? a : a >> (b & 31) | a << (32 - (b & 31)));
	case V3D_QPU_A_AND: I(a & b);
	case V3D_QPU_A_OR: I(a | b);
	case V3D_QPU_A_XOR: I(a ^ b);
	case V3D_QPU_A_NOT: I(~a);
	case V3D_QPU_A_NEG: I(0 - a);
	case V3D_QPU_A_MOV: I(a);
	case V3D_QPU_A_FMOV: F(x);
	case V3D_QPU_A_VADD: I(((a + b) & 0xffff) | ((a >> 16) + (b >> 16)) << 16);
	case V3D_QPU_A_VSUB: I(((a - b) & 0xffff) | ((a >> 16) - (b >> 16)) << 16);
	case V3D_QPU_A_VFPACK: I(packed_half(x) | packed_half(y) << 16);
	case V3D_QPU_A_VPACK: I((a & 0xffff) | b << 16);
	case V3D_QPU_A_V10PACK: I((a & 1023) | (a >> 16 & 1023) << 10 | (b & 1023) << 20 | (b >> 16 & 3) << 30);
	case V3D_QPU_A_V11FPACK: I(small_of(a & 0xffff, 6) | small_of(a >> 16, 6) << 11 | small_of(b & 0xffff, 5) << 22);
	case V3D_QPU_A_V8PACK: I((a & 0xff) | (a >> 16 & 0xff) << 8 | (b & 0xff) << 16 | (b >> 16 & 0xff) << 24);
	case V3D_QPU_A_FROUND: F(rintf(x));
	case V3D_QPU_A_FTRUNC: F(truncf(x));
	case V3D_QPU_A_FFLOOR: F(floorf(x));
	case V3D_QPU_A_FCEIL: F(ceilf(x));
	case V3D_QPU_A_FTOIN: I(float_to_int(rintf(x)));
	case V3D_QPU_A_FTOIZ: I(float_to_int(truncf(x)));
	case V3D_QPU_A_FTOUZ: I(float_to_uint(truncf(x)));
	case V3D_QPU_A_ITOF: F(cut((int32_t)a));
	case V3D_QPU_A_UTOF: F(cut(a));
	case V3D_QPU_A_CLZ: I(a == 0 ? 32 : __builtin_clz(a));
	case V3D_QPU_A_RECIP: if (s_odd) { m->is_float = true; I(rough(a, one_by)); } F(1 / x);
	case V3D_QPU_A_RSQRT: case V3D_QPU_A_RSQRT2: if (s_odd) { m->is_float = true; I(rough(a, one_by_root)); } F(1 / sqrtf(x));
	case V3D_QPU_A_EXP: if (s_odd) { m->is_float = true; I(rough(a, exp2)); } F(exp2f(x));
	case V3D_QPU_A_LOG: if (s_odd) { m->is_float = true; I(rough(a, log2)); } F(log2f(x));
	case V3D_QPU_A_SIN: if (s_odd) { m->is_float = true; I(rough(a, half_turns)); } F(sinf(x * 3.14159265358979f));
	case V3D_QPU_A_EIDX: I(l);
	case V3D_QPU_A_TIDX: I(t->tidx);
	case V3D_QPU_A_XCD: if (!t->paints) return false; I(t->px[l]);
	case V3D_QPU_A_YCD: if (!t->paints) return false; I(t->py[l]);
	case V3D_QPU_A_FXCD: if (!t->paints) return false; F((float)t->px[l] + (t->own == 0 ? 0.5f : (float)s_places[t->own - 1][0] / 64)); /* (a program for a sample is told where that lies: Mesa's load_sample_pos) */
	case V3D_QPU_A_FYCD: if (!t->paints) return false; F((float)t->py[l] + (t->own == 0 ? 0.5f : (float)s_places[t->own - 1][1] / 64));
	case V3D_QPU_A_MSF: I(t->on[l] && !t->gone[l] ? 0xf & ~t->bare[l] : 0);
	case V3D_QPU_A_SAMPID: if (t->own == 0 && t->many) return false; I(t->own == 0 ? 0 : t->own - 1); /* (in a pass of one sample there is only the first) */
	/* how many samples an alpha covers: known of a V3D 7.1.10 for 0, 0.25, 0.48, 0.73 and 1, which are none to four of them (the scenes cover4 and onecover4 of tools/scenes.m). Which ones is not
	 * known, nor where between those numbers one more is taken: here the first ones, and at the half */
	case V3D_QPU_A_FTOC: if (!t->many) return false; I((1u << (int)floorf((x > 0 ? fminf(x, 1) : 0) * 4 + 0.5f)) - 1);
	case V3D_QPU_A_BARRIERID: I(0);
	case V3D_QPU_A_REVF: if (t->facing == 0) return false; I(t->facing == 2);
	case V3D_QPU_A_TMUWT: case V3D_QPU_A_VPMWT: return true;
	case V3D_QPU_A_LDVPMV_IN: if (a >= t->in_rows) return false; I(t->in[a][l]);
	case V3D_QPU_A_STVPMV: if (a >= t->out_rows) return false; I(b);
	case V3D_QPU_A_VFLA: I(t->a[l] ? 0x3c003c00 : 0);
	case V3D_QPU_A_VFLNA: I(t->a[l] ? 0 : 0x3c003c00);
	case V3D_QPU_A_VFLB: I(t->b[l] ? 0x3c003c00 : 0);
	case V3D_QPU_A_VFLNB: I(t->b[l] ? 0 : 0x3c003c00);
	default: return false;
	}
}

static bool mul_op(struct batch *t, enum v3d_qpu_mul_op op, uint32_t a, uint32_t b, int l, bool counts, struct made *m)
{
	switch (op) {
	case V3D_QPU_M_NOP: return true;
	case V3D_QPU_M_ADD: m->c = a + b < a; I(a + b);
	case V3D_QPU_M_SUB: m->c = a < b; I(a - b);
	/* the hidden sum: every lane of it changes, whatever the condition says of the result */
	case V3D_QPU_M_MULTOP: m->r = t->rtop[l] = ((a >> 24) * (b & 0xffffff) + (b >> 24) * (a & 0xffffff)) << 24; (void)counts; return true;
	case V3D_QPU_M_UMUL24: case V3D_QPU_M_UMUL24_RTOP0: m->r = (a & 0xffffff) * (b & 0xffffff) + t->rtop[l]; t->rtop[l] = 0; return true;
	case V3D_QPU_M_SMUL24: I(((int32_t)(a << 8) >> 8) * ((int32_t)(b << 8) >> 8));
	case V3D_QPU_M_FMUL: N(f32(a) * f32(b));
	case V3D_QPU_M_FMOV: F(f32(a));
	case V3D_QPU_M_MOV: I(a);
	case V3D_QPU_M_VFMUL: I(to_half(half_of(a) * half_of(b)) | to_half(half_of(a >> 16) * half_of(b >> 16)) << 16);
	/* two halves as whole numbers of 8 bits, each in 16 */
	case V3D_QPU_M_FTOUNORM16: I((uint32_t)rintf(fminf(fmaxf(f32(a), 0), 1) * 65535));
	case V3D_QPU_M_FTOSNORM16: I((uint32_t)(int32_t)rintf(fminf(fmaxf(f32(a), -1), 1) * 32767) & 0xffff);
	case V3D_QPU_M_FUNPACKUNORMLO: F((float)(a & 0xffff) / 65535);
	case V3D_QPU_M_FUNPACKUNORMHI: F((float)(a >> 16) / 65535);
	case V3D_QPU_M_FUNPACKSNORMLO: F(fmaxf((float)(int16_t)a / 32767, -1));
	case V3D_QPU_M_FUNPACKSNORMHI: F(fmaxf((float)(int16_t)(a >> 16) / 32767, -1));
	case V3D_QPU_M_VFTOUNORM8: I((uint32_t)rintf(fminf(fmaxf(half_of(a), 0), 1) * 255) | (uint32_t)rintf(fminf(fmaxf(half_of(a >> 16), 0), 1) * 255) << 16);
	case V3D_QPU_M_VFTOUNORM10LO: I((uint32_t)rintf(fminf(fmaxf(half_of(a), 0), 1) * 1023) | (uint32_t)rintf(fminf(fmaxf(half_of(a >> 16), 0), 1) * 1023) << 16);
	case V3D_QPU_M_VFTOUNORM10HI: I((uint32_t)rintf(fminf(fmaxf(half_of(a), 0), 1) * 1023) | (uint32_t)rintf(fminf(fmaxf(half_of(a >> 16), 0), 1) * 3) << 16);
	case V3D_QPU_M_VFTOSNORM8: I(((uint32_t)(int32_t)rintf(fminf(fmaxf(half_of(a), -1), 1) * 127) & 0xffff) | (uint32_t)(int32_t)rintf(fminf(fmaxf(half_of(a >> 16), -1), 1) * 127) << 16);
	default: return false;
	}
}

static bool holds(const struct batch *t, enum v3d_qpu_cond cond, int l)
{
	return cond == V3D_QPU_COND_NONE || (cond == V3D_QPU_COND_IFA ? t->a[l] : cond == V3D_QPU_COND_IFB ? t->b[l] : cond == V3D_QPU_COND_IFNA ? !t->a[l] : !t->b[l]);
}

/* V3DSOFTTRACE */
static FILE *s_trace; static uint32_t s_trace_from; static uint8_t *s_traced; /* of the program at s_trace_from: whether an instruction was told */
enum { TRACED = 1 << 20 };
static void trace_ask(uint32_t what, const bool active[LANES], const uint32_t *more, unsigned rows)
{
	if (s_trace == NULL) return;
	EACH what |= (uint32_t)active[l] << l;
	fwrite(&what, 4, 1, s_trace); fwrite(more, 4, rows, s_trace);
}
static void trace_step(uint32_t ip, uint64_t packed, bool switches, bool takes, bool jumps, bool branch)
{
	if (s_trace == NULL) return;
	const uint32_t n = (ip - s_trace_from) / 8;
	if (n >= TRACED) return;
	if (!s_traced[n]) { const uint32_t look[3] = { 6u << 28 | n, (uint32_t)packed, (uint32_t)(packed >> 32) }; fwrite(look, 4, 3, s_trace); s_traced[n] = 1; }
	const uint32_t what = n | (uint32_t)switches << 20 | (uint32_t)takes << 21 | (uint32_t)jumps << 22 | (uint32_t)branch << 23;
	fwrite(&what, 4, 1, s_trace);
}

/* A lookup of plain memory for all lanes at once: a load, a store of the words waiting, or an atomic */
static void undefined(struct batch *t, uint32_t from, int l, const char *what)
{
	static uint32_t told; if (from == 0 || !s_strict || told == t->ip + 1) return;
	told = t->ip + 1; s_undefined++;
	printf("%s: at %x batch %u lane %d %s that came ", s_job, t->ip - 8, t->tidx, l, what);
	if (from < 256) printf("from rf%u, never written\n", from - 1); else printf("from the lookup read at %x while its lane was off\n", from);
}

static void misplaced(struct batch *t, uint32_t address, uint32_t bytes)
{
	static uint32_t told; if ((address & (bytes - 1)) == 0 || !s_strict || told == t->ip + 1) return;
	told = t->ip + 1; s_undefined++;
	printf("%s: at %x a lookup of %u bytes at %x, which is no multiple of that\n", s_job, t->ip - 8, bytes, address);
}

/* Word w of a vector. One that goes beyond 16 bytes reads on: Mesa's comment says that it goes on at their start, but a V3D 7.1.10 reads on,
 * as kernels of tools/functions.py show, and writes on (tools/vectors.m). */
static uint32_t part_of(uint32_t address, unsigned w) { return address + 4 * w; }
static unsigned long s_lookups, s_words; /* of memory; and the words that these bring or take, for one thread */
/* The lines of 64 bytes that the 16 lanes of a lookup touch: neighbours that read neighbours cost a V3D 14 clocks for all 16, lanes that each touch another line
 * 86 out of the second cache and 1,010 out of memory (tools/clocks.m on a V3D 7.1.10) */
static unsigned long s_lines, *s_lines_at; static uint32_t s_from; /* QPURUN_STEPS=2: and for each instruction, from the first on */
enum { MOST_TIMES = 65536 };
static void count_lines(uint32_t ip, const uint32_t address[LANES], const bool active[LANES])
{
	unsigned lines = 0;
	EACH {
		bool seen = !active[l];
		for (int k = 0; k < l && !seen; k++) seen = active[k] && address[k] / 64 == address[l] / 64;
		lines += !seen;
	}
	s_lines += lines; if (s_lines_at != NULL && ip >= s_from && (ip - s_from) / 8 < MOST_TIMES) s_lines_at[(ip - s_from) / 8] += lines;
}
/* The lanes that may write into memory: not the pixels that the program has given up. Mesa counts on the GPU for that: it asks for the mask of pixels at each write (ntq_emit_tmu_general() of
 * nir_to_vir.c, v3d_vir_emit_image_load_store() of v3d_tex.c), and looks itself for those pixels only where a group's threads work together */
static const bool *may_write(const struct batch *t, const bool active[LANES], bool to[LANES])
{
	EACH to[l] = active[l] && !t->gone[l];
	return to;
}

/* What an atomic operation makes of a word, in memory or of a texture: of the one or two numbers given, or of none */
static bool changed(const struct batch *t, unsigned op, uint32_t was, int l, uint32_t *now)
{
	const uint32_t d = t->data[0][l];
	if (t->datas == 0) {
		if (op == 8) *now = was + 1; else if (op == 9) *now = was - 1; else if (op == 10) *now = ~was; else DIE("a lookup that is not written: operation %u without a number", op);
		return true;
	}
	switch (op) {
	case 0: *now = was + d; return true;
	case 1: *now = was - d; return true;
	case 2: *now = d; return true;
	case 3: *now = was == d ? t->data[1][l] : was; return true;    /* the wanted number first */
	case 4: *now = was < d ? was : d; return true;
	case 5: *now = was > d ? was : d; return true;
	case 6: *now = (int32_t)was < (int32_t)d ? was : d; return true;
	case 7: *now = (int32_t)was > (int32_t)d ? was : d; return true;
	case 8: *now = was & d; return true;
	case 9: *now = was | d; return true;
	case 10: *now = was ^ d; return true;
	default: DIE("operation %u with a number", op);
	}
}

static bool lookup(struct batch *t, const uint32_t address[LANES], const uint32_t un[LANES], const bool active[LANES], const bool wanted[LANES], uint32_t config)
{
	const unsigned op = config >> 3 & 15, type = config & 7;
	if (config >> 8 != 0xffffff) DIE("a lookup of a kind that is not written: %08x", config);
	bool whole[LANES], kept[LANES];
	if (t->paints && (op != 15 || t->datas != 0)) active = may_write(t, active, kept);
	if (t->paints && !(config >> 7 & 1)) {  /* for all four of a square as soon as it is for one */
		EACH whole[l] = active[l & ~3] || active[(l & ~3) + 1] || active[(l & ~3) + 2] || active[(l & ~3) + 3] || (s_helpers && wanted[l] && t->square[l]);
		active = whole;
	}
	if (s_says) printf(" {operation %u type %u%s, %u words given, %u results wait}", op, type, config >> 7 & 1 ? "" : " for squares", t->datas, t->last - t->first);
	const unsigned words = type >= 2 && type <= 4 ? type : 1; s_lookups++; s_words += words; count_lines(t->ip - 8, address, active);
	trace_ask(2u << 28 | (uint32_t)(op != 15 || t->datas != 0) << 27 | words << 20, active, address, LANES);
	const unsigned bytes = type == 0 || type == 5 ? 1 : type == 1 || type == 6 ? 2 : 4;
	EACH if (active[l]) misplaced(t, address[l], op == 15 ? bytes : 4);
	if (op == 15 && t->datas != 0) {
		if (t->datas != words) DIE("a store of %u words with %u", words, t->datas);
		EACH if (active[l]) {
			undefined(t, un[l], l, "stores at an address");
			for (unsigned w = 0; w < words; w++) { uint32_t *from = shadow(part_of(address[l], w)); if (bytes == 4 || t->un_data[w][l] != 0) *from = t->un_data[w][l]; }
		}
		EACH if (active[l]) for (unsigned w = 0; w < words; w++) { memcpy(at(part_of(address[l], w), bytes), &t->data[w][l], bytes); numbers_at(part_of(address[l], w), bytes, t->of_data[w][l]); }
		t->datas = 0;
		return true;
	}
	if (t->last - t->first + words > FIFO) DIE("too many results wait");
	EACH {
		uint32_t got[4] = { noise(), noise(), noise(), noise() };
		if (active[l] && op == 15) {
			for (unsigned w = 0; w < words; w++) { got[w] = 0; memcpy(&got[w], at(part_of(address[l], w), bytes), bytes); }
			if (type == 0) got[0] = (uint32_t)(int32_t)(int8_t)got[0];
			if (type == 1) got[0] = (uint32_t)(int32_t)(int16_t)got[0];
		} else if (active[l]) {
			uint32_t was = word(address[l]), now = was;
			if (!changed(t, op, was, l, &now)) return false;
			memcpy(at(address[l], 4), &now, 4); numbers_at(address[l], 4, BITS);
			got[0] = was;
		}
		for (unsigned w = 0; w < (op == 15 ? words : 1); w++) { t->fifo[(t->last + w) % FIFO][l] = got[w]; t->un_fifo[(t->last + w) % FIFO][l] = !active[l] ? 1u << 31 : un[l] != 0 ? un[l] : *shadow(part_of(address[l], w)); t->of_fifo[(t->last + w) % FIFO][l] = active[l] && op == 15 ? number_at(part_of(address[l], w)) : BITS; }
		if (active[l] && op != 15) { undefined(t, un[l], l, "changes a word at an address"); if (t->datas != 0 && t->un_data[0][l] != 0) *shadow(address[l]) = t->un_data[0][l]; }
	}
	t->last += op == 15 ? words : 1;
	t->datas = 0;
	return true;
}

/* ---- the texture unit */
static uint32_t field(const uint8_t *record, unsigned start, unsigned size)
{
	uint32_t v = 0;
	for (unsigned k = 0; k < size; k++) v |= (uint32_t)(record[(start + k) / 8] >> (start + k) % 8 & 1) << k;
	return v;
}

/* The pixel that a place outside is, by the sampler's word for it; -1: the border */
static int32_t wrapped(int32_t i, int32_t size, uint32_t how)
{
	const int32_t twice = ((i % (2 * size)) + 2 * size) % (2 * size);
	switch (how) {
	case 0: return twice % size;                                    /* repeat */
	case 1: return i < 0 ? 0 : i >= size ? size - 1 : i;            /* clamp */
	case 2: return twice < size ? twice : 2 * size - 1 - twice;     /* mirror */
	case 3: return i < 0 || i >= size ? -1 : i;                     /* border */
	default: i = i < 0 ? -1 - i : i; return i >= size ? size - 1 : i; /* mirror once */
	}
}

static const struct { uint8_t type, bytes, channels; } s_kinds[] = {
	{ 4, 4, 4 }, { 5, 4, 4 }, { 10, 2, 1 }, { 18, 8, 4 }, { 23, 4, 1 }, { 29, 4, 1 }, { 30, 8, 2 }, { 31, 16, 4 }, { 108, 4, 1 }, { 109, 4, 1 }, { 110, 8, 2 }, { 111, 8, 2 }, { 112, 16, 4 }, { 113, 16, 4 } };

/* The level that the slopes ask for, from the places of a lane's square: of a level 0 of these sizes, the most pixels along
 * one axis that one pixel across or one down goes, and not the length of a slanting way: so a V3D 7.1.10 has it (tools/visit, SceneKit's pictures). (On a cube all by the
 * face of the square's first; of a V3D that is not known.) */
static float level_of(const struct batch *t, int l, const float at[LANES][3], const int32_t size[3], int axes, bool cube)
{
	const int first = l & ~3; float p[3][3], longest = 0;
	const float ax = fabsf(at[first][0]), ay = fabsf(at[first][1]), az = fabsf(at[first][2]);
	const int axis = ax >= ay && ax >= az ? 0 : ay >= az ? 1 : 2;
	for (int n = 0; n < 3; n++) for (int k = 0; k < axes; k++) p[n][k] = at[first + n][k] / (cube ? 2 * fabsf(at[first + n][axis]) : 1);
	for (int n = 1; n < 3; n++) for (int k = 0; k < axes; k++) if (!cube || k != axis) longest = fmaxf(longest, fabsf(p[n][k] - p[0][k]) * (float)size[cube ? 0 : k]);
	(void)t; return log2f(longest);
}

#ifdef SOFTGPU
static void one_level(const uint8_t *record, uint32_t bytes, struct BroadcomV3D71Miptree *tree); /* the way of the first level, if the texture's record says it */
#endif
static const char *s_held_job; /* whose picture sample() keeps a copy of; NULL: none, for it was written */

/* The bytes of a pixel of a texture's type that a program can store; 0: it cannot */
static unsigned stored_bytes(uint32_t type)
{
	static const uint8_t of[] = { 1, 1, 2, 2, 4, 4, 2, 0, 0, 4, 2, 2, 4, 4, 8, 8, 2, 4, 8, 4, 4, 0, 0, 0, 0, 0, 0, 0, 0, 4, 8, 16 }, whole[] = { 1, 1, 2, 2, 4, 4, 2, 2, 4, 4, 8, 8, 4, 4, 8, 8, 16, 16, 4 };
	return type < sizeof(of) ? of[type] : type >= 96 && type - 96 < sizeof(whole) ? whole[type - 96] : 0;
}

/* The elements of a buffer, in the way of a texture's levels: one after the other, whose number has 14 bits in the width and the rest in the height. So is what is looked up by one
 * number alone (Mesa's V3D compiler gives a second one for all but one-dimensional textures, which v3dv keeps in lines) */
static uint32_t line_of(struct BroadcomV3D71Miptree *tree, uint32_t width, uint32_t height, uint32_t bytes)
{
	const uint32_t count = width | height << 14;
	*tree = (struct BroadcomV3D71Miptree){ .pixelBytes = bytes, .levels = 1, .layers = 1, .bytes = count * bytes,
		.level[0] = { .width = count, .height = 1, .depth = 1, .stride = count * bytes, .paddedHeight = 1, .size = count * bytes } };
	return count;
}
static void move_one(const struct BroadcomV3D71Level *m, unsigned bytes, uint32_t x, uint32_t y, uint8_t *pixel, uint8_t *picture, bool in)
{
	if (m->tiling != kBroadcomV3D71Raster) BroadcomV3D71MoveRect(m, bytes, (struct BroadcomV3D71Rect){ x, y, 1, 1 }, pixel, bytes, picture, in);
	else if (in) memcpy(picture + y * m->stride + x * bytes, pixel, bytes);
	else memcpy(pixel, picture + y * m->stride + x * bytes, bytes);
}

/* A stretch of the GPU's memory, if it is one here too, or NULL. (Pieces of it begin and end at whole pages) */
static uint8_t *in_one_piece(uint32_t from, uint32_t bytes)
{
	uint8_t *const start = at(from, 4);
	for (uint32_t b = 4096 - from % 4096; b < bytes; b += 4096) if ((uint8_t *)at(from + b, 4) != start + b) return NULL;
	return (uint8_t *)at(from + bytes - 4, 4) == start + bytes - 4 ? start : NULL;
}

/* A pixel for each lane into an image of 2 dimensions, a layer of it, or one of 3: the words are the pixel's bytes, as the program made them */
static bool put(struct batch *t, unsigned waddr, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES])
{
	const uint32_t p0 = t->tmuc[0], p1 = t->tmucs > 1 ? t->tmuc[1] : 4, p2 = t->tmucs > 2 ? t->tmuc[2] : 0xf00000, given = t->placed;
	const unsigned datas = t->datas;
	t->placed = 0; t->datas = 0;
	if (t->tmucs == 0 || t->tmucs > 3) DIE("a pixel stored with %u words that say where", t->tmucs);
	t->tmucs = 0;
	if (waddr != V3D_QPU_WADDR_TMUSF || (given & ~7u) != 0 || (given & 6) == 6 || p2 != 0xf00000) DIE("a pixel stored in a way that is not written: %x, %08x", given, p2);
	uint8_t texture[24]; memcpy(texture, at(p0 & ~31u, 24), 24);
	const uint32_t type = field(texture, 100, 7), sides[2] = { field(texture, 58, 14), field(texture, 72, 14) }, layers = field(texture, 86, 14), first = field(texture, 124, 4);
	const bool deep = given & 2;
	const unsigned bytes = stored_bytes(type), words = (bytes + 3) / 4;
	if (bytes == 0 || words > datas) DIE("a pixel of %u words stored into a texture of the type %u", datas, type);
	const uint32_t size[2] = { sides[0] == 0 && (given & 1) ? 16384 : sides[0], sides[1] == 0 && (given & 1) ? 16384 : sides[1] }; /* (14 bits) */
	static struct BroadcomV3D71Miptree tree;
	if (!(given & 1)) line_of(&tree, size[0], size[1], bytes);
	else if (!BroadcomV3D71MiptreeMake(size[0], size[1], deep ? layers : 1, field(texture, 120, 4) + 1, 1, deep, (struct BroadcomV3D71Block){ bytes, 1, 1 }, &tree)) DIE("an image that has no layout");
#ifdef SOFTGPU
	if (given & 1) one_level(texture, bytes, &tree);
#endif
	const struct BroadcomV3D71Level *m = &tree.level[first];
	uint8_t *picture = NULL, *was = NULL, *whole = NULL;
	uint32_t whole_from = 0;
	EACH {
		if (!(p1 & 4 ? active[l] : t->square[l]) || t->gone[l]) continue;
		undefined(t, un[l], l, "stores a pixel at a place");
		for (unsigned k = 0; k < words; k++) undefined(t, t->un_data[k][l], l, "stores as a pixel");
		const uint32_t x = s[l], y = given & 1 ? t->place[0][l] : 0, layer = deep ? t->place[1][l] : given & 4 ? t->place[2][l] : 0;
		if (x >= m->width || y >= m->height || layer >= (deep ? m->depth : layers)) continue; /* outside nothing is written */
		const uint32_t from = (field(texture, 6, 26) << 6) - tree.level[0].offset + (deep ? BroadcomV3D71MiptreeOffset(&tree, first, 0, layer) : m->offset + layer * field(texture, 33, 24) * 64);
		uint32_t raw[4]; for (unsigned k = 0; k < words; k++) raw[k] = t->data[k][l];
#ifdef SOFTGPU
		picture_at(from, m, type);
#endif
		/* where the picture lies in one piece here too, the pixel goes right there: to copy all of it for each takes a millisecond and more */
		if (whole == NULL || whole_from != from) { whole = in_one_piece(from, m->size); whole_from = from; }
		if (whole != NULL) { move_one(m, bytes, x, y, (uint8_t *)raw, whole, true); continue; }
		if (picture == NULL && ((picture = malloc(m->size)) == NULL || (was = malloc(m->size)) == NULL)) DIE("no memory");
		for (uint32_t b = 0; b < m->size; b += 4) memcpy(picture + b, at(from + b, 4), 4);
		memcpy(was, picture, m->size);
		move_one(m, bytes, x, y, (uint8_t *)raw, picture, true);
		for (uint32_t b = 0; b < m->size; b += 4) if (memcmp(picture + b, was + b, 4) != 0) memcpy(at(from + b, 4), picture + b, 4);
	}
	free(picture); free(was); s_held_job = NULL;
	return true;
}

/* An atomic operation on a pixel of 32 bits for each lane, one lane after the other: as put() finds the pixel, and as lookup() changes a word. Every one brings the number that was there, which Mesa's
 * v3d_tex.c says a V3D always does. What it brings of a place outside is not known: 0 here, as for a pixel that is read there */
static bool change_pixels(struct batch *t, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES])
{
	const uint32_t p0 = t->tmuc[0], p1 = t->tmuc[1], op = t->tmuc[2] >> 20 & 15, given = t->placed;
	const unsigned wanted = op == 3 ? 2 : op < 8 ? 1 : t->datas;
	t->placed = 0; t->tmucs = 0;
	if ((given & ~7u) != 0 || (given & 6) == 6 || (t->tmuc[2] & ~0xf00000u) != 0 || t->datas != wanted || wanted > 2 || (p0 & 15) != 1) DIE("a pixel changed in a way that is not written: %x, %08x, %u words", given, t->tmuc[2], t->datas);
	uint8_t texture[24]; memcpy(texture, at(p0 & ~31u, 24), 24);
	const uint32_t type = field(texture, 100, 7), layers = field(texture, 86, 14), first = field(texture, 124, 4); uint32_t size[2] = { field(texture, 58, 14), field(texture, 72, 14) };
	const bool deep = given & 2;
	if (type != 108 && type != 109) DIE("a pixel changed of a texture of the type %u, which is no whole number of 32 bits", type);
	if (t->last - t->first + 1 > FIFO) DIE("too many results wait");
	static struct BroadcomV3D71Miptree tree;
	if (!(given & 1)) line_of(&tree, size[0], size[1], 4);
	else {
		for (int k = 0; k < 2; k++) if (size[k] == 0) size[k] = 16384; /* (14 bits) */
		if (!BroadcomV3D71MiptreeMake(size[0], size[1], deep ? layers : 1, field(texture, 120, 4) + 1, 1, deep, (struct BroadcomV3D71Block){ 4, 1, 1 }, &tree)) DIE("an image that has no layout");
#ifdef SOFTGPU
		one_level(texture, 4, &tree);
#endif
	}
	const struct BroadcomV3D71Level *m = &tree.level[first];
	EACH {
		uint32_t was = noise(), now = 0;
		const bool on = (p1 & 4 ? active[l] : t->square[l]) && !t->gone[l];
		if (on) {
			undefined(t, un[l], l, "changes a pixel at a place");
			for (unsigned k = 0; k < t->datas; k++) undefined(t, t->un_data[k][l], l, "changes a pixel by a number");
			const uint32_t x = s[l], y = given & 1 ? t->place[0][l] : 0, layer = deep ? t->place[1][l] : given & 4 ? t->place[2][l] : 0;
			was = 0;
			if (x < m->width && y < m->height && layer < (deep ? m->depth : layers)) {
				const uint32_t from = (field(texture, 6, 26) << 6) - tree.level[0].offset + (deep ? BroadcomV3D71MiptreeOffset(&tree, first, 0, layer) : m->offset + layer * field(texture, 33, 24) * 64);
				uint8_t *const whole = in_one_piece(from, m->size);
				if (whole == NULL) DIE("a pixel changed of a picture that is not in one piece here");
				move_one(m, 4, x, y, (uint8_t *)&was, whole, false);
				if (!changed(t, op, was, l, &now)) return false;
				move_one(m, 4, x, y, (uint8_t *)&now, whole, true);
#ifdef SOFTGPU
				picture_at(from, m, type);
#endif
			}
		}
		t->fifo[t->last % FIFO][l] = was; t->un_fifo[t->last % FIFO][l] = on ? 0 : 1u << 31; t->of_fifo[t->last % FIFO][l] = BITS;
	}
	t->last++; t->datas = 0; s_held_job = NULL;
	return true;
}

#if defined(SOFTGPU) || defined(QPURUN_PART)
static bool sample(struct batch *t, unsigned waddr, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES]);
#else
static bool sample(struct batch *t, unsigned waddr, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES])
{
	const uint32_t p0 = t->tmuc[0], p1 = t->tmucs > 1 ? t->tmuc[1] : 4, p2 = t->tmucs > 2 ? t->tmuc[2] : 0xf00000;
	const bool cube = waddr == V3D_QPU_WADDR_TMUSCM, read = waddr == V3D_QPU_WADDR_TMUSF, wide = p1 & 1, masked = p1 & 4;
	const uint32_t given = t->placed; t->placed = 0;
	const bool deep = !cube && (given & 2), layered = given & 4, offsets = given & 32;
	if (t->tmucs == 0 || t->tmucs > 3) DIE("a sample with %u words that say of what", t->tmucs);
	t->tmucs = 0;
	if (given & 16 || (p2 & ~0x10fff02u) != 0xf00000) DIE("a sample of a kind that is not written: %08x", p2);
	const bool slopes = waddr == V3D_QPU_WADDR_TMUS || (cube && !(p2 & 2)), asks = p2 & 1u << 24;
	if (slopes && !t->paints) DIE("a sample without a level");
	if (asks && !slopes) DIE("a question for a level that is given");
	float places[LANES][3]; EACH { places[l][0] = f32(s[l]); places[l][1] = given & 1 ? f32(t->place[0][l]) : 0; places[l][2] = (deep || cube) && (given & 2) ? f32(t->place[1][l]) : 0; }
	if (deep && layered) DIE("layers of three dimensions");
	if ((p0 & ~0xfu) == 0) DIE("a sample of no texture");
	uint8_t texture[24], sampler[24] = { 0 };
	memcpy(texture, at(p0 & ~31u, 24), 24);
	if ((p1 & ~31u) != 0) memcpy(sampler, at(p1 & ~31u, 24), 24); else if (!read) DIE("a sample without a sampler");
	const uint32_t type = field(texture, 100, 7), last = field(texture, 120, 4), first = field(texture, 124, 4);
	uint32_t size[3] = { field(texture, 58, 14), field(texture, 72, 14), deep ? field(texture, 86, 14) : 1 }; const uint32_t layers = deep ? 1 : field(texture, 86, 14);
	if (cube || (given & 1)) for (unsigned k = 0; k < 2; k++) if (size[k] == 0) size[k] = 16384; /* (14 bits) */
	unsigned bytes = 0, channels = 0;
	for (unsigned k = 0; k < sizeof(s_kinds) / sizeof(s_kinds[0]); k++) if (s_kinds[k].type == type) { bytes = s_kinds[k].bytes; channels = s_kinds[k].channels; }
	const bool narrow = type == 4 || type == 5 || type == 18; /* what comes back as 16 bits a channel, or as 32 if the program wants it (Mesa's V3D_DEBUG=tmu32) */
	if (bytes == 0 || (narrow && field(texture, 2, 3) != 0) || (!narrow && !wide)) DIE("a texture of a type that is not written: %u, %s", type, wide ? "in 32 bits" : "in 16 bits");
	if (!read && (narrow || type == 10) && (field(sampler, 0, 2) != 3 || field(sampler, 2, 1) == 0)) DIE("a sample that mixes pixels");
	static struct BroadcomV3D71Miptree tree;
	if (!BroadcomV3D71MiptreeMake(size[0], size[1], size[2], last + 1, 1, deep, (struct BroadcomV3D71Block){ bytes, 1, 1 }, &tree)) DIE("a texture that has no layout");
	unsigned words = 0; for (unsigned k = 0; k < 4; k++) words += p0 >> k & 1;
	if (t->last - t->first + words > FIFO) DIE("too many results wait");
	const float least = field(sampler, 8, 12) / 256.0f, greatest = field(sampler, 20, 12) / 256.0f, bias = (float)(int16_t)field(sampler, 32, 16) / 256;
	EACH {
		uint32_t got[4] = { noise(), noise(), noise(), noise() };
		if (masked ? active[l] : t->square[l]) {
			undefined(t, un[l], l, "samples at a place");
			float level = given & 8 ? f32(t->place[3][l]) : 0;
			if (read) level = (float)(int32_t)t->place[3][l] * (given & 8 ? 1 : 0);
			else {
				const int32_t whole[3] = { (int32_t)size[0], (int32_t)size[1], (int32_t)size[2] };
				if (slopes) level += level_of(t, l, (const float (*)[3])places, whole, deep || cube ? 3 : 2, cube);
				const float cut = fminf(fmaxf(level + bias, least), greatest);
				if (asks) {
					/* the level as the sampler and the texture limit it, and as it is */
					const float both[2] = { fminf(fmaxf(cut, 0), (float)(last - first)), level };
					/* (in the form of the texture's other numbers: Mesa's compiler unpacks two halves of a word where it asked for 16 bits) */
					if (!wide) got[0] = to_half(both[0]) | to_half(both[1]) << 16;
					else { unsigned w = 0; for (unsigned k = 0; k < 2; k++) if (p0 >> k & 1) got[w++] = u32(both[k]); }
					goto told;
				}
				level = ceilf(cut - 0.5f);
			}
			const uint32_t of = first + (uint32_t)fmaxf(fminf(level, (float)(last - first)), 0);
			const struct BroadcomV3D71Level *m = &tree.level[of];
			const int32_t sizes[3] = { (int32_t)m->width, (int32_t)m->height, (int32_t)m->depth };
			float c[3] = { f32(s[l]), given & 1 ? f32(t->place[0][l]) : 0, given & 2 ? f32(t->place[1][l]) : 0 };
			uint32_t layer = !layered ? 0 : read ? t->place[2][l] : (uint32_t)fmaxf(rintf(f32(t->place[2][l])), 0);
			int32_t i[3] = { 0, 0, 0 };
			bool border = false;
			if (cube) {
				/* the faces: along x, -x, y, -y, z, -z; and which way across and down each looks, as cube maps have it everywhere */
				const float x = c[0], y = c[1], z = c[2], ax = fabsf(x), ay = fabsf(y), az = fabsf(z);
				const int axis = ax >= ay && ax >= az ? 0 : ay >= az ? 1 : 2; const bool under = signbit(c[axis]);
				const float across = axis == 0 ? (under ? z : -z) : axis == 1 ? x : under ? -x : x, down = axis == 1 ? (under ? -z : z) : -y, far = fabsf(c[axis]);
				i[0] = wrapped((int32_t)floorf((across / far + 1) / 2 * (float)sizes[0]), sizes[0], 1);
				i[1] = wrapped((int32_t)floorf((down / far + 1) / 2 * (float)sizes[1]), sizes[1], 1);
				const uint32_t most = layers / 6 - 1;
				layer = (layer > most ? most : layer) * 6 + (uint32_t)(2 * axis + under);
			} else for (int k = 0; k < (deep ? 3 : 2); k++) {
				int32_t by = (int32_t)((offsets ? t->place[5][l] >> 4 * k : p2 >> (8 + 4 * k)) << 28) >> 28; /* (the third too, as a 7.1.10 does it for shifts of 16 x 16 x 16) */
				i[k] = read ? (int32_t)(k == 0 ? s[l] : given >> (k - 1) & 1 ? t->place[k - 1][l] : 0) : (int32_t)floorf(p1 & 2 ? c[k] : c[k] * (float)sizes[k]);
				i[k] = wrapped(i[k] + by, sizes[k], read ? 3 : field(sampler, 48 + 3 * (unsigned)k, 3));
				border |= i[k] < 0;
			}
			layer = layer >= layers ? layers - 1 : layer;
			uint32_t pixel[4] = { 0, 0, 0, type < 32 ? u32(1) : 1 }, out[4];
			if (border) {
				const uint32_t colour = read ? 0 : field(sampler, 58, 3);
				if (colour > 2 && colour != 7) DIE("a border of the kind %u", colour);
				/* (7: the sampler's own words, before the texture's swizzle: Mesa's v3dx_state.c, v3d_upload_sampler_state_variant()) */
				for (unsigned k = 0; k < 4; k++) pixel[k] = colour == 7 ? field(sampler, 64 + 32 * k, 32) : colour == 2 || (colour == 1 && k == 3) ? u32(1) : 0;
			} else {
				/* a picture of the level is in one piece; a line of it at a time would do, and here it is one pixel */
				const uint32_t from = (field(texture, 6, 26) << 6) - tree.level[0].offset + m->offset + (deep ? (uint32_t)i[2] * m->size : layer * field(texture, 33, 24) * 64);
				static uint8_t *picture; static size_t room; static uint32_t held, held_bytes, held_type;
				if (room < m->size) { picture = realloc(picture, m->size); room = m->size; s_held_job = NULL; }
				if (s_held_job != s_job || held != from || held_bytes != m->size || held_type != type) {
					for (uint32_t b = 0; b < m->size; b += 4) memcpy(picture + b, at(from + b, 4), 4);
					s_held_job = s_job; held = from; held_bytes = m->size; held_type = type;
				}
				uint8_t raw[16];
				BroadcomV3D71MoveRect(m, bytes, (struct BroadcomV3D71Rect){ (uint32_t)i[0], (uint32_t)i[1], 1, 1 }, raw, bytes, picture, false);
				if (type == 4) for (int k = 0; k < 4; k++) pixel[k] = u32(raw[k] / 255.0f);
				else if (type == 5) for (int k = 0; k < 4; k++) pixel[k] = u32(fmaxf((int8_t)raw[k] / 127.0f, -1));
				else if (type == 10) pixel[0] = u32((raw[0] | raw[1] << 8) / 65535.0f);
				else if (type == 18) for (int k = 0; k < 4; k++) pixel[k] = u32(half_of(raw[2 * k] | raw[2 * k + 1] << 8));
				else memcpy(pixel, raw, 4 * channels);
			}
			/* (the border's colour too: Mesa's v3dvx_device.c says so of V3D 7.x) */
			for (unsigned k = 0; k < 4; k++) {
				const uint32_t which = field(texture, 108 + 3 * k, 3);
				out[k] = which == 0 ? 0 : which == 1 ? (type < 32 ? u32(1) : 1) : pixel[(which - 2) & 3];
			}
			unsigned w = 0;
			for (unsigned k = 0; k < 4; k++) if (p0 >> k & 1) got[w++] = wide ? out[k] : k < 2 ? to_half(f32(out[2 * k])) | to_half(f32(out[2 * k + 1])) << 16 : 0;
		}
told:
		for (unsigned w = 0; w < words; w++) { t->fifo[(t->last + w) % FIFO][l] = got[w]; t->un_fifo[(t->last + w) % FIFO][l] = (masked ? active[l] : t->square[l]) ? un[l] : 1u << 31; }
	}
	t->last += words;
	return true;
}

#endif

static float s_varying[64][3]; static unsigned s_varyings;
static struct tile { uint32_t bits, from, to; } s_tiles[8];
static float s_depth; static bool s_deep;
static bool s_tiled;

/* The next word of what was asked of the tile, or the first after `config`: a pixel's numbers are 32-bit floats, a word each, or two halves in a word */
static bool of_tile(struct batch *t, int writes, bool begins, uint32_t config, uint32_t r[LANES])
{
	if (!t->paints) DIE("the tile without a picture");
	if (writes && begins && (config & 0xffffffdf) == 0xffffff8c && t->asked_at[1] == t->asked_words[1]) { memcpy(t->z, r, sizeof(t->z)); t->is_deep = true; return true; }
	/* the depth as it came, handed on by a program that may give the pixel up */
	if (writes && begins && (config & 0xffffffcf) == 0xffffff84 && t->asked_at[1] == t->asked_words[1]) return true;
	if (begins || t->asked_at[writes] == t->asked_words[writes]) {
		if (!begins) config = 0xffffffff;       /* what a program gets that says nothing: the first target, four halves */
		const bool each = !(config & 4); /* a colour for each sample, one after the other (Mesa's TLB_SAMPLE_MODE_PER_SAMPLE) */
		if (each != t->many && !(writes && !each)) DIE("the tile is asked for a colour of %s, and has %s", each ? "each sample" : "a pixel", t->many ? "four samples" : "one sample");
		if ((config & 0xffffff00) != 0xffffff00 || ((config >> 6 & 3) != 0 && (config >> 6 & 3) != 3)) DIE("a colour of a kind that is not written: %08x", config);
		if (t->asked_at[writes] != t->asked_words[writes]) DIE("the tile is asked for a colour before the last one is whole");
		t->asked[writes] = config; t->asked_at[writes] = 0; t->asked_words[writes] = ((config >> 6 & 3) == 0 ? (config & 3) + 1 : (config & 1) + 1) * (each ? 4 : 1);
	}
	const uint32_t c = t->asked[writes], target = 7 - (c >> 3 & 7), words = t->asked_words[writes] / (c & 4 ? 1 : 4), nth = t->asked_at[writes]++, k = nth % words, sample = nth / words;
	const bool halves = (c >> 6 & 3) == 3;
	if (s_tiles[target].bits == 0) DIE("render target %u, which the picture has not", target);
	if ((s_tiles[target].bits == 116 || s_tiles[target].bits == 32) && halves) DIE("16-bit floats for a render target of integers, or of 32 bits a channel");
	if (writes) t->is_made[target] = true;
	EACH {
		if (!writes) r[l] = halves ? to_half(f32(t->held[target][sample][2 * k][l])) | to_half(f32(t->held[target][sample][2 * k + 1][l])) << 16 : t->held[target][sample][k][l];
		/* (1: as softgpu.c wants them, 32 bits a channel whatever the program gives) */
		else if (s_tiles[target].bits == 1) for (uint32_t s = sample; s <= (c & 4 ? 3 : sample); s++) for (uint32_t n = halves ? 2 * k : k; n <= (halves ? 2 * k + 1 : k); n++)
			t->made[target][s][n][l] = halves ? u32(half_of(r[l] >> n % 2 * 16)) : r[l];
		else if (s_tiles[target].bits == 32) t->made[target][0][k][l] = r[l];
		else if (s_tiles[target].bits == 116) t->made[target][0][k][l] = r[l] < 65535 ? r[l] : 65535;
		else for (uint32_t n = halves ? 2 * k : k; n <= (halves ? 2 * k + 1 : k); n++) {
			const float v = halves ? half_of(r[l] >> n % 2 * 16) : f32(r[l]);
			const float unit = fminf(fmaxf(v, 0), 1);
			t->made[target][0][n][l] = u32(s_tiles[target].bits == 8 ? floorf(unit * 255 + 0.5f) / 255 : half_of(to_half(unit)));
		}
	}
	return true;
}

static bool magic(struct batch *t, unsigned waddr, const uint32_t r[LANES], const uint32_t un[LANES], const bool active[LANES], const bool wanted[LANES])
{
	switch (waddr) {
	case V3D_QPU_WADDR_NOP: return true;
	case V3D_QPU_WADDR_TMUD: if (t->datas == 16) DIE("17 words for a store"); memcpy(t->un_data[t->datas], un, 4 * LANES); memcpy(t->of_data[t->datas], t->of_now, LANES); memcpy(t->data[t->datas++], r, 4 * LANES); return true;
	case V3D_QPU_WADDR_TMUA: return lookup(t, r, un, active, wanted, 0xffffffff);
	case V3D_QPU_WADDR_TMUAU: { const uint32_t config = word(t->up); t->up += 4; return lookup(t, r, un, active, wanted, config); }
	case V3D_QPU_WADDR_UNIFA: { int first = 0; while (first < LANES - 1 && !active[first]) first++; undefined(t, un[first], first, "gives unifa an address"); misplaced(t, r[first], 4); t->unifa = r[first]; return true; }
	/* a word that says of what the next sample is, not from the uniforms but from a register. Which lane's counts is not known: so all 16 have to
	 * have the same, those that are off too */
	case V3D_QPU_WADDR_TMUC:
		EACH if (r[l] != r[0]) DIE("tmuc gets %x from lane 0 and %x from lane %d", r[0], r[l], l);
		EACH undefined(t, un[l], l, "says of what a sample is");
		if (t->tmucs == 8) DIE("too many words for a sample");
		t->tmuc[t->tmucs++] = r[0]; return true;
	case V3D_QPU_WADDR_SYNCB: t->meets = true; return true;
	case V3D_QPU_WADDR_TMUT: case V3D_QPU_WADDR_TMUR: case V3D_QPU_WADDR_TMUI: case V3D_QPU_WADDR_TMUB: case V3D_QPU_WADDR_TMUDREF: case V3D_QPU_WADDR_TMUOFF:
		memcpy(t->place[waddr - V3D_QPU_WADDR_TMUT], r, 4 * LANES); t->placed |= 1u << (waddr - V3D_QPU_WADDR_TMUT); return true;
	case V3D_QPU_WADDR_TMUS: case V3D_QPU_WADDR_TMUSCM: case V3D_QPU_WADDR_TMUSF: case V3D_QPU_WADDR_TMUSLOD:
		if (waddr == V3D_QPU_WADDR_TMUSF && t->tmucs == 3 && (t->tmuc[2] >> 20 & 15) != 15) return change_pixels(t, r, un, active);
		return t->datas != 0 ? put(t, waddr, r, un, active) : sample(t, waddr, r, un, active);
	case V3D_QPU_WADDR_TLBU: {
		/* the first attachment, 32-bit floats, one colour for the pixel */
		const uint32_t config = word(t->up); t->up += 4;
		if (s_tiled) { uint32_t w[LANES]; memcpy(w, r, sizeof(w)); return of_tile(t, 1, true, config, w); }
		if (!t->paints || t->tiles != 0 || config != 0xffffff3f) DIE("a colour of a kind that is not written: %08x", config);
	} /* fall through */
	case V3D_QPU_WADDR_TLB:
		if (s_tiled) { uint32_t w[LANES]; memcpy(w, r, sizeof(w)); return of_tile(t, 1, false, 0, w); }
		if (!t->paints || t->tiles == 4) DIE("a word for the tile that has no place there");
		memcpy(t->un_tile[t->tiles], un, 4 * LANES); memcpy(t->tile[t->tiles++], r, 4 * LANES); return true;
	default: DIE("a write to the special register %u", waddr);
	}
}

static void flags_of(bool a[LANES], bool b[LANES], uint32_t un_a[LANES], uint32_t un_b[LANES], enum v3d_qpu_pf pf, enum v3d_qpu_uf uf,
	const struct made m[LANES], const uint32_t un[LANES])
{
	EACH {
		if (pf != V3D_QPU_PF_NONE) { un_b[l] = un_a[l]; un_a[l] = un[l]; }
		const bool z = m[l].is_float ? (m[l].r & 0x7fffffff) == 0 : m[l].r == 0, n = m[l].r >> 31, c = m[l].c;
		if (pf != V3D_QPU_PF_NONE) { b[l] = a[l]; a[l] = pf == V3D_QPU_PF_PUSHZ ? z : pf == V3D_QPU_PF_PUSHN ? n : c; }
		if (uf != V3D_QPU_UF_NONE) {
			const bool f = uf <= V3D_QPU_UF_NORZ ? z : uf <= V3D_QPU_UF_NORN ? n : c, ands = (uf - 1) % 4 < 2;
			/* a defined side that decides alone makes the result defined */
			const bool in = ands ? ((uf - 1) % 4 == 0 ? f : !f) : ((uf - 1) % 4 == 2 ? !f : f);
			if ((un_a[l] == 0 && a[l] == !ands) || (un[l] == 0 && in == !ands)) un_a[l] = 0; else if (un_a[l] == 0) un_a[l] = un[l];
			switch ((uf - 1) % 4) {
			case 0: a[l] = a[l] && f; break;                /* ANDZ */
			case 1: a[l] = a[l] && !f; break;               /* ANDNZ */
			case 2: a[l] = !(a[l] || !f); break;            /* NORNZ */
			default: a[l] = !(a[l] || f); break;            /* NORZ */
			}
		}
	}
}

/* What the 16 threads do together, for all of them at once: of `value` and, for a shuffle, the thread that each names. Those count that are on and that
 * the instruction's condition lets write; a shuffle takes a register's value of any thread. false: it is none of these. */
static bool group_op(const struct batch *t, enum v3d_qpu_add_op op, const uint32_t value[LANES], const uint32_t which[LANES], const uint32_t un_value[LANES],
		     const uint32_t un_which[LANES], const bool on[LANES], struct made out[LANES], uint32_t un[LANES])
{
	uint32_t bits = 0, unknown = 0;
	int first = -1;
	bool same = true;
	if (op == V3D_QPU_A_SHUFFLE) {
		EACH { const uint32_t k = which[l] & (LANES - 1); out[l].r = value[k]; un[l] = un_which[l] != 0 ? un_which[l] : un_value[k]; }
		return true;
	}
	if (op == V3D_QPU_A_FLAFIRST || op == V3D_QPU_A_FLNAFIRST) {
		/* 1 for the first thread whose flag A is set, or is not, and 0 for the others: what Mesa's nir_to_vir.c makes of it for nir_intrinsic_elect, where the flag says who is on */
		EACH { if (first < 0) { if (unknown == 0) unknown = t->un_a[l]; if (t->a[l] == (op == V3D_QPU_A_FLAFIRST)) first = l; } }
		EACH { out[l].r = l == first; un[l] = unknown; }
		return true;
	}
	if (op != V3D_QPU_A_BALLOT && op != V3D_QPU_A_BCASTF && op != V3D_QPU_A_ALLEQ && op != V3D_QPU_A_ALLFEQ) return false;
	EACH {
		if (!on[l] || !(t->paints ? t->square[l] : t->on[l])) continue; /* (in fragment programs "a lane is considered active if any sample flags are set for *any* lane in the same quad": Mesa's nir_to_vir.c) */
		if (first < 0) first = l;
		if (value[l] != 0) bits |= 1u << l;
		same &= op == V3D_QPU_A_ALLFEQ ? f32(value[l]) == f32(value[first]) : value[l] == value[first];
		if (unknown == 0 && (op != V3D_QPU_A_BCASTF || l == first)) unknown = un_value[l];
	}
	EACH { out[l].r = op == V3D_QPU_A_BALLOT ? bits : op == V3D_QPU_A_BCASTF ? (first < 0 ? 0 : value[first]) : same; un[l] = unknown; }
	return true;
}

/* One instruction. false: it ends here */
static unsigned long s_steps, s_switches, s_batches, s_begun;
static unsigned long *s_times; /* QPURUN_STEPS=2: how often each instruction ran, from the first on */
static bool step(struct batch *t)
{
	s_steps++;
	const uint32_t ip = t->ip;
	if (s_times != NULL && ip >= s_from && (ip - s_from) / 8 < MOST_TIMES) s_times[(ip - s_from) / 8]++;
	uint64_t packed; memcpy(&packed, at(ip, 8), 8);
	struct v3d_qpu_instr i;
	/* (most instructions were seen before) */
	static struct { uint64_t packed; struct v3d_qpu_instr i; } seen[4096];
	const unsigned slot = (unsigned)((packed * 0x9e3779b97f4a7c15ull) >> 52);
	if (seen[slot].packed == packed && packed != 0) i = seen[slot].i;
	else if (v3d_qpu_instr_unpack(&device, packed, &i)) { seen[slot].packed = packed; seen[slot].i = i; }
	else DIE("%016llx at %x is no instruction", (unsigned long long)packed, ip);
	t->ip += 8;
	const int shown = s_lane;
	if (s_says) printf("%2u %5x a%d%s b%d%s  %-90s", t->tidx, ip, t->a[shown], t->un_a[shown] != 0 ? "?" : "", t->b[shown], t->un_b[shown] != 0 ? "?" : "", v3d_qpu_decode(&device, &i));
	if (i.type == V3D_QPU_INSTR_TYPE_BRANCH) {
		if (t->to_jump >= 0) DIE("a branch in the slots of another");
		bool any = false, all = true, first = t->a[0];
		EACH {
			if (i.branch.msfign != V3D_QPU_MSFIGN_NONE && !(i.branch.msfign == V3D_QPU_MSFIGN_Q ? t->square[l] : t->on[l] && !t->gone[l])) continue; /* (nor one that was given up: Mesa's nir_to_vir.c says so of both its branches, or a loop of such pixels had no end) */
			any |= t->a[l]; all &= t->a[l];
		}
		static const char *const unknown = "a branch of a kind that is not written";
		if (i.branch.bdi != V3D_QPU_BRANCH_DEST_REL || (i.branch.ub && i.branch.bdu != V3D_QPU_BRANCH_DEST_REL)) DIE("%s", unknown);
		bool taken = true;
		switch (i.branch.cond) {
		case V3D_QPU_BRANCH_COND_ALWAYS: break;
		case V3D_QPU_BRANCH_COND_A0: taken = first; break;
		case V3D_QPU_BRANCH_COND_NA0: taken = !first; break;
		case V3D_QPU_BRANCH_COND_ALLA: taken = all; break;
		case V3D_QPU_BRANCH_COND_ANYNA: taken = !all; break;
		case V3D_QPU_BRANCH_COND_ANYA: taken = any; break;
		case V3D_QPU_BRANCH_COND_ALLNA: taken = !any; break;
		}
		uint32_t by = 0;
		if (i.branch.ub) { by = word(t->up); t->up += 4; }
		if (taken) { t->to_jump = 4; t->jump_ip = ip + 32 + i.branch.offset; t->jump_up = i.branch.ub ? t->up + by : 0; }
		trace_step(ip, packed, false, false, taken, true);
		if (s_says) printf("%s\n", taken ? "taken" : "not taken");
	} else {
		struct made add[LANES] = {{0}}, mul[LANES] = {{0}};
		bool now_a[LANES], now_b[LANES], add_on[LANES], mul_on[LANES];
		uint32_t un[2][LANES], cond_un[2][LANES], now_un_a[LANES], now_un_b[LANES];
		uint32_t imm[4] = {0};
		const bool is_imm[4] = { i.sig.small_imm_a, i.sig.small_imm_b, i.sig.small_imm_c, i.sig.small_imm_d };
		const struct v3d_qpu_input *in[4] = { &i.alu.add.a, &i.alu.add.b, &i.alu.mul.a, &i.alu.mul.b };
		for (int k = 0; k < 4; k++) if (is_imm[k] && !v3d_qpu_small_imm_unpack(&device, in[k]->raddr, &imm[k])) DIE("no small number %u", in[k]->raddr);
		const int adds = v3d_qpu_add_op_num_src(i.alu.add.op), muls = v3d_qpu_mul_op_num_src(i.alu.mul.op);
		if (i.alu.add.op == V3D_QPU_A_ROT || i.sig.rotate) DIE("%s at %x: not written", v3d_qpu_decode(&device, &i), ip);
		struct made of_all[LANES] = {{0}};
		uint32_t of_group[2][LANES], un_group[2][LANES], un_all[LANES] = {0};
		bool writes[LANES];
		EACH {
			writes[l] = holds(t, i.flags.ac, l);
			for (int k = 0; k < 2; k++) { of_group[k][l] = is_imm[k] ? imm[k] : t->rf[in[k]->raddr & 63][l]; un_group[k][l] = is_imm[k] ? 0 : unknown_of(t, in[k]->raddr, l, in[k]->unpack); }
		}
		const bool together = group_op(t, i.alu.add.op, of_group[0], of_group[1], un_group[0], un_group[1], writes, of_all, un_all);
		if (together && ((adds > 0 && in[0]->unpack != V3D_QPU_UNPACK_NONE) || (adds > 1 && in[1]->unpack != V3D_QPU_UNPACK_NONE))) DIE("%s at %x: not written", v3d_qpu_decode(&device, &i), ip);
		EACH {
			uint32_t v[4];
			for (int k = 0; k < 4; k++) {
				v[k] = is_imm[k] ? imm[k] : (k < 2 ? k < adds : k - 2 < muls) ? t->rf[in[k]->raddr & 63][l] : 0;
				if (k % 2 == 0) un[k / 2][l] = 0;
				if (!is_imm[k] && (k < 2 ? k < adds : k - 2 < muls) && un[k / 2][l] == 0) un[k / 2][l] = unknown_of(t, in[k]->raddr, l, in[k]->unpack);
				if ((k < 2 ? k < adds : k - 2 < muls) && !unpack(&v[k], in[k]->unpack)) DIE("no unpacking %d", in[k]->unpack);
			}
			add_on[l] = holds(t, i.flags.ac, l); mul_on[l] = holds(t, i.flags.mc, l);
			const bool slope = i.alu.add.op == V3D_QPU_A_FDX || i.alu.add.op == V3D_QPU_A_FDY;
			if (slope) {
				/* between the two of a square of four pixels: the right one or the lower one less the other */
				const int along = i.alu.add.op == V3D_QPU_A_FDX ? 1 : 2;
				uint32_t less = t->rf[in[0]->raddr & 63][l & ~along], more = t->rf[in[0]->raddr & 63][l | along];
				if (is_imm[0] || !t->paints || !unpack(&less, in[0]->unpack) || !unpack(&more, in[0]->unpack)) DIE("%s at %x: not written", v3d_qpu_decode(&device, &i), ip);
				add[l].r = u32(f32(more) - f32(less)); add[l].is_float = true;
				un[0][l] = unknown_of(t, in[0]->raddr, l & ~along, in[0]->unpack); if (un[0][l] == 0) un[0][l] = unknown_of(t, in[0]->raddr, l | along, in[0]->unpack);
			}
			if (together) { add[l] = of_all[l]; un[0][l] = un_all[l]; }
			/* a pixel without samples left is not drawn: what was in its place stays */
			const bool masks = i.alu.add.op == V3D_QPU_A_SETMSF;
			if (masks) { if (add_on[l] && t->on[l]) { t->bare[l] = ~v[0] & 0xf; if (v[0] == 0) t->gone[l] = true; } add[l].r = 0; add[l].is_float = false; }
			if ((!slope && !together && !masks && !add_op(t, i.alu.add.op, v[0], v[1], l, &add[l])) || !mul_op(t, i.alu.mul.op, v[2], v[3], l, mul_on[l], &mul[l]))
				DIE("%s at %x: not written", v3d_qpu_decode(&device, &i), ip);
			now_a[l] = t->a[l]; now_b[l] = t->b[l]; now_un_a[l] = t->un_a[l]; now_un_b[l] = t->un_b[l];
			/* an AND with a defined 0, an OR with a defined -1, a XOR or a difference of a register with itself */
			const enum v3d_qpu_add_op ao = i.alu.add.op;
			const uint32_t ua = is_imm[0] ? 0 : unknown_of(t, in[0]->raddr, l, in[0]->unpack), ub = is_imm[1] ? 0 : unknown_of(t, in[1]->raddr, l, in[1]->unpack);
			if (ao == V3D_QPU_A_AND && ((ua == 0 && v[0] == 0) || (ub == 0 && v[1] == 0))) un[0][l] = 0;
			if (ao == V3D_QPU_A_OR && ((ua == 0 && v[0] == ~0u) || (ub == 0 && v[1] == ~0u))) un[0][l] = 0;
			if (ao == V3D_QPU_A_LDVPMV_IN) un[0][l] = 0;
			if (ao == V3D_QPU_A_STVPMV && add_on[l] && t->on[l]) { t->out[v[0]][l] = t->in[v[0]][l] = v[1]; t->un_out[v[0]][l] = ub; t->given[v[0]][l] = true; }
			const enum v3d_qpu_mul_op mo = i.alu.mul.op;
			if (mo == V3D_QPU_M_MULTOP) { const uint32_t uc = unknown_of(t, in[2]->raddr, l, in[2]->unpack); t->un_top[l] = un[1][l]; if ((v[2] == 0 && !(un[1][l] && uc)) || (v[3] == 0 && un[1][l] == uc && !is_imm[2])) t->un_top[l] = 0; }
			if (mo == V3D_QPU_M_UMUL24 || mo == V3D_QPU_M_UMUL24_RTOP0) { if (un[1][l] == 0) un[1][l] = t->un_top[l]; t->un_top[l] = 0; }
			for (int side = 0; side < 2; side++) {
				const enum v3d_qpu_cond cond = side == 0 ? i.flags.ac : i.flags.mc;
				cond_un[side][l] = cond == V3D_QPU_COND_NONE ? 0 : cond == V3D_QPU_COND_IFA || cond == V3D_QPU_COND_IFNA ? t->un_a[l] : t->un_b[l];
			}
		}
		flags_of(now_a, now_b, now_un_a, now_un_b, i.flags.apf, i.flags.auf, add, un[0]);
		flags_of(now_a, now_b, now_un_a, now_un_b, i.flags.mpf, i.flags.muf, mul, un[1]);
		/* what the signals bring: a uniform (into rf0 or a named register) and a result of a lookup may come with one instruction */
		if (i.sig.ldvpm || ((i.sig.ldtlb || i.sig.ldtlbu) && !s_tiled) || i.sig.ucb) DIE("%s at %x: a signal that is not written", v3d_qpu_decode(&device, &i), ip);
		if (i.sig.wrtmuc) { if (t->tmucs == 8) DIE("too many words for a sample"); t->tmuc[t->tmucs++] = word(t->up); t->up += 4; }
		const bool named = i.sig.ldvary || i.sig.ldunifrf || i.sig.ldunifarf || i.sig.ldtmu || i.sig.ldtlb || i.sig.ldtlbu, plain = i.sig.ldunif || i.sig.ldunifa;
		uint32_t brought[2][LANES], brought_un[LANES] = {0}; uint8_t brought_of[LANES] = {0};
		if (plain || i.sig.ldunifrf || i.sig.ldunifarf) {
			uint32_t *from = i.sig.ldunif || i.sig.ldunifrf ? &t->up : &t->unifa;
			const uint32_t w = word(*from); *from += 4; EACH brought[!plain][l] = w;
		}
		if (i.sig.ldvary) {
			if (t->varied >= t->varies) DIE("at %x a number from the vertices, and the job has %u", ip, t->varies);
			memcpy(brought[1], t->vary[t->varied][0], sizeof(brought[1])); memcpy(t->c_next, t->vary[t->varied++][1], sizeof(t->c_next));
		}
		if (i.sig.ldtlb || i.sig.ldtlbu) {
			const uint32_t config = i.sig.ldtlbu ? word(t->up) : 0; t->up += i.sig.ldtlbu ? 4 : 0;
			if (!of_tile(t, 0, i.sig.ldtlbu, config, brought[1])) return false;
		}
		if (i.sig.ldtmu) {
			if (t->first == t->last) DIE("at %x a result of a lookup is read and none waits", ip);
			EACH { const uint32_t u = t->un_fifo[t->first % FIFO][l]; brought_un[l] = u == 1u << 31 ? ip : u; }
			memcpy(brought_of, t->of_fifo[t->first % FIFO], sizeof(brought_of));
			memcpy(brought[1], t->fifo[t->first++ % FIFO], sizeof(brought[1]));
		}
		uint8_t made_of[2][LANES];
		EACH {
			const enum v3d_qpu_add_op ao = i.alu.add.op; const enum v3d_qpu_mul_op mo = i.alu.mul.op;
			const uint8_t a = is_imm[0] || in[0]->unpack != V3D_QPU_UNPACK_NONE ? BITS : t->of[in[0]->raddr & 63][l], m = is_imm[2] || in[2]->unpack != V3D_QPU_UNPACK_NONE ? BITS : t->of[in[2]->raddr & 63][l];
			made_of[0][l] = add[l].is_float ? FLOATS32 : ao == V3D_QPU_A_MOV ? a : ao == V3D_QPU_A_VFPACK ? FLOATS16 : ao == V3D_QPU_A_V8PACK || ao == V3D_QPU_A_V10PACK ? (a == UNORMS8 || a == UNORMS1010102 ? a : BITS)
				: ao == V3D_QPU_A_V11FPACK ? FLOATS111110 : ao == V3D_QPU_A_BCASTF ? a : BITS;
			made_of[1][l] = mul[l].is_float ? FLOATS32 : mo == V3D_QPU_M_MOV ? m : mo == V3D_QPU_M_VFMUL ? FLOATS16 : mo == V3D_QPU_M_VFTOUNORM8 ? UNORMS8 : mo == V3D_QPU_M_VFTOUNORM10LO || mo == V3D_QPU_M_VFTOUNORM10HI ? UNORMS1010102 : BITS;
		}
		if (plain) { memcpy(t->rf[0], brought[0], sizeof(brought[0])); all_known(t, 0); memset(t->of[0], BITS, sizeof(t->of[0])); }
		if (named && !i.sig_magic) memcpy(t->of[i.sig_addr & 63], brought_of, sizeof(brought_of)); else if (named) memcpy(t->of_now, brought_of, sizeof(brought_of));
		if (named && !i.sig_magic) { memcpy(t->rf[i.sig_addr & 63], brought[1], sizeof(brought[1])); memcpy(t->un[i.sig_addr & 63], brought_un, sizeof(brought_un)); memcpy(t->un_up[i.sig_addr & 63], brought_un, sizeof(brought_un)); }
		else if (named && !magic(t, i.sig_addr, brought[1], brought_un, t->on, t->square)) return false;
		/* and what the two units made */
		for (int side = 0; side < 2; side++) {
			struct made *m = side == 0 ? add : mul; const bool *cond = side == 0 ? add_on : mul_on;
			if (side == 0 ? !v3d_qpu_add_op_has_dst(i.alu.add.op) : !v3d_qpu_mul_op_has_dst(i.alu.mul.op)) continue;
			const enum v3d_qpu_output_pack pack = side == 0 ? i.alu.add.output_pack : i.alu.mul.output_pack;
			const unsigned waddr = side == 0 ? i.alu.add.waddr : i.alu.mul.waddr;
			const bool special = side == 0 ? i.alu.add.magic_write : i.alu.mul.magic_write;
			uint32_t r[LANES]; bool active[LANES];
			EACH {
				r[l] = m[l].r; active[l] = cond[l] && t->on[l];
				const uint32_t before = special ? 0 : t->rf[waddr & 63][l];
				if (s_nan && active[l] && m[l].is_float && f32(m[l].r) != f32(m[l].r)) printf("NAN %d %d\n", (int)t->px[l], (int)t->py[l]);
				if (pack == V3D_QPU_PACK_L) r[l] = (before & 0xffff0000) | to_half(f32(r[l]));
				if (pack == V3D_QPU_PACK_H) r[l] = (before & 0xffff) | to_half(f32(r[l])) << 16;
			}
			if (pack != V3D_QPU_PACK_NONE) memset(made_of[side], FLOATS16, sizeof(made_of[side]));
			if (special) { memcpy(t->of_now, made_of[side], sizeof(t->of_now)); if (!magic(t, waddr, r, un[side], active, cond)) return false; }
			else EACH {
				for (int up = 0; up < 2; up++) {
					if (pack == (up ? V3D_QPU_PACK_L : V3D_QPU_PACK_H)) continue; /* this half stays as it was */
					uint32_t *to = up ? &t->un_up[waddr & 63][l] : &t->un[waddr & 63][l], before = *to;
					if (cond_un[side][l] != 0) *to = r[l] == t->rf[waddr & 63][l] ? (before != 0 ? before : un[side][l]) : cond_un[side][l];
					else if (cond[l]) *to = un[side][l];
				}
				if (cond[l]) { t->rf[waddr & 63][l] = r[l]; t->of[waddr & 63][l] = made_of[side][l]; }
			}
			if (s_says && !(special && waddr == V3D_QPU_WADDR_NOP)) { if (cond[shown]) printf(" %s%u=%08x%s", special ? "s" : "rf", waddr, r[shown], un[side][shown] != 0 ? "?" : ""); else printf(" -"); }
		}
		if (s_says && plain) printf(" rf0=%08x", brought[0][shown]);
		if (s_says && named) printf(" %s%u=%08x%s", i.sig_magic ? "s" : "rf", i.sig_addr, brought[1][shown], brought_un[shown] != 0 ? "?" : "");
		if (s_says) printf("\n");
		/* the sum's other part comes into rf0 one instruction later than what the signal brought */
		if (t->c_waits) { memcpy(t->rf[0], t->c_now, sizeof(t->c_now)); all_known(t, 0); }
		if ((t->c_waits = i.sig.ldvary) != 0) memcpy(t->c_now, t->c_next, sizeof(t->c_now));
		memcpy(t->a, now_a, sizeof(now_a)); memcpy(t->b, now_b, sizeof(now_b)); memcpy(t->un_a, now_un_a, sizeof(now_un_a)); memcpy(t->un_b, now_un_b, sizeof(now_un_b));
		s_switches += i.sig.thrsw && !t->was_switch;
		if (i.sig.thrsw) {
			if (t->was_switch) t->locked = true;    /* two in a row: the last switch of the program */
			else {
				if (t->to_switch >= 0) DIE("at %x a thread switch in the slots of another", ip);
				if (t->locked) t->ends = true;
				t->to_switch = 3;
			}
		}
		t->was_switch = i.sig.thrsw;
		trace_step(ip, packed, i.sig.thrsw, i.sig.ldtmu, false, false);
	}
	if (t->to_switch >= 0 && --t->to_switch == 0) {
		t->to_switch = -1;
		if (t->ends) { t->done = true; return true; }
		t->waits = t->meets; t->meets = false;
	}
	if (t->to_jump >= 0 && --t->to_jump == 0) { t->to_jump = -1; t->ip = t->jump_ip; if (t->jump_up != 0) t->up = t->jump_up; }
	return true;
}

/* The threadgroups of a job, a supergroup at a time: its batches of 16 threads run by turns, each up to a barrier or its end */
static bool run(const uint32_t cfg[7])
{
	const uint32_t groups[3] = { cfg[0] >> 16, cfg[1] >> 16, cfg[2] >> 16 };
	const uint32_t size = (cfg[3] & 0xff) == 0 ? 256 : cfg[3] & 0xff, together = (cfg[3] >> 8 & 15) == 0 ? 16 : cfg[3] >> 8 & 15, all = groups[0] * groups[1] * groups[2];
	const bool single = cfg[5] & 2;
	unsigned bits = 6; while (1u << bits < size) bits++;
	static struct batch batches[256];
	unsigned long steps = 0;
	for (uint32_t g = 0; g < all; g += together) {
		const uint32_t threads = (all - g < together ? all - g : together) * size, count = (threads + LANES - 1) / LANES;
		for (uint32_t k = 0; k < count; k++) {
			struct batch *t = &batches[k];
			for (unsigned w = 0; w < sizeof(*t) / 4; w++) ((uint32_t *)t)[w] = 0;
			for (int r = 0; r < 64; r++) EACH { t->rf[r][l] = noise(); t->un[r][l] = t->un_up[r][l] = 1 + (uint32_t)r; }
			EACH {
				const uint32_t n = k * LANES + (uint32_t)l, group = g + n / size;
				t->on[l] = n < threads; t->a[l] = noise() & 1; t->b[l] = noise() & 1; t->rtop[l] = 0;
				t->un[3][l] = t->un[2][l] = t->un_up[3][l] = t->un_up[2][l] = 0;
				if (!t->on[l]) continue;
				t->rf[3][l] = (group % groups[0] + (cfg[0] & 0xffff)) | (group / groups[0] % groups[1] + (cfg[1] & 0xffff)) << 16;
				t->rf[2][l] = (group / groups[0] / groups[1] + (cfg[2] & 0xffff)) | (group & ((1u << (16 - bits)) - 1)) << 16 | n % size << (32 - bits);
			}
			memcpy(t->square, t->on, sizeof(t->on));
			s_from = cfg[5] & ~7u; s_begun++; t->ip = cfg[5] & ~7u; t->up = cfg[6]; t->tidx = 64; t->to_switch = t->to_jump = -1; t->locked = single;
		}
		bool taken[64] = { false }; /* 16 processors, 4 threads: a program keeps what it puts aside by this number */
		for (;;) {
			uint32_t done = 0, waiting = 0;
			for (uint32_t k = 0; k < count; k++) {
				struct batch *t = &batches[k];
				if (t->tidx == 64) {
					for (uint32_t n = 0; n < 64 && t->tidx == 64; n++) if (!taken[(k + n) & 63]) { t->tidx = (k + n) & 63; taken[t->tidx] = true; }
					if (t->tidx == 64) DIE("more than 64 batches of a supergroup would wait at a barrier: the GPU has no place for them");
				}
				while (!t->done && !t->waits) {
					if (!step(t)) return false;
					if (++steps > STEPS) DIE("no end");
				}
				if (t->done) taken[t->tidx] = false;
				done += t->done; waiting += t->waits;
			}
			if (done == count) break;
			if (waiting != count) DIE("%u of %u batches wait at a barrier for others that are done", waiting, count);
			for (uint32_t k = 0; k < count; k++) batches[k].waits = false;
		}
	}
	if (strayed) DIE("it reads or writes where the job has no memory: %x", stray);
	return true;
}

struct vertices { uint32_t count, program, uniforms, single, from, in_rows, to, out_rows; };

static bool run_vertices(const struct vertices *v)
{
	static struct batch batch;
	if (v->in_rows > ROWS || v->out_rows > ROWS) DIE("more words for a vertex than %d", ROWS);
	for (uint32_t first = 0; first < v->count; first += LANES) {
		struct batch *t = &batch;
		memset(t, 0, sizeof(*t));
		for (int r = 0; r < 64; r++) EACH { t->rf[r][l] = noise(); t->un[r][l] = t->un_up[r][l] = 1 + (uint32_t)r; }
		EACH {
			t->on[l] = first + (uint32_t)l < v->count; t->a[l] = noise() & 1; t->b[l] = noise() & 1;
			for (uint32_t w = 0; w < v->in_rows; w++) t->in[w][l] = t->on[l] ? word(v->from + 4 * ((first + (uint32_t)l) * v->in_rows + w)) : noise();
		}
		memcpy(t->square, t->on, sizeof(t->on));
		t->ip = v->program; t->up = v->uniforms; t->to_switch = t->to_jump = -1; t->locked = v->single; t->in_rows = v->in_rows; t->out_rows = v->out_rows;
		for (unsigned long steps = 0; !t->done; steps++) {
			if (!step(t)) return false;
			if (t->waits || steps > STEPS) DIE("no end");
		}
		EACH for (uint32_t w = 0; w < v->out_rows && t->on[l]; w++) {
			if (!t->given[w][l]) continue;
			const uint32_t a = v->to + 4 * ((first + (uint32_t)l) * v->out_rows + w);
			memcpy(at(a, 4), &t->out[w][l], 4); *shadow(a) = t->un_out[w][l];
		}
	}
	if (strayed) DIE("it reads or writes where the job has no memory: %x", stray);
	return true;
}

struct pixels { uint32_t width, height, program, uniforms, single, to; };

static bool run_pixels(const struct pixels *v)
{
	static struct batch batch;
	if (v->width % 8 != 0 || v->height % 2 != 0) DIE("a picture that is not made of pieces of 8 pixels of 2 lines");
	for (uint32_t piece = 0; piece < v->width / 8 * (v->height / 2); piece++) {
		struct batch *t = &batch;
		memset(t, 0, sizeof(*t));
		for (int r = 0; r < 64; r++) EACH { t->rf[r][l] = noise(); t->un[r][l] = t->un_up[r][l] = 1 + (uint32_t)r; }
		EACH {
			t->on[l] = true; t->a[l] = noise() & 1; t->b[l] = noise() & 1;
			t->px[l] = (int32_t)(piece % (v->width / 8) * 8) + l / 4 * 2 + (l & 1); t->py[l] = (int32_t)(piece / (v->width / 8) * 2) + (l >> 1 & 1);
			t->rf[3][l] = t->rf[1][l] = u32(1); t->un[3][l] = t->un[1][l] = t->un_up[3][l] = t->un_up[1][l] = 0; /* 1/w here and at the middle of what is covered */
			if (s_deep) { t->rf[2][l] = u32(s_depth); t->un[2][l] = t->un_up[2][l] = 0; }
		}
		/* an edge from corner to corner: what is on its other side runs along where a pixel of the same square does not, and paints nothing */
		if (s_edge) EACH t->on[l] = t->px[l] >= t->py[l];
		EACH t->square[l] = t->on[l & ~3] || t->on[(l & ~3) + 1] || t->on[(l & ~3) + 2] || t->on[(l & ~3) + 3];
		if (!t->on[0] && !t->on[1]) { bool one = false; EACH one |= t->on[l]; if (!one) continue; }
		s_batches++; t->paints = true; t->tidx = piece & 63; /* 16 processors, 4 threads */
		t->varies = s_varyings;
		for (unsigned k = 0; k < s_varyings; k++) EACH {
			const float *of = s_varying[k];
			t->vary[k][0][l] = u32(of[1] * (float)t->px[l] + of[2] * (float)t->py[l]); t->vary[k][1][l] = u32(of[0]);
		}
		for (int n = 0; n < 8; n++) if (s_tiles[n].bits != 0) EACH for (uint32_t w = 0; w < 4; w++)
			t->held[n][0][w][l] = word(s_tiles[n].from + 16 * ((uint32_t)t->py[l] * v->width + (uint32_t)t->px[l]) + 4 * w);
		t->ip = v->program; t->up = v->uniforms; t->to_switch = t->to_jump = -1; t->locked = v->single;
		for (unsigned long steps = 0; !t->done; steps++) {
			if (!step(t)) return false;
			if (t->waits || steps > STEPS) DIE("no end");
		}
		if (s_tiled) {
			if (t->asked_at[0] != t->asked_words[0] || t->asked_at[1] != t->asked_words[1]) DIE("a colour of the tile that is not whole");
			for (int n = 0; n < 8; n++) if (s_tiles[n].bits != 0) EACH for (uint32_t w = 0; w < 4 && t->on[l]; w++)
				memcpy(at(s_tiles[n].to + 16 * ((uint32_t)t->py[l] * v->width + (uint32_t)t->px[l]) + 4 * w, 4), t->is_made[n] && !t->gone[l] ? &t->made[n][0][w][l] : &t->held[n][0][w][l], 4);
			continue;
		}
		if (t->tiles == 2) for (int w = 3; w >= 0; w--) EACH { t->un_tile[w][l] = t->un_tile[w / 2][l]; t->tile[w][l] = u32(half_of(t->tile[w / 2][l] >> w % 2 * 16)); }
		else if (t->tiles != 4) DIE("a pixel of %u words", t->tiles);
		EACH for (uint32_t w = 0; w < 4 && t->on[l]; w++) {
			const uint32_t a = v->to + 16 * ((uint32_t)t->py[l] * v->width + (uint32_t)t->px[l]) + 4 * w;
			memcpy(at(a, 4), &t->tile[w][l], 4); *shadow(a) = t->un_tile[w][l];
		}
	}
	if (strayed) DIE("it reads or writes where the job has no memory: %x", stray);
	return true;
}

#if !defined(SOFTGPU) && !defined(QPURUN_PART)
static uint8_t digit(char c) { return (uint8_t)(c <= '9' ? c - '0' : (c | 32) - 'a' + 10); }

int main(int argc, char **argv)
{
	if (argc > 1 && strncmp(argv[1], "-t", 2) == 0) { s_says = true; s_lane = atoi(argv[1] + 2) & (LANES - 1); argc--; argv++; }
	s_nan = getenv("QPURUN_NAN") != NULL; s_strict = getenv("QPURUN_STRICT") != NULL; s_edge = getenv("QPURUN_EDGE") != NULL; s_helpers = getenv("QPURUN_HELPERS") != NULL;
	if (argc < 3) { fprintf(stderr, "qpu-run [-t<lane>] <suffix> <job>...\n"); return 2; }
	int failed = 0;
	/* QPURUN_CHAIN=<n>: each n jobs in a row are parts of one dispatch, and what one stored the next ones find */
	if (getenv("QPURUN_STEPS") != NULL && atoi(getenv("QPURUN_STEPS")) > 1) { s_times = calloc(MOST_TIMES, sizeof(*s_times)); s_lines_at = calloc(MOST_TIMES, sizeof(*s_lines_at)); }
	const int chain = getenv("QPURUN_CHAIN") != NULL ? atoi(getenv("QPURUN_CHAIN")) : 0;
	struct { uint32_t at, length; uint8_t *bytes; } left[64]; unsigned lefts = 0;
	for (int n = 2; n < argc; n++) {
		s_job = argv[n];
		if (chain < 1 || (n - 2) % chain == 0) { while (lefts > 0) free(left[--lefts].bytes); }
		for (unsigned k = 0; k < 65536; k++) { free(pages[k]); pages[k] = NULL; free(shadows[k]); shadows[k] = NULL; }
		strayed = false; s_tiled = s_deep = false; s_varyings = 0; memset(s_tiles, 0, sizeof(s_tiles));
		FILE *f = fopen(argv[n], "r");
		if (f == NULL) { perror(argv[n]); return 1; }
		char *line = NULL; size_t space = 0; ssize_t length; uint32_t cfg[7]; bool compute = false, good = true; struct vertices v = { 0 }; struct pixels p = { 0 };
		struct { char name[64]; uint32_t at, length; } stored[64]; unsigned stores = 0;
		while ((length = getline(&line, &space, f)) > 0) {
			unsigned long long a, b; unsigned n_tile; struct tile one;
			if (sscanf(line, "compute %x %x %x %x %x %x %x", cfg, cfg + 1, cfg + 2, cfg + 3, cfg + 4, cfg + 5, cfg + 6) == 7) compute = true;
			else if (sscanf(line, "vertices %u %x %x %x %x %x %x %x", &v.count, &v.program, &v.uniforms, &v.single, &v.from, &v.in_rows, &v.to, &v.out_rows) == 8) continue;
			else if (sscanf(line, "pixels %u %u %x %x %x %x", &p.width, &p.height, &p.program, &p.uniforms, &p.single, &p.to) == 6) continue;
			else if (sscanf(line, "varying %x %x %x", cfg, cfg + 1, cfg + 2) == 3) { if (s_varyings < 64) { for (int k = 0; k < 3; k++) s_varying[s_varyings][k] = f32(cfg[k]); s_varyings++; } }
			else if (sscanf(line, "depth %x", cfg) == 1) { s_depth = f32(cfg[0]); s_deep = true; }
			else if (sscanf(line, "tile %u %u %x %x", &n_tile, &one.bits, &one.from, &one.to) == 4) { s_tiles[n_tile & 7] = one; s_tiled = true; }
			else if (sscanf(line, "span %llx %llx", &a, &b) == 2) { for (uint64_t p = a >> 16; p <= (a + b - 1) >> 16; p++) if (pages[p & 0xffff] == NULL) pages[p & 0xffff] = calloc(1, 65536); }
			else if (line[0] == '@') {
				char *c; a = strtoull(line + 1, &c, 16); while (*c == ' ') c++;
				for (; c[0] > ' ' && c[1] > ' '; c += 2, a++) if (pages[a >> 16 & 0xffff] != NULL) pages[a >> 16 & 0xffff][a & 0xffff] = (uint8_t)(digit(c[0]) << 4 | digit(c[1]));
			} else if (stores < 64 && sscanf(line, "stored %63s %x %x", stored[stores].name, &stored[stores].at, &stored[stores].length) == 3) stores++;
		}
		free(line); fclose(f);
		for (unsigned k = 0; k < lefts; k++) for (uint32_t w = 0; w < left[k].length; w++) *(uint8_t *)at(left[k].at + w, 1) = left[k].bytes[w];
		if (!compute && v.count == 0 && p.width == 0) { fprintf(stderr, "qpu-run: %s: neither a compute job nor one of vertices or pixels\n", s_job); failed++; continue; }
		good = compute ? run(cfg) : p.width != 0 ? run_pixels(&p) : run_vertices(&v);
		failed += !good;
		for (unsigned k = 0; k < stores && good && s_strict; k++) for (uint32_t w = 0; w < stored[k].length; w += 4) {
			const uint32_t from = *shadow(stored[k].at + w); if (from == 0) continue;
			printf("%s: word %u of %s is undefined: it came ", s_job, w / 4, stored[k].name); s_undefined++;
			if (from < 256) printf("from rf%u, never written\n", from - 1); else printf("from the lookup read at %x while its lane was off\n", from);
			break;
		}
		for (unsigned k = 0; k < stores && good; k++) {
			char path[4096]; snprintf(path, sizeof(path), "%s.%s%s.raw", argv[n], argv[1], stored[k].name);
			FILE *to = fopen(path, "wb"); if (to == NULL) { perror(path); return 1; }
			for (uint32_t w = 0; w < stored[k].length; w++) fputc(*at(stored[k].at + w, 1), to);
			fclose(to);
		}
		while (chain > 1 && lefts > 0) free(left[--lefts].bytes);
		for (unsigned k = 0; k < stores && good && chain > 1; k++, lefts++) {
			left[k].at = stored[k].at; left[k].length = stored[k].length; left[k].bytes = malloc(stored[k].length + 1);
			for (uint32_t w = 0; w < stored[k].length; w++) left[k].bytes[w] = *at(stored[k].at + w, 1);
		}
	}
	printf("qpu-run: %d jobs, %d failed", argc - 2, failed);
	if (s_strict) printf(", %d undefined or misplaced words or addresses", s_undefined);
	/* QPURUN_STEPS=1: how many instructions a batch of 16 pixels runs, which a program with branches does not say */
	if (getenv("QPURUN_STEPS") != NULL && s_batches != 0) printf(", %.1f instructions for each 16 pixels", (double)s_steps / (double)s_batches);
	if (getenv("QPURUN_STEPS") != NULL && s_batches == 0 && s_begun != 0) printf(", for each 16 threads of %lu %.1f instructions and %.1f lookups of %.1f words, %.1f lines, %.1f switches", 16 * (unsigned long)s_begun, (double)s_steps / (double)s_begun, (double)s_lookups / (double)s_begun, (double)s_words / (double)s_begun, (double)s_lines / (double)s_begun, (double)s_switches / (double)s_begun);
	printf("\n");
	uint32_t ran = s_times != NULL ? MOST_TIMES : 0; /* up to the last that any thread came to */
	while (ran > 0 && s_times[ran - 1] == 0) ran--;
	for (uint32_t k = 0, no = 0; k < ran; k++) { /* (what no thread came to is left out, where it is much) */
		struct v3d_qpu_instr i; uint64_t packed;
		if ((no = s_times[k] == 0 ? no + 1 : 0) > 8) continue;
		memcpy(&packed, at(s_from + 8 * k, 8), 8);
		if (strayed || !v3d_qpu_instr_unpack(&device, packed, &i)) break;
		printf("%8.2f %5u  %s", (double)s_times[k] / (double)(s_begun != 0 ? s_begun : 1), k, v3d_qpu_decode(&device, &i));
		if (s_lines_at != NULL && s_lines_at[k] != 0) printf("    [%.1f lines]", (double)s_lines_at[k] / (double)s_times[k]);
		printf("\n");
	}
	return failed != 0 || s_undefined != 0;
}
#endif
