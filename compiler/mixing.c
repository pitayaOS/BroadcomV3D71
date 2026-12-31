// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* mixing.c: samples of 32-bit floats with a linear sampler, and of any format with a sampler that the texture unit has nothing for; and where between two pixels the unit's own are.
 *
 * V3D's texture unit mixes the pixels around a place for formats of up to 16 bits a channel. Of a texture of 32-bit floats it gives one of
 * them, and no error. A program for such a texture does here what the unit does for others: it finds the level, the pixels around the place
 * and how near each is, reads each pixel, and adds them up. Whoever draws asks for such a program only where it is needed (v3dc_mixing).
 *
 * How a pixel is read: as a sample at its middle, by the same sampler made one of the nearest pixel (AIR_TEXEL), and not as a fetch by its
 * number (txf). So the texture unit still does what the sampler says of places outside, repeated, mirrored, kept to the edge or the border's
 * colour, and goes from one face of a cube to the next; a fetch gives zeros there, and each of those rules would be instructions, chosen while
 * running. The middle is half a pixel from any border, so no rounding on the way gives another pixel.
 *
 * What an Apple M4 does, asked with numbers that show each step, and what is therefore done here:
 * - A place counts in 1/256 of a pixel, to the nearest; so the weights are whole 1/256.
 * - A pixel whose weight is 0 does not count, whatever it holds: a distance that is infinite beside one that is not. Here the pixel itself
 *   is read twice then, for halves: 0 times infinity is no number.
 * - The level counts in 1/64, cut off. From 1/64 on the filter for smaller pictures is taken. The nearest level of a half is the lower one.
 * - Where three faces of a cube meet there is no fourth pixel: the one of the face along x counts for it, too.
 * - A sampler's bias moves a level that the function gives, too.
 *
 * Two kinds of sampler the unit cannot be told at all, whatever the format, and they go the same way (v3dc_way):
 * - The least or the greatest of the pixels. An M4 has it not and mixes; so what is done here is what Metal's header says: of each channel, over
 *   the pixels that a mix would count, those of both levels included. A pixel whose weight is 0 is none of them.
 * - The bicubic filter. There an M4 is what is followed: Catmull and Rom's curve through 4 by 4 pixels, places in 1/256 as above, if one of the two
 *   filters is bicubic, for smaller pictures and larger. Of two levels it takes the lower one. It keeps formats that go from 0 to 1, or from -1 to 1,
 *   within that. Of 32-bit floats, of one or three dimensions and of cubes it is a linear filter. (Not followed: it does not mirror
 *   for this filter. There a place outside is what the sampler says.)
 *
 * And of the unit's own samples one thing. It counts a place in 1/256 of a pixel too, but it cuts, where an Apple GPU takes the nearest. So a place that is meant to be the middle of a pixel
 * and is a hair before it has 1/256 of the pixel beside it in its mix. With 8 bits nobody sees that. But a 16-bit float may be an infinity, or 65,504. RenderBox, which draws the icons of
 * macOS 26, keeps its lookups in its part of a large texture by a least place of 238.49998, the next float below the middle of pixel 238; pixel 237 is of a part that is emptied later, and
 * has what was in that memory before: a column of infinities, which its blur made a strip of a seventh of the icon. place_nearest() adds 1/512 of a pixel before the unit cuts. */
#include "compiler/nir/nir_builder.h"
#include "util/half_float.h"
#include "mixing.h"

struct mixer {
	const struct air_function *function;
	const struct v3dc_mixing *how;
};

/* What a sampler says, as far as it is not left to the texture unit */
struct smooth {
	bool mag, min;                  /* a mix of the pixels around, for a picture larger or smaller than the texture */
	bool levels, between;           /* there are levels; and a mix of two of them */
	bool pixels;                    /* places count in pixels */
	nir_def *least, *greatest, *bias; /* of the level */
};

static unsigned
filters_of(const struct mixer *m, unsigned sampler)
{
	if (sampler < AIR_SAMPLERS)
		return m->how->filters[sampler / 8] >> 4 * (sampler % 8) & 15;
	if (sampler - AIR_SAMPLERS >= m->function->own_sampler_count)
		return 0;
	const uint64_t bits = m->function->own_samplers[sampler - AIR_SAMPLERS];
	const unsigned mip = MIN2(bits >> 13 & 3, 2);
	return v3dc_filters((bits >> 9 & 3) != 0, (bits >> 11 & 3) != 0, mip, bits >> 15 & 1);
}

