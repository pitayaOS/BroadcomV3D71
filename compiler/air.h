// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* air.h: Metal's shader functions, which are LLVM bitcode ("AIR"), into Mesa's NIR, for Mesa's compiler for this GPU.
 *
 * Metal hands a device each function of a pipeline alone in a module, with its constants put in and its helpers inlined:
 * -[_MTLFunction bitcodeData]. The module says with metadata what the function's arguments and results are. */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include "compiler/nir/nir.h"

enum { AIR_NAMES = 64, AIR_NAME = 96 };
enum { AIR_PLACES = 31, AIR_GPU_ATTRIBUTES = 16 };  /* of attributes: Metal has numbers from 0 to 30, and the GPU fetches 16 */
/* How many textures and samplers a function may use, and how many samplers it may describe itself. Metal has 128 places for
 * textures; few functions use more than 32, which fit a mask. */
enum { AIR_TEXTURES = 32, AIR_SAMPLERS = 16, AIR_OWN_SAMPLERS = 8 };

/* The number of all textures that are found through a row, and what a row is: the record at its start, then words of 32 bits */
enum { AIR_ROWS = AIR_TEXTURES - 1,
       AIR_ROW_BYTES = 64, AIR_ROW_WIDTH = 32, AIR_ROW_HEIGHT = 36, AIR_ROW_DEPTH = 40, AIR_ROW_LAYERS = 44, AIR_ROW_LEVELS = 48, AIR_ROW_SAMPLES = 52 };

/* What a sampler's number has added to it where the texture is of whole numbers: these have nothing between them, so Metal takes the
 * nearest pixel of the nearest level, whatever the sampler says. The GPU would mix them. */
enum { AIR_NEAREST = AIR_SAMPLERS + AIR_OWN_SAMPLERS };
/* And where the program reads one pixel after the other, to mix them itself (mixing.c): V3DC_TEXEL in pipeline.h */
enum { AIR_TEXEL = 2 * AIR_NEAREST };

/* The program's own memory, with the module's larger constants (tables_constant.c), as a buffer: Metal's have numbers below. Above so many bytes a
 * constant is there (in scratch memory, where Mesa has what does not become numbers, each thread would write it anew, and chosen from registers six colours are
 * 334 instructions for two of them, with lookups 72), and at most so many bytes has a function there. */
enum { AIR_TABLES = 31, AIR_TABLES_FROM = 8, AIR_TABLES_BYTES = 1 << 20 };
/* What the function reads there at places that are known becomes numbers. True: there was something */
bool tables_known(nir_shader *nir);

/* The planes that a vertex function may give the distance from, for the primitive to be cut off there, and how they are named among
 * what it hands on: with their number after it */
enum { AIR_CLIPS = 8 };
#define AIR_CLIP_NAME "air.clip_distance "
#define AIR_CLIP_KNOWN 'p'             /* behind it: the number of the plane follows, by which a pipeline may leave it out (v3dc_options.clips_off) */

/* Which vertices a vertex program throws away: those of another layer, or of another viewport, than the plug-in draws for now, as
 * words of V3DC_PARAMETER say (pipeline.h has the same numbers) */
