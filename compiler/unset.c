// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* unset.c: buffers that are not set, where a function goes by an address.
 *
 * A buffer that is not set is V3DC_ZERO_BYTES of zeros, and a function that may read further gets a program without that buffer (v3dc_mixing.unset).
 * pipeline.c finds the buffer by its number. Behind a choice (a branch, a loop that goes from one buffer to another, a list of two pointers) there is
 * no number but an address, and which buffer it is counted from is known only while the program runs. So the address carries a truth along here: whether
 * it is counted from a buffer that is nothing. What is loaded there is one of the zeros then, and what is stored there goes nowhere. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_range_analysis.h"
#include "util/hash_table.h"
#include "util/u_dynarray.h"
#include "unset.h"

enum { LONGEST = 1000 }; /* steps that an address is followed back */
#define MIXED (1u << 31) /* worked out from the addresses of two buffers, as the distance between them */

struct addresses {
	nir_shader *s;
	unsigned count;                 /* of the values there were at first */
	uint32_t *from;                 /* for each value, the buffers from whose starts it may be counted, a bit each, or MIXED */
	uint32_t escapes;               /* of the buffers, those whose addresses are kept in memory or taken apart */
	/* what unset_addresses() does */
	uint32_t unset;
	nir_def **nothing;              /* for each value, whether it is counted from one of `unset`, or NULL as long as nobody has asked */
	/* what unset_reached() asks */
	uint8_t *seen;
	uint64_t added;                 /* the most that the ways to an address add */
	bool again;                     /* one of them comes by the same place twice */
	struct hash_table *bounds;
};

static int
address_source(const nir_intrinsic_instr *i)
{
	switch (i->intrinsic) {
	case nir_intrinsic_load_global: case nir_intrinsic_load_global_constant: case nir_intrinsic_global_atomic: case nir_intrinsic_global_atomic_swap:
		return 0;
	case nir_intrinsic_store_global:
		return 1;
	default:
		return -1;
	}
}

static uint32_t
from_of(const struct addresses *a, const nir_def *def)
{
	return def->index < a->count ? a->from[def->index] : 0;
}

/* Which side of a sum is the address, and the other is so many bytes: -1 if neither is, or both are */
static int
address_side(const struct addresses *a, const nir_alu_instr *sum)
{
	const uint32_t first = from_of(a, sum->src[0].src.ssa), second = from_of(a, sum->src[1].src.ssa);
	return first != 0 && second == 0 ? 0 : first == 0 && second != 0 && sum->op == nir_op_iadd ? 1 : -1;
}

/* The distance between two addresses that are counted from the same buffer, and from no other: a number, whatever lies there or nothing. (With two buffers it would say where
 * one lies from the other.) */
static bool
is_distance(const struct addresses *a, const nir_alu_instr *sum)
{
	for (unsigned k = 0; k < 2; k++) {
		const nir_def *less = sum->src[1 - k].src.ssa;
		if (sum->op == nir_op_isub && k != 0)
			break;
		if (sum->op == nir_op_iadd) {
			const nir_alu_instr *negated = nir_def_as_alu_or_null(less);
			if (negated == NULL || negated->op != nir_op_ineg)
				continue;
			less = negated->src[0].src.ssa;
		}
		const uint32_t from = from_of(a, sum->src[k].src.ssa);
		if (from != 0 && (from & (from - 1)) == 0 && from != MIXED && from == from_of(a, less))
			return true;
	}
	return false;
}

/* Address and a number of ones and then zeros: made a multiple of something */
static bool
is_rounding(const nir_alu_instr *alu)
{
	return alu->op == nir_op_iand && nir_src_is_const(alu->src[1].src) && nir_src_comp_as_uint(alu->src[1].src, alu->src[1].swizzle[0]) >= 0xffff0000;
}

