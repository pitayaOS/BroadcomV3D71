// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* turns.c: two tables in threadgroup memory that take turns, for a wait less in each round of a loop.
 *
 * A convolution may fetch the weights of a round together, each thread a few, and each thread needs them all:
 *
 *	loop { table[mine] = weights...;  wait;  sum += ... * table[...];  wait; }
 *
 * The second wait is there because the next round writes over what a slower thread still reads. With a second table, and each round taking the other one, nobody does: a thread that
 * writes to the first one again has passed the wait of the round between, to which all others came when they had read. On a V3D 7.1.7 this takes 15 % less time (tools/batches.metal).
 *
 * It is right only if a round reads nothing but what the same round has written; else it would get what was there two rounds ago, and not one. Here that is not guessed from a form: the
 * addresses are calculated for every thread of the threadgroup, and each byte that one of them reads must be among those that some thread writes in any case. So they may depend on
 * nothing but constants and the thread's place. The other conditions:
 *
 *  - two waits in the loop, both in its body itself, and all writes to threadgroup memory before one of them and all reads behind it, in the order of the body;
 *  - nothing else is written or counted in the loop, so that there is nothing else that the wait could be for;
 *  - what is outside of the loop touches other bytes;
 *  - no round ends early (continue). That all threads leave the loop in the same round is a rule of Metal's, for all have to come to the same waits.
 *
 * The wait that goes from the loop is made once, behind it or before it: what comes there may write to the buffers that the loop reads. If the loop may have no round at all, one can only
 * be put there where all threads come by. */
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "util/bitset.h"
#include "util/hash_table.h"
#include "turns.h"

enum { THREADS = 256, MOST_BYTES = 32768, MOST_ACCESSES = 64, DEEP = 60 };

struct access {
	nir_intrinsic_instr *at;
	bool writes, always;    /* in every round, by every thread */
	unsigned order;         /* 0 before the first wait of the body, 1 between, 2 behind the second */
};

struct found {
	nir_shader *s;
	nir_loop *loop;
	nir_intrinsic_instr *waits[2];
	unsigned wait_count, count;
	struct access all[MOST_ACCESSES];
	bool fits, early;       /* a round may end the loop before the first wait */
};

/* A number for one thread, if it is made of constants and of the thread's place */
static bool
number_for(nir_shader *s, struct hash_table *known, unsigned thread, nir_scalar of, nir_const_value *v, unsigned deep)
{
	of = nir_scalar_chase_movs(of);
	if (nir_scalar_is_const(of)) {
		*v = nir_def_as_load_const(of.def)->value[of.comp];
		return true;
	}
	if (deep > DEEP || of.comp > 3)
		return false;
	const void *key = (const char *)of.def + of.comp; /* (a value is longer than four bytes) */
	struct hash_entry *e = _mesa_hash_table_search(known, key);
	if (e != NULL) {
		if (e->data != NULL)
			*v = *(const nir_const_value *)e->data;
		return e->data != NULL;
	}
	_mesa_hash_table_insert(known, key, NULL); /* not to be had, until it is: also for a loop's numbers, which are made of themselves */
	memset(v, 0, sizeof(*v));
	nir_instr *made = nir_def_instr(of.def);
	const uint16_t *size = s->info.workgroup_size;
	if (made->type == nir_instr_type_intrinsic && of.def->bit_size == 32) {
		switch (nir_instr_as_intrinsic(made)->intrinsic) {
		case nir_intrinsic_load_subgroup_invocation: v->u32 = thread % 16; break;
		case nir_intrinsic_load_subgroup_id: v->u32 = thread / 16; break;
		case nir_intrinsic_load_local_invocation_index: v->u32 = thread; break;
		case nir_intrinsic_load_local_invocation_id: v->u32 = of.comp == 0 ? thread % size[0] : of.comp == 1 ? thread / size[0] % size[1] : thread / size[0] / size[1]; break;
		case nir_intrinsic_load_workgroup_size: v->u32 = size[of.comp]; break;
		default: return false;
		}
	} else if (made->type == nir_instr_type_alu) {
		nir_alu_instr *alu = nir_instr_as_alu(made);
		const nir_op_info *info = &nir_op_infos[alu->op];
		nir_const_value from[NIR_ALU_MAX_INPUTS], *in[NIR_ALU_MAX_INPUTS];
		if (info->output_size != 0 || nir_alu_type_get_base_type(info->output_type) == nir_type_float)
			return false;
		unsigned bits = nir_alu_type_get_type_size(info->output_type) == 0 ? alu->def.bit_size : 0;
		for (unsigned i = 0; i < info->num_inputs; i++) {
			if (info->input_sizes[i] != 0 || nir_alu_type_get_base_type(info->input_types[i]) == nir_type_float
			    || !number_for(s, known, thread, nir_get_scalar(alu->src[i].src.ssa, alu->src[i].swizzle[of.comp]), &from[i], deep + 1))
				return false;
			in[i] = &from[i];
			if (nir_alu_type_get_type_size(info->input_types[i]) == 0)
				bits = nir_src_bit_size(alu->src[i].src);
		}
		nir_eval_const_opcode(alu->op, v, NULL, 1, bits, in, s->info.float_controls_execution_mode);
	} else if (made->type == nir_instr_type_phi && of.def->num_components == 1) { /* the same, whichever way was gone */
		bool first = true;
		nir_foreach_phi_src(src, nir_instr_as_phi(made)) {
			nir_const_value one;
			if (!number_for(s, known, thread, nir_get_scalar(src->src.ssa, 0), &one, deep + 1) || (!first && memcmp(&one, v, sizeof(one)) != 0))
				return false;
			*v = one;
			first = false;
		}
		if (first)
			return false;
	} else {
		return false;
	}
	nir_const_value *kept = ralloc(known, nir_const_value);
	*kept = *v;
	_mesa_hash_table_insert(known, key, kept);
	return true;
}