/* What becomes of the pixels around for this sample; V3DC_WAY_MIX also where nothing else is done for the texture */
static enum v3dc_way
way_of(const struct mixer *m, const nir_tex_instr *tex)
{
	const unsigned sampler = tex->sampler_index, bit = tex->texture_index;
	enum v3dc_way way = V3DC_WAY_MIX;
	if (sampler < AIR_SAMPLERS)
		way = m->how->ways >> 2 * sampler & 3;
	else if (sampler - AIR_SAMPLERS < m->function->own_sampler_count)
		way = v3dc_own_way(m->function->own_samplers[sampler - AIR_SAMPLERS]);
	const bool flat = tex->sampler_dim == GLSL_SAMPLER_DIM_2D && !(m->function->textures_line >> bit & 1);
	return way == V3DC_WAY_CUBIC && (!flat || !(m->how->unit >> bit & 1)) ? V3DC_WAY_MIX : way;
}

static nir_def *
half_number(nir_builder *b, uint16_t half)
{
	return nir_imm_float(b, _mesa_half_to_float(half));
}

static struct smooth
smooth_of(nir_builder *b, const struct mixer *m, unsigned sampler)
{
	const unsigned filters = filters_of(m, sampler), mip = filters >> 2;
	struct smooth how = { .mag = filters & V3DC_MAG_MIXES, .min = filters & V3DC_MIN_MIXES, .levels = mip == 1 || mip == 2, .between = mip == 2,
			      .pixels = mip == V3DC_IN_PIXELS >> 2 };
	if (sampler >= AIR_SAMPLERS) {
		const uint64_t bits = m->function->own_samplers[sampler - AIR_SAMPLERS];
		how.least = nir_fmax(b, half_number(b, (uint16_t)(bits >> 24)), nir_imm_float(b, 0));
		how.greatest = nir_fmax(b, half_number(b, (uint16_t)(bits >> 40)), how.least);
		how.bias = half_number(b, m->function->own_biases[sampler - AIR_SAMPLERS]);
		return how;
	}
	nir_def **const words[3] = { &how.least, &how.greatest, &how.bias };
	for (unsigned k = 0; k < 3 && !how.pixels; k++)
		*words[k] = nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * (AIR_LEVEL_WORD + 3 * (int)sampler + (int)k), .range = 4,
					     .dest_type = nir_type_float32);
	return how;
}

static nir_def *
source_of(const nir_tex_instr *tex, nir_tex_src_type type)
{
	const int at = nir_tex_instr_src_index(tex, type);
	return at >= 0 ? tex->src[at].src.ssa : NULL;
}

/* An instruction for the same texture */
static nir_tex_instr *
beside(nir_builder *b, const nir_tex_instr *tex, nir_texop op, unsigned sources)
{
	nir_tex_instr *made = nir_tex_instr_create(b->shader, sources);
	made->op = op;
	made->sampler_dim = tex->sampler_dim;
	made->is_array = tex->is_array;
	made->texture_index = tex->texture_index;
	made->backend_flags = tex->backend_flags;
	made->sampler_index = tex->sampler_index + AIR_TEXEL;
	made->dest_type = op == nir_texop_txs || op == nir_texop_query_levels ? nir_type_int32 : nir_type_float32;
	return made;
}

static nir_def *
put(nir_builder *b, nir_tex_instr *made, unsigned components)
{
	nir_def_init(&made->instr, &made->def, components, 32);
	nir_builder_instr_insert(b, &made->instr);
	return &made->def;
}

/* The sizes of a level along each axis of the texture, floats */
static nir_def *
sizes(nir_builder *b, const nir_tex_instr *tex, nir_def *level, unsigned axes)
{
	nir_tex_instr *size = beside(b, tex, nir_texop_txs, 1);
	size->src[0] = nir_tex_src_for_ssa(nir_tex_src_lod, level != NULL ? nir_f2i32(b, level) : nir_imm_int(b, 0));
	return nir_i2f32(b, nir_trim_vector(b, put(b, size, nir_tex_instr_dest_size(size)), axes));
}