enum { AIR_OTHER_LAYERS = 1, AIR_OTHER_VIEWPORTS = 2, AIR_LAYER_WORD = 16, AIR_VIEWPORT_WORD = 18, AIR_BASE_VERTEX_WORD = 20,
       /* AIR_VIEWS: the function runs once for each view of a draw (vertex amplification), whose number, how many there are, and what it adds
	* to the layer and to the viewport the draw says too */
       AIR_VIEWS = 4, AIR_VIEW_WORD = 21, AIR_VIEWS_WORD = 22, AIR_VIEW_LAYER_WORD = 23, AIR_VIEW_VIEWPORT_WORD = 24,
       AIR_STENCIL_WORD = 25,           /* a fragment function's, for take_stencil() in pipeline.c */
       AIR_ALPHA_WORD = 32,             /* and for old_steps() in old.c */
       /* AIR_PATCHES: the pipeline draws patches, whose number the vertex function hands to a fragment function that asks for its
	* primitive's */
       AIR_PATCHES = 8,
       /* AIR_CORNERS: the fragment function asks where in its triangle it is ([[barycentric_coord]]), which it has from what the vertex function
	* says of each corner (AIR_CORNER_NAME). AIR_IN_LINES, AIR_IN_POINTS: the primitives are these instead. AIR_UNSHARED: the vertex
	* program finds out itself which vertex it is for (fetching.c), by a word that says how, AIR_UNSHARED_..., and AIR_PATCH_INDICES_WORD */
       AIR_CORNERS = 16, AIR_UNSHARED = 32, AIR_IN_LINES = 64, AIR_IN_POINTS = 128,
       AIR_ALLOWED = 16,                /* from this bit on v3dc_options.allowed */
       AIR_UNSHARED_WORD = 48, AIR_UNSHARED_STRIP = 1, AIR_UNSHARED_BYTES = 4,
       /* and of a kernel with [[stage_in]]: the first place and the last thread that reads one of its own, of x and y; and of z */
       AIR_ORIGIN_WORD = 4, AIR_LAST_WORD = 6, AIR_STRIDE_WORD = 8, AIR_ORIGIN_Z_WORD = 40, AIR_LAST_Z_WORD = 41,
       /* and of a vertex function for patches: the control points of one of the draw's, the strides that come with the buffers, and, for
	* copy_program() in pipeline.c alone, which makes V3DC_PATCH_INDICES of it, the address of the control points' indices */
       AIR_PATCH_POINTS_WORD = 48, AIR_PATCH_STRIDE_WORD = 49, AIR_PATCH_INDICES_WORD = 80,
       /* of a mesh or an object function: which view of the draw the dispatch is for and how many there are; and, for copy_program() too, which makes
	* V3DC_MESH_ADDRESS of them, where the four parts of its memory are (mesh.c) */
       AIR_MESH_VIEW_WORD = 42, AIR_MESH_VIEWS_WORD = 43, AIR_MESH_WORD = 84,
       /* and, for copy_program() too, which makes V3DC_TEXTURE_TABLE of it: the address of the rows of air_function.table_count textures */
       AIR_TABLE_WORD = 81,
       /* and, for copy_program() too, which makes V3DC_SAMPLER_LEVEL of them, three for each of the stage's samplers: the limits of its level
	* and its bias (mixing.c) */
       AIR_LEVEL_WORD = 128,
       /* and, for copy_program() too, which makes V3DC_TEXTURE_STEP of them, three for each of the stage's textures: 1/512 of a pixel along each axis (mixing.c) */
       AIR_STEP_WORD = 256,
       /* and, for copy_program() too, which makes V3DC_HANDED_STEP of them, of a vertex function: the same for a texture of the fragment function, as a sampler of that function's looks at it:
	* (sampler * 32 + texture) * 4 + axis (carried.c) */
       AIR_HANDED_WORD = 4096, AIR_HANDED_END = 8192,
       /* and, for copy_program() too, which makes V3DC_KNOWN_WORD of them: a word of the known contents that the program is not made for, by its bit in v3dc_used; and the same with the other sign,
	* from AIR_KNOWN_MINUS on (moving.c) */
       AIR_KNOWN_WORD = 1024, AIR_KNOWN_MINUS = AIR_KNOWN_WORD + 256, AIR_KNOWN_END = AIR_KNOWN_MINUS + 256,
       /* and, for copy_program() too, four for each texture that a kernel writes as rows (V3DC_IMAGE_ROWS): their address, the bytes of one, and the
	* texture's width and height; and behind them all V3DC_NOWHERE */
       AIR_ROWS_WORD = 512, AIR_NOWHERE_WORD = AIR_ROWS_WORD + 4 * 32,
       AIR_LOG_WORD = 96,       /* of all kernels that write text to a log: V3DC_LOG_WORD (printing.c) */
       /* of a fragment function that asks about the pass's tiles, and of one of a tile: V3DC_TILE_... (tiledata.c); and the addresses of the pass's threadgroup
	* memory, one for each index, up to the word before AIR_LEVEL_WORD */
       AIR_TILE_WORD = 33, AIR_THREADGROUP_WORD = 97 };

/* What a vertex function for patches ([[patch(quad, 16)]], tessellation) gets from whoever draws, as attributes: where in the patch the
 * vertex is, two floats, and four words that say what the patch is (pipeline.h: V3DC_PATCH_POSITION, V3DC_PATCH_RECORD). Its own
 * [[stage_in]] it fetches itself. What it hands on for the fragment function's [[primitive_id]] has this name. */
enum { AIR_PATCH_NONE, AIR_PATCH_TRIANGLE, AIR_PATCH_QUAD };
enum { AIR_PATCH_POSITION = 0, AIR_PATCH_RECORD = 1 };
enum { AIR_RECORD_PATCH, AIR_RECORD_PRIMITIVE, AIR_RECORD_INSTANCE, AIR_RECORD_STEP };
#define AIR_PRIMITIVE_NAME "air.primitive_id"

