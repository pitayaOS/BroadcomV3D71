// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* known.c: Core Animation's general function is 30,000 instructions of NIR, and what is left of it for the contents of one draw some
 * hundreds. Copying all of it, only to throw nearly all of it away, would be three quarters of the time of such a pipeline. So
 * here the kept shader is walked from the top, along the ways that the contents leave open; then what is needed is found from the
 * end back, and with it which words of the contents count; both once more with these words alone (once_more()); and only what is left is copied. */
#include <stdlib.h>
#include <string.h>
#include "compiler/nir/nir_builder.h"
#include "compiler/nir/nir_constant_expressions.h"
#include "util/ralloc.h"
#include "known.h"

const struct v3dc_known *
known_piece(const struct v3dc_options *options, bool fragment, uint64_t buffer, uint64_t offset, uint64_t bytes, uint64_t *bit)
{
	*bit = 0;
	for (uint32_t i = 0; i < options->known_count && i < V3DC_KNOWN; i++) {
		const struct v3dc_known *known = &options->known[i];
		if (known->fragment != fragment)
			continue;
		if (known->buffer == buffer && offset >= known->offset && offset + bytes <= (uint64_t)known->offset + known->count)
			return known;
		*bit += (known->count + 3ull) / 4;
	}
	return NULL;
}

uint32_t
known_word(const struct v3dc_known *piece, uint64_t bit, uint64_t offset, struct v3dc_used *used)
{
	const uint64_t byte = offset - piece->offset;
	uint32_t word;
	memcpy(&word, (const uint8_t *)piece->bytes + byte, 4);
	for (uint64_t k = bit + byte / 4; k <= bit + (byte + 3) / 4 && k < 32 * V3DC_USED_WORDS; k++)
		used->words[k / 32] |= 1u << k % 32;
	return word;
}

/* Whether the word at that byte of a piece is among those that count. (Words after the last bit always are) */
static bool
counts(const struct v3dc_used *used, const struct v3dc_known *piece, uint64_t bit, uint64_t offset)
{
	const uint64_t byte = offset - piece->offset;
	for (uint64_t k = bit + byte / 4; k <= bit + (byte + 3) / 4 && k < 32 * V3DC_USED_WORDS; k++) {
		if ((used->words[k / 32] & 1u << k % 32) == 0)
			return false;
	}
	return true;
}

/* What is found out of one of the kept shader's values */
struct found {
	nir_const_value *number;        /* what it is, if that is a number */
	nir_def *same;                  /* a phi of which one way is left: that way's value */
	uint8_t round;                  /* the round of specialise() that would find the number: see decided() */
	bool early : 1;                 /* a phi that is a number before the branch it comes after */
	bool wanted : 1;                /* the first time it was needed or asked: see once_more() */
	nir_component_mask_t sure;      /* the parts of `number` that are known. The others are 0 there, and mean nothing */
	nir_component_mask_t needed;    /* by what is copied */
	nir_component_mask_t asked;     /* by a number that is needed or that decided a branch */
};

struct copying {
	nir_shader *kept;
	const struct v3dc_options *options;
	bool fragment, failed;
	struct v3dc_used *used;
	const struct v3dc_used *counted; /* or NULL: of the contents these words alone are known. See once_more() */
	void *memory;
	struct found *found;            /* by the values' numbers */
	bool *reached;                  /* by the blocks' numbers */
	nir_block **ends;               /* the new block that each reached one ends in */
	struct util_dynarray waiting;   /* values whose own sources are to be looked at */
	struct util_dynarray phis;      /* the kept shader's, that are copied */
	struct hash_table *copies;      /* of values and variables */
	nir_builder b;
};

static nir_def *
behind(struct copying *c, nir_def *def)
{
	while (c->found[def->index].same != NULL)
		def = c->found[def->index].same;
	return def;
}

static nir_const_value *
number_of(struct copying *c, const nir_src *src)
{
	return c->found[behind(c, src->ssa)->index].number;
}

