// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* sharing.c: lookups in which several lanes would get the same thing, made one for several of them.
 *
 * One lookup unit works for four QPUs, and a lookup takes it a clock for each of the 16 lanes, whether they ask for 4 bytes or for 16, and whether or not they all ask for the
 * same. Kernels that multiply matrices keep a row and a column in threadgroup memory, and there a lane reads a[lane / 8] and b[lane % 8] in each round of a short loop: of the 16
 * answers, 2 or 8 are different ones. So where a kernel makes M such lookups, at places that are the same distance apart, and each answer is the same for M lanes, one is enough:
 * each of the M lanes asks for another one of the M, and all of them take from one another what they need (an instruction for each number, V3D 7.1's `shuffle`).
 *
 * For this every address is taken apart into what all lanes have in common, whatever it is, and what is left for each of the 16. The threadgroup has to be of whole SIMD groups, so
 * that a lane's number is the lowest four bits of its thread's; and all lanes have to be there: nothing is done behind a branch that only some of them take. Between the first of the
 * lookups and the last nothing may be written and nothing waited for: then it does not matter which lane reads a place, or when. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "compiler/nir/nir_range_analysis.h"
#include "util/half_float.h"
#include "pipeline.h"
#include "sharing.h"
#include <math.h>

enum { LANES = 16, MOST_TERMS = 6, MOST_LOADS = 256, MOST_DEEP = 24 };

/* A number that all lanes have in common, so many times. `less`: it is what is left of `of`, a thread's or a lane's place, without what differs in the 16 lanes */
struct term {
	nir_scalar of;
	bool less;
	uint8_t shift;                  /* and of that without its lowest bits */
	uint32_t whole;                 /* it is a multiple of this, a power of two */
	uint32_t times;
};

struct place {
	unsigned count;
	struct term terms[MOST_TERMS];
	uint32_t lane[LANES];
	bool exact;                     /* the sum is the number itself, and not only its lowest 32 bits: terms[0], once, and what the lanes add */
	uint32_t most;                  /* then: it is not more than this */
};

struct found;

struct sharing {
	nir_shader *s;
	struct found *found;            /* for take_apart(), during one question */
	unsigned size[3];
	struct hash_table *zeros;       /* nir_def_num_lsb_zero()'s own table, for each_table() */
	bool *masks;                    /* NULL: some bits of a number that has bits of the lanes' as well as in common are not looked into. Else it is told that they were */
};

static uint32_t
lowest_bit(uint32_t x)
{
	return x & -x;
}

static bool
same_term(const struct term *a, const struct term *b)
{
	return nir_scalar_equal(a->of, b->of) && a->less == b->less && a->shift == b->shift;
}

/* Of a thread's place in one direction of its threadgroup, what the lanes make of it, and what the rest is a multiple of (0: nothing is left). false: neither */
static bool
of_lanes(const struct sharing *m, unsigned way, uint32_t lane[LANES], uint32_t *whole)
{
	const unsigned before = way == 0 ? 1 : way == 1 ? m->size[0] : m->size[0] * m->size[1], size = m->size[way];
	if (before >= LANES) {
		if (before % LANES != 0)
			return false;
		memset(lane, 0, LANES * sizeof(*lane));
		*whole = 1;
		return true;
	}
	if (LANES % before != 0)
		return false;
	const unsigned steps = LANES / before; /* so many places in this direction are in one SIMD group */
	if (size % steps != 0 && steps % size != 0)
		return false;
	for (unsigned l = 0; l < LANES; l++)
		lane[l] = l / before % MIN2(size, steps);
	*whole = size <= steps ? 0 : steps;
	return true;
}

static bool
place_of_thread(const struct sharing *m, nir_scalar s, struct place *p)
{
	const nir_intrinsic_instr *from = nir_def_as_intrinsic(s.def);
	uint32_t whole = 0;
	*p = (struct place){ .exact = true, .most = UINT32_MAX };
	switch (from->intrinsic) {
	case nir_intrinsic_load_subgroup_invocation:
		p->most = LANES - 1;
		break;
	case nir_intrinsic_load_local_invocation_index:
		p->most = m->size[0] * m->size[1] * m->size[2] - 1;
		whole = p->most < LANES ? 0 : LANES;
		break;
	case nir_intrinsic_load_local_invocation_id:
		p->most = m->size[s.comp] - 1;
		if (!of_lanes(m, s.comp, p->lane, &whole))
			return false;
		break;
	case nir_intrinsic_load_global_invocation_id:
		if (!of_lanes(m, s.comp, p->lane, &whole))
			return false;
		/* (the threadgroup's own place is a multiple of its size) */
		whole = whole == 0 ? MAX2(lowest_bit(m->size[s.comp]), 1) : MIN2(whole, lowest_bit(m->size[s.comp]));
		break;
	default:
		return false;
	}
	if (from->intrinsic == nir_intrinsic_load_subgroup_invocation || from->intrinsic == nir_intrinsic_load_local_invocation_index) {
		for (unsigned l = 0; l < LANES; l++)
			p->lane[l] = l;
	}
	if (whole != 0)
		p->terms[p->count++] = (struct term){ .of = s, .less = true, .whole = whole, .times = 1 };
	return true;
}

static bool
add(struct place *to, const struct place *other, uint32_t times)
{
	for (unsigned k = 0; k < other->count; k++) {
		unsigned at = 0;
		while (at < to->count && !same_term(&to->terms[at], &other->terms[k]))
			at++;
		if (at == to->count) {
			if (to->count == MOST_TERMS)
				return false;
			to->terms[to->count++] = other->terms[k];
			to->terms[at].times = 0;
		}
		to->terms[at].times += times * other->terms[k].times;
		if (to->terms[at].times == 0)
			to->terms[at] = to->terms[--to->count];
	}
	for (unsigned l = 0; l < LANES; l++)
		to->lane[l] += times * other->lane[l];
	to->exact = false;
	return true;
}

/* All that is in common is a multiple of `of`, a power of two */
static bool
is_whole(const struct place *p, uint32_t of)
{
	for (unsigned k = 0; k < p->count; k++) {
		if ((p->terms[k].whole * p->terms[k].times & (of - 1)) != 0)
			return false;
	}
	return true;
}

static bool take_apart(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep);

/* What one question about a place has found out so far. A number that is made of itself in each step, as those of a random generator are, is asked for twice or
 * more by each one after it: sixteen steps would take 27 s. The shader does not change during a question, so nothing here is ever out of date. The depth belongs to the
 * key: what is too deep from one side is near enough from another. */
struct found {
	struct hash_table *table;       /* NULL: only a few so far */
	unsigned asked;
};
enum { FEW = 48 };

/* What the lanes make of numbers that are other ones for each, with nothing in common */
static bool
calculate(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep)
{
	const nir_op op = nir_scalar_alu_op(s);
	const nir_op_info *info = &nir_op_infos[op];
	if (info->num_inputs > 4 || info->output_size != 0 || s.def->bit_size > 32)
		return false;
	nir_const_value in[4][LANES], out[LANES], *sources[4];
	unsigned bits = nir_alu_type_get_type_size(info->output_type) == 0 ? s.def->bit_size : 0;
	for (unsigned k = 0; k < info->num_inputs; k++) {
		struct place one;
		const nir_scalar from = nir_scalar_chase_alu_src(s, k);
		if (info->input_sizes[k] != 0 || from.def->bit_size > 32 || !take_apart(m, from, &one, deep) || one.count != 0)
			return false;
		if (nir_alu_type_get_type_size(info->input_types[k]) == 0)
			bits = from.def->bit_size;
		for (unsigned l = 0; l < LANES; l++)
			in[k][l] = nir_const_value_for_raw_uint(one.lane[l], from.def->bit_size);
		sources[k] = in[k];
	}
	nir_eval_const_opcode(op, out, NULL, LANES, bits, sources, 0);
	*p = (struct place){ .exact = true };
	for (unsigned l = 0; l < LANES; l++) {
		p->lane[l] = (uint32_t)nir_const_value_as_uint(out[l], s.def->bit_size);
		p->most = MAX2(p->most, p->lane[l]);
	}
	return true;
}

static bool
take_apart_op(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep)
{
	if (nir_op_infos[nir_scalar_alu_op(s)].num_inputs > 2 || nir_op_infos[nir_scalar_alu_op(s)].output_size != 0)
		return false;
	const bool two = nir_op_infos[nir_scalar_alu_op(s)].num_inputs == 2;
	/* (a constant comes second) */
	const bool turned = two && (nir_op_infos[nir_scalar_alu_op(s)].algebraic_properties & NIR_OP_IS_2SRC_COMMUTATIVE) != 0 && nir_scalar_is_const(nir_scalar_chase_alu_src(s, 0));
	const nir_scalar a = nir_scalar_chase_alu_src(s, turned);
	const nir_scalar b = two ? nir_scalar_chase_alu_src(s, !turned) : a;
	const bool number = two && nir_scalar_is_const(b);
	const uint32_t by = number ? (uint32_t)nir_scalar_as_uint(b) : 0;
	struct place other;
	switch (nir_scalar_alu_op(s)) {
	case nir_op_iadd:
	case nir_op_isub:
		if (s.def->bit_size != 32 || !take_apart(m, a, p, deep) || !take_apart(m, b, &other, deep))
			return false;
		return add(p, &other, nir_scalar_alu_op(s) == nir_op_iadd ? 1 : UINT32_MAX);
	case nir_op_ineg:
		*p = (struct place){ 0 };
		return s.def->bit_size == 32 && take_apart(m, a, &other, deep) && add(p, &other, UINT32_MAX);
	case nir_op_ishl:
	case nir_op_imul:
	case nir_op_umul24:
	case nir_op_imul24: {
		const bool cut = nir_scalar_alu_op(s) == nir_op_umul24 || nir_scalar_alu_op(s) == nir_op_imul24;
		if (s.def->bit_size != 32 || !number || !take_apart(m, a, &other, deep) || (cut && (!other.exact || other.most >= 1u << 23 || by >= 1u << 23)))
			return false;
		*p = (struct place){ 0 };
		return add(p, &other, nir_scalar_alu_op(s) == nir_op_ishl ? 1u << (by & 31) : by);
	}
	case nir_op_ushr: {
		const unsigned bits = by & 31;
		if (s.def->bit_size != 32 || !number || !take_apart(m, a, p, deep) || !p->exact || !is_whole(p, 1u << bits))
			return false;
		for (unsigned k = 0; k < p->count; k++) {
			p->terms[k].shift += bits;
			p->terms[k].whole >>= bits;
		}
		for (unsigned l = 0; l < LANES; l++)
			p->lane[l] >>= bits;
		p->most >>= bits;
		return true;
	}
	case nir_op_iand: {
		if (!number || !take_apart(m, a, p, deep))
			return false;
		const uint32_t bits = s.def->bit_size == 32 ? UINT32_MAX : (1u << s.def->bit_size) - 1;
		if (by != 0 && (by & (by + 1)) == 0 && is_whole(p, by + 1)) { /* the lowest bits */
			p->count = 0;
			p->exact = true;
			p->most = by;
			for (unsigned l = 0; l < LANES; l++)
				p->lane[l] &= by;
			return true;
		}
		if (by != 0 && (by & (by + 1)) == 0 && p->exact && p->most <= by) /* all there are */
			return true;
		const uint32_t low = ~by & bits; /* all but the lowest */
		if (low != 0 && (low & (low + 1)) == 0 && is_whole(p, low + 1)) {
			for (unsigned l = 0; l < LANES; l++)
				p->lane[l] &= ~low;
			return true;
		}
		/* What is in common has none of the bits that the lanes have: some bits of the one and some of the other. The first are a number of their own */
		uint32_t lanes = 0, common = 0;
		for (unsigned l = 0; l < LANES; l++)
			lanes |= p->lane[l];
		lanes = lanes == 0 ? 1 : lanes > INT32_MAX ? 0 : 1u << util_last_bit(lanes);
		if (s.def->bit_size != 32 || lanes == 0 || !is_whole(p, lanes) || m->masks == NULL)
			return false;
		*m->masks = true;
		common = p->count == 0 ? 0 : by & ~(lanes - 1);
		p->most = p->exact ? MIN2(p->most, by) : by;
		p->exact = true;
		p->count = common != 0;
		p->terms[0] = (struct term){ .of = s, .less = true, .whole = lowest_bit(common), .times = 1 };
		for (unsigned l = 0; l < LANES; l++)
			p->lane[l] &= by;
		return true;
	}
	case nir_op_ior:
	case nir_op_ixor: { /* bits that only the lanes have */
		const uint32_t whole = 1u << util_last_bit(by & INT32_MAX);
		if (s.def->bit_size != 32 || !number || by > INT32_MAX || !take_apart(m, a, p, deep) || !is_whole(p, whole))
			return false;
		p->most = 0;
		for (unsigned l = 0; l < LANES; l++)
			p->lane[l] = nir_scalar_alu_op(s) == nir_op_ior ? p->lane[l] | by : p->lane[l] ^ by;
		if (p->count != 0)
			p->exact = false;
		for (unsigned l = 0; l < LANES && p->count == 0; l++)
			p->most = MAX2(p->most, p->lane[l]);
		return true;
	}
	case nir_op_u2u8:
	case nir_op_u2u16:
	case nir_op_u2u32:
		return a.def->bit_size <= 32 && take_apart(m, a, p, deep) && p->exact && (s.def->bit_size == 32 || p->most < 1u << s.def->bit_size);
	default:
		return false;
	}
}

/* All lanes that are here have the same value. What a loop made that they leave at different times is another one for each, behind it */
static bool
is_common(nir_def *def)
{
	if (def->divergent)
		return false;
	for (nir_cf_node *node = &nir_def_block(def)->cf_node; node != NULL; node = node->parent) {
		if (node->type == nir_cf_node_loop && nir_loop_is_divergent(nir_cf_node_as_loop(node)))
			return false;
	}
	return true;
}

/* A number that a loop begins with another one for each lane, and to which it adds in each round what all have in common */
static bool
goes_on_together(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep)
{
	nir_instr *instr = nir_def_instr(s.def);
	if (instr->type != nir_instr_type_phi || s.def->bit_size != 32 || s.def->num_components != 1 || !s.def->divergent)
		return false;
	nir_loop *loop = instr->block->cf_node.parent->type == nir_cf_node_loop ? nir_cf_node_as_loop(instr->block->cf_node.parent) : NULL;
	if (loop == NULL || instr->block != nir_loop_first_block(loop) || nir_loop_is_divergent(loop) || exec_list_length(&nir_instr_as_phi(instr)->srcs) != 2)
		return false;
	nir_scalar first = s, last = s;
	nir_foreach_phi_src(src, nir_instr_as_phi(instr)) {
		if (src->pred == nir_cf_node_as_block(nir_cf_node_prev(&loop->cf_node)))
			first = nir_get_scalar(src->src.ssa, 0);
		else
			last = nir_get_scalar(src->src.ssa, 0);
	}
	for (unsigned k = 0; k < MOST_DEEP; k++) {
		last = nir_scalar_chase_movs(last);
		if (nir_scalar_equal(last, s))
			break;
		if (!nir_scalar_is_alu(last) || nir_scalar_alu_op(last) != nir_op_iadd)
			return false;
		const nir_scalar a = nir_scalar_chase_alu_src(last, 0), b = nir_scalar_chase_alu_src(last, 1);
		if (is_common(a.def))
			last = b;
		else if (is_common(b.def))
			last = a;
		else
			return false;
	}
	struct place start;
	if (!nir_scalar_equal(last, s) || nir_scalar_equal(first, s) || !take_apart(m, first, &start, deep + 1))
		return false;
	*p = (struct place){ .count = 1, .terms = { { .of = s, .less = true, .whole = 1, .times = 1 } } };
	memcpy(p->lane, start.lane, sizeof(p->lane));
	return true;
}

static bool
take_apart_anew(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep)
{
	if (nir_scalar_is_const(s)) {
		*p = (struct place){ .exact = true, .most = (uint32_t)nir_scalar_as_uint(s) };
		for (unsigned l = 0; l < LANES; l++)
			p->lane[l] = p->most;
		return true;
	}
	if (nir_scalar_is_alu(s) && (take_apart_op(m, s, p, deep + 1) || calculate(m, s, p, deep + 1)))
		return true;
	if (nir_scalar_is_intrinsic(s) && place_of_thread(m, s, p))
		return true;
	if (goes_on_together(m, s, p, deep))
		return true;
	if (!is_common(s.def))
		return false;
	*p = (struct place){ .count = 1, .terms = { { .of = s, .whole = 1, .times = 1 } }, .exact = true,
			     .most = s.def->bit_size == 32 ? UINT32_MAX : (1u << s.def->bit_size) - 1 };
	return true;
}

static bool
take_apart(const struct sharing *m, nir_scalar s, struct place *p, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (s.def->bit_size > 32 || deep == MOST_DEEP)
		return false;
	if (deep == 0) {
		struct found found = { 0 };
		struct sharing with = *m;
		with.found = &found;
		const bool is = take_apart_anew(&with, s, p, 0);
		_mesa_hash_table_destroy(found.table, NULL);
		return is;
	}
	struct found *found = m->found;
	if (found->table == NULL) {
		if (++found->asked <= FEW)
			return take_apart_anew(m, s, p, deep);
		found->table = _mesa_pointer_hash_table_create(NULL);
	}
	const void *key = (const void *)(((uintptr_t)s.def->index + 1) << 9 | s.comp << 5 | deep);
	const struct hash_entry *entry = _mesa_hash_table_search(found->table, key);
	if (entry != NULL) {
		if (entry->data != NULL)
			*p = *(const struct place *)entry->data;
		return entry->data != NULL;
	}
	const bool is = take_apart_anew(m, s, p, deep);
	struct place *kept = is ? ralloc(found->table, struct place) : NULL;
	if (is)
		*kept = *p;
	_mesa_hash_table_insert(found->table, key, kept);
	return is;
}

struct load {
	nir_intrinsic_instr *instr;
	unsigned order;
	struct place place;
	bool known;                     /* `place` is */
	bool done;
};

/* Where a load's address is. -1: none of those */
static int
address_of(const nir_intrinsic_instr *load)
{
	switch (load->intrinsic) {
	case nir_intrinsic_load_shared: return 0;
	case nir_intrinsic_load_ssbo: return 1;
	default: return -1;
	}
}

/* The two read the same things in the same lanes, only so many bytes apart */
static bool
is_beside(const struct load *a, const struct load *b)
{
	const nir_intrinsic_instr *x = a->instr, *y = b->instr;
	if (x->intrinsic != y->intrinsic || x->def.num_components != y->def.num_components || nir_intrinsic_access(x) != nir_intrinsic_access(y)
	    || (nir_intrinsic_has_base(x) && nir_intrinsic_base(x) != nir_intrinsic_base(y))
	    || (address_of(x) == 1 && !nir_scalar_equal(nir_scalar_chase_movs(nir_get_scalar(x->src[0].ssa, 0)), nir_scalar_chase_movs(nir_get_scalar(y->src[0].ssa, 0))))
	    || a->place.count != b->place.count)
		return false;
	for (unsigned l = 1; l < LANES; l++) {
		if (a->place.lane[l] - a->place.lane[0] != b->place.lane[l] - b->place.lane[0])
			return false;
	}
	for (unsigned k = 0; k < a->place.count; k++) {
		unsigned at = 0;
		while (at < b->place.count && !same_term(&a->place.terms[k], &b->place.terms[at]))
			at++;
		if (at == b->place.count || a->place.terms[k].times != b->place.terms[at].times)
			return false;
	}
	return true;
}

/* How many lanes get the same, a power of two: those that follow one another (`*beside`), or those with the same lowest bits */
static unsigned
alike(const struct place *p, bool *beside)
{
	unsigned next = LANES, again = 1; /* lanes in a row; and lanes after which it begins again */
	for (unsigned l = 0; l < LANES; l++) {
		while (p->lane[l] != p->lane[l & ~(next - 1)])
			next /= 2;
	}
	for (; again < LANES; again *= 2) {
		unsigned l = again;
		while (l < LANES && p->lane[l] == p->lane[l & (again - 1)])
			l++;
		if (l == LANES)
			break;
	}
	*beside = next >= LANES / again;
	return MAX2(next, LANES / again);
}

/* What the lookups of one kind have in common: they read the same things in the same lanes, only so many bytes apart */
struct kind {
	unsigned same;                  /* lanes that get the same */
	bool beside;
	nir_def *address;               /* of the one that is written first */
	uint32_t start;                 /* and where it reads for lane 0, beside what is in common */
	/* Where the next lookup goes, once there has been one: in front of the first that uses it, so that one is on its way while the last one is used; and the
	 * place of that one among the loads */
	nir_instr *before;
	unsigned order;
};

/* One lookup in the place of `count` ones, the first of which is of[0]; each is `step` bytes after the one before */
static void
share(struct load **of, unsigned count, uint32_t step, struct kind *kind)
{
	const unsigned apart = LANES / kind->same;
	unsigned first = 0;
	for (unsigned k = 1; k < count; k++)
		first = of[k]->order < of[first]->order ? k : first;
	nir_intrinsic_instr *was = of[first]->instr;
	/* (the groups come by their addresses, and this one may be written before the last one) */
	nir_builder b = nir_builder_at(nir_before_instr(kind->before != NULL && kind->order <= of[first]->order ? kind->before : &was->instr));
	nir_def *lane = nir_load_subgroup_invocation(&b);
	/* which one of them a lane asks for, and, for the k-th, which lane asked for it that would get the same */
	nir_def *which = kind->beside ? nir_iand_imm(&b, lane, count - 1) : nir_iand_imm(&b, nir_ushr_imm(&b, lane, util_logbase2(apart)), count - 1);
	nir_def *mine = nir_iand_imm(&b, lane, kind->beside ? (LANES - 1) & ~(count - 1) : apart - 1);
	nir_def *address = nir_iadd_imm(&b, nir_iadd(&b, kind->address, nir_imul_imm(&b, which, step)), of[0]->place.lane[0] - kind->start);
	nir_intrinsic_instr *all = nir_instr_as_intrinsic(nir_instr_clone(b.shader, &was->instr));
	all->src[address_of(was)] = nir_src_for_ssa(address);
	uint32_t multiple = MIN2(nir_intrinsic_align_mul(was), lowest_bit(step)), offset = nir_intrinsic_align_offset(of[0]->instr);
	multiple = MIN2(multiple, nir_intrinsic_align_mul(of[0]->instr));
	nir_intrinsic_set_align(all, multiple, offset & (multiple - 1));
	nir_builder_instr_insert(&b, &all->instr);
	kind->order = of[first]->order;
	for (unsigned k = 0; k < count; k++) {
		nir_intrinsic_instr *one = of[k]->instr;
		b.cursor = nir_before_instr(&one->instr);
		nir_def *from = nir_ior_imm(&b, mine, kind->beside ? k : k * apart), *parts[NIR_MAX_VEC_COMPONENTS];
		for (unsigned c = 0; c < one->def.num_components; c++)
			parts[c] = nir_shuffle(&b, nir_channel(&b, &all->def, c), from);
		if (k == first)
			kind->before = nir_def_instr(parts[0]);
		nir_def_replace(&one->def, nir_vec(&b, parts, one->def.num_components));
		of[k]->done = true;
	}
}

static int
by_address(const void *a, const void *b)
{
	const struct load *const *x = a, *const *y = b;
	const uint32_t p = (*x)->place.lane[0], q = (*y)->place.lane[0];
	return p != q ? (p < q ? -1 : 1) : (int)(*x)->order - (int)(*y)->order;
}

static struct load *
at_address(struct load **list, unsigned count, uint32_t address)
{
	for (unsigned k = 0; k < count; k++) {
		if (!list[k]->done && list[k]->place.lane[0] == address)
			return list[k];
	}
	return NULL;
}

/* The loads between two that write or wait */
static bool
share_between(struct load *loads, unsigned count)
{
	bool progress = false;
	struct load *list[MOST_LOADS];
	for (unsigned i = 0; i < count; i++) {
		if (loads[i].done)
			continue;
		/* (the first of its kind is also the one that is written first) */
		struct kind kind = { .address = loads[i].instr->src[address_of(loads[i].instr)].ssa, .start = loads[i].place.lane[0] };
		kind.same = alike(&loads[i].place, &kind.beside);
		unsigned n = 0;
		for (unsigned k = i; k < count && kind.same > 1; k++) {
			if (!loads[k].done && is_beside(&loads[i], &loads[k]))
				list[n++] = &loads[k];
		}
		qsort(list, n, sizeof(*list), by_address);
		for (unsigned most = kind.same; most > 1; most /= 2) {
			for (unsigned k = 0; k + most <= n; k++) {
				for (unsigned next = k + 1; next < n && !list[k]->done; next++) {
					const uint32_t step = list[next]->place.lane[0] - list[k]->place.lane[0];
					struct load *of[LANES] = { list[k] };
					unsigned found = 1;
					if (list[next]->done || step == 0)
						continue;
					while (found < most && (of[found] = at_address(list, n, list[k]->place.lane[0] + found * step)) != NULL)
						found++;
					if (found < most)
						continue;
					share(of, most, step, &kind);
					progress = true;
				}
			}
		}
		loads[i].done = true;
	}
	return progress;
}

/* Rows of numbers of which each lane reads one, the next lane the next one, as a filter does that goes down or along the lines of a picture: a lookup brings a word for each lane and
 * takes as long as with four. So one lookup is made of up to four such rows. Of each four lanes that follow one another the first asks for four words of the first row, the second for
 * those of the second, and each takes what it needs from the four: a `shuffle` for each of the four words, and the one that is its own. Two rows of which each lane reads two words
 * are one lookup too, also in threadgroup memory: what lanes share there comes to be such rows, as in a convolution.
 *
 * It is not for a function that calculates for longer than it reads: lookups go on behind the arithmetic, and only the longer of the two counts. */
enum { FOUR = 4, MOST_ROWS = 4, CLOCKS_OF_LOOKUP = 54 }; /* (of a QPU, of which four share the unit for lookups: tools/clocks.m) */

/* Whether `s` is there before `at`, or can be: what it is made of only calculates. `move`: it is moved there */
static bool
comes_before(nir_def *def, nir_instr *at, bool move, unsigned deep)
{
	nir_instr *instr = nir_def_instr(def);
	if (instr->block != at->block || instr->index < at->index)
		return true;
	if (deep == MOST_DEEP)
		return false;
	if (instr->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(instr);
		for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++) {
			if (!comes_before(alu->src[k].src.ssa, at, move, deep + 1))
				return false;
		}
	} else if (instr->type == nir_instr_type_intrinsic) {
		const nir_intrinsic_op op = nir_instr_as_intrinsic(instr)->intrinsic;
		if (!nir_intrinsic_can_reorder(nir_instr_as_intrinsic(instr)) || nir_intrinsic_infos[op].num_srcs != 0)
			return false;
	} else if (instr->type != nir_instr_type_load_const) {
		return false;
	}
	if (move) {
		nir_instr_move(nir_before_instr(at), instr);
		instr->index = 0; /* (until they are counted again, right after the change) */
	}
	return true;
}

