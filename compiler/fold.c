// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* fold.c: more threads than the GPU runs at once.
 *
 * V3D has SIMD groups of 16 threads and threadgroups of 256. Functions made for Apple's GPUs count on SIMD groups of 32, and Mac2 promises
 * threadgroups of 1024. Here one thread of the GPU's does the work of several of the function's, its PARTS: a value that is another one for each
 * becomes several values, one that they have in common stays one.
 *
 *	the function's thread = SIMD group * width + place in it; the place's bit 4, and which 16 SIMD groups of 16, tell the parts apart
 *
 * No memory is needed for it and no barrier: the parts of a thread are at the same place of the program wherever that counts, and a barrier of the
 * threadgroup or something that a SIMD group does together happens once for all of them. What lies between is done
 *	APART	  one part after the other, if a branch or a loop goes another way for each and nothing in it is done together, nor waits;
 *	IN STEP   all parts at once. Where they go different ways on the way to something that is done together, each part has a truth that says whether
 *		  it is there now, and what it would store, or change, waits for that.
 *
 * It works on Mesa's NIR once that has ifs and loops alone. Values that are used in another block than their own go through registers, so that
 * a block can be made more than once and at another place; Mesa makes values of them again. */
#include "air_inside.h"
#include "compiler/nir/nir_control_flow.h"
#include "compiler/nir/nir_deref.h"

enum { PARTS = 8 };

struct looped {
	bool masked;                    /* the parts leave it at different times: `in` says who is in it, `on` who goes on in this round */
	nir_def *in[PARTS], *on[PARTS];
};

struct fold {
	nir_shader *s;
	nir_builder b;
	unsigned width, halves, parts;  /* of the function's SIMD groups; how many of the GPU's make one; and the function's threads to one of the GPU's */
	unsigned size[3], hardware;     /* threads of the function's threadgroup, and of the GPU's */
	struct hash_table *map[PARTS];  /* a value of the function to the part's */
	struct hash_table *variables[PARTS];
	bool apart;                     /* rather one part after the other */
	const char *wrong;
};

static nir_def *mine_of(struct fold *f, unsigned p, nir_def *def);

/* ---- what is done together */

static bool
together(const nir_instr *instr)
{
	if (instr->type != nir_instr_type_intrinsic)
		return false;
	const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
	switch (i->intrinsic) {
	case nir_intrinsic_barrier:
		return nir_intrinsic_execution_scope(i) != SCOPE_NONE || nir_intrinsic_memory_scope(i) == SCOPE_SUBGROUP;
	case nir_intrinsic_shuffle: case nir_intrinsic_read_invocation: case nir_intrinsic_ballot: case nir_intrinsic_reduce: case nir_intrinsic_inclusive_scan: case nir_intrinsic_exclusive_scan:
	case nir_intrinsic_read_first_invocation: case nir_intrinsic_elect:
		return true;
	default:
		return false;
	}
}

/* An atomic access. In a loop it may be there to wait for what another part does: gone through one part after the other, the first would wait for ever */
static bool
atomic(const nir_instr *instr)
{
	if (instr->type != nir_instr_type_intrinsic)
		return false;
	const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
	if (nir_intrinsic_has_atomic_op(i))
		return true;
	return (nir_intrinsic_infos[i->intrinsic].flags & NIR_INTRINSIC_CAN_ELIMINATE) != 0 && nir_intrinsic_has_access(i)
		&& (nir_intrinsic_access(i) & (ACCESS_COHERENT | ACCESS_VOLATILE)) != 0;
}

/* Whether a part cannot go through it alone: something in it is done together, or it leaves the loop around it, or it may wait for another part */
static bool
needs_all(nir_cf_node *node, bool in_loop)
{
	if (node->type == nir_cf_node_block) {
		nir_foreach_instr(instr, nir_cf_node_as_block(node)) {
			if (together(instr) || (in_loop ? atomic(instr) : instr->type == nir_instr_type_jump))
				return true;
		}
		return false;
	}
	bool yes = false;
	if (node->type == nir_cf_node_loop) {
		foreach_list_typed(nir_cf_node, inner, node, &nir_cf_node_as_loop(node)->body)
			yes |= needs_all(inner, true);
		return yes;
	}
	foreach_list_typed(nir_cf_node, inner, node, &nir_cf_node_as_if(node)->then_list)
		yes |= needs_all(inner, in_loop);
	foreach_list_typed(nir_cf_node, inner, node, &nir_cf_node_as_if(node)->else_list)
		yes |= needs_all(inner, in_loop);
	return yes;
}

