// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* air_inside.h: the inside of the translator, for the files that air.c is made of: what a value is, what is known while a function is translated,
 * and the functions that make values and read and store them. Nobody else includes it: what others may use is in air.h.
 *
 * A new kind of argument or call gets a file of its own, with a hook of a few lines in air.c's argument() or call(). */
#pragma once
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <llvm-c/Core.h>
#include "compiler/nir/nir_builder.h"
#include "util/hash_table.h"
#include "util/ralloc.h"
#include "air.h"
#include "pipeline.h"

/* threads of a SIMD group */
enum { LANES = 16 };

enum kind { PLAIN, AGGREGATE, POINTER, TEXTURE, SAMPLER, LOCAL, INTERPOLANT, OUTSIDE, WIDE };

/* where a pointer points: Metal's address spaces 2, 1 and 3 */
enum { CONSTANT_SPACE, DEVICE_SPACE, SHARED_SPACE };

enum { SHARED_START = 1 << 16 };        /* where threadgroup memory starts for a pointer into it as a number: 0 is none */
enum { NO_SAMPLER = 255 };              /* the sampler of a read, which reads a pixel as it is */

/* The kinds of textures, as their names in AIR have them: "texture2d_array", "_2d_array." */
enum shape { SHAPE_1D, SHAPE_1D_ARRAY, SHAPE_2D, SHAPE_2D_ARRAY, SHAPE_3D, SHAPE_CUBE, SHAPE_CUBE_ARRAY, SHAPE_2D_MS, SHAPE_2D_MS_ARRAY, SHAPE_BUFFER, SHAPES };

/* An LLVM value as NIR has it */
struct value {
	enum kind kind;
	nir_def *def;                   /* PLAIN: a scalar or a vector. POINTER: how many bytes into the buffer */
	unsigned count;                 /* AGGREGATE */
	struct value **fields;          /* OUTSIDE: the pointer that is bound there, alone */
	unsigned buffer;                /* POINTER: the buffer's index. TEXTURE, SAMPLER: its place in the stage's table */
	unsigned space;                 /* POINTER: CONSTANT_SPACE (a uniform buffer), DEVICE_SPACE (an SSBO), SHARED_SPACE */
	unsigned dimensions;            /* TEXTURE: 2 or 3, of a place in it without an array's index */
	unsigned shape;                 /* TEXTURE: enum shape */
	nir_alu_type type;              /* TEXTURE: what it gives, nir_type_float32, int32 or uint32 */
	bool image;                     /* TEXTURE: written by the kernel (access::write or read_write): an image */
	nir_variable *variable;         /* INTERPOLANT: the input. LOCAL: a pointer to a variable of the function's own. POINTER: if not NULL, into memory
					 * of the function's own (an array of words) and not into a buffer */
	nir_def *address;               /* POINTER: if not NULL, into the memory at this address of the GPU's, and not into
					 * `buffer`: one of several buffers, chosen while running. See address_of() */
	bool null;                      /* POINTER: a constant one, undefined or null */
	bool depth;                     /* TEXTURE: of depths ("depth2d") */
	/* A texture or a sampler that is chosen while running (chosen_texture()): `def`, if not NULL, is the number of the one that it
	 * is, plus one, or 0 for none, and `among` has a bit for each that it can be. */
	uint32_t among;
	unsigned listed;                /* POINTER: if not 0, into the arguments' array of so many textures or samplers from number
					 * `buffer` on (array<texture2d<float>, 8> t [[texture(3)]]), 8 bytes for each; `sampler`: samplers */
	bool sampler;
	/* POINTER: into an argument buffer, what is where in it. `fixed` is the part of `def` that is known now; `moved`: there is
	 * another part, a step in an array; `spread`: a step from one such structure to another, chosen while running. */
	const struct layout *layout;
	int64_t fixed;
	bool moved, spread;
	bool loose;                     /* there was a step chosen while running over other things than textures, samplers and pointers */
	const struct choice *choice;    /* POINTER: one of several places in argument buffers, chosen while running: which ones they are, or NULL */
	/* POINTER: the step in an array, if there was one alone: `index` times `step` bytes. TEXTURE, SAMPLER: the index that chose it, and `places`
	 * has at which value of it that is, by number: a texture and a sampler of one index are looked at in pairs. NULL: none, or not known. */
	LLVMValueRef index;
	uint64_t step;
	const int64_t *places;
	/* TEXTURE: if not NULL, the address of its row (AIR_ROW_...) and not a number. POINTER, of `listed` textures that have rows: that of the first,
	 * and `like` is one of them. */
	nir_def *row;
	const struct value *like;
	bool raw;                       /* POINTER: 64 bits read from a buffer that are not known to be a texture's or a buffer's */
	bool pointers;                  /* POINTER: into memory of the function's own that has places for pointers, textures or samplers, or a
					 * union, whose type does not say what it has */
	LLVMTypeRef made;               /* POINTER: into memory of the function's own: what it was made as, or NULL */
	uint32_t start;                 /* POINTER: into memory of the function's own: what its place is counted from as a number */
	/* POINTER: into memory of the function's own, onememory.c: the number, plus one, of its variable or of its constant table; and whether it may be null,
	 * which is place 0 there then. `unsettled`: null so far, and the number, plus one, of the pointer after a branch that it is */
	uint16_t own, small_table, unsettled;
	bool nullable;
};