/* So many words for each lane, one behind the other for the lanes of each four (of each two, if a lane reads two) */
static bool
is_row(const struct load *load)
{
	const unsigned words = load->instr->def.num_components;
	if (load->done || !load->known || (words != 2 && (words != 1 || address_of(load->instr) != 1)))
		return false;
	const unsigned lanes = FOUR / words;
	for (unsigned l = 0; l < LANES; l++) {
		if (load->place.lane[l] - load->place.lane[l & ~(lanes - 1)] != 4 * words * (l & (lanes - 1)))
			return false;
	}
	return true;
}

static nir_def *
one_of(nir_builder *b, nir_def *const *from, unsigned count, nir_def *const *bits)
{
	nir_def *left[FOUR];
	memcpy(left, from, count * sizeof(*left));
	for (unsigned bit = 0; count > 1; bit++, count = (count + 1) / 2) {
		for (unsigned k = 0; k < count; k += 2)
			left[k / 2] = k + 1 < count ? nir_bcsel(b, bits[bit], left[k + 1], left[k]) : left[k];
	}
	return left[0];
}

static nir_instr *
first_of(struct load *const *of, unsigned count)
{
	nir_instr *first = &of[0]->instr->instr;
	for (unsigned k = 1; k < count; k++)
		first = of[k]->instr->instr.index < first->index ? &of[k]->instr->instr : first;
	return first;
}

static void
join_rows(struct load **of, unsigned count)
{
	nir_intrinsic_instr *was = of[0]->instr;
	nir_instr *first = first_of(of, count); /* (what join_taps() has made is not listed in the order of the program) */
	const unsigned words = was->def.num_components, lanes = FOUR / words;
	nir_def *addresses[MOST_ROWS], *all_from[MOST_ROWS];
	bool steps = true;
	for (unsigned k = 0; k < count; k++) {
		addresses[k] = of[k]->instr->src[address_of(was)].ssa;
		comes_before(addresses[k], first, true, 0);
		steps &= is_beside(of[0], of[k]) && of[k]->place.lane[0] - of[0]->place.lane[0] == k * (of[1]->place.lane[0] - of[0]->place.lane[0]);
	}
	nir_builder b = nir_builder_at(nir_before_instr(first));
	nir_def *lane = nir_load_subgroup_invocation(&b), *row = nir_iand_imm(&b, lane, lanes - 1), *address;
	nir_def *bits[2] = { nir_ine_imm(&b, nir_iand_imm(&b, lane, 1), 0), nir_ine_imm(&b, nir_iand_imm(&b, lane, 2), 0) };
	if (steps && count == lanes)
		address = nir_iadd(&b, addresses[0], nir_imul_imm(&b, row, of[1]->place.lane[0] - of[0]->place.lane[0] - 4 * words));
	else
		address = nir_isub(&b, one_of(&b, addresses, count, bits), nir_imul_imm(&b, row, 4 * words));
	nir_intrinsic_instr *all = nir_intrinsic_instr_create(b.shader, was->intrinsic);
	nir_intrinsic_copy_const_indices(all, was);
	all->num_components = FOUR;
	nir_def_init(&all->instr, &all->def, FOUR, 32);
	if (address_of(was) == 1)
		all->src[0] = nir_src_for_ssa(was->src[0].ssa);
	all->src[address_of(was)] = nir_src_for_ssa(address);
	nir_intrinsic_set_align(all, 4, 0);
	nir_builder_instr_insert(&b, &all->instr);
	nir_def *lanes_first = nir_iand_imm(&b, lane, (LANES - 1) & ~(lanes - 1));
	for (unsigned k = 0; k < count; k++)
		all_from[k] = nir_ior_imm(&b, lanes_first, k);
	for (unsigned k = 0; k < count; k++) {
		nir_intrinsic_instr *one = of[k]->instr;
		nir_def *parts[2];
		b.cursor = nir_before_instr(&one->instr);
		for (unsigned c = 0; c < words; c++) {
			nir_def *each[FOUR];
			for (unsigned l = 0; l < lanes; l++)
				each[l] = nir_shuffle(&b, nir_channel(&b, &all->def, l * words + c), all_from[k]);
			parts[c] = one_of(&b, each, lanes, bits);
		}
		nir_def_replace(&one->def, nir_vec(&b, parts, words));
		of[k]->done = true;
	}
}

/* Two lookups in one and the same buffer, or both in threadgroup memory */
static bool
same_buffer(const nir_intrinsic_instr *a, const nir_intrinsic_instr *b)
{
	if (address_of(a) == 0 && address_of(b) == 0)
		return nir_intrinsic_base(a) == nir_intrinsic_base(b);
	return address_of(a) == 1 && address_of(b) == 1 && nir_intrinsic_access(a) == nir_intrinsic_access(b)
		&& nir_scalar_equal(nir_scalar_chase_movs(nir_get_scalar(a->src[0].ssa, 0)), nir_scalar_chase_movs(nir_get_scalar(b->src[0].ssa, 0)));
}