/* ---- values */

static nir_def *
both(nir_builder *b, nir_def *x, nir_def *y)
{
	return x == NULL ? y : y == NULL ? x : nir_iand(b, x, y);
}

/* Whether any of the parts is there; NULL: one always is */
static nir_def *
any(struct fold *f, unsigned set, nir_def **there)
{
	nir_def *r = NULL;
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) == 0)
			continue;
		if (there[p] == NULL)
			return NULL;
		r = r == NULL ? there[p] : nir_ior(&f->b, r, there[p]);
	}
	return r;
}

static nir_def *
index_of(struct fold *f, unsigned p)
{
	nir_builder *b = &f->b;
	nir_def *own = nir_load_local_invocation_index(b);
	if (f->halves == 1)
		return nir_iadd_imm(b, own, f->hardware * p);
	nir_def *group = nir_iadd_imm(b, nir_ushr_imm(b, own, 4), DIV_ROUND_UP(f->hardware, 16) * (p / f->halves));
	return nir_iadd(b, nir_imul_imm(b, group, f->width), nir_iadd_imm(b, nir_iand_imm(b, own, 15), 16 * (p % f->halves)));
}

static nir_def *
place_of(struct fold *f, unsigned p)
{
	nir_builder *b = &f->b;
	nir_def *index = index_of(f, p), *in[3];
	in[2] = f->size[2] == 1 ? nir_imm_int(b, 0) : nir_udiv_imm(b, index, f->size[0] * f->size[1]);
	nir_def *row = f->size[1] == 1 ? nir_imm_int(b, 0) : nir_udiv_imm(b, index, f->size[0]);
	in[1] = f->size[2] == 1 ? row : nir_umod_imm(b, row, f->size[1]);
	in[0] = f->size[1] == 1 && f->size[2] == 1 ? index : nir_umod_imm(b, index, f->size[0]);
	return nir_vec(b, in, 3);
}

/* What tells the parts apart, and is therefore not copied. NULL: something else */
static nir_def *
own_number(struct fold *f, unsigned p, const nir_intrinsic_instr *i)
{
	nir_builder *b = &f->b;
	switch (i->intrinsic) {
	case nir_intrinsic_load_subgroup_invocation:
		return nir_iadd_imm(b, nir_load_subgroup_invocation(b), 16 * (p % f->halves));
	case nir_intrinsic_load_local_invocation_index:
		return index_of(f, p);
	case nir_intrinsic_load_local_invocation_id:
		return place_of(f, p);
	case nir_intrinsic_load_global_invocation_id: {
		nir_def *group = nir_iadd(b, nir_load_workgroup_id(b), nir_load_base_workgroup_id(b, 32));
		return nir_iadd(b, nir_imul(b, group, nir_imm_ivec3(b, f->size[0], f->size[1], f->size[2])), place_of(f, p));
	}
	case nir_intrinsic_load_workgroup_size:
		return nir_imm_ivec3(b, f->size[0], f->size[1], f->size[2]);
	case nir_intrinsic_load_subgroup_size:
		return nir_imm_int(b, f->width);
	default:
		return NULL;
	}
}

/* What is made anew wherever it is used */
static bool
made_anew(nir_def *def)
{
	const nir_instr *instr = nir_def_instr(def);
	if (instr->type == nir_instr_type_load_const || instr->type == nir_instr_type_undef)
		return true;
	return instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_subgroup_invocation;
}

static nir_def *
mine_of(struct fold *f, unsigned p, nir_def *def)
{
	nir_builder *b = &f->b;
	const nir_instr *instr = nir_def_instr(def);
	if (instr->type == nir_instr_type_load_const)
		return nir_build_imm(b, def->num_components, def->bit_size, nir_instr_as_load_const(instr)->value);
	if (instr->type == nir_instr_type_undef)
		return nir_undef(b, def->num_components, def->bit_size);
	if (made_anew(def))
		return own_number(f, p, nir_instr_as_intrinsic(instr));
	const struct hash_entry *found = _mesa_hash_table_search(f->map[p], def);
	assert(found != NULL);
	return found->data;
}

