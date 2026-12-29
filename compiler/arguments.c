// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* arguments.c: a second program for a kernel's known arguments takes over from the general one in the middle of an app's work, so no bit of what it leaves may be another one.
 * With the arguments simply put in as numbers, 9 of 13 kernels with floats differed in the last places (tools/knowns.m, 25 December 2026): the compiler divides exactly where
 * the GPU's reciprocal is near, and it regroups products and sums once some of their numbers are known. So known arguments decide here what is exact by its nature: whole
 * numbers, comparisons, branches, places in memory, how often a loop runs. What is calculated with floats keeps the general program's way, which costs next to nothing: a word of
 * the arguments comes to a program as a constant does, among its uniforms. */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "util/hash_table.h"
#include "util/ralloc.h"
#include "arguments.h"
#include "known.h"

struct number {
	uint16_t seen, known;           /* a bit for each component */
	nir_const_value values[NIR_MAX_VEC_COMPONENTS];
};

struct state {
	const struct v3dc_options *options;
	struct hash_table *numbers;     /* of each nir_def that was asked for */
	void *mem;
	bool used;
};

/* A number that this processor and the GPU treat alike: not one of the smallest ones, which the GPU takes for 0, nor what is none */
static bool
plain(nir_const_value v, unsigned bits)
{
	if (bits == 32)
		return (v.u32 & 0x7fffffff) == 0 || ((v.u32 >> 23 & 0xff) != 0 && (v.u32 >> 23 & 0xff) != 0xff);
	if (bits == 16)
		return (v.u16 & 0x7fff) == 0 || ((v.u16 >> 10 & 0x1f) != 0 && (v.u16 >> 10 & 0x1f) != 0x1f);
	return false;
}

/* Whether both come to the same result, for plain numbers */
static bool
exact(nir_op op)
{
	switch (op) {
	case nir_op_feq: case nir_op_fneu: case nir_op_flt: case nir_op_fge:
	case nir_op_feq32: case nir_op_fneu32: case nir_op_flt32: case nir_op_fge32:
	case nir_op_fneg: case nir_op_fabs: case nir_op_fadd: case nir_op_fsub: case nir_op_fmul: case nir_op_fmin: case nir_op_fmax: case nir_op_fsat:
	case nir_op_ftrunc: case nir_op_ffloor: case nir_op_fceil:
	case nir_op_i2f32: case nir_op_u2f32: case nir_op_b2f16: case nir_op_b2f32:
	case nir_op_f2f16: case nir_op_f2f32:
	case nir_op_f2i32: case nir_op_f2u32:
		return true;
	default:
		return false;
	}
}

static bool number_of(struct state *k, nir_def *def, unsigned c, nir_const_value *value);