/* What a vertex function hands on for [[barycentric_coord]]: the first two of the three numbers of a place in the primitive, 1 at the corner of
 * that number and 0 at the others, which go to the pixels with the perspective or without it */
#define AIR_CORNER_NAME "air.barycentric_coord"
#define AIR_LINEAR_CORNER_NAME "air.barycentric_coord no_perspective"

/* What a vertex function hands on, by name: a fragment function finds its inputs by the same names. Mesa and the GPU have 32 places of four numbers
 * (VARYING_SLOT_VAR0 and on). Up to 32 names have one each, in their order; with more of them, those of one to three numbers share. */
struct air_link {
	unsigned count;
	char names[AIR_NAMES][AIR_NAME];
	bool flat[AIR_NAMES];           /* it belongs to the primitive, of a mesh: the same at all its corners, whatever the fragment function says of it */
	uint8_t places[AIR_NAMES];      /* the number among 4 * 32 where it begins */
};

/* Where the texture or the sampler of a number comes from, for whoever draws. A function knows its textures by numbers below
 * AIR_TEXTURES and its samplers by numbers below AIR_SAMPLERS: a place in the stage's table has its own number, if it is below;
 * a higher place, and a texture or a sampler in an argument buffer, gets one that the table's leave free.
 *
 * V3D takes the address of a texture's record from the program's stream of uniforms alone, never from a register. So a texture
 * that is found in memory while the program runs cannot be sampled. But one at a place in an argument buffer that is known when
 * the function is compiled can be: whoever starts the job reads the 64 bits there (the texture's gpuResourceID) and puts the
 * record of that texture into the stream. One of several, chosen while running, is a sample of each of them under a condition:
 * see chosen_texture() in air.c. */
struct air_place {
	uint8_t buffer;                 /* 0xff: of the stage's table, at `index`. Else the argument buffer at this index of the stage's buffers */
	uint8_t index;
	uint8_t level;                  /* a texture that is written: the level that is meant, from the texture's (a view's) first on */
	uint8_t zero;
	uint32_t offset;                /* in the argument buffer, of the resource's 64 bits */
};

/* What a mesh function makes for each of its threadgroups: bytes of memory (0: it has no mesh), the most vertices and primitives, and the corners of one.
 * And, of an object function too, its payload's bytes, by its type; 0: none */
struct air_mesh { uint32_t bytes, vertices, primitives, corners, payload; };