static void
put(struct fold *f, unsigned set, nir_def *def, nir_def *value)
{
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0)
			_mesa_hash_table_insert(f->map[p], def, value);
	}
}

/* Bit 4 of the number of a thread in its SIMD group: 0, 1, or -1 if it is not known now */
static int
upper_bit(const struct fold *f, unsigned p, nir_scalar x, unsigned depth)
{
	x = nir_scalar_chase_movs(x);
	if (nir_scalar_is_const(x))
		return nir_scalar_as_uint(x) >> 4 & 1;
	if (depth > 8)
		return -1;
	if (nir_scalar_is_intrinsic(x))
		return nir_scalar_intrinsic_op(x) == nir_intrinsic_load_subgroup_invocation ? (int)(p % f->halves) : -1;
	if (!nir_scalar_is_alu(x))
		return -1;
	const nir_op op = nir_scalar_alu_op(x);
	if (op != nir_op_iand && op != nir_op_ior && op != nir_op_ixor)
		return -1;
	const int a = upper_bit(f, p, nir_scalar_chase_alu_src(x, 0), depth + 1), c = upper_bit(f, p, nir_scalar_chase_alu_src(x, 1), depth + 1);
	if (op == nir_op_iand)
		return a == 0 || c == 0 ? 0 : a < 0 || c < 0 ? -1 : 1;
	if (op == nir_op_ior)
		return a == 1 || c == 1 ? 1 : a < 0 || c < 0 ? -1 : 0;
	return a < 0 || c < 0 ? -1 : a ^ c;
}

/* The parts of the function's SIMD group that part `p` is in: from `p - p % halves` on. Each of these makes what a SIMD group does together out of
 * what V3D does for 16. */