/* The level that the function or the picture's size on the screen asks for, before the sampler has its say */
static nir_def *
level_asked(nir_builder *b, const nir_tex_instr *tex, nir_def *place, unsigned axes)
{
	if (tex->op == nir_texop_txl)
		return source_of(tex, nir_tex_src_lod);
	if (tex->op == nir_texop_txd) {
		/* the longer of the two steps, in pixels. (Of a cube the place goes from -1 to 1, and air.c has left the step along the greatest part out.) */
		const bool cube = tex->sampler_dim == GLSL_SAMPLER_DIM_CUBE;
		nir_def *size = sizes(b, tex, NULL, cube ? 2 : axes);
		size = cube ? nir_replicate(b, nir_fmul_imm(b, nir_channel(b, size, 0), 0.5), 3) : size;
		nir_def *x = nir_fmul(b, nir_trim_vector(b, source_of(tex, nir_tex_src_ddx), size->num_components), size);
		nir_def *y = nir_fmul(b, nir_trim_vector(b, source_of(tex, nir_tex_src_ddy), size->num_components), size);
		return nir_fmul_imm(b, nir_flog2(b, nir_fmax(b, nir_fdot(b, x, x), nir_fdot(b, y, y))), 0.5);
	}
	if (b->shader->info.stage != MESA_SHADER_FRAGMENT)
		return nir_imm_float(b, 0);
	/* The texture unit knows, and says it as it is before any limit (the second number) and without a bias, which AIR_TEXEL has not. All
	 * layers of an array have the same levels: the place is without one, as Mesa asks for GL's textureQueryLod(). */
	nir_tex_instr *query = beside(b, tex, nir_texop_lod, 1);
	query->coord_components = place->num_components;
	query->src[0] = nir_tex_src_for_ssa(nir_tex_src_coord, place);
	nir_def *level = nir_channel(b, put(b, query, 2), 1), *bias = source_of(tex, nir_tex_src_bias);
	return bias != NULL ? nir_fadd(b, level, bias) : level;
}

/* The two pixels around a place on one axis: the first one's number, a float, whether the second is another one, and its weight */
struct two {
	nir_def *first, *second, *weight;
};

/* `at`: in pixels. `mixes`: whether there is a mix at all, else the pixel that the place is in is both */
static struct two
two_around(nir_builder *b, nir_def *at, nir_def *mixes)
{
	nir_def *middle = nir_fadd_imm(b, nir_fmul_imm(b, nir_fround_even(b, nir_fmul_imm(b, at, 256)), 1.0 / 256), -0.5);
	middle = nir_bcsel(b, mixes, middle, nir_ffloor(b, at));
	struct two two = { .first = nir_ffloor(b, middle) };
	nir_def *part = nir_fsub(b, middle, two.first), *other = nir_fneu_imm(b, part, 0);
	two.second = nir_fadd(b, two.first, nir_b2f32(b, other));
	two.weight = nir_bcsel(b, other, part, nir_imm_float(b, 0.5f));
	return two;
}

static nir_def *
read_pixel(nir_builder *b, const nir_tex_instr *tex, nir_def *const *parts, unsigned axes, nir_def *layer, nir_def *level, nir_def *offset)
{
	nir_def *place[4];
	for (unsigned k = 0; k < axes; k++)
		place[k] = parts[k];
	if (layer != NULL)
		place[axes] = layer;
	nir_tex_instr *read = beside(b, tex, nir_texop_txl, offset != NULL ? 3 : 2);
	read->coord_components = axes + (layer != NULL);
	read->src[0] = nir_tex_src_for_ssa(nir_tex_src_coord, nir_vec(b, place, read->coord_components));
	read->src[1] = nir_tex_src_for_ssa(nir_tex_src_lod, level != NULL ? level : nir_imm_float(b, 0));
	if (offset != NULL)
		read->src[2] = nir_tex_src_for_ssa(nir_tex_src_offset, offset);
	return put(b, read, 4);
}

/* What there is of a sample with one more pixel, or one more level, of this weight. `sum`: NULL before the first */
static nir_def *
joined(nir_builder *b, enum v3dc_way way, nir_def *sum, nir_def *pixel, nir_def *weight)
{
	if (way == V3DC_WAY_LEAST || way == V3DC_WAY_GREATEST) /* (one that does not count is another one read twice) */
		return sum == NULL ? pixel : way == V3DC_WAY_LEAST ? nir_fmin(b, sum, pixel) : nir_fmax(b, sum, pixel);
	nir_def *part = nir_fmul(b, pixel, weight);
	return sum != NULL ? nir_fadd(b, sum, part) : part;
}

