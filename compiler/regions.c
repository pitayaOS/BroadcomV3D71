// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* regions.c: where a fragment function looks in its textures.
 *
 * A place in a texture is mostly made of little: two numbers from the vertices as they come, or these times a factor and with an offset, which are constants or words of a buffer. So the way
 * from there to the place is written down as a few steps (struct v3dc_step), and whoever draws can walk them with what the vertices of a draw hand on and the buffers have: not for each pixel,
 * but once for all between the least and the greatest number of each kind. What comes out is the least and the greatest place, and no pixel looks elsewhere.
 *
 * It has to be right for every pixel, or somebody gets a picture that was not finished. So this goes by a list of what is understood, and all else is unknown: a place that depends on what a
 * texture gives or on a loop's rounds (those that are left; short loops were written out before), one out of a buffer at a place that is no number, textures of three dimensions, cubes, a texture's
 * samples one by one. Which way a branch goes is not asked: what is looked up in any way of it counts. How a number is rounded on its way is for whoever walks the steps. */
#include "compiler/nir/nir_builder.h"
#include "mixing.h"
#include "regions.h"

enum { NOWHERE = 0xff, MOST_DEEP = 200 };

struct walk {
	struct v3dc_regions *out;
	int (*input)(const void *data, unsigned location, unsigned component);
	const void *data;
	/* for each value and each of its first four parts, as a float and as a whole number: 0 not looked at yet, 1 unknown (also while it is looked at: one that comes back to itself goes round in a
	 * loop), else 2 + its step */
	uint8_t (*known)[4][2];
	unsigned values;
	bool full;
};

/* A step, or the one that is there already and is the same */
static int
step(struct walk *w, enum v3dc_step_kind kind, unsigned buffer, int a, int b, uint32_t value)
{
	if (a == NOWHERE || b == NOWHERE)
		return NOWHERE;
	const struct v3dc_step made = { .kind = (uint8_t)kind, .buffer = (uint8_t)buffer, .a = (uint8_t)a, .b = (uint8_t)b, .value = value };
	struct v3dc_regions *r = w->out;
	for (unsigned k = 0; k < r->step_count; k++)
		if (memcmp(&r->steps[k], &made, sizeof(made)) == 0)
			return (int)k;
	if (r->step_count == V3DC_STEPS) {
		w->full = true;
		return NOWHERE;
	}
	r->steps[r->step_count] = made;
	return r->step_count++;
}

static int walk_to(struct walk *w, nir_scalar s, bool whole, unsigned depth);

/* A float of 16 bits is rounded so, whatever it is made of */
static int
rounded(struct walk *w, int from, unsigned bits)
{
	return bits == 16 ? step(w, V3DC_STEP_HALF, 0, from, 0, 0) : bits == 32 ? from : NOWHERE;
}

static int
number(struct walk *w, double value)
{
	/* (what is no number, or no 32-bit float: unknown) */
	const float f = (float)value;
	uint32_t word;
	memcpy(&word, &f, sizeof(word));
	return !isfinite(f) || (double)f != value ? NOWHERE : step(w, V3DC_STEP_NUMBER, 0, 0, 0, word);
}

