// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* pipeline.c: a pipeline's two functions through the translator (air.c) and Mesa's compiler, as Mesa's own driver for this GPU
 * does it (src/gallium/drivers/v3d/v3d_program.c): the fragment program first, which says what it takes of the vertex program;
 * then the vertex program twice. What Mesa returns is copied into one piece of memory that is all the caller gets. */
#include <math.h>
#include <time.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "broadcom/compiler/v3d_compiler.h"
#include "broadcom/qpu/qpu_disasm.h"
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_format_convert.h"
#include "compiler/nir/nir_lower_blend.h"
#include "compiler/nir/nir_serialize.h"
#include "air.h"
#include "arguments.h"
#include "known.h"
#include "mixing.h"
#include "carried.h"
#include "still.h"
#include "moving.h"
#include "unset.h"
#include "old.h"
#include "ahead.h"
#include "sharing.h"
#include "webs.h"
#include "exact.h"
#include "rows.h"
#include "broadcom/common/v3d_csd.h"
/* Mesa's v3d_util.h wants Linux's DRM headers; of it only this, which is in libbroadcom */
uint32_t v3d_csd_choose_workgroups_per_supergroup(struct v3d_device_info *devinfo, bool can_use_supergroups, bool has_tsy_barrier,
						  uint32_t threads, uint32_t num_wgs, uint32_t wg_size);
#include "narrow.h"
#include "pipeline.h"
#include "room.h"
#include "zeros.h"
#include "between.h"
#include "lasting.h"
#include "../BroadcomV3D71MTLDriver/BroadcomV3D71Same.h"
#include "turns.h"
#include "trips.h"
#include "columns.h"
#include "regions.h"
#include "roots.h"
#include "target.h"

/* For the making of Mesa's compiler alone */
static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;

static void
message(const char *text, void *data)
{
	if (data != NULL)
		printf("Mesa: %s\n", text);
}

static unsigned
slots(const struct glsl_type *type, bool bindless)
{
	return glsl_count_attribute_slots(type, false);
}

struct compiled {
	uint64_t *code;
	uint32_t bytes;
	uint8_t *tables;                /* the function's constant_data, if the program reads there: v3dc_program.table_words */
	uint32_t table_bytes;
	struct v3d_prog_data *data;
	struct v3dc_used used;          /* of a vertex function's: v3dc_pipeline.vertex_used */
	bool counts;                    /* and v3dc_pipeline.vertex_counts */
	uint32_t far, keeps;            /* and vertex_far, vertex_keeps */
	const struct held *held;        /* of a kernel for known arguments, while it is made */
	struct v3dc_reach finds, puts, takes; /* and vertex_finds, vertex_puts, vertex_takes */
	uint32_t short_textures;        /* of a fragment function's: v3dc_pipeline.fragment_halves */
	uint32_t way;                   /* and .fragment_way: way_of() */
	struct v3dc_ahead ahead;        /* and .fragment_ahead */
	struct v3dc_regions *regions;   /* and .fragment_regions; NULL: nothing is told */
	struct carried_all carried;     /* and what the vertices may add to its places */
	struct v3dc_still still;        /* and .fragment_still */
	bool carries;                   /* of a vertex function's: it adds it */
	bool moves;                     /* there may be numbers among its constants that stand for words of the contents (moving.c) */
	unsigned *holders;              /* how many have it: whoever compiled it, pipelines that are being made, the table below. Under kept_lock */
};

/* The vertex functions' programs made before in this process, for drawing and for sorting. A pipeline that is made for each content
 * of its buffers (v3dc_options.known) has one vertex function, and Core Animation's and RenderBox's are large: compiled once for
 * what the fragment program takes of it, not for each content; and for sorting once for all, which takes nothing but places. And
 * the programs of all three kinds by the NIR that they were made from (name_of_nir()): contents that differ come to the same function again
 * and again. They are only read. When the table is full, the one that nobody has asked for the longest goes: WindowServer lives for days. */
struct kept_program {
	uint64_t name[2];               /* two digests of what it was made from */
	struct compiled program;
	uint64_t asked;                 /* when, by program_clock */
};
enum { KEPT_PROGRAMS = 2048, KEPT_BYTES = 16 << 20 };
static struct kept_program kept_programs[KEPT_PROGRAMS];
static unsigned kept_count;
static size_t kept_bytes;
static uint64_t program_clock;
static pthread_mutex_t kept_lock = PTHREAD_MUTEX_INITIALIZER;

/* (eight bytes at a time: a general function's bitcode is 90 KiB, and is looked up for each content) */
static inline void
digest_word(uint64_t name[2], uint64_t word)
{
	name[0] = (name[0] ^ word) * 0x9fb21c651e98df25ull;
	name[0] ^= name[0] >> 32;
	name[1] = ((name[1] << 23 | name[1] >> 41) + word) * 0x9e3779b97f4a7c15ull;
	name[1] ^= name[1] >> 29;
}

static void
digest(uint64_t name[2], const void *bytes, size_t count)
{
	const uint8_t *b = bytes;
	uint64_t now[2] = { name[0], name[1] }, word;
	size_t i = 0;
	for (; count - i >= 8; i += 8) {
		memcpy(&word, b + i, 8);
		digest_word(now, word);
	}
	if (i != count) {
		word = 0;
		memcpy(&word, b + i, count - i);
		digest_word(now, word);
	}
	name[0] = now[0];
	name[1] = now[1];
	name[0] += count;
}

/* The functions of pipelines that are compiled for each content of their buffers, as read and tidied (the cheap passes that make places in
 * buffers numbers): every content starts from what is left of them for it (known.c). A few, the last ones used; the process's own.
 * One that is lent is not changed and not freed. */
struct kept_function {
	uint64_t name[2];
	struct air_function function;   /* no `nir`: it is not translated, and is not in the table */
	uint64_t used;
	unsigned lent;
	bool making;                    /* a thread is at it: others that want it wait */
	bool listed;                    /* it is in the table; else the last one to give it back frees it */
	unsigned size;                  /* values: some 450 bytes of memory for each */
};
enum { KEPT_FUNCTIONS = 32, KEPT_VALUES = 128 << 10 /* 60 MB: four of Core Animation's general ones */ };
static struct kept_function *kept_functions[KEPT_FUNCTIONS];
static unsigned kept_values;
static uint64_t function_clock;
static pthread_cond_t function_made = PTHREAD_COND_INITIALIZER;

static void
tidy(nir_shader *nir)
{
	/* eight rounds at most, or until none of the five finds anything: `quiet` counts those in a row that did not */
	for (unsigned quiet = 0, n = 0; quiet < 5 && n < 5 * 8; n++) {
		bool progress = false;
		switch (n % 5) {
		case 0: NIR_PASS(progress, nir, nir_opt_copy_prop); break;
		case 1: NIR_PASS(progress, nir, nir_opt_constant_folding); break;
		case 2: NIR_PASS(progress, nir, nir_opt_algebraic); break;
		case 3: NIR_PASS(progress, nir, nir_opt_cse); break;
		case 4: NIR_PASS(progress, nir, nir_opt_dce); break;
		}
		quiet = progress ? 0 : quiet + 1;
	}
}

static const struct air_linked *
linked_of(const struct v3dc_linked *given, struct air_linked *out)
{
	*out = (struct air_linked){ .count = given->count, .names = given->names, .bitcode = given->bitcode, .bytes = given->bytes };
	return out->count != 0 ? out : NULL;
}

static void
fetches_of(struct air_fetch to[31], const struct v3dc_fetch from[31])
{
	for (unsigned k = 0; k < 31; k++) {
		const struct v3dc_fetch *f = &from[k];
		to[k] = (struct air_fetch){ .format = f->format, .buffer = f->buffer, .offset = f->offset, .stride = f->stride, .step = f->step, .rate = f->rate };
	}
}

/* What the translator has to know of a pipeline whose vertex program fetches attributes itself: one for patches, or one whose descriptor has more
 * than the GPU fetches. NULL: it is neither. It has no gaps, and is a part of names. */
static const struct air_patch *
patch_of(const struct v3dc_patch *given, struct air_patch *out)
{
	STATIC_ASSERT(sizeof(*out) == (3 + 31 * 6) * sizeof(uint32_t));
	STATIC_ASSERT((int)V3DC_PATCH_TRIANGLE == (int)AIR_PATCH_TRIANGLE && (int)V3DC_PATCH_QUAD == (int)AIR_PATCH_QUAD
		      && (int)V3DC_PATCH_POSITION == (int)AIR_PATCH_POSITION && (int)V3DC_PATCH_RECORD == (int)AIR_PATCH_RECORD
		      && (int)V3DC_RECORD_PATCH == (int)AIR_RECORD_PATCH && (int)V3DC_RECORD_PRIMITIVE == (int)AIR_RECORD_PRIMITIVE
		      && (int)V3DC_RECORD_INSTANCE == (int)AIR_RECORD_INSTANCE && (int)V3DC_RECORD_STEP == (int)AIR_RECORD_STEP
		      && (int)V3DC_PATCH_POINTS_WORD == (int)AIR_PATCH_POINTS_WORD && (int)V3DC_PATCH_STRIDE_WORD == (int)AIR_PATCH_STRIDE_WORD
		      && (int)AIR_PATCH_INDICES_WORD >= (int)V3DC_PATCH_STRIDE_WORD + 31);
	STATIC_ASSERT((int)V3DC_TILE_WORD == (int)AIR_TILE_WORD && (int)V3DC_THREADGROUP_WORD == (int)AIR_THREADGROUP_WORD
		      && (int)V3DC_THREADGROUP_WORD + 31 <= (int)AIR_LEVEL_WORD);
	STATIC_ASSERT((int)V3DC_UNSHARED_WORD == (int)AIR_UNSHARED_WORD && (int)V3DC_UNSHARED_STRIP == (int)AIR_UNSHARED_STRIP
		      && (int)V3DC_UNSHARED_BYTES == (int)AIR_UNSHARED_BYTES);
	STATIC_ASSERT((int)V3DC_PLACES == (int)AIR_PLACES && (int)V3DC_ATTRIBUTES == (int)AIR_GPU_ATTRIBUTES);
	STATIC_ASSERT((int)V3DC_FORMAT_VERTEX_ID == (int)AIR_VERTEX_ID_FORMAT && (int)V3DC_FORMAT_INSTANCE_ID == (int)AIR_INSTANCE_ID_FORMAT
		      && (int)V3DC_ALPHA_WORD == (int)AIR_ALPHA_WORD);
	static const struct v3dc_fetch none[V3DC_PLACES];
	if (given->kind == V3DC_PATCH_NONE && memcmp(given->fetches, none, sizeof(none)) == 0)
		return NULL;
	*out = (struct air_patch){ .kind = given->kind, .index_bytes = given->index_bytes, .any_start = given->any_start };
	fetches_of(out->fetches, given->fetches);
	return out;
}

static void
digest_linked(uint64_t name[2], const struct v3dc_linked *linked)
{
	for (uint32_t k = 0; k < linked->count; k++) {
		if (linked->names != NULL && linked->names[k] != NULL)
			digest(name, linked->names[k], strlen(linked->names[k]) + 1);
		digest(name, linked->bitcode[k], linked->bytes[k]);
	}
}

static size_t program_bytes(const struct compiled *c);

static void
free_function(struct kept_function *f)
{
	if (f->function.nir != NULL)
		ralloc_free(f->function.nir);
	free(f);
}

/* Under the lock: out of the table. True: nobody has it, and it is the caller's to free */
static bool
forget(struct kept_function *f)
{
	for (unsigned k = 0; k < KEPT_FUNCTIONS; k++) {
		if (kept_functions[k] == f)
			kept_functions[k] = NULL;
	}
	if (f->listed)
		kept_values -= f->size;
	f->listed = false;
	return f->lent == 0;
}

/* Under the lock: the one used longest ago that nobody has, if the table holds more than it should. It is the caller's to free */
static struct kept_function *
one_too_many(void)
{
	struct kept_function *oldest = NULL;
	for (unsigned k = 0; k < KEPT_FUNCTIONS && kept_values > KEPT_VALUES; k++) {
		struct kept_function *f = kept_functions[k];
		if (f != NULL && f->lent == 0 && (oldest == NULL || f->used < oldest->used))
			oldest = f;
	}
	if (oldest != NULL)
		forget(oldest);
	return oldest;
}

/* Under the lock: into the table, in the place of the one used longest ago; not if all are lent */
static struct kept_function *
enlist(struct kept_function *f)
{
	unsigned at = KEPT_FUNCTIONS;
	for (unsigned k = 0; k < KEPT_FUNCTIONS; k++) {
		if (kept_functions[k] == NULL) {
			at = k;
			break;
		}
		if (kept_functions[k]->lent == 0 && (at == KEPT_FUNCTIONS || kept_functions[k]->used < kept_functions[at]->used))
			at = k;
	}
	if (at == KEPT_FUNCTIONS)
		return NULL;
	struct kept_function *before = kept_functions[at];
	if (before != NULL)
		forget(before);
	kept_functions[at] = f;
	f->listed = true;
	return before;
}

static void
give_back(struct kept_function *f)
{
	pthread_mutex_lock(&kept_lock);
	if (--f->lent != 0 || f->listed)
		f = NULL;
	struct kept_function *old;
	do {
		old = one_too_many();
		pthread_mutex_unlock(&kept_lock);
		if (old != NULL)
			free_function(old);
		pthread_mutex_lock(&kept_lock);
	} while (old != NULL);
	pthread_mutex_unlock(&kept_lock);
	if (f != NULL)
		free_function(f);
}

/* Large functions as read, from one run of a program to the next: whoever loads the library keeps the bytes (v3dc_keep_functions()) */
static v3dc_find_function *find_function;
static v3dc_keep_function *keep_function;
enum { WORTH_KEEPING = 2048 };          /* instructions; a smaller one is read in some milliseconds */

/* V3DWORTH: for tools, which would have functions of few instructions kept too, to try that way with them */
static unsigned
worth_keeping(void)
{
	const char *least = getenv("V3DWORTH");
	return least != NULL ? (unsigned)atoi(least) : WORTH_KEEPING;
}

void
v3dc_keep_functions(v3dc_find_function *find, v3dc_keep_function *keep)
{
	pthread_mutex_lock(&kept_lock);
	find_function = find;
	keep_function = keep;
	pthread_mutex_unlock(&kept_lock);
}

/* What air_function says, without its pointer, and then Mesa's own bytes for the NIR. They mean something to this very build alone. */
static bool
found_function(v3dc_find_function *find, const uint64_t name[2], struct air_function *function)
{
	size_t bytes = 0;
	void *data = find != NULL ? find(name, &bytes) : NULL;
	if (data == NULL)
		return false;
	uint32_t head[2] = { 0 };
	const size_t before = sizeof(head) + sizeof(*function);
	if (bytes > before)
		memcpy(head, data, sizeof(head));
	if (head[0] == V3DC_VERSION && head[1] == sizeof(*function)) {
		memcpy(function, (const uint8_t *)data + sizeof(head), sizeof(*function));
		struct blob_reader reader;
		blob_reader_init(&reader, (const uint8_t *)data + before, bytes - before);
		glsl_type_singleton_init_or_ref();
		function->nir = nir_deserialize(NULL, &air_options, &reader);
		if (function->nir != NULL && (reader.overrun || reader.current != reader.end)) {
			ralloc_free(function->nir);
			function->nir = NULL;
		}
		if (function->nir == NULL)
			memset(function, 0, sizeof(*function));
	}
	free(data);
	return function->nir != NULL;
}

static void
write_function(v3dc_keep_function *keep, const uint64_t name[2], const struct air_function *function)
{
	if (keep == NULL || nir_shader_get_entrypoint(function->nir)->ssa_alloc < worth_keeping())
		return;
	struct air_function plain = *function;
	plain.nir = NULL;
	const uint32_t head[2] = { V3DC_VERSION, sizeof(plain) };
	struct blob blob;
	blob_init(&blob);
	blob_write_bytes(&blob, head, sizeof(head));
	blob_write_bytes(&blob, &plain, sizeof(plain));
	/* (a reader counts from here, and Mesa puts its words at places that are multiples of four of the whole) */
	STATIC_ASSERT((sizeof(head) + sizeof(plain)) % 8 == 0);
	nir_serialize(&blob, function->nir, false);
	if (!blob.out_of_memory)
		keep(name, blob.data, blob.size);
	blob_finish(&blob);
}

/* A kind that is kept as a float in a vector with other numbers gets a load of its own word: what decides the ways of a function is then the
 * kind alone, and not the numbers beside it too, which may be others in each picture. */
static bool
kinds_alone(nir_builder *b, nir_alu_instr *alu, void *data)
{
	if ((alu->op != nir_op_f2i32 && alu->op != nir_op_f2u32) || alu->def.num_components != 1)
		return false;
	const nir_scalar from = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), 0));
	nir_intrinsic_instr *load = nir_scalar_is_intrinsic(from) ? nir_def_as_intrinsic(from.def) : NULL;
	if (load == NULL || load->intrinsic != nir_intrinsic_load_ubo || load->def.num_components == 1 || load->def.bit_size != 32
	    || !nir_src_is_const(load->src[0]) || !nir_src_is_const(load->src[1]))
		return false;
	b->cursor = nir_before_instr(&load->instr);
	nir_intrinsic_instr *own = nir_instr_as_intrinsic(nir_instr_clone(b->shader, &load->instr));
	own->num_components = 1;
	nir_def_init(&own->instr, &own->def, 1, 32);
	own->src[0] = nir_src_for_ssa(nir_imm_int(b, (int)nir_src_as_uint(load->src[0])));
	own->src[1] = nir_src_for_ssa(nir_imm_int(b, (int)(nir_src_as_uint(load->src[1]) + 4 * from.comp)));
	nir_intrinsic_set_align(own, 4, 0);
	nir_builder_instr_insert(b, &own->instr);
	nir_src_rewrite(&alu->src[0].src, &own->def);
	alu->src[0].swizzle[0] = 0;
	return true;
}

/* And the rest of what a function was read with, after its bitcode and that of what it calls. NULL: there is none */
static void
digest_rest(uint64_t name[2], const uint32_t what[5], const uint32_t *image_formats, const uint8_t *packed, const struct air_patch *patch)
{
	digest(name, what, 5 * sizeof(*what));
	if (image_formats != NULL)
		digest(name, image_formats, 32 * sizeof(*image_formats));
	if (packed != NULL)
		digest(name, packed, V3DC_PLACES);
	if (patch != NULL)
		digest(name, patch, sizeof(*patch));
}

/* The same name for a function that is the same as this one, whatever macOS its bitcode was made for (BroadcomV3D71Same.h): what is kept from one run to the next
 * is found by it. In the process itself the bytes say enough, and are digested in a fiftieth of the time. */
static void
digest_same(uint64_t name[2], const void *bitcode, size_t bytes)
{
	uint8_t is[kBroadcomV3D71SameBytes];
	BroadcomV3D71Same(bitcode, bytes, is);
	digest(name, is, sizeof(is));
}

/* A function as read, lent until give_back(): out of the table, or kept from before, or translated now. A fragment function is tidied, and has the places of its
 * inputs by its own list (air_function.link): see hand_over(). NULL: no memory */
static struct kept_function *
function_of(const void *bitcode, size_t bytes, const struct v3dc_linked *linked, const uint32_t *image_formats, unsigned thrown,
	    const uint8_t *packed, const struct air_patch *patch)
{
	/* (what is nothing but noughts says the same as nothing) */
	static const uint32_t none[32];
	image_formats = image_formats != NULL && memcmp(image_formats, none, sizeof(none)) == 0 ? NULL : image_formats;
	packed = packed != NULL && memcmp(packed, none, V3DC_PLACES) == 0 ? NULL : packed;
	uint64_t name[2] = { 0x6a09e667f3bcc908ull, 0xbb67ae8584caa73bull }, lasting[2] = { name[0], name[1] };
	const uint32_t what[5] = { linked != NULL ? linked->count : 0, thrown, image_formats != NULL, packed != NULL, patch != NULL };
	digest(name, bitcode, bytes);
	if (linked != NULL)
		digest_linked(name, linked);
	digest_rest(name, what, image_formats, packed, patch);
	pthread_mutex_lock(&kept_lock);
	struct kept_function *f = NULL, *old = NULL;
	for (unsigned k = 0; k < KEPT_FUNCTIONS && f == NULL; k++) {
		if (kept_functions[k] != NULL && kept_functions[k]->name[0] == name[0] && kept_functions[k]->name[1] == name[1])
			f = kept_functions[k];
	}
	if (f != NULL) {
		f->used = ++function_clock;
		f->lent++;
		while (f->making)
			pthread_cond_wait(&function_made, &kept_lock);
		pthread_mutex_unlock(&kept_lock);
		return f;
	}
	f = calloc(1, sizeof(*f));
	if (f != NULL) {
		*f = (struct kept_function){ .name = { name[0], name[1] }, .used = ++function_clock, .lent = 1, .making = true };
		old = enlist(f);
	}
	v3dc_find_function *const find = find_function;
	v3dc_keep_function *const keep = keep_function;
	pthread_mutex_unlock(&kept_lock);
	if (old != NULL)
		free_function(old);
	if (f == NULL)
		return NULL;
	if (find != NULL || keep != NULL) { /* the name for the next run */
		digest_same(lasting, bitcode, bytes);
		for (uint32_t k = 0; linked != NULL && k < linked->count; k++) {
			if (linked->names != NULL && linked->names[k] != NULL)
				digest(lasting, linked->names[k], strlen(linked->names[k]) + 1);
			digest_same(lasting, linked->bitcode[k], linked->bytes[k]);
		}
		digest_rest(lasting, what, image_formats, packed, patch);
	}
	struct air_linked list;
	if (!found_function(find, lasting, &f->function)) {
		air_to_nir_linked(bitcode, bytes, &air_options, NULL, linked != NULL ? linked_of(linked, &list) : NULL, image_formats, thrown, packed,
				  patch, &f->function);
		if (f->function.nir != NULL && f->function.stage == MESA_SHADER_FRAGMENT)
			tidy(f->function.nir);
		if (f->function.nir != NULL) {
			write_function(keep, lasting, &f->function);
			/* What the reading threw away again is still the shader's memory: 33 MB of Core Animation's general one, and a copy has 14 */
			nir_shader *copy = nir_shader_clone(NULL, f->function.nir);
			ralloc_free(f->function.nir);
			f->function.nir = copy;
		}
	}
	if (f->function.nir != NULL) {
		NIR_PASS(_, f->function.nir, nir_shader_alu_pass, kinds_alone, nir_metadata_control_flow, NULL);
		known_prepare(f->function.nir);
	}
	pthread_mutex_lock(&kept_lock);
	f->making = false;
	if (f->function.nir == NULL) {
		forget(f);
	} else if (f->listed) {
		f->size = nir_shader_get_entrypoint(f->function.nir)->ssa_alloc;
		kept_values += f->size;
	}
	pthread_cond_broadcast(&function_made);
	pthread_mutex_unlock(&kept_lock);
	return f;
}

/* Mesa keeps the numbers of its list of inputs, four for each variable's "driver location", in eight bits with a sign: there is room for 32 variables. So of
 * more the values from the vertex function come first, and what shares a place there shares one here. */
static void
number_inputs(nir_shader *fragment)
{
	unsigned most = 0, count = 0;
	nir_foreach_shader_in_variable(variable, fragment)
		most = MAX2(most, variable->data.driver_location);
	if (most < 32)
		return;
	for (unsigned place = 0; place < 32; place++) {
		bool any = false;
		nir_foreach_shader_in_variable(variable, fragment) {
			if (variable->data.location == VARYING_SLOT_VAR0 + (int)place) {
				variable->data.driver_location = count;
				any = true;
			}
		}
		count += any;
	}
	nir_foreach_shader_in_variable(variable, fragment)
		if (variable->data.location < VARYING_SLOT_VAR0)
			variable->data.driver_location = count++;
	fragment->num_inputs = count;
}

/* The fragment function's inputs at the places where the vertex function puts them. False: one is not among what that hands on */
static bool
hand_over(nir_shader *fragment, const struct air_link *own, const struct air_link *vertex)
{
	nir_foreach_shader_in_variable(variable, fragment) {
		if (variable->data.location < VARYING_SLOT_VAR0)
			continue;
		const unsigned place = 4 * (variable->data.location - VARYING_SLOT_VAR0) + variable->data.location_frac;
		unsigned from = 0, to = 0;
		while (from < own->count && own->places[from] != place)
			from++;
		while (to < vertex->count && (from == own->count || strcmp(vertex->names[to], own->names[from]) != 0))
			to++;
		if (to == vertex->count)
			return false;
		variable->data.location = VARYING_SLOT_VAR0 + vertex->places[to] / 4;
		variable->data.location_frac = vertex->places[to] % 4;
	}
	return true;
}

/* What belongs to a primitive of a mesh reaches the pixels as it is: worked out between the corners, all of one number, it would lose digits */
static void
keep_flat(nir_shader *fragment, const struct air_link *vertex)
{
	nir_foreach_shader_in_variable(variable, fragment) {
		const unsigned place = 4 * (variable->data.location - VARYING_SLOT_VAR0) + variable->data.location_frac;
		for (unsigned k = 0; variable->data.location >= VARYING_SLOT_VAR0 && k < vertex->count; k++)
			if (vertex->places[k] == place && vertex->flat[k])
				variable->data.interpolation = INTERP_MODE_FLAT;
	}
}

static void
free_program(struct compiled *c)
{
	free(c->code);
	ralloc_free(c->data);
	free(c->tables);
	free(c->regions);
	free(c->holders);
}

/* Every one that kept_program_of() or compile() gave is given back so */
static void
drop(struct compiled *c)
{
	bool last = true;
	if (c->holders != NULL) {
		pthread_mutex_lock(&kept_lock);
		last = --*c->holders == 0;
		pthread_mutex_unlock(&kept_lock);
	}
	if (last)
		free_program(c);
	memset(c, 0, sizeof(*c));
}

/* A program kept before under that name: true. For whoever asks to drop() */
static bool
kept_program_of(const uint64_t name[2], struct compiled *program)
{
	bool found = false;
	pthread_mutex_lock(&kept_lock);
	for (unsigned k = 0; k < kept_count && !found; k++) {
		if (kept_programs[k].name[0] == name[0] && kept_programs[k].name[1] == name[1]) {
			*program = kept_programs[k].program;
			++*program->holders;
			kept_programs[k].asked = ++program_clock;
			found = true;
		}
	}
	pthread_mutex_unlock(&kept_lock);
	return found;
}

/* The table has it now too */
static void
keep_program(const uint64_t name[2], const struct compiled *program)
{
	const size_t bytes = program_bytes(program);
	if (bytes > KEPT_BYTES)
		return;
	pthread_mutex_lock(&kept_lock);
	while (kept_count == KEPT_PROGRAMS || kept_bytes + bytes > KEPT_BYTES) {
		unsigned oldest = 0;
		for (unsigned k = 1; k < kept_count; k++) {
			if (kept_programs[k].asked < kept_programs[oldest].asked)
				oldest = k;
		}
		struct compiled *gone = &kept_programs[oldest].program;
		kept_bytes -= program_bytes(gone);
		if (--*gone->holders == 0)
			free_program(gone);
		kept_programs[oldest] = kept_programs[--kept_count];
	}
	kept_programs[kept_count++] = (struct kept_program){ .name = { name[0], name[1] }, .program = *program, .asked = ++program_clock };
	kept_bytes += bytes;
	++*program->holders;
	pthread_mutex_unlock(&kept_lock);
}

/* A name for the program that this function and this key give. False: no memory */
static bool
name_of_nir(const nir_shader *nir, const void *key, size_t key_bytes, uint32_t gpu_patch, uint64_t name[2])
{
	/* (the serialized form begins with the stage) */
	struct blob blob;
	blob_init(&blob);
	nir_serialize(&blob, nir, true);
	const bool whole = !blob.out_of_memory;
	name[0] = 0x3c6ef372fe94f82bull;
	name[1] = 0xa54ff53a5f1d36f1ull;
	digest(name, key, key_bytes);
	digest(name, &gpu_patch, sizeof(gpu_patch));
	if (whole)
		digest(name, blob.data, blob.size);
	blob_finish(&blob);
	return whole;
}

static bool spare_roundings(nir_shader *s, uint32_t wide);

static void
print_program(const struct compiled *c, const char *name, const char *what, const struct v3dc_options *options)
{
	printf("%s, for %s: %u instructions, %u threads, %u uniforms\n", name, what, c->bytes / 8, c->data->threads, c->data->uniforms.count);
	struct v3d_device_info device = air_device;
	device.rev = options->gpu_patch;
	for (uint32_t i = 0; i < c->bytes / 8; i++)
		printf("    %s\n", v3d_qpu_disasm(&device, c->code[i]));
}

/* Whether a vector of words in memory may begin at any word: only on those that are known to do it (tools/vectors.m), 7.1.10 and 7.1.7. Mesa's comment says that vectors go on at the start
 * of their 16 bytes. */
static bool
goes_on(uint32_t gpu_patch, uint32_t all, uint32_t which)
{
	return (all & which) != 0 && (gpu_patch == 10 || gpu_patch == 7 || (all & V3DC_ON_ANY_CHIP) != 0);
}

/* How a program was made of its function, as far as the arithmetic can go by it: the strategy of Mesa's that it took, and with what limits for loops whose rounds go together. (The bit
 * above that: of the function's two ways the tidied one.) Never 0 */
enum { WAY_TIDIED = 1 << 16, WAY_KNOWN = 1 << 17,
       WAY_ROUNDED = 1 << 18 /* and constants in it have been rounded to half floats beforehand, by the processor (nir_shader.halves_rounded) */,
       WAY_TO_THE_END = 1 << 19 /* it could end where no pixel is left, but is longer for the others then (nir_shader.ends_as_written) */,
       WAY_ENDS_EARLY = 1 << 20 /* it does */ };
static uint32_t
way_of(uint32_t strategy, uint32_t not_whole, uint32_t most_in_group)
{
	return WAY_KNOWN | strategy | not_whole << 4 | most_in_group << 8;
}

/* What a program is likely to take, to be compared with another one of the same kernel: with two threads there is less to do while one of them waits */
static float
likely_time(const struct v3d_prog_data *data)
{
	return data->clocks * (data->threads == 4 ? 1.0f : 1.1f);
}

/* ---- what is given up ----
 *
 * Anybody may ask for a pipeline of any size, a web page too, and some steps take memory and time by the square of what they are given. What would take more than a small machine has is refused.
 * macOS's own largest function takes a fiftieth of that, and its longest one a minute on a Raspberry Pi 5. */
enum { MOST_SECONDS = 240 };
#define MOST_MEMORY (1024ull << 20)

static _Thread_local void (*their_breath)(void);
static _Thread_local uint64_t ends_at; /* by spent(); 0: never */

/* What this thread has had of a processor, in nanoseconds: what it waits for is not its own */
static uint64_t
spent(void)
{
	struct timespec t;
	return clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t) == 0 ? (uint64_t)t.tv_sec * 1000000000 + (uint64_t)t.tv_nsec : 0;
}

static void
breathes(void)
{
	if (ends_at != 0 && !v3d_gives_up && spent() > ends_at)
		v3d_gives_up = true;
	if (their_breath != NULL)
		their_breath();
}

static void
begins(void)
{
	static _Atomic uint64_t most; /* V3DC_MOST_MS, for tests */
	if (most == 0)
		most = getenv("V3DC_MOST_MS") != NULL ? MAX2(strtoull(getenv("V3DC_MOST_MS"), NULL, 0), 1) * 1000000 : MOST_SECONDS * 1000000000ull;
	v3d_gives_up = false;
	ends_at = spent() + most;
	nir_breath = breathes;
}

/* Mesa keeps sets of all values for each block: what goes in, and what goes out */
static bool
is_too_large(nir_shader *s)
{
	uint64_t blocks = 0, values = 0;
	nir_foreach_function_impl(impl, s) {
		values += impl->ssa_alloc;
		nir_foreach_block(block, impl)
			blocks++;
	}
	return 2 * blocks * values / 8 > MOST_MEMORY;
}