struct air_function {
	nir_shader *nir;                /* NULL: see `error` */
	mesa_shader_stage stage;          /* MESA_SHADER_VERTEX or MESA_SHADER_FRAGMENT, as the module says */
	char name[AIR_NAME];
	uint32_t attributes;            /* vertex: the attributes that the GPU fetches, a bit for each of its numbers (VERT_ATTRIB_GENERIC0 on) */
	uint32_t float_attributes;      /* and those of them that the function takes as floats, whatever their format holds */
	uint32_t fetched;               /* vertex, not of patches: those that the program fetches itself, a bit for each of Metal's numbers */
	uint8_t attribute_places[AIR_GPU_ATTRIBUTES]; /* Metal's number of each that the GPU fetches, by the GPU's */
	uint32_t buffers;               /* the buffers read, a bit for each index of the stage's table */
	uint32_t render_targets;        /* fragment: the colour attachments written */
	uint32_t half_targets;          /* fragment: of those, the ones that it gives halves */
	uint32_t second_colours;        /* fragment: of those, the ones with a second colour for blending ([[color(n), index(1)]]) */
	uint32_t textures;              /* the textures sampled or read, a bit for each place of the stage's table */
	uint32_t textures_3d;           /* those of them with three dimensions */
	uint32_t textures_buffer;       /* those that are a buffer's elements (texture_buffer) */
	uint32_t textures_ms;           /* those with several samples for a pixel, and arrays of them (texture2d_ms) */
	uint32_t compared;              /* those whose depths are compared with a reference */
	uint32_t images;                /* the textures written (images), a bit for each place */
	uint32_t rows;                  /* those of them that are written as rows (V3DC_IMAGE_ROWS) */
	uint32_t no_rows;               /* those that were to be and cannot: it reads them, too, or they are of another kind; with an error */
	uint32_t samplers;              /* the samplers used: bits 0 to 15 for the stage's table, from 16 for own_samplers[] */
	unsigned own_sampler_count;     /* samplers that the function describes itself, as Metal's compiler packs them */
	uint64_t own_samplers[AIR_OWN_SAMPLERS];
	uint16_t own_biases[AIR_OWN_SAMPLERS];  /* and what each adds to the level, a half */
	/* The textures whose numbers can come back in 16 bits or in 32, as the texture's format is: k at place k, 0xff at the others.
	 * (A comparison's come back in 16 always.) */
	uint16_t formats[32];                   /* of the textures written: the MTLPixelFormat that the program writes */
	uint8_t units[32];
	uint32_t met[32];               /* the samplers that each texture is sampled with for floats, and not to compare, a bit for each number */
	uint32_t whole;                 /* those read as floats of 32 bits, not as halves (exact.c) */
	uint32_t textures_line;         /* the textures of one dimension, and arrays of them, which are one pixel high here */
	uint32_t device_buffers;        /* the buffers read or written as device memory (SSBOs), a bit for each index */
	uint32_t written_buffers;       /* vertex, fragment: those of them that it writes */
	uint8_t beyond[5];              /* vertex: v3dc_keys.beyond */
	bool elsewhere;                 /* by an address that it found in memory a vertex function reads, or a fragment function writes */
	bool stores_elsewhere;          /* and a vertex function writes */
	bool asks_base_instance;        /* vertex: it takes the draw's base instance by itself, not only as a part of the instance's number */
	uint32_t optional;              /* the buffers whose pointers are compared with null: one that is not set is at 0 */
	struct air_place texture_places[AIR_TEXTURES], sampler_places[AIR_SAMPLERS];
	uint32_t shared_bytes;          /* compute: of threadgroup memory, the buffers' that were set, the image block and the function's own */
	uint32_t block_bytes;           /* compute: of a pixel of its image block; 0: it has none */
	uint32_t threadgroup_buffers;   /* the places of its threadgroup buffers. Of a kernel lengths may be set at others too, for other kernels */
	struct air_mesh mesh;           /* compute, of a mesh or an object function */
	uint8_t width;                  /* compute: the threads of a SIMD group, as the function is told */
	uint8_t offsets;                /* compute, of OpenCL: 1 more than the number of the buffer with what the program adds to each thread's place; 0: none */
	bool simd_groups;               /* compute: it has to do with SIMD groups, so that none may have threads of two threadgroups */
	bool prints;                    /* it writes text to a log (os_log): printing.c */
	bool prints_nowhere;            /* and some of it is left out: all of it without V3DC_PRINTS */
	/* The places of the stage's table that the function finds through rows in memory and not by numbers (V3DC_TEXTURE_ROWS): so many from the first on. All
	 * its lookups there have the number AIR_ROWS, and take 32 bits a channel whatever the texture's format is. */
	uint32_t table_first, table_count;
	uint8_t patch, patch_points;    /* vertex: AIR_PATCH_..., what it says it is for, and the control points of one; 0: it does not say, or says 0 */
	uint32_t tile_bytes, tile_written; /* fragment: of its own for each pixel of the tile; and the render targets, from the last on, that it writes of them */
	bool writes_stencil;            /* fragment: a stencil value ([[stencil]]), into FRAG_RESULT_STENCIL, which Mesa's compiler does not take */
	struct air_link link;           /* vertex: what it hands on. Fragment without a vertex function's link: what it takes */
	char error[256];
};

/* Functions that a function calls by reference (Metal's linked functions, "visible functions"): each the bitcode of a module, and the name
 * that Metal knows it by, which a program may have chosen (MTLFunctionDescriptor.specializedName). `names` may be NULL. */
struct air_linked {
	unsigned count;
	const char *const *names;
	const void *const *bitcode;
	const size_t *bytes;
	bool stand_in;                  /* for tools: a function that is not among them does nothing and gives noughts */
};

/* An attribute that the program fetches itself, in Metal's numbers: MTLAttributeFormat, which are MTLVertexFormat's, and MTLStepFunction */
enum { AIR_ANY_FORMAT = 0xff };         /* for tools: four numbers of 32 bits, of the kind that the function takes; of a patch, one element
					 * for each control point or for each patch, as the function has it */
/* UInt_VertexID and UInt_InstanceID, which Metal has beside its header: one number of 32 bits that takes the place of [[vertex_id]], or of [[instance_id]] */
enum { AIR_VERTEX_ID_FORMAT = 43, AIR_INSTANCE_ID_FORMAT = 44 };
struct air_fetch {
	uint32_t format;                /* 0: not described */
	uint32_t buffer, offset;
	uint32_t stride;                /* 0xffffffff: in uniform word AIR_STRIDE_WORD + buffer, a patch's in AIR_PATCH_STRIDE_WORD + buffer */
	uint32_t step, rate;
};