/* From what is known of an instruction's sources, what holds for its result. `escapes`: also what is lost there */
static uint32_t
made_from(struct addresses *a, nir_instr *instr, bool escapes)
{
	uint32_t from = 0;
	if (instr->type == nir_instr_type_phi) {
		nir_foreach_phi_src(way, nir_instr_as_phi(instr))
			from |= from_of(a, way->src.ssa);
	} else if (instr->type == nir_instr_type_intrinsic) {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
		if (i->intrinsic == nir_intrinsic_load_ssbo_address)
			return nir_src_is_const(i->src[0]) && nir_src_as_uint(i->src[0]) < 31 ? 1u << nir_src_as_uint(i->src[0]) : 0;
		for (unsigned k = 0; k < nir_intrinsic_infos[i->intrinsic].num_srcs && escapes; k++)
			a->escapes |= address_source(i) == (int)k ? 0 : from_of(a, i->src[k].ssa);
	} else if (instr->type == nir_instr_type_alu) {
		const nir_alu_instr *alu = nir_instr_as_alu(instr);
		uint32_t each[4] = { 0 }, all = 0;
		const unsigned inputs = nir_op_infos[alu->op].num_inputs;
		for (unsigned k = 0; k < inputs; k++) {
			const uint32_t one = from_of(a, alu->src[k].src.ssa);
			each[MIN2(k, 3)] |= one;
			all |= one;
		}
		switch (alu->op) {
		case nir_op_mov: case nir_op_vec2: case nir_op_vec3: case nir_op_vec4:
			return all;
		case nir_op_bcsel:
			return each[1] | each[2];
		case nir_op_iadd: case nir_op_isub:
			return all == 0 || is_distance(a, alu) ? 0 : address_side(a, alu) >= 0 ? all : MIXED;
		case nir_op_ineg:
			return all != 0 ? MIXED : 0;
		case nir_op_ieq: case nir_op_ine: case nir_op_ult: case nir_op_uge: case nir_op_ilt: case nir_op_ige:
			return 0;
		default:
			if (is_rounding(alu))
				return each[0];
			/* (whether an address is a multiple of something: it is one that every buffer starts at) */
			if (alu->op == nir_op_iand && nir_src_is_const(alu->src[1].src) && nir_src_comp_as_uint(alu->src[1].src, alu->src[1].swizzle[0]) < 16)
				return 0;
			if (escapes)
				a->escapes |= all;
			return 0;
		}
	}
	return from;
}

/* Finds `from` for all values: round and round, as a loop's comes to its start only after its end. False: the function has no address of a buffer, or there is
 * no memory */
static bool
follow(struct addresses *a, nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool any = false, more;
	*a = (struct addresses){ .s = s, .count = impl->ssa_alloc };
	nir_foreach_block(block, impl)
		nir_foreach_instr(instr, block)
			any |= instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_ssbo_address;
	if (!any)
		return false;
	a->from = calloc(a->count, sizeof(*a->from));
	if (a->from == NULL)
		return false;
	do {
		more = false;
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				nir_def *def = nir_instr_def(instr);
				if (def == NULL)
					continue;
				const uint32_t from = a->from[def->index] | made_from(a, instr, false);
				more |= from != a->from[def->index];
				a->from[def->index] = from;
			}
		}
	} while (more);
	return true;
}

enum { LIST_WORDS = 64 }; /* of an array of the function's own, at most, whose every word gets a value of its own here */

/* The function's own arrays that addresses are put into, or NULL if there is none */
static struct set *
lists_of(nir_shader *s, const struct addresses *a)
{
	struct set *lists = NULL;
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			nir_intrinsic_instr *i = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (i == NULL || i->intrinsic != nir_intrinsic_store_deref || from_of(a, i->src[1].ssa) == 0)
				continue;
			nir_variable *list = nir_deref_instr_get_variable(nir_src_as_deref(i->src[0]));
			if (list == NULL || list->data.mode != nir_var_function_temp || glsl_get_aoa_size(list->type) > LIST_WORDS)
				continue;
			if (lists == NULL)
				lists = _mesa_pointer_set_create(NULL);
			if (lists != NULL)
				_mesa_set_add(lists, list);
		}
	}
	return lists;
}

/* With a value for each word of these, and a choice among them where only the thread knows the word, the addresses can be followed through. NULL: there is
 * none. Else the shader, or with `copy` one of its own, in which `a` is found anew; `a` has nothing then if there is no memory for it. */
static nir_shader *
open_lists(nir_shader *s, struct addresses *a, bool copy)
{
	struct set *lists = lists_of(s, a);
	if (lists == NULL)
		return NULL;
	if (copy) {
		_mesa_set_destroy(lists, NULL);
		s = nir_shader_clone(NULL, s);
		free(a->from);          /* (its values have other numbers) */
		lists = follow(a, s) ? lists_of(s, a) : NULL;
	}
	/* (what comes out of one may be put into another) */
	for (unsigned k = 0; k < 4 && lists != NULL; k++) {
		nir_lower_indirect_var_derefs_to_if_else_trees(s, lists);
		_mesa_set_destroy(lists, NULL);
		nir_lower_vars_to_ssa(s);
		free(a->from);
		lists = follow(a, s) ? lists_of(s, a) : NULL;
	}
	if (lists != NULL)
		_mesa_set_destroy(lists, NULL);
	return s;
}