static bool
result_of(struct state *k, nir_alu_instr *alu, unsigned c, nir_const_value *value)
{
	const nir_op_info *info = &nir_op_infos[alu->op];
	if (alu->op == nir_op_mov)
		return number_of(k, alu->src[0].src.ssa, alu->src[0].swizzle[c], value);
	if (nir_op_is_vec(alu->op))
		return number_of(k, alu->src[c].src.ssa, alu->src[c].swizzle[0], value);
	if (alu->op == nir_op_bcsel || alu->op == nir_op_b32csel) {
		nir_const_value which;
		if (!number_of(k, alu->src[0].src.ssa, alu->src[0].swizzle[c], &which))
			return false;
		const nir_alu_src *taken = &alu->src[(alu->src[0].src.ssa->bit_size == 1 ? which.b : which.u32 != 0) ? 1 : 2];
		return number_of(k, taken->src.ssa, taken->swizzle[c], value);
	}
	const bool float_out = nir_alu_type_get_base_type(info->output_type) == nir_type_float;
	bool floats = float_out;
	for (unsigned i = 0; i < info->num_inputs; i++)
		floats |= nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float;
	if (floats && !exact(alu->op))
		return false;
	nir_const_value inputs[NIR_ALU_MAX_INPUTS][NIR_MAX_VEC_COMPONENTS], *sources[NIR_ALU_MAX_INPUTS];
	unsigned bits = 0;
	memset(inputs, 0, sizeof(inputs));
	for (unsigned i = 0; i < info->num_inputs; i++) {
		nir_def *from = alu->src[i].src.ssa;
		const bool float_in = nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float;
		const unsigned count = info->input_sizes[i] == 0 ? 1 : info->input_sizes[i];
		for (unsigned n = 0; n < count; n++) {
			if (!number_of(k, from, alu->src[i].swizzle[info->input_sizes[i] == 0 ? c : n], &inputs[i][n]) || (float_in && !plain(inputs[i][n], from->bit_size)))
				return false;
		}
		if (nir_alu_type_get_type_size(info->input_types[i]) == 0)
			bits = from->bit_size;
		sources[i] = inputs[i];
	}
	if (bits == 0)
		bits = alu->def.bit_size;
	switch (alu->op) { /* what neither has to answer */
	case nir_op_udiv: case nir_op_idiv: case nir_op_umod: case nir_op_imod: case nir_op_irem:
		if (nir_const_value_as_uint(inputs[1][0], bits) == 0)
			return false;
		break;
	case nir_op_f2i32: case nir_op_f2u32: {
		const double was = nir_const_value_as_float(inputs[0][0], bits);
		if (!(fabs(was) < 2147483648.0) || (alu->op == nir_op_f2u32 && was < 0))
			return false;
		break;
	}
	default:
		break;
	}
	nir_const_value out[NIR_MAX_VEC_COMPONENTS];
	memset(out, 0, sizeof(out));
	const unsigned made = info->output_size == 0 ? 1 : info->output_size;
	nir_eval_const_opcode(alu->op, out, NULL, made, bits, sources, 0);
	*value = out[info->output_size == 0 ? 0 : c];
	return !float_out || plain(*value, alu->def.bit_size);
}

static bool
number_of(struct state *k, nir_def *def, unsigned c, nir_const_value *value)
{
	struct hash_entry *entry = _mesa_hash_table_search(k->numbers, def);
	struct number *n = entry != NULL ? entry->data : NULL;
	if (n == NULL) {
		n = rzalloc(k->mem, struct number);
		_mesa_hash_table_insert(k->numbers, def, n);
	}
	if (!(n->seen & 1u << c)) {
		n->seen |= 1u << c; /* (a value is never its own source but through a phi, and those are not looked through) */
		nir_instr *instr = nir_def_instr(def);
		nir_const_value v;
		bool known = false;
		memset(&v, 0, sizeof(v));
		if (instr->type == nir_instr_type_load_const) {
			v = nir_instr_as_load_const(instr)->value[c];
			known = true;
		} else if (instr->type == nir_instr_type_alu) {
			known = result_of(k, nir_instr_as_alu(instr), c, &v);
		} else if (instr->type == nir_instr_type_intrinsic) {
			nir_intrinsic_instr *load = nir_instr_as_intrinsic(instr);
			if (load->intrinsic == nir_intrinsic_load_ubo && nir_src_is_const(load->src[0]) && nir_src_is_const(load->src[1]) && def->bit_size == 32) {
				const uint64_t at = nir_src_as_uint(load->src[1]) + 4 * c;
				uint64_t bit;
				const struct v3dc_known *piece = known_piece(k->options, false, nir_src_as_uint(load->src[0]), at, 4, &bit);
				if (piece != NULL) {
					struct v3dc_used used = { 0 };
					v.u32 = known_word(piece, bit, at, &used);
					known = true;
				}
			}
		}
		n->values[c] = v;
		n->known |= known ? 1u << c : 0;
	}
	*value = n->values[c];
	return n->known & 1u << c;
}

