// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* lasting.c: a lookup for several rounds of a loop.
 *
 * The TMU gives a lane up to 16 bytes in one lookup, in the time that it takes for one byte. A loop that goes along a row of 16-bit numbers takes one in each round, and has them
 * all from the same 16 bytes for eight rounds. That is dear where each lane goes along a row of its own, as in a convolution whose lanes work on a channel each: such a lookup
 * touches 16 lines, and takes six times as long as one whose lanes are neighbours.
 *
 * Here the 16 bytes stay in registers together with their address. Each round compares the address it wants with that, and looks up only if a lane wants other bytes:
 *
 *	at = the number's address, whole;  block = at & ~15
 *	if (block != kept_block)  { kept_block = block;  kept = the four words at block }
 *	word = kept[at >> 2 & 3] >> 8 * (at & 3)
 *
 * The question is asked of the real address and not of the place in the buffer, so that the 16 bytes never lie across two pages: what is read beside the number is there.
 * Whether it is worth it does not follow from a form. The addresses of a few rounds are calculated for 16 lanes of the second threadgroup, and it is counted how often a lane needs
 * other bytes. That works where they depend on nothing but constants, as with known arguments. The program is right whatever comes out of it.
 *
 * Not where the loop writes to a buffer or a picture, or counts in one: what is kept would be what was there before. What others write meanwhile, without that a thread of
 * this group does something in this loop to learn of it, may be seen or not. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "util/hash_table.h"
#include "lasting.h"

enum { LANES = 16, MOST_LOOKUPS = 12, MOST_AT_ONCE = 4, ROUNDS = 64, FEWEST = 4, MOST_NUMBERS = 64, MOST_WORK = 200000, DEEPEST = 60 };

struct value {
	nir_const_value v;
	bool known;
	int round;              /* for which it holds; -1: for all */
};

struct walk {
	nir_shader *s;
	void *mem;
	struct hash_table *values;
	unsigned from, to;      /* the loop's blocks */
	nir_block *header;
	int round;
	unsigned lane, work;
};

struct lookup {
	nir_intrinsic_instr *load;
	uint32_t block[LANES];
	uint64_t changes;       /* a bit for each round in which a lane needs other bytes */
	unsigned lines;         /* of 64 bytes, of all rounds */
	bool known;
	float spares;           /* QPU clocks for 16 threads that an estimate does not see which takes all lookups for equally long */
};

static bool value_of(struct walk *w, nir_scalar s, nir_const_value *v, unsigned deep);

static bool
system_value(const struct walk *w, const nir_intrinsic_instr *i, unsigned c, uint32_t *v)
{
	const uint16_t *size = w->s->info.workgroup_size;
	switch (i->intrinsic) {
	case nir_intrinsic_load_subgroup_invocation: case nir_intrinsic_load_local_invocation_index: *v = w->lane; return true;
	case nir_intrinsic_load_subgroup_id: case nir_intrinsic_load_base_workgroup_id: *v = 0; return true;
	case nir_intrinsic_load_workgroup_id: *v = c < 2 && w->s->most_workgroups[c] != 1; return true;
	case nir_intrinsic_load_local_invocation_id: *v = c == 0 ? w->lane % size[0] : c == 1 ? w->lane / size[0] % size[1] : w->lane / size[0] / size[1]; return true;
	case nir_intrinsic_load_workgroup_size: *v = size[c]; return true;
	case nir_intrinsic_load_global_invocation_id: { /* the two above: of the group's place, of the thread's in it */
		const uint32_t in = c == 0 ? w->lane % size[0] : c == 1 ? w->lane / size[0] % size[1] : w->lane / size[0] / size[1];
		*v = (c < 2 && w->s->most_workgroups[c] != 1 ? size[c] : 0) + in;
		return true;
	}
	default: return false;
	}
}

