// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* counters.c: a loop that counts in 64, 16 or 8 bits counts in 32.
 *
 * `for (size_t k = 0; k < n; k++)` and `for (short k = 0; k < n; k++)` are as good as `int` for Metal, but not for what comes after: 64 bits are pairs of
 * words with a carry, 16 bits are words that are cut after each step, and in neither does Mesa's compiler see how many rounds are left. So a loop's count
 * becomes one of 32 bits here, and the wide or narrow number is made of it, where one is still wanted.
 *
 * When that is the same. The loop goes on only while the count is below (or, counting down, above) a limit L that it does not change.
 *   64 bits: L is a number of 32 bits made longer, and so is where the count starts. All counts that a round sees lie between the two, so 32 bits hold them. Where the
 *     start is a small constant and the steps are longer than one, the count may pass L by three at most, and beyond 2^31 after 2^29 rounds: no GPU gets there.
 *     Neither does one get to where `k != n` or an unsigned `k < n` differ, with an n that is negative: 2^31 rounds at the least.
 *   16 and 8 bits: a count that is cut starts again below L, which then lies beyond what the narrow type holds: the loop never ends. Nothing is to be kept there,
 *     unless the loop has another way out: then L has to be a number that the narrow type holds, and the steps one. */
#include "compiler/nir/nir_builder.h"
#include "counters.h"

enum { SMALL = 1 << 16, LONG_STEP = 4 };

struct count {
	nir_loop *loop;
	nir_block *before;              /* the one that the loop is entered from */
	nir_phi_instr *phi;
	nir_scalar start, next;
	int64_t step;
	unsigned bits;                  /* 64, 16 or 8 */
};

static nir_scalar
only(nir_def *def)
{
	return nir_scalar_chase_movs(nir_get_scalar(def, 0));
}

static nir_scalar
input(nir_scalar s, unsigned k)
{
	return nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, k));
}

static bool
is_op(nir_scalar s, nir_op op)
{
	return nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == op;
}

/* x of `x & 0xffff` or `x & 0xff`, whose bits go into `bits`; else s itself and 0 */
static nir_scalar
uncut(nir_scalar s, unsigned *bits)
{
	*bits = 0;
	if (!is_op(s, nir_op_iand) || s.def->bit_size != 32 || !nir_scalar_is_const(input(s, 1)))
		return s;
	const uint64_t mask = nir_scalar_as_uint(input(s, 1));
	if (mask != 0xffff && mask != 0xff)
		return s;
	*bits = mask == 0xff ? 8 : 16;
	return input(s, 0);
}

/* x of `(x << 16) >> 16`, a number of `bits` bits read with its sign; else a scalar without a def */
static nir_scalar
signed_part(nir_scalar s, unsigned bits)
{
	const nir_scalar none = { 0 };
	if (!is_op(s, nir_op_ishr) || s.def->bit_size != 32 || !nir_scalar_is_const(input(s, 1)) || nir_scalar_as_uint(input(s, 1)) != 32 - bits)
		return none;
	const nir_scalar up = input(s, 0);
	return is_op(up, nir_op_ishl) && nir_scalar_is_const(input(up, 1)) && nir_scalar_as_uint(input(up, 1)) == 32 - bits ? input(up, 0) : none;
}

/* What the loop's phi counts, if it is a count of 64, 16 or 8 bits */
static bool
counts(nir_phi_instr *phi, struct count *c)
{
	if (phi->def.num_components != 1 || (phi->def.bit_size != 64 && phi->def.bit_size != 32) || exec_list_length(&phi->srcs) != 2)
		return false;
	c->phi = phi;
	c->start = c->next = (nir_scalar){ 0 };
	nir_foreach_phi_src(from, phi)
		*(from->pred == c->before ? &c->start : &c->next) = only(from->src.ssa);
	if (c->start.def == NULL || c->next.def == NULL || c->next.def->num_components != 1)
		return false;
	c->bits = 64;
	const nir_scalar sum = phi->def.bit_size == 64 ? c->next : uncut(c->next, &c->bits);
	if (c->bits == 0 || !is_op(sum, nir_op_iadd))
		return false;
	const bool first = nir_scalar_is_const(input(sum, 0));
	const nir_scalar this = nir_get_scalar(&phi->def, 0);
	unsigned again = 0;
	const nir_scalar added = c->bits == 64 ? input(sum, first) : uncut(input(sum, first), &again);
	if (!nir_scalar_is_const(input(sum, !first)) || !nir_scalar_equal(added, this) || (again != 0 && again != c->bits))
		return false;
	c->step = nir_scalar_as_int(input(sum, !first));
	if (c->bits != 64) {            /* `k - 1` of a short adds 0xffff */
		c->step = util_sign_extend((uint64_t)c->step, c->bits);
		if (!nir_scalar_is_const(c->start) || nir_scalar_as_uint(c->start) >> c->bits != 0)
			return false;
		/* the phi has no more bits than the cut leaves: another cut of it is the phi */
		nir_foreach_use_safe(use, &phi->def) {
			nir_instr *user = nir_src_use_instr(use);
			if (user->type == nir_instr_type_alu && nir_instr_as_alu(user)->def.num_components == 1
			    && nir_scalar_equal(uncut(nir_get_scalar(&nir_instr_as_alu(user)->def, 0), &again), this) && again == c->bits)
				nir_def_rewrite_uses(&nir_instr_as_alu(user)->def, &phi->def);
		}
	}
	return c->step != 0 && c->step >= -LONG_STEP && c->step <= LONG_STEP;
}