/* The value that those components of `def` have, made before the cursor; NULL: not all are known, or it is a constant as it is */
static nir_def *
as_number(struct state *k, nir_builder *b, nir_def *def, const uint8_t *swizzle, unsigned count)
{
	if (nir_def_instr(def)->type == nir_instr_type_load_const)
		return NULL;
	nir_const_value values[NIR_MAX_VEC_COMPONENTS];
	memset(values, 0, sizeof(values));
	for (unsigned c = 0; c < count; c++) {
		if (!number_of(k, def, swizzle != NULL ? swizzle[c] : c, &values[c]))
			return NULL;
	}
	k->used = true;
	return nir_build_imm(b, count, def->bit_size, values);
}

/* Those numbers as uniforms that the compiler does not see through */
static nir_def *
unseen(nir_builder *b, const nir_const_value *values, unsigned bits, unsigned count, struct held *held)
{
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	for (unsigned c = 0; c < count; c++) {
		const uint32_t word = bits == 32 ? values[c].u32 : values[c].u16;
		uint32_t at = 0;
		while (at < held->count && held->words[at] != word)
			at++;
		if (at == ARGUMENTS_HELD) {
			held->full = true;
			at = 0;
		} else if (at == held->count) {
			held->words[held->count++] = word;
		}
		parts[c] = nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * (int)(ARGUMENTS_WORD + at), .range = 4, .dest_type = nir_type_uint32);
		if (bits == 16)
			parts[c] = nir_unpack_32_2x16_split_x(b, parts[c]);
	}
	return nir_vec(b, parts, count);
}

/* A sine of 2.0, say, where a known argument has decided a branch: the general program lets the GPU work it out, whose sine is another one in the last places. */
static void
hold(nir_function_impl *impl, struct held *held)
{
	const struct v3dc_options nothing = { 0 };
	struct state k = { .options = &nothing, .mem = ralloc_context(NULL) };
	k.numbers = _mesa_pointer_hash_table_create(k.mem);
	nir_builder b = nir_builder_create(impl);
	bool progress = false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			nir_alu_instr *alu = instr->type == nir_instr_type_alu ? nir_instr_as_alu(instr) : NULL;
			if (alu == NULL || nir_op_is_vec_or_mov(alu->op) || alu->op == nir_op_bcsel || alu->op == nir_op_b32csel)
				continue;
			const nir_op_info *info = &nir_op_infos[alu->op];
			bool floats = nir_alu_type_get_base_type(info->output_type) == nir_type_float, sources = true, itself = true;
			nir_const_value values[NIR_MAX_VEC_COMPONENTS], value;
			for (unsigned i = info->num_inputs; i-- > 0;) { /* (`values` are the first one's in the end) */
				floats |= nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float;
				memset(values, 0, sizeof(values));
				for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, i); c++)
					sources &= number_of(&k, alu->src[i].src.ssa, alu->src[i].swizzle[c], &values[c]);
			}
			if (!floats || !sources || info->num_inputs == 0)
				continue;
			for (unsigned c = 0; c < alu->def.num_components; c++)
				itself &= number_of(&k, &alu->def, c, &value);
			const unsigned bits = alu->src[0].src.ssa->bit_size, count = nir_ssa_alu_instr_src_components(alu, 0);
			if (itself || (bits != 32 && bits != 16))
				continue;
			b.cursor = nir_before_instr(instr);
			nir_def *from = unseen(&b, values, bits, count, held);
			for (unsigned c = 0; c < count; c++)
				alu->src[0].swizzle[c] = (uint8_t)c;
			nir_src_rewrite(&alu->src[0].src, from);
			progress = true;
		}
	}
	ralloc_free(k.mem);
	nir_progress(progress, impl, nir_metadata_control_flow);
}

void
arguments_hold(nir_shader *nir, struct held *held)
{
	nir_foreach_function_impl(impl, nir)
		hold(impl, held);
}