static bool
work_out(struct walk *w, nir_scalar s, nir_const_value *v, unsigned deep)
{
	nir_instr *made = nir_def_instr(s.def);
	memset(v, 0, sizeof(*v));
	if (made->type == nir_instr_type_intrinsic) {
		uint32_t n = 0;
		if (s.def->bit_size != 32 || !system_value(w, nir_instr_as_intrinsic(made), s.comp, &n))
			return false;
		v->u32 = n;
		return true;
	}
	if (made->type == nir_instr_type_phi) { /* (those of this loop's beginning are known already.) A loop around it is in its first round */
		nir_foreach_phi_src(src, nir_instr_as_phi(made)) {
			if (made->block == w->header || src->pred->index >= made->block->index || exec_list_length(&nir_instr_as_phi(made)->srcs) != 2
			    || made->block->cf_node.parent->type != nir_cf_node_loop || nir_loop_first_block(nir_cf_node_as_loop(made->block->cf_node.parent)) != made->block)
				continue;
			return value_of(w, nir_get_scalar(src->src.ssa, s.comp), v, deep + 1);
		}
		return false;
	}
	if (made->type != nir_instr_type_alu)
		return false;
	nir_alu_instr *alu = nir_instr_as_alu(made);
	const nir_op_info *info = &nir_op_infos[alu->op];
	nir_const_value of[NIR_ALU_MAX_INPUTS], *in[NIR_ALU_MAX_INPUTS];
	if (info->output_size != 0 || nir_alu_type_get_base_type(info->output_type) == nir_type_float)
		return false;
	unsigned bits = nir_alu_type_get_type_size(info->output_type) == 0 ? alu->def.bit_size : 0;
	for (unsigned i = 0; i < info->num_inputs; i++) {
		if (info->input_sizes[i] != 0 || nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float
		    || !value_of(w, nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[s.comp]), &of[i], deep + 1))
			return false;
		in[i] = &of[i];
		if (nir_alu_type_get_type_size(info->input_types[i]) == 0)
			bits = nir_src_bit_size(alu->src[i].src);
	}
	nir_eval_const_opcode(alu->op, v, NULL, 1, bits, in, w->s->info.float_controls_execution_mode);
	return true;
}

static bool
value_of(struct walk *w, nir_scalar s, nir_const_value *v, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (nir_scalar_is_const(s)) {
		*v = nir_def_as_load_const(s.def)->value[s.comp];
		return true;
	}
	if (deep > DEEPEST || w->work++ > MOST_WORK || s.comp > 3)
		return false;
	const void *key = (const char *)s.def + s.comp; /* (a value is longer than four bytes) */
	struct hash_entry *e = _mesa_hash_table_search(w->values, key);
	struct value *old = e != NULL ? e->data : NULL;
	if (old != NULL && (old->round == -1 || old->round == w->round)) {
		*v = old->v;
		return old->known;
	}
	const unsigned block = nir_def_block(s.def)->index;
	const bool known = work_out(w, s, v, deep);
	if (old == NULL) {
		old = ralloc(w->mem, struct value);
		_mesa_hash_table_insert(w->values, key, old);
	}
	*old = (struct value){ *v, known, block >= w->from && block <= w->to ? w->round : -1 };
	return known;
}

static void
is_now(struct walk *w, nir_def *def, const nir_const_value *v, bool known, int round)
{
	struct value *n = ralloc(w->mem, struct value);
	*n = (struct value){ *v, known, round };
	_mesa_hash_table_insert(w->values, def, n);
}

/* Whether the round is the last one, as far as that can be seen */
static bool
is_left(struct walk *w, nir_loop *loop)
{
	foreach_list_typed(nir_cf_node, node, node, &loop->body) {
		if (node->type != nir_cf_node_if)
			continue;
		nir_if *nif = nir_cf_node_as_if(node);
		const bool a = nir_block_ends_in_break(nir_if_last_then_block(nif)), b = nir_block_ends_in_break(nir_if_last_else_block(nif));
		nir_const_value v;
		if (a != b && value_of(w, nir_get_scalar(nif->condition.ssa, 0), &v, 0) && nir_const_value_as_bool(v, nif->condition.ssa->bit_size) == a)
			return true;
	}
	return false;
}

