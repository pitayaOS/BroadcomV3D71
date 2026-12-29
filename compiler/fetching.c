// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* fetching.c: which of a vertex function's attributes the GPU fetches, and which its program reads from the vertex buffers itself.
 *
 * V3D hands a vertex program 16 attributes at most, and Metal's vertex functions name them by numbers from 0 to 30. A function that uses no more
 * than 16 gets all of them from the GPU, whatever their numbers. One that uses more gets the 16 with the lowest numbers, a position among them in
 * all likelihood, which the program that sorts the triangles needs; the others its program loads as a kernel does with its [[stage_in]]: fetched() in air.c.
 *
 * And which vertex it is that a program is run for. A fragment function may ask where in its triangle it is ([[barycentric_coord]]). V3D does not tell
 * it, so the vertex function says of each vertex which corner it is, and the GPU makes the place of that as of any value handed on. But a vertex that
 * two triangles share is another corner of each, and the GPU runs the program for it once. So the draw's vertices are drawn as if none was shared,
 * three for each triangle without indices, and the program finds out which one of the draw's each of them is: out of the index buffer, which it reads
 * itself, and by the order of a strip. Its attributes are then fetched by that number, which the GPU does not know, and so by the program. */
#include "util/bitscan.h"
#include "air_inside.h"

enum { BY_NOTHING, BY_VERTEX, BY_INSTANCE };    /* MTLStepFunction */

/* The attributes among the arguments that the function uses, a bit for each of Metal's numbers. What is out of their range is argument()'s to refuse. */
static uint32_t
attributes_used(LLVMValueRef *arguments, unsigned count)
{
	uint32_t used = 0;
	for (unsigned k = 0; k < count; k++) {
		LLVMValueRef list[64];
		const unsigned n = operands(arguments[k], list, 64);
		if (n < 2 || strcmp(string_of(list[1]), "air.vertex_input") != 0 || has(list, n, "air.arg_unused"))
			continue;
		const int at = after(list, n, "air.location_index");
		used |= at >= 0 && at < AIR_PLACES ? 1u << at : 0;
	}
	return used;
}

void
share_out_attributes(struct translator *t, LLVMValueRef *arguments, unsigned count)
{
	const uint32_t used = attributes_used(arguments, count);
	const bool unshared = (t->thrown & AIR_UNSHARED) != 0;
	/* where all of them are places that the GPU has, they stay where they are, and the programs are what they always were */
	const bool moved = used >> AIR_GPU_ATTRIBUTES != 0 || unshared;
	unsigned next = 0;
	for (unsigned k = 0; k < AIR_PLACES; k++)
		t->slots[k] = k < AIR_GPU_ATTRIBUTES && !moved ? (uint8_t)k : AIR_FETCHED;
	for (uint32_t rest = moved ? used : 0; rest != 0;) {
		const unsigned at = u_bit_scan(&rest);
		/* (the GPU counts instances as ever) */
		if (next < AIR_GPU_ATTRIBUTES && (!unshared || t->patch->fetches[at].step == BY_INSTANCE)) {
			t->slots[at] = (uint8_t)next;
			t->out->attribute_places[next++] = (uint8_t)at;
		} else {
			t->out->fetched |= 1u << at;
		}
	}
}

/* The element of an attribute that belongs to a vertex, as the GPU would have it. NULL after fail(). */
nir_def *
element_of_vertex(struct translator *t, const struct air_fetch *f)
{
	nir_builder *b = &t->b;
	switch (f->format != AIR_ANY_FORMAT ? f->step : BY_VERTEX) {
	case BY_NOTHING: return nir_imm_int(b, 0);
	case BY_VERTEX: return t->vertex_number ?: nir_load_vertex_id(b);
	case BY_INSTANCE: {
		/* one for so many instances, counted from the draw's first, whose own number is added undivided */
		nir_def *instance = nir_load_instance_id(b);
		return nir_iadd(b, f->rate > 1 ? nir_udiv_imm(b, instance, f->rate) : instance, nir_load_base_instance(b));
	}
	}
	fail(t, "an attribute of a vertex that steps by something else than vertices and instances");
	return NULL;
}