/* Operand `i` goes on as it is into the result */
static bool
carries(const nir_alu_instr *alu, unsigned i)
{
	if (nir_op_is_vec_or_mov(alu->op))
		return true;
	switch (alu->op) {
	case nir_op_bcsel: case nir_op_b32csel:
		return i > 0;
	case nir_op_pack_32_2x16: case nir_op_pack_32_2x16_split: case nir_op_unpack_32_2x16: case nir_op_unpack_32_2x16_split_x: case nir_op_unpack_32_2x16_split_y:
	case nir_op_u2u16: case nir_op_u2u32: case nir_op_i2i16: case nir_op_i2i32:
		return true;
	default:
		return false;
	}
}

/* Whether floats are calculated with it, or may be. `counter`: it goes through the phi of a loop, and is no constant after it: that it is made a float is exact then */
static bool
goes_to_floats(nir_def *def, bool counter, unsigned depth)
{
	if (depth > 8)
		return true;
	nir_foreach_use(use, def) {
		nir_instr *user = nir_src_use_instr(use);
		if (user->type == nir_instr_type_phi) {
			if (goes_to_floats(&nir_instr_as_phi(user)->def, counter, depth + 1))
				return true;
		} else if (user->type == nir_instr_type_alu) {
			nir_alu_instr *alu = nir_instr_as_alu(user);
			const nir_op_info *info = &nir_op_infos[alu->op];
			for (unsigned i = 0; i < info->num_inputs; i++) {
				if (&alu->src[i].src != use)
					continue;
				if (nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float
				    || (nir_alu_type_get_base_type(info->output_type) == nir_type_float && !counter)
				    || (carries(alu, i) && goes_to_floats(&alu->def, counter, depth + 1)))
					return true;
			}
		} else if (user->type == nir_instr_type_intrinsic) {
			/* what a kernel keeps in its own memory may come back as a register */
			nir_intrinsic_instr *access = nir_instr_as_intrinsic(user);
			if (use != nir_get_io_offset_src(access) && use != nir_get_io_index_src(access))
				return true;
		}
	}
	return false;
}

static bool
at_head_of_loop(const nir_phi_instr *phi)
{
	const nir_cf_node *parent = phi->instr.block->cf_node.parent;
	return parent->type == nir_cf_node_loop && nir_loop_first_block(nir_cf_node_as_loop((nir_cf_node *)parent)) == phi->instr.block;
}

