// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* imageblocks.c: image blocks in compute functions (imageblock<T>, with a layout that the function gives itself).
 *
 * An image block is memory of the threadgroup's with a width and a height in pixels, which the encoder sets (setImageblockWidth:height:), and with
 * the function's own structure for each pixel: here it is so many bytes of threadgroup memory, row after row, between the threadgroup buffers and
 * the function's own variables. What the function gets for a pixel is a pointer into it. The one thing that ordinary memory has not is a "slice":
 * one member of the structure, of all pixels or of a region from the first one on, written to a texture by one thread with one call. That thread
 * goes over the pixels here.
 *
 * Apple's GPUs have the same memory in the tile of a render pass. A kernel that takes the pass's colours from there (an "implicit" layout, or an
 * explicit one that lies over it) is refused: the V3D's tile is open to fragment programs alone. What those do with it is in tiledata.c. */
#include "air_inside.h"
#include "compiler/nir/nir_format_convert.h"
#include "util/format/u_format.h"

/* What an Apple GPU has for a threadgroup's memory with the image block, and what this device says of itself (maxThreadgroupMemoryLength). */
enum { MOST_SHARED = 32 << 10 };

static bool
begins(const char *name, const char *with)
{
	return strncmp(name, with, strlen(with)) == 0;
}

/* An operand that is a number or a vector */
static nir_def *
number(struct translator *t, LLVMValueRef v)
{
	struct value *value = get(t, v);
	if (value->kind != PLAIN)
		fail(t, "a structure or a pointer where a number has to be");
	return value->def;
}

/* The structure of a pixel, which the metadata gives the bytes of, and room for all pixels */
bool
block_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n)
{
	if (!begins(kind, "air.imageblock"))
		return false;
	const struct air_kernel *kernel = t->kernel;
	if (is_of_tile(t))
		return tile_block(t, parameter, list, n);
	if (kernel == NULL && parameter != NULL && (t->allowed & V3DC_TILE_DATA) != 0 && strcmp(kind, "air.imageblock_data") == 0) {
		tile_data(t, parameter, list, n);
		return true;
	}
	bool given = false, over = false, unused = false;
	unsigned bytes = 0, length = 0;
	for (unsigned k = 2; k < n; k++) {
		const char *word = list[k] != NULL ? LLVMGetMDString(list[k], &length) : NULL;
		given |= word != NULL && strcmp(word, "explicit") == 0;
		unused |= word != NULL && strcmp(word, "air.arg_unused") == 0;
		over |= word != NULL && begins(word, "air.alias_implicit_imageblock");
		if (word != NULL && strcmp(word, "air.imageblock_data_size") == 0 && k + 1 < n && list[k + 1] != NULL && LLVMIsAConstantInt(list[k + 1]))
			bytes = (unsigned)LLVMConstIntGetZExtValue(list[k + 1]);
	}
	if (kernel == NULL && unused)
		return false;           /* what is there is nobody's concern */
	if (kernel == NULL)
		fail(t, "a fragment function with data of its own in the tile (an image block), which holds colours alone on this GPU");
	else if (!given || over)
		fail(t, "an image block that is the colours of a render pass, as a tile function has it: the GPU's tile is open to fragment functions alone");
	else if (bytes == 0 || bytes > MOST_SHARED || t->out->block_bytes != 0)
		fail(t, "an image block of a kind that is not written: %u bytes for a pixel", bytes);
	if (t->failed)
		return true;            /* (whether it has a size block_call() looks at: Metal's compiler does not say that a kernel never comes to it) */
	t->block_at = t->shared_end;    /* (a multiple of 16, as the threadgroup buffers end) */
	t->out->block_bytes = bytes;
	const uint64_t all = (uint64_t)bytes * kernel->block[0] * kernel->block[1];
	t->shared_end += (uint32_t)MIN2((all + 15) / 16 * 16, 1u << 30);
	set(t, parameter, constant(t, LLVMGetUndef(LLVMTypeOf(parameter)))); /* (its calls do not name it) */
	return true;
}

/* Once all that the function has in threadgroup memory is counted. Threadgroup memory without an image block has no such limit here, where it is
 * memory like any other; with one a program chooses the block's size by it. */
