// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* trips.c: how many rounds a loop has, by trying.
 *
 * Mesa finds that out from the form of a loop: a counter, what is added to it, a limit. A counter of 16 bits that is made longer for the comparison, one that two numbers follow, or a
 * step that is no addition have other forms, and then a loop stays a loop though all is known that decides on its end, as the arguments of a second program are. So its numbers are
 * calculated here round for round, those alone that depend on nothing but constants and the round, until a way out is taken. In place of what was asked there the loop then counts
 * its rounds, in the form that Mesa knows.
 *
 * Whole numbers and truth values only: with them there is no question of how a GPU rounds. A way out that depends on more stays as it is: the loop has at most so many rounds then. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "util/hash_table.h"
#include "trips.h"

enum { MOST_ROUNDS = 130, MOST_PHIS = 64, MOST_EXITS = 8, MOST_WORK = 60000 };

struct number { nir_const_value v; };

struct trial {
	void *mem;
	struct hash_table *known;       /* nir_def: struct number */
	unsigned work;
};

static bool
number_of(struct trial *t, nir_def *def, unsigned c, nir_const_value *v)
{
	if (nir_def_is_const(def)) {
		*v = nir_def_as_load_const(def)->value[c];
		return true;
	}
	const struct hash_entry *e = _mesa_hash_table_search(t->known, def);
	if (e == NULL)
		return false;
	*v = ((const struct number *)e->data)->v;
	return true;
}

static void
is_now(struct trial *t, nir_def *def, const nir_const_value *v)
{
	struct hash_entry *e = _mesa_hash_table_search(t->known, def);
	if (v == NULL) {
		if (e != NULL)
			_mesa_hash_table_remove(t->known, e);
		return;
	}
	struct number *n = e != NULL ? e->data : ralloc(t->mem, struct number);
	n->v = *v;
	if (e == NULL)
		_mesa_hash_table_insert(t->known, def, n);
}

static bool
is_whole(nir_alu_type type)
{
	return nir_alu_type_get_base_type(type) != nir_type_float;
}

static void
calculate(struct trial *t, nir_alu_instr *alu, unsigned mode)
{
	const nir_op_info *info = &nir_op_infos[alu->op];
	nir_const_value of[NIR_ALU_MAX_INPUTS][NIR_MAX_VEC_COMPONENTS], *in[NIR_ALU_MAX_INPUTS], out[NIR_MAX_VEC_COMPONENTS] = { 0 };
	if (alu->def.num_components != 1 || !is_whole(info->output_type))
		return;
	unsigned bits = nir_alu_type_get_type_size(info->output_type) == 0 ? alu->def.bit_size : 0;
	bool all = true;
	for (unsigned i = 0; i < info->num_inputs && all; i++) {
		all = is_whole(info->input_types[i]) && info->input_sizes[i] <= 1 && number_of(t, alu->src[i].src.ssa, alu->src[i].swizzle[0], &of[i][0]);
		in[i] = of[i];
		if (nir_alu_type_get_type_size(info->input_types[i]) == 0)
			bits = nir_src_bit_size(alu->src[i].src);
	}
	if (all)
		nir_eval_const_opcode(alu->op, out, NULL, 1, bits, in, mode);
	is_now(t, &alu->def, all ? out : NULL);
}

/* The branch of a block at the end of which the loop is left, without anything else in the way: 0 the first one, 1 the other one, -1 neither */
static int
leaves(nir_if *nif)
{
	nir_block *then = nir_if_last_then_block(nif), *other = nir_if_last_else_block(nif);
	const bool a = nir_block_ends_in_break(then), b = nir_block_ends_in_break(other);
	return a && !b ? 0 : b && !a ? 1 : -1;
}

struct way_out {
	nir_if *nif;
	int branch;
	bool known;     /* in every round so far */
};