static bool
settle(struct state *k, nir_function_impl *impl)
{
	bool progress = false;
	nir_builder b = nir_builder_create(impl);
	k->mem = ralloc_context(NULL);
	k->numbers = _mesa_pointer_hash_table_create(k->mem);
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			b.cursor = nir_before_instr(instr);
			nir_def *number;
			if (instr->type == nir_instr_type_alu) {
				nir_alu_instr *alu = nir_instr_as_alu(instr);
				const nir_op_info *info = &nir_op_infos[alu->op];
				nir_const_value value;
				bool all = true;
				for (unsigned c = 0; c < alu->def.num_components; c++)
					all &= number_of(k, &alu->def, c, &value);
				if (all)
					continue; /* those who take it get the number */
				for (unsigned i = 0; i < info->num_inputs; i++) {
					if (nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float || nir_alu_type_get_base_type(info->output_type) == nir_type_float
					    || (carries(alu, i) && goes_to_floats(&alu->def, false, 0)))
						continue;
					const unsigned count = nir_ssa_alu_instr_src_components(alu, i);
					if ((number = as_number(k, &b, alu->src[i].src.ssa, alu->src[i].swizzle, count)) != NULL) {
						nir_src_rewrite(&alu->src[i].src, number);
						for (unsigned c = 0; c < count; c++)
							alu->src[i].swizzle[c] = c;
						progress = true;
					}
				}
			} else if (instr->type == nir_instr_type_intrinsic) {
				nir_intrinsic_instr *access = nir_instr_as_intrinsic(instr);
				nir_src *places[2] = { nir_get_io_offset_src(access), nir_get_io_index_src(access) };
				for (int i = 0; i < 2; i++) {
					if (places[i] != NULL && (number = as_number(k, &b, places[i]->ssa, NULL, places[i]->ssa->num_components)) != NULL) {
						nir_src_rewrite(places[i], number);
						progress = true;
					}
				}
			} else if (instr->type == nir_instr_type_deref) {
				nir_deref_instr *deref = nir_instr_as_deref(instr);
				if (deref->deref_type == nir_deref_type_array && (number = as_number(k, &b, deref->arr.index.ssa, NULL, 1)) != NULL) {
					nir_src_rewrite(&deref->arr.index, number);
					progress = true;
				}
			} else if (instr->type == nir_instr_type_phi) {
				nir_phi_instr *phi = nir_instr_as_phi(instr);
				if (goes_to_floats(&phi->def, at_head_of_loop(phi), 0))
					continue;
				nir_foreach_phi_src(src, phi) {
					b.cursor = nir_after_block_before_jump(src->pred);
					if ((number = as_number(k, &b, src->src.ssa, NULL, phi->def.num_components)) != NULL) {
						nir_src_rewrite(&src->src, number);
						progress = true;
					}
				}
			}
		}
		nir_if *branch = nir_block_get_following_if(block);
		if (branch != NULL) {
			b.cursor = nir_after_block(block);
			nir_def *number = as_number(k, &b, branch->condition.ssa, NULL, 1);
			if (number != NULL) {
				nir_src_rewrite(&branch->condition, number);
				progress = true;
			}
		}
	}
	ralloc_free(k->mem);
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* Whether an inexact function is calculated with it, or with what follows from it exactly */
static bool
goes_to_inexact(nir_def *def, struct set *phis, unsigned depth)
{
	if (depth > 24)
		return true;
	nir_foreach_use(use, def) {
		nir_instr *user = nir_src_use_instr(use);
		if (user->type == nir_instr_type_phi) {
			if (_mesa_set_search(phis, user) != NULL)
				continue;
			_mesa_set_add(phis, user);
			if (goes_to_inexact(&nir_instr_as_phi(user)->def, phis, depth + 1))
				return true;
		} else if (user->type == nir_instr_type_alu) {
			nir_alu_instr *alu = nir_instr_as_alu(user);
			const nir_op_info *info = &nir_op_infos[alu->op];
			for (unsigned i = 0; i < info->num_inputs; i++) {
				if (&alu->src[i].src != use)
					continue;
				if (carries(alu, i)) {
					if (goes_to_inexact(&alu->def, phis, depth + 1))
						return true;
				} else if (nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float) {
					if (!exact(alu->op) || (nir_alu_type_get_base_type(info->output_type) == nir_type_float && goes_to_inexact(&alu->def, phis, depth + 1)))
						return true;
				}
			}
		}
	}
	return false;
}

/* For both programs too: a number that comes to an inexact function from one way of a branch, or from one round of a loop. The compiler may write that way out by itself later on, and
 * not in both programs. */
void
arguments_ways(nir_shader *nir, struct held *held)
{
	void *mem = ralloc_context(NULL);
	nir_foreach_function_impl(impl, nir) {
		nir_builder b = nir_builder_create(impl);
		bool progress = false;
		nir_foreach_block(block, impl) {
			nir_foreach_phi(phi, block) {
				if ((phi->def.bit_size != 32 && phi->def.bit_size != 16) || !goes_to_inexact(&phi->def, _mesa_pointer_set_create(mem), 0))
					continue;
				nir_foreach_phi_src(src, phi) {
					nir_instr *from = nir_def_instr(src->src.ssa);
					if (from->type != nir_instr_type_load_const)
						continue;
					b.cursor = nir_after_block_before_jump(src->pred);
					nir_src_rewrite(&src->src, unseen(&b, nir_instr_as_load_const(from)->value, phi->def.bit_size, phi->def.num_components, held));
					progress = true;
				}
			}
		}
		nir_progress(progress, impl, nir_metadata_control_flow);
	}
	ralloc_free(mem);
}