static int
of_alu(struct walk *w, nir_scalar s, bool whole, unsigned depth)
{
	const nir_alu_instr *alu = nir_def_as_alu(s.def);
	const nir_op op = alu->op;
	const unsigned bits = s.def->bit_size, inputs = nir_op_infos[op].num_inputs;
	const bool chooses = op == nir_op_bcsel;        /* its numbers are what who takes them makes of them */
	if (inputs > 3 || (whole && bits != 32) || (!chooses && whole != (nir_alu_type_get_base_type(nir_op_infos[op].output_type) != nir_type_float)))
		return NOWHERE;
	/* a place that is put to the nearest 1/256 of a pixel: whoever walks the steps leaves an eighth of one for what the texture unit rounds, and this is less */
	for (unsigned k = 0; k < 2 && op == nir_op_fadd; k++)
		if (is_step(nir_scalar_chase_alu_src(s, k)))
			return walk_to(w, nir_scalar_chase_alu_src(s, !k), false, depth + 1);
	if (op == nir_op_fdot2 || op == nir_op_fdot3 || op == nir_op_fdot4) {
		int sum = NOWHERE;
		for (unsigned c = 0; c < nir_op_infos[op].input_sizes[0]; c++) {
			int parts[2];
			for (unsigned k = 0; k < 2; k++)
				parts[k] = walk_to(w, nir_get_scalar(alu->src[k].src.ssa, alu->src[k].swizzle[c]), false, depth + 1);
			const int product = rounded(w, step(w, V3DC_STEP_TIMES, 0, parts[0], parts[1], 0), bits);
			sum = c == 0 ? product : rounded(w, step(w, V3DC_STEP_MORE, 0, sum, product, 0), bits);
		}
		return sum;
	}
	if (nir_op_infos[op].output_size != 0)
		return NOWHERE;
	int from[3] = { 0, 0, 0 };
	for (unsigned k = 0; k < inputs; k++) {
		const nir_alu_type type = nir_alu_type_get_base_type(nir_op_infos[op].input_types[k]);
		if (nir_op_infos[op].input_sizes[k] != 0)
			return NOWHERE;
		if (type == nir_type_bool)
			continue;       /* whichever it is */
		from[k] = walk_to(w, nir_scalar_chase_alu_src(s, k), chooses ? whole : type != nir_type_float, depth + 1);
		if (from[k] == NOWHERE)
			return NOWHERE;
	}
#define STEP(kind, one, other) step(w, V3DC_STEP_##kind, 0, one, other, 0)
#define ONE(kind, one) step(w, V3DC_STEP_##kind, 0, one, 0, 0)
	const int a = from[0], b = from[1];
	switch (op) {
	case nir_op_fneg: return STEP(LESS, number(w, 0), a);
	case nir_op_fabs: return ONE(SIZE, a);
	/* (the least whole number has no other sign: it stays what it is) */
	case nir_op_ineg: return ONE(WHOLE, STEP(LESS, number(w, 0), a));
	case nir_op_iabs: return ONE(WHOLE, ONE(SIZE, a));
	case nir_op_fadd: return rounded(w, STEP(MORE, a, b), bits);
	case nir_op_fsub: return rounded(w, STEP(LESS, a, b), bits);
	case nir_op_fmul: case nir_op_fmulz: return rounded(w, STEP(TIMES, a, b), bits);
	case nir_op_ffma: case nir_op_ffma_weak: case nir_op_fmad: case nir_op_ffmaz: case nir_op_fmadz:
		return rounded(w, STEP(MORE, rounded(w, STEP(TIMES, a, b), bits), from[2]), bits);
	case nir_op_flrp: {
		const int share = from[2], first = rounded(w, STEP(TIMES, a, rounded(w, STEP(LESS, number(w, 1), share), bits)), bits);
		return rounded(w, STEP(MORE, first, rounded(w, STEP(TIMES, b, share), bits)), bits);
	}
	case nir_op_frcp: return rounded(w, STEP(OVER, number(w, 1), a), bits);
	case nir_op_fdiv: return rounded(w, STEP(OVER, a, b), bits);
	case nir_op_fmin: return STEP(LEAST, a, b);
	case nir_op_fmax: return STEP(GREATEST, a, b);
	case nir_op_fsat: return STEP(LEAST, STEP(GREATEST, a, number(w, 0)), number(w, 1));
	case nir_op_ffloor: return ONE(FLOOR, a);
	case nir_op_fceil: return STEP(LESS, number(w, 0), ONE(FLOOR, STEP(LESS, number(w, 0), a)));
	case nir_op_ftrunc: return ONE(CUT, a);
	case nir_op_ffract: return STEP(LEAST, STEP(GREATEST, STEP(LESS, a, ONE(FLOOR, a)), number(w, 0)), number(w, 1));
	case nir_op_f2f32: return a;
	case nir_op_f2f16: case nir_op_f2f16_rtne: case nir_op_f2f16_rtz: case nir_op_f2fmp: return ONE(HALF, a);
	case nir_op_f2i32: return ONE(WHOLE, ONE(CUT, a));
	/* (without a sign: what is less than 0 would be a great number, or 0) */
	case nir_op_f2u32: return ONE(WHOLE, ONE(UNSIGNED, ONE(CUT, a)));
	case nir_op_i2f32: return a;
	case nir_op_u2f32: return ONE(UNSIGNED, a);
	case nir_op_iadd: return ONE(WHOLE, STEP(MORE, a, b));
	case nir_op_isub: return ONE(WHOLE, STEP(LESS, a, b));
	case nir_op_imul: return ONE(WHOLE, STEP(TIMES, a, b));
	case nir_op_imin: return STEP(LEAST, a, b);
	case nir_op_imax: return STEP(GREATEST, a, b);
	case nir_op_umin: return STEP(LEAST, ONE(UNSIGNED, a), ONE(UNSIGNED, b));
	case nir_op_umax: return STEP(GREATEST, ONE(UNSIGNED, a), ONE(UNSIGNED, b));
	case nir_op_iand: return STEP(EITHER, number(w, 0), STEP(LEAST, ONE(UNSIGNED, a), ONE(UNSIGNED, b)));
	case nir_op_ishl: case nir_op_ushr: case nir_op_ishr: {
		const nir_scalar by = nir_scalar_chase_alu_src(s, 1);
		if (!nir_scalar_is_const(by) || nir_scalar_as_uint(by) > 30)
			return NOWHERE;
		const double much = (double)(1u << nir_scalar_as_uint(by));
		return op == nir_op_ishl ? ONE(WHOLE, STEP(TIMES, a, number(w, much))) : ONE(FLOOR, STEP(TIMES, op == nir_op_ushr ? ONE(UNSIGNED, a) : a, number(w, 1 / much)));
	}
	/* one of the two, whichever */
	case nir_op_bcsel: return STEP(EITHER, b, from[2]);
	case nir_op_b2f32: case nir_op_b2f16: case nir_op_b2i32: return STEP(EITHER, number(w, 0), number(w, 1));
	default: return NOWHERE;
	}
#undef ONE
#undef STEP
}

