// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* exact.c: where a function calculates with the numbers of a texture.
 *
 * The texture unit gives a colour in 16-bit floats, two channels to a word, or in 32-bit ones, a word for each. The first is less to fetch, and has 11 digits: 128/255 comes as
 * 0.50195, and int(v * 255) is 127 then, not 128. Metal's function that says texture2d<float> gets all digits on Apple's GPUs.
 *
 * So a texture that is read as `float` gives 32 bits where the function does something with its numbers in which the missing digits come to light: makes whole numbers of them,
 * compares them, puts them into memory, takes them for a place in another texture, raises them to a power. Where they only go to a pixel, there is nothing to see: a colour as it is,
 * mixed with others, times an opacity, is wrong by a sixteenth of a step of 8 bits at most, and such textures keep the shorter way. A texture read as `half` always does: it has
 * no more digits on Apple's GPUs either.
 *
 * What the error is worth is followed along with each number. A product has the same share of error as its factors. A sum may have more, for its parts can cancel each other
 * out: what a sum is multiplied with afterwards, or its parts before, may make the error GREATEST_GAIN times as great, which is a quarter of a step. */
#include "compiler/nir/nir_builder.h"
#include "util/format/u_format.h"
#include "util/format_srgb.h"
#include "util/half_float.h"
#include "util/hash_table.h"
#include "exact.h"

#define GREATEST_GAIN 4.0f

/* What a value has to do with textures; the greater one of two is what comes of both */
enum kind {
	NOTHING,
	COLOUR,                         /* a texture's number as it came, or one of several */
	PRODUCT,                        /* or a sum of such that all have one sign: its share of error is no greater than theirs */
	SUM,                            /* whose parts can cancel each other out */
};

struct part {
	uint32_t units;                 /* the textures it is made of */
	enum kind kind;
	float gain;                     /* by how much the greatest of its parts was multiplied, with numbers that are known */
	bool below;                     /* it is seen to be less than 0, or may be */
};

struct exact {
	struct part *parts;             /* for each value of the function, and after them for each of its own arrays: all that was put there */
	unsigned values, own;
	struct hash_table *arrays;      /* which number an array has, and one more */
	uint32_t whole, precise, found;
	bool more;
};

static struct part
both(struct part a, struct part b)
{
	return (struct part){ a.units | b.units, MAX2(a.kind, b.kind), MAX2(a.gain, b.gain), a.below || b.below };
}

/* This is where the missing digits would be seen */
static void
calculated(struct exact *e, struct part p)
{
	e->found |= p.units;
}

static struct part
of(const struct exact *e, const nir_alu_instr *alu, unsigned k)
{
	return e->parts[alu->src[k].src.ssa->index];
}

/* The greatest number, without its sign, of a source that is known; 1 of others: a share, an opacity, a weight */
static float
size_of(const nir_alu_instr *alu, unsigned k)
{
	if (!nir_src_is_const(alu->src[k].src) || nir_src_bit_size(alu->src[k].src) != 32)
		return 1;
	float most = 0;
	for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, k); c++)
		most = MAX2(most, fabsf((float)nir_src_comp_as_float(alu->src[k].src, alu->src[k].swizzle[c])));
	return most;
}

/* Whether a source that no texture is a part of may be less than 0: 1 for one that is seen to be, -1 where nothing is seen */
static int
below(const nir_alu_instr *alu, unsigned k)
{
	const nir_scalar s = nir_scalar_chase_movs(nir_get_scalar(alu->src[k].src.ssa, alu->src[k].swizzle[0]));
	if (nir_src_is_const(alu->src[k].src) && nir_src_bit_size(alu->src[k].src) == 32) {
		for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, k); c++)
			if (nir_src_comp_as_float(alu->src[k].src, alu->src[k].swizzle[c]) < 0)
				return 1;
		return 0;
	}
	return nir_scalar_is_alu(s) && nir_scalar_alu_op(s) == nir_op_fneg ? 1 : -1;
}

/* (a weight is taken for one that is not less than 0, unless it is seen to be) */
static struct part
product(const struct exact *e, const nir_alu_instr *alu, unsigned a, unsigned b)
{
	const struct part first = of(e, alu, a), second = of(e, alu, b);
	struct part p = both(first, second);
	if (p.kind == NOTHING)
		return p;
	p.gain *= size_of(alu, a) * size_of(alu, b);
	p.kind = MAX2(p.kind, PRODUCT);
	p.below |= (first.kind == NOTHING && below(alu, a) == 1) || (second.kind == NOTHING && below(alu, b) == 1);
	return p;
}

