// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* ahead.c: what stands behind an `if` that is nearly always taken, or that a second `if` follows, goes in front of it.
 *
 * A branch costs a V3D four instructions, and what puts lanes to sleep and wakes them up two or three more. Worse, it keeps lookups apart: four of them in a row
 * share one wait, but not when each stands behind its own `if`. Three shapes are so common in kernels that they are worth a rule:
 *
 * - `if (k != i) { ... }` in a loop over all k, where a thing is not compared with itself. The way is taken for all lanes but one in a round, and what it reads
 *   there may be read for k == i too, if the program is known to have read the same place before: a kernel has read what thing i is before it comes to such a loop
 *   (allowed()). Without that nothing is read early: a place that nobody has read may be none, and a V3D stops on it.
 * - `if (a) { if (b) { ... } }`, with nothing between that costs much: one `if` for both.
 * - length() of OpenCL asks whether a sum of squares was too large, and if not, whether it was too small, and nearly none is either. What is done for all others
 *   goes in front, and one `if` asks both. */
#include "compiler/nir/nir_builder.h"
#include "pipeline.h"
#include "ahead.h"

enum { MOST_AHEAD = 32, CHEAP = 3, MOST_DEEP = 8, MOST_READS = 256 };

/* Whether `s` with `from` in the place of `to` is `t` */
static bool
same_with(nir_scalar s, nir_scalar t, nir_scalar from, nir_scalar to, unsigned deep)
{
	if (nir_scalar_equal(s, t) || (nir_scalar_equal(s, from) && nir_scalar_equal(t, to)))
		return true;
	if (nir_scalar_is_const(s) && nir_scalar_is_const(t))
		return s.def->bit_size == t.def->bit_size && nir_scalar_as_uint(s) == nir_scalar_as_uint(t);
	if (deep == MOST_DEEP || !nir_scalar_is_alu(s) || !nir_scalar_is_alu(t) || s.def->num_components != 1 || t.def->num_components != 1
		|| s.def->bit_size != t.def->bit_size || nir_scalar_alu_op(s) != nir_scalar_alu_op(t))
		return false;
	const nir_op_info *op = &nir_op_infos[nir_scalar_alu_op(s)];
	bool same = true, turned = (op->algebraic_properties & NIR_OP_IS_2SRC_COMMUTATIVE) != 0;
	for (unsigned k = 0; k < op->num_inputs; k++) {
		if (op->input_sizes[k] > 1)
			return false;
	}
	for (unsigned k = 0; k < op->num_inputs && same; k++)
		same = same_with(nir_scalar_chase_alu_src(s, k), nir_scalar_chase_alu_src(t, k), from, to, deep + 1);
	for (unsigned k = 0; k < 2 && turned && !same; k++)
		turned = same_with(nir_scalar_chase_alu_src(s, k), nir_scalar_chase_alu_src(t, 1 - k), from, to, deep + 1);
	return same || turned;
}

/* What reads memory, and where the source of its address is. -1: not of that kind */
static int
address_of(const nir_intrinsic_instr *read)
{
	switch (read->intrinsic) {
	case nir_intrinsic_load_ssbo:
		return 1;
	case nir_intrinsic_load_global:
	case nir_intrinsic_load_global_constant:
		return 0;
	default:
		return -1;
	}
}

struct reads {
	nir_intrinsic_instr *read[MOST_READS]; /* all of the function */
	unsigned count;
};

/* Whether a lane for which `one` and `other` are the same number has read this place before it comes to the `if`: then it may be read before it is known that they are not */
static bool
allowed(const nir_intrinsic_instr *read, nir_if *before, nir_scalar one, nir_scalar other, const struct reads *reads)
{
	const int at = address_of(read);
	if (at < 0 || (nir_intrinsic_access(read) & ACCESS_VOLATILE) || read->src[at].ssa->num_components != 1)
		return false;
	nir_block *here = nir_cf_node_as_block(nir_cf_node_prev(&before->cf_node));
	for (unsigned k = 0; k < reads->count; k++) {
		const nir_intrinsic_instr *known = reads->read[k];
		if (known == read || known->intrinsic != read->intrinsic || known->def.bit_size * known->def.num_components < read->def.bit_size * read->def.num_components
			|| known->instr.block == read->instr.block || !nir_block_dominates(known->instr.block, here))
			continue;
		if (at == 1 && !same_with(nir_get_scalar(read->src[0].ssa, 0), nir_get_scalar(known->src[0].ssa, 0), one, one, 0))
			continue;
		const nir_scalar place = nir_get_scalar(read->src[at].ssa, 0), was = nir_get_scalar(known->src[at].ssa, 0);
		if (same_with(place, was, one, other, 0) || same_with(place, was, other, one, 0))
			return true;
	}
	return false;
}