/* All the places in argument buffers that a pointer may lead to which was chosen while running, each a pointer of its own (`buffer`, `layout`, `fixed`,
 * `moved`; its `def` says nothing here). Which one it is say the chosen pointer's `def` and `address`: two pointers that are alike in both lead to the
 * same memory. So the list holds of the pointer that has these two, and not of what somebody has made of it since. */
struct choice {
	const nir_def *def, *address;
	unsigned count;
	struct value places[];
};

/* What an argument buffer has at its places: each texture, sampler and pointer in it, those in arrays and in structures too. The
 * ones that differ only by an index along the way are of one family. */
struct layout {
	uint32_t size;                  /* bytes of one such structure */
	unsigned count, room, families;
	struct leaf {
		uint32_t offset;
		unsigned family;
		struct value value;     /* TEXTURE, SAMPLER as argument() makes it, without its number; else POINTER */
		const struct layout *inner;     /* of a pointer to another argument buffer */
		bool ordered;                   /* fragments write it in the order of what is drawn, which is refused where it is used */
	} *leaves;
};

/* The bytes of a variable where a place in it may be that is chosen while running: `from` and then every `step` bytes, up to `to` */
struct reach {
	int64_t from, to, step;
};

/* A load or a store of memory of the function's own whose type does not say where it has pointers, textures or samplers: LLVM gives a
 * variable another type when it likes. See settle(). */
struct touch {
	enum touched {
		FILLED,                 /* words went there that came out of a buffer */
		LOADED,                 /* a pointer was loaded from there, or a structure with one */
		STORED,                 /* and stored there */
		GOT_OUT,                /* numbers were loaded from there, for more than to pass them on: gets_out() */
	} how;
	const nir_variable *variable;
	struct reach reach;
	int64_t bytes;
	LLVMTypeRef type;               /* of LOADED and STORED, if known */
};

/* What a phi is kept in while the branches that lead to it are translated: a variable for a number, a variable for each part of
 * a structure (holder_of()), or for a pointer the variable of its offset and the place that it points into, the same for all
 * the ways in, as the first way that is translated has it */
struct phi {
	nir_variable *variable;
	struct value *holder;
	struct value *base;             /* a pointer's: once a way in is known */
	bool pointer;
	bool log;                       /* it is a log for text: `variable` has its number, log_of() */
	nir_variable *address;          /* a pointer into one of several buffers: the address of the buffer that it is */
	unsigned ways;                  /* how many ways in have been translated; and for a texture or a sampler, whose number is in */
	uint32_t among;                 /* `variable`, which ones they gave */
	struct choice *choice;          /* a pointer's: the places in argument buffers that the ways in gave so far */
	bool elsewhere;                 /* and one gave something else than such places */
	bool raw;                       /* struct value's */
	bool taken;                     /* the phi was translated: a way in that comes later, in a loop, has to be of the same kind */
	unsigned number;                /* a pointer's: which one of the function it is, struct ahead's leads */
};

enum { AIR_DEPTH = 16, MOST_HELD = 1024, AIR_LOGS = 64 };
/* The variables of a function that onememory.c can put together, and what they may take: 32 KiB are 32 MiB of the GPU's memory, for all the threads that it
 * can have at once */
enum { AIR_OWN = 512, AIR_OWN_BYTES = 32768 };

