// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* air.c: see air.h. What is not written says what it is in the function's error, and nothing is guessed.
 *
 * Kept simple on purpose: 16-bit floats are 32-bit floats here, as this GPU has no others, and integers narrower than 32 bits
 * are kept in 32 with their upper bits as the operations leave them, which holds for what Core Animation's functions do. */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <llvm-c/BitReader.h>
#include <llvm-c/Core.h>
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_builtin_builder.h"
#include "compiler/nir/nir_format_convert.h"
#include "util/format/u_format.h"
#include "util/hash_table.h"
#include "util/half_float.h"
#include "util/ralloc.h"
#include "util/set.h"
#include "air_inside.h"
#include "own_memory.h"
#include "own_words.h"
#include "rows.h"
#include "trips.h"
#include "counters.h"
#include "links.h"

static const char *const shape_names[SHAPES] = { "1d", "1d_array", "2d", "2d_array", "3d", "cube", "cube_array", "2d_ms", "2d_ms_array", "buffer_1d" };

/* Whether a texture of the shape has several samples for a pixel, which are read one by one */
bool
is_multisampled(unsigned shape)
{
	return shape == SHAPE_2D_MS || shape == SHAPE_2D_MS_ARRAY;
}

/* What Mesa calls a format that a kernel writes, from Metal's number for it. BGRA is written as RGBA with red and blue exchanged
 * by the translator. NONE: not written. */
enum pipe_format
image_format(uint32_t metal)
{
	switch (metal) {
	case 1: case 10: case 11: return PIPE_FORMAT_R8_UNORM;  /* alpha alone (1) is red to the GPU: image_put() */
	case 12: return PIPE_FORMAT_R8_SNORM;
	case 13: return PIPE_FORMAT_R8_UINT;
	case 14: return PIPE_FORMAT_R8_SINT;
	case 20: return PIPE_FORMAT_R16_UNORM;
	case 22: return PIPE_FORMAT_R16_SNORM;
	case 23: return PIPE_FORMAT_R16_UINT;
	case 24: return PIPE_FORMAT_R16_SINT;
	case 25: return PIPE_FORMAT_R16_FLOAT;
	case 30: case 31: return PIPE_FORMAT_R8G8_UNORM;
	case 32: return PIPE_FORMAT_R8G8_SNORM;
	case 33: return PIPE_FORMAT_R8G8_UINT;
	case 34: return PIPE_FORMAT_R8G8_SINT;
	case 53: return PIPE_FORMAT_R32_UINT;
	case 54: return PIPE_FORMAT_R32_SINT;
	case 55: return PIPE_FORMAT_R32_FLOAT;
	case 60: return PIPE_FORMAT_R16G16_UNORM;
	case 62: return PIPE_FORMAT_R16G16_SNORM;
	case 63: return PIPE_FORMAT_R16G16_UINT;
	case 64: return PIPE_FORMAT_R16G16_SINT;
	case 65: return PIPE_FORMAT_R16G16_FLOAT;
	case 70: case 71: case 80: case 81: return PIPE_FORMAT_R8G8B8A8_UNORM;
	case 72: return PIPE_FORMAT_R8G8B8A8_SNORM;
	case 73: return PIPE_FORMAT_R8G8B8A8_UINT;
	case 74: return PIPE_FORMAT_R8G8B8A8_SINT;
	case 90: case 94: return PIPE_FORMAT_R10G10B10A2_UNORM;
	case 91: return PIPE_FORMAT_R10G10B10A2_UINT;
	case 92: return PIPE_FORMAT_R11G11B10_FLOAT;
	case 93: return PIPE_FORMAT_R9G9B9E5_FLOAT;
	case 103: return PIPE_FORMAT_R32G32_UINT;
	case 104: return PIPE_FORMAT_R32G32_SINT;
	case 105: return PIPE_FORMAT_R32G32_FLOAT;
	case 110: return PIPE_FORMAT_R16G16B16A16_UNORM;
	case 112: return PIPE_FORMAT_R16G16B16A16_SNORM;
	case 113: return PIPE_FORMAT_R16G16B16A16_UINT;
	case 114: return PIPE_FORMAT_R16G16B16A16_SINT;
	case 115: case 550: case 551: case 552: case 553: case 554: case 555: return PIPE_FORMAT_R16G16B16A16_FLOAT; /* from 550 on in the texture's copy, from which the driver takes them */
	case 123: return PIPE_FORMAT_R32G32B32A32_UINT;
	case 124: return PIPE_FORMAT_R32G32B32A32_SINT;
	case 125: return PIPE_FORMAT_R32G32B32A32_FLOAT;
	default: return PIPE_FORMAT_NONE;
	}
}

/* Metal's formats that keep their colours as sRGB, and those that begin with blue */
static bool
is_curved(uint32_t metal)
{
	return metal == 11 || metal == 31 || metal == 71 || metal == 81;
}

static bool
is_blue_first(uint32_t metal)
{
	return metal == 80 || metal == 81 || metal == 94;
}


/* The shape that a name begins with: its length, and -1 if none. The longest name that fits wins: "2d_array" over "2d". */
static int
shape_of(const char *name, unsigned *length)
{
	int best = -1;
	for (int i = 0; i < SHAPES; i++) {
		const size_t l = strlen(shape_names[i]);
		const char next = name[l];
		if (strncmp(name, shape_names[i], l) == 0 && (next == 0 || next == '.' || next == '<' || next == '(' || strncmp(name + l, "_grad", 5) == 0)
		    && (best < 0 || l > strlen(shape_names[best]))) {
			best = i;
			*length = (unsigned)l;
		}
	}
	return best;
}

static const struct {
	enum glsl_sampler_dim dim;
	bool array;
	unsigned coords;                /* of a place to sample, without the array's index */
	unsigned offsets;               /* of an offset; 0: a sample of it takes none */
} shapes[SHAPES] = {
	/* textures of one dimension are of two here, and one pixel high */
	[SHAPE_1D] = { GLSL_SAMPLER_DIM_2D, false, 1, 1 },
	[SHAPE_1D_ARRAY] = { GLSL_SAMPLER_DIM_2D, true, 1, 1 },
	[SHAPE_2D] = { GLSL_SAMPLER_DIM_2D, false, 2, 2 },
	[SHAPE_2D_ARRAY] = { GLSL_SAMPLER_DIM_2D, true, 2, 2 },
	[SHAPE_3D] = { GLSL_SAMPLER_DIM_3D, false, 3, 3 },
	[SHAPE_CUBE] = { GLSL_SAMPLER_DIM_CUBE, false, 3, 0 },
	[SHAPE_CUBE_ARRAY] = { GLSL_SAMPLER_DIM_CUBE, true, 3, 0 },
	[SHAPE_2D_MS] = { GLSL_SAMPLER_DIM_MS, false, 2, 0 },
	[SHAPE_2D_MS_ARRAY] = { GLSL_SAMPLER_DIM_MS, true, 2, 0 },
	/* a buffer's elements, which the GPU converts by the texture's format: a line of them, read and written by their numbers */
	[SHAPE_BUFFER] = { GLSL_SAMPLER_DIM_BUF, false, 1, 0 },
};

/* A number known now, though NIR has not folded it yet: of constants added, multiplied, shifted, widened and narrowed (the places
 * that getelementptr makes of constant indices). False: not known. */
bool
known_number(nir_def *def, uint64_t *number)
{
	if (def->num_components != 1)
		return false;
	nir_instr *made = nir_def_instr_nonconst(def);
	if (made->type == nir_instr_type_load_const) {
		*number = nir_const_value_as_uint(nir_instr_as_load_const(made)->value[0], def->bit_size);
		return true;
	}
	if (made->type != nir_instr_type_alu)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(made);
	uint64_t a = 0, b = 0;
	if ((alu->op == nir_op_u2u32 || alu->op == nir_op_u2u64 || alu->op == nir_op_i2i64) && alu->src[0].swizzle[0] == 0) {
		const unsigned from = nir_src_bit_size(alu->src[0].src);
		if (!known_number(alu->src[0].src.ssa, &a))
			return false;
		*number = alu->op == nir_op_u2u32 ? (uint32_t)a : alu->op == nir_op_i2i64 && from == 32 ? (uint64_t)(int64_t)(int32_t)a : a;
		return true;
	}
	if (nir_op_infos[alu->op].num_inputs != 2 || alu->src[0].swizzle[0] != 0 || alu->src[1].swizzle[0] != 0
	    || !known_number(alu->src[0].src.ssa, &a) || !known_number(alu->src[1].src.ssa, &b))
		return false;
	const unsigned width = def->bit_size;           /* (one step back is a great number added) */
	const uint64_t kept = width == 64 ? ~0ull : (1ull << width) - 1;
	switch (alu->op) {
	case nir_op_iadd: *number = (a + b) & kept; return true;
	case nir_op_imul: *number = (a * b) & kept; return true;
	case nir_op_ishl: *number = (a << (b & (width - 1))) & kept; return true;
	case nir_op_iand: *number = a & b & kept; return true;
	default: return false;
	}
}

/* The MTLPixelFormat of the texture written at `at`: as the kernel or the pipeline says, or, not known yet (a fragment function's
 * pipeline before its first draw), one of four channels of what it holds; the driver then makes the programs again for the
 * textures that a draw binds */
uint32_t
written_format(const struct translator *t, unsigned at, nir_alu_type holding)
{
	const uint32_t metal = t->image_formats != NULL && at < 32 ? V3DC_IMAGE_FORMAT(t->image_formats[at]) : 0;
	if (metal != 0)
		return metal;
	return holding == nir_type_uint32 ? 113 : holding == nir_type_int32 ? 124 : 70;
}

/* What a view gives as channel `c` of a texture that is written: MTLTextureSwizzle, 0 and 1 for these numbers, 2 to 5 for red to alpha */
unsigned
given_as(const struct translator *t, unsigned at, unsigned c)
{
	return V3DC_IMAGE_SWIZZLE(t->image_formats != NULL && at < 32 ? t->image_formats[at] : 0, c);
}

void
fail(struct translator *t, const char *format, ...)
{
	if (t->failed)
		return;
	t->failed = true;
	va_list list;
	va_start(list, format);
	vsnprintf(t->out->error, sizeof(t->out->error), format, list);
	va_end(list);
	if (t->now != NULL) {
		/* and the instruction it was at, as LLVM writes it, as far as there is room */
		char *text = LLVMPrintValueToString(t->now);
		const size_t used = strlen(t->out->error);
		const char *from = text;
		while (*from == ' ')
			from++;
		snprintf(t->out->error + used, sizeof(t->out->error) - used, ", at: %.110s", from);
		LLVMDisposeMessage(text);
	}
}


/* What writes memory stands between these two: threads beyond a kernel's grid jump over it. What it gives back has to go through
 * a variable. */
void
write_begins(struct translator *t)
{
	if (t->inside == NULL)
		return;
	nir_block *write = new_block(t);
	t->beyond = new_block(t);
	nir_goto_if(&t->b, write, t->inside, t->beyond);
	t->b.cursor = nir_after_block(write);
}

void
write_ends(struct translator *t)
{
	if (t->inside == NULL)
		return;
	nir_goto(&t->b, t->beyond);
	t->b.cursor = nir_after_block(t->beyond);
}

/* A place in a buffer that is read: for threads beyond the grid the start, since theirs may be past its end */
nir_def *
place_to_read(struct translator *t, nir_def *at)
{
	uint64_t known = 0;
	return t->inside != NULL && !known_number(at, &known) ? nir_bcsel(&t->b, t->inside, at, nir_imm_int(&t->b, 0)) : at;
}

static void hold_copy(struct translator *t, const struct value *to, const struct value *from, uint64_t bytes);
static void stored_over(struct translator *t, LLVMValueRef pointer, LLVMTypeRef type);
static bool one_place(const struct value *a, const struct value *b);
static void hold_at(struct translator *t, nir_variable *variable, uint64_t at, struct value *value);
static struct value *held_at(struct translator *t, nir_variable *variable, uint64_t at, bool *unsure);
static void copy_places(struct translator *t, const struct value *to, const struct value *from, uint64_t bytes);
static bool copies_pointers(const struct value *place, bool counted, uint64_t bytes);
static void touch(struct translator *t, enum touched how, const struct value *place, struct reach reach, uint64_t bytes, LLVMTypeRef type);
static struct reach reach_of_copy(const struct value *place, bool counted, uint64_t *bytes);
static bool has_filled(const struct translator *t, const struct value *from);
static bool has_number(const struct value *value);
static bool meet(const struct touch *pointers, const struct touch *numbers);

/* A constant that is one number */
static nir_def *
scalar_constant(struct translator *t, LLVMValueRef v)
{
	LLVMTypeRef type = LLVMTypeOf(v);
	const unsigned bits = bits_of(type);
	if (bits == 0 || components_of(type) != 1) {
		fail(t, "a constant of a type that is not written");
		return nir_undef(&t->b, 1, 32);
	}
	if (LLVMIsUndef(v) || LLVMIsPoison(v))
		return nir_undef(&t->b, 1, bits);
	if (LLVMIsAConstantFP(v)) {
		LLVMBool lost;
		return nir_imm_float(&t->b, (float)LLVMConstRealGetDouble(v, &lost));
	}
	if (LLVMIsAConstantInt(v))
		return bits == 1 ? nir_imm_bool(&t->b, LLVMConstIntGetZExtValue(v) != 0) : nir_imm_intN_t(&t->b, (int64_t)LLVMConstIntGetZExtValue(v), bits);
	fail(t, "a constant that is an expression");
	return nir_undef(&t->b, 1, bits);
}

/* A sampler that the function describes itself. It gets a place after those that a program can set. */
static struct value *
own_sampler(struct translator *t, uint64_t bits, uint64_t rest)
{
	struct air_function *out = t->out;
	/* the least or the greatest instead of a mix is meant for a mix between pixels and between levels alone: Metal takes no notice of it
	 * where one of the three filters (larger, smaller, levels) is not linear */
	if ((bits >> 9 & 3) != 1 || (bits >> 11 & 3) != 1 || (bits >> 13 & 3) != 2)
		bits &= ~(3ull << 58);
	if ((bits >> 58) > 2 || (rest >> 16) != 0) { /* (the least and the greatest: mixing.c) */
		fail(t, "a sampler of the function's own that says more than is written: 0x%llx 0x%llx", (unsigned long long)bits,
		     (unsigned long long)rest);
		return plain(t, nir_undef(&t->b, 1, 32));
	}
	unsigned at = 0;
	while (at < out->own_sampler_count && (out->own_samplers[at] != bits || out->own_biases[at] != rest))
		at++;
	if (at == AIR_OWN_SAMPLERS) {
		fail(t, "more than %u samplers of the function's own", AIR_OWN_SAMPLERS);
		return plain(t, nir_undef(&t->b, 1, 32));
	}
	if (at == out->own_sampler_count) {
		out->own_biases[at] = (uint16_t)rest;
		out->own_samplers[out->own_sampler_count++] = bits;
	}
	struct value *value = rzalloc(t->b.shader, struct value);
	value->kind = SAMPLER;
	value->buffer = AIR_SAMPLERS + at;
	t->samplers[value->buffer] = value;
	return value;
}

/* An element of an array that is at null: LLVM makes a number of its address. There is no memory of anybody's below 64 KiB */
static bool
beside_null(LLVMValueRef v)
{
	LLVMValueRef number = LLVMIsAConstantExpr(v) && LLVMGetConstOpcode(v) == LLVMIntToPtr ? LLVMGetOperand(v, 0) : NULL;
	return number != NULL && LLVMIsAConstantInt(number) && LLVMGetIntTypeWidth(LLVMTypeOf(number)) <= 64 && LLVMConstIntGetZExtValue(number) < 65536;
}

struct value *
constant(struct translator *t, LLVMValueRef v)
{
	LLVMTypeRef type = LLVMTypeOf(v);
	switch (LLVMGetTypeKind(type)) {
	case LLVMVectorTypeKind: {
		const unsigned n = parts_of(type), bits = bits_of(type);
		nir_def *parts[NIR_MAX_VEC_COMPONENTS];
		if (bits == 0) {
			fail(t, "a constant vector of %u of a type that is not written", n);
			return plain(t, nir_undef(&t->b, 1, 32));
		}
		if (LLVMIsUndef(v) || LLVMIsPoison(v))
			return plain(t, nir_undef(&t->b, lanes(n), bits));
		for (unsigned i = 0; i < n; i++) {
			LLVMValueRef element = LLVMGetAggregateElement(v, i);
			if (element == NULL) {
				fail(t, "a constant vector whose parts cannot be had");
				return plain(t, nir_undef(&t->b, lanes(n), bits));
			}
			parts[i] = scalar_constant(t, element);
		}
		return plain(t, vector_of(t, parts, n));
	}
	case LLVMArrayTypeKind:
	case LLVMStructTypeKind: {
		const bool array = LLVMGetTypeKind(type) == LLVMArrayTypeKind;
		struct value *value = rzalloc(t->b.shader, struct value);
		value->kind = AGGREGATE;
		value->count = array ? LLVMGetArrayLength2(type) : LLVMCountStructElementTypes(type);
		if (value->count > 256) {
			fail(t, "a constant array of %u parts", value->count);
			return value;
		}
		value->fields = rzalloc_array(t->b.shader, struct value *, value->count);
		for (unsigned i = 0; i < value->count; i++) {
			LLVMTypeRef field = array ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, i);
			if (LLVMIsUndef(v) || LLVMIsPoison(v)) {
				/* a structure to be filled in: its parts are nothing yet */
				if (bits_of(field) == 0) {
					value->fields[i] = constant(t, LLVMGetUndef(field));
					continue;
				}
				value->fields[i] = plain(t, nir_undef(&t->b, components_of(field), bits_of(field)));
			} else {
				LLVMValueRef element = LLVMGetAggregateElement(v, i);
				value->fields[i] = element != NULL ? constant(t, element) : plain(t, nir_undef(&t->b, 1, 32));
			}
		}
		return value;
	}
	case LLVMPointerTypeKind:
		/* an undefined or null pointer, as a call hands one for an argument that is not used: into buffer 0 at 0, which
		 * nothing reads when it is not used */
		if (LLVMIsUndef(v) || LLVMIsPoison(v) || LLVMIsNull(v) || beside_null(v)) {
			struct value *value = rzalloc(t->b.shader, struct value);
			value->kind = POINTER;
			value->def = nir_imm_int(&t->b, 0);
			value->null = true;
			return value;
		}
		/* a place in a variable or a table of the module's, which its instructions would count too, were it not known before */
		if (LLVMIsAGlobalValue(v))
			return get(t, v);
		if (LLVMIsAConstantExpr(v) && (LLVMGetConstOpcode(v) == LLVMBitCast || LLVMGetConstOpcode(v) == LLVMAddrSpaceCast))
			return get(t, LLVMGetOperand(v, 0));
		if (LLVMIsAConstantExpr(v) && LLVMGetConstOpcode(v) == LLVMGetElementPtr) {
			struct value *base = get(t, LLVMGetOperand(v, 0));
			if (!t->failed && base->kind == POINTER) {
				struct value *value = rzalloc(t->b.shader, struct value);
				*value = *base;
				value->def = nir_iadd(&t->b, base->def, offset_of(t, v));
				return value;
			}
		}
		/* Metal 1.1 and 1.2 have a function's own sampler here, as a number in the place of its address. It is today's with the
		 * highest bit set, and says nothing of the levels, which are all then: 65504 is the greatest, as a half. */
		if (LLVMIsAConstantExpr(v) && LLVMGetConstOpcode(v) == LLVMIntToPtr && LLVMGetPointerAddressSpace(type) == 2) {
			LLVMValueRef number = LLVMGetOperand(v, 0);
			const uint64_t bits = LLVMIsAConstantInt(number) ? LLVMConstIntGetZExtValue(number) : 0;
			if ((bits >> 63) != 0 && (bits << 1 >> 25) == 0)
				return own_sampler(t, (bits & ~(1ull << 63)) | 0x7bffull << 40, 0);
		}
		fail(t, "a constant pointer that is not null, nor into something of the module's");
		return plain(t, nir_undef(&t->b, 1, 32));
	default:
		return plain(t, scalar_constant(t, v));
	}
}

/* The sizes and places of this file, for own_bytes_of() */
static uint64_t
size_for_bytes(void *context, LLVMTypeRef type)
{
	(void)context;
	return size_of(type, NULL);
}

static uint64_t
offset_for_bytes(void *context, LLVMTypeRef structure, unsigned field)
{
	(void)context;
	return offset_in(structure, field);
}

/* The bytes of a constant as memory holds it, little end first. false: of a type that is not written. */
static bool
constant_bytes(LLVMValueRef c, uint8_t *out, uint64_t room)
{
	const struct own_layout layout = { NULL, size_for_bytes, offset_for_bytes };
	return size_of(LLVMTypeOf(c), NULL) != 0 && own_bytes_of(&layout, c, out, room);
}

/* What a variable of the module's is, in all of its functions: t->values is of one function alone, and of one call of it */
static void
set_global(struct translator *t, LLVMValueRef v, struct value *value)
{
	if (t->globals == NULL)
		t->globals = _mesa_pointer_hash_table_create(t->b.shader);
	_mesa_hash_table_insert(t->globals, v, value);
	_mesa_hash_table_insert(t->values, v, value);
}

/* A constant that the module only names is another one's: some dynamic library has it */
static LLVMValueRef
defined(const struct translator *t, LLVMValueRef v)
{
	for (unsigned k = 0; LLVMGetInitializer(v) == NULL && k < t->linked_count; k++) {
		LLVMValueRef other = strcmp(t->linked_names[k], V3DC_OF_LIBRARY) == 0 ? LLVMGetNamedGlobal(t->linked[k], name_of(v)) : NULL;
		if (other != NULL && LLVMGetInitializer(other) != NULL && LLVMGetLinkage(other) != LLVMInternalLinkage && LLVMGetLinkage(other) != LLVMPrivateLinkage)
			return other;
	}
	return v;
}

/* A constant of the module's, a table of numbers for one: a small one is memory of the function's own that the function's start fills, a larger one
 * memory that comes with the program (tables_constant.c) */
static struct value *
global_constant(struct translator *t, LLVMValueRef v)
{
	nir_builder *b = &t->b;
	const uint64_t size = size_of(LLVMGlobalGetValueType(v), NULL);
	uint8_t *bytes = size != 0 && size <= AIR_TABLES_BYTES ? rzalloc_array(b->shader, uint8_t, (size + 3) / 4 * 4) : NULL;
	if (bytes == NULL || !constant_bytes(LLVMGetInitializer(defined(t, v)), bytes, size)) {
		fail(t, "a constant of the module's of a type that is not written, or of more than %u KiB: %s", AIR_TABLES_BYTES / 1024, name_of(v));
		return plain(t, nir_undef(b, 1, 32));
	}
	unsigned number = 0;
	if (size > AIR_TABLES_FROM || table_apart(t, &number)) {
		struct value *table = table_of(t, bytes, (uint32_t)size);
		ralloc_free(bytes);
		if (table == NULL) {
			fail(t, "constants of the module's of more than %u KiB together: %s", AIR_TABLES_BYTES / 1024, name_of(v));
			return plain(t, nir_undef(b, 1, 32));
		}
		set_global(t, v, table);
		return table;
	}
	const unsigned words = (unsigned)((size + 3) / 4);
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = POINTER;
	value->variable = nir_local_variable_create(b->impl, glsl_array_type(glsl_uint_type(), words, 4), "table");
	value->small_table = (uint16_t)number;
	own_words_fill(b, value->variable, bytes, 4 * words);
	/* its place at the function's start, so that it is there in every block */
	nir_builder first = nir_builder_at(nir_before_impl(b->impl));
	value->def = nir_imm_int(&first, 0);
	set_global(t, v, value);
	return value;
}

/* Whether a variable of the module's always holds what it starts with. LLVM's constants do. So does what is in Metal's constant memory,
 * where a function writes nothing: numbers worked out from function constants (the n in [[buffer(0, n)]]: "__metal_implicit_attr_int_expr_0"),
 * by a function that runs before all others. Metal has run it, and taken it out, when it hands the function over with its constants. */
static bool
stays(LLVMValueRef v)
{
	/* (a pointer or a texture that is filled from outside is an argument that bound_outside() has made nothing of) */
	if (LLVMGetInitializer(v) == NULL || (LLVMIsExternallyInitialized(v) && has_pointers(LLVMGlobalGetValueType(v))))
		return false;
	LLVMValueRef first = LLVMGetNamedGlobal(LLVMGetGlobalParent(v), "llvm.global_ctors");
	return LLVMIsGlobalConstant(v)
		|| (LLVMGetPointerAddressSpace(LLVMTypeOf(v)) == 2 && (first == NULL || LLVMGetArrayLength2(LLVMGlobalGetValueType(first)) == 0));
}

struct value *
get(struct translator *t, LLVMValueRef v)
{
	struct hash_entry *entry = _mesa_hash_table_search(t->values, v);
	if (entry == NULL && t->globals != NULL && LLVMIsAGlobalVariable(v)) {
		entry = _mesa_hash_table_search(t->globals, v);
		if (entry != NULL)
			_mesa_hash_table_insert(t->values, v, entry->data);
	}
	if (entry != NULL)
		return entry->data;
	if (LLVMIsAConstant(v) && !LLVMIsAGlobalValue(v)) {
		/* made anew where it is used: one made in a block of NIR's is not to be had in every other */
		return constant(t, v);
	}
	const unsigned log = LLVMIsAGlobalVariable(v) ? log_of(t, v) : 0;
	if (log != 0)
		return plain(t, nir_imm_int(&t->b, (int)log)); /* (anew where it is used, as a constant) */
	if (LLVMIsAGlobalVariable(v) && strncmp(name_of(v), "__air_sampler_state", 19) == 0) {
		/* A sampler of the function's own: two numbers of 64 bits, of which the second has the bias, a half, and the first all else */
		LLVMValueRef described = LLVMGetInitializer(v);
		const bool alone = described != NULL && LLVMIsAConstantInt(described);
		LLVMValueRef first = alone ? described : described != NULL ? LLVMGetAggregateElement(described, 0) : NULL;
		LLVMValueRef second = first != NULL && !alone ? LLVMGetAggregateElement(described, 1) : NULL;
		if (first == NULL || !LLVMIsAConstantInt(first) || (second != NULL && !LLVMIsAConstantInt(second))) {
			fail(t, "a sampler of the function's own without a description");
			return plain(t, nir_undef(&t->b, 1, 32));
		}
		uint64_t bits = LLVMConstIntGetZExtValue(first);
		const uint64_t rest = second != NULL ? LLVMConstIntGetZExtValue(second) : 0;
		/* What was compiled for macOS 10.13 to 14 has the first number alone, with its highest bit set and the same otherwise */
		if (second == NULL)
			bits &= ~(1ull << 63);
		struct value *value = own_sampler(t, bits, rest);
		_mesa_hash_table_insert(t->values, v, value);
		return value;
	}
	if (LLVMIsAGlobalVariable(v) && LLVMGetPointerAddressSpace(LLVMTypeOf(v)) == 3 && t->kernel != NULL) {
		/* a threadgroup variable of the function's own: after the buffers in threadgroup memory */
		uint64_t align = 4;
		const uint64_t size = size_of(LLVMGlobalGetValueType(v), &align);
		if (size == 0) {
			fail(t, "a threadgroup variable of a type that is not written: %s", name_of(v));
			return plain(t, nir_undef(&t->b, 1, 32));
		}
		align = MAX2(align, 4);
		t->shared_end = (uint32_t)((t->shared_end + align - 1) / align * align);
		struct value *value = rzalloc(t->b.shader, struct value);
		value->kind = POINTER;
		value->space = SHARED_SPACE;
		const nir_cursor saved = t->b.cursor;
		t->b.cursor = nir_before_impl(t->b.impl);
		value->def = nir_imm_int(&t->b, (int)t->shared_end);
		t->b.cursor = saved;
		t->shared_end += (uint32_t)size;
		set_global(t, v, value);
		return value;
	}
	if (LLVMIsAGlobalVariable(v) && stays(defined(t, v)))
		return global_constant(t, v);
	fail(t, "a value that nothing made: %s", name_of(v));
	return plain(t, nir_undef(&t->b, 1, 32));
}

/* A number or a vector, of so many parts if `components` is not 0 */
static nir_def *
number(struct translator *t, LLVMValueRef v)
{
	struct value *value = get(t, v);
	if (value->kind != PLAIN) {
		fail(t, "a structure or a pointer where a number has to be");
		return nir_undef(&t->b, components_of(LLVMTypeOf(v)), 32);
	}
	return value->def;
}

void
set(struct translator *t, LLVMValueRef v, struct value *value)
{
	_mesa_hash_table_insert(t->values, v, value);
}

/* ---- what the metadata says of arguments and results ---- */

unsigned
operands(LLVMValueRef node, LLVMValueRef *out, unsigned most)
{
	unsigned n = node != NULL && LLVMIsAMDNode(node) != NULL ? LLVMGetMDNodeNumOperands(node) : 0;
	if (n > most)
		return 0;
	LLVMGetMDNodeOperands(node, out);
	return n;
}

const char *
string_of(LLVMValueRef v)
{
	unsigned length;
	const char *s = v != NULL ? LLVMGetMDString(v, &length) : NULL;
	return s != NULL ? s : "";
}

bool
has(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned i = 0; i < n; i++) {
		if (strcmp(string_of(list[i]), word) == 0)
			return true;
	}
	return false;
}

/* The number after a word, as in "air.location_index", i32 1 */
int
after(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned i = 0; i + 1 < n; i++) {
		if (strcmp(string_of(list[i]), word) == 0 && list[i + 1] != NULL && LLVMIsAConstantInt(list[i + 1]))
			return (int)LLVMConstIntGetZExtValue(list[i + 1]);
	}
	return -1;
}

/* The text after a word, as in "air.arg_type_name", !"float4"; "" if there is none */
static const char *
text_after(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned i = 0; i + 1 < n; i++) {
		if (strcmp(string_of(list[i]), word) == 0)
			return string_of(list[i + 1]);
	}
	return "";
}

static const struct glsl_type *
type_for(LLVMTypeRef type)
{
	const unsigned n = components_of(type);
	if (bits_of(type) != 32 || n > 4)
		return NULL;
	return is_float(type) ? glsl_vec_type(n) : glsl_ivec_type(n);
}

/* A place among the values handed from the vertex function to the fragment function, by name */
int
linked(struct translator *t, const char *name)
{
	if (t->vertex != NULL && t->b.shader->info.stage == MESA_SHADER_FRAGMENT) {
		for (unsigned i = 0; i < t->vertex->count; i++) {
			if (strcmp(t->vertex->names[i], name) == 0)
				return VARYING_SLOT_VAR0 + i;
		}
		fail(t, "an input that the vertex function does not hand on: %s", name);
		return -1;
	}
	struct air_link *link = &t->out->link;
	if (link->count == AIR_NAMES || strlen(name) >= AIR_NAME) {
		fail(t, "too many values handed on, or a name too long: %s", name);
		return -1;
	}
	strcpy(link->names[link->count], name);
	return VARYING_SLOT_VAR0 + link->count++;
}

/* The places of the names: until here each variable has its name's number. False: they need more than 32 of four numbers */
static bool
share_places(struct translator *t)
{
	const bool fragment = t->b.shader->info.stage == MESA_SHADER_FRAGMENT;
	const nir_variable_mode mode = fragment ? nir_var_shader_in : nir_var_shader_out;
	struct air_link *link = &t->out->link;
	uint8_t parts[AIR_NAMES] = { 0 }, taken[32] = { 0 };
	if (t->b.shader->info.stage != MESA_SHADER_VERTEX && !fragment)
		return true;
	if (fragment && t->vertex != NULL)
		*link = *t->vertex;
	nir_foreach_variable_with_modes(v, t->b.shader, mode)
		if (v->data.location >= VARYING_SLOT_VAR0)
			parts[v->data.location - VARYING_SLOT_VAR0] = (uint8_t)glsl_get_vector_elements(v->type);
	for (unsigned size = 4; size > 0 && (!fragment || t->vertex == NULL); size--) {
		for (unsigned k = 0; k < link->count; k++) {
			if (MAX2(parts[k], 1) != size)
				continue;
			unsigned at = k;
			if (link->count > ARRAY_SIZE(taken))
				for (at = 0; at < ARRAY_SIZE(taken) && taken[at] + size > 4; at++)
					;
			if (at == ARRAY_SIZE(taken))
				return false;
			link->places[k] = (uint8_t)(4 * at + taken[at]);
			taken[at] += size;
		}
	}
	nir_foreach_variable_with_modes(v, t->b.shader, mode) {
		if (v->data.location >= VARYING_SLOT_VAR0) {
			const unsigned at = link->places[v->data.location - VARYING_SLOT_VAR0];
			v->data.location = VARYING_SLOT_VAR0 + at / 4;
			v->data.location_frac = at % 4;
		}
	}
	return true;
}

/* Whether the vertex function hands on a value of that name */
static bool
hands_on(const struct air_link *vertex, const char *name)
{
	for (unsigned i = 0; i < vertex->count; i++) {
		if (strcmp(vertex->names[i], name) == 0)
			return true;
	}
	return false;
}

/* A colour attachment as the function sees it: what it writes, and with Metal's [[color(n)]] argument what is there already,
 * which this GPU hands a fragment program from the tile it is drawing (Mesa: framebuffer fetch) */
static nir_variable *
target_variable(struct translator *t, unsigned target, const struct glsl_type *as)
{
	nir_variable *variable = t->targets[target];
	if (variable == NULL)
		variable = t->targets[target] = nir_create_variable_with_location(t->b.shader, nir_var_shader_out, FRAG_RESULT_DATA0 + target, as);
	/* a function may write another number of channels than it reads: the variable has the larger one */
	if (glsl_get_base_type(variable->type) != glsl_get_base_type(as))
		return NULL;
	if (glsl_get_vector_elements(variable->type) < glsl_get_vector_elements(as))
		variable->type = as;
	return variable;
}

/* A word of what the plug-in says of a draw or a dispatch (V3DC_PARAMETER) */
nir_def *
of_the_draw(nir_builder *b, unsigned word)
{
	return nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * word, .range = 4, .dest_type = nir_type_uint32);
}

/* The formats of attributes that are a word with several numbers in it */
enum { FORMAT_INT_1010102 = 40, FORMAT_UINT_1010102 = 41, FORMAT_BGRA = 42, FORMAT_RG11B10 = 54, FORMAT_RGB9E5 = 55 };

static bool
in_a_word(uint32_t format)
{
	return format == FORMAT_INT_1010102 || format == FORMAT_UINT_1010102 || format == FORMAT_BGRA || format == FORMAT_RG11B10
		|| format == FORMAT_RGB9E5;
}

static nir_def *
out_of_a_word(nir_builder *b, nir_def *word, uint32_t format)
{
	static const unsigned tens[4] = { 10, 10, 10, 2 }, bytes[4] = { 8, 8, 8, 8 };
	static const unsigned from_bgra[4] = { 2, 1, 0, 3 };
	switch (format) {
	case FORMAT_INT_1010102: return nir_format_snorm_to_float(b, nir_format_unpack_sint(b, word, tens, 4), tens);
	case FORMAT_UINT_1010102: return nir_format_unorm_to_float(b, nir_format_unpack_uint(b, word, tens, 4), tens);
	case FORMAT_BGRA: return nir_swizzle(b, nir_format_unorm_to_float(b, nir_format_unpack_uint(b, word, bytes, 4), bytes), from_bgra, 4);
	case FORMAT_RG11B10: return nir_pad_vector_imm_int(b, nir_format_unpack_11f11f10f(b, word), fui(1.0f), 4);
	default: return nir_pad_vector_imm_int(b, nir_format_unpack_r9g9b9e5(b, word), fui(1.0f), 4);
	}
}

enum { BY_NOTHING = 0, BY_X = 5, BY_Y, BY_X_INDEXED, BY_Y_INDEXED }; /* MTLStepFunction, as far as kernels have them */

/* The element of a kernel's attribute that belongs to a thread: its place in the grid chooses it, or the index that does. A kernel that takes control
 * points (OpenGL's for tessellation) asks for that of any thread of its row: `point` is its place then. NULL after fail(). */
static nir_def *
element_of_thread(struct translator *t, const struct air_fetch *f, nir_def *point)
{
	nir_builder *b = &t->b;
	nir_def *element = nir_imm_int(b, 0);
	if (f->step >= BY_X && f->step <= BY_Y_INDEXED) {
		const unsigned axis = (f->step - BY_X) & 1;
		const bool chosen = point != NULL && axis == 0;
		nir_def *place = chosen ? point : nir_channel(b, nir_load_global_invocation_id(b, 32), axis);
		if (t->grid != NULL && !chosen) /* a thread beyond the grid is here still: its place may be past the end of the buffer */
			place = nir_umin(b, place, nir_iadd_imm(b, nir_channel(b, t->grid, axis), -1));
		if (f->rate > 1)
			place = nir_udiv_imm(b, place, f->rate);
		element = nir_umin(b, place, of_the_draw(b, AIR_LAST_WORD + axis));
		if (f->step >= BY_X_INDEXED) {
			const unsigned bytes = t->kernel->index_bytes;
			if (t->kernel->index_buffer >= 31 || (bytes != 2 && bytes != 4)) {
				fail(t, "indices for attributes of a kind that is not written");
				return NULL;
			}
			t->out->buffers |= 1u << t->kernel->index_buffer;
			element = nir_u2u32(b, nir_load_ssbo(b, 1, 8 * bytes, nir_imm_int(b, (int)t->kernel->index_buffer), nir_imul_imm(b, element, bytes),
							     .align_mul = bytes, .align_offset = 0));
		}
		element = nir_iadd(b, element, of_the_draw(b, AIR_ORIGIN_WORD + axis));
	} else if (f->step != BY_NOTHING) {
		fail(t, "an attribute of a kernel that steps by something else than its threads");
		return NULL;
	}
	return element;
}

/* An attribute that the GPU fetches for a vertex function of patches */
static nir_def *
patch_attribute(struct translator *t, nir_variable **variable, unsigned location, const struct glsl_type *type)
{
	if (*variable == NULL)
		*variable = nir_create_variable_with_location(t->b.shader, nir_var_shader_in, VERT_ATTRIB_GENERIC0 + location, type);
	t->out->attributes |= 1u << location;
	return nir_load_var(&t->b, *variable);
}

/* A word of what the patch is: AIR_RECORD_... */
static nir_def *
of_the_patch(struct translator *t, unsigned word)
{
	return nir_channel(&t->b, patch_attribute(t, &t->patch_record, AIR_PATCH_RECORD, glsl_uvec4_type()), word);
}

/* The patch's number among what the vertex function hands on, for a fragment function that asks for its primitive's; the programs of a pipeline
 * whose fragments do not have nothing of it. One that hands on as much as there is room for has none for this, and the fragment function's
 * error says so. */
static void
hand_on_primitive(struct translator *t)
{
	if (t->out->link.count < AIR_NAMES)
		t->primitive = nir_create_variable_with_location(t->b.shader, nir_var_shader_out, linked(t, AIR_PRIMITIVE_NAME), glsl_int_type());
}

/* The element of an attribute that belongs to a patch, or, if `point` is not NULL, to its control point of that number. NULL after fail(). */
static nir_def *
element_of_patch(struct translator *t, const struct air_fetch *f, nir_def *point)
{
	enum { BY_NOTHING, BY_VERTEX, BY_INSTANCE, BY_PATCH, BY_POINT };
	nir_builder *b = &t->b;
	switch (f->format != AIR_ANY_FORMAT ? f->step : point != NULL ? BY_POINT : BY_PATCH) {
	case BY_NOTHING: return nir_imm_int(b, 0);
	case BY_INSTANCE: {
		nir_def *instance = of_the_patch(t, AIR_RECORD_INSTANCE);
		if (f->rate <= 1)
			return instance;
		/* one for so many instances, counted from the draw's first, whose own number is added undivided */
		nir_def *step = of_the_patch(t, AIR_RECORD_STEP);
		return nir_iadd(b, nir_isub(b, instance, step), nir_udiv_imm(b, step, f->rate));
	}
	case BY_PATCH: return of_the_patch(t, AIR_RECORD_PATCH);
	case BY_POINT: {
		if (point == NULL)
			break;
		/* Metal takes the count that the function says here, also a 0, and the draw's only if it says none: so an M4 Max does it */
		nir_def *patch = of_the_patch(t, AIR_RECORD_PATCH);
		nir_def *first = t->points_said >= 0 ? nir_imul_imm(b, patch, (unsigned)t->points_said) : nir_imul(b, patch, of_the_draw(b, AIR_PATCH_POINTS_WORD));
		nir_def *element = nir_iadd(b, first, point);
		const unsigned bytes = t->patch->index_bytes;
		if (bytes == 0)
			return element;
		if (bytes != 2 && bytes != 4) {
			fail(t, "indices of control points of %u bytes", bytes);
			return NULL;
		}
		/* (the indices' buffer has no number among the stage's, so it is read by its address; and no function writes it) */
		return nir_u2u32(b, nir_load_global(b, 1, 8 * bytes, nir_iadd(b, of_the_draw(b, AIR_PATCH_INDICES_WORD), nir_imul_imm(b, element, bytes)),
						    .access = ACCESS_NON_WRITEABLE, .align_mul = bytes, .align_offset = 0));
	}
	}
	fail(t, "an attribute of %s that steps by something else than Metal has for it", point != NULL ? "a control point" : "a patch");
	return NULL;
}

/* So many whole words of a buffer, from a place that is a multiple of `aligned` bytes, or so many narrower numbers. It reads them as the function
 * reads its buffers: as constant memory, or, if it writes any, as storage. NULL after fail(). */
static nir_def *
numbers_at(struct translator *t, unsigned buffer, nir_def *at, unsigned aligned, unsigned bits, unsigned count)
{
	LLVMTypeRef one = LLVMIntTypeInContext(LLVMGetModuleContext(t->module), bits);
	struct value *from = rzalloc(t->b.shader, struct value);
	*from = (struct value){ .kind = POINTER, .buffer = buffer, .space = t->writes_buffers ? DEVICE_SPACE : CONSTANT_SPACE, .def = at };
	if (t->writes_buffers)
		t->out->device_buffers |= 1u << buffer;
	const unsigned was = t->aligned;
	t->aligned = aligned;
	nir_def *all = load(t, from, count == 1 ? one : LLVMVectorType(one, count));
	t->aligned = was;
	return t->failed ? NULL : all;
}

/* So many numbers of an attribute, as wide as they are in its buffer, for a vertex function. (Its buffer is
 * taken to start at a multiple of 4, as every buffer is, unless whoever draws says that it does not: air_patch.any_start.) */
static nir_def *
attribute_numbers(struct translator *t, const struct air_fetch *f, nir_def *at, unsigned bits, unsigned count)
{
	nir_builder *b = &t->b;
	const unsigned bytes = count * bits / 8, words = DIV_ROUND_UP(bytes, 4);
	nir_def *parts[4], *word[4];
	if (t->patch->any_start != 0) {
		/* byte by byte, by their addresses: loads of a uniform buffer count its words from its start, and of storage Mesa takes the start for a
		 * multiple of 4, which lets it join bytes. (That the function writes none of them is looked at later: takes_written()) */
		t->out->buffers |= 1u << f->buffer;
		if (t->writes_buffers)
			t->out->device_buffers |= 1u << f->buffer;
		nir_def *buffer = nir_imm_int(b, f->buffer), *address = nir_iadd(b, nir_load_ssbo_address(b, 1, 32, buffer, nir_imm_int(b, 0)), at);
		for (unsigned k = 0; k < bytes; k++) {
			nir_def *byte = nir_u2uN(b, nir_load_global(b, 1, 8, nir_iadd_imm(b, address, k), .align_mul = 1, .align_offset = 0, .access = ACCESS_NON_WRITEABLE), bits);
			const unsigned c = k * 8 / bits, up = k * 8 % bits;
			parts[c] = up == 0 ? byte : nir_ior(b, parts[c], nir_ishl_imm(b, byte, up));
		}
		return nir_vec(b, parts, count);
	}
	if (f->stride == UINT32_MAX) {
		/* The stride comes with the buffer, and Metal takes any: the words that it all lies in, moved together. The last is that of the last
		 * byte, since what lies beyond may be nobody's memory. */
		nir_def *start = nir_iand_imm(b, at, ~3u), *moved = nir_ishl_imm(b, nir_iand_imm(b, at, 3), 3);
		nir_def *first = numbers_at(t, f->buffer, start, 4, 32, words);
		nir_def *last = numbers_at(t, f->buffer, nir_iand_imm(b, nir_iadd_imm(b, at, bytes - 1), ~3u), 4, 32, 1);
		if (first == NULL || last == NULL)
			return NULL;
		for (unsigned w = 0; w < words; w++) {
			nir_def *next = w + 1 < words ? nir_channel(b, first, w + 1) : last;
			/* (by 1 and by 31 less than it was moved: nothing of the next where it was not moved) */
			word[w] = nir_ior(b, nir_ushr(b, nir_channel(b, first, w), moved), nir_ishl(b, nir_ishl_imm(b, next, 1), nir_ixor(b, moved, nir_imm_int(b, 31))));
		}
	} else if (((f->offset | f->stride) & 3) == 0) {
		nir_def *all = numbers_at(t, f->buffer, at, 4, 32, words);
		for (unsigned w = 0; w < words && all != NULL; w++)
			word[w] = nir_channel(b, all, w);
	} else {
		/* each number by itself, wherever in its words it is */
		nir_def *all = numbers_at(t, f->buffer, at, ((f->offset | f->stride) & 1) != 0 ? 1 : 2, bits, count);
		return all == NULL || bits == 32 ? all : nir_u2uN(b, all, bits);
	}
	if (t->failed)
		return NULL;
	for (unsigned c = 0; c < count; c++)
		parts[c] = bits == 32 ? word[c] : nir_u2uN(b, nir_ushr_imm(b, word[c * bits / 32], c * bits % 32), bits);
	return nir_vec(b, parts, count);
}

/* For an attribute whose index comes out of memory and may be anything, a kernel's or a vertex's: whether its `bytes` are within the buffer. Beyond the
 * end the caller takes zeros, as the GPU has it for those that it fetches (the attribute record's maximum index). It still loads something, since a
 * condition around each load keeps all of them at the program's start (16 attributes: 675 instructions for 392): `*at` is then the 16 bytes that hold
 * the buffer's last one, which are somebody's memory. So the driver gives a buffer that is bound past its end the address of its end, and lets the
 * zeros for one that is not set begin 16 bytes into their memory. NULL: the threads' own places choose the element, or a patch's, which are in
 * the buffer if the program's sizes are right. */
static nir_def *
place_within(struct translator *t, const struct air_fetch *f, nir_def *buffer, unsigned bytes, nir_def **at)
{
	nir_builder *b = &t->b;
	if (t->kernel != NULL ? f->step < BY_X_INDEXED : t->patched != AIR_PATCH_NONE)
		return NULL;
	nir_def *size = nir_get_ssbo_size(b, 32, buffer), *start = nir_load_ssbo_address(b, 1, 32, buffer, nir_imm_int(b, 0));
	nir_def *within = nir_ult(b, *at, nir_usub_sat(b, size, nir_imm_int(b, (int)bytes - 1)));
	nir_def *last = nir_isub(b, nir_iand_imm(b, nir_iadd_imm(b, nir_iadd(b, start, size), -1), ~15u), start);
	*at = nir_bcsel(b, within, *at, last);
	return within;
}

/* An attribute that the program fetches itself ([[stage_in]]): of a kernel's thread, and of a patch or of its control point `point`, since the
 * GPU fetches for vertices alone, and of a vertex that has more than the GPU fetches (fetching.c). Four numbers. NULL after fail(). */
static nir_def *
fetched(struct translator *t, unsigned location, nir_def *point, bool wants_float)
{
	/* the families of formats: the first, how many sizes, the least size, the bits of a number and what it is */
	static const struct { uint8_t first, sizes, least, bits; bool is_signed, normalized, is_float; } families[] = {
		{ 1, 3, 2, 8, false, false }, { 4, 3, 2, 8, true, false }, { 7, 3, 2, 8, false, true }, { 10, 3, 2, 8, true, true },
		{ 13, 3, 2, 16, false, false }, { 16, 3, 2, 16, true, false }, { 19, 3, 2, 16, false, true }, { 22, 3, 2, 16, true, true },
		{ 25, 3, 2, 16, false, false, true }, { 28, 4, 1, 32, false, false, true }, { 32, 4, 1, 32, true, false }, { 36, 4, 1, 32, false, false },
		{ 45, 1, 1, 8, false, false }, { 46, 1, 1, 8, true, false }, { 47, 1, 1, 8, false, true }, { 48, 1, 1, 8, true, true },
		{ 49, 1, 1, 16, false, false }, { 50, 1, 1, 16, true, false }, { 51, 1, 1, 16, false, true }, { 52, 1, 1, 16, true, true },
		{ 53, 1, 1, 16, false, false, true }, { AIR_VERTEX_ID_FORMAT, 1, 1, 32, false, false }, { AIR_INSTANCE_ID_FORMAT, 1, 1, 32, false, false },
	};
	nir_builder *b = &t->b;
	const bool of_thread = t->kernel != NULL;
	const struct air_fetch *f = location < 31 ? of_thread ? &t->kernel->fetches[location] : &t->patch->fetches[location] : NULL;
	const uint32_t format = f != NULL && f->format == AIR_ANY_FORMAT ? (wants_float ? 31 : 39) : f != NULL ? f->format : 0;
	if (format == 0 || f->buffer >= 31) {
		fail(t, "the attribute %u, which the pipeline's descriptor does not describe", location);
		return NULL;
	}
	nir_def *element = of_thread ? element_of_thread(t, f, point) : t->patched != AIR_PATCH_NONE ? element_of_patch(t, f, point) : element_of_vertex(t, f);
	if (element == NULL)
		return NULL;
	nir_def *stride = f->stride == UINT32_MAX ? of_the_draw(b, (of_thread ? AIR_STRIDE_WORD : AIR_PATCH_STRIDE_WORD) + f->buffer) : nir_imm_int(b, (int)f->stride);
	nir_def *at = nir_iadd_imm(b, nir_imul(b, element, stride), f->offset);
	/* what each element's place is a multiple of, up to a word: Mesa cuts a lookup that may lie across two words (a stride that is not known is odd) */
	const unsigned multiple = ((f->offset | f->stride) & 1) != 0 ? 1 : ((f->offset | f->stride) & 3) != 0 ? 2 : 4;
	nir_def *buffer = nir_imm_int(b, (int)f->buffer);
	t->out->buffers |= 1u << f->buffer;
	/* a kernel's are read as storage, which it may write by another of its arguments afterwards */
	if (in_a_word(format)) {
		if (!wants_float) {
			fail(t, "an attribute of floats that is read as integers");
			return NULL;
		}
		nir_def *within = place_within(t, f, buffer, 4, &at);
		nir_def *word = of_thread ? nir_load_ssbo(b, 1, 32, buffer, at, .align_mul = multiple, .align_offset = 0) : attribute_numbers(t, f, at, 32, 1);
		if (within != NULL && word != NULL)
			word = nir_bcsel(b, within, word, nir_imm_int(b, 0));
		return word != NULL ? out_of_a_word(b, word, format) : NULL;
	}
	for (unsigned k = 0; k < ARRAY_SIZE(families); k++) {
		if (format < families[k].first || format >= (unsigned)families[k].first + families[k].sizes)
			continue;
		const unsigned bits = families[k].bits, count = families[k].least + format - families[k].first;
		/* (whole numbers of 8 and 16 bits are taken as floats too, as they are: 200 is 200.0) */
		const bool of_floats = families[k].is_float || families[k].normalized, whole = wants_float && !of_floats;
		if (whole ? bits == 32 : wants_float != of_floats) {
			fail(t, "an attribute read as numbers of another kind than its format has");
			return NULL;
		}
		nir_def *parts[4], *numbers = NULL;
		nir_def *within = place_within(t, f, buffer, count * bits / 8, &at);
		if (!of_thread) {
			numbers = attribute_numbers(t, f, at, bits, count);
		} else {
			for (unsigned c = 0; c < count; c++)
				parts[c] = nir_load_ssbo(b, 1, bits, buffer, nir_iadd_imm(b, at, c * bits / 8), .align_mul = MIN2(bits / 8, multiple), .align_offset = 0);
			numbers = nir_vec(b, parts, count);
		}
		if (within != NULL && numbers != NULL)
			numbers = nir_bcsel(b, within, numbers, nir_imm_zero(b, count, bits));
		if (t->failed)
			return NULL;
		const unsigned widths[4] = { bits, bits, bits, bits };
		for (unsigned c = 0; c < 4; c++) {
			if (c >= count) {
				parts[c] = wants_float ? nir_imm_float(b, c == 3) : nir_imm_int(b, c == 3);
				continue;
			}
			nir_def *v = nir_channel(b, numbers, c);
			if (families[k].is_float)
				parts[c] = bits == 32 ? v : nir_f2f32(b, v);
			else if (bits != 32)
				parts[c] = families[k].is_signed ? nir_i2i32(b, v) : nir_u2u32(b, v);
			else
				parts[c] = v;
			if (families[k].normalized)
				parts[c] = families[k].is_signed ? nir_format_snorm_to_float(b, parts[c], widths) : nir_format_unorm_to_float(b, parts[c], widths);
			if (whole)
				parts[c] = families[k].is_signed ? nir_i2f32(b, parts[c]) : nir_u2f32(b, parts[c]);
		}
		return nir_vec(b, parts, 4);
	}
	fail(t, "an attribute of a format that is not written: %u", format);
	return NULL;
}

/* The same as the function takes it: `list` is what the metadata says of it. NULL after fail(). */
static nir_def *
fetched_as(struct translator *t, LLVMValueRef *list, unsigned n, nir_def *point, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	const int at = after(list, n, "air.location_index");
	const bool truth = t->kernel == NULL && bits_of(type) == 1; /* of a whole number, the lowest bit, as argument() has it */
	if (at < 0 || (bits_of(type) != 32 && !truth) || components_of(type) > 4) {
		fail(t, "an attribute without a place, or of a type that is not written");
		return NULL;
	}
	nir_def *all = fetched(t, (unsigned)at, point, is_float(type));
	if (all == NULL)
		return NULL;
	nir_def *v = nir_trim_vector(b, all, components_of(type));
	if (truth)
		return nir_ine_imm(b, nir_iand_imm(b, v, 1), 0);
	return narrow_of(type) != 0 ? nir_iand_imm(b, v, narrow_of(type) == 8 ? 0xff : 0xffff) : v;
}

/* The number of the vertex or of the instance out of a vertex buffer, where the pipeline's descriptor says so by one of its attributes: Metal has two formats for that
 * beside its header, and the function knows nothing of it. Apple's OpenGL ES draws the instances of vertices in the program's own memory one by one, and
 * tells each its number so. NULL: there is no such attribute, or fail(). */
static nir_def *
number_from_buffer(struct translator *t, unsigned format)
{
	for (unsigned k = 0; k < AIR_PLACES && t->patched == AIR_PATCH_NONE; k++) {
		if (t->patch->fetches[k].format != format)
			continue;
		nir_def *all = fetched(t, k, NULL, false);
		return all != NULL ? nir_channel(&t->b, all, 0) : NULL;
	}
	return NULL;
}

/* The argument for control points, of a vertex function for patches or of a kernel */
static void
control_points(struct translator *t, LLVMValueRef parameter, LLVMValueRef *list, unsigned n)
{
	/* nothing comes in here: the function calls another that is not there, which control_point() stands in for */
	LLVMValueRef function[2];
	if (n < 3 || n - 3 > ARRAY_SIZE(t->point_fields) || operands(list[2], function, 2) != 2 || function[1] == NULL || !LLVMIsAFunction(function[1])) {
		fail(t, "control points without a function that gives them");
		return;
	}
	t->point_function = function[1];
	t->point_count = n - 3;
	memcpy(t->point_fields, list + 3, t->point_count * sizeof(*list));
	set(t, parameter, constant(t, LLVMGetUndef(LLVMTypeOf(parameter))));
}

/* What a vertex function for patches is told beyond an ordinary one, and what it is told otherwise: the GPU draws the points of a pattern for it,
 * once for each patch of each instance, so that its own count of vertices and instances is of something else. False: nothing of the kind. */
static bool
patch_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n)
{
	nir_builder *b = &t->b;
	LLVMTypeRef type = LLVMTypeOf(parameter);
	if (strcmp(kind, "air.patch_control_point_input") == 0) {
		control_points(t, parameter, list, n);
		return true;
	}
	if (strcmp(kind, "air.patch_input") == 0) {
		nir_def *v = fetched_as(t, list, n, NULL, type);
		if (v != NULL)
			set(t, parameter, plain(t, v));
		return true;
	}
	if (strcmp(kind, "air.position_in_patch") == 0) {
		if (!is_float(type) || bits_of(type) != 32 || components_of(type) != (t->patched == AIR_PATCH_TRIANGLE ? 3 : 2)) {
			fail(t, "a place in the patch of a type that is not written");
			return true;
		}
		nir_def *at = patch_attribute(t, &t->patch_position, AIR_PATCH_POSITION, glsl_vec2_type());
		if (t->patched == AIR_PATCH_TRIANGLE) {
			/* the third of the three adds up to 1, and is made in the same way for all: patches that share an edge have to meet there */
			const uint32_t was = b->fp_math_ctrl;
			b->fp_math_ctrl = nir_fp_no_fast_math;
			nir_def *third = nir_fsub(b, nir_fsub_imm(b, 1.0, nir_channel(b, at, 0)), nir_channel(b, at, 1));
			b->fp_math_ctrl = was;
			at = nir_vec3(b, nir_channel(b, at, 0), nir_channel(b, at, 1), third);
		}
		set(t, parameter, plain(t, at));
		return true;
	}
	const bool base = strcmp(kind, "air.base_instance") == 0;
	if (base || strcmp(kind, "air.patch_id") == 0 || strcmp(kind, "air.instance_id") == 0) {
		if (bits_of(type) != 32 || components_of(type) != 1 || is_float(type)) {
			fail(t, "a patch's %s of a type that is not written", kind);
			return true;
		}
		nir_def *v = of_the_patch(t, kind[4] == 'p' ? AIR_RECORD_PATCH : AIR_RECORD_INSTANCE);
		v = base ? nir_isub(b, v, of_the_patch(t, AIR_RECORD_STEP)) : v;
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, v, narrow_of(type) == 8 ? 0xff : 0xffff) : v));
		return true;
	}
	if (strcmp(kind, "air.vertex_id") == 0 || strcmp(kind, "air.base_vertex") == 0 || strcmp(kind, "air.vertex_input") == 0) {
		fail(t, "a function for patches with an argument of the kind %s", kind);
		return true;
	}
	return false;
}

/* The call that gives a control point: its attributes, fetched here. Metal's compiler leaves one wherever the function reads one, by a number
 * that may be worked out. What the function never takes is said to be unused, and need not be described. */
static void
control_point(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	LLVMTypeRef type = LLVMTypeOf(i);
	const bool parts = LLVMGetTypeKind(type) == LLVMStructTypeKind;
	const unsigned count = parts ? LLVMCountStructElementTypes(type) : 1;
	nir_def *point = LLVMGetNumArgOperands(i) != 0 ? number(t, LLVMGetOperand(i, 0)) : NULL;
	if (t->failed || point == NULL || point->bit_size != 32 || point->num_components != 1 || count != t->point_count) {
		fail(t, "a control point of another form than its description");
		return;
	}
	struct value *whole = rzalloc(b->shader, struct value);
	whole->kind = AGGREGATE;
	whole->count = count;
	whole->fields = rzalloc_array(b->shader, struct value *, count);
	for (unsigned k = 0; k < count; k++) {
		LLVMTypeRef one = parts ? LLVMStructGetTypeAtIndex(type, k) : type;
		LLVMValueRef list[64];
		const unsigned n = operands(t->point_fields[k], list, 64);
		nir_def *v = has(list, n, "air.arg_unused") && bits_of(one) != 0 ? nir_undef(b, components_of(one), bits_of(one)) : fetched_as(t, list, n, point, one);
		if (v == NULL)
			return;
		whole->fields[k] = plain(t, v);
	}
	set(t, i, parts ? whole : whole->fields[0]);
}

/* ---- textures and samplers, and argument buffers ---- */

/* How many places an argument takes: the second number after "air.location_index" */
static int
how_many(LLVMValueRef *list, unsigned n)
{
	for (unsigned i = 0; i + 2 < n; i++)
		if (strcmp(string_of(list[i]), "air.location_index") == 0 && list[i + 2] != NULL && LLVMIsAConstantInt(list[i + 2]))
			return (int)LLVMConstIntGetZExtValue(list[i + 2]);
	return 1;
}

/* A texture's kind from its name: "texture2d_array<float, sample>", "depth2d<float, sample>": a shape, what it holds, how it is
 * used; of an array ("array<texture2d<float, sample>, 4>") the kind of each. False: not written. */
static bool
texture_kind(const char *name, struct value *out)
{
	while (strncmp(name, "array<", 6) == 0)
		name += 6;
	unsigned length = 0;
	out->kind = TEXTURE;
	out->depth = strncmp(name, "depth", 5) == 0;
	const char *rest = strncmp(name, "texture", 7) == 0 ? name + 7 : out->depth ? name + 5 : "";
	int shape = shape_of(rest, &length);
	if (strncmp(rest, "_buffer<", 8) == 0) { /* "texture_buffer<float, read>" */
		shape = SHAPE_BUFFER;
		length = 7;
	}
	const char *holds = shape >= 0 && rest[length] == '<' ? rest + length + 1 : "";
	const char *access = strchr(holds, ',');
	const char *end = strchr(holds, '>');
	out->type = strncmp(holds, "float", 5) == 0 || strncmp(holds, "half", 4) == 0 ? nir_type_float32
		: strncmp(holds, "int", 3) == 0 || strncmp(holds, "short", 5) == 0 ? nir_type_int32
		: strncmp(holds, "uint", 4) == 0 || strncmp(holds, "ushort", 6) == 0 ? nir_type_uint32 : nir_type_invalid;
	if (shape < 0 || out->type == nir_type_invalid)
		return false;
	const char *writes = access != NULL ? strstr(access, "write") : NULL;
	out->image = writes != NULL && (end == NULL || writes < end);
	out->shape = (unsigned)shape;
	out->dimensions = shapes[shape].coords;
	return true;
}

/* What a texture of OpenCL holds, whose kind does not say it ("texture2d<unknown, read>"): how it is read or written tells, in the function or in one
 * that it is handed to. "air.read_texture_2d.s.v4i32" and its like are of integers with a sign, those with "u" of ones without. NULL: neither happens. */
const char *
holds_by_use(LLVMValueRef texture, unsigned depth)
{
	for (LLVMUseRef use = depth < 16 ? LLVMGetFirstUse(texture) : NULL; use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use), called = LLVMIsACallInst(user) ? LLVMGetCalledValue(user) : NULL;
		if (called == NULL || !LLVMIsAFunction(called))
			continue;
		size_t length = 0;
		const char *name = LLVMGetValueName2(called, &length);
		if (LLVMCountBasicBlocks(called) != 0) {
			for (unsigned k = 0; k < LLVMGetNumArgOperands(user) && k < LLVMCountParams(called); k++) {
				const char *holds = LLVMGetOperand(user, k) == texture ? holds_by_use(LLVMGetParam(called, k), depth + 1) : NULL;
				if (holds != NULL)
					return holds;
			}
		} else if (strncmp(name, "air.read_", 9) == 0 || strncmp(name, "air.sample_", 11) == 0 || strncmp(name, "air.write_", 10) == 0
			   || strncmp(name, "air.gather_", 11) == 0) {
			return strstr(name, ".s.v4i") != NULL ? "int" : strstr(name, ".u.v4i") != NULL ? "uint" : "float";
		}
	}
	return NULL;
}

/* The texture or the sampler at a place, as number `at` of the function's. NULL: refused. */
static struct value *
number_like(struct translator *t, const struct value *like, struct air_place place, unsigned at)
{
	const bool texture = like->kind == TEXTURE;
	struct air_function *out = t->out;
	if (like->image && image_format(written_format(t, at, like->type)) == PIPE_FORMAT_NONE) {
		fail(t, "a texture written in a format that is not written: %u", written_format(t, at, like->type));
		return NULL;
	}
	struct value *value = rzalloc(t->b.shader, struct value);
	*value = *like;
	value->buffer = at;
	(texture ? out->texture_places : out->sampler_places)[at] = place;
	(texture ? t->textures : t->samplers)[at] = value;
	if (texture && like->shape == SHAPE_BUFFER)
		out->textures_buffer |= 1u << at;
	if (texture && is_multisampled(like->shape))
		out->textures_ms |= 1u << at;
	if (like->image) {
		out->images |= 1u << at;
		out->textures_3d |= like->shape == SHAPE_3D ? 1u << at : 0;
		t->b.shader->info.num_images = MAX2(t->b.shader->info.num_images, at + 1);
	}
	return value;
}

/* The texture or the sampler at a place, with a number: its place in the stage's table if that is below AIR_TEXTURES, else one that no
 * place of the table has. The same again for a place that was asked for before. */
static struct value *
numbered_like(struct translator *t, const struct value *kind, struct air_place place)
{
	const struct value like = *kind;
	const bool texture = like.kind == TEXTURE;
	struct air_place *places = texture ? t->out->texture_places : t->out->sampler_places;
	struct value **all = texture ? t->textures : t->samplers;
	const unsigned most = texture ? AIR_TEXTURES : AIR_SAMPLERS;
	if (like.image && is_multisampled(like.shape)) {
		fail(t, "a texture that is written, of the kind %s, which has several samples", shape_names[like.shape]);
		return NULL;
	}
	unsigned at = 0;
	while (at < most && (all[at] == NULL || memcmp(&places[at], &place, sizeof(place)) != 0))
		at++;
	if (at < most) {
		if (all[at]->shape == like.shape && all[at]->type == like.type && all[at]->image == like.image && all[at]->depth == like.depth)
			return all[at];
		fail(t, "a texture at one place of two kinds");
		return NULL;
	}
	if (place.buffer == 0xff && place.index < most && place.level == 0) {
		at = place.index;
	} else {
		const uint32_t reserved = texture ? t->reserved : t->reserved_samplers;
		for (at = most; at > 0 && (all[at - 1] != NULL || (reserved & 1u << (at - 1)) != 0); at--)
			;
		if (at-- == 0) {
			fail(t, "more than %u %s", most, texture ? "textures" : "samplers");
			return NULL;
		}
		if (place.buffer == 0xff && place.index >= most && place.level == 0) {
			/* a place beyond the numbers: those of an array one after the other, which are asked for in order, so that the
			 * number after the last one is left free of others: from the lowest free one on */
			for (at = 0; at < most && (all[at] != NULL || (reserved & 1u << at) != 0); at++)
				;
		}
	}
	return number_like(t, &like, place, at);
}

static struct value *
numbered_value(struct translator *t, bool texture, const char *type_name, struct air_place place)
{
	struct value like = { .kind = SAMPLER };
	if (texture && !texture_kind(type_name, &like)) {
		fail(t, "a texture of the kind %s", type_name);
		return NULL;
	}
	return numbered_like(t, &like, place);
}

/* The numbers that the arguments' own places have are not for others, whatever the order in which they are asked for */
static void
reserve(struct translator *t, LLVMValueRef node)
{
	LLVMValueRef list[64];
	const unsigned n = operands(node, list, 64);
	const char *kind = n > 1 ? string_of(list[1]) : "";
	const bool texture = strcmp(kind, "air.texture") == 0;
	if (!texture && strcmp(kind, "air.sampler") != 0)
		return;
	const int at = after(list, n, "air.location_index"), count = how_many(list, n);
	for (int k = at; k >= 0 && k < at + count && k < (texture ? AIR_TEXTURES : AIR_SAMPLERS); k++)
		*(texture ? &t->reserved : &t->reserved_samplers) |= 1u << k;
}

/* Places for the buffers of a vertex function that are beyond Metal's: v3dc_keys.beyond */
static void
place_beyond(struct translator *t, LLVMValueRef *arguments, unsigned count)
{
	uint32_t taken = 1u << 31, beyond = 0;
	for (unsigned i = 0; i < count; i++) {
		LLVMValueRef list[64];
		const unsigned n = operands(arguments[i], list, 64);
		const char *kind = n > 1 ? string_of(list[1]) : "";
		const int at = strcmp(kind, "air.buffer") == 0 || strcmp(kind, "air.indirect_buffer") == 0 ? after(list, n, "air.location_index") : -1;
		if (at >= 0 && at < 31)
			taken |= 1u << at;
		else if (at >= 31 && at < 31 + (int)ARRAY_SIZE(t->out->beyond))
			beyond |= 1u << (at - 31);
	}
	for (; beyond != 0 && taken != ~0u; beyond &= beyond - 1) {
		/* (OpenGL ES has its blocks of uniforms from 0 on, twelve at most, others from 12 on, and what the vertices come from at 15 and up: from 14
		 * down, and then from the last one down, is where the fewest are) */
		const unsigned free = (~taken & 0x7fff) != 0 ? ~taken & 0x7fff : ~taken, place = 31 - __builtin_clz(free);
		taken |= 1u << place;
		t->out->beyond[__builtin_ctz(beyond)] = (uint8_t)(place + 1);
	}
}

static const struct layout *layout_of(struct translator *t, LLVMValueRef *list, unsigned n);

static struct leaf *
new_leaf(struct translator *t, struct layout *layout, uint32_t offset, unsigned family)
{
	if (layout->count == layout->room) {
		layout->room = MAX2(2 * layout->room, 16);
		layout->leaves = reralloc(t->b.shader, layout->leaves, struct leaf, layout->room);
	}
	struct leaf *leaf = &layout->leaves[layout->count++];
	memset(leaf, 0, sizeof(*leaf));
	leaf->offset = offset;
	leaf->family = family;
	return leaf;
}

/* Whether what an argument or a member of an argument buffer describes is written by fragments in the order of what is drawn */
static bool
is_ordered(LLVMValueRef *list, unsigned n)
{
	return after(list, n, "air.raster_order_group") >= 0 && !has(list, n, "air.read") && !has(list, n, "air.sample");
}

/* One member of an argument buffer's structure, `!{i32, !"air.texture", !"air.location_index", ...}`, or each of an array of them */
static void
lay_member(struct translator *t, struct layout *layout, LLVMValueRef node, uint32_t offset, unsigned family)
{
	LLVMValueRef list[64];
	const unsigned n = operands(node, list, 64);
	const char *kind = n > 1 ? string_of(list[1]) : "", *type_name = text_after(list, n, "air.arg_type_name");
	const bool array = strncmp(type_name, "array<", 6) == 0;
	const int count = array ? how_many(list, n) : 1;
	struct value like = { .kind = POINTER };
	if (strcmp(kind, "air.sampler") == 0)
		like.kind = SAMPLER;
	else if (strcmp(kind, "air.texture") == 0 && !texture_kind(type_name, &like))
		return;                 /* refused where it is used: load_pointer() finds nothing there */
	else if (strcmp(kind, "air.indirect_constant") == 0)
		return;
	for (int k = 0; k < count && k < 4096; k++) {
		struct leaf *leaf = new_leaf(t, layout, offset + 8 * k, family);
		leaf->value = like;
		leaf->ordered = is_ordered(list, n);
		if (strcmp(kind, "air.indirect_buffer") == 0)
			leaf->inner = layout_of(t, list, n);
	}
}

/* A structure's description: for each member [!"air.struct_type_info", !its own,] offset, size (of one), how many (0: no array), type,
 * name [, !"air.indirect_argument", its description or, of a structure, a number] */
static void
lay_structure(struct translator *t, struct layout *layout, LLVMValueRef node, uint32_t base, unsigned depth)
{
	const unsigned n = node != NULL && LLVMIsAMDNode(node) ? LLVMGetMDNodeNumOperands(node) : 0;
	if (n == 0 || depth > 8)
		return;
	LLVMValueRef *list = ralloc_array(t->b.shader, LLVMValueRef, n);
	LLVMGetMDNodeOperands(node, list);
	for (unsigned i = 0; i + 5 <= n && layout->count < 4096;) {
		LLVMValueRef inside = NULL, member = NULL;
		if (strcmp(string_of(list[i]), "air.struct_type_info") == 0) {
			inside = list[i + 1];
			i += 2;
			if (i + 5 > n)
				return;
		}
		if (list[i] == NULL || !LLVMIsAConstantInt(list[i]) || list[i + 1] == NULL || !LLVMIsAConstantInt(list[i + 1])
		    || list[i + 2] == NULL || !LLVMIsAConstantInt(list[i + 2]))
			return;
		const uint32_t offset = LLVMConstIntGetZExtValue(list[i]), size = LLVMConstIntGetZExtValue(list[i + 1]);
		const uint32_t count = MAX2(LLVMConstIntGetZExtValue(list[i + 2]), 1);
		i += 5;
		if (i + 1 < n && strcmp(string_of(list[i]), "air.indirect_argument") == 0) {
			member = list[i + 1];
			i += 2;
		}
		/* the elements of an array have the same families */
		const unsigned first = layout->families;
		for (uint32_t k = 0; k < count && layout->count < 4096; k++) {
			layout->families = first;
			if (inside != NULL)
				lay_structure(t, layout, inside, base + offset + k * size, depth + 1);
			else if (member != NULL && LLVMIsAMDNode(member))
				lay_member(t, layout, member, base + offset + k * size, layout->families++);
		}
	}
}

/* What is where in the argument buffer that an argument or a member describes */
static const struct layout *
layout_of(struct translator *t, LLVMValueRef *list, unsigned n)
{
	struct layout *layout = rzalloc(t->b.shader, struct layout);
	const int size = after(list, n, "air.arg_type_size");
	layout->size = size > 0 ? (uint32_t)size : 0;
	if (t->laying == 8)
		return layout;
	t->laying++;
	for (unsigned i = 0; i + 1 < n; i++) {
		if (strcmp(string_of(list[i]), "air.struct_type_info") == 0) {
			lay_structure(t, layout, list[i + 1], 0, 0);
			break;
		}
	}
	t->laying--;
	return layout;
}

/* The place of the threadgroup in the grid. A dispatch of more than the GPU counts at once is several to it, each with its first threadgroup
 * (Mesa adds it to a thread's place in the grid by itself) */
static nir_def *
group_in_grid(nir_builder *b)
{
	return nir_iadd(b, nir_load_workgroup_id(b), nir_load_base_workgroup_id(b, 32));
}

/* ---- SIMD groups and quad groups ----
 *
 * The GPU runs 16 threads at once: these are a SIMD group, and four in a row of them a quad group, the pixels of a square of two by
 * two for a fragment function. A threadgroup's threads go to its SIMD groups in the order of their index in it, and the last may have
 * fewer than 16. Apple's GPUs say of such a group the threads it could have, not those it has. */

/* What a function is told of its SIMD groups and quad groups; and, of a kernel that uses them on a grid whose edge cuts threadgroups,
 * where its threads are. NULL: something else. */
static nir_def *
lane_value(struct translator *t, const char *kind)
{
	enum what { LANE, WIDTH, GROUP, GROUPS, ALL_GROUPS, ALL_THREADS, IN_GRID, IN_THREADGROUP, INDEX, THREADS };
	static const struct { const char *name; enum what what; unsigned of; } kinds[] = {
		{ "air.thread_index_in_simdgroup", LANE, LANES }, { "air.thread_index_in_quadgroup", LANE, 4 },
		{ "air.threads_per_simdgroup", WIDTH, 0 }, { "air.thread_execution_width", WIDTH, 0 },
		{ "air.simdgroup_index_in_threadgroup", GROUP, LANES }, { "air.quadgroup_index_in_threadgroup", GROUP, 4 },
		{ "air.simdgroups_per_threadgroup", GROUPS, LANES }, { "air.quadgroups_per_threadgroup", GROUPS, 4 },
		/* of a threadgroup that no edge cuts */
		{ "air.dispatch_simdgroups_per_threadgroup", ALL_GROUPS, LANES }, { "air.dispatch_quadgroups_per_threadgroup", ALL_GROUPS, 4 },
		{ "air.dispatch_threads_per_threadgroup", ALL_THREADS, 0 },
		{ "air.thread_position_in_grid", IN_GRID, 0 }, { "air.thread_position_in_threadgroup", IN_THREADGROUP, 0 },
		{ "air.thread_index_in_threadgroup", INDEX, 0 }, { "air.threads_per_threadgroup", THREADS, 0 },
	};
	nir_builder *b = &t->b;
	unsigned k = 0;
	while (k < ARRAY_SIZE(kinds) && strcmp(kind, kinds[k].name) != 0)
		k++;
	if (k == ARRAY_SIZE(kinds))
		return NULL;
	const enum what what = kinds[k].what;
	if (what >= IN_GRID && t->place == NULL)
		return NULL;
	const mesa_shader_stage stage = b->shader->info.stage;
	if (stage != MESA_SHADER_COMPUTE && (stage != MESA_SHADER_FRAGMENT || (what != LANE && what != WIDTH)))
		return NULL;
	const unsigned of = kinds[k].of == LANES ? t->width : kinds[k].of;
	const uint16_t *size = b->shader->info.workgroup_size;
	const unsigned whole = stage == MESA_SHADER_COMPUTE ? size[0] * size[1] * size[2] : 0;
	nir_def *v = NULL;
	switch (what) {
	case LANE: v = nir_load_subgroup_invocation(b); v = of == t->width ? v : nir_iand_imm(b, v, of - 1); break;
	case WIDTH: v = nir_imm_int(b, t->told); break;
	case GROUP: v = nir_ushr_imm(b, nir_load_local_invocation_index(b), util_logbase2(of)); break;
	case GROUPS:
		if (t->count != NULL) {
			v = nir_ushr_imm(b, nir_iadd_imm(b, t->count, of - 1), util_logbase2(of));
			break;
		}
		FALLTHROUGH;
	case ALL_GROUPS: v = nir_imm_int(b, (int)((whole + of - 1) / of)); break;
	case ALL_THREADS: v = nir_imm_ivec3(b, size[0], size[1], size[2]); break;
	case IN_GRID: v = nir_iadd(b, nir_imul(b, group_in_grid(b), nir_imm_ivec3(b, size[0], size[1], size[2])), t->place); break;
	case IN_THREADGROUP: v = t->place; break;
	case INDEX: v = nir_load_local_invocation_index(b); break;
	case THREADS: v = t->threads; break;
	}
	return v;
}

static bool
lane_argument(struct translator *t, LLVMValueRef parameter, const char *kind)
{
	nir_builder *b = &t->b;
	nir_def *v = lane_value(t, kind);
	if (v == NULL)
		return false;
	LLVMTypeRef type = LLVMTypeOf(parameter);
	const unsigned wanted = components_of(type);
	if (bits_of(type) != 32 || is_float(type) || wanted > v->num_components) {
		fail(t, "a kernel's %s of a type that is not written", kind);
		return true;
	}
	v = nir_trim_vector(b, v, wanted);
	set(t, parameter, plain(t, narrow_of(type) == 0 ? v : nir_iand_imm(b, v, narrow_of(type) == 8 ? 0xff : 0xffff)));
	return true;
}

/* Whether the function's module or one linked to it names a function that begins so */
static bool
names_function(struct translator *t, const char *start)
{
	for (unsigned k = 0; k <= t->linked_count; k++) {
		LLVMModuleRef module = k == 0 ? t->module : t->linked[k - 1];
		for (LLVMValueRef f = LLVMGetFirstFunction(module); f != NULL; f = LLVMGetNextFunction(f)) {
			if (strncmp(name_of(f), start, strlen(start)) == 0)
				return true;
		}
	}
	return false;
}

/* What a variable of the module's that says of SIMD groups, and of quad groups, how they lie becomes a call of (place_call()). Not here: air.get_simdgroup_size,
 * which every kernel may ask for. */
static bool
names_places(struct translator *t, bool quads)
{
	return names_function(t, "air.get_thread_index_in_simdgroup.") || names_function(t, "air.get_simdgroup_index_in_threadgroup.")
		|| names_function(t, "air.get_simdgroups_per_threadgroup.") || names_function(t, "air.get_dispatch_simdgroups_per_threadgroup.")
		|| (quads && (names_function(t, "air.get_thread_index_in_quadgroup.") || names_function(t, "air.get_quadgroup_index_in_threadgroup.")
			      || names_function(t, "air.get_quadgroups_per_threadgroup.") || names_function(t, "air.get_dispatch_quadgroups_per_threadgroup.")));
}

/* Whether a kernel has to do with SIMD groups or quad groups: it asks which one it is in, or calls something of theirs */
static bool
names_lanes(struct translator *t, LLVMValueRef *arguments, unsigned count)
{
	for (unsigned k = 0; k < count; k++) {
		LLVMValueRef list[64];
		const unsigned n = operands(arguments[k], list, 64);
		const char *kind = n < 2 ? "" : string_of(list[1]);
		if ((strstr(kind, "simdgroup") != NULL || strstr(kind, "quadgroup") != NULL) && !has(list, n, "air.arg_unused"))
			return true;
	}
	return names_function(t, "air.simd") || names_function(t, "air.quad") || names_places(t, true);
}

static bool
is_matrix(LLVMTypeRef type)
{
	return LLVMGetTypeKind(type) == LLVMVectorTypeKind && LLVMGetVectorSize(type) == MATRIX;
}

/* How many threads the function is told that a SIMD group has. The GPU has 16, Apple's have 32, and what is written for those counts on it, whether it
 * asks or not: MPS reckons its threadgroup memory for 32 whatever a kernel is told. So 32 for every kernel that has to do with SIMD groups, and fold.c makes
 * them of two of 16; but only if whoever asks for the program can go on with such a one. A kernel that only asks for the number, and neither where it is in
 * its SIMD group nor anything that such a group does together, cannot tell whether it has it: it is told, and its threads are not folded.
 *
 * Three functions of MPS, for the statistics of pictures, name nothing of all this and count on SIMD groups of 32 all the same, and MPS makes
 * their threadgroups as large as the pipeline says that a SIMD group is: with 16 their results are wrong. So the pipeline says 32 of them, by their names. */
static void
widths_for(struct translator *t, LLVMValueRef function, LLVMValueRef *arguments, unsigned count)
{
	static const char *const counting[] = {
		"compute_final_mean_float_statistics", "compute_final_mean_variance_float_statistics", "compute_final_min_max_float_statistics",
	};
	t->told = t->width = LANES;
	if ((t->allowed & V3DC_FOLDS) == 0 || (t->allowed & V3DC_FOLDS_NONE) != 0)
		return;
	bool uses = (t->allowed & V3DC_FOLDS_ALL) != 0 || names_function(t, "air.simd") || names_places(t, false), asks = names_function(t, "air.get_simdgroup_size");
	for (unsigned k = 0; k < count; k++) {
		LLVMValueRef list[64];
		const unsigned n = operands(arguments[k], list, 64);
		const char *kind = n < 2 || has(list, n, "air.arg_unused") ? "" : string_of(list[1]);
		if (strcmp(kind, "air.threads_per_simdgroup") == 0 || strcmp(kind, "air.thread_execution_width") == 0)
			asks = true;
		else
			uses |= strstr(kind, "simdgroup") != NULL;
	}
	for (unsigned k = 0; k < ARRAY_SIZE(counting); k++)
		asks |= strcmp(name_of(function), counting[k]) == 0;
	if (uses || asks)
		t->told = 32;
	if (uses)
		t->width = 32;
}

/* Whether a thread is beyond a grid that is cut on these sides. Of a SIMD group that is all in the grid or all beyond it no lane has to be asked by itself */
static nir_def *
beyond_grid(struct translator *t, uint8_t cut)
{
	nir_builder *b = &t->b;
	nir_def *place = nir_load_global_invocation_id(b, 32), *beyond = nir_imm_false(b);
	for (unsigned k = 0; k < 3; k++) {
		if ((cut & V3DC_CUT_X << k) == 0)
			continue;
		const unsigned whole = k == 0 && (cut & V3DC_CUT_WHOLE_ROWS) != 0 ? 4 : 0;
		beyond = nir_ior(b, beyond, nir_uge(b, nir_ushr_imm(b, nir_channel(b, place, k), whole), nir_ushr_imm(b, nir_channel(b, t->grid, k), whole)));
	}
	return beyond;
}

/* The threads of a threadgroup that a grid's edge cuts, for a kernel with SIMD groups: those there are, in the order of the GPU's
 * index, so that they fill its SIMD groups from the first on. As the GPU places them there would be gaps in each. */
static void
count_threads(struct translator *t, uint8_t cut)
{
	nir_builder *b = &t->b;
	const uint16_t *size = b->shader->info.workgroup_size;
	nir_def *whole = nir_imm_ivec3(b, size[0], size[1], size[2]);
	nir_def *left = nir_umin(b, whole, nir_isub(b, t->grid, nir_imul(b, group_in_grid(b), whole))), *in_each[3];
	for (unsigned k = 0; k < 3; k++)
		in_each[k] = nir_channel(b, cut & V3DC_CUT_X << k ? left : whole, k);
	t->threads = nir_vec(b, in_each, 3);
	nir_def *x = nir_channel(b, t->threads, 0), *y = nir_channel(b, t->threads, 1), *row = nir_imul(b, x, y);
	t->count = nir_imul(b, row, nir_channel(b, t->threads, 2));
	nir_def *index = nir_load_local_invocation_index(b), *zero = nir_imm_int(b, 0), *in[3] = { index, zero, zero };
	if (size[2] != 1) {
		in[2] = nir_udiv(b, index, row);
		index = nir_isub(b, index, nir_imul(b, in[2], row));
		in[0] = index;
	}
	if (size[1] != 1) {
		in[1] = nir_udiv(b, index, x);
		in[0] = nir_isub(b, index, nir_imul(b, in[1], x));
	}
	t->place = nir_vec(b, in, 3);
}

/* A threadgroup's size: numbers, where it is known, so that everything after this counts with them: how long a row of a table is, and that a loop to the group's width has 32 rounds */
static nir_def *
group_size(nir_builder *b)
{
	const uint16_t *size = b->shader->info.workgroup_size;
	return b->shader->info.workgroup_size_variable || size[0] == 0 ? nir_load_workgroup_size(b) : nir_imm_ivec3(b, size[0], size[1], size[2]);
}

/* A kernel's places: of its thread in the grid, its threadgroup and the thread within that. Three numbers, or one; NULL: `kind` is something else */
static nir_def *
kernel_place(struct translator *t, const char *kind)
{
	static const struct { const char *name; nir_intrinsic_op op; } places[] = {
		{ "air.thread_position_in_grid", nir_intrinsic_load_global_invocation_id },
		{ "air.thread_position_in_threadgroup", nir_intrinsic_load_local_invocation_id },
		{ "air.threadgroup_position_in_grid", nir_intrinsic_load_workgroup_id },
		{ "air.threads_per_threadgroup", nir_intrinsic_load_workgroup_size },
		{ "air.threadgroups_per_grid", nir_intrinsic_load_num_workgroups },
		{ "air.thread_index_in_threadgroup", nir_intrinsic_load_local_invocation_index },
		{ "air.threads_per_grid", nir_intrinsic_load_num_workgroups },
	};
	nir_builder *b = &t->b;
	unsigned k = 0;
	while (k < ARRAY_SIZE(places) && strcmp(kind, places[k].name) != 0)
		k++;
	if (k == ARRAY_SIZE(places))
		return NULL;
	nir_def *of_mesh = mesh_place(t, kind);
	if (of_mesh != NULL)
		return of_mesh;
	const nir_intrinsic_op op = places[k].op;
	/* a group at the edge of a grid that is no multiple of the threadgroup has fewer threads, which are counted so */
	nir_def *threads = NULL;
	if (t->grid != NULL && (op == nir_intrinsic_load_local_invocation_index || op == nir_intrinsic_load_workgroup_size)) {
		nir_def *whole = group_size(b);
		threads = nir_umin(b, whole, nir_isub(b, t->grid, nir_imul(b, group_in_grid(b), whole)));
	}
	if (op == nir_intrinsic_load_local_invocation_index && threads != NULL) {
		nir_def *in = nir_load_local_invocation_id(b);
		nir_def *v = nir_iadd(b, nir_imul(b, nir_channel(b, in, 2), nir_channel(b, threads, 1)), nir_channel(b, in, 1));
		return nir_iadd(b, nir_imul(b, v, nir_channel(b, threads, 0)), nir_channel(b, in, 0));
	}
	if (op == nir_intrinsic_load_local_invocation_index)
		return nir_load_local_invocation_index(b);
	if (threads != NULL)
		return threads;
	const bool grid = strcmp(kind, "air.threads_per_grid") == 0;
	if (t->grid != NULL && grid)
		return t->grid;
	if (op == nir_intrinsic_load_workgroup_size)
		return group_size(b);
	nir_intrinsic_instr *load = nir_intrinsic_instr_create(b->shader, op);
	nir_def_init(&load->instr, &load->def, 3, 32);
	nir_builder_instr_insert(b, &load->instr);
	if (op == nir_intrinsic_load_workgroup_id)
		return nir_iadd(b, &load->def, nir_load_base_workgroup_id(b, 32));
	return grid ? nir_imul(b, &load->def, group_size(b)) : &load->def;
}

/* The region that setStageInRegion names, and 0 of each where a program names none. NULL: `kind` is something else */
static nir_def *
region_of(struct translator *t, const char *kind)
{
	const bool size = strcmp(kind, "air.stage_in_grid_size") == 0;
	nir_builder *b = &t->b;
	nir_def *v[3];
	if (!size && strcmp(kind, "air.stage_in_grid_origin") != 0)
		return NULL;
	for (unsigned k = 0; k < 3; k++) {
		v[k] = of_the_draw(b, k < 2 ? (size ? AIR_LAST_WORD : AIR_ORIGIN_WORD) + k : size ? AIR_LAST_Z_WORD : AIR_ORIGIN_Z_WORD);
		v[k] = size ? nir_iadd_imm(b, v[k], 1) : v[k];
	}
	return nir_vec(b, v, 3);
}

/* The same as variables of the module's (`thread uint3 i [[thread_position_in_grid]];`, from Metal 3.2 on), which Metal's compiler makes calls of: which
 * number, 0 to 2. In a kernel that has to do with SIMD groups and quad groups only where these have 32 threads, as those that it was written for:
 * refuse_made_for_32() looks for what a kernel counts its groups by among the arguments alone. */
static bool
place_call(struct translator *t, LLVMValueRef i, const char *name)
{
	static const struct { const char *name, *kind; } calls[] = {
		{ "air.get_global_id.i", "air.thread_position_in_grid" }, { "air.get_local_id.i", "air.thread_position_in_threadgroup" },
		{ "air.get_group_id.i", "air.threadgroup_position_in_grid" }, { "air.get_local_size.i", "air.threads_per_threadgroup" },
		{ "air.get_num_groups.i", "air.threadgroups_per_grid" }, { "air.get_local_linear_id.i", "air.thread_index_in_threadgroup" },
		{ "air.get_global_size.i", "air.threads_per_grid" }, { "air.get_dispatch_threads_per_threadgroup.i", "air.dispatch_threads_per_threadgroup" },
		{ "air.get_thread_index_in_simdgroup.i", "air.thread_index_in_simdgroup" }, { "air.get_thread_index_in_quadgroup.i", "air.thread_index_in_quadgroup" },
		{ "air.get_simdgroup_index_in_threadgroup.i", "air.simdgroup_index_in_threadgroup" },
		{ "air.get_quadgroup_index_in_threadgroup.i", "air.quadgroup_index_in_threadgroup" },
		{ "air.get_simdgroups_per_threadgroup.i", "air.simdgroups_per_threadgroup" }, { "air.get_quadgroups_per_threadgroup.i", "air.quadgroups_per_threadgroup" },
		{ "air.get_dispatch_simdgroups_per_threadgroup.i", "air.dispatch_simdgroups_per_threadgroup" },
		{ "air.get_dispatch_quadgroups_per_threadgroup.i", "air.dispatch_quadgroups_per_threadgroup" },
		{ "air.get_stage_in_grid_origin.i", "air.stage_in_grid_origin" }, { "air.get_stage_in_grid_size.i", "air.stage_in_grid_size" },
	};
	unsigned k = 0;
	while (k < ARRAY_SIZE(calls) && strncmp(name, calls[k].name, strlen(calls[k].name)) != 0)
		k++;
	if (k == ARRAY_SIZE(calls) || t->kernel == NULL || is_of_tile(t))
		return false;
	if (t->lanes && t->told != 32) {
		fail(t, "a call of %s in a kernel with SIMD groups that are not as large as Apple's", name);
		return true;
	}
	LLVMTypeRef type = LLVMTypeOf(i);
	LLVMValueRef which = LLVMGetNumArgOperands(i) != 0 ? LLVMGetOperand(i, 0) : NULL;
	nir_builder *b = &t->b;
	nir_def *v = lane_value(t, calls[k].kind) ?: kernel_place(t, calls[k].kind) ?: region_of(t, calls[k].kind);
	const unsigned at = which != NULL && LLVMIsAConstantInt(which) ? (unsigned)LLVMConstIntGetZExtValue(which) : 0;
	if (v == NULL || bits_of(type) != 32 || is_float(type) || components_of(type) != 1 || (which != NULL && !LLVMIsAConstantInt(which)) || at >= v->num_components) {
		fail(t, "a call of %s", name);
		return true;
	}
	v = nir_channel(b, v, at);
	set(t, i, plain(t, narrow_of(type) == 0 ? v : nir_iand_imm(b, v, narrow_of(type) == 8 ? 0xff : 0xffff)));
	return true;
}

/* Refuses what fragments write in the order of what is drawn (raster_order_group). To other functions the word says nothing. */
static bool
no_order(struct translator *t, bool texture)
{
	if (t->b.shader->info.stage != MESA_SHADER_FRAGMENT)
		return false;
	fail(t, "a %s that fragments write in the order of what is drawn: the GPU keeps no such order", texture ? "texture" : "buffer");
	return true;
}

/* `function`: or a variable of the module's that is bound as an argument is, see bound_outside() */
static void
argument(struct translator *t, LLVMValueRef function, LLVMValueRef node)
{
	LLVMValueRef list[64];
	const unsigned n = operands(node, list, 64);
	if (n < 2 || list[0] == NULL || !LLVMIsAConstantInt(list[0])) {
		fail(t, "an argument without a description");
		return;
	}
	const unsigned index = LLVMConstIntGetZExtValue(list[0]);
	const char *kind = string_of(list[1]);
	const bool outside = LLVMIsAGlobalVariable(function) != NULL;
	if (!outside && index >= LLVMCountParams(function)) {
		fail(t, "a description of an argument that is not there");
		return;
	}
	LLVMValueRef parameter = outside ? function : LLVMGetParam(function, index);
	LLVMTypeRef type = outside ? LLVMGlobalGetValueType(function) : LLVMTypeOf(parameter);
	nir_builder *b = &t->b;
	const bool vertex = b->shader->info.stage == MESA_SHADER_VERTEX;

	if (strcmp(kind, "air.buffer") == 0 || strcmp(kind, "air.indirect_buffer") == 0) {
		int at = after(list, n, "air.location_index");
		/* what was compiled for macOS 12 and older says it in the argument's type alone */
		int space = after(list, n, "air.address_space");
		if (space < 0 && LLVMGetTypeKind(type) == LLVMPointerTypeKind)
			space = (int)LLVMGetPointerAddressSpace(type);
		if (at >= 31 && at < 31 + (int)ARRAY_SIZE(t->out->beyond) && t->out->beyond[at - 31] != 0)
			at = t->out->beyond[at - 31] - 1;
		if (at < 0 || at >= 31) {
			fail(t, "a buffer without a place");
			return;
		}
		struct value *value = rzalloc(b->shader, struct value);
		if (strcmp(text_after(list, n, "air.arg_name"), "__global_offset_and_num_dims") == 0 && at >= 0 && at < 31)
			t->out->offsets = at + 1;
		value->kind = POINTER;
		value->buffer = at;
		value->def = nir_imm_int(b, 0);
		if (space == 3) {
			/* threadgroup memory that the encoder sets the length of */
			if (b->shader->info.stage == MESA_SHADER_FRAGMENT) {
				/* a pass's, which lasts from one draw to the next: memory like any other here */
				if (after(list, n, "air.raster_order_group") >= 0 && no_order(t, false))
					return;
				value->space = DEVICE_SPACE;
				value->address = tile_memory(t, (unsigned)at);
				t->out->threadgroup_buffers |= 1u << at;
				set(t, parameter, value);
				return;
			}
			if (t->kernel == NULL) {
				fail(t, "threadgroup memory outside a kernel");
				return;
			}
			value->space = SHARED_SPACE;
			value->def = nir_imm_int(b, (int)t->threadgroup_at[at]);
			t->out->threadgroup_buffers |= 1u << at;
		} else if (space == 1 && ((t->kernel != NULL && !is_of_tile(t)) || t->writes_buffers)) {
			/* a kernel's device memory: read and written as storage, and so is that of a vertex or fragment function
			 * that writes any. The others read theirs as uniform buffers, which costs less, and whose contents the
			 * plug-in may put into their programs. */
			if (after(list, n, "air.raster_order_group") >= 0 && no_order(t, false))
				return;
			value->space = DEVICE_SPACE;
			t->out->device_buffers |= 1u << at;
		}
		if (kind[4] == 'i')
			value->layout = layout_of(t, list, n);
		set(t, parameter, value);
		return;
	}
	if (lane_argument(t, parameter, kind) || block_argument(t, parameter, kind, list, n) || tile_argument(t, parameter, kind) || mesh_argument(t, parameter, kind, list, n)
	    || table_argument(t, parameter, kind, list, n))
		return;
	if (t->kernel != NULL && (strcmp(kind, "air.stage_in_grid_origin") == 0 || strcmp(kind, "air.stage_in_grid_size") == 0)) {
		/* the region that setStageInRegion names, 0 of each where a program names none */
		if (bits_of(type) != 32 || is_float(type) || components_of(type) > 3) {
			fail(t, "a kernel's %s of a type that is not written", kind);
			return;
		}
		nir_def *v[3], *of = region_of(t, kind);
		for (unsigned k = 0; k < components_of(type); k++) {
			v[k] = nir_channel(b, of, k);
			v[k] = narrow_of(type) != 0 ? nir_iand_imm(b, v[k], narrow_of(type) == 8 ? 0xff : 0xffff) : v[k];
		}
		set(t, parameter, plain(t, nir_vec(b, v, components_of(type))));
		return;
	}
	nir_def *own = is_of_tile(t) ? tile_place(t, kind) : t->kernel != NULL ? kernel_place(t, kind) : NULL;
	if (own != NULL && is_of_tile(t) && strcmp(kind, "air.thread_position_in_threadgroup") == 0)
		t->own_place = parameter;
	if (own != NULL) {
		const unsigned wanted = components_of(type);
		if (bits_of(type) != 32 || is_float(type) || wanted > own->num_components) {
			fail(t, "a kernel's %s of a type that is not written", kind);
			return;
		}
		set(t, parameter, plain(t, nir_trim_vector(b, own, wanted)));
		return;
	}
	if (has(list, n, "air.arg_unused")) {
		/* nothing reads it */
		if (bits_of(type) != 0)
			set(t, parameter, plain(t, nir_undef(b, components_of(type), bits_of(type))));
		else if (LLVMGetTypeKind(type) == LLVMPointerTypeKind) /* but maybe for a cast that Metal's compiler has left */
			set(t, parameter, constant(t, LLVMGetUndef(type)));
		return;
	}
	if (t->kernel != NULL && strcmp(kind, "air.stage_in") == 0) {
		nir_def *v = fetched_as(t, list, n, NULL, type);
		if (v != NULL)
			set(t, parameter, plain(t, v));
		return;
	}
	if (t->kernel != NULL && strcmp(kind, "air.patch_control_point_input") == 0) {
		control_points(t, parameter, list, n);
		return;
	}
	if (t->patched != AIR_PATCH_NONE && patch_argument(t, parameter, kind, list, n))
		return;
	if (strcmp(kind, "air.texture") == 0 || strcmp(kind, "air.sampler") == 0) {
		const bool texture = kind[4] == 't';
		const int at = after(list, n, "air.location_index");
		int count = how_many(list, n);
		const char *type_name = text_after(list, n, "air.arg_type_name");
		char known[64];
		const char *unknown = texture ? strstr(type_name, "<unknown") : NULL;
		if (unknown != NULL) {
			snprintf(known, sizeof(known), "%.*s<%s%s", (int)(unknown - type_name), type_name, holds_by_use(parameter, 0) ?: "float", unknown + 8);
			type_name = known;
		}
		if (at < 0 || at + MAX2(count, 1) > (texture ? 128 : AIR_SAMPLERS)) {
			fail(t, "a texture or a sampler at a place that is not written: %d", at);
			return;
		}
		if (texture && is_ordered(list, n) && no_order(t, true))
			return;
		if (strncmp(type_name, "array<", 6) != 0 && !outside) {
			struct value *value = numbered_value(t, texture, type_name, (struct air_place){ .buffer = 0xff, .index = (uint8_t)at });
			if (value != NULL)
				set(t, parameter, value);
			return;
		}
		/* an array of them, handed over in memory: one of its places is read as a pointer is, see load_pointer() */
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = POINTER;
		value->def = nir_imm_int(b, 0);
		value->sampler = !texture;
		if (strncmp(type_name, "array<", 6) != 0) /* outside of the functions one alone is in memory too */
			count = 1;
		value->listed = (unsigned)count;
		value->null = count <= 0;       /* an array without places: a function constant made it so */
		/* more than there are numbers for: rows in memory, whose addresses the program works out itself */
		if (texture && count > AIR_TEXTURES && (t->allowed & V3DC_TEXTURE_ROWS) != 0 && b->shader->info.stage == MESA_SHADER_COMPUTE) {
			struct value *like = rzalloc(b->shader, struct value);
			like->kind = SAMPLER;
			if (!texture_kind(type_name, like) || like->image || is_multisampled(like->shape) || like->shape == SHAPE_BUFFER || t->out->table_count != 0
			    || t->textures[AIR_ROWS] != NULL) {
				fail(t, "an array of %d textures of the kind %s", count, type_name);
				return;
			}
			t->out->table_first = (uint32_t)at;
			t->out->table_count = (uint32_t)count;
			t->reserved |= 1u << AIR_ROWS;
			like->buffer = AIR_ROWS;
			value->like = like;
			value->row = of_the_draw(b, AIR_TABLE_WORD);
			set(t, parameter, value);
			return;
		}
		for (int k = 0; k < count && !t->failed; k++) {
			const struct value *one = numbered_value(t, texture, type_name, (struct air_place){ .buffer = 0xff, .index = (uint8_t)(at + k) });
			if (one != NULL && k == 0)
				value->buffer = one->buffer;
			else if (one != NULL && one->buffer != value->buffer + k)
				fail(t, "an array of textures without numbers one after the other");
		}
		set(t, parameter, value);
		return;
	}
	if (vertex && (strcmp(kind, "air.vertex_id") == 0 || strcmp(kind, "air.instance_id") == 0) && bits_of(type) == 32
	    && components_of(type) == 1 && !is_float(type)) {
		/* the vertex's number, with the draw's first vertex or base vertex in it, or the instance's with the base
		 * instance; cut to the width the function reads */
		nir_def *id = number_from_buffer(t, kind[4] == 'v' ? AIR_VERTEX_ID_FORMAT : AIR_INSTANCE_ID_FORMAT);
		if (t->failed)
			return;
		if (id == NULL)
			id = kind[4] == 'v' ? t->vertex_number ?: nir_load_vertex_id(b) : nir_iadd(b, nir_load_instance_id(b), nir_load_base_instance(b));
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, id, narrow_of(type) == 8 ? 0xff : 0xffff) : id));
		return;
	}
	if (vertex && strcmp(kind, "air.base_instance") == 0 && bits_of(type) == 32 && components_of(type) == 1 && !is_float(type)) {
		nir_def *base = nir_load_base_instance(b);
		t->out->asks_base_instance = true;
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, base, narrow_of(type) == 8 ? 0xff : 0xffff) : base));
		return;
	}
	/* what a draw adds to its indices, or its first vertex; the plug-in says it, since the GPU has it in air.vertex_id alone */
	if (vertex && strcmp(kind, "air.base_vertex") == 0 && bits_of(type) == 32 && components_of(type) == 1 && !is_float(type)) {
		nir_def *base = of_the_draw(b, AIR_BASE_VERTEX_WORD);
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, base, narrow_of(type) == 8 ? 0xff : 0xffff) : base));
		return;
	}
	/* Vertex amplification: the plug-in draws once for each view. A pipeline that is for one view alone has it as number 0. */
	if (t->kernel == NULL && (strcmp(kind, "air.amplification_id") == 0 || strcmp(kind, "air.amplification_count") == 0) && bits_of(type) == 32
	    && components_of(type) == 1 && !is_float(type)) {
		const bool count = strcmp(kind, "air.amplification_count") == 0;
		nir_def *value = t->thrown & AIR_VIEWS ? of_the_draw(b, count ? AIR_VIEWS_WORD : AIR_VIEW_WORD) : nir_imm_int(b, count);
		set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, value, narrow_of(type) == 8 ? 0xff : 0xffff) : value));
		return;
	}
	/* The layer and the viewport of the fragment's primitive, from its vertices (result()): 0 where the vertex function gives none */
	if (!vertex && (strcmp(kind, "air.render_target_array_index") == 0 || strcmp(kind, "air.viewport_array_index") == 0) && bits_of(type) == 32
	    && components_of(type) == 1 && !is_float(type)) {
		if (t->vertex != NULL && !hands_on(t->vertex, kind)) {
			const unsigned word = strcmp(kind, "air.viewport_array_index") == 0 ? AIR_VIEW_VIEWPORT_WORD : AIR_VIEW_LAYER_WORD;
			set(t, parameter, plain(t, t->thrown & AIR_VIEWS ? of_the_draw(b, word) : nir_imm_int(b, 0)));
			return;
		}
		const int at = linked(t, kind);
		if (at < 0)
			return;
		nir_variable *index = nir_create_variable_with_location(b->shader, nir_var_shader_in, at, glsl_int_type());
		index->data.interpolation = INTERP_MODE_FLAT;
		set(t, parameter, plain(t, nir_load_var(b, index)));
		return;
	}
	/* The primitive's number, which the GPU hands a program that asks for it before what the vertices hand on */
	if (!vertex && strcmp(kind, "air.primitive_id") == 0 && bits_of(type) == 32 && components_of(type) == 1 && !is_float(type)) {
		/* (of a patch, whose triangles the GPU would count, the vertices hand on the patch's) */
		const int place = (t->thrown & AIR_PATCHES) != 0 || (t->vertex != NULL && hands_on(t->vertex, AIR_PRIMITIVE_NAME)) ? linked(t, AIR_PRIMITIVE_NAME) : VARYING_SLOT_PRIMITIVE_ID;
		if (place < 0)
			return;
		nir_variable *number = nir_create_variable_with_location(b->shader, nir_var_shader_in, place, glsl_int_type());
		number->data.interpolation = INTERP_MODE_FLAT;
		set(t, parameter, plain(t, nir_load_var(b, number)));
		return;
	}
	if (!vertex && strcmp(kind, "air.barycentric_coord") == 0) {
		nir_def *place = place_in_primitive(t, list, n, type);
		if (place != NULL)
			set(t, parameter, plain(t, place));
		return;
	}
	/* Fragments run in quads of 2 x 2 pixels at even places */
	if (!vertex && strcmp(kind, "air.thread_index_in_quadgroup") == 0 && bits_of(type) == 32 && components_of(type) == 1 && !is_float(type)) {
		nir_variable *place = nir_create_variable_with_location(b->shader, nir_var_shader_in, VARYING_SLOT_POS, glsl_vec4_type());
		nir_def *at = nir_iand_imm(b, nir_f2u32(b, nir_trim_vector(b, nir_load_var(b, place), 2)), 1);
		set(t, parameter, plain(t, nir_iadd(b, nir_channel(b, at, 0), nir_ishl_imm(b, nir_channel(b, at, 1), 1))));
		return;
	}
	/* what the GPU says of the fragment itself: whether its primitive faces the viewer, its sample's number, the samples it
	 * covers. Bools are 1 bit in NIR as in LLVM. A function that asks for its sample's number runs for each sample. */
	if (!vertex && strcmp(kind, "air.front_facing") == 0 && bits_of(type) == 1 && components_of(type) == 1) {
		set(t, parameter, plain(t, nir_load_front_face(b, 1)));
		return;
	}
	if (!vertex && (strcmp(kind, "air.sample_id") == 0 || strcmp(kind, "air.sample_mask_in") == 0) && bits_of(type) == 32
	    && components_of(type) == 1 && !is_float(type)) {
		if (has(list, n, "air.post_depth_coverage")) {
			fail(t, "the samples that are covered after the depth test");
			return;
		}
		b->shader->info.fs.uses_sample_shading |= kind[11] == 'i';
		set(t, parameter, plain(t, kind[11] == 'i' ? nir_load_sample_id(b) : nir_load_sample_mask_in(b)));
		return;
	}
	if (!vertex && strcmp(kind, "air.fragment_input") == 0 && LLVMGetTypeKind(type) == LLVMPointerTypeKind && n > 2) {
		/* Metal's interpolant<>: the function says itself where in the pixel it takes the input, see interpolated() */
		const char *made = text_after(list, n, "air.arg_type_name");
		const unsigned length = strlen(made), last = length != 0 ? (unsigned)(made[length - 1] - '0') : 0, count = last >= 2 && last <= 4 ? last : 1;
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = INTERPOLANT;
		if (LLVMGetFirstUse(parameter) != NULL) {
			const int at = linked(t, string_of(list[2]));
			if (at < 0)
				return;
			value->variable = nir_create_variable_with_location(b->shader, nir_var_shader_in, at, glsl_vec_type(count));
			value->variable->data.interpolation = has(list, n, "air.no_perspective") ? INTERP_MODE_NOPERSPECTIVE : INTERP_MODE_SMOOTH;
		}
		set(t, parameter, value);
		return;
	}
	/* numbers of 8 and 16 bits as bits_of() says, whatever was above their own bits (a sign) cut off */
	const bool attribute = vertex && strcmp(kind, "air.vertex_input") == 0;
	const bool truth = bits_of(type) == 1 && components_of(type) <= 4 && (attribute || (!vertex && strcmp(kind, "air.fragment_input") == 0));
	const struct glsl_type *as = truth ? glsl_ivec_type(components_of(type)) : type_for(type); /* a truth is handed on as 0 or 1, see result() */
	if (as == NULL) {
		fail(t, "an argument %s of a type that is not written", kind);
		return;
	}
	nir_variable *variable = NULL;
	if (attribute) {
		const int place = after(list, n, "air.location_index");
		if (place < 0 || place >= AIR_PLACES) {
			fail(t, "an attribute without a place");
			return;
		}
		const unsigned at = t->slots[place]; /* its number to the GPU */
		if (at == AIR_FETCHED) {
			nir_def *v = fetched_as(t, list, n, NULL, type);
			if (v != NULL)
				set(t, parameter, plain(t, v));
			return;
		}
		t->out->attributes |= 1u << at;
		if (t->packed != NULL && t->packed[place] != 0) {
			/* a word that the GPU does not take apart; it does bytes, whose order is another here */
			if (!is_float(type)) {
				fail(t, "an attribute of floats that is read as integers");
				return;
			}
			nir_variable *word = nir_create_variable_with_location(b->shader, nir_var_shader_in, VERT_ATTRIB_GENERIC0 + at, glsl_uint_type());
			set(t, parameter, plain(t, nir_trim_vector(b, out_of_a_word(b, nir_load_var(b, word), t->packed[place]), components_of(type))));
			return;
		}
		t->out->float_attributes |= is_float(type) ? 1u << at : 0;
		variable = nir_create_variable_with_location(b->shader, nir_var_shader_in, VERT_ATTRIB_GENERIC0 + at, as);
	} else if (!vertex && strcmp(kind, "air.fragment_input") == 0 && n > 2) {
		if (t->vertex != NULL && !hands_on(t->vertex, string_of(list[2])) && LLVMGetFirstUse(parameter) == NULL) {
			/* Metal refuses a pair of functions only for what the fragment function takes, not for what it names */
			set(t, parameter, plain(t, nir_undef(b, components_of(type), bits_of(type))));
			return;
		}
		const int at = linked(t, string_of(list[2]));
		if (at < 0)
			return;
		variable = nir_create_variable_with_location(b->shader, nir_var_shader_in, at, as);
		variable->data.interpolation = has(list, n, "air.flat") ? INTERP_MODE_FLAT
			: has(list, n, "air.no_perspective") ? INTERP_MODE_NOPERSPECTIVE : INTERP_MODE_SMOOTH;
		/* where it is taken makes a difference in a pass of four samples a pixel alone. One that is taken at each sample makes
		 * the function run for each. */
		variable->data.centroid = has(list, n, "air.centroid");
		variable->data.sample = has(list, n, "air.sample");
		b->shader->info.fs.uses_sample_shading |= variable->data.sample;
	} else if (!vertex && strcmp(kind, "air.position") == 0) {
		variable = nir_create_variable_with_location(b->shader, nir_var_shader_in, VARYING_SLOT_POS, glsl_vec4_type());
	} else if (!vertex && strcmp(kind, "air.render_target") == 0 && n > 2 && list[2] != NULL && LLVMIsAConstantInt(list[2]) && as != NULL) {
		const unsigned target = LLVMConstIntGetZExtValue(list[2]);
		variable = target < 8 ? target_variable(t, target, as) : NULL;
		if (variable == NULL) {
			fail(t, "what is in colour attachment %u, read as another type than it is written, or not the first", target);
			return;
		}
		variable->data.fb_fetch_output = true;
		b->shader->info.fs.uses_fbfetch_output = true;
		b->shader->info.fs.uses_sample_shading = true; /* in a pass of four samples each has its own colour, and gets its own */
		b->shader->info.outputs_read |= BITFIELD64_BIT(FRAG_RESULT_DATA0 + target);
	} else if (!vertex && strcmp(kind, "air.point_coord") == 0 && as == glsl_vec_type(2)) {
		/* where in a point the fragment is; the GPU gives nothing of use for other primitives, as Metal says */
		variable = nir_create_variable_with_location(b->shader, nir_var_shader_in, VARYING_SLOT_PNTC, as);
	} else {
		fail(t, "an argument of the kind %s", kind);
		return;
	}
	nir_def *value = nir_load_var(b, variable);
	if (variable->data.fb_fetch_output)
		value = nir_trim_vector(b, value, components_of(type));
	if (truth) /* of an attribute, a whole number, Metal takes the lowest bit */
		value = nir_ine_imm(b, attribute ? nir_iand_imm(b, value, 1) : value, 0);
	if (variable->data.location == VARYING_SLOT_PNTC && !vertex) /* down in Metal, up in the GPU */
		value = nir_vec2(b, nir_channel(b, value, 0), nir_fsub_imm(b, 1.0, nir_channel(b, value, 1)));
	set(t, parameter, plain(t, narrow_of(type) != 0 ? nir_iand_imm(b, value, narrow_of(type) == 8 ? 0xff : 0xffff) : value));
}

/* Arguments that stand outside of the functions, as Metal has them from version 3.2 on: `constant float4 *constant g [[buffer(3)]];`. Each is a variable
 * of the module's without contents, and a line of !air.global_bindings, !{!"air.global_binding", ptr @g, !{i32 -1, !"air.buffer", ...}}, says what it
 * is as of an argument. Those that the module names are in `found`, two each: the variable, and what is said of it. Returns how many. */
enum { MOST_BOUND = 256 };
static unsigned
find_outside(struct translator *t, LLVMValueRef found[MOST_BOUND][2])
{
	LLVMValueRef lines[MOST_BOUND], parts[8];
	const unsigned count = LLVMGetNamedMetadataNumOperands(t->module, "air.global_bindings");
	unsigned kept = 0;
	if (count > MOST_BOUND) {
		fail(t, "%u arguments outside of the functions", count);
		return 0;
	}
	LLVMGetNamedMetadataOperands(t->module, "air.global_bindings", lines);
	for (unsigned k = 0; k < count; k++) {
		/* (what a function does not name it does not have bound, and its line may have lost the variable) */
		if (operands(lines[k], parts, 8) != 3 || parts[1] == NULL || !LLVMIsAGlobalVariable(parts[1]) || parts[2] == NULL || LLVMGetFirstUse(parts[1]) == NULL)
			continue;
		found[kept][0] = parts[1];
		found[kept++][1] = parts[2];
	}
	return kept;
}

/* What such a variable is for the function, which loads the argument from it: textures and samplers are in memory as those of an array among the
 * arguments are; a pointer is taken as it is */
static void
bound_outside(struct translator *t, LLVMValueRef variable, LLVMValueRef node)
{
	argument(t, variable, node);
	const struct hash_entry *entry = t->failed ? NULL : _mesa_hash_table_search(t->values, variable);
	struct value *bound = entry != NULL ? entry->data : NULL;
	if (bound == NULL || bound->kind != POINTER || (bound->listed == 0 && LLVMGetTypeKind(LLVMGlobalGetValueType(variable)) != LLVMPointerTypeKind)) {
		fail(t, "an argument outside of the functions of a kind that is not written: %s", name_of(variable));
		return;
	}
	struct value *value = bound;
	if (bound->listed == 0) {
		value = rzalloc(t->b.shader, struct value);
		value->kind = OUTSIDE;
		value->fields = ralloc(t->b.shader, struct value *);
		value->fields[0] = bound;
	}
	set_global(t, variable, value);
}

static void
result(struct translator *t, LLVMValueRef node, LLVMTypeRef type)
{
	LLVMValueRef list[64];
	const unsigned n = operands(node, list, 64);
	const char *kind = n > 0 ? string_of(list[0]) : "";
	nir_builder *b = &t->b;
	const bool vertex = b->shader->info.stage == MESA_SHADER_VERTEX;
	const struct glsl_type *as = vertex && bits_of(type) == 1 && strcmp(kind, "air.vertex_output") == 0 ? glsl_ivec_type(components_of(type)) : type_for(type);
	int at = -1;
	if (vertex && strcmp(kind, "air.clip_distance") == 0 && t->results < AIR_RESULTS) {
		/* one distance, an array of them, or four in a vector, as Apple's OpenGL ES has them, of which some are given no value: these
		 * are 0, which cuts nothing (nir_lower_undef_to_zero). They are handed on as other values are: the fragment program leaves
		 * out what is beyond a plane (cut_off() in pipeline.c), since this GPU cuts primitives off at none of the function's */
		const bool array = LLVMGetTypeKind(type) == LLVMArrayTypeKind;
		const unsigned count = array ? (unsigned)LLVMGetArrayLength2(type) : components_of(type);
		LLVMTypeRef one = array ? LLVMGetElementType(type) : type;
		if (!is_float(one) || (array && components_of(one) != 1) || bits_of(one) != 32 || count == 0 || t->clip_count + count > AIR_CLIPS) {
			fail(t, "a result %s of a type that is not written", kind);
			return;
		}
		/* OpenGL ES numbers its vectors: the second one begins with the fifth plane */
		const int first = n > 1 && list[1] != NULL && LLVMIsAConstantInt(list[1]) && LLVMConstIntGetZExtValue(list[1]) < 2 ? 4 * (int)LLVMConstIntGetZExtValue(list[1]) : -1;
		for (unsigned k = 0; k < count; k++) {
			char name[AIR_NAME];
			if (first >= 0)
				snprintf(name, sizeof(name), AIR_CLIP_NAME "%c%u", AIR_CLIP_KNOWN, (unsigned)first + k);
			else
				snprintf(name, sizeof(name), AIR_CLIP_NAME "%u", t->clip_count);
			const int place = linked(t, name);
			if (place < 0)
				return;
			t->clips[t->clip_count++] = nir_create_variable_with_location(b->shader, nir_var_shader_out, place, glsl_float_type());
		}
		t->result[t->results++] = NULL;
		return;
	}
	if (vertex && strcmp(kind, "air.vertex_output") == 0 && bits_of(type) == 1 && components_of(type) <= 4)
		as = glsl_ivec_type(components_of(type)); /* truths, of which leave() makes 0 and 1 */
	if (!vertex && strcmp(kind, "air.imageblock_data") == 0 && (t->allowed & V3DC_TILE_DATA) != 0) {
		tile_result(t, node, type);
		return;
	}
	if (block_argument(t, NULL, kind, list, n))
		return;
	if (as == NULL || t->results == AIR_RESULTS) {
		fail(t, "a result %s of a type that is not written", kind);
		return;
	}
	if (vertex && strcmp(kind, "air.position") == 0 && as == glsl_vec4_type()) {
		at = VARYING_SLOT_POS;
		t->position = (int)t->results;
	} else if (vertex && (strcmp(kind, "air.render_target_array_index") == 0 || strcmp(kind, "air.viewport_array_index") == 0) && as == glsl_int_type()) {
		/* for a fragment function that asks for it, and for leave(), which says what else becomes of it */
		at = linked(t, kind);
		*(kind[4] == 'r' ? &t->layer : &t->viewport) = (int)t->results;
		t->result_mask[t->results] = narrow_of(type);
	} else if (vertex && strcmp(kind, "air.point_size") == 0) {
		at = VARYING_SLOT_PSIZ;
	} else if (vertex && strcmp(kind, "air.vertex_output") == 0 && n > 1) {
		at = linked(t, string_of(list[1]));
	} else if (!vertex && strcmp(kind, "air.depth") == 0 && as == glsl_float_type()) {
		/* "air.depth_qualifier" says whether it is only ever more or less than the depth of the primitive: the GPU tests the
		 * depth after the fragment's program in any case here */
		at = FRAG_RESULT_DEPTH;
	} else if (!vertex && strcmp(kind, "air.sample_mask") == 0 && as == glsl_int_type()) {
		at = FRAG_RESULT_SAMPLE_MASK;
	} else if (!vertex && strcmp(kind, "air.stencil") == 0 && as == glsl_int_type()) {
		at = FRAG_RESULT_STENCIL;
		t->out->writes_stencil = true;
	} else if (!vertex && strcmp(kind, "air.render_target") == 0 && n > 2 && list[1] != NULL && LLVMIsAConstantInt(list[1])) {
		const unsigned target = LLVMConstIntGetZExtValue(list[1]);
		const bool second = list[2] != NULL && LLVMIsAConstantInt(list[2]) && LLVMConstIntGetZExtValue(list[2]) != 0;
		if (target >= 8) {
			fail(t, "a colour for attachment %u", target);
			return;
		}
		/* "short2", "char4": the GPU takes a number of 32 bits for an attachment of integers, with its sign */
		const char *named = text_after(list, n, "air.arg_type_name");
		t->result_sign[t->results] = strncmp(named, "short", 5) == 0 || strncmp(named, "char", 4) == 0 ? narrow_of(type) : 0;
		if (second) {
			/* the second colour of blending: Mesa's lowering of blending finds it by its index and takes it out */
			nir_variable *colour = nir_create_variable_with_location(b->shader, nir_var_shader_out, FRAG_RESULT_DATA0 + target, as);
			colour->data.index = 1;
			t->out->second_colours |= 1u << target;
			t->result[t->results++] = colour;
			return;
		}
		t->out->render_targets |= 1u << target;
		t->out->half_targets |= is_half(type) ? 1u << target : 0;
		t->result[t->results] = target_variable(t, target, as);
		if (t->result[t->results] == NULL)
			fail(t, "a colour for attachment %u of another type than the function reads it as", target);
		else
			t->results++;
		return;
	} else {
		fail(t, "a result of the kind %s", kind);
	}
	if (at < 0)
		return;
	t->result[t->results++] = nir_create_variable_with_location(b->shader, nir_var_shader_out, at, as);
}

/* ---- instructions ---- */

/* How many bytes a value of the type takes in a buffer, with the gap after it, and what its address is a multiple of. This is
 * the layout that every module of Metal's names (e-p:64:64:64-i8:8:8-...-v96:128:128-v128:128:128...): a number is aligned to
 * its size, a vector to its size made a power of two, and neither is asked of LLVM, whose library for that brings the whole of
 * its code generators along. 0: a type that is not written. */
uint64_t
size_of(LLVMTypeRef type, uint64_t *alignment)
{
	uint64_t bytes = 0, align = 1;
	switch (LLVMGetTypeKind(type)) {
	case LLVMHalfTypeKind: case LLVMBFloatTypeKind: bytes = align = 2; break;
	case LLVMFloatTypeKind: bytes = align = 4; break;
	case LLVMDoubleTypeKind: case LLVMPointerTypeKind: bytes = align = 8; break;
	case LLVMIntegerTypeKind:
		bytes = (LLVMGetIntTypeWidth(type) + 7) / 8;
		if (bytes != 1 && bytes != 2 && bytes != 4 && bytes != 8)
			return 0;
		align = bytes;
		break;
	case LLVMVectorTypeKind: {
		uint64_t inner;
		const uint64_t all = size_of(LLVMGetElementType(type), &inner) * LLVMGetVectorSize(type);
		if (all == 0 || all > (LLVMGetVectorSize(type) == MATRIX ? 256 : 128))
			return 0;
		for (align = 1; align < all; align *= 2)
			;
		bytes = align;
		break;
	}
	case LLVMArrayTypeKind:
		bytes = size_of(LLVMGetElementType(type), &align) * LLVMGetArrayLength2(type);
		break;
	case LLVMStructTypeKind: {
		const unsigned n = LLVMCountStructElementTypes(type);
		const bool packed = LLVMIsPackedStruct(type);
		for (unsigned i = 0; i < n; i++) {
			uint64_t inner;
			const uint64_t part = size_of(LLVMStructGetTypeAtIndex(type, i), &inner);
			if (part == 0)
				return 0;
			if (!packed) {
				bytes = (bytes + inner - 1) / inner * inner;
				align = inner > align ? inner : align;
			}
			bytes += part;
		}
		bytes = (bytes + align - 1) / align * align;
		break;
	}
	default:
		return 0;
	}
	if (alignment != NULL)
		*alignment = align;
	return bytes;
}

/* Where a part of a structure begins, in bytes */
uint64_t
offset_in(LLVMTypeRef type, unsigned field)
{
	const bool packed = LLVMIsPackedStruct(type);
	uint64_t bytes = 0;
	for (unsigned i = 0; i <= field; i++) {
		uint64_t inner = 1;
		const uint64_t part = size_of(LLVMStructGetTypeAtIndex(type, i), &inner);
		if (!packed && inner != 0)
			bytes = (bytes + inner - 1) / inner * inner;
		if (i < field)
			bytes += part;
	}
	return bytes;
}

/* The bytes that a getelementptr adds to its pointer */
nir_def *
offset_of(struct translator *t, LLVMValueRef instruction)
{
	nir_builder *b = &t->b;
	LLVMTypeRef type = LLVMGetGEPSourceElementType(instruction);
	nir_def *bytes = nir_imm_int(b, 0);
	const unsigned n = LLVMGetNumOperands(instruction);
	for (unsigned i = 1; i < n; i++) {
		LLVMValueRef index = LLVMGetOperand(instruction, i);
		if (i > 1 && LLVMGetTypeKind(type) == LLVMStructTypeKind) {
			if (!LLVMIsAConstantInt(index)) {
				fail(t, "a part of a structure chosen while running");
				return bytes;
			}
			const unsigned field = LLVMConstIntGetZExtValue(index);
			if (field >= LLVMCountStructElementTypes(type) || size_of(type, NULL) == 0) {
				fail(t, "a structure in a buffer with a part of a type that is not written");
				return bytes;
			}
			bytes = nir_iadd_imm(b, bytes, offset_in(type, field));
			type = LLVMStructGetTypeAtIndex(type, field);
			continue;
		}
		if (i > 1) {
			if (LLVMGetTypeKind(type) != LLVMArrayTypeKind && LLVMGetTypeKind(type) != LLVMVectorTypeKind) {
				fail(t, "a step into something that has no parts");
				return bytes;
			}
			type = LLVMGetElementType(type);
		}
		const uint64_t size = size_of(type, NULL);
		if (size == 0) {
			fail(t, "a step over a type in a buffer that is not written");
			return bytes;
		}
		if (LLVMIsAConstantInt(index)) {
			bytes = nir_iadd_imm(b, bytes, (int64_t)LLVMConstIntGetSExtValue(index) * (int64_t)size);
		} else {
			/* counted in 32 bits, as the GPU's addresses are, whatever the type of the index */
			nir_def *by = with_sign(t, number(t, index), LLVMTypeOf(index));
			if (t->failed || by->num_components != 1 || by->bit_size == 1) {
				fail(t, "a place in a buffer that is not counted by an integer");
				return bytes;
			}
			bytes = nir_iadd(b, bytes, nir_imul_imm(b, resize(t, by, 32, false), size));
		}
	}
	return bytes;
}

/* Whether a type has a pointer in it, which textures and samplers are too */
bool
has_pointers(LLVMTypeRef type)
{
	const LLVMTypeKind kind = LLVMGetTypeKind(type);
	if (kind == LLVMArrayTypeKind)
		return has_pointers(LLVMGetElementType(type));
	bool has = kind == LLVMPointerTypeKind;
	for (unsigned k = 0; kind == LLVMStructTypeKind && k < LLVMCountStructElementTypes(type) && !has; k++)
		has = has_pointers(LLVMStructGetTypeAtIndex(type, k));
	return has;
}

/* LLVM's type of a union is that of its largest member, and says nothing of the others */
static bool
is_union(LLVMTypeRef type)
{
	const char *name = LLVMGetTypeKind(type) == LLVMStructTypeKind ? LLVMGetStructName(type) : NULL;
	return name != NULL && strncmp(name, "union.", 6) == 0;
}

/* Whether a type has a pointer in it, or a union, which may have one */
static bool
may_have_pointers(LLVMTypeRef type)
{
	const LLVMTypeKind kind = LLVMGetTypeKind(type);
	if (kind == LLVMArrayTypeKind)
		return may_have_pointers(LLVMGetElementType(type));
	bool may = kind == LLVMPointerTypeKind || is_union(type);
	for (unsigned k = 0; kind == LLVMStructTypeKind && k < LLVMCountStructElementTypes(type) && !may; k++)
		may = may_have_pointers(LLVMStructGetTypeAtIndex(type, k));
	return may;
}

/* A step into an argument buffer: which part of where it leads is known now (struct value) */
static void
step_in(struct translator *t, LLVMValueRef instruction, struct value *value)
{
	LLVMTypeRef type = LLVMGetGEPSourceElementType(instruction);
	const unsigned n = LLVMGetNumOperands(instruction);
	for (unsigned i = 1; i < n; i++) {
		LLVMValueRef index = LLVMGetOperand(instruction, i);
		if (i > 1 && LLVMGetTypeKind(type) == LLVMStructTypeKind) {
			const unsigned field = LLVMConstIntGetZExtValue(index);
			value->fixed += offset_in(type, field);
			type = LLVMStructGetTypeAtIndex(type, field);
			continue;
		}
		if (i > 1)
			type = LLVMGetElementType(type);
		const uint64_t size = size_of(type, NULL);
		if (LLVMIsAConstantInt(index)) {
			const int64_t by = LLVMConstIntGetSExtValue(index) * (int64_t)size;
			value->fixed += by;
			value->spread |= value->moved && by < 0;        /* back from a place that is not known: to which, neither */
		} else {
			value->index = value->moved ? NULL : index;
			value->step = size;
			value->moved = true;
			value->spread |= i == 1 && size >= value->layout->size;
			value->loose |= !has_pointers(type);
		}
	}
}

/* The word of memory of the function's own that byte `at` is in. A place that is known now is given as a number: Mesa takes a sum of
 * constants for a place chosen while running, and keeps the whole variable in memory for it, where every store costs a write. */
static nir_deref_instr *
memory_deref(struct translator *t, nir_variable *memory, nir_def *at)
{
	nir_builder *b = &t->b;
	uint64_t known = 0;
	nir_def *word = known_number(at, &known) ? nir_imm_int(b, (int)((uint32_t)known >> 2)) : nir_ushr_imm(b, at, 2);
	return nir_build_deref_array(b, nir_build_deref_var(b, memory), word);
}

static nir_def *
memory_word(struct translator *t, nir_variable *memory, nir_def *at)
{
	return nir_load_deref(&t->b, memory_deref(t, memory, at));
}


/* Whether a number may lie across what the GPU reads and writes at once: in packed structures, whose parts are where the last one ends */
static bool
is_apart(const struct translator *t, LLVMTypeRef element)
{
	const unsigned part = is_short_float(element) ? 16 : narrow_of(element);
	return t->aligned != 0 && t->aligned < (part != 0 ? part / 8 : bits_of(element) == 1 ? 1 : 4);
}

/* A load of such numbers */
static nir_def *
load_apart(struct translator *t, const struct value *pointer, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	LLVMContextRef context = LLVMGetModuleContext(t->module);
	LLVMTypeRef element = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetElementType(type) : type;
	const unsigned part = is_short_float(element) ? 16 : narrow_of(element), bytes = part != 0 ? part / 8 : 4, piece = t->aligned;
	/* (where a buffer starts is not known to the function: it may be anywhere too) */
	const bool words = bytes == 4 && (pointer->variable != NULL || pointer->address != NULL || pointer->space != DEVICE_SPACE);
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	t->aligned = 0;
	for (unsigned k = 0; k < parts_of(type) && !t->failed; k++) {
		struct value place = *pointer;
		nir_def *at = nir_iadd_imm(b, pointer->def, k * bytes), *bits = NULL;
		if (words) {
			/* the words that its first and its last byte are in; if that is one word, it is all of it, and moved by nothing */
			nir_def *odd = nir_iand_imm(b, pointer->address != NULL ? nir_iadd(b, pointer->address, at) : at, 3);
			nir_def *by = nir_ishl_imm(b, odd, 3);
			place.def = nir_isub(b, at, odd);
			nir_def *first = load(t, &place, LLVMInt32TypeInContext(context));
			place.def = nir_iadd(b, at, nir_iand_imm(b, nir_ineg(b, odd), 3));
			nir_def *last = load(t, &place, LLVMInt32TypeInContext(context));
			bits = nir_ior(b, nir_ushr(b, first, by), nir_ishl(b, last, nir_iand_imm(b, nir_ineg(b, by), 31)));
		} else {
			for (unsigned n = 0; n < bytes; n += piece) {
				place.def = nir_iadd_imm(b, at, n);
				nir_def *some = nir_ishl_imm(b, load(t, &place, LLVMIntTypeInContext(context, 8 * piece)), 8 * n);
				bits = bits == NULL ? some : nir_ior(b, bits, some);
			}
		}
		parts[k] = part == 0 ? bits : is_short_float(element) ? short_float_of(t, bits, element) : cut(t, bits, part);
	}
	t->aligned = piece;
	return t->failed ? nir_undef(b, parts_of(type), 32) : vector_of(t, parts, parts_of(type));
}

/* And a store of them, in pieces that lie across nothing */
static void
store_apart(struct translator *t, const struct value *pointer, nir_def *value, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	LLVMTypeRef element = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetElementType(type) : type;
	const unsigned part = is_short_float(element) ? 16 : narrow_of(element), bytes = part != 0 ? part / 8 : 4, piece = t->aligned;
	const bool pairs = value->bit_size == 64;       /* two words each, the low one first */
	LLVMTypeRef less = LLVMIntTypeInContext(LLVMGetModuleContext(t->module), 8 * piece);
	t->aligned = 0;
	for (unsigned k = 0; k < parts_of(type) * (pairs ? 2 : 1) && !t->failed; k++) {
		nir_def *v = nir_channel(b, value, pairs ? k / 2 : k);
		if (pairs)
			v = k % 2 == 0 ? nir_unpack_64_2x32_split_x(b, v) : nir_unpack_64_2x32_split_y(b, v);
		else if (is_short_float(element))
			v = short_float_bits(t, v, element);
		for (unsigned n = 0; n < bytes; n += piece) {
			struct value place = *pointer;
			place.def = nir_iadd_imm(b, pointer->def, k * bytes + n);
			nir_def *some = cut(t, nir_ushr_imm(b, v, 8 * n), 8 * piece);
			if (pointer->variable != NULL)
				memory_store(t, &place, some, less);
			else
				buffer_store(t, &place, some, less);
		}
	}
	t->aligned = piece;
}

/* A single truth in memory, which has a byte there: LLVM makes one of a variable of threadgroup memory that never gets but one value. NULL: `type` is
 * something else. (Of a vector of them each has a bit; none is known to be there.) */
static LLVMTypeRef
byte_of_truth(struct translator *t, LLVMTypeRef type)
{
	return LLVMGetTypeKind(type) == LLVMIntegerTypeKind && LLVMGetIntTypeWidth(type) == 1 ? LLVMInt8TypeInContext(LLVMGetModuleContext(t->module)) : NULL;
}

/* A value into memory of the function's own: words as they are, and parts of words into the bits of their word */
void
memory_store(struct translator *t, struct value *pointer, nir_def *value, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	type = byte_of_truth(t, type) ?: type;
	LLVMTypeRef element = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetElementType(type) : type;
	if (is_apart(t, element)) {
		store_apart(t, pointer, value, type);
		return;
	}
	if (value->bit_size == 64) {
		/* two words each, the low one first */
		for (unsigned k = 0; k < parts_of(type); k++) {
			nir_def *v = nir_channel(b, value, k), *at = nir_iadd_imm(b, pointer->def, 8 * k);
			nir_store_deref(b, memory_deref(t, pointer->variable, at), nir_unpack_64_2x32_split_x(b, v), 1);
			nir_store_deref(b, memory_deref(t, pointer->variable, nir_iadd_imm(b, at, 4)), nir_unpack_64_2x32_split_y(b, v), 1);
		}
		return;
	}
	const bool whole = value->bit_size == 32 && !is_short_float(element) && narrow_of(element) == 0;
	const unsigned part = is_short_float(element) ? 16 : narrow_of(element);
	if (!whole && part != 8 && part != 16) {
		fail(t, "a store of a type that is not written into memory of the function's own");
		return;
	}
	for (unsigned k = 0; k < parts_of(type); k++) {
		nir_def *v = nir_channel(b, value, k);
		if (v->bit_size == 1)
			v = nir_b2i32(b, v);
		nir_def *at = nir_iadd_imm(b, pointer->def, k * (whole ? 4 : part / 8));
		if (whole) {
			nir_store_deref(b, memory_deref(t, pointer->variable, at), v, 1);
			continue;
		}
		uint64_t known = 0; /* a sum of numbers is one: nothing has worked it out yet */
		at = known_number(at, &known) ? nir_imm_int(b, (int)(uint32_t)known) : at;
		own_words_store(b, pointer->variable, at, is_short_float(element) ? short_float_bits(t, v, element) : v, part);
	}
}

/* How many bytes the piece at byte `at` of a vector of small parts may have, that one lookup reads or writes: 4, 2 or, 0, no more than a part. A lookup takes a V3D as long for a byte as
 * for a word, so a pixel of four bytes is one word where the program says that it lies at a multiple of 4. `left`: how many bytes there are from there on; a piece that is written has no
 * others, one that is read may (they lie in the same word). */
static unsigned
piece_of(const struct translator *t, unsigned part, unsigned at, unsigned left, bool written)
{
	const unsigned known = at == 0 ? t->aligned : MIN2(t->aligned, 1u << (ffs((int)at) - 1));
	if (known >= 4 && (written ? left >= 4 : at != 0 || left > part / 8))
		return 4;
	return part == 8 && known >= 2 && left >= 2 ? 2 : 0;
}

/* What a function reads from a buffer: floats and integers of 32 bits as they are; integers of 8 and 16 bits and floats of 16
 * out of the words of 32 bits that hold them, each where its own place is. The GPU reads a buffer by words. */
nir_def *
load(struct translator *t, struct value *pointer, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	const unsigned n = parts_of(type);
	LLVMTypeRef element = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetElementType(type) : type;
	const bool whole = LLVMGetTypeKind(element) == LLVMFloatTypeKind
		|| (LLVMGetTypeKind(element) == LLVMIntegerTypeKind && LLVMGetIntTypeWidth(element) == 32);
	const unsigned part = is_short_float(element) ? 16 : narrow_of(element);
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	if (pointer->kind == POINTER && byte_of_truth(t, type) != NULL)
		return nir_ine_imm(b, load(t, pointer, byte_of_truth(t, type)), 0);
	if (pointer->kind == POINTER && bits_of(type) == 64) {
		/* two words each, the low one first */
		for (unsigned k = 0; k < n; k++) {
			struct value at = *pointer;
			at.def = nir_iadd_imm(b, pointer->def, 8 * k);
			LLVMTypeRef word = LLVMInt32TypeInContext(LLVMGetModuleContext(t->module));
			nir_def *low = load(t, &at, word);
			at.def = nir_iadd_imm(b, at.def, 4);
			parts[k] = nir_pack_64_2x32_split(b, low, load(t, &at, word));
		}
		return vector_of(t, parts, n);
	}
	if (pointer->kind != POINTER || bits_of(type) != 32 || (!whole && part != 8 && part != 16)) {
		fail(t, "a load from something that is not a buffer, or of a type that is not written");
		return nir_undef(b, 1, 32);
	}
	if (is_apart(t, element))
		return load_apart(t, pointer, type);
	if (pointer->variable != NULL) {
		/* memory of the function's own, word by word */
		for (unsigned k = 0; k < n; k++) {
			nir_def *at = nir_iadd_imm(b, pointer->def, k * (whole ? 4 : part / 8));
			nir_def *word = memory_word(t, pointer->variable, at);
			if (whole) {
				parts[k] = word;
				continue;
			}
			nir_def *bits = nir_ushr(b, word, nir_ishl_imm(b, nir_iand_imm(b, at, 3), 3));
			parts[k] = is_short_float(element) ? short_float_of(t, bits, element) : cut(t, bits, part);
		}
		return vector_of(t, parts, n);
	}
	nir_def *start = place_to_read(t, pointer->def);
	if (pointer->space != CONSTANT_SPACE || pointer->address != NULL) {
		/* storage, threadgroup memory and memory by its address: each part as wide as it is */
		for (unsigned k = 0; k < n;) {
			const unsigned bytes = whole ? 4 : part / 8, piece = whole ? 0 : piece_of(t, part, k * bytes, (n - k) * bytes, false);
			const unsigned width = 8 * (piece != 0 ? piece : bytes), multiple = piece == 4 ? MIN2(t->aligned, 16) : width / 8, past = k * bytes % multiple;
			nir_def *at = nir_iadd_imm(b, start, k * bytes);
			nir_def *v = pointer->address != NULL
				? nir_load_global(b, 1, width, nir_iadd(b, pointer->address, at), .align_mul = multiple, .align_offset = past, .access = t->access)
				: pointer->space == DEVICE_SPACE
				? nir_load_ssbo(b, 1, width, nir_imm_int(b, pointer->buffer), at, .align_mul = multiple, .align_offset = past, .access = t->access)
				: nir_load_shared(b, 1, width, at, .align_mul = multiple, .align_offset = past, .access = t->access);
			if (whole) {
				parts[k++] = v;
				continue;
			}
			for (unsigned from = 0; from < width && k < n; from += part, k++) {
				nir_def *bits = nir_ushr_imm(b, nir_u2u32(b, v), from);
				parts[k] = is_short_float(element) ? short_float_of(t, bits, element) : from + part == width ? bits : cut(t, bits, part);
			}
		}
		return vector_of(t, parts, n);
	}
	t->out->buffers |= 1u << pointer->buffer;
	if (whole && n <= 4)
		return nir_load_ubo(b, n, 32, nir_imm_int(b, pointer->buffer), start, .align_mul = 4, .align_offset = 0,
				    .range_base = 0, .range = ~0);
	for (unsigned k = 0; k < n; k++) {
		nir_def *at = nir_iadd_imm(b, start, k * (whole ? 4 : part / 8));
		if (!whole && t->aligned >= 4 && n > 1) {
			/* the words that the vector lies in, each once */
			const unsigned into = k * (part / 8) % 4;
			nir_def *all = nir_load_ubo(b, 1, 32, nir_imm_int(b, pointer->buffer), nir_iadd_imm(b, start, k * (part / 8) - into), .align_mul = 4,
						    .align_offset = 0, .range_base = 0, .range = ~0);
			nir_def *its = nir_ushr_imm(b, all, 8 * into);
			parts[k] = is_short_float(element) ? short_float_of(t, its, element) : cut(t, its, part);
			continue;
		}
		nir_def *word = nir_load_ubo(b, 1, 32, nir_imm_int(b, pointer->buffer), nir_iand_imm(b, at, ~3), .align_mul = 4,
					     .align_offset = 0, .range_base = 0, .range = ~0);
		if (whole) {
			parts[k] = word;
			continue;
		}
		nir_def *bits = nir_ushr(b, word, nir_ishl_imm(b, nir_iand_imm(b, at, 3), 3));
		/* a float of 16 bits becomes one of 32, as every half is here */
		parts[k] = is_short_float(element) ? short_float_of(t, bits, element) : cut(t, bits, part);
	}
	return vector_of(t, parts, n);
}

/* A value into storage, threadgroup memory or memory by its address, each part as wide as it is: between write_begins() and
 * write_ends() */
void
buffer_store(struct translator *t, const struct value *to, nir_def *value, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	type = byte_of_truth(t, type) ?: type;
	if (bits_of(type) == 1) {
		fail(t, "a store of several truths of a bit each");
		return;
	}
	LLVMTypeRef element = LLVMGetTypeKind(type) == LLVMVectorTypeKind ? LLVMGetElementType(type) : type;
	const unsigned width = is_short_float(element) ? 16 : narrow_of(element) != 0 ? narrow_of(element) : 32;
	const bool pairs = value->bit_size == 64;       /* two words each, the low one first */
	if (width != 8 && width != 16 && width != 32) {
		fail(t, "a store of an integer of %u bits", width);
		return;
	}
	if (is_apart(t, element)) {
		store_apart(t, to, value, type);
		return;
	}
	const unsigned n = parts_of(type) * (pairs ? 2 : 1);
	for (unsigned k = 0, step; k < n; k += step) {
		const unsigned piece = width == 32 || pairs || value->bit_size == 1 ? 0 : piece_of(t, width, k * width / 8, (n - k) * width / 8, true);
		const unsigned bits = piece != 0 ? 8 * piece : width, multiple = piece == 4 ? MIN2(t->aligned, 16) : bits / 8, past = k * width / 8 % multiple;
		step = bits / width;
		nir_def *v = nir_channel(b, value, pairs ? k / 2 : k);
		if (pairs)
			v = k % 2 == 0 ? nir_unpack_64_2x32_split_x(b, v) : nir_unpack_64_2x32_split_y(b, v);
		if (v->bit_size == 1)
			v = nir_b2i32(b, v);
		if (piece != 0) {
			nir_def *of[4] = { NULL };
			for (unsigned j = 0; j < step; j++)
				of[j] = is_bfloat(element) ? short_float_bits(t, nir_channel(b, value, k + j), element) : nir_channel(b, value, k + j);
			if (is_half(element))
				v = nir_pack_half_2x16_split(b, of[0], of[1]);
			else if (width == 16)
				v = nir_pack_2x32_to_2x16_v3d(b, of[0], of[1]);
			else if (piece == 4)
				v = nir_pack_4x16_to_4x8_v3d(b, nir_pack_2x32_to_2x16_v3d(b, of[0], of[1]), nir_pack_2x32_to_2x16_v3d(b, of[2], of[3]));
			else
				v = nir_u2u16(b, nir_ior(b, nir_iand_imm(b, of[0], 0xff), nir_ishl_imm(b, of[1], 8)));
		}
		else if (width != 32)
			v = is_half(element) ? nir_f2f16(b, v) : nir_u2uN(b, is_bfloat(element) ? short_float_bits(t, v, element) : v, width);
		nir_def *at = nir_iadd_imm(b, to->def, k * (width / 8));
		if (to->address != NULL)
			nir_store_global(b, v, nir_iadd(b, to->address, at), .align_mul = multiple, .align_offset = past, .write_mask = 1, .access = t->access);
		else if (to->space == DEVICE_SPACE)
			nir_store_ssbo(b, v, nir_imm_int(b, to->buffer), at, .align_mul = multiple, .align_offset = past, .write_mask = 1, .access = t->access);
		else
			nir_store_shared(b, v, at, .align_mul = multiple, .align_offset = past, .write_mask = 1, .access = t->access);
	}
}

/* What the pointer that is argument `k` of a call is a multiple of: 1 if the call does not say */
static unsigned
alignment_of(LLVMValueRef call, unsigned k)
{
	LLVMAttributeRef align = LLVMGetCallSiteEnumAttribute(call, k + 1, LLVMGetEnumAttributeKindForName("align", 5));
	return align != NULL ? (unsigned)MIN2(LLVMGetEnumAttributeValue(align), 4096) : 1;
}

/* Pieces of 1, 2 or 4 bytes copied from one place to another, or a byte written to all of them (`from` NULL): `count` pieces from byte
 * `at` on. All of them are read first and then written, for places that overlap. */
static void
copy_pieces(struct translator *t, struct value *to, struct value *from, nir_def *byte, nir_def *at, unsigned count, unsigned bytes)
{
	nir_builder *b = &t->b;
	LLVMTypeRef type = LLVMIntTypeInContext(LLVMGetModuleContext(t->module), 8 * bytes);
	nir_def *pieces[256];
	for (unsigned k = 0; k < count; k++) {
		if (from == NULL) {
			pieces[k] = bytes == 1 ? byte : nir_imul_imm(b, byte, bytes == 2 ? 0x0101 : 0x01010101);
			continue;
		}
		struct value place = *from;
		place.def = nir_iadd(b, from->def, nir_iadd_imm(b, at, (int64_t)k * bytes));
		pieces[k] = load(t, &place, type);
	}
	for (unsigned k = 0; k < count && !t->failed; k++) {
		struct value place = *to;
		place.def = nir_iadd(b, to->def, nir_iadd_imm(b, at, (int64_t)k * bytes));
		if (to->variable != NULL)
			memory_store(t, &place, pieces[k], type);
		else
			buffer_store(t, &place, pieces[k], type);
	}
}

/* The same for a count that is known while running, or a large one: a loop, from byte `at` (a variable) until byte `end` */
static void
copy_loop(struct translator *t, struct value *to, struct value *from, nir_def *byte, nir_variable *at, nir_def *end, unsigned bytes)
{
	nir_builder *b = &t->b;
	nir_block *head = new_block(t), *piece = new_block(t), *after = new_block(t);
	nir_goto(b, head);
	b->cursor = nir_after_block(head);
	nir_goto_if(b, piece, nir_ult(b, nir_load_var(b, at), end), after);
	b->cursor = nir_after_block(piece);
	nir_def *now = nir_load_var(b, at);
	copy_pieces(t, to, from, byte, now, 1, bytes);
	nir_store_var(b, at, nir_iadd_imm(b, now, bytes), 1);
	nir_goto(b, head);
	b->cursor = nir_after_block(after);
}

/* LLVM's memcpy, memmove and memset: what Metal's compiler makes of a structure that is copied or an array that is filled */
static void
copy_call(struct translator *t, LLVMValueRef i, bool fill, bool overlaps)
{
	nir_builder *b = &t->b;
	struct value *to = get(t, LLVMGetOperand(i, 0)), *from = fill ? NULL : get(t, LLVMGetOperand(i, 1));
	nir_def *byte = fill ? number(t, LLVMGetOperand(i, 1)) : NULL, *count = number(t, LLVMGetOperand(i, 2));
	if (t->failed)
		return;
	uint64_t known = 0;
	const bool counted = known_number(count, &known);
	if (to->kind != POINTER || (to->variable == NULL && to->space == CONSTANT_SPACE) || (from != NULL && from->kind != POINTER)
	    || (counted && known >= 1u << 31)) {
		fail(t, "a copy or a filling of memory that is not written");
		return;
	}
	/* as many bytes at a time as both places are multiples of */
	const unsigned aligned = MIN2(alignment_of(i, 0), fill ? 4 : alignment_of(i, 1)), piece = aligned >= 4 ? 4 : aligned >= 2 ? 2 : 1;
	if (from != NULL && from->listed != 0) {
		/* an array of textures or samplers among the arguments, whose places are no memory */
		if (to->variable == NULL || !counted || known % 8 != 0) {
			fail(t, "a copy of an array of textures or samplers to where it is not written");
			return;
		}
		hold_copy(t, to, from, known);
		for (uint64_t k = 0; k < known && !t->failed; k += 8)
			store_parts(t, LLVMPointerTypeInContext(LLVMGetModuleContext(t->module), 1), to, k, copied_pointer(t, from, k, 1));
		return;
	}
	bool filled = false;
	if (to->variable != NULL && from != NULL && from->variable == NULL && (from->layout == NULL || !counted))
		filled = true;                  /* nobody said that it has such things, or not where they come to be */
	if (to->variable != NULL && from != NULL && from->variable != NULL)
		filled = has_filled(t, from);
	uint64_t bytes = known;
	t->finds |= filled && (!counted || known >= 8);
	if (filled && to->pointers)
		t->raws |= copies_pointers(to, counted, known);
	else if (filled)
		touch(t, FILLED, to, reach_of_copy(to, counted, &bytes), bytes, NULL);
	bytes = known;
	if (to->variable != NULL && !to->pointers && from != NULL && from->variable != NULL && copies_pointers(from, counted, known))
		touch(t, STORED, to, reach_of_copy(to, counted, &bytes), bytes, NULL);
	if (to->variable == NULL && from != NULL && from->variable != NULL) {
		/* a texture's number is the function's own: refused, if it has any there (settle()) */
		bytes = known;
		t->leaves |= copies_pointers(from, counted, known);
		if (!from->pointers)
			touch(t, GOT_OUT, from, reach_of_copy(from, counted, &bytes), bytes, NULL);
		t->loads_numbers |= from->pointers || holds(t, from->variable);
	}
	if (counted)
		hold_copy(t, to, from, known);
	else if (holds(t, to->variable) || (from != NULL && holds(t, from->variable)))
		fail(t, "a copy of textures, samplers or pointers in memory, of a count that is not known");
	if (t->failed)
		return;
	if (to->variable == NULL)
		write_begins(t);
	enum { MOST = 256 };            /* pieces, one by one */
	if (counted && known / piece + known % piece <= MOST) {
		/* a few at a time, so that few numbers wait */
		const unsigned whole = (unsigned)(known / piece), step = overlaps ? MOST : 4;
		for (unsigned k = 0; k < whole; k += step)
			copy_pieces(t, to, from, byte, nir_imm_int(b, (int)(k * piece)), MIN2(step, whole - k), piece);
		if (overlaps && whole != 0 && known % piece != 0)
			fail(t, "a memmove of a count of bytes that its places are no multiples of");
		else if (known % piece != 0)
			copy_pieces(t, to, from, byte, nir_imm_int(b, (int)(whole * piece)), known % piece, 1);
	} else if (overlaps) {
		fail(t, "a memmove of more than %u pieces, or of a count that is known while running", MOST);
	} else {
		nir_def *end = resize(t, count, 32, false);
		nir_variable *at = nir_local_variable_create(b->impl, glsl_uint_type(), "copied");
		nir_store_var(b, at, nir_imm_int(b, 0), 1);
		copy_loop(t, to, from, byte, at, nir_iand_imm(b, end, ~(uint64_t)(piece - 1)), piece);
		if (piece > 1)
			copy_loop(t, to, from, byte, at, end, 1);
	}
	if (to->variable != NULL && from != NULL && from->variable == NULL && counted)
		copy_places(t, to, from, known);
	if (to->variable == NULL)
		write_ends(t);
}

/* What must stay of an operation on floats, by what Metal's compiler allows for it: nothing in functions for fast arithmetic, all in those
 * for safe arithmetic (math_mode(safe), -fno-fast-math), whose sums are not put in another order and whose NaNs are not forgotten */
static uint32_t
to_keep(LLVMValueRef i)
{
	const LLVMFastMathFlags may = LLVMGetFastMathFlags(i);
	return (may & LLVMFastMathNoNaNs ? 0 : nir_fp_preserve_nan) | (may & LLVMFastMathNoInfs ? 0 : nir_fp_preserve_inf)
		| (may & LLVMFastMathNoSignedZeros ? 0 : nir_fp_preserve_signed_zero)
		| (may & LLVMFastMathAllowReassoc ? 0 : nir_fp_no_reassoc | nir_fp_no_transform)
		| (may & LLVMFastMathAllowContract ? 0 : nir_fp_no_contract | nir_fp_no_transform);
}

static nir_def *
compare(struct translator *t, LLVMValueRef i, nir_def *x, nir_def *y)
{
	nir_builder *b = &t->b;
	if (LLVMGetInstructionOpcode(i) == LLVMFCmp) {
		/* the ordered ones are false if one of the two is not a number, the unordered ones true: each of these is the opposite of
		 * an ordered one. Where Metal's compiler says that there are none, the shorter one of the two will do */
		const bool none = (LLVMGetFastMathFlags(i) & LLVMFastMathNoNaNs) != 0;
		switch (LLVMGetFCmpPredicate(i)) {
		case LLVMRealPredicateFalse: return nir_replicate(b, nir_imm_false(b), x->num_components);
		case LLVMRealPredicateTrue: return nir_replicate(b, nir_imm_true(b), x->num_components);
		case LLVMRealOEQ: return nir_feq(b, x, y);
		case LLVMRealUNE: return nir_fneu(b, x, y);
		case LLVMRealOLT: return nir_flt(b, x, y);
		case LLVMRealOLE: return nir_fge(b, y, x);
		case LLVMRealOGT: return nir_flt(b, y, x);
		case LLVMRealOGE: return nir_fge(b, x, y);
		case LLVMRealONE: return none ? nir_fneu(b, x, y) : nir_ior(b, nir_flt(b, x, y), nir_flt(b, y, x));
		case LLVMRealUEQ: return none ? nir_feq(b, x, y) : nir_inot(b, nir_ior(b, nir_flt(b, x, y), nir_flt(b, y, x)));
		case LLVMRealULT: return none ? nir_flt(b, x, y) : nir_inot(b, nir_fge(b, x, y));
		case LLVMRealULE: return none ? nir_fge(b, y, x) : nir_inot(b, nir_flt(b, y, x));
		case LLVMRealUGT: return none ? nir_flt(b, y, x) : nir_inot(b, nir_fge(b, y, x));
		case LLVMRealUGE: return none ? nir_fge(b, x, y) : nir_inot(b, nir_flt(b, x, y));
		case LLVMRealORD: return nir_iand(b, nir_feq(b, x, x), nir_feq(b, y, y));
		case LLVMRealUNO: return nir_ior(b, nir_fneu(b, x, x), nir_fneu(b, y, y));
		default: break;
		}
		fail(t, "a comparison of floats of the kind %d", (int)LLVMGetFCmpPredicate(i));
		return nir_imm_false(b);
	}
	if (x->bit_size == 1) {
		x = nir_b2i32(b, x);
		y = nir_b2i32(b, y);
	}
	const LLVMIntPredicate predicate = LLVMGetICmpPredicate(i);
	if (predicate == LLVMIntSGT || predicate == LLVMIntSGE || predicate == LLVMIntSLT || predicate == LLVMIntSLE) {
		x = with_sign(t, x, LLVMTypeOf(LLVMGetOperand(i, 0)));
		y = with_sign(t, y, LLVMTypeOf(LLVMGetOperand(i, 0)));
	}
	switch (predicate) {
	case LLVMIntEQ: return nir_ieq(b, x, y);
	case LLVMIntNE: return nir_ine(b, x, y);
	case LLVMIntUGT: return nir_ult(b, y, x);
	case LLVMIntUGE: return nir_uge(b, x, y);
	case LLVMIntULT: return nir_ult(b, x, y);
	case LLVMIntULE: return nir_uge(b, y, x);
	case LLVMIntSGT: return nir_ilt(b, y, x);
	case LLVMIntSGE: return nir_ige(b, x, y);
	case LLVMIntSLT: return nir_ilt(b, x, y);
	case LLVMIntSLE: return nir_ige(b, y, x);
	default: break;
	}
	fail(t, "a comparison of integers of the kind %d", (int)LLVMGetICmpPredicate(i));
	return nir_imm_false(b);
}

/* Whether a value has the shape that its type in LLVM asks for. Mesa checks NIR only in a build with assertions, and ends the
 * program there; in the plug-in it does not check at all. So every value is checked here as it is made, and what does not fit is
 * refused: a translator that is wrong about an operation says so, and no program is made. */
static bool
fits(const nir_def *def, LLVMTypeRef type)
{
	return def != NULL && bits_of(type) != 0 && def->bit_size == bits_of(type) && def->num_components == components_of(type);
}

static void
finish(struct translator *t, LLVMValueRef i, nir_def *def)
{
	if (t->failed)
		return;
	if (def != NULL && narrow_of(LLVMTypeOf(i)) != 0 && def->bit_size == 32)
		def = cut(t, def, narrow_of(LLVMTypeOf(i)));
	if (!fits(def, LLVMTypeOf(i))) {
		fail(t, "a result of another shape than its type has, of LLVM's kind %d", (int)LLVMGetInstructionOpcode(i));
		return;
	}
	set(t, i, plain(t, def));
}

/* Two vectors put together to one of more parts than NIR has, up to 32, as Apple's compiler has OpenCL's shuffle2() of two vectors of 16. It has no value
 * of its own: who takes parts of it takes them from the two, see part_of(). */
enum { MOST_PARTS = 32 };
static bool
is_pair(LLVMValueRef v)
{
	return LLVMIsAShuffleVectorInst(v) != NULL && lanes(LLVMGetVectorSize(LLVMTypeOf(v))) == 0 && LLVMGetVectorSize(LLVMTypeOf(v)) <= MOST_PARTS;
}

/* Whether nothing is done with such a one but to take parts out of it */
static bool
only_taken_apart(LLVMValueRef v)
{
	for (LLVMUseRef use = LLVMGetFirstUse(v); use != NULL; use = LLVMGetNextUse(use))
		if (LLVMIsAShuffleVectorInst(LLVMGetUser(use)) == NULL && LLVMIsAExtractElementInst(LLVMGetUser(use)) == NULL)
			return false;
	return true;
}

/* One part of a vector, which may be such a pair */
static nir_def *
part_of(struct translator *t, LLVMValueRef v, unsigned k)
{
	/* (bits_of() of a vector with more parts than NIR has is 0) */
	const unsigned bits = bits_of(LLVMGetElementType(LLVMTypeOf(v)));
	if (LLVMIsUndef(v))
		return nir_undef(&t->b, 1, bits);
	if (is_pair(v)) {
		const unsigned each = LLVMGetVectorSize(LLVMTypeOf(LLVMGetOperand(v, 0)));
		const int from = LLVMGetMaskValue(v, k);
		if (from == LLVMGetUndefMaskElem())
			return nir_undef(&t->b, 1, bits);
		return part_of(t, LLVMGetOperand(v, (unsigned)from / each), (unsigned)from % each);
	}
	nir_def *vector = number(t, v);
	if (!t->failed && (!fits(vector, LLVMTypeOf(v)) || k >= vector->num_components))
		fail(t, "a vector made of parts that are not there");
	return t->failed ? nir_undef(&t->b, 1, 32) : nir_channel(&t->b, vector, k);
}

/* Whether the function that an instruction is in is not to be optimised. Programs that MoltenVK makes mark so what has to round to 16 bits. */
static bool
plainly_in(LLVMValueRef i)
{
	static const char name[] = "optnone";
	LLVMValueRef function = LLVMGetBasicBlockParent(LLVMGetInstructionParent(i));
	return LLVMGetEnumAttributeAtIndex(function, LLVMAttributeFunctionIndex, LLVMGetEnumAttributeKindForName(name, sizeof(name) - 1)) != NULL;
}

/* Whether the function that an instruction is in leaves its arithmetic to nobody. An instruction that makes a float a shorter one does not say. */
static bool
exact_in(LLVMValueRef i)
{
	static const char name[] = "unsafe-fp-math";
	LLVMValueRef function = LLVMGetBasicBlockParent(LLVMGetInstructionParent(i));
	LLVMAttributeRef says = LLVMGetStringAttributeAtIndex(function, LLVMAttributeFunctionIndex, name, sizeof(name) - 1);
	unsigned length = 0;
	const char *value = says != NULL ? LLVMGetStringAttributeValue(says, &length) : NULL;
	return value == NULL || length != 4 || memcmp(value, "true", 4) != 0;
}

/* OpenCL's fma() comes as a call that says nothing of the program's own options. -cl-unsafe-math-optimizations, which is in
 * -cl-fast-relaxed-math, lets go of the accuracy that OpenCL 1.2 asks for in 7.4, and with it of the one rounding, which a V3D has to imitate:
 * a product of matrices with fma() is 71,000 instructions with it and 3,400 without. */
static bool
may_round_twice(const struct translator *t, LLVMValueRef i)
{
	size_t length = 0;
	const char *in = LLVMGetValueName2(LLVMGetBasicBlockParent(LLVMGetInstructionParent(i)), &length);
	return t->depth > 0 && length > 6 && memcmp(in, "_Z3fma", 6) == 0 && !exact_in(t->calls[t->depth - 1]);
}

/* A float as the nearest of 16 bits, or infinite. NIR takes the two steps away again where arithmetic is fast. */
static nir_def *
as_short(struct translator *t, nir_def *x, LLVMTypeRef type)
{
	const uint32_t was = t->b.fp_math_ctrl;
	t->b.fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *nearest = short_float_of(t, short_float_bits(t, x, type), type);
	t->b.fp_math_ctrl = was;
	return nearest;
}

/* Whether a number comes straight from memory */
static bool
only_loaded(LLVMValueRef v)
{
	while (LLVMIsAExtractElementInst(v) != NULL || LLVMIsAShuffleVectorInst(v) != NULL)
		v = LLVMGetOperand(v, 0);
	return LLVMIsALoadInst(v) != NULL;
}

/* Whether a number only goes into sums and products of fast arithmetic */
static bool
only_calculated(LLVMValueRef v, unsigned depth)
{
	for (LLVMUseRef use = LLVMGetFirstUse(v); use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		switch (LLVMGetInstructionOpcode(user)) {
		case LLVMExtractElement: case LLVMInsertElement: case LLVMShuffleVector:
			if (depth == 8 || !only_calculated(user, depth + 1))
				return false;
			break;
		case LLVMFAdd: case LLVMFSub: case LLVMFMul:
			if ((to_keep(user) & nir_fp_no_transform) != 0)
				return false;
			break;
		default:
			return false;
		}
	}
	return true;
}

/* What the program itself turns into a number of 16 bits: the nearest that there is, or infinite, in fast functions too, as Apple's GPUs have it. An M4
 * spares only a float that comes straight from memory and goes straight into a sum or a product (70000 as a half, times 0.5, is 35000 there). */
static nir_def *
shortened(struct translator *t, LLVMValueRef i, nir_def *x)
{
	LLVMTypeRef type = LLVMTypeOf(i);
	const bool spared = !is_bfloat(type) && !exact_in(i) && !plainly_in(i) && only_loaded(LLVMGetOperand(i, 0)) && only_calculated(i, 0);
	return spared ? x : as_short(t, x, type);
}

/* A result of arithmetic. One of 16 bits has more digits here than Metal's own, and a greater range, which is as good or better where the function
 * leaves its arithmetic to us ("fast"). Where it does not, each result is the nearest that 16 bits hold, or infinite. */
static void
worked_out(struct translator *t, LLVMValueRef i, nir_def *def)
{
	LLVMTypeRef type = LLVMTypeOf(i);
	if (!t->failed && def != NULL && def->bit_size == 32 && is_short_float(type) && (t->b.fp_math_ctrl & nir_fp_no_transform) != 0)
		def = as_short(t, def, type);
	finish(t, i, def);
}

/* The operands of an instruction that are numbers, each as its type says, and all of one shape if `alike` */
static bool
numbers(struct translator *t, LLVMValueRef i, unsigned n, bool alike, nir_def **a)
{
	for (unsigned k = 0; k < n; k++) {
		LLVMValueRef v = LLVMGetOperand(i, k);
		a[k] = number(t, v);
		if (t->failed)
			return false;
		if (!fits(a[k], LLVMTypeOf(v)) || (alike && k > 0 && (a[k]->bit_size != a[0]->bit_size || a[k]->num_components != a[0]->num_components))) {
			fail(t, "an operand of another shape than its type has, of LLVM's kind %d", (int)LLVMGetInstructionOpcode(i));
			return false;
		}
	}
	return true;
}

/* A whole number as a float and back. Mesa would make one ftrunc of a float that becomes a whole number and a float again, and nothing of a
 * whole number that becomes a float: both leave out that the first is cut to what fits, and the second rounded. */
static nir_def *
to_float(nir_builder *b, nir_def *x, bool is_signed)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *r = is_signed ? nir_i2f32(b, x) : nir_u2f32(b, x);
	b->fp_math_ctrl = was;
	return r;
}

static nir_def *
to_whole(nir_builder *b, nir_def *x, unsigned bits, bool is_signed)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *r = bits == 64 ? (is_signed ? nir_f2i64(b, x) : nir_f2u64(b, x)) : is_signed ? nir_f2i32(b, x) : nir_f2u32(b, x);
	b->fp_math_ctrl = was;
	return r;
}

/* air.convert.<f|s|u>.<to>.<f|s|u>.<from>: the letters say how the numbers are meant, the types are the call's own */
static nir_def *
convert(struct translator *t, LLVMValueRef i, const char *name, nir_def *x)
{
	nir_builder *b = &t->b;
	LLVMTypeRef to_type = LLVMTypeOf(i), from_type = LLVMTypeOf(LLVMGetOperand(i, 0));
	const char to = name[12], *rest = strchr(name + 14, '.');
	const char from = rest != NULL ? rest[1] : 0;
	if (name[13] != '.' || rest == NULL || rest[2] != '.' || strchr("fsu", to) == NULL || from == 0 || strchr("fsu", from) == NULL
	    || (to == 'f') != is_float(to_type) || (from == 'f') != is_float(from_type) || components_of(to_type) != components_of(from_type)) {
		fail(t, "%s", name);
		return x;
	}
	const bool to_truth = bits_of(to_type) == 1, from_truth = bits_of(from_type) == 1;
	if (from == 's')
		x = with_sign(t, x, from_type);
	if (to == 'f') {
		if (from_truth)
			return from == 's' ? nir_fneg(b, nir_b2f32(b, x)) : nir_b2f32(b, x);
		if (from != 'f')
			x = to_float(b, x, from == 's');
		if (is_half(to_type) && !is_half(from_type) && narrow_of(from_type) != 8)       /* (all of 8 bits are halves) */
			return shortened(t, i, x);
		return is_bfloat(to_type) && !is_bfloat(from_type) ? round_bfloat(t, x) : x;
	}
	if (to_truth)
		return from == 'f' ? nir_fneu_imm(b, x, 0.0) : from_truth ? x : nir_ine_imm(b, x, 0);
	if (from == 'f') {
		/* what an integer of 8 or 16 bits cannot hold becomes the nearest that it can, as Apple's GPUs have it */
		const unsigned width = narrow_of(to_type);
		if (width != 0) {
			const double least = to == 's' ? -(double)(1 << (width - 1)) : 0, most = to == 's' ? (1 << (width - 1)) - 1 : (1 << width) - 1;
			x = nir_fmin(b, nir_fmax(b, x, nir_imm_float(b, (float)least)), nir_imm_float(b, (float)most));
		}
		return to_whole(b, x, bits_of(to_type), to == 's');
	}
	if (from_truth)
		x = from == 's' ? nir_ineg(b, nir_b2i32(b, x)) : nir_b2i32(b, x);
	return resize(t, x, bits_of(to_type), from == 's');
}

static bool
starts(const char *name, const char *with)
{
	const size_t n = strlen(with);
	return strncmp(name, with, n) == 0 && (name[n] == '.' || name[n] == 0);
}

/* A constant truth as 0 or 1; -1: not constant */
static int
known(LLVMValueRef v)
{
	return LLVMIsAConstantInt(v) ? LLVMConstIntGetZExtValue(v) != 0 : -1;
}

static bool
is_zero(LLVMValueRef v)
{
	LLVMBool lost;
	return LLVMIsAConstantAggregateZero(v) || LLVMIsNull(v) || (LLVMIsAConstantFP(v) && LLVMConstRealGetDouble(v, &lost) == 0.0);
}

/* The calls that take a texture. true: it was one, and is translated or refused. What their arguments are was read from what
 * Metal's compiler makes of functions that do each thing (`metal -S -emit-llvm`), for example
 *   air.sample_texture_2d[.u|.s].<type>(texture, sampler, place, i1, offset, i1 level?, level or bias, least level, i32)
 *   air.sample_texture_2d_array(texture, sampler, place, layer, i1, offset, i1, level or bias, least level, i32)
 *   air.sample_texture_cube(texture, sampler, place, i1, level or bias, least level, i32)            (no offset for a cube)
 *   air.sample_compare_depth_2d(texture, sampler, i32 1, place, reference, i1, offset, i1, level, least level, i32)
 *   air.sample_texture_2d_grad(texture, sampler, place, [layer,] d/dx, d/dy, least level, i1, offset, i32)
 *   air.gather_texture_2d(texture, sampler, place, [layer,] i1, offset, component, i32)
 *   air.read_texture_2d(texture, read sampler, pixel, [layer,] offset, level, i32); _cube: (pixel, face, level, i32);
 *   _cube_array: (pixel, face, layer, level, i32); _3d: (pixel, offset, level, i32); _1d: (pixel, level, i32); _2d_ms: (pixel, sample, i32);
 *   _2d_ms_array: (pixel, layer, sample, i32)
 *   air.read_texture_buffer_1d(texture, read sampler, element, i32), air.write_texture_buffer_1d(texture, element, value, i32)
 *   air.get_width_texture_2d(texture, level), get_height_, get_depth_, get_num_mip_levels_(texture), get_array_size_(texture)
 * A sample gives a structure of the pixel and a number of 8 bits that nothing here reads. Halves are 32-bit floats here. */
enum operation { SAMPLE, SAMPLE_GRAD, GATHER, READ, WIDTH, HEIGHT, DEPTH, LEVELS, LAYERS, SAMPLES };

static bool
starts_with(const char *name, const char *prefix)
{
	return strncmp(name, prefix, strlen(prefix)) == 0;
}

/* A place in an image, as the four numbers that NIR's image intrinsics take: x, y, then the layer or the depth */
static nir_def *
image_place(struct translator *t, nir_def *where, nir_def *layer)
{
	nir_builder *b = &t->b;
	nir_def *parts[4];
	unsigned k = 0;
	for (; k < where->num_components; k++)
		parts[k] = nir_channel(b, where, k);
	if (k == 1)
		parts[k++] = nir_imm_int(b, 0);         /* the one line of a texture of one dimension */
	if (layer != NULL)
		parts[k++] = layer;
	while (k < 4)
		parts[k++] = nir_imm_int(b, 0);
	return nir_vec(b, parts, 4);
}

static const struct image_shape { enum glsl_sampler_dim dim; bool array; unsigned coords; } *
image_shape_of(unsigned shape)
{
	static const struct image_shape shapes_[SHAPES] = {
		[SHAPE_1D] = { GLSL_SAMPLER_DIM_2D, false, 1 }, [SHAPE_1D_ARRAY] = { GLSL_SAMPLER_DIM_2D, true, 1 },
		[SHAPE_2D] = { GLSL_SAMPLER_DIM_2D, false, 2 }, [SHAPE_2D_ARRAY] = { GLSL_SAMPLER_DIM_2D, true, 2 },
		[SHAPE_3D] = { GLSL_SAMPLER_DIM_3D, false, 3 },
		/* a cube is written, and read where it is written too, as six layers: its face is the layer (cube_layer()) */
		[SHAPE_CUBE] = { GLSL_SAMPLER_DIM_2D, true, 2 }, [SHAPE_CUBE_ARRAY] = { GLSL_SAMPLER_DIM_2D, true, 2 },
		[SHAPE_BUFFER] = { GLSL_SAMPLER_DIM_BUF, false, 1 },
	};
	return &shapes_[shape];
}

/* The layer that a call names from argument `at` on, and how many arguments it takes for it: a cube has a face there, and an array of
 * cubes the cube's number after it */
nir_def *
layer_named(struct translator *t, LLVMValueRef i, unsigned shape, unsigned *at)
{
	nir_builder *b = &t->b;
	if (!image_shape_of(shape)->array)
		return NULL;
	nir_def *layer = number(t, LLVMGetOperand(i, (*at)++));
	if (shape == SHAPE_CUBE_ARRAY && !t->failed) {
		nir_def *cube = number(t, LLVMGetOperand(i, (*at)++));
		if (!t->failed)
			layer = nir_iadd(b, nir_imul_imm(b, cube, 6), layer);
	}
	return layer;
}

/* Whether a texture that the kernel writes is rows in memory (V3DC_IMAGE_ROWS) */
static bool
in_rows(const struct translator *t, const struct value *texture)
{
	return t->kernel != NULL && t->image_formats != NULL && texture->buffer < 32 && (t->image_formats[texture->buffer] & V3DC_IMAGE_ROWS) != 0;
}

/* It cannot be written so: the caller translates once more without */
static void
not_in_rows(struct translator *t, const struct value *texture)
{
	if (!t->failed)
		t->out->no_rows |= 1u << texture->buffer;
	fail(t, "a texture as rows in memory: not in this way");
}

/* Four numbers, which the function has as `kind` or a vector of it, into a pixel of an image: between write_begins() and write_ends() */
void
image_put(struct translator *t, const struct value *texture, nir_def *where, nir_def *layer, nir_def *value, LLVMTypeRef kind)
{
	nir_builder *b = &t->b;
	const struct image_shape *shape = image_shape_of(texture->shape);
	if (where->num_components != shape->coords || value->num_components != 4) {
		fail(t, "a write of a pixel with other numbers than are written");
		return;
	}
	const uint32_t metal = t->out->formats[texture->buffer] = written_format(t, texture->buffer, texture->type);
	/* Through a view that gives the channels in another order, a channel of the texture gets the first of the four numbers that the view reads
	 * from it, and its own if there is none (so a Mac's GPU, in all 1,296 orders) */
	unsigned from[4];
	for (unsigned c = 0; c < 4; c++) {
		from[c] = c;
		for (unsigned k = 4; k-- > 0;)
			from[c] = given_as(t, texture->buffer, k) == c + 2 ? k : from[c];
	}
	value = nir_swizzle(b, value, from, 4);
	if (is_curved(metal)) {
		/* an sRGB texture: the GPU writes the numbers as they are given */
		nir_def *curved = nir_format_linear_to_srgb(b, nir_fsat(b, nir_trim_vector(b, value, 3)));
		value = nir_vec4(b, nir_channel(b, curved, 0), nir_channel(b, curved, 1), nir_channel(b, curved, 2), nir_channel(b, value, 3));
	}
	if (is_blue_first(metal))
		value = nir_swizzle(b, value, (unsigned[]){ 2, 1, 0, 3 }, 4);
	if (metal == 1)
		value = nir_swizzle(b, value, (unsigned[]){ 3, 3, 3, 3 }, 4);
	const nir_alu_type type = is_float(kind) ? nir_type_float32 : texture->type;
	if (type != nir_type_float32) {
		/* what the texture's integers cannot hold becomes the nearest that they can, as Apple's GPUs have it */
		const unsigned bits = util_format_get_component_bits(image_format(metal), UTIL_FORMAT_COLORSPACE_RGB, 0);
		const bool sign = type == nir_type_int32;
		if (metal == 91)
			value = nir_umin(b, value, nir_imm_ivec4(b, 1023, 1023, 1023, 3));
		if (sign)
			value = with_sign(t, value, kind);
		if (bits < 32 && sign)
			value = nir_imin(b, nir_imax(b, value, nir_imm_int(b, -(1 << (bits - 1)))), nir_imm_int(b, (1 << (bits - 1)) - 1));
		else if (bits < 32)
			value = nir_umin(b, value, nir_imm_int(b, (1 << bits) - 1));
	}
	nir_image_store(b, nir_imm_int(b, texture->buffer), image_place(t, where, layer), nir_undef(b, 1, 32), value, nir_imm_int(b, 0),
			.image_dim = shape->dim, .image_array = shape->array, .format = image_format(metal),
			.access = ACCESS_NON_READABLE, .src_type = type);
	if (!in_rows(t, texture))
		t->out->textures |= 1u << texture->buffer;
	else if (texture->shape == SHAPE_2D && rows_take(image_format(metal)))
		t->out->rows |= 1u << texture->buffer; /* pixels_into_rows() */
	else
		not_in_rows(t, texture);
}

/* air.write_texture_2d.<type>(texture, pixel, [layer,] value, level, i32): a pixel into an image of the kernel's; _cube: (pixel, face,
 * value, ...), _cube_array: (pixel, face, cube, value, ...) */
static void
image_write(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	struct value *texture = get(t, LLVMGetOperand(i, 0));
	if (t->failed)
		return;
	if (texture->kind != TEXTURE || !texture->image) {
		fail(t, "a call of %s on a texture that is not written", name);
		return;
	}
	const struct image_shape *shape = image_shape_of(texture->shape);
	unsigned at = 1;
	nir_def *where = number(t, LLVMGetOperand(i, at++));
	nir_def *layer = t->failed ? NULL : layer_named(t, i, texture->shape, &at);
	nir_def *value = !t->failed && at < n ? number(t, LLVMGetOperand(i, at++)) : NULL;
	at++;                           /* the level, which a buffer has not: the texture is that of it, see at_level() */
	if (t->failed)
		return;
	if (value == NULL || where->num_components != shape->coords || value->num_components != 4) {
		fail(t, "a call of %s with other arguments than are written", name);
		return;
	}
	write_begins(t);
	image_put(t, texture, where, layer, value, LLVMTypeOf(LLVMGetOperand(i, at - 2)));
	write_ends(t);
}

/* A read of an image that the kernel also writes, at the level that is meant (at_level()) */
static void
image_read(struct translator *t, LLVMValueRef i, struct value *texture)
{
	if (in_rows(t, texture)) {
		not_in_rows(t, texture);
		return;
	}
	nir_builder *b = &t->b;
	const struct image_shape *shape = image_shape_of(texture->shape);
	const uint32_t metal = t->out->formats[texture->buffer] = written_format(t, texture->buffer, texture->type);
	const enum pipe_format format = image_format(metal);
	/* (texture, read sampler, pixel, [layer,] [offset,] level, i32); the compilers before Metal 3 left out the sampler and the offset */
	const bool old = LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(i, 1))) != LLVMPointerTypeKind;
	unsigned at = old ? 1 : 2;
	nir_def *where = number(t, LLVMGetOperand(i, at++));
	nir_def *layer = t->failed ? NULL : layer_named(t, i, texture->shape, &at);
	if (t->failed)
		return;
	if (!old && shapes[texture->shape].offsets > 1) {
		if (!is_zero(LLVMGetOperand(i, at))) {
			fail(t, "a read with an offset: not written");
			return;
		}
	}
	nir_def *v = nir_image_load(b, 4, 32, nir_imm_int(b, texture->buffer), image_place(t, where, layer), nir_undef(b, 1, 32), nir_imm_int(b, 0),
				    .image_dim = shape->dim, .image_array = shape->array, .format = format, .dest_type = texture->type);
	/* (the order of its channels and the curve of sRGB are in the texture's record, as for one that is only read) */
	LLVMTypeRef pixel = LLVMGetTypeKind(LLVMTypeOf(i)) == LLVMStructTypeKind ? LLVMStructGetTypeAtIndex(LLVMTypeOf(i), 0) : LLVMTypeOf(i);
	if (narrow_of(pixel) != 0)
		v = nir_iand_imm(b, v, narrow_of(pixel) == 8 ? 0xff : 0xffff);
	t->out->textures |= 1u << texture->buffer;
	if (is_float(pixel) && !is_short_float(LLVMGetTypeKind(pixel) == LLVMVectorTypeKind ? LLVMGetElementType(pixel) : pixel))
		t->out->whole |= 1u << texture->buffer;
	if (LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMStructTypeKind) {     /* macOS 10.14 and older: the pixel alone */
		set(t, i, plain(t, v));
		return;
	}
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = AGGREGATE;
	value->count = 2;
	value->fields = rzalloc_array(b->shader, struct value *, 2);
	value->fields[0] = plain(t, v);
	value->fields[1] = plain(t, nir_imm_int(b, 0));
	set(t, i, value);
}

/* air.atomic_fetch_add_explicit_texture_2d.u.v4i32(texture, pixel, [layer,] [offset,] value, order, i32), of the first of the four numbers;
 * _load_ has no value, _store_ has it before the pixel, _compare_exchange_weak_ has a pointer to the expected one before it. The GPU does
 * these with one number of 32 bits. */
static void
image_atomic(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	static const struct { const char *name; nir_atomic_op with_sign, without; } kinds[] = {
		{ "fetch_add_", nir_atomic_op_iadd, nir_atomic_op_iadd }, { "fetch_sub_", nir_atomic_op_iadd, nir_atomic_op_iadd },
		{ "fetch_and_", nir_atomic_op_iand, nir_atomic_op_iand }, { "fetch_or_", nir_atomic_op_ior, nir_atomic_op_ior },
		{ "fetch_xor_", nir_atomic_op_ixor, nir_atomic_op_ixor }, { "fetch_max_", nir_atomic_op_imax, nir_atomic_op_umax },
		{ "fetch_min_", nir_atomic_op_imin, nir_atomic_op_umin }, { "exchange_", nir_atomic_op_xchg, nir_atomic_op_xchg },
		{ "load_", nir_atomic_op_ior, nir_atomic_op_ior }, { "store_", nir_atomic_op_xchg, nir_atomic_op_xchg },
		{ "compare_exchange_weak_", nir_atomic_op_cmpxchg, nir_atomic_op_cmpxchg },
	};
	nir_builder *b = &t->b;
	const char *op = name + strlen("air.atomic_");
	struct value *texture = get(t, LLVMGetOperand(i, 0));
	if (t->failed)
		return;
	unsigned k = 0;
	while (k < ARRAY_SIZE(kinds) && !starts_with(op, kinds[k].name))
		k++;
	if (k == ARRAY_SIZE(kinds) || strstr(name, "i32") == NULL) {
		fail(t, "a call of %s: not written", name);
		return;
	}
	if (texture->kind != TEXTURE || !texture->image) {
		fail(t, "a call of %s on a texture that is not written", name);
		return;
	}
	if (in_rows(t, texture)) {
		not_in_rows(t, texture);
		return;
	}
	uint32_t metal = written_format(t, texture->buffer, texture->type);
	if (t->image_formats == NULL || texture->buffer >= 32 || t->image_formats[texture->buffer] == 0)
		metal = texture->type == nir_type_int32 ? 54 : 53;
	if (metal != 53 && metal != 54) {
		fail(t, "a call of %s on a texture of format %u: the GPU does this with one number of 32 bits", name, metal);
		return;
	}
	t->out->formats[texture->buffer] = (uint16_t)metal;
	const struct image_shape *shape = image_shape_of(texture->shape);
	const bool load = kinds[k].name[0] == 'l', store = kinds[k].name[0] == 's', compares = kinds[k].without == nir_atomic_op_cmpxchg;
	unsigned at = store ? 2 : 1;
	nir_def *where = number(t, LLVMGetOperand(i, at++));
	nir_def *layer = t->failed ? NULL : layer_named(t, i, texture->shape, &at);
	/* (an offset, which functions for macOS before 26 do not name) */
	LLVMTypeRef after = LLVMTypeOf(LLVMGetOperand(i, at));
	const bool moved = shapes[texture->shape].offsets > 1 && LLVMGetTypeKind(after) == LLVMVectorTypeKind
		&& LLVMGetVectorSize(after) == shapes[texture->shape].offsets;
	if (!t->failed && moved && !is_zero(LLVMGetOperand(i, at++)))
		fail(t, "a call of %s with an offset: not written", name);
	struct value *expected = compares && !t->failed ? get(t, LLVMGetOperand(i, at++)) : NULL;
	nir_def *value = t->failed ? NULL : load ? nir_imm_int(b, 0) : nir_channel(b, number(t, LLVMGetOperand(i, store ? 1 : at)), 0);
	if (t->failed)
		return;
	if (at > n || where->num_components != shape->coords || (compares && expected->variable == NULL)) {
		fail(t, "a call of %s with other arguments than are written", name);
		return;
	}
	if (op[6] == 's')               /* fetch_sub_ */
		value = nir_ineg(b, value);
	nir_def *wanted = !compares ? NULL : expected->kind == LOCAL ? nir_channel(b, nir_load_var(b, expected->variable), 0)
		: memory_word(t, expected->variable, expected->def);
	const nir_atomic_op with = texture->type == nir_type_int32 ? kinds[k].with_sign : kinds[k].without;
	nir_def *number_ = nir_imm_int(b, texture->buffer), *place = image_place(t, where, layer), *sample = nir_undef(b, 1, 32), *found;
	nir_variable *before = nir_local_variable_create(b->impl, glsl_uint_type(), "before");
	nir_store_var(b, before, nir_imm_int(b, 0), 1);
	write_begins(t);
	if (compares)
		found = nir_image_atomic_swap(b, 32, number_, place, sample, wanted, value, .image_dim = shape->dim, .image_array = shape->array,
					      .format = image_format(metal), .atomic_op = with);
	else
		found = nir_image_atomic(b, 32, number_, place, sample, value, .image_dim = shape->dim, .image_array = shape->array,
					 .format = image_format(metal), .atomic_op = with);
	nir_store_var(b, before, found, 1);
	write_ends(t);
	t->out->textures |= 1u << texture->buffer;
	found = nir_load_var(b, before);
	/* a number alone, as a texture of one channel is read */
	nir_def *pixel = nir_vec4(b, found, nir_imm_int(b, 0), nir_imm_int(b, 0), nir_imm_int(b, 1));
	if (!compares) {
		if (LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMVoidTypeKind)
			set(t, i, plain(t, pixel));
		return;
	}
	/* the other three stay as they were, as on Apple's GPUs */
	if (expected->kind == LOCAL)
		nir_store_var(b, expected->variable, pixel, 1);
	else
		nir_store_deref(b, memory_deref(t, expected->variable, expected->def), found, 1);
	set(t, i, plain(t, nir_ieq(b, found, wanted)));
}

/* The level that the picture's size on the screen asks for at a place, which has an array's index in it: two numbers, the first
 * cut to the levels that the sampler and the texture have, the second not. For fragments. */
static nir_def *
level_asked(struct translator *t, const struct value *texture, const struct value *sampler, nir_def *place)
{
	nir_builder *b = &t->b;
	nir_tex_instr *query = nir_tex_instr_create(b->shader, 1);
	query->op = nir_texop_lod;
	query->sampler_dim = shapes[texture->shape].dim;
	query->is_array = shapes[texture->shape].array;
	query->dest_type = nir_type_float32;
	query->coord_components = place->num_components;
	query->texture_index = texture->buffer;
	query->sampler_index = sampler->buffer + (texture->type == nir_type_float32 ? 0 : AIR_NEAREST);
	query->backend_flags = texture->buffer;
	query->src[0] = nir_tex_src_for_ssa(nir_tex_src_coord, place);
	nir_def_init(&query->instr, &query->def, 2, 32);
	nir_builder_instr_insert(b, &query->instr);
	return &query->def;
}

/* calculate_clamped_lod() and calculate_unclamped_lod(): (texture, sampler, place, i32 0). false: another call. */
static bool
level_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	const bool cut = starts_with(name, "air.calculate_clamped_lod_");
	if (!cut && !starts_with(name, "air.calculate_unclamped_lod_"))
		return false;
	const char *after = strstr(name, "_lod_") + 5;
	unsigned length = 0;
	const int shape = shape_of(after + (starts_with(after, "depth_") ? 6 : starts_with(after, "texture_") ? 8 : 0), &length);
	/* (outside fragments there is no picture to go by) */
	if (shape < 0 || shapes[shape].coords < 2 || n != 4 || !is_zero(LLVMGetOperand(i, 3)) || b->shader->info.stage != MESA_SHADER_FRAGMENT) {
		fail(t, "a call of %s: not written", name);
		return true;
	}
	struct value *texture = get(t, LLVMGetOperand(i, 0)), *sampler = get(t, LLVMGetOperand(i, 1));
	nir_def *where = number(t, LLVMGetOperand(i, 2));
	if (t->failed)
		return true;
	if (texture->kind != TEXTURE || texture->image || texture->shape != (unsigned)shape || sampler->kind != SAMPLER || sampler->buffer == NO_SAMPLER
	    || where->num_components != shapes[shape].coords || where->bit_size != 32) {
		fail(t, "a call of %s without a texture of its kind and a sampler of the stage's", name);
		return true;
	}
	if (shapes[shape].dim == GLSL_SAMPLER_DIM_CUBE)         /* as for a sample */
		where = nir_fmul(b, where, nir_frcp(b, nir_fmax_abs_vec_comp(b, where)));
	if (shapes[shape].array)                                /* all have the same levels */
		where = nir_pad_vector_imm_int(b, where, 0, where->num_components + 1);
	t->out->textures |= 1u << texture->buffer;
	t->out->samplers |= 1u << sampler->buffer;
	t->out->units[texture->buffer] = (uint8_t)texture->buffer;
	if (shape == SHAPE_3D)
		t->out->textures_3d |= 1u << texture->buffer;
	set(t, i, plain(t, nir_channel(b, level_asked(t, texture, sampler, where), cut ? 0 : 1)));
	return true;
}

static nir_def *
row_word(nir_builder *b, nir_def *row, unsigned at)
{
	return nir_load_global(b, 1, 32, nir_iadd_imm(b, row, at), .align_mul = AIR_ROW_BYTES, .align_offset = at, .access = ACCESS_NON_WRITEABLE | ACCESS_CAN_REORDER);
}

static bool
texture_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	if (starts(name, "air.get_read_sampler") && n == 0) {
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = SAMPLER;
		value->buffer = NO_SAMPLER;
		set(t, i, value);
		return true;
	}
	if (starts_with(name, "air.write_imageblock_slice_to_texture_"))
		return slice_write(t, i, name, n), true;
	if (starts_with(name, "air.write_texture_"))
		return image_write(t, i, name, n), true;
	if (starts_with(name, "air.atomic_") && strstr(name, "_explicit_texture_") != NULL)
		return image_atomic(t, i, name, n), true;
	if (starts_with(name, "air.fence_texture_")) {
		/* what this thread wrote is there when it reads the texture next */
		nir_barrier(b, .execution_scope = SCOPE_NONE, .memory_scope = SCOPE_DEVICE, .memory_semantics = NIR_MEMORY_ACQ_REL,
			    .memory_modes = nir_var_image);
		return true;
	}
	if (starts_with(name, "air.is_null_texture_") || starts_with(name, "air.is_null_depth_")) {
		/* a place without a texture: the plug-in says 0 for its levels (Mesa makes at least 1 of a width) */
		struct value *texture = get(t, LLVMGetOperand(i, 0));
		if (t->failed)
			return true;
		if (texture->kind != TEXTURE) {
			fail(t, "a call of %s without a texture", name);
			return true;
		}
		if (texture->row != NULL) {
			set(t, i, plain(t, nir_ieq_imm(b, row_word(b, texture->row, AIR_ROW_LEVELS), 0)));
			return true;
		}
		const unsigned kind = texture->shape;
		nir_tex_instr *tex = nir_tex_instr_create(b->shader, 0);
		tex->op = nir_texop_query_levels;
		tex->sampler_dim = shapes[kind].dim;
		tex->is_array = shapes[kind].array;
		tex->dest_type = nir_type_int32;
		tex->texture_index = tex->backend_flags = texture->buffer;
		nir_def_init(&tex->instr, &tex->def, nir_tex_instr_dest_size(tex), 32);
		nir_builder_instr_insert(b, &tex->instr);
		t->out->textures |= 1u << texture->buffer;
		set(t, i, plain(t, nir_ieq_imm(b, &tex->def, 0)));
		return true;
	}
	static const struct { const char *prefix; enum operation operation; bool depth, compare; } kinds[] = {
		{ "air.sample_compare_depth_", SAMPLE, true, true }, { "air.sample_depth_", SAMPLE, true, false },
		{ "air.sample_texture_", SAMPLE, false, false }, { "air.gather_compare_depth_", GATHER, true, true },
		{ "air.gather_depth_", GATHER, true, false }, { "air.gather_texture_", GATHER, false, false },
		{ "air.read_depth_", READ, true, false }, { "air.read_texture_", READ, false, false },
		{ "air.get_width_texture_", WIDTH, false, false }, { "air.get_width_depth_", WIDTH, true, false },
		{ "air.get_height_texture_", HEIGHT, false, false }, { "air.get_height_depth_", HEIGHT, true, false },
		{ "air.get_depth_texture_", DEPTH, false, false }, { "air.get_num_mip_levels_texture_", LEVELS, false, false },
		{ "air.get_num_mip_levels_depth_", LEVELS, true, false }, { "air.get_array_size_texture_", LAYERS, false, false },
		{ "air.get_array_size_depth_", LAYERS, true, false }, { "air.get_num_samples_texture_", SAMPLES, false, false },
		{ "air.get_num_samples_depth_", SAMPLES, true, false },
	};
	unsigned k = 0;
	while (k < sizeof(kinds) / sizeof(kinds[0]) && strncmp(name, kinds[k].prefix, strlen(kinds[k].prefix)) != 0)
		k++;
	if (k == sizeof(kinds) / sizeof(kinds[0]))
		return false;
	enum operation operation = kinds[k].operation;
	const bool depth = kinds[k].depth, compare = kinds[k].compare;
	unsigned length = 0;
	const char *after = name + strlen(kinds[k].prefix);
	const int shape = shape_of(after, &length);
	if (shape < 0) {
		fail(t, "a call of %s: not written", name);
		return true;
	}
	if (operation == SAMPLE && strncmp(after + length, "_grad", 5) == 0)
		operation = SAMPLE_GRAD;
	const bool array = shapes[shape].array;
	const unsigned coords = shapes[shape].coords;
	const bool query = operation >= WIDTH;

	struct value *texture = get(t, LLVMGetOperand(i, 0));
	/* the compilers before Metal 3 made reads without a sampler, and without an offset */
	const bool old = operation == READ && LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(i, 1))) != LLVMPointerTypeKind;
	struct value *sampler = query || old ? NULL : get(t, LLVMGetOperand(i, 1));
	if (t->failed)
		return true;
	if (texture->kind == TEXTURE && texture->image && texture->shape == (unsigned)shape && operation == READ) {
		image_read(t, i, texture);
		return true;
	}
	if (texture->kind != TEXTURE || (texture->image && !query) || texture->shape != (unsigned)shape || (sampler != NULL && sampler->kind != SAMPLER)
	    || (sampler != NULL && (sampler->buffer == NO_SAMPLER) != (operation == READ))) {
		fail(t, "a call of %s without a texture of its kind and a sampler of the stage's", name);
		return true;
	}

	if (query && texture->row != NULL) {
		static const unsigned words[] = { [WIDTH] = AIR_ROW_WIDTH, [HEIGHT] = AIR_ROW_HEIGHT, [DEPTH] = AIR_ROW_DEPTH, [LAYERS] = AIR_ROW_LAYERS,
						  [LEVELS] = AIR_ROW_LEVELS, [SAMPLES] = AIR_ROW_SAMPLES };
		nir_def *word = row_word(b, texture->row, words[operation]);
		if (operation == LEVELS) /* a place without a texture has none, by which it is known, and says one, as on Apple's GPUs */
			word = nir_umax(b, word, nir_imm_int(b, 1));
		if (n > 1 && (operation == WIDTH || operation == HEIGHT || operation == DEPTH)) {
			nir_def *level = number(t, LLVMGetOperand(i, 1));
			if (t->failed)
				return true;
			/* (a place without a texture has no size) */
			word = nir_umax(b, nir_ushr(b, word, level), nir_umin(b, word, nir_imm_int(b, 1)));
		}
		set(t, i, plain(t, word));
		return true;
	}
	/* queries: the sizes that Mesa's compiler reads from uniforms */
	if (query) {
		nir_tex_instr *tex = nir_tex_instr_create(b->shader, operation == LEVELS || operation == SAMPLES ? 0 : 1);
		tex->op = operation == LEVELS ? nir_texop_query_levels : operation == SAMPLES ? nir_texop_texture_samples : nir_texop_txs;
		tex->sampler_dim = shapes[shape].dim;
		tex->is_array = array;
		tex->dest_type = nir_type_int32;
		tex->texture_index = texture->buffer;
		tex->backend_flags = texture->buffer;
		unsigned size = 1;
		if (tex->op == nir_texop_txs) {
			/* the number of an array's layers comes after its sizes, whatever the level */
			nir_def *level = n > 1 && operation != LAYERS ? number(t, LLVMGetOperand(i, 1)) : nir_imm_int(b, 0);
			if (t->failed)
				return true;
			tex->src[0] = nir_tex_src_for_ssa(nir_tex_src_lod, level);
			size = (shape == SHAPE_3D ? 3 : shape == SHAPE_BUFFER ? 1 : 2) + array;
		}
		nir_def_init(&tex->instr, &tex->def, size, 32);
		nir_builder_instr_insert(b, &tex->instr);
		t->out->textures |= 1u << texture->buffer;
		const unsigned which = operation == WIDTH ? 0 : operation == HEIGHT ? 1 : operation == DEPTH ? 2 : operation == LAYERS ? size - 1 : 0;
		nir_def *answer = nir_channel(b, &tex->def, MIN2(which, size - 1));
		/* (as above: 0 is how the plug-in says that there is none) */
		set(t, i, plain(t, operation == LEVELS ? nir_umax(b, answer, nir_imm_int(b, 1)) : answer));
		return true;
	}

	/* What it gives: a structure of a pixel (or one number of depth) and 8 bits. What was compiled for macOS 10.14 and older gets the
	 * pixel alone, and names no least level. */
	LLVMTypeRef type = LLVMTypeOf(i);
	const bool alone = LLVMGetTypeKind(type) != LLVMStructTypeKind;
	if (!alone && LLVMCountStructElementTypes(type) != 2) {
		fail(t, "a call of %s with another result than is written", name);
		return true;
	}
	LLVMTypeRef pixel = alone ? type : LLVMStructGetTypeAtIndex(type, 0);
	const unsigned components = components_of(pixel);
	nir_alu_type dest = is_float(pixel) ? nir_type_float32 : texture->type == nir_type_int32 || strstr(name, ".s.") != NULL ? nir_type_int32 : nir_type_uint32;
	if ((components != 4 && components != 1) || (depth && !is_float(pixel))) {
		fail(t, "a call of %s with a result of %u numbers", name, components);
		return true;
	}

	/* the arguments, one after the other as the kind of call has them */
	unsigned at = old ? 1 : 2;
	if (depth)
		at++;           /* i32 1 */
	nir_def *where = number(t, LLVMGetOperand(i, at++));
	nir_def *layer = NULL, *reference = NULL, *offset = NULL, *level = NULL, *least = NULL, *dx = NULL, *dy = NULL, *sample = NULL;
	nir_texop op = nir_texop_tex;
	unsigned component = 0;
	const unsigned place = operation == READ && (shape == SHAPE_CUBE || shape == SHAPE_CUBE_ARRAY) ? 2 : coords;
	if (t->failed)
		return true;
	if (where->num_components != place || where->bit_size != 32) {
		fail(t, "a call of %s with a place of %u numbers", name, where->num_components);
		return true;
	}
	/* The GPU takes a direction whose greatest part is 1, and Metal one of any length. (Mesa's nir_normalize_cubemap_coords() leaves
	 * gradients as they are, which then ask for another level.) */
	nir_def *shorter = NULL;
	if (shapes[shape].dim == GLSL_SAMPLER_DIM_CUBE && operation != READ) {
		shorter = nir_frcp(b, nir_fmax_abs_vec_comp(b, where));
		where = nir_fmul(b, where, shorter);
	}
	if (operation == READ) {
		op = is_multisampled(shape) ? nir_texop_txf_ms : nir_texop_txf;
		if (shape == SHAPE_CUBE || shape == SHAPE_CUBE_ARRAY) {
			/* a face, and the cube's number in an array: the GPU reads a cube as six layers of a 2D array */
			nir_def *face = number(t, LLVMGetOperand(i, at++));
			nir_def *cube = shape == SHAPE_CUBE_ARRAY ? number(t, LLVMGetOperand(i, at++)) : NULL;
			if (t->failed)
				return true;
			layer = cube != NULL ? nir_iadd(b, nir_imul_imm(b, cube, 6), face) : face;
		} else if (array) {
			layer = number(t, LLVMGetOperand(i, at++));
		}
		if (is_multisampled(shape)) {
			sample = number(t, LLVMGetOperand(i, at++));
		} else {
			if (!old && shapes[shape].offsets > 1) {
				if (!is_zero(LLVMGetOperand(i, at))) {
					fail(t, "a read with an offset: not written");
					return true;
				}
				at++;
			}
			if (shape != SHAPE_BUFFER)
				level = number(t, LLVMGetOperand(i, at++));
		}
	} else if (operation == SAMPLE_GRAD) {
		op = nir_texop_txd;
		if (array)
			layer = number(t, LLVMGetOperand(i, at++));
		if (compare)
			reference = number(t, LLVMGetOperand(i, at++));
		dx = number(t, LLVMGetOperand(i, at++));
		dy = number(t, LLVMGetOperand(i, at++));
		if (!alone) {
			if (!is_zero(LLVMGetOperand(i, at)))
				least = number(t, LLVMGetOperand(i, at));
			at++;
		}
		if (shapes[shape].offsets != 0) {
			at++;   /* i1 */
			if (!is_zero(LLVMGetOperand(i, at)))
				offset = number(t, LLVMGetOperand(i, at));
		}
	} else {
		if (array)
			layer = number(t, LLVMGetOperand(i, at++));
		if (compare)
			reference = number(t, LLVMGetOperand(i, at++));
		if (operation == GATHER) {
			op = nir_texop_tg4;
			if (shapes[shape].offsets != 0) {
				at++;   /* i1 */
				if (!is_zero(LLVMGetOperand(i, at)))
					offset = number(t, LLVMGetOperand(i, at));
				at++;
			}
			/* of depth there is one component, which the call does not name */
			if (!compare && !depth) {
				const int c = LLVMIsAConstantInt(LLVMGetOperand(i, at)) ? (int)LLVMConstIntGetZExtValue(LLVMGetOperand(i, at)) : -1;
				if (c < 0 || c > 3) {
					fail(t, "a gather of a component that is not a constant");
					return true;
				}
				component = (unsigned)c;
			}
		} else {
			if (shapes[shape].offsets != 0) {
				at++;   /* i1 */
				if (!is_zero(LLVMGetOperand(i, at)))
					offset = number(t, LLVMGetOperand(i, at));
				at++;
			}
			const int levelled = known(LLVMGetOperand(i, at++));
			if (levelled < 0) {
				fail(t, "a sample whose level or bias is not known before");
				return true;
			}
			LLVMValueRef amount = LLVMGetOperand(i, at++);
			if (!alone && !is_zero(LLVMGetOperand(i, at)))
				least = number(t, LLVMGetOperand(i, at));
			/* with a level the GPU takes that one; without, the one that the picture's size on the screen asks for, moved by
			 * a bias; outside fragments there is no picture to go by */
			if (levelled || b->shader->info.stage != MESA_SHADER_FRAGMENT) {
				op = nir_texop_txl;
				level = levelled ? number(t, amount) : nir_imm_float(b, 0);
			} else if (!is_zero(amount)) {
				op = nir_texop_txb;
				level = number(t, amount);
			}
			/* a least level the GPU has not: the level that it would take, asked for first, then a sample at a level */
			if (least != NULL && !t->failed) {
				if (op != nir_texop_txl) {
					nir_def *place = where;
					if (layer != NULL) {
						nir_def *parts[4];
						for (unsigned c = 0; c < where->num_components; c++)
							parts[c] = nir_channel(b, where, c);
						parts[where->num_components] = nir_u2f32(b, layer);
						place = nir_vec(b, parts, where->num_components + 1);
					}
					nir_def *lod = nir_channel(b, level_asked(t, texture, sampler, place), 1); /* as the picture asks, not yet cut to the levels */
					level = level != NULL ? nir_fadd(b, lod, level) : lod;
					op = nir_texop_txl;
				}
				level = nir_fmax(b, level, least);
				least = NULL;
			}
		}
	}
	if (t->failed)
		return true;
	if (coords == 1 && shape != SHAPE_BUFFER) {     /* on the middle of the one line */
		where = nir_vec2(b, where, op == nir_texop_txf ? nir_imm_int(b, 0) : nir_imm_float(b, 0.5f));
		if (offset != NULL && offset->num_components == 1)
			offset = nir_vec2(b, offset, nir_imm_int(b, 0));
	}
	if (dx != NULL && shorter != NULL) {
		/* Apple's GPUs leave out how the direction changes along its greatest part, and so choose the level by the rest alone */
		nir_def *size = nir_fabs(b, where), *x = nir_channel(b, size, 0), *y = nir_channel(b, size, 1), *z = nir_channel(b, size, 2);
		nir_def *along_x = nir_iand(b, nir_fge(b, x, y), nir_fge(b, x, z));
		nir_def *along_y = nir_iand(b, nir_inot(b, along_x), nir_fge(b, y, z));
		nir_def *along = nir_vec3(b, along_x, along_y, nir_inot(b, nir_ior(b, along_x, along_y)));
		dx = nir_bcsel(b, along, nir_imm_float(b, 0), nir_fmul(b, dx, shorter));
		dy = nir_bcsel(b, along, nir_imm_float(b, 0), nir_fmul(b, dy, shorter));
	}
	if (offset != NULL && (offset->num_components != MAX2(shapes[shape].offsets, 2) || offset->bit_size != 32)) {
		fail(t, "a texture call with an offset of %u numbers", offset->num_components);
		return true;
	}
	/* the array's index after the place, a float for a sample and an integer for a read */
	if (layer != NULL) {
		if (shape == SHAPE_CUBE_ARRAY && operation != READ) {
			/* The texture's record counts the faces, for reads; so the GPU does not keep the cube's number in the array itself */
			nir_tex_instr *size = nir_tex_instr_create(b->shader, 1);
			size->op = nir_texop_txs;
			size->sampler_dim = GLSL_SAMPLER_DIM_CUBE;
			size->is_array = true;
			size->dest_type = nir_type_int32;
			size->texture_index = size->backend_flags = texture->buffer;
			size->src[0] = nir_tex_src_for_ssa(nir_tex_src_lod, nir_imm_int(b, 0));
			nir_def_init(&size->instr, &size->def, 3, 32);
			nir_builder_instr_insert(b, &size->instr);
			layer = nir_umin(b, layer, nir_iadd_imm(b, nir_channel(b, &size->def, 2), -1));
		}
		nir_def *index = op == nir_texop_txf || op == nir_texop_txf_ms ? layer : nir_u2f32(b, layer);
		nir_def *parts[4];
		for (unsigned c = 0; c < where->num_components; c++)
			parts[c] = nir_channel(b, where, c);
		parts[where->num_components] = index;
		where = nir_vec(b, parts, where->num_components + 1);
	}
	nir_tex_src sources[9];
	unsigned count = 0;
	sources[count++] = nir_tex_src_for_ssa(nir_tex_src_coord, where);
	if (level != NULL)
		sources[count++] = nir_tex_src_for_ssa(op == nir_texop_txb ? nir_tex_src_bias : nir_tex_src_lod, level);
	if (offset != NULL)
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_offset, offset);
	if (reference != NULL)
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_comparator, reference);
	if (least != NULL)
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_min_lod, least);
	if (dx != NULL) {
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_ddx, dx);
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_ddy, dy);
	}
	if (sample != NULL)
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_ms_index, sample);
	if (texture->row != NULL)
		sources[count++] = nir_tex_src_for_ssa(nir_tex_src_texture_handle, texture->row);
	nir_tex_instr *tex = nir_tex_instr_create(b->shader, count);
	for (unsigned s = 0; s < count; s++)
		tex->src[s] = sources[s];
	tex->op = op;
	/* a cube read is of six layers */
	tex->sampler_dim = operation == READ && (shape == SHAPE_CUBE || shape == SHAPE_CUBE_ARRAY) ? GLSL_SAMPLER_DIM_2D : shapes[shape].dim;
	tex->is_array = layer != NULL;
	tex->is_shadow = compare;
	tex->is_new_style_shadow = compare && operation != GATHER; /* one number comes back; four of a gather */
	tex->component = component;
	tex->dest_type = depth || compare ? nir_type_float32 : dest;
	tex->coord_components = where->num_components;
	tex->texture_index = texture->buffer;
	const bool read = operation == READ;
	tex->sampler_index = read ? 0 : sampler->buffer + (tex->dest_type == nir_type_float32 ? 0 : AIR_NEAREST);
	tex->backend_flags = texture->buffer;   /* Mesa's compiler, as we change it, finds here how wide the numbers come back */
	const unsigned size = compare && operation != GATHER ? 1 : 4;
	nir_def_init(&tex->instr, &tex->def, size, 32);
	nir_builder_instr_insert(b, &tex->instr);
	if (!read)
		t->out->samplers |= 1u << sampler->buffer;
	if (texture->row != NULL) {
		if (compare || shape == SHAPE_CUBE_ARRAY || shape == SHAPE_1D || shape == SHAPE_1D_ARRAY)
			fail(t, "a call of %s of a texture out of an array of more than %u", name, AIR_TEXTURES);
		tex->texture_non_uniform = true;
		goto known_by_row;
	}
	t->out->textures |= 1u << texture->buffer;
	if (is_float(pixel) && !is_short_float(LLVMGetTypeKind(pixel) == LLVMVectorTypeKind ? LLVMGetElementType(pixel) : pixel))
		t->out->whole |= 1u << texture->buffer;
	if (shape == SHAPE_3D)
		t->out->textures_3d |= 1u << texture->buffer;
	if (shape == SHAPE_1D || shape == SHAPE_1D_ARRAY)
		t->out->textures_line |= 1u << texture->buffer;
	if (!read && !compare && operation != GATHER && tex->dest_type == nir_type_float32)
		t->out->met[texture->buffer] |= 1u << sampler->buffer;
	if (compare)
		t->out->compared |= 1u << texture->buffer;
	else
		t->out->units[texture->buffer] = (uint8_t)texture->buffer;

known_by_row:;
	nir_def *result = &tex->def;
	if (components == 1 && size == 4)
		result = nir_channel(b, result, 0);     /* a depth read or sampled without a reference */
	else if (components == 4 && size == 1)
		result = nir_vec4(b, result, result, result, result);
	if (narrow_of(pixel) != 0)
		result = nir_iand_imm(b, result, narrow_of(pixel) == 8 ? 0xff : 0xffff); /* as numbers of 8 and 16 bits are here */
	if (alone) {
		set(t, i, plain(t, result));
		return true;
	}
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = AGGREGATE;
	value->count = 2;
	value->fields = rzalloc_array(b->shader, struct value *, 2);
	value->fields[0] = plain(t, result);
	value->fields[1] = plain(t, nir_imm_int(b, 0));      /* the 8 bits after the pixel, of no use here: 0 */
	set(t, i, value);
	return true;
}

/* ---- textures and samplers that are chosen while running ----
 *
 * V3D has no register for a texture: the program's stream of uniforms names them. So a texture that depends on an index, a branch or
 * what is in memory is a number here, one more than its number among the function's textures, and each call that takes it is done for
 * each texture that it can be, under the condition that it is that one: right for threads that choose differently, and one call again
 * where Mesa finds out which it is (a loop that it unrolls). A number has the 64 bits in memory that Metal has for the texture.
 *
 * What can be chosen from: an array among the arguments; an array in an argument buffer, which has a number for each of its places;
 * what memory of the function's own holds. What cannot, since there is no end to it: textures of one of several argument buffers
 * (an array of structures behind a pointer), and those behind a pointer that is itself in a buffer. */

static struct value *load_pointer(struct translator *t, LLVMTypeRef type, struct value *from);
static const struct leaf *leaf_at(const struct value *from);
static uint32_t *offer(struct translator *t, const struct value *texture);
static uint32_t among(const struct value *value);
static bool alike(const struct value *a, const struct value *b);
static uint32_t all_of(struct translator *t, const struct value *like);
static nir_def *number_as(struct translator *t, const struct value *value, const struct value *like, uint32_t *which);

/* What stands for a texture, a sampler or a pointer in 64 bits of memory, its low word: a number as above; the GPU's address; of
 * threadgroup memory how far into it, from SHARED_START on. NULL: nothing does (a pointer to a variable of the function's own). */
nir_def *
number_of(struct translator *t, const struct value *value)
{
	nir_builder *b = &t->b;
	if (value->kind == TEXTURE || value->kind == SAMPLER) {
		if (value->row != NULL)
			return NULL;
		if (value->def != NULL)
			return value->def;
		if (value->buffer == NO_SAMPLER)
			return NULL;
		*(value->kind == TEXTURE ? &t->numbered : &t->numbered_samplers) |= 1u << value->buffer;
		return nir_imm_int(b, (int)value->buffer + 1);
	}
	if (value->kind != POINTER || value->listed != 0)
		return NULL;
	if (value->null)
		return nir_imm_int(b, 0);
	if (value->space == SHARED_SPACE)
		return nir_iadd_imm(b, value->def, SHARED_START);
	nir_def *address = address_of(t, value);
	t->raws |= value->raw;
	return address != NULL ? nir_iadd(b, address, value->def) : NULL;
}

/* The numbers that a texture or a sampler can have, as a mask; 0 for what is none */
static uint32_t
among(const struct value *value)
{
	if (value->kind != TEXTURE && value->kind != SAMPLER)
		return 0;
	return value->def != NULL ? value->among : value->buffer < 32 ? 1u << value->buffer : 0;
}

/* Whether a call can take the one for the other: textures of one kind, or samplers; or one of them is none */
static bool
alike(const struct value *a, const struct value *b)
{
	return a->kind != b->kind ? a->null || b->null : a->shape == b->shape && a->type == b->type && a->image == b->image && a->depth == b->depth;
}

/* The number of what is one of two ways to a texture or a sampler of the kind `like`, and in `which` what it can be. What came out of
 * memory of the function's own as an integer can be any that it has. NULL: it is none. */
static nir_def *
number_as(struct translator *t, const struct value *value, const struct value *like, uint32_t *which)
{
	if (value->kind == POINTER && !value->null && value->address != NULL && value->layout == NULL) {
		t->raws |= value->raw;
		*which |= all_of(t, like);
		return nir_iadd(&t->b, value->address, value->def);
	}
	*which |= among(value);
	return alike(value, like) ? number_of(t, value) : NULL;
}

/* All that the function has of a kind, so far, for a choice among them whose ways are not all known: see settle() */
static uint32_t
all_of(struct translator *t, const struct value *like)
{
	uint32_t mask = 0;
	for (unsigned k = 0; k < AIR_TEXTURES && like->kind == TEXTURE; k++) {
		const struct value *has = t->textures[k];
		if (has != NULL && has->shape == like->shape && has->depth == like->depth && has->image == like->image && has->type == like->type)
			mask |= 1u << k;
	}
	for (unsigned k = 0; k < AIR_SAMPLERS + AIR_OWN_SAMPLERS && like->kind == SAMPLER; k++)
		mask |= t->samplers[k] != NULL ? 1u << k : 0;
	*(like->kind == SAMPLER ? &t->offered_samplers : offer(t, like)) &= mask;
	t->offers = true;
	return mask;
}

/* The place among what was offered (struct translator) for a texture of a kind */
static uint32_t *
offer(struct translator *t, const struct value *texture)
{
	const unsigned holds = texture->type == nir_type_int32 ? 1 : texture->type == nir_type_uint32 ? 2 : 0;
	return &t->offered[texture->shape][texture->depth][texture->image][holds];
}

/* A value as a texture (or a sampler) for a call that takes one of the kind `like`: as it is; or, of 64 bits out of memory, one of
 * all that the function has of the kind (`any_image`: written or not; `any_type`: whatever numbers it holds). NULL: refused. */
static struct value *
as_resource(struct translator *t, struct value *value, const struct value *like, bool any_image, bool any_type, const char *name)
{
	if (value->kind == like->kind || (value->kind == POINTER && value->null))
		return value;
	if (value->kind != POINTER || value->address == NULL || value->raw || value->variable != NULL || value->layout != NULL) {
		fail(t, value->raw ? "a call of %s with a texture or a sampler found through memory" : "a call of %s without a texture of its kind and a sampler of the stage's", name);
		return NULL;
	}
	struct value *one = rzalloc(t->b.shader, struct value);
	*one = *like;
	one->def = nir_iadd(&t->b, value->address, value->def);
	if (like->kind == SAMPLER)
		one->among = all_of(t, like);
	/* A slice's name does not say whether its integers have a sign: the texture that is found does */
	const bool either = starts_with(name, "air.write_imageblock_slice_") && like->type != nir_type_float32;
	for (unsigned k = 0; k < 6 && like->kind == TEXTURE; k++) {
		static const nir_alu_type types[] = { nir_type_float32, nir_type_int32, nir_type_uint32 };
		struct value kind = *like;
		kind.image = k >= 3;
		kind.type = types[k % 3];
		if ((any_image || kind.image == like->image) && (any_type || kind.type == like->type || (either && kind.type != nir_type_float32)))
			one->among |= all_of(t, &kind);
	}
	if (one->among == 0) {
		fail(t, "a call of %s with a texture or a sampler out of memory, and the function has none of the kind", name);
		return NULL;
	}
	return one;
}

/* At the end of the function: whether all whose numbers went into memory, or through a branch, were among those that each choice there
 * was made of. One that came later than a choice, in a loop, was not: then the function is to be translated once more. */
static void
settle(struct translator *t)
{
	if (t->failed)
		return;
	/* memory whose type said nothing of what is where */
	for (unsigned k = 0; k < t->touch_count; k++) {
		const struct touch *one = &t->touches[k];
		for (unsigned n = 0; n < t->touch_count && (one->how == LOADED || one->how == STORED); n++) {
			const struct touch *other = &t->touches[n];
			if (other->how == (one->how == LOADED ? FILLED : GOT_OUT) && meet(one, other))
				*(one->how == LOADED ? &t->raws : &t->leaves) = true;
		}
	}
	bool late = (t->numbered_samplers & ~t->offered_samplers) != 0;
	for (unsigned k = 0; k < AIR_TEXTURES; k++)
		late |= (t->numbered & 1u << k) != 0 && t->textures[k] != NULL && (*offer(t, t->textures[k]) & 1u << k) == 0;
	if (t->offers && t->raws)
		fail(t, "textures in memory of the function's own, with what may be textures out of a buffer");
	else if (t->leaves && (t->numbered | t->numbered_samplers) != 0)
		fail(t, "a store into a buffer of what may be a texture or a sampler, whose number there is not the function's");
	else if (late) {
		struct ahead *ahead = t->ahead;
		fail(t, "a texture or a sampler that is put into memory after a choice of what is there");
		ahead->retry = !ahead->again;
		ahead->again = true;
		for (unsigned k = 0; k < AIR_TEXTURES; k++) {
			if (t->textures[k] != NULL) {
				ahead->textures |= 1u << k;
				ahead->texture[k] = *t->textures[k];
				ahead->texture_places[k] = t->out->texture_places[k];
			}
		}
		for (unsigned k = 0; k < AIR_SAMPLERS; k++) {
			if (t->samplers[k] != NULL) {
				ahead->samplers |= 1u << k;
				ahead->sampler[k] = *t->samplers[k];
				ahead->sampler_places[k] = t->out->sampler_places[k];
			}
		}
		ahead->own_sampler_count = t->out->own_sampler_count;
		memcpy(ahead->own_samplers, t->out->own_samplers, sizeof(ahead->own_samplers));
		memcpy(ahead->own_biases, t->out->own_biases, sizeof(ahead->own_biases));
	}
}

/* What the translation before came to, with the numbers that it had there */
static void
foresee(struct translator *t)
{
	const struct ahead *ahead = t->ahead;
	for (unsigned k = 0; k < AIR_TEXTURES + AIR_SAMPLERS && ahead->again; k++) {
		const bool texture = k < AIR_TEXTURES;
		const unsigned at = texture ? k : k - AIR_TEXTURES;
		if (((texture ? ahead->textures : ahead->samplers) >> at & 1) != 0 && !t->failed)
			number_like(t, texture ? &ahead->texture[at] : &ahead->sampler[at], texture ? ahead->texture_places[at] : ahead->sampler_places[at], at);
	}
	for (unsigned k = 0; k < ahead->own_sampler_count; k++) {
		struct value *value = rzalloc(t->b.shader, struct value);
		value->kind = SAMPLER;
		value->buffer = AIR_SAMPLERS + k;
		t->samplers[value->buffer] = value;
		t->out->own_samplers[k] = ahead->own_samplers[k];
		t->out->own_biases[k] = ahead->own_biases[k];
	}
	t->out->own_sampler_count = ahead->own_sampler_count;
}

/* What a call gives that has no texture: zeros, and yes for "is it null" */
static struct value *
nothing(struct translator *t, LLVMTypeRef type, bool yes)
{
	nir_builder *b = &t->b;
	if (LLVMGetTypeKind(type) == LLVMStructTypeKind) {
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = AGGREGATE;
		value->count = LLVMCountStructElementTypes(type);
		value->fields = rzalloc_array(b->shader, struct value *, value->count);
		for (unsigned k = 0; k < value->count; k++)
			value->fields[k] = nothing(t, LLVMStructGetTypeAtIndex(type, k), yes);
		return value;
	}
	if (bits_of(type) == 0)
		return plain(t, nir_imm_int(b, 0));
	return plain(t, bits_of(type) == 1 && yes ? nir_imm_true(b) : nir_imm_zero(b, components_of(type), bits_of(type)));
}

/* Which operand of a write is what it writes: the one of four numbers. 0: none */
static unsigned
written_operand(LLVMValueRef i, unsigned n)
{
	for (unsigned at = 1; at < n; at++)
		if (components_of(LLVMTypeOf(LLVMGetOperand(i, at))) == 4)
			return at;
	return 0;
}

/* Which operand of a read, or of a write of operand `written`, is the level. 0: none. It comes after what is written; in a read after the
 * place, its layer and its offset. An i32 of what the function may do with the texture follows it, but in Metal 1 nothing does. */
static unsigned
level_operand(LLVMValueRef i, unsigned n, unsigned shape, unsigned written)
{
	if (shape == SHAPE_BUFFER || is_multisampled(shape) || n < 3)
		return 0;
	unsigned at = written + 1;
	if (written == 0 && LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(i, 1))) == LLVMPointerTypeKind)
		at = n - 2;             /* since Metal 3 */
	else if (written == 0)
		at = 2 + (shape == SHAPE_CUBE || shape == SHAPE_CUBE_ARRAY) + shapes[shape].array;
	return at < n ? at : 0;
}

/* A texture that is written, at a level of it. The GPU writes the level that the texture's record names, so each level is a texture with
 * a number of its own (struct air_place); of a level that is known only while running, one for each that a texture can have. */
static struct value *
at_level(struct translator *t, struct value *texture, LLVMValueRef operand)
{
	nir_builder *b = &t->b;
	enum { LEVELS_MOST = 13 };       /* of 4096 pixels */
	nir_def *level = number(t, operand);
	uint64_t known = 0;
	const bool is_known = !t->failed && known_number(level, &known);
	if (t->failed || (is_known && known == 0))
		return texture;
	if (is_known && known >= LEVELS_MOST) {
		fail(t, "a write to level %u of a texture", (unsigned)known);
		return NULL;
	}
	struct value *value = rzalloc(b->shader, struct value);
	*value = *texture;
	value->def = nir_imm_int(b, 0);
	value->among = 0;
	value->index = NULL;
	const uint32_t which = among(texture);
	u_foreach_bit(at, which) {
		if (!t->textures[at]->image) {
			/* only read, which the call does at any level */
			value->def = nir_bcsel(b, nir_ieq_imm(b, texture->def, at + 1), nir_imm_int(b, (int)at + 1), value->def);
			value->among |= 1u << at;
			continue;
		}
		for (unsigned k = is_known ? (unsigned)known : 0; k < (is_known ? (unsigned)known + 1 : LEVELS_MOST); k++) {
			struct air_place place = t->out->texture_places[at];
			place.level = (uint8_t)k;
			struct value *one = numbered_like(t, t->textures[at], place);
			if (one == NULL)
				return NULL;
			if (texture->def == NULL && is_known)
				return one;
			nir_def *is = is_known ? NULL : nir_ieq_imm(b, level, k);
			if (texture->def != NULL) {
				nir_def *that = nir_ieq_imm(b, texture->def, at + 1);
				is = is != NULL ? nir_iand(b, is, that) : that;
			}
			value->def = nir_bcsel(b, is, nir_imm_int(b, (int)one->buffer + 1), value->def);
			value->among |= 1u << one->buffer;
		}
	}
	return value;
}

/* A call on a texture that is known */
static bool
one_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	return level_call(t, i, name, n) || texture_call(t, i, name, n);
}

/* A call that takes a texture, whatever way the texture came. false: another call. */
static bool
chosen_texture(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	LLVMTypeRef type = LLVMTypeOf(i);
	if (starts_with(name, "air.get_null_texture_") || starts_with(name, "air.get_null_depth_") || starts_with(name, "air.get_null_sampler")) {
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = POINTER;
		value->def = nir_imm_int(b, 0);
		value->null = true;
		set(t, i, value);
		return true;
	}
	/* "air.sample_compare_depth_2d.f32": what it does, "texture" or "depth", the shape */
	static const char *const takes[] = { "air.sample_", "air.gather_", "air.read_", "air.write_", "air.get_width_", "air.get_height_", "air.get_depth_",
		"air.get_num_mip_levels_", "air.get_array_size_", "air.get_num_samples_", "air.is_null_", "air.atomic_", "air.calculate_" };
	unsigned k = 0;
	while (k < ARRAY_SIZE(takes) && !starts_with(name, takes[k]))
		k++;
	const char *texture_at = strstr(name, "_texture_"), *depth_at = strstr(name, "_depth_");
	const char *kind = k == ARRAY_SIZE(takes) ? NULL : texture_at != NULL ? texture_at + 9 : depth_at != NULL ? depth_at + 7 : NULL;
	unsigned length = 0;
	const int shape = kind != NULL ? shape_of(kind, &length) : -1;
	if (shape < 0 || n == 0 || LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(i, 0))) != LLVMPointerTypeKind)
		return one_call(t, i, name, n);
	const bool sampled = (k < 2 || k == ARRAY_SIZE(takes) - 1) && n > 1;
	struct value *texture = get(t, LLVMGetOperand(i, 0)), *sampler = sampled ? get(t, LLVMGetOperand(i, 1)) : NULL;
	if (t->failed)
		return true;
	/* the operands stand for each in turn; they are instructions or arguments, or they would be known */
	LLVMValueRef operand = LLVMGetOperand(i, 0), second = sampler != NULL ? LLVMGetOperand(i, 1) : NULL;
	struct value *texture_before = texture, *sampler_before = sampler;
	const bool atomic = starts_with(name, "air.atomic_");
	/* (a slice of an image block is in the threadgroup's memory; the level comes before its last two arguments) */
	const bool slice = starts_with(name, "air.write_imageblock_slice_");
	const unsigned value_at = k == 3 && !slice ? written_operand(i, n) : 0;
	const unsigned level = slice ? n - 3 : k == 2 || k == 3 ? level_operand(i, n, (unsigned)shape, value_at) : 0;
	if (texture->kind == TEXTURE && texture->image && level != 0) {
		texture = at_level(t, texture, LLVMGetOperand(i, level));
		if (t->failed)
			return true;
	}
	if (texture->kind == TEXTURE && texture->def == NULL && (sampler == NULL || (sampler->kind == SAMPLER && sampler->def == NULL))) {
		if (texture == texture_before)
			return one_call(t, i, name, n);
		set(t, operand, texture);
		const bool called = one_call(t, i, name, n);
		set(t, operand, texture_before);
		return called;
	}
	LLVMTypeRef pixel = slice ? slice_type(t, name) : k == 3 ? LLVMTypeOf(LLVMGetOperand(i, value_at)) : LLVMGetTypeKind(type) == LLVMStructTypeKind ? LLVMStructGetTypeAtIndex(type, 0) : NULL;
	const struct value like = { .kind = TEXTURE, .shape = (unsigned)shape, .depth = texture_at == NULL, .image = k == 3 || atomic,
				    .type = (pixel == NULL && !atomic) || (pixel != NULL && is_float(pixel)) ? nir_type_float32 : strstr(name, ".s.") != NULL ? nir_type_int32 : nir_type_uint32 };
	const struct value any_sampler = { .kind = SAMPLER };
	const bool found = texture->kind != TEXTURE && !texture->null;
	texture = as_resource(t, texture, &like, k == 2 || (k >= 4 && k <= 10), (k >= 4 && k <= 10) || k == ARRAY_SIZE(takes) - 1, name);
	sampler = sampler != NULL && !t->failed ? as_resource(t, sampler, &any_sampler, false, false, name) : NULL;
	if (!t->failed && found && level != 0)
		texture = at_level(t, texture, LLVMGetOperand(i, level));
	if (t->failed)
		return true;
	const bool is_null = starts_with(name, "air.is_null_"), gives = LLVMGetTypeKind(type) != LLVMVoidTypeKind;
	if (texture->null || (sampler != NULL && sampler->null)) {
		if (gives)
			set(t, i, nothing(t, type, is_null));
		return true;
	}
	struct value *holder = gives ? holder_of(t, type) : NULL;
	if (gives && holder == NULL) {
		fail(t, "a call of %s with a result that is not written, of a texture chosen while running", name);
		return true;
	}
	nir_block *done = new_block(t);
	const uint32_t among = texture->def != NULL ? texture->among : 1u << texture->buffer;
	const uint32_t samplers = sampler == NULL ? 1 : sampler->def != NULL ? sampler->among : sampler->buffer < 32 ? 1u << sampler->buffer : 0;
	if (samplers == 0) {
		fail(t, "a call of %s without a sampler", name);
		return true;
	}
	const bool together = sampler != NULL && texture->index != NULL && texture->index == sampler->index;
	u_foreach_bit(at, among) {
		u_foreach_bit(with, samplers) {
			if (t->failed)
				return true;
			if (together && texture->places[at] != sampler->places[with])
				continue;
			nir_def *is = texture->def != NULL ? nir_ieq_imm(b, texture->def, at + 1) : NULL;
			if (sampler != NULL && sampler->def != NULL && !together) {
				nir_def *that = nir_ieq_imm(b, sampler->def, with + 1);
				is = is != NULL ? nir_iand(b, is, that) : that;
			}
			nir_block *this = new_block(t), *next = new_block(t);
			nir_goto_if(b, this, is, next);
			b->cursor = nir_after_block(this);
			set(t, operand, t->textures[at]);
			if (sampler != NULL && sampler->def != NULL)
				set(t, second, t->samplers[with]);
			if (!one_call(t, i, name, n))
				fail(t, "a call of %s: not written", name);
			if (!t->failed && gives && !hold(t, holder, get(t, i)))
				fail(t, "a call of %s with another result than is written", name);
			nir_goto(b, done);
			b->cursor = nir_after_block(next);
		}
	}
	set(t, operand, texture_before);
	if (second != NULL)
		set(t, second, sampler_before);
	if (gives && !t->failed && !hold(t, holder, nothing(t, type, is_null)))
		fail(t, "a call of %s with another result than is written", name);
	nir_goto(b, done);
	b->cursor = nir_after_block(done);
	if (gives && !t->failed)
		set(t, i, held(t, holder));
	return true;
}

/* What an argument buffer has where a pointer into it leads. NULL: no texture, no sampler and no pointer. */
static const struct leaf *
leaf_at(const struct value *from)
{
	const struct layout *layout = from->layout;
	if (layout == NULL || layout->size == 0 || from->fixed < 0 || from->fixed >= UINT32_MAX)
		return NULL;
	const uint32_t inside = (uint32_t)from->fixed % layout->size;
	for (unsigned k = 0; k < layout->count; k++)
		if (layout->leaves[k].offset == inside)
			return &layout->leaves[k];
	return NULL;
}

enum { MOST_CHOSEN = 16 };              /* places of argument buffers that one pointer may lead to */

/* Puts the places that a pointer may lead to into a list. false: one is not a place in an argument buffer that is known now, but for a step in an
 * array of textures or samplers, or there are too many. Null is no place. */
static bool
add_places(struct translator *t, struct choice **list, const struct value *pointer)
{
	if (pointer->kind != POINTER)
		return false;
	if (pointer->null)
		return true;
	const struct choice *of = pointer->choice;
	if (of == NULL && (pointer->address != NULL || pointer->variable != NULL || pointer->listed != 0 || pointer->layout == NULL || pointer->spread || pointer->loose))
		return false;
	if (of != NULL && (of->def != pointer->def || of->address != pointer->address))
		return false;
	const unsigned more = of != NULL ? of->count : 1;
	if (*list == NULL)
		*list = rzalloc_size(t->b.shader, sizeof(struct choice) + MOST_CHOSEN * sizeof(struct value));
	if ((*list)->count + more > MOST_CHOSEN)
		return false;
	memcpy(&(*list)->places[(*list)->count], of != NULL ? of->places : pointer, more * sizeof(struct value));
	(*list)->count += more;
	return true;
}

/* The list as that of a pointer which was chosen just now. NULL: none, or of nulls alone */
static const struct choice *
choice_for(struct choice *list, const struct value *pointer)
{
	if (list == NULL || list->count == 0)
		return NULL;
	list->def = pointer->def;
	list->address = pointer->address;
	return list;
}

/* The list of a pointer that is a step further than `from`: a step of an instruction's, or of so many bytes. NULL: `from` had none */
static const struct choice *
choice_further(struct translator *t, const struct value *from, LLVMValueRef instruction, uint64_t bytes, const struct value *pointer)
{
	struct choice *list = NULL;
	if (from->choice == NULL || !add_places(t, &list, from))
		return NULL;
	for (unsigned k = 0; k < list->count; k++) {
		if (instruction != NULL)
			step_in(t, instruction, &list->places[k]);
		list->places[k].fixed += bytes;
	}
	return choice_for(list, pointer);
}

/* Whether a pointer leads to one of several textures or samplers in argument buffers, all of them at places that are known */
static bool
is_among_known(const struct value *from)
{
	const struct choice *of = from->kind == POINTER && !from->null ? from->choice : NULL;
	if (of == NULL || of->def != from->def || of->address != from->address)
		return false;
	for (unsigned k = 0; k < of->count; k++) {
		const struct value *place = &of->places[k];
		const struct leaf *leaf = place->spread || place->loose ? NULL : leaf_at(place);
		if (leaf == NULL || leaf->value.kind == POINTER)
			return false;
	}
	return true;
}

/* The texture or the sampler at a pointer that is_among_known(): a number for each place that it may be, and that of the one where the pointer is */
static struct value *
load_among_known(struct translator *t, const struct value *from)
{
	nir_builder *b = &t->b;
	struct value *value = rzalloc(b->shader, struct value);
	*value = leaf_at(&from->choice->places[0])->value;
	value->def = nir_imm_int(b, 0);
	for (unsigned n = 0; n < from->choice->count; n++) {
		const struct value *place = &from->choice->places[n];
		const struct leaf *leaf = leaf_at(place);
		if (leaf->value.kind != value->kind || !alike(&leaf->value, value)) {
			fail(t, "a texture or a sampler of one of several argument buffers, which have different kinds of them there");
			return NULL;
		}
		if (leaf->ordered && no_order(t, leaf->value.kind == TEXTURE))
			return NULL;
		t->out->buffers |= 1u << place->buffer;
		nir_def *here = from->address != NULL ? nir_ieq(b, from->address, address_of(t, place)) : NULL;
		for (unsigned k = 0; k < place->layout->count; k++) {
			const struct leaf *other = &place->layout->leaves[k];
			if (place->moved ? other->family != leaf->family : other != leaf)
				continue;
			const uint32_t offset = (uint32_t)place->fixed - leaf->offset + other->offset;
			const struct value *one = numbered_like(t, &leaf->value, (struct air_place){ .buffer = (uint8_t)place->buffer, .offset = offset });
			if (one == NULL)
				return NULL;
			nir_def *is = nir_ieq_imm(b, from->def, offset);
			value->def = nir_bcsel(b, here != NULL ? nir_iand(b, here, is) : is, nir_imm_int(b, (int)one->buffer + 1), value->def);
			value->among |= 1u << one->buffer;
			*(value->kind == TEXTURE ? &t->numbered : &t->numbered_samplers) |= 1u << one->buffer;
		}
	}
	return value;
}

/* A pointer, a texture or a sampler that is read: from memory of the function's own, from an array among the arguments, or from a buffer */
static struct value *
load_pointer(struct translator *t, LLVMTypeRef type, struct value *from)
{
	nir_builder *b = &t->b;
	const unsigned space = LLVMGetPointerAddressSpace(type);
	struct value *value = rzalloc(b->shader, struct value);
	uint64_t at = 0;
	if (from->listed != 0 && from->row != NULL) {
		nir_def *which = nir_umin(b, nir_ushr_imm(b, from->def, 3), nir_imm_int(b, (int)from->listed - 1));
		*value = *from->like;
		value->row = nir_iadd(b, from->row, nir_imul_imm(b, which, AIR_ROW_BYTES));
		return value;
	}
	if (from->listed != 0) {
		struct value **all = from->sampler ? t->samplers : t->textures;
		if (from->listed == 1 || known_number(from->def, &at)) {
			if (from->listed != 1 && (at % 8 != 0 || at / 8 >= from->listed)) {
				fail(t, "a texture or a sampler past the end of its array");
				return NULL;
			}
			return all[from->buffer + (from->listed != 1 ? at / 8 : 0)];
		}
		*value = *all[from->buffer];
		value->def = nir_iadd_imm(b, nir_ushr_imm(b, from->def, 3), from->buffer + 1);
		value->among = (from->listed == 32 ? ~0u : (1u << from->listed) - 1) << from->buffer;
		return value;
	}
	value->kind = POINTER;
	value->def = nir_imm_int(b, 0);
	value->space = space == 2 ? CONSTANT_SPACE : DEVICE_SPACE;
	t->made_pointers |= space == 1 || space == 2;
	if (from->null) {
		value->null = true;
		return value;
	}
	if (from->variable != NULL) {
		/* what a store held there; or what stands for it in the words of a place chosen while running */
		bool unsure = false;
		struct value *held = known_number(from->def, &at) ? held_at(t, from->variable, at, &unsure) : NULL;
		if (held != NULL)
			return held;
		if (space == 0) {
			fail(t, unsure ? "a load of a pointer to memory of the function's own that two branches stored" :
			     "a load of a pointer to memory of the function's own from memory where none was stored at a known place");
			return NULL;
		}
		value->address = memory_word(t, from->variable, from->def);
		if (is_of_group(type)) {
			value->space = SHARED_SPACE;
			value->def = nir_iadd_imm(b, value->address, -(int64_t)SHARED_START);
			value->address = NULL;
		}
		return value;
	}
	if (is_among_known(from))
		return load_among_known(t, from);
	const struct layout *layout = from->layout;
	if (layout != NULL && !from->loose) {
		const struct leaf *leaf = leaf_at(from);
		const uint32_t base = leaf != NULL ? (uint32_t)from->fixed - leaf->offset : 0;
		if (leaf != NULL && leaf->ordered && (leaf->value.kind == TEXTURE || t->writes_buffers) && no_order(t, leaf->value.kind == TEXTURE))
			return NULL;
		if (leaf != NULL && leaf->value.kind != POINTER) {
			const bool texture = leaf->value.kind == TEXTURE;
			if (from->address != NULL || from->spread) {
				fail(t, from->address != NULL ? "a texture or a sampler in an argument buffer behind a pointer"
				     : "a texture or a sampler of one of several argument buffers, chosen while running");
				return NULL;
			}
			t->out->buffers |= 1u << from->buffer;
			if (!from->moved)
				return numbered_like(t, &leaf->value, (struct air_place){ .buffer = (uint8_t)from->buffer, .offset = (uint32_t)from->fixed });
			/* one of an array: a number for each of its places */
			*value = leaf->value;
			value->def = nir_imm_int(b, 0);
			int64_t *places = rzalloc_array(b->shader, int64_t, 32);
			value->index = from->step != 0 ? from->index : NULL;
			value->places = places;
			for (unsigned k = 0; k < layout->count; k++) {
				if (layout->leaves[k].family != leaf->family)
					continue;
				const uint32_t offset = base + layout->leaves[k].offset;
				const struct value *one = numbered_like(t, &leaf->value, (struct air_place){ .buffer = (uint8_t)from->buffer, .offset = offset });
				if (one == NULL)
					return NULL;
				value->def = nir_bcsel(b, nir_ieq_imm(b, from->def, offset), nir_imm_int(b, (int)one->buffer + 1), value->def);
				value->among |= 1u << one->buffer;
				if (value->index != NULL) {
					const int64_t further = (int64_t)offset - from->fixed;
					places[one->buffer & 31] = further % (int64_t)from->step == 0 ? further / (int64_t)from->step : INT64_MIN;
				}
				*(texture ? &t->numbered : &t->numbered_samplers) |= 1u << one->buffer;
			}
			return value;
		}
		if (leaf != NULL)
			value->layout = leaf->inner;
		value->raw = leaf == NULL;
	} else {
		value->raw = true;
	}
	if (space != 1 && space != 2) {
		fail(t, "a pointer in a buffer that is not one to a buffer");
		return NULL;
	}
	value->address = load(t, from, LLVMInt32TypeInContext(LLVMGetModuleContext(t->module)));
	if (value->address != NULL) {
		t->finds = true;
	}
	return value;
}

/* The function with a body that a linked function's module makes visible */
LLVMValueRef
visible_of(LLVMModuleRef module)
{
	LLVMValueRef node, parts[16];
	if (LLVMGetNamedMetadataNumOperands(module, "air.visible") != 1)
		return NULL;
	LLVMGetNamedMetadataOperands(module, "air.visible", &node);
	return operands(node, parts, 16) >= 1 && parts[0] != NULL && LLVMIsAFunction(parts[0]) && LLVMCountBasicBlocks(parts[0]) != 0 ? parts[0] : NULL;
}

/* The body of a function that is called by reference: by the name that !air.visible_function_references gives the declaration
 * (or its own name without ".MTL_VISIBLE_FN_REF"), first among the names that Metal knows the linked functions by, then among those
 * of the linked modules; if none has that name, one module was linked and only one is asked for, the function that it makes visible.
 * A linked function may call others so. NULL: none, and `reference` says whether it is such a call, with the name in `wanted`. */
static LLVMValueRef
linked_definition(struct translator *t, LLVMValueRef declaration, char wanted[256], bool *reference)
{
	snprintf(wanted, 256, "%s", name_of(declaration));
	char *suffix = strstr(wanted, ".MTL_VISIBLE_FN_REF");
	/* only a reference: not Metal's own operations, which a linked function's module declares as any other (air.fwidth.f16) */
	const char *section = LLVMGetSection(declaration);
	*reference = suffix != NULL || (section != NULL && strcmp(section, "air.externally_defined") == 0);
	if (suffix != NULL)
		*suffix = 0;
	LLVMModuleRef caller = LLVMGetGlobalParent(declaration);
	LLVMValueRef references[64];
	const unsigned n = LLVMGetNamedMetadataNumOperands(caller, "air.visible_function_references");
	if (n <= 64) {
		LLVMGetNamedMetadataOperands(caller, "air.visible_function_references", references);
		for (unsigned k = 0; k < n; k++) {
			LLVMValueRef parts[8];
			if (operands(references[k], parts, 8) >= 3 && parts[1] == declaration && parts[2] != NULL) {
				snprintf(wanted, 256, "%s", string_of(parts[2]));
				*reference = true;
			}
		}
	}
	if (strncmp(wanted, "air.", 4) == 0 || strncmp(wanted, "llvm.", 5) == 0) {
		*reference = false;
		return NULL;
	}
	if (!*reference) {
		/* only declared: some dynamic library has it. (That an internal function of a module has the name means nothing) */
		for (unsigned k = 0; k < t->linked_count; k++) {
			LLVMValueRef f = strcmp(t->linked_names[k], V3DC_OF_LIBRARY) == 0 ? LLVMGetNamedFunction(t->linked[k], wanted) : NULL;
			if (f == NULL)
				continue;
			*reference = true;
			if (LLVMCountBasicBlocks(f) != 0 && LLVMGetLinkage(f) != LLVMInternalLinkage && LLVMGetLinkage(f) != LLVMPrivateLinkage)
				return f;
		}
		return NULL;
	}
	for (unsigned k = 0; k < t->linked_count; k++) {
		LLVMValueRef f = strcmp(t->linked_names[k], wanted) == 0 ? visible_of(t->linked[k]) : NULL;
		if (f != NULL)
			return f;
	}
	for (unsigned k = 0; k < t->linked_count; k++) {
		LLVMValueRef f = LLVMGetNamedFunction(t->linked[k], wanted);
		if (f != NULL && LLVMCountBasicBlocks(f) != 0)
			return f;
	}
	const bool alone = t->linked_count == 1 || (t->linked_count > 1 && strcmp(t->linked_names[1], V3DC_OF_LIBRARY) == 0); /* (libraries come last) */
	return alone && n <= 1 && caller == t->module ? visible_of(t->linked[0]) : NULL;
}

static bool comes_again(LLVMBasicBlockRef block);
static LLVMBasicBlockRef block_at(const struct spot *spot, unsigned depth);
static struct spot here(const struct translator *t);

/* air.atomic.global.<op>.<s|u>.i32(pointer, value, order, scope, i1) and air.atomic.local.<op> for threadgroup memory;
 * cmpxchg.weak takes (pointer, expected pointer, desired, order, order, scope, i1) */
static void
atomic_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	const char *rest = name + 11;
	const bool global = strncmp(rest, "global.", 7) == 0, local = strncmp(rest, "local.", 6) == 0;
	const char *op = rest + (global ? 7 : local ? 6 : 0);
	struct value *pointer = n > 0 ? get(t, LLVMGetOperand(i, 0)) : NULL;
	if (t->failed)
		return;
	if ((global || local) && pointer != NULL && pointer->kind == POINTER && pointer->null && pointer->variable == NULL && pointer->address == NULL && strncmp(op, "cmpxchg.", 8) != 0) {
		/* through no pointer, as a store: nothing (a builder of trees of Metal's has a counter that some of its kernels do not get) */
		if (LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMVoidTypeKind)
			finish(t, i, nir_imm_int(b, 0));
		return;
	}
	if ((!global && !local) || pointer == NULL || pointer->kind != POINTER || pointer->space == CONSTANT_SPACE
	    || (pointer->space == SHARED_SPACE) != (local && b->shader->info.stage != MESA_SHADER_FRAGMENT)) { /* (tile_memory()) */
		fail(t, "an atomic call of %s on memory that is not storage or threadgroup memory", name);
		return;
	}
	static const struct { const char *name; nir_atomic_op op; } kinds[] = {
		{ "add.", nir_atomic_op_iadd }, { "and.", nir_atomic_op_iand }, { "or.", nir_atomic_op_ior }, { "xor.", nir_atomic_op_ixor },
		{ "xchg.", nir_atomic_op_xchg }, { "max.s.", nir_atomic_op_imax }, { "max.u.", nir_atomic_op_umax },
		{ "min.s.", nir_atomic_op_imin }, { "min.u.", nir_atomic_op_umin }, { "sub.", nir_atomic_op_iadd },
	};
	const bool floats = strstr(op, "f32") != NULL;
	if (strstr(op, "i64") != NULL) {
		fail(t, "an atomic call of %s, of 64 bits: the GPU has none", name);
		return;
	}
	nir_def *result = NULL, *address = pointer->address != NULL ? nir_iadd(b, pointer->address, pointer->def) : NULL;
	if (strncmp(op, "load.", 5) == 0) {
		nir_def *at = place_to_read(t, pointer->def);
		/* (fold.c looks for loops that wait for another thread; what is not folded keeps the program that it had without it) */
		const enum gl_access_qualifier waits = t->folded ? ACCESS_COHERENT : 0;
		result = address != NULL ? nir_load_global(b, 1, 32, nir_iadd(b, pointer->address, at), .align_mul = 4, .access = waits)
			: pointer->space == DEVICE_SPACE ? nir_load_ssbo(b, 1, 32, nir_imm_int(b, pointer->buffer), at, .align_mul = 4, .access = waits)
							: nir_load_shared(b, 1, 32, at, .align_mul = 4, .access = waits);
	} else if (strncmp(op, "store.", 6) == 0) {
		nir_def *value = number(t, LLVMGetOperand(i, 1));
		if (t->failed)
			return;
		write_begins(t);
		if (address != NULL)
			nir_store_global(b, value, address, .align_mul = 4, .write_mask = 1);
		else if (pointer->space == DEVICE_SPACE)
			nir_store_ssbo(b, value, nir_imm_int(b, pointer->buffer), pointer->def, .align_mul = 4, .write_mask = 1);
		else
			nir_store_shared(b, value, pointer->def, .align_mul = 4, .write_mask = 1);
		write_ends(t);
		return;
	} else if (strncmp(op, "cmpxchg.", 8) == 0) {
		/* the expected value is read from where its pointer points and the value found written back there */
		struct value *expected = get(t, LLVMGetOperand(i, 1)), *in_memory = NULL;
		nir_def *desired = number(t, LLVMGetOperand(i, 2));
		if (t->failed || expected->variable == NULL || (expected->kind != LOCAL && expected->kind != POINTER)) {
			fail(t, "a compare and exchange whose expected value is not in a variable of the function's own");
			return;
		}
		if (expected->kind == POINTER) {
			/* in memory of the function's own, a word there */
			struct value *memory = expected;
			nir_def *wanted = memory_word(t, memory->variable, memory->def);
			expected = rzalloc(b->shader, struct value);
			*expected = (struct value){ .kind = LOCAL, .variable = nir_local_variable_create(b->impl, glsl_uint_type(), "expected") };
			nir_store_var(b, expected->variable, wanted, 1);
			in_memory = memory;
		}
		nir_def *wanted = nir_load_var(b, expected->variable);
		write_begins(t);
		nir_def *found = address != NULL
			? nir_global_atomic_swap(b, 32, address, wanted, desired, .atomic_op = nir_atomic_op_cmpxchg)
			: pointer->space == DEVICE_SPACE
			? nir_ssbo_atomic_swap(b, 32, nir_imm_int(b, pointer->buffer), pointer->def, wanted, desired, .atomic_op = nir_atomic_op_cmpxchg)
			: nir_shared_atomic_swap(b, 32, pointer->def, wanted, desired, .atomic_op = nir_atomic_op_cmpxchg);
		nir_store_var(b, expected->variable, found, 1);
		write_ends(t);
		found = nir_load_var(b, expected->variable);
		if (in_memory != NULL)
			nir_store_deref(b, memory_deref(t, in_memory->variable, in_memory->def), found, 1);
		/* the value that was found, which the function itself compares; a truth in modules of older compilers */
		finish(t, i, LLVMGetIntTypeWidth(LLVMTypeOf(i)) == 1 ? nir_ieq(b, found, wanted) : found);
		return;
	} else {
		unsigned k = 0;
		while (k < sizeof(kinds) / sizeof(kinds[0]) && strncmp(op, kinds[k].name, strlen(kinds[k].name)) != 0)
			k++;
		if (k == sizeof(kinds) / sizeof(kinds[0])) {
			fail(t, "an atomic call of %s: not written", name);
			return;
		}
		nir_def *value = number(t, LLVMGetOperand(i, 1));
		if (t->failed)
			return;
		if (strncmp(op, "sub.", 4) == 0)
			value = floats ? nir_fneg(b, value) : nir_ineg(b, value);
		/* the GPU adds whole numbers only: of floats lower_adds() makes a loop that exchanges the sum for what was there */
		nir_atomic_op operation = kinds[k].op;
		if (floats && operation == nir_atomic_op_iadd) {
			operation = nir_atomic_op_fadd;
			t->adds_floats = true;
		} else if (floats && operation != nir_atomic_op_xchg) {
			fail(t, "an atomic call of %s, of floats: not written", name);
			return;
		}
		nir_variable *before = t->inside != NULL ? nir_local_variable_create(b->impl, glsl_uint_type(), "before") : NULL;
		write_begins(t);
		result = address != NULL ? nir_global_atomic(b, 32, address, value, .atomic_op = operation)
			: pointer->space == DEVICE_SPACE
			? nir_ssbo_atomic(b, 32, nir_imm_int(b, pointer->buffer), pointer->def, value, .atomic_op = operation)
			: nir_shared_atomic(b, 32, pointer->def, value, .atomic_op = operation);
		if (before != NULL)
			nir_store_var(b, before, result, 1);
		write_ends(t);
		if (before != NULL)
			result = nir_load_var(b, before);
	}
	if (LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMVoidTypeKind)
		finish(t, i, result);
}

/* Whether the first `n` operands are floats */
static bool
floats_of(struct translator *t, LLVMValueRef i, unsigned n)
{
	for (unsigned k = 0; k < n; k++)
		if (!is_float(LLVMTypeOf(LLVMGetOperand(i, k))))
			return false;
	return true;
}

/* The integer calls: air.abs.s, min.s/u, max.s/u, clamp.s/u, clz, ctz, popcount, reverse_bits, extract_bits, insert_bits,
 * mul_hi, rotate, add_sat, sub_sat. Integers of 8 and 16 bits are kept in 32 with the bits above at zero: those that are
 * read with their sign are widened first, and finish() cuts the result again. NULL: not one of them. */
static nir_def *
integer_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n, nir_def **a)
{
	nir_builder *b = &t->b;
	if (n == 0 || is_float(LLVMTypeOf(LLVMGetOperand(i, 0))) || a[0]->bit_size == 1)
		return NULL;
	LLVMTypeRef type = LLVMTypeOf(LLVMGetOperand(i, 0));
	/* the type's own bits, and those that it is kept in */
	const unsigned width = narrow_of(type) != 0 ? narrow_of(type) : a[0]->bit_size, kept = a[0]->bit_size;
	const bool sign = strstr(name, ".s.") != NULL;
	nir_def *x[4];
	for (unsigned k = 0; k < n && k < 4; k++)
		x[k] = sign && k < n ? with_sign(t, a[k], LLVMTypeOf(LLVMGetOperand(i, k))) : a[k];
	if (starts(name, "air.abs") && n == 1) return sign ? nir_iabs(b, x[0]) : x[0];
	if (starts(name, "air.min") && n == 2) return sign ? nir_imin(b, x[0], x[1]) : nir_umin(b, x[0], x[1]);
	if (starts(name, "air.max") && n == 2) return sign ? nir_imax(b, x[0], x[1]) : nir_umax(b, x[0], x[1]);
	if (starts(name, "air.clamp") && n == 3)
		return sign ? nir_imin(b, nir_imax(b, x[0], x[1]), x[2]) : nir_umin(b, nir_umax(b, x[0], x[1]), x[2]);
	if (starts(name, "air.popcount") && n == 1) return resize(t, nir_bit_count(b, x[0]), kept, false);
	/* the highest bit of nought is -1 */
	if (starts(name, "air.clz") && n == 2 && kept == 64) return nir_u2u64(b, nir_isub_imm(b, 63, nir_ufind_msb(b, x[0])));
	if (starts(name, "air.clz") && n == 2) return nir_iadd_imm(b, nir_uclz(b, x[0]), -(int)(32 - width));
	if (starts(name, "air.ctz") && n == 2) {
		/* the count of a zero is its width */
		nir_def *lowest = nir_find_lsb(b, x[0]);
		return resize(t, nir_bcsel(b, nir_ieq_imm(b, x[0], 0), nir_imm_intN_t(b, width, 32), lowest), kept, false);
	}
	if (starts(name, "air.reverse_bits") && n == 1) return nir_ushr_imm(b, nir_bitfield_reverse(b, x[0]), kept - width);
	if (starts(name, "air.extract_bits") && n == 3) {
		nir_def *from = resize(t, a[1], 32, false), *count = resize(t, a[2], 32, false);
		return sign ? nir_ibitfield_extract(b, x[0], from, count) : nir_ubitfield_extract(b, x[0], from, count);
	}
	if (starts(name, "air.mul_hi") && n == 2) {
		if (width == kept)
			return sign ? nir_imul_high(b, x[0], x[1]) : nir_umul_high(b, x[0], x[1]);
		return sign ? nir_ishr_imm(b, nir_imul(b, x[0], x[1]), width) : nir_ushr_imm(b, nir_imul(b, x[0], x[1]), width);
	}
	if (starts(name, "air.rotate") && n == 2) {
		nir_def *by = nir_iand_imm(b, resize(t, a[1], 32, false), width - 1);
		nir_def *left = nir_ishl(b, x[0], by), *right = nir_ushr(b, x[0], nir_isub(b, nir_imm_int(b, width), by));
		return nir_bcsel(b, nir_ieq_imm(b, by, 0), x[0], nir_ior(b, left, right));
	}
	if ((starts(name, "air.add_sat") || starts(name, "air.sub_sat")) && n == 2) {
		const bool add = name[4] == 'a';
		if (width < 32) {
			nir_def *v = add ? nir_iadd(b, x[0], x[1]) : nir_isub(b, x[0], x[1]);
			const int64_t high = sign ? (1 << (width - 1)) - 1 : (1 << width) - 1, low = sign ? -(1 << (width - 1)) : 0;
			return nir_imin(b, nir_imax(b, v, nir_imm_int(b, (int)low)), nir_imm_int(b, (int)high));
		}
		if (width == 64) {
			nir_def *v = add ? nir_iadd(b, x[0], x[1]) : nir_isub(b, x[0], x[1]);
			if (!sign)
				return add ? nir_bcsel(b, nir_ult(b, v, x[0]), nir_imm_int64(b, -1), v)
					   : nir_bcsel(b, nir_ult(b, x[0], x[1]), nir_imm_int64(b, 0), v);
			/* over the end if the operands' signs (the second's turned round for a difference) are not the result's */
			nir_def *turned = nir_ixor(b, x[0], v), *other = add ? nir_ixor(b, x[1], v) : nir_ixor(b, x[0], x[1]);
			nir_def *end = nir_ixor(b, nir_ishr_imm(b, x[0], 63), nir_imm_int64(b, INT64_MAX));
			return nir_bcsel(b, nir_ilt_imm(b, nir_iand(b, turned, other), 0), end, v);
		}
		return add ? (sign ? nir_iadd_sat(b, x[0], x[1]) : nir_uadd_sat(b, x[0], x[1]))
			   : (sign ? nir_isub_sat(b, x[0], x[1]) : nir_usub_sat(b, x[0], x[1]));
	}
	if (starts(name, "air.insert_bits") && n == 4) {
		nir_def *from = resize(t, a[2], 32, false), *count = resize(t, a[3], 32, false);
		if (kept == 32)
			return nir_bitfield_insert(b, a[0], a[1], from, count);
		nir_def *ones = nir_bcsel(b, nir_ige_imm(b, count, 64), nir_imm_int64(b, -1), nir_iadd_imm(b, nir_ishl(b, nir_imm_int64(b, 1), count), -1));
		nir_def *mask = nir_ishl(b, ones, from);
		return nir_ior(b, nir_iand(b, a[0], nir_inot(b, mask)), nir_iand(b, nir_ishl(b, a[1], from), mask));
	}
	if (starts(name, "air.abs_diff") && n == 2)
		return sign ? nir_isub(b, nir_imax(b, x[0], x[1]), nir_imin(b, x[0], x[1])) : nir_isub(b, nir_umax(b, x[0], x[1]), nir_umin(b, x[0], x[1]));
	if (starts(name, "air.hadd") && n == 2) {
		nir_def *half = nir_ixor(b, x[0], x[1]);
		return nir_iadd(b, nir_iand(b, x[0], x[1]), sign ? nir_ishr_imm(b, half, 1) : nir_ushr_imm(b, half, 1));
	}
	if (starts(name, "air.rhadd") && n == 2) {
		nir_def *half = nir_ixor(b, x[0], x[1]);
		return nir_isub(b, nir_ior(b, x[0], x[1]), sign ? nir_ishr_imm(b, half, 1) : nir_ushr_imm(b, half, 1));
	}
	if ((starts(name, "air.max3") || starts(name, "air.min3") || starts(name, "air.median3")) && n == 3) {
		nir_def *low = sign ? nir_imin(b, x[0], x[1]) : nir_umin(b, x[0], x[1]), *high = sign ? nir_imax(b, x[0], x[1]) : nir_umax(b, x[0], x[1]);
		if (starts(name, "air.max3")) return sign ? nir_imax(b, high, x[2]) : nir_umax(b, high, x[2]);
		if (starts(name, "air.min3")) return sign ? nir_imin(b, low, x[2]) : nir_umin(b, low, x[2]);
		return sign ? nir_imax(b, low, nir_imin(b, high, x[2])) : nir_umax(b, low, nir_umin(b, high, x[2]));
	}
	/* of numbers of 24 bits, which is all that they are for: the low 32 bits of the product */
	/* of numbers of 24 bits, which one instruction multiplies; of longer ones the result is anything */
	if ((starts(name, "air.mul24") && n == 2) || (starts(name, "air.mad24") && n == 3)) {
		nir_def *product = strncmp(name + 9, ".s", 2) == 0 ? nir_imul24(b, x[0], x[1]) : nir_umul24(b, x[0], x[1]);
		return n == 3 ? nir_iadd(b, product, x[2]) : product;
	}
	if ((starts(name, "air.mad_hi") || starts(name, "air.mad_sat")) && n == 3) {
		const bool sat = name[8] == 's';
		nir_def *low = nir_imul(b, x[0], x[1]);
		if (width < 32) {
			if (!sat) return nir_iadd(b, sign ? nir_ishr_imm(b, low, width) : nir_ushr_imm(b, low, width), x[2]);
			if (sign) return nir_imin(b, nir_imax(b, nir_iadd(b, low, x[2]), nir_imm_int(b, -(1 << (width - 1)))), nir_imm_int(b, (1 << (width - 1)) - 1));
			return nir_umin(b, nir_uadd_sat(b, low, x[2]), nir_imm_int(b, (1 << width) - 1));
		}
		nir_def *high = sign ? nir_imul_high(b, x[0], x[1]) : nir_umul_high(b, x[0], x[1]);
		if (!sat) return nir_iadd(b, high, x[2]);
		nir_def *sum = nir_iadd(b, low, x[2]);
		high = nir_iadd(b, high, nir_b2iN(b, nir_ult(b, sum, low), kept));
		if (!sign) return nir_bcsel(b, nir_ieq_imm(b, high, 0), sum, nir_imm_intN_t(b, -1, kept));
		high = nir_iadd(b, high, nir_ishr_imm(b, x[2], kept - 1));
		const int64_t most = kept == 64 ? INT64_MAX : INT32_MAX;
		return nir_bcsel(b, nir_ieq(b, high, nir_ishr_imm(b, sum, kept - 1)), sum,
				 nir_bcsel(b, nir_ilt_imm(b, high, 0), nir_imm_intN_t(b, -most - 1, kept), nir_imm_intN_t(b, most, kept)));
	}
	return NULL;
}

/* The texture, the sampler or the pointer `more` bytes behind a pointer. NULL: failed. */
struct value *
copied_pointer(struct translator *t, const struct value *from, uint64_t more, unsigned space)
{
	return load_parts(t, LLVMPointerTypeInContext(LLVMGetModuleContext(t->module), space), from, more);
}

/* After a copy out of a buffer into memory of the function's own, a word at a time: if it was an argument buffer, the textures and
 * samplers in what was copied are put there as their numbers, and the pointers known for what they point to */
static void
copy_places(struct translator *t, const struct value *to, const struct value *from, uint64_t bytes)
{
	const struct layout *layout = from->loose ? NULL : from->layout;
	t->raws |= from->raw || from->loose;
	if (layout == NULL || layout->size == 0 || from->fixed < 0)
		return;
	const uint64_t start = (uint64_t)from->fixed;
	for (uint64_t base = start - start % layout->size; base < start + bytes; base += layout->size) {
		for (unsigned k = 0; k < layout->count && !t->failed; k++) {
			const struct leaf *leaf = &layout->leaves[k];
			const uint64_t at = base + leaf->offset;
			if (at < start || at + 8 > start + bytes)
				continue;
			if (leaf->value.kind != POINTER && (from->spread || from->address != NULL)) {
				t->raws = true;         /* refused only if one is used */
				continue;
			}
			struct value *value = copied_pointer(t, from, at - start, leaf->value.kind == SAMPLER ? 2 : 1);
			if (value != NULL && (value->kind != POINTER || value->layout != NULL))
				store_parts(t, LLVMPointerTypeInContext(LLVMGetModuleContext(t->module), 1), to, at - start, value);
		}
	}
}

/* The threads that count in a SIMD group or a quad group: those of the grid. NULL: all do. Those beyond it, which go along where there
 * is a barrier, count where no other of their group runs: a loop that goes on until its threads together have found something would
 * not end for a group of nothing but them, and the GPU would hang. */
static nir_def *
counting(struct translator *t, bool quad)
{
	nir_builder *b = &t->b;
	if (t->inside == NULL)
		return NULL;
	nir_def *some = nir_ballot(b, 1, 32, t->inside);
	if (quad)
		some = nir_iand_imm(b, nir_ushr(b, some, nir_iand_imm(b, nir_load_subgroup_invocation(b), ~3)), 0xf);
	return nir_ior(b, t->inside, nir_ieq_imm(b, some, 0));
}

/* The value for the threads that count, and for the others what makes no difference to what the operation makes of all */
static nir_def *
counted(struct translator *t, nir_def *x, nir_op op, nir_def *counts)
{
	nir_builder *b = &t->b;
	if (counts == NULL)
		return x;
	const nir_const_value none = nir_alu_binop_identity(op, x->bit_size);
	return nir_bcsel(b, nir_replicate(b, counts, x->num_components), x, nir_replicate(b, nir_build_imm(b, 1, x->bit_size, &none), x->num_components));
}

/* The threads that run now and count, a bit for each of the SIMD group's; with a truth, those of them for which it holds */
static nir_def *
ballot(struct translator *t, nir_def *truth, nir_def *counts)
{
	nir_builder *b = &t->b;
	if (counts != NULL)
		truth = truth != NULL ? nir_iand(b, truth, counts) : counts;
	return nir_ballot(b, 1, 32, truth != NULL ? truth : nir_imm_true(b));
}

/* air.simd_<what>[.s|.u].<type> and air.quad_<what>: what the threads of a SIMD group or a quad group do together. In a fragment function
 * the helpers of a square of pixels count as the others do, on Apple's GPUs as on this one. True: it was one, translated or refused. */
static bool
lane_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	if (strncmp(name, "air.is_uniform.", 15) == 0 && n == 1) {
		/* asked for LLVM alone (llvm.assume): the program says that all threads have the same number there */
		finish(t, i, nir_imm_true(b));
		return true;
	}
	if (strncmp(name, "air.get_simdgroup_size.", 23) == 0 && n == 0) {
		finish(t, i, nir_imm_int(b, t->told));
		return true;
	}
	const bool quad = strncmp(name, "air.quad_", 9) == 0;
	if (!quad && strncmp(name, "air.simd_", 9) != 0)
		return false;
	const mesa_shader_stage stage = b->shader->info.stage;
	if (stage != MESA_SHADER_COMPUTE && stage != MESA_SHADER_FRAGMENT) {
		fail(t, "a call of %s, outside of kernels and fragment functions", name);
		return true;
	}
	const char *what = name + 9;
	nir_def *a[4] = { NULL, NULL, NULL, NULL }, *r = NULL;
	if (n > 4 || !numbers(t, i, n, false, a)) {
		fail(t, "a call of %s", name);
		return true;
	}
	/* this thread's place in its group of `size`, and the place of that group's first thread */
	const unsigned size = quad ? 4 : t->width;
	nir_def *lane = nir_load_subgroup_invocation(b), *me = quad ? nir_iand_imm(b, lane, 3) : lane;
	nir_def *first = quad ? nir_iand_imm(b, lane, ~3) : nir_imm_int(b, 0), *counts = counting(t, quad);
#define OF_GROUP(mask) (quad ? nir_iand_imm(b, nir_ushr(b, (mask), first), 0xf) : (mask))
	if (n == 0) {
		nir_def *now = ballot(t, NULL, counts);
		if (starts(what, "active_threads_mask")) r = resize(t, OF_GROUP(now), bits_of(LLVMTypeOf(i)), false);
		else if (starts(what, "is_first")) /* the GPU's own way leaves out the helpers of a square of pixels, which count in all else */
			r = quad || stage == MESA_SHADER_FRAGMENT ? nir_ieq(b, me, nir_find_lsb(b, OF_GROUP(now))) : nir_elect(b, 1);
		else if (starts(what, "is_helper_thread")) r = stage == MESA_SHADER_FRAGMENT ? nir_is_helper_invocation(b, 1) : nir_imm_false(b);
	} else if (n == 1 && a[0]->num_components == 1 && (a[0]->bit_size == 1 || starts(what, "vote_all") || starts(what, "vote_any"))) {
		/* a vote holds the threads for which something was true: all are the threads that a whole group has */
		if (starts(what, "vote_all") || starts(what, "vote_any")) {
			const uint32_t whole = size == 32 ? ~0u : (1u << size) - 1;
			nir_def *votes = nir_iand_imm(b, resize(t, a[0], 32, false), whole);
			r = what[6] == 'l' ? nir_ieq_imm(b, votes, whole) : nir_ine_imm(b, votes, 0);
		}
		else if (starts(what, "ballot")) r = resize(t, OF_GROUP(ballot(t, a[0], counts)), bits_of(LLVMTypeOf(i)), false);
		else if (starts(what, "all")) r = nir_ieq_imm(b, OF_GROUP(ballot(t, nir_inot(b, a[0]), counts)), 0);
		else if (starts(what, "any")) r = nir_ine_imm(b, OF_GROUP(ballot(t, a[0], counts)), 0);
	} else if (n == 1 && starts(what, "broadcast_first")) {
		r = quad ? nir_shuffle(b, a[0], nir_iadd(b, first, nir_find_lsb(b, OF_GROUP(ballot(t, NULL, counts))))) : nir_read_first_invocation(b, a[0]);
	} else if (n == 1 && a[0]->bit_size == 32) {
		static const struct { const char *name; nir_op floats, sign, no_sign; } kinds[] = {
			{ "sum", nir_op_fadd, nir_op_iadd, nir_op_iadd }, { "product", nir_op_fmul, nir_op_imul, nir_op_imul },
			{ "min", nir_op_fmin, nir_op_imin, nir_op_umin }, { "max", nir_op_fmax, nir_op_imax, nir_op_umax },
			{ "and", nir_num_opcodes, nir_op_iand, nir_op_iand }, { "or", nir_num_opcodes, nir_op_ior, nir_op_ior },
			{ "xor", nir_num_opcodes, nir_op_ixor, nir_op_ixor },
		};
		const bool with = strncmp(what, "prefix_inclusive_", 17) == 0, before = strncmp(what, "prefix_exclusive_", 17) == 0;
		LLVMTypeRef type = LLVMTypeOf(LLVMGetOperand(i, 0));
		const bool sign = strstr(what, ".s.") != NULL;
		unsigned k = 0;
		while (k < ARRAY_SIZE(kinds) && !starts(what + (with || before ? 17 : 0), kinds[k].name))
			k++;
		const nir_op op = k == ARRAY_SIZE(kinds) ? nir_num_opcodes : is_float(type) ? kinds[k].floats : sign ? kinds[k].sign : kinds[k].no_sign;
		if (op != nir_num_opcodes) {
			nir_def *x = counted(t, sign ? with_sign(t, a[0], type) : a[0], op, counts);
			if (quad) {
				/* the four one after the other, of those that run */
				const nir_const_value none = nir_alu_binop_identity(op, 32);
				nir_def *now = OF_GROUP(ballot(t, NULL, counts)), *nothing = nir_replicate(b, nir_build_imm(b, 1, 32, &none), x->num_components);
				r = nothing;
				for (unsigned other = 0; other < 4; other++) {
					nir_def *takes = nir_ine_imm(b, nir_iand_imm(b, now, 1 << other), 0);
					if (with || before)
						takes = nir_iand(b, takes, with ? nir_uge_imm(b, me, other) : nir_ult(b, nir_imm_int(b, (int)other), me));
					nir_def *theirs = nir_bcsel(b, nir_replicate(b, takes, x->num_components), nir_shuffle(b, x, nir_iadd_imm(b, first, other)), nothing);
					r = other == 0 ? theirs : nir_build_alu2(b, op, r, theirs);
				}
			} else if (with) {
				r = nir_inclusive_scan(b, x, .reduction_op = op);
			} else if (before) {
				r = nir_exclusive_scan(b, x, .reduction_op = op);
			} else {
				r = nir_reduce(b, x, .reduction_op = op);
			}
		}
	} else if (n == 2 && a[1]->num_components == 1 && a[1]->bit_size == 32) {
		/* the value of another thread, by its place in the group or by the distance to it. Where there is none it may be any; but a
		 * number that no thread of this GPU's groups has is meant for groups of 32 */
		uint64_t place = 0;
		if (known_number(a[1], &place) && (place & 0xffff) >= size) {
			fail(t, "a call of %s for a thread that a group of %u has not", name, size);
			return true;
		}
		nir_def *from = NULL;
		if (starts(what, "broadcast") || starts(what, "shuffle")) from = a[1];
		else if (starts(what, "shuffle_xor")) from = nir_ixor(b, me, a[1]);
		else if (starts(what, "shuffle_up") || starts(what, "shuffle_rotate_up")) from = nir_isub(b, me, a[1]);
		else if (starts(what, "shuffle_down") || starts(what, "shuffle_rotate_down")) from = nir_iadd(b, me, a[1]);
		if (from != NULL)
			r = nir_shuffle(b, a[0], nir_iadd(b, first, nir_iand_imm(b, from, size - 1)));
	} else if (n == 4 && a[2]->num_components == 1 && a[3]->num_components == 1 && a[0]->bit_size == 32 && a[1]->num_components == a[0]->num_components
		   && (starts(what, "shuffle_and_fill_up") || starts(what, "shuffle_and_fill_down"))) {
		/* the group in vectors of `modulo` threads, each followed (down) or preceded (up) by the same threads' second values */
		uint64_t modulo = 0;
		if (!known_number(a[3], &modulo) || modulo == 0 || modulo > size || (modulo & (modulo - 1)) != 0) {
			fail(t, "a call of %s among more threads than a group has, or a number of them that is not known", name);
			return true;
		}
		nir_def *in = nir_iand_imm(b, lane, modulo - 1), *start = nir_iand_imm(b, lane, ~(modulo - 1));
		const bool up = starts(what, "shuffle_and_fill_up");
		nir_def *from = up ? nir_isub(b, in, a[2]) : nir_iadd(b, in, a[2]);
		nir_def *index = nir_iadd(b, start, nir_iand_imm(b, from, modulo - 1));
		nir_def *own = up ? nir_uge(b, in, a[2]) : nir_ult_imm(b, from, modulo);
		r = nir_bcsel(b, nir_replicate(b, own, a[0]->num_components), nir_shuffle(b, a[0], index), nir_shuffle(b, a[1], index));
	}
#undef OF_GROUP
	if (r == NULL) {
		fail(t, "a call of %s", name);
		return true;
	}
	finish(t, i, r);
	return true;
}

/* x + y, and in `rest` what the rounding of it left out, exactly */
static nir_def *
sum_and_rest(nir_builder *b, nir_def *x, nir_def *y, nir_def **rest)
{
	nir_def *sum = nir_fadd(b, x, y), *second = nir_fsub(b, sum, x);
	*rest = nir_fadd(b, nir_fsub(b, x, nir_fsub(b, sum, second)), nir_fsub(b, y, second));
	return sum;
}

/* The upper 12 bits of a number's 24, to the nearest: what is left has 11 and a sign, products of such parts and their sums are exact */
static nir_def *
upper_part(nir_builder *b, nir_def *x)
{
	return nir_iand_imm(b, nir_iadd_imm(b, x, 0x800), 0xfffff000);
}

/* What the rounding of x * y, which is `product`, left out: exact, where the numbers are not too large or too small for the parts */
static nir_def *
rest_of_product(nir_builder *b, nir_def *x, nir_def *y, nir_def *product)
{
	nir_def *xu = upper_part(b, x), *xl = nir_fsub(b, x, xu), *yu = upper_part(b, y), *yl = nir_fsub(b, y, yu);
	return nir_fadd(b, nir_fadd(b, nir_fadd(b, nir_fsub(b, nir_fmul(b, xu, yu), product), nir_fmul(b, xu, yl)), nir_fmul(b, xl, yu)), nir_fmul(b, xl, yl));
}

/* x * y + z rounded once, for safe arithmetic: the GPU has no such operation. The product and the sum are made as two numbers each, a rounded
 * one and its rest. The rests are added so that the last bit says whether something was left out there ("rounded to odd"), then the last sum
 * rounds as if it had seen everything. Numbers too large or too small for the parts to be exact: as the GPU has it. */
static nir_def *
rounded_once(nir_builder *b, nir_def *x, nir_def *y, nir_def *z)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *plain = nir_fadd(b, nir_fmul(b, x, y), z);
	nir_def *product = nir_fmul(b, x, y), *left = rest_of_product(b, x, y, product);
	nir_def *low, *lower, *lowest;
	nir_def *some = sum_and_rest(b, z, left, &low);
	nir_def *most = sum_and_rest(b, product, some, &lower);
	nir_def *rest = sum_and_rest(b, low, lower, &lowest);
	/* one step towards what was left out, if the last bit is not set: away from nought if both have one sign */
	nir_def *even = nir_ieq_imm(b, nir_iand_imm(b, rest, 1), 0);
	nir_def *step = nir_bcsel(b, nir_ilt_imm(b, nir_ixor(b, rest, lowest), 0), nir_imm_int(b, -1), nir_imm_int(b, 1));
	rest = nir_bcsel(b, nir_iand(b, nir_fneu_imm(b, lowest, 0), even), nir_iadd(b, rest, step), rest);
	nir_def *all = nir_fadd(b, most, rest);
	/* exponents of the product and of the numbers that leave room for the parts */
	nir_def *size = nir_fabs(b, product);
	nir_def *fits = nir_iand(b, nir_fge_imm(b, size, 0x1p-76), nir_flt_imm(b, size, 0x1p126));
	fits = nir_iand(b, fits, nir_flt_imm(b, nir_fabs(b, z), 0x1p126));
	b->fp_math_ctrl = was;
	return nir_bcsel(b, fits, all, plain);
}

/* x * y + z rounded once, where leaves_rest(): the product and z nearly or wholly cancel each other out, or are the same number. Their sum is exact then, so that adding
 * the product's rest rounds once: a third of rounded_once()'s work, and the same bits. */
static nir_def *
rest_alone(nir_builder *b, nir_def *x, nir_def *y, nir_def *z)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *product = nir_fmul(b, x, y), *plain = nir_fadd(b, product, z), *size = nir_fabs(b, product);
	nir_def *fits = nir_iand(b, nir_fge_imm(b, size, 0x1p-76), nir_flt_imm(b, size, 0x1p126));
	nir_def *r = nir_bcsel(b, fits, nir_fadd(b, plain, rest_of_product(b, x, y, product)), plain);
	b->fp_math_ctrl = was;
	return r;
}

/* Whether a value is known to be a power of two in each part, with one sign or the other: a product with it is exact, and x * y + z rounds once as it is */
static bool
known_power_of_two(nir_def *x)
{
	if (x->bit_size != 32)
		return false;
	for (unsigned c = 0; c < x->num_components; c++) {
		const nir_scalar one = nir_scalar_chase_movs(nir_get_scalar(x, c));
		if (!nir_scalar_is_const(one))
			return false;
		const uint32_t bits = nir_scalar_as_uint(one), exponent = bits >> 23 & 0xff;
		if ((bits & 0x7fffff) != 0 || exponent == 0 || exponent == 0xff)
			return false;
	}
	return true;
}

/* x * y + z where the product is exact: rounded once as it is, if nothing is made of it that is only nearly the same */
static nir_def *
product_exact(nir_builder *b, nir_def *x, nir_def *y, nir_def *z)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *r = nir_fadd(b, nir_fmul(b, x, y), z);
	b->fp_math_ctrl = was;
	return r;
}

/* A number without its sign, and the arithmetic that it comes from, or NULL */
static nir_def *
without_sign(nir_def *x, nir_alu_instr **from)
{
	for (;;) {
		nir_alu_instr *alu = nir_src_as_alu(nir_src_for_ssa(x));
		*from = alu;
		if (alu == NULL || alu->op != nir_op_fneg || !nir_alu_src_is_trivial_ssa(&alu->src[0], alu->def.num_components))
			return x;
		x = alu->src[0].src.ssa;
	}
}

/* Whether two values are one, or the same known numbers, which are written down anew at each use: with one sign or the other, as x * -y stands for -(x * y) */
static bool
same_size(nir_def *x, nir_def *y)
{
	if (x == y || x->num_components != y->num_components || x->bit_size != 32 || y->bit_size != 32)
		return x == y;
	for (unsigned c = 0; c < x->num_components; c++) {
		const nir_scalar one = nir_scalar_chase_movs(nir_get_scalar(x, c)), two = nir_scalar_chase_movs(nir_get_scalar(y, c));
		if (!nir_scalar_is_const(one) || !nir_scalar_is_const(two) || ((nir_scalar_as_uint(one) ^ nir_scalar_as_uint(two)) & 0x7fffffff) != 0)
			return false;
	}
	return true;
}

/* Whether number k that an instruction calculates with is x, but for its sign */
static bool
takes(const nir_alu_instr *alu, unsigned k, nir_def *x)
{
	nir_alu_instr *ignored;
	if (!nir_alu_src_is_trivial_ssa(&alu->src[k], alu->def.num_components))
		return false;
	return same_size(without_sign(alu->src[k].src.ssa, &ignored), x);
}

/* Whether x * y + z is asked for what the rounding of another operation left out: z is the product of the two, or x a quotient or a root of z. Rounded twice
 * nothing is left of that. This is how programs calculate with two floats for one number, in fast functions too; any other fma() is off by the last digit
 * at most there, and 36 instructions shorter: MPSMatrix would be four times as long, and QuartzCore's functions for windows 4 % longer. */
static bool
leaves_rest(nir_def *x, nir_def *y, nir_def *z)
{
	nir_alu_instr *product, *quotient, *ignored;
	x = without_sign(x, &quotient);
	y = without_sign(y, &ignored);
	z = without_sign(z, &product);
	if (product != NULL && product->op == nir_op_fmul && takes(product, 0, x) && takes(product, 1, y))
		return true;
	return quotient != NULL && ((quotient->op == nir_op_fdiv && takes(quotient, 0, z) && takes(quotient, 1, y))
		|| (quotient->op == nir_op_fsqrt && x == y && takes(quotient, 0, z)));
}

/* Whether all parts of a value are the known float of these bits */
static bool
is_known(LLVMValueRef v, uint32_t bits)
{
	const bool vector = LLVMGetTypeKind(LLVMTypeOf(v)) == LLVMVectorTypeKind;
	for (unsigned k = 0; k < (vector ? LLVMGetVectorSize(LLVMTypeOf(v)) : 1); k++) {
		LLVMValueRef one = vector && LLVMIsConstant(v) ? LLVMGetAggregateElement(v, k) : v;
		LLVMBool lost;
		if (one == NULL || !LLVMIsAConstantFP(one) || LLVMGetTypeKind(LLVMTypeOf(one)) != LLVMFloatTypeKind || fui((float)LLVMConstRealGetDouble(one, &lost)) != bits)
			return false;
	}
	return true;
}

/* What v is the negative of, or NULL: "fneg x", or "-0.0 - x", as Metal's compiler writes it for macOS 13 and older */
static LLVMValueRef
negative_of(LLVMValueRef v)
{
	if (!LLVMIsAInstruction(v))
		return NULL;
	if (LLVMGetInstructionOpcode(v) == LLVMFNeg)
		return LLVMGetOperand(v, 0);
	LLVMValueRef zero = LLVMGetInstructionOpcode(v) == LLVMFSub ? LLVMGetOperand(v, 0) : NULL;
	if (zero == NULL || !LLVMIsConstant(zero))
		return NULL;
	const bool vector = LLVMGetTypeKind(LLVMTypeOf(zero)) == LLVMVectorTypeKind;
	for (unsigned k = 0; k < (vector ? LLVMGetVectorSize(LLVMTypeOf(zero)) : 1); k++) {
		LLVMValueRef one = vector ? LLVMGetAggregateElement(zero, k) : zero;
		LLVMBool lost;
		if (one == NULL || !LLVMIsAConstantFP(one))
			return NULL;
		const double is = LLVMConstRealGetDouble(one, &lost);
		if (is != 0 || !signbit(is))
			return NULL;
	}
	return LLVMGetOperand(v, 1);
}

/* A call of Metal's function `what` with so many arguments, or NULL */
static LLVMValueRef
call_of(LLVMValueRef v, const char *what, unsigned n)
{
	return LLVMIsACallInst(v) && LLVMIsAFunction(LLVMGetCalledValue(v)) && LLVMGetNumArgOperands(v) == n && starts(name_of(LLVMGetCalledValue(v)), what) ? v : NULL;
}

/* e^x written out in a program that wants safe arithmetic, with three fma() that are rounded once: 170 instructions on a V3D, in each sigmoid of a neural
 * network. exp2() of a product is wrong by what the product's rounding left out and log2(e)'s own rounding: r = x * log2(e), e = exp2(r),
 *	fma(e, fma(x, the rest of log2(e), fma(x, log2(e), -r)) * ln(2), e).
 * The innermost one is needed as it is. The others only add to a correction of 2^-17 of e or less, so that rounding them twice is seen in one of 100,000 numbers, by
 * its last digit, where the GPU's exp2() is off by more than that. NULL: i, an fma(), is not such a one. */
static nir_def *
power_of_e(struct translator *t, LLVMValueRef i)
{
	LLVMValueRef e = call_of(LLVMGetOperand(i, 0), "air.exp2", 1), more = LLVMGetOperand(i, 1);
	if (e == NULL || LLVMGetOperand(i, 2) != e || !LLVMIsAInstruction(more) || LLVMGetInstructionOpcode(more) != LLVMFMul || !is_known(LLVMGetOperand(more, 1), 0x3f317218))
		return NULL;
	LLVMValueRef second = call_of(LLVMGetOperand(more, 0), "air.fma", 3), first = second != NULL ? call_of(LLVMGetOperand(second, 2), "air.fma", 3) : NULL;
	LLVMValueRef r = LLVMGetOperand(e, 0);
	if (first == NULL || !is_known(LLVMGetOperand(second, 1), 0x32a57060) || !is_known(LLVMGetOperand(first, 1), 0x3fb8aa3b) || LLVMGetOperand(first, 0) != LLVMGetOperand(second, 0)
	    || !LLVMIsAInstruction(r) || LLVMGetInstructionOpcode(r) != LLVMFMul)
		return NULL;
	LLVMValueRef x = LLVMGetOperand(first, 0), minus = LLVMGetOperand(first, 2), from = LLVMGetOperand(r, 0);
	const bool turned = is_known(LLVMGetOperand(r, 1), 0xbfb8aa3b); /* r = y * -log2(e), where x = -y */
	if (turned ? negative_of(x) != from : from != x || !is_known(LLVMGetOperand(r, 1), 0x3fb8aa3b))
		return NULL;
	if (negative_of(minus) != r)
		return NULL;
	nir_builder *b = &t->b;
	nir_def *power = number(t, e), *product = number(t, r), *of = number(t, x);
	if (t->failed)
		return NULL;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *left = rest_of_product(b, of, nir_replicate(b, nir_imm_float(b, uif(0x3fb8aa3b)), of->num_components), product);
	/* (of an endless product nothing is left but what is no number: that has to stay so, as in the program; what is too small for the parts is nothing beside 1) */
	left = nir_fmul_imm(b, nir_fadd(b, left, nir_fmul_imm(b, of, uif(0x32a57060))), uif(0x3f317218));
	nir_def *result = nir_fadd(b, power, nir_fmul(b, power, left));
	b->fp_math_ctrl = was;
	return result;
}

/* c[0] + c[1] z + c[2] z^2 ...: the coefficients below are the best that there are of their number for the range named, by a fit of our own
 * to the function itself (least squares, weighted anew until the largest relative error is as small as it gets) */
static nir_def *
series(nir_builder *b, nir_def *z, const float *c, unsigned n)
{
	nir_def *r = nir_imm_float(b, c[n - 1]);
	while (--n > 0)
		r = nir_fadd_imm(b, nir_fmul(b, r, z), c[n - 1]);
	return r;
}

/* x + x z * series: a function that is nearly x near 0 keeps all its digits there */
static nir_def *
nearly(nir_builder *b, nir_def *x, nir_def *z, const float *c, unsigned n)
{
	return nir_fadd(b, x, nir_fmul(b, nir_fmul(b, x, z), series(b, z, c, n)));
}

/* `size`, which has no sign, with that of x */
static nir_def *
signed_as(nir_builder *b, nir_def *size, nir_def *x)
{
	return nir_ior(b, size, nir_iand_imm(b, x, 0x80000000));
}

/* How near a function has to come: to the few steps of a float that Metal promises of the precise ones, to what its fast ones give, or to
 * a step of a float of 16 bits */
enum care { CLOSE, FAST, HALF };

/* The angle whose tangent is x, of 0 to 1 */
static nir_def *
angle_of(nir_builder *b, nir_def *x, enum care care)
{
	static const float four[] = { -0.3321307301521301f, 0.18681415915489197f, -0.09409791976213455f, 0.02484027110040188f };
	static const float seven[] = { -0.3333239257335663f, 0.1997421383857727f, -0.14041326940059662f, 0.09968472272157669f, -0.06020311638712883f,
				       0.024734053760766983f, -0.0048225317150354385f };
	static const float eight[] = { -0.33333152532577515f, 0.19993773102760315f, -0.14211055636405945f, 0.10666004568338394f, -0.07552213966846466f,
				       0.04321185126900673f, -0.016367923468351364f, 0.0029206909239292145f };
	return nearly(b, x, nir_fmul(b, x, x), care == CLOSE ? eight : care == FAST ? seven : four, care == CLOSE ? 8 : care == FAST ? 7 : 4);
}

static nir_def *
arc_tangent(nir_builder *b, nir_def *x, enum care care)
{
	/* above 1 it is a quarter turn less the angle of 1 / x */
	nir_def *a = nir_fabs(b, x), *large = nir_fgt_imm(b, a, 1);
	nir_def *r = angle_of(b, nir_bcsel(b, large, nir_frcp(b, a), a), care);
	return signed_as(b, nir_bcsel(b, large, nir_fsub_imm(b, M_PI_2, r), r), x);
}

static nir_def *
arc_tangent_of_two(nir_builder *b, nir_def *y, nir_def *x, enum care care)
{
	nir_def *ax = nir_fabs(b, x), *ay = nir_fabs(b, y), *most = nir_fmax(b, ax, ay), *least = nir_fmin(b, ax, ay);
	/* what is so large that its inverse is nought to the GPU: both smaller */
	nir_def *scale = nir_bcsel(b, nir_fge_imm(b, most, 0x1p100), nir_imm_float(b, 0x1p-30), nir_imm_float(b, 1));
	nir_def *tangent = nir_fmul(b, nir_fmul(b, least, scale), nir_frcp(b, nir_fmul(b, most, scale)));
	/* of two endless ones the angle is that of two equal ones; of two noughts it is nought. (The precise function keeps this and what is
	 * not a number in fast arithmetic too, as Apple's does.) */
	if (care == CLOSE || (b->fp_math_ctrl & nir_fp_preserve_inf))
		tangent = nir_bcsel(b, nir_feq(b, least, most), nir_imm_float(b, 1), tangent);
	tangent = nir_bcsel(b, nir_feq_imm(b, least, 0), nir_imm_float(b, 0), tangent);
	nir_def *r = angle_of(b, tangent, care);
	r = nir_bcsel(b, nir_flt(b, ax, ay), nir_fsub_imm(b, M_PI_2, r), r);
	r = signed_as(b, nir_bcsel(b, nir_ilt_imm(b, x, 0), nir_fsub_imm(b, M_PI, r), r), y);
	if (care == CLOSE || (b->fp_math_ctrl & nir_fp_preserve_nan)) {
		const uint32_t was = b->fp_math_ctrl;
		b->fp_math_ctrl = nir_fp_no_fast_math;
		r = nir_bcsel(b, nir_ior(b, nir_fneu(b, x, x), nir_fneu(b, y, y)), nir_fadd(b, x, y), r);
		b->fp_math_ctrl = was;
	}
	return r;
}

/* The angle whose sine is x, or whose cosine is. Up to a half by a series; above, by the half of the angle that is left to a quarter turn,
 * whose sine is the root of (1 - x) / 2. */
static nir_def *
arc_sine(nir_builder *b, nir_def *x, enum care care, bool cosine)
{
	static const float two[] = { 0.16505776345729828f, 0.09429868310689926f };
	static const float four[] = { 0.1666557937860489f, 0.0754053145647049f, 0.040034979581832886f, 0.04995312541723251f };
	static const float five[] = { 0.16666752099990845f, 0.07495297491550446f, 0.04547037556767464f, 0.02417951449751854f, 0.04216630756855011f };
	nir_def *a = nir_fabs(b, x), *far = nir_fgt_imm(b, a, 0.5);
	nir_def *z = nir_bcsel(b, far, nir_fmul_imm(b, nir_fsub_imm(b, 1, a), 0.5), nir_fmul(b, a, a));
	nir_def *r = nearly(b, nir_bcsel(b, far, nir_fsqrt(b, z), a), z, care == CLOSE ? five : care == FAST ? four : two,
			    care == CLOSE ? 5 : care == FAST ? 4 : 2), *twice = nir_fadd(b, r, r);
	if (cosine)
		return nir_bcsel(b, far, nir_bcsel(b, nir_flt_imm(b, x, 0), nir_fsub_imm(b, M_PI, twice), twice),
				 nir_fsub_imm(b, M_PI_2, signed_as(b, r, x)));
	return signed_as(b, nir_bcsel(b, far, nir_fsub_imm(b, M_PI_2, twice), r), x);
}

/* x less `quarters` quarter turns, a whole number of up to 24 bits: this and a quarter turn in parts of 12, so that each product is exact, and
 * each difference. The GPU's own sine multiplies x by 1 / pi first and loses at 10,000 what it has to lose. `but_one`: one quarter turn
 * less than that many, which are an even number and may be one of more than 24 bits, that no float is next to. */
static nir_def *
without_quarters(nir_builder *b, nir_def *x, nir_def *quarters, bool but_one)
{
	static const float parts[] = { 0x1.92p+0f, 0x1.fb4p-12f, 0x1.444p-24f, 0x1.68c234p-39f };
	nir_def *most = nir_iand_imm(b, quarters, 0xfffff000), *rest = nir_fsub(b, quarters, most);
	if (but_one)
		rest = nir_fadd_imm(b, rest, -1);
	for (unsigned k = 0; k < 4; k++)
		x = nir_fsub(b, nir_fsub(b, x, nir_fmul_imm(b, most, parts[k])), nir_fmul_imm(b, rest, parts[k]));
	return x;
}

/* The same for numbers of 2^24 and more, for which a quarter turn would be needed with up to 150 bits: where in its turn the angle x is, from the
 * bits of 1 / (2 pi). x is a whole number of 24 bits times 2^n; of the turns that this makes the whole ones are left out, by beginning at
 * bit n, and of the rest the first 64 bits count. Gives the angle to the nearest half turn (`quarters`: quarter turn), after a quarter turn more for a
 * cosine, and in `odd` a sign's bit if the number of them is odd. */
static nir_def *
far_angle(nir_builder *b, nir_def *x, bool cosine, bool quarters, nir_def **odd)
{
	static const uint32_t turns[] = { 0x28be60db, 0x9391054a, 0x7f09d5f4, 0x7d4d3770, 0x36d8a566, 0x4f10e410, 0x7f9458ea };
	nir_def *size = nir_iand_imm(b, x, 0x7fffffff), *from = nir_iadd_imm(b, nir_ushr_imm(b, size, 23), -150);
	nir_def *digits = nir_ior_imm(b, nir_iand_imm(b, size, 0x007fffff), 0x00800000);
	nir_def *one = nir_ine_imm(b, nir_iand_imm(b, from, 32), 0), *two = nir_ine_imm(b, nir_iand_imm(b, from, 64), 0);
	nir_def *words[4], *bits[3];
	for (unsigned k = 0; k < 4; k++)
		words[k] = nir_bcsel(b, two, nir_bcsel(b, one, nir_imm_int(b, (int)turns[k + 3]), nir_imm_int(b, (int)turns[k + 2])),
				     nir_bcsel(b, one, nir_imm_int(b, (int)turns[k + 1]), nir_imm_int(b, (int)turns[k])));
	from = nir_iand_imm(b, from, 31);
	for (unsigned k = 0; k < 3; k++)
		bits[k] = nir_ior(b, nir_ishl(b, words[k], from), nir_ushr(b, nir_ushr_imm(b, words[k + 1], 1), nir_isub_imm(b, 31, from)));
	nir_def *carried = nir_umul_high(b, digits, bits[2]), *low = nir_iadd(b, nir_imul(b, digits, bits[1]), carried);
	nir_def *high = nir_iadd(b, nir_imul(b, digits, bits[0]), nir_umul_high(b, digits, bits[1]));
	high = nir_iadd(b, high, nir_b2i32(b, nir_ult(b, low, carried)));
	if (cosine)
		high = nir_iadd_imm(b, high, 0x40000000);
	const unsigned part = quarters ? 30 : 31;
	nir_def *whole = nir_ushr_imm(b, nir_iadd_imm(b, high, 1u << (part - 1)), part);
	high = nir_isub(b, high, nir_ishl_imm(b, whole, part));
	*odd = nir_ishl_imm(b, whole, 31);
	/* a sign, and a number without one: its first word may be nought, and the digits all in the second */
	nir_def *sign = nir_ishr_imm(b, high, 31);
	nir_def *r = nir_fadd(b, nir_fmul_imm(b, nir_u2f32(b, nir_ixor(b, high, sign)), 0x1p-31 * M_PI), nir_fmul_imm(b, nir_u2f32(b, nir_ixor(b, low, sign)), 0x1p-63 * M_PI));
	r = nir_ixor(b, r, nir_iand_imm(b, cosine ? sign : nir_ixor(b, sign, x), 0x80000000));
	return nir_bcsel(b, nir_flt_imm(b, size, INFINITY), r, nir_imm_float(b, NAN));
}

/* The angle and `odd` of far_angle() instead of those for which there is one, where x is large. Nobody else waits for it. */
static nir_def *
angle_left(struct translator *t, nir_def *x, nir_def *near, bool cosine, bool quarters, nir_def **odd)
{
	nir_builder *b = &t->b;
	const unsigned all = nir_component_mask(x->num_components);
	nir_variable *angle = nir_local_variable_create(b->impl, glsl_vec_type(x->num_components), "angle");
	nir_variable *turned = nir_local_variable_create(b->impl, glsl_ivec_type(x->num_components), "turned");
	nir_store_var(b, angle, near, all);
	nir_store_var(b, turned, *odd, all);
	nir_def *far = nir_fge_imm(b, nir_fabs(b, x), 0x1p24), *is;
	nir_block *large = new_block(t), *after = new_block(t);
	nir_goto_if(b, large, nir_bany(b, far), after);
	b->cursor = nir_after_block(large);
	nir_def *r = far_angle(b, x, cosine, quarters, &is);
	nir_store_var(b, angle, nir_bcsel(b, far, r, near), all);
	nir_store_var(b, turned, nir_bcsel(b, far, is, *odd), all);
	nir_goto(b, after);
	b->cursor = nir_after_block(after);
	*odd = nir_load_var(b, turned);
	return nir_load_var(b, angle);
}

/* The bit of a sign for a whole number, a float, that is odd, or 0. (A float of more than 24 bits is even.) */
static nir_def *
sign_of_odd(nir_builder *b, nir_def *whole)
{
	return nir_ishl_imm(b, nir_f2i32(b, nir_fmin(b, whole, nir_imm_float(b, 0x1p30))), 31);
}

/* The sine or cosine of x (`turns`: of x * pi) as close as a float is. What is left of x without the half turns is small, and exact; an odd
 * number of them turns the sign. A cosine is the sine a quarter turn on. */
static nir_def *
close_sine(struct translator *t, nir_def *x, bool cosine, bool turns)
{
	nir_builder *b = &t->b;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *r;
	if (cosine && turns) {
		/* without the whole turns, which leaves -1 to 1, and is exact: a half less its size is the sine's */
		nir_def *turn = nir_fround_even(b, nir_fmul_imm(b, x, 0.5)), *left = nir_fsub(b, x, nir_fadd(b, turn, turn));
		r = nir_fsin(b, nir_fmul_imm(b, nir_fsub_imm(b, 0.5, nir_fabs(b, left)), M_PI));
	} else {
		nir_def *halves = turns ? x : nir_fmul_imm(b, x, M_1_PI), *whole = nir_fround_even(b, cosine ? nir_fadd_imm(b, halves, 0.5) : halves);
		nir_def *left = turns ? nir_fmul_imm(b, nir_fsub(b, x, whole), M_PI) : without_quarters(b, x, nir_fadd(b, whole, whole), cosine);
		nir_def *odd = sign_of_odd(b, whole);
		if (!turns)
			left = angle_left(t, x, left, cosine, false, &odd);
		r = nir_ixor(b, nir_fsin(b, left), odd);
	}
	b->fp_math_ctrl = was;
	return r;
}

static nir_def *
close_tangent(struct translator *t, nir_def *x, bool turns)
{
	nir_builder *b = &t->b;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *quarters = nir_fround_even(b, nir_fmul_imm(b, x, turns ? 2 : M_2_PI));
	nir_def *left = turns ? nir_fmul_imm(b, nir_fsub(b, x, nir_fmul_imm(b, quarters, 0.5)), M_PI) : without_quarters(b, x, quarters, false);
	nir_def *turned = sign_of_odd(b, quarters);
	if (!turns)
		left = angle_left(t, x, left, false, true, &turned);
	nir_def *sine = nir_fsin(b, left), *cosine = nir_fcos(b, left), *odd = nir_ine_imm(b, turned, 0);
	nir_def *r = nir_fdiv(b, nir_bcsel(b, odd, nir_fneg(b, cosine), sine), nir_bcsel(b, odd, sine, cosine));
	b->fp_math_ctrl = was;
	return r;
}

/* x times 2^e: two powers of two, so that neither leaves the range of a float for what a float can hold */
static nir_def *
scaled(nir_builder *b, nir_def *x, nir_def *e)
{
	e = nir_imin(b, nir_imax(b, e, nir_imm_int(b, -252)), nir_imm_int(b, 254));
	nir_def *h = nir_ishr_imm(b, e, 1);
	return nir_fmul(b, nir_fmul(b, x, nir_ishl_imm(b, nir_iadd_imm(b, h, 127), 23)), nir_ishl_imm(b, nir_iadd_imm(b, nir_isub(b, e, h), 127), 23));
}

/* e^x or 10^x, times 2^more. x * log2(e) alone is rounded, and its error grows with x: the whole powers of two are taken off x first. */
static nir_def *
close_power(nir_builder *b, nir_def *x, bool ten, int more)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	const double by = ten ? M_LN10 / M_LN2 : M_LOG2E;
	nir_def *plain = nir_fmul_imm(b, x, by), *whole = nir_fround_even(b, plain);
	nir_def *left = nir_fsub(b, nir_fsub(b, x, nir_fmul_imm(b, whole, ten ? 0x1.344p-2 : 0x1.62ep-1)),
				 nir_fmul_imm(b, whole, ten ? 0x1.3509f6p-18 : 0x1.0bfbe8p-15));
	nir_def *r = scaled(b, nir_fexp2(b, nir_fmul_imm(b, left, by)), nir_iadd_imm(b, nir_f2i32(b, whole), more));
	r = nir_bcsel(b, nir_flt_imm(b, nir_fabs(b, plain), 250), r, nir_fexp2(b, plain));
	b->fp_math_ctrl = was;
	return r;
}

/* The hyperbolic functions and their inverses. Metal gives the formulas for the fast ones, and near 0 these take one number from another that
 * is nearly the same (Apple's GPUs lose as much there). Close: a series below, and the formula where nothing is lost. */
enum hyperbolic { SINH, TANH, ASINH, ATANH };

static nir_def *
hyperbolic(nir_builder *b, enum hyperbolic which, nir_def *x, bool close)
{
	static const struct { float below; unsigned n; float c[6]; } of[] = {
		[SINH] = { 1, 4, { 0.1666666716337204f, 0.008333349600434303f, 0.0001983615948120132f, 2.8169513370812638e-06f } },
		[TANH] = { 0.6f, 5, { -0.33333298563957214f, 0.13331924378871918f, -0.053783830255270004f, 0.020795971155166626f, -0.005895158275961876f } },
		[ASINH] = { 0.5f, 5, { -0.1666664332151413f, 0.0749865248799324f, -0.04438451677560806f, 0.028169123455882072f, -0.013237526640295982f } },
		[ATANH] = { 0.5f, 6, { 0.33333301544189453f, 0.20002518594264984f, 0.14222761988639832f, 0.11823729425668716f, 0.051358260214328766f,
				       0.17669115960597992f } },
	};
	nir_def *a = nir_fabs(b, x), *r;
	switch (which) {
	case SINH: {
		/* the half of e^x first: that of 89 is a float, e^89 is not. Without the sign: e^-89 is nought to the GPU, and its inverse none. */
		nir_def *e = close ? close_power(b, a, false, -1) : nir_fexp2(b, nir_fadd_imm(b, nir_fmul_imm(b, a, M_LOG2E), -1));
		r = signed_as(b, nir_fsub(b, e, nir_fmul_imm(b, nir_frcp(b, e), 0.25)), x);
		break;
	}
	case TANH: {
		/* 1 - 2 / (e^2x + 1), with x cut to where the result is 1 or -1 in floats anyway */
		nir_def *cut = nir_fmin(b, nir_fmax(b, x, nir_imm_float(b, -10)), nir_imm_float(b, 10));
		nir_def *e = nir_fexp2(b, nir_fmul_imm(b, cut, 2 * M_LOG2E));
		/* or (e^2x - 1) / (e^2x + 1), which loses a digit more and gets shorter programs */
		r = close ? nir_fsub_imm(b, 1, nir_fmul_imm(b, nir_frcp(b, nir_fadd_imm(b, e, 1)), 2)) : nir_fdiv(b, nir_fadd_imm(b, e, -1), nir_fadd_imm(b, e, 1));
		if (close || (b->fp_math_ctrl & nir_fp_preserve_nan)) {
			const uint32_t was = b->fp_math_ctrl;
			b->fp_math_ctrl = nir_fp_no_fast_math;
			r = nir_bcsel(b, nir_fneu(b, x, x), x, r);
			b->fp_math_ctrl = was;
		}
		break;
	}
	case ASINH:
		r = nir_flog2(b, nir_fadd(b, a, nir_fsqrt(b, nir_fadd_imm(b, nir_fmul(b, x, x), 1))));
		if (close)      /* the square of a large one is no float */
			r = nir_bcsel(b, nir_fgt_imm(b, a, 0x1p60), nir_fadd_imm(b, nir_flog2(b, a), 1), r);
		r = signed_as(b, nir_fmul_imm(b, r, M_LN2), x);
		break;
	default:
		r = nir_fmul_imm(b, nir_flog2(b, nir_fdiv(b, nir_fadd_imm(b, x, 1), nir_fsub_imm(b, 1, x))), 0.5 * M_LN2);
		break;
	}
	return close ? nir_bcsel(b, nir_flt_imm(b, a, of[which].below), nearly(b, x, nir_fmul(b, x, x), of[which].c, of[which].n), r) : r;
}

/* The same of the inverse of the cosine, which is a root near 1 */
static nir_def *
close_acosh(nir_builder *b, nir_def *x)
{
	static const float c[] = { -0.08333321660757065f, 0.01874665915966034f, -0.0055482336319983006f, 0.0017609726637601852f, -0.00041400332702323794f };
	nir_def *over = nir_fadd_imm(b, x, -1), *root = nir_fsqrt(b, nir_fadd(b, over, over));
	nir_def *r = nir_flog2(b, nir_fadd(b, x, nir_fsqrt(b, nir_fadd_imm(b, nir_fmul(b, x, x), -1))));
	r = nir_fmul_imm(b, nir_bcsel(b, nir_fgt_imm(b, x, 0x1p60), nir_fadd_imm(b, nir_flog2(b, x), 1), r), M_LN2);
	return nir_bcsel(b, nir_flt_imm(b, over, 0.5), nearly(b, root, over, c, 5), r);
}

/* What is left of x without the whole multiples of y, exact for every quotient, which may have 277 bits. Both numbers are taken without their
 * powers of two, and x is brought up to its own by 12 bits a round, the nearest multiple of y taken off each time: that has 12 bits, y is in two
 * parts of 12, so each product is exact, and so is what is left, of either sign. One round does for quotients of up to 12 bits. */
static nir_def *
close_remainder(struct translator *t, nir_def *x, nir_def *y)
{
	nir_builder *b = &t->b;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	const struct glsl_type *type = glsl_vec_type(x->num_components), *integers = glsl_ivec_type(x->num_components);
	nir_variable *rest = nir_local_variable_create(b->impl, type, "rest"), *bits = nir_local_variable_create(b->impl, integers, "bits");
	const unsigned all = nir_component_mask(x->num_components);
	nir_def *a = nir_fabs(b, x), *by = nir_fabs(b, y);
	nir_def *valid = nir_iand(b, nir_flt_imm(b, a, INFINITY), nir_fgt_imm(b, by, 0)); /* not so for what is not a number */
	/* y as 1 to 2, x as a half to 1, and how many bits x has to be moved */
	nir_def *part = nir_ior_imm(b, nir_iand_imm(b, by, 0x007fffff), 0x3f800000);
	nir_def *inverse = nir_frcp(b, part), *most = upper_part(b, part), *least = nir_fsub(b, part, most);
	nir_def *apart = nir_iadd_imm(b, nir_isub(b, nir_ushr_imm(b, a, 23), nir_ushr_imm(b, by, 23)), 1);
	nir_store_var(b, rest, nir_ior_imm(b, nir_iand_imm(b, a, 0x007fffff), 0x3f000000), all);
	nir_store_var(b, bits, nir_bcsel(b, valid, apart, nir_imm_int(b, 0)), all);
	nir_block *round = new_block(t), *after = new_block(t);
	nir_goto(b, round);
	b->cursor = nir_after_block(round);
	nir_def *left = nir_load_var(b, bits), *now = nir_imin(b, nir_imax(b, left, nir_imm_int(b, 0)), nir_imm_int(b, 12));
	nir_def *r = nir_fmul(b, nir_load_var(b, rest), nir_ishl_imm(b, nir_iadd_imm(b, now, 127), 23));
	nir_def *times = nir_fround_even(b, nir_fmul(b, r, inverse));
	nir_store_var(b, rest, nir_fsub(b, nir_fsub(b, r, nir_fmul(b, times, most)), nir_fmul(b, times, least)), all);
	left = nir_iadd_imm(b, left, -12);
	nir_store_var(b, bits, left, all);
	nir_goto_if(b, round, nir_bany(b, nir_ilt(b, nir_imm_int(b, 0), left)), after);
	b->cursor = nir_after_block(after);
	r = nir_load_var(b, rest);
	r = nir_fmul(b, nir_bcsel(b, nir_flt_imm(b, r, 0), nir_fadd(b, r, part), r), nir_iand_imm(b, by, 0x7f800000));
	r = signed_as(b, nir_bcsel(b, nir_flt(b, a, by), a, r), x);
	r = nir_bcsel(b, valid, r, nir_imm_float(b, NAN));
	b->fp_math_ctrl = was;
	return r;
}

/* x^y, for x that is not negative, or of its size if `sized`: within a few steps of a float also where the power is large. The logarithm times y
 * has up to 7 bits before the point, so it is needed with more digits than a float has. It is the exponent, a product of two numbers of 12
 * bits, which is exact, and the rest: x without its exponent is m, from the root of a half to that of 2, and log2(m) is 2 / ln(2) times the
 * series s + s^3 / 3 + s^5 / 5 ... of s = (m - 1) / (m + 1). What is no plain number, or gives none, goes the short way, which has the ends right.
 * y is y1 + y2, of which y1 has 12 bits. */
static nir_def *
close_pow_parts(nir_builder *b, nir_def *x, nir_def *y, nir_def *y1, nir_def *y2, bool sized)
{
	/* of the series without its s, by s^2: a fit as for series() */
	static const float c[] = { 0.3333338797092438f, 0.1998872309923172f, 0.14937254786491394f };
	static const double by = 2 / M_LN2, by_most = 0x1.714p+1;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *a = sized ? nir_fabs(b, x) : x, *plain = nir_fmul(b, y, nir_flog2(b, a));
	nir_def *over = nir_iadd_imm(b, a, -(int64_t)0x3f3504f3), *exponent = nir_i2f32(b, nir_ishr_imm(b, over, 23));
	nir_def *m = nir_iadd_imm(b, nir_iand_imm(b, over, 0x007fffff), 0x3f3504f3);
	/* s in two parts */
	nir_def *above = nir_fadd_imm(b, m, -1), *below = nir_fadd_imm(b, m, 1), *inverse = nir_frcp(b, below);
	nir_def *s = nir_fmul(b, above, inverse), *s1 = upper_part(b, s), *below1 = upper_part(b, below);
	nir_def *below2 = nir_fadd(b, nir_fsub(b, m, nir_fadd_imm(b, below, -1)), nir_fsub(b, below, below1));
	nir_def *s2 = nir_fmul(b, nir_fsub(b, nir_fsub(b, above, nir_fmul(b, s1, below1)), nir_fmul(b, s1, below2)), inverse);
	s = nir_fadd(b, s1, s2);
	nir_def *z = nir_fmul(b, s, s);
	/* the logarithm: `most` has 12 bits, `rest` what is missing */
	nir_def *exact = nir_fmul_imm(b, s1, by_most);
	nir_def *rest = nir_fadd(b, nir_fadd(b, nir_fmul_imm(b, s1, by - by_most), nir_fmul_imm(b, s2, by)),
				 nir_fmul(b, nir_fmul_imm(b, s, by), nir_fmul(b, z, series(b, z, c, 3))));
	nir_def *sum = nir_fadd(b, exponent, exact);
	rest = nir_fadd(b, nir_fadd(b, nir_fsub(b, exponent, sum), exact), rest);
	nir_def *most = upper_part(b, nir_fadd(b, sum, rest));
	rest = nir_fsub(b, rest, nir_fsub(b, most, sum));
	/* times y, in two parts too; the whole powers of two of it are exact */
	nir_def *large = nir_fmul(b, y1, most);
	nir_def *small = nir_fadd(b, nir_fmul(b, y2, most), nir_fmul(b, y, rest)), *whole = nir_fround_even(b, nir_fadd(b, large, small));
	nir_def *r = scaled(b, nir_fexp2(b, nir_fadd(b, nir_fsub(b, large, whole), small)), nir_f2i32(b, whole));
	nir_def *ordinary = nir_iand(b, nir_fge_imm(b, a, 0x1p-126), nir_flt_imm(b, a, INFINITY));
	ordinary = nir_iand(b, ordinary, nir_iand(b, nir_flt_imm(b, nir_fabs(b, y), 0x1p100), nir_flt_imm(b, nir_fabs(b, plain), 250)));
	r = nir_bcsel(b, ordinary, r, nir_fexp2(b, plain));
	b->fp_math_ctrl = was;
	return r;
}

static nir_def *
close_pow(nir_builder *b, nir_def *x, nir_def *y, bool sized)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *y1 = upper_part(b, y), *y2 = nir_fsub(b, y, y1);
	b->fp_math_ctrl = was;
	return close_pow_parts(b, x, y, y1, y2, sized);
}

/* What a power that is a constant is, if all of a vector's are the same whole number from 1 to 4; else 0 */
static unsigned
few_times(LLVMValueRef power)
{
	const bool vector = LLVMGetTypeKind(LLVMTypeOf(power)) == LLVMVectorTypeKind;
	double first = 0;
	for (unsigned k = 0; k < (vector ? LLVMGetVectorSize(LLVMTypeOf(power)) : 1); k++) {
		LLVMValueRef one = vector && LLVMIsConstant(power) ? LLVMGetAggregateElement(power, k) : power;
		LLVMBool lost;
		const double number = one != NULL && LLVMIsAConstantFP(one) ? LLVMConstRealGetDouble(one, &lost) : 0;
		if (k > 0 && number != first)
			return 0;
		first = number;
	}
	return first >= 1 && first <= 4 && first == (unsigned)first ? (unsigned)first : 0;
}

/* What a power is that is known while the function is translated, if it is the same whole number from 1 to 8 for all of a vector; else 0 */
static unsigned
few_known(nir_def *y)
{
	double first = 0;
	for (unsigned k = 0; k < y->num_components; k++) {
		const nir_scalar one = nir_scalar_chase_movs(nir_get_scalar(y, k));
		const double number = nir_scalar_is_const(one) ? nir_scalar_as_float(one) : 0;
		if (k > 0 && number != first)
			return 0;
		first = number;
	}
	return first >= 1 && first <= 8 && first == (unsigned)first ? (unsigned)first : 0;
}

/* x * x * x ..., with as few products as there can be: no step on the way is larger or smaller than what comes out */
static nir_def *
multiplied(nir_builder *b, nir_def *x, unsigned times)
{
	nir_def *r = NULL;
	for (; times != 0; times >>= 1) {
		if ((times & 1) != 0)
			r = r == NULL ? x : nir_fmul(b, r, x);
		if (times > 1)
			x = nir_fmul(b, x, x);
	}
	return r;
}

/* x^y as C has it, of a negative x too, and at its ends: 1 for a power of nought and for 1, whatever the other is, and for an endless power of -1 */
static nir_def *
close_power_of(nir_builder *b, nir_def *x, nir_def *y)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	if (few_known(y) != 0) {
		nir_def *product = multiplied(b, x, few_known(y));
		b->fp_math_ctrl = was;
		return product;
	}
	nir_def *r = close_pow(b, x, y, true), *half = nir_fmul_imm(b, y, 0.5);
	nir_def *odd = nir_fneu(b, nir_ftrunc(b, half), half), *whole = nir_feq(b, nir_ftrunc(b, y), y);
	r = nir_bcsel(b, nir_iand(b, nir_ilt_imm(b, x, 0), nir_iand(b, whole, odd)), nir_fneg(b, r), r);
	nir_def *none = nir_iand(b, nir_inot(b, whole), nir_iand(b, nir_flt_imm(b, x, 0), nir_fgt_imm(b, x, -INFINITY)));
	r = nir_bcsel(b, none, nir_imm_float(b, NAN), r);
	nir_def *one = nir_ior(b, nir_feq_imm(b, x, 1), nir_iand(b, nir_feq_imm(b, x, -1), nir_feq_imm(b, nir_fabs(b, y), INFINITY)));
	r = nir_bcsel(b, nir_ior(b, one, nir_feq_imm(b, y, 0)), nir_imm_float(b, 1), r);
	b->fp_math_ctrl = was;
	return r;
}

/* x^n for whole numbers n, or with `root` x^(1 / n), as OpenCL has pown() and rootn(). A float has not all the digits of a large n, nor of 1 / n: what it
 * lacks is the second part of the power. */
static nir_def *
close_whole_power(nir_builder *b, nir_def *x, nir_def *n, bool root)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	/* n in parts of 12, 12 and 8 bits; the last two are 0 for most */
	nir_def *f = nir_i2f32(b, n), *n1 = upper_part(b, f), *n2 = nir_i2f32(b, nir_isub(b, n, nir_f2i32(b, nir_fmin(b, n1, nir_imm_float(b, 0x1.fffffep+30f)))));
	nir_def *y = f, *y1 = n1, *y2 = n2;
	if (root) {
		y = nir_frcp(b, f);
		y1 = upper_part(b, y);
		y2 = nir_fmul(b, nir_fsub(b, nir_fsub(b, nir_imm_float(b, 1), nir_fmul(b, y1, n1)), nir_fmul(b, y1, n2)), y);
	}
	nir_def *r = close_pow_parts(b, x, y, y1, y2, true), *odd = nir_ine_imm(b, nir_iand_imm(b, n, 1), 0), *below = nir_ilt_imm(b, x, 0);
	r = nir_bcsel(b, nir_iand(b, below, odd), nir_fneg(b, r), r);
	if (root) /* none of a negative number, but of -0 */
		r = nir_bcsel(b, nir_ior(b, nir_ieq_imm(b, n, 0), nir_iand(b, nir_flt_imm(b, x, 0), nir_inot(b, odd))), nir_imm_float(b, NAN), r);
	else
		r = nir_bcsel(b, nir_ieq_imm(b, n, 0), nir_imm_float(b, 1), r);
	b->fp_math_ctrl = was;
	return r;
}

/* Some of what a program of OpenCL calls comes written out in the program itself, with an fma() that is rounded once, which a V3D has not and which
 * costs it 40 instructions each time. For the
 * powers there is a way here that is within 2 steps of a float, where OpenCL allows 16. (Not for a tangent: close_tangent() is up to 26 steps off, and 5 are allowed.) */
static bool
known_better(struct translator *t, LLVMValueRef i, const char *full)
{
	enum { POW, POWR, POWN, ROOTN, NONE };
	static const char *const names[] = { "gld_air.pow", "gld_air.powr", "gld_air.pown", "gld_air.rootn" };
	nir_builder *b = &t->b;
	unsigned which = 0;
	while (which < NONE && !starts(full, names[which]))
		which++;
	if (which == NONE || LLVMCountParams(LLVMGetCalledValue(i)) != 2 || LLVMGetNumArgOperands(i) < 2 || !floats_of(t, i, which == POW || which == POWR ? 2 : 1) || is_short_float(LLVMTypeOf(i)) || bits_of(LLVMTypeOf(i)) != 32)
		return false;
	nir_def *x = number(t, LLVMGetOperand(i, 0)), *y = number(t, LLVMGetOperand(i, 1));
	if (t->failed)
		return true;
	finish(t, i, which == POW ? close_power_of(b, x, y) : which == POWR ? nir_bcsel(b, nir_flt_imm(b, x, 0), nir_imm_float(b, NAN), close_pow(b, x, y, false))
		: close_whole_power(b, x, y, which == ROOTN));
	return true;
}

/* OpenCL's normalize(), which comes written out in the program too, with ways of its own for what is infinite or too small for a float. What nearly always
 * counts is x * rsqrt(x . x), and one question tells whether it does: whether the sum of the squares is a plain number of
 * 2^-103 or more. Where it is, the result is the same to the bit; else the program's own way is gone. (Not length(): its two questions cost less where it stands in a loop.) */
static bool
unit_length(struct translator *t, LLVMValueRef i, LLVMValueRef called, const char *full)
{
	nir_builder *b = &t->b;
	if (!starts_with(full, "_Z9normalizeDv") || strcmp(full + strlen(full) - 2, "_f") != 0 || LLVMGetLinkage(called) != LLVMInternalLinkage)
		return false;
	/* a program may have a function of its own of that name: OpenCL's asks isinf() */
	bool asks = false;
	for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(called); block != NULL && !asks; block = LLVMGetNextBasicBlock(block))
		for (LLVMValueRef in = LLVMGetFirstInstruction(block); in != NULL && !asks; in = LLVMGetNextInstruction(in))
			asks = LLVMGetInstructionOpcode(in) == LLVMCall && strcmp(name_of(LLVMGetCalledValue(in)), "_Z5isinff") == 0;
	unsigned which = 0, vectors = 0;
	for (unsigned k = 0; k < LLVMCountParams(called) && k < LLVMGetNumArgOperands(i); k++) {
		LLVMTypeRef type = LLVMTypeOf(LLVMGetOperand(i, k));
		if (LLVMGetTypeKind(type) == LLVMVectorTypeKind && LLVMGetTypeKind(LLVMGetElementType(type)) == LLVMFloatTypeKind) {
			which = k;
			vectors++;
		}
	}
	if (!asks || vectors != 1 || LLVMTypeOf(i) != LLVMTypeOf(LLVMGetOperand(i, which)))
		return false;
	nir_def *x = number(t, LLVMGetOperand(i, which));
	if (t->failed)
		return true;
	const unsigned all = nir_component_mask(x->num_components);
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	nir_def *sum = nir_fdot(b, x, x), *usual = nir_fmul(b, x, nir_frsq(b, sum));
	b->fp_math_ctrl = was;
	nir_variable *result = nir_local_variable_create(b->impl, glsl_vec_type(x->num_components), "unit");
	nir_store_var(b, result, usual, all);
	nir_block *seldom = new_block(t), *after = new_block(t);
	nir_goto_if(b, seldom, nir_uge_imm(b, nir_iadd_imm(b, sum, -0x0c000000), 0x7f800000 - 0x0c000000), after);
	b->cursor = nir_after_block(seldom);
	call_own(t, i, called);
	if (t->failed)
		return true;
	nir_store_var(b, result, number(t, i), all);
	nir_goto(b, after);
	b->cursor = nir_after_block(after);
	finish(t, i, nir_load_var(b, result));
	return true;
}

/* A call that writes text to a log: of a member of metal::os_log, which the module has itself and which hands a list of its arguments on
 * to air.os_log. It gives nothing back. */
static bool
printing(LLVMValueRef i)
{
	if (LLVMIsACallInst(i) == NULL || LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMVoidTypeKind || !LLVMIsAFunction(LLVMGetCalledValue(i)))
		return false;
	const char *full = name_of(LLVMGetCalledValue(i));
	return strcmp(full, "air.os_log") == 0 || (strncmp(full, "_ZN", 3) == 0 && strstr(full, "K5metal6os_log") != NULL);
}

/* Whether a value goes into printed text and nowhere else. (A float is printed as one of 64 bits, which nothing here calculates with.) */
static bool
only_printed(LLVMValueRef v, unsigned depth)
{
	LLVMUseRef use = LLVMGetFirstUse(v);
	if (use == NULL || depth == 16)
		return false;
	for (; use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		if (!printing(user) && (LLVMIsACallInst(user) != NULL || LLVMIsAPHINode(user) != NULL || !only_printed(user, depth + 1)))
			return false;
	}
	return true;
}

static bool
of_64_bits(LLVMTypeRef type)
{
	return LLVMGetTypeKind(type) == LLVMDoubleTypeKind || (LLVMGetTypeKind(type) == LLVMVectorTypeKind && LLVMGetTypeKind(LLVMGetElementType(type)) == LLVMDoubleTypeKind);
}

/* An input at a place in the pixel that the function chooses: its middle, that of the covered samples, one sample's, or an offset, which Metal
 * counts from the pixel's upper left corner and NIR from its middle */
static void
interpolated(struct translator *t, LLVMValueRef i, const char *how, unsigned n)
{
	nir_builder *b = &t->b;
	const struct value *from = n > 0 ? get(t, LLVMGetOperand(i, 0)) : NULL;
	const unsigned count = components_of(LLVMTypeOf(i));
	if (from == NULL || from->kind != INTERPOLANT || from->variable == NULL || count > glsl_get_vector_elements(from->variable->type)) {
		fail(t, "an input that is taken at a chosen place, in a way that is not written: air.interpolate_%s", how);
		return;
	}
	nir_deref_instr *input = nir_build_deref_var(b, from->variable);
	const unsigned all = glsl_get_vector_elements(from->variable->type);
	nir_def *at = NULL, *taken = NULL;
	if (strncmp(how, "offset_", 7) == 0 && n == 2) {
		at = number(t, LLVMGetOperand(i, 1));
	} else if (strncmp(how, "sample_", 7) == 0 && n == 2) {
		nir_def *sample = number(t, LLVMGetOperand(i, 1));
		at = sample != NULL ? nir_load_sample_pos_from_id(b, 32, sample) : NULL; /* where that is, pipeline.c knows */
	} else if (strncmp(how, "center_", 7) == 0) {
		taken = nir_load_deref(b, input);
	} else if (strncmp(how, "centroid_", 9) == 0) {
		taken = nir_interp_deref_at_centroid(b, all, 32, &input->def);
	}
	if (at != NULL)
		taken = nir_interp_deref_at_offset(b, all, 32, &input->def, nir_fadd_imm(b, at, -0.5));
	if (taken == NULL) {
		fail(t, "an input that is taken at a chosen place, in a way that is not written: air.interpolate_%s", how);
		return;
	}
	set(t, i, plain(t, nir_trim_vector(b, taken, count)));
}

/* "unorm2x16" or "snorm1x8", and what else there is of these: how many numbers, and of how many bits each */
static bool
normal_of(const char *name, unsigned *width, unsigned *lanes)
{
	if ((strncmp(name, "unorm", 5) != 0 && strncmp(name, "snorm", 5) != 0) || strchr("124", name[5]) == NULL || name[5] == 0 || name[6] != 'x')
		return false;
	*lanes = (unsigned)(name[5] - '0');
	*width = strncmp(name + 7, "8.", 2) == 0 ? 8 : strncmp(name + 7, "16.", 3) == 0 ? 16 : 0;
	return *width != 0;
}

/* A float without a sign of 5 bits for its power and `digits` more, as RG11B10Float has them, rounded as Apple's GPUs round it (Mesa's own cuts off,
 * after a rounding to 16 bits): the nearest, the even one of two; of what is too large the greatest; endless and not a number stay so */
static nir_def *
tiny_float(nir_builder *b, nir_def *x, unsigned digits)
{
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	const unsigned less = 23 - digits, endless = 31u << digits;
	nir_def *even = nir_iand_imm(b, nir_ushr_imm(b, x, less), 1);
	nir_def *r = nir_ushr_imm(b, nir_iadd(b, x, nir_iadd_imm(b, even, (1 << (less - 1)) - 1 - (112 << 23))), less);
	r = nir_bcsel(b, nir_flt_imm(b, x, 0x1p-14), nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, x, 1 << (14 + digits)))), r);
	r = nir_umin(b, r, nir_imm_int(b, (int)endless - 1));
	r = nir_bcsel(b, nir_feq_imm(b, x, INFINITY), nir_imm_int(b, (int)endless), r);
	r = nir_bcsel(b, nir_fgt_imm(b, x, 0), r, nir_imm_int(b, 0));
	r = nir_bcsel(b, nir_fneu(b, x, x), nir_imm_int(b, (int)(endless | 1u << (digits - 1))), r);
	b->fp_math_ctrl = was;
	return r;
}

static void
call(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	const char *full = name_of(LLVMGetCalledValue(i));
	unsigned n = LLVMGetNumArgOperands(i);
	if (printing(i)) {
		/* before anything asks for its arguments: the log, the text and the list are of kinds that nothing else has */
		t->out->prints = true;
		/* (a vertex or a fragment function's text is lost) */
		if ((t->allowed & V3DC_PRINTS) == 0 || t->kernel == NULL || t->b.shader->info.stage != MESA_SHADER_COMPUTE || print_line(t, i, full) != NULL)
			t->out->prints_nowhere = true;
		return;
	}
	if (strncmp(full, "air.fast_", 9) != 0 && LLVMCanValueUseFastMathFlags(i))
		b->fp_math_ctrl = to_keep(i);
	if (command_call(t, i, full, n) || table_call(t, i, full))
		return;
	if ((t->allowed & V3DC_FUNCTION_TABLES) != 0 && LLVMIsAFunction(LLVMGetCalledValue(i)) == NULL && LLVMIsAInlineAsm(LLVMGetCalledValue(i)) == NULL) {
		call_by_number(t, i);
		return;
	}
	if (mesh_call(t, i, full, n) || block_call(t, i, full, n) || matrix_call(t, i, full, n) || chosen_texture(t, i, full, n) || lane_call(t, i, full, n))
		return;
	if (strcmp(full, "air.discard_fragment") == 0 && n == 0 && b->shader->info.stage == MESA_SHADER_FRAGMENT) {
		/* the fragment writes nothing from here on, and the function goes on, as Metal has it */
		nir_demote(b);
		return;
	}
	if (strncmp(full, "air.interpolate_", 16) == 0 && b->shader->info.stage == MESA_SHADER_FRAGMENT) {
		interpolated(t, i, full + 16, n);
		return;
	}
	if (strcmp(full, "air.get_num_samples.i32") == 0 && b->shader->info.stage == MESA_SHADER_FRAGMENT) {
		/* the pass's, which pipeline.c puts in: what is translated here serves passes of one sample and of four */
		set(t, i, plain(t, nir_load_rasterization_samples_amd(b)));
		return;
	}
	if (strcmp(full, "air.get_sample_position.v2f32") == 0 && n > 0 && b->shader->info.stage == MESA_SHADER_FRAGMENT) {
		nir_def *sample = number(t, LLVMGetOperand(i, 0));
		if (sample != NULL)
			set(t, i, plain(t, nir_load_sample_pos_from_id(b, 32, sample)));
		return;
	}
	if (strncmp(full, "llvm.lifetime.", 14) == 0 || strncmp(full, "llvm.dbg.", 9) == 0 || strncmp(full, "llvm.assume", 11) == 0
	    || strncmp(full, "llvm.experimental.noalias", 25) == 0
	    /* OpenCL's prefetch(): only that something will be read soon */
	    || strncmp(full, "llvm.prefetch.", 14) == 0
	    /* llvm.agx3.yield, by which a thread of Apple's lets others go first while it waits: the GPU's take turns without being asked */
	    || (strncmp(full, "llvm.agx", 8) == 0 && full[8] != '\0' && strcmp(full + 9, ".yield") == 0)
	    /* what follows is unreachable: the thread ends there. Where others would wait for it, or for its vertex, pixel or mesh, it is refused */
	    || (strcmp(full, "llvm.trap") == 0 && (t->allowed & V3DC_TRAPS) != 0 && t->b.shader->info.stage == MESA_SHADER_COMPUTE && t->group == NULL && LLVMGetNamedFunction(t->module, "air.wg.barrier") == NULL))
		return;         /* notes for LLVM */
	if (strcmp(full, "air.wg.barrier") == 0 || strcmp(full, "air.simdgroup.barrier") == 0) {
		/* All threads of the group meet here, and see what the others wrote before. Those of a SIMD group are together wherever they are:
		 * for them only the order of what they write and read is kept. (Mesa's compiler has one barrier for kernels, the whole
		 * threadgroup's. A SIMD group that came to it alone would wait for ever.) */
		const bool group = full[4] == 'w';
		nir_barrier(b, .execution_scope = group ? SCOPE_WORKGROUP : SCOPE_NONE, .memory_scope = group ? SCOPE_WORKGROUP : SCOPE_SUBGROUP,
			    .memory_semantics = NIR_MEMORY_ACQ_REL, .memory_modes = nir_var_mem_shared | nir_var_mem_ssbo | nir_var_image);
		return;
	}
	if ((strcmp(full, "air.atomic.fence") == 0 && n == 3) || strncmp(full, "air.fence_texture_", 18) == 0) {
		/* What this thread has written before is there for what others read after it: air.atomic.fence(1 device + 2 threadgroup
		 * + 4 texture memory, order, scope), and of a texture that a thread reads after it has written it. The GPU's one memory
		 * unit does things in their order; nobody waits. */
		const uint64_t which = full[4] == 'a' && LLVMIsAConstantInt(LLVMGetOperand(i, 0)) ? LLVMConstIntGetZExtValue(LLVMGetOperand(i, 0)) : 7;
		nir_barrier(b, .execution_scope = SCOPE_NONE, .memory_scope = SCOPE_DEVICE, .memory_semantics = NIR_MEMORY_ACQ_REL,
			    .memory_modes = (which & 1 ? nir_var_mem_ssbo | nir_var_mem_global : 0) | (which & 2 ? nir_var_mem_shared : 0) | (which & 4 ? nir_var_image : 0));
		return;
	}
	if (strncmp(full, "air.load.", 9) == 0 || strncmp(full, "air.store.", 10) == 0) {
		/* Metal's coherent memory: air.load.device_coherent.<type>(pointer), air.store.<scope>_coherent.<type>(value, pointer) */
		const bool loads = full[4] == 'l';
		LLVMTypeRef type = LLVMTypeOf(loads ? i : LLVMGetOperand(i, 0));
		if (loads && strncmp(full + 9, "system_coherent", 15) == 0) {
			/* Memory that the processor sees, too: the GPU's caches are empty when a job begins, and written back when it ends. So a load gives
			 * what the processor had written until then, and a store comes to it. What it writes while the job runs the GPU may never see, and
			 * a loop that waits for it would not end. */
			const struct spot now = here(t);
			for (unsigned d = 0; d <= now.depth; d++) {
				if (comes_again(block_at(&now, d))) {
					fail(t, "a call of %s in a loop, which may wait for the processor: the GPU's caches do not see what it writes while a job runs", full);
					return;
				}
			}
		}
		if (strstr(full, "_coherent.") == NULL || n < (loads ? 1 : 2)) {
			fail(t, "a call of %s", full);
			return;
		}
		struct value *pointer = get(t, LLVMGetOperand(i, loads ? 0 : 1));
		nir_def *value = loads ? NULL : number(t, LLVMGetOperand(i, 0));
		if (t->failed)
			return;
		if (pointer->kind != POINTER || pointer->variable != NULL || (!loads && (pointer->space == CONSTANT_SPACE || !fits(value, type)))) {
			fail(t, "a call of %s on memory that is not a buffer's", full);
			return;
		}
		t->access = ACCESS_VOLATILE | ACCESS_COHERENT;
		if (loads) {
			finish(t, i, load(t, pointer, type));
		} else {
			write_begins(t);
			buffer_store(t, pointer, value, type);
			write_ends(t);
		}
		t->access = 0;
		return;
	}
	if (strncmp(full, "air.atomic.", 11) == 0) {
		atomic_call(t, i, full, n);
		return;
	}
	if ((strncmp(full, "llvm.memcpy.", 12) == 0 || strncmp(full, "llvm.memmove.", 13) == 0 || strncmp(full, "llvm.memset.", 12) == 0) && n == 4) {
		t->access = LLVMIsAConstantInt(LLVMGetOperand(i, 3)) && LLVMConstIntGetZExtValue(LLVMGetOperand(i, 3)) != 0 ? ACCESS_VOLATILE | ACCESS_COHERENT : 0;
		copy_call(t, i, full[8] == 's', full[8] == 'm');
		t->access = 0;
		return;
	}
	LLVMValueRef called = LLVMGetCalledValue(i);
	if (t->point_function != NULL && called == t->point_function) {
		control_point(t, i);
		return;
	}
	if (place_call(t, i, full))
		return;
	if (t->patched != AIR_PATCH_NONE && strcmp(full, "air.get_num_patch_control_points") == 0 && n == 0) {
		/* the draw's, though control points are found by the function's own count: Metal has it so */
		finish(t, i, nir_iand_imm(b, of_the_draw(b, AIR_PATCH_POINTS_WORD), 0xffff));
		return;
	}
	if (LLVMIsAFunction(called) && LLVMCountBasicBlocks(called) == 0) {
		char wanted[256];
		bool reference;
		LLVMValueRef definition = linked_definition(t, called, wanted, &reference);
		if (definition != NULL) {
			call_own(t, i, definition);
			return;
		}
		if (reference && t->stand_in) {
			if (LLVMGetTypeKind(LLVMTypeOf(i)) != LLVMVoidTypeKind)
				set(t, i, get(t, LLVMConstNull(LLVMTypeOf(i))));
			return;
		}
		if (reference) {
			fail(t, "a call of %s, which is not among the functions linked to the pipeline", wanted);
			return;
		}
	}
	if (LLVMIsAFunction(called) && LLVMCountBasicBlocks(called) != 0) {
		if (!known_better(t, i, full) && !unit_length(t, i, called, full))
			call_own(t, i, called);
		return;
	}
	/* "air.fast_fmax.f32" and "air.fmax.v4f32" are one operation here; LLVM's own intrinsics as Metal's that do the same */
	char name[96];
	snprintf(name, sizeof(name), "%s", full);
	static const struct { const char *llvm, *air; unsigned arguments; } same[] = {
		{ "llvm.fmuladd.", "air.fma.", 3 }, { "llvm.fma.", "air.fma.", 3 }, { "llvm.minnum.", "air.fmin.", 2 },
		{ "llvm.maxnum.", "air.fmax.", 2 }, { "llvm.minimum.", "air.fmin.", 2 }, { "llvm.maximum.", "air.fmax.", 2 },
		{ "llvm.fabs.", "air.fabs.", 1 }, { "llvm.floor.", "air.floor.", 1 }, { "llvm.ceil.", "air.ceil.", 1 },
		{ "llvm.trunc.", "air.trunc.", 1 }, { "llvm.rint.", "air.rint.", 1 }, { "llvm.nearbyint.", "air.rint.", 1 },
		{ "llvm.roundeven.", "air.rint.", 1 }, { "llvm.round.", "air.round.", 1 }, { "llvm.sqrt.", "air.sqrt.", 1 },
		{ "llvm.copysign.", "air.copysign.", 2 }, { "llvm.exp2.", "air.exp2.", 1 }, { "llvm.log2.", "air.log2.", 1 },
		{ "llvm.sin.", "air.sin.", 1 }, { "llvm.cos.", "air.cos.", 1 }, { "llvm.pow.", "air.pow.", 2 },
		{ "llvm.exp.", "air.exp.", 1 }, { "llvm.log.", "air.log.", 1 },
		{ "llvm.smax.", "air.max.s.", 2 }, { "llvm.smin.", "air.min.s.", 2 }, { "llvm.umax.", "air.max.u.", 2 },
		{ "llvm.umin.", "air.min.u.", 2 }, { "llvm.abs.", "air.abs.s.", 1 }, { "llvm.ctpop.", "air.popcount.", 1 },
		{ "llvm.ctlz.", "air.clz.", 2 }, { "llvm.cttz.", "air.ctz.", 2 }, { "llvm.bitreverse.", "air.reverse_bits.", 1 },
		{ "llvm.uadd.sat.", "air.add_sat.u.", 2 }, { "llvm.sadd.sat.", "air.add_sat.s.", 2 },
		{ "llvm.usub.sat.", "air.sub_sat.u.", 2 }, { "llvm.ssub.sat.", "air.sub_sat.s.", 2 },
	};
	unsigned arguments = n;
	for (unsigned k = 0; k < sizeof(same) / sizeof(same[0]); k++) {
		const size_t length = strlen(same[k].llvm);
		if (strncmp(full, same[k].llvm, length) == 0) {
			snprintf(name, sizeof(name), "%s%s", same[k].air, full + length);
			arguments = same[k].arguments;
			break;
		}
	}
	n = MIN2(n, arguments);
	const bool precise = strncmp(name, "air.fast_", 9) != 0;
	if (!precise)
		memmove(name + 4, name + 9, strlen(name + 9) + 1);
	nir_def *a[4] = { NULL, NULL, NULL, NULL };
	if ((starts(full, "llvm.bswap") || starts(name, "llvm.bswap")) && n == 1) {
		nir_def *x = number(t, LLVMGetOperand(i, 0));
		const unsigned width = narrow_of(LLVMTypeOf(i)) != 0 ? narrow_of(LLVMTypeOf(i)) : (bits_of(LLVMTypeOf(i)) == 32 ? 32 : 0);
		if (!t->failed && (width == 16 || width == 32)) {
			nir_def *pairs = nir_ior(b, nir_ishl_imm(b, nir_iand_imm(b, x, 0xff00ff), 8), nir_iand_imm(b, nir_ushr_imm(b, x, 8), 0xff00ff));
			finish(t, i, width == 16 ? nir_iand_imm(b, pairs, 0xffff) : nir_ior(b, nir_ishl_imm(b, pairs, 16), nir_ushr_imm(b, pairs, 16)));
			return;
		}
	}
	if ((starts(full, "llvm.fshl") || starts(full, "llvm.fshr")) && n == 3) {
		/* two numbers one after the other, moved to the left or the right, and the first or the second of what is there then */
		if (!numbers(t, i, 3, true, a))
			return;
		const bool left = full[8] == 'l';
		const unsigned width = narrow_of(LLVMTypeOf(i)) != 0 ? narrow_of(LLVMTypeOf(i)) : a[0]->bit_size;
		if (width != 8 && width != 16 && width != 32 && width != 64) {
			fail(t, "a call of %s", full);
			return;
		}
		nir_def *by = nir_iand_imm(b, resize(t, a[2], 32, false), width - 1), *rest = nir_isub(b, nir_imm_int(b, (int)width), by);
		nir_def *moved = nir_ior(b, nir_ishl(b, a[0], left ? by : rest), nir_ushr(b, a[1], left ? rest : by));
		finish(t, i, nir_bcsel(b, nir_ieq_imm(b, by, 0), left ? a[0] : a[1], moved));
		return;
	}
	if (strncmp(name, "air.", 4) != 0 || n > 4) {
		const bool metals = strncmp(name, "air.", 4) == 0 || strncmp(name, "llvm.", 5) == 0;
		fail(t, metals ? "a call of %s" : "a call of %s, which neither its own library has nor a dynamic library that was found", full);
		return;
	}
	if (starts(name, "air.sincos") && n == 2 && floats_of(t, i, 1)) {
		/* the sine, and the cosine into the variable that the second argument points at */
		struct value *to = get(t, LLVMGetOperand(i, 1));
		nir_def *x = number(t, LLVMGetOperand(i, 0));
		const bool close = precise && !is_short_float(LLVMTypeOf(i));
		if (t->failed)
			return;
		nir_def *sine = close ? close_sine(t, x, false, false) : nir_fsin(b, x), *cosine = close ? close_sine(t, x, true, false) : nir_fcos(b, x);
		if (!t->failed && to->kind == POINTER && to->variable != NULL) {
			memory_store(t, to, cosine, LLVMTypeOf(LLVMGetOperand(i, 0)));
			stored_over(t, LLVMGetOperand(i, 1), LLVMTypeOf(LLVMGetOperand(i, 0)));
			finish(t, i, sine);
			return;
		}
		if (t->failed || to->kind != LOCAL || glsl_get_vector_elements(to->variable->type) != x->num_components) {
			fail(t, "a sincos whose cosine goes elsewhere than into a variable of its own");
			return;
		}
		nir_store_var(b, to->variable, cosine, nir_component_mask(x->num_components));
		finish(t, i, sine);
		return;
	}
	if (starts(name, "air.frexp") && n == 2 && floats_of(t, i, 1)) {
		/* the number as one from a half to 1, and into the integers that the second argument points at the power of two that it is to be multiplied
		 * with; of zero, infinity and what is no number itself and 0 */
		struct value *to = get(t, LLVMGetOperand(i, 1));
		nir_def *x = number(t, LLVMGetOperand(i, 0));
		if (t->failed)
			return;
		nir_def *size = nir_iand_imm(b, x, 0x7fffffff), *sign = nir_iand_imm(b, x, 0x80000000), *top = nir_ushr_imm(b, size, 23);
		nir_def *msb = nir_ufind_msb(b, size), *small = nir_ieq_imm(b, top, 0);
		nir_def *itself = nir_ior(b, nir_ieq_imm(b, size, 0), nir_uge_imm(b, top, 255));
		nir_def *bits = nir_bcsel(b, small, nir_ishl(b, size, nir_isub_imm(b, 23, msb)), size);
		nir_def *part = nir_ior(b, sign, nir_ior_imm(b, nir_iand_imm(b, bits, 0x007fffff), 0x3f000000));
		nir_def *power = nir_bcsel(b, small, nir_iadd_imm(b, msb, -148), nir_iadd_imm(b, top, -126));
		part = nir_bcsel(b, itself, x, part);
		power = nir_bcsel(b, itself, nir_imm_zero(b, power->num_components, 32), power);
		LLVMTypeRef integers = LLVMInt32TypeInContext(LLVMGetTypeContext(LLVMTypeOf(i)));
		if (x->num_components > 1)
			integers = LLVMVectorType(integers, x->num_components);
		if (to->kind == POINTER && to->variable != NULL) {
			memory_store(t, to, power, integers);
			stored_over(t, LLVMGetOperand(i, 1), integers);
		} else if (to->kind == LOCAL && glsl_get_vector_elements(to->variable->type) == x->num_components) {
			nir_store_var(b, to->variable, power, nir_component_mask(x->num_components));
		} else {
			fail(t, "a frexp whose power goes elsewhere than into a variable of its own");
			return;
		}
		finish(t, i, part);
		return;
	}
	if (!numbers(t, i, n, false, a))
		return;
	/* min(INFINITY, x) is x, clamp(x, 0, INFINITY) is no less than 0, and saturate(1 / x) is 1 where x is 0: see instruction() */
	if (strncmp(name, "air.fmin", 8) == 0 || strncmp(name, "air.fmax", 8) == 0 || starts(name, "air.fmedian3") || starts(name, "air.clamp")
	    || starts(name, "air.saturate"))
		b->fp_math_ctrl |= nir_fp_preserve_inf;
	/* what a function takes: floats of one shape (a mix's third and a dot's result may be one number), or truths */
	bool floats = n > 0, truths = n == 1 && a[0]->bit_size == 1;
	for (unsigned k = 0; k < n; k++)
		floats = floats && is_float(LLVMTypeOf(LLVMGetOperand(i, k))) && a[k]->num_components == a[0]->num_components;
	const enum care care = is_short_float(LLVMTypeOf(i)) ? HALF : precise ? CLOSE : FAST;
	const bool close = care == CLOSE;
	unsigned width, lanes;
	nir_def *r = NULL;
	if (starts(name, "air.convert") && n == 1) r = convert(t, i, full, a[0]);
	else if (starts(name, "air.unpack.unorm4x8.srgb") && n == 1 && a[0]->num_components == 1) {
		nir_def *u = nir_unpack_unorm_4x8(b, a[0]), *c = nir_format_srgb_to_linear(b, nir_trim_vector(b, u, 3));
		r = nir_vec4(b, nir_channel(b, c, 0), nir_channel(b, c, 1), nir_channel(b, c, 2), nir_channel(b, u, 3));
	}
	else if (starts(name, "air.unpack.unorm4x8") && n == 1 && a[0]->num_components == 1 && a[0]->bit_size == 32
		 && !is_float(LLVMTypeOf(LLVMGetOperand(i, 0)))) {
		/* four bytes as four numbers from 0 to 1, the lowest byte first */
		nir_def *parts[4];
		for (unsigned k = 0; k < 4; k++)
			parts[k] = nir_fmul_imm(b, nir_u2f32(b, nir_iand_imm(b, nir_ushr_imm(b, a[0], 8 * k), 0xff)), 1.0 / 255.0);
		r = nir_vec(b, parts, 4);
	}
	else if (starts(name, "air.any") && truths) r = nir_bany(b, a[0]);
	else if (starts(name, "air.all") && truths) r = nir_ball(b, a[0]);
	else if ((r = integer_call(t, i, name, n, a)) != NULL || t->failed) {
		if (t->failed)
			return;
	}
	else if (starts(name, "air.pack.unorm4x8.srgb") && n == 1 && a[0]->num_components == 4) {
		nir_def *c = nir_format_linear_to_srgb(b, nir_fsat(b, nir_trim_vector(b, a[0], 3)));
		r = nir_pack_unorm_4x8(b, nir_vec4(b, nir_channel(b, c, 0), nir_channel(b, c, 1), nir_channel(b, c, 2), nir_fsat(b, nir_channel(b, a[0], 3))));
	}
	else if (starts(name, "air.unpack.unorm.rgb565") && n == 1 && a[0]->num_components == 1)
		r = nir_vec3(b, nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, a[0], 31)), 31.0), nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, nir_ushr_imm(b, a[0], 5), 63)), 63.0),
			     nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, nir_ushr_imm(b, a[0], 11), 31)), 31.0));
	else if (starts(name, "air.unpack.unorm.rgb9e5") && n == 1 && a[0]->num_components == 1)
		r = nir_format_unpack_r9g9b9e5(b, a[0]);
	else if (starts(name, "air.unpack.unorm.rg11b10f") && n == 1 && a[0]->num_components == 1)
		r = nir_format_unpack_11f11f10f(b, a[0]);
	else if (starts(name, "air.unpack.unorm.rgb10a2") && n == 1 && a[0]->num_components == 1)
		r = nir_vec4(b, nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, a[0], 1023)), 1023.0), nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, nir_ushr_imm(b, a[0], 10), 1023)), 1023.0),
			     nir_fdiv_imm(b, nir_u2f32(b, nir_iand_imm(b, nir_ushr_imm(b, a[0], 20), 1023)), 1023.0), nir_fdiv_imm(b, nir_u2f32(b, nir_ushr_imm(b, a[0], 30)), 3.0));
	else if (starts(name, "air.pack.unorm.rgb10a2") && n == 1 && a[0]->num_components == 4) {
		nir_def *c = nir_fsat(b, a[0]);
		r = nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, nir_channel(b, c, 3), 3.0)));
		for (int k = 2; k >= 0; k--)
			r = nir_ior(b, nir_ishl_imm(b, r, 10), nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, nir_channel(b, c, k), 1023.0))));
	}
	else if (starts(name, "air.unpack.snorm.rgb10a2") && n == 1 && a[0]->num_components == 1)
		r = out_of_a_word(b, a[0], FORMAT_INT_1010102);
	else if (starts(name, "air.pack.snorm.rgb10a2") && n == 1 && a[0]->num_components == 4) {
		static const unsigned tens[4] = { 10, 10, 10, 2 };
		r = nir_format_pack_uint(b, nir_format_mask_uvec(b, nir_format_float_to_snorm(b, a[0], tens), tens), tens, 4);
	}
	else if (starts(name, "air.ldexp") && n == 2) {
		/* what a power is under -252 comes off first: the greatest floats are not nought before 2^-277 */
		nir_def *e = with_sign(t, a[1], LLVMTypeOf(LLVMGetOperand(i, 1)));
		nir_def *under = nir_imin(b, nir_iadd_imm(b, nir_imax(b, e, nir_imm_int(b, -378)), 252), nir_imm_int(b, 0));
		r = scaled(b, nir_fmul(b, a[0], nir_ishl_imm(b, nir_iadd_imm(b, under, 127), 23)), e);
	}
	else if (starts(name, "air.pack.unorm.rgb565") && n == 1 && a[0]->num_components == 3) {
		/* as Metal packs it (on a Mac's GPU): the first in the lowest 5 bits, the second in the 6 above, the third in the
		 * top 5, each rounded to the nearest */
		nir_def *c = nir_fsat(b, a[0]);
		nir_def *first = nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, nir_channel(b, c, 0), 31.0)));
		nir_def *second = nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, nir_channel(b, c, 1), 63.0)));
		nir_def *third = nir_f2u32(b, nir_fround_even(b, nir_fmul_imm(b, nir_channel(b, c, 2), 31.0)));
		r = nir_ior(b, nir_ior(b, first, nir_ishl_imm(b, second, 5)), nir_ishl_imm(b, third, 11));
	}
	else if ((starts(name, "air.pack.unorm4x8") || starts(name, "air.pack.snorm4x8")) && n == 1 && a[0]->num_components == 4)
		r = name[9] == 'u' ? nir_pack_unorm_4x8(b, nir_fsat(b, a[0])) : nir_pack_snorm_4x8(b, nir_fmin(b, nir_fmax(b, a[0], nir_imm_float(b, -1)), nir_imm_float(b, 1)));
	else if ((starts(name, "air.pack.unorm2x16") || starts(name, "air.pack.snorm2x16")) && n == 1 && a[0]->num_components == 2)
		r = name[9] == 'u' ? nir_pack_unorm_2x16(b, nir_fsat(b, a[0])) : nir_pack_snorm_2x16(b, nir_fmin(b, nir_fmax(b, a[0], nir_imm_float(b, -1)), nir_imm_float(b, 1)));
	else if (starts(name, "air.unpack.snorm4x8") && n == 1 && a[0]->num_components == 1) r = nir_unpack_snorm_4x8(b, a[0]);
	else if (starts(name, "air.unpack.unorm2x16") && n == 1 && a[0]->num_components == 1) r = nir_unpack_unorm_2x16(b, a[0]);
	else if (starts(name, "air.unpack.snorm2x16") && n == 1 && a[0]->num_components == 1) r = nir_unpack_snorm_2x16(b, a[0]);
	else if (starts_with(name, "air.unpack.") && n == 1 && a[0]->num_components == 1 && normal_of(name + 11, &width, &lanes)) {
		/* one, two or four numbers of 8 or 16 bits, the first one lowest */
		const bool sign = name[11] == 's';
		nir_def *parts[4];
		for (unsigned k = 0; k < lanes; k++) {
			nir_def *word = a[0]->bit_size == 64 ? (k < 2 ? nir_unpack_64_2x32_split_x(b, a[0]) : nir_unpack_64_2x32_split_y(b, a[0])) : a[0];
			const unsigned at = width * k % 32;
			parts[k] = sign ? nir_i2f32(b, nir_ibitfield_extract_imm(b, word, at, width)) : nir_u2f32(b, nir_ubitfield_extract_imm(b, word, at, width));
			parts[k] = nir_fdiv_imm(b, parts[k], (1u << (width - sign)) - 1);
			parts[k] = sign ? nir_fmax(b, parts[k], nir_imm_float(b, -1)) : parts[k]; /* there are two of -1 */
		}
		r = nir_vec(b, parts, lanes);
	}
	else if (starts_with(name, "air.pack.") && n == 1 && floats && normal_of(name + 9, &width, &lanes) && a[0]->num_components == lanes) {
		const unsigned bits[4] = { width, width, width, width };
		const bool sign = name[9] == 's';
		nir_def *whole = sign ? nir_format_mask_uvec(b, nir_format_float_to_snorm(b, a[0], bits), bits) : nir_format_float_to_unorm(b, a[0], bits);
		nir_def *words[2] = { NULL, NULL };
		for (unsigned k = 0; k < lanes; k++) {
			nir_def *part = nir_ishl_imm(b, nir_channel(b, whole, k), width * k % 32), **word = &words[width * k / 32];
			*word = *word == NULL ? part : nir_ior(b, *word, part);
		}
		r = words[1] != NULL ? nir_pack_64_2x32_split(b, words[0], words[1]) : words[0];
	}
	else if (starts(name, "air.pack.unorm.rgb9e5") && n == 1 && floats && a[0]->num_components == 3) r = nir_format_pack_r9g9b9e5(b, a[0]);
	else if (starts(name, "air.pack.unorm.rg11b10f") && n == 1 && floats && a[0]->num_components == 3)
		r = nir_ior(b, nir_ior(b, tiny_float(b, nir_channel(b, a[0], 0), 6), nir_ishl_imm(b, tiny_float(b, nir_channel(b, a[0], 1), 6), 11)),
			    nir_ishl_imm(b, tiny_float(b, nir_channel(b, a[0], 2), 5), 22));
	else if (!floats) {
		fail(t, "a call of %s", full);
		return;
	}
	else if (starts(name, "air.fmax") && n == 2) r = nir_fmax(b, a[0], a[1]);
	else if (starts(name, "air.fmin") && n == 2) r = nir_fmin(b, a[0], a[1]);
	else if (starts(name, "air.fmax3") && n == 3) r = nir_fmax(b, nir_fmax(b, a[0], a[1]), a[2]);
	else if (starts(name, "air.fmin3") && n == 3) r = nir_fmin(b, nir_fmin(b, a[0], a[1]), a[2]);
	else if (starts(name, "air.fmedian3") && n == 3) r = nir_fmax(b, nir_fmin(b, a[0], a[1]), nir_fmin(b, nir_fmax(b, a[0], a[1]), a[2]));
	else if (starts(name, "air.sin") && n == 1) r = close ? close_sine(t, a[0], false, false) : nir_fsin(b, a[0]);
	else if (starts(name, "air.cos") && n == 1) r = close ? close_sine(t, a[0], true, false) : nir_fcos(b, a[0]);
	else if (starts(name, "air.tan") && n == 1) r = close ? close_tangent(t, a[0], false) : nir_fdiv(b, nir_fsin(b, a[0]), nir_fcos(b, a[0]));
	else if (starts(name, "air.sinpi") && n == 1) r = close ? close_sine(t, a[0], false, true) : nir_fsin(b, nir_fmul_imm(b, a[0], M_PI));
	else if (starts(name, "air.cospi") && n == 1) r = close ? close_sine(t, a[0], true, true) : nir_fcos(b, nir_fmul_imm(b, a[0], M_PI));
	else if (starts(name, "air.tanpi") && n == 1) {
		nir_def *x = nir_fmul_imm(b, a[0], M_PI);
		r = close ? close_tangent(t, a[0], true) : nir_fdiv(b, nir_fsin(b, x), nir_fcos(b, x));
	}
	else if (starts(name, "air.atan") && n == 1) r = arc_tangent(b, a[0], care);
	else if ((starts(name, "air.asin") || starts(name, "air.acos")) && n == 1) r = arc_sine(b, a[0], care, name[5] == 'c');
	else if (starts(name, "air.cosh") && n == 1) {
		nir_def *size = nir_fabs(b, a[0]);
		nir_def *e = close ? close_power(b, size, false, -1) : nir_fexp2(b, nir_fadd_imm(b, nir_fmul_imm(b, size, M_LOG2E), -1));
		r = nir_fadd(b, e, nir_fmul_imm(b, nir_frcp(b, e), 0.25));
	}
	else if (starts(name, "air.sinh") && n == 1) r = hyperbolic(b, SINH, a[0], close);
	else if (starts(name, "air.tanh") && n == 1) r = hyperbolic(b, TANH, a[0], close);
	else if (starts(name, "air.asinh") && n == 1) r = hyperbolic(b, ASINH, a[0], close);
	else if (starts(name, "air.atanh") && n == 1) r = hyperbolic(b, ATANH, a[0], close);
	else if (starts(name, "air.acosh") && n == 1)
		r = close ? close_acosh(b, a[0]) : nir_fmul_imm(b, nir_flog2(b, nir_fadd(b, a[0], nir_fsqrt(b, nir_fadd_imm(b, nir_fmul(b, a[0], a[0]), -1)))), M_LN2);
	else if (starts(name, "air.exp2") && n == 1) r = nir_fexp2(b, a[0]);
	else if (starts(name, "air.exp10") && n == 1) r = close ? close_power(b, a[0], true, 0) : nir_fexp2(b, nir_fmul_imm(b, a[0], M_LN10 / M_LN2));
	else if (starts(name, "air.log10") && n == 1) r = nir_fmul_imm(b, nir_flog2(b, a[0]), M_LN2 / M_LN10);
	else if (starts(name, "air.trunc") && n == 1) r = nir_ftrunc(b, a[0]);
	else if (starts(name, "air.rint") && n == 1) r = nir_fround_even(b, a[0]);
	else if (starts(name, "air.round") && n == 1) {
		/* half away from zero. What is left of a number without its whole part is exact, as the number and 0.5 is not. */
		nir_def *whole = nir_ftrunc(b, a[0]);
		nir_def *over = nir_fge_imm(b, nir_fabs(b, nir_fsub(b, a[0], whole)), 0.5);
		r = nir_bcsel(b, over, nir_fadd(b, whole, nir_fsign(b, a[0])), whole);
	}
	else if (starts(name, "air.fmod") && n == 2)
		r = close ? close_remainder(t, a[0], a[1]) : nir_fsub(b, a[0], nir_fmul(b, a[1], nir_ftrunc(b, nir_fdiv(b, a[0], a[1]))));
	else if (starts(name, "air.step") && n == 2) r = nir_b2f32(b, nir_fge(b, a[1], a[0]));
	else if (starts(name, "air.copysign") && n == 2) r = signed_as(b, nir_iand_imm(b, a[0], 0x7fffffff), a[1]);
	else if (starts(name, "air.fabs") && n == 1) r = nir_fabs(b, a[0]);
	else if (starts(name, "air.saturate") && n == 1) r = nir_fsat(b, a[0]);
	else if (starts(name, "air.clamp") && n == 3) r = nir_fmin(b, nir_fmax(b, a[0], a[1]), a[2]);
	else if (starts(name, "air.mix") && n == 3) r = nir_flrp(b, a[0], a[1], a[2]);
	else if (starts(name, "air.fma") && n == 3 && (b->fp_math_ctrl & nir_fp_no_contract) != 0 && (r = power_of_e(t, i)) != NULL)
		;
	else if (starts(name, "air.fma") && n == 3)
		r = (((b->fp_math_ctrl & nir_fp_no_contract) != 0 && !may_round_twice(t, i)) || leaves_rest(a[0], a[1], a[2]) || leaves_rest(a[1], a[0], a[2])) && strncmp(full, "llvm.fmuladd.", 13) != 0 && LLVMGetTypeKind(LLVMGetTypeKind(LLVMTypeOf(i)) == LLVMVectorTypeKind ? LLVMGetElementType(LLVMTypeOf(i)) : LLVMTypeOf(i)) == LLVMFloatTypeKind
			? (known_power_of_two(a[0]) || known_power_of_two(a[1]) ? product_exact : leaves_rest(a[0], a[1], a[2]) || leaves_rest(a[1], a[0], a[2]) ? rest_alone : rounded_once)(b, a[0], a[1], a[2]) : nir_fadd(b, nir_fmul(b, a[0], a[1]), a[2]);
	else if (starts(name, "air.mad") && n == 3) r = nir_fadd(b, nir_fmul(b, a[0], a[1]), a[2]); /* OpenCL's, rounded as is fastest */
	else if (starts(name, "air.dot") && n == 2) r = nir_fdot(b, a[0], a[1]);
	else if (starts(name, "air.sqrt") && n == 1) r = nir_fsqrt(b, a[0]);
	else if (starts(name, "air.rsqrt") && n == 1) r = nir_frsq(b, a[0]);
	else if (starts(name, "air.floor") && n == 1) r = nir_ffloor(b, a[0]);
	else if (starts(name, "air.ceil") && n == 1) r = nir_fceil(b, a[0]);
	else if (starts(name, "air.fract") && n == 1) r = nir_ffract(b, a[0]);
	else if (starts(name, "air.sign") && n == 1) {
		/* nought with a sign is negative to the GPU's compiler, and what is not a number is 1: both are 0 to Metal */
		const uint32_t was = b->fp_math_ctrl;
		b->fp_math_ctrl = nir_fp_no_fast_math;
		r = nir_fsign(b, nir_fadd_imm(b, a[0], 0));
		b->fp_math_ctrl = was;
		if (was & nir_fp_preserve_nan)
			r = nir_bcsel(b, nir_feq(b, a[0], a[0]), r, nir_imm_float(b, 0));
	}
	else if (starts(name, "air.pow") && n == 2 && close && few_times(LLVMGetOperand(i, 1)) != 0) {
		const unsigned times = few_times(LLVMGetOperand(i, 1));
		nir_def *two = nir_fmul(b, a[0], a[0]);
		r = times == 1 ? a[0] : times == 2 ? two : times == 3 ? nir_fmul(b, two, a[0]) : nir_fmul(b, two, two);
	}
	else if (starts(name, "air.pow") && n == 2 && close) r = close_power_of(b, a[0], a[1]);
	else if (starts(name, "air.pow") && n == 2) {
		/* of a negative number too, for a whole power; 1 for a power of nought, and of 1 for any power. Metal promises that of
		 * the precise function only, but Apple's GPUs have it of the fast one too, which is what a program gets that asks for
		 * neither. Where NIR sees that the number is not negative, or what the power is, it leaves out what is not needed. */
		nir_def *size = nir_fabs(b, a[0]), *p = nir_fpow(b, size, a[1]), *half = nir_fmul_imm(b, a[1], 0.5);
		if (!LLVMIsConstant(LLVMGetOperand(i, 1)))
			p = nir_bcsel(b, nir_feq_imm(b, size, 1), nir_imm_float(b, 1), p); /* an endless one would give none */
		nir_def *odd = nir_fneu(b, nir_ftrunc(b, half), half), *whole = nir_feq(b, nir_ftrunc(b, a[1]), a[1]);
		nir_def *negative = nir_bcsel(b, whole, nir_bcsel(b, odd, nir_fneg(b, p), p), nir_imm_float(b, NAN));
		r = nir_bcsel(b, nir_feq_imm(b, a[1], 0), nir_imm_float(b, 1), nir_bcsel(b, nir_flt_imm(b, a[0], 0), negative, p));
	}
	else if (starts(name, "air.powr") && n == 2) r = close ? nir_bcsel(b, nir_flt_imm(b, a[0], 0), nir_imm_float(b, NAN), close_pow(b, a[0], a[1], false)) : nir_fpow(b, a[0], a[1]);
	else if (starts(name, "air.nextafter") && n == 2) {
		/* the bits of a float, as a whole number, are in the order of its size: one more or one less; of one of 16 bits its own */
		LLVMTypeRef type = LLVMTypeOf(i);
		const bool small = is_short_float(type);
		nir_def *from = small ? short_float_of(t, short_float_bits(t, a[0], type), type) : a[0];
		nir_def *to = small ? short_float_of(t, short_float_bits(t, a[1], type), type) : a[1];
		nir_def *up = nir_flt(b, from, to), *more = nir_ieq(b, up, nir_flt_imm(b, nir_fneg(b, from), 0));
		nir_def *next = nir_iadd(b, small ? short_float_bits(t, from, type) : from, nir_bcsel(b, more, nir_imm_int(b, 1), nir_imm_int(b, -1)));
		nir_def *least = nir_ior_imm(b, small ? nir_iand_imm(b, nir_ushr_imm(b, to, 16), 0x8000) : nir_iand_imm(b, to, 0x80000000), 1);
		next = nir_bcsel(b, nir_feq_imm(b, from, 0), least, next);
		r = nir_bcsel(b, nir_feq(b, from, to), to, small ? short_float_of(t, next, type) : next);
	}
	else if (starts(name, "air.log2") && n == 1) r = nir_flog2(b, a[0]);
	else if (starts(name, "air.log") && n == 1) r = nir_fmul_imm(b, nir_flog2(b, a[0]), 0.6931471805599453);
	else if (starts(name, "air.exp") && n == 1) r = close ? close_power(b, a[0], false, 0) : nir_fexp2(b, nir_fmul_imm(b, a[0], 1.4426950408889634));
	else if (starts(name, "air.atan2") && n == 2) r = arc_tangent_of_two(b, a[0], a[1], care);
	else if (starts(name, "air.dfdx") && n == 1) r = nir_ddx(b, a[0]);
	else if (starts(name, "air.dfdy") && n == 1) r = nir_ddy(b, a[0]);
	else if (starts(name, "air.fwidth") && n == 1) r = nir_fadd(b, nir_fabs(b, nir_ddx(b, a[0])), nir_fabs(b, nir_ddy(b, a[0])));
	else {
		fail(t, "a call of %s", full);
		return;
	}
	worked_out(t, i, r);
}

nir_block *
new_block(struct translator *t)
{
	nir_function_impl *impl = t->b.impl;
	nir_block *block = nir_block_create(impl);
	exec_list_push_tail(&impl->body, &block->cf_node.node);
	block->cf_node.parent = &impl->cf_node;
	return block;
}

static nir_block *
block_of(struct translator *t, LLVMBasicBlockRef block)
{
	struct hash_entry *entry = _mesa_hash_table_search(t->blocks, block);
	if (entry == NULL) {
		fail(t, "a jump to a block that nothing leads to");
		return t->b.impl->end_block;
	}
	return entry->data;
}

/* A null pointer beside one into threadgroup memory: into it too, so far before its start that it is 0 as a number, which no place in it is */
static struct value *
shared_null(struct translator *t)
{
	struct value *value = rzalloc(t->b.shader, struct value);
	value->kind = POINTER;
	value->space = SHARED_SPACE;
	value->def = nir_imm_int(&t->b, -SHARED_START);
	return value;
}

/* Before the block that is translated now goes on to `to`: what the phis of `to` are when it is come to from here */
static void
hand_on(struct translator *t, LLVMBasicBlockRef to)
{
	nir_builder *b = &t->b;
	for (LLVMValueRef i = LLVMGetFirstInstruction(to); i != NULL && LLVMGetInstructionOpcode(i) == LLVMPHI && !t->failed;
	     i = LLVMGetNextInstruction(i)) {
		struct hash_entry *entry = _mesa_hash_table_search(t->phis, i);
		const unsigned n = LLVMCountIncoming(i);
		for (unsigned k = 0; k < n && entry != NULL; k++) {
			if (LLVMGetIncomingBlock(i, k) != t->block)
				continue;
			struct phi *phi = entry->data;
			if (phi->log) {
				struct value *value = get(t, LLVMGetIncomingValue(i, k));
				if (!t->failed && value->kind == PLAIN)
					nir_store_var(b, phi->variable, value->def, 1);
				else
					fail(t, "a log for text after a branch, or something else");
				break;
			}
			if (phi->holder != NULL) {
				struct value *value = get(t, LLVMGetIncomingValue(i, k));
				if (!t->failed && !hold(t, phi->holder, value))
					fail(t, "a structure after a branch that does not fit its type");
				break;
			}
			if (phi->pointer) {
				struct value *value = get(t, LLVMGetIncomingValue(i, k));
				if (t->failed)
					return;
				if (value->kind == POINTER && value->null && phi->address == NULL && is_of_group(LLVMTypeOf(i)))
					value = shared_null(t);
				if (phi->base != NULL && value->variable != phi->base->variable && value->kind == POINTER && phi->base->kind == POINTER) {
					/* one of two variables of the function's own, or one of these and null: onememory.c */
					if (phi->base->null && phi->base->variable == NULL && value->own != 0) {
						beside(t, phi->base, value);
						phi->base = value;
					} else {
						struct value *base = beside(t, phi->base, value);
						value = base != NULL ? beside(t, value, base) : NULL;
						if (value == NULL) {
							fail(t, "a pointer after a branch into one of several places that are not all buffers");
							return;
						}
						phi->base = base;
					}
				}
				phi->ways++;
				phi->elsewhere |= !add_places(t, &phi->choice, value);
				const bool resource = value->kind == TEXTURE || value->kind == SAMPLER;
				const struct value *base = phi->base;
				if (resource || (base != NULL && (base->kind == TEXTURE || base->kind == SAMPLER))) {
					const struct value *like = base != NULL && base->kind != POINTER ? base : value;
					nir_def *number = number_as(t, value, like, &phi->among);
					if (number == NULL || (base != NULL && base->kind == POINTER && (!base->null || phi->taken))) {
						fail(t, "a texture or a sampler after a branch, and another kind of it on another way");
						return;
					}
					phi->base = resource ? value : phi->base;
					nir_store_var(b, phi->variable, number, 1);
					break;
				}
				if (!value->null) {
					/* of several kinds of argument buffers, or of what may be no one knows what */
					const bool raw = value->raw || (base != NULL && !base->null && base->layout != value->layout);
					phi->raw |= raw;
					t->raws |= raw && phi->taken;
				}
				if (phi->address != NULL && value->variable == NULL) {
					nir_def *address = address_of(t, value);
					if (address == NULL) {
						fail(t, "a pointer after a branch into one of several places that are not all buffers");
						return;
					}
					nir_store_var(b, phi->address, address, 1);
					if (phi->base == NULL || phi->base->null)
						phi->base = value;
				} else if (value->kind != POINTER || (phi->base != NULL && !one_place(phi->base, value))) {
					fail(t, "a pointer after a branch into one of several places");
					return;
				}
				phi->base = phi->base != NULL ? phi->base : value;
				nir_store_var(b, phi->variable, value->def, 1);
				break;
			}
			const bool wide = wide_words(LLVMTypeOf(i)) != 0;
			nir_def *value = wide ? wide_number(t, LLVMGetIncomingValue(i, k)) : number(t, LLVMGetIncomingValue(i, k));
			if (t->failed || (!wide && !fits(value, LLVMTypeOf(i)))) {
				fail(t, "a value after a branch that does not fit its type");
				return;
			}
			nir_store_var(b, phi->variable, value, nir_component_mask(value->num_components));
			break;
		}
	}
}

/* Whether a vertex's layer or viewport (NULL: the function gives none) is another than the one that `word` says, of as many as the next
 * word does. One that is not there is the first, as an Apple M4 has it. */
nir_def *
of_another(nir_builder *b, nir_def *index, unsigned word)
{
	nir_def *zero = nir_imm_int(b, 0);
	index = index == NULL ? zero : nir_bcsel(b, nir_ult(b, index, of_the_draw(b, word + 1)), index, zero);
	return nir_ine(b, index, of_the_draw(b, word));
}

/* The end of a block: where the function goes on */
static void
leave(struct translator *t, LLVMValueRef last)
{
	nir_builder *b = &t->b;
	const unsigned n = LLVMGetNumSuccessors(last);
	for (unsigned k = 0; k < n; k++)
		hand_on(t, LLVMGetSuccessor(last, k));
	if (t->failed)
		return;
	switch (LLVMGetInstructionOpcode(last)) {
	case LLVMRet: {
		if (t->after != NULL) {
			/* a call: the caller goes on with what is given back */
			if (t->passing) {
				t->given = LLVMGetNumOperands(last) == 1 ? get(t, LLVMGetOperand(last, 0)) : NULL;
			} else if (t->returning != NULL) {
				struct value *value = LLVMGetNumOperands(last) == 1 ? get(t, LLVMGetOperand(last, 0)) : NULL;
				if (t->failed || value == NULL || !hold(t, t->returning, value)) {
					fail(t, "a function of its own that gives back another structure than it says");
					return;
				}
			} else if (t->returned != NULL) {
				nir_def *value = LLVMGetNumOperands(last) == 1 ? number(t, LLVMGetOperand(last, 0)) : NULL;
				if (t->failed || value == NULL || value->bit_size != glsl_get_bit_size(t->returned->type)
				    || value->num_components != glsl_get_vector_elements(t->returned->type)) {
					fail(t, "a function of its own that gives back something else than it says");
					return;
				}
				nir_store_var(b, t->returned, value, nir_component_mask(value->num_components));
			}
			nir_goto(b, t->after);
			return;
		}
		if (t->primitive != NULL)
			nir_store_var(b, t->primitive, of_the_patch(t, AIR_RECORD_PRIMITIVE), 1);
		if (t->corner != NULL)
			hand_on_corner(t);
		if (is_of_tile(t))
			tile_ends(t);
		if (LLVMGetNumOperands(last) != 0) {
			struct value *value = get(t, LLVMGetOperand(last, 0));
			if (t->failed)
				return;
			struct value *one = value;
			if (value->kind == PLAIN && t->results == 1)
				value = &(struct value){ .kind = AGGREGATE, .count = 1, .fields = &one };
			if (value->kind != AGGREGATE || value->count != t->results) {
				fail(t, "%u results where the function says it has %u", value->kind == AGGREGATE ? value->count : 1, t->results);
				return;
			}
			nir_def *given[AIR_RESULTS] = { NULL };
			unsigned clip = 0;
			for (unsigned k = 0; k < value->count; k++) {
				struct value *field = value->fields[k];
				if ((int)k == t->tile_result) {
					tile_leave(t, field);
					if (t->failed)
						return;
					continue;
				}
				if (t->result[k] == NULL) {
					/* distances from planes */
					const unsigned count = field != NULL && field->kind == AGGREGATE ? field->count : 1;
					for (unsigned i = 0; i < count; i++) {
						struct value *one = field != NULL && field->kind == AGGREGATE ? field->fields[i] : field;
						if (one == NULL || one->kind != PLAIN || one->def->bit_size != 32 || clip + one->def->num_components > t->clip_count) {
							fail(t, "a distance from a plane that is not a number");
							return;
						}
						for (unsigned lane = 0; lane < one->def->num_components; lane++)
							nir_store_var(b, t->clips[clip++], nir_channel(b, one->def, lane), 1);
					}
					continue;
				}
				const struct glsl_type *type = t->result[k]->type;
				nir_def *out = field != NULL && field->kind == PLAIN ? field->def : NULL;
				if (out != NULL && out->bit_size == 1)
					out = nir_b2i32(b, out);
				if (out != NULL && t->result[k]->data.fb_fetch_output && out->num_components < glsl_get_vector_elements(type))
					out = nir_pad_vector_imm_int(b, out, 0, glsl_get_vector_elements(type));
				if (out == NULL || out->bit_size != glsl_get_bit_size(type) || out->num_components != glsl_get_vector_elements(type)) {
					fail(t, "a result that is not the number or the vector that the function says");
					return;
				}
				const unsigned sign = t->result_sign[k];
				given[k] = sign == 0 ? out : nir_ishr_imm(b, nir_ishl_imm(b, out, 32 - sign), 32 - sign);
				if (t->result_mask[k] != 0)
					given[k] = nir_iand_imm(b, given[k], (1u << t->result_mask[k]) - 1);
			}
			nir_def *layer = t->layer >= 0 ? given[t->layer] : NULL, *viewport = t->viewport >= 0 ? given[t->viewport] : NULL;
			if (t->thrown & AIR_VIEWS) {
				/* where this view goes, from where the function says */
				nir_def *more = of_the_draw(b, AIR_VIEW_LAYER_WORD);
				layer = layer != NULL ? given[t->layer] = nir_iadd(b, layer, more) : more;
				more = of_the_draw(b, AIR_VIEW_VIEWPORT_WORD);
				viewport = viewport != NULL ? given[t->viewport] = nir_iadd(b, viewport, more) : more;
			}
			if ((t->thrown & (AIR_OTHER_LAYERS | AIR_OTHER_VIEWPORTS)) != 0 && t->position >= 0) {
				/* The GPU gives a primitive to a layer or a viewport only from a program for whole primitives, which there is
				 * none of here. The plug-in draws for one layer and one viewport at a time, and this program puts the
				 * vertices of all others in one place far outside: a primitive has one layer, that of all its vertices. */
				nir_def *other = nir_imm_false(b);
				if (t->thrown & AIR_OTHER_LAYERS)
					other = nir_ior(b, other, of_another(b, layer, AIR_LAYER_WORD));
				if (t->thrown & AIR_OTHER_VIEWPORTS)
					other = nir_ior(b, other, of_another(b, viewport, AIR_VIEWPORT_WORD));
				given[t->position] = nir_bcsel(b, other, nir_imm_vec4(b, 1024, 1024, 0, 1), given[t->position]);
			}
			for (unsigned k = 0; k < value->count; k++) {
				if (given[k] == NULL)
					continue;
				if (b->shader->info.stage == MESA_SHADER_VERTEX && t->result[k]->data.location == VARYING_SLOT_PSIZ)
					given[k] = nir_fmin_imm(b, given[k], 511); /* no point is larger in Metal, whatever the function asks for */
				/* A depth of the function's own is kept between 0 and 1, also in 32-bit floats, which would take any number: so an Apple GPU keeps it (tools/soft/tests.m) */
				if (b->shader->info.stage == MESA_SHADER_FRAGMENT && t->result[k]->data.location == FRAG_RESULT_DEPTH) {
					const uint32_t was = b->fp_math_ctrl;
					b->fp_math_ctrl = nir_fp_no_fast_math; /* what is no number stays none: it passes no test of "less" or "greater", and min() would make a depth of it */
					nir_def *z = given[k];
					z = nir_bcsel(b, nir_flt_imm(b, z, 0), nir_imm_float(b, 0), z);
					given[k] = nir_bcsel(b, nir_fgt_imm(b, z, 1), nir_imm_float(b, 1), z);
					b->fp_math_ctrl = was;
				}
				nir_store_var(b, t->result[k], given[k], nir_component_mask(given[k]->num_components));
			}
		}
		nir_goto(b, b->impl->end_block);
		return;
	}
	case LLVMUnreachable:
		nir_goto(b, b->impl->end_block);
		return;
	case LLVMUncondBr:
		nir_goto(b, block_of(t, LLVMGetSuccessor(last, 0)));
		return;
	case LLVMCondBr: {
		nir_def *condition = number(t, LLVMGetCondition(last));
		if (t->failed || condition->bit_size != 1 || condition->num_components != 1) {
			fail(t, "a branch on something that is not one truth");
			return;
		}
		nir_block *yes = block_of(t, LLVMGetSuccessor(last, 0)), *no = block_of(t, LLVMGetSuccessor(last, 1));
		if (yes == no)
			nir_goto(b, yes);
		else
			nir_goto_if(b, yes, condition, no);
		return;
	}
	case LLVMSwitch: {
		/* the first way is the one for no case; each case asks in a block of its own, as Mesa's reader of SPIR-V has it */
		nir_def *value = number(t, LLVMGetOperand(last, 0));
		if (t->failed || value->bit_size == 1 || value->num_components != 1) {
			fail(t, "a switch on something that is not one integer");
			return;
		}
		for (unsigned k = 1; k < n; k++) {
			nir_def *is = nir_ieq_imm(b, value, LLVMConstIntGetZExtValue(LLVMGetSwitchCaseValue(last, k)));
			nir_block *next = new_block(t);
			nir_goto_if(b, block_of(t, LLVMGetSuccessor(last, k)), is, next);
			b->cursor = nir_after_block(next);
		}
		nir_goto(b, block_of(t, LLVMGetSuccessor(last, 0)));
		return;
	}
	default:
		fail(t, "a block that ends with LLVM's kind %d", (int)LLVMGetInstructionOpcode(last));
	}
}

/* The blocks of a function in an order in which each comes after all that lead to it, but for the ways back in a loop.
 * `state`: 1 being walked, 2 done; the order is filled from its end. */
static void
order_from(LLVMBasicBlockRef block, struct hash_table *state, LLVMBasicBlockRef *order, unsigned *left)
{
	if (_mesa_hash_table_search(state, block) != NULL)
		return;
	_mesa_hash_table_insert(state, block, (void *)(uintptr_t)1);
	LLVMValueRef last = LLVMGetBasicBlockTerminator(block);
	const unsigned n = last != NULL ? LLVMGetNumSuccessors(last) : 0;
	/* the last way first, so that the first comes first in the order */
	for (unsigned k = n; k > 0; k--)
		order_from(LLVMGetSuccessor(last, k - 1), state, order, left);
	order[--*left] = block;
}

static void instruction(struct translator *t, LLVMValueRef i);

/* Whether all that a pointer may be is steps from one pointer: `root`, NULL until one is found. `seen` has the phis that were
 * asked, for loops; a function with more of them than fit is taken for one with several roots. */
static bool
one_root(LLVMValueRef pointer, LLVMValueRef *root, LLVMValueRef *seen, unsigned *count)
{
	if (LLVMIsAGetElementPtrInst(pointer) || LLVMIsABitCastInst(pointer) || LLVMIsAFreezeInst(pointer))
		return one_root(LLVMGetOperand(pointer, 0), root, seen, count);
	if (LLVMIsASelectInst(pointer))
		return one_root(LLVMGetOperand(pointer, 1), root, seen, count) && one_root(LLVMGetOperand(pointer, 2), root, seen, count);
	if (LLVMIsAPHINode(pointer)) {
		for (unsigned k = 0; k < *count; k++)
			if (seen[k] == pointer)
				return true;
		if (*count == 32)
			return false;
		seen[(*count)++] = pointer;
		for (unsigned k = 0; k < LLVMCountIncoming(pointer); k++)
			if (!one_root(LLVMGetIncomingValue(pointer, k), root, seen, count))
				return false;
		return true;
	}
	if (*root == NULL)
		*root = pointer;
	return *root == pointer;
}

static const struct glsl_type *
variable_type(LLVMTypeRef type)
{
	const unsigned n = components_of(type);
	if (bits_of(type) == 0)
		return NULL;
	return bits_of(type) == 1 ? glsl_bvec_type(n) : bits_of(type) == 64 ? glsl_i64vec_type(n) : is_float(type) ? glsl_vec_type(n) : glsl_ivec_type(n);
}

/* So many values a function may have as it is translated, before any is found to be needless. Every call is written out, so what is given grows without an end: a function that calls another one twice, which calls a
 * third one twice, and so on. The largest functions of macOS's own have some 32,000, and a GPU's program of a million instructions nobody waits for. */
enum { MOST_VALUES = 1000000, WIDE_DIVISION = 3000 /* what becomes of a division of 64 bits */ };

/* A function's blocks, from `first` of NIR's on, where the translator is.
 *
 * LLVM's blocks go on to any other, and NIR as Mesa's compilers take it has ifs and loops only. NIR can also be written with
 * blocks that jump, which Mesa's nir_lower_goto_ifs() then turns into ifs and loops: that is what is written here, as Mesa's
 * reader of SPIR-V does for OpenCL. A value that depends on the way taken (LLVM's phi) is a local variable, written at the end
 * of each block that leads to it and read where the phi is; Mesa makes values of them again. The blocks are translated in an
 * order in which a value is made before it is used. */
static void
body(struct translator *t, LLVMValueRef function, nir_block *first)
{
	nir_builder *b = &t->b;
	const unsigned n = LLVMCountBasicBlocks(function);
	LLVMBasicBlockRef *order = ralloc_array(b->shader, LLVMBasicBlockRef, n);
	struct hash_table *state = _mesa_pointer_hash_table_create(b->shader);
	unsigned left = n;
	if (n == 0) {
		fail(t, "a function without a body: %s", name_of(function));
		return;
	}
	order_from(LLVMGetEntryBasicBlock(function), state, order, &left);
	/* blocks that nothing leads to are left out: `left` of them */
	t->blocks = _mesa_pointer_hash_table_create(b->shader);
	t->phis = _mesa_pointer_hash_table_create(b->shader);
	for (unsigned k = left; k < n; k++) {
		_mesa_hash_table_insert(t->blocks, order[k], k == left ? first : new_block(t));
		for (LLVMValueRef i = LLVMGetFirstInstruction(order[k]); i != NULL && LLVMGetInstructionOpcode(i) == LLVMPHI;
		     i = LLVMGetNextInstruction(i)) {
			LLVMTypeRef of = LLVMTypeOf(i);
			struct phi *phi = rzalloc(b->shader, struct phi);
			const struct glsl_type *type = variable_type(of);
			if (type != NULL) {
				phi->variable = nir_local_variable_create(b->impl, type, "phi");
			} else if (wide_words(of) != 0) {
				phi->variable = nir_local_variable_create(b->impl, glsl_vector_type(GLSL_TYPE_UINT, wide_words(of)), "phi");
			} else if (chooses_log(t, i, 0)) {
				phi->log = true;
				phi->variable = nir_local_variable_create(b->impl, glsl_uint_type(), "phi_log");
			} else if (LLVMGetTypeKind(of) == LLVMPointerTypeKind) {
				phi->pointer = true;
				phi->number = t->pointer_phis++;
				phi->variable = nir_local_variable_create(b->impl, glsl_uint_type(), "phi_offset");
				LLVMValueRef root = NULL, seen[32];
				unsigned count = 0;
				/* (threadgroup memory is one place, whatever is there) */
				if (!is_of_group(of) && !one_root(i, &root, seen, &count))
					phi->address = nir_local_variable_create(b->impl, glsl_uint_type(), "phi_address");
			} else if (LLVMGetTypeKind(of) == LLVMVectorTypeKind) {
				/* (the 64 numbers of an 8 x 8 matrix that a SIMD group has together, nearly always) */
				fail(t, "a vector of %u numbers after a branch, as the matrices of a SIMD group are", LLVMGetVectorSize(of));
				return;
			} else if ((phi->holder = holder_of(t, of)) == NULL) {
				fail(t, "a choice between structures with parts of types that are not written, after a branch");
				return;
			}
			_mesa_hash_table_insert(t->phis, i, phi);
		}
	}
	for (unsigned k = left; k < n && !t->failed; k++) {
		t->block = order[k];
		b->cursor = nir_after_block(block_of(t, order[k]));
		LLVMValueRef last = LLVMGetBasicBlockTerminator(order[k]);
		for (LLVMValueRef i = LLVMGetFirstInstruction(order[k]); i != NULL && i != last && !t->failed; i = LLVMGetNextInstruction(i)) {
			t->now = i;
			instruction(t, i);
			if (b->impl->ssa_alloc > MOST_VALUES) { /* (not where it is: that says nothing) */
				t->now = NULL;
				fail(t, "more than %u values, with every call written out", MOST_VALUES);
			}
		}
		t->now = last;
		if (last == NULL)
			fail(t, "a block without an end");
		if (!t->failed)
			leave(t, last);
	}
}

/* A variable for each number or vector of a structure or an array, in its shape: the place where a function of the module's
 * own puts what it gives back. NULL: a part of a type that is not written. */
struct value *
holder_of(struct translator *t, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	const LLVMTypeKind kind = LLVMGetTypeKind(type);
	if (kind == LLVMStructTypeKind || kind == LLVMArrayTypeKind) {
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = AGGREGATE;
		value->count = kind == LLVMArrayTypeKind ? LLVMGetArrayLength2(type) : LLVMCountStructElementTypes(type);
		if (value->count > 64)
			return NULL;
		value->fields = rzalloc_array(b->shader, struct value *, value->count);
		for (unsigned k = 0; k < value->count; k++) {
			value->fields[k] = holder_of(t, kind == LLVMArrayTypeKind ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, k));
			if (value->fields[k] == NULL)
				return NULL;
		}
		return value;
	}
	const struct glsl_type *as = variable_type(type);
	if (as == NULL)
		return NULL;
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = LOCAL;
	value->variable = nir_local_variable_create(b->impl, as, "part");
	return value;
}

bool
hold(struct translator *t, struct value *holder, struct value *value)
{
	if (holder->kind == AGGREGATE) {
		if (value->kind != AGGREGATE || value->count != holder->count)
			return false;
		for (unsigned k = 0; k < holder->count; k++)
			if (value->fields[k] == NULL || !hold(t, holder->fields[k], value->fields[k]))
				return false;
		return true;
	}
	if (value->kind != PLAIN || value->def->num_components != glsl_get_vector_elements(holder->variable->type)
	    || value->def->bit_size != glsl_get_bit_size(holder->variable->type))
		return false;
	nir_store_var(&t->b, holder->variable, value->def, nir_component_mask(value->def->num_components));
	return true;
}

struct value *
held(struct translator *t, struct value *holder)
{
	if (holder->kind == AGGREGATE) {
		struct value *value = rzalloc(t->b.shader, struct value);
		*value = *holder;
		value->fields = rzalloc_array(t->b.shader, struct value *, holder->count);
		for (unsigned k = 0; k < holder->count; k++)
			value->fields[k] = held(t, holder->fields[k]);
		return value;
	}
	return plain(t, nir_load_var(&t->b, holder->variable));
}

/* Whether an alloca is only loaded and stored whole, as its own type, or handed to a call (sincos, an atomic's expected value,
 * lifetime notes) */
static bool
whole_uses(LLVMValueRef pointer, LLVMTypeRef type, unsigned depth)
{
	for (LLVMUseRef use = LLVMGetFirstUse(pointer); use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		switch (LLVMGetInstructionOpcode(user)) {
		case LLVMLoad:
			if (LLVMTypeOf(user) != type)
				return false;
			break;
		case LLVMStore:
			if (LLVMGetOperand(user, 1) != pointer || LLVMTypeOf(LLVMGetOperand(user, 0)) != type)
				return false;
			break;
		case LLVMCall: {
			/* a function of the module's own does with it what it does with that argument; Metal's take all of it */
			LLVMValueRef called = LLVMGetCalledValue(user);
			if (strncmp(name_of(called), "llvm.mem", 8) == 0)
				return false;
			if (!LLVMIsAFunction(called) || LLVMCountBasicBlocks(called) == 0)
				break;
			for (unsigned k = 0; k < LLVMCountParams(called) && k < LLVMGetNumArgOperands(user); k++)
				if (LLVMGetOperand(user, k) == pointer && (depth >= 16 || !whole_uses(LLVMGetParam(called, k), type, depth + 1)))
					return false;
			break;
		}
		case LLVMBitCast:
			/* Metal's compiler leaves a cast of a pointer to a pointer that nothing takes */
			if (LLVMGetFirstUse(user) == NULL)
				break;
			return false;
		default:
			return false;
		}
	}
	return true;
}

/* Where the memory starts that a pointer counts its bytes from, as the GPU addresses it. NULL: not memory of a buffer. */
nir_def *
address_of(struct translator *t, const struct value *pointer)
{
	nir_builder *b = &t->b;
	if (pointer->kind != POINTER || pointer->variable != NULL || pointer->space == SHARED_SPACE || pointer->listed != 0)
		return NULL;
	if (pointer->address != NULL)
		return pointer->address;
	if (pointer->null)
		return nir_imm_int(b, 0);
	t->out->buffers |= 1u << pointer->buffer;
	return nir_load_ssbo_address(b, 1, 32, nir_imm_int(b, pointer->buffer), nir_imm_int(b, 0));
}

static bool
into_shared(const struct value *value)
{
	return value->kind == POINTER && !value->null && value->space == SHARED_SPACE && value->variable == NULL && value->address == NULL;
}

/* Whether two pointers count from one place, so that only their bytes differ */
static bool
one_place(const struct value *a, const struct value *b)
{
	/* (all threadgroup memory is one place, whose bytes are counted from its start) */
	return (a->buffer == b->buffer || (into_shared(a) && into_shared(b))) && a->space == b->space && a->variable == b->variable && a->address == b->address
		&& a->null == b->null && a->listed == b->listed && a->sampler == b->sampler;
}

/* The one of two structures or pointers that a truth chooses: part by part. NULL: they are not alike. */
struct value *
choose(struct translator *t, nir_def *truth, struct value *yes, struct value *no)
{
	nir_builder *b = &t->b;
	struct value *value = rzalloc(b->shader, struct value);
	if (yes->kind == POINTER && yes->null && into_shared(no))
		yes = shared_null(t);
	else if (no->kind == POINTER && no->null && into_shared(yes))
		no = shared_null(t);
	if (yes->kind == POINTER && no->kind == POINTER && yes->variable != no->variable) {
		/* two variables of the function's own, or one of these and null: onememory.c */
		struct value *first = beside(t, yes, no), *second = first != NULL ? beside(t, no, first) : NULL;
		if (second == NULL)
			return NULL;
		yes = first;
		no = second;
	}
	*value = *yes;
	if (yes->kind == PLAIN && no->kind == PLAIN) {
		if (yes->def->num_components != no->def->num_components || yes->def->bit_size != no->def->bit_size)
			return NULL;
		value->def = nir_bcsel(b, yes->def->bit_size == 1 || truth->num_components == yes->def->num_components ? truth
					    : nir_replicate(b, truth, yes->def->num_components), yes->def, no->def);
		return value;
	}
	const bool resources = yes->kind == TEXTURE || yes->kind == SAMPLER;
	if (resources || no->kind == TEXTURE || no->kind == SAMPLER) {
		const struct value *one = resources ? yes : no;
		uint32_t which = 0;
		if (yes == no)
			return yes;
		nir_def *first = number_as(t, yes, one, &which), *second = number_as(t, no, one, &which);
		if (first == NULL || second == NULL)
			return NULL;
		*value = *one;
		value->def = nir_bcsel(b, truth, first, second);
		value->among = which;
		value->index = NULL;
		return value;
	}
	if (yes->kind == POINTER && no->kind == POINTER) {
		if (!one_place(yes, no)) {
			nir_def *first = address_of(t, yes), *second = address_of(t, no);
			if (first == NULL || second == NULL)
				return NULL;
			value->address = nir_bcsel(b, truth, first, second);
			value->space = yes->null ? no->space : yes->space;
			value->null = false;
		}
		/* where in an argument buffer it is, is not known then */
		value->layout = yes->null ? no->layout : no->null || yes->layout == no->layout ? yes->layout : NULL;
		value->moved = value->spread = value->layout != NULL;
		value->index = NULL;
		value->raw = yes->raw || no->raw || (value->layout == NULL && (yes->layout != NULL || no->layout != NULL));
		value->nullable = yes->nullable || no->nullable;
		value->def = nir_bcsel(b, truth, yes->def, no->def);
		struct choice *places = NULL;
		value->choice = add_places(t, &places, yes) && add_places(t, &places, no) ? choice_for(places, value) : NULL;
		return value;
	}
	if (yes->kind == AGGREGATE && no->kind == AGGREGATE && yes->count == no->count) {
		value->fields = rzalloc_array(b->shader, struct value *, yes->count);
		for (unsigned k = 0; k < yes->count; k++) {
			if (yes->fields[k] == NULL || no->fields[k] == NULL || (value->fields[k] = choose(t, truth, yes->fields[k], no->fields[k])) == NULL)
				return NULL;
		}
		return value;
	}
	if (yes == no)
		return yes;
	return NULL;
}

/* A call of a function of the module's own: its blocks in the place of the call, with the caller's values as its arguments.
 * A pointer to a variable of the caller's is such a value, so what the function writes there the caller reads. */
void
call_own(struct translator *t, LLVMValueRef i, LLVMValueRef function)
{
	nir_builder *b = &t->b;
	const unsigned n = LLVMGetNumArgOperands(i);
	LLVMTypeRef type = LLVMTypeOf(i);
	const bool nothing = LLVMGetTypeKind(type) == LLVMVoidTypeKind;
	const bool parts = LLVMGetTypeKind(type) == LLVMStructTypeKind || LLVMGetTypeKind(type) == LLVMArrayTypeKind;
	struct value *holder = parts ? holder_of(t, type) : NULL;
	/* a pointer, or a structure that holds what no variable can (textures, samplers, pointers): passed on as it is, from a function with one
	 * return, which every way through it reaches, so that what it gives back is there after the call */
	unsigned returns = 0;
	for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(function); block != NULL; block = LLVMGetNextBasicBlock(block))
		returns += LLVMGetInstructionOpcode(LLVMGetBasicBlockTerminator(block)) == LLVMRet;
	const bool pointer = LLVMGetTypeKind(type) == LLVMPointerTypeKind, passing = (pointer || (parts && holder == NULL)) && returns == 1;
	/* a function called by reference may be handed more arguments than it takes, which it does not see */
	if (t->depth >= AIR_DEPTH || LLVMCountParams(function) > n || (!nothing && !passing && holder == NULL && variable_type(type) == NULL)) {
		fail(t, "a call of %s: too deep, or with arguments or a result that are not written", name_of(function));
		return;
	}
	struct hash_table *values = _mesa_pointer_hash_table_create(b->shader);
	for (unsigned k = 0; k < LLVMCountParams(function); k++) {
		struct value *value = get(t, LLVMGetOperand(i, k));
		if (t->failed)
			return;
		_mesa_hash_table_insert(values, LLVMGetParam(function, k), value);
	}
	struct translator caller = *t;
	nir_block *first = new_block(t), *after = new_block(t);
	nir_goto(b, first);
	t->values = values;
	t->after = after;
	t->returned = nothing || parts || pointer ? NULL : nir_local_variable_create(b->impl, variable_type(type), "returned");
	t->returning = holder;
	t->passing = passing;
	t->given = NULL;
	t->calls[t->depth++] = i;
	body(t, function, first);
	nir_variable *returned = t->returned;
	struct value *given = t->given;
	t->values = caller.values;
	t->blocks = caller.blocks;
	t->phis = caller.phis;
	t->block = caller.block;
	t->after = caller.after;
	t->returned = caller.returned;
	t->returning = caller.returning;
	t->passing = caller.passing;
	t->given = caller.given;
	t->depth = caller.depth;
	t->now = caller.now;
	b->cursor = nir_after_block(after);
	if (returned != NULL && !t->failed)
		finish(t, i, nir_load_var(b, returned));
	if (holder != NULL && !t->failed)
		set(t, i, held(t, holder));
	if (passing && !t->failed) {
		if (given == NULL) {
			fail(t, "a call of %s that gives back nothing", name_of(function));
			return;
		}
		set(t, i, given);
	}
}

/* Whether every way to `later` comes through `first`: blocks of one function */
static bool
always_after(LLVMBasicBlockRef first, LLVMBasicBlockRef later)
{
	LLVMValueRef function = LLVMGetBasicBlockParent(later);
	if (first == later)
		return true;
	const unsigned n = LLVMCountBasicBlocks(function);
	LLVMBasicBlockRef *come = malloc(2 * n * sizeof(*come)), *todo = come + n;
	if (come == NULL)
		return false;
	unsigned count = 0, waiting = 0;
	bool around = false;
	LLVMBasicBlockRef entry = LLVMGetEntryBasicBlock(function);
	if (entry != first)
		todo[waiting++] = come[count++] = entry;
	while (waiting != 0 && !around) {
		LLVMBasicBlockRef block = todo[--waiting];
		around = block == later;
		LLVMValueRef last = LLVMGetBasicBlockTerminator(block);
		for (unsigned k = 0; last != NULL && k < LLVMGetNumSuccessors(last); k++) {
			LLVMBasicBlockRef next = LLVMGetSuccessor(last, k);
			unsigned at = 0;
			while (at < count && come[at] != next)
				at++;
			if (at == count && next != first)
				todo[waiting++] = come[count++] = next;
		}
	}
	free(come);
	return !around;
}

/* Whether a block is come to again after it: it is in a loop */
static bool
comes_again(LLVMBasicBlockRef block)
{
	const unsigned n = LLVMCountBasicBlocks(LLVMGetBasicBlockParent(block));
	LLVMBasicBlockRef *come = malloc((n + 1) * sizeof(*come));
	if (come == NULL)
		return true;
	unsigned count = 1, done = 0;
	bool again = false;
	come[0] = block;
	while (done < count && !again) {
		LLVMValueRef last = LLVMGetBasicBlockTerminator(come[done++]);
		for (unsigned k = 0; last != NULL && k < LLVMGetNumSuccessors(last) && !again; k++) {
			LLVMBasicBlockRef next = LLVMGetSuccessor(last, k);
			unsigned at = 0;
			again = next == block;
			while (at < count && come[at] != next)
				at++;
			if (at == count)
				come[count++] = next;
		}
	}
	free(come);
	return again;
}

static LLVMBasicBlockRef
block_at(const struct spot *spot, unsigned depth)
{
	return depth < spot->depth ? LLVMGetInstructionParent(spot->calls[depth]) : spot->block;
}

static struct spot
here(const struct translator *t)
{
	struct spot spot = { .depth = t->depth, .block = t->block };
	memcpy(spot.calls, t->calls, sizeof(spot.calls));
	return spot;
}

/* How many calls lead to both */
static unsigned
shared_calls(const struct spot *a, const struct spot *b)
{
	unsigned k = 0;
	while (k < a->depth && k < b->depth && a->calls[k] == b->calls[k])
		k++;
	return k;
}

/* Whether every way to `later` comes through `first`, which was translated before it. In the function that both are in or are
 * called from, the block of the one lies on every way to the other's; and in the functions that lead on to `first`, on every
 * way to their returns. */
static bool
follows(const struct spot *first, const struct spot *later)
{
	const unsigned shared = shared_calls(first, later);
	if (!always_after(block_at(first, shared), block_at(later, shared)))
		return false;
	for (unsigned k = shared + 1; k <= first->depth; k++) {
		LLVMBasicBlockRef block = block_at(first, k);
		for (LLVMBasicBlockRef end = LLVMGetFirstBasicBlock(LLVMGetBasicBlockParent(block)); end != NULL; end = LLVMGetNextBasicBlock(end))
			if (LLVMGetInstructionOpcode(LLVMGetBasicBlockTerminator(end)) == LLVMRet && !always_after(block, end))
				return false;
	}
	return true;
}

/* A texture, a sampler or a pointer into memory of the function's own, at a place known now (RenderBox's layers keep their
 * texture so): held by the translator for the loads of that place */
static void
hold_at(struct translator *t, nir_variable *variable, uint64_t at, struct value *value)
{
	unsigned k = 0;
	while (k < t->held_count && (t->held[k].variable != variable || t->held[k].at != at))
		k++;
	if (k == MOST_HELD) {
		fail(t, "more than %u textures, samplers or pointers kept in memory", (unsigned)MOST_HELD);
		return;
	}
	const bool known = k < t->held_count, other = known && t->held[k].value != value;
	if (other && t->held[k].taken) {
		/* a load before this took what was there then. If this is in a loop, the load may come after it the next time. */
		for (unsigned d = 0; d <= t->depth; d++) {
			const struct spot now = here(t);
			if (comes_again(block_at(&now, d))) {
				/* (the words of the place say what is there, if that has a number) */
				t->ahead->retry |= !t->ahead->by_words;
				t->ahead->by_words = true;
				fail(t, "a texture, a sampler or a pointer that is changed in a loop after it was used");
				return;
			}
		}
	}
	t->held[k] = (struct held){ .variable = variable, .at = at, .value = value, .stored = here(t), .taken = known && t->held[k].taken };
	t->held_count = MAX2(t->held_count, k + 1);
}

/* Whether number_of() has one for it */
static bool
has_number(const struct value *value)
{
	return value->kind == TEXTURE || (value->kind == SAMPLER && value->buffer != NO_SAMPLER)
		|| (value->kind == POINTER && value->variable == NULL && value->listed == 0);
}

/* A place chosen while running was written: what is held for this memory may be there no longer. Its words say what is. */
static void
by_words(struct translator *t, nir_variable *variable)
{
	for (unsigned k = 0; k < t->held_count && !t->failed; k++) {
		if (t->held[k].value == NULL || t->held[k].variable != variable)
			continue;
		if (!has_number(t->held[k].value))
			fail(t, "a store at a place chosen while running, into memory that has a pointer to memory of the function's own");
		else
			hold_at(t, variable, t->held[k].at, NULL);
	}
}

/* What is held at a place, for a load. NULL: nothing, or it is not known whether it is that (`unsure`): the store of it does not come
 * before the load on every way there. Then what else can be there may have left no trace here, as a store at a place chosen while running,
 * and its number, if it has one, is to be read from the words. */
static struct value *
held_at(struct translator *t, nir_variable *variable, uint64_t at, bool *unsure)
{
	const struct spot now = here(t);
	for (unsigned k = 0; k < t->held_count; k++) {
		struct held *held = &t->held[k];
		if (held->variable != variable || held->at != at || held->value == NULL)
			continue;
		bool loops = false;             /* whether this load comes again, and another value may be there then */
		for (unsigned d = 0; d <= t->depth && !loops; d++)
			loops = comes_again(block_at(&now, d));
		if ((loops && t->ahead->by_words && has_number(held->value)) || !follows(&held->stored, &now)) {
			*unsure = true;
			return NULL;
		}
		held->taken |= loops && (held->stored.block != now.block || shared_calls(&held->stored, &now) != now.depth || held->stored.depth != now.depth);
		return held->value;
	}
	return NULL;
}

/* Whether anything is held in a variable; NULL: no variable */
bool
holds(const struct translator *t, const nir_variable *variable)
{
	for (unsigned k = 0; k < t->held_count; k++)
		if (variable != NULL && t->held[k].variable == variable && t->held[k].value != NULL)
			return true;
	return false;
}

/* What the call that is translated now gives a function for one of its parameters. NULL: it is the pipeline's function */
static LLVMValueRef
given_for(const struct translator *t, LLVMValueRef parameter)
{
	LLVMValueRef function = LLVMGetParamParent(parameter);
	for (unsigned d = t->depth; d > 0; d--)
		for (unsigned k = 0; LLVMGetCalledValue(t->calls[d - 1]) == function && k < LLVMCountParams(function); k++)
			if (LLVMGetParam(function, k) == parameter)
				return LLVMGetOperand(t->calls[d - 1], k);
	return NULL;
}

/* The least that a count can be, as far as it is told: of a sum that does not go round, its constant */
static uint64_t
at_least(LLVMValueRef v)
{
	if (LLVMIsAConstantInt(v))
		return LLVMConstIntGetZExtValue(v);
	if (LLVMIsAInstruction(v) == NULL)
		return 0;
	const LLVMOpcode op = LLVMGetInstructionOpcode(v);
	if (op == LLVMZExt)
		return at_least(LLVMGetOperand(v, 0));
	return op == LLVMAdd && LLVMGetNUW(v) && LLVMIsAConstantInt(LLVMGetOperand(v, 1)) ? LLVMConstIntGetZExtValue(LLVMGetOperand(v, 1)) : 0;
}

static struct reach
reach_of(struct translator *t, LLVMValueRef pointer)
{
	const struct reach all = { 0, INT32_MAX, 1 };
	uint64_t known = 0;
	/* (what the caller made is not among the values while a call is translated) */
	const struct hash_entry *entry = _mesa_hash_table_search(t->values, pointer);
	const struct value *made = entry != NULL ? entry->data : NULL;
	if (made != NULL && made->kind == POINTER && known_number(made->def, &known))
		return (struct reach){ (int64_t)known, (int64_t)known, 0 };
	if (LLVMIsAAllocaInst(pointer) != NULL) {
		/* (one memory with others: onememory.c) */
		const struct hash_entry *place = t->own_places != NULL ? _mesa_hash_table_search(t->own_places, pointer) : NULL;
		const int64_t at = place != NULL && known_number(((const struct value *)place->data)->def, &known) ? (int64_t)known : 0;
		return (struct reach){ at, at, 0 };
	}
	if (LLVMIsABitCastInst(pointer) != NULL || LLVMIsAFreezeInst(pointer) != NULL)
		return reach_of(t, LLVMGetOperand(pointer, 0));
	if (LLVMIsAArgument(pointer) != NULL) {
		LLVMValueRef given = given_for(t, pointer);
		return given != NULL ? reach_of(t, given) : all;
	}
	if (LLVMIsAGetElementPtrInst(pointer) == NULL)
		return all;
	struct reach r = reach_of(t, LLVMGetOperand(pointer, 0));
	LLVMTypeRef type = LLVMGetGEPSourceElementType(pointer);
	for (int k = 1; k < LLVMGetNumOperands(pointer); k++) {
		LLVMValueRef index = LLVMGetOperand(pointer, k);
		uint64_t parts = 0;             /* not known */
		if (k > 1 && LLVMGetTypeKind(type) == LLVMStructTypeKind) {
			const unsigned field = LLVMConstIntGetZExtValue(index);
			r.from += (int64_t)offset_in(type, field);
			r.to += (int64_t)offset_in(type, field);
			type = LLVMStructGetTypeAtIndex(type, field);
			continue;
		}
		if (k > 1) {
			parts = LLVMGetTypeKind(type) == LLVMArrayTypeKind ? LLVMGetArrayLength2(type) : LLVMGetVectorSize(type);
			if (at_least(index) >= parts)   /* past its end, into what comes after */
				parts = 0;
			type = LLVMGetElementType(type);
		}
		const int64_t size = (int64_t)size_of(type, NULL);
		if (LLVMIsAConstantInt(index)) {
			r.from += LLVMConstIntGetSExtValue(index) * size;
			r.to += LLVMConstIntGetSExtValue(index) * size;
			continue;
		}
		for (int64_t rest = size; rest != 0; ) {        /* the greatest step that both are made of */
			const int64_t other = r.step % rest;
			r.step = rest;
			rest = other;
		}
		if (parts == 0) {
			/* a step of any length, back too */
			r.from = ((r.from % r.step) + r.step) % r.step;
			r.to = INT32_MAX;
		} else {
			r.to += (int64_t)(parts - 1) * size;
		}
	}
	return r;
}

/* Whether `bytes` bytes at such a place may be some of the `size` at `at` */
static bool
reaches(struct reach r, int64_t bytes, int64_t at, int64_t size)
{
	if (at + size <= r.from || at >= r.to + bytes)
		return false;
	if (r.step == 0)
		return true;
	const int64_t past = (((at - r.from) % r.step) + r.step) % r.step;
	return past < bytes || r.step - past < size;
}

/* Whether they may be some of a pointer, a texture or a sampler in memory made as `type`, which starts at `start` */
static bool
over_pointers(LLVMTypeRef type, int64_t start, struct reach r, int64_t bytes)
{
	const LLVMTypeKind kind = LLVMGetTypeKind(type);
	if (!reaches(r, bytes, start, (int64_t)size_of(type, NULL)) || !may_have_pointers(type))
		return false;
	if ((kind != LLVMArrayTypeKind && kind != LLVMStructTypeKind) || is_union(type))
		return true;
	const unsigned count = kind == LLVMArrayTypeKind ? LLVMGetArrayLength2(type) : LLVMCountStructElementTypes(type);
	bool over = false;
	for (unsigned k = 0; k < count && !over; k++) {
		LLVMTypeRef part = kind == LLVMArrayTypeKind ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, k);
		over = over_pointers(part, start + (int64_t)(kind == LLVMArrayTypeKind ? k * size_of(part, NULL) : offset_in(type, k)), r, bytes);
	}
	return over;
}

/* The same of a load or a store of a type */
static bool
at_pointers(struct translator *t, const struct value *place, LLVMValueRef pointer, LLVMTypeRef type)
{
	return place->pointers && (place->made == NULL || over_pointers(place->made, 0, reach_of(t, pointer), (int64_t)size_of(type, NULL)));
}

/* The same of a copy of a count of bytes, or, `counted` false, of nobody knows how many */
static bool
copies_pointers(const struct value *place, bool counted, uint64_t bytes)
{
	uint64_t at = 0;
	if (!place->pointers || place->made == NULL || !counted || !known_number(place->def, &at))
		return place->pointers;
	return over_pointers(place->made, 0, (struct reach){ (int64_t)at, (int64_t)at, 0 }, (int64_t)bytes);
}

/* A store at `pointer`: what was held there is there no longer. What this store itself holds comes after it. */
static void
stored_over(struct translator *t, LLVMValueRef pointer, LLVMTypeRef type)
{
	const nir_variable *variable = get(t, pointer)->variable;
	if (t->failed || !holds(t, variable))
		return;
	const struct reach r = reach_of(t, pointer);
	for (unsigned k = 0; k < t->held_count && !t->failed; k++)
		if (t->held[k].variable == variable && t->held[k].value != NULL && reaches(r, (int64_t)size_of(type, NULL), (int64_t)t->held[k].at, 8)) {
			if (!has_number(t->held[k].value) && r.step != 0)
				fail(t, "a store at a place chosen while running, into memory that has a pointer to memory of the function's own");
			else
				hold_at(t, t->held[k].variable, t->held[k].at, NULL);
		}
}

static void
touch(struct translator *t, enum touched how, const struct value *place, struct reach reach, uint64_t bytes, LLVMTypeRef type)
{
	const struct touch new = { how, place->variable, reach, (int64_t)bytes, type };
	for (unsigned k = t->touch_count; k > 0 && k + 8 > t->touch_count; k--)         /* (often one of the last again) */
		if (memcmp(&t->touches[k - 1], &new, sizeof(new)) == 0)
			return;
	if (t->touch_count == t->touch_room) {
		t->touch_room = MAX2(2 * t->touch_room, 32);
		t->touches = reralloc(t->b.shader, t->touches, struct touch, t->touch_room);
	}
	memset(&t->touches[t->touch_count], 0, sizeof(new));
	t->touches[t->touch_count++] = new;
}

/* The places of a copy of a count of bytes, or, `counted` false, of nobody knows how many */
static struct reach
reach_of_copy(const struct value *place, bool counted, uint64_t *bytes)
{
	uint64_t at = 0;
	const bool known = known_number(place->def, &at);
	*bytes = counted ? *bytes : INT32_MAX;
	return known ? (struct reach){ (int64_t)at, (int64_t)at, 0 } : (struct reach){ 0, INT32_MAX, 1 };
}

/* Whether words that came out of a buffer are in memory whose type says nothing of pointers */
static bool
has_filled(const struct translator *t, const struct value *from)
{
	for (unsigned k = 0; k < t->touch_count && !from->pointers; k++)
		if (t->touches[k].how == FILLED && t->touches[k].variable == from->variable)
			return true;
	return false;
}

/* Whether one is of a pointer where the other is of numbers */
static bool
meet(const struct touch *pointers, const struct touch *numbers)
{
	if (pointers->variable != numbers->variable)
		return false;
	if (pointers->reach.step == 0)
		return pointers->type != NULL ? over_pointers(pointers->type, pointers->reach.from, numbers->reach, numbers->bytes)
			: reaches(numbers->reach, numbers->bytes, pointers->reach.from, pointers->bytes);
	return numbers->reach.step != 0 || reaches(pointers->reach, pointers->bytes, numbers->reach.from, numbers->bytes);
}

/* Whether what a load got from where a texture may be is used for more than to be passed on: put into memory of the function's own, made a
 * pointer, compared. Its number there is the function's own, and means nothing to anybody else. */
static bool
gets_out(LLVMValueRef v, struct set *seen)
{
	if (_mesa_set_search(seen, v) != NULL)
		return false;
	_mesa_set_add(seen, v);
	for (LLVMUseRef use = LLVMGetFirstUse(v); use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef by = LLVMGetUser(use);
		if (LLVMIsAInstruction(by) == NULL)
			return true;
		LLVMValueRef function = NULL;
		switch (LLVMGetInstructionOpcode(by)) {
		case LLVMIntToPtr: case LLVMICmp:
			break;
		case LLVMStore:
			if (LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(by, 1))) != 0)
				return true;
			break;
		case LLVMAddrSpaceCast: case LLVMBitCast: case LLVMFreeze: case LLVMTrunc: case LLVMZExt: case LLVMShl: case LLVMLShr: case LLVMOr: case LLVMInsertElement:
		case LLVMExtractElement: case LLVMShuffleVector: case LLVMInsertValue: case LLVMExtractValue: case LLVMSelect: case LLVMPHI:
			if (gets_out(by, seen))
				return true;
			break;
		case LLVMCall:
			/* into a function that is translated in its place */
			function = LLVMGetCalledValue(by);
			if (LLVMIsAFunction(function) == NULL || LLVMIsDeclaration(function))
				return true;
			for (unsigned k = 0; k < LLVMCountParams(function); k++)
				if (LLVMGetOperand(by, k) == v && gets_out(LLVMGetParam(function, k), seen))
					return true;
			break;
		case LLVMRet:
			/* and out of one, to those that call it */
			function = LLVMGetBasicBlockParent(LLVMGetInstructionParent(by));
			for (LLVMUseRef call = LLVMGetFirstUse(function); call != NULL; call = LLVMGetNextUse(call))
				if (LLVMIsACallInst(LLVMGetUser(call)) == NULL || gets_out(LLVMGetUser(call), seen))
					return true;
			break;
		default:
			return true;
		}
	}
	return false;
}

/* A load of numbers from where something may be held that is none */
static bool
loads_held(struct translator *t, LLVMValueRef pointer, LLVMTypeRef type)
{
	const nir_variable *variable = get(t, pointer)->variable;
	if (!holds(t, variable))
		return false;
	const struct reach r = reach_of(t, pointer);
	for (unsigned k = 0; k < t->held_count; k++)
		if (t->held[k].variable == variable && t->held[k].value != NULL && !has_number(t->held[k].value)
		    && reaches(r, (int64_t)size_of(type, NULL), (int64_t)t->held[k].at, 8))
			return true;
	return false;
}

/* Numbers were put where something was held: it is no longer */
static void
forget(struct translator *t, nir_variable *variable, uint64_t at, uint64_t bytes)
{
	for (unsigned k = 0; k < t->held_count && !t->failed; k++)
		if (t->held[k].value != NULL && t->held[k].variable == variable && at < t->held[k].at + 8 && t->held[k].at < at + bytes)
			hold_at(t, variable, t->held[k].at, NULL);
}

/* A copy into memory of the function's own, or a filling of it, for what is held there and where it comes from (or NULL) */
static void
hold_copy(struct translator *t, const struct value *to, const struct value *from, uint64_t bytes)
{
	const nir_variable *source_memory = from != NULL ? from->variable : NULL;
	uint64_t start = 0, source = 0;
	if (!holds(t, to->variable) && !holds(t, source_memory))
		return;
	const bool there = to->variable != NULL && known_number(to->def, &start), here = source_memory == NULL || known_number(from->def, &source);
	if (!there || !here) {
		/* their numbers go the way of the other words */
		for (unsigned k = 0; k < t->held_count; k++) {
			const struct held *held = &t->held[k];
			if (held->value != NULL && source_memory != NULL && held->variable == source_memory && !has_number(held->value)
			    && (!here || (held->at + 8 > source && held->at < source + bytes))) {
				fail(t, "a copy of a pointer to memory of the function's own into a buffer, or from or to a place that is chosen while running");
				return;
			}
		}
		if (there)
			forget(t, to->variable, start, bytes);
		else if (to->variable != NULL)
			by_words(t, to->variable);
		return;
	}
	struct held *copied = ralloc_array(t->b.shader, struct held, MAX2(t->held_count, 1));
	unsigned count = 0;
	for (unsigned k = 0; k < t->held_count && from != NULL && from->variable != NULL; k++) {
		if (t->held[k].value != NULL && t->held[k].variable == from->variable && t->held[k].at >= source && t->held[k].at + 8 <= source + bytes) {
			bool unsure = false;
			copied[count] = t->held[k];
			copied[count].value = held_at(t, from->variable, t->held[k].at, &unsure);
			if (unsure && !has_number(t->held[k].value)) {
				fail(t, "a copy of a pointer to memory of the function's own that two branches stored");
				return;
			}
			if (!unsure)            /* else its number goes the way of the other words */
				copied[count++].at = t->held[k].at - source + start;
		}
	}
	for (unsigned k = 0; k < t->held_count && !t->failed; k++) {
		bool again = t->held[k].variable != to->variable || t->held[k].at + 8 <= start || t->held[k].at >= start + bytes || t->held[k].value == NULL;
		for (unsigned c = 0; c < count && !again; c++)
			again = copied[c].at == t->held[k].at;
		if (!again)
			hold_at(t, to->variable, t->held[k].at, NULL);
	}
	for (unsigned c = 0; c < count && !t->failed; c++)
		hold_at(t, to->variable, copied[c].at, copied[c].value);
}

/* A pointer as a number, to compare it or to count with it: what stands for it in memory (number_of()), and of memory that only this function
 * has the bytes from its start */
static nir_def *
place_of(struct translator *t, const struct value *pointer)
{
	return pointer->variable != NULL ? pointer->def : number_of(t, pointer);
}

static void
compare_pointers(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	struct value *x = get(t, LLVMGetOperand(i, 0)), *y = get(t, LLVMGetOperand(i, 1));
	const LLVMIntPredicate predicate = LLVMGetICmpPredicate(i);
	const bool equal = predicate == LLVMIntEQ || predicate == LLVMIntNE;
	if (t->failed)
		return;
	nir_def *same = NULL;
	if (x->kind == PLAIN && y->kind == PLAIN) {
		finish(t, i, compare(t, i, x->def, y->def)); /* two logs */
		return;
	}
	if (equal && (x->null || y->null)) {
		struct value *other = x->null ? y : x;
		/* a buffer that the program has not set is at 0, if a function asks for that: see air_function.optional */
		if (other->kind == POINTER && other->variable == NULL && other->space != SHARED_SPACE && other->address == NULL && other->listed == 0 && !other->null)
			t->out->optional |= 1u << other->buffer;
		nir_def *number = other->null ? NULL : other->variable != NULL && other->nullable ? other->def : number_of(t, other);
		/* (what the function has itself is somewhere, unless it is null: onememory.c) */
		same = number != NULL ? nir_ieq_imm(b, number, 0) : nir_imm_bool(b, other->null);
	} else if (x->kind == POINTER && y->kind == POINTER && one_place(x, y)) {
		finish(t, i, compare(t, i, x->def, y->def));
		return;
	} else {
		nir_def *first = number_of(t, x), *second = number_of(t, y);
		if (first != NULL && second != NULL) {
			finish(t, i, compare(t, i, first, second));
			return;
		}
		if (!equal || x->kind != POINTER || y->kind != POINTER || x->listed != 0 || y->listed != 0) {
			fail(t, "a comparison of pointers into two places");
			return;
		}
		same = nir_imm_false(b);        /* at least one is a variable of the function's own, and the other is not into it */
	}
	finish(t, i, predicate == LLVMIntNE ? nir_inot(b, same) : same);
}

/* Whether a pointer as a number is only stored, or made a pointer again */
static bool
only_passed(LLVMValueRef number)
{
	for (LLVMUseRef use = LLVMGetFirstUse(number); use != NULL; use = LLVMGetNextUse(use)) {
		const LLVMOpcode by = LLVMGetInstructionOpcode(LLVMGetUser(use));
		if (by != LLVMIntToPtr && by != LLVMStore)
			return false;
	}
	return true;
}

/* What 64 bits, an integer or a pointer, can be: of a texture or a sampler (its number in this function), out of memory of the function's own
 * that has such numbers, out of a buffer that says nothing of what they are. 0: something else, a number or an address. */
enum { OF_A_RESOURCE = 1, OF_OWN_MEMORY = 2, OF_A_BUFFER = 4 };
static unsigned
origin_within(struct translator *t, LLVMValueRef v, int *left)
{
	const unsigned unknown = OF_OWN_MEMORY | OF_A_BUFFER;
	const struct hash_entry *entry = _mesa_hash_table_search(t->values, v);
	const struct value *value = entry != NULL ? entry->data : NULL;
	if (value != NULL && (value->kind == TEXTURE || value->kind == SAMPLER))
		return OF_A_RESOURCE;
	if (LLVMIsAConstant(v))
		return 0;
	if (--*left < 0)
		return unknown;
	if (LLVMIsAArgument(v)) {
		/* of a function that is translated in the place of a call: what the call gives it */
		LLVMValueRef given = given_for(t, v);
		return given != NULL ? origin_within(t, given, left) : t->depth == 0 ? 0 : unknown;
	}
	if (!LLVMIsAInstruction(v))
		return unknown;
	const LLVMOpcode op = LLVMGetInstructionOpcode(v);
	if (op == LLVMLoad) {
		entry = _mesa_hash_table_search(t->values, LLVMGetOperand(v, 0));
		const struct value *from = entry != NULL ? entry->data : NULL;
		if (from == NULL || from->kind != POINTER)
			return unknown;
		if (from->variable != NULL)
			return from->pointers ? OF_OWN_MEMORY : has_filled(t, from) ? OF_A_BUFFER : 0;
		if (from->listed != 0)
			return OF_A_RESOURCE;
		if (is_among_known(from))
			return OF_A_RESOURCE;
		const struct leaf *leaf = from->loose ? NULL : leaf_at(from);
		return leaf == NULL ? OF_A_BUFFER : leaf->value.kind != POINTER ? OF_A_RESOURCE : 0;
	}
	if (op == LLVMGetElementPtr)
		return 0;
	if (op == LLVMCall)
		return LLVMIsAFunction(LLVMGetCalledValue(v)) && starts_with(name_of(LLVMGetCalledValue(v)), "air.") ? 0 : unknown;
	unsigned origin = 0;
	for (int k = op == LLVMSelect ? 1 : 0; k < LLVMGetNumOperands(v); k++)
		origin |= origin_within(t, op == LLVMPHI ? LLVMGetIncomingValue(v, (unsigned)k) : LLVMGetOperand(v, (unsigned)k), left);
	return origin;
}

static unsigned
origin_of(struct translator *t, LLVMValueRef v)
{
	int left = 64;
	return origin_within(t, v, &left);
}

/* A pointer, a texture or a sampler as an integer of 64 bits */
static nir_def *
as_integer(struct translator *t, const struct value *value)
{
	nir_def *low = value->kind == PLAIN ? NULL : number_of(t, value);
	if (low == NULL) {
		fail(t, "a pointer to memory of the function's own as an integer");
		return nir_undef(&t->b, 1, 64);
	}
	return nir_pack_64_2x32_split(&t->b, low, nir_imm_int(&t->b, 0));
}

/* A load of a pointer, or of a structure or an array part by part, `more` bytes behind a pointer */
/* What a part `in` bytes into something is a multiple of */
static unsigned
aligned_in(unsigned aligned, uint64_t in)
{
	return aligned == 0 || in == 0 ? aligned : (unsigned)MIN2(aligned, in & -in);
}

struct value *
load_parts(struct translator *t, LLVMTypeRef type, const struct value *from, uint64_t more)
{
	nir_builder *b = &t->b;
	const LLVMTypeKind kind = LLVMGetTypeKind(type);
	struct value place = *from;
	if (more != 0)
		place.def = nir_iadd_imm(b, from->def, more);
	place.fixed += more;
	place.choice = more != 0 ? choice_further(t, from, NULL, more, &place) : from->choice;
	if (kind == LLVMPointerTypeKind)
		return load_pointer(t, type, &place);
	if (kind == LLVMIntegerTypeKind && LLVMGetIntTypeWidth(type) == 64 && (from->listed != 0 || from->layout != NULL || from->raw)) {
		/* a texture or a sampler in an argument buffer, copied as an integer */
		const struct leaf *leaf = place.loose ? NULL : leaf_at(&place);
		const bool known = is_among_known(&place);
		t->raws |= from->loose && !known;
		if (from->listed != 0 || known || (leaf != NULL && leaf->value.kind != POINTER)) {
			const struct value *one = load_pointer(t, LLVMPointerTypeInContext(LLVMGetModuleContext(t->module), 1), &place);
			return one != NULL ? plain(t, as_integer(t, one)) : NULL;
		}
		t->raws |= from->raw;
	}
	if (kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind) {
		uint64_t at = 0;
		const bool known = place.variable != NULL && known_number(place.def, &at);
		for (unsigned k = 0; k < t->held_count && place.variable != NULL; k++) {
			const struct held *held = &t->held[k];
			if (held->value != NULL && held->variable == place.variable && !has_number(held->value)
			    && (!known || (at < held->at + 8 && held->at < at + size_of(type, NULL)))) {
				fail(t, "a load of numbers from where a pointer to memory of the function's own may be");
				return NULL;
			}
		}
		return plain(t, load(t, &place, type));
	}
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = AGGREGATE;
	value->count = kind == LLVMArrayTypeKind ? LLVMGetArrayLength2(type) : LLVMCountStructElementTypes(type);
	if (size_of(type, NULL) == 0 || value->count > 256) {
		fail(t, "a load of a structure with a part of a type that is not written");
		return NULL;
	}
	value->fields = rzalloc_array(b->shader, struct value *, value->count);
	for (unsigned k = 0; k < value->count && !t->failed; k++) {
		LLVMTypeRef part = kind == LLVMArrayTypeKind ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, k);
		const uint64_t in = kind == LLVMArrayTypeKind ? k * size_of(part, NULL) : offset_in(type, k);
		const unsigned aligned = t->aligned;
		t->aligned = aligned_in(aligned, in);
		value->fields[k] = load_parts(t, part, from, more + in);
		t->aligned = aligned;
	}
	return t->failed ? NULL : value;
}

/* A store of a texture, a sampler or a pointer, or of a structure part by part, into memory of the function's own */
void
store_parts(struct translator *t, LLVMTypeRef type, const struct value *to, uint64_t more, struct value *stored)
{
	nir_builder *b = &t->b;
	uint64_t at = 0;
	struct value place = *to;
	if (stored == NULL || t->failed) {
		fail(t, "a store of a structure with a part that is not written");
		return;
	}
	if (more != 0)
		place.def = nir_iadd_imm(b, to->def, more);
	const bool known = known_number(place.def, &at);
	if (stored->kind == AGGREGATE) {
		const LLVMTypeKind kind = LLVMGetTypeKind(type);
		if ((kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind) || size_of(type, NULL) == 0) {
			fail(t, "a store of a structure with a part of a type that is not written");
			return;
		}
		for (unsigned k = 0; k < stored->count && !t->failed; k++) {
			LLVMTypeRef part = kind == LLVMArrayTypeKind ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, k);
			const uint64_t in = kind == LLVMArrayTypeKind ? k * size_of(part, NULL) : offset_in(type, k);
			const unsigned aligned = t->aligned;
			t->aligned = aligned_in(aligned, in);
			store_parts(t, part, to, more + in, stored->fields[k]);
			t->aligned = aligned;
		}
		return;
	}
	if (stored->kind == PLAIN) {
		if (known)
			forget(t, to->variable, at, size_of(type, NULL));
		if (!fits(stored->def, type))
			fail(t, "a store of a part of a structure that does not fit its type");
		else
			memory_store(t, &place, stored->def, type);
		return;
	}
	/* held for the loads of the place; and what stands for it into the words there, for those of a place chosen while running (what
	 * nobody reads is left out at the end, see air_translate) */
	const uint32_t buffers = t->out->buffers;
	nir_def *number = number_of(t, stored);
	t->placed |= t->out->buffers & ~buffers;        /* read only if a load takes it from there */
	t->out->buffers = buffers;
	/* (at a place chosen while running, whoever calls this has seen to what was held) */
	for (unsigned k = 0; k < t->held_count && known && !t->failed; k++)     /* what this goes over in part */
		if (t->held[k].value != NULL && t->held[k].variable == to->variable && t->held[k].at != at && at < t->held[k].at + 8 && t->held[k].at < at + 8)
			hold_at(t, to->variable, t->held[k].at, NULL);
	if (known)
		hold_at(t, to->variable, at, stored);
	if (number != NULL && t->aligned != 0 && t->aligned < 4 && !(known && at % 4 == 0)) {
		fail(t, "a pointer across two words of the function's own memory");
	} else if (number != NULL) {
		nir_store_deref(b, memory_deref(t, to->variable, place.def), number, 1);
		nir_store_deref(b, memory_deref(t, to->variable, nir_iadd_imm(b, place.def, 4)), nir_imm_int(b, 0), 1);
	} else if (!known) {
		fail(t, "a pointer to memory of the function's own, stored at a place chosen while running");
	}
}

/* A store of a structure or an array, part by part, into a buffer or memory of the threadgroup */
static void
buffer_store_parts(struct translator *t, LLVMTypeRef type, const struct value *to, uint64_t more, struct value *stored)
{
	struct value place = *to;
	if (stored == NULL || t->failed) {
		fail(t, "a store of a structure with a part that is not written");
		return;
	}
	if (stored->kind == AGGREGATE) {
		const LLVMTypeKind kind = LLVMGetTypeKind(type);
		if ((kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind) || size_of(type, NULL) == 0) {
			fail(t, "a store of a structure with a part of a type that is not written");
			return;
		}
		for (unsigned k = 0; k < stored->count && !t->failed; k++) {
			LLVMTypeRef part = kind == LLVMArrayTypeKind ? LLVMGetElementType(type) : LLVMStructGetTypeAtIndex(type, k);
			const uint64_t in = kind == LLVMArrayTypeKind ? k * size_of(part, NULL) : offset_in(type, k);
			const unsigned aligned = t->aligned;
			t->aligned = aligned_in(aligned, in);
			buffer_store_parts(t, part, to, more + in, stored->fields[k]);
			t->aligned = aligned;
		}
		return;
	}
	const bool address = stored->kind == POINTER && (stored->null || address_of(t, stored) != NULL);
	if (!address && (stored->kind != PLAIN || !fits(stored->def, type))) {
		fail(t, "a store of a part of a structure into a buffer that is not written");
		return;
	}
	if (more != 0)
		place.def = nir_iadd_imm(&t->b, to->def, more);
	place.fixed += more;
	buffer_store(t, &place, address ? as_integer(t, stored) : stored->def, address ? LLVMInt64TypeInContext(LLVMGetModuleContext(t->module)) : type);
}

/* ptrtoint and inttoptr. What has no number, a pointer to memory of the function's own, stays what it is if it is only stored or made a
 * pointer again; else it is counted with by its bytes. */
static void
pointer_and_number(struct translator *t, LLVMValueRef i, bool to_number)
{
	nir_builder *b = &t->b;
	struct value *value = get(t, LLVMGetOperand(i, 0));
	LLVMTypeRef type = LLVMTypeOf(i);
	if (t->failed)
		return;
	if (to_number && value->kind == POINTER && value->variable != NULL && only_passed(i)) {
		set(t, i, value);
		return;
	}
	if (to_number && (value->kind == TEXTURE || value->kind == SAMPLER)) {
		/* its number here is the function's own */
		struct set *seen = _mesa_pointer_set_create(NULL);
		if (gets_out(i, seen))
			fail(t, "a texture or a sampler that is stored into a buffer");
		_mesa_set_destroy(seen, NULL);
	}
	if (to_number) {
		nir_def *number = value->kind == POINTER && value->variable != NULL ? nir_u2u64(b, nir_iadd_imm(b, value->def, value->start)) : as_integer(t, value);
		if (value->kind == POINTER && value->nullable)
			number = nir_bcsel(b, nir_ieq_imm(b, value->def, 0), nir_imm_int64(b, 0), number);
		if (!t->failed)
			finish(t, i, resize(t, number, bits_of(type), false));
		return;
	}
	if (value->kind != PLAIN) {
		set(t, i, value);
		return;
	}
	/* what as_integer() made, or an address that the program worked out itself */
	const unsigned space = LLVMGetPointerAddressSpace(type);
	if (value->def->num_components != 1 || value->def->bit_size == 1 || space < 1 || space > 3) {
		fail(t, "a number as a pointer into memory that is not a buffer's");
		return;
	}
	struct value *pointer = rzalloc(b->shader, struct value);
	pointer->kind = POINTER;
	pointer->space = space == 1 ? DEVICE_SPACE : space == 2 ? CONSTANT_SPACE : SHARED_SPACE;
	pointer->def = resize(t, value->def, 32, false);
	if (space == 3) {
		pointer->def = nir_iadd_imm(b, pointer->def, -(int64_t)SHARED_START);
	} else {
		pointer->address = pointer->def;
		pointer->def = nir_imm_int(b, 0);
		t->made_pointers = true;
	}
	pointer->raw = (origin_of(t, LLVMGetOperand(i, 0)) & OF_A_BUFFER) != 0;
	t->finds |= pointer->raw;
	set(t, i, pointer);
}

static void
instruction(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	const LLVMOpcode op = LLVMGetInstructionOpcode(i);
	LLVMTypeRef type = LLVMTypeOf(i);
	nir_def *x = NULL, *y = NULL;

	if (of_64_bits(type) && only_printed(i, 0))
		return;
	const bool floats = (op >= LLVMFAdd && op <= LLVMFRem && LLVMCanValueUseFastMathFlags(i)) || op == LLVMFNeg || op == LLVMFCmp;
	b->fp_math_ctrl = floats ? to_keep(i) : nir_fp_fast_math;
	/* Fast arithmetic says that no number is endless, and Mesa then takes the constant itself for one that is not positive: a number that is
	 * not negative would never be less than INFINITY. Programs compare with it all the time (the nearest so far), and Apple's GPUs do it right. */
	if (op == LLVMFCmp)
		b->fp_math_ctrl |= nir_fp_preserve_inf;
	t->aligned = op == LLVMLoad || op == LLVMStore ? LLVMGetAlignment(i) : 0;
	if (t->width != 32 && (is_matrix(type) || (op == LLVMStore && is_matrix(LLVMTypeOf(LLVMGetOperand(i, 0)))))) {
		fail(t, "a vector of 64 numbers, as the matrices of a SIMD group are");
		return;
	}
	if (wide_instruction(t, i))
		return;
	switch (op) {
	case LLVMFreeze: {
		/* a value that is one value, if it was none: every value is one here */
		struct value *same = get(t, LLVMGetOperand(i, 0));
		if (!t->failed)
			set(t, i, same);
		return;
	}
	case LLVMBitCast: case LLVMAddrSpaceCast: {
		/* a pointer as a pointer to something else, or to anywhere (space 8: macOS 27's Metal Performance Shaders keep lists of their
		 * buffers so): the same place, which says itself where it is */
		struct hash_entry *entry = _mesa_hash_table_search(t->values, LLVMGetOperand(i, 0));
		if (entry != NULL && ((struct value *)entry->data)->kind != PLAIN && ((struct value *)entry->data)->kind != AGGREGATE) {
			set(t, i, entry->data);
			return;
		}
		if (LLVMGetTypeKind(type) == LLVMPointerTypeKind) {
			struct value *same = get(t, LLVMGetOperand(i, 0));
			if (!t->failed)
				set(t, i, same);
			return;
		}
		break;
	}
	case LLVMICmp:
		if (LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(i, 0))) == LLVMPointerTypeKind) {
			compare_pointers(t, i);
			return;
		}
		break;
	case LLVMPtrToInt: case LLVMIntToPtr:
		pointer_and_number(t, i, op == LLVMPtrToInt);
		return;
	default:
		break;
	}
	switch (op) {
	case LLVMAdd: case LLVMSub: case LLVMMul: case LLVMShl: case LLVMLShr: case LLVMAShr:
	case LLVMSDiv: case LLVMUDiv: case LLVMSRem: case LLVMURem:
		if (bits_of(type) != 32 && bits_of(type) != 64) {
			fail(t, "arithmetic on integers that are not of 8, 16, 32 or 64 bits");
			return;
		}
		FALLTHROUGH;
	case LLVMFAdd: case LLVMFSub: case LLVMFMul: case LLVMFDiv: case LLVMFRem: case LLVMAnd: case LLVMOr: case LLVMXor: case LLVMICmp: case LLVMFCmp: {
		nir_def *a[2];
		if (!numbers(t, i, 2, true, a))
			return;
		x = a[0];
		y = a[1];
		if (op == LLVMShl || op == LLVMLShr || op == LLVMAShr)
			y = resize(t, y, 32, false);    /* how far is a number of 32 bits in NIR */
		break;
	}
	case LLVMFNeg: case LLVMFPExt: case LLVMFPTrunc: case LLVMSIToFP: case LLVMUIToFP: case LLVMFPToSI: case LLVMFPToUI: case LLVMZExt:
	case LLVMSExt: case LLVMTrunc: case LLVMBitCast:
		if (!numbers(t, i, 1, true, &x))
			return;
		break;
	default:
		break;
	}
	if (t->failed)
		return;

	switch (op) {
	case LLVMFAdd: worked_out(t, i, (nir_fadd(b, x, y))); return;
	case LLVMFSub:
		if (negative_of(i) != NULL) /* what is written so for macOS 13 is translated as what is written for the later ones, and leaves_rest() finds it */
			finish(t, i, nir_fneg(b, y));
		else
			worked_out(t, i, (nir_fsub(b, x, y)));
		return;
	case LLVMFMul: worked_out(t, i, (nir_fmul(b, x, y))); return;
	case LLVMFDiv: worked_out(t, i, (nir_fdiv(b, x, y))); return;
	case LLVMFNeg: finish(t, i, (nir_fneg(b, x))); return;
	case LLVMFRem: worked_out(t, i, (nir_fsub(b, x, nir_fmul(b, y, nir_ftrunc(b, nir_fdiv(b, x, y)))))); return;
	/* as C has them: the quotient cut towards zero, the remainder of the dividend's sign; by zero what the GPU gives */
	case LLVMSDiv: finish(t, i, (nir_idiv(b, with_sign(t, x, type), with_sign(t, y, type)))); return;
	case LLVMUDiv: finish(t, i, (nir_udiv(b, x, y))); return;
	case LLVMSRem: finish(t, i, (nir_irem(b, with_sign(t, x, type), with_sign(t, y, type)))); return;
	case LLVMURem: finish(t, i, (nir_umod(b, x, y))); return;
	case LLVMAdd: finish(t, i, (nir_iadd(b, x, y))); return;
	case LLVMSub: finish(t, i, (nir_isub(b, x, y))); return;
	case LLVMMul: finish(t, i, (nir_imul(b, x, y))); return;
	case LLVMAnd: finish(t, i, (nir_iand(b, x, y))); return;
	case LLVMOr: finish(t, i, (nir_ior(b, x, y))); return;
	case LLVMXor: finish(t, i, (nir_ixor(b, x, y))); return;
	case LLVMShl: finish(t, i, (nir_ishl(b, x, y))); return;
	case LLVMLShr: finish(t, i, (nir_ushr(b, x, y))); return;
	case LLVMAShr: finish(t, i, (nir_ishr(b, with_sign(t, x, type), y))); return;
	case LLVMICmp: case LLVMFCmp: finish(t, i, (compare(t, i, x, y))); return;
	case LLVMFPExt: finish(t, i, is_bfloat(type) ? round_bfloat(t, x) : x); return;
	case LLVMFPTrunc: finish(t, i, shortened(t, i, x)); return;
	case LLVMSIToFP: case LLVMUIToFP: {
		const bool sign = op == LLVMSIToFP;
		LLVMTypeRef from = LLVMTypeOf(LLVMGetOperand(i, 0));
		nir_def *whole = x->bit_size == 1 ? nir_b2f32(b, x) : to_float(b, sign ? with_sign(t, x, from) : x, sign);
		whole = x->bit_size == 1 && sign ? nir_fneg(b, whole) : whole;
		finish(t, i, is_short_float(type) && x->bit_size != 1 && narrow_of(from) != 8 ? as_short(t, whole, type) : whole);
		return;
	}
	case LLVMFPToSI: finish(t, i, to_whole(b, x, bits_of(type), true)); return;
	case LLVMFPToUI: finish(t, i, to_whole(b, x, bits_of(type), false)); return;
	case LLVMZExt: finish(t, i, resize(t, x->bit_size == 1 ? nir_b2i32(b, x) : x, bits_of(type), false)); return;
	case LLVMSExt:
		x = x->bit_size == 1 ? nir_ineg(b, nir_b2i32(b, x)) : with_sign(t, x, LLVMTypeOf(LLVMGetOperand(i, 0)));
		finish(t, i, resize(t, x, bits_of(type), true));
		return;
	case LLVMTrunc:
		if (bits_of(type) == 1) {
			finish(t, i, (x->bit_size == 1 ? x : nir_ine_imm(b, nir_iand_imm(b, resize(t, x, 32, false), 1), 0)));
			return;
		}
		finish(t, i, resize(t, x, bits_of(type), false));
		return;
	case LLVMBitCast: {
		/* the same bits read as another type: right here only between floats and integers of 32 bits, since a float of
		 * 16 bits is kept as one of 32 */
		LLVMTypeRef from = LLVMTypeOf(LLVMGetOperand(i, 0));
		if (parts_of(type) == parts_of(from) && is_short_float(from) && narrow_of(type) == 16) {
			/* the 16 bits of a short float, which is a float of 32 bits here */
			finish(t, i, short_float_bits(t, x, from));
			return;
		}
		if (parts_of(type) == parts_of(from) && narrow_of(from) == 16 && is_short_float(type)) {
			finish(t, i, short_float_of(t, x, type));
			return;
		}
		/* lanes of 8, 16 or 32 bits into lanes of another width, the bits as they are: through words of 32 bits. Halves
		 * are packed as halves, integers of 8 and 16 bits by their bits. */
		const unsigned from_lane = is_short_float(from) ? 16 : narrow_of(from) != 0 ? narrow_of(from) : bits_of(from);
		const unsigned to_lane = is_short_float(type) ? 16 : narrow_of(type) != 0 ? narrow_of(type) : bits_of(type);
		const unsigned total = parts_of(from) * from_lane;
		if ((from_lane != to_lane || from_lane == 16) && from_lane % 8 == 0 && to_lane % 8 == 0 && total == parts_of(type) * to_lane && total <= 512) {
			nir_def *words[16] = { NULL };
			for (unsigned k = 0; k < parts_of(from); k++) {
				nir_def *v = nir_channel(b, x, k);
				if (from_lane == 64) {
					words[2 * k] = nir_unpack_64_2x32_split_x(b, v);
					words[2 * k + 1] = nir_unpack_64_2x32_split_y(b, v);
					continue;
				}
				nir_def *bits = is_short_float(from) ? short_float_bits(t, v, from) : cut(t, v, from_lane);
				const unsigned at = k * from_lane;
				bits = nir_ishl_imm(b, bits, at % 32);
				words[at / 32] = words[at / 32] == NULL ? bits : nir_ior(b, words[at / 32], bits);
			}
			nir_def *parts[16];
			for (unsigned k = 0; k < parts_of(type); k++) {
				const unsigned at = k * to_lane;
				if (to_lane == 64) {
					parts[k] = nir_pack_64_2x32_split(b, words[2 * k], words[2 * k + 1]);
					continue;
				}
				nir_def *bits = to_lane == 32 ? words[at / 32] : nir_ubitfield_extract_imm(b, words[at / 32], at % 32, to_lane);
				parts[k] = is_short_float(type) ? short_float_of(t, bits, type) : bits;
			}
			finish(t, i, vector_of(t, parts, parts_of(type)));
			return;
		}
		if (bits_of(type) != x->bit_size || components_of(type) != x->num_components || bits_of(type) != 32
		    || is_short_float(type) || is_short_float(from) || narrow_of(type) != 0 || narrow_of(from) != 0) {
			fail(t, "a cast between vectors of different shapes, or of numbers that are not of 32 bits");
			return;
		}
		finish(t, i, (x));
		return;
	}
	case LLVMSelect: {
		struct value *yes = get(t, LLVMGetOperand(i, 1)), *no = get(t, LLVMGetOperand(i, 2));
		if (yes->kind != PLAIN || no->kind != PLAIN) {
			nir_def *truth = number(t, LLVMGetOperand(i, 0));
			struct value *chosen = t->failed || truth->num_components != 1 ? NULL
				: nir_def_instr(truth)->type == nir_instr_type_load_const
					? (nir_instr_as_load_const(nir_def_instr(truth))->value[0].b ? yes : no) : choose(t, truth, yes, no);
			if (chosen == NULL) {
				fail(t, "a choice between structures or pointers that are not alike");
				return;
			}
			set(t, i, chosen);
			return;
		}
		if (LLVMGetTypeKind(type) == LLVMPointerTypeKind) { /* logs, which are numbers here */
			nir_def *truth = number(t, LLVMGetOperand(i, 0));
			if (!t->failed)
				set(t, i, plain(t, nir_bcsel(b, truth, yes->def, no->def)));
			return;
		}
		nir_def *a[3];
		if (!numbers(t, i, 3, false, a) || a[0]->bit_size != 1 || !fits(a[1], type) || !fits(a[2], type)
		    || (a[0]->num_components != 1 && a[0]->num_components != a[1]->num_components)) {
			fail(t, "a choice whose parts do not fit");
			return;
		}
		/* one truth for a whole vector: NIR wants one for each part */
		if (a[0]->num_components != a[1]->num_components)
			a[0] = nir_replicate(b, a[0], a[1]->num_components);
		finish(t, i, (nir_bcsel(b, a[0], a[1], a[2])));
		return;
	}
	case LLVMGetElementPtr: {
		struct value *base = get(t, LLVMGetOperand(i, 0));
		if (base->kind != POINTER) {
			fail(t, "a pointer that is not into a buffer");
			return;
		}
		struct value *value = rzalloc(b->shader, struct value);
		*value = *base;
		value->def = nir_iadd(b, base->def, offset_of(t, i));
		if (base->layout != NULL && !t->failed)
			step_in(t, i, value);
		value->choice = t->failed ? NULL : choice_further(t, base, i, 0, value);
		set(t, i, value);
		return;
	}
	case LLVMLoad: {
		struct value *from = get(t, LLVMGetOperand(i, 0));
		const LLVMTypeKind kind = LLVMGetTypeKind(type);
		if (from->kind == OUTSIDE) {
			if (kind == LLVMPointerTypeKind)
				set(t, i, from->fields[0]);
			else
				fail(t, "a pointer that is bound outside of the functions, loaded as something else");
			return;
		}
		const bool own = !t->failed && from->kind == POINTER && from->variable != NULL, wide = kind == LLVMIntegerTypeKind && bits_of(type) == 64;
		t->access = LLVMGetVolatile(i) ? ACCESS_VOLATILE | ACCESS_COHERENT : 0;
		if (own)        /* (what stands for a buffer's pointer there, see store_parts()) */
			t->loads_numbers |= kind == LLVMPointerTypeKind || bits_of(type) == 64 || from->pointers || holds(t, from->variable);
		uint64_t at = 0;
		if (own && wide && known_number(from->def, &at) && loads_held(t, LLVMGetOperand(i, 0), type)) {
			/* a pointer that has no number may be loaded as one (ptrtoint). Of all others the words are right, always. */
			bool unsure = false;
			struct value *held = held_at(t, from->variable, at, &unsure);
			if (held != NULL) {
				set(t, i, held);
				return;
			}
		}
		if (own && has_pointers(type)) {
			if (!from->pointers)
				touch(t, LOADED, from, reach_of(t, LLVMGetOperand(i, 0)), size_of(type, NULL), type);
		} else if (own && (from->pointers ? !t->leaves && at_pointers(t, from, LLVMGetOperand(i, 0), type) : bits_of(type) != 0)) {
			struct set *seen = _mesa_pointer_set_create(NULL);
			const bool out = gets_out(i, seen);
			_mesa_set_destroy(seen, NULL);
			t->leaves |= out && from->pointers;
			if (out && !from->pointers)
				touch(t, GOT_OUT, from, reach_of(t, LLVMGetOperand(i, 0)), size_of(type, NULL), NULL);
		}
		if (own && kind != LLVMPointerTypeKind && kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind && loads_held(t, LLVMGetOperand(i, 0), type)) {
			fail(t, "a load of numbers from where a pointer to memory of the function's own may be");
			return;
		}
		if (!t->failed && from->kind == POINTER && (kind == LLVMPointerTypeKind || kind == LLVMStructTypeKind || kind == LLVMArrayTypeKind || wide)) {
			struct value *value = load_parts(t, type, from, 0);
			if (value != NULL && !t->failed)
				set(t, i, value);
			else
				fail(t, "a load of a texture, a sampler or a pointer that is not written");
			return;
		}
		if (!t->failed && from->kind == LOCAL)
			finish(t, i, nir_load_var(b, from->variable));
		else if (!t->failed)
			finish(t, i, (load(t, from, type)));
		return;
	}
	case LLVMShuffleVector: {
		nir_def *a[2];
		if (is_pair(i) && only_taken_apart(i))
			return;
		if (!is_pair(i) && (is_pair(LLVMGetOperand(i, 0)) || is_pair(LLVMGetOperand(i, 1))) && lanes(parts_of(type)) != 0) {
			const unsigned each = LLVMGetVectorSize(LLVMTypeOf(LLVMGetOperand(i, 0)));
			nir_def *parts[NIR_MAX_VEC_COMPONENTS];
			for (unsigned k = 0; k < parts_of(type); k++) {
				const int from = LLVMGetMaskValue(i, k);
				parts[k] = from == LLVMGetUndefMaskElem() ? nir_undef(b, 1, bits_of(type)) : part_of(t, LLVMGetOperand(i, (unsigned)from / each), (unsigned)from % each);
			}
			if (!t->failed)
				finish(t, i, vector_of(t, parts, parts_of(type)));
			return;
		}
		if (!numbers(t, i, 2, true, a))
			return;
		/* (what such a matrix is said to have beyond a thread's two numbers is nobody's) */
		const unsigned n = parts_of(type), each = LLVMGetVectorSize(LLVMTypeOf(LLVMGetOperand(i, 0))), held = parts_of(LLVMTypeOf(LLVMGetOperand(i, 0)));
		nir_def *parts[NIR_MAX_VEC_COMPONENTS];
		if (lanes(n) == 0) {
			fail(t, "a vector of %u parts", n);
			return;
		}
		for (unsigned k = 0; k < n; k++) {
			const int from_ = LLVMGetMaskValue(i, k);
			if (from_ == LLVMGetUndefMaskElem())
				parts[k] = nir_undef(b, 1, a[0]->bit_size);
			else if ((unsigned)from_ < 2 * each && (unsigned)from_ % each < held)
				parts[k] = nir_channel(b, a[(unsigned)from_ / each], (unsigned)from_ % each);
			else {
				fail(t, "a vector made of parts that are not there");
				return;
			}
		}
		finish(t, i, vector_of(t, parts, n));
		return;
	}
	case LLVMExtractElement: {
		nir_def *vector;
		LLVMValueRef index = LLVMGetOperand(i, 1);
		if (is_pair(LLVMGetOperand(i, 0))) {
			LLVMValueRef pair = LLVMGetOperand(i, 0);
			const unsigned n = LLVMGetVectorSize(LLVMTypeOf(pair));
			nir_def *parts[MOST_PARTS], *which = number(t, index);
			if (t->failed || which->num_components != 1 || (LLVMIsAConstantInt(index) && LLVMConstIntGetZExtValue(index) >= n)) {
				fail(t, "a part of a vector that it has not");
				return;
			}
			if (LLVMIsAConstantInt(index)) {
				nir_def *part = part_of(t, pair, (unsigned)LLVMConstIntGetZExtValue(index));
				finish(t, i, part);
				return;
			}
			for (unsigned k = 0; k < n; k++)
				parts[k] = part_of(t, pair, k);
			/* (one past the end is anything) */
			which = which->bit_size == 1 ? nir_b2i32(b, which) : resize(t, which, 32, false);
			if (!t->failed)
				finish(t, i, nir_select_from_ssa_def_array(b, parts, n, which));
			return;
		}
		if (!numbers(t, i, 1, true, &vector))
			return;
		if (!LLVMIsAConstantInt(index)) {
			/* chosen while running; one past the end is anything */
			nir_def *which = number(t, index);
			which = which->bit_size == 1 ? nir_b2i32(b, which) : resize(t, which, 32, false);
			if (t->failed || which->num_components != 1) {
				fail(t, "a part of a vector chosen by something that is not an integer");
				return;
			}
			finish(t, i, (nir_vector_extract(b, vector, which)));
			return;
		}
		if (LLVMConstIntGetZExtValue(index) >= vector->num_components) {
			fail(t, "a part of a vector that it has not");
			return;
		}
		finish(t, i, (nir_channel(b, vector, LLVMConstIntGetZExtValue(index))));
		return;
	}
	case LLVMInsertElement: {
		nir_def *a[2];
		LLVMValueRef index = LLVMGetOperand(i, 2);
		if (!numbers(t, i, 2, false, a))
			return;
		if (!LLVMIsAConstantInt(index) && a[1]->bit_size == a[0]->bit_size && a[1]->num_components == 1) {
			nir_def *which = number(t, index);
			which = which->bit_size == 1 ? nir_b2i32(b, which) : resize(t, which, 32, false);
			if (t->failed || which->num_components != 1) {
				fail(t, "a part of a vector put in at something that is not an integer");
				return;
			}
			finish(t, i, (nir_vector_insert(b, a[0], a[1], which)));
			return;
		}
		if (!LLVMIsAConstantInt(index) || LLVMConstIntGetZExtValue(index) >= a[0]->num_components || a[1]->bit_size != a[0]->bit_size) {
			fail(t, "a part of a vector put in where it has none");
			return;
		}
		finish(t, i, (nir_vector_insert_imm(b, a[0], a[1], LLVMConstIntGetZExtValue(index))));
		return;
	}
	case LLVMInsertValue: {
		/* a copy of the structure along the way to the part, each level anew, the rest shared */
		struct value *whole = get(t, LLVMGetOperand(i, 0)), *part = get(t, LLVMGetOperand(i, 1));
		const unsigned depth = LLVMGetNumIndices(i);
		const unsigned *indices = LLVMGetIndices(i);
		struct value *top = NULL, **slot = &top, *at = whole;
		for (unsigned d = 0; d < depth; d++) {
			if (at == NULL || at->kind != AGGREGATE || indices[d] >= at->count) {
				fail(t, "a part put into something that is not a structure");
				return;
			}
			struct value *copy = rzalloc(b->shader, struct value);
			*copy = *at;
			copy->fields = rzalloc_array(b->shader, struct value *, at->count);
			memcpy(copy->fields, at->fields, at->count * sizeof(struct value *));
			*slot = copy;
			slot = &copy->fields[indices[d]];
			at = at->fields[indices[d]];
		}
		*slot = part;
		set(t, i, top);
		return;
	}
	case LLVMExtractValue: {
		struct value *at = get(t, LLVMGetOperand(i, 0));
		const unsigned depth = LLVMGetNumIndices(i);
		const unsigned *indices = LLVMGetIndices(i);
		for (unsigned d = 0; d < depth && at != NULL; d++) {
			if (at->kind != AGGREGATE || indices[d] >= at->count) {
				fail(t, "a part taken from something that is not a structure");
				return;
			}
			at = at->fields[indices[d]];
		}
		if (at == NULL) {
			fail(t, "a part of a structure that is not written, as the second of what a texture gives");
			return;
		}
		set(t, i, at);
		return;
	}
	case LLVMCall:
		call(t, i);
		return;
	case LLVMPHI: {
		/* what the block that led here left for it, see hand_on() */
		struct hash_entry *entry = _mesa_hash_table_search(t->phis, i);
		if (entry == NULL) {
			fail(t, "a phi that is not at the head of its block");
			return;
		}
		struct phi *phi = entry->data;
		if (phi->log) {
			set(t, i, plain(t, nir_load_var(b, phi->variable)));
		} else if (phi->holder != NULL) {
			set(t, i, held(t, phi->holder));
		} else if (phi->pointer) {
			if (phi->base == NULL) {
				fail(t, "a pointer after a branch that no way in has given yet");
				return;
			}
			struct value *value = rzalloc(b->shader, struct value);
			if (phi->base->null && phi->base->variable == NULL && LLVMGetPointerAddressSpace(type) == 0)
				phi->base = null_of_own(t, phi->number);
			*value = *phi->base;
			value->def = nir_load_var(b, phi->variable);
			phi->taken = true;
			/* where in an argument buffer it is, is not known */
			value->layout = phi->raw ? NULL : value->layout;
			value->moved = value->spread = value->layout != NULL;
			value->index = NULL;
			value->raw = phi->raw;
			value->choice = NULL;
			if (value->kind != POINTER) {
				value->among = phi->ways == LLVMCountIncoming(i) ? phi->among : phi->among | all_of(t, value);
				set(t, i, value);
				return;
			}
			if (phi->address != NULL && value->variable == NULL) {
				value->address = nir_load_var(b, phi->address);
				if (value->null && LLVMGetPointerAddressSpace(type) == 1 && t->kernel != NULL)
					value->space = DEVICE_SPACE;    /* what comes on another way, in a loop */
				value->null = false;
			}
			/* (in a loop's head what comes back from its end is not known yet) */
			if (phi->ways == LLVMCountIncoming(i) && !phi->elsewhere)
				value->choice = choice_for(phi->choice, value);
			set(t, i, value);
		} else if (wide_words(type) != 0) {
			set(t, i, wide_value(t, nir_load_var(b, phi->variable)));
		} else {
			finish(t, i, nir_load_var(b, phi->variable));
		}
		return;
	}
	case LLVMAlloca: {
		/* a variable of the function's own: one number or vector, if it is only loaded and stored as such; else memory of
		 * the function's own, read and written by the bytes that pointers count */
		const struct glsl_type *as = whole_uses(i, LLVMGetAllocatedType(i), 0) ? variable_type(LLVMGetAllocatedType(i)) : NULL;
		if (as == NULL) {
			/* an array or a structure: memory of the function's own, an array of words read and written by the bytes that
			 * pointers into it count, as a buffer is */
			const uint64_t size = size_of(LLVMGetAllocatedType(i), NULL);
			struct value *value = size == 0 || size > AIR_OWN_BYTES ? NULL : own_memory(t, i, (uint32_t)size);
			if (value == NULL) {
				fail(t, "a variable of the function's own of a type that is not written, or of more than 32 KiB");
				return;
			}
			if (t->own_places == NULL)
				t->own_places = _mesa_pointer_hash_table_create(b->shader);
			_mesa_hash_table_insert(t->own_places, i, value);
			set(t, i, value);
			return;
		}
		struct value *value = rzalloc(b->shader, struct value);
		value->kind = LOCAL;
		value->variable = nir_local_variable_create(b->impl, as, "local");
		set(t, i, value);
		return;
	}
	case LLVMStore: {
		struct value *to = get(t, LLVMGetOperand(i, 1));
		struct value *stored = get(t, LLVMGetOperand(i, 0));
		/* through a pointer to nothing, as OpenGL's kernels have it behind an "if" for what a program has not turned on */
		if (!t->failed && to->kind == POINTER && to->null && to->variable == NULL && to->address == NULL)
			return;
		t->access = LLVMGetVolatile(i) ? ACCESS_VOLATILE | ACCESS_COHERENT : 0;
		uint64_t at = 0;
		LLVMTypeRef type = LLVMTypeOf(LLVMGetOperand(i, 0));
		const bool own = !t->failed && to->kind == POINTER && to->variable != NULL;
		if (own && has_pointers(type)) {
			if (!to->pointers)
				touch(t, STORED, to, reach_of(t, LLVMGetOperand(i, 1)), size_of(type, NULL), type);
		} else if (own && (stored->kind == PLAIN || stored->kind == AGGREGATE)) {
			const unsigned origin = origin_of(t, LLVMGetOperand(i, 0));
			const bool there = at_pointers(t, to, LLVMGetOperand(i, 1), type);
			if ((origin & OF_A_BUFFER) != 0) {
				t->raws |= there;
				if (!to->pointers)
					touch(t, FILLED, to, reach_of(t, LLVMGetOperand(i, 1)), size_of(type, NULL), NULL);
				/* they may be an address that was found: then what is loaded here as a pointer leads anywhere */
				t->finds |= there || bits_of(type) == 64;
			}
		}
		if (own && stored->kind != PLAIN) {
			if (!known_number(to->def, &at))
				stored_over(t, LLVMGetOperand(i, 1), type);
			store_parts(t, type, to, 0, stored);
			return;
		}
		const bool address = !t->failed && to->kind == POINTER && stored->kind == POINTER && (stored->null || address_of(t, stored) != NULL);
		if (!own && !t->failed && to->kind == POINTER && (bits_of(type) == 64 || stored->kind != PLAIN)) {
			/* into a buffer: a texture has another number there */
			const unsigned origin = origin_of(t, LLVMGetOperand(i, 0));
			if ((origin & OF_A_RESOURCE) != 0)
				fail(t, "a texture or a sampler that is stored into a buffer");
			t->leaves |= (origin & OF_OWN_MEMORY) != 0;
		}
		if (!own && !t->failed && to->kind == POINTER && to->space != CONSTANT_SPACE && stored->kind == AGGREGATE) {
			write_begins(t);
			buffer_store_parts(t, type, to, 0, stored);
			write_ends(t);
			return;
		}
		/* into a buffer, a pointer as the GPU's address, as Metal has it there */
		nir_def *value = address ? as_integer(t, stored) : number(t, LLVMGetOperand(i, 0));
		if (t->failed)
			return;
		if (own && fits(value, type)) {
			memory_store(t, to, value, type);
			stored_over(t, LLVMGetOperand(i, 1), type);
			return;
		}
		if (to->kind == POINTER && to->space != CONSTANT_SPACE && (address || fits(value, type))) {
			write_begins(t);
			buffer_store(t, to, value, address ? LLVMInt64TypeInContext(LLVMGetModuleContext(t->module)) : type);
			write_ends(t);
			return;
		}
		if (to->kind != LOCAL || !fits(value, LLVMTypeOf(LLVMGetOperand(i, 0))) || value->bit_size != glsl_get_bit_size(to->variable->type)
		    || value->num_components != glsl_get_vector_elements(to->variable->type)) {
			fail(t, "a store into a buffer, or of something that the variable is not");
			return;
		}
		nir_store_var(b, to->variable, value, nir_component_mask(value->num_components));
		return;
	}
	default:
		fail(t, "an instruction of LLVM's kind %d", (int)op);
		return;
	}
}

static void translate_knowing(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
			      const struct air_kernel *kernel, const struct air_linked *linked, const uint32_t *image_formats, unsigned thrown,
			      const uint8_t *packed, const struct air_patch *patch, struct air_function *out, struct ahead *ahead);

static void
translate(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
	  const struct air_kernel *kernel, const struct air_linked *linked, const uint32_t *image_formats, unsigned thrown, const uint8_t *packed,
	  const struct air_patch *patch, struct air_function *out)
{
	struct ahead ahead = { 0 };
	translate_knowing(bitcode, bytes, options, vertex, kernel, linked, image_formats, thrown, packed, patch, out, &ahead);
	while (ahead.retry) {
		ahead.retry = false;
		translate_knowing(bitcode, bytes, options, vertex, kernel, linked, image_formats, thrown, packed, patch, out, &ahead);
	}
}

void
air_to_nir(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
	   struct air_function *out)
{
	translate(bitcode, bytes, options, vertex, NULL, NULL, NULL, 0, NULL, NULL, out);
}

void
air_to_nir_linked(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
		  const struct air_linked *linked, const uint32_t *image_formats, unsigned thrown, const uint8_t *packed,
		  const struct air_patch *patch, struct air_function *out)
{
	translate(bitcode, bytes, options, vertex, NULL, linked, image_formats, thrown, packed, patch, out);
}

void
air_kernel_to_nir(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_kernel *kernel,
		  struct air_function *out)
{
	translate(bitcode, bytes, options, NULL, kernel, kernel->linked, kernel->image_formats, 0, NULL, NULL, out);
}

static bool
is_wide(const nir_instr *instr, const void *data)
{
	if (instr->type != nir_instr_type_alu)
		return false;
	const nir_alu_instr *alu = nir_instr_as_alu(instr);
	for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++)
		if (nir_src_bit_size(alu->src[k].src) == 64)
			return true;
	return alu->def.bit_size == 64;
}

static bool
note_wide(nir_def *def, void *any)
{
	*(bool *)any |= def->bit_size == 64;
	return true;
}

static bool
any_wide(nir_shader *s)
{
	bool any = false;
	nir_foreach_function_impl(impl, s)
		nir_foreach_block(block, impl)
			nir_foreach_instr(instr, block)
				nir_foreach_def(instr, note_wide, &any);
	return any;
}

/* A value of 64 bits that is nothing yet, as Metal's compiler begins a vector or a structure with: nought, of which the rules make words */
static bool
define_wide(nir_builder *b, nir_instr *instr, void *data)
{
	if (instr->type != nir_instr_type_undef || nir_instr_as_undef(instr)->def.bit_size != 64)
		return false;
	nir_def *nothing = &nir_instr_as_undef(instr)->def;
	b->cursor = nir_before_instr(instr);
	nir_def_replace(nothing, nir_imm_zero(b, nothing->num_components, 64));
	return true;
}

static bool
is_wide_undef(nir_undef_instr *undef)
{
	return undef->def.bit_size == 64;
}

/* How often something of 64 bits is divided */
static uint64_t
divides_wide(nir_shader *s)
{
	uint64_t count = 0;
	nir_foreach_function_impl(impl, s) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type != nir_instr_type_alu || nir_instr_as_alu(instr)->def.bit_size != 64)
					continue;
				switch (nir_instr_as_alu(instr)->op) {
				case nir_op_udiv: case nir_op_idiv: case nir_op_umod: case nir_op_imod: case nir_op_irem: count++; break;
				default: break;
				}
			}
		}
	}
	return count;
}

/* Integers of 64 bits as pairs of words, and nothing of 64 bits left. False: something is. */
static bool
lower_wide(struct translator *t, nir_shader *s)
{
	if (!any_wide(s))
		return true;
	if (divides_wide(s) * WIDE_DIVISION > MOST_VALUES) {
		fail(t, "more than %u values, with its divisions of 64 bits written out", MOST_VALUES);
		return true;
	}
	nir_shader_instructions_pass(s, define_wide, nir_metadata_control_flow, NULL);
	nir_lower_alu_to_scalar(s, is_wide, NULL);
	nir_lower_64bit_phis(s);
	nir_lower_alu_to_scalar(s, is_wide, NULL);      /* (what that made of a vector after a branch, too) */
	/* a division by 64 is a shift, while it is one number: of two words it is a loop over all bits. Only for that: so early these passes make a few instructions more of other functions */
	for (unsigned n = 0; n < 3 && divides_wide(s); n++) { /* (not until nothing changes: for one of our own functions that did not end) */
		nir_opt_copy_prop(s);
		nir_opt_constant_folding(s);
		nir_opt_algebraic(s);
	}
	nir_lower_int64(s);
	/* round and round until none of the five finds anything: `quiet` counts those in a row that did not */
	for (unsigned quiet = 0, at = 0; quiet < 5; at = (at + 1) % 5) {
		const bool progress = at == 0 ? nir_opt_copy_prop(s) : at == 1 ? nir_opt_algebraic(s) : at == 2 ? nir_opt_constant_folding(s)
			: at == 3 ? nir_lower_int64(s) /* what the rules made */ : nir_opt_dce(s);
		quiet = progress ? 0 : quiet + 1;
	}
	if (any_wide(s)) {
		/* the words of a number that some way through the function leaves without a value (a ballot in one branch only) */
		nir_lower_undef_to_zero(s, is_wide_undef);
		nir_opt_constant_folding(s);
		nir_opt_dce(s);
	}
	return !any_wide(s);
}

/* Whether a function of the module stores into device memory or does something atomic there */
static bool
writes_buffers(LLVMModuleRef module)
{
	for (LLVMValueRef f = LLVMGetFirstFunction(module); f != NULL; f = LLVMGetNextFunction(f)) {
		for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(f); block != NULL; block = LLVMGetNextBasicBlock(block)) {
			for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL; i = LLVMGetNextInstruction(i)) {
				const LLVMOpcode op = LLVMGetInstructionOpcode(i);
				if (op == LLVMStore && LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(i, 1))) == 1)
					return true;
				if (op != LLVMCall)
					continue;
				const char *name = name_of(LLVMGetCalledValue(i));
				/* (an atomic load too: it is of storage, not of what is read as constant memory is) */
				if (strncmp(name, "air.atomic.global.", 18) == 0 || strncmp(name, "air.store.", 10) == 0 || writes_commands(name))
					return true;
				if ((strncmp(name, "llvm.memcpy.", 12) == 0 || strncmp(name, "llvm.memmove.", 13) == 0 || strncmp(name, "llvm.memset.", 12) == 0)
				    && LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(i, 0))) == 1)
					return true;
			}
		}
	}
	return false;
}

/* The buffers from whose starts an address may be counted, a bit for each index; all of `any` if that is not to be seen, and none for an
 * address that was read from memory */
static uint32_t
starts_of(nir_def *def, uint32_t any, uint8_t *seen, unsigned depth)
{
	if (depth > 200)
		return any;
	if (seen[def->index] != 0)
		return 0;
	seen[def->index] = 1;
	nir_instr *made = nir_def_instr(def);
	uint32_t from = 0;
	if (made->type == nir_instr_type_intrinsic) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(made);
		if (i->intrinsic == nir_intrinsic_load_ssbo_address)
			from = nir_src_is_const(i->src[0]) && nir_src_as_uint(i->src[0]) < 32 ? 1u << nir_src_as_uint(i->src[0]) : any;
		else if (i->intrinsic == nir_intrinsic_load_deref)
			from = any;
	} else if (made->type == nir_instr_type_phi) {
		nir_foreach_phi_src(way, nir_instr_as_phi(made))
			from |= starts_of(way->src.ssa, any, seen, depth + 1);
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++)
			from |= starts_of(alu->src[k].src.ssa, any, seen, depth + 1);
	}
	return from;
}

/* The buffers that the shader writes, a bit for each index. `finds`: it also has addresses out of memory; whether it writes by one of these
 * goes_elsewhere() says, and here only its own buffers count. */
static uint32_t
written_buffers(nir_shader *s, uint32_t any, bool finds)
{
	uint32_t written = 0;
	nir_function_impl *entry = nir_shader_get_entrypoint(s);
	nir_index_ssa_defs(entry);
	uint8_t *seen = finds ? malloc(entry->ssa_alloc + 1) : NULL;
	nir_foreach_function_impl(impl, s) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type != nir_instr_type_intrinsic)
					continue;
				nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				if (i->intrinsic == nir_intrinsic_store_global || i->intrinsic == nir_intrinsic_global_atomic || i->intrinsic == nir_intrinsic_global_atomic_swap) {
					if (seen != NULL && impl == entry) {
						memset(seen, 0, entry->ssa_alloc + 1);
						written |= starts_of(i->src[i->intrinsic == nir_intrinsic_store_global ? 1 : 0].ssa, any, seen, 0);
					} else {
						written |= any;
					}
				}
				else if (i->intrinsic == nir_intrinsic_ssbo_atomic || i->intrinsic == nir_intrinsic_ssbo_atomic_swap)
					written |= 1u << nir_src_as_uint(i->src[0]);
				else if (i->intrinsic == nir_intrinsic_store_ssbo)
					written |= 1u << nir_src_as_uint(i->src[1]);
			}
		}
	}
	free(seen);
	return written;
}

/* What an address is counted from */
enum counted { FROM_NOTHING = 1, FROM_OWN, FROM_ELSEWHERE };

/* `known`: for each value, what was found out; `kept`: an address that was found in memory may have been put into memory of the function's
 * own, from where it comes like those of its buffers */
static enum counted
counted_from(nir_def *def, uint8_t *known, bool kept, unsigned depth)
{
	if (known[def->index] != 0)
		return known[def->index];
	known[def->index] = FROM_NOTHING;       /* a loop comes back to where it is asked: that adds nothing */
	nir_instr *made = nir_def_instr(def);
	enum counted from = FROM_ELSEWHERE;
	if (depth > 1000) {
		/* (nobody counts so long: no address) */
	} else if (made->type == nir_instr_type_load_const || made->type == nir_instr_type_undef) {
		from = FROM_NOTHING;
	} else if (made->type == nir_instr_type_intrinsic) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(made);
		const bool memory = i->intrinsic == nir_intrinsic_load_deref && nir_deref_mode_is(nir_src_as_deref(i->src[0]), nir_var_function_temp);
		/* (what the job itself has: the indices of a patch's control points and of vertices that are not shared, a mesh's memory) */
		from = i->intrinsic == nir_intrinsic_load_ssbo_address || air_is_own_address(i) || (memory && !kept) ? FROM_OWN : FROM_ELSEWHERE;
	} else if (made->type == nir_instr_type_phi) {
		/* one of several: each has to be the function's own */
		from = FROM_NOTHING;
		nir_foreach_phi_src(way, nir_instr_as_phi(made))
			from = MAX2(from, counted_from(way->src.ssa, known, kept, depth + 1));
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		const bool chosen = alu->op == nir_op_bcsel;
		from = FROM_NOTHING;
		bool own = false;
		for (unsigned k = chosen ? 1 : 0; k < nir_op_infos[alu->op].num_inputs; k++) {
			const enum counted one = counted_from(alu->src[k].src.ssa, known, kept, depth + 1);
			own |= one == FROM_OWN;
			from = MAX2(from, one);
		}
		if (own && !chosen)             /* so many bytes behind it, wherever the count is from */
			from = FROM_OWN;
	}
	known[def->index] = from;
	return from;
}

/* Whether the shader stores, or loads, by an address that is not counted from one of its own buffers: one that it found in memory. Nobody
 * knows then what it writes, or what it reads. */
static bool
goes_elsewhere(nir_shader *s, bool stores, bool kept)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_index_ssa_defs(impl);
	uint8_t *known = calloc(impl->ssa_alloc + 1, 1);
	bool elsewhere = known == NULL;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic || elsewhere)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			const bool store = i->intrinsic == nir_intrinsic_store_global || i->intrinsic == nir_intrinsic_global_atomic
				|| i->intrinsic == nir_intrinsic_global_atomic_swap;
			if (stores ? !store : i->intrinsic != nir_intrinsic_load_global)
				continue;
			memset(known, 0, impl->ssa_alloc + 1);
			elsewhere = counted_from(i->src[i->intrinsic == nir_intrinsic_store_global ? 1 : 0].ssa, known, kept, 0) != FROM_OWN;
		}
	}
	free(known);
	return elsewhere;
}

static bool
the_gpu_does(const nir_instr *instr, const void *data)
{
	return nir_intrinsic_atomic_op(nir_instr_as_intrinsic(instr)) != nir_atomic_op_fadd;
}

static void
translate_knowing(const void *bitcode, size_t bytes, const nir_shader_compiler_options *options, const struct air_link *vertex,
		  const struct air_kernel *kernel, const struct air_linked *linked, const uint32_t *image_formats, unsigned thrown, const uint8_t *packed,
		  const struct air_patch *patch, struct air_function *out, struct ahead *ahead)
{
	memset(out, 0, sizeof(*out));
	memset(out->units, 0xff, sizeof(out->units));
	for (unsigned k = 0; k < AIR_TEXTURES; k++)
		out->texture_places[k] = (struct air_place){ .buffer = 0xff, .index = (uint8_t)k };
	for (unsigned k = 0; k < AIR_GPU_ATTRIBUTES; k++)
		out->attribute_places[k] = (uint8_t)k;
	for (unsigned k = 0; k < AIR_SAMPLERS; k++)
		out->sampler_places[k] = (struct air_place){ .buffer = 0xff, .index = (uint8_t)k };
	/* glsl_array_type() and its kind keep types in a cache that has to be made once; never given back, as the compiler of a
	 * process stays */
	static once_flag types = ONCE_FLAG_INIT;
	call_once(&types, glsl_type_singleton_init_or_ref);
	struct translator t = { .out = out, .vertex = vertex, .kernel = kernel, .image_formats = image_formats, .thrown = thrown, .packed = packed, .ahead = ahead,
				.allowed = kernel != NULL ? kernel->allowed : thrown >> AIR_ALLOWED, .position = -1, .layer = -1, .viewport = -1, .tile_result = -1 };
	const bool of_tile = is_of_tile(&t);
	memset(t.offered, 0xff, sizeof(t.offered));
	t.held = calloc(MOST_HELD, sizeof(*t.held));
	if (t.held == NULL) {
		snprintf(out->error, sizeof(out->error), "no memory to translate it");
		return;
	}
	t.offered_samplers = ~0u;
	if (kernel != NULL) {
		/* the threadgroup buffers first, by index, each at a multiple of 16 bytes */
		uint32_t at = 0;
		for (unsigned k = 0; k < 31; k++) {
			t.threadgroup_at[k] = at;
			at += (kernel->threadgroup_lengths[k] + 15) / 16 * 16;
		}
		t.shared_end = at;
	}
	LLVMContextRef context = LLVMContextCreate();
	const bool unread = read_function(context, bitcode, bytes, &t.module);
	if (unread) {
		snprintf(out->error, sizeof(out->error), "not bitcode that this LLVM reads");
		LLVMContextDispose(context);
		free(t.held);
		return;
	}
	/* the linked functions' modules in the same context, so that their values and types are of one kind with the function's */
	t.stand_in = linked != NULL && linked->stand_in;
	if (linked != NULL && linked->count != 0) {
		t.linked = calloc(linked->count, sizeof(*t.linked));
		t.linked_names = calloc(linked->count, sizeof(*t.linked_names));
	}
	for (unsigned k = 0; t.linked != NULL && t.linked_names != NULL && k < linked->count; k++) {
		LLVMMemoryBufferRef other = LLVMCreateMemoryBufferWithMemoryRangeCopy(linked->bitcode[k], linked->bytes[k], "linked");
		if (LLVMParseBitcodeInContext2(context, other, &t.linked[t.linked_count]) == 0)
			t.linked_names[t.linked_count++] = linked->names != NULL && linked->names[k] != NULL ? linked->names[k] : "";
		LLVMDisposeMemoryBuffer(other);
	}

	/* !air.vertex = !{!{ptr @function, !{results}, !{arguments}}}, or !air.fragment */
	const bool meshes = (t.allowed & V3DC_MESHES) != 0, mesh = meshes && LLVMGetNamedMetadataNumOperands(t.module, "air.mesh") == 1;
	const bool object = meshes && kernel != NULL && LLVMGetNamedMetadataNumOperands(t.module, "air.object") == 1;
	const mesa_shader_stage stage = of_tile ? MESA_SHADER_FRAGMENT : kernel != NULL ? MESA_SHADER_COMPUTE
		: mesh || LLVMGetNamedMetadataNumOperands(t.module, "air.vertex") == 1 ? MESA_SHADER_VERTEX : MESA_SHADER_FRAGMENT;
	const char *entry = mesh ? "air.mesh" : object ? "air.object" : kernel != NULL ? "air.kernel" : stage == MESA_SHADER_VERTEX ? "air.vertex" : "air.fragment";
	out->stage = stage;
	LLVMValueRef node = NULL, parts[8], lists[2][256]; /* RealityKit's functions have more than 64 arguments */
	LLVMValueRef function = NULL;
	struct air_patch any;           /* if nobody says how the attributes are to be fetched: see air_to_nir_linked() */
	bool early = false; /* what it writes is written only where the depth and stencil tests let the pixel through */
	if (LLVMGetNamedMetadataNumOperands(t.module, entry) == 1) {
		LLVMGetNamedMetadataOperands(t.module, entry, &node);
		/* the function, its results, its arguments, and words like "early_fragment_tests" */
		const unsigned count = operands(node, parts, 8);
		if (count >= 3 && parts[0] != NULL && LLVMIsAFunction(parts[0]))
			function = parts[0];
		for (unsigned k = 3; k < count; k++) {
			const char *word = parts[k] != NULL ? string_of(parts[k]) : NULL;
			early |= word != NULL && strcmp(word, "early_fragment_tests") == 0;
			/* !{!"air.patch", !"quad", !"air.patch_control_point", i32 16}, of which the count may be missing */
			LLVMValueRef said[8];
			const unsigned words = stage == MESA_SHADER_VERTEX && parts[k] != NULL ? operands(parts[k], said, 8) : 0;
			if (words >= 2 && strcmp(string_of(said[0]), "air.patch") == 0) {
				t.patched = strcmp(string_of(said[1]), "triangle") == 0 ? AIR_PATCH_TRIANGLE : AIR_PATCH_QUAD;
				out->patch = (uint8_t)t.patched;
				t.points_said = after(said, words, "air.patch_control_point");
				out->patch_points = (uint8_t)CLAMP(t.points_said, 0, UINT8_MAX);
			}
		}
	}
	if (function == NULL) {
		snprintf(out->error, sizeof(out->error), kernel != NULL ? "a module without one kernel" : "a module without one function for vertices or for fragments");
		goto done;
	}
	snprintf(out->name, sizeof(out->name), "%s", name_of(function));
	t.b = nir_builder_init_simple_shader(stage, options, "%s", out->name);
	t.values = _mesa_pointer_hash_table_create(t.b.shader);
	if (stage == MESA_SHADER_FRAGMENT)
		t.b.shader->info.fs.early_fragment_tests = early;
	if (kernel != NULL && !of_tile) {
		for (unsigned k = 0; k < 3; k++)
			t.b.shader->info.workgroup_size[k] = MAX2(kernel->size[k], 1);
		t.b.shader->info.workgroup_size_variable = false;
	}

	if (mesh && kernel == NULL) {
		/* the vertex program that fetches what the mesh function has written */
		mesh_fetch(&t, lists[1], operands(parts[2], lists[1], 256));
		if (!t.failed && !share_places(&t))
			fail(&t, "more values handed on than the GPU has places for");
		if (t.failed)
			ralloc_free(t.b.shader);
		else
			out->nir = t.b.shader;
		goto done;
	}
	t.patch = patch;
	if (stage == MESA_SHADER_VERTEX && patch == NULL) {
		/* each attribute from the start of its element, so that none of them is at a place that is known */
		any = (struct air_patch){ .kind = t.patched };
		for (unsigned k = 0; k < ARRAY_SIZE(any.fetches); k++)
			any.fetches[k] = (struct air_fetch){ .format = AIR_ANY_FORMAT, .buffer = k, .stride = 16 };
		t.patch = &any;
	}

	const unsigned results = operands(parts[1], lists[0], 256), arguments = operands(parts[2], lists[1], 256);
	if (arguments == 0 && LLVMCountParams(function) != 0)
		fail(&t, "a function of more arguments than are read");
	LLVMTypeRef returned = LLVMGetReturnType(LLVMGlobalGetValueType(function));
	for (unsigned k = 0; k < results && !t.failed; k++) {
		if (LLVMGetTypeKind(returned) == LLVMStructTypeKind && k < LLVMCountStructElementTypes(returned))
			result(&t, lists[0][k], LLVMStructGetTypeAtIndex(returned, k));
		else if (results == 1)
			result(&t, lists[0][k], returned);
		else
			fail(&t, "more results described than returned");
	}
	if (t.patched != AIR_PATCH_NONE && !t.failed)
		hand_on_primitive(&t);
	if (kernel != NULL && kernel->bounded)
		t.grid = nir_load_uniform(&t.b, 3, 32, nir_imm_int(&t.b, 0), .base = 0, .range = 12, .dest_type = nir_type_uint32);
	if (stage == MESA_SHADER_VERTEX && (thrown & AIR_CORNERS) != 0 && !t.failed)
		find_corner(&t);
	if (stage == MESA_SHADER_VERTEX && t.patched == AIR_PATCH_NONE)
		share_out_attributes(&t, lists[1], arguments);
	t.writes_buffers = (kernel == NULL || of_tile) && writes_buffers(t.module);
	for (unsigned k = 0; k < t.linked_count && (kernel == NULL || of_tile); k++)
		t.writes_buffers |= writes_buffers(t.linked[k]);
	for (unsigned k = 0; k < arguments; k++)
		reserve(&t, lists[1][k]);
	if (stage == MESA_SHADER_VERTEX)
		place_beyond(&t, lists[1], arguments);
	LLVMValueRef outside[MOST_BOUND][2];
	const unsigned bindings = find_outside(&t, outside);
	for (unsigned k = 0; k < bindings; k++)
		reserve(&t, outside[k][1]);
	foresee(&t);
	t.lanes = kernel != NULL && names_lanes(&t, lists[1], arguments);
	const bool folds = kernel != NULL && (t.allowed & V3DC_FOLDS) != 0;
	t.told = t.width = LANES;
	if (kernel != NULL && !of_tile)
		widths_for(&t, function, lists[1], arguments);
	t.b.shader->info.min_subgroup_size = t.b.shader->info.max_subgroup_size = t.width;
	unsigned times = 1; /* the function's threads to one of the GPU's */
	const unsigned hardware = kernel != NULL ? fold_for(t.b.shader->info.workgroup_size, t.width, &times) : 0;
	const uint16_t *of = t.b.shader->info.workgroup_size;
	const bool spare = folds && hardware * times != (unsigned)of[0] * of[1] * of[2];
	t.folded = folds && times > 1;
	out->width = (uint8_t)t.told;
	if (kernel != NULL && kernel->only_width) {
		ralloc_free(t.b.shader);
		goto done;
	}
	out->simd_groups = t.lanes;
	if (t.lanes && t.grid != NULL)
		count_threads(&t, kernel->bounded);
	if (kernel != NULL && (mesh || object))
		mesh_begins(&t, mesh, lists[1], arguments);
	t.b.impl->structured = false;   /* (an attribute that may be past its buffer's end is loaded under a condition) */
	for (unsigned k = 0; k < arguments && !t.failed; k++)
		argument(&t, function, lists[1][k]);
	for (unsigned k = 0; k < bindings && !t.failed; k++)
		bound_outside(&t, outside[k][0], outside[k][1]);

	if (!t.failed) {
		nir_block *start = nir_cursor_current_block(t.b.cursor);
		if (kernel != NULL && (kernel->bounded || spare)) {
			/* a grid that is no multiple of the threadgroup: the threads beyond it go straight to the end */
			nir_def *outside = !kernel->bounded ? nir_imm_false(&t.b) : t.place != NULL ? nir_uge(&t.b, nir_load_local_invocation_index(&t.b), t.count)
				: beyond_grid(&t, kernel->bounded);
			if (spare) /* more threads than the threadgroup has, as the GPU's run 16 at a time */
				outside = nir_ior(&t.b, outside, nir_uge_imm(&t.b, nir_load_local_invocation_index(&t.b), of[0] * of[1] * of[2]));
			start = new_block(&t);
			if (names_function(&t, "air.wg.barrier")) {
				/* unless others of their group wait for them */
				t.inside = nir_inot(&t.b, outside);
				nir_goto(&t.b, start);
			} else {
				nir_goto_if(&t.b, t.b.impl->end_block, outside, start);
			}
		}
		body(&t, function, start);
		t.now = NULL;
		settle(&t);
	}
	joined(&t);
	t.now = NULL;
	if (!t.failed && !share_places(&t))
		fail(&t, "more values handed on than the GPU has places for");
	if (!t.failed && ((t.lanes && t.told != 32) || stage == MESA_SHADER_FRAGMENT))
		refuse_made_for_32(&t, function, lists[1], arguments);
	if (!t.failed) {
		/* blocks that jump into ifs and loops, and the local variables into values */
		nir_lower_goto_ifs(t.b.shader);
		/* (which writes for each block what it knows of all ways that lead there: a switch of n cases that go on into each other is n * n afterwards) */
		if (t.b.impl->ssa_alloc > MOST_VALUES)
			fail(&t, "more than %u values, with its jumps made ifs and loops", MOST_VALUES);
	}
	if (!t.failed) {
		/* a jump to the end from inside, as threads beyond a kernel's grid take: into ifs, for what comes after */
		nir_lower_returns(t.b.shader);
		nir_lower_vars_to_ssa(t.b.shader);
		if (t.loads_numbers)
			out->buffers |= t.placed;
		/* variables that are only written: what store_parts() put there for loads that never came */
		nir_remove_dead_variables(t.b.shader, nir_var_function_temp, NULL);
		if (t.adds_floats)
			nir_lower_atomics(t.b.shader, the_gpu_does);
		t.now = NULL;
		count_in_words(t.b.shader);
		const bool wide = lower_wide(&t, t.b.shader);
		/* Of a loop that goes round twice LLVM makes a flag, true and then false, and an index, 0 and then 1: no counter that Mesa knows */
		if (wide && (t.allowed & V3DC_ROUNDS_AS_WRITTEN) == 0)
			count_by_trying(t.b.shader);
		if (!wide)
			fail(&t, "integers of 64 bits that cannot be made pairs of words");
		else if (kernel == NULL && t.made_pointers && out->stage == MESA_SHADER_VERTEX) {
			/* (the GPU runs these more than once for a vertex: whether nobody minds, a draw finds out) */
			out->stores_elsewhere = t.writes_buffers && goes_elsewhere(t.b.shader, true, t.finds);
			out->elsewhere = goes_elsewhere(t.b.shader, false, t.finds);
		} else if ((kernel == NULL || of_tile) && t.made_pointers && t.writes_buffers) {
			out->elsewhere = goes_elsewhere(t.b.shader, true, t.finds);
		}
	}
	if (of_tile && !t.failed && (t.lanes || t.shared_end != 0))
		fail(&t, "a function of a tile with threadgroup memory or SIMD groups");
	for (unsigned k = 0; k < 4 && !t.failed; k++) {
		if (t.tile_targets[k] != NULL && t.targets[7 - k] != NULL)
			fail(&t, "%u bytes of data for each pixel of the tile, which has no room for them beside colour attachment %u", out->tile_bytes, 7 - k);
	}
	if (kernel != NULL && !of_tile && !t.failed) {
		const char *wrong = folds ? fold_threads(t.b.shader, t.width, kernel->apart) : hardware > 256 || times > 1 ? "a threadgroup of more than 256 threads" : NULL;
		if (wrong != NULL)
			fail(&t, "%s", wrong);
		block_fits(&t);
		/* The threadgroups' memories follow each other: each begins at a multiple of 16 bytes, as its variables' places take for granted. A vector that goes beyond
		 * 16 bytes would go on at their start. (An Apple M4 counts a threadgroup's memory so, too.) */
		t.shared_end = (t.shared_end + 15) / 16 * 16;
		out->shared_bytes = t.shared_end;
		t.b.shader->info.shared_size = t.shared_end;
	}
	if (t.failed) {
		ralloc_free(t.b.shader);
	} else {
		out->nir = t.b.shader;
		/* the program's own memory is none of the stage's buffers */
		out->buffers &= ~(1u << AIR_TABLES);
		out->optional &= ~(1u << AIR_TABLES);
		out->written_buffers = (kernel == NULL || of_tile) && t.writes_buffers ? written_buffers(t.b.shader, out->device_buffers, t.made_pointers || out->threadgroup_buffers != 0) : 0;
	}
done:
	for (unsigned k = 0; k < t.linked_count; k++)
		LLVMDisposeModule(t.linked[k]);
	free(t.held);
	free(t.linked);
	free(t.linked_names);
	LLVMDisposeModule(t.module);
	LLVMContextDispose(context);
}
