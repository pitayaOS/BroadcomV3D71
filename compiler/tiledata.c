// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* tiledata.c: what a fragment function keeps in the tile for itself ([[imageblock_data]]), and functions of tiles ("tile functions") each of whose
 * threads has to do with its own pixel alone.
 *
 * The V3D's tile holds colours, for up to eight render targets of up to 128 bits a pixel, and what no store list names goes nowhere. So the bytes
 * that a function has for each pixel are words of render targets that no attachment has: from the last of the eight on downwards, sixteen bytes in
 * each. What was there before comes from the tile as the colours of an attachment do (Mesa: framebuffer fetch), in the order of what is drawn.
 *
 * A function of a tile runs for all pixels of one between two draws. One that reads and writes only what belongs to its own pixel does the same as a
 * fragment function over the whole picture, and becomes that. All others are refused here: they are a kernel's work. */
#include "air_inside.h"

enum { MOST_OF_A_PIXEL = 64, OF_A_TARGET = 16, TARGETS = 8 };

static bool
begins(const char *name, const char *with)
{
	return strncmp(name, with, strlen(with)) == 0;
}

static bool
whole_number(LLVMValueRef v, uint64_t *number)
{
	if (v == NULL || !LLVMIsAConstantInt(v))
		return false;
	*number = LLVMConstIntGetZExtValue(v);
	return true;
}

/* The members of a structure as !"air.struct_type_info" has them: each is an offset, a size, a count (0: no array), a type and a name; words with a
 * number or a node behind them stand between */
struct member { uint32_t offset, bytes; const char *name; };
static unsigned
members(LLVMValueRef node, struct member *out, unsigned most)
{
	LLVMValueRef list[256];
	const unsigned n = operands(node, list, 256);
	unsigned count = 0;
	for (unsigned k = 0; k < n;) {
		uint64_t offset, bytes, times;
		if (!whole_number(list[k], &offset)) {
			k += 2;
			continue;
		}
		if (k + 4 >= n || !whole_number(list[k + 1], &bytes) || !whole_number(list[k + 2], &times) || count == most)
			return 0;
		out[count++] = (struct member){ (uint32_t)offset, (uint32_t)(bytes * MAX2(times, 1)), string_of(list[k + 4]) };
		k += 5;
	}
	return count;
}

static LLVMValueRef
node_after(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned k = 0; k + 1 < n; k++) {
		if (list[k] != NULL && strcmp(string_of(list[k]), word) == 0)
			return list[k + 1];
	}
	return NULL;
}

/* Where each member of a function's view of the data is. Without a master it is where the structure has it. */
struct view { unsigned count, bytes; uint32_t at[64]; uint64_t has, keeps; /* bytes that the view has, and those that others have */ };
static bool
view_of(struct translator *t, LLVMValueRef *list, unsigned n, struct view *view)
{
	struct member own[64], all[64];
	LLVMValueRef node = node_after(list, n, "air.struct_type_info"), master = node_after(list, n, "air.imageblock_master");
	const unsigned count = node != NULL ? members(node, own, 64) : 0, whole = master != NULL ? members(master, all, 64) : 0;
	const int bytes = after(list, n, "air.imageblock_data_size");
	*view = (struct view){ .count = count, .bytes = (unsigned)MAX2(bytes, 0) };
	for (unsigned k = 0; k < n; k++) {
		/* "..._color" too. Beside the colours, where these data would be here, nobody finds them */
		if (list[k] != NULL && begins(string_of(list[k]), "air.alias_implicit_imageblock")) {
			fail(t, "data in the tile that lie over the pass's colours");
			return false;
		}
	}
	if (bytes <= 0 || count == 0 || (master != NULL && whole == 0)) {
		fail(t, "data of a fragment function's own in the tile that is not described");
		return false;
	}
	if (bytes > MOST_OF_A_PIXEL) {
		fail(t, "%d bytes of data for each pixel of the tile, and there are %u at most", bytes, MOST_OF_A_PIXEL);
		return false;
	}
	for (unsigned k = 0; k < count; k++) {
		unsigned m = 0;
		while (master != NULL && m < whole && strcmp(all[m].name, own[k].name) != 0)
			m++;
		view->at[k] = master == NULL ? own[k].offset : m < whole ? all[m].offset : ~0u;
		if (view->at[k] + (uint64_t)own[k].bytes > view->bytes) {
			fail(t, "a member %s of data in the tile, which its master has not or has elsewhere", own[k].name);
			return false;
		}
		view->has |= BITFIELD64_RANGE(view->at[k], own[k].bytes);
	}
	for (unsigned m = 0; m < whole; m++)
		view->keeps |= BITFIELD64_RANGE(all[m].offset, all[m].bytes);
	view->keeps &= ~view->has;
	return true;
}