/* A number of 64 bits that 32 hold: a constant, or one made longer. 0: neither; `with_sign`: how it is made longer (a constant that both ways give is `either`) */
static bool
is_short(nir_scalar s, bool *with_sign, bool *either)
{
	*either = false;
	if (nir_scalar_is_const(s)) {
		const int64_t x = nir_scalar_as_int(s);
		*with_sign = true;
		*either = x >= 0 && x <= INT32_MAX;
		return x >= INT32_MIN && x <= INT32_MAX;
	}
	*with_sign = is_op(s, nir_op_i2i64);
	return (*with_sign || is_op(s, nir_op_u2u64)) && input(s, 0).def->bit_size == 32;
}

static unsigned
ways_to(nir_block *block)
{
	return util_dynarray_num_elements(&block->predecessors, nir_block *);
}

static bool
is_made_before(const struct count *c, nir_scalar s)
{
	return nir_def_block(s.def)->index <= c->before->index;
}

/* A way out of the loop that each round comes by: what is asked, and whether the loop goes on where it holds */
static nir_scalar
asked(nir_cf_node *node, bool *goes_on)
{
	const nir_scalar none = { 0 };
	if (node->type != nir_cf_node_if)
		return none;
	nir_if *branch = nir_cf_node_as_if(node);
	const bool then_leaves = nir_if_first_then_block(branch) == nir_if_last_then_block(branch) && nir_block_ends_in_break(nir_if_last_then_block(branch));
	const bool else_leaves = nir_if_first_else_block(branch) == nir_if_last_else_block(branch) && nir_block_ends_in_break(nir_if_last_else_block(branch));
	if (then_leaves == else_leaves)
		return none;
	*goes_on = else_leaves;
	nir_scalar s = only(branch->condition.ssa);
	while (is_op(s, nir_op_inot)) {
		s = input(s, 0);
		*goes_on = !*goes_on;
	}
	return s;
}

/* Which of the two numbers compared is the count: 0 or 1, or -1. `at_next`: it is the next round's; `with_sign`: how a narrow one is read */
static int
which_counts(const struct count *c, nir_scalar compared, bool *at_next, bool *with_sign)
{
	const nir_scalar this = nir_get_scalar(&c->phi->def, 0);
	for (int k = 0; k < 2; k++) {
		nir_scalar x = input(compared, k);
		if (x.def->num_components != 1)
			continue;
		*with_sign = false;
		if (c->bits != 64) {
			const nir_scalar part = signed_part(x, c->bits);
			*with_sign = part.def != NULL;
			if (*with_sign)
				x = part;
		}
		*at_next = nir_scalar_equal(x, c->next);
		if (*at_next || nir_scalar_equal(x, this))
			return k;
	}
	return -1;
}

/* Whether the comparison lets the loop go on only on the near side of its limit, seen from where it counts: `below` a limit, counting up */
static bool
ends_beyond(nir_op op, bool goes_on, int counter, int64_t step)
{
	const bool less = op == nir_op_ilt || op == nir_op_ult; /* a < b; the others: a >= b */
	const bool below = (less == goes_on) == (counter == 0);
	return below == (step > 0);
}

