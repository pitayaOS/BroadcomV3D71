// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* between.c: whether a number lies between 0 and a limit, in one comparison.
 *
 * A place in a picture is looked at from both sides, `x >= 0 && x < width`, or to be left out, `x < 0 || x >= width`. For numbers without a sign the second half says both, as a
 * negative one is larger than any limit that is not negative itself. A V3D makes a condition of each comparison and puts them together, so two or three instructions go with each pair.
 * The pairs lie anywhere in a chain of "and" or of "or". A half that holds for every number the kernel can have there goes without the other one. */
#include "compiler/nir/nir_builder.h"
#include "util/hash_table.h"
#include "between.h"

enum { MOST = 16 }; /* conditions in a chain */

struct chain {
	nir_scalar of[MOST];
	unsigned count;
	bool whole;
};

struct bounds {
	nir_shader *s;
	struct hash_table *known; /* nir_unsigned_upper_bound()'s own */
	bool all;                 /* places_within(): any number, not only places */
};

static bool
never_negative(struct bounds *b, nir_scalar x)
{
	return nir_unsigned_upper_bound(b->s, b->known, x) <= INT32_MAX;
}

static void
gather(nir_alu_instr *alu, struct chain *c)
{
	for (unsigned i = 0; i < 2; i++) {
		const nir_scalar src = nir_scalar_chase_movs(nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[0]));
		if (nir_scalar_is_alu(src) && nir_scalar_alu_op(src) == alu->op && src.def->num_components == 1 && list_is_singular(&src.def->uses)) {
			gather(nir_def_as_alu(src.def), c);
		} else if (c->count < MOST) {
			c->of[c->count++] = src;
		} else {
			c->whole = false;
		}
	}
}

/* A comparison of two words, by what it says if it holds: small < large, or small <= large */
struct compared {
	nir_scalar small, large;
	bool equal;
};

static bool
compares(nir_scalar s, struct compared *c)
{
	if (!nir_scalar_is_alu(s))
		return false;
	const nir_op op = nir_scalar_alu_op(s);
	if (op != nir_op_ilt && op != nir_op_ige)
		return false;
	const nir_scalar a = nir_scalar_chase_alu_src(s, 0), b = nir_scalar_chase_alu_src(s, 1);
	if (a.def->bit_size != 32)
		return false;
	c->equal = op == nir_op_ige;
	c->small = nir_scalar_chase_movs(c->equal ? b : a);
	c->large = nir_scalar_chase_movs(c->equal ? a : b);
	return true;
}

static bool
is_number(nir_scalar s, int32_t n)
{
	return nir_scalar_is_const(s) && (int32_t)nir_scalar_as_uint(s) == n;
}

/* `x >= 0` for a chain of "and", `x < 0` for one of "or" */
static bool
is_low(nir_scalar s, bool both, nir_scalar *x)
{
	struct compared c;
	if (!compares(s, &c))
		return false;
	*x = both ? c.large : c.small;
	return both ? is_number(c.small, c.equal ? 0 : -1) : is_number(c.large, c.equal ? -1 : 0);
}

/* `x < limit` or `x <= limit`, and for "or" the opposite, with a limit that is not negative */
static bool
is_high(struct bounds *b, nir_scalar s, bool both, nir_scalar x, struct compared *c)
{
	return compares(s, c) && nir_scalar_equal(both ? c->small : c->large, x) && !nir_scalar_equal(c->small, c->large) &&
		never_negative(b, both ? c->large : c->small);
}

static bool
used_once(nir_scalar s)
{
	return list_is_singular(&s.def->uses);
}

static bool
join(nir_builder *b, nir_alu_instr *alu, void *data)
{
	struct bounds *bounds = data;
	const bool both = alu->op == nir_op_iand;
	if ((!both && alu->op != nir_op_ior) || alu->def.bit_size != 1 || alu->def.num_components != 1)
		return false;
	struct chain c = { .whole = true };
	gather(alu, &c);
	if (!c.whole)
		return false;
	bool any = false;
	b->cursor = nir_before_instr(&alu->instr);
	for (unsigned i = 0; i < c.count; i++) {
		nir_scalar x;
		if (!is_low(c.of[i], both, &x))
			continue;
		bool goes = never_negative(bounds, x); /* it always holds, or never */
		for (unsigned k = 0; k < c.count && !goes; k++) {
			struct compared high;
			if (k == i || !is_high(bounds, c.of[k], both, x, &high) || (!used_once(c.of[i]) && !used_once(c.of[k])))
				continue;
			nir_def *small = nir_mov_scalar(b, high.small), *large = nir_mov_scalar(b, high.large);
			c.of[k] = nir_get_scalar(high.equal ? nir_uge(b, large, small) : nir_ult(b, small, large), 0);
			goes = true;
		}
		if (goes && c.count > 1) {
			c.of[i--] = c.of[--c.count];
			any = true;
		}
	}
	if (!any)
		return false;
	nir_def *all = nir_mov_scalar(b, c.of[0]);
	for (unsigned i = 1; i < c.count; i++) {
		nir_def *one = nir_mov_scalar(b, c.of[i]);
		all = both ? nir_iand(b, all, one) : nir_ior(b, all, one);
	}
	nir_def_replace(&alu->def, all);
	return true;
}