/* `other`: a part that no texture has to do with may be less than 0 */
static struct part
sum(struct part a, struct part b, bool other)
{
	struct part p = both(a, b);
	p.kind = p.kind == NOTHING ? NOTHING : p.below || other ? SUM : MAX2(p.kind, PRODUCT);
	return p;
}

/* A comparison of a number with the known one, which is at place `with` */
static bool
answer(nir_op op, unsigned with, float number, float known)
{
	const float first = with == 0 ? known : number, second = with == 0 ? number : known;
	return op == nir_op_flt ? first < second : op == nir_op_fge ? first >= second : op == nir_op_feq ? first == second : first != second;
}

/* Whether a comparison comes out the same with the shorter number, whichever colour a texture of 2 to 10 bits a channel holds, with a sign or without, or on sRGB's
 * curve. (Between the pixels, where a filter mixes them, any number may be.) Nothing but 0 is 0 in 16 bits, whatever it was multiplied with; everything else depends on
 * where the numbers lie. */
static bool
same_answer(const nir_alu_instr *alu, unsigned with, enum kind kind)
{
	static const uint16_t greatest[] = { 3, 15, 31, 63, 127, 255, 1023 };
	if (!nir_src_is_const(alu->src[with].src) || nir_src_bit_size(alu->src[with].src) != 32 || kind == SUM)
		return false;
	for (unsigned c = 0; c < nir_ssa_alu_instr_src_components(alu, with); c++) {
		const float known = (float)nir_src_comp_as_float(alu->src[with].src, alu->src[with].swizzle[c]);
		if (known != 0 && (kind != COLOUR || !(fabsf(known) <= 1)))
			return false;
		for (unsigned k = 0; k < ARRAY_SIZE(greatest); k++) {
			/* only those beside it can change sides */
			const int near = (int)(fabsf(known) * greatest[k]);
			for (int n = MAX2(near - 1, 0); n <= MIN2(near + 2, greatest[k]); n++) {
				const float whole = copysignf((float)n / greatest[k], known), half = _mesa_half_to_float(_mesa_float_to_half(whole));
				if (answer(alu->op, with, whole, known) != answer(alu->op, with, half, known))
					return false;
			}
		}
		for (unsigned n = 0; n < 256; n++) {
			const float whole = util_format_srgb_8unorm_to_linear_float((uint8_t)n), half = _mesa_half_to_float(_mesa_float_to_half(whole));
			if (answer(alu->op, with, whole, known) != answer(alu->op, with, half, known))
				return false;
		}
	}
	return true;
}

static struct part
part_of_alu(struct exact *e, const nir_alu_instr *alu)
{
	const unsigned inputs = nir_op_infos[alu->op].num_inputs;
	struct part p = { 0 };
	for (unsigned k = 0; k < inputs; k++)
		p = both(p, of(e, alu, k));
	if (p.kind == NOTHING)
		return p;
	switch (alu->op) {
	case nir_op_fneg:
		p.below = true;
		return p;
	case nir_op_fabs: case nir_op_fsat:
		p.below = false;
		return p;
	case nir_op_mov: case nir_op_fmin: case nir_op_fmax: case nir_op_f2f32:
		return p;
	case nir_op_bcsel:
		return both(of(e, alu, 1), of(e, alu, 2)); /* (a truth is none of the parts) */
	case nir_op_fmul:
		return product(e, alu, 0, 1);
	case nir_op_fdiv:
		if (of(e, alu, 1).kind == SUM)
			break;
		p.gain /= MIN2(size_of(alu, 1), 1);
		p.kind = MAX2(p.kind, PRODUCT);
		p.below |= (of(e, alu, 0).kind == NOTHING && below(alu, 0) == 1) || (of(e, alu, 1).kind == NOTHING && below(alu, 1) == 1);
		return p;
	case nir_op_ffma:
		return sum(product(e, alu, 0, 1), of(e, alu, 2), (of(e, alu, 2).kind == NOTHING && below(alu, 2) != 0)
			   || (of(e, alu, 0).kind == NOTHING && of(e, alu, 1).kind == NOTHING));
	case nir_op_fadd:
		return sum(of(e, alu, 0), of(e, alu, 1), (of(e, alu, 0).kind == NOTHING && below(alu, 0) != 0) || (of(e, alu, 1).kind == NOTHING && below(alu, 1) != 0));
	case nir_op_fsub:
		return sum(p, p, true);
	case nir_op_flrp:               /* so much of the one and the rest of the other */
		p.kind = MAX2(p.kind, PRODUCT);
		return p;
	case nir_op_fdot2: case nir_op_fdot3: case nir_op_fdot4:
		return sum(product(e, alu, 0, 1), (struct part){ 0 }, false);
	case nir_op_frcp: case nir_op_fsqrt: case nir_op_frsq:
		if (p.kind != SUM)
			return (struct part){ p.units, PRODUCT, p.gain, p.below };
		break;
	case nir_op_fsign:
		if (p.kind != SUM)
			return (struct part){ 0 };
		break;
	case nir_op_flt: case nir_op_fge: case nir_op_feq: case nir_op_fneu:
		if (same_answer(alu, 0, p.kind) || same_answer(alu, 1, p.kind))
			return (struct part){ 0 };
		break;
	case nir_op_f2f16: case nir_op_f2f16_rtne:
		/* what the function itself makes a half of: just what the texture unit gives */
		if (p.kind == COLOUR)
			return (struct part){ 0 };
		return p;
	case nir_op_u2u16: case nir_op_u2u32:
		if (nir_def_instr(alu->src[0].src.ssa)->type == nir_instr_type_alu)
			return p;       /* the bits of a half on their way (air.c: short_float_bits()) */
		break;
	default:
		if (nir_op_is_vec(alu->op))
			return p;
		break;
	}
	calculated(e, p);
	return (struct part){ 0 };
}