/* The same of a value with one part: a condition, a buffer's number, a place */
static nir_const_value *
one_of(struct copying *c, const nir_src *src)
{
	const struct found *f = &c->found[behind(c, src->ssa)->index];
	return (f->sure & 1) != 0 ? f->number : NULL;
}

/* ---- from the top: which ways are open, and what is a number ---- */

static uint8_t
round_of(struct copying *c, const nir_src *src)
{
	return c->found[behind(c, src->ssa)->index].round;
}

/* The round of specialise() that decides a branch, from 1 on: what is read under one that a round decides is put in by the next. It makes a
 * difference only where a value is nothing on some way (nothing_there()). */
static uint8_t
decided(struct copying *c, const nir_if *branch)
{
	return MAX2(round_of(c, &branch->condition), 1);
}

static void
work_out(struct copying *c, nir_alu_instr *alu)
{
	const nir_op_info *info = &nir_op_infos[alu->op];
	nir_const_value numbers[NIR_ALU_MAX_INPUTS][NIR_MAX_VEC_COMPONENTS], *inputs[NIR_ALU_MAX_INPUTS];
	uint8_t round = 0;
	unsigned bits = nir_alu_type_get_type_size(info->output_type) == 0 ? alu->def.bit_size : 0;
	nir_component_mask_t sure = nir_component_mask(alu->def.num_components);
	for (unsigned i = 0; i < info->num_inputs; i++) {
		const nir_const_value *number = number_of(c, &alu->src[i].src);
		if (number == NULL)
			return;
		/* a part of the result is known if all is that it is made of (as ask_inputs() has it: with a size of its own an input counts as a whole) */
		const nir_component_mask_t known = c->found[behind(c, alu->src[i].src.ssa)->index].sure;
		for (unsigned k = 0; k < nir_ssa_alu_instr_src_components(alu, i); k++) {
			if ((known & 1u << alu->src[i].swizzle[k]) == 0)
				sure &= info->input_sizes[i] != 0 ? 0 : ~(1u << k);
		}
		if (sure == 0)
			return;
		if (bits == 0 && nir_alu_type_get_type_size(info->input_types[i]) == 0)
			bits = alu->src[i].src.ssa->bit_size;
		for (unsigned k = 0; k < nir_ssa_alu_instr_src_components(alu, i); k++)
			numbers[i][k] = number[alu->src[i].swizzle[k]];
		inputs[i] = numbers[i];
		round = MAX2(round, round_of(c, &alu->src[i].src));
	}
	nir_const_value *result = rzalloc_array(c->memory, nir_const_value, NIR_MAX_VEC_COMPONENTS);
	nir_eval_const_opcode(alu->op, result, NULL, alu->def.num_components, bits == 0 ? 32 : bits, inputs,
			      c->kept->info.float_controls_execution_mode);
	c->found[alu->def.index].number = result;
	c->found[alu->def.index].sure = sure;
	c->found[alu->def.index].round = round;
}

/* The place in a buffer that a load reads, if it is among the known ones */
static const struct v3dc_known *
known_load(struct copying *c, nir_intrinsic_instr *load, uint64_t *offset, uint64_t *bit)
{
	if (load->intrinsic != nir_intrinsic_load_ubo || load->def.bit_size != 32)
		return NULL;
	const nir_const_value *buffer = one_of(c, &load->src[0]), *at = one_of(c, &load->src[1]);
	if (buffer == NULL || at == NULL)
		return NULL;
	*offset = nir_const_value_as_uint(at[0], nir_src_bit_size(load->src[1]));
	return known_piece(c->options, c->fragment, nir_const_value_as_uint(buffer[0], nir_src_bit_size(load->src[0])), *offset,
			   4ull * load->def.num_components, bit);
}

static bool
is_nothing(const nir_def *def)
{
	return nir_def_instr(def)->type == nir_instr_type_undef;
}

/* The way that is left gives a phi no value, and another one did. While a branch is undecided nir_opt_remove_phis() takes the value that there
 * is for all ways, and the program is to be the same here: so if the branch before the phi was decided by the first round, before that pass
 * ran, the phi is nothing, and else that value. */
