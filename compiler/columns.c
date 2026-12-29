// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* columns.c: a kernel that gives its threads one running number and makes rows and columns of it again.
 *
 *	me = y * 32 + x;   row = me / 32;   column = me % 32;
 *
 * is y and x, if x is below 32 and nothing goes over 2^32. It matters less for the two instructions than for the places in memory that are made of them: where nobody sees that `column`
 * is another thing than `row`, tables in threadgroup memory cannot be turned round, lanes do not share a row, and words beside each other stay lookups of their own. A product of
 * matrices written so went to its tables nine times a round, and three times where it was given x and y.
 *
 * OpenCL has such numbers in 64 bits, which are two words by now, with a carry from one to the other that never comes: it goes as well, and what is too small for the upper word.
 *
 * All of it rests on how large a number can be at most, which Mesa works out (nir_range_analysis.c) from the threadgroup's size, the masks and the shifts. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_range_analysis.h"
#include "util/hash_table.h"
#include "columns.h"

enum { MOST_TERMS = 8, DEEP = 8 };

struct columns { nir_shader *s; struct hash_table *bounds, *zeros; };
struct sum { nir_scalar term[MOST_TERMS]; unsigned count; };

static uint64_t
at_most(struct columns *c, nir_scalar s)
{
	return nir_scalar_is_const(s) ? nir_scalar_as_uint(s) : nir_unsigned_upper_bound(c->s, c->bounds, s);
}

static bool
is_binary(nir_scalar s, nir_op op)
{
	return nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == op;
}

static nir_scalar
part(nir_scalar s, unsigned which)
{
	return nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, which));
}

/* The parts of a sum; an `or` of two that have no bit in common is one, too */
static void
take_sum(struct columns *c, nir_scalar s, struct sum *sum, unsigned most, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	const bool adds = is_binary(s, nir_op_iadd), ors = is_binary(s, nir_op_ior);
	if ((adds || ors) && deep < DEEP && sum->count + 2 <= most) {
		const nir_scalar a = part(s, 0), b = part(s, 1);
		const uint64_t mask_a = (1ull << MIN2(nir_def_num_lsb_zero(c->zeros, a), 32)) - 1, mask_b = (1ull << MIN2(nir_def_num_lsb_zero(c->zeros, b), 32)) - 1;
		if (adds || at_most(c, b) <= mask_a || at_most(c, a) <= mask_b) {
			take_sum(c, a, sum, most - 1, deep + 1); /* (whatever that one has, there is a place for the second) */
			take_sum(c, b, sum, most, deep + 1);
			return;
		}
	}
	if (at_most(c, s) != 0) /* (what is always 0 is no part: a place in a threadgroup of one thread) */
		sum->term[sum->count++] = s;
}

/* Whether the sum of all, and so each part of it, stays below 2^32: only then is it the sum that it looks like */
static bool
fits(struct columns *c, const struct sum *sum)
{
	uint64_t most = 0;
	for (unsigned k = 0; k < sum->count; k++)
		most += at_most(c, sum->term[k]);
	return most <= UINT32_MAX;
}

/* s / n where that has no rest and nothing was cut on the way to s. Without `b` only whether there is such a number */
static bool
quotient(nir_builder *b, struct columns *c, nir_scalar s, uint32_t n, nir_def **q)
{
	if (nir_scalar_is_const(s)) {
		if (nir_scalar_as_uint(s) % n != 0)
			return false;
		if (b != NULL)
			*q = nir_imm_int(b, (int)(nir_scalar_as_uint(s) / n));
		return true;
	}
	uint64_t times;
	if (is_binary(s, nir_op_ishl) && nir_scalar_is_const(part(s, 1)))
		times = 1ull << (nir_scalar_as_uint(part(s, 1)) & 31);
	else if (is_binary(s, nir_op_imul) && nir_scalar_is_const(part(s, 1)))
		times = nir_scalar_as_uint(part(s, 1));
	else
		return false;
	if (times == 0 || times % n != 0 || at_most(c, part(s, 0)) * times > UINT32_MAX)
		return false;
	if (b != NULL)
		*q = nir_imul_imm(b, nir_mov_scalar(b, part(s, 0)), times / n);
	return true;
}

static nir_def *
sum_of(nir_builder *b, const struct sum *sum)
{
	nir_def *all = NULL;
	for (unsigned k = 0; k < sum->count; k++) {
		nir_def *one = nir_mov_scalar(b, sum->term[k]);
		all = all == NULL ? one : nir_iadd(b, all, one);
	}
	return all != NULL ? all : nir_imm_int(b, 0);
}