/* All textures and samplers that a translation came to. One that came to some of them too late, after a choice in a loop that they are
 * part of, is done again, and has them from the start. */
struct ahead {
	bool retry;                     /* this translation failed, and with what is known now the next may not */
	bool by_words;                  /* in loops, what memory of the function's own has is read from its words, not held: see hold_at() */
	bool again;                     /* the textures and samplers below are known */
	uint32_t textures, samplers;    /* a bit for each number that has one here */
	struct value texture[AIR_TEXTURES], sampler[AIR_SAMPLERS];
	struct air_place texture_places[AIR_TEXTURES], sampler_places[AIR_SAMPLERS];
	uint32_t own_sampler_count;
	uint64_t own_samplers[AIR_OWN_SAMPLERS];
	uint16_t own_biases[AIR_OWN_SAMPLERS];
	/* onememory.c, by the order in which the function comes to its variables, its tables and its pointers after branches: each variable's bytes, whether
	 * its type has pointers, another variable, plus one, that it is one memory with (0: none before it), and whether such a memory has a null; the
	 * tables that must have an address; and the variable, plus one, that a pointer leads to which was null at first */
	unsigned own_count;
	uint32_t bytes[AIR_OWN];
	uint16_t with[AIR_OWN], leads[AIR_OWN];
	bool holds[AIR_OWN], nullable[AIR_OWN], apart[AIR_OWN];
};

/* Where the translator is: the calls that lead there, from the pipeline's function on, and the block */
struct spot {
	LLVMValueRef calls[AIR_DEPTH];
	unsigned depth;
	LLVMBasicBlockRef block;
};