/* True: `c` is the caller's to drop(), and may be kept. False: to drop() as well */
static bool
compile(const struct v3d_compiler *compiler, struct v3d_key *key, nir_shader *s, const struct v3dc_options *options, const char *what,
	struct compiled *c, char *error)
{
	nir_shader_gather_info(s, nir_shader_get_entrypoint(s));
	begins();
	/* Mesa lets the depth test refuse pixels before a function without images and buffers of its own. Ours writes textures and
	 * buffers by their addresses, which are counted nowhere: such a function has to run for hidden pixels too, unless it says that
	 * the tests come first. */
	if (s->info.writes_memory)
		s->info.num_ssbos = MAX2(s->info.num_ssbos, 1);
	one_value_webs(s);
	if (options->print && getenv("V3DC_WEBS") != NULL)
		nir_print_shader(s, stdout);
	NIR_PASS(_, s, spare_roundings, key->sampler_is_32b);
	s->first_order = (options->allowed & V3DC_FIRST_ORDER) != 0;
	s->ifs_as_written = (options->allowed & V3DC_IFS_AS_WRITTEN) != 0;
	s->ends_as_written = (options->allowed & V3DC_ENDS_AS_WRITTEN) != 0;
	s->lanes_vote = s->info.stage == MESA_SHADER_COMPUTE;
	s->buffer_streams = s->info.stage == MESA_SHADER_COMPUTE && (options->allowed & V3DC_STREAMS) != 0;
	/* A kernel runs for longer than a drawing program and is compiled more seldom, and one for known arguments is compiled beside, when it has run for long already */
	const bool late = s->when_settled != NULL && s->when_settled != moving_settled; /* one for known numbers: as seldom, and beside. (Without them it has to be the program that there is) */
	s->schedules = (options->allowed & V3DC_FIRST_SCHEDULE) != 0 ? 1 : s->info.stage != MESA_SHADER_COMPUTE && !(late && options->known_count != 0) ? 8 : options->known_count != 0 ? 64 : 32;
	s->reads_on = goes_on(options->gpu_patch, options->allowed, V3DC_READS_ON);
	s->writes_on = goes_on(options->gpu_patch, options->allowed, V3DC_WRITES_ON);
	if (late) {
		s->settled_by = (options->fragment_way & 15) + 1;
		s->settled_alone = options->known_count == 0;
		s->not_whole = options->fragment_way >> 4 & 15;
		s->most_in_group = options->fragment_way >> 8 & 15;
	}
	const bool as_written = s->ends_as_written, alone = late && options->known_count == 0;
	if (alone && (options->fragment_way & WAY_TO_THE_END) != 0)
		s->ends_as_written = true;
	v3d_gives_up |= is_too_large(s);
	c->code = v3d_gives_up ? NULL : v3d_compile(compiler, key, &c->data, s, message, options->print ? (void *)options : NULL, 0, 0, &c->bytes);
	uint32_t not_whole_in = s->not_whole, most_in = s->most_in_group;
	bool rounded = s->halves_rounded, to_the_end = s->ends_as_written && !as_written, ends_early = s->ended_early;
	/* One that ends where no pixel is left has a branch more for all others, across which nothing is put in order: it stays only if it costs them little, a twentieth at most, and if it needed no
	 * other strategy, which may leave loops as they are. In the place of a program that does so (WAY_ENDS_EARLY) it may cost an eighth: what is shorter all the same is not to go on where that one ends */
	const uint32_t share = late && (options->fragment_way & WAY_ENDS_EARLY) != 0 ? 8 : 20;
	if (c->code != NULL && c->data != NULL && ends_early && !alone) {
		struct v3d_prog_data *data = NULL;
		uint32_t bytes = 0;
		s->ends_as_written = true;
		uint64_t *code = v3d_compile(compiler, key, &data, s, message, options->print ? (void *)options : NULL, 0, 0, &bytes);
		const bool better = code != NULL && data != NULL && bytes != 0
			&& (data->threads != c->data->threads ? data->threads > c->data->threads : data->spill_size != c->data->spill_size ? data->spill_size < c->data->spill_size
			    : data->compile_strategy_idx != c->data->compile_strategy_idx || bytes + bytes / share < c->bytes);
		if (better) {
			SWAP(c->code, code);
			SWAP(c->data, data);
			c->bytes = bytes;
			rounded = s->halves_rounded;
			to_the_end = true;
		}
		s->ends_as_written = better;
		ends_early = !better;
		free(code);
		ralloc_free(data);
	}
	/* Rounds of a loop in groups take registers. Where that keeps values in memory, the program is made with two rounds at once as well, and where it does so still or costs
	 * threads, with single ones, and the best one stays. */
	bool given_up = s->groups_given_up && !late;
	/* The same where a loop whose count is known took too many registers written out in whole: four rounds at once, or two. Its words of memory come together as vectors then, and
	 * without that one by one. */
	for (uint8_t most = 4; most != 0 && c->code != NULL && c->data != NULL && s->whole_given_up && !late; most = most == 4 ? 2 : 0) {
		struct v3d_prog_data *data = NULL;
		uint32_t bytes = 0;
		const unsigned in_groups = s->rounds_in_groups;
		const uint8_t not_whole = s->not_whole;
		s->not_whole = most;
		s->most_in_group = most;
		s->rounds_in_groups = 0;
		uint64_t *code = v3d_compile(compiler, key, &data, s, message, options->print ? (void *)options : NULL, 0, 0, &bytes);
		const bool grouped = s->rounds_in_groups != 0;
		s->not_whole = not_whole;
		s->most_in_group = 0;
		s->rounds_in_groups = in_groups;
		s->whole_given_up = true;
		const bool better = code != NULL && data != NULL && bytes != 0 && grouped && likely_time(data) < likely_time(c->data);
		if (better) {
			given_up = false;
			s->whole_given_up = data->spill_size != 0;
			SWAP(c->code, code);
			SWAP(c->data, data);
			c->bytes = bytes;
			not_whole_in = most_in = most;
			rounded = s->halves_rounded;
		}
		free(code);
		ralloc_free(data);
	}
	for (uint8_t most = 2; most != 0 && c->code != NULL && c->data != NULL && !late && (s->rounds_in_groups != 0 || given_up); most--) {
		if (most == 2 ? c->data->spill_size == 0 && !given_up : given_up || (c->data->threads == 4 && c->data->spill_size == 0))
			continue;
		struct v3d_prog_data *data = NULL;
		uint32_t bytes = 0;
		const unsigned in_groups = s->rounds_in_groups;
		s->most_in_group = most;
		s->rounds_in_groups = 0;
		uint64_t *code = v3d_compile(compiler, key, &data, s, message, options->print ? (void *)options : NULL, 0, 0, &bytes);
		s->most_in_group = 0;
		const bool in_twos = given_up && s->rounds_in_groups != 0; /* and that is worth as much as less memory */
		s->rounds_in_groups = in_groups;
		const bool better = code != NULL && data != NULL && bytes != 0
			&& (s->info.stage == MESA_SHADER_COMPUTE ? likely_time(data) < likely_time(c->data) : data->threads != c->data->threads ? data->threads > c->data->threads
				: data->spill_size < c->data->spill_size || (in_twos && data->spill_size == c->data->spill_size));
		if (better) {
			given_up &= !in_twos;
			SWAP(c->code, code);
			SWAP(c->data, data);
			c->bytes = bytes;
			not_whole_in = s->not_whole;
			most_in = most;
			rounded = s->halves_rounded;
		}
		free(code);
		ralloc_free(data);
	}
	if (v3d_gives_up && (c->code == NULL || c->bytes == 0 || c->data == NULL)) {
		snprintf(error, 256, "%s, the program for %s, is too large: it would take more than %s", s->info.name, what, ends_at != 0 && spent() > ends_at ? "four minutes to compile" : "a gigabyte to compile");
		return false;
	}
	if (c->code == NULL || c->bytes == 0 || c->data == NULL) {
		snprintf(error, 256, "Mesa does not compile %s, the program for %s", s->info.name, what);
		return false;
	}
	c->holders = malloc(sizeof(*c->holders));
	if (c->holders == NULL) {
		snprintf(error, 256, "no memory for the program for %s", what);
		return false;
	}
	*c->holders = 1;
	c->way = way_of(c->data->compile_strategy_idx, not_whole_in, most_in) | (rounded ? WAY_ROUNDED : 0) | (to_the_end ? WAY_TO_THE_END : ends_early ? WAY_ENDS_EARLY : 0);
	bool tables = false;
	for (uint32_t i = 0; i < c->data->uniforms.count; i++) {
		switch (c->data->uniforms.contents[i]) {
		case QUNIFORM_CONSTANT: case QUNIFORM_VIEWPORT_X_SCALE: case QUNIFORM_VIEWPORT_Y_SCALE: case QUNIFORM_VIEWPORT_Z_OFFSET:
		case QUNIFORM_VIEWPORT_Z_SCALE: case QUNIFORM_SPILL_OFFSET: case QUNIFORM_SPILL_SIZE_PER_THREAD:
		case QUNIFORM_TEXTURE_WIDTH: case QUNIFORM_TEXTURE_HEIGHT: case QUNIFORM_TEXTURE_DEPTH: case QUNIFORM_TEXTURE_ARRAY_SIZE:
		case QUNIFORM_TEXTURE_LEVELS: case QUNIFORM_TEXTURE_SAMPLES:
		case QUNIFORM_NUM_WORK_GROUPS: case QUNIFORM_WORK_GROUP_SIZE: case QUNIFORM_SHARED_OFFSET: case QUNIFORM_SHARED_SIZE:
		case QUNIFORM_GET_SSBO_SIZE: case QUNIFORM_WORK_GROUP_BASE: case QUNIFORM_UNIFORM:
		case QUNIFORM_IMAGE_TMU_CONFIG_P0: case QUNIFORM_IMAGE_WIDTH: case QUNIFORM_IMAGE_HEIGHT: case QUNIFORM_IMAGE_DEPTH:
		case QUNIFORM_IMAGE_ARRAY_SIZE:
		case QUNIFORM_BLEND_CONSTANT_R: case QUNIFORM_BLEND_CONSTANT_G: case QUNIFORM_BLEND_CONSTANT_B: case QUNIFORM_BLEND_CONSTANT_A:
			break;
		case QUNIFORM_SSBO_OFFSET:
			tables |= c->data->uniforms.data[i] == AIR_TABLES;
			break;
		case QUNIFORM_TMU_CONFIG_P0:
			if (v3d_unit_data_get_unit(c->data->uniforms.data[i]) < AIR_TEXTURES)
				break;
			FALLTHROUGH;
		case QUNIFORM_TMU_CONFIG_P1:
			if (c->data->uniforms.contents[i] == QUNIFORM_TMU_CONFIG_P1
			    && v3d_unit_data_get_unit(c->data->uniforms.data[i]) < AIR_TEXEL + AIR_NEAREST)
				break;
			snprintf(error, 256, "%s, the program for %s, names a texture or a sampler at a place that is not there", s->info.name, what);
			return false;
		case QUNIFORM_UBO_ADDR:
			/* Mesa's driver has its own buffer before the program's: ours start at 1 */
			tables |= v3d_unit_data_get_unit(c->data->uniforms.data[i]) == AIR_TABLES + 1;
			if (v3d_unit_data_get_unit(c->data->uniforms.data[i]) >= 1)
				break;
			FALLTHROUGH;
		default:
			snprintf(error, 256, "%s, the program for %s, wants a uniform of Mesa's kind %u", s->info.name, what,
				 (unsigned)c->data->uniforms.contents[i]);
			return false;
		}
	}
	if (tables) {
		/* (they may all have become numbers, in this program or in the other one of a vertex function) */
		c->table_bytes = (s->constant_data_size + 7) / 8 * 8;
		c->tables = calloc(1, MAX2(c->table_bytes, 8));
		if (c->tables == NULL) {
			snprintf(error, 256, "no memory for the tables of the program for %s", what);
			return false;
		}
		memcpy(c->tables, s->constant_data, s->constant_data_size);
	}
	if (options->print)
		print_program(c, s->info.name, what, options);
	return true;
}

/* How many instructions a program runs at least: on its shortest way from the start to the end, each loop once. 0: no memory */
static uint32_t
shortest_way(const struct compiled *c)
{
	enum { SLOTS = 3 };             /* the instructions behind a branch that run in any case */
	const uint32_t count = c->bytes / 8;
	uint32_t *left = malloc((count + SLOTS + 1) * sizeof(*left));   /* from each instruction to the end */
	if (left == NULL)
		return 0;
	for (uint32_t i = 0; i < count; i++)
		left[i] = UINT32_MAX / 2;
	memset(left + count, 0, (SLOTS + 1) * sizeof(*left));
	for (bool more = true; more;) {
		more = false;
		for (uint32_t i = count; i-- > 0;) {
			struct v3d_qpu_instr instr;
			uint32_t least = left[i + 1] + 1;
			if (v3d_qpu_instr_unpack(&air_device, c->code[i], &instr) && instr.type == V3D_QPU_INSTR_TYPE_BRANCH) {
				const int64_t to = (int64_t)i + 1 + SLOTS + (int32_t)instr.branch.offset / 8;
				least = instr.branch.cond == V3D_QPU_BRANCH_COND_ALWAYS ? UINT32_MAX / 2 : left[i + 1 + SLOTS] + 1 + SLOTS;
				if (to >= 0 && to < count)
					least = MIN2(least, left[to] + 1 + SLOTS);
			}
			if (least < left[i]) {
				left[i] = least;
				more = true;
			}
		}
	}
	const uint32_t whole = left[0];
	free(left);
	return whole;
}

/* Whether a program is to be taken in the place of another of the same function: with as many threads, nothing more put aside, and shorter by more than a few
 * instructions, which are not worth it. The other may jump over what this one always runs: its shortest way may be shorter by an eighth of what is won. But if that is the way of pixels that are all given
 * up it counts for nothing: the others would pay for it, and nobody knows how many these are. */
static bool
is_better(const struct compiled *c, const struct compiled *than)
{
	const uint32_t count = c->bytes / 8, before = than->bytes / 8;
	if (count > before - before / 32 || count >= before || c->data->threads < than->data->threads || c->data->spill_size > than->data->spill_size)
		return false;
	const uint32_t least = shortest_way(c);
	return least != 0 && ((than->way & WAY_ENDS_EARLY) != 0 || least <= shortest_way(than) + (before - count) / 8);
}

static struct v3dc_uniform
known_uniform(int word)
{
	return (struct v3dc_uniform){ .kind = V3DC_KNOWN_WORD, .buffer = word >= 32 * V3DC_USED_WORDS, .value = (uint32_t)word % (32 * V3DC_USED_WORDS) };
}

/* Where a program's tables begin, from its start: after a few words that the QPU reads ahead of the last instruction, which are not to be numbers of
 * the user's */
static uint32_t
tables_start(const struct compiled *c)
{
	return (c->bytes + 64 + 15) / 16 * 16;
}

/* The bytes of a program with its tables, if it has any */
static uint32_t
code_bytes(const struct compiled *c)
{
	return c->tables != NULL ? tables_start(c) + c->table_bytes : c->bytes;
}

/* How much of the one piece a program takes, and the program copied there */
static size_t
program_bytes(const struct compiled *c)
{
	return (size_t)code_bytes(c) + 8 + c->data->uniforms.count * sizeof(struct v3dc_uniform);
}

static uint8_t *
copy_program(uint8_t *at, const struct compiled *c, uint32_t optional, uint32_t aside, struct v3dc_program *program)
{
	uint64_t *code = (uint64_t *)at;
	memcpy(code, c->code, c->bytes);
	if (c->tables != NULL)
		memcpy(at + tables_start(c), c->tables, c->table_bytes);
	at += code_bytes(c) + 8;                /* and a word of zeros after it */
	struct v3dc_uniform *uniforms = (struct v3dc_uniform *)at;
	for (uint32_t i = 0; i < c->data->uniforms.count; i++) {
		const uint32_t value = c->data->uniforms.data[i];
		switch (c->data->uniforms.contents[i]) {
		case QUNIFORM_BLEND_CONSTANT_R: case QUNIFORM_BLEND_CONSTANT_G: case QUNIFORM_BLEND_CONSTANT_B: case QUNIFORM_BLEND_CONSTANT_A:
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_BLEND_COLOUR,
				.buffer = (uint8_t)(c->data->uniforms.contents[i] - QUNIFORM_BLEND_CONSTANT_R) };
			break;
		case QUNIFORM_VIEWPORT_X_SCALE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_VIEWPORT_X_SCALE }; break;
		case QUNIFORM_VIEWPORT_Y_SCALE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_VIEWPORT_Y_SCALE }; break;
		case QUNIFORM_VIEWPORT_Z_OFFSET: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_VIEWPORT_Z_OFFSET }; break;
		case QUNIFORM_VIEWPORT_Z_SCALE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_VIEWPORT_Z_SCALE }; break;
		case QUNIFORM_UBO_ADDR:
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_BUFFER_ADDRESS, .buffer = (uint8_t)(v3d_unit_data_get_unit(value) - 1),
							     .value = v3d_unit_data_get_offset(value) };
			break;
		case QUNIFORM_TMU_CONFIG_P0:
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_TEXTURE, .buffer = (uint8_t)v3d_unit_data_get_unit(value),
							     .value = v3d_unit_data_get_offset(value) };
			break;
		case QUNIFORM_TMU_CONFIG_P1:
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_SAMPLER, .buffer = (uint8_t)v3d_unit_data_get_unit(value),
							     .value = v3d_unit_data_get_offset(value) };
			break;
		case QUNIFORM_TEXTURE_WIDTH: case QUNIFORM_TEXTURE_HEIGHT: case QUNIFORM_TEXTURE_DEPTH: case QUNIFORM_TEXTURE_ARRAY_SIZE:
		case QUNIFORM_TEXTURE_LEVELS: case QUNIFORM_TEXTURE_SAMPLES: {
			static const uint8_t kinds[] = { [QUNIFORM_TEXTURE_WIDTH] = V3DC_TEXTURE_WIDTH, [QUNIFORM_TEXTURE_HEIGHT] = V3DC_TEXTURE_HEIGHT,
				[QUNIFORM_TEXTURE_DEPTH] = V3DC_TEXTURE_DEPTH, [QUNIFORM_TEXTURE_ARRAY_SIZE] = V3DC_TEXTURE_LAYERS,
				[QUNIFORM_TEXTURE_LEVELS] = V3DC_TEXTURE_LEVELS, [QUNIFORM_TEXTURE_SAMPLES] = V3DC_TEXTURE_SAMPLES };
			uniforms[i] = (struct v3dc_uniform){ .kind = kinds[c->data->uniforms.contents[i]], .buffer = (uint8_t)value };
			break;
		}
		case QUNIFORM_NUM_WORK_GROUPS: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_GROUPS, .buffer = (uint8_t)value }; break;
		case QUNIFORM_IMAGE_TMU_CONFIG_P0:
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_IMAGE, .buffer = (uint8_t)v3d_unit_data_get_unit(value),
							     .value = v3d_unit_data_get_offset(value) };
			break;
		case QUNIFORM_IMAGE_WIDTH: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_TEXTURE_WIDTH, .buffer = (uint8_t)value }; break;
		case QUNIFORM_IMAGE_HEIGHT: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_TEXTURE_HEIGHT, .buffer = (uint8_t)value }; break;
		case QUNIFORM_IMAGE_DEPTH: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_TEXTURE_DEPTH, .buffer = (uint8_t)value }; break;
		case QUNIFORM_IMAGE_ARRAY_SIZE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_TEXTURE_LAYERS, .buffer = (uint8_t)value }; break;
		case QUNIFORM_WORK_GROUP_BASE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_GROUP_FIRST, .buffer = (uint8_t)value }; break;
		case QUNIFORM_UNIFORM:
			uniforms[i] = value >= ARGUMENTS_WORD ? (struct v3dc_uniform){ .kind = V3DC_CONSTANT, .value = c->held->words[value - ARGUMENTS_WORD] }
				: moving_of(false, value) >= 0 ? known_uniform(moving_of(false, value))
				: value >= AIR_HANDED_WORD ? (struct v3dc_uniform){ .kind = V3DC_HANDED_STEP, .buffer = (uint8_t)((value - AIR_HANDED_WORD) / 4 % 32),
											  .value = (value - AIR_HANDED_WORD) % 4 | (value - AIR_HANDED_WORD) / 128 << 8 }
				: value == AIR_NOWHERE_WORD ? (struct v3dc_uniform){ .kind = V3DC_NOWHERE }
				: value >= AIR_ROWS_WORD ? (struct v3dc_uniform){ .kind = (uint8_t[]){ V3DC_ROWS_ADDRESS, V3DC_ROWS_BYTES, V3DC_TEXTURE_WIDTH, V3DC_TEXTURE_HEIGHT }[value % 4],
											.buffer = (uint8_t)((value - AIR_ROWS_WORD) / 4) }
				: value >= AIR_STEP_WORD ? (struct v3dc_uniform){ .kind = V3DC_TEXTURE_STEP, .buffer = (uint8_t)((value - AIR_STEP_WORD) / 3), .value = (value - AIR_STEP_WORD) % 3 }
				: value >= AIR_LEVEL_WORD ? (struct v3dc_uniform){ .kind = V3DC_SAMPLER_LEVEL, .buffer = (uint8_t)((value - AIR_LEVEL_WORD) / 3),
											 .value = (value - AIR_LEVEL_WORD) % 3 }
				: value == AIR_PATCH_INDICES_WORD ? (struct v3dc_uniform){ .kind = V3DC_PATCH_INDICES }
				: value >= AIR_MESH_WORD && value < AIR_MESH_WORD + 4 ? (struct v3dc_uniform){ .kind = V3DC_MESH_ADDRESS, .buffer = (uint8_t)(value - AIR_MESH_WORD) }
				: value == AIR_TABLE_WORD ? (struct v3dc_uniform){ .kind = V3DC_TEXTURE_TABLE }
				: (struct v3dc_uniform){ .kind = V3DC_PARAMETER, .value = value };
			break;
		case QUNIFORM_WORK_GROUP_SIZE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_GROUP_SIZE, .buffer = (uint8_t)value }; break;
		case QUNIFORM_SHARED_OFFSET: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_SHARED_ADDRESS }; break;
		case QUNIFORM_SHARED_SIZE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_SHARED_BYTES }; break;
		case QUNIFORM_SSBO_OFFSET: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_STORAGE_ADDRESS, .buffer = (uint8_t)value }; break;
		case QUNIFORM_GET_SSBO_SIZE: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_STORAGE_BYTES, .buffer = (uint8_t)value }; break;
		case QUNIFORM_SPILL_OFFSET: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_SPILL_ADDRESS }; break;
		case QUNIFORM_SPILL_SIZE_PER_THREAD: uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_CONSTANT, .value = aside }; break;
		default:
			uniforms[i] = c->moves && c->data->uniforms.contents[i] == QUNIFORM_CONSTANT && moving_of(true, value) >= 0 ? known_uniform(moving_of(true, value))
				: (struct v3dc_uniform){ .kind = V3DC_CONSTANT, .value = value };
			break;
		}
		if ((uniforms[i].kind == V3DC_BUFFER_ADDRESS || uniforms[i].kind == V3DC_STORAGE_ADDRESS) && uniforms[i].buffer < 32
		    && (optional & 1u << uniforms[i].buffer) != 0)
			uniforms[i].kind = V3DC_OPTIONAL_ADDRESS;
		if ((uniforms[i].kind == V3DC_BUFFER_ADDRESS || uniforms[i].kind == V3DC_STORAGE_ADDRESS) && uniforms[i].buffer == AIR_TABLES)
			uniforms[i] = (struct v3dc_uniform){ .kind = V3DC_PROGRAM_ADDRESS,
							     .value = tables_start(c) + (uniforms[i].kind == V3DC_BUFFER_ADDRESS ? uniforms[i].value : 0) };
	}
	*program = (struct v3dc_program){ .code = code, .instructions = code_bytes(c) / 8,
					  .table_words = (code_bytes(c) - c->bytes) / 8, .uniforms = uniforms,
					  .uniform_count = c->data->uniforms.count, .four_threads = c->data->threads == 4,
					  .single_segment = c->data->single_seg, .spill_bytes = c->data->spill_size != 0 ? aside : 0 };
	return at + c->data->uniforms.count * sizeof(struct v3dc_uniform);
}

static void
textures_of(struct v3dc_textures *out, const struct air_function *function, const struct v3dc_mixing *mixing)
{
	STATIC_ASSERT(V3DC_SAMPLERS == AIR_SAMPLERS && V3DC_OWN_SAMPLERS == AIR_OWN_SAMPLERS && V3DC_NEAREST == AIR_NEAREST && V3DC_TEXEL == AIR_TEXEL);
	*out = (struct v3dc_textures){ .textures = function->textures, .textures_3d = function->textures_3d,
				       .textures_buffer = function->textures_buffer & function->textures,
				       .textures_ms = function->textures_ms & function->textures,
				       .compared = function->compared,
				       .samplers = function->samplers & ((1u << AIR_SAMPLERS) - 1),
				       .own_sampler_count = function->own_sampler_count };
	memcpy(out->own_samplers, function->own_samplers, sizeof(out->own_samplers));
	memcpy(out->own_biases, function->own_biases, sizeof(out->own_biases));
	memcpy(out->units, function->units, sizeof(out->units));
	memcpy(out->met, function->met, sizeof(out->met));
	/* (the unit's own textures are in there for another way than the usual, which `must` says, or only for their places) */
	out->mixed = mixing->must != 0 ? mixing->textures : mixing->textures & ~mixing->unit;
	STATIC_ASSERT(AIR_LEVEL_WORD + 3 * AIR_SAMPLERS <= AIR_STEP_WORD && AIR_STEP_WORD + 3 * AIR_TEXTURES <= AIR_ROWS_WORD);
	out->table_first = function->table_first;
	out->table_count = function->table_count;
	memcpy(out->formats, function->formats, sizeof(out->formats));
	STATIC_ASSERT(sizeof(out->texture_places) == sizeof(function->texture_places) && sizeof(out->sampler_places) == sizeof(function->sampler_places)
		      && offsetof(struct v3dc_place, level) == offsetof(struct air_place, level) && offsetof(struct v3dc_place, offset) == offsetof(struct air_place, offset));
	memcpy(out->texture_places, function->texture_places, sizeof(out->texture_places));
	memcpy(out->sampler_places, function->sampler_places, sizeof(out->sampler_places));
	for (uint32_t i = 0; i < 32; i++) {
		const struct v3dc_place *place = &out->texture_places[i];
		if ((out->textures >> i & 1) && (place->buffer != 0xff || place->index != i || place->level != 0))
			out->elsewhere = true;
		place = i < V3DC_SAMPLERS ? &out->sampler_places[i] : NULL;
		if (place != NULL && (out->samplers >> i & 1) && (place->buffer != 0xff || place->index != i))
			out->elsewhere = true;
	}
}

static void
stage_of(struct v3dc_stage *stage, const struct v3d_vs_prog_data *data, const struct vpm_config *vpm)
{
	*stage = (struct v3dc_stage){ .vpm_input_size = data->vpm_input_size, .vpm_output_size = data->vpm_output_size, .input_segments = vpm->As,
				      .output_segments = vpm->Ve, .cache_batches = vpm->Vc, .reads_vertex_id = data->uses_vid,
				      .reads_instance_id = data->uses_iid, .reads_base_instance = data->uses_biid };
}

/* ---- buffers that are not set ---- */

struct unset_buffers {
	uint32_t unset;                 /* these are nothing: see v3dc_mixing.unset */
	uint32_t far;                   /* found: may be reached beyond V3DC_ZERO_BYTES */
	struct hash_table *bounds;      /* nir_unsigned_upper_bound()'s own */
};

/* The bit of the buffer that an instruction reads or writes, by its number, and where in it. 0: it is none, or is an address */
static uint32_t
buffer_reached(nir_intrinsic_instr *i, nir_scalar *at, unsigned *bytes)
{
	unsigned buffer = 0, value = 0;
	switch (i->intrinsic) {
	case nir_intrinsic_load_ubo: case nir_intrinsic_load_ssbo:
		*bytes = i->def.num_components * i->def.bit_size / 8;
		break;
	case nir_intrinsic_ssbo_atomic: case nir_intrinsic_ssbo_atomic_swap:
		*bytes = i->def.bit_size / 8;
		break;
	case nir_intrinsic_store_ssbo:
		buffer = 1;
		*bytes = i->src[value].ssa->num_components * i->src[value].ssa->bit_size / 8;
		break;
	default:
		return 0;
	}
	if (!nir_src_is_const(i->src[buffer]) || nir_src_as_uint(i->src[buffer]) >= 31)
		return 0;
	*at = nir_get_scalar(i->src[buffer + 1].ssa, 0);
	return 1u << nir_src_as_uint(i->src[buffer]);
}

static bool
reach_far(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	struct unset_buffers *u = data;
	nir_scalar at;
	unsigned bytes;
	const uint32_t bit = buffer_reached(i, &at, &bytes);
	if (bit != 0 && !(u->far & bit) && (uint64_t)nir_unsigned_upper_bound(b->shader, u->bounds, at) + bytes > V3DC_ZERO_BYTES)
		u->far |= bit;
	return false;
}

/* The buffers that a function may reach beyond the zeros that stand for one that is not set. `kept`: see unset_reached() */
static uint32_t
far_buffers(nir_shader *nir, uint32_t *kept)
{
	const uint32_t by_address = unset_reached(nir, kept);
	struct unset_buffers u = { .far = by_address, .bounds = _mesa_pointer_hash_table_create(NULL) };
	if (u.bounds == NULL)
		return ~0u >> 1;        /* perhaps all */
	nir_shader_intrinsics_pass(nir, reach_far, nir_metadata_all, &u);
	_mesa_hash_table_destroy(u.bounds, NULL);
	return u.far;
}

static bool
put_in_nothing(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	const struct unset_buffers *u = data;
	nir_scalar at;
	unsigned bytes;
	if ((buffer_reached(i, &at, &bytes) & u->unset) == 0)
		return false;
	b->cursor = nir_before_instr(&i->instr);
	if (i->intrinsic == nir_intrinsic_store_ssbo)
		nir_instr_remove(&i->instr);
	else
		nir_def_replace(&i->def, nir_imm_zero(b, i->def.num_components, i->def.bit_size));
	return true;
}

/* What is read of the buffers `unset` is 0, and what is written there goes nowhere: by the buffer's number here, and by addresses in
 * unset.c. (An address that the function takes out of memory, where it has put it itself, is not followed: it keeps the V3DC_ZERO_BYTES.) */
static void
nothing_in(nir_shader *nir, uint32_t unset)
{
	struct unset_buffers u = { .unset = unset };
	if (unset != 0) {
		NIR_PASS(_, nir, nir_shader_intrinsics_pass, put_in_nothing, nir_metadata_control_flow, &u);
		unset_addresses(nir, unset);
		nir_validate_shader(nir, "after unset_addresses");
	}
}

struct known_halves { uint32_t of[2][V3DC_USED_WORDS]; }; /* v3dc_pipeline.fragment_lower and .fragment_upper */

struct known_buffers {
	const struct v3dc_options *options;
	bool fragment;
	unsigned depth;                 /* what is read under more undecided branches than this waits */
	unsigned least;                 /* of what waits, the fewest branches that any is under */
	struct v3dc_used used;
	struct known_halves *halves;    /* or NULL: nobody asks */
	struct v3dc_used moved;         /* v3dc_pipeline.fragment_moves */
};

/* Which halves of a word its users take, 1 the lower one and 2 the upper one: in doubt both */
static unsigned
halves_taken(nir_scalar word, unsigned most)
{
	unsigned taken = 0;
	nir_foreach_use_including_if(use, word.def) {
		if (nir_src_is_if(use) || nir_src_use_instr(use)->type != nir_instr_type_alu)
			return 3;
		nir_alu_instr *alu = nir_instr_as_alu(nir_src_use_instr(use));
		const unsigned k = (unsigned)(container_of(use, nir_alu_src, src) - alu->src);
		for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, k); c++) {
			if (alu->src[k].swizzle[c] != word.comp)
				continue;
			const bool known = nir_op_infos[alu->op].num_inputs == 2 && k == 0 && nir_src_is_const(alu->src[1].src);
			const uint64_t by = known ? nir_src_comp_as_uint(alu->src[1].src, alu->src[1].swizzle[c]) : 0;
			switch (alu->op) {
			case nir_op_u2u16: case nir_op_i2i16: case nir_op_unpack_32_2x16_split_x:
				taken |= 1;
				break;
			case nir_op_unpack_32_2x16_split_y:
				taken |= 2;
				break;
			case nir_op_ushr: case nir_op_ishr:
				taken |= known && (by & 31) >= 16 ? 2 : 3;
				break;
			case nir_op_extract_u16: case nir_op_extract_i16:
				taken |= !known ? 3 : by == 0 ? 1 : 2;
				break;
			case nir_op_iand:
				taken |= !known ? 3 : (by & 0xffff ? 1 : 0) | (by >> 16 & 0xffff ? 2 : 0);
				break;
			case nir_op_mov: case nir_op_vec2: case nir_op_vec3: case nir_op_vec4:
				taken |= most == 0 ? 3 : halves_taken(nir_get_scalar(&alu->def, nir_op_is_vec(alu->op) ? k : c), most - 1);
				break;
			default:
				return 3;
			}
		}
		if (taken == 3)
			break;
	}
	return taken;
}

static bool
put_in_known(nir_builder *b, nir_intrinsic_instr *load, void *data)
{
	struct known_buffers *k = data;
	if (load->intrinsic != nir_intrinsic_load_ubo || !nir_src_is_const(load->src[0]) || !nir_src_is_const(load->src[1])
	    || load->def.bit_size != 32)
		return false;
	const uint64_t buffer = nir_src_as_uint(load->src[0]), at = nir_src_as_uint(load->src[1]);
	uint64_t bit;
	const struct v3dc_known *known = known_piece(k->options, k->fragment, buffer, at, 4ull * load->def.num_components, &bit);
	if (known == NULL)
		return false;
	unsigned under = 0;
	for (const nir_cf_node *node = load->instr.block->cf_node.parent; node != NULL; node = node->parent)
		under += node->type == nir_cf_node_if;
	if (under > k->depth) {
		k->least = MIN2(k->least, under);
		return false;
	}
	/* (a number that nobody takes is nought whatever the buffer has, so that nothing depends on it) */
	nir_const_value numbers[NIR_MAX_VEC_COMPONENTS] = { 0 };
	const nir_component_mask_t taken = nir_def_components_read(&load->def);
	nir_component_mask_t moves = 0;
	for (unsigned c = 0; c < load->def.num_components; c++) {
		if (!(taken & 1u << c))
			continue;
		numbers[c].u32 = known_word(known, bit, at + 4 * c, &k->used);
		if (known_moves(k->options, k->fragment, known, bit, at + 4 * c)) {
			moves |= 1u << c;
			continue;
		}
		/* (likewise a half that nobody takes) */
		const uint64_t byte = at + 4 * c - known->offset, word = bit + byte / 4;
		const unsigned halves = byte % 4 != 0 || k->halves == NULL ? 3 : halves_taken(nir_get_scalar(&load->def, c), 4);
		numbers[c].u32 &= (halves & 1 ? 0xffffu : 0) | (halves & 2 ? 0xffff0000u : 0);
		for (unsigned h = 0; k->halves != NULL && h < 2; h++) {
			for (uint64_t w = word; w <= word + (byte % 4 != 0) && w < 32 * V3DC_USED_WORDS; w++)
				k->halves->of[h][w / 32] |= (halves >> h & 1u) << w % 32;
		}
	}
	b->cursor = nir_before_instr(&load->instr);
	if (moves == 0) {
		nir_def_replace(&load->def, nir_build_imm(b, load->def.num_components, 32, numbers));
		return true;
	}
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	for (unsigned c = 0; c < load->def.num_components; c++) {
		const uint64_t word = bit + (at + 4 * c - known->offset) / 4;
		if (moves & 1u << c)
			k->moved.words[word / 32] |= 1u << word % 32;
		parts[c] = moves & 1u << c ? moving_word(b, (unsigned)word) : nir_imm_int(b, (int)numbers[c].u32);
	}
	nir_def_replace(&load->def, nir_vec(b, parts, load->def.num_components));
	return true;
}