/* The weights' product for pixel `t` of those around: bit k of it says which of the two on axis k */
static nir_def *
weight_of(nir_builder *b, const struct two *around, unsigned axes, unsigned t)
{
	nir_def *weight = NULL;
	for (unsigned k = 0; k < axes; k++) {
		nir_def *one = t >> k & 1 ? around[k].weight : nir_fsub_imm(b, 1, around[k].weight);
		weight = weight != NULL ? nir_fmul(b, weight, one) : one;
	}
	return weight;
}

/* Two dimensions or three. An axis in `flat` has one pixel, and the place is on its middle. */
static nir_def *
mix_flat(nir_builder *b, enum v3dc_way way, const nir_tex_instr *tex, nir_def *place, nir_def *layer, nir_def *level, nir_def *mixes, bool pixels, unsigned flat)
{
	const unsigned axes = place->num_components;
	nir_def *size = pixels ? NULL : sizes(b, tex, level, axes), *offset = source_of(tex, nir_tex_src_offset);
	struct two around[3];
	unsigned axis[3], count = 0;
	nir_def *ends[3][2], *sum = NULL;
	for (unsigned k = 0; k < axes; k++) {
		if (flat >> k & 1) {
			ends[k][0] = nir_channel(b, place, k);
			continue;
		}
		nir_def *at = nir_channel(b, place, k), *one = pixels ? NULL : nir_channel(b, size, k);
		struct two two = two_around(b, pixels ? at : nir_fmul(b, at, one), mixes);
		nir_def *step = nir_imm_float(b, 0.5f);         /* to the middle of a pixel, and by the function's own offset */
		if (offset != NULL)
			step = nir_fadd(b, step, nir_i2f32(b, nir_channel(b, offset, k)));
		for (unsigned e = 0; e < 2; e++) {
			ends[k][e] = nir_fadd(b, e == 0 ? two.first : two.second, step);
			ends[k][e] = pixels ? ends[k][e] : nir_fmul(b, ends[k][e], nir_frcp(b, one));
		}
		axis[count] = k;
		around[count++] = two;
	}
	for (unsigned t = 0; t < 1u << count; t++) {
		nir_def *parts[3];
		for (unsigned k = 0; k < axes; k++)
			parts[k] = ends[k][0];
		for (unsigned k = 0; k < count; k++)
			parts[axis[k]] = ends[axis[k]][t >> k & 1];
		sum = joined(b, way, sum, read_pixel(b, tex, parts, axes, layer, level, NULL), weight_of(b, around, count, t));
	}
	return sum;
}

