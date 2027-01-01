// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* pipeline.h: what the Metal plug-in asks of the compiler: a pipeline's two functions, as Metal hands them over, into the three
 * programs that the GPU runs for it, with what a draw has to know about them. Plain C and nothing of Mesa's or LLVM's: the
 * plug-in loads the compiler as a library of its own (libBroadcomV3D71Compiler.dylib) and knows only this file. */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum { V3DC_VERSION = 61, V3DC_ATTRIBUTES = 16, V3DC_PLACES = 31, V3DC_FLAG_WORDS = 3, V3DC_SAMPLERS = 16, V3DC_OWN_SAMPLERS = 8, V3DC_KNOWN = 16, V3DC_KNOWN_GROUPS = 255, V3DC_KEYS = 16, V3DC_USED_WORDS = 8,
       V3DC_STEPS = 96, V3DC_LOOKUPS = 24 };

/* A texture that a function writes, in a number: its MTLPixelFormat, and in what order a view gives its channels, by the four MTLTextureSwizzle
 * (3 bits each, kept so that the usual order is 0) */
#define V3DC_IMAGE(format, red, green, blue, alpha) \
	((uint32_t)(format) | (uint32_t)(((red) ^ 2u) | ((green) ^ 3u) << 3 | ((blue) ^ 4u) << 6 | ((alpha) ^ 5u) << 9) << 16)
/* With this added, a kernel's texture is rows of pixels in memory that the GPU has, one after the other, and the program may store right there
 * (v3dc_kernel.rows says whether it does): no copy of it in the GPU's own order is needed. Its rows have so many bytes that a pixel's divide them and the address */
#define V3DC_IMAGE_ROWS (1u << 31)
#define V3DC_IMAGE_FORMAT(image) ((image) & 0xffffu)
#define V3DC_IMAGE_SWIZZLE(image, channel) (((image) >> (16 + 3 * (channel)) & 7u) ^ ((channel) + 2u))

/* What a program wants in a word of its stream of uniforms, which is written anew for each draw */
enum v3dc_uniform_kind {
	V3DC_CONSTANT,                  /* `value` */
	V3DC_VIEWPORT_X_SCALE,          /* half the viewport's width in pixels, times `xy_granularity`, a float */
	V3DC_VIEWPORT_Y_SCALE,          /* half its height likewise; negative where y goes up */
	V3DC_VIEWPORT_Z_OFFSET,         /* a float: depth = z / w * scale + offset */
	V3DC_VIEWPORT_Z_SCALE,
	V3DC_BUFFER_ADDRESS,            /* the GPU's address of byte `value` of the stage's buffer `buffer` */
	V3DC_TEXTURE,                   /* `value` and the GPU's address of the record (TEXTURE_SHADER_STATE) of the stage's
					 * texture `buffer`; with no texture there, the lowest four bits of `value` alone */
	V3DC_SAMPLER,                   /* `value` and the address of the record (SAMPLER_STATE) of the stage's sampler `buffer`;
					 * from V3DC_SAMPLERS on, of the function's own sampler `buffer` - V3DC_SAMPLERS. V3DC_NEAREST more:
					 * the same sampler, but the nearest pixel of the nearest level, for a texture of whole numbers.
					 * V3DC_TEXEL more: what it says of places outside alone, for a program that mixes the pixels itself
					 * (v3dc_mixing): the nearest pixel of the nearest level, with no limits to the level and no bias */
	V3DC_SPILL_ADDRESS,             /* the address of memory for the program to put values aside: four times spill_bytes
					 * for each of the GPU's processors */
	/* what the stage's texture `buffer` is, as its level 0 (a view: its first level) has it: width, height, depth of a
	 * texture of three dimensions, slices of an array (cubes of a cube array), levels, samples */
	V3DC_TEXTURE_WIDTH, V3DC_TEXTURE_HEIGHT, V3DC_TEXTURE_DEPTH, V3DC_TEXTURE_LAYERS, V3DC_TEXTURE_LEVELS, V3DC_TEXTURE_SAMPLES,
	/* a kernel's: the threadgroups of the dispatch along dimension `buffer`, the place in it of the first that this job runs (a large
	 * dispatch is several jobs), the threads of a threadgroup along it, the
	 * address of the dispatch's threadgroup memory (shared_bytes for each threadgroup, one after the other), its bytes
	 * for one threadgroup; the address of byte `value` of buffer `buffer` as storage, and that buffer's bytes */
	V3DC_GROUPS, V3DC_GROUP_FIRST, V3DC_GROUP_SIZE, V3DC_SHARED_ADDRESS, V3DC_SHARED_BYTES, V3DC_STORAGE_ADDRESS, V3DC_STORAGE_BYTES,
	V3DC_PARAMETER,                 /* word `value` of what the dispatch or the draw says of itself: the grid's threads along x, y, z,
					 * or V3DC_LAYER_WORD and those after it, or V3DC_PATCH_POINTS_WORD and those after it */
	V3DC_IMAGE,                     /* `value` and the address of the record (TEXTURE_SHADER_STATE) of texture `buffer`, which the
					 * kernel writes: of the copy that the GPU writes in its own layout */
	V3DC_BLEND_COLOUR,              /* the encoder's blend colour, a float: red, green, blue or alpha by `buffer` */
	V3DC_OPTIONAL_ADDRESS,          /* as V3DC_BUFFER_ADDRESS, of a buffer that the function asks for whether it is set: 0 if not */
	V3DC_PATCH_INDICES,             /* the address of byte `value` of a draw's control point indices: of its buffer, with the draw's offset added.
					 * They are in none of the stage's buffers and have no number there: `buffer` is 0 and says nothing. Only in
					 * vertex programs made with v3dc_patch.index_bytes; a draw without such a buffer cannot be drawn with them. And
					 * of those made with V3DC_UNSHARED, a draw's indices */
	V3DC_SAMPLER_LEVEL,             /* of the stage's sampler `buffer` a float, by `value`: V3DC_LEAST_LEVEL and so on, as it is bound (an encoder may
					 * set the limits beside it). Only in programs with v3dc_textures.mixed */
	V3DC_PROGRAM_ADDRESS,           /* the GPU's address of byte `value` of this program itself, behind its instructions: v3dc_program.table_words */
	V3DC_MESH_ADDRESS,              /* the address of a part of a mesh draw's memory, `buffer`: V3DC_MESH_GRIDS and so on. Only with V3DC_MESHES */
	V3DC_TEXTURE_TABLE,             /* the address of a row for each of v3dc_textures.table_count places of the stage's table, at a multiple of 64. Only
					 * with V3DC_TEXTURE_ROWS */
	V3DC_ROWS_ADDRESS, V3DC_ROWS_BYTES, /* of texture `buffer`, one of v3dc_kernel.rows: the address of its first pixel, and the bytes from a row to the next */
	V3DC_NOWHERE,                   /* the address of 16 bytes that a kernel with v3dc_kernel.rows may write, for pixels outside of the texture. Nobody reads them */
	V3DC_TEXTURE_STEP,              /* 1/512 of a pixel of the stage's texture `buffer`, as a place from 0 to 1 counts it: 1 / (512 * its width) for `value` 0, its height 1, its depth 2, a
					 * float. Of its level 0 (a view: its first level); 0 without a texture. See v3dc_mixing.unit */
	V3DC_HANDED_STEP,               /* only in vertex programs: the same of texture `buffer` of the FRAGMENT function, for axis `value` & 255, if its sampler `value` >> 8 (from V3DC_SAMPLERS on the
					 * function's own) has two linear filters and the usual way and the texture unit mixes the texture's pixels: 1/512 for a sampler that counts in pixels; else
					 * 0. See v3dc_pipeline.carried */
	V3DC_KNOWN_WORD,                /* only in fragment programs: a float of the contents that the program was made for, the word with the bit `value` in v3dc_used; with the other sign if
					 * `buffer` is 1. See v3dc_options.fragment_moves */
};
/* What a draw of meshes has in memory (compiler/mesh.c). Grids: for each object threadgroup how many mesh threadgroups it wants along x, y, z, and a word
 * of nothing. Records: for each mesh threadgroup the number of its object threadgroup, and its own number in that one's grid. Payloads: for each object
 * threadgroup v3dc_kernel_options.payload_bytes, rounded up to 16. Slots: what each mesh threadgroup makes, v3dc_kernel.mesh.bytes, whose first word
 * is how many primitives it has: 0 before the job begins */
enum { V3DC_MESH_GRIDS, V3DC_MESH_RECORDS, V3DC_MESH_PAYLOADS, V3DC_MESH_SLOTS };
/* A row: a texture's record (TEXTURE_SHADER_STATE), and from byte 32 on its width, height, depth, slices, levels and samples as V3DC_TEXTURE_WIDTH and so
 * on have them. All words are 0 where there is no texture, and the record is then one that gives 0. */
enum { V3DC_ROW_BYTES = 64, V3DC_ROW_SIZES = 32 };
/* The least level is not below 0, and the greatest not below the least */
enum { V3DC_LEAST_LEVEL, V3DC_GREATEST_LEVEL, V3DC_LEVEL_BIAS };