struct translator {
	LLVMModuleRef module;
	nir_builder b;
	struct hash_table *values;
	struct air_function *out;
	const struct air_link *vertex;
	bool failed;
	/* the function's results, in the order of the returned structure */
	unsigned results;
	enum { AIR_RESULTS = AIR_NAMES + 8 };   /* the names, and the position, the point's size and others that have none */
	nir_variable *result[AIR_RESULTS];
	unsigned result_sign[AIR_RESULTS];        /* 8 or 16: a number of that width with a sign, which is widened with it; else 0 */
	unsigned result_mask[AIR_RESULTS];        /* 8 or 16: a number of that width without one, whose other bits are cut off; else 0 */
	/* vertex: the distances from planes that the primitive is cut off at ([[clip_distance]]), one after the other */
	nir_variable *clips[AIR_CLIPS];
	unsigned clip_count;
	/* vertex, in the order of the results, or -1: which one is the position, the layer and the viewport */
	int position, layer, viewport;
	unsigned thrown;                        /* AIR_OTHER_LAYERS, AIR_OTHER_VIEWPORTS: which vertices the program throws away; AIR_VIEWS */
	uint32_t allowed;                       /* V3DC_FOLDS and so on: what whoever asks for the program can go on with */
	/* vertex, of a pipeline whose fragments ask where in the triangle they are (AIR_CORNERS): what it says of this corner, for the perspective
	 * kind and for the other; NULL: nobody asks. And the vertex's number, if the program found it out itself (AIR_UNSHARED), or NULL */
	nir_variable *corners[2];
	nir_def *corner, *vertex_number;
	nir_variable *targets[8];       /* fragment: the colour attachments, written and read */
	/* The function that is translated now: the pipeline's, or one of its own that it calls, which is translated in the
	 * place of each call. See body(). */
	struct hash_table *blocks;              /* LLVM's block to the first of NIR's blocks for it */
	struct hash_table *phis;                /* LLVM's phi to the local variable that stands for it */
	LLVMBasicBlockRef block;                /* the one whose instructions are translated now */
	nir_block *after;                       /* a call: where the caller goes on. NULL in the pipeline's function */
	nir_variable *returned;                 /* a call: what it gives back, if anything */
	struct value *returning;                /* or, of a structure or an array, a variable for each part (holder_of()) */
	bool passing;                           /* or the value itself, of a function with one return: given (struct value) */
	struct value *given;
	struct hash_table *globals;             /* variables of the module's (tables, threadgroup memory, arguments outside of the functions), made at the
						 * function's start: the same for all functions that name them, where `values` is one call's */
	/* Textures, samplers and pointers stored into memory of the function's own at a fixed place, which memory of numbers cannot
	 * hold: by the place (the variable's and the byte's), what a load of that place gives back */
	struct held {
		nir_variable *variable;
		uint64_t at;
		struct value *value;            /* NULL: something else is there now */
		struct spot stored;             /* the last store there */
		bool taken;                     /* a load in a loop took it that did not follow its store in one block */
	} *held;                                /* MOST_HELD of them */
	unsigned held_count;
	uint32_t placed;                        /* buffers whose address is in memory only because a pointer was stored there (held) */
	bool loads_numbers;                     /* and a load may take it from there */
	bool made_pointers;                     /* a number has become a pointer */
	bool finds;                             /* an address was read out of a buffer, or what may be one was put into memory */
	LLVMValueRef calls[AIR_DEPTH];          /* the calls that lead to what is translated now, `depth` of them */
	const struct air_kernel *kernel;        /* compute: what the kernel is compiled for */
	/* vertex, of patches: AIR_PATCH_..., as the function says it (0: it is an ordinary one), and what is known of the pipeline */
	unsigned patched;
	uint8_t slots[AIR_PLACES];              /* vertex, not of patches: the GPU's number for each of Metal's attributes, or AIR_FETCHED */
	int points_said;                        /* the control points of a patch that it says it is for; -1: it does not say */
	const struct air_patch *patch;
	nir_variable *patch_position, *patch_record;    /* AIR_PATCH_POSITION and AIR_PATCH_RECORD, once something of them is asked for */
	nir_variable *primitive;                /* what is handed on for the fragment function's [[primitive_id]] */
	LLVMValueRef point_function;            /* what the function calls for a control point, and the attributes that this gives back, one for */
	LLVMValueRef point_fields[AIR_RESULTS];   /* each part of its structure, as the metadata has them */
	unsigned point_count;
	const uint8_t *packed;                  /* vertex: the formats of attributes that the program unpacks, by place, or NULL */
	const uint32_t *image_formats;          /* of the textures written, by place: the kernel's, or a vertex or fragment function's (or NULL) */
	LLVMModuleRef *linked;                  /* modules of functions that the function calls by reference */
	const char **linked_names;              /* and what Metal calls them, or "" */
	unsigned linked_count;
	bool stand_in;                          /* for tools: one that is missing gives noughts */
	uint32_t threadgroup_at[31];            /* compute: where each threadgroup buffer starts in threadgroup memory */
	uint32_t shared_end;                    /* and where the next of the function's own threadgroup variables goes */
	uint32_t block_at;                      /* and its image block, if out->block_bytes says that it has one */
	nir_def *grid;                          /* compute, a grid that is no multiple of the threadgroup: its threads */
	/* The same, of a kernel with a barrier: whether this thread is of the grid. All threads of a group have to come to a barrier,
	 * those beyond the grid too: they take the same way, but read the start of a buffer and write nothing. NULL: all are. */
	nir_def *inside;
	nir_block *beyond;                      /* a write that is jumped over: where it goes on */
	/* The kernel asks for its SIMD groups or uses them. Its threadgroups then start with a SIMD group each, and the threads of one
	 * that the grid's edge cuts are counted without gaps: `place` is the thread's in its threadgroup, `threads` what that has along
	 * x, y, z, `count` of them in all. NULL: no edge cuts one, or the kernel has nothing to do with SIMD groups. */
	bool lanes;
	unsigned told;                          /* the threads of a SIMD group, as the function is told */
	unsigned width;                         /* and as it has them: the same, but 16 where it was told 32 and does nothing that could tell the difference */
	bool folded;                            /* a thread of the GPU's does the work of several of its threads: fold.c comes last */
	nir_def *place, *threads, *count;
	/* tiledata.c: a pixel's own data in the tile, as memory of the function's own, its render targets and what of them was read; which result it is, and
	 * its description; and of a function of a tile the thread's place, the picture's and its colours */
	nir_variable *tile, *tile_targets[4], *pixel, *colours[8];
	unsigned tile_reads;
	int tile_result;
	LLVMValueRef tile_node, own_place;
	LLVMTypeRef tile_type;
	unsigned depth;                         /* calls inside calls */
	unsigned calls_by_table, in_place;      /* tables_function.c: the places that call by a table, and the functions put there */
	LLVMValueRef logs[AIR_LOGS];            /* the logs for text (metal::os_log) of the modules: a pointer to one is its place here, from 1 on: printing.c */
	unsigned log_count;
	bool adds_floats;                       /* there is an atomic addition of floats, for lower_adds() */
	bool writes_buffers;                    /* writes_buffers(), of the function and of those that it calls */
	LLVMValueRef now;                       /* the instruction that is translated, for what fail() says */
	enum gl_access_qualifier access;        /* of the load or store that is translated: volatile, coherent */
	unsigned aligned;               /* what the place of the load or store being translated is a multiple of, in bytes; 0: of what is read there */
	/* The textures and samplers of the function by their numbers, NULL where there is none (yet) */
	struct value *textures[AIR_TEXTURES], *samplers[AIR_SAMPLERS + AIR_OWN_SAMPLERS];
	unsigned laying;                        /* argument buffers in argument buffers, in layout_of() */
	uint32_t reserved, reserved_samplers;   /* numbers that places of the stage's table have, whether seen yet or not */
	/* What was chosen by a number out of memory or after a branch: among all the function's textures of the kind that were known
	 * then. One whose number gets there later has to have been among them, see settle(). */
	uint32_t numbered, numbered_samplers;   /* their numbers were taken */
	uint32_t offered[SHAPES][2][2][3], offered_samplers;    /* what every choice so far was among: all ones before the first */
	bool offers;                            /* there was one */
	struct ahead *ahead;                    /* what is known before the function is translated, and what the next time should be */
	uint32_t own_end;                       /* the end of the function's own memory so far, as numbers count it (value.start) */
	/* onememory.c: how many variables, small tables and pointers after branches there were; the values of the variables; and whether something is
	 * known now that this translation should have known before */
	unsigned own_count, small_tables, pointer_phis;
	struct value *own_first[AIR_OWN];
	struct hash_table *own_places;          /* and by LLVM's instruction, the last that was made of it */
	bool joins;
	struct touch *touches;
	unsigned touch_count, touch_room;
	bool raws;                              /* a pointer that was `raw` went into such a place */
	bool leaves;                            /* 64 bits that may stand for a texture went out of such a place into a buffer */
	/* mesh.c, all NULL in functions of other kinds: what the function's mesh is; the threadgroup's number in the dispatch, the object threadgroup's
	 * whose payload it has, and, if an object function asks for its threadgroups, that one's grid and the place in it */
	const struct mesh_shape *mesh;
	nir_def *group, *payload_of, *mesh_grid, *mesh_place;
};