void
block_fits(struct translator *t)
{
	/* (an encoder keeps the lengths that were set for the kernels before, at places where this one has no buffer) */
	uint32_t own = t->shared_end;
	for (unsigned k = 0; k < 31; k++)
		own -= (t->out->threadgroup_buffers & 1u << k) == 0 ? (t->kernel->threadgroup_lengths[k] + 15) / 16 * 16 : 0;
	if (t->out->block_bytes != 0 && own > MOST_SHARED)
		fail(t, "an image block of %u x %u pixels with %u bytes for each: with the other threadgroup memory it is %u bytes, and there are %u", t->kernel->block[0],
		     t->kernel->block[1], t->out->block_bytes, own, MOST_SHARED);
}

/* A part of a pixel's place: a constant where it is one, for what looks at where a pointer goes before NIR has folded anything */
static nir_def *
part_of(nir_builder *b, nir_def *at, unsigned k)
{
	const nir_scalar part = nir_scalar_resolved(at, k);
	return nir_scalar_is_const(part) ? nir_imm_int(b, (int)nir_scalar_as_uint(part)) : nir_channel(b, at, k);
}

/* The calls on an image block but for the writing of a slice. false: another call. */
bool
block_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	if (is_of_tile(t))
		return tile_call(t, i, name, n);
	if (t->out->block_bytes == 0)
		return false;
	const bool width = strcmp(name, "air.get_imageblock_width") == 0, height = strcmp(name, "air.get_imageblock_height") == 0;
	/* (a slice begins with a pixel, which comes from here) */
	if ((width || height || strcmp(name, "air.imageblock_data") == 0) && (t->kernel->block[0] == 0 || t->kernel->block[1] == 0)) {
		fail(t, "an image block without a size, which the encoder has to set");
		return true;
	}
	if (width || height) {
		set(t, i, plain(t, nir_imm_int(b, t->kernel->block[width ? 0 : 1])));
		return true;
	}
	if (strcmp(name, "air.imageblock_data") == 0 && n == 3) {
		LLVMValueRef rate = LLVMGetOperand(i, 1);
		if (!LLVMIsAConstantInt(rate) || LLVMConstIntGetZExtValue(rate) != 0) {
			fail(t, "an image block's data for each sample or colour of a pixel, which a compute function has not");
			return true;
		}
		nir_def *at = number(t, LLVMGetOperand(i, 0));
		if (t->failed)
			return true;
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = POINTER;
		value->space = SHARED_SPACE;
		nir_def *pixel = nir_iadd(b, nir_imul_imm(b, part_of(b, at, 1), t->kernel->block[0]), part_of(b, at, 0));
		value->def = nir_iadd_imm(b, nir_imul_imm(b, pixel, t->out->block_bytes), t->block_at);
		set(t, i, value);
		return true;
	}
	if (begins(name, "air.store.imageblock.mask.") || begins(name, "air.get_imageblock_")) {
		fail(t, "a call of %s: an image block's samples and colours, which a compute function has not", name);
		return true;
	}
	return false;
}

/* What a pixel of a slice is made of, by the last word of the call's name: a number or a vector ("v4f16"), or a pixel in the form that a texture's
 * format has, from memory ("rgba8unorm") */
static const struct { const char *name; enum pipe_format format; } packed[] = {
	{ "r8unorm", PIPE_FORMAT_R8_UNORM }, { "r8snorm", PIPE_FORMAT_R8_SNORM }, { "r16unorm", PIPE_FORMAT_R16_UNORM }, { "r16snorm", PIPE_FORMAT_R16_SNORM },
	{ "rg8unorm", PIPE_FORMAT_R8G8_UNORM }, { "rg8snorm", PIPE_FORMAT_R8G8_SNORM }, { "rg16unorm", PIPE_FORMAT_R16G16_UNORM },
	{ "rg16snorm", PIPE_FORMAT_R16G16_SNORM }, { "rgba8unorm", PIPE_FORMAT_R8G8B8A8_UNORM }, { "srgba8unorm", PIPE_FORMAT_R8G8B8A8_SRGB },
	{ "rgba8snorm", PIPE_FORMAT_R8G8B8A8_SNORM }, { "rgba16unorm", PIPE_FORMAT_R16G16B16A16_UNORM }, { "rgba16snorm", PIPE_FORMAT_R16G16B16A16_SNORM },
	{ "rgb10a2", PIPE_FORMAT_R10G10B10A2_UNORM }, { "rg11b10f", PIPE_FORMAT_R11G11B10_FLOAT }, { "rgb9e5", PIPE_FORMAT_R9G9B9E5_FLOAT },
};