static void
nothing_there(struct copying *c, nir_phi_instr *phi)
{
	nir_cf_node *before = nir_cf_node_prev(&phi->instr.block->cf_node);
	nir_def *value = NULL;
	nir_foreach_phi_src(src, phi) {
		if (c->reached[src->pred->index] || is_nothing(src->src.ssa))
			continue;
		c->failed |= value != NULL;
		value = src->src.ssa;
	}
	if (value == NULL || (before->type == nir_cf_node_if && decided(c, nir_cf_node_as_if(before)) == 1))
		return;
	struct found *f = &c->found[phi->def.index];
	if (before->type != nir_cf_node_if) {
		c->failed = true;               /* rare: the whole is copied */
	} else if (c->reached[nir_def_block(value)->index]) {
		value = behind(c, value);
		c->failed |= is_nothing(value);
		f->same = value;
	} else if (nir_def_instr(value)->type == nir_instr_type_load_const) {
		f->same = NULL;
		f->number = nir_def_as_load_const(value)->value;
		f->sure = nir_component_mask(value->num_components);
		f->round = 1;
		f->early = true;
	} else {
		c->failed = true;
	}
}

static void
look_at(struct copying *c, nir_instr *instr, unsigned under, uint8_t round)
{
	const nir_def *def = nir_instr_def(instr);
	if (c->counted != NULL && def != NULL && instr->type != nir_instr_type_phi && !c->found[def->index].wanted)
		return;                         /* nobody asked for it the first time. (Not to know a number is never wrong; and one phi may stand behind another) */
	switch (instr->type) {
	case nir_instr_type_load_const:
		c->found[nir_instr_as_load_const(instr)->def.index].number = nir_instr_as_load_const(instr)->value;
		c->found[nir_instr_as_load_const(instr)->def.index].sure = nir_component_mask(nir_instr_as_load_const(instr)->def.num_components);
		break;
	case nir_instr_type_alu:
		work_out(c, nir_instr_as_alu(instr));
		break;
	case nir_instr_type_intrinsic: {
		/* (what is read under an undecided branch waits: see specialise()) */
		nir_intrinsic_instr *load = nir_instr_as_intrinsic(instr);
		uint64_t offset, bit;
		const struct v3dc_known *piece = under == 0 ? known_load(c, load, &offset, &bit) : NULL;
		if (piece == NULL)
			break;
		/* (nor is any of it, if one of its words is not to be known: specialise() takes it apart) */
		bool moves = false;
		for (unsigned k = 0; k < load->def.num_components; k++)
			moves |= known_moves(c->options, c->fragment, piece, bit, offset + 4 * k);
		if (moves)
			break;
		nir_const_value *numbers = rzalloc_array(c->memory, nir_const_value, NIR_MAX_VEC_COMPONENTS);
		nir_component_mask_t sure = 0;
		for (unsigned k = 0; k < load->def.num_components; k++) {
			if (c->counted != NULL && !counts(c->counted, piece, bit, offset + 4 * k))
				continue;
			memcpy(&numbers[k].u32, (const uint8_t *)piece->bytes + (offset - piece->offset) + 4 * k, 4);
			sure |= 1u << k;
		}
		if (sure == 0)
			break;
		c->found[load->def.index].number = numbers;
		c->found[load->def.index].sure = sure;
		c->found[load->def.index].round = MAX2(round + 1, MAX2(round_of(c, &load->src[0]), round_of(c, &load->src[1])));
		break;
	}
	case nir_instr_type_phi: {
		nir_phi_instr *phi = nir_instr_as_phi(instr);
		if (instr->block->cf_node.parent->type == nir_cf_node_loop && nir_cf_node_is_first(&instr->block->cf_node))
			break;                  /* the end of the loop is not looked at yet */
		nir_def *one = NULL;
		nir_foreach_phi_src(src, phi) {
			if (!c->reached[src->pred->index])
				continue;
			nir_def *value = behind(c, src->src.ssa);
			if (one != NULL && one != value)
				return;
			one = value;
		}
		c->failed |= one == NULL;
		c->found[phi->def.index].same = one;
		if (one != NULL && is_nothing(one))
			nothing_there(c, phi);
		break;
	}
	case nir_instr_type_call: case nir_instr_type_cmat_call:
		c->failed = true;
		break;
	default:
		break;
	}
}