/* The words of V3DC_PARAMETER, which are one row of numbers for all kinds of programs; what a number means goes by the kind:
 *   all        96 the job's log
 *   kernels    0-2 the grid, 4-7 attributes, 8-38 strides, 40-41 attributes along z, 42-43 a mesh function's views (compiler/mesh.c)
 *   draws      16-25 layers, viewports, views, stencil, 32 the alpha test, 48-79 patches and unshared vertices.
 *              Kept free for what is to come: 26-31 a picture drawn in parts, 33-39 functions of tiles
 *   compiler   its own, which copy_program() makes other kinds of: 80 V3DC_PATCH_INDICES, 81 V3DC_TEXTURE_TABLE, 84-87 V3DC_MESH_ADDRESS, from 128 on
 *              V3DC_SAMPLER_LEVEL, 256-351 V3DC_TEXTURE_STEP, 1024-1535 V3DC_KNOWN_WORD, 4096-8191 V3DC_HANDED_STEP
 * Words of V3DC_PARAMETER of a vertex function's programs: the layer that is drawn for now and how many the pass has (v3dc_options.layers),
 * and the viewport and how many are set (.viewports) */
enum { V3DC_LAYER_WORD = 16, V3DC_LAYERS_WORD, V3DC_VIEWPORT_WORD, V3DC_VIEWPORTS_WORD,
       V3DC_BASE_VERTEX_WORD,           /* [[base_vertex]] */
       /* of both functions' (.views): the view that is drawn for, how many there are, and what it adds to the layer and to the viewport */
       V3DC_VIEW_WORD, V3DC_VIEWS_WORD, V3DC_VIEW_LAYER_WORD, V3DC_VIEW_VIEWPORT_WORD,
       /* of a fragment program made with v3dc_options.stencil_alone: which pixels it leaves. A bit of the lowest eight: those whose stencil
	* value has it; V3DC_STENCIL_ANY: all that the function does not give up itself */
       V3DC_STENCIL_WORD };
enum { V3DC_STENCIL_ANY = 0x101 };
/* Of a fragment program made with v3dc_options.alpha_test: the float that it compares the first colour's alpha with */
enum { V3DC_ALPHA_WORD = 32 };

/* v3dc_options.pixels: less than 8,192, of which the GPU gets a corner wrong */
enum { V3DC_PIXELS_ACROSS = 7680 };
/* Words of a kernel's programs beside its grid's size: of its attributes (v3dc_kernel_options.fetches) the first element, and the last
 * thread that has one of its own, along x and y; from the third on the stride of each buffer whose own is V3DC_STRIDE_LATER; and the
 * first and the last along z, which nothing but [[grid_origin]] and [[grid_size]] asks for */
enum { V3DC_ORIGIN_WORD = 4, V3DC_LAST_WORD = 6, V3DC_STRIDE_WORD = 8, V3DC_ORIGIN_Z_WORD = 40, V3DC_LAST_Z_WORD = 41 };
/* Of a mesh and an object function: the view of the draw that the dispatch is for ([[amplification_id]]), and how many there are */
enum { V3DC_MESH_VIEW_WORD = 42, V3DC_MESH_VIEWS_WORD = 43 };
/* A word of all kernels that write text to a log (V3DC_PRINTS): the address of the job's log, or 0 for none */
enum { V3DC_LOG_WORD = 96 };
/* What a fragment program asks of the pass's tiles, which are Metal's and not the GPU's: from V3DC_TILE_WORD on enum v3dc_tile_word. And from
 * V3DC_THREADGROUP_WORD on, for each of 31 indices, the address of what it has in the threadgroup memory of the pass's first tile
 * (setThreadgroupMemoryLength:offset:atIndex:): the pieces of the other tiles follow, V3DC_TILE_BYTES each, row after row and layer after layer. Then it
 * asks for V3DC_LAYER_WORD too. */
enum { V3DC_TILE_WORD = 33, V3DC_THREADGROUP_WORD = 97 };
enum v3dc_tile_word {
	V3DC_TILE_LAST_X, V3DC_TILE_LAST_Y,     /* the sides in pixels less one; they are powers of two */
	V3DC_TILE_WIDE, V3DC_TILE_HIGH,         /* and which powers */
	V3DC_TILES_ACROSS, V3DC_TILES_DOWN,     /* how many there are, those over the picture's edges too */
	V3DC_TILE_BYTES,                        /* of threadgroup memory for each */
};
/* What is at the start of a log, and is set by whoever starts the job: `used` to the bytes of this, `bytes` to those of the whole, `least` to the least
 * MTLLogLevel that is wanted, `lost` to 0. The lines follow, each a multiple of 4 bytes: the GPU's address of its v3dc_print in the program's memory,
 * and the numbers. Behind the last line are noughts, if there were noughts before. */
struct v3dc_log {
	uint32_t used, bytes, least, lost;
};
/* What the compiler knows of a call that writes text; the texts follow, each with its nought: the log's subsystem and category, if `texts` is 3, and the
 * format */
enum { V3DC_PRINT_MARK = 0x746e7270 };
struct v3dc_print {
	uint32_t mark, kind;            /* V3DC_PRINT_MARK; an os_log_type_t */
	uint32_t bytes;                 /* of the numbers, not made a multiple of anything */
	uint32_t texts, text_bytes;
};
enum { V3DC_UNSHARED = 4 };              /* v3dc_options.corners */
/* Words of the vertex programs of a pipeline for patches (v3dc_options.patch), beside those from V3DC_LAYER_WORD on: how many control points
 * a patch of the draw has, as the draw says it, which may be another number than the function's (get_num_patch_control_points() gives the
 * draw's); and from the second on, for each of the 31 buffers, the stride in bytes that was set with it, asked for where a fetch has
 * V3DC_STRIDE_LATER. They end at word 79. (V3DC_STRIDE_WORD would not do: from buffer 8 on those are the vertex programs' other words.) */
enum { V3DC_PATCH_POINTS_WORD = 48, V3DC_PATCH_STRIDE_WORD = 49 };
/* The first of these is, of vertex programs made with V3DC_UNSHARED, how they find their vertex: the bytes of an index, 2 or 4, or 0 for a draw
 * without, times V3DC_UNSHARED_BYTES, and V3DC_UNSHARED_STRIP added where the primitives are a strip. Without V3DC_UNSHARED they do not ask. */
enum { V3DC_UNSHARED_WORD = V3DC_PATCH_POINTS_WORD, V3DC_UNSHARED_STRIP = 1, V3DC_UNSHARED_BYTES = 4 };
#define V3DC_STRIDE_LATER 0xffffffffu

/* A sampler's number is below V3DC_NEAREST, and with V3DC_NEAREST added below V3DC_SAMPLER_RECORDS. Programs with v3dc_textures.mixed, and no
 * others, have numbers from V3DC_TEXEL on too, below V3DC_ALL_SAMPLER_RECORDS */
enum { V3DC_NEAREST = V3DC_SAMPLERS + V3DC_OWN_SAMPLERS, V3DC_SAMPLER_RECORDS = 2 * V3DC_NEAREST, V3DC_TEXEL = V3DC_SAMPLER_RECORDS,
       V3DC_ALL_SAMPLER_RECORDS = 3 * V3DC_NEAREST };

/* What a program does that mixes the pixels of a texture itself, where the GPU does not: those of 32-bit floats, and those of any format where a
 * sampler asks for another way than the usual mix. It is made for the filters of the samplers that such textures meet; without one of both
 * together there is nothing to mix, and `textures` is 0. Without gaps: a user may take the whole as a part of a program's name. */
struct v3dc_mixing {
	uint32_t textures;              /* of v3dc_textures.units, those that meet a sampler (v3dc_textures.met) whose pixels the program has to mix */
	uint32_t filters[2];            /* v3dc_filters() of each of the stage's samplers that these meet, four bits each from the lowest on; 0 for all
					 * others. (The function's own samplers the compiler knows.) */
	uint32_t ways;                  /* enum v3dc_way of the same samplers, two bits each from the lowest on */
	uint32_t unit;                  /* of `textures`, those whose usual mix is the texture unit's: of them the program does the other ways alone. The
					 * cubic way is for these, since Apple's GPUs mix 32-bit floats linearly for such a sampler, too. And where a sampler with two linear
					 * filters asks for the usual mix, the program puts the place to the nearest 1/256 of a pixel, which the unit would cut (place_nearest() in
					 * mixing.c): a user asks for that where a pixel beside may be so large that 1/256 of it is seen, of 16-bit floats */
	uint32_t to_one, to_either_one; /* of these, those whose numbers are from 0 to 1, and from -1 to 1: what the cubic way gives stays in there */
	uint32_t must;                  /* 1: a sample is done in another way than the usual, so a program without this gives another picture. (0: the
					 * nearest pixels, which are better than nothing) */
	/* And apart from the pixels: of the stage's buffers, a bit each, those that are not set and that it may read further than V3DC_ZERO_BYTES
	 * into (`far`): what it reads of them is 0, and what it writes there goes nowhere. */
	uint32_t unset;
};
/* So many zeros a user has for a buffer that is not set */
enum { V3DC_ZERO_BYTES = 1 << 16 };
/* A thread's place in the grid stays below 2^24, with a threadgroup that is not whole at the end: v3dc_kernel.small_places */
enum { V3DC_MOST_PLACES = (1 << 24) - 1024 };
/* What a sampler makes of the pixels around: a mix by how near they are, the least or the greatest of those that count, for each channel; or a mix
 * of 4 by 4 (Catmull and Rom's curve through the pixels), in two dimensions */
