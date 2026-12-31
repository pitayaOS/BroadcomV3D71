// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* moving.c: a number among the contents that a fragment program was made for, and that may be another one the next time (v3dc_options.fragment_moves).
 *
 * The program is made without the number. As long as anything is calculated, compared or left out, the number is a uniform that no pass looks into (load_uniform of AIR_KNOWN_WORD and its bit in v3dc_used).
 * So nothing that the compiler does can hang on it, and the program is right whatever is put there.
 *
 * But who draws has a program with the number in it already, and wants to know that this one gives the same pixels to the last bit. That is certain if it is the same program, word for word, and a uniform and
 * a constant go different ways through the rest of the compiler. So when nobody calculates any more (nir_shader.when_settled) the uniform becomes a constant after all: not the number, which the compiler is
 * not told, but a marker in its place, by which the word is found again among the finished program's uniforms.
 *
 * Whatever comes after that asks only two things of a constant that is a float: whether it is one of the small ones that an instruction has in itself (0, 1, 2, a half ...), and whether it is exactly a float of
 * 16 bits (vir_opt_small_immediates.c, vir_opt_alu.c, half_stored() in vir.c). For the marker both answers are no, and so they are for every number that a user may put there (v3dc_moves()). The one thing
 * that is still calculated beforehand is of two constants (vir_opt_constant_alu.c): so each use has to be an instruction for floats with something beside it that is not known. A number that is used in
 * another way stays a uniform: the program is as right as before, only not the same one. */
#include "moving.h"
#include "pipeline.h"

enum { WORDS = AIR_KNOWN_MINUS - AIR_KNOWN_WORD, MARKER = 0x41201357 }; /* 10.0047, and for each further word 0.0039 more: never one that v3dc_moves() refuses */

static uint32_t
marker_of(unsigned bit)
{
	return MARKER + (bit << 12);
}

int
moving_of(bool constant, uint32_t value)
{
	if (!constant)
		return value >= AIR_KNOWN_WORD && value < AIR_KNOWN_END ? (int)(value - AIR_KNOWN_WORD) : -1;
	const uint32_t size = value & 0x7fffffff;
	return size >= MARKER && size <= marker_of(WORDS - 1) && (size - MARKER) % (1u << 12) == 0 ? (int)((size - MARKER) >> 12 | (value >> 31) * WORDS) : -1;
}

/* Which of these uniforms a value is, or -1 */
static int
word_of(nir_scalar s)
{
	s = nir_scalar_chase_movs(s);
	if (!nir_scalar_is_intrinsic(s) || nir_scalar_intrinsic_op(s) != nir_intrinsic_load_uniform)
		return -1;
	return moving_of(false, (uint32_t)nir_intrinsic_base(nir_def_as_intrinsic(s.def)) / 4 + s.comp);
}

static nir_def *
load_word(nir_builder *b, int word)
{
	return nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * (AIR_KNOWN_WORD + word), .range = 4, .dest_type = nir_type_float32);
}

nir_def *
moving_word(nir_builder *b, unsigned bit)
{
	return load_word(b, (int)bit);
}

/* -x where all of x are such words; and at the end a - x, which is a + -x with a number that is known */
static bool
turn(nir_builder *b, nir_alu_instr *alu, void *at_the_end)
{
	const bool difference = at_the_end != NULL && alu->op == nir_op_fsub;
	if ((alu->op != nir_op_fneg && !difference) || alu->def.bit_size != 32)
		return false;
	int words[NIR_MAX_VEC_COMPONENTS];
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	for (unsigned c = 0; c < alu->def.num_components; c++) {
		words[c] = word_of(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), difference));
		if (words[c] < 0)
			return false;
	}
	b->cursor = nir_before_instr(&alu->instr);
	for (unsigned c = 0; c < alu->def.num_components; c++)
		parts[c] = load_word(b, (words[c] + WORDS) % (2 * WORDS));
	nir_def *turned = nir_vec(b, parts, alu->def.num_components);
	if (difference) {
		const uint32_t was = b->fp_math_ctrl;
		b->fp_math_ctrl = alu->fp_math_ctrl;
		turned = nir_fadd(b, nir_ssa_for_alu_src(b, alu, 0), turned);
		b->fp_math_ctrl = was;
	}
	nir_def_replace(&alu->def, turned);
	return true;
}

bool
moving_turned(nir_shader *s)
{
	bool progress = false;
	NIR_PASS(progress, s, nir_shader_alu_pass, turn, nir_metadata_control_flow, NULL);
	return progress;
}

/* Whether a use of such a word is one of floats, with something beside it that is not known: then no pass can work out beforehand what comes of it */
static bool
is_plain_use(nir_src *use)
{
	if (nir_src_is_if(use) || nir_src_use_instr(use)->type != nir_instr_type_alu)
		return false;
	const nir_alu_instr *alu = nir_instr_as_alu(nir_src_use_instr(use));
	switch (alu->op) {
	case nir_op_fadd: case nir_op_fsub: case nir_op_fmul: case nir_op_fmin: case nir_op_fmax:
	case nir_op_flt: case nir_op_fge: case nir_op_feq: case nir_op_fneu:
		break;
	default:
		return false;
	}
	if (alu->def.num_components != 1)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		const nir_scalar other = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar((nir_def *)&alu->def, 0), k));
		if (!nir_scalar_is_const(other) && word_of(other) < 0)
			return true;
	}
	return false;
}

/* Whether all of them can be constants: every use is plain, and no number of the program's looks like a marker */
static bool
may_be_constants(nir_shader *s)
{
	nir_foreach_function_impl(impl, s) {
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				if (instr->type == nir_instr_type_load_const) {
					const nir_load_const_instr *known = nir_instr_as_load_const(instr);
					for (unsigned c = 0; c < known->def.num_components && known->def.bit_size == 32; c++)
						if (moving_of(true, known->value[c].u32) >= 0)
							return false;
				}
				nir_def *def = nir_instr_def(instr);
				if (def == NULL || instr->type != nir_instr_type_intrinsic || word_of(nir_get_scalar(def, 0)) < 0)
					continue;
				nir_foreach_use_including_if(use, def)
					if (!is_plain_use(use))
						return false;
			}
		}
	}
	return true;
}

static bool
make_constant(nir_builder *b, nir_intrinsic_instr *load, void *data)
{
	(void)data;
	if (load->intrinsic != nir_intrinsic_load_uniform)
		return false;
	const int word = word_of(nir_get_scalar(&load->def, 0));
	if (word < 0)
		return false;
	b->cursor = nir_before_instr(&load->instr);
	nir_def_replace(&load->def, nir_imm_int(b, (int)(marker_of((unsigned)word % WORDS) | (word >= WORDS ? 0x80000000 : 0))));
	return true;
}

void
moving_settled(nir_shader *s, void *compile, void *data)
{
	(void)compile;
	(void)data;
	bool ends = true;
	NIR_PASS(_, s, nir_shader_alu_pass, turn, nir_metadata_control_flow, &ends);
	NIR_PASS(_, s, nir_opt_copy_prop);
	NIR_PASS(_, s, nir_opt_dce);
	if (may_be_constants(s))
		NIR_PASS(_, s, nir_shader_intrinsics_pass, make_constant, nir_metadata_control_flow, NULL);
	NIR_PASS(_, s, nir_opt_dce);
	NIR_PASS(_, s, nir_opt_cse);
}
