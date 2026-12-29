// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* roots.c: divisions that a reciprocal root saves.
 *
 * A V3D has 1/x and 1/sqrt(x), and makes sqrt(x) of both. So m / (d * d * d) with d = sqrt(x), which is what every sum of forces has in its loop, would be 1/sqrt(x), 1/that, and 1/(x * that):
 * three instructions of the adder, each waiting for the one before. All of it is y * y * y with y = 1/sqrt(x), and products go beside additions.
 *   1 / (a * (1 / b))   =  b * (1 / a)
 *   1 / x               =  y * y, where y = 1/sqrt(x) is asked for as well and x is no negative number, which has a reciprocal but no root
 * Both may differ in the last digits: only for divisions of which the function says that they may (Metal's fast math). */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_range_analysis.h"
#include "roots.h"

struct roots {
	nir_fp_analysis_state signs;
};

static nir_alu_instr *
made_by(nir_scalar s, nir_op op)
{
	if (!nir_scalar_is_alu(s) || nir_scalar_alu_op(s) != op || s.def->bit_size != 32 || s.def->num_components != 1)
		return NULL;
	nir_alu_instr *alu = nir_def_as_alu(s.def);
	return nir_alu_instr_is_exact(alu) ? NULL : alu;
}

static nir_scalar
source(const nir_alu_instr *alu, unsigned i)
{
	return nir_scalar_chase_movs(nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[0]));
}

/* 1/sqrt(x) that somebody else wants too, and that can be had at `here` */
static nir_def *
root_of(nir_scalar x, nir_instr *here)
{
	nir_foreach_use(src, x.def) {
		nir_instr *instr = nir_src_use_instr(src);
		if (instr->type != nir_instr_type_alu)
			continue;
		nir_alu_instr *alu = nir_instr_as_alu(instr);
		if (alu->op != nir_op_frsq || alu->def.num_components != 1 || nir_alu_instr_is_exact(alu) || !nir_scalar_equal(source(alu, 0), x) || alu->src[0].src.ssa != x.def)
			continue;
		if (instr->block == here->block) {
			if (!nir_instr_is_before(instr, here))
				nir_instr_move(nir_before_instr(here), instr);
			return &alu->def;
		}
		if (nir_block_dominates(instr->block, here->block))
			return &alu->def;
	}
	return NULL;
}

/* 1 / x at the builder's place, without a division if there is a way */
static nir_def *
divide(nir_builder *b, struct roots *r, nir_scalar x, nir_instr *here)
{
	const nir_alu_instr *twice = made_by(x, nir_op_frcp);
	if (twice != NULL)
		return nir_mov_scalar(b, source(twice, 0));
	nir_def *root = root_of(x, here);
	if (root != NULL && (nir_analyze_fp_class(&r->signs, x.def) & FP_CLASS_ANY_NEG) == 0)
		return nir_fmul(b, root, root);
	return NULL;
}

static bool
without_division(nir_builder *b, nir_alu_instr *alu, struct roots *r, nir_alu_instr **left)
{
	*left = NULL;
	if (alu->op != nir_op_frcp || alu->def.bit_size != 32 || alu->def.num_components != 1 || nir_alu_instr_is_exact(alu))
		return false;
	b->cursor = nir_before_instr(&alu->instr);
	b->fp_math_ctrl = alu->fp_math_ctrl;
	const nir_scalar x = source(alu, 0);
	nir_def *result = divide(b, r, x, &alu->instr);
	nir_alu_instr *product = result == NULL ? made_by(x, nir_op_fmul) : NULL;
	for (unsigned i = 0; i < 2 && product != NULL && result == NULL && list_is_singular(&product->def.uses); i++) {
		const nir_alu_instr *part = made_by(source(product, i), nir_op_frcp);
		if (part == NULL)
			continue;
		const nir_scalar below = source(part, 0), other = source(product, 1 - i);
		/* (x * sqrt(x), or |x| * sqrt(x): where the root is a number, x is none below 0) */
		const nir_alu_instr *root = made_by(below, nir_op_frsq);
		const nir_alu_instr *size = made_by(other, nir_op_fabs);
		nir_def *over;
		if (root != NULL && nir_scalar_equal(source(root, 0), size != NULL ? source(size, 0) : other))
			over = nir_fmul(b, below.def, below.def);
		else if ((over = divide(b, r, other, &alu->instr)) == NULL) {
			over = nir_frcp(b, nir_mov_scalar(b, other));
			*left = nir_def_as_alu(over);
		}
		result = nir_fmul(b, nir_mov_scalar(b, below), over);
	}
	if (result == NULL)
		return false;
	nir_def_replace(&alu->def, result);
	if (product != NULL && nir_def_is_unused(&product->def))
		nir_instr_remove(&product->instr); /* (or what it was made of had two users) */
	return true;
}

bool
divide_by_roots(nir_shader *s)
{
	bool any = false;
	nir_foreach_function_impl(impl, s) {
		struct roots r = { .signs = nir_create_fp_analysis_state(impl) };
		nir_builder b = nir_builder_create(impl);
		bool changed = false;
		nir_metadata_require(impl, nir_metadata_dominance);
		nir_foreach_block(block, impl) {
			nir_foreach_instr_safe(instr, block) {
				/* (what is left of a division may be one of the same kind: 1 / (d * d * d)) */
				for (nir_alu_instr *alu = instr->type == nir_instr_type_alu ? nir_instr_as_alu(instr) : NULL, *left; alu != NULL && without_division(&b, alu, &r, &left); alu = left) {
					nir_invalidate_fp_analysis_state(&r.signs);
					changed = true;
				}
			}
		}
		nir_free_fp_analysis_state(&r.signs);
		nir_progress(changed, impl, nir_metadata_control_flow);
		any |= changed;
	}
	if (any) {
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_dce);
		NIR_PASS(_, s, nir_opt_cse);
	}
	return any;
}