/* Whether a float is from 0 to 1 for certain, and neither -0 nor what is no number: what is cut to that (of both the V3D makes 0 there, a 7.1.10 at least), one of two truths,
 * a product of two such or one of them, and a half made of one or one made of a half */
static bool
is_a_share(nir_scalar s, unsigned most)
{
	s = nir_scalar_chase_movs(s);
	if (nir_scalar_is_const(s))
		return (s.def->bit_size == 32 && nir_scalar_as_uint(s) <= 0x3f800000) || (s.def->bit_size == 16 && nir_scalar_as_uint(s) <= 0x3c00);
	if (most == 0 || !nir_scalar_is_alu(s))
		return false;
	const nir_op op = nir_scalar_alu_op(s);
	switch (op) {
	case nir_op_fsat: case nir_op_b2f32:
		return s.def->bit_size == 32;
	case nir_op_f2f16: case nir_op_f2f32:
		return is_a_share(nir_scalar_chase_alu_src(s, 0), most - 1);
	case nir_op_u2u16: { /* a half out of the wider register that it was handed on in */
		const nir_scalar wide = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
		return nir_scalar_is_alu(wide) && nir_scalar_alu_op(wide) == nir_op_u2u32 && nir_scalar_chase_alu_src(wide, 0).def->bit_size == 16
			&& is_a_share(nir_scalar_chase_alu_src(wide, 0), most - 1);
	}
	case nir_op_fmul: case nir_op_bcsel:
		return is_a_share(nir_scalar_chase_alu_src(s, op == nir_op_bcsel ? 1 : 0), most - 1) && is_a_share(nir_scalar_chase_alu_src(s, op == nir_op_bcsel ? 2 : 1), most - 1);
	default:
		return false;
	}
}

/* 0 * x, where x is a share: 0, with the sign of that 0. And 0 / x, where x is known but for its reciprocal (nir_shader.only_alike): that is finite and has x's sign, however it is rounded. A curve that
 * begins at 0 has it. */
static bool
nought_products(nir_builder *b, nir_alu_instr *alu, void *data)
{
	if (alu->op != nir_op_fmul || alu->def.bit_size != 32)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		nir_const_value noughts[NIR_MAX_VEC_COMPONENTS] = { 0 };
		bool all = true;
		for (unsigned c = 0; c < alu->def.num_components && all; c++) {
			const nir_scalar nought = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), k);
			const nir_scalar other = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), !k));
			all = nir_scalar_is_const(nought) && nir_scalar_as_float(nought) == 0;
			if (all && is_a_share(other, 6)) {
				noughts[c].u32 = nir_scalar_as_uint(nought);
				continue;
			}
			if (!all || !nir_scalar_is_alu(other) || nir_scalar_alu_op(other) != nir_op_frcp) {
				all = false;
				break;
			}
			const nir_scalar divisor = nir_scalar_chase_alu_src(other, 0);
			all = nir_scalar_is_const(divisor) && fabs(nir_scalar_as_float(divisor)) > 0x1p-100 && fabs(nir_scalar_as_float(divisor)) < 0x1p100;
			if (all)
				noughts[c].u32 = (nir_scalar_as_uint(nought) ^ nir_scalar_as_uint(divisor)) & 0x80000000;
		}
		if (all) {
			b->cursor = nir_before_instr(&alu->instr);
			nir_def_replace(&alu->def, nir_build_imm(b, alu->def.num_components, 32, noughts));
			return true;
		}
	}
	return false;
}

/* Where a number comes from, through choices that are made: `x[i] = y` for a known i chooses for each of x's numbers */
static nir_scalar
chosen(nir_scalar s)
{
	for (;;) {
		s = nir_scalar_chase_movs(s);
		if (!nir_scalar_is_alu(s) || nir_scalar_alu_op(s) != nir_op_bcsel || !nir_scalar_is_const(nir_scalar_chase_alu_src(s, 0)))
			return s;
		s = nir_scalar_chase_alu_src(s, nir_scalar_as_bool(nir_scalar_chase_alu_src(s, 0)) ? 1 : 2);
	}
}

/* Whether a number has no sign, or is none: then a product of two such is not -0 */
static bool
has_no_sign(nir_scalar s, unsigned most)
{
	s = chosen(s);
	if (nir_scalar_is_const(s))
		return (nir_scalar_as_uint(s) & 0x80000000) == 0;
	if (most == 0)
		return false;
	if (nir_def_instr(s.def)->type == nir_instr_type_phi) {
		nir_foreach_phi_src(from, nir_instr_as_phi(nir_def_instr(s.def))) {
			if (!has_no_sign(nir_get_scalar(from->src.ssa, s.comp), most - 1))
				return false;
		}
		return true;
	}
	if (!nir_scalar_is_alu(s))
		return false;
	switch (nir_scalar_alu_op(s)) {
	case nir_op_bcsel:
		return has_no_sign(nir_scalar_chase_alu_src(s, 1), most - 1) && has_no_sign(nir_scalar_chase_alu_src(s, 2), most - 1);
	case nir_op_fabs: case nir_op_fexp2: case nir_op_fsat:
		return true;
	case nir_op_fmax: /* -0 is less than 0 for the GPU; but beside what is no number the other counts, whatever it is */
		for (unsigned k = 0; k < 2; k++) {
			const nir_scalar least = chosen(nir_scalar_chase_alu_src(s, k));
			if (nir_scalar_is_const(least) && nir_scalar_as_uint(least) <= 0x7f800000)
				return true;
		}
		return has_no_sign(nir_scalar_chase_alu_src(s, 0), most - 1) && has_no_sign(nir_scalar_chase_alu_src(s, 1), most - 1);
	case nir_op_fadd: case nir_op_fmul: case nir_op_fmin:
		return has_no_sign(nir_scalar_chase_alu_src(s, 0), most - 1) && has_no_sign(nir_scalar_chase_alu_src(s, 1), most - 1);
	default:
		return false;
	}
}

static bool
is_no_minus_nought(nir_scalar s, unsigned most)
{
	s = chosen(s);
	if (has_no_sign(s, most))
		return true;
	if (nir_scalar_is_const(s))
		return nir_scalar_as_uint(s) != 0x80000000;
	/* a sum is -0 only if both its numbers are */
	return most != 0 && nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == nir_op_fadd
		&& (is_no_minus_nought(nir_scalar_chase_alu_src(s, 0), most - 1) || is_no_minus_nought(nir_scalar_chase_alu_src(s, 1), most - 1));
}

/* x + 0 is x, but for an x of -0 */
static bool
nought_sums(nir_builder *b, nir_alu_instr *alu, void *data)
{
	if (alu->op != nir_op_fadd || alu->def.bit_size != 32)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		bool noughts = true;
		for (unsigned c = 0; c < alu->def.num_components && noughts; c++) {
			const nir_scalar nought = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), k);
			noughts = nir_scalar_is_const(nought) && nir_scalar_as_uint(nought) == 0
				&& is_no_minus_nought(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), !k), 8);
		}
		if (!noughts || !nir_keeps_nan(alu, false))
			continue;
		b->cursor = nir_before_instr(&alu->instr);
		nir_def_replace(&alu->def, nir_mov_alu(b, alu->src[!k], alu->def.num_components));
		return true;
	}
	return false;
}

/* What Mesa leaves of known noughts where everything is to be exact (V3DC_EXACTLY) */
static void
without_noughts(nir_shader *nir)
{
	for (bool progress = true; progress;) {
		progress = false;
		NIR_PASS(progress, nir, nir_shader_alu_pass, nought_products, nir_metadata_control_flow, NULL);
		NIR_PASS(progress, nir, nir_shader_alu_pass, nought_sums, nir_metadata_control_flow, NULL);
		if (progress)
			tidy(nir);
	}
}

/* What is known of the buffers put in, and what follows from it worked out, until nothing changes: Mesa's compiler would do
 * the second half itself, but a place in a buffer is often known only after it.
 *
 * From the outside in: what is read under a branch waits until all that is read outside of it is put in and has decided what it
 * can. So what is read only in a way that is never gone is not looked at, and is not among what this returns: that the programs
 * depend on it. A list with room for four items in a buffer that draws share has one item of this draw, and then what is another's. */
static struct v3dc_used
specialise(nir_shader *nir, const struct v3dc_options *options, bool fragment, struct v3dc_used used, struct known_halves *halves, struct v3dc_used *moved)
{
	struct known_buffers k = { .options = options, .fragment = fragment, .used = used, .halves = halves };
	bool any = false;
	for (uint32_t i = 0; i < options->known_count && i < V3DC_KNOWN; i++)
		any |= options->known[i].fragment == fragment;
	if (!any)
		return k.used;
	static const struct v3dc_used none;
	const bool moves = moved != NULL && memcmp(&options->fragment_moves, &none, sizeof(none)) != 0;
	bool progress;
	int rounds;
deeper:
	rounds = 0;
	/* First what makes a large function small, with the passes that cost little: the known values, what they decide, and the
	 * ways that are then never gone. All the passes over all of Core Animation's general function would be two thirds of the
	 * time of a pipeline for a kind of layer, and are one half so: two rounds bring 63,000 instructions to 172. */
	do {
		progress = false;
		k.least = UINT_MAX;
		NIR_PASS(progress, nir, nir_shader_intrinsics_pass, put_in_known, nir_metadata_control_flow, &k);
		if (nir->constant_data_size != 0)
			NIR_PASS(progress, nir, tables_known);
		NIR_PASS(progress, nir, nir_opt_constant_folding);
		if (moves)
			progress |= moving_turned(nir);
		NIR_PASS(progress, nir, nir_opt_dead_cf);
		NIR_PASS(progress, nir, nir_opt_remove_phis);
		NIR_PASS(progress, nir, nir_opt_dce);
	} while (progress && ++rounds < 64);
	rounds = 0;
	do {
		progress = false;
		k.least = UINT_MAX;
		NIR_PASS(progress, nir, nir_shader_intrinsics_pass, put_in_known, nir_metadata_control_flow, &k);
		if (nir->constant_data_size != 0)
			NIR_PASS(progress, nir, tables_known);
		NIR_PASS(progress, nir, nir_opt_copy_prop);
		NIR_PASS(progress, nir, nir_opt_remove_phis);
		NIR_PASS(progress, nir, nir_opt_dce);
		NIR_PASS(progress, nir, nir_opt_constant_folding);
		if (moves)
			progress |= moving_turned(nir);
		NIR_PASS(progress, nir, nir_opt_algebraic);
		NIR_PASS(progress, nir, nir_opt_dead_cf);
		NIR_PASS(progress, nir, nir_opt_cse);
	} while (progress && ++rounds < 64);
	if (k.least != UINT_MAX) {
		k.depth = k.least;
		goto deeper;
	}
	if (moved != NULL)
		*moved = k.moved;
	return k.used;
}

static int
by_place(const void *a, const void *b)
{
	const struct v3dc_key *x = a, *y = b;
	return x->buffer != y->buffer ? (int)x->buffer - (int)y->buffer : x->offset < y->offset ? -1 : x->offset > y->offset;
}

/* Whether a float that was made a whole number is a kind: all that is done with it, or with its size, is to compare it with known numbers, as a switch does
 * (`x == 1 || x == 5` is (x | 4) == 5 by now). A clock is a float as well, and a function that blinks takes the number apart or counts with it: it would be
 * compiled for each picture. */
static bool
names_kind(nir_def *whole)
{
	nir_foreach_use_including_if(use, whole) {
		nir_instr *user = nir_src_is_if(use) ? NULL : nir_src_use_instr(use);
		nir_alu_instr *alu = user != NULL && user->type == nir_instr_type_alu ? nir_instr_as_alu(user) : NULL;
		if (alu == NULL)
			return false;
		const bool known = nir_op_infos[alu->op].num_inputs == 2 && nir_src_is_const(alu->src[use == &alu->src[0].src ? 1 : 0].src);
		if (known && alu->def.bit_size == 1)
			continue;
		if ((alu->op != nir_op_iabs && !(known && alu->op == nir_op_ior)) || !names_kind(&alu->def))
			return false;
	}
	return true;
}

/* What a kernel goes to memory for: buffers (V3DC_READS and on: of what is at one place for all threads nothing, that comes with the uniforms), the threadgroup's
 * memory (V3DC_OWN_READS and on), and textures, which it samples or reads, or writes */
static struct v3dc_lookups
lookups_of(nir_shader *s)
{
	struct v3dc_lookups all = { 0 };
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		bool loop = false;
		for (const nir_cf_node *node = block->cf_node.parent; node != NULL; node = node->parent)
			loop |= node->type == nir_cf_node_loop;
		nir_foreach_instr(instr, block) {
			int kind = instr->type == nir_instr_type_tex ? V3DC_TEXELS : -1;
			if (instr->type == nir_instr_type_intrinsic) {
				const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				const char *name = nir_intrinsic_infos[i->intrinsic].name;
				if (strncmp(name, "get_", 4) == 0 || strstr(name, "address") != NULL)
					continue;
				const bool own = strstr(name, "shared") != NULL, buffer = strstr(name, "ssbo") != NULL || strstr(name, "global_2x32") != NULL || strstr(name, "scratch") != NULL;
				if (i->intrinsic == nir_intrinsic_load_ubo)
					kind = nir_src_is_const(i->src[1]) ? -1 : V3DC_READS;
				else if (strstr(name, "image") != NULL)
					kind = strstr(name, "load") != NULL ? V3DC_TEXELS : strstr(name, "store") != NULL || strstr(name, "atomic") != NULL ? V3DC_PIXELS : -1;
				else if (own || buffer)
					kind = (own ? V3DC_OWN_READS : V3DC_READS) + (strstr(name, "atomic") != NULL ? V3DC_COUNTS : strstr(name, "store") != NULL ? V3DC_WRITES : V3DC_READS);
			}
			if (kind >= 0 && all.of[loop][kind] != UINT16_MAX)
				all.of[loop][kind]++;
			if (kind == V3DC_READS || kind == V3DC_WRITES) {
				const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				const nir_def *number = kind == V3DC_READS ? &i->def : i->src[0].ssa;
				if (number->bit_size <= 16 && all.of[loop][V3DC_SHORTS] != UINT16_MAX)
					all.of[loop][V3DC_SHORTS]++;
			}
		}
	}
	return all;
}

/* What of `allowed` a vertex or a fragment function does not heed. It is in no name of theirs: with another one a large function would be translated twice, held
 * twice and kept twice, for a pipeline and for v3dc_function_keys(). */
#define KERNELS_ALONE (V3DC_LATE | V3DC_ENDS_AS_WRITTEN | V3DC_FOLDS | V3DC_PRINTS | V3DC_TRAPS | V3DC_KERNELS_AHEAD | V3DC_FIRST_ORDER | V3DC_STREAMS \
		       | V3DC_TABLES_AS_WRITTEN | V3DC_HALVES_AS_WRITTEN | V3DC_ROUNDS_AS_WRITTEN | V3DC_DIVISIONS_AS_WRITTEN | V3DC_ZEROS_AS_WRITTEN | V3DC_NARROW_AS_WRITTEN \
		       | V3DC_FIRST_SCHEDULE | V3DC_ROWS_AS_WRITTEN) /* (the last one: whoever puts instructions in order asks the options) */

bool
v3dc_function_keys(const void *bitcode, size_t bytes, uint32_t allowed, struct v3dc_keys *keys)
{
	if (!has_room()) {
		__block bool made;
		with_room(^{ made = v3dc_function_keys(bitcode, bytes, allowed, keys); });
		return made;
	}
	v3d_gives_up = false; /* what this thread was asked for before says nothing of this */
	memset(keys, 0, sizeof(*keys));
	keys->version = V3DC_VERSION;
	/* the function that a pipeline then starts from (but not one for patches, which is read again when its attributes are known) */
	struct kept_function *lent = function_of(bitcode, bytes, NULL, NULL,
						 (v3dc_asks_corners(bitcode, bytes) ? AIR_CORNERS : 0) | (allowed & ~KERNELS_ALONE) << AIR_ALLOWED, NULL, NULL);
	if (lent == NULL) {
		snprintf(keys->error, sizeof(keys->error), "no memory to translate it");
		return false;
	}
	struct air_function function = lent->function;
	snprintf(keys->name, sizeof(keys->name), "%s", function.name);
	if (function.nir == NULL || (function.stage != MESA_SHADER_FRAGMENT && function.stage != MESA_SHADER_VERTEX)) {
		snprintf(keys->error, sizeof(keys->error), "the function %s: %.150s", function.name,
			 function.nir == NULL ? function.error : "is not one for vertices or fragments");
		give_back(lent);
		return false;
	}
	keys->writes_stencil = function.writes_stencil;
	keys->writes_images = function.images != 0;
	keys->tile_bytes = function.tile_bytes;
	if (function.stage == MESA_SHADER_FRAGMENT)
		keys->targets = function.tile_bytes != 0 ? 0xff : (uint8_t)(function.render_targets | function.second_colours | function.nir->info.outputs_read >> FRAG_RESULT_DATA0);
	memcpy(keys->beyond, function.beyond, sizeof(keys->beyond));
	keys->written = function.written_buffers | ((function.stage == MESA_SHADER_FRAGMENT ? function.elsewhere : function.stores_elsewhere) ? V3DC_ELSEWHERE : 0);

	/* places that are sums of numbers become numbers */
	nir_shader *own = function.stage == MESA_SHADER_VERTEX ? nir_shader_clone(NULL, function.nir) : NULL;
	if (own != NULL) {
		tidy(own);
		known_prepare(own);
		function.nir = own;
	}
	nir_function_impl *impl = nir_shader_get_entrypoint(function.nir);
	enum { MOST = 1024 };
	struct v3dc_key *found = calloc(MOST, sizeof(*found));
	BITSET_WORD *seen = calloc(BITSET_WORDS(impl->ssa_alloc + 1), sizeof(BITSET_WORD));
	nir_def **todo = calloc(impl->ssa_alloc + 1, sizeof(*todo));
	uint32_t count = 0, waiting = 0;
	bool fits = found != NULL && seen != NULL && todo != NULL;
#define LATER(def)                                                                                 \
	do {                                                                                       \
		nir_def *later = (def);                                                            \
		if (!BITSET_TEST(seen, later->index)) {                                            \
			BITSET_SET(seen, later->index);                                            \
			todo[waiting++] = later;                                                   \
		}                                                                                  \
	} while (0)
	/* From each branch's condition back through what it is worked out from, to what is read of buffers; not through a
	 * value that depends on the way taken before (a phi) */
	nir_foreach_block(block, impl) {
		nir_if *branch = fits ? nir_block_get_following_if(block) : NULL;
		if (branch != NULL)
			LATER(branch->condition.ssa);
		nir_foreach_instr(instr, block)
			keys->size++;
	}
	while (fits && waiting != 0) {
		nir_instr *instr = nir_def_instr(todo[--waiting]);
		if (instr->type == nir_instr_type_alu) {
			/* Only through what whole numbers are taken apart and compared with: a structure's small fields that say what
			 * is to be done. A colour that is compared with nought decides a way too, but there are as many colours as
			 * draws, and a program for each would be no gain. */
			nir_alu_instr *alu = nir_instr_as_alu(instr);
			const nir_op_info *info = &nir_op_infos[alu->op];
			bool whole = nir_alu_type_get_base_type(info->output_type) != nir_type_float;
			for (unsigned i = 0; i < info->num_inputs; i++)
				whole &= nir_alu_type_get_base_type(info->input_types[i]) != nir_type_float;
			/* Nor through a comparison of two things that are both not known: a loop's number with its limit. The limit is a
			 * count, a path's segments in uber_vertex, and there are as many as shapes; the loop is small without it. */
			if (whole && info->num_inputs == 2 && alu->def.bit_size == 1
			    && nir_alu_type_get_base_type(info->input_types[0]) != nir_type_bool
			    && !nir_src_is_const(alu->src[0].src) && !nir_src_is_const(alu->src[1].src))
				whole = false;
			/* a kind that is kept as a float, and made a whole number first (kinds_alone()) */
			if ((alu->op == nir_op_f2i32 || alu->op == nir_op_f2u32) && nir_def_instr(alu->src[0].src.ssa)->type == nir_instr_type_intrinsic)
				whole = names_kind(&alu->def);
			for (unsigned i = 0; whole && i < info->num_inputs; i++)
				LATER(alu->src[i].src.ssa);
		} else if (instr->type == nir_instr_type_intrinsic) {
			nir_intrinsic_instr *load = nir_instr_as_intrinsic(instr);
			/* a number out of the program's own tables is known when its place is */
			if (load->intrinsic == nir_intrinsic_load_ubo && nir_src_is_const(load->src[0]) && nir_src_as_uint(load->src[0]) == AIR_TABLES) {
				LATER(load->src[1].ssa);
				continue;
			}
			if (load->intrinsic != nir_intrinsic_load_ubo || !nir_src_is_const(load->src[0]) || !nir_src_is_const(load->src[1])
			    || load->def.bit_size != 32)
				continue;
			/* what a loop begins with is a count as well: a binary search among a path's segments */
			bool counts = false;
			nir_foreach_use(use, &load->def) {
				nir_instr *user = nir_src_use_instr(use);
				counts |= user->type == nir_instr_type_phi && user->block->cf_node.parent->type == nir_cf_node_loop
				    && nir_cf_node_is_first(&user->block->cf_node);
			}
			if (counts)
				continue;
			if (count == MOST || nir_src_as_uint(load->src[0]) > 255 || nir_src_as_uint(load->src[1]) > UINT32_MAX / 2) {
				fits = false;
				break;
			}
			found[count++] = (struct v3dc_key){ .vertex = function.stage == MESA_SHADER_VERTEX, .buffer = (uint8_t)nir_src_as_uint(load->src[0]),
							    .offset = (uint32_t)nir_src_as_uint(load->src[1]),
							    .bytes = 4u * load->def.num_components };
		}
	}
#undef LATER
	/* in order, and what touches joined */
	if (fits && count != 0) {
		qsort(found, count, sizeof(*found), by_place);
		uint32_t kept = 0;
		for (uint32_t i = 1; i < count; i++) {
			struct v3dc_key *last = &found[kept];
			if (found[i].buffer == last->buffer && found[i].offset <= last->offset + last->bytes) {
				const uint32_t end = found[i].offset + found[i].bytes;
				if (end > last->offset + last->bytes)
					last->bytes = end - last->offset;
			} else {
				found[++kept] = found[i];
			}
		}
		count = kept + 1;
		if (count <= V3DC_KEYS) {
			memcpy(keys->keys, found, count * sizeof(*found));
			keys->count = count;
		}
	}
	free(found);
	free(seen);
	free(todo);
	ralloc_free(own);
	/* one that is read again in no time is not to take the place of a large one */
	if (keys->count == 0 || keys->size < 1024 || function.patch != AIR_PATCH_NONE) {
		pthread_mutex_lock(&kept_lock);
		forget(lent);
		pthread_mutex_unlock(&kept_lock);
	}
	give_back(lent);
	return true;
}

/* ---- what the colour attachments want of the fragment program ---- */

static enum pipe_blendfactor
blend_factor(uint8_t metal)
{
	static const uint8_t factors[] = {
		PIPE_BLENDFACTOR_ZERO, PIPE_BLENDFACTOR_ONE, PIPE_BLENDFACTOR_SRC_COLOR, PIPE_BLENDFACTOR_INV_SRC_COLOR, PIPE_BLENDFACTOR_SRC_ALPHA,
		PIPE_BLENDFACTOR_INV_SRC_ALPHA, PIPE_BLENDFACTOR_DST_COLOR, PIPE_BLENDFACTOR_INV_DST_COLOR, PIPE_BLENDFACTOR_DST_ALPHA,
		PIPE_BLENDFACTOR_INV_DST_ALPHA, PIPE_BLENDFACTOR_SRC_ALPHA_SATURATE, PIPE_BLENDFACTOR_CONST_COLOR, PIPE_BLENDFACTOR_INV_CONST_COLOR,
		PIPE_BLENDFACTOR_CONST_ALPHA, PIPE_BLENDFACTOR_INV_CONST_ALPHA, PIPE_BLENDFACTOR_SRC1_COLOR, PIPE_BLENDFACTOR_INV_SRC1_COLOR,
		PIPE_BLENDFACTOR_SRC1_ALPHA, PIPE_BLENDFACTOR_INV_SRC1_ALPHA,
	};
	return metal < sizeof(factors) ? factors[metal] : PIPE_BLENDFACTOR_ONE;
}

static enum pipe_blend_func
blend_operation(uint8_t metal)
{
	static const uint8_t operations[] = { PIPE_BLEND_ADD, PIPE_BLEND_SUBTRACT, PIPE_BLEND_REVERSE_SUBTRACT, PIPE_BLEND_MIN, PIPE_BLEND_MAX };
	return metal < sizeof(operations) ? operations[metal] : PIPE_BLEND_ADD;
}

/* What Mesa's lowering of blending has to know of an attachment: its channels, whose missing alpha reads as 1, and their range.
 * The tile holds linear colours for sRGB, red first for all, and alpha alone still in its place (convert_target() comes after). */
static enum pipe_format
blend_format(uint16_t metal)
{
	switch (metal) {
	case 10: case 11: return PIPE_FORMAT_R8_UNORM;
	case 12: return PIPE_FORMAT_R8_SNORM;
	case 20: return PIPE_FORMAT_R16_UNORM;
	case 22: return PIPE_FORMAT_R16_SNORM;
	case 25: return PIPE_FORMAT_R16_FLOAT;
	case 30: case 31: return PIPE_FORMAT_R8G8_UNORM;
	case 32: return PIPE_FORMAT_R8G8_SNORM;
	case 40: return PIPE_FORMAT_B5G6R5_UNORM;
	case 41: return PIPE_FORMAT_R5G5B5A1_UNORM;
	case 42: return PIPE_FORMAT_R4G4B4A4_UNORM;
	case 43: return PIPE_FORMAT_R5G5B5A1_UNORM;
	case 55: return PIPE_FORMAT_R32_FLOAT;
	case 60: return PIPE_FORMAT_R16G16_UNORM;
	case 62: return PIPE_FORMAT_R16G16_SNORM;
	case 65: return PIPE_FORMAT_R16G16_FLOAT;
	case 72: return PIPE_FORMAT_R8G8B8A8_SNORM;
	case 90: return PIPE_FORMAT_R10G10B10A2_UNORM;
	case 92: case 93: return PIPE_FORMAT_R11G11B10_FLOAT; /* RGB9E5 too: three floats without an alpha, once it is taken apart */
	case 94: return PIPE_FORMAT_R10G10B10A2_UNORM;
	case 105: return PIPE_FORMAT_R32G32_FLOAT;
	case 110: return PIPE_FORMAT_R16G16B16A16_UNORM;
	case 112: return PIPE_FORMAT_R16G16B16A16_SNORM;
	case 115: case 550: case 551: case 552: case 553: case 554: case 555: return PIPE_FORMAT_R16G16B16A16_FLOAT;
	case 125: return PIPE_FORMAT_R32G32B32A32_FLOAT;
	/* integers, for logic operations alone: how many there are and how wide */
	case 13: case 14: return PIPE_FORMAT_R8_UINT;
	case 23: case 24: return PIPE_FORMAT_R16_UINT;
	case 33: case 34: return PIPE_FORMAT_R8G8_UINT;
	case 53: case 54: return PIPE_FORMAT_R32_UINT;
	case 63: case 64: return PIPE_FORMAT_R16G16_UINT;
	case 73: case 74: return PIPE_FORMAT_R8G8B8A8_UINT;
	case 91: return PIPE_FORMAT_R10G10B10A2_UINT;
	case 103: case 104: return PIPE_FORMAT_R32G32_UINT;
	case 113: case 114: return PIPE_FORMAT_R16G16B16A16_UINT;
	case 123: case 124: return PIPE_FORMAT_R32G32B32A32_UINT;
	default: return PIPE_FORMAT_R8G8B8A8_UNORM; /* four channels from 0 to 1, however wide */
	}
}

/* Metal's private MTLLogicOperation in its order, as an Apple M4 has them */
static enum pipe_logicop
logic_operation(uint8_t metal)
{
	static const uint8_t operations[] = {
		PIPE_LOGICOP_CLEAR, PIPE_LOGICOP_SET, PIPE_LOGICOP_COPY, PIPE_LOGICOP_COPY_INVERTED, PIPE_LOGICOP_NOOP, PIPE_LOGICOP_INVERT,
		PIPE_LOGICOP_AND, PIPE_LOGICOP_NAND, PIPE_LOGICOP_OR, PIPE_LOGICOP_NOR, PIPE_LOGICOP_XOR, PIPE_LOGICOP_EQUIV, PIPE_LOGICOP_AND_REVERSE,
		PIPE_LOGICOP_AND_INVERTED, PIPE_LOGICOP_OR_REVERSE, PIPE_LOGICOP_OR_INVERTED,
	};
	return metal < sizeof(operations) ? operations[metal] : PIPE_LOGICOP_COPY;
}

static bool
is_signed(uint16_t metal)
{
	return metal == 14 || metal == 24 || metal == 34 || metal == 54 || metal == 64 || metal == 74 || metal == 104 || metal == 114 || metal == 124;
}

/* What a logic operation made of integers has only the bits of the attachment's format: with a sign, the highest of them says which */
static bool
extend_signs(nir_builder *b, nir_intrinsic_instr *store, void *data)
{
	const struct v3dc_targets *targets = data;
	if (store->intrinsic != nir_intrinsic_store_output)
		return false;
	const unsigned location = nir_intrinsic_io_semantics(store).location;
	if (location < FRAG_RESULT_DATA0 || location > FRAG_RESULT_DATA7 || !(targets->logical & (1u << (location - FRAG_RESULT_DATA0)))
	    || !is_signed(targets->formats[location - FRAG_RESULT_DATA0]))
		return false;
	const unsigned bits = util_format_get_component_bits(blend_format(targets->formats[location - FRAG_RESULT_DATA0]), UTIL_FORMAT_COLORSPACE_RGB, 0);
	nir_def *value = store->src[0].ssa;
	if (bits >= value->bit_size)
		return false;
	b->cursor = nir_before_instr(&store->instr);
	const unsigned above = value->bit_size - bits;
	nir_src_rewrite(&store->src[0], nir_ishr_imm(b, nir_ishl_imm(b, value, above), above));
	return true;
}

/* RGB10A2Uint: the tile holds 16 bits a channel and clamps to those, and what is stored has the low ten and two of them (measured on a 7.1.10). Apple's GPUs keep
 * the greatest number that the format has. */
static bool
keep_ten_bits(nir_builder *b, nir_intrinsic_instr *store, void *data)
{
	const struct v3dc_targets *targets = data;
	if (store->intrinsic != nir_intrinsic_store_output)
		return false;
	const unsigned location = nir_intrinsic_io_semantics(store).location;
	if (location < FRAG_RESULT_DATA0 || location > FRAG_RESULT_DATA7 || targets->formats[location - FRAG_RESULT_DATA0] != 91)
		return false;
	nir_def *value = store->src[0].ssa, *c[4];
	b->cursor = nir_before_instr(&store->instr);
	for (unsigned k = 0; k < value->num_components; k++)
		c[k] = nir_umin(b, nir_channel(b, value, k), nir_imm_intN_t(b, k + nir_intrinsic_component(store) < 3 ? 1023 : 3, value->bit_size));
	nir_src_rewrite(&store->src[0], nir_vec(b, c, value->num_components));
	return true;
}

/* A second colour that nothing blends with: Mesa's back end would take it for the first's */
static bool
drop_second(nir_builder *b, nir_intrinsic_instr *store, void *data)
{
	if (store->intrinsic != nir_intrinsic_store_output || nir_intrinsic_io_semantics(store).dual_source_blend_index == 0)
		return false;
	nir_instr_remove(&store->instr);
	return true;
}

struct shared_targets {
	uint8_t targets, halves;        /* v3dc_targets.shared, and of those the ones that the function gives halves */
};

/* Three floats as a word of RGB9E5. What an Apple M4 makes of them, as measured: a function that gives floats has them
 * cut off, and one that gives halves has them rounded, half a step up. Below 0 and not a number is 0, and more than the greatest is that. */
static nir_def *
shared_word(nir_builder *b, nir_def *colour, bool rounds)
{
	/* The numbers are put in order as whole ones: what a GPU's fmax makes of -0 and of what is not a number is its own affair, and either would
	 * spoil the exponent of all three. */
	colour = nir_imax(b, colour, nir_imm_int(b, 0));
	colour = nir_bcsel(b, nir_ult(b, nir_imm_int(b, 0x7f800000), colour), nir_imm_int(b, 0), colour);
	colour = nir_umin(b, colour, nir_imm_int(b, fui(65408.0f)));
	if (rounds)
		return nir_format_pack_r9g9b9e5(b, colour);
	nir_def *most = nir_umax(b, nir_channel(b, colour, 0), nir_umax(b, nir_channel(b, colour, 1), nir_channel(b, colour, 2)));
	/* a float counts its exponent from 127 for numbers from 1 to 2, and this one, whose 9 bits have no hidden one before them, from 16 */
	nir_def *exponent = nir_iadd_imm(b, nir_umax(b, nir_ushr_imm(b, most, 23), nir_imm_int(b, 111)), -111);
	nir_def *steps = nir_ishl_imm(b, nir_isub(b, nir_imm_int(b, 127 + 24), exponent), 23); /* 2^(24 - exponent), a float */
	nir_def *parts = nir_f2u32(b, nir_fmul(b, colour, steps));
	return nir_ior(b, nir_ior(b, nir_channel(b, parts, 0), nir_ishl_imm(b, nir_channel(b, parts, 1), 9)),
		       nir_ior(b, nir_ishl_imm(b, nir_channel(b, parts, 2), 18), nir_ishl_imm(b, exponent, 27)));
}