/* True: the list's end is not reached. `under`: so many undecided branches; `round`: the last one that decided a branch around */
static bool
walk(struct copying *c, struct exec_list *list, unsigned under, uint8_t round)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (c->failed)
			return true;
		switch (node->type) {
		case nir_cf_node_block: {
			nir_block *block = nir_cf_node_as_block(node);
			c->reached[block->index] = true;
			nir_foreach_instr(instr, block)
				look_at(c, instr, under, round);
			if (nir_block_ends_in_jump(block))
				return true;
			break;
		}
		case nir_cf_node_if: {
			nir_if *branch = nir_cf_node_as_if(node);
			const nir_const_value *known = one_of(c, &branch->condition);
			if (known != NULL) {
				if (walk(c, known[0].b ? &branch->then_list : &branch->else_list, under, MAX2(round, decided(c, branch))))
					return true;
			} else {
				const bool first = walk(c, &branch->then_list, under + 1, round), second = walk(c, &branch->else_list, under + 1, round);
				if (first && second)
					return true;
			}
			break;
		}
		case nir_cf_node_loop: {
			nir_loop *loop = nir_cf_node_as_loop(node);
			c->failed |= nir_loop_has_continue_construct(loop);
			walk(c, &loop->body, under, round);
			bool left = false;
			nir_foreach_pred(before, nir_cf_node_as_block(nir_cf_node_next(node)))
				left |= c->reached[before->index];
			if (!left)
				return true;
			break;
		}
		default:
			c->failed = true;
			return true;
		}
	}
	return false;
}

/* ---- from the end: what is needed ---- */

static void
ask(struct copying *c, nir_def *def, nir_component_mask_t parts, bool needed)
{
	for (;;) {
		struct found *f = &c->found[def->index];
		nir_component_mask_t *mask = needed ? &f->needed : &f->asked;
		if ((parts & ~*mask) == 0)
			return;
		*mask |= parts;
		if (f->same == NULL)
			break;
		def = f->same;                  /* (the phi has the mark too: whoever takes it is to find the other) */
	}
	util_dynarray_append(&c->waiting, def);
}

static bool
ask_all(nir_src *src, void *data)
{
	ask(data, src->ssa, nir_component_mask(src->ssa->num_components), true);
	return true;
}

/* What an instruction is worked out from, as far as these parts of its value ask for it */
static void
ask_inputs(struct copying *c, nir_alu_instr *alu, nir_component_mask_t parts, bool needed)
{
	const nir_op_info *info = &nir_op_infos[alu->op];
	for (unsigned i = 0; i < info->num_inputs; i++) {
		nir_component_mask_t taken = 0;
		for (unsigned k = 0; k < nir_ssa_alu_instr_src_components(alu, i); k++) {
			if (info->input_sizes[i] != 0 || (parts & 1u << k) != 0)
				taken |= 1u << alu->src[i].swizzle[k];
		}
		ask(c, alu->src[i].src.ssa, taken, needed);
	}
}