/* What the block's lookups and its arithmetic take, in clocks of a QPU. Lookups go on behind the arithmetic: the longer of the two counts */
struct waits {
	int lookups, others;
};

static bool
is_quicker(struct waits *w, int lookups, int others)
{
	const struct waits after = { w->lookups - lookups, w->others + others };
	if (MAX2(after.lookups * CLOCKS_OF_LOOKUP, after.others) >= MAX2(w->lookups * CLOCKS_OF_LOOKUP, w->others))
		return false;
	*w = after;
	return true;
}

/* Taps: a filter that goes along a line reads the same thing for one lane that it reads for the lane beside it a round later, whatever it does at the picture's edges. Where the
 * addresses of several lookups are made by the same instructions, and differ only in what is added to a number that goes up by the same from lane to lane, so many lanes on, two
 * lookups up to 16 lanes apart have all that those between them would bring: two instructions that hand it from lane to lane, and one that says which of them has it. */
enum { MOST_TAPS = 128 };

struct tap {
	struct load *load;
	unsigned part;                  /* which of its words */
	int at;                         /* so many lanes on from the first one's */
};

/* `b` is for lane l what `a` is for the lane l + *by (*found: this is known), as far as what differs among lanes goes */
static bool
is_lanes_on(const struct sharing *m, nir_scalar a, nir_scalar b, int *by, bool *found, unsigned deep)
{
	a = nir_scalar_chase_movs(a);
	b = nir_scalar_chase_movs(b);
	if (nir_scalar_equal(a, b) && is_common(a.def))
		return true;
	struct place x, y;
	if (a.def->bit_size == 32 && b.def->bit_size == 32 && take_apart(m, a, &x, 0) && take_apart(m, b, &y, 0)) {
		if (x.count != y.count)
			return false;
		for (unsigned k = 0; k < x.count; k++) {
			unsigned at = 0;
			while (at < y.count && !same_term(&x.terms[k], &y.terms[at]))
				at++;
			if (at == y.count || x.terms[k].times != y.terms[at].times)
				return false;
		}
		const int32_t each = (int32_t)(x.lane[1] - x.lane[0]), more = (int32_t)(y.lane[0] - x.lane[0]);
		for (unsigned l = 0; l < LANES; l++) {
			if (x.lane[l] - x.lane[0] != l * (uint32_t)each || y.lane[l] - x.lane[l] != (uint32_t)more)
				return false;
		}
		if (each == 0)
			return more == 0;
		if (more % each != 0 || abs(more / each) > MOST_TAPS || (*found && *by != more / each))
			return false;
		*by = more / each;
		*found = true;
		return true;
	}
	if (deep == 10 || !nir_scalar_is_alu(a) || !nir_scalar_is_alu(b) || nir_scalar_alu_op(a) != nir_scalar_alu_op(b) || a.def->bit_size != b.def->bit_size)
		return false;
	const nir_op_info *info = &nir_op_infos[nir_scalar_alu_op(a)];
	if (info->output_size != 0)
		return false;
	for (unsigned k = 0; k < info->num_inputs; k++) {
		if (info->input_sizes[k] != 0 || !is_lanes_on(m, nir_scalar_chase_alu_src(a, k), nir_scalar_chase_alu_src(b, k), by, found, deep + 1))
			return false;
	}
	return true;
}

/* The next lane reads the next word */
static bool
is_line(const struct load *load)
{
	for (unsigned l = 1; l < LANES && load->known; l++) {
		if (load->place.lane[l] - load->place.lane[0] != 4 * l)
			return false;
	}
	return load->known;
}

static int
by_tap(const void *a, const void *b)
{
	const struct tap *x = a, *y = b;
	return x->at != y->at ? x->at - y->at : (int)x->load->order - (int)y->load->order;
}

/* One word for each lane, `at`: the first of the lookups that are to be made of it */
static nir_def *
word_of_tap(const struct sharing *m, const struct tap *tap, nir_instr *at, struct load *made)
{
	nir_intrinsic_instr *was = tap->load->instr;
	nir_builder b = nir_builder_at(nir_before_instr(at));
	nir_def *address = nir_iadd_imm(&b, was->src[1].ssa, 4 * tap->part);
	nir_intrinsic_instr *one = nir_intrinsic_instr_create(b.shader, was->intrinsic);
	nir_intrinsic_copy_const_indices(one, was);
	one->num_components = 1;
	nir_def_init(&one->instr, &one->def, 1, 32);
	one->src[0] = nir_src_for_ssa(was->src[0].ssa);
	one->src[1] = nir_src_for_ssa(address);
	nir_intrinsic_set_align(one, 4, 0);
	nir_builder_instr_insert(&b, &one->instr);
	*made = (struct load){ .instr = one, .order = tap->load->order };
	made->known = take_apart(m, nir_get_scalar(address, 0), &made->place, 0);
	return &one->def;
}

/* The lookups of taps[0] to taps[count - 1], in the order of their places, by a few of them, which come to the end of `loads` */
static void
join_taps(const struct sharing *m, struct tap *taps, unsigned count, const unsigned *kept, unsigned keeps, struct load *loads, unsigned *loaded)
{
	nir_instr *at = &taps[0].load->instr->instr;
	for (unsigned k = 1; k < count; k++) {
		if (taps[k].load->instr->instr.index < at->index)
			at = &taps[k].load->instr->instr;
	}
	nir_def *words[MOST_TAPS], *values[MOST_TAPS];
	for (unsigned k = 0; k < keeps; k++) {
		comes_before(taps[kept[k]].load->instr->src[1].ssa, at, true, 0);
		words[k] = word_of_tap(m, &taps[kept[k]], at, &loads[(*loaded)++]);
	}
	nir_builder b = nir_builder_at(nir_before_instr(at));
	nir_def *lane = nir_load_subgroup_invocation(&b);
	unsigned after = 1;
	for (unsigned k = 0; k < count; k++) {
		while (after + 1 < keeps && taps[k].at > taps[kept[after]].at)
			after++;
		const int first = taps[kept[after - 1]].at, last = taps[kept[after]].at, on = taps[k].at - first;
		b.cursor = nir_before_instr(&taps[k].load->instr->instr);
		if (k > 0 && taps[k].at == taps[k - 1].at && taps[k].load->order > taps[k - 1].load->order) {
			values[k] = values[k - 1];
		} else if (on == 0) {
			values[k] = words[after - 1];
		} else if (taps[k].at == last) {
			values[k] = words[after];
		} else { /* lane l needs what lane l + on has of the first, or lane l + on - (last - first) of the last */
			nir_def *here = nir_shuffle(&b, words[after - 1], nir_iand_imm(&b, nir_iadd_imm(&b, lane, on), LANES - 1));
			nir_def *there = nir_shuffle(&b, words[after], nir_iand_imm(&b, nir_iadd_imm(&b, lane, taps[k].at - last), LANES - 1));
			values[k] = nir_bcsel(&b, nir_ult_imm(&b, lane, LANES - on), here, there);
		}
	}
	for (unsigned k = 0; k < count; k++) {
		nir_intrinsic_instr *one = taps[k].load->instr;
		if (taps[k].load->done)
			continue;
		nir_def *parts[NIR_MAX_VEC_COMPONENTS] = { NULL };
		for (unsigned i = 0; i < count; i++) {
			if (taps[i].load == taps[k].load)
				parts[taps[i].part] = values[i];
		}
		b.cursor = nir_before_instr(&one->instr);
		nir_def_replace(&one->def, nir_vec(&b, parts, one->def.num_components));
		taps[k].load->done = true;
	}
}

/* The loads between two that write or wait, in the order in which they are written */
static bool
join_taps_between(const struct sharing *m, struct load *loads, unsigned *count, struct waits *waits)
{
	struct tap *taps = malloc(MOST_TAPS * sizeof(*taps));
	const unsigned all = *count;
	bool progress = false;
	for (unsigned i = 0; i < all && taps != NULL; i++) {
		if (loads[i].done || address_of(loads[i].instr) != 1)
			continue;
		const bool line = is_line(&loads[i]);
		unsigned n = 0, lookups = 0;
		int span = 0;
		for (unsigned k = i; k < all; k++) {
			int on = 0;
			bool found = false;
			nir_intrinsic_instr *load = loads[k].instr;
			const unsigned words = loads[k].done ? 0 : load->def.num_components;
			if (loads[k].done || !same_buffer(loads[i].instr, load) || n + words > MOST_TAPS || (words > 1 && !line)
			    || !is_lanes_on(m, nir_get_scalar(loads[i].instr->src[1].ssa, 0), nir_get_scalar(load->src[1].ssa, 0), &on, &found, 0) || !found
			    || !comes_before(load->src[1].ssa, &loads[i].instr->instr, false, 0))
				continue;
			for (unsigned part = 0; part < words; part++)
				taps[n++] = (struct tap){ .load = &loads[k], .part = part, .at = on + (int)part };
			lookups++;
		}
		if (lookups < 2 || n < 3)
			continue;
		qsort(taps, n, sizeof(*taps), by_tap);
		unsigned kept[MOST_TAPS] = { 0 }, keeps = 1, between = 0;
		for (unsigned k = 1; k < n; k++) {
			if (taps[k].at - taps[kept[keeps - 1]].at > LANES || k == n - 1) {
				const bool fits = taps[k].at - taps[kept[keeps - 1]].at <= LANES;
				if (!fits && taps[k - 1].at != taps[kept[keeps - 1]].at) {
					kept[keeps++] = k - 1;
					k--;
				} else {
					kept[keeps++] = k;
				}
			}
		}
		for (unsigned k = 1; k < keeps; k++)
			between += kept[k] - kept[k - 1] - 1;
		span = taps[n - 1].at - taps[0].at;
		/* (words of a line are joined further, four rows for a lookup) */
		const unsigned after = line && m->s->reads_on ? DIV_ROUND_UP(keeps, MOST_ROWS) : keeps;
		if (span == 0 || after >= lookups || all + keeps > MOST_LOADS || *count + keeps > MOST_LOADS || !is_quicker(waits, lookups - after, 4 * between + 6 * line * keeps))
			continue;
		join_taps(m, taps, n, kept, keeps, loads, count);
		nir_index_instrs(nir_cf_node_get_function(&loads[*count - 1].instr->instr.block->cf_node));
		progress = true;
	}
	free(taps);
	return progress;
}

/* The loads between two that write or wait, in the order in which they are written */
static bool
join_rows_between(struct load *loads, unsigned count, struct waits *waits)
{
	bool progress = false;
	for (unsigned i = 0; i < count; i++) {
		if (!is_row(&loads[i]))
			continue;
		struct load *of[MOST_ROWS] = { &loads[i] };
		const nir_intrinsic_instr *a = loads[i].instr;
		const unsigned most = FOUR / a->def.num_components;
		unsigned n = 1;
		for (unsigned k = i + 1; k < count && n < most; k++) {
			nir_intrinsic_instr *b = loads[k].instr;
			if (is_row(&loads[k]) && b->def.num_components == a->def.num_components && same_buffer(a, b))
				of[n++] = &loads[k];
		}
		/* (all addresses have to be there before the first of them) */
		nir_instr *first = first_of(of, n);
		unsigned stay = 0;
		for (unsigned k = 0; k < n; k++) {
			if (comes_before(of[k]->instr->src[address_of(of[k]->instr)].ssa, first, false, 0))
				of[stay++] = of[k];
		}
		n = stay;
		if (n > 1 && is_quicker(waits, (int)n - 1, 6 * n)) {
			nir_function_impl *impl = nir_cf_node_get_function(&a->instr.block->cf_node);
			join_rows(of, n);
			nir_index_instrs(impl);
			progress = true;
		}
	}
	return progress;
}

static struct waits
waits_of(nir_block *block)
{
	struct waits w = { 0 };
	nir_foreach_instr(instr, block) {
		if (instr->type == nir_instr_type_intrinsic && nir_intrinsic_infos[nir_instr_as_intrinsic(instr)->intrinsic].has_dest && address_of(nir_instr_as_intrinsic(instr)) >= 0)
			w.lookups++;
		else if (instr->type == nir_instr_type_alu)
			w.others++;
	}
	return w;
}

/* What can be made of the loads between two that write or wait */
static bool
join_between(const struct sharing *m, struct load *loads, unsigned count, struct waits *waits, bool filters, bool *joined)
{
	bool progress = filters && join_taps_between(m, loads, &count, waits);
	if (filters && m->s->reads_on)
		progress |= join_rows_between(loads, count, waits);
	*joined |= progress;
	for (unsigned k = 0; k < count; k++)
		loads[k].done |= !loads[k].known;
	return share_between(loads, count) || progress;
}

/* Whether what comes after it may not be read before it */
static bool
keeps_order(nir_instr *instr)
{
	switch (instr->type) {
	case nir_instr_type_alu: case nir_instr_type_load_const: case nir_instr_type_undef: case nir_instr_type_tex: case nir_instr_type_phi: case nir_instr_type_deref:
		return false;
	case nir_instr_type_intrinsic: {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
		return !nir_intrinsic_can_reorder(i) && address_of(i) < 0 && i->intrinsic != nir_intrinsic_shuffle && i->intrinsic != nir_intrinsic_load_global && i->intrinsic != nir_intrinsic_load_global_constant;
	}
	default:
		return true;
	}
}

/* Whether two reads side by side can be one: a lookup brings up to four words, and may go on at the start of 16 bytes when it comes to their end */
static bool
is_one_lookup(unsigned align_mul, unsigned align_offset, unsigned bit_size, unsigned num_components, int64_t hole, nir_intrinsic_instr *low, nir_intrinsic_instr *high, void *data)
{
	(void)high;
	const uint32_t known = MIN2(align_mul, 16);
	const nir_shader *s = data;
	return hole <= 0 && bit_size == 32 && num_components <= 4 && address_of(low) >= 0 && known % 4 == 0 && align_offset % 4 == 0
		&& (s->reads_on || 16 - known + align_offset % 16 + num_components * 4 <= 16);
}

/* It goes into the address of a read, through sums and products */
static bool
is_of_a_place(nir_def *def, unsigned deep)
{
	nir_foreach_use(use, def) {
		nir_instr *user = nir_src_use_instr(use);
		if (user->type == nir_instr_type_intrinsic && address_of(nir_instr_as_intrinsic(user)) >= 0
		    && nir_instr_as_intrinsic(user)->src[address_of(nir_instr_as_intrinsic(user))].ssa == def)
			return true;
		if (user->type != nir_instr_type_alu || deep == 6)
			continue;
		const nir_op op = nir_instr_as_alu(user)->op;
		if ((op == nir_op_iadd || op == nir_op_ishl || op == nir_op_imul || op == nir_op_mov) && is_of_a_place(&nir_instr_as_alu(user)->def, deep + 1))
			return true;
	}
	return false;
}

/* LLVM writes x * 32 + 1 as x * 32 | 1. As a sum it is known for what it is where the places of two reads are compared */
static bool
or_as_sum(nir_builder *b, nir_alu_instr *alu, void *zeros)
{
	if (alu->op != nir_op_ior || alu->def.bit_size != 32 || alu->def.num_components != 1)
		return false;
	for (unsigned k = 0; k < 2; k++) {
		const nir_scalar known = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), k));
		const nir_scalar other = nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, 0), !k);
		if (!nir_scalar_is_const(known))
			continue;
		const uint32_t bits = nir_scalar_as_uint(known);
		if (util_last_bit(bits) > nir_def_num_lsb_zero(zeros, other) || !is_of_a_place(&alu->def, 0))
			return false;
		b->cursor = nir_before_instr(&alu->instr);
		nir_def_replace(&alu->def, nir_iadd_imm(b, nir_mov_scalar(b, other), bits));
		return true;
	}
	return false;
}