/* A colour on its way to an attachment of RGB9E5, and back: one number in place of up to four. The alpha is nowhere, and reads as 1. */
static bool
share_exponent(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const struct shared_targets *shared = data;
	const bool store = io->intrinsic == nir_intrinsic_store_output;
	if (!store && io->intrinsic != nir_intrinsic_load_output)
		return false;
	const nir_io_semantics to = nir_intrinsic_io_semantics(io);
	if (to.location < FRAG_RESULT_DATA0 || to.location > FRAG_RESULT_DATA7 || !(shared->targets & (1u << (to.location - FRAG_RESULT_DATA0))))
		return false;
	b->cursor = nir_before_instr(&io->instr);
	if (store) {
		nir_def *zero = nir_imm_float(b, 0), *c[3];     /* for what the function does not give */
		for (unsigned i = 0; i < 3; i++)
			c[i] = i < io->src[0].ssa->num_components ? nir_channel(b, io->src[0].ssa, i) : zero;
		nir_src_rewrite(&io->src[0], shared_word(b, nir_vec(b, c, 3), (shared->halves >> (to.location - FRAG_RESULT_DATA0)) & 1));
		io->num_components = 1;
		nir_intrinsic_set_write_mask(io, 1);
		nir_intrinsic_set_src_type(io, nir_type_uint32);
		return true;
	}
	nir_def *word = nir_load_output(b, 1, 32, io->src[0].ssa, .base = nir_intrinsic_base(io), .range = nir_intrinsic_range(io),
					.component = 0, .dest_type = nir_type_uint32, .io_semantics = to);
	nir_def *colour = nir_pad_vector_imm_int(b, nir_format_unpack_r9g9b9e5(b, word), fui(1.0f), 4);
	nir_def_replace(&io->def, nir_channels(b, colour, nir_component_mask(io->def.num_components) << nir_intrinsic_component(io)));
	return true;
}

/* Numbers beyond 0 to 1 by sRGB's curve, which goes on above 1 and is the same below 0: to what a format keeps, or back to light */
static nir_def *
beyond_srgb(nir_builder *b, nir_def *v, bool keep)
{
	nir_def *size = nir_fabs(b, v), *line, *curve;
	if (keep) {
		line = nir_fmul_imm(b, size, 12.92);
		curve = nir_fadd_imm(b, nir_fmul_imm(b, nir_fpow_imm(b, size, 1 / 2.4), 1.055), -0.055);
	} else {
		line = nir_fmul_imm(b, size, 1 / 12.92);
		curve = nir_fpow_imm(b, nir_fmul_imm(b, nir_fadd_imm(b, size, 0.055), 1 / 1.055), 2.4);
	}
	nir_def *result = nir_bcsel(b, nir_fle_imm(b, size, keep ? 0.0031308 : 0.04045), line, curve);
	return nir_bcsel(b, nir_flt_imm(b, v, 0), nir_fneg(b, result), result);
}

struct plane_targets {
	const struct v3dc_targets *targets;
	unsigned alpha_at[8];           /* the driver's number of the output for the alpha, by the colour's attachment */
};

static unsigned
planes_of(const struct plane_targets *planes, nir_intrinsic_instr *io)
{
	if (io->intrinsic != nir_intrinsic_store_output && io->intrinsic != nir_intrinsic_load_output)
		return 8;
	const unsigned i = nir_intrinsic_io_semantics(io).location - FRAG_RESULT_DATA0;
	return i < 8 && (planes->targets->planes & (1u << i)) ? i : 8;
}

/* Before it is blended a colour is kept to what the format holds, as an Apple M4 does it: 384 steps of a 510th below 0, and 639 above. With sRGB's
 * curve these are the numbers of light too, though the format then holds from -0.53 to 1.67 of it; only with 16 bits a channel it is the light. */
static bool
keep_to_planes(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const struct plane_targets *planes = data;
	const unsigned i = planes_of(planes, io);
	if (i == 8 || io->intrinsic != nir_intrinsic_store_output || nir_intrinsic_io_semantics(io).dual_source_blend_index != 0)
		return false;
	b->cursor = nir_before_instr(&io->instr);
	nir_def *c[4];
	const unsigned count = io->src[0].ssa->num_components;
	for (unsigned k = 0; k < count; k++) {
		const bool light = planes->targets->formats[i] == 553;
		const double least = k == 3 ? 0 : light ? -0.527115 : -384.0 / 510, most = k == 3 ? 1 : light ? 1.674965 : 639.0 / 510;
		c[k] = nir_fmin(b, nir_fmax(b, nir_channel(b, io->src[0].ssa, k), nir_imm_float(b, least)), nir_imm_float(b, most));
	}
	nir_src_rewrite(&io->src[0], nir_vec(b, c, count));
	return true;
}

/* Whether the format has its alpha in an attachment of its own, or in the same as the colours; else it has none */
static bool alpha_apart(uint16_t format) { return format == 550 || format == 551; }
static bool alpha_within(uint16_t format) { return format == 552 || format == 553; }

/* A colour on its way to the attachment, or the two, that have it, and back. The tile has the first as 16-bit floats, in which a 1023rd is still told from its
 * neighbours but a half of one is not: the program goes to whole steps itself. An M4 rounds a half to the even one. Channels of 16 bits have the step
 * in the upper ten, and are numbers of 65535ths to what comes after this. */
static bool
split_planes(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const struct plane_targets *planes = data;
	const unsigned i = planes_of(planes, io);
	if (i == 8)
		return false;
	const uint16_t format = planes->targets->formats[i];
	const bool curved = (format & 1) != 0, apart = alpha_apart(format), within = alpha_within(format);
	const double unit = within ? 64.0 / 65535 : 1.0 / 1023;
	nir_io_semantics to = nir_intrinsic_io_semantics(io), beside = to;
	beside.location = to.location + V3DC_ALPHA_PLACE;
	b->cursor = nir_before_instr(&io->instr);
	if (io->intrinsic == nir_intrinsic_store_output) {
		nir_def *given = io->src[0].ssa, *zero = nir_imm_float(b, 0), *c[3];
		for (unsigned k = 0; k < 3; k++)
			c[k] = k < given->num_components ? nir_channel(b, given, k) : zero;
		nir_def *colour = nir_vec(b, c, 3);
		if (curved)
			colour = beyond_srgb(b, colour, true);
		colour = nir_fround_even(b, nir_fadd_imm(b, nir_fmul_imm(b, colour, 510), 384));
		if (within) /* the greatest is not that of the 16 bits; of the others the tile keeps to it */
			colour = nir_fmin(b, colour, nir_imm_float(b, 1023));
		colour = nir_fmul_imm(b, colour, unit);
		nir_def *alpha = given->num_components > 3 ? nir_channel(b, given, 3) : nir_imm_float(b, 1), *last = zero;
		if (within) /* its number is one of the same steps, but from 0 to 1 */
			last = nir_fmul_imm(b, nir_fround_even(b, nir_fadd_imm(b, nir_fmul_imm(b, nir_fsat(b, alpha), 510), 384)), unit);
		else if (!apart) /* two bits that are nobody's: an M4 has them set */
			last = nir_imm_float(b, 1);
		else
			nir_store_output(b, alpha, io->src[1].ssa, .base = planes->alpha_at[i],
					 .range = 1, .write_mask = 1, .component = 0, .src_type = nir_type_float32, .io_semantics = beside);
		nir_src_rewrite(&io->src[0], nir_vec4(b, nir_channel(b, colour, 0), nir_channel(b, colour, 1), nir_channel(b, colour, 2), last));
		io->num_components = 4;
		nir_intrinsic_set_component(io, 0);
		nir_intrinsic_set_write_mask(io, 0xf);
		nir_intrinsic_set_src_type(io, nir_type_float32);
		return true;
	}
	nir_def *held = nir_load_output(b, within ? 4 : 3, 32, io->src[0].ssa, .base = nir_intrinsic_base(io), .range = nir_intrinsic_range(io), .component = 0,
					.dest_type = nir_type_float32, .io_semantics = to);
	nir_def *steps = within ? nir_ffloor(b, nir_fmul_imm(b, nir_fround_even(b, nir_fmul_imm(b, held, 65535)), 1.0 / 64)) : nir_fround_even(b, nir_fmul_imm(b, held, 1023));
	nir_def *colour = nir_fmul_imm(b, nir_fadd_imm(b, steps, -384), 1.0 / 510), *alpha;
	if (within)
		alpha = nir_fsat(b, nir_channel(b, colour, 3));
	/* an M4 keeps what a fragment function or blending reads to the numbers of the format without the curve, but not of 16 bits; a texture that is read has all */
	if (curved)
		colour = beyond_srgb(b, colour, false);
	if (curved && !within)
		colour = nir_fmin(b, colour, nir_imm_float(b, 639.0 / 510));
	if (apart) {
		alpha = nir_load_output(b, 1, 32, io->src[0].ssa, .base = nir_intrinsic_base(io), .range = nir_intrinsic_range(io), .component = 0,
					.dest_type = nir_type_float32, .io_semantics = beside);
		b->shader->info.outputs_read |= BITFIELD64_BIT(beside.location);
	} else if (!within) {
		alpha = nir_imm_float(b, 1);
	}
	colour = nir_vec4(b, nir_channel(b, colour, 0), nir_channel(b, colour, 1), nir_channel(b, colour, 2), alpha);
	nir_def_replace(&io->def, nir_channels(b, colour, nir_component_mask(io->def.num_components) << nir_intrinsic_component(io)));
	return true;
}

/* A colour on its way to the tile, and back when the program reads it there: alpha's own attachment has it as red, and one of 8
 * bits with a sign is one of integers to the GPU */
static bool
convert_target(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const struct v3dc_targets *targets = data;
	const bool store = io->intrinsic == nir_intrinsic_store_output;
	if (!store && io->intrinsic != nir_intrinsic_load_output)
		return false;
	const nir_io_semantics to = nir_intrinsic_io_semantics(io);
	if (to.location < FRAG_RESULT_DATA0 || to.location > FRAG_RESULT_DATA7)
		return false;
	const uint8_t bit = 1u << (to.location - FRAG_RESULT_DATA0);
	if (((targets->alpha | targets->snorm8) & bit) == 0)
		return false;
	nir_def *value = store ? io->src[0].ssa : &io->def;
	b->cursor = store ? nir_before_instr(&io->instr) : nir_after_instr(&io->instr);
	nir_def *made;
	if (targets->alpha & bit) {
		if (value->num_components < 4)
			return false;
		nir_def *zero = nir_imm_float(b, 0);
		made = store ? nir_replicate(b, nir_channel(b, value, 3), 4) : nir_vec4(b, zero, zero, zero, nir_channel(b, value, 0));
	} else if (store) {
		made = nir_f2i32(b, nir_fround_even(b, nir_fmul_imm(b, nir_fmin(b, nir_fmax(b, value, nir_imm_float(b, -1)), nir_imm_float(b, 1)), 127)));
	} else {
		made = nir_fmax(b, nir_fmul_imm(b, nir_i2f32(b, value), 1.0 / 127), nir_imm_float(b, -1));
	}
	if (store)
		nir_src_rewrite(&io->src[0], made);
	else
		nir_def_rewrite_uses_after(&io->def, made);
	return true;
}

/* Light on its way to an attachment of one or two channels with sRGB's curve, and back */
static bool
curve_target(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const struct v3dc_targets *targets = data;
	const bool store = io->intrinsic == nir_intrinsic_store_output;
	if (!store && io->intrinsic != nir_intrinsic_load_output)
		return false;
	const unsigned i = nir_intrinsic_io_semantics(io).location - FRAG_RESULT_DATA0;
	if (i >= 8 || !(targets->curved & (1u << i)))
		return false;
	nir_def *value = store ? io->src[0].ssa : &io->def, *c[4];
	b->cursor = store ? nir_before_instr(&io->instr) : nir_after_instr(&io->instr);
	const unsigned first = nir_intrinsic_component(io), curved = targets->formats[i] == 11 ? 1 : 2;
	for (unsigned k = 0; k < value->num_components; k++) {
		c[k] = nir_channel(b, value, k);
		if (first + k < curved)
			c[k] = store ? nir_format_linear_to_srgb(b, nir_fsat(b, c[k])) : nir_format_srgb_to_linear(b, c[k]);
	}
	nir_def *made = nir_vec(b, c, value->num_components);
	if (store)
		nir_src_rewrite(&io->src[0], made);
	else
		nir_def_rewrite_uses_after(&io->def, made);
	return true;
}

/* Every colour's alpha as 1. A second colour for blending keeps its own, as on an Apple M4, and so do integers. */
static bool
alpha_one(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	if (io->intrinsic != nir_intrinsic_store_output || nir_intrinsic_io_semantics(io).location < FRAG_RESULT_DATA0
	    || nir_intrinsic_io_semantics(io).dual_source_blend_index != 0
	    || nir_alu_type_get_base_type(nir_intrinsic_src_type(io)) != nir_type_float || io->src[0].ssa->num_components < 4)
		return false;
	b->cursor = nir_before_instr(&io->instr);
	nir_src_rewrite(&io->src[0], nir_vector_insert_imm(b, io->src[0].ssa, nir_imm_float(b, 1), 3));
	return true;
}

/* The function's outputs, and what it reads of the attachments, at others: gives which of those it writes */
static uint32_t
move_targets(nir_shader *s, uint32_t written, const uint8_t *places)
{
	uint32_t moved = 0;
	uint64_t read = s->info.outputs_read & ~BITFIELD64_RANGE(FRAG_RESULT_DATA0, 8);
	for (unsigned i = 0; i < 8; i++) {
		moved |= written & (1u << i) ? 1u << (places[i] & 7) : 0;
		read |= s->info.outputs_read & BITFIELD64_BIT(FRAG_RESULT_DATA0 + i) ? BITFIELD64_BIT(FRAG_RESULT_DATA0 + (places[i] & 7)) : 0;
	}
	s->info.outputs_read = read;
	nir_foreach_shader_out_variable(variable, s)
		if (variable->data.location >= FRAG_RESULT_DATA0 && variable->data.location <= FRAG_RESULT_DATA7)
			variable->data.location = FRAG_RESULT_DATA0 + (places[variable->data.location - FRAG_RESULT_DATA0] & 7);
	return moved;
}

/* The attachments that a fragment program of this may read: of what the tile holds the back end reads what these ask for, and it asks for nothing by itself
 * (its own blending and logic operations are off: v3d_fs_key). Whatever is done with the program from here on only takes some of them out. */
static uint8_t
reads_of_tile(nir_shader *s)
{
	uint8_t read = 0;
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic || nir_instr_as_intrinsic(instr)->intrinsic != nir_intrinsic_load_output)
				continue;
			const nir_io_semantics from = nir_intrinsic_io_semantics(nir_instr_as_intrinsic(instr));
			read |= from.location >= FRAG_RESULT_DATA0 && from.location <= FRAG_RESULT_DATA7 ? 1u << (from.location - FRAG_RESULT_DATA0) : 0xff;
		}
	}
	return read;
}

#ifndef NDEBUG
/* A write into one of these goes with a word that says how */
static bool
takes_uniform(enum v3d_qpu_waddr to)
{
	return to == V3D_QPU_WADDR_TLBU || to == V3D_QPU_WADDR_TMUAU;
}

/* The same as the finished program has it. A read that begins with a word of its own names the attachment there, and how many numbers come: so many more reads go on
 * with it. One that has none and goes on with nothing is of the first attachment, a pixel of four 16-bit floats (Mesa: vir_emit_tlb_color_read()). An instruction takes one
 * uniform at most, in the order of the program. All, where it does not come out even. For the builds with checks. */
static uint8_t
tile_reads_in(const struct compiled *c, const struct v3d_device_info *on)
{
	uint8_t read = 0;
	uint32_t taken = 0, left = 0;
	for (uint32_t i = 0; i < c->bytes / sizeof(*c->code); i++) {
		struct v3d_qpu_instr instr;
		if (!v3d_qpu_instr_unpack(on, c->code[i], &instr))
			return 0xff;
		const bool branch = instr.type == V3D_QPU_INSTR_TYPE_BRANCH;
		const bool takes = branch ? instr.branch.ub : instr.sig.ldunif || instr.sig.ldunifrf || instr.sig.ldtlbu || instr.sig.wrtmuc
			|| (instr.alu.add.op != V3D_QPU_A_NOP && instr.alu.add.magic_write && takes_uniform(instr.alu.add.waddr))
			|| (instr.alu.mul.op != V3D_QPU_M_NOP && instr.alu.mul.magic_write && takes_uniform(instr.alu.mul.waddr));
		if (takes && taken >= c->data->uniforms.count)
			return 0xff;
		if (!branch && (instr.sig.ldtlb || instr.sig.ldtlbu)) {
			const uint32_t how = !instr.sig.ldtlbu ? 0xffffffff : c->data->uniforms.contents[taken] == QUNIFORM_CONSTANT ? c->data->uniforms.data[taken] : 0;
			if (how >> 8 != 0xffffff)
				return 0xff;
			if (instr.sig.ldtlbu || left == 0) {
				read |= 1u << (7 - (how >> 3 & 7));
				left = (how >> 6 == 0x3ffffff ? 1 + (how & 1) : 1 + (how & 3)) * (how & 4 ? 1 : V3D_MAX_SAMPLES);
			}
			left--;
		}
		taken += takes;
	}
	return taken == c->data->uniforms.count ? read : 0xff;
}
#endif

/* What the GPU does not do for some attachments is put into the fragment program, whose results are lowered (nir_lower_io). `halves`: the
 * attachments that the function gives halves */
static void
lower_targets(nir_shader *s, const struct v3dc_targets *targets, uint32_t halves, struct v3d_fs_key *key)
{
	const uint8_t blended = targets->blended & key->cbufs, logical = targets->logical & key->cbufs;
	const uint8_t normalised = targets->unorm16 | targets->snorm16 | targets->snorm8 | targets->shared | targets->planes | targets->curved;
	struct plane_targets planes = { .targets = targets };
	/* which samples are drawn is said by the function's alpha: not by what blending or a conversion makes of it */
	if (key->sample_alpha_to_coverage && ((blended | logical | normalised) & 1) != 0) {
		NIR_PASS(_, s, nir_lower_alpha_to_coverage, true, NULL);
		key->sample_alpha_to_coverage = false;
	}
	/* before blending, and after the samples are chosen by the function's own */
	if (key->sample_alpha_to_one) {
		if (key->sample_alpha_to_coverage)
			NIR_PASS(_, s, nir_lower_alpha_to_coverage, true, NULL);
		key->sample_alpha_to_coverage = key->sample_alpha_to_one = false;
		NIR_PASS(_, s, nir_shader_intrinsics_pass, alpha_one, nir_metadata_control_flow, NULL);
	}
	if ((targets->planes & blended) != 0)
		NIR_PASS(_, s, nir_shader_intrinsics_pass, keep_to_planes, nir_metadata_control_flow, &planes);
	if (blended != 0) {
		nir_lower_blend_options options = { .scalar_blend_const = true };
		for (unsigned i = 0; i < 8; i++) {
			if (!(blended & (1u << i)))
				continue;               /* its format is none: left as it is */
			const struct v3dc_blend *with = &targets->blends[i];
			options.rt[i].format = blend_format(targets->formats[i]);
			options.rt[i].colormask = 0xf;  /* the GPU leaves out what is not written */
			for (unsigned c = 0; c < 3 && (targets->shared & (1u << i)); c++)
				if (targets->kept[c] & (1u << i)) /* but not of a word that has all */
					options.rt[i].colormask &= ~(1u << c);
			options.rt[i].rgb.func = blend_operation(with->rgb_operation);
			options.rt[i].rgb.src_factor = blend_factor(with->rgb_source);
			options.rt[i].rgb.dst_factor = blend_factor(with->rgb_destination);
			options.rt[i].alpha.func = blend_operation(with->alpha_operation);
			options.rt[i].alpha.src_factor = blend_factor(with->alpha_source);
			options.rt[i].alpha.dst_factor = blend_factor(with->alpha_destination);
		}
		NIR_PASS(_, s, nir_lower_blend, &options);
	}
	if (logical != 0) { /* an operation is for all attachments of a call: one of its own */
		nir_lower_blend_options options = { .logicop_enable = true, .logicop_func = logic_operation(targets->logic) };
		for (unsigned i = 0; i < 8; i++) {
			if (logical & (1u << i)) {
				options.rt[i].format = blend_format(targets->formats[i]);
				options.rt[i].colormask = 0xf;
			}
		}
		NIR_PASS(_, s, nir_lower_blend, &options);
		NIR_PASS(_, s, nir_shader_intrinsics_pass, extend_signs, nir_metadata_control_flow, (void *)targets);
	}
	NIR_PASS(_, s, nir_shader_intrinsics_pass, keep_ten_bits, nir_metadata_control_flow, (void *)targets);
	NIR_PASS(_, s, nir_shader_intrinsics_pass, drop_second, nir_metadata_control_flow, NULL);
	if ((targets->alpha | targets->snorm8) != 0)
		NIR_PASS(_, s, nir_shader_intrinsics_pass, convert_target, nir_metadata_control_flow, (void *)targets);
	if (targets->curved != 0)
		NIR_PASS(_, s, nir_shader_intrinsics_pass, curve_target, nir_metadata_control_flow, (void *)targets);
	if (targets->shared != 0) {
		struct shared_targets shared = { .targets = targets->shared, .halves = (uint8_t)halves };
		NIR_PASS(_, s, nir_shader_intrinsics_pass, share_exponent, nir_metadata_control_flow, &shared);
		/* Mesa's back end reads here how many numbers go to the tile. What nir_lower_io left of the ways to the old variables goes first. */
		NIR_PASS(_, s, nir_remove_dead_derefs);
		nir_foreach_shader_out_variable(variable, s) {
			const int at = variable->data.location - FRAG_RESULT_DATA0;
			if (at >= 0 && at < 8 && variable->data.index == 0 && (targets->shared & (1u << at)))
				variable->type = glsl_uint_type();
		}
	}
	if ((targets->planes & (key->cbufs | s->info.outputs_read >> FRAG_RESULT_DATA0)) != 0) {
		for (unsigned i = 0; i < V3DC_ALPHA_PLACE; i++) {
			if (!(targets->planes & key->cbufs & (1u << i)) || !alpha_apart(targets->formats[i]))
				continue;
			nir_variable *alpha = nir_variable_create(s, nir_var_shader_out, glsl_float_type(), "alpha");
			alpha->data.location = FRAG_RESULT_DATA0 + i + V3DC_ALPHA_PLACE;
			alpha->data.driver_location = planes.alpha_at[i] = s->num_outputs++;
			key->cbufs |= 1u << (i + V3DC_ALPHA_PLACE);
		}
		NIR_PASS(_, s, nir_shader_intrinsics_pass, split_planes, nir_metadata_control_flow, &planes);
		NIR_PASS(_, s, nir_remove_dead_derefs);
		nir_foreach_shader_out_variable(variable, s) {
			const int at = variable->data.location - FRAG_RESULT_DATA0;
			if (at >= 0 && at < 8 && variable->data.index == 0 && (targets->planes & (1u << at)))
				variable->type = glsl_vec4_type();
		}
	}
	key->norm_16 = targets->unorm16 | targets->snorm16;
	key->snorm = targets->snorm16;
}

/* Whether a number is one that a 16-bit float holds as it is, because it comes from the texture unit as one, or is a constant of that kind;
 * adds the textures it comes from. Choosing, clamping to such numbers and signs leave it one; whatever calculates does not. */
static bool
is_half(nir_scalar s, uint32_t wide, unsigned depth, uint32_t *textures)
{
	s = nir_scalar_chase_movs(s);
	if (s.def->bit_size != 32 || depth > 8)
		return false;
	if (nir_scalar_is_const(s)) {
		const float number = (float)nir_scalar_as_float(s);
		return _mesa_half_to_float(_mesa_float_to_half(number)) == number;
	}
	nir_instr *made = nir_def_instr(s.def);
	if (made->type == nir_instr_type_tex) {
		const nir_tex_instr *tex = nir_instr_as_tex(made);
		if (tex->is_shadow || nir_alu_type_get_base_type(tex->dest_type) != nir_type_float || tex->backend_flags >= 32
		    || (wide & 1u << tex->backend_flags) != 0)
			return false;
		switch (tex->op) {
		case nir_texop_tex: case nir_texop_txb: case nir_texop_txl: case nir_texop_txd: case nir_texop_txf: case nir_texop_txf_ms: case nir_texop_tg4:
			*textures |= 1u << tex->backend_flags;
			return true;
		default:
			return false;
		}
	}
	if (made->type == nir_instr_type_phi) {
		nir_foreach_phi_src(from, nir_instr_as_phi(made))
			if (!is_half(nir_get_scalar(from->src.ssa, s.comp), wide, depth + 1, textures))
				return false;
		return true;
	}
	if (made->type != nir_instr_type_alu)
		return false;
	switch (nir_scalar_alu_op(s)) {
	case nir_op_f2f32: {
		/* what the program makes a half of, and a float again (air.c: shortened()): for what is one already that does nothing */
		nir_scalar half = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
		while (nir_scalar_is_alu(half) && (nir_scalar_alu_op(half) == nir_op_u2u16 || nir_scalar_alu_op(half) == nir_op_u2u32))
			half = nir_scalar_chase_movs(nir_scalar_chase_alu_src(half, 0));
		return nir_scalar_is_alu(half) && (nir_scalar_alu_op(half) == nir_op_f2f16 || nir_scalar_alu_op(half) == nir_op_f2f16_rtne)
			&& is_half(nir_scalar_chase_alu_src(half, 0), wide, depth + 1, textures);
	}
	case nir_op_fsat: case nir_op_fneg: case nir_op_fabs:
		return is_half(nir_scalar_chase_alu_src(s, 0), wide, depth + 1, textures);
	case nir_op_fmin: case nir_op_fmax:
		return is_half(nir_scalar_chase_alu_src(s, 0), wide, depth + 1, textures) && is_half(nir_scalar_chase_alu_src(s, 1), wide, depth + 1, textures);
	case nir_op_bcsel:
		return is_half(nir_scalar_chase_alu_src(s, 1), wide, depth + 1, textures) && is_half(nir_scalar_chase_alu_src(s, 2), wide, depth + 1, textures);
	default:
		return false;
	}
}

/* The channels of values that are not known to be numbers of 16 bits: a word for each value of the function, by its index */
struct not_halves {
	uint32_t *channels;
	uint32_t wide;          /* the textures whose numbers come back in 32 bits a channel */
};

static bool
known_half(const struct not_halves *n, nir_scalar s)
{
	return s.def->bit_size == 32 && (n->channels[s.def->index] & 1u << s.comp) == 0;
}

/* Whether one channel of an operation is a half, by what is said of its operands so far. Each of these comes out of 16 bits, or gives one of its
 * operands as it is or with another sign, or a whole number that a half holds. What calculates gives none, not even a product with a power
 * of two: the least halves have fewer digits, and the greatest one is soon passed. */
static bool
gives_half(const struct not_halves *n, nir_scalar s)
{
	switch (nir_scalar_alu_op(s)) {
	case nir_op_f2f32:
		return nir_src_bit_size(nir_def_as_alu(s.def)->src[0].src) == 16;
	case nir_op_b2f32: case nir_op_fsign:
		return true;
	case nir_op_mov: case nir_op_fsat: case nir_op_fneg: case nir_op_fabs: case nir_op_ffloor: case nir_op_fceil: case nir_op_ftrunc:
	case nir_op_fround_even:
		return known_half(n, nir_scalar_chase_alu_src(s, 0));
	case nir_op_fmin: case nir_op_fmax:
		return known_half(n, nir_scalar_chase_alu_src(s, 0)) && known_half(n, nir_scalar_chase_alu_src(s, 1));
	case nir_op_bcsel:
		return known_half(n, nir_scalar_chase_alu_src(s, 1)) && known_half(n, nir_scalar_chase_alu_src(s, 2));
	default:
		return nir_op_is_vec(nir_scalar_alu_op(s)) && known_half(n, nir_scalar_chase_alu_src(s, s.comp));
	}
}

static uint32_t
channels_not_half(const struct not_halves *n, nir_instr *instr, nir_def *def)
{
	const uint32_t all = BITFIELD_MASK(def->num_components);
	uint32_t not = 0;
	if (def->bit_size != 32)
		return all;
	switch (instr->type) {
	case nir_instr_type_load_const:
		for (unsigned c = 0; c < def->num_components; c++) {
			const uint32_t bits = nir_instr_as_load_const(instr)->value[c].u32;
			not |= fui(_mesa_half_to_float(_mesa_float_to_half(uif(bits)))) != bits ? 1u << c : 0;
		}
		return not;
	case nir_instr_type_tex: {
		/* two channels to a word, unless the texture is one of 32 bits; what a comparison gives always (Mesa's lower_tex_packing_cb()) */
		const nir_tex_instr *tex = nir_instr_as_tex(instr);
		if (nir_alu_type_get_base_type(tex->dest_type) != nir_type_float || tex->backend_flags >= 32
		    || (!tex->is_shadow && (n->wide & 1u << tex->backend_flags) != 0))
			return all;
		switch (tex->op) {
		case nir_texop_tex: case nir_texop_txb: case nir_texop_txl: case nir_texop_txd: case nir_texop_txf: case nir_texop_txf_ms: case nir_texop_tg4:
			return 0;
		default:
			return all;
		}
	}
	case nir_instr_type_phi:
		nir_foreach_phi_src(from, nir_instr_as_phi(instr))
			not |= n->channels[from->src.ssa->index];
		return not;
	case nir_instr_type_alu:
		for (unsigned c = 0; c < def->num_components; c++)
			not |= gives_half(n, nir_get_scalar(def, c)) ? 0 : 1u << c;
		return not;
	default:
		return all;
	}
}

/* What a number was before it was rounded to 16 bits and made one of 32 again (air.c: as_short()); false: it does not come from there */
static bool
before_rounding(nir_scalar s, nir_scalar *before)
{
	s = nir_scalar_chase_movs(s);
	if (!nir_scalar_is_alu(s) || nir_scalar_alu_op(s) != nir_op_f2f32)
		return false;
	s = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
	while (nir_scalar_is_alu(s) && (nir_scalar_alu_op(s) == nir_op_u2u16 || nir_scalar_alu_op(s) == nir_op_u2u32))
		s = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
	if (!nir_scalar_is_alu(s) || (nir_scalar_alu_op(s) != nir_op_f2f16 && nir_scalar_alu_op(s) != nir_op_f2f16_rtne))
		return false;
	*before = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
	return before->def->bit_size == 32;
}

/* Leaves out the rounding to 16 bits where the number is one of 16 bits already. Mesa does it only where it sees the 16 bits themselves, and
 * not behind a choice, a clamp or a loop. */
static bool
spare_roundings(nir_shader *s, uint32_t wide)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool any = false;
	nir_foreach_block(block, impl)
		nir_foreach_instr(instr, block)
			any |= instr->type == nir_instr_type_alu && (nir_instr_as_alu(instr)->op == nir_op_f2f16 || nir_instr_as_alu(instr)->op == nir_op_f2f16_rtne);
	if (!any)
		return false;           /* it rounds nothing, as most functions */
	nir_index_ssa_defs(impl);
	struct not_halves n = { .channels = calloc(impl->ssa_alloc + 1, sizeof(*n.channels)), .wide = wide };
	if (n.channels == NULL)
		return false;
	/* At first all is taken for a half, until something else is found: so a number that a loop only hands on to its next round can be one.
	 * A channel only ever goes from the one to the other, so this ends. */
	for (bool more = true; more;) {
		more = false;
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				nir_def *def = nir_instr_def(instr);
				const uint32_t not = def != NULL ? channels_not_half(&n, instr, def) : 0;
				if (def != NULL && (not & ~n.channels[def->index]) != 0) {
					n.channels[def->index] |= not;
					more = true;
				}
			}
		}
	}
	any = false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			if (instr->type != nir_instr_type_alu || nir_instr_as_alu(instr)->op != nir_op_f2f32)
				continue;
			nir_def *def = nir_instr_def(instr);
			nir_scalar parts[NIR_MAX_VEC_COMPONENTS];
			bool some = false;
			for (unsigned c = 0; c < def->num_components; c++) {
				nir_scalar before;
				parts[c] = nir_get_scalar(def, c);
				if (before_rounding(parts[c], &before) && known_half(&n, before)) {
					parts[c] = before;
					some = true;
				}
			}
			if (!some)
				continue;
			nir_builder b = nir_builder_at(nir_after_instr(instr));
			nir_def_rewrite_uses_after(def, nir_vec_scalars(&b, parts, def->num_components));
			any = true;
		}
	}
	free(n.channels);
	return nir_progress(any, impl, nir_metadata_control_flow);
}

/* Of the attachments of 8 bits a channel, those that the program may give 16-bit floats: all that it writes there is_half(), some of it
 * out of a texture (for one flat colour it is no gain), and it does not read there, which would be in 16 bits too. And only where it gives all
 * four channels: 16-bit floats go to the tile in pairs, and beside a single one Mesa's compiler sends whatever a register holds. Adds the
 * textures. */
static uint8_t
halved_targets(nir_shader *s, const struct v3dc_targets *targets, uint32_t wide, uint32_t *textures)
{
	uint8_t written = 0, not = 0;
	uint32_t from[8] = { 0 };
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *io = nir_instr_as_intrinsic(instr);
			if (io->intrinsic != nir_intrinsic_store_output && io->intrinsic != nir_intrinsic_load_output)
				continue;
			const unsigned location = nir_intrinsic_io_semantics(io).location;
			if (location < FRAG_RESULT_DATA0 || location > FRAG_RESULT_DATA7)
				continue;
			const unsigned i = location - FRAG_RESULT_DATA0;
			if (io->intrinsic == nir_intrinsic_load_output || !(targets->unorm8 & 1u << i)) {
				not |= 1u << i;
				continue;
			}
			written |= 1u << i;
			if (io->src[0].ssa->num_components != 4 || nir_intrinsic_write_mask(io) != 0xf) {
				not |= 1u << i;
				continue;
			}
			for (unsigned c = 0; c < 4; c++)
				if (!is_half(nir_get_scalar(io->src[0].ssa, c), wide, 0, &from[i]))
					not |= 1u << i;
		}
	}
	for (unsigned i = 0; i < 8; i++) {
		if (from[i] == 0)
			not |= 1u << i;
		if ((written & ~not & 1u << i) != 0)
			*textures |= from[i];
	}
	return written & ~not;
}

/* ---- a fragment function's other way: tidied, and with short branches worked out both ways ---- */