static bool
is_made_elsewhere(nir_src *src, void *block)
{
	return nir_def_block(src->ssa) != block;
}

/* All sources are made elsewhere than in the block: what they were made of has gone already */
static bool
stands_alone(nir_instr *instr, nir_block *block)
{
	return nir_foreach_src(instr, is_made_elsewhere, block);
}

static bool
is_empty(struct exec_list *list)
{
	nir_block *first = nir_cf_node_as_block(exec_node_data(nir_cf_node, exec_list_get_head(list), node));
	return exec_list_is_singular(list) && exec_list_is_empty(&first->instr_list);
}

static bool
is_in_loop(nir_cf_node *node)
{
	for (node = node->parent; node != NULL; node = node->parent) {
		if (node->type == nir_cf_node_loop)
			return true;
	}
	return false;
}

/* `if (k != i)`: the two numbers */
static bool
is_unlike(nir_if *one, nir_scalar number[2])
{
	nir_scalar c = nir_get_scalar(one->condition.ssa, 0);
	bool is_not = false;
	while (nir_scalar_is_alu(c) && nir_scalar_alu_op(c) == nir_op_inot) {
		c = nir_scalar_chase_alu_src(c, 0);
		is_not = !is_not;
	}
	if (!nir_scalar_is_alu(c) || nir_scalar_alu_op(c) != (is_not ? nir_op_ieq : nir_op_ine))
		return false;
	for (unsigned k = 0; k < 2; k++) {
		number[k] = nir_scalar_chase_alu_src(c, k);
		if (nir_scalar_is_const(number[k]) || number[k].def->bit_size != 32)
			return false;
	}
	return true;
}

/* Arithmetic alone, and not more than that much of it */
static bool
is_arithmetic(nir_block *block, unsigned most)
{
	unsigned count = 0;
	nir_foreach_instr(instr, block) {
		if (instr->type == nir_instr_type_alu)
			count++;
		else if (instr->type != nir_instr_type_load_const && instr->type != nir_instr_type_undef && instr->type != nir_instr_type_phi)
			return false;
	}
	return count <= most;
}

/* An `if` with nothing but arithmetic in it, whatever way is taken */
static bool
calculates_only(nir_if *one)
{
	for (nir_block *block = nir_if_first_then_block(one); block != nir_cf_node_cf_tree_next(&one->cf_node); block = nir_block_cf_tree_next(block)) {
		if (!is_arithmetic(block, MOST_AHEAD) || nir_block_ends_in_jump(block) || block->cf_node.parent->type == nir_cf_node_loop)
			return false;
	}
	return true;
}

static bool
unlike_ahead(nir_if *one, const struct reads *reads)
{
	nir_scalar number[2];
	if (!is_empty(&one->else_list) || !is_in_loop(&one->cf_node) || !is_unlike(one, number))
		return false;
	nir_block *from = nir_if_first_then_block(one), *to = nir_cf_node_as_block(nir_cf_node_prev(&one->cf_node));
	nir_cf_node *next = nir_cf_node_next(&from->cf_node);
	/* A question about what was calculated, with more to calculate behind it, as length() has one: the whole of it. (One that is all there is left is for two_in_one()) */
	if (exec_list_is_empty(&from->instr_list) && next != NULL && next->type == nir_cf_node_if && calculates_only(nir_cf_node_as_if(next))) {
		nir_block *behind = nir_cf_node_as_block(nir_cf_node_next(next));
		if (nir_cf_node_next(&behind->cf_node) != NULL) {
			nir_cf_list list;
			nir_cf_extract(&list, nir_before_cf_node(next), nir_after_phis(behind));
			nir_cf_reinsert(&list, nir_before_cf_node(&one->cf_node));
			return true;
		}
	}
	bool reads_there = false;
	unsigned count = 0;
	nir_foreach_instr(instr, from) {
		reads_there |= instr->type == nir_instr_type_intrinsic && allowed(nir_instr_as_intrinsic(instr), one, number[0], number[1], reads);
		count++;
	}
	if (count > MOST_AHEAD || (!reads_there && (next == NULL || next->type != nir_cf_node_if || !is_arithmetic(from, 2 * CHEAP))))
		return false;
	bool went = false, reads_only = true; /* nothing that writes or waits has been left behind */
	nir_foreach_instr_safe(instr, from) {
		bool goes = instr->type == nir_instr_type_load_const || instr->type == nir_instr_type_undef || instr->type == nir_instr_type_alu;
		if (instr->type == nir_instr_type_intrinsic) {
			nir_intrinsic_instr *what = nir_instr_as_intrinsic(instr);
			goes = reads_only && allowed(what, one, number[0], number[1], reads);
			reads_only &= address_of(what) >= 0 || nir_intrinsic_can_reorder(what);
		}
		if (goes && stands_alone(instr, from)) {
			nir_instr_move(nir_after_block(to), instr);
			went = true;
		}
	}
	return went;
}