static nir_src *
place_of(nir_intrinsic_instr *access)
{
	return &access->src[access->intrinsic == nir_intrinsic_store_shared ? 1 : 0];
}

/* The bytes that the access touches for all threads. false: not known */
static bool
bytes_of(nir_shader *s, struct hash_table **known, unsigned threads, nir_intrinsic_instr *access, BITSET_WORD *bytes)
{
	const bool writes = access->intrinsic == nir_intrinsic_store_shared;
	const unsigned width = (writes ? nir_src_bit_size(access->src[0]) : access->def.bit_size) / 8, count = writes ? nir_src_num_components(access->src[0]) : access->def.num_components;
	const unsigned mask = writes ? nir_intrinsic_write_mask(access) : BITFIELD_MASK(count);
	for (unsigned t = 0; t < threads; t++) {
		nir_const_value v;
		if (!number_for(s, known[t], t, nir_get_scalar(place_of(access)->ssa, 0), &v, 0))
			return false;
		const uint64_t at = (uint64_t)v.u32 + (uint32_t)nir_intrinsic_base(access);
		if (at + width * count > MOST_BYTES)
			return false;
		for (unsigned b = 0; b < width * count; b++) {
			if ((mask >> b / width & 1) != 0)
				BITSET_SET(bytes, at + b);
		}
	}
	return true;
}

static bool
is_wait(const nir_intrinsic_instr *i)
{
	return i->intrinsic == nir_intrinsic_barrier && nir_intrinsic_execution_scope(i) == SCOPE_WORKGROUP;
}

/* What the loop does, in the order of its body */
static void
look_at(struct found *f, struct exec_list *body, bool inside)
{
	foreach_list_typed(nir_cf_node, node, node, body) {
		if (node->type == nir_cf_node_if) {
			look_at(f, &nir_cf_node_as_if(node)->then_list, true);
			look_at(f, &nir_cf_node_as_if(node)->else_list, true);
			continue;
		}
		if (node->type != nir_cf_node_block) { /* (a loop in it, whose jumps are its own: not looked into) */
			f->fits = false;
			return;
		}
		nir_foreach_instr(instr, nir_cf_node_as_block(node)) {
			if (instr->type == nir_instr_type_jump) {
				f->fits &= nir_instr_as_jump(instr)->type == nir_jump_break;
				f->early |= f->wait_count == 0;
			}
			if (instr->type == nir_instr_type_call)
				f->fits = false;
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			if (is_wait(i)) {
				f->fits &= !inside && f->wait_count < 2;
				if (f->fits)
					f->waits[f->wait_count++] = i;
			} else if (i->intrinsic == nir_intrinsic_load_shared || i->intrinsic == nir_intrinsic_store_shared) {
				f->fits &= f->count < MOST_ACCESSES;
				if (f->fits)
					f->all[f->count++] = (struct access){ i, i->intrinsic == nir_intrinsic_store_shared, !inside, f->wait_count };
			} else if ((nir_intrinsic_infos[i->intrinsic].flags & NIR_INTRINSIC_CAN_ELIMINATE) == 0) {
				f->fits = false; /* it writes, counts, or something else that somebody could wait for */
			}
		}
	}
}

/* A wait of its own as `like` */
static void
wait_once(nir_builder *b, const nir_intrinsic_instr *like)
{
	nir_barrier(b, .execution_scope = nir_intrinsic_execution_scope(like), .memory_scope = nir_intrinsic_memory_scope(like),
		    .memory_semantics = nir_intrinsic_memory_semantics(like), .memory_modes = nir_intrinsic_memory_modes(like));
}