enum { TIDIED_VALUES = 8192, AHEAD_BYTES = 4096 };

/* What an array of the function's own is a copy of: so many bytes on from the start of a constant buffer */
struct copied {
	uint32_t buffer;
	int64_t from;
	const nir_intrinsic_instr *load;
};

/* Whether `variable` gets its words at the function's start, each at most once and from its own place in one constant buffer, the last one among them, and is
 * only read after that */
static bool
is_copied(nir_shader *s, const nir_variable *variable, struct copied *copied)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	*copied = (struct copied){ 0 };
	if (!glsl_type_is_array(variable->type) || glsl_get_array_element(variable->type) != glsl_uint_type() || glsl_get_length(variable->type) == 0)
		return false;
	const unsigned words = glsl_get_length(variable->type);
	BITSET_WORD *stored = calloc(BITSET_WORDS(words), sizeof(BITSET_WORD));
	bool good = stored != NULL, reads = false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (!good)
				break;
			if (instr->type == nir_instr_type_deref) {
				/* (an address that something else has than a load and a store could be read and written anywhere) */
				nir_deref_instr *deref = nir_instr_as_deref(instr);
				if (nir_deref_instr_get_variable(deref) != variable)
					continue;
				nir_foreach_use_including_if(use, &deref->def) {
					nir_instr *user = nir_src_is_if(use) ? NULL : nir_src_use_instr(use);
					if (user != NULL && user->type == nir_instr_type_deref && deref->deref_type == nir_deref_type_var
					    && nir_instr_as_deref(user)->deref_type == nir_deref_type_array)
						continue;
					nir_intrinsic_instr *io = user != NULL && user->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(user) : NULL;
					good &= io != NULL && deref->deref_type == nir_deref_type_array
						&& (io->intrinsic == nir_intrinsic_load_deref || (io->intrinsic == nir_intrinsic_store_deref && use == &io->src[0]));
				}
				continue;
			}
			nir_intrinsic_instr *io = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (io == NULL || (io->intrinsic != nir_intrinsic_load_deref && io->intrinsic != nir_intrinsic_store_deref)
			    || nir_deref_instr_get_variable(nir_src_as_deref(io->src[0])) != variable)
				continue;
			good &= !(nir_intrinsic_access(io) & ACCESS_VOLATILE);
			if (io->intrinsic == nir_intrinsic_load_deref) {
				reads = true;
				continue;
			}
			const nir_deref_instr *deref = nir_src_as_deref(io->src[0]);
			const nir_scalar value = nir_scalar_chase_movs(nir_get_scalar(io->src[1].ssa, 0));
			const nir_intrinsic_instr *load = nir_scalar_is_intrinsic(value) ? nir_def_as_intrinsic(value.def) : NULL;
			good &= !reads && block == nir_start_block(impl) && deref->deref_type == nir_deref_type_array && nir_src_is_const(deref->arr.index)
				&& load != NULL && load->intrinsic == nir_intrinsic_load_ubo && load->def.bit_size == 32 && nir_src_is_const(load->src[0])
				&& nir_src_is_const(load->src[1]) && nir_src_as_uint(load->src[0]) < V3DC_PLACES;
			if (!good)
				continue;
			const uint64_t word = nir_src_as_uint(deref->arr.index);
			const int64_t from = (int64_t)nir_src_as_uint(load->src[1]) + 4 * value.comp - 4 * (int64_t)word;
			good = word < words && from >= 0 && !BITSET_TEST(stored, word)
				&& (copied->load == NULL || (copied->buffer == nir_src_as_uint(load->src[0]) && copied->from == from));
			if (good)
				BITSET_SET(stored, word);
			*copied = (struct copied){ .buffer = (uint32_t)nir_src_as_uint(load->src[0]), .from = from, .load = load };
		}
	}
	/* (up to the last word the buffer has memory, since the function read that) */
	good = good && reads && copied->load != NULL && BITSET_TEST(stored, words - 1);
	free(stored);
	return good;
}

/* An array that is a copy of a part of a constant buffer is read there. As an array at a place that only the thread knows it would be put aside in memory:
 * each pixel of SwiftUI's blur (filter_blur_fragment) wrote 24 numbers there first, to read three for each two pixels that it looks up. */
static bool
copies_of_buffers(nir_shader *s)
{
	bool progress = false;
	nir_foreach_function_temp_variable(variable, nir_shader_get_entrypoint(s)) {
		struct copied copied;
		if (!is_copied(s, variable, &copied))
			continue;
		nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
			nir_foreach_instr_safe(instr, block) {
				nir_intrinsic_instr *io = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
				if (io == NULL || (io->intrinsic != nir_intrinsic_load_deref && io->intrinsic != nir_intrinsic_store_deref)
				    || nir_deref_instr_get_variable(nir_src_as_deref(io->src[0])) != variable)
					continue;
				if (io->intrinsic == nir_intrinsic_store_deref) {
					nir_instr_remove(instr);
					continue;
				}
				nir_builder b = nir_builder_at(nir_before_instr(instr));
				nir_def *index = nir_u2u32(&b, nir_src_as_deref(io->src[0])->arr.index.ssa);
				nir_intrinsic_instr *load = nir_instr_as_intrinsic(nir_instr_clone(s, &copied.load->instr));
				load->num_components = 1;
				nir_def_init(&load->instr, &load->def, 1, 32);
				load->src[0] = nir_src_for_ssa(nir_imm_int(&b, (int)copied.buffer));
				load->src[1] = nir_src_for_ssa(nir_iadd_imm(&b, nir_imul_imm(&b, index, 4), copied.from));
				nir_intrinsic_set_align(load, 4, 0);
				nir_builder_instr_insert(&b, &load->instr);
				nir_def_replace(&io->def, &load->def);
			}
		}
		progress = true;
	}
	return nir_progress(progress, nir_shader_get_entrypoint(s), nir_metadata_control_flow);
}

/* The same number without a cut to 8 or 16 bits, which goes into `mask`: 0 if there is none */
static nir_scalar
without_cut(nir_scalar s, uint64_t *mask)
{
	s = nir_scalar_chase_movs(s);
	*mask = 0;
	if (!nir_scalar_is_alu(s) || nir_scalar_alu_op(s) != nir_op_iand || s.def->bit_size != 32)
		return s;
	const nir_scalar by = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 1));
	if (!nir_scalar_is_const(by) || (nir_scalar_as_uint(by) != 0xff && nir_scalar_as_uint(by) != 0xffff))
		return s;
	*mask = nir_scalar_as_uint(by);
	return nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0));
}

/* Whether a loop that counts from `start` in steps of `step` leaves by one of its own conditions before the count passes `mask`: some branch that each round
 * comes to compares the count (`phi`), or the next one (`next`), with a number, and one of its ways leaves. */
static bool
ends_before(nir_loop *loop, nir_scalar phi, nir_scalar next, uint64_t start, uint64_t step, uint64_t mask)
{
	enum { ROUNDS = 64 };           /* no longer loop is written out */
	foreach_list_typed(nir_cf_node, node, node, &loop->body) {
		if (node->type != nir_cf_node_if)
			continue;
		nir_if *branch = nir_cf_node_as_if(node);
		const bool then_leaves = nir_block_ends_in_break(nir_if_last_then_block(branch)) && nir_if_first_then_block(branch) == nir_if_last_then_block(branch);
		const bool else_leaves = nir_block_ends_in_break(nir_if_last_else_block(branch)) && nir_if_first_else_block(branch) == nir_if_last_else_block(branch);
		const nir_scalar condition = nir_scalar_chase_movs(nir_get_scalar(branch->condition.ssa, 0));
		if (then_leaves == else_leaves || !nir_scalar_is_alu(condition) || nir_op_infos[nir_scalar_alu_op(condition)].num_inputs != 2)
			continue;
		const nir_scalar limit = nir_scalar_chase_movs(nir_scalar_chase_alu_src(condition, 1));
		uint64_t cut;
		const nir_scalar plain = nir_scalar_chase_movs(nir_scalar_chase_alu_src(condition, 0)), count = without_cut(plain, &cut);
		const bool of_next = nir_scalar_equal(plain, next), of_this = nir_scalar_equal(count, phi) && (cut == 0 || cut == mask);
		if (!nir_scalar_is_const(limit) || (!of_next && !of_this))
			continue;
		const uint64_t to = nir_scalar_as_uint(limit);
		uint64_t now = start;
		for (unsigned round = 0; round < ROUNDS && now + step <= mask; round++, now += step) {
			const uint64_t x = of_next ? now + step : now;
			bool holds;
			switch (nir_scalar_alu_op(condition)) {
			case nir_op_ieq: holds = x == to; break;
			case nir_op_ine: holds = x != to; break;
			case nir_op_ult: holds = x < to; break;
			case nir_op_uge: holds = x >= to; break;
			case nir_op_ilt: holds = (int64_t)x < (int32_t)to; break;
			case nir_op_ige: holds = (int64_t)x >= (int32_t)to; break;
			default: return false;
			}
			if (holds == then_leaves)
				return true;
		}
	}
	return false;
}

/* A loop that counts in 8 or 16 bits: the count is cut to these after each step, and a loop with a cut in it is none for Mesa that it could write out. Where
 * the count ends before it would be cut, the cut goes. */
static bool
count_plainly(nir_shader *s)
{
	bool progress = false;
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_foreach_block(block, impl) {
		if (block->cf_node.parent->type != nir_cf_node_loop || !nir_cf_node_is_first(&block->cf_node))
			continue;
		nir_loop *loop = nir_cf_node_as_loop(block->cf_node.parent);
		nir_block *before = nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node));
		nir_foreach_phi(phi, block) {
			if (phi->def.num_components != 1 || phi->def.bit_size != 32 || exec_list_length(&phi->srcs) != 2)
				continue;
			nir_scalar start = { 0 }, next = { 0 };
			nir_foreach_phi_src(from, phi)
				*(from->pred == before ? &start : &next) = nir_scalar_chase_movs(nir_get_scalar(from->src.ssa, 0));
			if (start.def == NULL || next.def == NULL || !nir_scalar_is_const(start))
				continue;
			uint64_t mask, again;
			const nir_scalar sum = without_cut(next, &mask), this = nir_get_scalar(&phi->def, 0);
			if (mask == 0 || nir_scalar_as_uint(start) > mask || !nir_scalar_is_alu(sum) || nir_scalar_alu_op(sum) != nir_op_iadd || sum.def->bit_size != 32)
				continue;
			const nir_scalar step = nir_scalar_chase_movs(nir_scalar_chase_alu_src(sum, 1)), added = without_cut(nir_scalar_chase_alu_src(sum, 0), &again);
			if (!nir_scalar_is_const(step) || nir_scalar_as_uint(step) == 0 || !nir_scalar_equal(added, this) || (again != 0 && again != mask)
			    || !ends_before(loop, this, next, nir_scalar_as_uint(start), nir_scalar_as_uint(step), mask))
				continue;
			/* the count is never more than `mask`, and neither is the next one */
			nir_foreach_use_safe(use, &phi->def) {
				nir_alu_instr *cut = nir_src_use_instr(use)->type == nir_instr_type_alu ? nir_instr_as_alu(nir_src_use_instr(use)) : NULL;
				uint64_t by = 0;
				if (cut != NULL && cut->def.num_components == 1 && nir_scalar_equal(without_cut(nir_get_scalar(&cut->def, 0), &by), this) && by == mask)
					nir_def_rewrite_uses(&cut->def, &phi->def);
			}
			nir_builder b = nir_builder_at(nir_after_instr(nir_def_instr(next.def)));
			if (next.def->num_components == 1)
				nir_def_rewrite_uses(next.def, nir_mov_scalar(&b, sum));
			progress = true;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* What becomes of loops: they stay, short ones are written out, or long ones go on in groups of rounds as well. A loop in groups is never written out afterwards: groups come when
 * all that will be known of the function is known. */
enum rounds { AS_LOOPS, WRITTEN_OUT, IN_GROUPS };

/* What follows from the numbers that a function has, and its short loops written out, as Mesa's compiler does it later. Meanwhile what is no number counts as one
 * that matters, or some of Core Animation's glass has other pixels where one comes up on the way: right by Metal's fast rules, but another picture. */
static void
settle(nir_shader *nir, enum rounds rounds, struct held *held)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(nir);
	bool cared = false;             /* the function says so itself, somewhere: then it stays so for all of it */
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			nir_alu_instr *alu = instr->type == nir_instr_type_alu ? nir_instr_as_alu(instr) : NULL;
			if (alu == NULL)
				continue;
			cared |= nir_alu_instr_is_nan_preserve(alu);
			alu->fp_math_ctrl |= nir_op_valid_fp_math_ctrl(alu->op, nir_fp_preserve_nan);
		}
	}
	bool progress = true;
	for (int round = 0; progress && round < 16; round++) {
		progress = false;
		NIR_PASS(progress, nir, nir_opt_copy_prop);
		NIR_PASS(progress, nir, nir_opt_remove_phis);
		NIR_PASS(progress, nir, nir_opt_dce);
		if (held != NULL)
			arguments_hold(nir, held);
		NIR_PASS(progress, nir, nir_opt_constant_folding);
		NIR_PASS(progress, nir, nir_opt_algebraic);
		NIR_PASS(progress, nir, nir_opt_dead_cf);
		NIR_PASS(progress, nir, nir_opt_cse);
		if (rounds != AS_LOOPS) {
			nir->most_in_group = rounds == IN_GROUPS ? 0 : 1;
			NIR_PASS(progress, nir, nir_opt_loop_unroll);
			nir->most_in_group = 0;
		}
	}
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (!cared && instr->type == nir_instr_type_alu)
				nir_instr_as_alu(instr)->fp_math_ctrl &= ~(uint32_t)nir_fp_preserve_nan;
		}
	}
}

static bool
calculates_floats(const nir_instr *instr, const void *data)
{
	return instr->type == nir_instr_type_alu && nir_alu_type_get_base_type(nir_op_infos[nir_instr_as_alu(instr)->op].output_type) == nir_type_float;
}

/* From here on no float is calculated in another order or grouping than it is now, and what is no number, infinite or a zero with a sign stays what it is. A kernel's second program, for known arguments, takes over from the general one in the middle of
 * an app's work and has to leave the same bits: both come through here with the same function, and the arguments are put in after it. What the general programs lose by it is next to nothing: some 2 %
 * of the kernels are others, 0.06 % longer altogether. */
static void
as_it_is(nir_shader *nir, struct held *held, bool roots)
{
	bool progress = true;
	for (int round = 0; progress && round < 16; round++) { /* (what settle() leaves while it cares for what is no number) */
		progress = false;
		NIR_PASS(progress, nir, nir_lower_alu_to_scalar, calculates_floats, NULL);
		NIR_PASS(progress, nir, nir_opt_copy_prop);
		NIR_PASS(progress, nir, nir_opt_algebraic);
		NIR_PASS(progress, nir, nir_opt_constant_folding);
		NIR_PASS(progress, nir, nir_opt_copy_prop);
		NIR_PASS(progress, nir, nir_opt_dce);
		NIR_PASS(progress, nir, nir_opt_cse);
	}
	if (roots)
		NIR_PASS(_, nir, divide_by_roots);
	nir_foreach_function_impl(impl, nir) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type == nir_instr_type_alu)
					nir_instr_as_alu(instr)->fp_math_ctrl |= nir_op_valid_fp_math_ctrl(nir_instr_as_alu(instr)->op, nir_fp_no_fast_math);
			}
		}
	}
	arguments_ways(nir, held);
	arguments_loops(nir);
}

static void
with_arguments(nir_shader *nir, const struct v3dc_options *options, bool rounds, struct v3dc_kernel *out, struct held *held)
{
	if (options->known_count != 0)
		out->known_used = arguments_known(nir, options, held);
	if (nir->most_workgroups[0] != 0) { /* the limits for a picture's edge that no thread of the grid comes to */
		NIR_PASS(_, nir, places_within, false);
		NIR_PASS(_, nir, nir_opt_copy_prop);
		NIR_PASS(_, nir, nir_opt_constant_folding);
		NIR_PASS(_, nir, nir_opt_dead_cf);
		NIR_PASS(_, nir, nir_opt_remove_phis);
		NIR_PASS(_, nir, nir_opt_dce);
	}
	if (options->known_count != 0 && (options->allowed & V3DC_ROUNDS_AS_WRITTEN) == 0)
		NIR_PASS(_, nir, count_by_trying);
	if (options->known_count != 0 || rounds)
		settle(nir, rounds ? IN_GROUPS : AS_LOOPS, options->known_count != 0 ? held : NULL);
	if (options->known_count != 0)
		arguments_loops(nir);
}

/* What is read of a buffer in one way of a branch only can be read before the branch, and then both ways, if they are short, are worked out and one
 * is taken: no jump, and no three empty instructions after it. That is right where the bytes are there. They are where the function reads the same
 * buffer further on in any case, and so they may be anywhere before that. What lies beyond is read ahead too if `beyond` is given, which gets the places:
 * whoever draws has to look whether the GPU has memory there (v3dc_pipeline.fragment_ahead). Not of the buffers `optional`, a bit each: one that is not set
 * is at 0, and the branch is the function's own look at that. false: there is nothing to read ahead. */
static bool
read_ahead(nir_shader *s, uint32_t optional, struct v3dc_ahead *beyond)
{
	uint32_t certain[32] = { 0 };
	bool any = false;
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	for (int round = 0; round < 2; round++) {
		nir_foreach_block(block, impl) {
			const bool always = block->cf_node.parent == &impl->cf_node;
			nir_foreach_instr(instr, block) {
				nir_intrinsic_instr *load = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
				if (load == NULL || load->intrinsic != nir_intrinsic_load_ubo || !nir_src_is_const(load->src[0]) || !nir_src_is_const(load->src[1])
				    || nir_src_as_uint(load->src[0]) > 31 || nir_src_as_uint(load->src[1]) > AHEAD_BYTES)
					continue;
				const uint32_t buffer = nir_src_as_uint(load->src[0]);
				const uint32_t end = (uint32_t)nir_src_as_uint(load->src[1]) + load->def.num_components * load->def.bit_size / 8;
				if (always && round == 0)
					certain[buffer] = MAX2(certain[buffer], end);
				if (always || round == 0)
					continue;
				if (end > certain[buffer] && buffer != AIR_TABLES) {
					if (beyond == NULL || buffer >= V3DC_PLACES || (optional >> buffer & 1) != 0)
						continue;
					beyond->buffers |= 1u << buffer;
					beyond->ends[buffer] = MAX2(beyond->ends[buffer], (uint16_t)end);
				}
				any = true;
				nir_intrinsic_set_access(load, nir_intrinsic_access(load) | ACCESS_CAN_SPECULATE);
			}
		}
	}
	return any;
}

/* Mesa's compiler for the GPU is made once, and then only read */
static const struct v3d_compiler *
compiler_for(uint32_t gpu_patch, struct v3d_device_info *device)
{
	pthread_mutex_lock(&one);
	static const struct v3d_compiler *shared;
	static struct v3d_device_info shared_device;
	if (shared == NULL || shared_device.rev != gpu_patch) {
		/* one GPU a machine: a second compiler would be for a tool that asks for two, and the first is not freed, since
		 * another thread may be compiling with it */
		static struct v3d_device_info devices[4];
		static unsigned made;
		struct v3d_device_info *kept = &devices[made < 3 ? made++ : 3];
		*kept = air_device;
		kept->rev = gpu_patch;
		shared = v3d_compiler_init(kept, 0);
		shared_device = *kept;
	}
	const struct v3d_compiler *compiler = shared;
	*device = shared_device;
	pthread_mutex_unlock(&one);
	return compiler;
}

/* The fragment function of a pipeline that has none: it draws into the depth and the stencil, and leaves the colours as they are */
static void
no_fragments(struct air_function *function)
{
	memset(function, 0, sizeof(*function));
	memset(function->units, 0xff, sizeof(function->units));
	function->stage = MESA_SHADER_FRAGMENT;
	snprintf(function->name, sizeof(function->name), "no function");
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_FRAGMENT, &air_options, "no function");
	function->nir = b.shader;
}

/* v3dc_options.covers: what the vertices of a function of a tile say, corner after corner of a triangle twice as wide and as high as the viewport, whose
 * upper left corner is its own */
static void
covers_all(struct air_function *function)
{
	memset(function, 0, sizeof(*function));
	memset(function->units, 0xff, sizeof(function->units));
	function->stage = MESA_SHADER_VERTEX;
	snprintf(function->name, sizeof(function->name), "the whole picture");
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_VERTEX, &air_options, "the whole picture");
	nir_def *corner = nir_load_vertex_id(&b), *low = nir_imm_float(&b, -1), *high = nir_imm_float(&b, 1);
	nir_variable *position = nir_create_variable_with_location(b.shader, nir_var_shader_out, VARYING_SLOT_POS, glsl_vec4_type());
	nir_store_var(&b, position, nir_vec4(&b, nir_bcsel(&b, nir_ieq_imm(&b, corner, 1), nir_imm_float(&b, 3), low),
					     nir_bcsel(&b, nir_ieq_imm(&b, corner, 2), nir_imm_float(&b, -3), high), nir_imm_float(&b, 0), high), 0xf);
	function->nir = b.shader;
}

static bool
hands_distances(const struct air_link *vertex)
{
	for (unsigned i = 0; i < vertex->count; i++) {
		if (strncmp(vertex->names[i], AIR_CLIP_NAME, strlen(AIR_CLIP_NAME)) == 0)
			return true;
	}
	return false;
}

static bool
gives_colours_only(nir_shader *s)
{
	nir_foreach_shader_out_variable(variable, s)
		if (variable->data.location < FRAG_RESULT_DATA0)
			return false;
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			const nir_intrinsic_op op = nir_instr_as_intrinsic(instr)->intrinsic;
			if (op == nir_intrinsic_demote || op == nir_intrinsic_demote_if || op == nir_intrinsic_terminate || op == nir_intrinsic_terminate_if)
				return false;
		}
	}
	return true;
}

/* What is beyond a plane that the vertex function gives the distance from ([[clip_distance]]) is not drawn. The GPU cuts primitives off
 * at the planes of the view alone, so the fragment program does it: before everything else, where a distance is below 0; in a pass of
 * four samples a pixel for each sample, as if the primitive ended there. */
static void
cut_off(nir_shader *s, const struct air_link *vertex, unsigned samples, uint8_t off)
{
	nir_builder b = nir_builder_at(nir_before_impl(nir_shader_get_entrypoint(s)));
	nir_def *beyond[4] = { NULL };  /* for each sample, or for the pixel */
	const unsigned places = samples == 4 ? 4 : 1;
	for (unsigned i = 0; i < vertex->count; i++) {
		if (strncmp(vertex->names[i], AIR_CLIP_NAME, strlen(AIR_CLIP_NAME)) != 0)
			continue;
		const char *which = vertex->names[i] + strlen(AIR_CLIP_NAME);
		if (which[0] == AIR_CLIP_KNOWN && (off >> (which[1] - '0') & 1) != 0) /* (there are eight) */
			continue;
		nir_variable *distance = nir_create_variable_with_location(s, nir_var_shader_in, VARYING_SLOT_VAR0 + vertex->places[i] / 4, glsl_float_type());
		distance->data.location_frac = vertex->places[i] % 4;
		distance->data.interpolation = INTERP_MODE_SMOOTH;
		for (unsigned k = 0; k < places; k++) {
			nir_def *at = places == 1 ? nir_load_var(&b, distance)
				: nir_interp_deref_at_sample(&b, 1, 32, &nir_build_deref_var(&b, distance)->def, nir_imm_int(&b, (int)k));
			nir_def *out = nir_flt_imm(&b, at, 0);
			beyond[k] = beyond[k] == NULL ? out : nir_ior(&b, beyond[k], out);
		}
	}
	if (beyond[0] == NULL)
		return;
	if (places == 1) {
		nir_demote_if(&b, beyond[0]);
	} else {
		nir_def *mask = nir_imm_int(&b, 0);
		for (unsigned k = 0; k < places; k++)
			mask = nir_ior(&b, mask, nir_bcsel(&b, beyond[k], nir_imm_int(&b, 1 << k), nir_imm_int(&b, 0)));
		nir_demote_samples(&b, mask);
	}
	s->info.fs.uses_discard = true;
}

/* The samples that a fragment covers in a pass of one a pixel: Metal says that it is the first; the GPU has four in any case, all of
 * them covered. What the function gives back leaves the pixel out if the first is not in it. */
static bool
one_sample(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	if (io->intrinsic == nir_intrinsic_load_sample_mask_in) {
		b->cursor = nir_after_instr(&io->instr);
		nir_def *one = nir_b2i32(b, nir_ine_imm(b, &io->def, 0));
		nir_def_rewrite_uses_after(&io->def, one);
		return true;
	}
	if (io->intrinsic != nir_intrinsic_store_output || nir_intrinsic_io_semantics(io).location != FRAG_RESULT_SAMPLE_MASK)
		return false;
	b->cursor = nir_before_instr(&io->instr);
	nir_demote_if(b, nir_ieq_imm(b, nir_iand_imm(b, io->src[0].ssa, 1), 0));
	nir_instr_remove(&io->instr);
	b->shader->info.fs.uses_discard = true;
	return true;
}

/* Where a sample of a function that knows two lies: in the middle between the two of the GPU's, a quarter and three eighths, three quarters and five
 * eighths. What the function takes at its own sample is taken there too, not at the one of the GPU's that it runs for: functions compare the two. */
static nir_def *
middle_of_pair(nir_builder *b, nir_def *sample)
{
	nir_def *right = nir_i2f32(b, nir_iand_imm(b, sample, 1));
	return nir_vec2(b, nir_fadd_imm(b, nir_fmul_imm(b, right, 0.5), 0.25), nir_fadd_imm(b, nir_fmul_imm(b, right, 0.25), 0.375));
}

/* How many samples a pixel of the pass has, and where in it a sample lies, which the translator leaves open. The places are the GPU's own,
 * and those that the device tells (getDefaultSamplePositions). */
static bool
place_samples(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	const uint32_t samples = *(const uint32_t *)data;
	const bool four = samples == 4;
	nir_def *is;
	b->cursor = nir_before_instr(&io->instr);
	if (io->intrinsic == nir_intrinsic_load_rasterization_samples_amd) {
		is = nir_imm_int(b, (int)samples);
	} else if (io->intrinsic == nir_intrinsic_load_sample_pos_from_id && samples == 2) {
		is = middle_of_pair(b, io->src[0].ssa);
	} else if (io->intrinsic == nir_intrinsic_load_barycentric_sample && samples == 2) {
		is = nir_load_barycentric_at_offset(b, 32, nir_fadd_imm(b, middle_of_pair(b, nir_load_sample_id(b)), -0.5), .interp_mode = nir_intrinsic_interp_mode(io));
	} else if (io->intrinsic == nir_intrinsic_load_sample_pos_from_id && !four) {
		is = nir_imm_vec2(b, 0.5f, 0.5f);
	} else if (io->intrinsic == nir_intrinsic_load_sample_pos_from_id) {
		/* along x 3, 7, 1 and 5 eighths of a pixel, along y 1, 3, 5 and 7 */
		nir_def *sample = nir_iand_imm(b, io->src[0].ssa, 3), *half = nir_iand_imm(b, sample, 2);
		nir_def *x = nir_iand_imm(b, nir_isub(b, nir_iadd_imm(b, nir_ishl_imm(b, sample, 2), 3), half), 7);
		nir_def *y = nir_iadd_imm(b, nir_ishl_imm(b, sample, 1), 1);
		is = nir_fmul_imm(b, nir_i2f32(b, nir_vec2(b, x, y)), 0.125);
	} else {
		return false;
	}
	nir_def_rewrite_uses(&io->def, is);
	nir_instr_remove(&io->instr);
	return true;
}

/* Where the fragment is, for a program that runs for each sample: Metal says the middle of the pixel to each, and the GPU where the sample
 * lies. Functions made from SPIR-V add the sample's own place to it, and with both they would look into the pixel beside. */
static bool
middle_of_pixel(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	if ((io->intrinsic != nir_intrinsic_load_input && io->intrinsic != nir_intrinsic_load_interpolated_input)
	    || nir_intrinsic_io_semantics(io).location != VARYING_SLOT_POS)
		return false;
	b->cursor = nir_after_instr(&io->instr);
	nir_def *parts[4], *by[2];
	assert(nir_intrinsic_component(io) == 0 && io->def.num_components == 4);
	for (unsigned c = 0; c < 2; c++) {
		nir_def *own = nir_channel(b, &io->def, c);
		parts[c] = nir_fadd_imm(b, nir_ffloor(b, own), 0.5);
		by[c] = nir_fsub(b, parts[c], own);
	}
	/* the depth and w are the sample's as well: back to the middle along their slopes */
	for (unsigned c = 2; c < 4; c++) {
		nir_def *own = nir_channel(b, &io->def, c);
		parts[c] = nir_fadd(b, own, nir_fadd(b, nir_fmul(b, nir_ddx(b, own), by[0]), nir_fmul(b, nir_ddy(b, own), by[1])));
	}
	nir_def_rewrite_uses_after(&io->def, nir_vec(b, parts, 4));
	return true;
}

/* A point whose size is nothing, or less, is not drawn, which programs use to hide one: the GPU draws a pixel for it, or the size without its sign.
 * So its vertex goes far outside. The translator stores what a function gives back in one place, the position and the size in the same block. */
static bool
hide_points(nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_builder b = nir_builder_create(impl);
	bool changed = false;
	nir_foreach_block(block, impl) {
		nir_intrinsic_instr *place = NULL, *size = NULL;
		nir_foreach_instr(instr, block) {
			nir_intrinsic_instr *io = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (io == NULL || io->intrinsic != nir_intrinsic_store_deref || !nir_deref_mode_is(nir_src_as_deref(io->src[0]), nir_var_shader_out))
				continue;
			const nir_variable *into = nir_deref_instr_get_variable(nir_src_as_deref(io->src[0]));
			place = into->data.location == VARYING_SLOT_POS ? io : place;
			size = into->data.location == VARYING_SLOT_PSIZ ? io : size;
		}
		if (place == NULL || size == NULL)
			continue;
		b.cursor = nir_before_instr(&place->instr);
		nir_def *much = size->src[1].ssa;
		if (nir_def_instr(much)->block == block && nir_def_instr(much)->index > place->instr.index)
			b.cursor = nir_after_instr(nir_def_instr(much));
		nir_def *hidden = nir_fge(&b, nir_imm_float(&b, 0), much);
		nir_src_rewrite(&place->src[1], nir_bcsel(&b, hidden, nir_imm_vec4(&b, 1024, 1024, 0, 1), place->src[1].ssa));
		if (b.cursor.option != nir_cursor_before_instr || b.cursor.instr != &place->instr)
			nir_instr_move(b.cursor, &place->instr);
		changed = true;
	}
	return nir_progress(changed, impl, nir_metadata_control_flow);
}

/* Whether a function chooses where in the pixel it takes an input (Metal's interpolant<>) */
static bool
takes_elsewhere(nir_shader *s)
{
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			const nir_intrinsic_instr *io = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (io != NULL && (io->intrinsic == nir_intrinsic_interp_deref_at_centroid || io->intrinsic == nir_intrinsic_interp_deref_at_offset))
				return true;
		}
	}
	return false;
}

/* v3dc_options.points_up: the GPU counts from above */
static bool
points_from_below(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	if ((io->intrinsic != nir_intrinsic_load_input && io->intrinsic != nir_intrinsic_load_interpolated_input)
	    || nir_intrinsic_io_semantics(io).location != VARYING_SLOT_PNTC)
		return false;
	const unsigned y = 1 - nir_intrinsic_component(io); /* which of the numbers read here it is */
	if (y >= io->def.num_components)
		return false;
	b->cursor = nir_after_instr(&io->instr);
	nir_def *down = nir_channel(b, &io->def, y);
	nir_def_rewrite_uses_after(&io->def, nir_vector_insert_imm(b, &io->def, nir_fsub(b, nir_imm_floatN_t(b, 1, down->bit_size), down), y));
	return true;
}

/* The samples of a function that knows two for a pixel, on a GPU that has four: v3dc_options.samples. After counts_samples(), which looks for the
 * function's own number as the GPU says it; and what only gives back its own sample stays right, as both of a pair have the function's bit. */
static bool
two_samples(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	nir_def *is;
	if (io->intrinsic == nir_intrinsic_load_sample_id || io->intrinsic == nir_intrinsic_load_sample_mask_in) {
		b->cursor = nir_after_instr(&io->instr);
		is = io->intrinsic == nir_intrinsic_load_sample_id ? nir_iand_imm(b, &io->def, 1)
			: nir_iand_imm(b, nir_ior(b, &io->def, nir_ushr_imm(b, &io->def, 2)), 3);
		nir_def_rewrite_uses_after(&io->def, is);
		return true;
	}
	if (io->intrinsic != nir_intrinsic_store_output || nir_intrinsic_io_semantics(io).location != FRAG_RESULT_SAMPLE_MASK)
		return false;
	b->cursor = nir_before_instr(&io->instr);
	nir_def *told = nir_iand_imm(b, io->src[0].ssa, 3);
	nir_src_rewrite(&io->src[0], nir_ior(b, told, nir_ishl_imm(b, told, 2)));
	return true;
}

/* Whether a shift goes by the number of the function's own sample, which is often cut to 5 bits first */
static bool
by_own_sample(const nir_alu_instr *shift)
{
	nir_def *by = shift->src[1].src.ssa;
	nir_alu_instr *cut = nir_def_as_alu_or_null(by);
	if (cut != NULL && cut->op == nir_op_iand && nir_src_is_const(cut->src[1].src) && (nir_src_as_uint(cut->src[1].src) & 3) == 3)
		by = cut->src[0].src.ssa;
	nir_instr *made = nir_def_instr(by);
	return made->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(made)->intrinsic == nir_intrinsic_load_sample_id;
}

/* Whether this is the bit of the function's own sample and no other: 1 << sample_id */
static bool
own_bit(nir_def *def)
{
	nir_alu_instr *shift = nir_def_as_alu_or_null(def);
	return shift != NULL && shift->op == nir_op_ishl && nir_src_is_const(shift->src[0].src) && nir_src_as_uint(shift->src[0].src) == 1
		&& by_own_sample(shift);
}