/* Only phis */
static bool
only_joins(nir_block *block)
{
	nir_instr *last = nir_block_last_instr(block);
	return last == NULL || last->type == nir_instr_type_phi;
}

static void
move_all(nir_block *from, nir_block *to)
{
	nir_foreach_instr_safe(instr, from)
		nir_instr_move(nir_after_block(to), instr);
}

static nir_def *
comes_from(nir_phi_instr *phi, nir_block *way)
{
	return nir_phi_get_src_from_block(phi, way)->src.ssa;
}

/* The phi of that block that this value is, if it is one */
static nir_phi_instr *
joined_in(nir_def *value, nir_block *block)
{
	nir_instr *instr = nir_def_instr(value);
	return instr->type == nir_instr_type_phi && instr->block == block ? nir_instr_as_phi(instr) : NULL;
}

/* if (a) { if (b) { ... } } */
static bool
two_in_one(nir_builder *b, nir_if *one)
{
	nir_block *first = nir_if_first_then_block(one), *before = nir_cf_node_as_block(nir_cf_node_prev(&one->cf_node));
	nir_cf_node *next = nir_cf_node_next(&first->cf_node);
	if (!is_empty(&one->else_list) || next == NULL || next->type != nir_cf_node_if || !is_arithmetic(first, CHEAP))
		return false;
	nir_if *two = nir_cf_node_as_if(next);
	nir_block *joins = nir_cf_node_as_block(nir_cf_node_next(next)), *after = nir_cf_node_as_block(nir_cf_node_next(&one->cf_node));
	if (joins != nir_if_last_then_block(one) || !only_joins(joins) || !is_empty(&two->else_list) || nir_src_is_const(two->condition) || nir_src_is_const(one->condition)
		|| nir_block_ends_in_jump(nir_if_last_then_block(two)))
		return false;
	move_all(first, before);
	b->cursor = nir_after_block(before);
	nir_def *a = one->condition.ssa, *both = nir_iand(b, a, two->condition.ssa);
	/* Who took the first way alone goes the other way now: what he brought along has to come from there */
	nir_block *way = nir_if_last_then_block(one), *other = nir_if_last_else_block(one), *not_two = nir_if_last_else_block(two);
	nir_foreach_phi(phi, after) {
		nir_def *brings = comes_from(phi, way), *had = comes_from(phi, other);
		nir_phi_instr *inner = joined_in(brings, joins);
		if (inner != NULL)
			brings = comes_from(inner, not_two);
		if (brings != had)
			nir_src_rewrite(&nir_phi_get_src_from_block(phi, other)->src, nir_bcsel(b, a, brings, had));
	}
	nir_src_rewrite(&one->condition, both);
	b->cursor = nir_before_block(first);
	nir_src_rewrite(&two->condition, nir_imm_true(b));
	return true;
}

static bool
is_bits(nir_scalar s, uint32_t bits)
{
	return nir_scalar_is_const(s) && s.def->bit_size == 32 && nir_scalar_as_uint(s) == bits;
}

/* Is it infinite? As ieq(iand(x, 0x7fffffff), 0x7f800000) */
static bool
asks_for_infinite(nir_scalar c)
{
	if (!nir_scalar_is_alu(c) || nir_scalar_alu_op(c) != nir_op_ieq)
		return false;
	const nir_scalar a = nir_scalar_chase_alu_src(c, 0), b = nir_scalar_chase_alu_src(c, 1);
	return is_bits(a, 0x7f800000) || is_bits(b, 0x7f800000);
}