static int
of_intrinsic(struct walk *w, nir_scalar s, bool whole)
{
	const nir_intrinsic_instr *i = nir_def_as_intrinsic(s.def);
	const unsigned bytes = s.def->bit_size / 8;
	switch (i->intrinsic) {
	case nir_intrinsic_load_interpolated_input: {
		/* (at an offset, or at a sample of the function's own choice: not understood) */
		const nir_instr *where = nir_def_instr(i->src[0].ssa);
		if (where->type != nir_instr_type_intrinsic)
			return NOWHERE;
		const nir_intrinsic_op kind = nir_instr_as_intrinsic((nir_instr *)where)->intrinsic;
		if (kind != nir_intrinsic_load_barycentric_pixel && kind != nir_intrinsic_load_barycentric_centroid && kind != nir_intrinsic_load_barycentric_sample)
			return NOWHERE;
		FALLTHROUGH;
	}
	case nir_intrinsic_load_input: {
		const nir_src offset = i->src[i->intrinsic == nir_intrinsic_load_interpolated_input];
		if (whole || bytes != 4 || !nir_src_is_const(offset) || nir_src_as_uint(offset) != 0)
			return NOWHERE;
		if (nir_intrinsic_io_semantics(i).location == VARYING_SLOT_POS) /* where the pixel is, or its sample */
			return nir_intrinsic_component(i) + s.comp < 2 ? step(w, V3DC_STEP_PIXEL, 0, (int)(nir_intrinsic_component(i) + s.comp), 0, 0) : NOWHERE;
		const int which = w->input(w->data, nir_intrinsic_io_semantics(i).location, nir_intrinsic_component(i) + s.comp);
		return which < 0 || which >= 64 ? NOWHERE : step(w, V3DC_STEP_HANDED, 0, which, 0, 0);
	}
	case nir_intrinsic_load_frag_coord:
		return !whole && s.comp < 2 && bytes == 4 ? step(w, V3DC_STEP_PIXEL, 0, (int)s.comp, 0, 0) : NOWHERE;
	case nir_intrinsic_load_ubo: {
		if ((bytes != 4 && (bytes != 2 || whole)) || !nir_src_is_const(i->src[0]) || !nir_src_is_const(i->src[1]) || nir_src_as_uint(i->src[0]) >= V3DC_PLACES)
			return NOWHERE;
		const uint64_t at = nir_src_as_uint(i->src[1]) + (uint64_t)s.comp * bytes;
		return at > INT32_MAX || at % bytes != 0 ? NOWHERE
			: step(w, bytes == 2 ? V3DC_STEP_HALF_WORD : whole ? V3DC_STEP_WHOLE_WORD : V3DC_STEP_WORD, nir_src_as_uint(i->src[0]), 0, 0, (uint32_t)at);
	}
	default:
		return NOWHERE;
	}
}