bool
join_lookups(nir_shader *s)
{
	const nir_load_store_vectorize_options side_by_side = { .modes = nir_var_mem_shared | nir_var_mem_ssbo, .callback = is_one_lookup, .cb_data = s };
	bool progress = false;
	struct hash_table *zeros = _mesa_pointer_hash_table_create(NULL);
	bool sums = false;
	NIR_PASS(sums, s, nir_shader_alu_pass, or_as_sum, nir_metadata_control_flow, zeros);
	_mesa_hash_table_destroy(zeros, NULL);
	if (sums)
		NIR_PASS(_, s, nir_opt_copy_prop);
	NIR_PASS(progress, s, nir_opt_load_store_vectorize, &side_by_side);
	if (progress) {
		NIR_PASS(_, s, nir_opt_copy_prop);
		NIR_PASS(_, s, nir_opt_dce);
	}
	return progress;
}

/* At a place that all lanes have alike */
static bool
could_be_stream(nir_intrinsic_instr *load)
{
	return load->intrinsic == nir_intrinsic_load_ssbo && !nir_src_is_divergent(&load->src[0]) && !nir_src_is_divergent(&load->src[1]);
}

bool
share_lookups(nir_shader *s, bool leave, bool filters, bool *joined, bool *masks, bool *streams)
{
	*joined = false;
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool looked = false;
	struct sharing m = { .s = s, .size = { s->info.workgroup_size[0], s->info.workgroup_size[1], s->info.workgroup_size[2] }, .masks = filters ? &looked : NULL };
	if (s->info.workgroup_size_variable || m.size[0] * m.size[1] * m.size[2] % LANES != 0)
		return false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_jump && nir_instr_as_jump(instr)->type != nir_jump_break && nir_instr_as_jump(instr)->type != nir_jump_continue)
				return false; /* a lane may have left for good */
		}
	}
	nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index | nir_metadata_instr_index);
	bool progress = false;
	unsigned words = 0;
	struct load *loads = malloc(MOST_LOADS * sizeof(*loads));
	nir_foreach_block(block, impl) {
		if (block->divergent || loads == NULL)
			continue;
		unsigned count = 0, order = 0;
		struct waits waits = waits_of(block);
		nir_foreach_instr_safe(instr, block) {
			if (keeps_order(instr) || count == MOST_LOADS) {
				progress |= join_between(&m, loads, count, &waits, filters, joined);
				count = 0;
				continue;
			}
			nir_intrinsic_instr *load = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (load == NULL || address_of(load) < 0 || load->def.bit_size != 32 || (nir_intrinsic_access(load) & (ACCESS_VOLATILE | ACCESS_COHERENT)) != 0)
				continue;
			if (could_be_stream(load)) {
				words += load->def.num_components;
				if (leave)
					continue;
			}
			struct load *one = &loads[count];
			*one = (struct load){ .instr = load, .order = order++ };
			one->known = take_apart(&m, nir_get_scalar(load->src[address_of(load)].ssa, 0), &one->place, 0);
			count += one->known || address_of(load) == 1;
		}
		progress |= join_between(&m, loads, count, &waits, filters, joined);
	}
	free(loads);
	*masks |= progress && looked;
	if (streams != NULL)
		*streams = words >= 4 && progress;
	s->lookups_shared |= progress;
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* Two rows of halves or of words in threadgroup memory, of which each lane writes one number, the next lane the next one: one lookup writes both. The first eight lanes write the
 * first row, each what it and the lane beside it have, and the others the second one. A write takes as long for a word as for a half, and for two words as for one: about 24 clocks of
 * the unit that four QPUs share, and the numbers get there with a dozen instructions. */
struct row_store {
	nir_intrinsic_instr *store;
	struct place place;
};

static bool
is_row_store(const struct sharing *m, nir_intrinsic_instr *store, struct row_store *one)
{
	const unsigned bytes = store->src[0].ssa->bit_size / 8;
	*one = (struct row_store){ .store = store };
	if (store->src[0].ssa->num_components != 1 || (bytes != 2 && bytes != 4) || !take_apart(m, nir_get_scalar(store->src[1].ssa, 0), &one->place, 0) || !is_whole(&one->place, 4)
	    || ((one->place.lane[0] + (uint32_t)nir_intrinsic_base(store)) & 3) != 0)
		return false;
	for (unsigned l = 0; l < LANES; l++) {
		if (one->place.lane[l] - one->place.lane[0] != l * bytes)
			return false;
	}
	return true;
}

static bool same_terms(const struct place *a, const struct place *b);

static void
pack_two(nir_intrinsic_instr *first, nir_intrinsic_instr *second, uint32_t apart)
{
	const unsigned bytes = first->src[0].ssa->bit_size / 8;
	nir_builder b = nir_builder_at(nir_before_instr(&second->instr));
	nir_def *lane = nir_load_subgroup_invocation(&b), *is_second = nir_test_mask(&b, lane, 8), *row = nir_iand_imm(&b, lane, 7);
	nir_def *left = nir_ishl_imm(&b, row, 1), *right = nir_ior_imm(&b, left, 1), *value;
	/* where this lane would write its own number of the first row, without what the lane adds there */
	nir_def *address = nir_isub(&b, first->src[1].ssa, nir_imul_imm(&b, lane, bytes));
	address = nir_iadd(&b, address, nir_iadd(&b, nir_imul_imm(&b, row, 2 * bytes), nir_bcsel(&b, is_second, nir_imm_int(&b, (int)apart), nir_imm_int(&b, 0))));
	if (bytes == 2) {
		nir_def *both = nir_ior(&b, nir_u2u32(&b, first->src[0].ssa), nir_ishl_imm(&b, nir_u2u32(&b, second->src[0].ssa), 16));
		nir_def *one = nir_shuffle(&b, both, left), *other = nir_shuffle(&b, both, right);
		value = nir_bcsel(&b, is_second, nir_ior(&b, nir_ushr_imm(&b, one, 16), nir_iand_imm(&b, other, 0xffff0000)),
			nir_ior(&b, nir_iand_imm(&b, one, 0xffff), nir_ishl_imm(&b, other, 16)));
	} else {
		nir_def *parts[2];
		for (unsigned k = 0; k < 2; k++)
			parts[k] = nir_bcsel(&b, is_second, nir_shuffle(&b, second->src[0].ssa, k ? right : left), nir_shuffle(&b, first->src[0].ssa, k ? right : left));
		value = nir_vec(&b, parts, 2);
	}
	nir_store_shared(&b, value, address, .base = nir_intrinsic_base(first), .write_mask = nir_component_mask(value->num_components), .align_mul = 4);
	nir_instr_remove(&first->instr);
	nir_instr_remove(&second->instr);
}

bool
pack_stores(nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool masks = false;
	struct sharing m = { .s = s, .size = { s->info.workgroup_size[0], s->info.workgroup_size[1], s->info.workgroup_size[2] }, .masks = &masks };
	if (s->info.workgroup_size_variable || m.size[0] * m.size[1] * m.size[2] % LANES != 0)
		return false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_jump && nir_instr_as_jump(instr)->type != nir_jump_break && nir_instr_as_jump(instr)->type != nir_jump_continue)
				return false;
		}
	}
	nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index | nir_metadata_instr_index);
	bool progress = false;
	nir_foreach_block(block, impl) {
		if (block->divergent)
			continue;
		struct row_store last, now;
		bool waits = false; /* `last` is one, and nothing has touched threadgroup memory since */
		nir_foreach_instr_safe(instr, block) {
			nir_intrinsic_instr *i = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (i == NULL || i->intrinsic != nir_intrinsic_store_shared) {
				waits &= instr->type != nir_instr_type_call && (i == NULL || nir_intrinsic_infos[i->intrinsic].has_dest) && (i == NULL || (i->intrinsic != nir_intrinsic_load_shared
					&& !nir_intrinsic_has_atomic_op(i)));
				continue;
			}
			const bool row = is_row_store(&m, i, &now);
			const unsigned bytes = i->src[0].ssa->bit_size / 8;
			const uint32_t apart = row && waits ? now.place.lane[0] - last.place.lane[0] : 0;
			if (row && waits && last.store->src[0].ssa->bit_size == i->src[0].ssa->bit_size && nir_intrinsic_base(last.store) == nir_intrinsic_base(i) && same_terms(&last.place, &now.place)
			    && apart >= LANES * bytes && apart <= 0u - LANES * bytes) {
				pack_two(last.store, i, apart);
				progress = true;
				waits = false;
				continue;
			}
			waits = row;
			if (row)
				last = now;
		}
	}
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

/* What a lane has written itself, or one of the 15 beside it, taken from there and not read back from threadgroup memory.
 *
 * Kernels that multiply matrices bring a block of each into threadgroup memory, wait, and read rows of the one and columns of the other. Often the 16 lanes that work on a row are
 * those that have just written it, as in a convolution that writes its numbers in each of its rounds and has them back after the barrier. Between the
 * two there are the same 16 lanes, all of them, so a `shuffle` for each number brings the same, and what nobody else reads need not be written.
 *
 * Between the write and the read no other write may reach the place. Before the next barrier only these lanes' own ones matter: if another thread wrote there, the two
 * would be writes to one place at one time, of which either may stay. After it others may write what these lanes have written, and there the addresses must be apart whoever writes.
 *
 * What is kept is in registers from the write to the last read. Where they are too few, only some tables are kept, `most` words together: those that no load needs any more, and
 * of them the ones that save the most lookups for a word. */
enum { MOST_KEPT = 32, MOST_USES = 256 };

struct extent_of {
	uint64_t low, end;              /* bytes */
};

struct kept {
	nir_def *value;
	struct place place;             /* (with the base) */
	struct extent_of extent;
	bool waited;                    /* there was a barrier since */
};

/* A load from or a store to threadgroup memory; those that may meet are one table */
struct use {
	struct extent_of extent;
	nir_intrinsic_instr *instr;
	bool own;                       /* a load of what these lanes have written */
	bool taken;                     /* its table is kept */
};

struct own {
	struct sharing m;
	struct hash_table *bounds;
	struct use uses[MOST_USES];
	unsigned count, words;          /* uses; and words that are kept for each lane */
	bool counting, known, some, progress; /* only a plan; `uses` has them all; only what is `taken` */
};

/* An address is not less and not more than this, whichever thread it is */
static struct extent_of
extent(struct own *o, nir_scalar s, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (nir_scalar_is_const(s))
		return (struct extent_of){ nir_scalar_as_uint(s), nir_scalar_as_uint(s) };
	if (nir_scalar_is_alu(s) && deep < MOST_DEEP && (nir_scalar_alu_op(s) == nir_op_iadd || nir_scalar_alu_op(s) == nir_op_ishl)) {
		struct extent_of a = extent(o, nir_scalar_chase_alu_src(s, 0), deep + 1);
		const nir_scalar by = nir_scalar_chase_alu_src(s, 1);
		if (nir_scalar_alu_op(s) == nir_op_iadd) {
			const struct extent_of b = extent(o, by, deep + 1);
			a.low += b.low;
			a.end += b.end;
		} else if (nir_scalar_is_const(by)) {
			a.low <<= nir_scalar_as_uint(by) & 31;
			a.end <<= nir_scalar_as_uint(by) & 31;
		} else {
			a.end = UINT64_MAX;
		}
		if (a.end <= UINT32_MAX)
			return a;
	}
	return (struct extent_of){ 0, nir_unsigned_upper_bound(o->m.s, o->bounds, s) };
}

static struct extent_of
extent_of(struct own *o, const nir_intrinsic_instr *i)
{
	const bool store = i->intrinsic == nir_intrinsic_store_shared;
	const nir_def *def = store ? i->src[0].ssa : &i->def;
	struct extent_of e = extent(o, nir_get_scalar(i->src[store].ssa, 0), 0);
	struct place place;
	if (take_apart(&o->m, nir_get_scalar(i->src[store].ssa, 0), &place, 0)) { /* what the lanes add is known to the byte */
		uint64_t least = UINT64_MAX, most = 0, common = 0;
		for (unsigned l = 0; l < LANES; l++) {
			least = MIN2(least, place.lane[l]);
			most = MAX2(most, place.lane[l]);
		}
		for (unsigned k = 0; k < place.count && common <= UINT32_MAX; k++) {
			const struct term *t = &place.terms[k];
			common += (uint64_t)((nir_unsigned_upper_bound(o->m.s, o->bounds, t->of) >> t->shift) & ~(MAX2(t->whole, 1) - 1)) * t->times;
		}
		if (common + most <= UINT32_MAX) {
			e.low = MAX2(e.low, least);
			e.end = MIN2(e.end, common + most);
		}
	}
	e.low += nir_intrinsic_base(i);
	e.end += nir_intrinsic_base(i) + def->num_components * MAX2(def->bit_size, 8) / 8;
	return e;
}

static bool
meet(struct extent_of a, struct extent_of b)
{
	return a.low < b.end && b.low < a.end;
}

static bool
same_terms(const struct place *a, const struct place *b)
{
	if (a->count != b->count)
		return false;
	for (unsigned k = 0; k < a->count; k++) {
		unsigned at = 0;
		while (at < b->count && !same_term(&a->terms[k], &b->terms[at]))
			at++;
		if (at == b->count || a->terms[k].times != b->terms[at].times)
			return false;
	}
	return true;
}

/* No two lanes of the one and the other have a byte in common; `own`: it is one and the same write, and a lane may meet itself */
static bool
lanes_apart(const struct kept *a, const struct kept *b, bool own)
{
	if (!same_terms(&a->place, &b->place))
		return false;
	const uint32_t size = a->value->num_components * 4, other = b->value->num_components * 4;
	for (unsigned l = 0; l < LANES; l++) {
		for (unsigned n = 0; n < LANES; n++) {
			if ((!own || l != n) && (b->place.lane[n] - a->place.lane[l] < size || a->place.lane[l] - b->place.lane[n] < other))
				return false;
		}
	}
	return true;
}

/* Something is written: what may lie there is forgotten. `by`: or NULL, if it is not known which lane writes where */
static void
written(struct kept *kept, unsigned *count, struct extent_of extent, const struct kept *by)
{
	unsigned left = 0;
	for (unsigned k = 0; k < *count; k++) {
		if (!meet(kept[k].extent, extent) || (by != NULL && !kept[k].waited && lanes_apart(&kept[k], by, false)))
			kept[left++] = kept[k];
	}
	*count = left;
}

static bool
is_other_shared(const nir_intrinsic_instr *i)
{
	return i->intrinsic != nir_intrinsic_load_shared && i->intrinsic != nir_intrinsic_store_shared && strstr(nir_intrinsic_infos[i->intrinsic].name, "shared") != NULL;
}

/* What an instruction does to what is kept; true: it is a write whose lanes and places are known, now in `*one` */
static bool
passes(struct own *o, nir_instr *instr, struct kept *kept, unsigned *count, struct kept *one)
{
	const struct extent_of all = { 0, UINT64_MAX };
	if (instr->type == nir_instr_type_call) {
		*count = 0;
		return false;
	}
	if (instr->type != nir_instr_type_intrinsic)
		return false;
	nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
	if (i->intrinsic == nir_intrinsic_barrier) {
		for (unsigned k = 0; k < *count; k++)
			kept[k].waited = true;
	} else if (is_other_shared(i)) {
		written(kept, count, all, NULL);
	} else if (i->intrinsic == nir_intrinsic_store_shared) {
		*one = (struct kept){ .value = i->src[0].ssa, .extent = extent_of(o, i) };
		const bool known = !instr->block->divergent && one->value->bit_size == 32 && nir_intrinsic_write_mask(i) == nir_component_mask(one->value->num_components)
			&& take_apart(&o->m, nir_get_scalar(i->src[1].ssa, 0), &one->place, 0);
		for (unsigned l = 0; l < LANES && known; l++)
			one->place.lane[l] += nir_intrinsic_base(i);
		written(kept, count, one->extent, known ? one : NULL);
		return known && lanes_apart(one, one, true);
	}
	return false;
}

/* For each lane l the lane (l >> right << left & mask) ^ more */
struct from {
	uint8_t kept, part;             /* which write, and which of its words */
	uint8_t right, left, mask, more;
};

