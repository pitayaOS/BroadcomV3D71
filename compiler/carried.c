// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* carried.c: 1/512 of a pixel added by the vertices.
 *
 * V3D's texture unit cuts a place between two pixels to 1/256 of a pixel, where an Apple GPU takes the nearest one (mixing.c, which has it for floats that may be infinite, by a sum in the program for
 * each pixel). With 8 or 10 bits a channel it is no more than 1 or 2 of 255, but it is seen by whoever compares: a window full of text that is drawn as large as it is had 8 % of its pixels another
 * value than the program had drawn. Most such places are two numbers from the vertices as they come. What is added to such a number at each corner is added at each pixel, with a perspective, too: so
 * the vertex function does it, four times for a rectangle.
 *
 * It must be all that the number is used for. A second texture of another size would want another sum, a function that also makes a colour of it would give another colour, and one that works with it before
 * the lookup (a clamp, a factor) has to add behind that by itself. How much it is says whoever draws, by the texture and the sampler that are bound (V3DC_HANDED_STEP): nothing for the nearest pixel, whose
 * borders are exact on both GPUs. */
#include "compiler/nir/nir_builder.h"
#include "carried.h"
#include "pipeline.h"

enum { SLOTS = 32 };
struct cell {
	enum { UNSEEN, ONE, OTHER } state;
	struct carried is;
};

static bool
is_filtered(const nir_tex_instr *tex)
{
	return (tex->op == nir_texop_tex || tex->op == nir_texop_txb || tex->op == nir_texop_txl || tex->op == nir_texop_txd) && !tex->is_shadow
		&& nir_alu_type_get_base_type(tex->dest_type) == nir_type_float && tex->sampler_index < AIR_NEAREST;
}

/* Whether the unit's mix for this lookup may be asked for by a sampler that is bound, or is by the function's own */
static bool
may_be_carried(const nir_tex_instr *tex, const struct air_function *function)
{
	if (!is_filtered(tex) || tex->sampler_dim != GLSL_SAMPLER_DIM_2D || tex->texture_index >= AIR_TEXTURES || nir_tex_instr_src_index(tex, nir_tex_src_texture_handle) >= 0)
		return false;
	if (tex->sampler_index < AIR_SAMPLERS)
		return true;
	const unsigned own = tex->sampler_index - AIR_SAMPLERS;
	const uint64_t bits = own < function->own_sampler_count ? function->own_samplers[own] : 0;
	return (bits >> 9 & 3) == 1 && (bits >> 11 & 3) == 1 && v3dc_own_way(bits) == V3DC_WAY_MIX;
}

/* Every use of one component of a value: false if one is something else than what the cell says, or than the first says */
static bool
goes_only_there(nir_def *def, unsigned c, struct cell *cell, const struct air_function *function, unsigned depth)
{
	if (depth > 8)
		return false;
	nir_foreach_use_including_if(use, def) {
		if (nir_src_is_if(use))
			return false;
		nir_instr *user = nir_src_use_instr(use);
		if (user->type == nir_instr_type_alu) {
			nir_alu_instr *alu = nir_instr_as_alu(user);
			for (unsigned k = 0; k < nir_op_infos[alu->op].num_inputs; k++) {
				if (&alu->src[k].src != use)
					continue;
				const bool vector = nir_op_is_vec(alu->op);
				if (!vector && alu->op != nir_op_mov) {
					bool taken = false;
					for (unsigned i = 0; i < nir_ssa_alu_instr_src_components(alu, k); i++)
						taken |= alu->src[k].swizzle[i] == c;
					if (taken)
						return false;
					continue;
				}
				for (unsigned i = 0; i < (vector ? 1 : alu->def.num_components); i++)
					if (alu->src[k].swizzle[i] == c && !goes_only_there(&alu->def, vector ? k : i, cell, function, depth + 1))
						return false;
			}
			continue;
		}
		if (user->type != nir_instr_type_tex)
			return false;
		nir_tex_instr *tex = nir_instr_as_tex(user);
		for (unsigned s = 0; s < tex->num_srcs; s++) {
			if (&tex->src[s].src != use)
				continue;
			if (tex->src[s].src_type != nir_tex_src_coord || !may_be_carried(tex, function) || c >= 2)
				return false;   /* (a slice's number as well) */
			const struct carried is = { .slot = cell->is.slot, .component = cell->is.component, .texture = (uint8_t)tex->texture_index, .sampler = (uint8_t)tex->sampler_index, .axis = (uint8_t)c };
			if (cell->state == ONE && memcmp(&cell->is, &is, sizeof(is)) != 0)
				return false;
			cell->is = is;
			cell->state = ONE;
		}
	}
	return true;
}