/* The step that a number comes from, or NOWHERE. `whole`: who takes it has a whole number of it, with a sign or below 2^31, else a float */
static int
walk_to(struct walk *w, nir_scalar s, bool whole, unsigned depth)
{
	s = nir_scalar_chase_movs(s);
	if (depth > MOST_DEEP || s.comp >= 4 || s.def->index >= w->values)
		return NOWHERE;
	uint8_t *known = &w->known[s.def->index][s.comp][whole];
	if (*known != 0)
		return *known == 1 ? NOWHERE : *known - 2;
	*known = 1;
	int found = NOWHERE;
	const nir_instr *made = nir_def_instr(s.def);
	switch (made->type) {
	case nir_instr_type_load_const:
		if (s.def->bit_size == 32 || (s.def->bit_size == 16 && !whole))
			found = number(w, whole ? (double)nir_scalar_as_int(s) : nir_scalar_as_float(s));
		break;
	case nir_instr_type_alu:
		found = of_alu(w, s, whole, depth);
		break;
	case nir_instr_type_intrinsic:
		found = of_intrinsic(w, s, whole);
		break;
	case nir_instr_type_phi: {
		/* one of those that come from the ways before it, whichever. (Of a loop's one comes back to it: unknown) */
		bool first = true;
		nir_foreach_phi_src(way, nir_instr_as_phi((nir_instr *)made)) {
			const int one = walk_to(w, nir_get_scalar(way->src.ssa, s.comp), whole, depth + 1);
			found = first ? one : step(w, V3DC_STEP_EITHER, 0, found, one, 0);
			first = false;
			if (found == NOWHERE)
				break;
		}
		break;
	}
	default:
		break;
	}
	*known = found == NOWHERE ? 1 : (uint8_t)(found + 2);
	return found;
}