/* What goes to a pixel, one with so many digits as 16-bit floats have or with more */
static void
shown(struct exact *e, struct part p, bool precise)
{
	if (precise || (p.kind == SUM && !(p.gain <= GREATEST_GAIN)))
		calculated(e, p);
}

/* What was put into the function's own array that a load or a store has the address of; NULL: into something else */
static struct part *
kept_in(const struct exact *e, nir_src address)
{
	const nir_deref_instr *deref = nir_src_as_deref(address);
	const nir_variable *variable = deref != NULL ? nir_deref_instr_get_variable(deref) : NULL;
	const struct hash_entry *found = variable != NULL ? _mesa_hash_table_search(e->arrays, variable) : NULL;
	return found != NULL ? &e->parts[e->values + (uintptr_t)found->data - 1] : NULL;
}

/* Adds to what is known of a value. True: that was news */
static bool
grows(struct part *had, struct part p)
{
	const struct part now = both(*had, p);
	const bool more = now.units != had->units || now.kind != had->kind || now.below != had->below || now.gain > had->gain;
	*had = now;
	return more;
}

static struct part
part_of_intrinsic(struct exact *e, const nir_intrinsic_instr *i)
{
	int colour = -1;
	bool precise = false;
	if (i->intrinsic == nir_intrinsic_store_output) {
		const unsigned location = nir_intrinsic_io_semantics(i).location;
		if (location >= FRAG_RESULT_DATA0 && location <= FRAG_RESULT_DATA7) {
			colour = 0;
			precise = (e->precise >> (location - FRAG_RESULT_DATA0) & 1) != 0;
		}
	} else if (i->intrinsic == nir_intrinsic_image_store) {
		const enum pipe_format format = nir_intrinsic_format(i);
		const unsigned bits = format != PIPE_FORMAT_NONE ? util_format_get_component_bits(format, UTIL_FORMAT_COLORSPACE_RGB, 0) : 32;
		colour = 3;
		precise = bits > 16 || (bits == 16 && !util_format_is_float(format));
	}
	if (i->intrinsic == nir_intrinsic_load_deref || i->intrinsic == nir_intrinsic_store_deref) {
		struct part *kept = kept_in(e, i->src[0]);
		if (kept != NULL && i->intrinsic == nir_intrinsic_load_deref)
			return *kept;
		if (kept != NULL) {
			e->more |= grows(kept, e->parts[i->src[1].ssa->index]);
			return (struct part){ 0 };
		}
	}
	/* by an address that has been chosen, or as a whole: that may be any of the arrays */
	if (nir_intrinsic_infos[i->intrinsic].num_srcs != 0 && nir_def_instr(i->src[0].ssa)->type == nir_instr_type_deref)
		for (unsigned k = 0; k < e->own; k++)
			calculated(e, e->parts[e->values + k]);
	for (unsigned k = 0; k < nir_intrinsic_infos[i->intrinsic].num_srcs; k++) {
		const struct part p = e->parts[i->src[k].ssa->index];
		if (p.kind != NOTHING && (int)k == colour)
			shown(e, p, precise);
		else if (p.kind != NOTHING)
			calculated(e, p);
	}
	/* a pixel of a texture that the function writes as well */
	if (i->intrinsic == nir_intrinsic_image_load && nir_src_is_const(i->src[0]) && nir_src_as_uint(i->src[0]) < 32 && (e->whole & 1u << nir_src_as_uint(i->src[0])) != 0)
		return (struct part){ 1u << nir_src_as_uint(i->src[0]), COLOUR, 1 };
	return (struct part){ 0 };
}