static void
follow(struct copying *c, nir_def *def)
{
	const struct found f = c->found[def->index];
	nir_instr *instr = nir_def_instr(def);
	if (f.number != NULL) {
		/* (half a number is none: with all words known there is no such, and else a word that is needed has been forgotten) */
		c->failed |= ((f.needed | f.asked) & ~f.sure) != 0;
		/* a number, which itself is all that is copied; but it depends on what it was worked out from */
		if (instr->type == nir_instr_type_alu) {
			ask_inputs(c, nir_instr_as_alu(instr), f.needed | f.asked, false);
		} else if (instr->type == nir_instr_type_intrinsic) {
			nir_intrinsic_instr *load = nir_instr_as_intrinsic(instr);
			uint64_t offset = 0, bit = 0;
			const struct v3dc_known *piece = known_load(c, load, &offset, &bit);
			for (unsigned k = 0; piece != NULL && k < load->def.num_components; k++) {
				if (((f.needed | f.asked) & 1u << k) != 0)
					known_word(piece, bit, offset + 4 * k, c->used);
			}
			ask(c, load->src[0].ssa, 1, false);
			ask(c, load->src[1].ssa, 1, false);
		}
	} else if (instr->type == nir_instr_type_alu) {
		ask_inputs(c, nir_instr_as_alu(instr), f.needed, true);
	} else if (instr->type == nir_instr_type_phi) {
		nir_foreach_phi_src(src, nir_instr_as_phi(instr)) {
			if (c->reached[src->pred->index])
				ask(c, src->src.ssa, f.needed, true);
		}
	} else {
		nir_foreach_src(instr, ask_all, c);
	}
}

/* Whether an instruction is copied whoever takes its value, as nir_opt_dce() has it */
static bool
does_something(const nir_instr *instr)
{
	return instr->type == nir_instr_type_jump
		|| (instr->type == nir_instr_type_intrinsic
		    && !(nir_intrinsic_infos[nir_instr_as_intrinsic(instr)->intrinsic].flags & NIR_INTRINSIC_CAN_ELIMINATE));
}

static void
begin_with(struct copying *c, struct exec_list *list)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (node->type == nir_cf_node_block) {
			nir_block *block = nir_cf_node_as_block(node);
			if (!c->reached[block->index])
				return;
			nir_foreach_instr(instr, block) {
				if (does_something(instr))
					nir_foreach_src(instr, ask_all, c);
			}
		} else if (node->type == nir_cf_node_if) {
			nir_if *branch = nir_cf_node_as_if(node);
			const nir_const_value *known = one_of(c, &branch->condition);
			ask(c, branch->condition.ssa, 1, known == NULL);
			if (known == NULL || known[0].b)
				begin_with(c, &branch->then_list);
			if (known == NULL || !known[0].b)
				begin_with(c, &branch->else_list);
		} else {
			begin_with(c, &nir_cf_node_as_loop(node)->body);
		}
	}
}

/* ---- the copy ---- */

static nir_def *
copy_of(struct copying *c, nir_def *def)
{
	struct hash_entry *entry = _mesa_hash_table_search(c->copies, behind(c, def));
	c->failed |= entry == NULL;
	return entry != NULL ? entry->data : NULL;
}

static void
copy_instruction(struct copying *c, nir_instr *instr)
{
	nir_def *def = nir_instr_def(instr);
	if (!does_something(instr) && (def == NULL || c->found[def->index].needed == 0))
		return;
	const struct found f = def != NULL ? c->found[def->index] : (struct found){ 0 };
	if (f.early && _mesa_hash_table_search(c->copies, def) != NULL)
		return;
	if (f.same != NULL) {
		_mesa_hash_table_insert(c->copies, def, copy_of(c, def));
	} else if (f.number != NULL) {
		/* (a part that nobody takes is nought whatever the buffer has, so that nothing depends on it) */
		nir_const_value numbers[NIR_MAX_VEC_COMPONENTS] = { 0 };
		for (unsigned k = 0; k < def->num_components; k++) {
			if (instr->type == nir_instr_type_load_const || (f.needed & 1u << k) != 0)
				numbers[k] = f.number[k];
		}
		_mesa_hash_table_insert(c->copies, def, nir_build_imm(&c->b, def->num_components, def->bit_size, numbers));
	} else if (instr->type == nir_instr_type_phi) {
		nir_phi_instr *phi = nir_phi_instr_create(c->b.shader);
		nir_def_init(&phi->instr, &phi->def, def->num_components, def->bit_size);
		nir_builder_instr_insert(&c->b, &phi->instr);
		_mesa_hash_table_insert(c->copies, def, &phi->def);
		util_dynarray_append(&c->phis, nir_instr_as_phi(instr));
	} else {
		nir_instr *made = nir_instr_clone_deep(c->b.shader, instr, c->copies);
		if (instr->type == nir_instr_type_deref && nir_instr_as_deref(instr)->deref_type == nir_deref_type_var) {
			struct hash_entry *variable = _mesa_hash_table_search(c->copies, nir_instr_as_deref(instr)->var);
			c->failed |= variable == NULL;
			if (variable != NULL)
				nir_instr_as_deref(made)->var = variable->data;
		}
		nir_builder_instr_insert(&c->b, made);
		if (def != NULL)
			_mesa_hash_table_insert(c->copies, def, nir_instr_def(made));
	}
}