/* of / n, or of % n with `rest` */
static nir_def *
divided(nir_builder *b, struct columns *c, nir_scalar of, uint32_t n, bool rest)
{
	struct sum sum = { .count = 0 }, whole = { .count = 0 }, less = { .count = 0 };
	take_sum(c, of, &sum, MOST_TERMS, 0);
	if (n < 2 || !fits(c, &sum))
		return NULL;
	uint64_t most = 0;
	for (unsigned k = 0; k < sum.count; k++) {
		if (quotient(NULL, c, sum.term[k], n, NULL)) {
			whole.term[whole.count++] = sum.term[k];
		} else {
			less.term[less.count++] = sum.term[k];
			most += at_most(c, sum.term[k]);
		}
	}
	if (most >= n)
		return NULL;
	if (rest)
		return sum_of(b, &less);
	nir_def *all = nir_imm_int(b, 0);
	for (unsigned k = 0; k < whole.count; k++) {
		nir_def *q;
		quotient(b, c, whole.term[k], n, &q);
		all = nir_iadd(b, all, q);
	}
	return all;
}

/* What `of` has in whole times n, if the rest of it is known to be less than one of them, and there is a rest at all */
static nir_def *
whole_part(nir_builder *b, struct columns *c, nir_scalar of, uint32_t n)
{
	struct sum sum = { .count = 0 }, whole = { .count = 0 };
	take_sum(c, of, &sum, MOST_TERMS, 0);
	if (n < 2 || !fits(c, &sum))
		return NULL;
	uint64_t most = 0;
	for (unsigned k = 0; k < sum.count; k++) {
		if (quotient(NULL, c, sum.term[k], n, NULL))
			whole.term[whole.count++] = sum.term[k];
		else
			most += at_most(c, sum.term[k]);
	}
	return most >= n ? NULL : sum_of(b, &whole);
}

/* x - y, if all that y is made of is in x */
static nir_def *
less(nir_builder *b, struct columns *c, nir_scalar x, nir_scalar y)
{
	struct sum of = { .count = 0 }, off = { .count = 0 };
	take_sum(c, x, &of, MOST_TERMS, 0);
	take_sum(c, y, &off, MOST_TERMS, 0);
	for (unsigned k = 0; k < off.count; k++) {
		unsigned at = 0;
		while (at < of.count && !nir_scalar_equal(of.term[at], off.term[k]))
			at++;
		if (at == of.count)
			return NULL;
		of.term[at] = of.term[--of.count];
	}
	return sum_of(b, &of);
}

/* Whether `is` is 0 wherever x is: all that it is made of is a part of x, or was divided out of one */
static bool
nothing_where(struct columns *c, nir_scalar is, nir_scalar x)
{
	struct sum all = { .count = 0 }, of = { .count = 0 };
	take_sum(c, is, &all, MOST_TERMS, 0);
	take_sum(c, x, &of, MOST_TERMS, 0);
	if (!fits(c, &of))
		return false;
	for (unsigned k = 0; k < all.count; k++) {
		bool found = nir_scalar_is_const(all.term[k]) && nir_scalar_as_uint(all.term[k]) == 0;
		for (unsigned i = 0; i < of.count && !found; i++) {
			const nir_scalar t = of.term[i];
			found = nir_scalar_equal(t, all.term[k]);
			if (found || !(is_binary(t, nir_op_ishl) || is_binary(t, nir_op_imul)) || !nir_scalar_is_const(part(t, 1)) || !nir_scalar_equal(part(t, 0), all.term[k]))
				continue;
			const uint64_t n = nir_scalar_as_uint(part(t, 1)), times = nir_scalar_alu_op(t) == nir_op_ishl ? 1ull << (n & 31) : n;
			found = times != 0 && at_most(c, part(t, 0)) * times <= UINT32_MAX;
		}
		if (!found)
			return false;
	}
	return true;
}

/* Of a number that is not below 0: whether s is its sign, 0 or 1 */
static bool
is_sign(struct columns *c, nir_scalar s, nir_scalar *of)
{
	if (is_binary(s, nir_op_isign))
		*of = part(s, 0);
	else if (is_binary(s, nir_op_imin) && nir_scalar_is_const(part(s, 1)) && nir_scalar_as_uint(part(s, 1)) == 1)
		*of = part(s, 0);
	else
		return false;
	return at_most(c, *of) <= INT32_MAX;
}