/* Which vertex of the draw's the GPU's `k`th is, if it draws them unshared: `corner` of a primitive of `each` */
static nir_def *
unshared_vertex(nir_builder *b, nir_def *k, nir_def *primitive, nir_def *corner, unsigned each)
{
	nir_def *how = of_the_draw(b, AIR_UNSHARED_WORD);
	/* A strip has a triangle for each of its vertices but two. Every second one has its last two corners the other way round, for all of them to face
	 * the same way: that is Metal's order of the three numbers too, as an M4 Max shows. */
	nir_def *step = corner;
	if (each == 3)
		step = nir_bcsel(b, nir_iand(b, nir_ine_imm(b, nir_iand_imm(b, primitive, 1), 0), nir_ine_imm(b, corner, 0)), nir_isub(b, nir_imm_int(b, 3), corner), corner);
	nir_def *element = nir_bcsel(b, nir_ine_imm(b, nir_iand_imm(b, how, AIR_UNSHARED_STRIP), 0), nir_iadd(b, primitive, step), k);
	/* The index at that place, of 2 or 4 bytes, out of the word that it is in. Without indices the address is that of some word, for nothing. */
	nir_def *bytes = nir_udiv_imm(b, how, AIR_UNSHARED_BYTES);
	nir_def *at = nir_iadd(b, of_the_draw(b, AIR_PATCH_INDICES_WORD), nir_imul(b, element, bytes));
	nir_def *word = nir_load_global(b, 1, 32, nir_iand_imm(b, at, ~3u), .access = ACCESS_NON_WRITEABLE, .align_mul = 4, .align_offset = 0);
	nir_def *half = nir_iand_imm(b, nir_ushr(b, word, nir_ishl_imm(b, nir_iand_imm(b, at, 2), 3)), 0xffff);
	nir_def *index = nir_bcsel(b, nir_ieq_imm(b, bytes, 4), word, nir_bcsel(b, nir_ieq_imm(b, bytes, 2), half, element));
	return nir_iadd(b, index, of_the_draw(b, AIR_BASE_VERTEX_WORD));
}

void
find_corner(struct translator *t)
{
	nir_builder *b = &t->b;
	const unsigned each = t->thrown & AIR_IN_POINTS ? 1 : t->thrown & AIR_IN_LINES ? 2 : 3;
	nir_def *k = nir_load_vertex_id(b), *corner;
	if (t->thrown & AIR_UNSHARED) {
		nir_def *primitive = nir_udiv_imm(b, k, each);
		corner = nir_isub(b, k, nir_imul_imm(b, primitive, each));
		t->vertex_number = unshared_vertex(b, k, primitive, corner, each);
	} else {
		/* a list without indices, whose vertices nobody shares: they are counted from the draw's first */
		corner = nir_umod_imm(b, nir_isub(b, k, of_the_draw(b, AIR_BASE_VERTEX_WORD)), each);
	}
	/* Both kinds, as the vertex function does not know which the fragment function takes. Beside 63 values of its own there is room for one: that is the
	 * usual kind, and a fragment function that takes the other says that it is not handed on. */
	static const char *const names[2] = { AIR_CORNER_NAME, AIR_LINEAR_CORNER_NAME };
	for (unsigned way = 0; way < 2 && (way == 0 || t->out->link.count < AIR_NAMES); way++) {
		const int place = linked(t, names[way]);
		if (t->failed)
			return;
		t->corners[way] = nir_create_variable_with_location(b->shader, nir_var_shader_out, place, glsl_vec_type(2));
	}
	t->corner = nir_vec2(b, nir_b2f32(b, nir_ieq_imm(b, corner, 0)), nir_b2f32(b, nir_ieq_imm(b, corner, 1)));
}

void
hand_on_corner(struct translator *t)
{
	for (unsigned way = 0; way < 2 && t->corners[way] != NULL; way++)
		nir_store_var(&t->b, t->corners[way], t->corner, 3);
}

nir_def *
place_in_primitive(struct translator *t, LLVMValueRef *list, unsigned n, LLVMTypeRef type)
{
	nir_builder *b = &t->b;
	const unsigned count = components_of(type);
	if (!is_float(type) || bits_of(type) != 32 || count > 3) {
		fail(t, "a place in the triangle ([[barycentric_coord]]) of a type that is not written");
		return NULL;
	}
	if ((t->thrown & AIR_CORNERS) == 0) {
		fail(t, "[[barycentric_coord]] in a pipeline for patches, whose triangles the vertex function does not know");
		return NULL;
	}
	const bool linear = has(list, n, "air.no_perspective");
	const int at = linked(t, linear ? AIR_LINEAR_CORNER_NAME : AIR_CORNER_NAME);
	if (at < 0)
		return NULL;
	nir_variable *place = nir_create_variable_with_location(b->shader, nir_var_shader_in, at, glsl_vec_type(2));
	place->data.interpolation = linear ? INTERP_MODE_NOPERSPECTIVE : INTERP_MODE_SMOOTH;
	place->data.centroid = has(list, n, "air.centroid");
	place->data.sample = has(list, n, "air.sample");
	b->shader->info.fs.uses_sample_shading |= place->data.sample;
	nir_def *two = nir_load_var(b, place);
	/* they add up to 1. Of a line the third is 0, and of a point the second too. */
	return count < 3 ? nir_trim_vector(b, two, count)
		: nir_vec3(b, nir_channel(b, two, 0), nir_channel(b, two, 1),
			   nir_fsub(b, nir_fsub_imm(b, 1.0, nir_channel(b, two, 0)), nir_channel(b, two, 1)));
}