/* The render target that holds the data's bytes from 16 * k on, as four words */
static nir_variable *
target_of(struct translator *t, unsigned k)
{
	if (t->tile_targets[k] == NULL)
		t->tile_targets[k] = nir_create_variable_with_location(t->b.shader, nir_var_shader_out, FRAG_RESULT_DATA0 + TARGETS - 1 - k, glsl_uvec4_type());
	return t->tile_targets[k];
}

/* What the tile holds of a target now, at the function's start */
static nir_def *
fetched(struct translator *t, nir_variable *variable)
{
	variable->data.fb_fetch_output = true;
	t->b.shader->info.fs.uses_fbfetch_output = true;
	t->b.shader->info.fs.uses_sample_shading = true;        /* each sample has its own */
	t->b.shader->info.outputs_read |= BITFIELD64_BIT(variable->data.location);
	return nir_load_var(&t->b, variable);
}

/* The data's bytes as memory of the function's own, with what the tile holds of those sixteens that `reads` has a bit for */
static void
open_data(struct translator *t, unsigned bytes, unsigned reads)
{
	nir_builder *b = &t->b;
	const unsigned words = DIV_ROUND_UP(bytes, 16) * 4;
	if (t->tile == NULL) {
		t->tile = nir_local_variable_create(b->impl, glsl_array_type(glsl_uint_type(), words, 4), "tile");
		t->out->tile_bytes = bytes;
		for (unsigned k = 0; k < words; k++)
			nir_store_deref(b, nir_build_deref_array_imm(b, nir_build_deref_var(b, t->tile), k), nir_imm_int(b, 0), 1);
	} else if (t->out->tile_bytes != bytes) {
		fail(t, "%u and %u bytes of data for each pixel of the tile, in one function", t->out->tile_bytes, bytes);
		return;
	}
	for (unsigned k = 0; k < words / 4; k++) {
		if ((reads & ~t->tile_reads & 1u << k) == 0)
			continue;
		nir_def *held = fetched(t, target_of(t, k));
		for (unsigned c = 0; c < 4; c++)
			nir_store_deref(b, nir_build_deref_array_imm(b, nir_build_deref_var(b, t->tile), 4 * k + c), nir_channel(b, held, c), 1);
	}
	t->tile_reads |= reads;
}

static unsigned
sixteens(uint64_t bytes)
{
	unsigned bits = 0;
	for (unsigned k = 0; k < MOST_OF_A_PIXEL / OF_A_TARGET; k++)
		bits |= (bytes >> 16 * k & 0xffff) != 0 ? 1u << k : 0;
	return bits;
}

static void
close_data(struct translator *t, unsigned writes)
{
	nir_builder *b = &t->b;
	for (unsigned k = 0; k < DIV_ROUND_UP(t->out->tile_bytes, 16); k++) {
		nir_def *v[4];
		if ((writes & 1u << k) == 0)
			continue;
		for (unsigned c = 0; c < 4; c++)
			v[c] = nir_load_deref(b, nir_build_deref_array_imm(b, nir_build_deref_var(b, t->tile), 4 * k + c));
		nir_store_var(b, target_of(t, k), nir_vec(b, v, 4), 0xf);
		t->out->tile_written |= 1u << (TARGETS - 1 - k);
	}
}

static struct value
data_at(struct translator *t)
{
	return (struct value){ .kind = POINTER, .variable = t->tile, .def = nir_imm_int(&t->b, 0) };
}

/* A fragment function's [[imageblock_data]], as an argument */
void
tile_data(struct translator *t, LLVMValueRef parameter, LLVMValueRef *list, unsigned n)
{
	LLVMTypeRef type = LLVMTypeOf(parameter);
	struct view view;
	if (has(list, n, "air.arg_unused")) {
		set(t, parameter, constant(t, LLVMGetUndef(type)));
		return;
	}
	if (!view_of(t, list, n, &view))
		return;
	if (LLVMGetTypeKind(type) != LLVMStructTypeKind || LLVMCountStructElementTypes(type) != view.count) {
		fail(t, "data of a fragment function's own in the tile of a type that is not written");
		return;
	}
	open_data(t, view.bytes, sixteens(view.has));
	const struct value from = data_at(t);
	struct value *value = rzalloc(t->b.shader, struct value);
	value->kind = AGGREGATE;
	value->count = view.count;
	value->fields = rzalloc_array(t->b.shader, struct value *, view.count);
	for (unsigned k = 0; k < view.count && !t->failed; k++)
		value->fields[k] = load_parts(t, LLVMStructGetTypeAtIndex(type, k), &from, view.at[k]);
	if (!t->failed)
		set(t, parameter, value);
}