static void
do_together(struct fold *f, const nir_intrinsic_instr *i, unsigned set, nir_def **there)
{
	nir_builder *b = &f->b;
	if (i->intrinsic == nir_intrinsic_barrier) {
		nir_builder_instr_insert(b, nir_instr_clone(f->s, &i->instr));
		return;
	}
	for (unsigned first = 0; first < f->parts; first += f->halves) {
		nir_def *def = (nir_def *)&i->def;
		nir_def *x[2] = { NULL, NULL }, *truth[2], *now[2];
		const unsigned group = ((1u << f->halves) - 1) << first;
		assert((set & group) == group);
		for (unsigned h = 0; h < f->halves; h++) {
			if (nir_intrinsic_infos[i->intrinsic].num_srcs != 0)
				x[h] = mine_of(f, first + h, i->src[0].ssa);
			truth[h] = there[first + h];
		}
		switch (i->intrinsic) {
		case nir_intrinsic_ballot: {
			nir_def *all = NULL;
			for (unsigned h = 0; h < f->halves; h++) {
				now[h] = nir_ballot(b, 1, 32, both(b, x[h], truth[h]));
				all = h == 0 ? now[0] : nir_ior(b, all, nir_ishl_imm(b, now[h], 16));
			}
			put(f, group, def, all);
			break;
		}
		case nir_intrinsic_reduce: case nir_intrinsic_inclusive_scan: case nir_intrinsic_exclusive_scan: {
			const nir_op op = nir_intrinsic_reduction_op(i);
			const nir_const_value none = nir_alu_binop_identity(op, def->bit_size);
			for (unsigned h = 0; h < f->halves; h++) {
				if (truth[h] != NULL)
					x[h] = nir_bcsel(b, truth[h], x[h], nir_replicate(b, nir_build_imm(b, 1, def->bit_size, &none), def->num_components));
			}
			if (i->intrinsic == nir_intrinsic_reduce) {
				nir_def *one = f->halves == 1 ? x[0] : nir_build_alu2(b, op, x[0], x[1]);
				put(f, group, def, nir_reduce(b, one, .reduction_op = op));
				break;
			}
			nir_def *before = NULL;
			for (unsigned h = 0; h < f->halves; h++) {
				nir_def *r = i->intrinsic == nir_intrinsic_inclusive_scan ? nir_inclusive_scan(b, x[h], .reduction_op = op) : nir_exclusive_scan(b, x[h], .reduction_op = op);
				put(f, 1u << (first + h), def, before == NULL ? r : nir_build_alu2(b, op, before, r));
				if (h + 1 < f->halves)
					before = nir_reduce(b, x[h], .reduction_op = op);
			}
			break;
		}
		case nir_intrinsic_shuffle: case nir_intrinsic_read_invocation:
			for (unsigned h = 0; h < f->halves; h++) {
				nir_def *from = mine_of(f, first + h, i->src[1].ssa), *r;
				const int upper = f->halves == 1 ? 0 : upper_bit(f, first + h, nir_get_scalar(i->src[1].ssa, 0), 0);
				if (x[0] == x[1] || upper >= 0) {
					r = nir_shuffle(b, x[MAX2(upper, 0)], nir_iand_imm(b, from, 15));
				} else {
					nir_def *low = nir_iand_imm(b, from, 15);
					r = nir_bcsel(b, nir_ine_imm(b, nir_iand_imm(b, from, 16), 0), nir_shuffle(b, x[1], low), nir_shuffle(b, x[0], low));
				}
				put(f, 1u << (first + h), def, r);
			}
			break;
		case nir_intrinsic_read_first_invocation: case nir_intrinsic_elect: {
			/* the first of those that are there */
			nir_def *all = nir_ballot(b, 1, 32, truth[0] != NULL ? truth[0] : nir_imm_true(b));
			if (f->halves == 2)
				all = nir_ior(b, all, nir_ishl_imm(b, nir_ballot(b, 1, 32, truth[1] != NULL ? truth[1] : nir_imm_true(b)), 16));
			nir_def *which = nir_find_lsb(b, all);
			if (i->intrinsic == nir_intrinsic_elect) {
				for (unsigned h = 0; h < f->halves; h++)
					put(f, 1u << (first + h), def, nir_ieq(b, which, nir_iadd_imm(b, nir_load_subgroup_invocation(b), 16 * h)));
				break;
			}
			nir_def *low = nir_iand_imm(b, which, 15), *r = nir_shuffle(b, x[0], low);
			if (f->halves == 2 && truth[0] != NULL && x[0] != x[1])
				r = nir_bcsel(b, nir_uge_imm(b, which, 16), nir_shuffle(b, x[1], low), r);
			put(f, group, def, r);
			break;
		}
		default:
			f->wrong = "something that a SIMD group does together";
		}
	}
}

/* ---- instructions */

struct gathering { struct fold *f; unsigned p; };

static bool
gather(nir_src *src, void *data)
{
	const struct gathering *g = data;
	nir_def *mine = mine_of(g->f, g->p, src->ssa);
	_mesa_hash_table_insert(g->f->map[g->p], src->ssa, mine);
	return true;
}

struct comparing { struct fold *f; unsigned set; bool same; };

static bool
compare(nir_src *src, void *data)
{
	struct comparing *c = data;
	const unsigned first = ffs(c->set) - 1;
	const nir_instr *made = nir_def_instr(src->ssa);
	if (made_anew(src->ssa)) {
		c->same &= made->type != nir_instr_type_intrinsic || c->f->halves == 1;
		return true;
	}
	for (unsigned p = first; p < c->f->parts; p++) {
		if ((c->set >> p & 1) != 0)
			c->same &= mine_of(c->f, p, src->ssa) == mine_of(c->f, first, src->ssa);
	}
	return true;
}

static nir_def *
copy_for(struct fold *f, unsigned p, const nir_instr *instr)
{
	struct gathering g = { f, p };
	nir_foreach_src((nir_instr *)instr, gather, &g);
	nir_instr *copy = nir_instr_clone_deep(f->s, instr, f->map[p]);
	nir_builder_instr_insert(&f->b, copy);
	return nir_instr_def(copy);
}