static bool
lane_from(const uint8_t from[LANES], struct from *f)
{
	for (unsigned way = 0; way < 7; way++) {
		const unsigned right = way < 4 ? way : 0, left = way < 4 ? 0 : way - 3;
		for (unsigned mask = 0; mask < LANES; mask++) {
			unsigned l = 0;
			while (l < LANES && ((l >> right << left & mask) ^ from[0]) == from[l])
				l++;
			if (l == LANES) {
				*f = (struct from){ .right = right, .left = left, .mask = mask, .more = from[0] };
				return true;
			}
		}
	}
	return false;
}

/* The word at these places is one that the lanes have written */
static bool
find_own(const struct place *place, uint32_t base, const struct kept *kept, unsigned count, struct from *f)
{
	for (unsigned k = 0; k < count; k++) {
		if (!same_terms(place, &kept[k].place))
			continue;
		for (unsigned d = 0; d < kept[k].value->num_components; d++) {
			uint8_t from[LANES];
			unsigned found = 0;
			for (unsigned l = 0; l < LANES; l++) {
				for (unsigned n = 0; n < LANES; n++) {
					if (kept[k].place.lane[n] + 4 * d == place->lane[l] + base) {
						from[l] = n;
						found++;
					}
				}
			}
			if (found == LANES && lane_from(from, f)) {
				f->kept = k;
				f->part = d;
				return true;
			}
		}
	}
	return false;
}

/* What the 16 lanes load is what they have written */
static bool
take_own(struct own *o, nir_intrinsic_instr *load, const struct kept *kept, unsigned count)
{
	struct place place;
	struct from from[NIR_MAX_VEC_COMPONENTS];
	if (count == 0 || load->instr.block->divergent || load->def.bit_size != 32 || (nir_intrinsic_access(load) & ACCESS_VOLATILE) != 0
	    || !take_apart(&o->m, nir_get_scalar(load->src[0].ssa, 0), &place, 0))
		return false;
	for (unsigned c = 0; c < load->def.num_components; c++) {
		if (!find_own(&place, nir_intrinsic_base(load) + 4 * c, kept, count, &from[c]))
			return false;
	}
	if (o->counting)
		return true;
	nir_builder b = nir_builder_at(nir_before_instr(&load->instr));
	nir_def *parts[NIR_MAX_VEC_COMPONENTS];
	for (unsigned c = 0; c < load->def.num_components; c++) {
		const struct from *f = &from[c];
		parts[c] = nir_channel(&b, kept[f->kept].value, f->part);
		if (f->right != 0 || f->left != 0 || f->mask != LANES - 1 || f->more != 0) {
			nir_def *lane = nir_ishl_imm(&b, nir_ushr_imm(&b, nir_load_subgroup_invocation(&b), f->right), f->left);
			lane = nir_iand_imm(&b, lane, f->mask);
			parts[c] = nir_shuffle(&b, parts[c], (f->mask & f->more) == 0 ? nir_ior_imm(&b, lane, f->more) : nir_ixor(&b, lane, nir_imm_int(&b, f->more)));
		}
	}
	nir_def_replace(&load->def, nir_vec(&b, parts, load->def.num_components));
	o->progress = true;
	return true;
}

static struct use *
use_of(struct own *o, const nir_intrinsic_instr *i)
{
	for (unsigned k = 0; k < o->count; k++) {
		if (o->uses[k].instr == i)
			return &o->uses[k];
	}
	return NULL;
}

static void
own_in(struct own *o, struct exec_list *list, const struct kept *before, unsigned count)
{
	struct kept *kept = malloc(MOST_KEPT * sizeof(*kept)), one, none;
	if (kept == NULL)
		return;
	if (count != 0)
		memcpy(kept, before, count * sizeof(*kept));
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_block) {
			nir_foreach_instr_safe(instr, nir_cf_node_as_block(node)) {
				if (instr->type == nir_instr_type_intrinsic && nir_instr_as_intrinsic(instr)->intrinsic == nir_intrinsic_load_shared) {
					struct use *use = use_of(o, nir_instr_as_intrinsic(instr));
					if (o->counting ? use != NULL : !o->some || (use != NULL && use->taken)) {
						const bool own = take_own(o, nir_instr_as_intrinsic(instr), kept, count);
						if (o->counting)
							use->own = own;
					}
				} else if (passes(o, instr, kept, &count, &one)) {
					if (count == MOST_KEPT)
						memmove(kept, kept + 1, --count * sizeof(*kept));
					kept[count++] = one;
				}
			}
			continue;
		}
		if (node->type == nir_cf_node_if) {
			own_in(o, &nir_cf_node_as_if(node)->then_list, kept, count);
			own_in(o, &nir_cf_node_as_if(node)->else_list, kept, count);
		}
		for (unsigned round = 0; round < (node->type == nir_cf_node_loop ? 2 : 1); round++) { /* (a loop's first write comes behind its last barrier, too) */
			nir_foreach_block_in_cf_node(block, node) {
				nir_foreach_instr(instr, block)
					passes(o, instr, kept, &count, &none);
			}
		}
		if (node->type == nir_cf_node_loop) /* (what any of its rounds writes is forgotten by now) */
			own_in(o, &nir_cf_node_as_loop(node)->body, kept, count);
	}
	free(kept);
}

/* All that loads from threadgroup memory and stores to it */
static void
find_uses(struct own *o, nir_function_impl *impl)
{
	o->count = 0;
	o->known = true;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			nir_intrinsic_instr *i = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (instr->type == nir_instr_type_call || (i != NULL && is_other_shared(i)) || (instr->type == nir_instr_type_deref && nir_deref_mode_may_be(nir_instr_as_deref(instr), nir_var_mem_shared)))
				o->known = false;
			if (i == NULL || (i->intrinsic != nir_intrinsic_load_shared && i->intrinsic != nir_intrinsic_store_shared))
				continue;
			if (o->count == MOST_USES)
				o->known = false;
			else
				o->uses[o->count++] = (struct use){ .instr = i, .extent = extent_of(o, i) };
		}
	}
}

static int
by_low(const void *a, const void *b)
{
	const struct use *x = a, *y = b;
	return (x->extent.low > y->extent.low) - (x->extent.low < y->extent.low);
}

struct whole_table {
	unsigned first, next, words, lookups;
};

static int
by_worth(const void *a, const void *b)
{
	const struct whole_table *x = a, *y = b;
	const uint64_t p = (uint64_t)x->lookups * y->words, q = (uint64_t)y->lookups * x->words;
	return p != q ? (p > q ? -1 : 1) : (int)x->first - (int)y->first;
}

/* The tables that go from threadgroup memory altogether, and which of them, if they have no more than `most` words for a lane */
static void
choose_tables(struct own *o, unsigned most)
{
	struct whole_table tables[MOST_KEPT];
	unsigned count = 0;
	qsort(o->uses, o->count, sizeof(*o->uses), by_low);
	for (unsigned i = 0, next; i < o->count; i = next) {
		struct whole_table t = { .first = i };
		uint64_t end = o->uses[i].extent.end;
		bool whole = true, loads = false;
		for (next = i; next < o->count && (next == i || o->uses[next].extent.low < end); next++) {
			const struct use *use = &o->uses[next];
			const bool load = use->instr->intrinsic == nir_intrinsic_load_shared;
			end = MAX2(end, use->extent.end);
			whole &= !load || use->own;
			loads |= load;
			t.words += load ? 0 : use->instr->src[0].ssa->num_components;
			t.lookups++;
		}
		t.next = next;
		if (whole && loads && t.words != 0 && count < MOST_KEPT)
			tables[count++] = t;
	}
	qsort(tables, count, sizeof(*tables), by_worth);
	for (unsigned k = 0; k < count; k++) {
		if (o->words + tables[k].words > most)
			continue;
		o->words += tables[k].words;
		for (unsigned i = tables[k].first; i < tables[k].next; i++)
			o->uses[i].taken = true;
	}
}

/* What is written to threadgroup memory and no load can reach */
static void
leave_out_unread(struct own *o)
{
	for (unsigned i = 0; i < o->count && o->known; i++) {
		if (o->uses[i].instr->intrinsic != nir_intrinsic_store_shared)
			continue;
		unsigned k = 0;
		while (k < o->count && (o->uses[k].instr->intrinsic == nir_intrinsic_store_shared || !meet(o->uses[k].extent, o->uses[i].extent)))
			k++;
		if (k == o->count)
			nir_instr_remove(&o->uses[i].instr->instr);
	}
}

unsigned
keep_own(nir_shader *s, unsigned most)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	const unsigned size[3] = { s->info.workgroup_size[0], s->info.workgroup_size[1], s->info.workgroup_size[2] };
	if (most == 0 || s->info.workgroup_size_variable || size[0] * size[1] * size[2] % LANES != 0)
		return 0;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_jump && nir_instr_as_jump(instr)->type != nir_jump_break && nir_instr_as_jump(instr)->type != nir_jump_continue)
				return 0; /* a lane may have left for good */
		}
	}
	struct own *o = calloc(1, sizeof(*o));
	if (o == NULL)
		return 0;
	o->m = (struct sharing){ .s = s, .size = { size[0], size[1], size[2] } };
	o->bounds = _mesa_pointer_hash_table_create(NULL);
	nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index);
	nir_counters_at_most(impl, o->bounds);
	find_uses(o, impl);
	if (o->count != 0) {
		o->counting = true;
		own_in(o, &impl->body, NULL, 0);
		o->counting = false;
		o->some = most != UINT_MAX;
		if (o->known)
			choose_tables(o, most);
		if (o->known || !o->some)
			own_in(o, &impl->body, NULL, 0);
	}
	const bool progress = o->progress;
	const unsigned words = MAX2(o->words, 1);
	if (progress) {
		NIR_PASS(_, s, nir_opt_dce); /* (the loads) */
		_mesa_hash_table_clear(o->bounds, NULL);
		find_uses(o, impl);
		leave_out_unread(o);
	}
	_mesa_hash_table_destroy(o->bounds, NULL);
	free(o);
	nir_progress(progress, impl, nir_metadata_control_flow);
	if (!progress)
		return 0;
	s->lookups_shared = true;
	NIR_PASS(_, s, nir_opt_dce);
	return words;
}

/* What a loop works out from the number of its round alone, for 16 rounds at once.
 *
 * All 16 lanes count the rounds together, and what they work out from that number and from numbers they have in common is 16 times the same. A convolution may take the
 * number of the round apart with divisions by numbers it reads, in each of its rounds: much of the work with which it finds its places. So in every 16th round
 * each lane works that out for another one of the next 16 rounds, and in each round all of them take from one lane what they need, one instruction for a number. Nothing in it
 * reads memory, but for a buffer's words that may be read at any time, or can fail: so it does not matter that some of these rounds may never come.
 *
 * What is the same in each round goes out of the loop anyway, and a place in a row, `(start + round) * 4 + table`, is one addition. A product of matrices whose lanes read eight
 * such rows would have them handed round for the multiplications in `start`, which its loop does not do: 72 instructions in a round for 53, and the eight numbers take the registers
 * that its lookups wait in, so that each waits for the one before. That takes 60 % longer. */
enum { MOST_COUNTED = 256, OVERHEAD = 10, WORTH = 12 };

struct counted {
	nir_def *def[MOST_COUNTED];
	bool in[MOST_COUNTED];          /* it is worked out ahead */
	bool still[MOST_COUNTED];       /* it is the same in each round, only worked out in the loop */
	bool near[MOST_COUNTED];        /* that, or it grows by the same in each round: an addition, or nothing, which is no more than to be handed it. So it is not handed round */
	unsigned count;
};

/* How many instructions a V3D needs, about. 0: not to be worked out ahead */
static unsigned
instructions_of(const nir_def *def)
{
	const nir_instr *instr = nir_def_instr(def);
	if (instr->type == nir_instr_type_intrinsic) {
		const nir_intrinsic_instr *read = nir_instr_as_intrinsic(instr);
		return read->intrinsic == nir_intrinsic_load_ubo && nir_src_is_const(read->src[0]) && nir_src_is_const(read->src[1])
			&& (nir_intrinsic_access(read) & ACCESS_CAN_SPECULATE) != 0;
	}
	if (instr->type != nir_instr_type_alu)
		return 0;
	const nir_alu_instr *alu = nir_instr_as_alu(instr);
	const nir_op_info *info = &nir_op_infos[alu->op];
	if (alu->def.num_components != 1 || (alu->def.bit_size != 32 && alu->def.bit_size != 1))
		return 0;
	for (unsigned k = 0; k < info->num_inputs; k++) {
		if (alu->src[k].src.ssa->bit_size != 32 && alu->src[k].src.ssa->bit_size != 1)
			return 0;
	}
	switch (alu->op) {
	case nir_op_umul_high: return 12;
	case nir_op_imul_high: return 16;
	case nir_op_udiv: case nir_op_umod: return 30;
	case nir_op_idiv: case nir_op_imod: case nir_op_irem: return 36;
	case nir_op_imul: case nir_op_iabs: return 2;
	default: return 1;
	}
}

/* From a number that grows by the same in each round and from what is the same in each, another one that grows so */
static bool
grows_evenly(nir_op op, bool first, bool second)
{
	switch (op) {
	case nir_op_mov: case nir_op_ineg: return first;
	case nir_op_iadd: case nir_op_isub: return true;
	case nir_op_ishl: return first && !second;
	case nir_op_imul: return first != second;
	default: return false;
	}
}

static int
which_counted(const struct counted *c, const nir_def *def)
{
	const unsigned at = nir_def_instr(def)->pass_flags;
	return at != 0 && at <= c->count && c->def[at - 1] == def ? (int)at - 1 : -1;
}

/* What of it this use is for, or -1 */
static int
user_of(const struct counted *c, const nir_src *use)
{
	const nir_def *made = nir_src_is_if(use) ? NULL : nir_instr_def(nir_src_use_instr(use));
	return made != NULL ? which_counted(c, made) : -1;
}

/* Whether something else than what is worked out ahead needs this */
static bool
needed_outside(const struct counted *c, unsigned k)
{
	nir_foreach_use_including_if(use, c->def[k]) {
		const int at = user_of(c, use);
		if (at < 0 || !c->in[at])
			return true;
	}
	return false;
}

/* One more way into a phi that is in its place already: nir_phi_instr_add_src() alone does not say so to the value that comes */
static void
comes_from(nir_phi_instr *phi, nir_block *block, nir_def *value)
{
	nir_instr_init_src(&phi->instr, &nir_phi_instr_add_src(phi, block, value)->src, value);
}

/* An instruction for each number that is handed round, and two more for a yes or no */
static unsigned
handing(const nir_def *def)
{
	return def->bit_size == 1 ? 3 : 1;
}