enum v3dc_way { V3DC_WAY_MIX, V3DC_WAY_LEAST, V3DC_WAY_GREATEST, V3DC_WAY_CUBIC };
/* The way of one of the function's own samplers (v3dc_textures.own_samplers) */
static inline enum v3dc_way
v3dc_own_way(uint64_t bits)
{
	const unsigned reduction = bits >> 58 & 3;
	return reduction == 1 ? V3DC_WAY_LEAST : reduction == 2 ? V3DC_WAY_GREATEST : (bits >> 9 & 3) == 2 || (bits >> 11 & 3) == 2 ? V3DC_WAY_CUBIC : V3DC_WAY_MIX;
}
/* The lowest two bits, and in the next two the sampler's mip filter (0 none, 1 nearest, 2 linear), or 3: places are counted in pixels */
enum { V3DC_MAG_MIXES = 1, V3DC_MIN_MIXES = 2, V3DC_IN_PIXELS = 12 };
/* 0: there is nothing to mix, and the texture unit does it all */
static inline uint32_t
v3dc_filters(bool mag, bool min, uint32_t mip, bool pixels)
{
	return !mag && !min && (mip != 2 || pixels) ? 0 : (mag ? V3DC_MAG_MIXES : 0) | (min ? V3DC_MIN_MIXES : 0) | (pixels ? V3DC_IN_PIXELS : mip << 2);
}

struct v3dc_uniform {
	uint8_t kind, buffer;
	uint32_t value;
};

/* What a fragment function says of the stencil itself ([[stencil]]), which Metal takes in the place of the encoder's reference value */
enum v3dc_stencil {
	V3DC_STENCIL_NONE,              /* nothing */
	V3DC_STENCIL_KNOWN,             /* v3dc_pipeline.stencil_value, for every pixel */
	V3DC_STENCIL_EACH,              /* a value for each pixel, or for each sample. No way is known to hand one to the GPU: the program leaves it
					 * out, and whoever draws makes the draw again with programs of v3dc_options.stencil_alone */
};

struct v3dc_program {
	const uint64_t *code;           /* the GPU reads one instruction past the last: a pad of 8 bytes has to follow in its memory */
	uint32_t instructions;
	uint32_t table_words;           /* the last so many of `instructions` are none, but numbers that the program reads: the module's larger
					 * constants. They are copied, kept and freed with it, and only V3DC_PROGRAM_ADDRESS knows of them */
	const struct v3dc_uniform *uniforms;
	uint32_t uniform_count;
	bool four_threads, single_segment;
	uint32_t spill_bytes;           /* a thread's part of the memory for it, the same in all of a pipeline's programs that put something
					 * aside; 0: this one puts nothing aside */
};

/* A vertex attribute that the programs read, in the order of the records after the shader record. (Of a pipeline for patches there are
 * V3DC_PATCH_POSITION and V3DC_PATCH_RECORD alone, each only if the programs read something of it.) */
struct v3dc_attribute {
	uint8_t location;               /* Metal's attribute index, below V3DC_PLACES */
	uint8_t bin_values, values;     /* how many of its numbers the program for sorting reads, and the one for drawing */
	uint8_t floats;                 /* 1: they are floats for the function. Whole numbers in the buffer are to be made ones (200 is 200.0) */
};

#define V3DC_ELSEWHERE (1u << 31)

/* Where a stage's function goes by addresses that it finds in memory: the places where it finds them, each a buffer's index and the byte in it,
 * so that a draw can look there. `all`: there are others, or more than there is room for. */
enum { V3DC_FOUND = 12 };
struct v3dc_reach {
	uint8_t count;
	bool all;
	struct {
		uint8_t buffer;
		uint32_t offset;
	} at[V3DC_FOUND];
};

/* Where a fragment program looks in its textures, for whoever wants to know before it runs which pixels of a texture a draw can read (compiler/regions.c). A place is made in steps from numbers of the
 * vertices, constants and words of buffers. A step with the least and the greatest that its parts can be gives the least and the greatest of its own; a part is a step before it. A pixel's number is rounded
 * at each step, as a 32-bit float. The steps are of no use for one pixel: some say only that a number is one of two. */
enum v3dc_step_kind {
	V3DC_STEP_NUMBER,               /* `value`, a float */
	V3DC_STEP_HANDED,               /* number `a` of those that the vertex program hands on, in its order and behind the vertex's place, as it comes to the pixel */
	V3DC_STEP_PIXEL,                /* where the pixel, or its sample, is in the pass: `a` 0 across, 1 down */
	V3DC_STEP_WORD, V3DC_STEP_HALF_WORD, V3DC_STEP_WHOLE_WORD, /* at byte `value` of the stage's buffer `buffer`: a float, one of 16 bits, a whole number of 32 with a sign */
	/* of the steps `a` and `b` */
	V3DC_STEP_MORE, V3DC_STEP_LESS, V3DC_STEP_TIMES, V3DC_STEP_OVER, V3DC_STEP_LEAST, V3DC_STEP_GREATEST,
	V3DC_STEP_EITHER,               /* one of the two, or between them */
	/* of `a`: without its sign, the whole number below it, the one towards 0, rounded to a float of 16 bits */
	V3DC_STEP_SIZE, V3DC_STEP_FLOOR, V3DC_STEP_CUT, V3DC_STEP_HALF,
	V3DC_STEP_WHOLE,                /* `a`, as long as that is a whole number of 32 bits with a sign: beyond them nothing is known */
	V3DC_STEP_UNSIGNED,             /* `a`, as long as that is not less than 0 */
};
/* What is known of all lookups of a texture together */
enum v3dc_region {
	V3DC_REGION_NONE,               /* there are none */
	V3DC_REGION_EXACT,              /* at two numbers from the vertices, as they come */
	V3DC_REGION_BESIDE,             /* at places that `lookups` says */
	V3DC_REGION_UNKNOWN,            /* one may be anywhere */
};
struct v3dc_regions {
	bool told;                      /* else nothing here holds, and the program may read any texture anywhere */
	uint8_t step_count, lookup_count;
	uint8_t textures[32];           /* enum v3dc_region */
	struct v3dc_step {
		uint8_t kind, buffer, a, b;
		uint32_t value;
	} steps[V3DC_STEPS];
	struct v3dc_lookup {
		uint8_t texture, sampler;       /* the second as a uniform V3DC_SAMPLER names it; not of one that `counts` */
		uint8_t counts;                 /* a pixel's own numbers, without a sampler (Metal's read()) */
		uint8_t place[2];               /* the steps that are the place: across, down */
		uint8_t by[2];                  /* and those of an offset in pixels; 0xff: there is none */
	} lookups[V3DC_LOOKUPS];
};

