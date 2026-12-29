// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* old.c: the alpha test and round points of OpenGL ES 1.1 (and OpenGL 2), which Apple's renderer for it asks of a pipeline: the function itself says nothing of them.
 *
 * The order is that of the OpenGL ES 1.1 specification: a point's coverage goes into the alpha where the point is made ("3.3 Points", "3.8 Antialiasing Application"), and the
 * alpha test comes with what is done for each fragment (4.1.4), before the stencil, the depth and blending. */
#include "compiler/nir/nir_builder.h"
#include "air.h"
#include "old.h"

/* How much of the pixel is within the point's circle: nothing where it would touch the sides of the point's square, and all a pixel further in. So the square is a pixel larger than the
 * point that it is for: Apple's renderer adds that to the size, and a Mac's own GPU gives the same alphas to 3 of 255. How large the square is in pixels, the function finds in how
 * fast its own place in it changes, which is the same everywhere. */
static nir_def *
within_circle(nir_shader *s)
{
	nir_builder b = nir_builder_at(nir_before_impl(nir_shader_get_entrypoint(s)));
	nir_variable *place = nir_find_variable_with_location(s, nir_var_shader_in, VARYING_SLOT_PNTC);
	if (place == NULL)
		place = nir_create_variable_with_location(s, nir_var_shader_in, VARYING_SLOT_PNTC, glsl_vec_type(2));
	nir_def *at = nir_load_var(&b, place);
	nir_def *step = nir_fabs(&b, nir_ddx(&b, nir_channel(&b, at, 0)));
	nir_def *size = nir_frcp(&b, step);
	nir_def *x = nir_fadd_imm(&b, nir_channel(&b, at, 0), -0.5), *y = nir_fadd_imm(&b, nir_channel(&b, at, 1), -0.5);
	nir_def *far = nir_fmul(&b, nir_fsqrt(&b, nir_fadd(&b, nir_fmul(&b, x, x), nir_fmul(&b, y, y))), size);
	nir_def *within = nir_fsat(&b, nir_fsub(&b, nir_fmul_imm(&b, size, 0.5), far));
	nir_demote_if(&b, nir_feq_imm(&b, within, 0)); /* what is outside is no part of the point, whatever blending does */
	s->info.fs.uses_discard = true;
	return within;
}

/* MTLCompareFunction: 0 never, 1 less, 2 equal, 3 less or equal, 4 greater, 5 not equal, 6 greater or equal, 7 always */
static nir_def *
holds(nir_builder *b, uint32_t function, nir_def *alpha, nir_def *than)
{
	switch (function) {
	case 1: return nir_flt(b, alpha, than);
	case 2: return nir_feq(b, alpha, than);
	case 3: return nir_fge(b, than, alpha);
	case 4: return nir_flt(b, than, alpha);
	case 5: return nir_fneu(b, alpha, than);
	case 6: return nir_fge(b, alpha, than);
	default: return nir_imm_bool(b, function != 0);
	}
}

bool
old_steps(nir_shader *s, uint32_t test, bool round)
{
	nir_def *within = NULL;
	bool any = false;
	nir_foreach_block_safe(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr_safe(instr, block) {
			if (instr->type != nir_instr_type_intrinsic)
				continue;
			nir_intrinsic_instr *store = nir_instr_as_intrinsic(instr);
			if (store->intrinsic != nir_intrinsic_store_deref)
				continue;
			nir_variable *to = nir_intrinsic_get_var(store, 0);
			if (to == NULL || to->data.mode != nir_var_shader_out || to->data.location != FRAG_RESULT_DATA0 || to->data.index != 0 || !glsl_type_is_float_16_32(to->type))
				continue;
			/* (a colour of fewer channels has the alpha 1, as a texture without one) */
			nir_def *colour = store->src[1].ssa;
			const bool has_alpha = colour->num_components == 4;
			if (round && has_alpha) {
				if (within == NULL)
					within = within_circle(s);
				nir_builder b = nir_builder_at(nir_before_instr(instr));
				nir_def *alpha = nir_channel(&b, colour, 3);
				colour = nir_vector_insert_imm(&b, colour, nir_fmul(&b, alpha, nir_f2fN(&b, within, alpha->bit_size)), 3);
				nir_src_rewrite(&store->src[1], colour);
				any = true;
			}
			if (test != 0) {
				nir_builder b = nir_builder_at(nir_before_instr(instr));
				nir_def *alpha = has_alpha ? nir_f2f32(&b, nir_channel(&b, colour, 3)) : nir_imm_float(&b, 1);
				nir_def *than = nir_load_uniform(&b, 1, 32, nir_imm_int(&b, 0), .base = 4 * AIR_ALPHA_WORD, .range = 4, .dest_type = nir_type_float32);
				/* What is no number passes nothing but "never equal": the opposite test would let it through */
				nir_demote_if(&b, nir_inot(&b, holds(&b, test - 1, alpha, than)));
				s->info.fs.uses_discard = true;
				any = true;
			}
		}
	}
	return nir_progress(any, nir_shader_get_entrypoint(s), nir_metadata_control_flow);
}

/* Metal's y goes up in what a vertex function gives, and down in pixels. A viewport of 7,680 pixels moves no place by more than a 2,000th of a pixel, and the GPU counts 64ths of one.
 * (The place is taken as it is, whatever w is: the GPU divides by w, so it is multiplied before. Apple's renderer gives 1.) */
bool
old_places(nir_shader *s, unsigned across)
{
	bool any = false;
	nir_foreach_block_safe(block, nir_shader_get_entrypoint(s)) {
		nir_foreach_instr_safe(instr, block) {
			nir_intrinsic_instr *store = instr->type == nir_instr_type_intrinsic ? nir_instr_as_intrinsic(instr) : NULL;
			if (store == NULL || store->intrinsic != nir_intrinsic_store_deref)
				continue;
			const nir_variable *to = nir_intrinsic_get_var(store, 0);
			if (to == NULL || to->data.mode != nir_var_shader_out || to->data.location != VARYING_SLOT_POS)
				continue;
			nir_builder b = nir_builder_at(nir_before_instr(instr));
			nir_def *at = store->src[1].ssa, *w = nir_channel(&b, at, 3);
			nir_def *x = nir_fadd_imm(&b, nir_fmul_imm(&b, nir_channel(&b, at, 0), 2.0 / across), -1);
			nir_def *y = nir_fsub_imm(&b, 1, nir_fmul_imm(&b, nir_channel(&b, at, 1), 2.0 / across));
			nir_src_rewrite(&store->src[1], nir_vec4(&b, nir_fmul(&b, x, w), nir_fmul(&b, y, w), nir_fmul(&b, nir_channel(&b, at, 2), w), w));
			any = true;
		}
	}
	return nir_progress(any, nir_shader_get_entrypoint(s), nir_metadata_control_flow);
}