static void
copy_list(struct copying *c, struct exec_list *list)
{
	foreach_list_typed(nir_cf_node, node, node, list) {
		if (c->failed)
			return;
		if (node->type == nir_cf_node_block) {
			nir_block *block = nir_cf_node_as_block(node);
			if (!c->reached[block->index])
				return;
			nir_foreach_instr(instr, block)
				copy_instruction(c, instr);
			c->ends[block->index] = nir_cursor_current_block(c->b.cursor);
			/* (what comes next goes behind it: before an empty block, a new one would take its place) */
			if (!nir_block_ends_in_jump(block))
				c->b.cursor = nir_after_block(c->ends[block->index]);
		} else if (node->type == nir_cf_node_if) {
			nir_if *branch = nir_cf_node_as_if(node);
			const nir_const_value *known = one_of(c, &branch->condition);
			if (known != NULL) {
				nir_foreach_phi(phi, nir_cf_node_as_block(nir_cf_node_next(node))) {
					if (c->found[phi->def.index].early)
						copy_instruction(c, &phi->instr);
				}
				copy_list(c, known[0].b ? &branch->then_list : &branch->else_list);
				continue;
			}
			nir_def *condition = copy_of(c, branch->condition.ssa);
			if (condition == NULL)
				return;
			nir_if *made = nir_push_if(&c->b, condition);
			made->control = branch->control;
			copy_list(c, &branch->then_list);
			nir_push_else(&c->b, made);
			copy_list(c, &branch->else_list);
			nir_pop_if(&c->b, made);
		} else {
			const nir_loop *loop = nir_cf_node_as_loop(node);
			nir_loop *made = nir_push_loop(&c->b);
			made->control = loop->control;
			made->partially_unrolled = loop->partially_unrolled;
			made->do_while = loop->do_while;
			copy_list(c, &nir_cf_node_as_loop(node)->body);
			nir_pop_loop(&c->b, made);
		}
	}
}

/* A shader with the kept one's variables and what is said of it, and nothing in it */
static void
begin_copy(struct copying *c)
{
	nir_shader *kept = c->kept, *s = nir_shader_create(NULL, kept->info.stage, kept->options);
	nir_function_impl *from = nir_shader_get_entrypoint(kept), *to = nir_function_impl_create(nir_function_clone(s, from->function));
	c->b = nir_builder_at(nir_before_impl(to));
	s->info = kept->info;
	s->info.name = ralloc_strdup(s, kept->info.name);
	s->info.label = kept->info.label != NULL ? ralloc_strdup(s, kept->info.label) : NULL;
	s->info.spec = ralloc_strdup(s, kept->info.spec);
	s->num_inputs = kept->num_inputs;
	s->num_uniforms = kept->num_uniforms;
	s->num_outputs = kept->num_outputs;
	s->scratch_size = kept->scratch_size;
	c->copies = _mesa_pointer_hash_table_create(c->memory);
	nir_foreach_variable_in_shader(variable, kept) {
		nir_variable *copy = nir_variable_clone(variable, s);
		exec_list_push_tail(&s->variables, &copy->node);
		_mesa_hash_table_insert(c->copies, variable, copy);
	}
	nir_foreach_function_temp_variable(variable, from) {
		nir_variable *copy = nir_variable_clone(variable, s);
		exec_list_push_tail(&to->locals, &copy->node);
		_mesa_hash_table_insert(c->copies, variable, copy);
	}
}