/* Whether nothing but the lowest bit is taken of this */
static bool
only_lowest(nir_def *def)
{
	nir_foreach_use_including_if(use, def) {
		nir_alu_instr *alu = !nir_src_is_if(use) && nir_src_use_instr(use)->type == nir_instr_type_alu ? nir_instr_as_alu(nir_src_use_instr(use)) : NULL;
		if (alu == NULL || alu->op != nir_op_iand)
			return false;
		nir_src other = alu->src[alu->src[0].src.ssa == def ? 1 : 0].src;
		if (!nir_src_is_const(other) || nir_src_as_uint(other) != 1)
			return false;
	}
	return true;
}

/* Whether this comes to no more than what the function gives back as its samples, or to whether its own is covered */
static bool
only_given_back(nir_def *def, unsigned depth)
{
	nir_foreach_use_including_if(use, def) {
		if (nir_src_is_if(use))
			return false;
		nir_instr *user = nir_src_use_instr(use);
		if (user->type == nir_instr_type_alu) {
			nir_alu_instr *alu = nir_instr_as_alu(user);
			if (alu->op == nir_op_iand && own_bit(alu->src[alu->src[0].src.ssa == def ? 1 : 0].src.ssa))
				continue;
			if ((alu->op == nir_op_ushr || alu->op == nir_op_ishr) && alu->src[0].src.ssa == def && by_own_sample(alu) && only_lowest(&alu->def))
				continue;
			if ((alu->op != nir_op_iand && alu->op != nir_op_mov) || depth == 16 || !only_given_back(&alu->def, depth + 1))
				return false;
		} else if (user->type != nir_instr_type_intrinsic || nir_instr_as_intrinsic(user)->intrinsic != nir_intrinsic_store_output
			   || nir_intrinsic_io_semantics(nir_instr_as_intrinsic(user)).location != FRAG_RESULT_SAMPLE_MASK) {
			return false;
		}
	}
	return true;
}

/* Whether a function wants to know which samples its primitive covers. The GPU says so to a program for a pixel; to one for a sample it
 * says only that sample, where Metal says all of the pixel's. That one is enough where the function gives them back, or some of them. */
static bool
counts_samples(nir_shader *s)
{
	bool counts = false;
	NIR_PASS(_, s, nir_opt_dce);
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_sample_mask_in)
				counts |= !only_given_back(&nir_instr_as_intrinsic(instr)->def, 0);
		}
	}
	return counts;
}

static bool
drop_write(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	switch (i->intrinsic) {
	case nir_intrinsic_image_atomic: case nir_intrinsic_image_atomic_swap: case nir_intrinsic_image_store:
	case nir_intrinsic_ssbo_atomic: case nir_intrinsic_ssbo_atomic_swap: case nir_intrinsic_global_atomic: case nir_intrinsic_global_atomic_swap:
		if (nir_intrinsic_infos[i->intrinsic].has_dest && !nir_def_is_unused(&i->def))
			return false;
		FALLTHROUGH;
	case nir_intrinsic_store_ssbo: case nir_intrinsic_store_global:
		nir_instr_remove(&i->instr);
		return true;
	default:
		return false;
	}
}

/* Whether an address is counted from the start of one of the buffers of the mask */
static bool
counted_from(nir_def *address, uint32_t buffers, unsigned depth)
{
	nir_instr *made = nir_def_instr(address);
	if (made->type == nir_instr_type_intrinsic) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(made);
		return i->intrinsic == nir_intrinsic_load_ssbo_address && (!nir_src_is_const(i->src[0]) || (buffers & 1u << nir_src_as_uint(i->src[0])));
	}
	if (made->type != nir_instr_type_alu)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(made);
	for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++)
		if (depth > 100 || counted_from(alu->src[k].src.ssa, buffers, depth + 1))
			return true;
	return false;
}

struct address {
	bool own;                       /* counted from the start of one of the function's buffers, or may be */
	struct v3dc_reach found;        /* or from an address that is read there; all: from who knows where */
};

static void
finds_at(struct v3dc_reach *r, uint32_t buffer, uint64_t offset)
{
	for (unsigned k = 0; k < r->count; k++)
		if (r->at[k].buffer == buffer && r->at[k].offset == offset)
			return;
	if (buffer >= 31 || offset > UINT32_MAX || r->count == V3DC_FOUND) {
		r->all = true;
		return;
	}
	r->at[r->count].buffer = (uint8_t)buffer;
	r->at[r->count++].offset = (uint32_t)offset;
}

/* An address that is the start of a buffer and a number */
static bool
plain_place(nir_def *def, uint32_t *buffer, uint64_t *offset, unsigned depth)
{
	nir_instr *made = nir_def_instr(def);
	if (depth > 20)
		return false;
	if (made->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(made)->intrinsic == nir_intrinsic_load_ssbo_address) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(made);
		if (!nir_src_is_const(i->src[0]) || !nir_src_is_const(i->src[1]))
			return false;
		*buffer = nir_src_as_uint(i->src[0]);
		*offset += nir_src_as_uint(i->src[1]);
		return true;
	}
	if (made->type != nir_instr_type_alu || nir_instr_as_alu(made)->op != nir_op_iadd)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(made);
	for (unsigned k = 0; k < 2; k++) {
		if (nir_src_is_const(alu->src[k].src)) {
			*offset += nir_src_comp_as_uint(alu->src[k].src, alu->src[k].swizzle[0]);
			return plain_place(alu->src[1 - k].src.ssa, buffer, offset, depth + 1);
		}
	}
	return false;
}

/* Whether an address is counted from that of the draw's own indices, by which the program reads those of unshared vertices (fetching.c) and of a patch's
 * control points, or without `alone` from any that the job itself says (air_is_own_address()). It is none that the function found. */
static bool
of_own(nir_def *address, bool alone, unsigned depth)
{
	nir_instr *made = nir_def_instr(address);
	if (made->type == nir_instr_type_intrinsic)
		return air_is_own_address(nir_instr_as_intrinsic(made)) && (!alone || nir_intrinsic_base(nir_instr_as_intrinsic(made)) / 4 == AIR_PATCH_INDICES_WORD);
	if (made->type != nir_instr_type_alu || depth > 20)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(made);
	if (alu->op != nir_op_iadd && alu->op != nir_op_iand)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		/* (of `a & 3` nothing of the address is left) */
		const nir_src *other = &alu->src[1 - k].src;
		if (alu->op == nir_op_iand && (!nir_src_is_const(*other) || (nir_src_comp_as_uint(*other, alu->src[1 - k].swizzle[0]) | 3) != UINT32_MAX))
			continue;
		if (of_own(alu->src[k].src.ssa, alone, depth + 1))
			return true;
	}
	return false;
}

/* Whether a value is one of those indices, as it is loaded: a number and no address, and the plug-in looks at them itself. What a mesh function loads of its
 * payload may be an address, which the object function put there. */
static bool
is_index(nir_intrinsic_instr *i)
{
	return i->intrinsic == nir_intrinsic_load_global && of_own(i->src[0].ssa, true, 0);
}

/* Whether a value comes from memory: a number that is, and no address, is one that an address may be counted on by */
static bool
from_memory(nir_def *def, unsigned depth)
{
	nir_instr *made = nir_def_instr(def);
	switch (made->type) {
	case nir_instr_type_load_const: case nir_instr_type_undef:
		return false;
	case nir_instr_type_intrinsic:
		switch (nir_instr_as_intrinsic(made)->intrinsic) {
		case nir_intrinsic_load_vertex_id: case nir_intrinsic_load_vertex_id_zero_base: case nir_intrinsic_load_instance_id: case nir_intrinsic_load_base_vertex:
		case nir_intrinsic_load_first_vertex: case nir_intrinsic_load_base_instance: case nir_intrinsic_load_uniform:
			return false;
		default:
			return !is_index(nir_instr_as_intrinsic(made));
		}
	case nir_instr_type_alu: {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++)
			if (depth > 20 || from_memory(alu->src[k].src.ssa, depth + 1))
				return true;
		return false;
	}
	default:
		return true;
	}
}

/* Of an address, or a part of the sum that it is, what may be the address that it is counted from. `seen`: the phis, each part of a vector for itself, as parts may change places in a loop */
static void
address_from(nir_def *def, unsigned c, struct address *a, BITSET_WORD *seen, unsigned depth)
{
	nir_instr *made = nir_def_instr(def);
	if (depth > 200) {
		a->found.all = true;
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		switch (alu->op) {
		case nir_op_mov:
			address_from(alu->src[0].src.ssa, alu->src[0].swizzle[c], a, seen, depth + 1);
			break;
		case nir_op_vec2: case nir_op_vec3: case nir_op_vec4:
			address_from(alu->src[c].src.ssa, alu->src[c].swizzle[0], a, seen, depth + 1);
			break;
		case nir_op_bcsel:
			for (unsigned k = 1; k < 3; k++)
				address_from(alu->src[k].src.ssa, alu->src[k].swizzle[c], a, seen, depth + 1);
			break;
		case nir_op_iadd: {
			struct address parts[2] = { 0 };
			for (unsigned k = 0; k < 2; k++)
				address_from(alu->src[k].src.ssa, alu->src[k].swizzle[c], &parts[k], seen, depth + 1);
			for (unsigned k = 0; k < 2; k++) {
				/* so many bytes behind an own one, wherever the count is from */
				const struct address *other = &parts[1 - k];
				if (other->own && !other->found.all && other->found.count == 0)
					continue;
				a->own |= parts[k].own;
				a->found.all |= parts[k].found.all;
				for (unsigned n = 0; n < parts[k].found.count; n++)
					finds_at(&a->found, parts[k].found.at[n].buffer, parts[k].found.at[n].offset);
			}
			a->own |= parts[0].own || parts[1].own;
			break;
		}
		case nir_op_ishl: case nir_op_imul: /* so many elements */
			break;
		default:
			a->found.all |= from_memory(def, 0);
			break;
		}
	} else if (made->type == nir_instr_type_phi) {
		if (BITSET_TEST(seen, def->index * NIR_MAX_VEC_COMPONENTS + c))
			return;
		BITSET_SET(seen, def->index * NIR_MAX_VEC_COMPONENTS + c);
		nir_foreach_phi_src(way, nir_instr_as_phi(made))
			address_from(way->src.ssa, c, a, seen, depth + 1);
	} else if (made->type == nir_instr_type_intrinsic) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(made);
		uint32_t buffer = 0;
		uint64_t offset = c * def->bit_size / 8;
		if (is_index(i))
			return;
		switch (i->intrinsic) {
		case nir_intrinsic_load_ssbo_address:
			a->own = true;
			break;
		case nir_intrinsic_load_ubo: case nir_intrinsic_load_ssbo:
			if (def->bit_size == 32 && nir_src_is_const(i->src[0]) && nir_src_is_const(i->src[1]))
				finds_at(&a->found, nir_src_as_uint(i->src[0]), offset + nir_src_as_uint(i->src[1]));
			else
				a->found.all = true;
			break;
		case nir_intrinsic_load_global: case nir_intrinsic_load_global_constant:
			if (def->bit_size == 32 && plain_place(i->src[0].ssa, &buffer, &offset, 0))
				finds_at(&a->found, buffer, offset);
			else
				a->found.all = true;
			break;
		default:
			a->found.all |= from_memory(def, 0);
			break;
		}
	} else if (made->type != nir_instr_type_load_const && made->type != nir_instr_type_undef) {
		a->found.all = true;
	}
}

/* `defs`: nir_index_ssa_defs() was called for the function, and it has so many */
static struct address
address_of(nir_def *def, unsigned defs)
{
	struct address a = { 0 };
	BITSET_WORD *seen = calloc(BITSET_WORDS((defs + 1) * NIR_MAX_VEC_COMPONENTS), sizeof(*seen));
	if (seen != NULL)
		address_from(def, 0, &a, seen, 0);
	a.found.all |= seen == NULL || (!a.own && a.found.count == 0);
	free(seen);
	return a;
}

/* Where the shader reads, or writes, by addresses that it finds */
static struct v3dc_reach
reach_of(nir_shader *s, bool stores)
{
	struct v3dc_reach all = { 0 };
	NIR_PASS(_, s, nir_opt_constant_folding); /* 0 and 0 is a number too */
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_index_ssa_defs(impl);
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			const bool store = i->intrinsic == nir_intrinsic_store_global || i->intrinsic == nir_intrinsic_global_atomic
				|| i->intrinsic == nir_intrinsic_global_atomic_swap;
			if (stores ? !store : (i->intrinsic != nir_intrinsic_load_global && i->intrinsic != nir_intrinsic_load_global_constant) || is_index(i))
				continue;
			nir_def *to = i->src[i->intrinsic == nir_intrinsic_store_global ? 1 : 0].ssa;
			if (of_own(to, false, 0))
				continue; /* (the job's own memory) */
			const struct address a = address_of(to, impl->ssa_alloc);
			if (a.own && a.found.count == 0 && !a.found.all)
				continue;
			all.all |= a.found.all;
			for (unsigned k = 0; k < a.found.count; k++)
				finds_at(&all, a.found.at[k].buffer, a.found.at[k].offset);
		}
	}
	return all;
}

/* The same asked of a copy: reach_of() folds constants and numbers the values anew, and the program would be another one for that. Most shaders
 * load, or store, nothing by an address, and are not copied. */
static struct v3dc_reach
reach_of_copy(nir_shader *s, bool stores)
{
	struct v3dc_reach reach = { 0 };
	bool any = false;
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			const nir_intrinsic_op op = nir_instr_as_intrinsic(instr)->intrinsic;
			any |= stores ? op == nir_intrinsic_store_global || op == nir_intrinsic_global_atomic || op == nir_intrinsic_global_atomic_swap
				: op == nir_intrinsic_load_global || op == nir_intrinsic_load_global_constant;
		}
	}
	if (any) {
		nir_shader *copy = nir_shader_clone(NULL, s);
		reach = reach_of(copy, stores);
		ralloc_free(copy);
	}
	return reach;
}

/* Whether the shader takes anything from the buffers of the mask, from something atomic, or from a texture that it may write; a fragment function
 * also by an address that it found in memory. (Of a vertex function's, reach_of() says where it finds them, and a draw looks there.) */
static bool
takes_written(nir_shader *s, uint32_t written)
{
	nir_index_ssa_defs(nir_shader_get_entrypoint(s));
	nir_foreach_function_impl(impl, s) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type != nir_instr_type_intrinsic)
					continue;
				nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				switch (i->intrinsic) {
				case nir_intrinsic_ssbo_atomic: case nir_intrinsic_ssbo_atomic_swap: case nir_intrinsic_global_atomic:
				case nir_intrinsic_global_atomic_swap:
					return true;
				case nir_intrinsic_load_global:
					/* (the indices of control points are none's to write; the bytes of attributes come so too: air_patch.any_start) */
					if (counted_from(i->src[0].ssa, written, 0))
						return true;
					if (!(nir_intrinsic_access(i) & ACCESS_NON_WRITEABLE)
					    && (s->info.stage != MESA_SHADER_VERTEX || address_of(i->src[0].ssa, impl->ssa_alloc).own))
						return true;
					break;
				case nir_intrinsic_image_load: case nir_intrinsic_image_atomic: case nir_intrinsic_image_atomic_swap:
					return true;
				case nir_intrinsic_load_ssbo:
					if (!nir_src_is_const(i->src[0]) || (written & 1u << nir_src_as_uint(i->src[0])))
						return true;
					break;
				default:
					break;
				}
			}
		}
	}
	return false;
}

/* `data`: NULL, or that what is infinite or not a number counts as well */
static bool
make_exact(nir_builder *b, nir_alu_instr *alu, void *data)
{
	const unsigned allowed = nir_op_valid_fp_math_ctrl(alu->op, data != NULL ? nir_fp_no_fast_math : nir_fp_exact); /* integers have none of it */
	if ((alu->fp_math_ctrl & allowed) == allowed)
		return false;
	alu->fp_math_ctrl |= allowed;
	return true;
}

/* What puts halves into words and takes them out */
static bool
moves_halves(nir_op op)
{
	switch (op) {
	case nir_op_u2u16: case nir_op_u2u32: case nir_op_pack_32_2x16: case nir_op_pack_32_2x16_split: case nir_op_unpack_32_2x16: case nir_op_unpack_32_2x16_split_x:
	case nir_op_unpack_32_2x16_split_y:
		return true;
	default:
		return false;
	}
}

/* Whether a float comes out of a calculation, which gives a NaN of its own */
static bool
is_calculated(nir_scalar s, unsigned most)
{
	s = nir_scalar_chase_movs(s);
	if (nir_def_instr(s.def)->type == nir_instr_type_phi) {
		nir_foreach_phi_src(from, nir_instr_as_phi(nir_def_instr(s.def))) {
			if (most == 0 || is_calculated(nir_get_scalar(from->src.ssa, s.comp), most - 1))
				return true;
		}
		return false;
	}
	if (nir_def_instr(s.def)->type == nir_instr_type_intrinsic) { /* out of an array of its own: nobody knows */
		const nir_intrinsic_instr *load = nir_instr_as_intrinsic(nir_def_instr(s.def));
		return load->intrinsic == nir_intrinsic_load_scratch
			|| (load->intrinsic == nir_intrinsic_load_deref && nir_deref_mode_may_be(nir_src_as_deref(load->src[0]), nir_var_function_temp | nir_var_shader_temp));
	}
	if (!nir_scalar_is_alu(s))
		return false;
	const nir_op op = nir_scalar_alu_op(s);
	if (moves_halves(op)) {
		nir_alu_instr *alu = nir_def_as_alu(s.def);
		bool any = most == 0;
		for (unsigned i = 0; i < nir_op_infos[op].num_inputs && !any; i++) {
			for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, i) && !any; c++)
				any = is_calculated(nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[c]), most - 1);
		}
		return any;
	}
	if (op == nir_op_bcsel)
		return most == 0 || is_calculated(nir_scalar_chase_alu_src(s, 1), most - 1) || is_calculated(nir_scalar_chase_alu_src(s, 2), most - 1);
	return op != nir_op_b2f32 && op != nir_op_i2f32 && op != nir_op_u2f32 && nir_alu_type_get_base_type(nir_op_infos[op].output_type) == nir_type_float;
}

/* Whether something takes the bits of a calculated float as those of a whole number (as_type, copysign): it may see the sign of what is no number, and that Mesa's rules do not keep: x * -1
 * becomes -x. (What a target of floats has, whoever draws knows.) */
static bool
takes_bits(nir_shader *nir)
{
	nir_foreach_function_impl(impl, nir) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type != nir_instr_type_alu)
					continue;
				nir_alu_instr *alu = nir_instr_as_alu(instr);
				const nir_op_info *info = &nir_op_infos[alu->op];
				if (nir_op_is_vec_or_mov(alu->op) || alu->op == nir_op_bcsel || moves_halves(alu->op) || alu->op == nir_op_unpack_half_2x16)
					continue;
				for (unsigned i = 0; i < info->num_inputs; i++) {
					const nir_alu_type type = nir_alu_type_get_base_type(info->input_types[i]);
					for (unsigned c = 0; (type == nir_type_int || type == nir_type_uint) && c < nir_ssa_alu_instr_src_components(alu, i); c++) {
						if (is_calculated(nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[c]), 8))
							return true;
					}
				}
			}
		}
	}
	return false;
}

struct stencil_write {
	bool alone, alpha;              /* v3dc_options.stencil_alone; the first colour stays, whose alpha says which samples are drawn */
	bool any, known;                /* there is a value; it is the same number wherever the function ends */
	uint32_t value;
};

/* The stencil value of a fragment function out of its results, and into what the program for the stencil alone does with it. That leaves
 * the depth as it is, since later draws are tested with it, and drops the colours. */
static bool
take_stencil(nir_builder *b, nir_intrinsic_instr *io, void *data)
{
	struct stencil_write *w = data;
	if (io->intrinsic != nir_intrinsic_store_output)
		return false;
	const unsigned location = nir_intrinsic_io_semantics(io).location;
	if (location == FRAG_RESULT_STENCIL) {
		nir_def *value = io->src[0].ssa;
		const bool number = nir_src_is_const(io->src[0]);
		const uint32_t is = number ? nir_src_as_uint(io->src[0]) & 0xff : 0;
		w->known = number && (!w->any || (w->known && w->value == is));
		w->value = is;
		w->any = true;
		if (w->alone) {
			b->cursor = nir_before_instr(&io->instr);
			nir_def *word = nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * AIR_STENCIL_WORD, .range = 4, .dest_type = nir_type_uint32);
			/* (V3DC_STENCIL_ANY has its lowest bit once more above the eight) */
			nir_def *left = nir_iand(b, nir_ior(b, value, nir_ushr_imm(b, word, 8)), nir_iand_imm(b, word, 0xff));
			nir_demote_if(b, nir_ieq_imm(b, left, 0));
			b->shader->info.fs.uses_discard = true;
		}
	} else if (!w->alone || location < FRAG_RESULT_DATA0 || location > FRAG_RESULT_DATA7 || (w->alpha && location == FRAG_RESULT_DATA0)) {
		return false;
	}
	nir_instr_remove(&io->instr);
	return true;
}

/* A vertex function that writes buffers, for drawing. The GPU runs a vertex function once for each vertex to sort the triangles by tile
 * (of a strip more often: v3dc_pipeline.vertex_counts), and then once more in each tile that they are in, if any: the first alone writes. So the second must not depend on what is written: all
 * that the function writes is there by then. false: it does. */
static bool
only_draws(nir_shader *s, uint32_t written)
{
	bool progress;
	do {
		progress = false;
		NIR_PASS(progress, s, nir_shader_intrinsics_pass, drop_write, nir_metadata_control_flow, NULL);
		NIR_PASS(progress, s, nir_opt_copy_prop);
		NIR_PASS(progress, s, nir_opt_dce);
		NIR_PASS(progress, s, nir_opt_dead_cf);
		NIR_PASS(progress, s, nir_opt_remove_phis);
	} while (progress);
	return !takes_written(s, written);
}

/* A program that a thread of the system's makes beside what its asker is making: a pipeline's two vertex programs take equally long, and neither needs
 * the other. Whoever comes first makes it: where no thread is free, the asker does it himself when he is done with the other, so nobody ever waits for a
 * thread that has not begun. */
struct beside {
	const struct v3d_compiler *compiler;
	const struct v3dc_options *options; /* the asker's, as `nir` is: only whoever has taken it reads them */
	union { struct v3d_key base; struct v3d_vs_key vs; struct v3d_fs_key fs; } key;
	nir_shader *nir;
	const char *what;
	struct compiled program;
	bool made;
	char error[sizeof(((struct v3dc_pipeline *)NULL)->error)];
	atomic_bool taken;
	atomic_int holders;
	dispatch_semaphore_t done;
};

static void
let_go_of(struct beside *b)
{
	if (atomic_fetch_sub(&b->holders, 1) == 1) {
		dispatch_release(b->done);
		free(b);
	}
}

static void
make_beside(void *data)
{
	struct beside *b = data;
	if (!atomic_exchange(&b->taken, true)) {
		b->made = compile(b->compiler, &b->key.base, b->nir, b->options, b->what, &b->program, b->error);
		dispatch_semaphore_signal(b->done);
	}
	let_go_of(b);
}

/* To finish_beside(), before `nir` and `options` go. NULL: no memory */
static struct beside *
begin_beside(const struct v3d_compiler *compiler, const struct v3dc_options *options, const void *key, size_t key_bytes, nir_shader *nir, const char *what)
{
	struct beside *b = calloc(1, sizeof(*b));
	dispatch_semaphore_t done = b != NULL ? dispatch_semaphore_create(0) : NULL;
	if (done == NULL) {
		free(b);
		return NULL;
	}
	b->compiler = compiler;
	b->options = options;
	memcpy(&b->key, key, key_bytes);
	b->nir = nir;
	b->what = what;
	b->done = done;
	atomic_init(&b->taken, false);
	atomic_init(&b->holders, 2);
	dispatch_async_f(dispatch_get_global_queue(qos_class_self(), 0), b, make_beside);
	return b;
}

/* The program, made by whoever came first: to drop(). False: there is none, and `error` says why. `needed`: false if nobody wants it any more: then one
 * that is not begun is not made, and one that is being made is waited for. */
static bool
finish_beside(struct beside *b, bool needed, struct compiled *program, char *error)
{
	if (atomic_exchange(&b->taken, true))
		dispatch_semaphore_wait(b->done, DISPATCH_TIME_FOREVER);
	else if (needed)
		b->made = compile(b->compiler, &b->key.base, b->nir, b->options, b->what, &b->program, b->error);
	const bool made = b->made;
	*program = b->program;
	if (!made)
		memcpy(error, b->error, sizeof(b->error));
	let_go_of(b);
	return made;
}

static int
handed_as(const void *data, unsigned location, unsigned component)
{
	const struct v3d_fs_prog_data *f = data;
	for (unsigned k = 0; k < f->num_inputs; k++)
		if (component < 4 && v3d_slot_get_slot(f->input_slots[k]) == location && v3d_slot_get_component(f->input_slots[k]) == component)
			return (int)k;
	return -1;
}

/* Where a fragment program looks in its textures, by its function with the short loops written out, or as it is where that is too large. (What Mesa's compiler makes of it is another way to the same
 * places.) */
static struct v3dc_regions *
regions_of_program(nir_shader *function, const struct v3d_prog_data *data)
{
	struct v3dc_regions *regions = calloc(1, sizeof(*regions));
	if (regions != NULL)
		regions_of(function, handed_as, data, regions);
	return regions;
}

/* ---- known numbers that come late (V3DC_LATE) ---- */

struct late {
	const struct v3dc_options *options;
	struct v3dc_used used;
	struct known_halves halves;
};

/* Called by Mesa's compiler when it has done with the arithmetic (nir_shader.when_settled). Before this everything was as in the program for any numbers. From here on no float is
 * calculated in another order or grouping than it is now, whatever the function allows: the numbers go in, what sums, products and comparisons give of them is worked out, and what nobody
 * takes then is left out. */
static void
put_in_late(nir_shader *s, void *compile, void *data)
{
	struct late *late = data;
	NIR_PASS(_, s, nir_shader_alu_pass, make_exact, nir_metadata_all, s);
	if (late->options->known_count == 0)
		return;
	/* (of a whole dot product a rule leaves out what a known 0 is multiplied by, and that may be infinite) */
	NIR_PASS(_, s, nir_lower_alu_to_scalar, calculates_floats, NULL);
	s->only_alike = 2;
	late->used = specialise(s, late->options, true, late->used, &late->halves, NULL);
	without_noughts(s);
	v3d_optimize_nir(compile, s);
	for (bool more = true; more;) { /* and once more what turns a + -b into a - b, as before */
		more = false;
		NIR_PASS(more, s, nir_opt_algebraic_late);
		NIR_PASS(_, s, nir_opt_constant_folding);
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_dce);
		NIR_PASS(_, s, nir_opt_cse);
	}
	NIR_PASS(_, s, nir_lower_alu_to_scalar, NULL, NULL);
	for (bool more = true; more;) {
		more = false;
		NIR_PASS(more, s, nir_opt_copy_prop);
		NIR_PASS(more, s, nir_opt_dce);
		NIR_PASS(more, s, nir_opt_cse);
		NIR_PASS(more, s, nir_opt_constant_folding);
		NIR_PASS(more, s, nir_opt_dead_cf);
		NIR_PASS(more, s, nir_opt_remove_phis);
	}
}

struct v3dc_pipeline *
v3dc_pipeline_create(const void *vertex_bitcode, size_t vertex_bytes, const void *fragment_bitcode, size_t fragment_bytes,
		     const struct v3dc_options *options)
{
	if (!has_room()) {
		__block struct v3dc_pipeline *made;
		with_room(^{ made = v3dc_pipeline_create(vertex_bitcode, vertex_bytes, fragment_bitcode, fragment_bytes, options); });
		return made;
	}
	v3d_gives_up = false; /* what this thread was asked for before says nothing of this */
	struct v3dc_pipeline *out = calloc(1, sizeof(*out));
	if (out == NULL)
		return NULL;
	out->version = V3DC_VERSION;
	if (options == NULL || options->version != V3DC_VERSION) {
		snprintf(out->error, sizeof(out->error), "the compiler is of another version than its user");
		return out;
	}
	/* Mesa's compiler for the GPU is made once, and then only read: pipelines are compiled side by side, each with its own
	 * LLVM context and its own NIR, as Mesa's drivers do it. (One at a time, a small pipeline would wait five minutes on a Pi for
	 * Core Animation's general one, which is compiled beside the frames.) */
	struct v3d_device_info device;
	const struct v3d_compiler *compiler = compiler_for(options->gpu_patch, &device);

	struct air_function vertex = { 0 }, fragment = { 0 };
	struct air_linked vertex_linked, fragment_linked;
	struct compiled fs = { 0 }, vs = { 0 }, bin = { 0 };
	nir_shader *for_bin = NULL, *other_fragment = NULL, *settled = NULL;
	struct beside *sorting = NULL;  /* the program for sorting, while the one for drawing is made */
	/* V3DC_TIMES in the environment: where a pipeline's time goes, to stderr */
	const bool times = getenv("V3DC_TIMES") != NULL;
	uint64_t took[5] = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) };
	/* a pipeline made for each content of its buffers: its two functions read once (what they are read from, and how) */
	const bool exactly = (options->allowed & V3DC_EXACTLY) != 0; /* (what a kept function was tidied up with is not exact) */
	const bool late = (options->allowed & V3DC_LATE) != 0 && !exactly; /* (nor is it what the program for any numbers was made of) */
	static const struct v3dc_used none;
	if ((exactly || late) && memcmp(&options->fragment_moves, &none, sizeof(none)) != 0) {
		snprintf(out->error, sizeof(out->error), "a program that gets its known numbers late gets all of them: fragment_moves is not for it");
		return out;
	}
	struct late numbers_late = { .options = options };
	const bool per_content = options->known_count != 0 && !exactly && !late;
	if (late && (options->fragment_way & (WAY_KNOWN | WAY_ROUNDED)) != WAY_KNOWN) {
		snprintf(out->error, sizeof(out->error), "%s", (options->fragment_way & WAY_KNOWN) == 0 ? "nobody says how the program was made that known numbers are to be put into"
			 : "the program has constants that the processor has made half floats: the GPU may round them in another way");
		return out;
	}
	struct air_patch patch_room;
	const struct air_patch *patch = patch_of(&options->patch, &patch_room);
	const unsigned both = (options->views ? AIR_VIEWS : 0) | (options->patch.kind != V3DC_PATCH_NONE ? AIR_PATCHES : options->corners != 0 ? AIR_CORNERS : 0)
		| (options->allowed & ~KERNELS_ALONE) << AIR_ALLOWED; /* what the fragment function has to know too */
	const unsigned thrown = (options->layers ? AIR_OTHER_LAYERS : 0) | (options->viewports ? AIR_OTHER_VIEWPORTS : 0) | both
		| ((both & AIR_CORNERS) == 0 ? 0 : ((options->corners & V3DC_UNSHARED) != 0 ? AIR_UNSHARED : 0) | ((options->corners & 3) == 1 ? AIR_IN_POINTS
			: (options->corners & 3) == 2 ? AIR_IN_LINES : 0));
	struct kept_function *lent_vertex = NULL, *lent_fragment = NULL;
	bool own_vertex = true;         /* vertex.nir is this pipeline's own, not lent */
	struct v3dc_used fragment_used = { 0 }, vertex_used = { 0 };
	bool knows_vertex = false;      /* something that the vertex function reads is known */
	for (uint32_t k = 0; k < options->known_count && k < V3DC_KNOWN; k++)
		knows_vertex |= !options->known[k].fragment;
	if (per_content && options->covers == 0)
		lent_vertex = function_of(vertex_bitcode, vertex_bytes, &options->vertex_linked, options->vertex_image_formats, thrown, options->packed_attributes, patch);
	if (lent_vertex != NULL) {
		vertex = lent_vertex->function;
		own_vertex = false;
	} else if (options->covers != 0) {
		covers_all(&vertex);
	} else {
		air_to_nir_linked(vertex_bitcode, vertex_bytes, &air_options, NULL, linked_of(&options->vertex_linked, &vertex_linked), options->vertex_image_formats, thrown,
				  options->packed_attributes, patch, &vertex);
	}
	snprintf(out->vertex_name, sizeof(out->vertex_name), "%s", vertex.name);
	if (vertex.nir == NULL || vertex.stage != MESA_SHADER_VERTEX) {
		snprintf(out->error, sizeof(out->error), "the vertex function %s: %.150s", vertex.name,
			 vertex.nir == NULL ? vertex.error : "is not one for vertices");
		goto done;
	}
	if (vertex.patch != options->patch.kind || (vertex.patch_points != options->patch.points && vertex.patch != AIR_PATCH_NONE)) {
		/* its programs would be drawn with other attributes than they read */
		static const char *const kinds[] = { "no patches", "triangles", "quads" };
		snprintf(out->error, sizeof(out->error), "the vertex function %s is for %s (of %u control points), its pipeline for %s (of %u)", vertex.name,
			 kinds[vertex.patch], vertex.patch_points, options->patch.kind < ARRAY_SIZE(kinds) ? kinds[options->patch.kind] : "something else",
			 options->patch.points);
		goto done;
	}
	if (vertex.fetched != 0 && patch == NULL) {
		snprintf(out->error, sizeof(out->error), "the vertex function %s reads %u attributes, and its vertex descriptor does not describe all of them",
			 vertex.name, util_bitcount(vertex.attributes) + util_bitcount(vertex.fetched));
		goto done;
	}
	/* V3DC_ALONE in the environment, for tools/corpus.sh: whatever the vertex function hands on, to try each function alone */
	const bool alone = getenv("V3DC_ALONE") != NULL;
	if (per_content && fragment_bytes != 0 && options->of_tile == 0) {
		lent_fragment = function_of(fragment_bitcode, fragment_bytes, &options->fragment_linked, options->fragment_image_formats, both, NULL, NULL);
		if (lent_fragment != NULL && lent_fragment->function.nir != NULL && lent_fragment->function.stage == MESA_SHADER_FRAGMENT) {
			fragment = lent_fragment->function;
			fragment.nir = known_copy(lent_fragment->function.nir, options, true, &fragment_used);
			if (fragment.nir == NULL)
				fragment.nir = nir_shader_clone(NULL, lent_fragment->function.nir);
			if (!alone && !hand_over(fragment.nir, &fragment.link, &vertex.link)) {
				/* what Metal gives for an input that the vertex function does not have, or why there is no program */
				ralloc_free(fragment.nir);
				memset(&fragment, 0, sizeof(fragment));
				memset(&fragment_used, 0, sizeof(fragment_used));
			}
		}
	}
	if (fragment.nir == NULL) {
		if (fragment_bytes == 0)
			no_fragments(&fragment);
		else if (options->of_tile != 0)
			air_kernel_to_nir(fragment_bitcode, fragment_bytes, &air_options, &(struct air_kernel){ .size = { 1, 1, 1 }, .allowed = options->allowed, .of_tile = true,
					  .linked = linked_of(&options->fragment_linked, &fragment_linked) }, &fragment);
		else
			air_to_nir_linked(fragment_bitcode, fragment_bytes, &air_options, alone ? NULL : &vertex.link, linked_of(&options->fragment_linked, &fragment_linked),
					  options->fragment_image_formats, both, NULL, NULL, &fragment);
		if (per_content && fragment.nir != NULL && fragment.stage == MESA_SHADER_FRAGMENT)
			tidy(fragment.nir);
	}
	took[1] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	snprintf(out->fragment_name, sizeof(out->fragment_name), "%s", fragment.name);
	if (fragment.nir == NULL || fragment.stage != MESA_SHADER_FRAGMENT) {
		snprintf(out->error, sizeof(out->error), "the fragment function %s: %.150s", fragment.name,
			 fragment.nir == NULL ? fragment.error : "is not one for fragments");
		goto done;
	}
	if (!alone)
		keep_flat(fragment.nir, &vertex.link);
	bool in_points = false;         /* the fragments ask where in a point they are: the GPU says so to programs made for points alone */
	nir_foreach_shader_in_variable(variable, fragment.nir)
		in_points |= variable->data.location == VARYING_SLOT_PNTC;
	if (exactly) {
		fragment.nir->only_alike = 1;
		NIR_PASS(_, fragment.nir, nir_shader_alu_pass, make_exact, nir_metadata_all, fragment.nir);
	} else if (!late) {
		out->fragment_used = specialise(fragment.nir, options, true, fragment_used, NULL, &out->fragment_moves);
	}
	const uint32_t fragment_far = far_buffers(fragment.nir, &out->fragment_keeps);
	nothing_in(fragment.nir, options->fragment_mixing.unset);
	mix_floats(fragment.nir, &fragment, &options->fragment_mixing);
	/* A draw with a stencil value for each pixel is several draws, with two programs of this function. What both work out must be the same
	 * to the last bit, or a pixel at an edge is in one of them and not in the other: so nothing is worked out in another way than written. */
	const bool writes_stencil = fragment.writes_stencil;
	if (writes_stencil) {
		NIR_PASS(_, fragment.nir, nir_shader_alu_pass, make_exact, nir_metadata_all, NULL);
		tidy(fragment.nir);
	}
	/* the vertex function only when it is compiled: its programs are often kept */
	bool specialised = false;
	uint32_t vertex_far = 0, vertex_keeps = 0;