/* One lookup. False: it is not understood */
static bool
lookup(struct walk *w, const nir_tex_instr *tex)
{
	struct v3dc_regions *r = w->out;
	const bool counts = tex->op == nir_texop_txf, line = tex->sampler_dim == GLSL_SAMPLER_DIM_1D;
	if ((tex->sampler_dim != GLSL_SAMPLER_DIM_2D && !line) || tex->op == nir_texop_txf_ms || nir_tex_instr_has_explicit_tg4_offsets((nir_tex_instr *)tex) || r->lookup_count == V3DC_LOOKUPS)
		return false;
	struct v3dc_lookup made = { .texture = (uint8_t)tex->texture_index, .sampler = (uint8_t)tex->sampler_index, .counts = counts, .by = { NOWHERE, NOWHERE } };
	bool placed = false;
	for (unsigned k = 0; k < tex->num_srcs; k++) {
		nir_def *from = tex->src[k].src.ssa;
		switch (tex->src[k].src_type) {
		case nir_tex_src_coord:
			if (from->num_components < 2)
				return false;
			for (unsigned c = 0; c < 2; c++) {
				const int at = walk_to(w, nir_get_scalar(from, c), counts, 0);
				if (at == NOWHERE)
					return false;
				made.place[c] = (uint8_t)at;
			}
			placed = true;
			break;
		case nir_tex_src_offset:
			for (unsigned c = 0; c < 2; c++) {
				const int by = c < from->num_components ? walk_to(w, nir_get_scalar(from, c), true, 0) : number(w, 0);
				if (by == NOWHERE)
					return false;
				made.by[c] = (uint8_t)by;
			}
			break;
		/* which level, or what is made of the pixels: whoever draws looks whether the texture has more than one level */
		case nir_tex_src_lod: case nir_tex_src_bias: case nir_tex_src_min_lod: case nir_tex_src_ddx: case nir_tex_src_ddy: case nir_tex_src_comparator:
			break;
		default:
			return false;
		}
	}
	if (!placed)
		return false;
	const bool as_it_is = r->steps[made.place[0]].kind == V3DC_STEP_HANDED && r->steps[made.place[1]].kind == V3DC_STEP_HANDED && made.by[0] == NOWHERE;
	r->textures[made.texture] = MAX2(r->textures[made.texture], as_it_is ? V3DC_REGION_EXACT : V3DC_REGION_BESIDE);
	for (unsigned k = 0; k < r->lookup_count; k++)
		if (memcmp(&r->lookups[k], &made, sizeof(made)) == 0)
			return true;
	r->lookups[r->lookup_count++] = made;
	return true;
}

/* Whether a number is made of what a texture gives */
static bool
from_texture(const nir_def *def, uint8_t *seen)
{
	if (seen[def->index] != 0)
		return seen[def->index] == 2;
	seen[def->index] = 1;
	bool found = false;
	const nir_instr *made = nir_def_instr(def);
	switch (made->type) {
	case nir_instr_type_tex:
		found = true;
		break;
	case nir_instr_type_alu:
		for (unsigned k = 0; k < nir_op_infos[nir_instr_as_alu((nir_instr *)made)->op].num_inputs && !found; k++)
			found = from_texture(nir_instr_as_alu((nir_instr *)made)->src[k].src.ssa, seen);
		break;
	case nir_instr_type_load_const: case nir_instr_type_undef:
		break;
	case nir_instr_type_intrinsic: {
		const nir_intrinsic_instr *i = nir_instr_as_intrinsic((nir_instr *)made);
		found = i->intrinsic != nir_intrinsic_load_input && i->intrinsic != nir_intrinsic_load_interpolated_input && i->intrinsic != nir_intrinsic_load_frag_coord
			&& i->intrinsic != nir_intrinsic_load_ubo;
		break;
	}
	default:
		found = true;           /* or may be */
	}
	seen[def->index] = found ? 2 : 1;
	return found;
}