/* Is it smaller than a number that next to none is smaller than? `*is_not`: the question is turned round */
static bool
asks_for_tiny(nir_scalar c, bool *is_not)
{
	for (*is_not = false; nir_scalar_is_alu(c) && nir_scalar_alu_op(c) == nir_op_inot; *is_not = !*is_not)
		c = nir_scalar_chase_alu_src(c, 0);
	if (!nir_scalar_is_alu(c) || nir_scalar_alu_op(c) != nir_op_flt)
		return false;
	const nir_scalar than = nir_scalar_chase_alu_src(c, 1);
	return nir_scalar_is_const(than) && than.def->bit_size == 32 && nir_scalar_as_float(than) > 0 && nir_scalar_as_float(than) < 1e-18;
}

/* if (infinite) { X } else { if (tiny) { Y } else { usual } }: the usual goes in front, and if (infinite or tiny) { if (infinite) { X } else { Y } } comes after it */
static bool
usual_ahead(nir_builder *b, nir_if *one)
{
	nir_block *first = nir_if_first_else_block(one), *before = nir_cf_node_as_block(nir_cf_node_prev(&one->cf_node)), *after = nir_cf_node_as_block(nir_cf_node_next(&one->cf_node));
	nir_cf_node *next = nir_cf_node_next(&first->cf_node);
	if (!asks_for_infinite(nir_get_scalar(one->condition.ssa, 0)) || next == NULL || next->type != nir_cf_node_if || !is_arithmetic(first, 2 * CHEAP)
		|| !exec_list_is_singular(&one->then_list) || !is_arithmetic(nir_if_first_then_block(one), MOST_AHEAD))
		return false;
	nir_if *two = nir_cf_node_as_if(next);
	nir_block *joins = nir_cf_node_as_block(nir_cf_node_next(next));
	bool is_not;
	if (joins != nir_if_last_else_block(one) || !only_joins(joins) || !asks_for_tiny(nir_get_scalar(two->condition.ssa, 0), &is_not)
		|| !exec_list_is_singular(&two->then_list) || !exec_list_is_singular(&two->else_list))
		return false;
	nir_block *usual = is_not ? nir_if_first_then_block(two) : nir_if_first_else_block(two), *tiny = is_not ? nir_if_first_else_block(two) : nir_if_first_then_block(two);
	if (!is_arithmetic(usual, 2 * CHEAP) || !is_arithmetic(tiny, MOST_AHEAD))
		return false;
	move_all(first, before);
	move_all(usual, before);
	/* What comes out goes through registers of NIR, which its own pass makes phis of again */
	nir_block *infinite = nir_if_first_then_block(one);
	nir_foreach_phi_safe(phi, after) {
		nir_def *brings = comes_from(phi, joins), *for_infinite = comes_from(phi, infinite), *for_tiny = brings;
		nir_phi_instr *inner = joined_in(brings, joins);
		if (inner != NULL) {
			brings = comes_from(inner, usual);
			for_tiny = comes_from(inner, tiny);
		}
		nir_def *kept = nir_decl_reg(b, phi->def.num_components, phi->def.bit_size, 0);
		b->cursor = nir_after_block(before);
		nir_store_reg(b, brings, kept);
		b->cursor = nir_after_block(infinite);
		nir_store_reg(b, for_infinite, kept);
		b->cursor = nir_after_block(tiny);
		nir_store_reg(b, for_tiny, kept);
		b->cursor = nir_after_phis(after);
		nir_def_rewrite_uses(&phi->def, nir_load_reg(b, kept));
		nir_instr_remove(&phi->instr);
	}
	b->cursor = nir_after_block(before);
	nir_def *is_infinite = one->condition.ssa, *is_tiny = is_not ? nir_inot(b, two->condition.ssa) : two->condition.ssa;
	nir_def *either = nir_ior(b, is_infinite, is_tiny);
	b->cursor = nir_before_cf_node(&two->cf_node);
	nir_src_rewrite(&two->condition, nir_imm_bool(b, !is_not));
	nir_cf_list list;
	nir_cf_extract(&list, nir_before_cf_node(&one->cf_node), nir_after_cf_node(&one->cf_node));
	b->cursor = nir_after_instr(nir_def_instr(either)); /* what comes behind the `if` is of the same block now */
	nir_if *asks = nir_push_if(b, either);
	asks->control = nir_selection_control_dont_flatten; /* Mesa would calculate all three ways each time, with a square root for each */
	nir_cf_reinsert(&list, b->cursor);
	nir_pop_if(b, asks);
	return true;
}