/* 4 by 4 pixels of two dimensions */
static nir_def *
mix_cubic(nir_builder *b, const nir_tex_instr *tex, nir_def *place, nir_def *layer, nir_def *level, bool pixels)
{
	nir_def *size = pixels ? NULL : sizes(b, tex, level, 2), *offset = source_of(tex, nir_tex_src_offset), *ends[2][4], *weights[2][4];
	for (unsigned k = 0; k < 2; k++) {
		nir_def *at = nir_channel(b, place, k), *one = pixels ? NULL : nir_channel(b, size, k);
		at = nir_fround_even(b, nir_fmul_imm(b, pixels ? at : nir_fmul(b, at, one), 256));
		nir_def *middle = nir_fadd_imm(b, nir_fmul_imm(b, at, 1.0 / 256), -0.5), *first = nir_ffloor(b, middle);
		nir_def *t = nir_fsub(b, middle, first), *square = nir_fmul(b, t, t), *other = nir_fneu_imm(b, t, 0);
		nir_def *step = nir_imm_float(b, 0.5f);         /* as in mix_flat() */
		if (offset != NULL)
			step = nir_fadd(b, step, nir_i2f32(b, nir_channel(b, offset, k)));
		weights[k][0] = nir_fmul(b, t, nir_fadd_imm(b, nir_fmul(b, t, nir_fadd_imm(b, nir_fmul_imm(b, t, -0.5), 1)), -0.5));
		weights[k][1] = nir_fadd_imm(b, nir_fmul(b, square, nir_fadd_imm(b, nir_fmul_imm(b, t, 1.5), -2.5)), 1);
		weights[k][2] = nir_fmul(b, t, nir_fadd_imm(b, nir_fmul(b, t, nir_fadd_imm(b, nir_fmul_imm(b, t, -1.5), 2)), 0.5));
		weights[k][3] = nir_fmul(b, square, nir_fadd_imm(b, nir_fmul_imm(b, t, 0.5), -0.5));
		for (unsigned e = 0; e < 4; e++) {
			/* on the middle of a pixel no other counts, whatever it holds: that one four times, a quarter each */
			nir_def *number = nir_bcsel(b, other, nir_fadd_imm(b, first, (int)e - 1), first);
			weights[k][e] = nir_bcsel(b, other, weights[k][e], nir_imm_float(b, 0.25f));
			ends[k][e] = nir_fadd(b, number, step);
			ends[k][e] = pixels ? ends[k][e] : nir_fmul(b, ends[k][e], nir_frcp(b, one));
		}
	}
	nir_def *sum = NULL;
	for (unsigned y = 0; y < 4; y++) {
		nir_def *row = NULL;
		for (unsigned x = 0; x < 4; x++) {
			nir_def *parts[2] = { ends[0][x], ends[1][y] };
			row = joined(b, V3DC_WAY_CUBIC, row, read_pixel(b, tex, parts, 2, layer, level, NULL), weights[0][x]);
		}
		sum = joined(b, V3DC_WAY_CUBIC, sum, row, weights[1][y]);
	}
	return sum;
}

/* A cube. The place is a direction whose greatest part is 1 or -1 (air.c), which says the face; the other two are places on it from -1 to 1.
 * A pixel past the face's edge is the first of the next face, whose middle is there: the part that went past is that face's greatest, 1 or -1,
 * and the one that was the greatest is half a pixel less than that. The third stays: the pixels of two faces that meet are side by side. */
static nir_def *
mix_cube(nir_builder *b, enum v3dc_way way, const nir_tex_instr *tex, nir_def *place, nir_def *layer, nir_def *level, nir_def *mixes)
{
	nir_def *size = nir_channel(b, sizes(b, tex, level, 2), 0), *step = nir_frcp(b, size), *one = nir_imm_float(b, 1);
	nir_def *inner = nir_fsub(b, one, step);        /* the middle of a face's last pixel */
	nir_def *part[3], *far[3];
	for (unsigned k = 0; k < 3; k++) {
		part[k] = nir_channel(b, place, k);
		far[k] = nir_fabs(b, part[k]);
	}
	nir_def *along_x = nir_iand(b, nir_fge(b, far[0], far[1]), nir_fge(b, far[0], far[2])), *along_y = nir_fge(b, far[1], far[2]);
	nir_def *face = nir_bcsel(b, along_x, part[0], nir_bcsel(b, along_y, part[1], part[2]));
	nir_def *on[2] = { nir_bcsel(b, along_x, part[1], part[0]), nir_bcsel(b, nir_ior(b, along_x, along_y), part[2], part[1]) };
	struct two around[2];
	nir_def *within[2][2], *past[2][2], *sum = NULL;
	for (unsigned k = 0; k < 2; k++) {
		nir_def *half = nir_fmul_imm(b, size, 0.5);
		around[k] = two_around(b, nir_fadd(b, nir_fmul(b, on[k], half), half), mixes);
		for (unsigned e = 0; e < 2; e++) {
			nir_def *number = e == 0 ? around[k].first : around[k].second;
			nir_def *middle = nir_fsub(b, nir_fmul(b, nir_fadd(b, nir_fadd(b, number, number), one), step), one);
			within[k][e] = nir_fmax(b, nir_fmin(b, middle, inner), nir_fneg(b, inner));
			past[k][e] = nir_fge(b, nir_fabs(b, middle), one);
		}
	}
	for (unsigned t = 0; t < 4; t++) {
		const unsigned e[2] = { t & 1, t >> 1 };
		/* Past both edges there is no pixel, and the face along x has the one that counts: it is this face, or past the first of the two edges,
		 * which is x's on the others */
		nir_def *over[2] = { nir_iand(b, past[0][e[0]], nir_inot(b, nir_iand(b, past[1][e[1]], along_x))),
				     nir_iand(b, past[1][e[1]], nir_inot(b, past[0][e[0]])) }, *to[2];
		nir_def *next = nir_ior(b, over[0], over[1]);
		for (unsigned k = 0; k < 2; k++)
			to[k] = nir_bcsel(b, over[k], nir_fsign(b, on[k]), within[k][e[k]]);
		nir_def *deep = nir_fmul(b, nir_fsign(b, face), nir_bcsel(b, next, inner, one));
		nir_def *parts[3] = { nir_bcsel(b, along_x, deep, to[0]),
				      nir_bcsel(b, along_x, to[0], nir_bcsel(b, along_y, deep, to[1])),
				      nir_bcsel(b, nir_ior(b, along_x, along_y), to[1], deep) };
		sum = joined(b, way, sum, read_pixel(b, tex, parts, 3, layer, level, NULL), weight_of(b, around, 2, t));
	}
	return sum;
}