/* and as a result, of which only the number is noted until the function returns: what others have in the same sixteen bytes is kept */
void
tile_result(struct translator *t, LLVMValueRef node, LLVMTypeRef type)
{
	LLVMValueRef list[64];
	const unsigned n = operands(node, list, 64);
	struct view view;
	if (!view_of(t, list, n, &view))
		return;
	if (LLVMGetTypeKind(type) != LLVMStructTypeKind || LLVMCountStructElementTypes(type) != view.count || t->tile_node != NULL || t->results == AIR_RESULTS) {
		fail(t, "data of a fragment function's own in the tile of a type that is not written");
		return;
	}
	open_data(t, view.bytes, sixteens(view.keeps) & sixteens(view.has));
	t->tile_node = node;
	t->tile_type = type;
	t->tile_result = (int)t->results;
	t->result[t->results++] = NULL;
}

void
tile_leave(struct translator *t, struct value *given)
{
	LLVMValueRef list[64];
	const unsigned n = operands(t->tile_node, list, 64);
	struct view view;
	if (!view_of(t, list, n, &view))
		return;
	if (given == NULL || given->kind != AGGREGATE || given->count != view.count) {
		fail(t, "data for the tile that is not the structure that the function says");
		return;
	}
	const struct value to = data_at(t);
	for (unsigned k = 0; k < view.count && !t->failed; k++)
		store_parts(t, LLVMStructGetTypeAtIndex(t->tile_type, k), &to, view.at[k], given->fields[k]);
	close_data(t, sixteens(view.has));
}

/* ---- functions of tiles */

/* What the pass says of its tiles, for one program does for all sizes: v3dc_tile_word. (Their sides are powers of two.) */
static nir_def *
tile_says(struct translator *t, unsigned word)
{
	return of_the_draw(&t->b, AIR_TILE_WORD + word);
}

/* The pixel of this thread, or of this fragment, in the picture: whole numbers */
static void
pixel_of(struct translator *t, nir_def *at[2])
{
	nir_builder *b = &t->b;
	if (t->pixel == NULL)
		t->pixel = nir_create_variable_with_location(b->shader, nir_var_shader_in, VARYING_SLOT_POS, glsl_vec4_type());
	nir_def *place = nir_f2u32(b, nir_trim_vector(b, nir_load_var(b, t->pixel), 2));
	at[0] = nir_channel(b, place, 0);
	at[1] = nir_channel(b, place, 1);
}

/* The number of its tile, row after row */
static nir_def *
tile_number(struct translator *t)
{
	nir_builder *b = &t->b;
	nir_def *at[2];
	pixel_of(t, at);
	return nir_iadd(b, nir_imul(b, nir_ushr(b, at[1], tile_says(t, V3DC_TILE_HIGH)), tile_says(t, V3DC_TILES_ACROSS)), nir_ushr(b, at[0], tile_says(t, V3DC_TILE_WIDE)));
}

/* A place that a function of a tile asks for, as a kernel does: its threads are the tile's pixels, and the tiles lie one beside the other from the
 * picture's upper left corner on. (The grid is of whole tiles, though no thread runs beyond the picture's edges: so an M4 counts it.) NULL: something else */