/* The slot's place in the table, and the component, of an input that is loaded; -1: it is something else */
static int
input_of(const nir_def *def, unsigned c, unsigned *component)
{
	const nir_instr *made = nir_def_instr((nir_def *)def);
	if (made->type != nir_instr_type_intrinsic)
		return -1;
	const nir_intrinsic_instr *i = nir_instr_as_intrinsic((nir_instr *)made);
	if (i->intrinsic != nir_intrinsic_load_input && i->intrinsic != nir_intrinsic_load_interpolated_input)
		return -1;
	const nir_src offset = i->src[i->intrinsic == nir_intrinsic_load_interpolated_input];
	const int slot = (int)nir_intrinsic_io_semantics(i).location - VARYING_SLOT_VAR0;
	*component = nir_intrinsic_component(i) + c;
	return slot < 0 || slot >= SLOTS || *component >= 4 || def->bit_size != 32 || !nir_src_is_const(offset) || nir_src_as_uint(offset) != 0 ? -1 : slot;
}

void
carried_of(nir_shader *fragment, const struct air_function *function, struct carried_all *out)
{
	memset(out, 0, sizeof(*out));
	nir_function_impl *impl = nir_shader_get_entrypoint(fragment);
	struct cell (*const cells)[4] = calloc(SLOTS, sizeof(*cells));
	if (cells == NULL)
		return;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			nir_def *def = instr->type == nir_instr_type_intrinsic ? nir_instr_def(instr) : NULL;
			for (unsigned c = 0; def != NULL && c < def->num_components; c++) {
				unsigned component = 0;
				const int slot = input_of(def, c, &component);
				if (slot < 0)
					continue;
				struct cell *cell = &cells[slot][component];
				if (cell->state == UNSEEN)
					cell->is = (struct carried){ .slot = (uint8_t)(VARYING_SLOT_VAR0 + slot), .component = (uint8_t)component };
				if (cell->state == OTHER || !goes_only_there(def, c, cell, function, 0))
					cell->state = OTHER;
			}
		}
	}
	/* an input that is reached by a place that is no number, or as a whole: nobody knows which */
	bool unknown = false;
	uint32_t looked = 0, not = 0;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type == nir_instr_type_intrinsic) {
				const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				unsigned component;
				if (i->intrinsic == nir_intrinsic_load_input || i->intrinsic == nir_intrinsic_load_interpolated_input)
					unknown |= nir_intrinsic_io_semantics(i).location >= VARYING_SLOT_VAR0 && input_of(&i->def, 0, &component) < 0;
				unknown |= i->intrinsic == nir_intrinsic_load_deref || i->intrinsic == nir_intrinsic_load_input_vertex;
			}
			if (instr->type != nir_instr_type_tex || !is_filtered(nir_instr_as_tex(instr)))
				continue;
			const nir_tex_instr *tex = nir_instr_as_tex(instr);
			const int at = nir_tex_instr_src_index(tex, nir_tex_src_coord);
			bool both = at >= 0 && may_be_carried(tex, function);
			for (unsigned axis = 0; axis < 2 && both; axis++) {
				const nir_scalar s = nir_scalar_chase_movs(nir_get_scalar(tex->src[at].src.ssa, axis));
				unsigned component = 0;
				const int slot = input_of(s.def, s.comp, &component);
				both = slot >= 0 && cells[slot][component].state == ONE;
			}
			if (tex->texture_index < 32) {
				looked |= 1u << tex->texture_index;
				not |= both ? 0 : 1u << tex->texture_index;
			}
		}
	}
	for (unsigned slot = 0; slot < SLOTS && !unknown; slot++)
		for (unsigned c = 0; c < 4; c++) {
			if (cells[slot][c].state != ONE)
				continue;
			if (out->count == MOST_CARRIED) {       /* (more than any function has: none, rather than some) */
				memset(out, 0, sizeof(*out));
				free(cells);
				return;
			}
			out->all[out->count++] = cells[slot][c].is;
		}
	out->textures = out->count != 0 ? looked & ~not : 0;
	free(cells);
}