static void
fold_instr(struct fold *f, const nir_instr *instr, unsigned set, nir_def **there)
{
	nir_builder *b = &f->b;
	const nir_intrinsic_instr *i = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
	nir_def *def = nir_instr_def((nir_instr *)instr);
	const unsigned first = ffs(set) - 1;
	if (def != NULL && made_anew(def))
		return;
	if (together(instr)) {
		do_together(f, i, set, there);
		return;
	}
	if (i != NULL && i->intrinsic == nir_intrinsic_decl_reg) {
		nir_def *one = NULL;
		for (unsigned p = 0; p < f->parts; p++) {
			if (one == NULL || nir_intrinsic_divergent(i)) {
				one = nir_decl_reg(b, nir_intrinsic_num_components(i), nir_intrinsic_bit_size(i), nir_intrinsic_num_array_elems(i));
			}
			put(f, 1u << p, def, one);
		}
		return;
	}
	if (i != NULL && i->intrinsic == nir_intrinsic_store_reg) {
		nir_def *shared = mine_of(f, first, i->src[1].ssa), *value = NULL;
		if (f->parts > 1 && mine_of(f, 0, i->src[1].ssa) == mine_of(f, 1, i->src[1].ssa)) {
			/* one for all: of parts that are there it is the same */
			for (unsigned p = 0; p < f->parts; p++) {
				if ((set >> p & 1) == 0)
					continue;
				nir_def *mine = mine_of(f, p, i->src[0].ssa);
				value = value == NULL || value == mine || there[p] == NULL ? mine : nir_bcsel(b, there[p], mine, value);
			}
			nir_store_reg(b, value, shared);
			return;
		}
		for (unsigned p = 0; p < f->parts; p++) {
			if ((set >> p & 1) == 0)
				continue;
			nir_def *mine = mine_of(f, p, i->src[1].ssa);
			value = mine_of(f, p, i->src[0].ssa);
			nir_store_reg(b, there[p] == NULL ? value : nir_bcsel(b, there[p], value, nir_load_reg(b, mine)), mine);
		}
		return;
	}
	if (instr->type == nir_instr_type_deref && nir_instr_as_deref(instr)->deref_type == nir_deref_type_var
	    && nir_instr_as_deref(instr)->var->data.mode == nir_var_function_temp) {
		nir_variable *variable = nir_instr_as_deref(instr)->var;
		for (unsigned p = 0; p < f->parts; p++) {
			if ((set >> p & 1) == 0)
				continue;
			struct hash_entry *known = _mesa_hash_table_search(f->variables[p], variable);
			nir_variable *mine = p == 0 ? variable : known != NULL ? known->data : nir_local_variable_create(b->impl, variable->type, variable->name);
			_mesa_hash_table_insert(f->variables[p], variable, mine);
			put(f, 1u << p, def, &nir_build_deref_var(b, mine)->def);
		}
		return;
	}
	struct comparing c = { f, set, true };
	nir_foreach_src((nir_instr *)instr, compare, &c);
	if (i != NULL && own_number(f, first, i) != NULL) {
		for (unsigned p = 0; p < f->parts; p++) {
			if ((set >> p & 1) != 0)
				put(f, 1u << p, def, own_number(f, p, i));
		}
		return;
	}
	const bool harmless = i == NULL || (nir_intrinsic_infos[i->intrinsic].flags & NIR_INTRINSIC_CAN_ELIMINATE) != 0;
	/* memory: a part that is not there may have an address where there is none, and then the whole job fails. Constant memory is no exception */
	const bool reaches = i != NULL && ((nir_intrinsic_infos[i->intrinsic].flags & NIR_INTRINSIC_CAN_REORDER) == 0
					   || i->intrinsic == nir_intrinsic_load_ubo || i->intrinsic == nir_intrinsic_load_global_constant);
	if (harmless && c.same) {
		put(f, set, def, copy_for(f, first, instr));
		return;
	}
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) == 0)
			continue;
		const bool waits = there[p] != NULL && (!harmless || reaches) && (i == NULL || i->intrinsic != nir_intrinsic_load_reg);
		if (waits)
			nir_push_if(b, there[p]);
		nir_def *mine = copy_for(f, p, instr);
		if (waits) {
			nir_pop_if(b, NULL);
			if (mine != NULL)
				mine = nir_if_phi(b, mine, nir_undef(b, mine->num_components, mine->bit_size));
		}
		if (def != NULL)
			put(f, 1u << p, def, mine);
	}
}

/* ---- ifs and loops */

static bool fold_nodes(struct fold *f, nir_cf_node *from, unsigned set, nir_def **there, struct looped *loop);