struct v3dc_pipeline {
	uint32_t version;               /* V3DC_VERSION */
	char error[256];                /* empty, or why there are no programs: then nothing else here holds */
	char vertex_name[96], fragment_name[96];
	struct v3dc_program fragment, vertex, bin;      /* bin: the vertex function again, positions only, for sorting by tile */
	struct v3dc_attribute attributes[V3DC_ATTRIBUTES];
	uint32_t attribute_count;
	uint32_t vertex_buffers, fragment_buffers;      /* the buffers each stage reads, a bit for each index; also by v3dc_patch.fetches */
	uint32_t vertex_written, fragment_written;      /* and those that it writes, which are not among them; and V3DC_ELSEWHERE */
	uint8_t vertex_beyond[5];       /* v3dc_keys.beyond */
	/* What the vertex function reads as the GPU draws, once more in each tile, after all of the pass's vertex functions have written and
	 * among its fragments: buffers, a bit for each index, and V3DC_ELSEWHERE for addresses that it finds in memory. Attributes are not
	 * among them, but what the program of a patch fetches itself is, all but the control point indices, which have no number. */
	uint32_t vertex_drawn;
	uint32_t vertex_far, fragment_far;              /* the buffers that each may read or write beyond their first V3DC_ZERO_BYTES: v3dc_mixing.unset */
	uint32_t vertex_keeps, fragment_keeps;          /* and those whose addresses it puts into memory or takes apart: not all of such a use is among the ones before */
	/* What V3DC_ELSEWHERE stands for: in vertex_drawn, in vertex_written, in fragment_written; and vertex_takes all that the vertex function reads
	 * so, also for what it writes alone. (Of a function that writes nothing the last is empty.) And what the fragment function reads so. */
	struct v3dc_reach vertex_finds, vertex_puts, fragment_puts, vertex_takes, fragment_takes;
	/* The vertex function takes something from what it writes (it counts, or adds to what is there), so that it has to run once for each
	 * vertex. The GPU does that for lists; a vertex of a strip it runs again for each primitive that has it. (Whether what it reads by addresses
	 * that it finds is what it writes, only a draw knows: vertex_takes.) */
	bool vertex_counts;
	/* The textures and samplers that a stage's function names, a bit for each number; and the samplers
	 * that the function describes itself, each as Metal's compiler packs one into 64 bits: from bit 0 three bits each for
	 * the s, t and r address (0 clamp to zero, 1 clamp to edge, 2 repeat, 3 mirrored repeat), two each for the mag, min and
	 * mip filter (0 nearest, 1 linear, 2 bicubic; mip: 0 none, 1 nearest, 2 linear), bit 15 pixel coordinates, four bits compare
	 * function (1 less, 2 less or equal, 3 greater, 4 greater or equal, 5 equal, 6 not equal, 7 always, 8 none), four bits
	 * anisotropy less one, 16 bits least and 16 bits greatest level as halves, two bits border colour (0 transparent black,
	 * 1 opaque black, 2 opaque white), two bits reduction (0 a mix, 1 the least, 2 the greatest; 0 too where not all three
	 * filters are linear). Its bias, a half, stands apart. */
	struct v3dc_textures {
		/* Where the texture and the sampler of each number come from, which `buffer` of a uniform and the masks here and below name.
		 * For a place in the stage's table (`buffer` 0xff: the one at `index`) the number is the place, if that is one of these
		 * numbers. For the others the 64 bits of a texture's or a sampler's gpuResourceID are in an argument buffer, the stage's
		 * buffer `buffer`, `offset` bytes into it: to be read there when the job is about to run. */
		struct v3dc_place {
			uint8_t buffer, index;
			uint8_t level;          /* a texture that is written: this one of its levels */
			uint8_t zero;
			uint32_t offset;
		} texture_places[32], sampler_places[V3DC_SAMPLERS];
		uint16_t formats[32];           /* of the textures written: the MTLPixelFormat that the program writes */
		bool elsewhere;                 /* the number of some texture or sampler is not its place in the stage's table */
		uint32_t textures, textures_3d, samplers;
		uint32_t textures_buffer;       /* the textures that are a buffer's elements (MTLTextureTypeTextureBuffer) */
		uint32_t textures_ms;           /* and those with several samples for a pixel, which the function reads one by one */
		uint32_t compared;              /* the textures whose depths are compared with a reference */
		uint32_t own_sampler_count;
		uint64_t own_samplers[V3DC_OWN_SAMPLERS];
		uint16_t own_biases[V3DC_OWN_SAMPLERS];
		uint8_t units[32];              /* k where the numbers of texture k come back as wide as its format is, 0xff elsewhere */
		uint32_t met[32];               /* the samplers that texture k is sampled with for floats, and not to compare: a bit for each number, the
						 * function's own from V3DC_SAMPLERS on */
		uint32_t mixed;                 /* v3dc_mixing.textures of what the programs were made for, but for those that only have their places put right */
		uint32_t table_first, table_count; /* the places that have rows (V3DC_TEXTURE_TABLE) and are in none of the masks */
	} vertex_textures, fragment_textures;
	uint32_t render_targets;                        /* the colour attachments written */
	/* The textures (of v3dc_textures.units) whose numbers the fragment program hands on as they come, as 16-bit floats, to attachments of
	 * 8 bits a channel (v3dc_targets.unorm8): it is for textures of 8 bits a channel there. For others one made without `unorm8`. */
	uint32_t fragment_halves;
	/* What the fragment program may read of its buffers although the function does not, and it does nothing with it: a bit for each buffer, and for each of
	 * these the byte before which it stays. It is for buffers with memory of the GPU's there, or that are not set (V3DC_ZERO_BYTES). For others one made with
	 * v3dc_options.fragment_near. No bits: it reads what the function reads. */
	struct v3dc_ahead {
		uint32_t buffers;
		uint16_t ends[V3DC_PLACES];
		uint32_t behind;        /* a bit for each buffer of whose last word it may read the next one too, and that has to be bound at a multiple of four bytes (join_narrow()) */
	} fragment_ahead;
	struct v3dc_regions fragment_regions;
	float xy_granularity;
	/* For the shader record: Mesa's names, shortened */
	bool writes_z, disable_early_z, uses_center_w, uses_primitive_id, locks_scoreboard_on_first_switch, uses_implicit_point_line_varyings;
	bool each_sample;                               /* the fragment program is for a sample, not for a pixel: a pass of four runs it four times */
	bool writes_point_size;                         /* the vertex programs give each vertex its size (made with v3dc_options.points) */
	bool sizes_points;                              /* the vertex function writes a point's size, or the fragment function reads where in a point it is: points need programs made for them */
	bool writes_layer, writes_viewport;             /* the vertex function says which layer, which viewport its primitive goes to */
	bool chooses_viewport;                          /* the same, but not for that a view may be for another one (v3dc_options.views) */
	bool asks_base_instance;                        /* the vertex function takes the draw's base instance by itself */
	bool prints;                                    /* one of the functions writes text to a log, which the programs leave out */
	uint8_t stencil, stencil_value;                 /* enum v3dc_stencil */
	bool reads_targets;                             /* the fragment function reads what the attachments hold */
	uint8_t targets_read;                           /* the attachments of which the fragment program may read what the tile holds, a bit each: for the function, or to blend
							 * and convert by itself. It reads no other */
	/* Of its own for each pixel of the tile ([[imageblock_data]]): so many bytes, in the pass's last render targets, sixteen in each from the last on
	 * downwards. They are of 128 bits, are made nought at the pass's start, and nothing loads or stores them. */
	uint32_t tile_bytes;
	uint32_t threadgroup_buffers;                   /* the fragment program's, in the pass's threadgroup memory: a bit for each index */
	uint32_t vertex_images, fragment_images;        /* the textures that each function writes, a bit for each number */
	uint8_t varyings;                               /* that the fragment program takes */
	uint32_t flat[V3DC_FLAG_WORDS], no_perspective[V3DC_FLAG_WORDS], centroid[V3DC_FLAG_WORDS];     /* 24 varyings a word */
	struct v3dc_stage {
		uint32_t vpm_input_size, vpm_output_size;
		uint32_t input_segments, output_segments, cache_batches;        /* Mesa's vpm_config: As, Ve, Vc */
		bool reads_vertex_id, reads_instance_id, reads_base_instance;
	} bin_stage, vertex_stage;
	/* What of v3dc_options.known the programs depend on: a bit for each four bytes, counted through the pieces of the stage alone in
	 * their order, each piece from a new bit on. With anything else at the other places they are the same programs, bit for bit. Places
	 * after the last bit (V3DC_USED_WORDS * 32) count as used. */
	struct v3dc_used {
		uint32_t words[V3DC_USED_WORDS];
	} fragment_used, vertex_used;
	/* Of a program made with V3DC_LATE or V3DC_EXACTLY: the words of `fragment_used` of which the lower two bytes count, and those of which the upper two do. The other half of such a word may
	 * hold what nobody has written: numbers of 16 bits lie in a buffer with gaps between them */
	uint32_t fragment_lower[V3DC_USED_WORDS], fragment_upper[V3DC_USED_WORDS];
	uint32_t fragment_way;          /* how the fragment program was made of its function, for v3dc_options.fragment_way */
	/* The fragment function's textures for which the vertex program puts all places to the nearest 1/256 of a pixel (V3DC_HANDED_STEP): of these no program is needed that does it itself
	 * (v3dc_mixing.unit) */
	uint32_t carried;
	/* Which pixels the fragment function gives up hangs on nothing that moves (compiler/still.c): on words at known places of its buffers, and on pixels of `textures`, a bit for each, all looked up at the
	 * same two numbers from the vertices as they come, `place`: across and down, by their numbers as V3DC_STEP_HANDED has them. As long as those are what they were the same pixels are given up, each by what
	 * its square of 2 x 2 has. `told` false: it gives none up, or it is not known */
	struct v3dc_still {
		uint32_t textures;
		uint8_t place[2];
		bool told;
		uint8_t nothing;
	} fragment_still;
	/* Of v3dc_options.fragment_moves the words that the program takes from its uniforms (V3DC_KNOWN_WORD): it is right for whatever number is there, and for the rest of the contents that it was made
	 * for. They are among fragment_used as well */
	struct v3dc_used fragment_moves;
};

/* What the fragment program has to know of the colour attachments beyond their number, a bit for each in the masks. Bytes and
 * pairs of bytes without gaps: a user may take the whole as a part of a program's name. */
enum { V3DC_ALPHA_PLACE = 4 };

struct v3dc_targets {
	uint8_t unorm16, snorm16;       /* 16 bits a channel, normalised: the GPU holds these as integers, and the program converts */
	uint8_t snorm8;                 /* 8 bits a channel with a sign, likewise */
	uint8_t alpha;                  /* one channel, which is alpha (A8Unorm): the GPU has it as red */
	/* Attachments that the program blends itself, with what the tile holds: the GPU's own blending has no second colour from the
	 * function, and works with 8-bit and 16-bit float targets alone. The GPU's blending is to be off for these. */
	uint8_t blended;
	/* Attachments whose colour is the function's and the tile's, put together bit by bit in the attachment's own format: the program does it
	 * too, and nothing blends there. `logic` is Metal's private MTLLogicOperation. (Neither Copy nor Noop need a program.) */
	uint8_t logical, logic;
	uint8_t moved;                  /* the function's outputs go to other attachments: `places` */
	/* 8 bits a channel, normalised, among float32_targets: the program gives 16-bit floats where all that it writes are numbers of textures,
	 * which come in 16 bits, as they are. Rounded to 8 bits it is the same, and up to four instructions less. */
	uint8_t unorm8;
	/* 10 bits a channel of -0.75 to 1.25; `formats` says which of the kinds: with 8 bits of alpha in another picture (RGB10A8_2P_XR10, and _sRGB), with ten in
	 * the same, each channel in the upper ones of 16 (BGRA10_XR, in `unorm16` too), or without an alpha (BGR10_XR). Those with two pictures among the first
	 * four attachments, for the alpha goes to the one V3DC_ALPHA_PLACE further, which is the pass's own affair. Blending is always the program's. */
	uint8_t planes;
	struct v3dc_blend {             /* in Metal's numbers: MTLBlendOperation, MTLBlendFactor */
		uint8_t rgb_operation, rgb_source, rgb_destination, alpha_operation, alpha_source, alpha_destination;
	} blends[8];
	uint16_t formats[8];            /* MTLPixelFormat, of the ones in `blended`, in `logical`, in `planes` and in `curved` */
	uint8_t places[8];              /* of each output of the function, if `moved`: every number once. All else here is of the attachments. */
	/* Three floats with one exponent in a word (RGB9E5), which the GPU cannot draw into: it holds the word as an integer, and the program
	 * packs its colour, and takes the word apart where it reads it. Blending is always the program's: `blended`. */
	uint8_t shared;
	uint8_t kept[3];                /* of the attachments in both, those whose red, whose green and whose blue stay as they are */
	/* One or two channels of 8 bits with sRGB's curve (R8Unorm_sRGB, RG8Unorm_sRGB): the GPU has the curve for four alone, and holds these without one. The
	 * program puts it on, and takes it off where it reads them. Blending is always the program's: `blended`. */
	uint8_t curved, nothing;
};