/* To the nearest 1/256 of a pixel: 1/512 more, of which the unit cuts what is over. On each axis whose place is a number of the function's, so not on a cube's, whose place is a direction. The
 * 1/512 is of level 0's pixels, whichever level is looked at. On a smaller level it is less of a pixel there, and still far more than what a float is beside the middle; more of one than 1/512
 * would be wrong on the larger of two levels: the middle itself would have the next pixel in it. The nearest pixel without a mix is exact on both GPUs, and a sampler that has it for one of
 * its two filters stays as it is, as nobody knows here which of them it will be. */
static bool
place_nearest(nir_builder *b, const struct mixer *m, nir_tex_instr *tex)
{
	const unsigned filters = filters_of(m, tex->sampler_index), both = V3DC_MAG_MIXES | V3DC_MIN_MIXES;
	const int at = nir_tex_instr_src_index(tex, nir_tex_src_coord);
	if (at < 0 || (filters & both) != both || tex->sampler_dim == GLSL_SAMPLER_DIM_CUBE || nir_tex_instr_src_index(tex, nir_tex_src_texture_handle) >= 0)
		return false;
	b->cursor = nir_before_instr(&tex->instr);
	nir_def *const place = tex->src[at].src.ssa, *parts[4];
	const bool pixels = filters >> 2 == V3DC_IN_PIXELS >> 2;
	const unsigned axes = tex->coord_components - tex->is_array;
	for (unsigned k = 0; k < tex->coord_components; k++) {
		parts[k] = nir_channel(b, place, k);
		if (k < axes)
			parts[k] = nir_fadd(b, parts[k], pixels ? nir_imm_float(b, 1.0f / 512)
				: nir_load_uniform(b, 1, 32, nir_imm_int(b, 0), .base = 4 * (AIR_STEP_WORD + 3 * (int)tex->texture_index + (int)k), .range = 4, .dest_type = nir_type_float32));
	}
	nir_src_rewrite(&tex->src[at].src, nir_vec(b, parts, tex->coord_components));
	return true;
}

bool
is_step(nir_scalar s)
{
	s = nir_scalar_chase_movs(s);
	if (!nir_scalar_is_intrinsic(s) || nir_scalar_intrinsic_op(s) != nir_intrinsic_load_uniform)
		return false;
	const int word = nir_intrinsic_base(nir_def_as_intrinsic(s.def)) / 4 + (int)s.comp;
	return word >= AIR_STEP_WORD && word < AIR_STEP_WORD + 3 * AIR_TEXTURES;
}