/* ---- in air.c */

int linked(struct translator *t, const char *name);
nir_def *of_the_draw(nir_builder *b, unsigned word);
bool known_number(nir_def *def, uint64_t *number);
/* The function is refused, and says why. The first reason stays. */
void fail(struct translator *t, const char *format, ...);
nir_block *new_block(struct translator *t);
void write_begins(struct translator *t);
void write_ends(struct translator *t);
nir_def *place_to_read(struct translator *t, nir_def *at);
struct value *constant(struct translator *t, LLVMValueRef v);
struct value *get(struct translator *t, LLVMValueRef v);
void set(struct translator *t, LLVMValueRef v, struct value *value);
nir_def *number_of(struct translator *t, const struct value *value);
bool hold(struct translator *t, struct value *holder, struct value *value);
struct value *holder_of(struct translator *t, LLVMTypeRef type);
struct value *held(struct translator *t, struct value *holder);
struct value *choose(struct translator *t, nir_def *truth, struct value *yes, struct value *no);
nir_def *address_of(struct translator *t, const struct value *pointer);
bool holds(const struct translator *t, const nir_variable *variable);
uint64_t size_of(LLVMTypeRef type, uint64_t *alignment);
uint64_t offset_in(LLVMTypeRef type, unsigned field);
nir_def *offset_of(struct translator *t, LLVMValueRef instruction);
nir_def *load(struct translator *t, struct value *pointer, LLVMTypeRef type);
struct value *load_parts(struct translator *t, LLVMTypeRef type, const struct value *from, uint64_t more);
void store_parts(struct translator *t, LLVMTypeRef type, const struct value *to, uint64_t more, struct value *stored);
struct value *copied_pointer(struct translator *t, const struct value *from, uint64_t more, unsigned space);
void memory_store(struct translator *t, struct value *pointer, nir_def *value, LLVMTypeRef type);
void buffer_store(struct translator *t, const struct value *to, nir_def *value, LLVMTypeRef type);
bool is_multisampled(unsigned shape);
enum pipe_format image_format(uint32_t metal);
uint32_t written_format(const struct translator *t, unsigned at, nir_alu_type holding);
unsigned given_as(const struct translator *t, unsigned at, unsigned c);
nir_def *layer_named(struct translator *t, LLVMValueRef i, unsigned shape, unsigned *at);
void image_put(struct translator *t, const struct value *texture, nir_def *where, nir_def *layer, nir_def *value, LLVMTypeRef kind);

