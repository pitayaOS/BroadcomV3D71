// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* still.c: which pixels a fragment function gives up, and on what that hangs (v3dc_pipeline.fragment_still).
 *
 * The light on a pane of glass is drawn as a rectangle over all of it, and gives up every pixel but a line of two along the edge. The edge is a picture of a shape, and whether a pixel is on it hangs on that
 * picture's pixels and on numbers in buffers alone: as long as these are what they were, the same pixels are given up, whatever lies behind. Who draws need not draw them then.
 *
 * So every condition by which pixels are given up is walked back here. It may come from constants, from words at known places of buffers, from pixels of pictures looked up at two numbers from the vertices as
 * they come (the same two for all of these), from their slopes, and from all that is calculated of those. Anything else moves: where the pixel is, what the tile holds, another number from the vertices, a loop, and a number that the program
 * leaves open (moving.c).
 * And whether the question comes at all must not hang on something that moves either. */
#include "compiler/nir/nir_builder.h"
#include "mixing.h"
#include "still.h"

enum { MOST_DEEP = 400, UNSEEN = 0, STILL, MOVES };

struct walk {
	int (*input)(const void *data, unsigned location, unsigned component);
	const void *data;
	struct v3dc_still *out;
	uint8_t *known;         /* by the values' indices */
	uint32_t values;
	bool placed;
};

static bool is_still(struct walk *w, nir_def *def, unsigned depth);

static bool
is_still_src(nir_src *src, void *data)
{
	struct { struct walk *w; unsigned depth; } *of = data;
	return is_still(of->w, src->ssa, of->depth + 1);
}

/* Which of the numbers that the vertices hand on this is, as it comes, or with the 1/512 of a pixel that puts it to the nearest 1/256; -1: none */
static int
handed(struct walk *w, nir_scalar s)
{
	s = nir_scalar_chase_movs(s);
	if (nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == nir_op_fadd) {
		const nir_scalar a = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 0)), b = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, 1));
		if (!is_step(a) && !is_step(b))
			return -1;
		s = is_step(a) ? b : a;
	}
	if (!nir_scalar_is_intrinsic(s) || s.def->bit_size != 32)
		return -1;
	const nir_intrinsic_instr *i = nir_def_as_intrinsic(s.def);
	if (i->intrinsic == nir_intrinsic_load_interpolated_input) {
		/* (in the pixel's middle: at a sample or within the triangle it is another number for the same pixel) */
		const nir_instr *where = nir_def_instr(i->src[0].ssa);
		if (where->type != nir_instr_type_intrinsic || nir_instr_as_intrinsic((nir_instr *)where)->intrinsic != nir_intrinsic_load_barycentric_pixel)
			return -1;
	} else if (i->intrinsic != nir_intrinsic_load_input) {
		return -1;
	}
	const nir_src offset = i->src[i->intrinsic == nir_intrinsic_load_interpolated_input];
	if (!nir_src_is_const(offset) || nir_src_as_uint(offset) != 0 || nir_intrinsic_io_semantics(i).location == VARYING_SLOT_POS)
		return -1;
	return w->input(w->data, nir_intrinsic_io_semantics(i).location, nir_intrinsic_component(i) + s.comp);
}

static bool
is_still_lookup(struct walk *w, nir_tex_instr *tex, unsigned depth)
{
	if ((tex->op != nir_texop_tex && tex->op != nir_texop_txb && tex->op != nir_texop_txl) || tex->sampler_dim != GLSL_SAMPLER_DIM_2D || tex->is_array || tex->is_shadow || tex->texture_index >= 32)
		return false;
	int place[2] = { -1, -1 };
	for (unsigned k = 0; k < tex->num_srcs; k++) {
		nir_def *from = tex->src[k].src.ssa;
		switch (tex->src[k].src_type) {
		case nir_tex_src_coord:
			for (unsigned c = 0; c < 2; c++)
				place[c] = handed(w, nir_get_scalar(from, c));
			break;
		case nir_tex_src_bias: case nir_tex_src_lod: case nir_tex_src_min_lod: case nir_tex_src_offset:
			if (!is_still(w, from, depth + 1))
				return false;
			break;
		default:
			return false;
		}
	}
	if (place[0] < 0 || place[1] < 0 || place[0] >= UINT8_MAX || place[1] >= UINT8_MAX || (w->placed && (place[0] != w->out->place[0] || place[1] != w->out->place[1])))
		return false;
	w->placed = true;
	w->out->place[0] = (uint8_t)place[0];
	w->out->place[1] = (uint8_t)place[1];
	w->out->textures |= 1u << tex->texture_index;
	return true;
}