static bool
fold_list(struct fold *f, struct exec_list *list, unsigned set, nir_def **there, struct looped *loop)
{
	return exec_list_is_empty(list) ? false : fold_nodes(f, exec_node_data(nir_cf_node, exec_list_get_head(list), node), set, there, loop);
}

static nir_def **
nobody_waits(void)
{
	static nir_def *none[PARTS];
	return none;
}

/* A part's jump out of the loop or to its next round, where the parts go different ways */
static void
leave(struct fold *f, nir_jump_type type, unsigned set, nir_def **there, const struct looped *loop)
{
	nir_builder *b = &f->b;
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) == 0)
			continue;
		for (unsigned k = type == nir_jump_break ? 0 : 1; k < 2; k++) {
			nir_def *reg = k == 0 ? loop->in[p] : loop->on[p];
			nir_store_reg(b, there[p] == NULL ? nir_imm_false(b) : nir_iand(b, nir_load_reg(b, reg), nir_inot(b, there[p])), reg);
		}
	}
}

static bool
fold_if(struct fold *f, nir_if *node, unsigned set, nir_def **there, struct looped *loop)
{
	nir_builder *b = &f->b;
	nir_def *truth[PARTS];
	bool same = true;
	const unsigned first = ffs(set) - 1;
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0) {
			truth[p] = mine_of(f, p, node->condition.ssa);
			same &= truth[p] == truth[first] || made_anew(node->condition.ssa);
		}
	}
	if (same || !node->condition.ssa->divergent) {
		/* all that are there go one way */
		nir_def *way = truth[first];
		for (unsigned p = first + 1; p < f->parts && !same; p++) {
			if ((set >> p & 1) != 0 && there[p] != NULL)
				way = nir_bcsel(b, there[p], truth[p], way);
		}
		nir_push_if(b, way);
		bool left = fold_list(f, &node->then_list, set, there, loop);
		nir_push_else(b, NULL);
		left |= fold_list(f, &node->else_list, set, there, loop);
		nir_pop_if(b, NULL);
		return left;
	}
	bool left = false;
	nir_def *goes[2][PARTS] = { { NULL } };
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0) {
			goes[0][p] = both(b, there[p], truth[p]);
			goes[1][p] = both(b, there[p], nir_inot(b, truth[p]));
		}
	}
	for (unsigned way = 0; way < 2; way++) {
		struct exec_list *list = way == 0 ? &node->then_list : &node->else_list;
		if (nir_cf_list_is_empty_block(list))
			continue;
		nir_push_if(b, any(f, set, goes[way]));
		left |= fold_list(f, list, set, goes[way], loop);
		nir_pop_if(b, NULL);
	}
	return left;
}

static void
fold_loop(struct fold *f, nir_loop *node, unsigned set, nir_def **there)
{
	nir_builder *b = &f->b;
	struct looped loop = { .masked = (set & (set - 1)) != 0 && (node->divergent_break || node->divergent_continue) };
	assert(!nir_loop_has_continue_construct(node));
	if (!loop.masked) {
		nir_push_loop(b);
		fold_list(f, &node->body, set, there, &loop);
		nir_pop_loop(b, NULL);
		return;
	}
	nir_def *now[PARTS] = { NULL };
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0) {
			loop.in[p] = nir_decl_reg(b, 1, 1, 0);
			loop.on[p] = nir_decl_reg(b, 1, 1, 0);
			nir_store_reg(b, there[p] != NULL ? there[p] : nir_imm_true(b), loop.in[p]);
		}
	}
	nir_push_loop(b);
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0)
			now[p] = nir_load_reg(b, loop.in[p]);
	}
	nir_break_if(b, nir_inot(b, any(f, set, now)));
	for (unsigned p = 0; p < f->parts; p++) {
		if ((set >> p & 1) != 0)
			nir_store_reg(b, now[p], loop.on[p]);
	}
	fold_list(f, &node->body, set, now, &loop);
	nir_pop_loop(b, NULL);
}

/* The registers that the parts have in common and that a branch or a loop changes. If they go through it one after the other, each has to start with
 * what was in them before. */
