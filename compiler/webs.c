// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* webs.c: values that go around loops and through branches, and are always the same one.
 *
 * Mesa makes loops and ifs of a function's jumps (nir_lower_goto_ifs()). What a loop's body leaves as it was, a ray's direction for one, then goes through a phi
 * wherever two ways meet, and some of these phis read each other in a circle: each is a value of its own for nir_opt_remove_phis(), which looks at one at a time.
 * A register and one or two moves in each round are what that costs, and a path tracer's loop may have twelve such values.
 *
 * So all that a phi can be is followed back here, through phis, choices and moves, until something else is found. If that is one value alone, or nothing beside it,
 * then so is the phi, on one condition: the value is made before each of the phis passed on the way, whatever way the program takes ("dominates"). Without it one of
 * them could still hold what the value was a round before: a loop's first phi does, for a value that the loop makes. With it none can: whoever comes to the value again
 * has to come by the phi again too, before he can read it. */
#include "compiler/nir/nir_builder.h"
#include "ahead.h"
#include "webs.h"

/* A switch of many cases that go on into each other has as many phis in each of as many blocks, and nothing is found there by trying all of them with all others */
enum { MOST_COMPARED = 200000000 };
enum { MOST = 256 }; /* values of a web that are looked at: beyond them it is left as it is */

struct web {
	nir_scalar seen[MOST];
	unsigned count;
	uint64_t left;  /* so many more may be compared, of all in one shader */
};

static bool
goes_through(nir_scalar s)
{
	return nir_def_instr(s.def)->type == nir_instr_type_phi || (nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == nir_op_bcsel);
}

static bool
is_known(const struct web *w, nir_scalar s)
{
	for (unsigned k = 0; k < w->count; k++) {
		if (nir_scalar_equal(w->seen[k], s))
			return true;
	}
	return false;
}

/* What a phi or a choice can be: false, the web has too many values or a second one comes into it */
static bool
comes_in(struct web *w, nir_scalar one, nir_scalar *value, bool *found)
{
	if (goes_through(one)) {
		w->left -= MIN2(w->left, w->count);
		if (is_known(w, one))
			return true;
		if (w->count >= MOST || w->left < w->count) {
			w->left = w->count >= MOST ? w->left : 0;
			return false;
		}
		w->seen[w->count++] = one;
	} else if (nir_def_instr(one.def)->type != nir_instr_type_undef) {
		if (*found && !nir_scalar_equal(one, *value))
			return false;
		*value = one;
		*found = true;
	}
	return true;
}

/* The one value that comes into the web of a phi. False: there are several, or it is made too late. `*nothing`: none does */
static bool
only_value(nir_phi_instr *phi, struct web *w, nir_scalar *value, bool *nothing)
{
	bool found = false;
	w->count = 0;
	w->seen[w->count++] = nir_get_scalar(&phi->def, 0);
	for (unsigned next = 0; next < w->count; next++) {
		const nir_scalar s = w->seen[next];
		if (nir_scalar_is_alu(s)) {
			if (!comes_in(w, nir_scalar_chase_alu_src(s, 1), value, &found) || !comes_in(w, nir_scalar_chase_alu_src(s, 2), value, &found))
				return false;
			continue;
		}
		nir_foreach_phi_src(src, nir_def_as_phi(s.def)) {
			if (!comes_in(w, nir_scalar_resolved(src->src.ssa, s.comp), value, &found))
				return false;
		}
	}
	*nothing = !found;
	if (!found)
		return true;
	for (unsigned k = 0; k < w->count; k++) {
		nir_block *made = nir_def_block(value->def), *read = nir_def_block(w->seen[k].def);
		if (!nir_block_dominates(made, read) || (made == read && !nir_scalar_is_alu(w->seen[k])))
			return false;
	}
	return true;
}