/* Functions that a function calls by reference (Metal's linked functions): each the bitcode of its module, and its name in Metal. `names` may
 * be NULL. One whose name is V3DC_OF_LIBRARY is a module of a dynamic library: each of its functions that has an outside name may be called by that, and
 * none has a number for tables. They come after the others. */
#define V3DC_OF_LIBRARY "(library)"
struct v3dc_linked {
	uint32_t count;
	const char *const *names;
	const void *const *bitcode;
	const size_t *bytes;
};

/* An attribute that a program fetches itself, in Metal's numbers: MTLAttributeFormat, which are MTLVertexFormat's (0: there is no such
 * attribute), and MTLStepFunction, which begin with MTLVertexStepFunction's. `offset` and `stride` are in bytes; the stride may be
 * V3DC_STRIDE_LATER. `buffer` is the stage's, below 31. `rate`: of a kernel's threads or a patch's instances that have one element. */
struct v3dc_fetch {
	uint32_t format, buffer, offset, stride, step, rate;
};
/* Two formats beside those of Metal's header: the one number that such an attribute has is the function's [[vertex_id]], or its [[instance_id]]. It is
 * always fetched by the program, so it has to be among v3dc_patch.fetches; the others are only if there are too many for the GPU. */
enum { V3DC_FORMAT_VERTEX_ID = 43, V3DC_FORMAT_INSTANCE_ID = 44 };

/* What a pipeline draws patches of (tessellation): MTLPatchType's numbers */
enum v3dc_patch_kind { V3DC_PATCH_NONE, V3DC_PATCH_TRIANGLE, V3DC_PATCH_QUAD };

/* The only two attributes that the GPU fetches for a vertex function of patches, by v3dc_attribute.location. Whoever draws makes both: the
 * pipeline's own attributes are fetched by the program (v3dc_patch.fetches), and none of them is in v3dc_pipeline.attributes.
 * V3DC_PATCH_POSITION: where in the patch the vertex is, two 32-bit floats u and v, one for each vertex. A triangle's third is 1 - u - v.
 * V3DC_PATCH_RECORD: what the patch is, four 32-bit integers without a sign (V3DC_RECORD_...), one for each instance that the GPU draws: these
 * are the patches, each once for every instance of the program's draw. */
enum { V3DC_PATCH_POSITION = 0, V3DC_PATCH_RECORD = 1, V3DC_PATCH_POSITION_BYTES = 8, V3DC_PATCH_RECORD_BYTES = 16 };
enum {
	V3DC_RECORD_PATCH,              /* [[patch_id]], and what the elements of the steps by patch and by control point are counted with */
	V3DC_RECORD_PRIMITIVE,          /* the fragment function's [[primitive_id]] */
	V3DC_RECORD_INSTANCE,           /* [[instance_id]], in which the draw's base instance is */
	V3DC_RECORD_STEP,               /* the same counted from 0: [[base_instance]] is the one less the other */
};

/* For a vertex function that Metal runs after tessellation: what the programs have to know of the patches beyond the function. Who makes the
 * pipeline fills it, from the pipeline's descriptor and the MTLFunction. All of it 0: an ordinary vertex function. It is all of 32-bit
 * numbers, without gaps, and what is not used is 0: a user may take the whole as a part of a program's name.
 * With a kind the pipeline draws triangles or their lines, never points, and packed_attributes is all 0. The fragment function's
 * [[primitive_id]] is the record's then, not the GPU's count (uses_primitive_id is false). */
struct v3dc_patch {
	uint32_t kind;                  /* enum v3dc_patch_kind: the function's (MTLFunction.patchType). 0: no patches: see v3dc_options.patch */
	uint32_t points;                /* the control points of a patch that the function was written for, 1 to 32 (MTLFunction.patchControlPointCount).
					 * 0: it does not say, which Metal gives as -1 or as 0, and V3DC_PATCH_POINTS_WORD is taken, the draw's */
	uint32_t index_bytes;           /* 2 or 4: control points are found by indices of so many bytes (V3DC_PATCH_INDICES). 0: without */
	uint32_t any_start;             /* 1: the buffers of `fetches` may start at any byte, which takes longer to read: a load for each byte.
					 * 0: they start at multiples of 4 */
	/* The function's [[stage_in]], by Metal's attribute index. Of a patch's control point k the element is patch * points + k, or the index
	 * at that place. `step` and the element that it takes: 4 (by control point) this one, 3 (by patch) the patch, 2 (by instance) the base
	 * instance and one more for each `rate` instances after it, 0 (constant) element 0. 1 (by vertex) is not for patches. `rate` counts by
	 * instance alone, where it is at least 1; for the others it is 0. */
	struct v3dc_fetch fetches[V3DC_PLACES];
};

struct v3dc_options {
	uint32_t version;               /* V3DC_VERSION */
	uint32_t gpu_patch;             /* V3D 7.1.patch, as the kext tells it */
	uint32_t allowed;               /* V3DC_MESHES and so on, of both functions */
	uint8_t render_targets;         /* the colour attachments that the pass has, a bit each */
	uint8_t float32_targets;        /* of those, the ones that the program gives 32 bits a channel: floats, or integers */
	struct v3dc_targets targets;
	bool fragment_near;             /* the fragment program reads nothing of its buffers beyond what the function reads itself: v3dc_pipeline.fragment_ahead */
	uint8_t samples;                /* 1, or 4 for a pass of four samples a pixel; 2: such a pass, too, of which the functions know two. The
					 * function's sample n is then the GPU's n and n + 2, which lie on the left (0) and on the right (1) */
	uint32_t vertex_wide, fragment_wide;    /* the textures (of v3dc_textures.units) that give 32 bits a channel */
	struct v3dc_mixing vertex_mixing, fragment_mixing;
	/* functions that the vertex and the fragment function call by reference (Metal's linked functions): their bitcode */
	struct v3dc_linked vertex_linked, fragment_linked;
	bool alpha_to_coverage;         /* the first colour's alpha says which samples are drawn */
	bool alpha_to_one;              /* and after that, and before blending, every colour's alpha is 1 */
	/* the MTLVertexFormat of attributes, by location, that the GPU does not read as such: the bytes of a BGRA pixel, and packed floats.
	 * The program unpacks them: each is to be given as one integer of 32 bits. 0 for all others */
	uint8_t packed_attributes[V3DC_PLACES];
	/* The vertex function is one for patches, and what of them it is for; all 0: it is not. With `kind` 0 and `fetches` it is for vertices, and
	 * those that the GPU has no room for, beyond V3DC_ATTRIBUTES, are fetched by its programs: Metal lets a function have V3DC_PLACES. The user
	 * says so of a vertex descriptor with more than V3DC_ATTRIBUTES; `step` is then 1 (by vertex), 2 (by instance) or 0. */
	struct v3dc_patch patch;
	/* The fragment function asks where in its primitive it is, [[barycentric_coord]] (v3dc_asks_corners()): so many corners as that has, 3, 2 or 1.
	 * The programs are then for lists of these without indices. With V3DC_UNSHARED added, and `patch.fetches` said of all attributes, they are for
	 * all others: strips, and draws with indices. Those are drawn as lists without indices, from vertex 0 on and with so many vertices
	 * as all the primitives have corners; the program reads the draw's indices itself, at V3DC_PATCH_INDICES (some word that can be read if there are
	 * none), as V3DC_UNSHARED_WORD says, and adds V3DC_BASE_VERTEX_WORD: the base vertex, or a strip's first vertex. What starts strips anew it does
	 * not know. 0: not asked, and always so for patches, whose programs with such a function are refused. */
	uint32_t corners;
	uint32_t vertex_image_formats[32], fragment_image_formats[32]; /* of the textures that each function writes, by number: V3DC_IMAGE(), or 0 */
	bool points;                    /* for drawing points: the vertex programs give each its size, if the function writes one (Mesa's
	                                 * per_vertex_point_size; with it, a size among a vertex's outputs that other primitives do not have) */
	bool points_up;                 /* with `points`: [[point_coord]] has its y from below, as OpenGL does */
	/* The vertex programs throw away primitives of other layers, or of other viewports, than the draw's words say: for a pass that
	 * is drawn once for each of its layers, and a draw that is made once for each of the viewports set */
	bool layers, viewports;
	bool views;                     /* a draw is made once for each of several views (Metal's vertex amplification), as the words say */
	/* For a fragment function that writes a stencil value for each pixel: a fragment program that writes no colour and no memory, only
	 * gives up the pixels that the function gives up, and those whose value has not the bit in V3DC_STENCIL_WORD. Its pixels have the
	 * places, the depths and the samples of the program without this, bit for bit. */
	bool stencil_alone;
	/* What OpenGL ES 1.1 does with a fragment behind its function (compiler/old.c): 1 + the MTLCompareFunction that the first colour's alpha has to pass
	 * against V3DC_ALPHA_WORD, or 0 for no test; and, with `points`, points are round with soft edges, by that same alpha, before the test. */
	uint8_t alpha_test;
	bool round_points;
	/* The vertex function gives places in pixels of the picture, from its upper left corner, and depths as they are to be (setViewportTransformEnabled: NO).
	 * The programs are for a viewport of V3DC_PIXELS_ACROSS each way from that corner, of depths from 0 to 1, and make of a place what gives it there. */
	bool pixels;
	/* A bit for each distance from a plane that cuts nothing, though the vertex function gives it: those that an OpenGL ES program has not switched on
	 * (setClipDistanceEnableMask: turned round). Only functions of Apple's OpenGL ES say which distance is which: of all others every one cuts, as on an Apple M4. */
	uint8_t clips_off;
	/* Not 0: the "fragment function" is a kernel of tiles (a tile function), each of whose threads has to do with its own pixel alone. Refused: all others. */
	uint32_t of_tile;
	/* Not 0: there is no vertex function, and none is given: three vertices, 0 to 2, for a triangle over the whole viewport and beyond it */
	uint32_t covers;
	bool print;                     /* the NIR and the programs to stdout, for tools */
	/* Buffers whose contents are known: what a function reads of them at a fixed place is put in as numbers, and what then
	 * cannot happen is left out. The programs hold for these contents alone. Core Animation's general functions go by what
	 * a buffer says, and are a tenth of their size where that is known. */
	struct v3dc_known {
		bool fragment;          /* the fragment function's buffer; else the vertex function's */
		uint8_t buffer;
		uint32_t offset;        /* of the first known byte in the buffer */
		const void *bytes;      /* that byte */
		uint32_t count;
	} known[V3DC_KNOWN];
	uint32_t known_count;
	uint32_t fragment_way;          /* with V3DC_LATE: v3dc_pipeline.fragment_way of the program whose place this one is to take */
	/* Words of the fragment function's known contents, by their bits in v3dc_used, that hold a number which may be another one the next time: the program is not made for the number, but takes it from
	 * its uniforms (compiler/moving.c). It is right for each. If it is, word for word, also the program that is made with the number in it, whoever has that one may put this one in its place, for every
	 * number that v3dc_moves() allows. Not together with V3DC_LATE or V3DC_EXACTLY */
	struct v3dc_used fragment_moves;
};
/* Whether a word is a number in whose place another one may be put: a float of ordinary size that is none of the small ones that the GPU's instructions have in themselves, and that is not exactly a float of
 * 16 bits: nothing else that the compiler asks of a number tells one of these from another */