#define OWN_VERTEX()                                                                               \
	do {                                                                                       \
		if (!own_vertex) {                                                                 \
			vertex.nir = knows_vertex ? known_copy(vertex.nir, options, false, &vertex_used) : NULL; \
			if (vertex.nir == NULL)                                                    \
				vertex.nir = nir_shader_clone(NULL, lent_vertex->function.nir);    \
		}                                                                                  \
		own_vertex = true;                                                                 \
		if (!specialised)                                                                  \
			vertex_used = specialise(vertex.nir, options, false, vertex_used, NULL, NULL); \
		if (!specialised) {                                                                \
			vertex_far = far_buffers(vertex.nir, &vertex_keeps);                       \
			nothing_in(vertex.nir, options->vertex_mixing.unset);                      \
			exact_images(vertex.nir, vertex.whole & vertex.images);                    \
		}                                                                                  \
		if (!specialised)                                                                  \
			mix_floats(vertex.nir, &vertex, &options->vertex_mixing);                  \
		if (!specialised && writes_stencil)                                                \
			NIR_PASS(_, vertex.nir, nir_shader_alu_pass, make_exact, nir_metadata_all, NULL); \
		specialised = true;                                                                \
	} while (0)
	if (options->print)
		OWN_VERTEX();
	took[2] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	if (options->print) {
		nir_print_shader(vertex.nir, stdout);
		nir_print_shader(fragment.nir, stdout);
	}

	if (options->pixels && options->points && (options->layers || options->viewports || options->views)) {
		/* the vertices of another layer or viewport are put at 1,024, far outside where places go from -1 to 1. As a pixel that is in a large picture:
		 * a line or a triangle has all its corners there and covers nothing, but a point is as large as ever */
		snprintf(out->error, sizeof(out->error), "%s gives its points' places in pixels, for one of several layers, viewports or views: not written", vertex.name);
		goto done;
	}
	/* With its tests before it, the depth would be written where the primitive is cut off. A function that does nothing but give colours cannot tell
	 * when they are made. */
	if (hands_distances(&vertex.link) && fragment.nir->info.fs.early_fragment_tests && !options->alpha_to_coverage && !options->alpha_test
	    && fragment.written_buffers == 0 && !fragment.elsewhere && fragment.images == 0 && !fragment.prints && gives_colours_only(fragment.nir))
		fragment.nir->info.fs.early_fragment_tests = false;
	if (hands_distances(&vertex.link) && fragment.nir->info.fs.early_fragment_tests) {
		snprintf(out->error, sizeof(out->error), "%s has its tests before the function, and %s cuts primitives off at planes", fragment.name, vertex.name);
		goto done;
	}
	const bool four = options->samples == 4 || options->samples == 2; /* for a pixel, in the GPU */
	cut_off(fragment.nir, &vertex.link, four ? 4 : 1, options->clips_off);
	in_points |= options->round_points; /* (and programs for other primitives have nothing of it) */
	old_steps(fragment.nir, options->alpha_test, options->round_points && options->points);
	uint32_t halves = fragment.half_targets;
	if (options->of_tile != 0 && four) {
		snprintf(out->error, sizeof(out->error), "%s is a function of a tile, for a pass of four samples a pixel: not written", fragment.name);
		goto done;
	}
	const uint32_t tile = BITFIELD_RANGE(8 - DIV_ROUND_UP(fragment.tile_bytes, 16), DIV_ROUND_UP(fragment.tile_bytes, 16)) & 0xff;
	if ((tile & options->render_targets) != 0 || (tile != 0 && options->targets.moved)) {
		snprintf(out->error, sizeof(out->error), "%s has %u bytes of its own for each pixel of the tile, which take %u of the GPU's 8 render targets, and the pass has attachments there",
			 fragment.name, fragment.tile_bytes, util_bitcount(tile));
		goto done;
	}
	if (options->targets.moved) {
		halves = 0;
		for (unsigned i = 0; i < 8; i++)
			halves |= fragment.half_targets & (1u << i) ? 1u << (options->targets.places[i] & 7) : 0;
		fragment.render_targets = move_targets(fragment.nir, fragment.render_targets, options->targets.places);
	}
	/* What the function only names is not handed over. The rest has 64 places in the GPU, a number each, and Mesa's compiler writes past the
	 * end of its lists with more. */
	NIR_PASS(_, fragment.nir, nir_remove_dead_variables, nir_var_shader_in, NULL);
	unsigned handed = 0;
	nir_foreach_shader_in_variable(variable, fragment.nir)
		if (variable->data.location >= VARYING_SLOT_VAR0)
			handed += glsl_count_vec4_slots(variable->type, false, false) * glsl_get_vector_elements(glsl_without_array(variable->type));
	if (handed > V3D_MAX_FS_INPUTS) {
		snprintf(out->error, sizeof(out->error), "%s takes %u numbers from the vertex function, and the GPU hands over %u", fragment.name, handed,
			 V3D_MAX_FS_INPUTS);
		goto done;
	}
	number_inputs(fragment.nir);
	/* Where an input is taken: the GPU gives a program for a pixel its middle, and one for a sample that sample. Another place than that
	 * is worked out from there, and so is the centroid of an input without perspective. */
	bool elsewhere = false;
	nir_foreach_shader_in_variable(variable, fragment.nir)
		elsewhere |= variable->data.interpolation != INTERP_MODE_FLAT
			&& (fragment.nir->info.fs.uses_sample_shading || (variable->data.centroid && variable->data.interpolation == INTERP_MODE_NOPERSPECTIVE));
	NIR_PASS(_, fragment.nir, nir_lower_io, nir_var_shader_in | nir_var_shader_out, slots,
		 (four && elsewhere) || takes_elsewhere(fragment.nir) ? nir_lower_io_use_interpolated_input_intrinsics : (nir_lower_io_options)0);
	if (options->points && options->points_up)
		NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, points_from_below, nir_metadata_control_flow, NULL);
	uint32_t samples = options->samples;
	NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, place_samples, nir_metadata_control_flow, &samples);
	if (four && fragment.nir->info.fs.uses_sample_shading)
		NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, middle_of_pixel, nir_metadata_control_flow, NULL);
	if (four && (fragment.tile_bytes != 0 || fragment.threadgroup_buffers != 0)) {
		snprintf(out->error, sizeof(out->error), "%s keeps data of its own in the tile or in threadgroup memory, which is written for passes of one sample a pixel, not of %u", fragment.name, options->samples);
		goto done;
	}
	if (!four)
		NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, one_sample, nir_metadata_control_flow, NULL);
	else if (fragment.nir->info.fs.uses_sample_shading && counts_samples(fragment.nir)) {
		snprintf(out->error, sizeof(out->error), "%s runs for each sample and asks which others are covered, which the GPU does not say", fragment.name);
		goto done;
	}
	if (options->samples == 2)
		NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, two_samples, nir_metadata_control_flow, NULL);
	struct stencil_write stencil = { .alone = options->stencil_alone, .alpha = options->alpha_to_coverage };
	const bool reads_targets = (fragment.nir->info.outputs_read & BITFIELD64_RANGE(FRAG_RESULT_DATA0, 8)) != 0;
	if (writes_stencil) {
		NIR_PASS(_, fragment.nir, nir_shader_intrinsics_pass, take_stencil, nir_metadata_control_flow, &stencil);
		NIR_PASS(_, fragment.nir, nir_opt_dce); /* what named the variable goes before the variable does */
		nir_foreach_shader_out_variable_safe(variable, fragment.nir)
			if (variable->data.location == FRAG_RESULT_STENCIL)
				exec_node_remove(&variable->node);
	}
	if (options->stencil_alone) {
		if (fragment.tile_bytes != 0 || fragment.threadgroup_buffers != 0) {
			snprintf(out->error, sizeof(out->error), "%s writes a stencil value, for which it runs several times, and has data in the tile or threadgroup memory", fragment.name);
			goto done;
		}
		fragment.render_targets &= options->alpha_to_coverage ? 1 : 0;
		if ((fragment.written_buffers != 0 || fragment.elsewhere || fragment.images != 0) && !only_draws(fragment.nir, fragment.written_buffers)) {
			snprintf(out->error, sizeof(out->error), "%s writes a stencil value, for which it runs several times, and reads what it writes into memory",
				 fragment.name);
			goto done;
		}
		fragment.written_buffers = fragment.images = 0;
		fragment.elsewhere = false;
	}
	struct v3d_fs_key fs_key = { .logicop_func = PIPE_LOGICOP_COPY, .ignore_sample_mask = !four,
				     .cbufs = (uint8_t)((fragment.render_targets & options->render_targets) | fragment.tile_written), .f32_color_rb = (uint8_t)(options->float32_targets | tile),
				     .is_points = options->points, .msaa = four, .sample_alpha_to_coverage = options->alpha_to_coverage,
				     .sample_alpha_to_one = options->alpha_to_one,
				     /* Mesa would take the function's word back: pixels that it leaves out after its tests keep their depth */
				     .can_earlyz_with_discard = fragment.nir->info.fs.early_fragment_tests };
	lower_targets(fragment.nir, &options->targets, halves, &fs_key);
	const uint8_t targets_read = reads_of_tile(fragment.nir);
	/* (what goes to 8 bits a channel, into 16-bit floats, or to a target that the program packs itself has no use for more digits than the function shows) */
	const uint32_t exact = exact_units(fragment.nir, fragment.whole & ~options->fragment_wide,
		(options->float32_targets | tile) & ~(options->targets.unorm8 | options->targets.alpha | options->targets.planes | options->targets.planes << V3DC_ALPHA_PLACE));
	const uint32_t wide = fs_key.base.sampler_is_32b = options->fragment_wide | (exact & ~fragment.images);
	exact_images(fragment.nir, exact & fragment.images);
	uint32_t short_textures = 0; /* those that must have 8 bits a channel, or the program does not fit: see fragment_halves */
	const bool eights = (options->targets.unorm8 & fs_key.cbufs) != 0 && !exactly;
	const uint8_t floats = fs_key.f32_color_rb, halved = eights ? halved_targets(fragment.nir, &options->targets, wide, &short_textures) : 0;
	fs_key.f32_color_rb = floats & ~halved;
	/* Only now, as how many digits a texture gives and a target gets goes by what the function does with the numbers: it is to be what it is without known ones */
	const bool numbers = exactly && options->known_count != 0;
	if ((exactly || late) && takes_bits(fragment.nir)) {
		snprintf(out->error, sizeof(out->error), "%s takes a calculated float for a whole number: it cannot be made to give the same bits", fragment.name);
		goto done;
	}
	if (exactly) /* what was added behind the function too: blending, and how a target has its numbers */
		NIR_PASS(_, fragment.nir, nir_shader_alu_pass, make_exact, nir_metadata_all, fragment.nir);
	if (numbers) {
		/* (of a whole dot product a rule leaves out what a known 0 is multiplied by, and that may be infinite) */
		NIR_PASS(_, fragment.nir, nir_lower_alu_to_scalar, calculates_floats, NULL);
		fragment.nir->only_alike = 2;
		out->fragment_used = specialise(fragment.nir, options, true, fragment_used, &numbers_late.halves, NULL);
		without_noughts(fragment.nir);
	}
	const bool moves = memcmp(&out->fragment_moves, &none, sizeof(none)) != 0;
	if (moves)
		fragment.nir->when_settled = moving_settled;
	if (late) {
		fragment.nir->when_settled = put_in_late;
		fragment.nir->settled_data = &numbers_late;
	}
	/* The values are numbered anew. How many there have ever been goes by the way that the function was made for its contents, and that goes by words too that do not count (known_copy() gives up at some); the
	 * limit below is one for those that there are. So the same function always gets the same program */
	if (per_content)
		nir_index_ssa_defs(nir_shader_get_entrypoint(fragment.nir));
	/* Contents that differ often come to the same function: a count that is only compared with others. One program is enough for them. */
	uint64_t fragment_name[2];
	const struct v3dc_reach fragment_puts = fragment.elsewhere ? reach_of(fragment.nir, true) : (struct v3dc_reach){ 0 };
	const struct v3dc_reach fragment_takes = reach_of_copy(fragment.nir, false);
	const bool named = per_content && !options->print && name_of_nir(fragment.nir, &fs_key, sizeof(fs_key), options->gpu_patch, fragment_name);
	if (named) {
		/* (which targets have 8 bits, not only whether one has: the tidied way may give one 16-bit floats that the key says nothing of. And what is allowed is one for a process, but not for a tool) */
		const uint32_t how[6] = { options->targets.unorm8 & fs_key.cbufs, options->fragment_near, fragment.optional, options->allowed, floats, fragment.own_sampler_count };
		digest(fragment_name, how, sizeof(how));
		/* The samplers that a function has written in itself: its instructions only have their numbers, and carried_of() asks how they look */
		digest(fragment_name, fragment.own_samplers, sizeof(fragment.own_samplers));
	}
	if (!named || !kept_program_of(fragment_name, &fs)) {
		/* A colour may be a texture's only once it is clear that a branch is never taken: a program may have one whose
		 * condition is a number. And what a branch reads can be read before it only when its place is a number. Both are worked out on a copy, and
		 * the program of the copy is taken if it is shorter: tidied early, a few come out longer, and those that make numbers that are none on their way
		 * may give other pixels there. A large function has other things to do. */
		struct v3d_fs_key other_key = fs_key;
		struct v3dc_ahead beyond = { 0 };
		uint32_t textures = 0;
		if (nir_shader_get_entrypoint(fragment.nir)->ssa_alloc < TIDIED_VALUES) {
			other_fragment = nir_shader_clone(NULL, fragment.nir);
			bool copies = false;
			NIR_PASS(copies, other_fragment, copies_of_buffers);
			NIR_PASS(_, other_fragment, count_plainly);
			settle(other_fragment, IN_GROUPS, NULL);
			if (numbers) /* (a loop over red, green and blue is only now three times what is in it) */
				without_noughts(other_fragment);
			if (copies)
				NIR_PASS(_, other_fragment, nir_remove_dead_variables, nir_var_function_temp, NULL);
			const uint8_t more = eights ? halved_targets(other_fragment, &options->targets, wide, &textures) : 0;
			other_key.f32_color_rb = floats & ~more;
			if (!read_ahead(other_fragment, fragment.optional, options->fragment_near ? NULL : &beyond) && (more & ~halved) == 0 && !copies && !numbers) {
				settled = other_fragment; /* no program is made of it */
				other_fragment = NULL;
			}
		}
		struct v3dc_options quiet = *options;
		quiet.print = false;
		const bool tidied_alone = late && (options->fragment_way & WAY_TIDIED) != 0; /* (the one of the two that the other program is of) */
		if (tidied_alone && other_fragment == NULL) {
			snprintf(out->error, sizeof(out->error), "%s has only one way", fragment.name);
			goto done;
		}
		struct beside *const other = other_fragment != NULL && !late ? begin_beside(compiler, &quiet, &other_key, sizeof(other_key), other_fragment, "fragments") : NULL;
		bool made = compile(compiler, tidied_alone ? &other_key.base : &fs_key.base, tidied_alone ? other_fragment : fragment.nir, &quiet, "fragments", &fs, out->error);
		if (made)
			fs.short_textures = tidied_alone ? textures : short_textures;
		if (made && tidied_alone)
			fs.ahead = beyond;
		if (other != NULL) {
			struct compiled tidied;
			char unsaid[sizeof(out->error)];
			if (finish_beside(other, true, &tidied, unsaid) && (!made || is_better(&tidied, &fs))) {
				drop(&fs);
				fs = tidied;
				fs.way |= WAY_TIDIED;
				fs.short_textures = textures;
				fs.ahead = beyond;
				made = true;
			} else {
				drop(&tidied);
			}
		}
		if (!made)
			goto done;
		out->error[0] = 0;
		fs.regions = regions_of_program(other_fragment != NULL ? other_fragment : settled != NULL ? settled : fragment.nir, fs.data);
		if (!alone && patch == NULL)
			carried_of(other_fragment != NULL ? other_fragment : settled != NULL ? settled : fragment.nir, &fragment, &fs.carried);
		if (options->samples <= 1 && !fs_key.sample_alpha_to_coverage)
			still_of(other_fragment != NULL ? other_fragment : settled != NULL ? settled : fragment.nir, handed_as, fs.data, &fs.still);
		if (options->print) {
			print_program(&fs, fragment.name, "fragments", options);
			if (fs.regions != NULL)
				print_regions(stdout, fragment.name, fs.regions);
		}
		fs.moves = moves;
		if (named)
			keep_program(fragment_name, &fs);
	}
	if (late)
		out->fragment_used = numbers_late.used;
	memcpy(out->fragment_lower, numbers_late.halves.of[0], sizeof(out->fragment_lower));
	memcpy(out->fragment_upper, numbers_late.halves.of[1], sizeof(out->fragment_upper));
	out->fragment_way = late ? options->fragment_way : fs.way;
	const struct v3d_fs_prog_data *f = (const void *)fs.data;
	took[3] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	bool sizes_points = false;      /* the function has a point's size among its outputs */
	nir_foreach_shader_out_variable(variable, vertex.nir)
		sizes_points |= variable->data.location == VARYING_SLOT_PSIZ;
	struct v3d_vs_key vs_key = { .base.is_last_geometry_stage = true, .base.sampler_is_32b = options->vertex_wide | (vertex.whole & ~vertex.images), .num_used_outputs = f->num_inputs,
				     .per_vertex_point_size = options->points && sizes_points };
	memcpy(vs_key.used_outputs, f->input_slots, sizeof(vs_key.used_outputs));
	struct v3d_vs_key bin_key = { .base.is_last_geometry_stage = true, .base.sampler_is_32b = options->vertex_wide | (vertex.whole & ~vertex.images), .is_coord = true,
				      .per_vertex_point_size = options->points && sizes_points };
	/* the name of these vertex programs: the function, what it links, the keys, what is known of the vertex function's buffers */
	uint64_t name[2] = { 0xcbf29ce484222325ull, 0x84222325cbf29ce4ull };
	if (lent_vertex != NULL) {      /* what it was read from has a name already */
		digest(name, lent_vertex->name, sizeof(lent_vertex->name));
	} else {
		digest(name, vertex_bitcode, vertex_bytes); /* (none of `covers`, which is one function) */
		digest_linked(name, &options->vertex_linked);
		digest(name, options->vertex_image_formats, sizeof(options->vertex_image_formats));
		if (patch != NULL)
			digest(name, patch, sizeof(*patch));
	}
	digest(name, &options->gpu_patch, sizeof(options->gpu_patch));
	digest(name, &thrown, sizeof(thrown));
	digest(name, options->packed_attributes, sizeof(options->packed_attributes));
	digest(name, &writes_stencil, sizeof(writes_stencil)); /* OWN_VERTEX */
	digest(name, &options->pixels, sizeof(options->pixels));
	digest(name, &options->vertex_mixing, sizeof(options->vertex_mixing)); /* likewise */
	for (uint32_t k = 0; k < options->known_count; k++) {
		if (!options->known[k].fragment) {
			digest(name, &options->known[k].buffer, sizeof(options->known[k].buffer));
			digest(name, &options->known[k].offset, sizeof(options->known[k].offset));
			digest(name, options->known[k].bytes, options->known[k].count);
		}
	}
	uint64_t bin_name[2] = { name[0], name[1] };
	if (fs.carried.count != 0)      /* (what sorts takes nothing of it) */
		digest(name, &fs.carried, sizeof(fs.carried));
	digest(name, &vs_key, sizeof(vs_key));
	digest(bin_name, &bin_key, sizeof(bin_key));
	const bool kept_vs = kept_program_of(name, &vs), kept_bin = kept_program_of(bin_name, &bin);
	if (!kept_vs || !kept_bin) {
		OWN_VERTEX();
		if (options->pixels)    /* before hide_points(), which moves a point out of what a viewport shows */
			old_places(vertex.nir, V3DC_PIXELS_ACROSS);
		if (vs_key.per_vertex_point_size) {
			nir_index_instrs(nir_shader_get_entrypoint(vertex.nir));
			NIR_PASS(_, vertex.nir, hide_points);
		}
	}
	uint64_t same_bin[2];
	bool named_bin = false, found_bin = false;
	if (!kept_bin) {
		for_bin = nir_shader_clone(NULL, vertex.nir);
		named_bin = knows_vertex && !options->print && name_of_nir(for_bin, &bin_key, sizeof(bin_key), options->gpu_patch, same_bin);
		found_bin = named_bin && kept_program_of(same_bin, &bin);
	}
	/* (of a kept one as it was found when it was made: vertex.nir may be the whole function here) */
	const bool writes = vertex.written_buffers != 0 || vertex.stores_elsewhere || vertex.images != 0;
	const bool counts = kept_vs ? vs.counts : writes && takes_written(vertex.nir, vertex.written_buffers);
	if (!kept_vs) {
		const struct v3dc_reach none = { 0 }, puts = vertex.stores_elsewhere ? reach_of(vertex.nir, true) : none,
			takes = writes && vertex.elsewhere ? reach_of(vertex.nir, false) : none;
		if (writes && !only_draws(vertex.nir, vertex.written_buffers)) {
			snprintf(out->error, sizeof(out->error), "the vertex function %s: what it gives back depends on what it writes, "
				 "and the GPU runs it again in each tile", vertex.name);
			goto done;
		}
		const struct v3dc_reach finds = vertex.elsewhere ? reach_of(vertex.nir, false) : none;
		const bool carries = carry(vertex.nir, &fs.carried);
		uint64_t same[2];
		const bool named = knows_vertex && !options->print && name_of_nir(vertex.nir, &vs_key, sizeof(vs_key), options->gpu_patch, same);
		const bool found = named && kept_program_of(same, &vs);
		if (!found && !kept_bin && !found_bin && !options->print)
			sorting = begin_beside(compiler, options, &bin_key, sizeof(bin_key), for_bin, "sorting");
		if (!found && !compile(compiler, &vs_key.base, vertex.nir, options, "drawing", &vs, out->error))
			goto done;
		vs.used = vertex_used;
		vs.counts = counts;
		vs.far = vertex_far;
		vs.keeps = vertex_keeps;
		vs.puts = puts;
		vs.takes = takes;
		vs.finds = finds;
		vs.carries = carries;
		if (named && !found)
			keep_program(same, &vs);
		keep_program(name, &vs);
	}
	if (!kept_bin) {
		struct beside *const begun = sorting;
		sorting = NULL;
		if (!found_bin && !(begun != NULL ? finish_beside(begun, true, &bin, out->error)
				    : compile(compiler, &bin_key.base, for_bin, options, "sorting", &bin, out->error)))
			goto done;
		bin.used = vertex_used;
		if (named_bin && !found_bin)
			keep_program(same_bin, &bin);
		keep_program(bin_name, &bin);
	}
#undef OWN_VERTEX
	for (unsigned i = 0; i < V3DC_USED_WORDS; i++)
		out->vertex_used.words[i] = vs.used.words[i] | bin.used.words[i];
	struct v3d_vs_prog_data *v = (void *)vs.data, *b = (void *)bin.data;
	took[4] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	if (times)
		fprintf(stderr, "v3dc: %s and %s: %llu us reading both, %llu us for what is known, %llu us for fragments, %llu us for vertices\n",
			vertex.name, fragment.name, (took[1] - took[0]) / 1000, (took[2] - took[1]) / 1000, (took[3] - took[2]) / 1000, (took[4] - took[3]) / 1000);
	struct vpm_config vpm_bin, vpm;
	if (!v3d_compute_vpm_config(&device, b, v, NULL, NULL, &vpm_bin, &vpm)) {
		snprintf(out->error, sizeof(out->error), "the programs for %s do not fit the GPU's memory for vertices on their way", vertex.name);
		goto done;
	}

	/* Mesa's memory ends here: all of it into one piece after the structure */
	struct v3dc_pipeline *whole = realloc(out, sizeof(*out) + program_bytes(&fs) + program_bytes(&vs) + program_bytes(&bin));
	if (whole == NULL) {
		snprintf(out->error, sizeof(out->error), "no memory for the programs");
		goto done;
	}
	out = whole;
	uint8_t *at = (uint8_t *)(out + 1);
	memset(at, 0, program_bytes(&fs) + program_bytes(&vs) + program_bytes(&bin));
	/* They put values aside into the same memory, and the GPU runs vertices and fragments at the same time: a thread finds its part by its
	 * number times the size of a part, so that size has to be one for all three. (With a size for each, a vertex's thread writes over what
	 * another one of a fragment has put aside, now and then.) */
	const uint32_t aside = MAX3(fs.data->spill_size, vs.data->spill_size, bin.data->spill_size);
	at = copy_program(at, &fs, fragment.optional, aside, &out->fragment);
	at = copy_program(at, &vs, vertex.optional, aside, &out->vertex);
	at = copy_program(at, &bin, vertex.optional, aside, &out->bin);

	/* The attributes in the order in which the programs read them: Mesa's "driver location" */
	for (unsigned location = 0; location < V3DC_ATTRIBUTES; location++) {
		/* (both programs' places are alike, given before there were two. What a function only stores, the sorting program alone reads) */
		const int32_t place = MAX2(v->driver_location_map[VERT_ATTRIB_GENERIC0 + location], b->driver_location_map[VERT_ATTRIB_GENERIC0 + location]);
		if (place < 0 || !(vertex.attributes & 1u << location))
			continue;
		if (place >= V3DC_ATTRIBUTES || place >= (int32_t)ARRAY_SIZE(v->vattr_sizes)) {
			snprintf(out->error, sizeof(out->error), "%s reads more attributes than are written", vertex.name);
			goto done;
		}
		out->attributes[place] = (struct v3dc_attribute){ .location = vertex.attribute_places[location], .bin_values = b->vattr_sizes[place],
								  .values = v->vattr_sizes[place], .floats = vertex.float_attributes >> location & 1 };
		if ((uint32_t)place + 1 > out->attribute_count)
			out->attribute_count = place + 1;
	}
	textures_of(&out->vertex_textures, &vertex, &options->vertex_mixing);
	textures_of(&out->fragment_textures, &fragment, &options->fragment_mixing);
	out->vertex_buffers = vertex.buffers;
	out->fragment_buffers = fragment.buffers;
	memcpy(out->vertex_beyond, vertex.beyond, sizeof(out->vertex_beyond));
	out->vertex_written = vertex.written_buffers | (vertex.stores_elsewhere ? V3DC_ELSEWHERE : 0);
	out->fragment_written = fragment.written_buffers | (fragment.elsewhere ? V3DC_ELSEWHERE : 0);
	out->vertex_counts = counts;
	/* (one whose pointer is compared with null is at 0 where it is not set, and the function goes round it) */
	out->vertex_far = vs.far & ~vertex.optional;
	out->vertex_keeps = vs.keeps & ~vertex.optional;
	out->fragment_keeps &= ~fragment.optional;
	out->fragment_far = fragment_far & ~fragment.optional;
	out->vertex_drawn = vs.finds.all || vs.finds.count != 0 ? V3DC_ELSEWHERE : 0;
	out->vertex_finds = vs.finds;
	out->vertex_puts = vs.puts;
	out->vertex_takes = vs.takes;
	out->fragment_puts = fragment_puts;
	out->fragment_takes = fragment_takes;
	for (uint32_t i = 0; i < out->vertex.uniform_count; i++) {
		const struct v3dc_uniform u = out->vertex.uniforms[i];
		if ((u.kind == V3DC_BUFFER_ADDRESS || u.kind == V3DC_STORAGE_ADDRESS || u.kind == V3DC_OPTIONAL_ADDRESS) && u.buffer < 31)
			out->vertex_drawn |= 1u << u.buffer;
	}
	out->render_targets = fs_key.cbufs;
	out->fragment_halves = fs.short_textures;
	out->fragment_ahead = fs.ahead;
	if (fs.regions != NULL)
		out->fragment_regions = *fs.regions;
	out->carried = vs.carries ? fs.carried.textures : 0;
	out->fragment_still = fs.still;
	out->xy_granularity = device.clipper_xy_granularity;
	out->writes_z = f->writes_z;
	out->disable_early_z = f->disable_ez;
	out->uses_center_w = f->uses_center_w;
	out->uses_primitive_id = f->uses_pid;
	out->each_sample = f->force_per_sample_msaa;
	out->stencil = !stencil.any ? V3DC_STENCIL_NONE : stencil.known ? V3DC_STENCIL_KNOWN : V3DC_STENCIL_EACH;
	out->stencil_value = stencil.known ? (uint8_t)stencil.value : 0;
	out->reads_targets = reads_targets;
	out->targets_read = targets_read;
	assert((tile_reads_in(&fs, &device) & ~targets_read) == 0);
	out->tile_bytes = fragment.tile_bytes;
	out->threadgroup_buffers = fragment.threadgroup_buffers;
	out->prints = vertex.prints || fragment.prints;
	out->locks_scoreboard_on_first_switch = f->lock_scoreboard_on_first_thrsw;
	out->uses_implicit_point_line_varyings = f->uses_implicit_point_line_varyings;
	/* Mesa's writes_psiz says that the function writes one; the programs have it among a vertex's outputs only when made for points */
	out->writes_point_size = vs_key.per_vertex_point_size && v->writes_psiz;
	out->sizes_points = sizes_points || in_points;
	for (unsigned i = 0; i < vertex.link.count; i++) {
		out->writes_layer |= strcmp(vertex.link.names[i], "air.render_target_array_index") == 0;
		out->writes_viewport |= strcmp(vertex.link.names[i], "air.viewport_array_index") == 0;
	}
	out->chooses_viewport = out->writes_viewport;
	out->asks_base_instance = vertex.asks_base_instance;
	out->writes_layer |= options->views;            /* a view may be for another one */
	out->writes_viewport |= options->views;
	out->vertex_images = vertex.images;
	out->fragment_images = fragment.images;
	out->varyings = f->num_inputs;
	STATIC_ASSERT(ARRAY_SIZE(f->flat_shade_flags) == V3DC_FLAG_WORDS);
	memcpy(out->flat, f->flat_shade_flags, sizeof(out->flat));
	memcpy(out->no_perspective, f->noperspective_flags, sizeof(out->no_perspective));
	memcpy(out->centroid, f->centroid_flags, sizeof(out->centroid));
	stage_of(&out->bin_stage, b, &vpm_bin);
	stage_of(&out->vertex_stage, v, &vpm);
done:
	if (sorting != NULL) {          /* the one for drawing failed */
		char unsaid[sizeof(out->error)];
		finish_beside(sorting, false, &bin, unsaid);
	}
	if (vertex.nir != NULL && own_vertex)
		ralloc_free(vertex.nir);
	if (lent_vertex != NULL)
		give_back(lent_vertex);
	if (lent_fragment != NULL)
		give_back(lent_fragment);
	if (fragment.nir != NULL)
		ralloc_free(fragment.nir);
	if (for_bin != NULL)
		ralloc_free(for_bin);
	if (other_fragment != NULL)
		ralloc_free(other_fragment);
	if (settled != NULL)
		ralloc_free(settled);
	drop(&fs);
	drop(&vs);
	drop(&bin);
	return out;
}