nir_def *
tile_place(struct translator *t, const char *kind)
{
	nir_builder *b = &t->b;
	nir_def *none = nir_imm_int(b, 0), *one = nir_imm_int(b, 1), *at[2];
	if (strcmp(kind, "air.threads_per_threadgroup") == 0 || strcmp(kind, "air.dispatch_threads_per_threadgroup") == 0)
		return nir_vec3(b, nir_ishl(b, one, tile_says(t, V3DC_TILE_WIDE)), nir_ishl(b, one, tile_says(t, V3DC_TILE_HIGH)), one);
	if (strcmp(kind, "air.threadgroups_per_grid") == 0)
		return nir_vec3(b, tile_says(t, V3DC_TILES_ACROSS), tile_says(t, V3DC_TILES_DOWN), one);
	if (strcmp(kind, "air.threads_per_grid") == 0)
		return nir_vec3(b, nir_ishl(b, tile_says(t, V3DC_TILES_ACROSS), tile_says(t, V3DC_TILE_WIDE)),
				nir_ishl(b, tile_says(t, V3DC_TILES_DOWN), tile_says(t, V3DC_TILE_HIGH)), one);
	if (strcmp(kind, "air.render_target_array_index") == 0)
		return of_the_draw(b, AIR_LAYER_WORD);
	const bool in_grid = strcmp(kind, "air.thread_position_in_grid") == 0, in_tile = strcmp(kind, "air.thread_position_in_threadgroup") == 0;
	const bool tile = strcmp(kind, "air.threadgroup_position_in_grid") == 0, index = strcmp(kind, "air.thread_index_in_threadgroup") == 0;
	if (!in_grid && !in_tile && !tile && !index)
		return NULL;
	pixel_of(t, at);
	if (in_grid)
		return nir_vec3(b, at[0], at[1], none);
	if (tile)
		return nir_vec3(b, nir_ushr(b, at[0], tile_says(t, V3DC_TILE_WIDE)), nir_ushr(b, at[1], tile_says(t, V3DC_TILE_HIGH)), none);
	nir_def *x = nir_iand(b, at[0], tile_says(t, V3DC_TILE_LAST_X)), *y = nir_iand(b, at[1], tile_says(t, V3DC_TILE_LAST_Y));
	return index ? nir_iadd(b, nir_ishl(b, y, tile_says(t, V3DC_TILE_WIDE)), x) : nir_vec3(b, x, y, none);
}

/* What a fragment function asks of the tiles: [[pixel_position_in_tile]], [[pixels_per_tile]], [[tile_index]]. false: something else */
bool
tile_argument(struct translator *t, LLVMValueRef parameter, const char *kind)
{
	nir_builder *b = &t->b;
	const bool in_tile = strcmp(kind, "air.pixel_position_in_tile") == 0, size = strcmp(kind, "air.pixels_per_tile") == 0, index = strcmp(kind, "air.tile_index") == 0;
	LLVMTypeRef type = LLVMTypeOf(parameter);
	if (b->shader->info.stage != MESA_SHADER_FRAGMENT || (!in_tile && !size && !index))
		return false;
	nir_def *v = index ? tile_number(t) : nir_trim_vector(b, tile_place(t, in_tile ? "air.thread_position_in_threadgroup" : "air.threads_per_threadgroup"), 2);
	if (bits_of(type) != 32 || is_float(type) || components_of(type) != v->num_components)
		fail(t, "an argument %s of a type that is not written", kind);
	else
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, v, narrow_of(type) == 8 ? 0xff : 0xffff) : v));
	return true;
}

/* The address of the threadgroup memory that the pass has at an index, for this pixel's tile: in ordinary memory, a piece for each tile, and those of a
 * layer after those of the one before. What fragments and functions of tiles do there among themselves has no order, as in Metal. */
nir_def *
tile_memory(struct translator *t, unsigned at)
{
	nir_builder *b = &t->b;
	nir_def *layer = nir_imul(b, of_the_draw(b, AIR_LAYER_WORD), nir_imul(b, tile_says(t, V3DC_TILES_ACROSS), tile_says(t, V3DC_TILES_DOWN)));
	nir_def *pieces = nir_imul(b, nir_iadd(b, layer, tile_number(t)), tile_says(t, V3DC_TILE_BYTES));
	return nir_iadd(b, of_the_draw(b, AIR_THREADGROUP_WORD + at), pieces);
}