static inline bool
v3dc_moves(uint32_t word)
{
	const uint32_t size = word & 0x7fffffff;
	return size >= 0x37800000 && size < 0x47800000 && (word & 0xfff) != 0; /* from 2^-16 up to 65,536 */
}
/* The word of the fragment function's known contents that has that bit in v3dc_used. False: there is none, or it is no whole one */
static inline bool
v3dc_word_of(const struct v3dc_known *known, uint32_t count, uint32_t bit, uint32_t *word)
{
	uint32_t first = 0;
	for (uint32_t i = 0; i < count; i++) {
		const uint32_t words = (known[i].count + 3) / 4;
		if (!known[i].fragment)
			continue;
		if (bit - first < words) { /* (never below: the pieces before it had less) */
			if (4 * (bit - first) + 4 > known[i].count)
				return false;
			for (uint32_t k = 0; k < 4; k++)
				((uint8_t *)word)[k] = ((const uint8_t *)known[i].bytes)[4 * (uint64_t)(bit - first) + k];
			return true;
		}
		first += words;
	}
	return false;
}
/* The numbers of these contents put into the uniforms of a fragment program that leaves them open: from then on it is the very program that is made for these contents. False, and nothing is changed: it is not.
 * It has something open that it does not say (`moves`), or a number is none that moves. Or it is among the program's other numbers: of the two the compiler would have made one */
static inline bool
v3dc_put_in(struct v3dc_uniform *uniforms, uint32_t count, const struct v3dc_used *moves, const struct v3dc_known *known, uint32_t known_count)
{
	for (int turn = 0; turn < 2; turn++) {
		for (uint32_t bit = 0; bit < 32 * V3DC_USED_WORDS; bit++) {
			uint32_t word, other;
			if ((moves->words[bit / 32] >> bit % 32 & 1) == 0)
				continue;
			if (!v3dc_word_of(known, known_count, bit, &word) || !v3dc_moves(word))
				return false;
			for (uint32_t k = bit + 1; k < 32 * V3DC_USED_WORDS && turn == 0; k++)
				if ((moves->words[k / 32] >> k % 32 & 1) != 0 && v3dc_word_of(known, known_count, k, &other) && ((word ^ other) & 0x7fffffff) == 0)
					return false;
			for (uint32_t i = 0; i < count; i++) {
				if (turn == 0 && uniforms[i].kind == V3DC_CONSTANT && ((uniforms[i].value ^ word) & 0x7fffffff) == 0)
					return false;
				if (turn != 0 && uniforms[i].kind == V3DC_KNOWN_WORD && uniforms[i].value == bit)
					uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_CONSTANT, .value = word ^ (uniforms[i].buffer != 0 ? 0x80000000 : 0) };
			}
		}
		for (uint32_t i = 0; i < count && turn == 0; i++) {
			const uint32_t bit = uniforms[i].value;
			if (uniforms[i].kind == V3DC_KNOWN_WORD && (uniforms[i].buffer > 1 || bit >= 32 * V3DC_USED_WORDS || (moves->words[bit / 32] >> bit % 32 & 1) == 0))
				return false;
		}
	}
	return true;
}

/* What of its buffers decides which way a function goes: the places, fixed ones, of what its branches depend on.
 * With these known a large function is often a small one, and a user may compile it for each set of contents it meets
 * (v3dc_options.known) in place of compiling it whole. A function for patches is looked at without its v3dc_patch: that is not known here,
 * so nothing that it fetches as an attribute is among the keys. */
struct v3dc_keys {
	uint32_t version;               /* V3DC_VERSION */
	uint32_t written;               /* the buffers that the function writes, a bit for each index */
	uint32_t size;                  /* of the function as translated, in NIR's instructions */
	uint32_t count;                 /* 0: no branch depends on a buffer, or on more places than fit here */
	bool writes_stencil;            /* a fragment function that gives a stencil value */
	bool writes_images;             /* it writes textures */
	uint32_t tile_bytes;            /* as v3dc_pipeline.tile_bytes */
	uint8_t targets;                /* the colour attachments that a fragment function gives or reads, by its own numbers (v3dc_targets.places), a bit each: no program
					 * of it touches another one, whatever its buffers hold. All, where it has data of its own in the tile */
	/* Apple's OpenGL ES names five places for buffers beyond Metal's 31 in a vertex function whose results it keeps in buffers (transform feedback): 31,
	 * what is drawn, and 32 to 35, where the results go. Such a function has them at places that it does not name otherwise: for
	 * each of the five that place and one, or 0. (Buffers that vertices come from it does not name.) */
	uint8_t beyond[5];
	struct v3dc_key {
		bool vertex;            /* the vertex function's buffer; else the fragment function's */
		uint8_t buffer;
		uint32_t offset, bytes;
	} keys[V3DC_KEYS];              /* by buffer and offset; none touches another */
	char name[64];
	char error[256];                /* empty if the function translates */
};

/* What the compiler makes only for a user who can go on with it: v3dc_options.allowed and v3dc_kernel_options.allowed. Without its bit such a function
 * is refused, and says why, as if there were nothing of the kind. A user has the bits in the names of the programs that it keeps. */