void
v3dc_pipeline_free(struct v3dc_pipeline *pipeline)
{
	free(pipeline);
}

/* ---- kernels ---- */

/* What the translator has to know, of what the plug-in says */
static void
kernel_of(const struct v3dc_kernel_options *options, struct air_linked *linked, struct air_kernel *kernel)
{
	*kernel = (struct air_kernel){ .size = { options->size[0], options->size[1], options->size[2] }, .bounded = options->bounded,
				      .allowed = options->allowed, .apart = (options->allowed & V3DC_FOLDS_APART) != 0 };
	memcpy(kernel->image_formats, options->image_formats, sizeof(kernel->image_formats));
	memcpy(kernel->threadgroup_lengths, options->threadgroup_lengths, sizeof(kernel->threadgroup_lengths));
	memcpy(kernel->block, options->block, sizeof(kernel->block));
	fetches_of(kernel->fetches, options->fetches);
	if (options->bounded != 0 && (options->allowed & V3DC_ROWS_AS_WRITTEN) != 0)
		kernel->bounded = V3DC_CUT_ALL;
	kernel->index_buffer = options->index_buffer;
	kernel->index_bytes = options->index_bytes;
	kernel->linked = linked_of(&options->linked, linked);
	kernel->after_objects = options->after_objects;
	kernel->payload_bytes = options->payload_bytes;
}

bool
v3dc_kernel_check(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options, char error[256])
{
	if (!has_room()) {
		__block bool made;
		with_room(^{ made = v3dc_kernel_check(bitcode, bytes, options, error); });
		return made;
	}
	v3d_gives_up = false; /* what this thread was asked for before says nothing of this */
	if (options == NULL || options->version != V3DC_VERSION) {
		snprintf(error, 256, "the compiler is of another version than its user");
		return false;
	}
	struct air_linked linked;
	struct air_kernel kernel;
	kernel_of(options, &linked, &kernel);
	kernel.threads_at_most = options->size[0] * options->size[1] * options->size[2];
	for (unsigned k = 0; k < 3; k++)
		kernel.size[k] = k == 0 ? 64 : 1;
	kernel.any_size = true;
	kernel.block[0] = kernel.block[1] = 1;
	/* the formats of what it writes are not known: 0, for which the translator takes what the texture holds */
	memset(kernel.image_formats, 0, sizeof(kernel.image_formats));
	struct air_function function = { 0 };
	air_kernel_to_nir(bitcode, bytes, &air_options, &kernel, &function);
	const bool good = function.nir != NULL;
	if (good)
		ralloc_free(function.nir);
	else
		snprintf(error, 256, "%.250s", function.error);
	return good;
}

uint32_t
v3dc_kernel_width(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options)
{
	if (!has_room()) {
		__block uint32_t made;
		with_room(^{ made = v3dc_kernel_width(bitcode, bytes, options); });
		return made;
	}
	v3d_gives_up = false; /* what this thread was asked for before says nothing of this */
	if (options == NULL || options->version != V3DC_VERSION)
		return 16;
	struct air_linked linked;
	struct air_kernel kernel;
	kernel_of(options, &linked, &kernel);
	kernel.only_width = true;
	struct air_function function = { 0 };
	air_kernel_to_nir(bitcode, bytes, &air_options, &kernel, &function);
	return function.width != 0 ? function.width : 16;
}

struct differing {
	BITSET_WORD *defs;              /* values that two threadgroups of a dispatch may have differently */
	struct set *loops;              /* loops that they may leave, or go round in, after different rounds */
};

/* Whether one threadgroup may come to this place and another one not */
static bool
place_differs(const struct differing *d, const nir_cf_node *node)
{
	for (const nir_cf_node *in = node->parent; in != NULL; in = in->parent) {
		if (in->type == nir_cf_node_if && BITSET_TEST(d->defs, nir_cf_node_as_if((nir_cf_node *)in)->condition.ssa->index))
			return true;
		if (in->type == nir_cf_node_loop && _mesa_set_search(d->loops, in) != NULL)
			return true;
	}
	return false;
}

static bool
differs(nir_src *src, void *data)
{
	const struct differing *d = data;
	return !BITSET_TEST(d->defs, src->ssa->index); /* (false ends the search) */
}

/* Whether all threadgroups come to the same barriers, as often. A barrier holds a whole supergroup: of two threadgroups in it one would wait for the other after that has
 * ended. What counts as the same: numbers in the program, words of the dispatch's own buffers, and what is made of those. */
static bool
same_barriers(nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool waits = false, same = true;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block)
			waits |= instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_barrier
				&& nir_intrinsic_execution_scope(nir_instr_as_intrinsic(instr)) != SCOPE_NONE;
	}
	if (!waits)
		return true;
	nir_index_ssa_defs(impl);
	struct differing d = { .defs = calloc(BITSET_WORDS(impl->ssa_alloc), sizeof(BITSET_WORD)), .loops = _mesa_pointer_set_create(NULL) };
	for (bool again = d.defs != NULL; again;) {
		again = false;
		nir_foreach_block(block, impl) {
			const bool here = place_differs(&d, &block->cf_node);
			nir_foreach_instr(instr, block) {
				nir_def *def = nir_instr_def(instr);
				if (instr->type == nir_instr_type_jump) {
					nir_cf_node *loop = &block->cf_node;
					while (loop != NULL && loop->type != nir_cf_node_loop)
						loop = loop->parent;
					const bool leaves = nir_instr_as_jump(instr)->type != nir_jump_break && nir_instr_as_jump(instr)->type != nir_jump_continue;
					same &= !leaves;
					if (here && loop != NULL && _mesa_set_search(d.loops, loop) == NULL) {
						_mesa_set_add(d.loops, loop);
						again = true;
					}
					continue;
				}
				if (def == NULL || BITSET_TEST(d.defs, def->index))
					continue;
				bool other = here;
				if (instr->type == nir_instr_type_phi) {
					nir_foreach_phi_src(src, nir_instr_as_phi(instr))
						other |= BITSET_TEST(d.defs, src->src.ssa->index) || place_differs(&d, &src->pred->cf_node);
				} else if (instr->type == nir_instr_type_alu || instr->type == nir_instr_type_load_const
					   || (instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_ubo)) {
					other |= !nir_foreach_src(instr, differs, &d);
				} else {
					other = true;
				}
				if (other) {
					BITSET_SET(d.defs, def->index);
					again = true;
				}
			}
		}
	}
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (d.defs != NULL && instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_barrier
			    && nir_intrinsic_execution_scope(nir_instr_as_intrinsic(instr)) != SCOPE_NONE)
				same &= !place_differs(&d, &block->cf_node);
		}
	}
	same &= d.defs != NULL;
	_mesa_set_destroy(d.loops, NULL);
	free(d.defs);
	return same;
}

/* A way that a kernel has been compiled in, with all that is known of it behind compile(): the one that stays is often not the last one, and is not made again then */
struct way {
	bool there;
	bool whole_loops, rounds_in_groups; /* what is asked of its NIR, which is gone */
	struct { unsigned own; uint8_t rounds; bool plain, streams, rows, apart; } by; /* (`rows` makes no difference to a plain one, and is false there) */
	struct air_function function;
	struct compiled cs;
	struct v3dc_ahead ahead;
	struct held held;
	struct v3dc_reach puts;
	struct v3dc_lookups lookups;
	uint32_t far, keeps_buffers, second_bytes;
	unsigned own;
	float spared;
	bool changed, could_stream, small_places, together, known_used;
};
enum { WAYS = 4 }; /* the best one so far, the best one with rows, the plain one, and one more */

static bool
same_way(const struct way *a, const struct way *b)
{
	return a->by.own == b->by.own && a->by.rounds == b->by.rounds && a->by.plain == b->by.plain && a->by.streams == b->by.streams && a->by.rows == b->by.rows && a->by.apart == b->by.apart;
}

static void
forget_way(struct way *w)
{
	drop(&w->cs);
	memset(w, 0, sizeof(*w));
}

struct v3dc_kernel *
v3dc_kernel_create(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options)
{
	if (!has_room()) {
		__block struct v3dc_kernel *made;
		with_room(^{ made = v3dc_kernel_create(bitcode, bytes, options); });
		return made;
	}
	v3d_gives_up = false; /* what this thread was asked for before says nothing of this */
	struct v3dc_kernel *out = calloc(1, sizeof(*out));
	if (out == NULL)
		return NULL;
	out->version = V3DC_VERSION;
	if (options == NULL || options->version != V3DC_VERSION) {
		snprintf(out->error, sizeof(out->error), "the compiler is of another version than its user");
		return out;
	}
	struct v3d_device_info device;
	const struct v3d_compiler *compiler = compiler_for(options->gpu_patch, &device);
	struct air_linked linked;
	struct air_kernel kernel;
	kernel_of(options, &linked, &kernel);
	struct air_function function = { 0 };
	struct compiled cs = { 0 };
	/* (a second program goes the general one's way, or its floats may be grouped otherwise) */
	kernel.apart |= options->known_apart;
	bool plain = options->known_plain; /* without V3DC_KERNELS_AHEAD */
	uint8_t rounds = 0; /* of a long loop go together: 0 as many as seem good, or all of them */
	const bool second = options->known_count != 0;
	bool settled = second && plain; /* the ways have been compiled: this one stays */
	float best = INFINITY; /* time of the ways so far, where the first one puts something aside, and which it was */
	uint8_t best_rounds = 0;
	bool best_plain = false;
	unsigned most_own = UINT_MAX, best_own = UINT_MAX; /* keep_own()'s */
	bool streams = false, with_streams = false; /* what all lanes read alike in a loop is left to a stream of uniforms, and this way has been tried */
	float shared_time = INFINITY;
	uint32_t shared_aside = 0;
	/* the rows and taps of filters are joined; the ways have been gone without that too; and what they came to with it */
	bool rows = (options->allowed & V3DC_ROWS_AS_WRITTEN) == 0, both = false, any_joined = false, in_doubt = false; /* (that is: whether what was joined is any quicker) */
	struct { float time; bool plain, streams; uint8_t rounds; unsigned own; } with_rows = { 0 };
	/* what is known of a way behind compile() */
	struct v3dc_ahead ahead = { 0 };
	struct held held = { 0 };
	struct v3dc_reach puts = { 0 };
	struct v3dc_lookups lookups = { 0 };
	uint32_t far = 0, second_bytes = 0;
	unsigned own = 0;
	float spared = 0; /* (likely_time() takes all lookups for equally long) */
	bool changed = false, could_stream = false, small_places = false, together = false, made = false, whole_loops = false, rounds_in_groups = false;
	struct way *ways = calloc(WAYS + 1, sizeof(*ways)), *const now = ways != NULL ? &ways[WAYS] : NULL; /* (without memory for them each is made again) */
again:
	if (v3d_stopped()) {
		snprintf(out->error, sizeof(out->error), "the kernel is given up");
		goto done;
	}
	if (ways != NULL) {
		memset(now, 0, sizeof(*now));
		now->by.own = most_own;
		now->by.rounds = rounds;
		now->by.plain = plain;
		now->by.streams = streams;
		now->by.rows = rows && !plain;
		now->by.apart = kernel.apart;
		for (unsigned k = 0; k < WAYS; k++) {
			if (ways[k].there && same_way(&ways[k], now)) {
				*now = ways[k];
				memset(&ways[k], 0, sizeof(ways[k]));
				break;
			}
		}
	}
	const bool there = ways != NULL && now->there;
	if (there) {
		function = now->function;
		cs = now->cs;
		out->keeps_buffers = now->keeps_buffers;
		out->known_used = now->known_used;
		goto have;
	}
	air_kernel_to_nir(bitcode, bytes, &air_options, &kernel, &function);
	while (function.nir == NULL && function.no_rows != 0) { /* these are written through a copy, as those are that are no rows */
		uint32_t left = function.no_rows;
		while (left != 0)
			kernel.image_formats[u_bit_scan(&left)] &= ~V3DC_IMAGE_ROWS;
		air_kernel_to_nir(bitcode, bytes, &air_options, &kernel, &function);
	}
	snprintf(out->name, sizeof(out->name), "%s", function.name);
	if (function.nir == NULL) {
		snprintf(out->error, sizeof(out->error), "the kernel %s: %.200s", function.name, function.error);
		goto done;
	}
	function.nir->rows_differ = (options->allowed & V3DC_ROWS_AS_WRITTEN) != 0;
	function.nir->small_as_written = (options->allowed & V3DC_SMALL_AS_WRITTEN) != 0;
	out->hardware = (uint16_t)(function.nir->info.workgroup_size[0] * function.nir->info.workgroup_size[1] * function.nir->info.workgroup_size[2]);
	out->width = function.width;
	STATIC_ASSERT(sizeof(out->mesh) == sizeof(function.mesh) && offsetof(struct v3dc_mesh, payload) == offsetof(struct air_mesh, payload));
	memcpy(&out->mesh, &function.mesh, sizeof(out->mesh));
	far = far_buffers(function.nir, &out->keeps_buffers);
	nothing_in(function.nir, options->mixing.unset);
	mix_floats(function.nir, &function, &options->mixing);
	if (options->print)
		nir_print_shader(function.nir, stdout);
	puts = reach_of_copy(function.nir, true);
	struct v3dc_options compile_options = { .version = V3DC_VERSION, .gpu_patch = options->gpu_patch, .allowed = options->allowed, .print = options->print };
	if (options->known_count != 0) {
		for (uint32_t i = 0; i < options->known_count && compile_options.known_count < V3DC_KNOWN; i++) {
			if (options->known[i].buffer == V3DC_KNOWN_GROUPS && options->known[i].count == sizeof(out->most_groups)) {
				if ((options->allowed & V3DC_ROWS_AS_WRITTEN) == 0) {
					memcpy(out->most_groups, options->known[i].bytes, sizeof(out->most_groups));
					memcpy(function.nir->most_workgroups, out->most_groups, sizeof(out->most_groups));
				}
				continue;
			}
			compile_options.known[compile_options.known_count] = options->known[i];
			compile_options.known[compile_options.known_count++].fragment = false;
		}
	}
	const uint32_t exact = exact_units(function.nir, function.whole & ~options->wide, 0);
	struct v3d_key key = { .sampler_is_32b = options->wide | (exact & ~function.images) };
	exact_images(function.nir, exact & function.images);
	NIR_PASS(_, function.nir, pixels_into_rows, function.rows);
	if (function.table_count != 0) {
		/* a lookup takes one texture for all threads: a turn for each that some of them mean, where they may mean several */
		key.sampler_is_32b |= 1u << AIR_ROWS;
		const nir_lower_non_uniform_access_options turns = { .types = nir_lower_non_uniform_texture_access };
		NIR_PASS(_, function.nir, nir_opt_non_uniform_access);
		NIR_PASS(_, function.nir, nir_lower_non_uniform_access, &turns);
	}
	if ((options->allowed & V3DC_DIVISIONS_AS_WRITTEN) == 0)
		NIR_PASS(_, function.nir, columns_again); /* (vectors stay as they are: by their instructions it is seen below which loops are short enough to be written out) */
	memset(&ahead, 0, sizeof(ahead));
	memset(&held, 0, sizeof(held));
	changed = could_stream = small_places = false;
	own = second_bytes = 0;
	spared = 0;
	bool joined = false, masks = false;
	if (plain) {
		settle(function.nir, AS_LOOPS, NULL);
		as_it_is(function.nir, &held, (options->allowed & V3DC_DIVISIONS_AS_WRITTEN) == 0);
		with_arguments(function.nir, &compile_options, false, out, &held);
	}
	if ((options->allowed & V3DC_KERNELS_AHEAD) != 0 && !plain && nir_shader_get_entrypoint(function.nir)->ssa_alloc < TIDIED_VALUES) {
		NIR_PASS(_, function.nir, count_plainly);
		function.nir->not_whole = second ? options->known_rounds : rounds;
		settle(function.nir, WRITTEN_OUT, NULL);
		as_it_is(function.nir, &held, (options->allowed & V3DC_DIVISIONS_AS_WRITTEN) == 0);
		function.nir->not_whole = rounds; /* (from here on a second program may go another way than the general one) */
		with_arguments(function.nir, &compile_options, true, out, &held);
		if (options->known_count != 0 && (options->allowed & V3DC_DIVISIONS_AS_WRITTEN) == 0)
			NIR_PASS(_, function.nir, columns_again); /* (what a program hands over may be how long a row is) */
		read_ahead(function.nir, function.optional, options->near ? NULL : &ahead);
		if ((options->allowed & V3DC_TABLES_AS_WRITTEN) == 0)
			NIR_PASS(_, function.nir, turn_tables);
		if ((options->allowed & V3DC_TABLES_AS_WRITTEN) == 0)
			own = keep_own(function.nir, most_own);
		if ((options->allowed & V3DC_HALVES_AS_WRITTEN) == 0)
			NIR_PASS(_, function.nir, halve_tables);
		function.nir->reads_on = goes_on(options->gpu_patch, options->allowed, V3DC_READS_ON);
		if ((options->allowed & V3DC_NARROW_AS_WRITTEN) == 0)
			NIR_PASS(_, function.nir, join_narrow, options->near ? NULL : &ahead.behind);
		NIR_PASS(_, function.nir, join_lookups);
		if (!options->near)
			NIR_PASS(_, function.nir, reads_without_branches, function.optional, &ahead);
		NIR_PASS(_, function.nir, share_lookups, streams, rows, &joined, &masks, &could_stream);
		any_joined |= joined; /* (by any of the ways, also one that did not stay) */
		if (rows && function.nir->lookups_shared) { /* what lanes share may be rows now, of which one lookup brings two */
			bool again = false;
			NIR_PASS(_, function.nir, nir_opt_copy_prop);
			NIR_PASS(_, function.nir, nir_opt_dce);
			NIR_PASS(_, function.nir, share_lookups, true, true, &again, &masks, NULL);
			any_joined |= again;
		}
		if (rows) {
			NIR_PASS(_, function.nir, nir_opt_copy_prop);
			NIR_PASS(_, function.nir, nir_opt_algebraic); /* (of numbers of floats nothing changes: as_it_is()) */
			NIR_PASS(_, function.nir, nir_opt_constant_folding);
			NIR_PASS(_, function.nir, nir_opt_dce);
			bool packed = false;
			NIR_PASS(packed, function.nir, pack_stores);
			any_joined |= packed || masks; /* (what is exchanged for it waits in registers as well) */
			in_doubt |= packed || masks;
		}
		if (function.nir->most_workgroups[0] != 0) { /* (the taps have been looked at: from here on they may differ) */
			NIR_PASS(_, function.nir, places_within, true);
			NIR_PASS(_, function.nir, nir_opt_copy_prop);
			NIR_PASS(_, function.nir, nir_opt_dce);
		}
		bool lasts = false;
		if (rows)
			NIR_PASS(lasts, function.nir, lookups_that_last, &spared);
		if (lasts) {
			NIR_PASS(_, function.nir, nir_opt_copy_prop);
			NIR_PASS(_, function.nir, nir_opt_constant_folding);
			NIR_PASS(_, function.nir, nir_opt_cse);
			NIR_PASS(_, function.nir, nir_opt_dce);
			any_joined = true;
		}
		if ((options->allowed & V3DC_ROUNDS_AS_WRITTEN) == 0)
			NIR_PASS(_, function.nir, count_rounds_ahead);
		if ((options->allowed & V3DC_ONE_TABLE) == 0 && options->bounded == 0) { /* (threads that are not there at a grid's edge write nothing) */
			const uint32_t one = function.nir->info.shared_size;
			NIR_PASS(_, function.nir, take_turns);
			second_bytes = function.nir->info.shared_size - one;
		}
		changed = true;
		if (options->print)
			nir_print_shader(function.nir, stdout);
	}
	if ((options->allowed & V3DC_DIVISIONS_AS_WRITTEN) == 0) {
		NIR_PASS(_, function.nir, divide_small, options->size, function.offsets, options->near ? NULL : &small_places);
		NIR_PASS(_, function.nir, join_limits);
	}
	if ((options->allowed & V3DC_ZEROS_AS_WRITTEN) == 0)
		NIR_PASS(_, function.nir, leave_out_zeros);
	together = same_barriers(function.nir); /* (compile() changes it) */
	lookups = lookups_of(function.nir);
	function.nir->not_if_long = (options->allowed & V3DC_NOT_IF_LONG) != 0;
	made = compile(compiler, &key, function.nir, &compile_options, "kernel", &cs, out->error);
	if (function.nir->is_long) {
		snprintf(out->error, sizeof(out->error), "%s", V3DC_IS_LONG);
		goto done;
	}
have:
	if (there) {
		ahead = now->ahead;
		held = now->held;
		puts = now->puts;
		lookups = now->lookups;
		far = now->far;
		second_bytes = now->second_bytes;
		own = now->own;
		spared = now->spared;
		changed = now->changed;
		could_stream = now->could_stream;
		small_places = now->small_places;
		together = now->together;
		whole_loops = now->whole_loops;
		rounds_in_groups = now->rounds_in_groups;
		made = true;
	} else {
		whole_loops = function.nir->whole_loops != 0;
		rounds_in_groups = function.nir->rounds_in_groups != 0;
	}
	const bool aside = !made || cs.data->spill_size != 0;
	const bool wide = own != 0 && made && cs.data->threads < 4; /* with less that is kept there may be registers for four threads */
	if (!settled && (best < INFINITY || (changed && aside) || wide)) {
		/* What is read early is kept for longer, and so is what several rounds of a loop need: more than the registers hold. Then the function is compiled with long loops in groups of
		 * four rounds, where they were written out in whole or in groups of eight, of two, and as loops, and at last as it is written, until nothing is put aside. The way stays that is
		 * likely to take the least time: what is put aside costs little before a loop and much in it. An array of the function's own whose places are known where its short loops are
		 * written out lies in memory otherwise (a product of matrices with a block of 4 x 4 numbers for each thread: 677 lookups for 16 threads, and 148 the other way). */
		const float time = made ? likely_time(cs.data) - spared : INFINITY;
		if (time < best) {
			best = time;
			best_plain = plain;
			best_rounds = rounds;
			best_own = most_own;
		}
		if ((aside || wide) && own != 0) { /* first of all less is kept for the lanes beside */
			most_own = aside && own > 16 ? 16 : 0;
			goto afresh;
		}
		if (aside && !plain) {
			if (rounds != 1 && (whole_loops || rounds_in_groups) && (options->allowed & V3DC_ROUNDS_AS_WRITTEN) == 0 && (!made || cs.bytes < 4000 * 8)) {
				rounds = rounds == 0 && whole_loops ? 4 : rounds == 2 ? 1 : 2;
				goto afresh;
			}
			if (!second) {
				plain = true;
				rounds = 0;
				goto afresh;
			}
		}
		if (best < INFINITY && (best_plain != plain || best_rounds != rounds || best_own != most_own)) {
			most_own = best_own;
			plain = best_plain;
			rounds = best_rounds;
			settled = true;
			goto afresh;
		}
	}
	/* A lookup for all lanes brings four words to each of them, and then every word goes to all the others by a shuffle, which only the unit for additions does. A stream brings one word
	 * at a time to all of them beside other work, and lets the QPU stand when it begins. Which is better depends on what else the loop does (forces among bodies: 124 instructions for
	 * eight, and 98 with a stream): both are compiled. */
	if (made && !with_streams && could_stream && (options->allowed & V3DC_STREAMS) != 0) {
		with_streams = settled = true;
		streams = true;
		shared_time = likely_time(cs.data);
		shared_aside = cs.data->spill_size;
		goto afresh;
	}
	if (streams && (!made || cs.data->spill_size > shared_aside || likely_time(cs.data) > shared_time * 0.97f)) {
		streams = false;
		goto afresh;
	}
	/* What one lookup brings for several rows or taps waits in registers until it is used. Where they do not suffice, all ways are gone once more without that; and where numbers were
	 * looked into for it, which may take one another's better partners away */
	if (rows && any_joined && !both && (aside || in_doubt)) {
		with_rows.time = made ? likely_time(cs.data) - spared : INFINITY;
		with_rows.plain = plain;
		with_rows.streams = streams;
		with_rows.rounds = rounds;
		with_rows.own = most_own;
		both = true;
		rows = streams = with_streams = false;
		plain = options->known_plain;
		settled = second && plain;
		rounds = 0;
		most_own = UINT_MAX;
		best = INFINITY;
		goto afresh;
	}
	if (both && !rows && with_rows.time < INFINITY && (!made || with_rows.time <= likely_time(cs.data) - spared)) {
		rows = settled = with_streams = true;
		plain = with_rows.plain;
		streams = with_rows.streams;
		rounds = with_rows.rounds;
		most_own = with_rows.own;
		shared_time = INFINITY; /* (these have been compared) */
		shared_aside = UINT32_MAX;
		goto afresh;
	}
	if (!made) {
		if (options->known_count != 0 || (options->allowed & V3DC_FOLDS) == 0 || kernel.apart || out->hardware == options->size[0] * options->size[1] * options->size[2])
			goto done;
		/* too many values at once for the registers: with one part after the other there are fewer (MPS's sort of numbers with their places) */
		kernel.apart = true;
afresh:
		if (made && ways != NULL) { /* it may be asked for again: in the place of one that is none of those (the next one is not begun yet: this is still the way that `now` says) */
			struct way *place = NULL;
			for (unsigned k = 0; k < WAYS; k++) {
				const struct way *w = &ways[k];
				const bool is_best = w->by.plain == best_plain && w->by.rounds == best_rounds && w->by.own == best_own && best < INFINITY;
				const bool is_with_rows = both && w->by.plain == with_rows.plain && w->by.rounds == with_rows.rounds && w->by.own == with_rows.own && w->by.streams == with_rows.streams;
				if (!w->there) {
					place = &ways[k];
					break;
				}
				if (place == NULL && !is_best && !is_with_rows && !w->by.plain)
					place = &ways[k];
			}
			if (place != NULL) {
				if (place->there)
					forget_way(place);
				ralloc_free(function.nir); /* (of a way that was there already it is gone) */
				function.nir = NULL;
				now->there = true;
				now->whole_loops = whole_loops;
				now->rounds_in_groups = rounds_in_groups;
				now->function = function;
				now->cs = cs;
				now->ahead = ahead;
				now->held = held;
				now->puts = puts;
				now->lookups = lookups;
				now->far = far;
				now->keeps_buffers = out->keeps_buffers;
				now->second_bytes = second_bytes;
				now->own = own;
				now->spared = spared;
				now->changed = changed;
				now->could_stream = could_stream;
				now->small_places = small_places;
				now->together = together;
				now->known_used = out->known_used;
				*place = *now;
				function = (struct air_function){ 0 };
				cs = (struct compiled){ 0 };
			}
		}
		drop(&cs);
		cs = (struct compiled){ 0 };
		ralloc_free(function.nir);
		function = (struct air_function){ 0 };
		out->error[0] = '\0';
		goto again;
	}
	if (held.full) {
		snprintf(out->error, sizeof(out->error), "too many numbers that are held back");
		goto done;
	}
	cs.held = &held;
	struct v3dc_kernel *whole = realloc(out, sizeof(*out) + program_bytes(&cs));
	if (whole == NULL) {
		snprintf(out->error, sizeof(out->error), "no memory for the program");
		goto done;
	}
	out = whole;
	memset(out + 1, 0, program_bytes(&cs));
	copy_program((uint8_t *)(out + 1), &cs, function.optional, cs.data->spill_size, &out->program);
	const struct v3d_compute_prog_data *c = (const void *)cs.data;
	textures_of(&out->textures, &function, &options->mixing);
	out->buffers = function.buffers;
	out->device_buffers = function.device_buffers;
	out->puts = puts;
	out->far_buffers = far & ~function.optional; /* (likewise) */
	out->keeps_buffers &= ~function.optional;
	out->optional_buffers = function.optional;
	out->images = function.images;
	out->rows = function.rows;
	out->shared_bytes = c->shared_size;
	out->second_bytes = second_bytes;
	out->block_bytes = function.block_bytes;
	out->threadgroup_buffers = function.threadgroup_buffers;
	memcpy(out->size, options->size, sizeof(out->size));
	out->barrier = c->base.has_control_barrier;
	out->supergroups = c->can_use_supergroups && !function.simd_groups && together;
	out->prints = function.prints;
	out->prints_nowhere = function.prints_nowhere;
	out->threads = c->base.threads;
	out->ahead = ahead;
	out->lookups = lookups;
	out->small_places = small_places;
	out->plain = plain;
	out->apart = kernel.apart;
	out->rounds = rounds;
	out->clocks = cs.data->clocks;
	out->offsets = small_places ? function.offsets : 0;
done:
	for (unsigned k = 0; k < WAYS && ways != NULL; k++) {
		if (ways[k].there)
			forget_way(&ways[k]);
	}
	free(ways);
	if (function.nir != NULL)
		ralloc_free(function.nir);
	drop(&cs);
	return out;
}

void
v3dc_stops_with(const volatile bool *stop)
{
	v3d_stop = stop;
}

void
v3dc_breathes_with(void (*breath)(void))
{
	their_breath = breath;
}

void
v3dc_kernel_free(struct v3dc_kernel *kernel)
{
	free(kernel);
}

/* How many threadgroups run as one supergroup: as many as there can be, 16. Where only one supergroup runs at a time (highest_supergroup()), copying
 * words with threadgroups of 16 is seven times slower than with 256, and 2.7 times faster with 16 together (a V3D 7.1.10). Mesa takes
 * the fewest that leave no lane empty, which is one for every multiple of 16.
 *  - A barrier holds the whole supergroup: with barriers it is Mesa's choice where all threadgroups come to the same ones (same_barriers()), and one where not.
 *  - A kernel that looks at its SIMD group must not have threads of two threadgroups in one batch: multiples of 16 never do.
 * V3DGROUPS=<n>, for tools: not more than n. */
static uint32_t
groups_per_supergroup(const struct v3dc_kernel *kernel, struct v3d_device_info *device, uint32_t count, uint32_t size)
{
	/* asked once: a look at the environment for each dispatch would be a fifth of what the CPU does for one */
	static _Atomic uint32_t asked;
	uint32_t most = asked;
	if (most == 0) {
		const char *said = getenv("V3DGROUPS");
		asked = most = said != NULL ? CLAMP((uint32_t)atoi(said), 1, 16) : 16;
	}
	if (kernel->barrier || most == 1)
		return v3d_csd_choose_workgroups_per_supergroup(device, kernel->supergroups, kernel->barrier, kernel->threads, count, size);
	if (size % 16 != 0 && !kernel->supergroups)
		return 1;
	uint32_t best = 1, least = 16;
	for (uint32_t n = MIN2(most, count); n > 0; n--) {
		const uint32_t empty = (16 - n * size % 16) % 16;
		if (empty < least) {
			best = n;
			least = empty;
		}
	}
	return best;
}

/* The highest number that a supergroup gets, and so how many run at once: with 0, which Mesa leaves there, one after the other, with 1 two, with 63
 * as many as have room. Measured on a V3D 7.1.10, groups of 16 without packing: 285, 409 and 887 MB/s, and the results are right in
 * each case, with barriers too. On a 7.1.7, 16 packed together: 2504 MB/s with 0, 5284 with 63, and
 * all right too. An earlier one is untried, so it stays at 0 there. V3DSUPERGROUPS=<n>, for tools: that number. */
static uint32_t
highest_supergroup(uint32_t gpu_patch)
{
	static _Atomic uint32_t asked; /* 1: not named, or the number and 2 */
	uint32_t named = asked;
	if (named == 0) {
		const char *said = getenv("V3DSUPERGROUPS");
		asked = named = said != NULL ? ((uint32_t)atoi(said) & 0x3f) + 2 : 1;
	}
	return named != 1 ? named - 2 : gpu_patch >= 7 ? 63 : 0;
}

uint32_t
v3dc_kernel_dispatch(const struct v3dc_kernel *kernel, uint32_t gpu_patch, const uint32_t groups[3], uint32_t code_address, uint32_t cfg[7])
{
	memset(cfg, 0, 7 * sizeof(uint32_t));
	uint64_t count = 1;
	for (unsigned i = 0; i < 3; i++) {
		if (groups[i] == 0 || groups[i] > 0xffff)
			return 0;
		count *= groups[i];
		cfg[i] = groups[i] << V3D_CSD_CFG012_WG_COUNT_SHIFT;
	}
	const uint32_t size = MAX2(kernel->hardware, 1);
	if (count * size > UINT32_MAX)
		return 0;
	struct v3d_device_info device = air_device;
	device.rev = gpu_patch;
	const uint32_t per_supergroup = groups_per_supergroup(kernel, &device, count, size);
	const uint32_t batches_per_supergroup = DIV_ROUND_UP(per_supergroup * size, 16);
	const uint32_t whole = count / per_supergroup, rest = count - whole * per_supergroup;
	const uint32_t batches = batches_per_supergroup * whole + DIV_ROUND_UP(rest * size, 16);
	cfg[3] = (per_supergroup & 0xf) << V3D_CSD_CFG3_WGS_PER_SG_SHIFT | (batches_per_supergroup - 1) << V3D_CSD_CFG3_BATCHES_PER_SG_M1_SHIFT
		 | (size & 0xff) << V3D_CSD_CFG3_WG_SIZE_SHIFT | highest_supergroup(gpu_patch) << V3D_CSD_CFG3_MAX_SG_ID_SHIFT;
	/* The GPU counts the threadgroups' places in memory with what 16 bits have left beside the number of a thread in its group, and the
	 * program takes no more of it (nir_to_vir.c, wg_in_mem): after that many, places are used again */
	const uint32_t places = size == 1 ? 1u << 16 : 1u << (16 - util_logbase2_ceil(MAX2(size, 64)));
	/* V3D 7.1.6 and later count the batches themselves, the earlier ones less one */
	cfg[4] = gpu_patch < 6 ? batches - 1 : batches;
	cfg[5] = code_address | (kernel->program.single_segment ? V3D_CSD_CFG5_SINGLE_SEG : 0) | (kernel->threads == 4 ? V3D_CSD_CFG5_THREADING : 0);
	return (uint32_t)MIN2(count, places);
}