/* What an instruction comes to, or NULL */
static nir_def *
again(nir_builder *b, struct columns *c, nir_alu_instr *alu)
{
	if (nir_op_infos[alu->op].output_size != 0) /* (a scalar product and the like, which take several parts at once) */
		return NULL;
	const nir_scalar self = nir_get_scalar(&alu->def, 0);
	if (alu->op == nir_op_bcsel && alu->def.num_components == 1 && nir_scalar_is_const(part(self, 0))) /* (of one with a sign, below) */
		return nir_mov_scalar(b, part(self, nir_scalar_as_bool(part(self, 0)) ? 1 : 2));
	if (alu->op == nir_op_iabs && alu->def.num_components == 1 && alu->def.bit_size == 32)
		return at_most(c, part(self, 0)) <= INT32_MAX ? nir_mov_scalar(b, part(self, 0)) : NULL;
	if (alu->def.num_components != 1 || nir_op_infos[alu->op].num_inputs != 2 || nir_scalar_chase_alu_src(self, 0).def->bit_size != 32)
		return NULL;
	const nir_scalar x = part(self, 0), y = part(self, 1);
	const bool number = nir_scalar_is_const(y);
	const uint32_t n = number ? nir_scalar_as_uint(y) : 0;
	switch (alu->op) {
	case nir_op_ishr:
	case nir_op_idiv:
	case nir_op_irem:
	case nir_op_imod: /* (of numbers that are not below 0 the same as the others) */
		if (at_most(c, x) > INT32_MAX || n > INT32_MAX)
			return NULL;
		return !number || (alu->op == nir_op_ishr && (n & 31) == 0) ? NULL
			: divided(b, c, x, alu->op == nir_op_ishr ? 1u << (n & 31) : n, alu->op == nir_op_irem || alu->op == nir_op_imod);
	case nir_op_ushr:
		return !number || (n & 31) == 0 ? NULL : divided(b, c, x, 1u << (n & 31), false);
	case nir_op_udiv:
	case nir_op_umod:
		return !number ? NULL : divided(b, c, x, n, alu->op == nir_op_umod);
	case nir_op_iand:
		if (number && n != 0 && n != UINT32_MAX && (~n & (~n + 1)) == 0) /* all but the lowest bits */
			return whole_part(b, c, x, ~n + 1);
		return !number || n == UINT32_MAX || (n & (n + 1)) != 0 ? NULL : divided(b, c, x, n + 1, true);
	case nir_op_isub: /* (`x - (x & ~31)` is what LLVM makes of the rest of a number with a sign) */
		return less(b, c, x, y);
	case nir_op_iadd:
		for (unsigned k = 0; k < 2; k++) {
			const nir_scalar of = k == 0 ? y : x;
			nir_def *is = nir_scalar_is_alu(of) && nir_scalar_alu_op(of) == nir_op_ineg ? less(b, c, k == 0 ? x : y, part(of, 0)) : NULL;
			if (is != NULL)
				return is;
		}
		return NULL;
	case nir_op_umul_high:
		return at_most(c, x) * at_most(c, y) <= UINT32_MAX ? nir_imm_int(b, 0) : NULL;
	case nir_op_imax:
		return number && n > INT32_MAX && at_most(c, x) <= INT32_MAX ? nir_mov_scalar(b, x) : NULL;
	case nir_op_imul: /* a division with a sign is the sign times what comes of the number without one */
		for (unsigned k = 0; k < 2; k++) {
			nir_scalar of;
			if (is_sign(c, k == 0 ? x : y, &of) && nothing_where(c, k == 0 ? y : x, of))
				return nir_mov_scalar(b, k == 0 ? y : x);
		}
		return NULL;
	case nir_op_ilt:
	case nir_op_ige:
		return number && n == 0 && at_most(c, x) <= INT32_MAX ? nir_imm_bool(b, alu->op == nir_op_ige) : NULL;
	case nir_op_ult: /* the carry of a sum that has none: it is not below one of its parts */
		if (is_binary(x, nir_op_iadd) && (nir_scalar_equal(part(x, 0), y) || nir_scalar_equal(part(x, 1), y))
		    && at_most(c, part(x, 0)) + at_most(c, part(x, 1)) <= UINT32_MAX)
			return nir_imm_false(b);
		return NULL;
	default:
		return NULL;
	}
}

static bool
once(nir_shader *s)
{
	bool any = false;
	nir_foreach_function_impl(impl, s) {
		struct columns c = { s, _mesa_pointer_hash_table_create(NULL), _mesa_pointer_hash_table_create(NULL) };
		nir_builder b = nir_builder_create(impl);
		bool here = false;
		nir_foreach_block(block, impl) {
			nir_foreach_instr_safe(instr, block) {
				if (instr->type != nir_instr_type_alu)
					continue;
				nir_alu_instr *alu = nir_instr_as_alu(instr);
				b.cursor = nir_before_instr(instr);
				nir_def *is = again(&b, &c, alu);
				if (is == NULL)
					continue;
				nir_def_replace(&alu->def, is);
				here = true;
			}
		}
		_mesa_hash_table_destroy(c.bounds, NULL);
		_mesa_hash_table_destroy(c.zeros, NULL);
		any |= nir_progress(here, impl, nir_metadata_control_flow);
	}
	return any;
}

bool
columns_again(nir_shader *s)
{
	bool any = false;
	for (unsigned n = 0; n < 4; n++) {
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_constant_folding);
		NIR_PASS(_, s, nir_opt_cse);
		if (!once(s))
			break;
		any = true;
	}
	NIR_PASS(_, s, nir_opt_dce);
	return any;
}