static bool
count_ahead(nir_shader *s, nir_loop *loop)
{
	nir_block *header = nir_loop_first_block(loop), *before = nir_block_cf_tree_prev(header);
	if (header->divergent || loop->divergent_break || loop->divergent_continue || nir_loop_has_continue_construct(loop))
		return false;
	nir_phi_instr *round = NULL;
	int64_t step = 0;
	nir_foreach_phi(phi, header) {
		if (phi->def.num_components != 1 || phi->def.bit_size != 32 || phi->def.divergent || exec_list_length(&phi->srcs) != 2)
			continue;
		nir_foreach_phi_src(src, phi) {
			if (src->pred == before)
				continue;
			nir_scalar add = nir_scalar_resolved(src->src.ssa, 0);
			if (!nir_scalar_is_alu(add) || nir_scalar_alu_op(add) != nir_op_iadd)
				continue;
			for (unsigned k = 0; k < 2; k++) {
				nir_scalar a = nir_scalar_chase_alu_src(add, k), by = nir_scalar_chase_alu_src(add, 1 - k);
				if (a.def == &phi->def && nir_scalar_is_const(by)) {
					round = phi;
					step = nir_scalar_as_int(by);
				}
			}
		}
		if (round != NULL)
			break; /* (a second number that goes on is not looked at) */
	}
	if (round == NULL || step == 0)
		return false;

	/* what depends on the number of the round, or on nothing, of all that the loop makes */
	struct counted *c = calloc(1, sizeof(*c));
	if (c == NULL)
		return false;
	nir_foreach_block_in_cf_node(block, &loop->cf_node) {
		nir_foreach_instr(instr, block)
			instr->pass_flags = 0;
	}
	nir_foreach_block_in_cf_node(block, &loop->cf_node) {
		nir_foreach_instr(instr, block) {
			nir_def *def = instr->type == nir_instr_type_alu || instr->type == nir_instr_type_intrinsic ? nir_instr_def(instr) : NULL;
			if (def == NULL || c->count == MOST_COUNTED - 1 || instructions_of(def) == 0 || def->divergent)
				continue;
			bool counts = false, only = true, evenly = true, goes[NIR_ALU_MAX_INPUTS] = { false };
			for (unsigned k = 0; instr->type == nir_instr_type_alu && k < nir_op_infos[nir_instr_as_alu(instr)->op].num_inputs && only; k++) {
				nir_def *from = nir_instr_as_alu(instr)->src[k].src.ssa;
				const int at = which_counted(c, from);
				if (from == &round->def || at >= 0) {
					goes[k] = at < 0 || !c->still[at];
					evenly &= at < 0 || c->near[at];
					counts |= goes[k];
				} else
					only = !from->divergent && (nir_def_block(from)->index < header->index || nir_def_instr(from)->type == nir_instr_type_load_const);
			}
			if (only) {
				c->still[c->count] = !counts;
				c->near[c->count] = !counts || (evenly && grows_evenly(nir_instr_as_alu(instr)->op, goes[0], goes[1]));
				c->def[c->count] = def;
				c->in[c->count++] = true;
				instr->pass_flags = (uint8_t)c->count;
			}
		}
	}
	/* and of that what is cheaper to work out where it is needed, from the last to the first, is not handed round */
	for (bool again = true; again;) {
		again = false;
		for (int k = (int)c->count - 1; k >= 0; k--) {
			if (!c->in[k])
				continue;
			bool used = false;
			nir_foreach_use_including_if(use, c->def[k]) {
				const int at = user_of(c, use);
				used |= at >= 0 && c->in[at];
			}
			if (used)
				continue;
			unsigned cost = instructions_of(c->def[k]);
			const nir_alu_instr *alu = nir_def_instr(c->def[k])->type == nir_instr_type_alu ? nir_def_as_alu(c->def[k]) : NULL;
			for (unsigned i = 0; alu != NULL && i < nir_op_infos[alu->op].num_inputs; i++) {
				const int from = which_counted(c, alu->src[i].src.ssa);
				bool twice = false;
				for (unsigned j = 0; j < i; j++)
					twice |= alu->src[j].src.ssa == alu->src[i].src.ssa;
				if (from >= 0 && !twice && !c->near[from] && !needed_outside(c, (unsigned)from))
					cost += handing(c->def[from]);
			}
			if (c->near[k] || cost <= handing(c->def[k])) {
				c->in[k] = false;
				again = true;
			}
		}
	}
	unsigned gain = 0, hands = 0;
	for (unsigned k = 0; k < c->count; k++) {
		if (c->in[k]) {
			const bool outside = needed_outside(c, k);
			gain += !c->near[k] ? instructions_of(c->def[k]) : !c->still[k] && !outside;
			hands += outside && !c->near[k] ? handing(c->def[k]) : 0;
		}
	}
	if (gain * 15 / 16 < hands + OVERHEAD + WORTH) {
		free(c);
		return false;
	}

	/* the rounds since the last time, 0 to 15, and what was kept then */
	nir_builder b = nir_builder_at(nir_after_block_before_jump(before));
	nir_def *none = nir_undef(&b, 1, 32), *zero = nir_imm_int(&b, 0), *kept[MOST_COUNTED], *fresh[MOST_COUNTED];
	nir_phi_instr *phis[MOST_COUNTED], *turn = nir_phi_instr_create(s);
	nir_def_init(&turn->instr, &turn->def, 1, 32);
	nir_phi_instr_add_src(turn, before, zero);
	b.cursor = nir_before_block(header);
	nir_builder_instr_insert(&b, &turn->instr);
	for (unsigned k = 0; k < c->count; k++) {
		phis[k] = NULL;
		if (!c->in[k] || c->near[k] || !needed_outside(c, k))
			continue;
		phis[k] = nir_phi_instr_create(s);
		nir_def_init(&phis[k]->instr, &phis[k]->def, 1, 32);
		nir_phi_instr_add_src(phis[k], before, none);
		nir_builder_instr_insert(&b, &phis[k]->instr);
	}
	b.cursor = nir_after_phis(header);
	nir_def *lane = nir_load_subgroup_invocation(&b), *of = nir_iand_imm(&b, &turn->def, LANES - 1);
	nir_if *begin = nir_push_if(&b, nir_ieq_imm(&b, of, 0));
	begin->control = nir_selection_control_dont_flatten;
	struct hash_table *as = _mesa_pointer_hash_table_create(NULL);
	nir_def *mine = nir_iadd(&b, &round->def, nir_imul_imm(&b, lane, step));
	_mesa_hash_table_insert(as, &round->def, mine);
	for (unsigned k = 0; k < c->count; k++) {
		if (!c->in[k])
			continue;
		nir_instr *copy = nir_instr_clone(s, nir_def_instr(c->def[k]));
		const unsigned sources = copy->type == nir_instr_type_alu ? nir_op_infos[nir_instr_as_alu(copy)->op].num_inputs : 2;
		for (unsigned i = 0; i < sources; i++) {
			nir_src *src = copy->type == nir_instr_type_alu ? &nir_instr_as_alu(copy)->src[i].src : &nir_instr_as_intrinsic(copy)->src[i];
			struct hash_entry *made = _mesa_hash_table_search(as, src->ssa);
			if (made != NULL)
				*src = nir_src_for_ssa(made->data);
			else if (nir_def_instr(src->ssa)->type == nir_instr_type_load_const) /* (it may come later in the loop) */
				*src = nir_src_for_ssa(nir_build_imm(&b, src->ssa->num_components, src->ssa->bit_size, nir_def_as_load_const(src->ssa)->value));
		}
		nir_builder_instr_insert(&b, copy);
		nir_def *def = nir_instr_def(copy);
		_mesa_hash_table_insert(as, c->def[k], def);
		fresh[k] = phis[k] == NULL ? NULL : def->bit_size == 1 ? nir_b2i32(&b, def) : def;
	}
	nir_pop_if(&b, begin);
	for (unsigned k = 0; k < c->count; k++)
		kept[k] = phis[k] != NULL ? nir_if_phi(&b, fresh[k], &phis[k]->def) : NULL;
	for (unsigned k = 0; k < c->count; k++) {
		if (phis[k] == NULL)
			continue;
		nir_def *now = nir_shuffle(&b, kept[k], of);
		nir_def_replace(c->def[k], c->def[k]->bit_size == 1 ? nir_ine_imm(&b, now, 0) : now);
	}
	/* (what the loop's end was may be another block by now) */
	nir_block *last = nir_loop_last_block(loop);
	b.cursor = nir_after_block_before_jump(last);
	comes_from(turn, last, nir_iadd_imm(&b, &turn->def, 1));
	for (unsigned k = 0; k < c->count; k++) {
		if (phis[k] != NULL)
			comes_from(phis[k], last, kept[k]);
	}
	_mesa_hash_table_destroy(as, NULL);
	free(c);
	return true;
}

static bool
count_in(nir_shader *s, struct exec_list *list)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_if) {
			nir_if *branch = nir_cf_node_as_if(node);
			if (count_in(s, &branch->then_list) || count_in(s, &branch->else_list))
				return true;
		} else if (node->type == nir_cf_node_loop) {
			nir_loop *loop = nir_cf_node_as_loop(node);
			if (count_in(s, &loop->body) || count_ahead(s, loop))
				return true;
		}
	}
	return false;
}

bool
count_rounds_ahead(nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	const unsigned size = s->info.workgroup_size[0] * s->info.workgroup_size[1] * s->info.workgroup_size[2];
	if (s->info.workgroup_size_variable || size % LANES != 0)
		return false;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_jump && nir_instr_as_jump(instr)->type != nir_jump_break && nir_instr_as_jump(instr)->type != nir_jump_continue)
				return false;
		}
	}
	bool progress = false;
	for (unsigned loops = 0; loops < 8; loops++) { /* one loop at a time: what is known of the blocks is worked out again after each */
		nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index);
		if (!count_in(s, &impl->body))
			break;
		nir_progress(true, impl, nir_metadata_none);
		progress = true;
	}
	s->lookups_shared |= progress;
	return progress ? true : nir_progress(false, impl, nir_metadata_none);
}

/* Tables in threadgroup memory whose neighbours are not read by neighbours, laid out the other way round.
 *
 * What a lookup costs a V3D goes by the lines of 64 bytes that its 16 lanes touch: 14 clocks for neighbours that read neighbours, 5.4 for each line where they are apart
 * (tools/clocks.m, 7.1.10). Of a table of 8 long rows, where the lanes of a SIMD group read or write one place in each row, that is 8 lines. With the rows
 * as columns it is one. Nobody but the kernel sees this memory, so where each address of it is known well enough, a table's rows and columns are exchanged: the word at
 * `start + row * stride + column * 4` goes to `start + column * rows * 4 + row * 4`. */
enum { MOST_SPOTS = 256, MOST_PARTS = 8 };

struct part {
	nir_scalar of;
	uint32_t times, most;
	uint32_t lane[LANES];
};

/* An address in threadgroup memory: `start` and its parts, each a number so many times */
struct spot {
	nir_intrinsic_instr *instr;
	unsigned count;
	struct part parts[MOST_PARTS];
	uint64_t start, most;
	unsigned weight;
	bool word;                      /* and nothing else is read or written there */
	bool known;                     /* the lanes' places */
};

struct table {
	uint32_t start, stride, rows;
};

static bool
split(const struct sharing *m, struct hash_table *bounds, nir_scalar s, uint64_t times, struct spot *spot, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (times > 1u << 20 || deep == MOST_DEEP || s.def->bit_size != 32)
		return false;
	if (nir_scalar_is_const(s)) {
		spot->start += times * nir_scalar_as_uint(s);
		return nir_scalar_as_uint(s) < 1u << 20;
	}
	const uint32_t most = nir_unsigned_upper_bound(m->s, bounds, s);
	if (nir_scalar_is_alu(s) && nir_op_infos[nir_scalar_alu_op(s)].num_inputs == 2) {
		const nir_scalar a = nir_scalar_chase_alu_src(s, 0), b = nir_scalar_chase_alu_src(s, 1);
		switch (nir_scalar_alu_op(s)) {
		case nir_op_iadd:
			return split(m, bounds, a, times, spot, deep + 1) && split(m, bounds, b, times, spot, deep + 1);
		case nir_op_ior: /* (`2 * x + 1`, where the two have no bit in common) */
			if (nir_scalar_is_const(b) && nir_scalar_as_uint(b) < 1u << MIN2(nir_def_num_lsb_zero(m->zeros, a), 20))
				return split(m, bounds, a, times, spot, deep + 1) && split(m, bounds, b, times, spot, deep + 1);
			break;
		case nir_op_ishl:
			if (nir_scalar_is_const(b) && nir_scalar_as_uint(b) < 20)
				return split(m, bounds, a, times << nir_scalar_as_uint(b), spot, deep + 1);
			break;
		case nir_op_imul:
			if (nir_scalar_is_const(b) && nir_scalar_as_uint(b) < 1u << 20)
				return split(m, bounds, a, times * nir_scalar_as_uint(b), spot, deep + 1);
			break;
		default:
			break;
		}
	}
	if (most >= 1u << 20 || spot->count == MOST_PARTS)
		return false;
	struct place place = { 0 };
	spot->known &= take_apart(m, s, &place, 0);
	struct part *part = &spot->parts[spot->count++];
	*part = (struct part){ .of = s, .times = (uint32_t)times, .most = most };
	memcpy(part->lane, place.lane, sizeof(part->lane));
	return true;
}

/* Where a lane reads or writes, as if what the lanes have in common were 0. With `t`: after rows and columns have changed places */
static uint32_t
place_in(const struct spot *spot, const struct table *t, unsigned lane)
{
	const uint32_t from = (uint32_t)spot->start - (t != NULL ? t->start : 0);
	uint32_t at = t == NULL ? from : t->start + from / t->stride * 4 + from % t->stride * t->rows;
	for (unsigned k = 0; k < spot->count; k++) {
		const struct part *part = &spot->parts[k];
		at += part->lane[lane] * (t == NULL ? part->times : part->times % t->stride == 0 ? part->times / t->stride * 4 : part->times * t->rows);
	}
	return at;
}

/* Two reads of a word at the same place but for so many bytes, in every lane and every round */
static bool
is_word_beside(const struct spot *a, const struct spot *b, const struct table *t, uint32_t bytes)
{
	if (a->count != b->count || a->weight != b->weight || a->instr->instr.block != b->instr->instr.block || place_in(a, t, 0) + bytes != place_in(b, t, 0))
		return false;
	for (unsigned k = 0; k < a->count; k++) {
		if (!nir_scalar_equal(a->parts[k].of, b->parts[k].of) || a->parts[k].times != b->parts[k].times)
			return false;
	}
	return true;
}

/* How long the lookups take, in tenths of a clock for 16 threads: 9 for each and 5.4 for each line of 64 bytes that it needs, as measured (tools/waits.m). Reads of up to four words
 * side by side become one (join_lookups()), and a line that several reads need counts once (share_lookups()). By how deep they are in loops. */
static unsigned
work_of(const struct spot *spots, unsigned count, const struct table *t)
{
	enum { DEPTHS = 3, LINES = (1 << 20) / 64, LOOKUP = 90, LINE = 54 };
	BITSET_WORD *seen = calloc(DEPTHS, BITSET_BYTES(LINES));
	unsigned work = 0;
	for (unsigned i = 0; i < count && seen != NULL; i++) {
		const struct spot *spot = &spots[i];
		const bool reads = spot->instr->intrinsic == nir_intrinsic_load_shared;
		uint32_t own[LANES];
		unsigned lines = 0;
		for (unsigned l = 0; l < LANES && spot->known; l++) { /* (of one whose places are not known only the lookup counts) */
			own[l] = place_in(spot, t, l) / 64 % LINES;
			bool new = true;
			if (reads) {
				BITSET_WORD *of = seen + BITSET_WORDS(LINES) * (spot->weight == 1 ? 0 : spot->weight == 8 ? 1 : 2);
				new = !BITSET_TEST(of, own[l]);
				BITSET_SET(of, own[l]);
			}
			for (unsigned k = 0; k < l && !reads && new; k++)
				new = own[k] != own[l];
			lines += new;
		}
		/* the first word of a row of them has none before it, and each fourth one after it begins a lookup again */
		unsigned before = 0;
		for (bool more = reads; more && before < 64;) {
			more = false;
			for (unsigned k = 0; k < count && !more; k++)
				more = spots[k].instr->intrinsic == nir_intrinsic_load_shared && is_word_beside(&spots[k], spot, t, 4 * (before + 1));
			before += more;
		}
		work += spot->weight * ((before % 4 == 0 ? LOOKUP : 0) + lines * LINE);
	}
	free(seen);
	return work;
}

/* Whether all of these are places in a table with rows so many bytes apart: how many rows there are, and that it is no larger the other way round */
static bool
is_table(const struct spot *spots, unsigned count, uint32_t end, struct table *t)
{
	uint32_t rows = 0, columns = 0;
	for (unsigned i = 0; i < count; i++) {
		const struct spot *spot = &spots[i];
		const uint32_t from = (uint32_t)spot->start - t->start;
		uint32_t row = from / t->stride, column = from % t->stride;
		if (column % 4 != 0)
			return false;
		for (unsigned k = 0; k < spot->count; k++) {
			const struct part *part = &spot->parts[k];
			if (part->times % t->stride == 0)
				row += part->times / t->stride * part->most;
			else if (part->times % 4 == 0)
				column += part->times * part->most;
			else
				return false;
		}
		if (column >= t->stride)
			return false;
		rows = MAX2(rows, row + 1);
		columns = MAX2(columns, column / 4 + 1);
	}
	t->rows = rows;
	return rows > 1 && (uint64_t)rows * columns * 4 <= end - t->start;
}