void
regions_of(nir_shader *s, int (*input)(const void *data, unsigned location, unsigned component), const void *data, struct v3dc_regions *out)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	memset(out, 0, sizeof(*out));
	nir_index_ssa_defs(impl);
	struct walk w = { .out = out, .input = input, .data = data, .known = calloc(impl->ssa_alloc + 1, sizeof(*w.known)), .values = impl->ssa_alloc };
	uint8_t *seen = calloc(impl->ssa_alloc + 1, 1);
	uint32_t not = 0;               /* textures of which one lookup is not understood */
	bool any = w.known == NULL || seen == NULL;
	nir_foreach_block(block, impl) {
		nir_foreach_instr(instr, block) {
			if (any)
				break;
			if (instr->type == nir_instr_type_intrinsic) {
				/* A pixel beside a triangle runs along for the slopes of its square of four, and looks where its place would be. Nobody sees what it finds there, but in a slope of it */
				const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
				switch (i->intrinsic) {
				case nir_intrinsic_ddx: case nir_intrinsic_ddx_fine: case nir_intrinsic_ddx_coarse: case nir_intrinsic_ddy: case nir_intrinsic_ddy_fine: case nir_intrinsic_ddy_coarse:
					any |= from_texture(i->src[0].ssa, seen);
					break;
				case nir_intrinsic_quad_broadcast: case nir_intrinsic_quad_swap_horizontal: case nir_intrinsic_quad_swap_vertical: case nir_intrinsic_quad_swap_diagonal:
					any = true;
					break;
				default:
					break;
				}
			}
			if (instr->type != nir_instr_type_tex)
				continue;
			const nir_tex_instr *tex = nir_instr_as_tex(instr);
			if (tex->op == nir_texop_txs || tex->op == nir_texop_query_levels || tex->op == nir_texop_texture_samples || tex->op == nir_texop_lod)
				continue;       /* they read no pixel */
			for (unsigned k = 0; k < tex->num_srcs; k++) {
				const nir_tex_src_type type = tex->src[k].src_type;
				any |= type == nir_tex_src_texture_handle || type == nir_tex_src_texture_offset || type == nir_tex_src_texture_deref || type == nir_tex_src_texture_2_handle;
			}
			if (any || tex->texture_index >= 32) {
				any = true;     /* one out of an array, by a number: it may be any texture */
				break;
			}
			if ((not >> tex->texture_index & 1) == 0 && !lookup(&w, tex))
				not |= 1u << tex->texture_index;
		}
	}
	if (any) {
		memset(out, 0, sizeof(*out));
	} else {
		/* what is not looked at at all, and what is not understood, whose other lookups say nothing then */
		out->told = true;
		uint32_t kept = 0;
		for (unsigned k = 0; k < out->lookup_count; k++)
			if ((not >> out->lookups[k].texture & 1) == 0)
				out->lookups[kept++] = out->lookups[k];
		memset(&out->lookups[kept], 0, (out->lookup_count - kept) * sizeof(out->lookups[0]));
		out->lookup_count = (uint8_t)kept;
		for (unsigned k = 0; k < 32; k++)
			if (not >> k & 1)
				out->textures[k] = V3DC_REGION_UNKNOWN;
	}
	free(seen);
	free(w.known);
}

void
print_regions(FILE *to, const char *name, const struct v3dc_regions *r)
{
	static const char *const kinds[] = { "none", "exact", "beside", "unknown" };
	static const char *const steps[] = { "number", "handed", "pixel", "word", "half word", "whole word", "+", "-", "*", "/", "least", "greatest", "either", "size", "floor", "cut", "half", "whole", "unsigned" };
	fprintf(to, "%s looks%s", name, r->told ? "" : " where nobody knows");
	for (unsigned k = 0; k < 32; k++)
		if (r->textures[k] != V3DC_REGION_NONE)
			fprintf(to, " %u:%s", k, kinds[r->textures[k]]);
	fprintf(to, ", %u steps, %u lookups\n", r->step_count, r->lookup_count);
	for (unsigned k = 0; k < r->step_count; k++) {
		const struct v3dc_step *s = &r->steps[k];
		float f;
		memcpy(&f, &s->value, sizeof(f));
		if (s->kind == V3DC_STEP_NUMBER)
			fprintf(to, "    %%%u = %g\n", k, (double)f);
		else if (s->kind <= V3DC_STEP_WHOLE_WORD)
			fprintf(to, "    %%%u = %s %u:%u\n", k, steps[s->kind], s->kind >= V3DC_STEP_WORD ? s->buffer : s->a, s->value);
		else
			fprintf(to, "    %%%u = %s %%%u %%%u\n", k, steps[s->kind], s->a, s->b);
	}
	for (unsigned k = 0; k < r->lookup_count; k++)
		fprintf(to, "    texture %u, sampler %u%s: %%%u %%%u by %d %d\n", r->lookups[k].texture, r->lookups[k].sampler, r->lookups[k].counts ? ", in pixels" : "", r->lookups[k].place[0], r->lookups[k].place[1],
		       (int8_t)r->lookups[k].by[0], (int8_t)r->lookups[k].by[1]);
}