/* Whether a pointer is into the threadgroup's memory: that of its own (3), or an image block, which is part of it here (4) */
static inline bool
is_of_group(LLVMTypeRef pointer)
{
	const unsigned space = LLVMGetPointerAddressSpace(pointer);
	return space == 3 || space == 4;
}

/* ---- in imageblocks.c: each says whether the argument or the call was an image block's */

bool block_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n);
bool block_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n);
void block_fits(struct translator *t);
LLVMTypeRef slice_type(struct translator *t, const char *name);
void slice_write(struct translator *t, LLVMValueRef i, const char *name, unsigned n);

/* ---- in mesh.c */
nir_def *of_another(nir_builder *b, nir_def *index, unsigned word); /* (of air.c) */
void mesh_begins(struct translator *t, bool mesh, LLVMValueRef *arguments, unsigned count);
nir_def *mesh_place(struct translator *t, const char *kind);
bool mesh_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n);
bool mesh_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n);
void mesh_fetch(struct translator *t, LLVMValueRef *arguments, unsigned count);

/* ---- in tiledata.c */

/* Whether it is translated as a fragment function: what a kernel says of itself, and a thread for each pixel of the pass */
static inline bool
is_of_tile(const struct translator *t)
{
	return t->kernel != NULL && t->kernel->of_tile;
}
void tile_data(struct translator *t, LLVMValueRef parameter, LLVMValueRef *list, unsigned n);
void tile_result(struct translator *t, LLVMValueRef node, LLVMTypeRef type);
void tile_leave(struct translator *t, struct value *given);
nir_def *tile_place(struct translator *t, const char *kind);
nir_def *tile_memory(struct translator *t, unsigned at);
bool tile_argument(struct translator *t, LLVMValueRef parameter, const char *kind);
bool tile_block(struct translator *t, LLVMValueRef parameter, LLVMValueRef *list, unsigned n);
bool tile_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n);
void tile_ends(struct translator *t);

/* ---- in commands.c */
bool writes_commands(const char *name);
bool command_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n);

/* ---- in tables_function.c, and what it takes of air.c */
bool table_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n);
bool table_call(struct translator *t, LLVMValueRef i, const char *name);
void call_by_number(struct translator *t, LLVMValueRef i);
void call_own(struct translator *t, LLVMValueRef i, LLVMValueRef function);
LLVMValueRef visible_of(LLVMModuleRef module);

/* ---- in tables_constant.c */
struct value *table_of(struct translator *t, const uint8_t *bytes, uint32_t size);

/* ---- in onememory.c, and what it takes of air.c */
bool has_pointers(LLVMTypeRef type);
struct value *own_memory(struct translator *t, LLVMValueRef variable, uint32_t size);
bool table_apart(struct translator *t, unsigned *number);
struct value *beside(struct translator *t, struct value *pointer, const struct value *other);
struct value *null_of_own(struct translator *t, unsigned phi);
void joined(struct translator *t);

/* ---- in widths.c, and what it takes of air.c */
unsigned wide_words(LLVMTypeRef type);
bool wide_instruction(struct translator *t, LLVMValueRef i);
nir_def *wide_number(struct translator *t, LLVMValueRef v);
struct value *wide_value(struct translator *t, nir_def *words);

/* ---- in printing.c */
const char *print_line(struct translator *t, LLVMValueRef call, const char *name);
unsigned log_of(struct translator *t, LLVMValueRef global);
bool chooses_log(struct translator *t, LLVMValueRef pointer, unsigned depth);

/* What the metadata's lists have: the parts of a node, a text, whether a word is there, and the number after one, or -1 */
unsigned operands(LLVMValueRef node, LLVMValueRef *out, unsigned most);
const char *string_of(LLVMValueRef v);
bool has(LLVMValueRef *list, unsigned n, const char *word);
int after(LLVMValueRef *list, unsigned n, const char *word);