/* Whether part `part` of a value is the thread's own place in the tile, along x (0) or y (1) */
static bool
is_own(struct translator *t, LLVMValueRef v, unsigned part, unsigned along, unsigned depth)
{
	if (depth > 8)
		return false;
	if (LLVMIsAArgument(v))
		return v == t->own_place && part == along;
	if (!LLVMIsAInstruction(v))
		return false;
	uint64_t k;
	switch (LLVMGetInstructionOpcode(v)) {
	case LLVMTrunc: case LLVMZExt: case LLVMSExt:
		return is_own(t, LLVMGetOperand(v, 0), part, along, depth + 1);
	case LLVMCall: {
		const char *name = name_of(LLVMGetCalledValue(v)); /* "air.convert.u.v2i16.u.v2i32": ushort2(at) */
		return begins(name, "air.convert.") && name[12] != 'f' && strstr(name, ".f.") == NULL && is_own(t, LLVMGetOperand(v, 0), part, along, depth + 1);
	}
	case LLVMExtractElement:
		return whole_number(LLVMGetOperand(v, 1), &k) && is_own(t, LLVMGetOperand(v, 0), (unsigned)k, along, depth + 1);
	case LLVMInsertElement:
		if (!whole_number(LLVMGetOperand(v, 2), &k))
			return false;
		return k == part ? is_own(t, LLVMGetOperand(v, 1), 0, along, depth + 1) : is_own(t, LLVMGetOperand(v, 0), part, along, depth + 1);
	case LLVMShuffleVector: {
		const int from = LLVMGetMaskValue(v, part);
		const unsigned size = LLVMGetVectorSize(LLVMTypeOf(LLVMGetOperand(v, 0)));
		return from >= 0 && is_own(t, LLVMGetOperand(v, (unsigned)from < size ? 0 : 1), (unsigned)from % size, along, depth + 1);
	}
	default:
		return false;
	}
}

/* An operand that names a pixel of the tile */
static bool
own_pixel(struct translator *t, LLVMValueRef at)
{
	if (LLVMGetTypeKind(LLVMTypeOf(at)) == LLVMVectorTypeKind && is_own(t, at, 0, 0, 0) && is_own(t, at, 1, 1, 0))
		return true;
	fail(t, "a function of a tile that reads or writes other pixels than its own thread's");
	return false;
}

/* Everything that a module calls or stores in the tile, before the function is translated */
static void
look_through(struct translator *t, unsigned *reads, unsigned *writes, bool *data)
{
	for (LLVMValueRef f = LLVMGetFirstFunction(t->module); f != NULL; f = LLVMGetNextFunction(f)) {
		for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(f); block != NULL; block = LLVMGetNextBasicBlock(block)) {
			for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL; i = LLVMGetNextInstruction(i)) {
				*data |= LLVMGetInstructionOpcode(i) == LLVMStore && LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(i, 1))) == 4;
				if (LLVMGetInstructionOpcode(i) != LLVMCall)
					continue;
				const char *name = name_of(LLVMGetCalledValue(i));
				const bool loads = begins(name, "air.load.implicit_imageblock."), stores = begins(name, "air.store.implicit_imageblock.");
				uint64_t k = 0;
				if ((loads || stores) && whole_number(LLVMGetOperand(i, loads ? 0 : 1), &k) && k < TARGETS)
					*(loads ? reads : writes) |= 1u << k;
			}
		}
	}
}

/* A function of a tile has the pass's colours (an implicit layout), or data that fragment functions left there (an explicit one), or both */
bool
tile_block(struct translator *t, LLVMValueRef parameter, LLVMValueRef *list, unsigned n)
{
	const int bytes = after(list, n, "air.imageblock_data_size");
	for (unsigned k = 0; k < n; k++) {
		if (list[k] != NULL && begins(string_of(list[k]), "air.alias_implicit_imageblock"))
			fail(t, "a function of a tile whose own data lies over the pass's colours");
	}
	if (has(list, n, "explicit") && (t->allowed & V3DC_TILE_DATA) == 0)
		fail(t, "a function of a tile that has to do with fragment functions' own data in the tile (an image block)");
	else if (has(list, n, "explicit") && (bytes <= 0 || bytes > MOST_OF_A_PIXEL))
		fail(t, "%d bytes of data for each pixel of the tile, and there are %u at most", bytes, MOST_OF_A_PIXEL);
	if (t->failed)
		return true;
	if (has(list, n, "explicit"))
		open_data(t, (unsigned)bytes, (1u << DIV_ROUND_UP(bytes, 16)) - 1);
	set(t, parameter, constant(t, LLVMGetUndef(LLVMTypeOf(parameter)))); /* (its calls do not name it) */
	return true;
}