bool
join_limits(nir_shader *s)
{
	struct bounds bounds = { s, _mesa_pointer_hash_table_create(NULL) };
	nir_counters_at_most(nir_shader_get_entrypoint(s), bounds.known);
	bool any = nir_shader_alu_pass(s, join, nir_metadata_control_flow, &bounds);
	_mesa_hash_table_destroy(bounds.known, NULL);
	if (any) {
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_dce);
		NIR_PASS(_, s, nir_opt_cse);
	}
	return any;
}

/* A side of the thread's place in the grid, also by way of 16 bits */
static bool
is_place(struct bounds *b, nir_scalar *s)
{
	*s = nir_scalar_chase_movs(*s);
	if (nir_scalar_is_alu(*s) && (nir_scalar_alu_op(*s) == nir_op_u2u32 || nir_scalar_alu_op(*s) == nir_op_i2i32)) {
		const bool sign = nir_scalar_alu_op(*s) == nir_op_i2i32;
		const nir_scalar less = nir_scalar_chase_movs(nir_scalar_chase_alu_src(*s, 0));
		if (less.def->bit_size != 16 || !nir_scalar_is_alu(less) || (nir_scalar_alu_op(less) != nir_op_u2u16 && nir_scalar_alu_op(less) != nir_op_i2i16))
			return false;
		nir_scalar whole = nir_scalar_chase_movs(nir_scalar_chase_alu_src(less, 0));
		if (whole.def->bit_size != 32 || !nir_scalar_is_intrinsic(whole) || nir_unsigned_upper_bound(b->s, b->known, whole) > (sign ? INT16_MAX : UINT16_MAX))
			return false;
		*s = whole;
	}
	return nir_scalar_is_intrinsic(*s) && nir_scalar_intrinsic_op(*s) == nir_intrinsic_load_global_invocation_id && s->def->bit_size == 32;
}

static bool
within(nir_builder *b, nir_alu_instr *alu, void *data)
{
	struct bounds *bounds = data;
	if (alu->def.num_components != 1)
		return false;
	b->cursor = nir_before_instr(&alu->instr);
	nir_scalar x = nir_get_scalar(&alu->def, 0);
	if (alu->op == nir_op_u2u32 || alu->op == nir_op_i2i32) {
		if (bounds->all || !is_place(bounds, &x))
			return false;
		nir_def_replace(&alu->def, nir_mov_scalar(b, x));
		return true;
	}
	const bool least = alu->op == nir_op_imin || alu->op == nir_op_umin, most = alu->op == nir_op_imax || alu->op == nir_op_umax;
	const bool below = alu->op == nir_op_ilt || alu->op == nir_op_ult, not_below = alu->op == nir_op_ige || alu->op == nir_op_uge;
	if (!least && !most && !below && !not_below)
		return false;
	const bool sign = alu->op == nir_op_imin || alu->op == nir_op_imax || alu->op == nir_op_ilt || alu->op == nir_op_ige;
	nir_scalar of[2] = { nir_get_scalar(alu->src[0].src.ssa, alu->src[0].swizzle[0]), nir_get_scalar(alu->src[1].src.ssa, alu->src[1].swizzle[0]) };
	const unsigned at = nir_scalar_is_const(nir_scalar_chase_movs(of[1])) ? 0 : 1;
	const nir_scalar number = nir_scalar_chase_movs(of[1 - at]);
	if (!nir_scalar_is_const(number) || of[0].def->bit_size != 32 || (!bounds->all && !is_place(bounds, &of[at])))
		return false;
	const int64_t greatest = nir_unsigned_upper_bound(bounds->s, bounds->known, of[at]), n = sign ? nir_scalar_as_int(number) : (int64_t)nir_scalar_as_uint(number);
	if (greatest > INT32_MAX)
		return false; /* (it may be a negative one) */
	if (least || most) {
		if (least ? greatest > n && n > 0 : n > 0 && greatest > n)
			return false;
		/* 0 <= x <= greatest: at least one of `n` is never the lesser one, or never the greater one */
		const bool place = least ? greatest <= n : n <= 0;
		nir_def_replace(&alu->def, nir_mov_scalar(b, place ? of[at] : number));
		return true;
	}
	/* x < n, n < x, x >= n or n >= x */
	bool holds;
	if (at == 0 && (greatest < n || n <= 0))
		holds = greatest < n;
	else if (at == 1 && (n < 0 || greatest <= n))
		holds = n < 0;
	else
		return false;
	nir_def_replace(&alu->def, nir_imm_bool(b, holds != not_below));
	return true;
}

bool
places_within(nir_shader *s, bool all)
{
	struct bounds bounds = { s, _mesa_pointer_hash_table_create(NULL), all };
	const bool any = nir_shader_alu_pass(s, within, nir_metadata_control_flow, &bounds);
	_mesa_hash_table_destroy(bounds.known, NULL);
	return any;
}