/* ---- in fetching.c */

enum { AIR_FETCHED = 0xff };            /* the program reads the attribute itself */
/* Gives each attribute that is used its number to the GPU (slots, air_function.attribute_places), or leaves it to the program (air_function.fetched) */
void share_out_attributes(struct translator *t, LLVMValueRef *arguments, unsigned count);
nir_def *element_of_vertex(struct translator *t, const struct air_fetch *f);
/* AIR_CORNERS: which corner of its primitive this vertex is, and which vertex, before the arguments; and at the end what the fragments make of it */
void find_corner(struct translator *t);
void hand_on_corner(struct translator *t);
/* The fragment function's [[barycentric_coord]]. NULL after fail(). */
nir_def *place_in_primitive(struct translator *t, LLVMValueRef *list, unsigned n, LLVMTypeRef type);

/* ---- in lanes32.c */

void refuse_made_for_32(struct translator *t, LLVMValueRef function, LLVMValueRef *arguments, unsigned count);

/* ---- in matrices.c: whether the call was one of matrices of a SIMD group */

bool matrix_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n);

/* ---- in fold.c */

unsigned fold_for(const uint16_t size[3], unsigned width, unsigned *parts);
const char *fold_threads(nir_shader *s, unsigned width, bool apart);

/* ---- small ones */

static inline struct value *
plain(struct translator *t, nir_def *def)
{
	struct value *v = rzalloc(t->b.shader, struct value);
	v->kind = PLAIN;
	v->def = def;
	return v;
}

static inline const char *
name_of(LLVMValueRef v)
{
	size_t length;
	const char *name = LLVMGetValueName2(v, &length);
	return name != NULL ? name : "";
}

enum { MATRIX = 64 };   /* the type of a SIMD group's matrix of 8 x 8, of which each of 32 threads has the first two numbers: matrices.c */

/* How many parts NIR has a vector of `n` in. It has none of 6, 7 or 9 to 15 (Metal's compiler does: ten floats that it adds up side by
 * side): the parts at the end of the next larger one are nothing. 0: of more than NIR has. */
static inline unsigned
lanes(unsigned n)
{
	return n <= 5 ? n : n <= 8 ? 8 : n <= 16 ? 16 : n == MATRIX ? 2 : 0;
}

/* How many bits a value of the type has in NIR: 1 for a truth, 32 for a float of 16 or 32 bits and for an integer of 8, 16 or
 * 32, 64 for one of 64. 0: not a number or a vector of them, or one that is not written.
 *
 * An integer of 8 or 16 bits is kept in 32 with the bits above its own at zero, whatever its sign: finish() cuts every result
 * to that, and what depends on the sign (a comparison, a shift to the right that keeps it, a conversion) widens its operands
 * with their sign first, see with_sign().
 *
 * The GPU has no arithmetic of 64 bits. Mesa makes pairs of words of it at the end of the translation (see lower_wide()), and
 * what nothing reads is dropped: the high word of a place in a buffer, which Metal's compiler counts in 64 bits, costs nothing. */
static inline unsigned
bits_of(LLVMTypeRef type)
{
	switch (LLVMGetTypeKind(type)) {
	case LLVMHalfTypeKind:
	case LLVMBFloatTypeKind:
	case LLVMFloatTypeKind:
		return 32;
	case LLVMIntegerTypeKind: {
		const unsigned width = LLVMGetIntTypeWidth(type);
		return width == 1 ? 1 : width <= 32 ? 32 : width == 64 ? 64 : 0;
	}
	case LLVMVectorTypeKind:
		return lanes(LLVMGetVectorSize(type)) != 0 ? bits_of(LLVMGetElementType(type)) : 0;
	default:
		return 0;
	}
}

/* 8 or 16 for integers of that width and vectors of them, else 0. (Metal's compiler also makes integers of 2 or 24 bits, which are kept
 * likewise, but never stand in memory.) */
static inline unsigned
narrow_of(LLVMTypeRef type)
{
	if (LLVMGetTypeKind(type) == LLVMVectorTypeKind)
		type = LLVMGetElementType(type);
	if (LLVMGetTypeKind(type) != LLVMIntegerTypeKind)
		return 0;
	const unsigned width = LLVMGetIntTypeWidth(type);
	return width > 1 && width < 32 ? width : 0;
}