/* The addresses of some rounds, for one lane. How many rounds there were */
static unsigned
go_along(struct walk *w, nir_loop *loop, struct lookup *l, unsigned count, uint32_t lines[MOST_LOOKUPS][ROUNDS][LANES])
{
	nir_block *before = nir_block_cf_tree_prev(w->header), *last = nir_loop_last_block(loop);
	nir_phi_instr *phis[MOST_NUMBERS];
	nir_const_value next[MOST_NUMBERS];
	bool known[MOST_NUMBERS];
	unsigned numbers = 0;
	nir_foreach_phi(phi, w->header) {
		if (numbers == MOST_NUMBERS)
			return 0;
		phis[numbers++] = phi;
	}
	w->round = -1;
	for (unsigned k = 0; k < numbers; k++)
		known[k] = phis[k]->def.num_components == 1 && value_of(w, nir_get_scalar(nir_phi_get_src_from_block(phis[k], before)->src.ssa, 0), &next[k], 0);
	for (w->round = 0; w->round < ROUNDS; w->round++) {
		for (unsigned k = 0; k < numbers; k++)
			is_now(w, &phis[k]->def, &next[k], known[k], w->round);
		if (is_left(w, loop))
			break;
		for (unsigned k = 0; k < count; k++) {
			nir_const_value v;
			l[k].known = l[k].known && value_of(w, nir_get_scalar(l[k].load->src[1].ssa, 0), &v, 0);
			if (!l[k].known)
				continue;
			const uint32_t block = v.u32 & ~15u;
			if (w->round == 0 || block != l[k].block[w->lane])
				l[k].changes |= UINT64_C(1) << w->round;
			l[k].block[w->lane] = block;
			lines[k][w->round][w->lane] = v.u32 / 64;
		}
		for (unsigned k = 0; k < numbers; k++)
			known[k] = phis[k]->def.num_components == 1 && value_of(w, nir_get_scalar(nir_phi_get_src_from_block(phis[k], last)->src.ssa, 0), &next[k], 0);
	}
	return (unsigned)w->round;
}

/* What it wants is within 16 bytes: 1, 2, 4 or 8 of them, at a multiple of so many */
static unsigned
bytes_of(const nir_intrinsic_instr *load)
{
	const unsigned bytes = load->def.num_components * load->def.bit_size / 8;
	return util_is_power_of_two_nonzero(bytes) && bytes <= 8 && load->def.bit_size <= 32 && nir_intrinsic_align(load) >= bytes ? bytes : 0;
}

/* Whether what a buffer held earlier in the loop is what it holds now, for all that a thread can know */
static bool
only_reads(nir_loop *loop)
{
	nir_foreach_block_in_cf_node(block, &loop->cf_node) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_call)
				return false;
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			switch (i->intrinsic) {
			case nir_intrinsic_barrier: case nir_intrinsic_store_shared: case nir_intrinsic_shared_atomic: case nir_intrinsic_shared_atomic_swap: case nir_intrinsic_store_scratch:
				break;
			default:
				if (!nir_intrinsic_infos[i->intrinsic].has_dest || nir_intrinsic_has_atomic_op(i))
					return false;
			}
		}
	}
	return true;
}

/* Whether `a`, which comes first, may be looked up where `b` is: nobody needs it before */
static bool
can_wait(const struct lookup *a, const struct lookup *b)
{
	if (a->load->instr.block != b->load->instr.block)
		return false;
	nir_foreach_use_including_if(use, &a->load->def) {
		if (nir_src_is_if(use) || (nir_src_use_instr(use)->block == b->load->instr.block && nir_src_use_instr(use)->index < b->load->instr.index
		    && nir_src_use_instr(use)->type != nir_instr_type_phi))
			return false;
	}
	return true;
}