/* ---- the vertex function's half ---- */

struct carrying {
	const struct carried_all *all;
	bool counts;                    /* it only looks */
	bool failed;
	uint32_t found;                 /* of `all`, a bit each */
};

static bool
is_among(const struct carried_all *all, unsigned slot)
{
	for (unsigned k = 0; k < all->count; k++)
		if (all->all[k].slot == slot)
			return true;
	return false;
}

static bool
carry_store(nir_builder *b, nir_intrinsic_instr *store, void *data)
{
	struct carrying *y = data;
	unsigned slot, first, value;
	switch (store->intrinsic) {
	case nir_intrinsic_store_output: {
		slot = nir_intrinsic_io_semantics(store).location;
		first = nir_intrinsic_component(store);
		value = 0;
		const nir_src *offset = nir_get_io_offset_src(store);
		if (is_among(y->all, slot) && (!nir_src_is_const(*offset) || nir_src_as_uint(*offset) != 0)) {
			y->failed = true;
			return false;
		}
		break;
	}
	case nir_intrinsic_store_deref: case nir_intrinsic_load_deref: case nir_intrinsic_copy_deref: {
		const nir_deref_instr *to = nir_src_as_deref(store->src[0]);
		const nir_variable *variable = nir_deref_instr_get_variable(to);
		if (variable == NULL || variable->data.mode != nir_var_shader_out)
			return false;
		slot = variable->data.location;
		first = variable->data.location_frac;
		value = 1;
		if (is_among(y->all, slot) && (store->intrinsic != nir_intrinsic_store_deref || to->deref_type != nir_deref_type_var)) {
			y->failed = true;       /* a part of an array, or one that is read again */
			return false;
		}
		break;
	}
	default:
		return false;
	}
	if (store->intrinsic == nir_intrinsic_load_deref || store->intrinsic == nir_intrinsic_copy_deref || !is_among(y->all, slot))
		return false;
	nir_def *all = store->src[value].ssa, *parts[NIR_MAX_VEC_COMPONENTS];
	if (all->bit_size != 32) {
		y->failed = true;
		return false;
	}
	b->cursor = nir_before_instr(&store->instr);
	bool changed = false;
	for (unsigned c = 0; c < all->num_components; c++) {
		parts[c] = y->counts ? NULL : nir_channel(b, all, c);
		for (unsigned k = 0; k < y->all->count; k++) {
			const struct carried *is = &y->all->all[k];
			if (is->slot != slot || is->component != first + c || !(nir_intrinsic_write_mask(store) >> c & 1))
				continue;
			y->found |= 1u << k;
			if (y->counts)
				continue;
			const int word = AIR_HANDED_WORD + ((int)is->sampler * 32 + is->texture) * 4 + is->axis;
			parts[c] = nir_fadd(b, parts[c], nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * word, .range = 4, .dest_type = nir_type_float32));
			changed = true;
		}
	}
	if (changed)
		nir_src_rewrite(&store->src[value], nir_vec(b, parts, all->num_components));
	return changed;
}

bool
carry(nir_shader *vertex, const struct carried_all *all)
{
	STATIC_ASSERT(MOST_CARRIED <= 32 && AIR_HANDED_WORD + (AIR_NEAREST * 32) * 4 <= AIR_HANDED_END);
	if (all->count == 0)
		return false;
	struct carrying y = { .all = all, .counts = true };
	nir_shader_intrinsics_pass(vertex, carry_store, nir_metadata_all, &y);
	if (y.failed || y.found != (all->count == 32 ? UINT32_MAX : (1u << all->count) - 1))
		return false;
	y.counts = false;
	NIR_PASS(_, vertex, nir_shader_intrinsics_pass, carry_store, nir_metadata_control_flow, &y);
	return true;
}