/* Whether `def` is decided by the round of a loop alone, and by whole numbers that may be known one day (`whole`: it is taken as one; arguments that are floats never become constants) */
static bool
only_rounds(nir_def *def, bool whole, struct set *phis, unsigned depth)
{
	nir_instr *instr = nir_def_instr(def);
	if (depth > 24)
		return true;
	if (instr->type == nir_instr_type_load_const)
		return true;
	if (instr->type == nir_instr_type_phi) {
		if (_mesa_set_search(phis, instr) != NULL)
			return true;
		_mesa_set_add(phis, instr);
		nir_foreach_phi_src(src, nir_instr_as_phi(instr)) {
			if (!only_rounds(src->src.ssa, whole, phis, depth + 1))
				return false;
		}
		return true;
	}
	if (instr->type == nir_instr_type_intrinsic)
		return whole && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_ubo;
	if (instr->type != nir_instr_type_alu)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(instr);
	const nir_op_info *info = &nir_op_infos[alu->op];
	for (unsigned i = 0; i < info->num_inputs; i++) {
		const bool as_whole = carries(alu, i) ? whole : nir_alu_type_get_base_type(info->input_types[i]) != nir_type_float;
		if (!only_rounds(alu->src[i].src.ssa, as_whole, phis, depth + 1))
			return false;
	}
	return true;
}

static void
loops_in(struct exec_list *list, void *mem)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_if) {
			loops_in(&nir_cf_node_as_if(node)->then_list, mem);
			loops_in(&nir_cf_node_as_if(node)->else_list, mem);
			continue;
		}
		if (node->type != nir_cf_node_loop)
			continue;
		nir_loop *loop = nir_cf_node_as_loop(node);
		loops_in(&loop->body, mem);
		nir_foreach_block_in_cf_node(block, &loop->cf_node) {
			nir_foreach_instr(instr, block) {
				if (instr->type != nir_instr_type_alu || loop->control == nir_loop_control_dont_unroll)
					continue;
				nir_alu_instr *alu = nir_instr_as_alu(instr);
				const nir_op_info *info = &nir_op_infos[alu->op];
				if (nir_alu_type_get_base_type(info->output_type) != nir_type_float || exact(alu->op) || nir_op_is_vec_or_mov(alu->op) || carries(alu, 1))
					continue;
				bool rounds = true;
				for (unsigned i = 0; i < info->num_inputs; i++)
					rounds &= only_rounds(alu->src[i].src.ssa, nir_alu_type_get_base_type(info->input_types[i]) != nir_type_float, _mesa_pointer_set_create(mem), 0);
				if (rounds)
					loop->control = nir_loop_control_dont_unroll;
			}
		}
	}
}

/* For both programs of a kernel, before its arguments are known: a loop stays one if an inexact function in it depends on nothing but the round. Once its rounds are written one after
 * the other that would be calculated here and not by the GPU, and the second program, which is shorter, may have them so where the general one does not. */
void
arguments_loops(nir_shader *nir)
{
	void *mem = ralloc_context(NULL);
	nir_foreach_function_impl(impl, nir)
		loops_in(&impl->body, mem);
	ralloc_free(mem);
}

bool
arguments_known(nir_shader *nir, const struct v3dc_options *options, struct held *held)
{
	struct state k = { .options = options };
	bool progress;
	int rounds = 0;
	do {
		progress = false;
		nir_foreach_function_impl(impl, nir)
			progress |= settle(&k, impl);
		nir_validate_shader(nir, "after settle");
		arguments_hold(nir, held);
		NIR_PASS(progress, nir, nir_opt_constant_folding);
		NIR_PASS(progress, nir, nir_opt_dead_cf);
		NIR_PASS(progress, nir, nir_opt_remove_phis);
		NIR_PASS(progress, nir, nir_opt_copy_prop);
		NIR_PASS(progress, nir, nir_opt_dce);
	} while (progress && ++rounds < 64);
	return k.used;
}