static void
turn(struct spot *spot, const struct table *t)
{
	nir_intrinsic_instr *i = spot->instr;
	nir_builder b = nir_builder_at(nir_before_instr(&i->instr));
	const uint32_t from = (uint32_t)spot->start - t->start;
	nir_def *address = nir_imm_int(&b, (int)(t->start + from / t->stride * 4 + from % t->stride * t->rows));
	for (unsigned k = 0; k < spot->count; k++) {
		const struct part *part = &spot->parts[k];
		const uint32_t times = part->times % t->stride == 0 ? part->times / t->stride * 4 : part->times * t->rows;
		address = nir_iadd(&b, nir_imul_imm(&b, nir_channel(&b, part->of.def, part->of.comp), times), address);
	}
	nir_src_rewrite(&i->src[i->intrinsic == nir_intrinsic_store_shared], address);
	nir_intrinsic_set_base(i, 0);
	nir_intrinsic_set_align(i, 4, 0);
}

static int
by_start(const void *a, const void *b)
{
	const struct spot *x = a, *y = b;
	return x->start != y->start ? (x->start < y->start ? -1 : 1) : 0;
}

/* Those from `spots` on that share memory, `count` of them, which ends at `end` */
static bool
turn_table(struct spot *spots, unsigned count, uint32_t end)
{
	struct table best = { 0 };
	for (unsigned i = 0; i < count; i++) {
		if (!spots[i].word)
			return false;
	}
	/* (a quarter less, or it stays as it is: what is known of the places is not all) */
	unsigned least = work_of(spots, count, NULL) / 4 * 3;
	for (unsigned i = 0; i < count; i++) {
		for (unsigned k = 0; k < spots[i].count; k++) {
			struct table t = { .start = (uint32_t)spots[0].start, .stride = spots[i].parts[k].times };
			if (t.stride < 32 || t.stride % 4 != 0 || t.stride == best.stride || !is_table(spots, count, end, &t))
				continue;
			const unsigned after = work_of(spots, count, &t);
			if (after < least) {
				least = after;
				best = t;
			}
		}
	}
	for (unsigned i = 0; i < count && best.stride != 0; i++)
		turn(&spots[i], &best);
	return best.stride != 0;
}

/* All accesses to threadgroup memory, and `change` for those that share some, if each one's place is known well enough */
static bool
each_table(nir_shader *s, bool (*change)(struct spot *spots, unsigned count, uint32_t end))
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	bool masks = false;
	struct sharing m = { .s = s, .size = { s->info.workgroup_size[0], s->info.workgroup_size[1], s->info.workgroup_size[2] }, .masks = &masks };
	if (s->info.workgroup_size_variable || m.size[0] * m.size[1] * m.size[2] % LANES != 0)
		return false;
	struct spot *spots = calloc(MOST_SPOTS, sizeof(*spots));
	struct hash_table *bounds = _mesa_pointer_hash_table_create(NULL);
	m.zeros = _mesa_pointer_hash_table_create(NULL);
	unsigned count = 0;
	bool known = spots != NULL, progress = false;
	nir_metadata_require(impl, nir_metadata_divergence | nir_metadata_block_index);
	nir_counters_at_most(impl, bounds);
	nir_foreach_block(block, impl) {
		unsigned weight = 1;
		for (const nir_cf_node *in = block->cf_node.parent; in != NULL; in = in->parent)
			weight *= in->type == nir_cf_node_loop && weight < 64 ? 8 : 1; /* 1, 8 or 64 */
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_deref && nir_deref_mode_may_be(nir_instr_as_deref(instr), nir_var_mem_shared))
				known = false;
			if (instr->type != nir_instr_type_intrinsic || !known)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			unsigned bytes, address = 0;
			bool word = false;
			switch (i->intrinsic) {
			case nir_intrinsic_load_shared:
				bytes = i->def.num_components * i->def.bit_size / 8;
				word = bytes == 4 && i->def.bit_size == 32;
				break;
			case nir_intrinsic_store_shared:
				address = 1;
				bytes = i->src[0].ssa->num_components * i->src[0].ssa->bit_size / 8;
				word = bytes == 4 && i->src[0].ssa->bit_size == 32;
				break;
			case nir_intrinsic_shared_atomic: case nir_intrinsic_shared_atomic_swap:
				bytes = 4;
				break;
			default: /* (what else goes to this memory is not known here) */
				if (strstr(nir_intrinsic_infos[i->intrinsic].name, "shared") != NULL)
					known = false;
				continue;
			}
			struct spot *spot = &spots[count];
			known = count++ < MOST_SPOTS - 1;
			*spot = (struct spot){ .instr = i, .word = word, .known = true, .weight = weight, .start = nir_intrinsic_base(i) };
			known = known && split(&m, bounds, nir_get_scalar(i->src[address].ssa, 0), 1, spot, 0);
			spot->most = spot->start + bytes;
			for (unsigned k = 0; k < spot->count; k++)
				spot->most += (uint64_t)spot->parts[k].times * spot->parts[k].most;
		}
	}
	if (known && count != 0) {
		qsort(spots, count, sizeof(*spots), by_start);
		for (unsigned i = 0, next; i < count; i = next) {
			uint64_t end = spots[i].most;
			for (next = i + 1; next < count && spots[next].start < end; next++)
				end = MAX2(end, spots[next].most);
			if (end < 1u << 20)
				progress |= change(&spots[i], next - i, (uint32_t)end);
		}
	}
	_mesa_hash_table_destroy(bounds, NULL);
	_mesa_hash_table_destroy(m.zeros, NULL);
	free(spots);
	return nir_progress(progress, impl, nir_metadata_control_flow);
}

bool
turn_tables(nir_shader *s)
{
	return each_table(s, turn_table);
}

/* Tables in threadgroup memory of floats that all were half floats, kept as those.
 *
 * A convolution may widen its input and its weights to 32 bits, put them into threadgroup memory and read many of them in each round. As they were they take half the lines, and
 * one lookup, and one instruction that hands a word from lane to lane, brings two of them. Nothing changes in what is calculated: what is widened after the memory is the same as
 * what was widened before it. Every address in the table becomes half as much. A read has to know which half of a word is its own; a write need not. */
static nir_def *half_of(nir_builder *b, nir_scalar s, bool make, unsigned deep);

static bool
half_constant(nir_const_value v, uint16_t *half)
{
	*half = _mesa_float_to_half(v.f32);
	union { float f; uint32_t u; } back = { .f = _mesa_half_to_float(*half) };
	return back.u == v.u32;
}

static bool
is_if_phi(const nir_phi_instr *phi)
{
	const nir_cf_node *before = nir_cf_node_prev(&phi->instr.block->cf_node);
	return before != NULL && before->type == nir_cf_node_if;
}

/* The half float that this is the wider form of, made in front of the cursor; without `make` only whether there is one */
static nir_def *
half_of(nir_builder *b, nir_scalar s, bool make, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (s.def->bit_size != 32 || deep == 6)
		return NULL;
	if (nir_scalar_is_const(s)) {
		uint16_t half;
		const bool is_one = half_constant(nir_scalar_as_const_value(s), &half);
		if (!is_one || !make)
			return is_one ? s.def : NULL;
		/* (at the function's start: a way that only brings a constant stays empty, as reads_without_branches() wants it) */
		nir_builder first = nir_builder_at(nir_before_impl(b->impl));
		return nir_imm_intN_t(&first, half, 16);
	}
	if (nir_def_instr(s.def)->type == nir_instr_type_phi) {
		nir_phi_instr *phi = nir_instr_as_phi(nir_def_instr(s.def));
		if (!is_if_phi(phi) || phi->def.num_components != 1)
			return NULL;
		nir_foreach_phi_src(src, phi) {
			if (half_of(b, nir_get_scalar(src->src.ssa, 0), false, deep + 1) == NULL)
				return NULL;
		}
		if (!make)
			return s.def;
		nir_phi_instr *short_ = nir_phi_instr_create(b->shader);
		nir_def_init(&short_->instr, &short_->def, 1, 16);
		const nir_cursor here = b->cursor;
		nir_foreach_phi_src(src, phi) {
			b->cursor = nir_after_block_before_jump(src->pred);
			nir_phi_instr_add_src(short_, src->pred, half_of(b, nir_get_scalar(src->src.ssa, 0), true, deep + 1));
		}
		b->cursor = nir_before_instr(&phi->instr);
		nir_builder_instr_insert(b, &short_->instr);
		b->cursor = here;
		return &short_->def;
	}
	if (!nir_scalar_is_alu(s))
		return NULL;
	if (nir_scalar_alu_op(s) == nir_op_f2f32) {
		const nir_scalar from = nir_scalar_chase_alu_src(s, 0);
		return from.def->bit_size != 16 ? NULL : make ? nir_channel(b, from.def, from.comp) : s.def;
	}
	if (nir_scalar_alu_op(s) == nir_op_bcsel) {
		const nir_scalar which = nir_scalar_chase_alu_src(s, 0), yes = nir_scalar_chase_alu_src(s, 1), no = nir_scalar_chase_alu_src(s, 2);
		nir_def *x = half_of(b, yes, make, deep + 1), *y = x != NULL ? half_of(b, no, make, deep + 1) : NULL;
		return y == NULL ? NULL : make ? nir_bcsel(b, nir_channel(b, which.def, which.comp), x, y) : s.def;
	}
	return NULL;
}

static bool
may_be_halves(const struct spot *spots, unsigned count, uint32_t start, struct hash_table *zeros)
{
	unsigned reads = 0;
	for (unsigned i = 0; i < count; i++) {
		const struct spot *spot = &spots[i];
		const bool read = spot->instr->intrinsic == nir_intrinsic_load_shared;
		if (!spot->word || (spot->start - start) % 4 != 0)
			return false;
		for (unsigned k = 0; k < spot->count; k++) {
			const struct part *part = &spot->parts[k];
			/* (`2 * (x % 32)` comes as `x & 62`: the number is even, and not how often it counts) */
			if (part->times % 4 != 0 || (read && part->times % 8 != 0 && nir_def_num_lsb_zero(zeros, part->of) == 0))
				return false;
		}
		if (!read && half_of(NULL, nir_get_scalar(spot->instr->src[0].ssa, 0), false, 0) == NULL)
			return false;
		reads += read;
	}
	return reads != 0 && start % 4 == 0;
}

static bool
halve_table(struct spot *spots, unsigned count, uint32_t end)
{
	const uint32_t start = (uint32_t)spots[0].start;
	struct hash_table *zeros = _mesa_pointer_hash_table_create(NULL);
	const bool may = may_be_halves(spots, count, start, zeros);
	_mesa_hash_table_destroy(zeros, NULL);
	if (!may)
		return false;
	for (unsigned i = 0; i < count; i++) {
		struct spot *spot = &spots[i];
		nir_intrinsic_instr *was = spot->instr;
		const bool read = was->intrinsic == nir_intrinsic_load_shared;
		const uint32_t place = ((uint32_t)spot->start - start) / 2;
		nir_builder b = nir_builder_at(nir_before_instr(&was->instr));
		nir_def *address = nir_imm_int(&b, (int)(start + (read ? place & ~3u : place)));
		for (unsigned k = 0; k < spot->count; k++)
			address = nir_iadd(&b, nir_imul_imm(&b, nir_channel(&b, spot->parts[k].of.def, spot->parts[k].of.comp), spot->parts[k].times / 2), address);
		if (read) {
			nir_def *word = nir_load_shared(&b, 1, 32, address, .align_mul = 4, .align_offset = 0, .access = nir_intrinsic_access(was));
			nir_def *half = place % 4 == 0 ? nir_unpack_32_2x16_split_x(&b, word) : nir_unpack_32_2x16_split_y(&b, word);
			nir_def_replace(&was->def, nir_f2f32(&b, half));
		} else {
			nir_store_shared(&b, half_of(&b, nir_get_scalar(was->src[0].ssa, 0), true, 0), address, .write_mask = 1, .align_mul = 2, .align_offset = 0, .access = nir_intrinsic_access(was));
			nir_instr_remove(&was->instr);
		}
	}
	return true;
}

bool
halve_tables(nir_shader *s)
{
	return each_table(s, halve_table);
}

/* ---- Divisions of small numbers ----
 *
 * The GPU has no division of whole numbers, and for any two of 32 bits Mesa needs 35 instructions, with two multiplications of which the upper half counts.
 * Below 2^24 a float has the number itself: times the reciprocal of the divisor it is the quotient, or a little less where the reciprocal was made a little
 * smaller first, and the remainder says whether one is missing. The GPU's reciprocal may be two steps off for this. (So it is on a CPU with each such reciprocal
 * for every divisor to 70,000 and 100,000 others, at the numbers where the quotient changes.)
 *
 * What is small is mostly a thread's place, with which kernels find rows and columns. How large that gets the dispatch says, and not the kernel: the program
 * then counts on V3DC_MOST_PLACES, and `places` says so. */

/* What a value is at most, by the keys of nir_unsigned_upper_bound()'s own table */
static void
at_most(struct hash_table *bounds, nir_scalar s, uint32_t most)
{
	const uint32_t key = (s.def->index + 1) << (ffs(NIR_MAX_VEC_COMPONENTS) - 1) | s.comp;
	_mesa_hash_table_insert(bounds, (void *)(uintptr_t)key, (void *)(uintptr_t)most);
}

static bool
is_intrinsic(nir_scalar s, nir_intrinsic_op op, unsigned component)
{
	return nir_scalar_is_intrinsic(s) && nir_scalar_intrinsic_op(s) == op && s.comp == component;
}

/* Word k of the buffer `offsets` - 1 */
static bool
is_offset(nir_scalar s, unsigned offsets, unsigned k)
{
	if (offsets == 0 || !nir_scalar_is_intrinsic(s) || nir_scalar_intrinsic_op(s) != nir_intrinsic_load_ubo)
		return false;
	nir_intrinsic_instr *load = nir_def_as_intrinsic(s.def);
	return nir_src_is_const(load->src[0]) && nir_src_as_uint(load->src[0]) == offsets - 1 && nir_src_is_const(load->src[1])
		&& nir_src_as_uint(load->src[1]) + 4 * s.comp == 4 * k;
}

static void
places_at_most(nir_function_impl *impl, struct hash_table *bounds, const uint16_t size[3], unsigned offsets, uint32_t most)
{
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			nir_def *def = nir_instr_def(instr);
			if (def == NULL || def->bit_size != 32)
				continue;
			for (unsigned c = 0; c < def->num_components; c++) {
				const nir_scalar s = nir_get_scalar(def, c);
				if (c < 3 && is_intrinsic(s, nir_intrinsic_load_global_invocation_id, c)) {
					at_most(bounds, s, most);
				} else if (c < 3 && is_intrinsic(s, nir_intrinsic_load_workgroup_id, c)) {
					at_most(bounds, s, most / size[c]);
				} else if (nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == nir_op_iadd) {
					const nir_scalar x = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0)), y = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 1));
					for (unsigned k = 0; k < 3; k++)
						if ((is_intrinsic(x, nir_intrinsic_load_workgroup_id, k) && is_intrinsic(y, nir_intrinsic_load_base_workgroup_id, k)) ||
						    (is_intrinsic(y, nir_intrinsic_load_workgroup_id, k) && is_intrinsic(x, nir_intrinsic_load_base_workgroup_id, k)))
							at_most(bounds, s, most / size[k]);
						else if ((is_intrinsic(x, nir_intrinsic_load_global_invocation_id, k) && is_offset(y, offsets, k)) ||
							 (is_intrinsic(y, nir_intrinsic_load_global_invocation_id, k) && is_offset(x, offsets, k)))
							at_most(bounds, s, most);
				}
			}
		}
	}
}

/* 1 / d, and a little less, or with `more` a little more: so that a float below 2^24 times it is never rounded over the next whole number, or never under one */
static float
near_reciprocal(uint32_t d, bool more)
{
	const double wanted = 1.0 / d * (more ? 1 + 0x1p-24 : 1 - 0x1p-24);
	float r = (float)wanted;
	while (more ? r < wanted : r > wanted)
		r = nextafterf(r, more ? 1.0f : 0.0f);
	return r;
}