static enum pipe_format
packed_as(const char *word)
{
	for (unsigned k = 0; k < ARRAY_SIZE(packed); k++) {
		if (strcmp(word, packed[k].name) == 0)
			return packed[k].format;
	}
	return PIPE_FORMAT_NONE;
}

/* The type of a slice's pixels as the texture gets them; four floats of what is packed. NULL: none that is known */
LLVMTypeRef
slice_type(struct translator *t, const char *name)
{
	LLVMContextRef context = LLVMGetModuleContext(t->module);
	const char *word = strrchr(name, '.') + 1;
	if (packed_as(word) != PIPE_FORMAT_NONE)
		return LLVMVectorType(LLVMFloatTypeInContext(context), 4);
	unsigned count = 1;
	if (word[0] == 'v') {
		count = (unsigned)(word[1] - '0');
		word += 2;
	}
	LLVMTypeRef one = strcmp(word, "f16") == 0 ? LLVMHalfTypeInContext(context) : strcmp(word, "f32") == 0 ? LLVMFloatTypeInContext(context)
		: strcmp(word, "i16") == 0 ? LLVMInt16TypeInContext(context) : strcmp(word, "i32") == 0 ? LLVMInt32TypeInContext(context) : NULL;
	return one == NULL || count < 1 || count > 4 ? NULL : count == 1 ? one : LLVMVectorType(one, count);
}

/* A slice's pixel at a place in the threadgroup's memory, as four numbers of slice_type(). (t->aligned says what the place is a multiple of.) */
static nir_def *
pixel_of(struct translator *t, nir_def *at, const char *name, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	LLVMContextRef context = LLVMGetModuleContext(t->module);
	struct value from = { .kind = POINTER, .space = SHARED_SPACE, .def = at };
	const enum pipe_format format = packed_as(strrchr(name, '.') + 1);
	if (format != PIPE_FORMAT_NONE) {
		const unsigned bytes = util_format_get_blocksize(format);
		LLVMTypeRef as = LLVMIntTypeInContext(context, 8 * MIN2(bytes, 4));
		nir_def *words = load(t, &from, bytes == 8 ? LLVMVectorType(as, 2) : as);
		return t->failed ? NULL : nir_format_unpack_rgba(b, words, format);
	}
	nir_def *pixel = load(t, &from, type);
	return t->failed ? NULL : nir_pad_vector_imm_int(b, pixel, 0, 4);
}

/* air.write_imageblock_slice_to_texture_2d[.i16].<type>(texture, a pixel's member, i1 whether there is a size, where from, the size, where to, [layer,]
 * level, i1 whether the layout is implicit, i32): `texture` is that of the level already, see at_level(). The slice begins with the block's first pixel,
 * whichever pixel the member is of. */