/* ---- how far */

static uint64_t
most_of(struct addresses *a, const nir_alu_src *number)
{
	return number->src.ssa->bit_size > 32 ? UINT32_MAX : nir_unsigned_upper_bound(a->s, a->bounds, nir_get_scalar(number->src.ssa, number->swizzle[0]));
}

static void
ways_to(struct addresses *a, nir_def *def, unsigned depth)
{
	if (def->index >= a->count || a->from[def->index] == 0)
		return;
	if (a->seen[def->index] != 0 || depth > LONGEST) {
		a->again |= a->seen[def->index] != 2;
		return;
	}
	a->seen[def->index] = 1;
	nir_instr *made = nir_def_instr(def);
	if (made->type == nir_instr_type_phi) {
		nir_foreach_phi_src(way, nir_instr_as_phi(made))
			ways_to(a, way->src.ssa, depth + 1);
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		const int side = alu->op == nir_op_iadd || alu->op == nir_op_isub ? address_side(a, alu) : -1;
		if (side >= 0)
			a->added += alu->op == nir_op_isub ? UINT32_MAX : most_of(a, &alu->src[1 - side]);
		for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++)
			ways_to(a, alu->src[k].src.ssa, depth + 1);
	}
	a->seen[def->index] = 2;
}

uint32_t
unset_reached(nir_shader *s, uint32_t *kept)
{
	struct addresses a;
	uint32_t far = 0;
	*kept = 0;
	if (!follow(&a, s))
		return 0;
	nir_shader *opened = open_lists(s, &a, true); /* (in a copy: the program would be another one for it) */
	s = opened != NULL ? opened : s;
	if (a.from == NULL) {
		ralloc_free(opened);
		return ~0u >> 1;        /* perhaps all */
	}
	a.seen = malloc(a.count);
	a.bounds = _mesa_pointer_hash_table_create(NULL);
	nir_foreach_block(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr(instr, block) {
			if (nir_instr_def(instr) == NULL || instr->type != nir_instr_type_phi)
				made_from(&a, instr, true);
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			const int source = address_source(i);
			const uint32_t from = source < 0 ? 0 : from_of(&a, i->src[source].ssa);
			if (from == 0)
				continue;
			if ((from & MIXED) != 0)
				a.escapes |= from;
			if ((from & ~(far | MIXED)) == 0)
				continue;
			const nir_def *value = i->intrinsic == nir_intrinsic_store_global ? i->src[0].ssa : &i->def;
			const unsigned bytes = value->num_components * value->bit_size / 8;
			a.added = bytes;
			a.again = false;
			if (a.seen != NULL && a.bounds != NULL) {
				memset(a.seen, 0, a.count);
				ways_to(&a, i->src[source].ssa, 0);
			}
			/* (a loop that adds something each time: nobody counts how often) */
			if (a.seen == NULL || a.bounds == NULL || (a.again && a.added != bytes) || a.added > V3DC_ZERO_BYTES)
				far |= from & ~MIXED;
		}
	}
	/* where the distance of two addresses is kept, or added to one: nobody knows which buffers these were */
	if ((a.escapes & MIXED) != 0) {
		for (unsigned k = 0; k < a.count; k++)
			a.escapes |= a.from[k] & ~MIXED;
	}
	*kept = a.escapes & ~MIXED;
	if (a.bounds != NULL)
		_mesa_hash_table_destroy(a.bounds, NULL);
	free(a.seen);
	free(a.from);
	ralloc_free(opened);
	return far;
}

/* ---- nothing */