static nir_if *
find(struct exec_list *list, bool (*does)(nir_builder *, nir_if *, const struct reads *), nir_builder *b, const struct reads *reads)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		nir_if *found = NULL;
		if (node->type == nir_cf_node_loop) {
			found = find(&nir_cf_node_as_loop(node)->body, does, b, reads);
		} else if (node->type == nir_cf_node_if) {
			nir_if *one = nir_cf_node_as_if(node);
			found = does(b, one, reads) ? one : find(&one->then_list, does, b, reads);
			if (found == NULL)
				found = find(&one->else_list, does, b, reads);
		}
		if (found != NULL)
			return found;
	}
	return NULL;
}

static bool
any(nir_builder *b, nir_if *one, const struct reads *reads)
{
	return unlike_ahead(one, reads) || two_in_one(b, one) || usual_ahead(b, one);
}

bool
goes_ahead(nir_function_impl *impl)
{
	struct reads *reads = malloc(sizeof(*reads));
	if (reads == NULL)
		return false;
	reads->count = 0;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_intrinsic && address_of(nir_instr_as_intrinsic(instr)) >= 0 && reads->count < MOST_READS)
				reads->read[reads->count++] = nir_instr_as_intrinsic(instr);
		}
	}
	nir_metadata_require(impl, nir_metadata_dominance);
	nir_builder b = nir_builder_create(impl);
	/* One at a time: the others are found again after the copy was cleaned */
	const bool found = find(&impl->body, any, &b, reads) != NULL;
	free(reads);
	if (found)
		nir_lower_reg_intrinsics_to_ssa_impl(impl);
	return nir_progress(found, impl, nir_metadata_none);
}

/* What a loop reads of a buffer behind a bounds check, `if (0 <= x && x < width) v = b[x];`, is read without the branch: a lane for which it does not hold reads the
 * buffer's first bytes, and then takes what it would have had without. The branch costs more than that, and the check nearly always holds. `beyond` gets how many bytes
 * have to be there for that. */
static bool
is_short_read(nir_block *block, uint32_t optional)
{
	unsigned reads = 0, others = 0;
	nir_foreach_instr(instr, block) {
		if (instr->type == nir_instr_type_load_const || instr->type == nir_instr_type_undef)
			continue;
		if (instr->type == nir_instr_type_alu) {
			others += nir_instr_as_alu(instr)->op != nir_op_mov && !nir_op_is_vec(nir_instr_as_alu(instr)->op);
			continue;
		}
		nir_intrinsic_instr *read = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
		if (read != NULL && read->intrinsic == nir_intrinsic_load_ubo && (nir_intrinsic_access(read) & ACCESS_CAN_SPECULATE))
			continue;
		if (read == NULL || read->intrinsic != nir_intrinsic_load_ssbo || (nir_intrinsic_access(read) & ACCESS_VOLATILE) || !nir_src_is_const(read->src[0])
		    || read->def.bit_size * read->def.num_components > 128 || nir_src_as_uint(read->src[0]) >= V3DC_PLACES || (optional >> nir_src_as_uint(read->src[0]) & 1) != 0)
			return false;
		reads++;
	}
	return reads != 0 && reads <= 2 && others <= 24;
}

bool
reads_without_branches(nir_shader *s, uint32_t optional, struct v3dc_ahead *beyond)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool progress = false;
	nir_foreach_block_safe(block, impl) {
		nir_if *branch = nir_block_get_following_if(block);
		if (branch == NULL || !is_in_loop(&branch->cf_node))
			continue;
		nir_block *then = nir_if_first_then_block(branch), *other = nir_if_first_else_block(branch);
		if (then != nir_if_last_then_block(branch) || other != nir_if_last_else_block(branch) || !exec_list_is_empty(&other->instr_list) || !is_short_read(then, optional))
			continue;
		nir_foreach_instr_safe(instr, then) {
			nir_instr_move(nir_after_block(block), instr);
			nir_intrinsic_instr *read = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (read == NULL || read->intrinsic != nir_intrinsic_load_ssbo)
				continue;
			const uint32_t buffer = nir_src_as_uint(read->src[0]);
			beyond->buffers |= 1u << buffer;
			beyond->ends[buffer] = MAX2(beyond->ends[buffer], (uint16_t)(read->def.num_components * read->def.bit_size / 8));
			nir_builder b = nir_builder_at(nir_before_instr(instr));
			nir_src_rewrite(&read->src[1], nir_bcsel(&b, branch->condition.ssa, read->src[1].ssa, nir_imm_int(&b, 0)));
		}
		progress = true;
	}
	return nir_progress(progress, impl, nir_metadata_none);
}