static bool
mix(nir_builder *b, nir_tex_instr *tex, void *data)
{
	const struct mixer *m = data;
	if (tex->is_shadow || nir_alu_type_get_base_type(tex->dest_type) != nir_type_float || tex->texture_index >= AIR_TEXTURES
	    || !(m->how->textures >> tex->texture_index & 1) || tex->sampler_index >= AIR_NEAREST
	    || (tex->op != nir_texop_tex && tex->op != nir_texop_txb && tex->op != nir_texop_txl && tex->op != nir_texop_txd)
	    || filters_of(m, tex->sampler_index) == 0)
		return false;
	const enum v3dc_way way = way_of(m, tex);
	const bool cubic = way == V3DC_WAY_CUBIC;
	if (way == V3DC_WAY_MIX && (m->how->unit >> tex->texture_index & 1))
		return place_nearest(b, m, tex); /* the texture unit does it, from there */
	b->cursor = nir_before_instr(&tex->instr);
	struct smooth how = smooth_of(b, m, tex->sampler_index);
	if (cubic)
		how.mag = how.min = true;       /* one of the two is enough */
	nir_def *coord = source_of(tex, nir_tex_src_coord), *layer = tex->is_array ? nir_channel(b, coord, tex->coord_components - 1) : NULL;
	nir_def *place = nir_trim_vector(b, coord, tex->coord_components - tex->is_array), *offset = source_of(tex, nir_tex_src_offset);
	const unsigned axes = place->num_components;

	/* the level, as the sampler limits it; its whole number, how far to the next, and which of the two filters */
	nir_def *level = NULL, *next = NULL, *between = NULL, *mixes = nir_imm_bool(b, how.mag);
	if (!how.pixels && (how.levels || how.mag != how.min)) {
		nir_def *asked = nir_fadd(b, level_asked(b, tex, place, axes), how.bias), *least = source_of(tex, nir_tex_src_min_lod);
		asked = nir_fmin(b, nir_fmax(b, least != NULL ? nir_fmax(b, asked, least) : asked, how.least), how.greatest);
		if (how.levels) {
			nir_tex_instr *levels = beside(b, tex, nir_texop_query_levels, 0);
			asked = nir_fmin(b, asked, nir_i2f32(b, nir_iadd_imm(b, put(b, levels, 1), -1)));
		}
		asked = nir_fmul_imm(b, nir_ffloor(b, nir_fmul_imm(b, asked, 64)), 1.0 / 64);
		if (how.mag != how.min)
			mixes = how.min ? nir_fgt_imm(b, asked, 0) : nir_fle_imm(b, asked, 0);
		if (cubic && how.between) {
			level = nir_ffloor(b, asked);
		} else if (how.between) {
			level = nir_ffloor(b, asked);
			between = nir_fsub(b, asked, level);
			nir_def *other = nir_fneu_imm(b, between, 0);   /* as in two_around() */
			next = nir_fadd(b, level, nir_b2f32(b, other));
			between = nir_bcsel(b, other, between, nir_imm_float(b, 0.5f));
		} else if (how.levels) {
			level = nir_fceil(b, nir_fadd_imm(b, asked, -0.5));
		}
	}
	nir_def *of[2] = { NULL, NULL };
	for (unsigned k = 0; k < (next != NULL ? 2 : 1); k++) {
		nir_def *at = k == 0 ? level : next;
		if (!how.mag && !how.min) {             /* the nearest pixel of two levels */
			nir_def *parts[3];
			for (unsigned c = 0; c < axes; c++)
				parts[c] = nir_channel(b, place, c);
			of[k] = read_pixel(b, tex, parts, axes, layer, at, offset);
		} else if (cubic) {
			of[k] = mix_cubic(b, tex, place, layer, at, how.pixels);
		} else if (tex->sampler_dim == GLSL_SAMPLER_DIM_CUBE) {
			of[k] = mix_cube(b, way, tex, place, layer, at, mixes);
		} else {
			of[k] = mix_flat(b, way, tex, place, layer, at, mixes, how.pixels, m->function->textures_line >> tex->texture_index & 1 ? 2 : 0);
		}
	}
	nir_def *whole = of[0];
	if (of[1] != NULL)
		whole = joined(b, way, joined(b, way, NULL, of[0], nir_fsub_imm(b, 1, between)), of[1], between);
	if (cubic && (m->how->to_one >> tex->texture_index & 1))
		whole = nir_fsat(b, whole);
	else if (cubic && (m->how->to_either_one >> tex->texture_index & 1))
		whole = nir_fmax(b, nir_fmin(b, whole, nir_imm_float(b, 1)), nir_imm_float(b, -1));
	nir_def_replace(&tex->def, whole);
	return true;
}

void
mix_floats(nir_shader *s, const struct air_function *function, const struct v3dc_mixing *how)
{
	if (how->textures == 0)
		return;
	struct mixer m = { .function = function, .how = how };
	NIR_PASS(_, s, nir_shader_tex_pass, mix, nir_metadata_control_flow, &m);
	NIR_PASS(_, s, nir_lower_alu_to_scalar, NULL, NULL);
	NIR_PASS(_, s, nir_opt_dce);            /* channels that nobody reads */
}