enum {
	V3DC_FOLDS = 1,                 /* a kernel's SIMD groups have 32 threads and its threadgroups up to 1024: v3dc_kernel.hardware and .width (fold.c) */
	V3DC_MESHES = 2,                /* mesh and object functions (mesh.c) */
	V3DC_TILE_DATA = 4,             /* a fragment function's own data in the tile: v3dc_pipeline.tile_bytes (tiledata.c) */
	V3DC_COMMANDS = 8,              /* functions that write into lists of commands (commands.h) */
	V3DC_FUNCTION_TABLES = 16,      /* tables of functions, and calls by them (tables_function.c) */
	V3DC_PRINTS = 32,               /* text that a kernel writes goes to the job's log: v3dc_log (printing.c) */
	V3DC_TRAPS = 64,                /* a kernel's thread that comes to a trap ends there, and nobody hears of it */
	/* (the bits stand by what they are about, and not in the order of their numbers) */
	V3DC_KERNELS_AHEAD = 512,       /* a kernel's reads of buffers with known places go before branches and loops: v3dc_kernel.ahead */
	V3DC_FIRST_ORDER = 1024,        /* a kernel that puts values aside is not tried with the order that saves registers: only to compare the two */
	V3DC_READS_ON = 2048,           /* a vector of words is read from any word on, one lookup and not up to four. Only for V3D 7.1.10 and 7.1.7, which are known to do it */
	V3DC_WRITES_ON = 4096,          /* and written (tools/vectors.m) */
	V3DC_HALVES_AS_WRITTEN = 256,   /* likewise: half floats that the function widens before it keeps them in threadgroup memory stay wide there (halve_tables()): only to compare */
	V3DC_TABLES_AS_WRITTEN = 8192,  /* with V3DC_KERNELS_AHEAD: tables in threadgroup memory stay as they are (turn_tables()): only to compare */
	V3DC_ROUNDS_AS_WRITTEN = 16384, /* and what a loop makes of its round's number is worked out in each round (count_rounds_ahead()): only to compare */
	V3DC_DIVISIONS_AS_WRITTEN = 32768, /* and divisions of small numbers are those of all numbers (divide_small()): only to compare */
	V3DC_TEXTURE_ROWS = 128,        /* arrays of more textures than there are numbers for: v3dc_textures.table_count. A trial: it is
					 * untried whether a V3D takes a texture out of a register (item 24 of mesa.patch) */
	/* with V3DC_FOLDS, for checks alone: SIMD groups of 32 or of 16 whatever the kernel does, and one part after the other wherever that can be */
	V3DC_FOLDS_ALL = 1 << 16, V3DC_FOLDS_NONE = 1 << 17, V3DC_FOLDS_APART = 1 << 18,
	V3DC_STREAMS = 1 << 20,         /* a kernel reads what is the same for all lanes in the stream of uniforms or with lookups, whichever is quicker in the loop around it (v3d_nir_read_streams()) */
	V3DC_ZEROS_AS_WRITTEN = 1 << 21, /* likewise: atomics that change nothing are done all the same (leave_out_zeros()) */
	V3DC_NARROW_AS_WRITTEN = 1 << 22, /* likewise: a lookup for each byte and each 16-bit number (join_narrow()) */
	V3DC_FIRST_SCHEDULE = 1 << 23,  /* the first order of instructions that is found, not the shortest of several (nir_shader.schedules) */
	V3DC_SMALL_AS_WRITTEN = 1 << 26, /* likewise: what a loop's counter is at most is not asked in the back end (item 54 of mesa.patch) */
	V3DC_IFS_AS_WRITTEN = 1 << 27,  /* likewise: two ifs with one condition stay two where something is calculated between them, as between the rounds of a loop written out */
	V3DC_ROWS_AS_WRITTEN = 1 << 24, /* likewise: a lookup for each row and each tap of a filter, and lanes that share a row of their threadgroup do not know it (share_lookups()) */
	V3DC_ONE_TABLE = 1 << 25,       /* likewise: a loop that fills a table in threadgroup memory in each round has one, and waits twice (turns.c) */
	V3DC_EXACTLY = 1 << 28,         /* v3dc_options alone: the fragment function is calculated as it is written, though it may be fast, and of known numbers (v3dc_options.known) only
					 * sums, products and comparisons are worked out beforehand: logarithms, powers of two and quotients the GPU rounds in its own way. If the program
					 * without known numbers comes out the same with this bit and without, one with them gives the same colours to the last bit. (But for the sign and
					 * the digits of what is no number, so it is not for targets of floats; and a function that takes a calculated float's bits gets none) */
	V3DC_LATE = 1 << 29,            /* v3dc_options alone, and for the same end: the fragment function goes the very way of the program that v3dc_options.fragment_way is of, fast or not, until how
					 * each number is calculated is settled. Only then the known ones are put in, and no more is worked out beforehand than with V3DC_EXACTLY. So one with
					 * them differs from one without in nothing but that, also where fast arithmetic has changed the function. The same limits: targets of floats, and a
					 * calculated float's bits. Without known numbers it is to be that very program, which whoever takes one with them has to see for himself */
	V3DC_ENDS_AS_WRITTEN = 1 << 30, /* a fragment program runs to its end also when it has given up all of its pixels (v3d_nir_end_early()): only to compare */
	V3DC_NOT_IF_LONG = 1u << 31,    /* v3dc_kernel_create() alone: a kernel that takes long to compile gets no program, and `error` is V3DC_IS_LONG */
	V3DC_ON_ANY_CHIP = 1 << 19,     /* V3DC_READS_ON and V3DC_WRITES_ON also for chips that have not shown it: tools/vectors.m asks them */
};

/* On which sides the last threadgroups of a grid have fewer threads than the others, for v3dc_kernel_options.bounded. A side that is not among them has no thread
 * beyond the grid. V3DC_CUT_WHOLE_ROWS: across, the grid still ends with a whole SIMD group of 16, as the threadgroups' rows do: such a group is all in it, or all beyond it */
enum { V3DC_CUT_X = 1, V3DC_CUT_Y = 2, V3DC_CUT_Z = 4, V3DC_CUT_WHOLE_ROWS = 8, V3DC_CUT_ALL = 7 };

/* What a kernel is compiled for */
struct v3dc_kernel_options {
	uint32_t version;               /* V3DC_VERSION */
	uint32_t gpu_patch;
	uint32_t allowed;               /* V3DC_FOLDS and so on */
	uint16_t size[3];               /* threads of a threadgroup */
	uint32_t threadgroup_lengths[31]; /* bytes of each threadgroup buffer as the encoder sets it */
	uint32_t block[2];              /* the width and the height of its image block in pixels */
	uint32_t wide;                  /* the textures (of v3dc_textures.units) that give 32 bits a channel */
	struct v3dc_mixing mixing;
	uint8_t bounded;                /* only threads within the grid run: V3DC_PARAMETER words 0 to 2 are its size, and this the sides on which it is cut (V3DC_CUT_X and so on) */
	bool near;                      /* the program reads nothing of its buffers beyond what the function reads itself: v3dc_kernel.ahead. And v3dc_kernel.small_places is false */
	uint32_t image_formats[32];     /* of each texture that the kernel writes, by number: V3DC_IMAGE(), or 0 */
	/* Its [[stage_in]], attributes that the program fetches itself, by location. With `index_bytes` of 2 or 4, those that step by an index
	 * find theirs in the index buffer. */
	struct v3dc_fetch fetches[31];
	uint32_t index_buffer, index_bytes;
	struct v3dc_linked linked;      /* functions that it calls by reference */
	/* Of a mesh or an object function (V3DC_MESHES): an object function asks for the threadgroups of this mesh function; and the pipeline's payload, the
	 * longest of payloadMemoryLength and both functions' types, 0: as this one's type */
	bool after_objects;
	uint32_t payload_bytes;
	bool print;
	/* As v3dc_options.known (`fragment`: false): the program holds for these contents alone, so it is for bytes that nobody can change
	 * any more when the dispatch is encoded, and only for a dispatch with all of them */
	const struct v3dc_known *known;
	uint32_t known_count;           /* at most V3DC_KNOWN */
	uint8_t known_rounds;
	/* One of these pieces may be no buffer: with V3DC_KNOWN_GROUPS for its number it is three uint32_t, and no side of the grid has more threadgroups than they say */
	bool known_plain, known_apart;  /* v3dc_kernel.rounds, .plain and .apart of the general program, which has to leave the same bits */
};

/* What a kernel's program goes to memory for, as it is written: a line of v3dperf says it. In [1] what is in a loop, in [0] the rest */
enum { V3DC_READS, V3DC_WRITES, V3DC_COUNTS, V3DC_OWN_READS, V3DC_OWN_WRITES, V3DC_OWN_COUNTS, V3DC_TEXELS, V3DC_PIXELS,
       V3DC_SHORTS, /* of the reads and writes of buffers, those of numbers of 16 bits or less */ V3DC_LOOKUP_KINDS };
struct v3dc_lookups { uint16_t of[2][V3DC_LOOKUP_KINDS]; };

/* A kernel's program, and how a dispatch of it is started */
struct v3dc_kernel {
	uint32_t version;
	char error[256];
	char name[96];
	struct v3dc_program program;
	struct v3dc_textures textures;
	uint32_t buffers, device_buffers;       /* read as uniform buffers; read or written as storage */
	struct v3dc_reach puts;                 /* and where it writes by addresses that it finds in memory, in either */
	uint32_t far_buffers;                   /* of both, those that it may read or write beyond their first V3DC_ZERO_BYTES: v3dc_mixing.unset */
	uint32_t keeps_buffers;                 /* of both, those whose addresses it puts into memory or takes apart: not all of such a use is among the ones before */
	uint32_t optional_buffers;              /* of both, those that need not be set (V3DC_OPTIONAL_ADDRESS) */
	uint32_t images;                        /* the textures written, a bit for each number: their formats alone made a difference */
	uint32_t rows;                          /* of these, those that it writes as rows of pixels: V3DC_IMAGE_ROWS */
	uint32_t shared_bytes;                  /* of threadgroup memory for each threadgroup */
	uint32_t second_bytes;                  /* of those, what the function has not asked for: second tables, for loops whose rounds take turns with two (turns.c) */
	uint32_t block_bytes;                   /* of a pixel of its image block, all of which are part of shared_bytes, rounded up to 16 bytes; 0: it has none */
	uint32_t threadgroup_buffers;           /* the places of its threadgroup buffers: lengths that are set at others are not its own */
	uint16_t hardware;                      /* threads of the GPU's for each threadgroup: `size`'s, or fewer that do the work of several each (fold.c) */
	uint16_t width;                         /* threads of a SIMD group, as the function is told */
	/* Of a mesh function: the bytes of V3DC_MESH_SLOTS for each of its threadgroups (0: it has no mesh, and only writes into buffers), the most vertices
	 * and primitives of one, and the corners of a primitive. And of an object function too the bytes of its payload, by its type; 0: none */
	struct v3dc_mesh { uint32_t bytes, vertices, primitives, corners, payload; } mesh;
	uint16_t size[3];
	bool barrier, supergroups;
	bool prints;                            /* it writes text to a log */
	bool prints_nowhere;                    /* and the program leaves some of it out: all without V3DC_PRINTS */
	uint8_t threads;                        /* of a QPU: 1, 2 or 4 */
	/* The same as v3dc_pipeline.fragment_ahead: a dispatch with a buffer that ends before that needs a program made with v3dc_kernel_options.near */
	struct v3dc_ahead ahead;
	struct v3dc_lookups lookups;
	bool known_used;                        /* it depends on v3dc_kernel_options.known. If not it is the program that there is without them */
	bool plain, apart;              /* compiled as it is written; one part after the other: for v3dc_kernel_options.known_plain and .known_apart */
	float clocks;                   /* what 16 threads are likely to take, for a choice among programs: likely_clocks() in Mesa's vir.c */
	uint8_t rounds;                 /* how many of a long loop go together, 0: as many as seem good, or all; for .known_rounds */
	uint8_t offsets;                        /* 1 more than the number of the buffer whose first three words OpenCL adds to the places, if small_places; 0: none */
	uint32_t most_groups[3];                /* as a piece V3DC_KNOWN_GROUPS said, which the program counts on; 0: it does not */
	bool small_places;                      /* no side of the grid may have more than V3DC_MOST_PLACES threads: for more, and for more with `offsets`, it
	                                         * needs a program made with v3dc_kernel_options.near */
};