/* One question for lookups that need other bytes in the same rounds, where the last of them is */
static void
make_last(nir_shader *s, nir_loop *loop, struct lookup **l, unsigned count)
{
	nir_block *header = nir_loop_first_block(loop), *before = nir_block_cf_tree_prev(header), *last = nir_loop_last_block(loop);
	nir_builder b = nir_builder_at(nir_after_block_before_jump(before));
	nir_def *nowhere = nir_imm_int(&b, 1), *none = nir_undef(&b, 1, 32), *start[MOST_AT_ONCE], *at[MOST_AT_ONCE], *block[MOST_AT_ONCE], *differs = NULL;
	nir_phi_instr *phis[MOST_AT_ONCE][5];
	for (unsigned k = 0; k < count; k++) {
		start[k] = nir_load_ssbo_address(&b, 1, 32, nir_imm_int(&b, (int)nir_src_as_uint(l[k]->load->src[0])), nir_imm_int(&b, 0));
		start[k] = nir_iand_imm(&b, start[k], 15);
	}
	b.cursor = nir_before_block(header);
	for (unsigned k = 0; k < count; k++) {
		for (unsigned c = 0; c < 5; c++) {
			phis[k][c] = nir_phi_instr_create(s);
			nir_def_init(&phis[k][c]->instr, &phis[k][c]->def, 1, 32);
			nir_phi_instr_add_src(phis[k][c], before, c == 4 ? nowhere : none);
			nir_builder_instr_insert(&b, &phis[k][c]->instr);
		}
	}
	b.cursor = nir_before_instr(&l[count - 1]->load->instr);
	for (unsigned k = 0; k < count; k++) {
		at[k] = nir_iadd(&b, l[k]->load->src[1].ssa, start[k]);
		block[k] = nir_iand_imm(&b, at[k], ~15u);
		nir_def *other = nir_ine(&b, block[k], &phis[k][4]->def);
		differs = differs != NULL ? nir_ior(&b, differs, other) : other;
	}
	nir_def *words[MOST_AT_ONCE];
	nir_if *look = nir_push_if(&b, differs);
	look->control = nir_selection_control_dont_flatten;
	for (unsigned k = 0; k < count; k++)
		words[k] = nir_load_ssbo(&b, 4, 32, l[k]->load->src[0].ssa, nir_isub(&b, block[k], start[k]), .access = nir_intrinsic_access(l[k]->load), .align_mul = 4);
	nir_pop_if(&b, look);
	nir_def *kept[MOST_AT_ONCE][5];
	for (unsigned k = 0; k < count; k++) {
		for (unsigned c = 0; c < 4; c++) {
			b.cursor = nir_after_instr(nir_def_instr(words[k]));
			nir_def *word = nir_channel(&b, words[k], c);
			b.cursor = nir_after_phis(nir_cf_node_as_block(nir_cf_node_next(&look->cf_node)));
			kept[k][c] = nir_if_phi(&b, word, &phis[k][c]->def);
		}
		kept[k][4] = nir_if_phi(&b, block[k], &phis[k][4]->def);
	}
	for (unsigned k = 0; k < count; k++) {
		nir_intrinsic_instr *load = l[k]->load;
		const unsigned bytes = bytes_of(load), size = load->def.bit_size;
		b.cursor = nir_after_phis(nir_cf_node_as_block(nir_cf_node_next(&look->cf_node)));
		nir_def *high = nir_test_mask(&b, at[k], 8), *two[2], *numbers[NIR_MAX_VEC_COMPONENTS];
		two[0] = nir_bcsel(&b, high, kept[k][2], kept[k][0]);
		two[1] = nir_bcsel(&b, high, kept[k][3], kept[k][1]);
		if (bytes < 8)
			two[0] = nir_bcsel(&b, nir_test_mask(&b, at[k], 4), two[1], two[0]);
		if (bytes < 4)
			two[0] = nir_ushr(&b, two[0], nir_ishl_imm(&b, at[k], 3)); /* (a shift goes by the last five bits) */
		for (unsigned c = 0; c < load->def.num_components; c++)
			numbers[c] = nir_u2uN(&b, nir_ushr_imm(&b, two[c * size / 32], c * size % 32), size);
		nir_def_replace(&load->def, nir_vec(&b, numbers, load->def.num_components));
	}
	last = nir_loop_last_block(loop);
	for (unsigned k = 0; k < count; k++) {
		for (unsigned c = 0; c < 5; c++)
			nir_instr_init_src(&phis[k][c]->instr, &nir_phi_instr_add_src(phis[k][c], last, kept[k][c])->src, kept[k][c]);
	}
}