/* The question by which the ways before a value parted that comes from one of them */
static bool
is_still_way(struct walk *w, nir_phi_instr *phi, unsigned depth)
{
	const nir_cf_node *before = nir_cf_node_prev(&phi->instr.block->cf_node);
	return before != NULL && before->type == nir_cf_node_if && is_still(w, nir_cf_node_as_if((nir_cf_node *)before)->condition.ssa, depth + 1);
}

static bool
is_still(struct walk *w, nir_def *def, unsigned depth)
{
	if (depth > MOST_DEEP || def->index >= w->values)
		return false;
	uint8_t *known = &w->known[def->index];
	if (*known != UNSEEN)
		return *known == STILL;
	*known = MOVES;         /* (as long as it is walked: a loop comes back here) */
	struct { struct walk *w; unsigned depth; } of = { w, depth };
	nir_instr *instr = nir_def_instr(def);
	bool still = false;
	switch (instr->type) {
	case nir_instr_type_load_const:
		still = true;
		break;
	case nir_instr_type_alu:
		still = nir_foreach_src(instr, is_still_src, &of);
		break;
	case nir_instr_type_tex:
		still = is_still_lookup(w, nir_instr_as_tex(instr), depth);
		break;
	case nir_instr_type_phi:
		still = is_still_way(w, nir_instr_as_phi(instr), depth) && nir_foreach_src(instr, is_still_src, &of);
		break;
	case nir_instr_type_intrinsic: {
		nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
		switch (i->intrinsic) {
		case nir_intrinsic_load_ubo:
			still = nir_src_is_const(i->src[0]) && nir_src_is_const(i->src[1]);
			break;
		case nir_intrinsic_ddx: case nir_intrinsic_ddy: case nir_intrinsic_ddx_fine: case nir_intrinsic_ddy_fine: case nir_intrinsic_ddx_coarse: case nir_intrinsic_ddy_coarse:
			still = is_still(w, i->src[0].ssa, depth + 1);
			break;
		default:
			break;
		}
		break;
	}
	default:
		break;
	}
	*known = still ? STILL : MOVES;
	return still;
}

/* Whether it is only up to what stays that an instruction is come to */
static bool
is_come_to(struct walk *w, const nir_block *block)
{
	for (nir_cf_node *node = block->cf_node.parent; node != NULL && node->type != nir_cf_node_function; node = node->parent) {
		if (node->type != nir_cf_node_if || !is_still(w, nir_cf_node_as_if(node)->condition.ssa, 0))
			return false;
	}
	return true;
}

void
still_of(nir_shader *s, int (*input)(const void *data, unsigned location, unsigned component), const void *data, struct v3dc_still *out)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_index_ssa_defs(impl);
	struct walk w = { .input = input, .data = data, .out = out, .known = calloc(impl->ssa_alloc + 1, 1), .values = impl->ssa_alloc };
	bool gives_up = false, still = w.known != NULL;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (instr->type != nir_instr_type_intrinsic || !still)
				continue;
			nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
			switch (i->intrinsic) {
			case nir_intrinsic_terminate_if: case nir_intrinsic_demote_if:
				still &= is_still(&w, i->src[0].ssa, 0);
				FALLTHROUGH;
			case nir_intrinsic_terminate: case nir_intrinsic_demote:
				still &= is_come_to(&w, block);
				gives_up = true;
				break;
			/* another way to leave pixels or samples out: not asked here */
			case nir_intrinsic_store_output: {
				const unsigned to = nir_intrinsic_io_semantics(i).location;
				still &= to != FRAG_RESULT_SAMPLE_MASK && to != FRAG_RESULT_DEPTH && to != FRAG_RESULT_STENCIL;
				break;
			}
			default:
				break;
			}
		}
	}
	free(w.known);
	if (gives_up && still && out->textures != 0)
		out->told = true;
	else
		*out = (struct v3dc_still){ 0 };
}