/* Whether a fragment function has an argument [[barycentric_coord]], for v3dc_options.corners: the name is in its bitcode as it is written, whole. (One
 * that has it and makes nothing of it is among them, and its programs are what they would be without, but for the work of their vertices.) */
static inline bool
v3dc_asks_corners(const void *bitcode, size_t bytes)
{
	static const char name[] = "air.barycentric_coord";
	return bytes != 0 && memmem(bitcode, bytes, name, sizeof(name) - 1) != NULL;
}

/* The library shows these and nothing else of itself */
#define V3DC_SHOWN __attribute__((visibility("default")))

/* Never NULL but when there is no memory. The caller's to free with v3dc_pipeline_free(). May be called from any thread. */
V3DC_SHOWN struct v3dc_pipeline *v3dc_pipeline_create(const void *vertex_bitcode, size_t vertex_bytes, const void *fragment_bitcode, size_t fragment_bytes,
					   const struct v3dc_options *options);
V3DC_SHOWN void v3dc_pipeline_free(struct v3dc_pipeline *pipeline);
/* A kernel's program. Never NULL but when there is no memory; free with v3dc_kernel_free(). */
V3DC_SHOWN struct v3dc_kernel *v3dc_kernel_create(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options);
V3DC_SHOWN void v3dc_kernel_free(struct v3dc_kernel *kernel);
/* The error of a kernel that was not to be compiled if that takes long (V3DC_NOT_IF_LONG) */
#define V3DC_IS_LONG "it takes long"
/* And how one gets a right program soon all the same, which is not the best one: one way alone, and its instructions in the first order that is found */
#define V3DC_SOON(allowed) (((allowed) & ~(uint32_t)V3DC_KERNELS_AHEAD) | V3DC_FIRST_ORDER | V3DC_FIRST_SCHEDULE)
/* What this thread compiles from now on is given up soon after *stop has become true, and ends with an error: for work that nobody waits for, in a process that ends. NULL: never */
V3DC_SHOWN void v3dc_stops_with(const volatile bool *stop);
/* `breath` is called every few milliseconds while this thread compiles, and may sleep: no lock is held then that another thread's compiling needs. NULL: nothing is */
V3DC_SHOWN void v3dc_breathes_with(void (*breath)(void));
/* Whether the kernel can be translated, for a pipeline that is made before its threadgroups' size and its textures are known: `options` as for
 * v3dc_kernel_create(), of which size and image_formats are not looked at. False: `error` says why. Much less work than the program. */
V3DC_SHOWN bool v3dc_kernel_check(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options, char error[256]);
/* The `width` that its program would have, for as little work as to read it: `options` as for v3dc_kernel_check() */
V3DC_SHOWN uint32_t v3dc_kernel_width(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options);
/* Whether that may be another than 16: the words that decide it are in the bitcode as they are written. (False: it need not be read for it.) */
static inline bool
v3dc_names_simd(const void *bitcode, size_t bytes)
{
	static const char *const words[] = { "air.simd", "simdgroup", "air.thread_execution_width", "_float_statistics" };
	for (unsigned k = 0; k < sizeof(words) / sizeof(words[0]) && bytes != 0; k++) {
		if (memmem(bitcode, bytes, words[k], strlen(words[k])) != NULL)
			return true;
	}
	return false;
}
/* The words of the GPU's compute dispatch registers 0 to 5 (CSD CFG0..5) for so many threadgroups, as Mesa's v3d_launch_grid():
 * the program's address goes into cfg[5] with its flags, the uniforms' into cfg[6]. 0: nothing to dispatch, or more than can be
 * counted. Returns for how many threadgroups the dispatch needs threadgroup memory: not for each of a large one. */
V3DC_SHOWN uint32_t v3dc_kernel_dispatch(const struct v3dc_kernel *kernel, uint32_t gpu_patch, const uint32_t groups[3], uint32_t code_address,
					 uint32_t cfg[7]);
/* False, with `error`, if the function does not translate. May be called from any thread. */
V3DC_SHOWN bool v3dc_function_keys(const void *bitcode, size_t bytes, uint32_t allowed, struct v3dc_keys *keys); /* allowed: V3DC_FOLDS and so on */
/* Core Animation's general function takes a Pi a second to read, and each process reads it. With these two, functions as read (large ones
 * alone) are found again: `find` gives the bytes that `keep` got under that name, in memory from malloc() that the compiler frees, or NULL.
 * Nothing but this very build of the library may get them again, and nothing that is not as it was: they are not checked here. Both may be
 * called from any thread; `keep` has to copy what it wants. */
typedef void *v3dc_find_function(const uint64_t name[2], size_t *bytes);
typedef void v3dc_keep_function(const uint64_t name[2], const void *data, size_t bytes);
V3DC_SHOWN void v3dc_keep_functions(v3dc_find_function *find, v3dc_keep_function *keep);
/* unpack.c: pictures in compressed formats that the GPU has not, as R8, R8 with a sign, RG8, RG8 with signs, RGBA of halves (both BC6H)
 * and RGBA8. The sizes are in pixels, the rows in bytes: of a line of pixels, and of a line of blocks. */
enum v3dc_packed { V3DC_BC4, V3DC_BC4_SIGNED, V3DC_BC5, V3DC_BC5_SIGNED, V3DC_BC6H, V3DC_BC6H_SIGNED, V3DC_BC7 };
V3DC_SHOWN void v3dc_unpack(enum v3dc_packed kind, void *to, size_t to_row, const void *from, size_t from_row, unsigned width, unsigned height);
/* stitch.c: what a function made for stitching takes and gives, in the form that Metal reads (NULL: it is none, or has a type that is not
 * known). Of `length` bytes, the caller's to free(). */
V3DC_SHOWN void *v3dc_stitching(const void *bitcode, size_t bytes, size_t *length);
/* The same file: what a function takes, in the form of Metal's reflection, from its code (NULL: it says nothing of it) */
V3DC_SHOWN void *v3dc_description(const void *bitcode, size_t bytes, size_t *length);
/* links.c: a function's bitcode with the layout of its arguments behind it, as Apple's converter writes one for an OpenCL kernel with more arguments than Metal has
 * places for. All that reads bitcode here takes this too, and has the function as it is laid out. The caller's to free(). NULL: no memory */
V3DC_SHOWN void *v3dc_with_layout(const void *bitcode, size_t bytes, const char *layout, size_t *length);
/* The same file: how many threads a kernel, or a mesh or an object function, says that a threadgroup of it has at most
 * ([[max_total_threads_per_threadgroup]]); 0: it does not */
V3DC_SHOWN uint32_t v3dc_most_threads(const void *bitcode, size_t bytes);
/* The same file: what a mesh or an object function says of itself, before there is a program of it. `mesh`: all but its `bytes`; no corners: it has no mesh,
 * or is an object function. `most_groups`: [[max_total_threadgroups_per_mesh_grid]], of an object function; 0: it does not say. False: it is of neither kind */
V3DC_SHOWN bool v3dc_mesh_says(const void *bitcode, size_t bytes, struct v3dc_mesh *mesh, uint32_t *most_groups);
V3DC_SHOWN uint32_t v3dc_patches(const void *bitcode, size_t bytes, uint32_t *points);

/* What the library says of itself, in a section of its own (__TEXT,__v3dmade), so that whoever has its file knows it without loading it. tools/made.py writes it.
 * Kept programs have the `making` in their names: sources of the compiler that make the same programs have the same one, whoever built them, where, and with which profile (compiler/made.txt). */
#define V3DC_MADE_MAGIC "V3Dmade"
enum { V3DC_BEFORE = 4 };
struct v3dc_made {
	char magic[8];                  /* V3DC_MADE_MAGIC */
	uint8_t making[16];
	uint8_t sources[16];            /* which sources these are: functions as read, and what the compiler refuses, hold for these alone */
	char profile[24];               /* the name of the profile that it was built with (tools/profile.sh); empty: none */
	uint32_t before_count;
	uint32_t sizes;                 /* V3DC_SIZES; 0: it does not say */
	struct v3dc_before {            /* makings before this one whose programs are the same, but for those that the rule names */
		uint8_t making[16];
		uint32_t rule, nothing; /* enum v3dc_rule */
	} before[V3DC_BEFORE];
};
/* How long the structures are that go to and fro. They get longer at their ends while V3DC_VERSION stays: a user that was built with others must not ask this library, which would give it less than it reads */
#define V3DC_SIZES ((uint32_t)((((sizeof(struct v3dc_pipeline) * 8191 + sizeof(struct v3dc_options)) * 8191 + sizeof(struct v3dc_kernel)) * 8191 + sizeof(struct v3dc_kernel_options)) * 8191 + sizeof(struct v3dc_keys)))
/* Which programs of an earlier making may come out otherwise. DROPS: fragment programs that give up pixels (setmsf in their code) */
enum v3dc_rule { V3DC_RULE_DROPS = 1 };
/* Kinds of the GPU that get the same programs have one number: nothing that is compiled goes by which of V3D 7.1.7 and 7.1.10 it is (tools/given.sh makes and compares both) */
static inline uint32_t
v3dc_chip(uint32_t gpu_patch)
{
	return gpu_patch == 7 ? 10 : gpu_patch;
}