static struct part
part_of(struct exact *e, nir_instr *instr)
{
	struct part p = { 0 };
	switch (instr->type) {
	case nir_instr_type_alu:
		return part_of_alu(e, nir_instr_as_alu(instr));
	case nir_instr_type_phi:
		nir_foreach_phi_src(from, nir_instr_as_phi(instr))
			p = both(p, e->parts[from->src.ssa->index]);
		return p;
	case nir_instr_type_intrinsic:
		return part_of_intrinsic(e, nir_instr_as_intrinsic(instr));
	case nir_instr_type_tex: {
		const nir_tex_instr *tex = nir_instr_as_tex(instr);
		for (unsigned k = 0; k < tex->num_srcs; k++)
			calculated(e, e->parts[tex->src[k].src.ssa->index]);
		if (tex->is_shadow || tex->dest_type != nir_type_float32 || tex->backend_flags >= 32 || (e->whole & 1u << tex->backend_flags) == 0)
			return p;
		switch (tex->op) {
		case nir_texop_tex: case nir_texop_txb: case nir_texop_txl: case nir_texop_txd: case nir_texop_txf: case nir_texop_txf_ms: case nir_texop_tg4:
			return (struct part){ 1u << tex->backend_flags, COLOUR, 1 };
		default:
			return p;
		}
	}
	default:
		return p;
	}
}

static bool
is_nothing(nir_src *source, void *data)
{
	const struct exact *e = data;
	return e->parts[source->ssa->index].kind == NOTHING;
}

uint32_t
exact_units(nir_shader *s, uint32_t whole, uint32_t precise)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	if (whole == 0)
		return 0;
	nir_index_ssa_defs(impl);
	unsigned arrays = 0;
	struct exact e = { .values = impl->ssa_alloc, .arrays = _mesa_pointer_hash_table_create(NULL), .whole = whole, .precise = precise, .more = true };
	nir_foreach_function_temp_variable(variable, impl)
		_mesa_hash_table_insert(e.arrays, variable, (void *)(uintptr_t)++arrays);
	e.parts = calloc(e.values + arrays + 1, sizeof(*e.parts));
	e.own = arrays;
	if (e.parts == NULL) {
		_mesa_hash_table_destroy(e.arrays, NULL);
		return whole;
	}
	/* A part only ever becomes more; but one that a loop makes a little greater each time would go on and on: after so many rounds it is calculated with */
	unsigned rounds = 0;
	for (; e.more && rounds < 64; rounds++) {
		e.more = false;
		nir_foreach_block(block, impl) {
			nir_foreach_instr(instr, block) {
				const struct part p = part_of(&e, instr);
				nir_def *def = nir_instr_def(instr);
				if (def == NULL) {
					/* an address of a variable, a jump and the like: nothing hides there, or it counts */
					if (instr->type != nir_instr_type_intrinsic && !nir_foreach_src(instr, is_nothing, &e))
						e.found = whole;
					continue;
				}
				e.more |= grows(&e.parts[def->index], p);
			}
		}
	}
	free(e.parts);
	_mesa_hash_table_destroy(e.arrays, NULL);
	return e.more ? whole : e.found;
}

static bool
is_loaded_whole(nir_builder *b, nir_intrinsic_instr *i, void *data)
{
	const uint32_t units = *(const uint32_t *)data;
	if (i->intrinsic != nir_intrinsic_image_load || !nir_src_is_const(i->src[0]) || nir_src_as_uint(i->src[0]) >= 32 || (units & 1u << nir_src_as_uint(i->src[0])) == 0
	    || (!util_format_is_unorm(nir_intrinsic_format(i)) && !util_format_is_snorm(nir_intrinsic_format(i))))
		return false;
	nir_intrinsic_set_format(i, PIPE_FORMAT_NONE);
	return true;
}

void
exact_images(nir_shader *s, uint32_t units)
{
	nir_shader_intrinsics_pass(s, is_loaded_whole, nir_metadata_all, &units);
}
