// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* tables_constant.c: the module's constants of more than a few numbers, as memory that comes with the program.
 *
 * The bytes of all of them are one after the other in nir->constant_data, which goes along with every copy of the function, also with one that is kept
 * on disk. For the function they are a buffer with a number that Metal has not: AIR_TABLES. pipeline.c puts the bytes behind the program's
 * instructions, and the address of that buffer is a uniform of its own kind, V3DC_PROGRAM_ADDRESS.
 *
 * A small constant is a variable of the function's own that its start fills (global_constant() in air.c): Mesa makes numbers of that. A larger one it
 * would put into scratch memory, and each thread would write all of it there before it reads one number. */
#include "air_inside.h"

/* A pointer to `size` bytes in the program's own memory. NULL: no memory for them, or more than all of a function's tables may have together */
struct value *
table_of(struct translator *t, const uint8_t *bytes, uint32_t size)
{
	nir_shader *s = t->b.shader;
	const uint32_t start = (s->constant_data_size + 15) / 16 * 16, end = start + (size + 3) / 4 * 4;
	uint8_t *all = size <= AIR_TABLES_BYTES && end <= AIR_TABLES_BYTES ? reralloc_size(s, s->constant_data, end) : NULL;
	if (all == NULL)
		return NULL;
	memset(all + s->constant_data_size, 0, end - s->constant_data_size);
	memcpy(all + start, bytes, size);
	s->constant_data = all;
	s->constant_data_size = end;
	struct value *value = rzalloc(s, struct value);
	value->kind = POINTER;
	value->space = CONSTANT_SPACE;
	value->buffer = AIR_TABLES;
	/* at the function's start, so that it is there in every block */
	const nir_cursor saved = t->b.cursor;
	t->b.cursor = nir_before_impl(t->b.impl);
	value->def = nir_imm_int(&t->b, (int)start);
	t->b.cursor = saved;
	return value;
}

static bool
put_in_table(nir_builder *b, nir_intrinsic_instr *load, void *data)
{
	if (load->intrinsic != nir_intrinsic_load_ubo || !nir_src_is_const(load->src[0]) || nir_src_as_uint(load->src[0]) != AIR_TABLES
	    || !nir_src_is_const(load->src[1]) || load->def.bit_size != 32)
		return false;
	const uint64_t at = nir_src_as_uint(load->src[1]);
	nir_const_value numbers[NIR_MAX_VEC_COMPONENTS] = { 0 };
	for (unsigned c = 0; c < load->def.num_components; c++) {
		if (at + 4 * c + 4 <= b->shader->constant_data_size)
			memcpy(&numbers[c].u32, (const uint8_t *)b->shader->constant_data + at + 4 * c, 4);
	}
	b->cursor = nir_before_instr(&load->instr);
	nir_def_replace(&load->def, nir_build_imm(b, load->def.num_components, 32, numbers));
	return true;
}

/* What is read of the tables at places that are known is a number. True: there was something */
bool
tables_known(nir_shader *nir)
{
	return nir->constant_data_size != 0 && nir_shader_intrinsics_pass(nir, put_in_table, nir_metadata_control_flow, NULL);
}
