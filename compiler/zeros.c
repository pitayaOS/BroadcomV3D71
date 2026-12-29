// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* zeros.c: atomics that change nothing are left out.
 *
 * A V3D takes some 146 clocks for an atomic of 16 lanes, ten times what a lookup takes, wherever the lanes' words lie (tools/clocks.m: count1, counts, bins). A kernel that
 * counts into bins of its threadgroup first and adds those to everybody's at the end mostly adds zeros: 64 pixels leave at least three quarters of 256 bins empty.
 * So `x += v`, `x |= v`, `x ^= v` and an unsigned `x = max(x, v)` become `if (v != 0) ...`: the lanes with a zero take no part, and where all have one the
 * whole is jumped over. Only where nobody asks what was there before, and v may be zero for all that can be seen: read from memory, or made of that.
 * All of them are "relaxed", so leaving one out changes the order of nothing else; the barriers beside them stay. */
#include "compiler/nir/nir_builder.h"
#include "zeros.h"

enum { LOOKED_AT = 24 }; /* values, to see where a number comes from */

/* Whether `def` is made of something that was read, or of a condition, which differs from lane to lane. Not a constant, nor what the program is given: whoever
 * hands in a zero to be added has no use for the kernel. */
static bool
may_be_zero(nir_def *def, unsigned *left)
{
	const nir_instr *instr = nir_def_instr(def);
	if (*left == 0)
		return false;
	(*left)--;
	switch (instr->type) {
	case nir_instr_type_phi:
		return true;
	case nir_instr_type_alu: {
		const nir_alu_instr *alu = nir_instr_as_alu(instr);
		if (alu->op == nir_op_b2i32 || alu->op == nir_op_bcsel)
			return true;
		for (unsigned i = 0; i < nir_op_infos[alu->op].num_inputs; i++) {
			if (may_be_zero(alu->src[i].src.ssa, left))
				return true;
		}
		return false;
	}
	case nir_instr_type_intrinsic:
		switch (nir_instr_as_intrinsic(instr)->intrinsic) {
		case nir_intrinsic_load_shared: case nir_intrinsic_load_ssbo: case nir_intrinsic_load_global: case nir_intrinsic_load_scratch:
		case nir_intrinsic_shared_atomic: case nir_intrinsic_ssbo_atomic: case nir_intrinsic_global_atomic:
			return true;
		default:
			return false;
		}
	default:
		return false;
	}
}

static bool
leave_out(nir_builder *b, nir_intrinsic_instr *atomic, UNUSED void *data)
{
	unsigned value, left = LOOKED_AT;
	switch (atomic->intrinsic) {
	case nir_intrinsic_ssbo_atomic:
		value = 2;
		break;
	case nir_intrinsic_shared_atomic: case nir_intrinsic_global_atomic:
		value = 1;
		break;
	default:
		return false;
	}
	switch (nir_intrinsic_atomic_op(atomic)) {
	case nir_atomic_op_iadd: case nir_atomic_op_ior: case nir_atomic_op_ixor: case nir_atomic_op_umax:
		break;
	default:
		return false;
	}
	nir_def *v = atomic->src[value].ssa;
	if (atomic->def.bit_size != 32 || !nir_def_is_unused(&atomic->def) || !may_be_zero(v, &left))
		return false;
	/* one that has such a condition around it already keeps that one alone */
	nir_cf_node *around = atomic->instr.block->cf_node.parent;
	if (around->type == nir_cf_node_if) {
		const nir_scalar c = nir_get_scalar(nir_cf_node_as_if(around)->condition.ssa, 0);
		if (nir_scalar_is_alu(c) && (nir_scalar_alu_op(c) == nir_op_ine || nir_scalar_alu_op(c) == nir_op_ieq)
		    && (nir_scalar_chase_alu_src(c, 0).def == v || nir_scalar_chase_alu_src(c, 1).def == v))
			return false;
	}
	b->cursor = nir_before_instr(&atomic->instr);
	nir_if *some = nir_push_if(b, nir_ine_imm(b, v, 0));
	nir_instr_remove(&atomic->instr);
	nir_builder_instr_insert(b, &atomic->instr);
	nir_pop_if(b, some);
	return true;
}

bool
leave_out_zeros(nir_shader *s)
{
	return nir_shader_intrinsics_pass(s, leave_out, nir_metadata_none, NULL);
}