/* Whether the value, an address, is counted from one of the buffers `unset`; NULL: it is not, whatever way the program took */
static nir_def *
is_nothing(struct addresses *a, nir_builder *b, nir_def *def, unsigned depth)
{
	const uint32_t from = from_of(a, def);
	if ((from & a->unset) == 0 || (from & MIXED) != 0 || def->num_components != 1 || depth > LONGEST)
		return NULL;
	if (a->nothing[def->index] != NULL)
		return a->nothing[def->index];
	nir_instr *made = nir_def_instr(def);
	nir_def *answer = NULL;
	if (made->type == nir_instr_type_phi) {
		/* there before its ways are asked, as in a loop one of them asks it again */
		nir_phi_instr *phi = nir_instr_as_phi(made), *truth = nir_phi_instr_create(b->shader);
		nir_def_init(&truth->instr, &truth->def, 1, 1);
		a->nothing[def->index] = answer = &truth->def;
		nir_foreach_phi_src(way, phi) {
			nir_def *one = is_nothing(a, b, way->src.ssa, depth + 1);
			if (one == NULL) {
				b->cursor = nir_after_block_before_jump(way->pred);
				one = nir_imm_false(b);
			}
			nir_phi_instr_add_src(truth, way->pred, one);
		}
		b->cursor = nir_before_block(made->block);
		nir_builder_instr_insert(b, &truth->instr);
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		if (alu->op == nir_op_bcsel) {
			nir_def *ways[2] = { is_nothing(a, b, alu->src[1].src.ssa, depth + 1), is_nothing(a, b, alu->src[2].src.ssa, depth + 1) };
			b->cursor = nir_after_instr(made);
			if (ways[0] != NULL || ways[1] != NULL)
				answer = nir_bcsel(b, nir_channel(b, alu->src[0].src.ssa, alu->src[0].swizzle[0]), ways[0] != NULL ? ways[0] : nir_imm_false(b),
						   ways[1] != NULL ? ways[1] : nir_imm_false(b));
		} else {
			/* so many bytes behind an address, or the same made a multiple of something */
			const int side = alu->op == nir_op_iadd || alu->op == nir_op_isub ? address_side(a, alu) : alu->op == nir_op_mov || is_rounding(alu) ? 0 : -1;
			answer = side < 0 ? NULL : is_nothing(a, b, alu->src[side].src.ssa, depth + 1);
		}
	} else if (made->type == nir_instr_type_intrinsic) {
		b->cursor = nir_after_instr(made);
		answer = nir_imm_true(b);       /* (load_ssbo_address of one of them: `from` has no other bit) */
	}
	a->nothing[def->index] = answer;
	return answer;
}

void
unset_addresses(nir_shader *s, uint32_t unset)
{
	struct addresses a;
	if (unset == 0 || !follow(&a, s))
		return;
	open_lists(s, &a, false);
	if (a.from == NULL)
		return;
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_builder b = nir_builder_create(impl);
	a.unset = unset;
	a.nothing = calloc(a.count, sizeof(*a.nothing));
	/* the accesses first, as what is done to them makes new blocks */
	struct util_dynarray all;
	util_dynarray_init(&all, NULL);
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			const int source = instr->type == nir_instr_type_intrinsic ? address_source(nir_instr_as_intrinsic(instr)) : -1;
			if (source >= 0 && a.nothing != NULL && (from_of(&a, nir_instr_as_intrinsic(instr)->src[source].ssa) & unset) != 0)
				util_dynarray_append(&all, nir_instr_as_intrinsic(instr));
		}
	}
	util_dynarray_foreach(&all, nir_intrinsic_instr *, place) {
		nir_intrinsic_instr *i = *place;
		nir_src *address = &i->src[address_source(i)];
		nir_def *nothing = is_nothing(&a, &b, address->ssa, 0);
		if (nothing == NULL)
			continue;
		b.cursor = nir_before_instr(&i->instr);
		if (address_source(i) == 0 && nir_intrinsic_infos[i->intrinsic].num_srcs == 1) {
			/* a load of 16 bytes at most, and there are more zeros: those of any of these buffers */
			nir_def *zeros = nir_load_ssbo_address(&b, 1, 32, nir_imm_int(&b, ffs(from_of(&a, address->ssa) & unset) - 1), nir_imm_int(&b, 0));
			nir_src_rewrite(address, nir_bcsel(&b, nothing, zeros, address->ssa));
			continue;
		}
		/* a store, or something atomic, whose result is a zero then */
		const bool gives = nir_intrinsic_infos[i->intrinsic].has_dest;
		nir_def *none = gives ? nir_imm_zero(&b, i->def.num_components, i->def.bit_size) : NULL;
		nir_instr *copy = nir_instr_clone(s, &i->instr);
		nir_if *set = nir_push_if(&b, nir_inot(&b, nothing));
		nir_builder_instr_insert(&b, copy);
		nir_pop_if(&b, set);
		if (gives)
			nir_def_replace(&i->def, nir_if_phi(&b, nir_instr_def(copy), none));
		else
			nir_instr_remove(&i->instr);
	}
	util_dynarray_fini(&all);
	free(a.nothing);
	free(a.from);
	nir_progress(true, impl, nir_metadata_none);
}