/* The round in which it is left, counted from 0, and by which of `ways`. False: that is not known, or takes too many */
static bool
try_loop(struct trial *t, nir_loop *loop, nir_phi_instr **phis, unsigned count, struct way_out *ways, unsigned *exits, unsigned *round, unsigned *which, unsigned mode)
{
	nir_block *before = nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node));
	for (unsigned k = 0; k < count; k++) {
		nir_const_value v;
		nir_phi_src *first = nir_phi_get_src_from_block(phis[k], before);
		is_now(t, &phis[k]->def, phis[k]->def.num_components == 1 && number_of(t, first->src.ssa, 0, &v) ? &v : NULL);
	}
	nir_block *last = nir_loop_last_block(loop);
	*exits = 0;
	for (*round = 0; *round < MOST_ROUNDS; (*round)++) {
		unsigned at = 0;
		foreach_list_typed(nir_cf_node, node, node, &loop->body) {
			if (node->type == nir_cf_node_block) {
				nir_foreach_instr(instr, nir_cf_node_as_block(node)) {
					if (instr->type == nir_instr_type_alu)
						calculate(t, nir_instr_as_alu(instr), mode);
					if (t->work++ > MOST_WORK)
						return false;
				}
			} else if (node->type == nir_cf_node_if) {
				nir_if *nif = nir_cf_node_as_if(node);
				const int branch = leaves(nif);
				nir_const_value v;
				if (branch < 0)
					continue;
				if (at == MOST_EXITS)
					return false;
				const bool known = number_of(t, nif->condition.ssa, 0, &v);
				if (*round == 0)
					ways[(*exits)++] = (struct way_out){ nif, branch, known };
				ways[at].known &= known;
				if (known && nir_const_value_as_bool(v, nif->condition.ssa->bit_size) == (branch == 0)) {
					*which = at;
					for (unsigned k = at + 1; k < *exits; k++)
						ways[k].known &= *round > 0;
					return ways[at].known;
				}
				at++;
			}
		}
		nir_const_value next[MOST_PHIS];
		bool there[MOST_PHIS];
		for (unsigned k = 0; k < count; k++)
			there[k] = phis[k]->def.num_components == 1 && number_of(t, nir_phi_get_src_from_block(phis[k], last)->src.ssa, 0, &next[k]);
		for (unsigned k = 0; k < count; k++)
			is_now(t, &phis[k]->def, there[k] ? &next[k] : NULL);
	}
	return false;
}

static bool
count_loop(nir_loop *loop, unsigned mode)
{
	nir_block *head = nir_loop_first_block(loop), *last = nir_loop_last_block(loop);
	/* (one way in, and one round behind the other; what Mesa counts by itself is left to it) */
	if (nir_loop_has_continue_construct(loop) || util_dynarray_num_elements(&head->predecessors, nir_block *) != 2 || nir_block_ends_in_jump(last)
	    || (loop->info != NULL && (loop->info->limiting_terminator != NULL || loop->info->max_trip_count != 0)))
		return false;
	nir_phi_instr *phis[MOST_PHIS];
	unsigned count = 0;
	nir_foreach_phi(phi, head) {
		if (count == MOST_PHIS)
			return false;
		phis[count++] = phi;
	}
	struct trial t = { .mem = ralloc_context(NULL) };
	t.known = _mesa_pointer_hash_table_create(t.mem);
	struct way_out ways[MOST_EXITS];
	unsigned exits, round, which;
	const bool known = try_loop(&t, loop, phis, count, ways, &exits, &round, &which, mode);
	ralloc_free(t.mem);
	if (!known)
		return false;
	nir_builder b = nir_builder_create(nir_cf_node_get_function(&loop->cf_node));
	b.cursor = nir_before_block(head);
	nir_phi_instr *rounds = nir_phi_instr_create(b.shader);
	nir_def_init(&rounds->instr, &rounds->def, 1, 32);
	b.cursor = nir_after_block_before_jump(nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node)));
	nir_phi_instr_add_src(rounds, nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node)), nir_imm_int(&b, 0));
	b.cursor = nir_after_block(last);
	nir_phi_instr_add_src(rounds, last, nir_iadd_imm(&b, &rounds->def, 1));
	nir_instr_insert_before_block(head, &rounds->instr);
	for (unsigned k = 0; k < exits; k++) {
		if (!ways[k].known)
			continue;
		b.cursor = nir_before_cf_node(&ways[k].nif->cf_node);
		/* (the others are not taken before this one) */
		nir_def *leaves_now = k == which ? nir_uge_imm(&b, &rounds->def, round) : nir_imm_false(&b);
		nir_src_rewrite(&ways[k].nif->condition, ways[k].branch == 0 ? leaves_now : k == which ? nir_ult_imm(&b, &rounds->def, round) : nir_imm_true(&b));
	}
	return true;
}

static bool
count_list(struct exec_list *list, unsigned mode)
{
	bool any = false;
	foreach_list_typed_safe(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_if) {
			any |= count_list(&nir_cf_node_as_if(node)->then_list, mode);
			any |= count_list(&nir_cf_node_as_if(node)->else_list, mode);
		} else if (node->type == nir_cf_node_loop) {
			any |= count_list(&nir_cf_node_as_loop(node)->body, mode);
			any |= count_loop(nir_cf_node_as_loop(node), mode);
		}
	}
	return any;
}

bool
count_by_trying(nir_shader *s)
{
	bool any = false;
	nir_foreach_function_impl(impl, s) {
		nir_metadata_require(impl, nir_metadata_loop_analysis, nir_var_all, false);
		const bool here = count_list(&impl->body, s->info.float_controls_execution_mode);
		any |= nir_progress(here, impl, nir_metadata_block_index | nir_metadata_dominance);
	}
	return any;
}