void
slice_write(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	struct value *texture = get(t, LLVMGetOperand(i, 0)), *member = get(t, LLVMGetOperand(i, 1));
	LLVMTypeRef type = slice_type(t, name);
	if (t->failed)
		return;
	if (texture->kind != TEXTURE || !texture->image || member->kind != POINTER || member->space != SHARED_SPACE || member->variable != NULL || type == NULL || n < 9
	    || t->out->block_bytes == 0 || !LLVMIsAConstantInt(LLVMGetOperand(i, 2)) || !LLVMIsNull(LLVMGetOperand(i, 3)) || !LLVMIsNull(LLVMGetOperand(i, n - 2))) {
		fail(t, "a call of %s with other arguments than are written", name);
		return;
	}
	const bool sized = LLVMConstIntGetZExtValue(LLVMGetOperand(i, 2)) != 0;
	unsigned at = 5;
	nir_def *size = sized ? number(t, LLVMGetOperand(i, 4)) : NULL, *to = number(t, LLVMGetOperand(i, at++));
	nir_def *layer = t->failed ? NULL : layer_named(t, i, texture->shape, &at);
	if (t->failed)
		return;
	const unsigned block[2] = { t->kernel->block[0], to->num_components == 1 ? 1 : t->kernel->block[1] }; /* (one row of a texture of one dimension) */
	nir_def *width = nir_imm_int(b, (int)block[0]), *height = nir_imm_int(b, (int)block[1]);
	const bool flat = to->num_components == 1;
	if (sized) {
		/* A side of 0 is the block's whole side (seen on an M4; the documentation does not say it). Into a texture of one dimension that writes nothing. */
		nir_def *across = nir_channel(b, size, 0), *down = nir_channel(b, size, 1);
		nir_def *most[2] = { nir_umin(b, across, width), nir_umin(b, down, height) };
		width = flat ? most[0] : nir_bcsel(b, nir_ieq_imm(b, across, 0), width, most[0]);
		height = flat ? most[1] : nir_bcsel(b, nir_ieq_imm(b, down, 0), height, most[1]);
	}
	const uint32_t bytes = t->out->block_bytes, row = bytes * t->kernel->block[0];
	/* What Metal packs into a pixel ("rgba8unorm<half4>") may start at any byte */
	uint64_t known = 0;
	const unsigned before = t->aligned;
	nir_def *first = NULL;
	if (known_number(member->def, &known)) {
		known = (known - t->block_at) % bytes + t->block_at;
		first = nir_imm_int(b, (int)known);
		t->aligned = 1u << (ffs((int)(known | bytes | 16)) - 1);
	} else {
		first = nir_iadd_imm(b, nir_umod_imm(b, nir_iadd_imm(b, member->def, -(int64_t)t->block_at), bytes), t->block_at);
		t->aligned = packed_as(strrchr(name, '.') + 1) != PIPE_FORMAT_NONE ? 1 : 0;
	}
	/* Four pixels at a time where the rows have so many: the memory unit works on them one behind the other, where each alone would be waited for */
	const unsigned together = !sized && block[0] % 4 == 0 ? 4 : 1;
	write_begins(t);
	nir_variable *across = nir_local_variable_create(b->impl, glsl_uint_type(), "across"), *down = nir_local_variable_create(b->impl, glsl_uint_type(), "down");
	nir_store_var(b, across, nir_imm_int(b, 0), 1);
	nir_store_var(b, down, nir_imm_int(b, 0), 1);
	nir_block *head = new_block(t), *rows = new_block(t), *pixels = new_block(t), *after = new_block(t);
	if (sized && flat) {
		nir_goto_if(b, head, nir_iand(b, nir_ine_imm(b, width, 0), nir_ine_imm(b, height, 0)), after);
	} else {
		nir_goto(b, head);
	}
	b->cursor = nir_after_block(head);
	nir_goto_if(b, pixels, nir_ult(b, nir_load_var(b, down), height), after);
	b->cursor = nir_after_block(pixels);
	nir_def *x = nir_load_var(b, across), *y = nir_load_var(b, down);
	nir_def *from = nir_iadd(b, nir_iadd(b, first, nir_imul_imm(b, x, bytes)), nir_imul_imm(b, y, row)), *pixel[4];
	for (unsigned k = 0; k < together && !t->failed; k++)
		pixel[k] = pixel_of(t, nir_iadd_imm(b, from, k * bytes), name, type);
	t->aligned = before;
	for (unsigned k = 0; k < together && !t->failed; k++) {
		nir_def *where = nir_vector_insert_imm(b, to, nir_iadd(b, nir_channel(b, to, 0), nir_iadd_imm(b, x, k)), 0);
		if (to->num_components > 1)
			where = nir_vector_insert_imm(b, where, nir_iadd(b, nir_channel(b, to, 1), y), 1);
		image_put(t, texture, where, layer, pixel[k], type);
	}
	nir_def *next = nir_iadd_imm(b, x, together);
	nir_store_var(b, across, next, 1);
	nir_goto_if(b, head, nir_ult(b, next, width), rows);
	b->cursor = nir_after_block(rows);
	nir_store_var(b, across, nir_imm_int(b, 0), 1);
	nir_store_var(b, down, nir_iadd_imm(b, y, 1), 1);
	nir_goto(b, head);
	b->cursor = nir_after_block(after);
	write_ends(t);
}