static void
kept(struct fold *f, nir_cf_node *node, unsigned set, struct hash_table *before)
{
	const unsigned first = ffs(set) - 1, next = ffs(set & (set - 1)) - 1;
	nir_foreach_block_in_cf_node(block, node) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic || nir_instr_as_intrinsic(instr)->intrinsic != nir_intrinsic_store_reg)
				continue;
			nir_def *reg = mine_of(f, first, nir_instr_as_intrinsic(instr)->src[1].ssa);
			if (reg == mine_of(f, next, nir_instr_as_intrinsic(instr)->src[1].ssa) && _mesa_hash_table_search(before, reg) == NULL)
				_mesa_hash_table_insert(before, reg, nir_load_reg(&f->b, reg));
		}
	}
}

/* The rest of a list, from a node on. True: some parts may have left the loop's round in it. */
static bool
fold_nodes(struct fold *f, nir_cf_node *from, unsigned set, nir_def **there, struct looped *loop)
{
	nir_builder *b = &f->b;
	for (nir_cf_node *node = from; node != NULL; node = nir_cf_node_next(node)) {
		bool left = false;
		if (node->type == nir_cf_node_block) {
			nir_foreach_instr(instr, nir_cf_node_as_block(node)) {
				if (instr->type != nir_instr_type_jump) {
					fold_instr(f, instr, set, there);
				} else if (loop->masked) {
					leave(f, nir_instr_as_jump(instr)->type, set, there, loop);
					return true;
				} else {
					nir_jump(b, nir_instr_as_jump(instr)->type);
					return false;
				}
			}
			continue;
		}
		const bool several = (set & (set - 1)) != 0;
		const bool differs = node->type == nir_cf_node_if ? nir_cf_node_as_if(node)->condition.ssa->divergent
			: nir_cf_node_as_loop(node)->divergent_break || nir_cf_node_as_loop(node)->divergent_continue;
		if (several && (differs || f->apart) && !needs_all(node, false)) {
			struct looped none = { .masked = false };
			struct hash_table *before = _mesa_pointer_hash_table_create(NULL);
			kept(f, node, set, before);
			for (unsigned p = 0; p < f->parts; p++) {
				if ((set >> p & 1) == 0)
					continue;
				if (there[p] != NULL)
					nir_push_if(b, there[p]);
				if (p != (unsigned)ffs(set) - 1)
					hash_table_foreach(before, one)
						nir_store_reg(b, one->data, (nir_def *)one->key);
				if (node->type == nir_cf_node_if)
					fold_if(f, nir_cf_node_as_if(node), 1u << p, nobody_waits(), &none);
				else
					fold_loop(f, nir_cf_node_as_loop(node), 1u << p, nobody_waits());
				if (there[p] != NULL)
					nir_pop_if(b, NULL);
			}
			_mesa_hash_table_destroy(before, NULL);
			continue;
		}
		if (node->type == nir_cf_node_if)
			left = fold_if(f, nir_cf_node_as_if(node), set, there, loop);
		else
			fold_loop(f, nir_cf_node_as_loop(node), set, there);
		if (left && loop->masked && nir_cf_node_next(node) != NULL) {
			nir_def *still[PARTS] = { NULL };
			for (unsigned p = 0; p < f->parts; p++) {
				if ((set >> p & 1) != 0)
					still[p] = both(b, there[p], nir_load_reg(b, loop->on[p]));
			}
			nir_push_if(b, any(f, set, still));
			fold_nodes(f, nir_cf_node_next(node), set, still, loop);
			nir_pop_if(b, NULL);
			return true;
		}
	}
	return false;
}

/* ---- before and after */

static bool
stays(nir_def *def, void *data)
{
	(void)data;
	nir_block *block = nir_def_block(def);
	nir_foreach_use_including_if(use, def) {
		if (nir_src_is_if(use) || nir_src_use_instr(use)->block != block)
			return false;
	}
	return true;
}

static bool
through_register(nir_def *def, void *data)
{
	nir_builder *b = data;
	nir_def *reg = nir_decl_reg(b, def->num_components, def->bit_size, 0);
	nir_intrinsic_set_divergent(nir_instr_as_intrinsic(nir_def_instr(reg)), def->divergent);
	nir_rewrite_uses_to_load_reg(b, def, reg);
	b->cursor = nir_after_def(def);
	nir_store_reg(b, def, reg);
	return true;
}