/* A narrow number as it is read: the uses of `narrow` that give it its sign become `word`, and the others what a cut leaves of it, or `word` where that is the `same` */
static void
read_as(nir_builder *b, nir_def *narrow, unsigned bits, bool with_sign, bool same, nir_def *word)
{
	nir_def *cut = NULL;
	if (with_sign) {
		nir_foreach_use_safe(use, narrow) {
			nir_instr *up = nir_src_use_instr(use);
			if (up->type != nir_instr_type_alu || nir_instr_as_alu(up)->def.num_components != 1)
				continue;
			nir_foreach_use_safe(again, &nir_instr_as_alu(up)->def) {
				nir_instr *down = nir_src_use_instr(again);
				if (down->type != nir_instr_type_alu || nir_instr_as_alu(down)->def.num_components != 1)
					continue;
				nir_def *all = &nir_instr_as_alu(down)->def;
				if (nir_scalar_equal(signed_part(nir_get_scalar(all, 0), bits), nir_get_scalar(narrow, 0)))
					nir_def_rewrite_uses(all, word);
			}
		}
	}
	cut = same ? word : nir_iand_imm(b, word, (1u << bits) - 1);
	nir_def_rewrite_uses(narrow, cut);
}

static bool
count_so(nir_loop *loop, struct count *c, bool one_way_out)
{
	foreach_list_typed(nir_cf_node, node, node, &loop->body) {
		bool goes_on = false, at_next = false, with_sign = false;
		const nir_scalar compared = asked(node, &goes_on);
		if (compared.def == NULL || !nir_scalar_is_alu(compared))
			continue;
		const nir_op op = nir_scalar_alu_op(compared);
		const bool until = op == nir_op_ine || op == nir_op_ieq, plain = op == nir_op_ult || op == nir_op_uge;
		if (!until && !plain && op != nir_op_ilt && op != nir_op_ige)
			continue;
		const int counter = which_counts(c, compared, &at_next, &with_sign);
		if (counter < 0)
			continue;
		const nir_scalar limit = input(compared, 1 - counter);
		const bool up_to = !until && (op == nir_op_ilt || op == nir_op_ult) != goes_on; /* the round at the limit itself goes on, too */
		if (!is_made_before(c, limit))
			continue;
		if (until ? c->bits != 64 || goes_on != (op == nir_op_ine) || (c->step != 1 && c->step != -1) : !ends_beyond(op, goes_on, counter, c->step))
			continue;

		nir_builder b = nir_builder_create(nir_cf_node_get_function(&loop->cf_node));
		b.cursor = nir_after_block_before_jump(c->before);
		nir_def *start, *end = NULL;
		if (c->bits == 64) {
			bool of_limit, of_start, any_limit, any_start;
			if (!is_short(limit, &of_limit, &any_limit) || !is_short(c->start, &of_start, &any_start))
				continue;
			const bool constant = nir_scalar_is_const(c->start);
			const int64_t from = constant ? nir_scalar_as_int(c->start) : 0;
			if (constant ? from < -SMALL || from > SMALL : (c->step != 1 && c->step != -1) || ((at_next || up_to) && !until))
				continue;
			if (!any_limit && !any_start && of_limit != of_start)
				continue;
			with_sign = any_limit ? of_start : of_limit;
			if (!until) {
				/* compared with signs: numbers with signs, or all of them from 0 up; without: from 0 up, and counting up */
				if (!plain && !with_sign && !(any_start && c->step > 0))
					continue;
				if (plain && (c->step < 0 || (with_sign && !any_start)))
					continue;
			}
			start = constant ? nir_imm_int(&b, (int)from) : nir_mov_scalar(&b, input(c->start, 0));
			end = nir_scalar_is_const(limit) ? nir_imm_int(&b, (int)nir_scalar_as_int(limit)) : nir_mov_scalar(&b, input(limit, 0));
		} else {
			/* a number of 0 up to all bits set, compared with or without signs; or one with its sign, with signs */
			if ((plain && with_sign) || !at_next)
				continue;
			const uint64_t from = nir_scalar_as_uint(c->start);
			const int64_t least = with_sign ? -(1ll << (c->bits - 1)) : 0, most = with_sign ? (1ll << (c->bits - 1)) - 1 : (1ll << c->bits) - 1;
			if (!one_way_out) {
				unsigned held = 0;
				const bool holds = nir_scalar_is_const(limit) ? nir_scalar_as_int(limit) >= least && nir_scalar_as_int(limit) <= most
					: with_sign ? signed_part(limit, c->bits).def != NULL : (uncut(limit, &held), held != 0 && held <= c->bits);
				if (!holds || (c->step != 1 && c->step != -1) || up_to)
					continue;
			}
			if (!with_sign && c->step < 0)
				continue;       /* (below 0 there is nothing that it could be compared with) */
			start = nir_imm_int(&b, with_sign ? (int)util_sign_extend(from, c->bits) : (int)from);
		}

		nir_phi_instr *phi = nir_phi_instr_create(b.shader);
		nir_def_init(&phi->instr, &phi->def, 1, 32);
		nir_def *old = &c->phi->def, *old_next = c->next.def;
		b.cursor = nir_after_instr(nir_def_instr(old_next));
		nir_def *next = nir_iadd_imm(&b, &phi->def, c->step);
		nir_foreach_phi_src(from, c->phi)
			nir_phi_instr_add_src(phi, from->pred, from->pred == c->before ? start : next);
		nir_instr_insert(nir_before_block(nir_loop_first_block(loop)), &phi->instr);

		if (c->bits == 64) {
			b.cursor = nir_before_instr(nir_def_instr(compared.def));
			nir_def *count = at_next ? next : &phi->def;
			nir_def *sides[2] = { counter == 0 ? count : end, counter == 0 ? end : count };
			nir_def *same = nir_build_alu2(&b, op, sides[0], sides[1]);
			nir_def_rewrite_uses(compared.def, same);
			b.cursor = nir_after_instr(nir_def_instr(next));
			nir_def_rewrite_uses(old_next, with_sign ? nir_i2i64(&b, next) : nir_u2u64(&b, next));
			b.cursor = nir_after_phis(nir_loop_first_block(loop));
			nir_def_rewrite_uses(old, with_sign ? nir_i2i64(&b, &phi->def) : nir_u2u64(&b, &phi->def));
		} else {
			/* counting up from 0 or more, the number is itself what is left of it after the cut */
			const bool same = !with_sign || (c->step > 0 && (int64_t)util_sign_extend(nir_scalar_as_uint(c->start), c->bits) >= 0);
			b.cursor = nir_after_instr(nir_def_instr(next));
			read_as(&b, old_next, c->bits, with_sign, same, next);
			b.cursor = nir_after_phis(nir_loop_first_block(loop));
			read_as(&b, old, c->bits, with_sign, same, &phi->def);
		}
		/* Metal's compiler keeps the number with its sign beside the narrow one: another phi, of the same numbers */
		nir_foreach_phi_safe(other, nir_loop_first_block(loop)) {
			if (other == phi || other == c->phi || other->def.bit_size != 32 || other->def.num_components != 1 || exec_list_length(&other->srcs) != 2)
				continue;
			bool too = true;
			nir_foreach_phi_src(from, other) {
				const nir_scalar x = only(from->src.ssa);
				too &= from->pred == c->before ? nir_scalar_is_const(x) && nir_def_is_const(start) && nir_scalar_as_uint(x) == nir_scalar_as_uint(only(start))
				                               : nir_scalar_equal(x, nir_get_scalar(next, 0));
			}
			if (too)
				nir_def_rewrite_uses(&other->def, &phi->def);
		}
		return true;
	}
	return false;
}

bool
count_in_words(nir_shader *s)
{
	bool any = false;
	nir_foreach_function_impl(impl, s) {
		bool progress = false, loops = false;
		nir_foreach_block(block, impl)
			loops |= block->cf_node.parent->type == nir_cf_node_loop;
		if (!loops)
			continue;
		nir_opt_copy_prop_impl(impl);
		nir_metadata_require(impl, nir_metadata_block_index);
		nir_foreach_block(block, impl) {
			if (block->cf_node.parent->type != nir_cf_node_loop || !nir_cf_node_is_first(&block->cf_node))
				continue;
			nir_loop *loop = nir_cf_node_as_loop(block->cf_node.parent);
			/* one way in and one back: no round leaves out what stands at its end */
			if (nir_loop_has_continue_construct(loop) || ways_to(block) != 2)
				continue;
			struct count c = { .loop = loop, .before = nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node)) };
			const bool one_way_out = ways_to(nir_cf_node_as_block(nir_cf_node_next(&loop->cf_node))) == 1;
			nir_foreach_phi_safe(phi, block)
				if (counts(phi, &c))
					progress |= count_so(loop, &c, one_way_out);
		}
		any |= nir_progress(progress, impl, nir_metadata_control_flow);
	}
	return any;
}