/* Some kernels are given their divisors as multipliers: of a buffer's word M and a shift, x / 9 is (umul_high(x, M) + x) >> 4, with the bit that the sum may carry put in again. Once
 * the words are known (a second program), and x is small, that is a division by 9 again, and what is left of it a rest, whose bounds say more: see divide_small(). */
struct named {
	nir_shader *s;
	struct hash_table *without, *with;
	bool places, counts;    /* may it count on V3DC_MOST_PLACES, and does it? */
};

static nir_scalar
part_of(nir_scalar s, unsigned k)
{
	return nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, k));
}

static bool
is_op(nir_scalar s, nir_op op)
{
	return nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == op;
}

static uint32_t
most_below(const struct named *n, nir_scalar x, uint32_t limit, bool *counts)
{
	const uint32_t most = nir_unsigned_upper_bound(n->s, n->without, x);
	*counts = most > limit && n->places;
	return *counts ? nir_unsigned_upper_bound(n->s, n->with, x) : most;
}

/* `high` = umul_high(x, M) for a constant M */
static bool
is_high_half(nir_scalar high, nir_scalar *x, uint32_t *by)
{
	if (!is_op(high, nir_op_umul_high))
		return false;
	for (unsigned k = 0; k < 2; k++)
		if (nir_scalar_is_const(part_of(high, k)) && !nir_scalar_is_const(part_of(high, !k))) {
			*by = nir_scalar_as_uint(part_of(high, k));
			*x = part_of(high, !k);
			return true;
		}
	return false;
}

/* `sum` = umul_high(x, M) + x */
static bool
is_high_and_whole(nir_scalar sum, nir_scalar *high, nir_scalar *x, uint32_t *by)
{
	if (!is_op(sum, nir_op_iadd))
		return false;
	for (unsigned k = 0; k < 2; k++) {
		*high = part_of(sum, k);
		if (is_high_half(*high, x, by) && nir_scalar_equal(*x, part_of(sum, !k)))
			return true;
	}
	return false;
}

/* The d for which x * times >> shift is x / d for all x up to `most`, or 0: too much by x * over / (d << shift), which has to stay below the 1 / d that a quotient is off the next one */
static uint32_t
divisor_of(uint64_t times, unsigned shift, uint32_t most)
{
	if (times == 0 || shift > 62)
		return 0;
	const uint64_t whole = UINT64_C(1) << shift, d = (whole + times - 1) / times;
	if (d < 3 || d > 0xffffff)
		return 0;
	const uint64_t over = d * times - whole;
	return (unsigned __int128)over * most < whole ? (uint32_t)d : 0;
}

static bool
name_division(nir_builder *b, nir_alu_instr *alu, void *data)
{
	struct named *n = data;
	bool counts = false;
	if (alu->def.num_components != 1 || (alu->def.bit_size != 32 && alu->op != nir_op_ult))
		return false;
	const nir_scalar all = nir_get_scalar(&alu->def, 0);
	const uint32_t limit = 0xffffff;
	nir_scalar x, high;
	uint32_t by;
	nir_def *instead = NULL;
	b->cursor = nir_before_instr(&alu->instr);
	switch (alu->op) {
	case nir_op_umul_high:
	case nir_op_ushr: {
		const bool shifted = alu->op == nir_op_ushr;
		if (shifted && !nir_scalar_is_const(part_of(all, 1)))
			return false;
		if (!shifted) /* (part of more, it seems) */
			nir_foreach_use_including_if(use, &alu->def)
				if (!nir_src_is_if(use) && nir_src_use_instr(use)->type == nir_instr_type_alu &&
				    (nir_instr_as_alu(nir_src_use_instr(use))->op == nir_op_iadd || nir_instr_as_alu(nir_src_use_instr(use))->op == nir_op_ushr))
					return false;
		const nir_scalar from = shifted ? part_of(all, 0) : all;
		const unsigned shift = 32 + (shifted ? nir_scalar_as_uint(part_of(all, 1)) & 31 : 0);
		uint64_t times;
		if (is_high_half(from, &x, &by))
			times = by;
		else if (is_high_and_whole(from, &high, &x, &by))
			times = by + (UINT64_C(1) << 32);
		else
			return false;
		const uint32_t most = most_below(n, x, limit, &counts), d = most <= limit ? divisor_of(times, shift, most) : 0;
		if (d != 0)
			instead = nir_udiv(b, nir_mov_scalar(b, x), nir_imm_int(b, d));
		break;
	}
	case nir_op_ult: /* was the sum carried over? */
		if (nir_src_bit_size(alu->src[0].src) == 32 && is_high_and_whole(part_of(all, 0), &high, &x, &by) &&
		    (nir_scalar_equal(part_of(all, 1), high) || nir_scalar_equal(part_of(all, 1), x)) && most_below(n, x, limit, &counts) <= limit)
			instead = nir_imm_false(b);
		break;
	case nir_op_ior:
		for (unsigned k = 0; k < 2 && instead == NULL; k++)
			if (nir_scalar_is_const(part_of(all, k)) && nir_scalar_as_uint(part_of(all, k)) == 0)
				instead = nir_mov_scalar(b, part_of(all, !k));
		break;
	case nir_op_iadd: /* x + -(d * (x / d)) */
	case nir_op_isub:
		for (unsigned k = alu->op == nir_op_iadd ? 0 : 1; k < 2 && instead == NULL; k++) {
			nir_scalar product = part_of(all, k);
			if (alu->op == nir_op_iadd) {
				if (!is_op(product, nir_op_ineg))
					continue;
				product = part_of(product, 0);
			}
			if (!is_op(product, nir_op_imul))
				continue;
			for (unsigned j = 0; j < 2 && instead == NULL; j++) {
				const nir_scalar d = part_of(product, j), q = part_of(product, !j);
				if (nir_scalar_is_const(d) && nir_scalar_as_uint(d) != 0 && is_op(q, nir_op_udiv) && nir_scalar_is_const(part_of(q, 1)) &&
				    nir_scalar_as_uint(part_of(q, 1)) == nir_scalar_as_uint(d) && nir_scalar_equal(part_of(q, 0), part_of(all, !k)))
					instead = nir_umod(b, nir_mov_scalar(b, part_of(q, 0)), nir_imm_int(b, nir_scalar_as_uint(d)));
			}
		}
		break;
	default:
		break;
	}
	if (instead == NULL)
		return false;
	n->counts |= counts;
	nir_def_replace(&alu->def, instead);
	return true;
}

static bool
has_high_halves(nir_function_impl *impl)
{
	nir_foreach_block(block, impl)
		nir_foreach_instr(instr, block)
			if (instr->type == nir_instr_type_alu && nir_instr_as_alu(instr)->op == nir_op_umul_high &&
			    (nir_src_is_const(nir_instr_as_alu(instr)->src[0].src) || nir_src_is_const(nir_instr_as_alu(instr)->src[1].src)))
				return true;
	return false;
}

/* true: it counts on V3DC_MOST_PLACES */
static bool
name_divisions(nir_shader *s, const uint16_t size[3], unsigned offsets, bool places)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	if (!has_high_halves(impl))
		return false;
	bool more = true, counts = false;
	for (unsigned k = 0; k < 8 && more; k++) { /* what is divided is often what another division left */
		struct named n = { s, _mesa_pointer_hash_table_create(NULL), _mesa_pointer_hash_table_create(NULL), places, false };
		nir_counters_at_most(impl, n.without);
		nir_counters_at_most(impl, n.with);
		if (places)
			places_at_most(impl, n.with, size, offsets, V3DC_MOST_PLACES);
		more = nir_shader_alu_pass(s, name_division, nir_metadata_control_flow, &n);
		counts |= n.counts;
		_mesa_hash_table_destroy(n.without, NULL);
		_mesa_hash_table_destroy(n.with, NULL);
		if (more)
			NIR_PASS(_, s, nir_opt_constant_folding);
	}
	NIR_PASS(_, s, nir_opt_copy_prop);
	NIR_PASS(_, s, nir_opt_cse);
	NIR_PASS(_, s, nir_opt_dce);
	return counts;
}

/* x * times >> shift for x / d up to `most`, in 24 bits by 24 whose product has no more than 32: as few bits as do */
static bool
short_way(uint32_t d, uint32_t most, uint32_t *times, unsigned *shift)
{
	for (unsigned k = 0; k < 32; k++) {
		const uint64_t whole = UINT64_C(1) << k, m = (whole + d - 1) / d, over = m * d - whole;
		if (m > 0xffffff || m * most > UINT32_MAX)
			return false;
		if (over * most < whole) {
			*times = (uint32_t)m;
			*shift = k;
			return true;
		}
	}
	return false;
}

/* What a number is at most without its sign, and whether it may have one */
struct extent {
	uint32_t most;
	bool sign;
};

/* n / d and n % d, for an n that is below 2^24 without its sign */
static nir_def *
divide(nir_builder *b, nir_def *n, struct extent of, nir_scalar by, bool sign, bool rest)
{
	const bool known = nir_scalar_is_const(by);
	const uint32_t number = known ? nir_scalar_as_uint(by) : 0;
	nir_def *given = nir_mov_scalar(b, by), *d = sign && !known ? nir_iabs(b, given) : given, *size = of.sign ? nir_iabs(b, n) : n, *q, *r;
	const uint32_t was = b->fp_math_ctrl;
	b->fp_math_ctrl = nir_fp_no_fast_math;
	uint32_t times;
	unsigned shift;
	if (known && short_way(number, of.most, &times, &shift)) {
		q = nir_ushr_imm(b, nir_umul24(b, size, nir_imm_int(b, times)), shift);
		r = nir_isub(b, size, nir_umul24(b, q, d));
	} else if (known && of.most < 1u << 22) {
		q = nir_f2u32(b, nir_fmul_imm(b, nir_u2f32(b, size), near_reciprocal(number, true)));
		r = nir_isub(b, size, nir_umul24(b, q, d));
	} else {
		nir_def *part = known ? nir_imm_float(b, near_reciprocal(number, false)) : nir_iadd_imm(b, nir_frcp(b, nir_u2f32(b, d)), -4);
		q = nir_f2u32(b, nir_fmul(b, nir_u2f32(b, size), part));
		/* (a divisor of more than 24 bits has the quotient 0) */
		r = nir_isub(b, size, nir_umul24(b, q, d));
		if (known ? of.most >= (uint64_t)number << 22 : of.most >= 1u << 20) {
			nir_def *further = nir_f2u32(b, nir_fmul(b, nir_u2f32(b, r), part));
			q = nir_iadd(b, q, further);
			r = nir_isub(b, r, nir_umul24(b, further, d));
		}
		nir_def *once_more = nir_uge(b, r, d);
		q = nir_bcsel(b, once_more, nir_iadd_imm(b, q, 1), q);
		r = nir_bcsel(b, once_more, nir_isub(b, r, d), r);
	}
	b->fp_math_ctrl = was;
	if (rest)
		return of.sign ? nir_bcsel(b, nir_ilt_imm(b, n, 0), nir_ineg(b, r), r) : r;
	nir_def *turns = !of.sign ? given : known ? n : nir_ixor(b, n, given); /* negative where the quotient is */
	return of.sign || (sign && !known) ? nir_bcsel(b, nir_ilt_imm(b, turns, 0), nir_ineg(b, q), q) : q;
}

bool
divide_small(nir_shader *s, const uint16_t size[3], unsigned offsets, bool *places)
{
	bool progress = false;
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	if (name_divisions(s, size, offsets, places != NULL))
		*places = true;
	struct hash_table *without = _mesa_pointer_hash_table_create(NULL), *with = _mesa_pointer_hash_table_create(NULL);
	/* of the quotients and rests made here, and those that count on `places` */
	struct hash_table *extents = _mesa_pointer_hash_table_create(NULL);
	struct set *count_on = _mesa_pointer_set_create(NULL);
	nir_counters_at_most(impl, without);
	nir_counters_at_most(impl, with);
	if (places != NULL)
		places_at_most(impl, with, size, offsets, V3DC_MOST_PLACES);
	nir_builder b = nir_builder_create(impl);
	nir_foreach_block(block, impl) {
		nir_foreach_instr_safe(instr, block) {
			if (instr->type != nir_instr_type_alu)
				continue;
			nir_alu_instr *alu = nir_instr_as_alu(instr);
			const bool sign = alu->op == nir_op_idiv || alu->op == nir_op_irem, rest = alu->op == nir_op_irem || alu->op == nir_op_umod;
			if ((!sign && !rest && alu->op != nir_op_udiv) || alu->def.bit_size != 32)
				continue;
			struct extent of[NIR_MAX_VEC_COMPONENTS];
			nir_def *parts[NIR_MAX_VEC_COMPONENTS];
			bool small = true, counts = false;
			for (unsigned c = 0; small && c < alu->def.num_components; c++) {
				const nir_scalar n = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), 0));
				const nir_scalar d = nir_scalar_chase_movs(nir_scalar_chase_alu_src(nir_get_scalar(&alu->def, c), 1));
				if (nir_scalar_is_const(n) || (nir_scalar_is_const(d) && (nir_scalar_as_uint(d) > 0xffffff || nir_scalar_as_uint(d) < 3 || util_is_power_of_two_or_zero(nir_scalar_as_uint(d))))) {
					small = false; /* Mesa knows better */
					break;
				}
				const struct hash_entry *made = n.def->num_components == 1 ? _mesa_hash_table_search(extents, n.def) : NULL;
				if (made != NULL) {
					of[c] = *(const struct extent *)made->data;
					counts |= _mesa_set_search(count_on, n.def) != NULL;
				} else {
					of[c] = (struct extent){ nir_unsigned_upper_bound(s, without, n), false };
					if (of[c].most > 0xffffff && places != NULL) {
						of[c].most = nir_unsigned_upper_bound(s, with, n);
						counts = true;
					}
				}
				/* (as a number without a sign a negative one is a large one) */
				small = of[c].most <= 0xffffff && (sign || !of[c].sign);
			}
			if (!small)
				continue;
			b.cursor = nir_before_instr(instr);
			for (unsigned c = 0; c < alu->def.num_components; c++) {
				const nir_scalar whole = nir_get_scalar(&alu->def, c);
				parts[c] = divide(&b, nir_mov_scalar(&b, nir_scalar_chase_alu_src(whole, 0)), of[c], nir_scalar_chase_movs(nir_scalar_chase_alu_src(whole, 1)), sign, rest);
				struct extent *extent = ralloc(extents, struct extent);
				const nir_scalar by = nir_scalar_chase_movs(nir_scalar_chase_alu_src(whole, 1));
				const uint32_t least = nir_scalar_is_const(by) ? nir_scalar_as_uint(by) : 0; /* (of a divisor with a sign its size is not known here) */
				const uint32_t reaches = least == 0 || least > INT32_MAX ? of[c].most : rest ? MIN2(of[c].most, least - 1) : of[c].most / least;
				*extent = (struct extent){ reaches, of[c].sign || (sign && !rest && !nir_scalar_is_const(nir_scalar_chase_movs(nir_scalar_chase_alu_src(whole, 1)))) };
				_mesa_hash_table_insert(extents, parts[c], extent);
				if (counts)
					_mesa_set_add(count_on, parts[c]);
				if (!extent->sign) {
					at_most(with, nir_get_scalar(parts[c], 0), extent->most);
					if (!counts)
						at_most(without, nir_get_scalar(parts[c], 0), extent->most);
				}
			}
			nir_def_replace(&alu->def, nir_vec(&b, parts, alu->def.num_components));
			if (counts)
				*places = true;
			progress = true;
		}
	}
	_mesa_hash_table_destroy(without, NULL);
	_mesa_hash_table_destroy(with, NULL);
	_mesa_hash_table_destroy(extents, NULL);
	_mesa_set_destroy(count_on, NULL);
	return nir_progress(progress, impl, nir_metadata_control_flow);
}