/* What a vertex function that fetches attributes itself is compiled for: one for patches, or one that uses more than the GPU fetches. The numbers
 * are those of v3dc_patch, which says more of them */
struct air_patch {
	uint32_t kind;                  /* AIR_PATCH_...; AIR_PATCH_NONE: it is for vertices */
	uint32_t index_bytes;           /* of the control points' indices: 2, 4, or 0 for none */
	uint32_t any_start;             /* 1: the buffers of the attributes may start at any byte, not at a multiple of 4 alone */
	struct air_fetch fetches[31];   /* its [[stage_in]] */
};

/* air_to_nir() with the functions that the function may call by reference. `image_formats`: for a fragment function that writes
 * textures, the MTLPixelFormat of each by place (0, or NULL: not known yet, a format of what it holds is taken). `thrown`: for a
 * vertex function, AIR_OTHER_LAYERS and AIR_OTHER_VIEWPORTS, or 0, and for both kinds AIR_VIEWS, AIR_PATCHES and AIR_CORNERS, and what is allowed, from bit AIR_ALLOWED on. `packed`: for a
 * vertex function, or NULL: AIR_PLACES MTLVertexFormats by place, of attributes whose format the GPU does not read, 0 for others. The program
 * takes such a one as air_attribute() says.
 * `patch`: for a vertex function for patches, or of more attributes than the GPU fetches (air_function.fetched). NULL: not known, for whoever
 * wants to know what the function does otherwise: such a one is translated, with attributes from anywhere, and is nothing to draw with. */
void air_to_nir_linked(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
		       const struct air_linked *linked, const uint32_t *image_formats, unsigned thrown, const uint8_t *packed,
		       const struct air_patch *patch, struct air_function *function);

/* `vertex` is the vertex function's link for the fragment function of the same pipeline; NULL for a vertex function, and for a
 * fragment function alone, whose inputs then get places in the order of its arguments. The shader is the caller's to free with
 * ralloc_free(). */
void air_to_nir(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
		struct air_function *function);

/* What a kernel is compiled for: the threads of a threadgroup, and the bytes of each of its threadgroup buffers as the
 * encoder sets them (setThreadgroupMemoryLength:atIndex:), which come first in threadgroup memory, in the order of their
 * indices, each at a multiple of 16 bytes. The function's own threadgroup variables follow. */
struct air_kernel {
	uint16_t size[3];
	uint32_t threadgroup_lengths[31];
	uint32_t block[2];              /* the width and the height of its image block, which comes after the threadgroup buffers */
	uint8_t bounded;                /* threads outside the grid do nothing: the grid's size is in uniform words 0 to 2, and these are the sides where there are some (V3DC_CUT_X and so on) */
	uint32_t image_formats[32];     /* of textures that the kernel writes, by place: V3DC_IMAGE() */
	struct air_fetch fetches[31];   /* its [[stage_in]] */
	uint32_t index_buffer, index_bytes; /* 2 or 4, of the indices for those attributes that step by them */
	const struct air_linked *linked; /* functions that it calls by reference, or NULL */
	uint32_t allowed;               /* v3dc_kernel_options.allowed */
	bool only_width;                /* nothing is translated: it is only asked for `width` */
	bool any_size;                  /* it is only asked whether it can be translated, and `size` is none that a dispatch has */
	bool after_objects;             /* a mesh function whose threadgroups an object function asks for (mesh.c) */
	uint32_t payload_bytes;         /* of the pipeline, for both of its functions, which may name types of two lengths; 0: as this one's type */
	bool of_tile;                   /* it is a function of tiles, and becomes a fragment function (tiledata.c) */
	uint32_t threads_at_most;       /* with any_size: of a threadgroup, as the pipeline says; 0: it does not */
	bool apart;                     /* fold.c: rather one part after the other, for fewer values that are alive at once */
};

void air_kernel_to_nir(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_kernel *kernel,
		       struct air_function *function);

/* Whether a value is one of those words that are the address of something that belongs to the job, and that no buffer of the program's is */
static inline bool
air_is_own_address(const nir_intrinsic_instr *i)
{
	const unsigned word = i->intrinsic == nir_intrinsic_load_uniform ? nir_intrinsic_base(i) / 4 : 0;
	return word == AIR_PATCH_INDICES_WORD || word == AIR_TABLE_WORD || word == AIR_LOG_WORD || (word >= AIR_MESH_WORD && word < AIR_MESH_WORD + 4)
		|| (word >= AIR_THREADGROUP_WORD && word < AIR_LEVEL_WORD) || (word >= AIR_ROWS_WORD && word <= AIR_NOWHERE_WORD);
}