/* An integer kept in 32 bits without what is above its own `width` bits */
static inline nir_def *
cut(struct translator *t, nir_def *x, unsigned width)
{
	return width == 0 || width == 32 ? x : nir_iand_imm(&t->b, x, (1u << width) - 1);
}

static inline bool
is_half(LLVMTypeRef type)
{
	if (LLVMGetTypeKind(type) == LLVMVectorTypeKind)
		type = LLVMGetElementType(type);
	return LLVMGetTypeKind(type) == LLVMHalfTypeKind;
}

/* The upper half of a float of 32 bits (Metal's bfloat), which is kept as one of 32, as halves are */
static inline bool
is_bfloat(LLVMTypeRef type)
{
	if (LLVMGetTypeKind(type) == LLVMVectorTypeKind)
		type = LLVMGetElementType(type);
	return LLVMGetTypeKind(type) == LLVMBFloatTypeKind;
}

static inline bool
is_short_float(LLVMTypeRef type)
{
	return is_half(type) || is_bfloat(type);
}

/* A float as the nearest that a bfloat can hold, the even one of two that are as near */
static inline nir_def *
round_bfloat(struct translator *t, nir_def *x)
{
	nir_builder *b = &t->b;
	nir_def *even = nir_iand_imm(b, nir_ushr_imm(b, x, 16), 1);
	nir_def *near = nir_iand_imm(b, nir_iadd(b, x, nir_iadd_imm(b, even, 0x7fff)), 0xffff0000);
	return nir_bcsel(b, nir_fneu(b, x, x), nir_imm_int(b, 0x7fc00000), near);
}

/* A float of 16 bits, kept as one of 32, as the bits that memory has of it, and back; `type` says which of the two kinds */
static inline nir_def *
short_float_bits(struct translator *t, nir_def *x, LLVMTypeRef type)
{
	return is_half(type) ? nir_u2u32(&t->b, nir_f2f16(&t->b, x)) : nir_ushr_imm(&t->b, round_bfloat(t, x), 16);
}

static inline nir_def *
short_float_of(struct translator *t, nir_def *bits, LLVMTypeRef type)
{
	return is_half(type) ? nir_f2f32(&t->b, nir_u2u16(&t->b, bits)) : nir_ishl_imm(&t->b, bits, 16);
}

/* An integer of 8 or 16 bits as one of 32 with the same value, when it is read with its sign */
static inline nir_def *
with_sign(struct translator *t, nir_def *x, LLVMTypeRef type)
{
	const unsigned width = narrow_of(type);
	return width == 0 ? x : nir_ishr_imm(&t->b, nir_ishl_imm(&t->b, x, 32 - width), 32 - width);
}

/* An integer kept in 32 bits (with_sign() before, if its sign counts) or in 64 as one of `bits` */
static inline nir_def *
resize(struct translator *t, nir_def *x, unsigned bits, bool sign)
{
	if (x->bit_size == bits)
		return x;
	return bits == 32 ? nir_u2u32(&t->b, x) : sign ? nir_i2i64(&t->b, x) : nir_u2u64(&t->b, x);
}

/* The parts of a vector of the type as NIR has it, and those that it really has: lanes() */
static inline unsigned
components_of(LLVMTypeRef type)
{
	return LLVMGetTypeKind(type) == LLVMVectorTypeKind ? lanes(LLVMGetVectorSize(type)) : 1;
}

static inline unsigned
parts_of(LLVMTypeRef type)
{
	const unsigned n = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetVectorSize(type) : 1;
	return n == MATRIX ? lanes(n) : n;
}

static inline nir_def *
vector_of(struct translator *t, nir_def **parts, unsigned n)
{
	nir_def *all[NIR_MAX_VEC_COMPONENTS];
	for (unsigned k = 0; k < lanes(n); k++)
		all[k] = k < n ? parts[k] : nir_undef(&t->b, 1, parts[0]->bit_size);
	return nir_vec(&t->b, all, lanes(n));
}

static inline bool
is_float(LLVMTypeRef type)
{
	if (LLVMGetTypeKind(type) == LLVMVectorTypeKind)
		type = LLVMGetElementType(type);
	return LLVMGetTypeKind(type) == LLVMHalfTypeKind || LLVMGetTypeKind(type) == LLVMFloatTypeKind || LLVMGetTypeKind(type) == LLVMBFloatTypeKind;
}