static bool
last_in(nir_shader *s, nir_loop *loop, float *spared)
{
	nir_block *header = nir_loop_first_block(loop);
	if (nir_loop_has_continue_construct(loop) || nir_block_ends_in_jump(nir_loop_last_block(loop)) || util_dynarray_num_elements(&header->predecessors, nir_block *) != 2)
		return false;
	struct lookup *l = calloc(MOST_LOOKUPS, sizeof(*l));
	uint32_t(*lines)[ROUNDS][LANES] = calloc(MOST_LOOKUPS, sizeof(*lines));
	unsigned count = 0, rounds = 0;
	foreach_list_typed(nir_cf_node, node, node, &loop->body) {
		if (node->type != nir_cf_node_block || l == NULL || lines == NULL)
			continue;
		nir_foreach_instr(instr, nir_cf_node_as_block(node)) {
			nir_intrinsic_instr *load = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (load != NULL && load->intrinsic == nir_intrinsic_load_ssbo && nir_src_is_const(load->src[0]) && nir_src_is_divergent(&load->src[1]) && bytes_of(load) != 0
			    && (nir_intrinsic_access(load) & (ACCESS_VOLATILE | ACCESS_COHERENT)) == 0 && count < MOST_LOOKUPS)
				l[count++] = (struct lookup){ .load = load, .known = true };
		}
	}
	if (count == 0 || !only_reads(loop)) {
		free(l);
		free(lines);
		return false;
	}
	struct walk w = { .s = s, .header = header, .from = header->index, .to = nir_loop_last_block(loop)->index };
	for (w.lane = 0; w.lane < LANES; w.lane++) {
		w.mem = ralloc_context(NULL);
		w.values = _mesa_pointer_hash_table_create(w.mem);
		rounds = go_along(&w, loop, l, count, lines);
		ralloc_free(w.mem);
		if (rounds < FEWEST)
			break;
	}
	bool any = false;
	for (unsigned k = 0; k < count && rounds >= FEWEST; k++) {
		unsigned touched = 0;
		for (unsigned r = 0; r < rounds; r++) {
			for (unsigned a = 0; a < LANES; a++) {
				bool first = true;
				for (unsigned e = 0; e < a && first; e++)
					first = lines[k][r][e] != lines[k][r][a];
				touched += first;
			}
		}
		/* in clocks of a slice for 16 threads (tools/clocks.m): a lookup, and some twenty instructions of a round for this */
		const float each = 9 + 5.4f * touched / rounds, now = each * rounds, then = (each + 4) * util_bitcount64(l[k].changes) + 5.5f * rounds;
		l[k].known = l[k].known && then < 0.7f * now;
		l[k].spares = MAX2(each - 13.5f, 0) * (rounds - util_bitcount64(l[k].changes)) * 4;
	}
	for (unsigned k = 0; k < count && rounds >= FEWEST && !any; k++) { /* (the blocks are others then: the caller comes again) */
		if (!l[k].known)
			continue;
		struct lookup *group[MOST_AT_ONCE] = { &l[k] };
		unsigned n = 1;
		for (unsigned e = k + 1; e < count && n < MOST_AT_ONCE; e++) {
			bool fits = l[e].known && l[e].changes == l[k].changes;
			for (unsigned i = 0; i < n && fits; i++)
				fits = can_wait(group[i], &l[e]);
			if (fits)
				group[n++] = &l[e];
		}
		for (unsigned i = 0; i < n; i++)
			*spared += group[i]->spares;
		make_last(s, loop, group, n);
		any = true;
	}
	free(l);
	free(lines);
	return any;
}

static bool
last_in_list(nir_shader *s, struct exec_list *list, float *spared)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_if) {
			if (last_in_list(s, &nir_cf_node_as_if(node)->then_list, spared) || last_in_list(s, &nir_cf_node_as_if(node)->else_list, spared))
				return true;
		} else if (node->type == nir_cf_node_loop) {
			if (last_in_list(s, &nir_cf_node_as_loop(node)->body, spared) || last_in(s, nir_cf_node_as_loop(node), spared))
				return true;
		}
	}
	return false;
}

bool
lookups_that_last(nir_shader *s, float *spared)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool any = false;
	if (s->info.workgroup_size_variable)
		return false;
	for (unsigned times = 0; times < 4; times++) {
		nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index | nir_metadata_instr_index);
		if (!last_in_list(s, &impl->body, spared))
			break;
		nir_progress(true, impl, nir_metadata_none);
		any = true;
	}
	return any ? true : nir_progress(false, impl, nir_metadata_none);
}