void
known_prepare(nir_shader *kept)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(kept);
	nir_index_ssa_defs(impl);
	nir_metadata_require(impl, nir_metadata_block_index);
}

/* What is open, what is a number, and what is needed of that */
static void
find_out(struct copying *c, nir_function_impl *impl)
{
	walk(c, &impl->body, 0, 0);
	if (c->failed)
		return;
	begin_with(c, &impl->body);
	while (util_dynarray_num_elements(&c->waiting, nir_def *) != 0)
		follow(c, util_dynarray_pop(&c->waiting, nir_def *));
}

/* The same a second time, and now nothing of the contents is known but the words that were found to count. What is copied is made of this. Whoever keeps the program for all contents with the
 * same words there relies on its being made of no others, and so it cannot be otherwise: a word that the marks have forgotten is not known here, and what hangs on it the program reads out
 * of the buffer and decides itself, as with any number that nobody knows beforehand. (It costs little: only what was asked for the first time is worked out again.) */
static void
once_more(struct copying *c, nir_function_impl *impl, const struct v3dc_used *counted)
{
	for (unsigned k = 0; k < impl->ssa_alloc + 1; k++)
		c->found[k] = (struct found){ .wanted = (c->found[k].needed | c->found[k].asked) != 0 };
	memset(c->reached, 0, (impl->num_blocks + 1) * sizeof(*c->reached));
	c->counted = counted;
	find_out(c, impl);
}

nir_shader *
known_copy(nir_shader *kept, const struct v3dc_options *options, bool fragment, struct v3dc_used *used)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(kept);
	if (exec_list_length(&kept->functions) != 1 || !impl->structured || impl->preamble != NULL || kept->constant_data_size != 0
	    || kept->xfb_info != NULL || kept->printf_info_count != 0)
		return NULL;
	struct v3dc_used taken = { 0 };
	struct copying c = { .kept = kept, .options = options, .fragment = fragment, .used = &taken, .memory = ralloc_context(NULL) };
	c.found = calloc(impl->ssa_alloc + 1, sizeof(*c.found));
	c.reached = rzalloc_array(c.memory, bool, impl->num_blocks + 1);
	c.ends = rzalloc_array(c.memory, nir_block *, impl->num_blocks + 1);
	util_dynarray_init(&c.waiting, c.memory);
	util_dynarray_init(&c.phis, c.memory);
	if (c.found == NULL) {
		ralloc_free(c.memory);
		return NULL;
	}
	find_out(&c, impl);
	const struct v3dc_used counted = taken;
	if (!c.failed)
		once_more(&c, impl, &counted);
	if (!c.failed) {
		begin_copy(&c);
		copy_list(&c, &impl->body);
		util_dynarray_foreach(&c.phis, nir_phi_instr *, phi) {
			struct hash_entry *made = _mesa_hash_table_search(c.copies, &(*phi)->def);
			nir_foreach_phi_src(src, *phi) {
				nir_def *value = c.reached[src->pred->index] && !c.failed ? copy_of(&c, src->src.ssa) : NULL;
				if (value == NULL)
					continue;
				nir_phi_instr *to = nir_def_as_phi((nir_def *)made->data);
				nir_instr_init_src(&to->instr, &nir_phi_instr_add_src(to, c.ends[src->pred->index], value)->src, value);
			}
		}
	}
	nir_shader *copy = c.b.shader;
	if (copy != NULL && !c.failed)
		nir_validate_shader(copy, "known_copy()");      /* (with Mesa's assertions only) */
	if (c.failed && copy != NULL) {
		ralloc_free(copy);
		copy = NULL;
	}
	for (unsigned i = 0; copy != NULL && i < V3DC_USED_WORDS; i++)
		used->words[i] |= taken.words[i];
	free(c.found);
	ralloc_free(c.memory);
	return copy;
}