/* What a SIMD group takes from one place is another value for each group, but Mesa's analysis has it the same for all where the instruction is a shuffle:
 * the groups that one thread does the work of would get the value of the last. For read_invocation it knows */
static bool
from_one_place(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	(void)b, (void)data;
	if (i->intrinsic != nir_intrinsic_shuffle || nir_src_is_divergent(&i->src[1]))
		return false;
	i->intrinsic = nir_intrinsic_read_invocation;
	return true;
}

/* How many threads of the GPU's a threadgroup of so many of the function's gets, and how many of the function's each of them is (`parts`; 1: the
 * function goes as it is) */
unsigned
fold_for(const uint16_t size[3], unsigned width, unsigned *parts)
{
	const unsigned threads = size[0] * size[1] * size[2], halves = width / 16;
	if (threads <= 16 || (width == 16 && threads <= 256)) {
		*parts = 1;
		return threads;
	}
	const unsigned groups = DIV_ROUND_UP(threads, width), times = DIV_ROUND_UP(groups, 16);
	*parts = halves * times;
	return 16 * DIV_ROUND_UP(groups, times);
}

/* The shader for threadgroups of its workgroup_size, made one for threadgroups that the GPU has. What it gives back is why it cannot be, or NULL. */
const char *
fold_threads(nir_shader *s, unsigned width, bool apart)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	struct fold f = { .s = s, .width = width, .halves = width / 16, .size = { s->info.workgroup_size[0], s->info.workgroup_size[1], s->info.workgroup_size[2] },
			  .apart = apart };
	f.hardware = fold_for(s->info.workgroup_size, width, &f.parts);
	if (f.parts == 1)
		return NULL;
	if (f.parts > PARTS)
		return "more threads than eight for each of the GPU's";
	/* fewer truths to carry about, and constants where they are used */
	bool more = true;
	for (unsigned k = 0; k < 8 && more; k++) {
		more = nir_opt_copy_prop(s);
		more |= nir_opt_remove_phis(s);
		more |= nir_opt_constant_folding(s);
		more |= nir_opt_dce(s);
		more |= nir_opt_dead_cf(s);
		more |= nir_opt_cse(s);
	}
	nir_lower_continue_constructs(s);
	nir_convert_to_lcssa(s, false, false);
	nir_rematerialize_derefs_in_use_blocks_impl(impl);
	nir_divergence_analysis_impl(impl, 0);
	if (f.parts > f.halves) {
		nir_shader_intrinsics_pass(s, from_one_place, nir_metadata_all, NULL);
		nir_divergence_analysis_impl(impl, nir_divergence_across_subgroups);
	}
	nir_foreach_block(block, impl)
		nir_lower_phis_to_regs_block(block, true);
	f.b = nir_builder_create(impl);
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			nir_def *def = nir_instr_def(instr);
			if (def == NULL || made_anew(def) || instr->type == nir_instr_type_deref || nir_foreach_def(instr, stays, NULL)
			    || (instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_decl_reg))
				continue;
			nir_foreach_def(instr, through_register, &f.b);
		}
	}
	nir_cf_list old;
	nir_cf_extract(&old, nir_before_impl(impl), nir_after_impl(impl));
	f.b.cursor = nir_before_impl(impl);
	for (unsigned p = 0; p < f.parts; p++) {
		f.map[p] = _mesa_pointer_hash_table_create(s);
		f.variables[p] = _mesa_pointer_hash_table_create(s);
	}
	struct looped none = { .masked = false };
	fold_list(&f, &old.list, (1u << f.parts) - 1, nobody_waits(), &none);
	nir_cf_delete(&old);
	impl->structured = true;
	nir_progress(true, impl, nir_metadata_none);
	nir_lower_reg_intrinsics_to_ssa(s);
	nir_opt_copy_prop(s);
	nir_opt_dce(s);
	nir_opt_cse(s);
	nir_validate_shader(s, "after fold.c");
	s->info.workgroup_size[0] = (uint16_t)f.hardware;
	s->info.workgroup_size[1] = s->info.workgroup_size[2] = 1;
	s->info.min_subgroup_size = s->info.max_subgroup_size = LANES;
	return f.wrong;
}