static bool
webs(nir_function_impl *impl, struct web *w)
{
	bool progress = false;
	nir_metadata_require(impl, nir_metadata_dominance);
	nir_builder b = nir_builder_create(impl);
	nir_foreach_block(block, impl) {
		nir_foreach_phi_safe(phi, block) {
			nir_scalar value;
			bool nothing;
			if (phi->def.num_components != 1 || !only_value(phi, w, &value, &nothing))
				continue;
			b.cursor = nir_after_phis(block);
			nir_def *is = nothing ? nir_undef(&b, 1, phi->def.bit_size) : nir_mov_scalar(&b, value);
			nir_def_rewrite_uses(&phi->def, is);
			nir_instr_remove(&phi->instr);
			progress = true;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* Whether `less` is, wherever both can be read, either nothing at all or the same as `more`. The pairs in `on` are taken for it already: they are those that led here, and
 * what they say then holds from one step of the program to the next. Three steps there are:
 * - both are phis of one block: they change together, and each pair of what comes in from the same side has to be one;
 * - `less` is a phi and `more` was made before its block, whatever way the program took: then it is as it was on each side that `less` comes from;
 * - the other way round. */
struct pairs {
	nir_def *more[MOST], *less[MOST];
	unsigned count;
	uint64_t left;  /* so many more may be compared, of all in one shader */
};

static nir_phi_instr *
a_phi(nir_def *def)
{
	return nir_def_instr(def)->type == nir_instr_type_phi ? nir_def_as_phi(def) : NULL;
}

static bool
made_before(nir_def *def, nir_block *block)
{
	return nir_def_block(def) != block && nir_block_dominates(nir_def_block(def), block);
}

static bool
covers(nir_def *more, nir_def *less, struct pairs *on)
{
	if (more == less || nir_def_instr(less)->type == nir_instr_type_undef)
		return true;
	if (on->left < on->count) { /* then what may be one stays two */
		on->left = 0;
		return false;
	}
	on->left -= on->count;
	for (unsigned k = 0; k < on->count; k++) {
		if (on->more[k] == more && on->less[k] == less)
			return true;
	}
	nir_phi_instr *m = a_phi(more), *l = a_phi(less);
	const bool together = m != NULL && l != NULL && nir_def_block(more) == nir_def_block(less);
	if (on->count == MOST || (!together && !(l != NULL && made_before(more, nir_def_block(less))) && !(m != NULL && made_before(less, nir_def_block(more)))))
		return false;
	on->more[on->count] = more;
	on->less[on->count++] = less;
	if (!together && l != NULL && made_before(more, nir_def_block(less))) {
		nir_foreach_phi_src(src, l) {
			if (!covers(more, src->src.ssa, on))
				return false;
		}
		return true;
	}
	nir_foreach_phi_src(src, m) {
		if (!together && !covers(src->src.ssa, less, on))
			return false;
		if (!together)
			continue;
		nir_foreach_phi_src(other, l) {
			if (other->pred == src->pred && !covers(src->src.ssa, other->src.ssa, on))
				return false;
		}
	}
	return true;
}

/* A phi that another value covers is that value. The ways out of a loop and those into its next round carry the same values through the same blocks, each with nothing where
 * the other one goes: as phis beside each other they are one, and what a branch only passes on is what it was before the branch. */
static bool
gaps(nir_function_impl *impl, struct pairs *on)
{
	enum { MOST_BESIDE = 128 };
	bool progress = false;
	nir_metadata_require(impl, nir_metadata_dominance);
	nir_foreach_block(block, impl) {
		unsigned beside = 0;
		nir_foreach_phi(phi, block)
			beside++;
		nir_foreach_phi_safe(less, block) {
			nir_def *is = NULL;
			nir_foreach_phi_src(src, less) {
				on->count = 0;
				if (is == NULL && nir_def_instr(src->src.ssa)->type != nir_instr_type_undef && made_before(src->src.ssa, block) && covers(src->src.ssa, &less->def, on))
					is = src->src.ssa;
			}
			nir_foreach_phi(more, block) {
				if (is != NULL || beside > MOST_BESIDE)
					break;
				on->count = 0;
				if (more != less && more->def.bit_size == less->def.bit_size && more->def.num_components == less->def.num_components
				    && covers(&more->def, &less->def, on))
					is = &more->def;
			}
			if (is != NULL) {
				nir_def_rewrite_uses(&less->def, is);
				nir_instr_remove(&less->instr);
				progress = true;
			}
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* A web of phis that only constants come into, compared with a constant: the answer is known where each of them is, so it is a web of its own, of truths. The number is
 * then mostly not needed any more: LLVM gives each way out of a loop's body one, and asks at the end which it was. */
static bool
is_of_constants(nir_def *def, struct web *w)
{
	w->count = 0;
	w->seen[w->count++] = nir_get_scalar(def, 0);
	for (unsigned next = 0; next < w->count; next++) {
		nir_foreach_phi_src(src, nir_def_as_phi(w->seen[next].def)) {
			const nir_scalar one = nir_get_scalar(src->src.ssa, 0);
			switch (nir_def_instr(one.def)->type) {
			case nir_instr_type_load_const: case nir_instr_type_undef:
				break;
			case nir_instr_type_phi:
				if (!is_known(w, one)) {
					if (w->count == 32)
						return false;
					w->seen[w->count++] = one;
				}
				break;
			default:
				return false;
			}
		}
	}
	return true;
}

/* Whether nothing but one or two questions reads a number. With more of them, as behind a `switch`, one number is shorter than a truth for each. */
static bool
is_only_asked(nir_def *def)
{
	unsigned asked = 0;
	nir_foreach_use_including_if(use, def) {
		if (nir_src_is_if(use) || nir_src_use_instr(use)->type != nir_instr_type_alu || nir_instr_as_alu(nir_src_use_instr(use))->def.bit_size != 1 || ++asked > 2)
			return false;
	}
	return true;
}

static nir_def *
compared(nir_builder *b, nir_op op, nir_def *x, nir_def *with, bool first)
{
	return first ? nir_build_alu2(b, op, x, with) : nir_build_alu2(b, op, with, x);
}

static bool
constants(nir_function_impl *impl, struct web *w)
{
	bool progress = false;
	nir_builder b = nir_builder_create(impl);
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			if (instr->type != nir_instr_type_alu)
				continue;
			nir_alu_instr *alu = nir_instr_as_alu(instr);
			switch (alu->op) {
			case nir_op_ieq: case nir_op_ine: case nir_op_ilt: case nir_op_ige: case nir_op_ult: case nir_op_uge:
				break;
			default:
				continue;
			}
			if (alu->def.num_components != 1)
				continue;
			const nir_scalar x = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), 0), y = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), 1);
			const bool first = nir_scalar_is_const(y);
			const nir_scalar asked = first ? x : y, with = first ? y : x;
			if (!nir_scalar_is_const(with) || nir_def_instr(asked.def)->type != nir_instr_type_phi || asked.def->num_components != 1 || !is_only_asked(asked.def)
			    || !is_of_constants(asked.def, w))
				continue;
			/* first all phis, then what comes into them: they can read each other */
			nir_phi_instr *made[32];
			for (unsigned k = 0; k < w->count; k++) {
				made[k] = nir_phi_instr_create(b.shader);
				nir_def_init(&made[k]->instr, &made[k]->def, 1, 1);
			}
			for (unsigned k = 0; k < w->count; k++) {
				nir_foreach_phi_src(src, nir_def_as_phi(w->seen[k].def)) {
					nir_def *is = NULL;
					for (unsigned n = 0; n < w->count; n++) {
						if (w->seen[n].def == src->src.ssa)
							is = &made[n]->def;
					}
					b.cursor = nir_after_block_before_jump(src->pred);
					if (is == NULL && nir_src_is_undef(src->src))
						is = nir_undef(&b, 1, 1);
					else if (is == NULL)
						is = compared(&b, alu->op, src->src.ssa, nir_imm_intN_t(&b, nir_scalar_as_int(with), with.def->bit_size), first);
					nir_phi_instr_add_src(made[k], src->pred, is);
				}
			}
			for (unsigned k = 0; k < w->count; k++)
				nir_instr_insert(nir_before_block(nir_def_block(w->seen[k].def)), &made[k]->instr);
			nir_def_replace(&alu->def, &made[0]->def);
			progress = true;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* What a truth is wherever another one, `c`, is `when`: 0, 1, or -1 if that is not known */
static int
known_when(nir_def *x, nir_def *c, bool when, unsigned depth)
{
	if (x == c)
		return when;
	if (nir_def_instr(x)->type == nir_instr_type_load_const)
		return nir_def_as_load_const(x)->value[0].b;
	nir_phi_instr *a = a_phi(x), *b = a_phi(c);
	if (depth == 0 || a == NULL || b == NULL || nir_def_block(x) != nir_def_block(c))
		return -1;
	int all = -1;
	nir_foreach_phi_src(src, a) {
		nir_foreach_phi_src(other, b) {
			if (other->pred != src->pred || (nir_src_is_const(other->src) && nir_src_as_bool(other->src) != when))
				continue;
			const int one = known_when(src->src.ssa, other->src.ssa, when, depth - 1);
			if (one < 0 || (all >= 0 && all != one))
				return -1;
			all = one;
		}
	}
	return all;
}

/* The `if` in whose end a block's phis are. NULL: there is none */
static nir_if *
if_before(nir_block *block)
{
	nir_cf_node *before = nir_cf_node_prev(&block->cf_node);
	return before != NULL && before->type == nir_cf_node_if ? nir_cf_node_as_if(before) : NULL;
}

/* Whether a truth is in a register anyway: a phi's is, and one that is read by more than an `if` */
static bool
is_kept(nir_def *c)
{
	return a_phi(c) != NULL || !list_is_singular(&c->uses);
}

/* A truth that is known on both sides of an `if` is the condition itself, or its opposite: LLVM's and Mesa's ways out of a loop's body ask twice where it goes on */
static bool
asked_twice(nir_function_impl *impl)
{
	bool progress = false;
	nir_builder b = nir_builder_create(impl);
	nir_foreach_block(block, impl) {
		nir_if *nif = if_before(block);
		if (nif == NULL)
			continue;
		nir_def *c = nif->condition.ssa;
		nir_foreach_phi_safe(phi, block) {
			if (phi->def.bit_size != 1 || phi->def.num_components != 1 || exec_list_length(&phi->srcs) != 2)
				continue;
			int is[2] = { -1, -1 };
			nir_foreach_phi_src(src, phi) {
				const bool then = src->pred == nir_if_last_then_block(nif);
				is[then] = known_when(src->src.ssa, c, then, 8);
			}
			/* A condition that is only asked is a flag; one that is kept takes a register and more steps than the phi */
			if (is[0] < 0 || is[1] < 0 || (is[0] != is[1] && !is_kept(c)))
				continue;
			b.cursor = nir_after_phis(block);
			nir_def_replace(&phi->def, is[0] == is[1] ? nir_imm_bool(&b, is[0]) : is[1] ? c : nir_inot(&b, c));
			progress = true;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* Where a value is read: a phi reads at the end of the block that it comes from */
static nir_block *
read_in(nir_src *use)
{
	if (nir_src_is_if(use))
		return nir_cf_node_as_block(nir_cf_node_prev(&nir_src_use_if(use)->cf_node));
	nir_instr *by = nir_src_use_instr(use);
	if (by->type == nir_instr_type_phi) {
		nir_foreach_phi_src(one, nir_instr_as_phi(by)) {
			if (&one->src == use)
				return one->pred;
		}
	}
	return by->block;
}

/* What a phi behind an `if` is where it is read, if that is on one side of a second `if` with the same condition: what was chosen on that side of the first. NULL: unknown */
static nir_def *
chosen_for(nir_phi_instr *phi, nir_if *first, nir_block *at)
{
	nir_foreach_use_including_if(cond, first->condition.ssa) {
		if (!nir_src_is_if(cond) || nir_src_use_if(cond) == first)
			continue;
		nir_if *second = nir_src_use_if(cond);
		if (!nir_block_dominates(phi->instr.block, nir_cf_node_as_block(nir_cf_node_prev(&second->cf_node))))
			continue;
		nir_foreach_phi_src(src, phi) {
			nir_block *side = src->pred == nir_if_last_then_block(first) ? nir_if_first_then_block(second) : nir_if_first_else_block(second);
			if (nir_block_dominates(side, at) && src->src.ssa != &phi->def && nir_block_dominates(nir_def_block(src->src.ssa), side))
				return src->src.ssa;
		}
	}
	return NULL;
}

/* A phi that is read nowhere else goes away. One that is still needed stays: what it was chosen from would only be kept beside it. */
static bool
chosen(nir_function_impl *impl)
{
	bool progress = false;
	nir_metadata_require(impl, nir_metadata_dominance);
	nir_foreach_block(block, impl) {
		nir_if *first = if_before(block);
		if (first == NULL)
			continue;
		nir_foreach_phi_safe(phi, block) {
			bool all = true;
			nir_foreach_use_including_if(use, &phi->def)
				all = all && chosen_for(phi, first, read_in(use)) != NULL;
			if (!all || nir_def_is_unused(&phi->def))
				continue;
			nir_foreach_use_including_if_safe(use, &phi->def)
				nir_src_rewrite(use, chosen_for(phi, first, read_in(use)));
			nir_instr_remove(&phi->instr);
			progress = true;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* Whether a float is one that the GPU worked out: what comes out of an addition or a product is no denormal number, and no NaN of the kind that an addition changes */
static bool
is_worked_out(nir_scalar s, unsigned depth)
{
	if (!nir_scalar_is_alu(s) || depth == 0)
		return false;
	switch (nir_scalar_alu_op(s)) {
	case nir_op_fadd: case nir_op_fmul:
		return true;
	case nir_op_fmin: case nir_op_fmax:
		return is_worked_out(nir_scalar_chase_alu_src(s, 0), depth - 1) && is_worked_out(nir_scalar_chase_alu_src(s, 1), depth - 1);
	default:
		return false;
	}
}

/* Whether nobody can tell from what is made of a float whether it was 0 or -0 */
static bool
takes_any_zero(nir_def *def, unsigned *looks)
{
	nir_foreach_use_including_if(use, def) {
		if ((*looks)-- == 0)
			return false;
		if (nir_src_is_if(use) || nir_src_use_instr(use)->type != nir_instr_type_alu)
			return false;
		nir_alu_instr *alu = nir_instr_as_alu(nir_src_use_instr(use));
		switch (alu->op) {
		case nir_op_flt: case nir_op_fge: case nir_op_feq: case nir_op_fneu: case nir_op_f2i32: case nir_op_f2u32:
			break;
		case nir_op_fmin: case nir_op_fmax: case nir_op_fadd: case nir_op_fmul: case nir_op_fneg: case nir_op_mov:
			if (!takes_any_zero(&alu->def, looks))
				return false;
			break;
		default:
			return false;
		}
	}
	return true;
}

/* x + 0, which Apple's OpenCL puts behind each least and greatest of two: it makes 0 of -0 and of denormal numbers, and is x where that cannot be seen */
static bool
zeros(nir_builder *b, nir_alu_instr *alu, UNUSED void *data)
{
	if (alu->op != nir_op_fadd || alu->def.num_components != 1 || alu->def.bit_size != 32)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		const nir_scalar zero = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), k), x = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), 1 - k);
		unsigned looks = 100;
		if (!nir_scalar_is_const(zero) || nir_scalar_as_uint(zero) << 1 << 32 != 0 || !is_worked_out(x, 6) || !takes_any_zero(&alu->def, &looks))
			continue;
		b->cursor = nir_before_instr(&alu->instr);
		nir_def_replace(&alu->def, nir_mov_scalar(b, x));
		return true;
	}
	return false;
}

bool
one_value_webs(nir_shader *shader)
{
	/* What is done to the copy before anything is found would only stand in the way of Mesa's own passes, which know vectors: a program without such webs stays as it is */
	nir_shader *s = nir_shader_clone(NULL, shader);
	const bool ahead = shader->info.stage == MESA_SHADER_COMPUTE;
	bool found = false;
	struct web *w = malloc(sizeof(*w));
	struct pairs *on = malloc(sizeof(*on));
	if (w != NULL && on != NULL)
		w->left = on->left = MOST_COMPARED;
	for (bool progress = s != NULL && w != NULL && on != NULL; progress;) {
		progress = false;
		NIR_PASS(_, s, nir_lower_alu_to_scalar, NULL, NULL);
		NIR_PASS(_, s, nir_lower_all_phis_to_scalar);
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_constant_folding);
		NIR_PASS(progress, s, nir_opt_dead_cf);
		NIR_PASS(progress, s, nir_opt_remove_phis);
		NIR_PASS(_, s, nir_opt_cse);
		NIR_PASS(_, s, nir_opt_dce);
		bool more = false;
		nir_foreach_function_impl(impl, s) {
			more |= webs(impl, w);
			more |= gaps(impl, on);
			more |= constants(impl, w);
			more |= asked_twice(impl);
			more |= chosen(impl);
			more |= ahead && goes_ahead(impl);
		}
		found |= more;
		progress |= more;
	}
	if (s != NULL)
		NIR_PASS(found, s, nir_shader_alu_pass, zeros, nir_metadata_control_flow, NULL);
	free(on);
	free(w);
	if (found)
		nir_shader_replace(shader, s);
	else
		ralloc_free(s);
	return found;
}