static bool
turn(nir_function_impl *impl, nir_loop *loop)
{
	nir_shader *s = impl->function->shader;
	const unsigned threads = s->info.workgroup_size[0] * s->info.workgroup_size[1] * s->info.workgroup_size[2];
	struct found f = { .s = s, .loop = loop, .fits = true };
	look_at(&f, &loop->body, false);
	if (!f.fits || f.wait_count != 2 || f.count == 0 || threads == 0 || threads > THREADS || nir_loop_has_continue_construct(loop))
		return false;
	/* the wait that stays is the one between the writes and the reads: every write before it, every read behind it */
	unsigned stays = 2;
	for (unsigned w = 0; w < 2 && stays == 2; w++) {
		bool parts = true;
		for (unsigned k = 0; k < f.count; k++)
			parts &= f.all[k].writes ? f.all[k].order == w : f.all[k].order == w + 1;
		stays = parts ? w : 2;
	}
	const bool at_top = loop->cf_node.parent->type == nir_cf_node_function;
	if (stays == 2 || (f.early && !at_top))
		return false;
	void *mem = ralloc_context(NULL);
	struct hash_table *known[THREADS];
	for (unsigned t = 0; t < threads; t++)
		known[t] = _mesa_pointer_hash_table_create(mem);
	const size_t words = BITSET_WORDS(MOST_BYTES);
	BITSET_WORD *written = rzalloc_array(mem, BITSET_WORD, words), *covered = rzalloc_array(mem, BITSET_WORD, words), *read = rzalloc_array(mem, BITSET_WORD, words);
	BITSET_WORD *others = rzalloc_array(mem, BITSET_WORD, words);
	bool right = true, reads = false;
	for (unsigned k = 0; k < f.count && right; k++) {
		right = bytes_of(s, known, threads, f.all[k].at, f.all[k].writes ? written : read) && (!f.all[k].writes || !f.all[k].always || bytes_of(s, known, threads, f.all[k].at, covered));
		reads |= !f.all[k].writes;
	}
	right &= reads;
	for (size_t w = 0; w < words && right; w++)
		right = (read[w] & ~covered[w]) == 0;
	nir_foreach_block(block, impl) {
		nir_cf_node *in = &block->cf_node;
		while (in != NULL && in != &loop->cf_node)
			in = in->parent;
		nir_foreach_instr(instr, block) {
			if (!right || in != NULL || instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			if (i->intrinsic == nir_intrinsic_load_shared || i->intrinsic == nir_intrinsic_store_shared)
				right = bytes_of(s, known, threads, i, others);
			else if (i->intrinsic == nir_intrinsic_shared_atomic || i->intrinsic == nir_intrinsic_shared_atomic_swap)
				right = false;
		}
	}
	unsigned from = MOST_BYTES, to = 0;
	for (size_t w = 0; w < words && right; w++) {
		right = (written[w] & others[w]) == 0;
		if (written[w] != 0) {
			from = MIN2(from, (unsigned)w * BITSET_WORDBITS);
			to = ((unsigned)w + 1) * BITSET_WORDBITS;
		}
	}
	const unsigned second = align(s->info.shared_size, 64), bytes = to - from;
	ralloc_free(mem);
	if (!right || to <= from || second + bytes > MOST_BYTES)
		return false;

	/* apart: 0 in the first round, then the way from the one table to the other, 0 again ... */
	nir_builder b = nir_builder_at(nir_before_cf_node(&loop->cf_node));
	nir_block *before = nir_block_cf_tree_prev(nir_loop_first_block(loop)), *last = nir_loop_last_block(loop);
	nir_def *none = nir_imm_int(&b, 0), *way = nir_imm_int(&b, (int)(second - from));
	if (stays == 1)
		wait_once(&b, f.waits[0]);
	nir_phi_instr *apart = nir_phi_instr_create(s);
	nir_def_init(&apart->instr, &apart->def, 1, 32);
	nir_phi_instr_add_src(apart, before, none);
	b.cursor = nir_after_block_before_jump(last);
	nir_phi_instr_add_src(apart, last, nir_isub(&b, way, &apart->def));
	nir_instr_insert(nir_before_block(nir_loop_first_block(loop)), &apart->instr);
	for (unsigned k = 0; k < f.count; k++) {
		b.cursor = nir_before_instr(&f.all[k].at->instr);
		nir_src_rewrite(place_of(f.all[k].at), nir_iadd(&b, place_of(f.all[k].at)->ssa, &apart->def));
		if (nir_intrinsic_align_mul(f.all[k].at) > 64)
			nir_intrinsic_set_align(f.all[k].at, 64, nir_intrinsic_align_offset(f.all[k].at) % 64);
	}
	if (stays == 0) {
		b.cursor = nir_after_phis(nir_cf_node_as_block(nir_cf_node_next(&loop->cf_node)));
		wait_once(&b, f.waits[1]);
	}
	nir_instr_remove(&f.waits[1 - stays]->instr);
	s->info.shared_size = second + bytes;
	return true;
}

static bool
turn_all(nir_function_impl *impl, struct exec_list *list)
{
	bool any = false;
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_if)
			any |= turn_all(impl, &nir_cf_node_as_if(node)->then_list) | turn_all(impl, &nir_cf_node_as_if(node)->else_list);
		else if (node->type == nir_cf_node_loop)
			any |= turn(impl, nir_cf_node_as_loop(node)) || turn_all(impl, &nir_cf_node_as_loop(node)->body);
	}
	return any;
}

bool
take_turns(nir_shader *s)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	const bool any = turn_all(impl, &impl->body);
	return any ? nir_progress(true, impl, nir_metadata_control_flow) : nir_progress(false, impl, nir_metadata_none);
}
