// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* rows.c: pixels that a kernel stores into rows in memory.
 *
 * The texture unit writes a picture only in the GPU's own order. A texture that lies over a buffer of the program's, or over a surface, is rows of pixels, one after the other: the
 * driver would make a copy of it in the GPU's order before the kernel, all of which the kernel mostly writes over, and take it back into the rows after it. For a large photo that is
 * more of the CPU's time than the kernel takes. A store into memory needs the pixel as one number, which the unit gets just so, too, and the place, some eight instructions. */
#include "compiler/nir/nir_builder.h"
#include "util/format/u_format.h"
#include "rows.h"

bool
rows_take(enum pipe_format format)
{
	const struct util_format_channel_description *channel = &util_format_description(format)->channel[0];
	const bool signs = channel->normalized && channel->type != UTIL_FORMAT_TYPE_UNSIGNED;
	if (format == PIPE_FORMAT_NONE || format == PIPE_FORMAT_R11G11B10_FLOAT || format == PIPE_FORMAT_R9G9B9E5_FLOAT || signs || util_format_get_nr_components(format) == 3)
		return false;
	switch (channel->size) {
	case 8: case 32: return true;
	case 10: return channel->normalized;
	case 16: return !channel->normalized;
	default: return false;
	}
}

/* Numbers of 32 bits as those of a pixel in memory: by the same instructions as Mesa has before the texture unit, and so the same bits */
static nir_def *
packed(nir_builder *b, nir_def *value, enum pipe_format format)
{
	const struct util_format_channel_description *channel = &util_format_description(format)->channel[0];
	const unsigned n = util_format_get_nr_components(format), bits = channel->size;
	const bool floats = channel->normalized || channel->type == UTIL_FORMAT_TYPE_FLOAT;
	if (bits == 32)
		return nir_trim_vector(b, value, n);
	nir_def *halves[2];                     /* red and green, blue and alpha */
	for (unsigned k = 0; k < 2; k++) {
		nir_def *one = nir_channel(b, value, n == 4 ? 2 * k : 0), *other = nir_channel(b, value, n == 4 ? 2 * k + 1 : n - 1);
		halves[k] = floats ? nir_pack_half_2x16_split(b, one, other) : nir_pack_2x32_to_2x16_v3d(b, one, other);
	}
	if (bits == 16)
		return n == 1 ? nir_u2u16(b, halves[0]) : nir_vec(b, halves, n / 2);
	if (bits == 10)
		return nir_pack_uint_32_to_r10g10b10a2_v3d(b, nir_pack_2x16_to_unorm_2x10_v3d(b, halves[0]), nir_pack_2x16_to_unorm_10_2_v3d(b, halves[1]));
	for (unsigned k = 0; floats && k < 2; k++)
		halves[k] = nir_pack_2x16_to_unorm_2x8_v3d(b, halves[k]);
	nir_def *word = nir_pack_4x16_to_4x8_v3d(b, halves[0], halves[1]);
	return n == 4 ? word : n == 2 ? nir_u2u16(b, word) : nir_u2u8(b, word);
}

static nir_def *
word_of_job(nir_builder *b, unsigned word)
{
	return nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * word, .range = 4, .dest_type = nir_type_uint32);
}

static bool
into_rows(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	if (i->intrinsic != nir_intrinsic_image_store || !nir_src_is_const(i->src[0]))
		return false;
	const unsigned texture = nir_src_as_uint(i->src[0]), word = AIR_ROWS_WORD + 4 * texture;
	if (texture >= 32 || (*(const uint32_t *)data & 1u << texture) == 0)
		return false;
	b->cursor = nir_before_instr(&i->instr);
	nir_def *pixel = packed(b, i->src[3].ssa, nir_intrinsic_format(i));
	const unsigned bytes = pixel->num_components * pixel->bit_size / 8;
	nir_def *x = nir_channel(b, i->src[1].ssa, 0), *y = nir_channel(b, i->src[1].ssa, 1);
	/* What lies outside goes nowhere, as the unit has it. No branch: a store costs less than that */
	nir_def *within = nir_iand(b, nir_ult(b, x, word_of_job(b, word + 2)), nir_ult(b, y, word_of_job(b, word + 3)));
	/* (a row has less than 2^24 bytes, and where it is within there are fewer rows than that) */
	nir_def *at = nir_iadd(b, nir_iadd(b, word_of_job(b, word), nir_umul24(b, y, word_of_job(b, word + 1))), nir_imul_imm(b, x, bytes));
	nir_store_global(b, pixel, nir_bcsel(b, within, at, word_of_job(b, AIR_NOWHERE_WORD)), .align_mul = bytes, .write_mask = BITFIELD_MASK(pixel->num_components),
			 .access = ACCESS_NON_READABLE);
	nir_instr_remove(&i->instr);
	return true;
}

bool
pixels_into_rows(nir_shader *s, uint32_t rows)
{
	return rows != 0 && nir_shader_intrinsics_pass(s, into_rows, nir_metadata_control_flow, &rows);
}