/* A colour as a function of a tile sees it: a variable from the start on, for what is written is read again */
static nir_variable *
colour_of(struct translator *t, unsigned target, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	const struct glsl_type *as = glsl_vector_type(is_float(type) ? GLSL_TYPE_FLOAT : GLSL_TYPE_UINT, 4);
	if (t->colours[target] == NULL) {
		unsigned reads = 0, writes = 0;
		bool data = false;
		look_through(t, &reads, &writes, &data);
		t->targets[target] = nir_create_variable_with_location(b->shader, nir_var_shader_out, FRAG_RESULT_DATA0 + target, as);
		t->colours[target] = nir_local_variable_create(b->impl, as, "colour");
		const nir_cursor here = b->cursor;
		b->cursor = nir_before_impl(b->impl);
		nir_store_var(b, t->colours[target], fetched(t, t->targets[target]), 0xf); /* (one that is only written may be written on one way alone) */
		b->cursor = here;
		if ((writes & 1u << target) != 0) {
			t->out->render_targets |= 1u << target;
			t->out->half_targets |= is_half(type) ? 1u << target : 0;
		}
	}
	return t->colours[target]->type == as ? t->colours[target] : NULL;
}

/* The calls of a function of a tile. false: another call */
bool
tile_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	uint64_t which = 0, target = 0;
	if (strcmp(name, "air.wg.barrier") == 0) {
		/* nobody else has to do with this pixel; of other memory the threads of a fragment program know nothing of each other */
		if (!whole_number(LLVMGetOperand(i, 0), &which) || (which & ~8ull) != 0)
			fail(t, "a function of a tile whose threads wait for each other");
		return true;
	}
	if (strcmp(name, "air.get_imageblock_width") == 0 || strcmp(name, "air.get_imageblock_height") == 0) {
		set(t, i, plain(t, nir_ishl(b, nir_imm_int(b, 1), tile_says(t, strstr(name, "width") != NULL ? V3DC_TILE_WIDE : V3DC_TILE_HIGH))));
		return true;
	}
	if (strcmp(name, "air.get_imageblock_samples") == 0 || strcmp(name, "air.get_imageblock_num_colors") == 0 || strcmp(name, "air.get_color_coverage_mask") == 0) {
		/* (of a pass of one sample a pixel: all three are 1) */
		set(t, i, plain(t, nir_imm_int(b, 1)));
		return true;
	}
	if (strcmp(name, "air.imageblock_data") == 0 && n == 3 && t->tile != NULL) {
		if (!own_pixel(t, LLVMGetOperand(i, 0)))
			return true;
		struct value *value = rzalloc(b->shader, struct value);
		*value = data_at(t);
		set(t, i, value);
		return true;
	}
	const bool loads = begins(name, "air.load.implicit_imageblock."), stores = begins(name, "air.store.implicit_imageblock.");
	if (!loads && !stores) {
		if (strstr(name, "imageblock") == NULL)
			return false;
		fail(t, "a call of %s in a function of a tile", name);
		return true;
	}
	LLVMTypeRef type = LLVMTypeOf(loads ? i : LLVMGetOperand(i, 0));
	const unsigned parts = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetVectorSize(type) : 1;
	if (strstr(name, "mask") != NULL || bits_of(type) != 32 || parts > 4 || !whole_number(LLVMGetOperand(i, loads ? 0 : 1), &target) || target >= TARGETS
	    || (stores && narrow_of(type) != 0)) {
		fail(t, "a call of %s in a function of a tile", name);
		return true;
	}
	if (!own_pixel(t, LLVMGetOperand(i, loads ? 1 : 2)))
		return true;
	nir_variable *colour = colour_of(t, (unsigned)target, type);
	if (colour == NULL) {
		fail(t, "colour attachment %u, read as another type than it is written", (unsigned)target);
	} else if (loads) {
		set(t, i, plain(t, cut(t, nir_trim_vector(b, nir_load_var(b, colour), parts), narrow_of(type))));
	} else {
		const struct value *value = get(t, LLVMGetOperand(i, 0));
		if (value->kind != PLAIN)
			fail(t, "a colour that is no vector");
		else
			nir_store_var(b, colour, nir_pad_vector_imm_int(b, value->def, 0, 4), 0xf);
	}
	return true;
}

/* Where a function of a tile returns: what it changed goes to the tile */
void
tile_ends(struct translator *t)
{
	unsigned reads = 0, writes = 0;
	bool data = false;
	look_through(t, &reads, &writes, &data);
	if (t->tile != NULL && data)
		close_data(t, 0xf);
	for (unsigned k = 0; k < TARGETS; k++) {
		if (t->colours[k] != NULL && (writes & 1u << k) != 0)
			nir_store_var(&t->b, t->targets[k], nir_load_var(&t->b, t->colours[k]), 0xf);
	}
}
