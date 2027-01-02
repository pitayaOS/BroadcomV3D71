// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* mesh.c: mesh and object functions.
 *
 * Both kinds of function become compute programs. An object function writes its payload and how many mesh threadgroups it wants into memory. A mesh
 * function writes into a slot of memory for each of its threadgroups (where these are: V3DC_MESH_ADDRESS):
 *     word 0          how many primitives (whoever starts the job has put 0 there)
 *     from byte 16    the indices, a byte each, `corners` for each primitive
 *     from .vertices  a record for each vertex: the position, what is handed on, clip distances, a point's size
 *     from .primitives a record for each primitive: what is handed on, and whether it is culled, its layer, viewport and number
 * All parts are words, and no vector goes over a multiple of 16 bytes, which the GPU's memory unit cannot do (nir_to_vir.c, mem_vectorize_callback).
 * The vertex program that fetches them again is not made of the function's code but of its metadata alone: instance = slot, vertex = corner. */
#include "air_inside.h"

enum { MOST_MEMBERS = 40, HEAD = 16, MOST_VERTICES = 256, MOST_PRIMITIVES = 1024, MOST_CLIPS = 8, MOST_OF_A_PAYLOAD = 16384 };

enum member_kind { DATA, POSITION, CLIP, POINT_SIZE, CULLED, LAYER, VIEWPORT, NUMBER };
struct member {
	enum member_kind kind;
	unsigned at, parts;             /* bytes into the record, and words */
	unsigned number;                /* DATA: what the function's calls name it by. Metal's compiler leaves members out, and their numbers with them */
	const char *name;               /* DATA: as the fragment function has it */
};
struct mesh_shape {
	unsigned vertices, primitives, corners; /* at most; and 1, 2 or 3 */
	unsigned vertex_count, primitive_count; /* members */
	struct member vertex[MOST_MEMBERS], primitive[MOST_MEMBERS];
	unsigned vertex_bytes, primitive_bytes, vertices_at, primitives_at, bytes;
};

static nir_def *
number(struct translator *t, LLVMValueRef v)
{
	struct value *value = get(t, v);
	if (value->kind != PLAIN) {
		fail(t, "a structure or a pointer where a number has to be");
		return nir_undef(&t->b, 1, 32);
	}
	return value->def->bit_size == 1 ? nir_b2i32(&t->b, value->def) : value->def;
}

static unsigned
members(struct translator *t, LLVMValueRef node, struct member *to, unsigned *bytes)
{
	static const struct { const char *word; enum member_kind kind; } kinds[] = {
		{ "air.mesh_vertex_data", DATA }, { "air.mesh_primitive_data", DATA }, { "air.position", POSITION }, { "air.clip_distance", CLIP },
		{ "air.point_size", POINT_SIZE }, { "air.primitive_culled", CULLED }, { "air.render_target_array_index", LAYER },
		{ "air.viewport_array_index", VIEWPORT }, { "air.primitive_id", NUMBER },
	};
	LLVMValueRef lines[MOST_MEMBERS], words[16];
	const unsigned count = operands(node, lines, MOST_MEMBERS);
	unsigned at = 0;
	*bytes = 0;
	if (count == 0 && node != NULL && LLVMIsAMDNode(node) != NULL && LLVMGetMDNodeNumOperands(node) != 0)
		fail(t, "a mesh with more than %u members for each vertex or primitive", MOST_MEMBERS);
	for (unsigned k = 0; k < count && !t->failed; k++) {
		const unsigned n = operands(lines[k], words, 16);
		unsigned kind = 0;
		while (kind < ARRAY_SIZE(kinds) && (n == 0 || strcmp(string_of(words[0]), kinds[kind].word) != 0))
			kind++;
		if (kind == ARRAY_SIZE(kinds)) {
			fail(t, "a mesh with a member of the kind %s", n != 0 ? string_of(words[0]) : "nothing");
			break;
		}
		struct member *m = &to[k];
		*m = (struct member){ .kind = kinds[kind].kind, .parts = 1 };
		if (m->kind == POSITION)
			m->parts = 4;
		if (m->kind == CLIP)
			m->parts = MAX2(after(words, n, "air.clip_distance_array_size"), 1);
		if (m->kind == DATA) {
			unsigned length = 0;
			m->number = (unsigned)LLVMConstIntGetZExtValue(words[1]);
			m->name = ralloc_strdup(t->b.shader, string_of(words[2]));
			for (unsigned i = 3; i + 1 < n; i++) {
				if (strcmp(string_of(words[i]), "air.arg_type_name") != 0)
					continue;
				const char *type = LLVMGetMDString(words[i + 1], &length);
				const char last = length != 0 ? type[length - 1] : '1';
				m->parts = last >= '2' && last <= '4' ? last - '0' : 1;
			}
		}
		if (m->parts > (m->kind == CLIP ? MOST_CLIPS : 4)) {
			fail(t, "a mesh with %u distances from planes for each vertex", m->parts);
			break;
		}
		const unsigned align = m->kind == CLIP ? 4 : m->parts == 3 ? 16 : 4 * m->parts;
		at = (at + align - 1) / align * align;
		m->at = at;
		at += 4 * m->parts;
	}
	*bytes = (at + 15) / 16 * 16;
	return count;
}

/* NULL without a failure: the function exports no mesh, and nothing is drawn (Metal's specification, 5.1.8). What it writes into buffers counts */
static struct mesh_shape *
shape_of(struct translator *t, LLVMValueRef *arguments, unsigned count)
{
	LLVMValueRef list[16], said[8];
	for (unsigned k = 0; k < count; k++) {
		const unsigned n = operands(arguments[k], list, 16);
		if (n < 3 || strcmp(string_of(list[1]), "air.mesh") != 0)
			continue;
		if (operands(list[2], said, 8) < 6) {
			fail(t, "a mesh function that does not say what its mesh is");
			break;
		}
		struct mesh_shape *s = rzalloc(t->b.shader, struct mesh_shape);
		const char *topology = string_of(said[5]);
		s->vertices = MAX2(LLVMConstIntGetZExtValue(said[3]), 1);
		s->primitives = MAX2(LLVMConstIntGetZExtValue(said[4]), 1);
		if (s->vertices > MOST_VERTICES || s->primitives > MOST_PRIMITIVES) {
			fail(t, "a mesh of %u vertices and %u primitives", s->vertices, s->primitives);
			break;
		}
		s->corners = strcmp(topology, "air.triangle") == 0 ? 3 : strcmp(topology, "air.line") == 0 ? 2 : 1;
		s->vertex_count = members(t, said[1], s->vertex, &s->vertex_bytes);
		s->primitive_count = members(t, said[2], s->primitive, &s->primitive_bytes);
		s->vertices_at = HEAD + (s->primitives * s->corners + 15) / 16 * 16;
		s->primitives_at = s->vertices_at + s->vertices * s->vertex_bytes;
		s->bytes = s->primitives_at + s->primitives * s->primitive_bytes;
		return s;
	}
	return NULL;
}

/* ---- the two kinds of compute programs */

static nir_def *
own_group(struct translator *t)
{
	nir_builder *b = &t->b;
	nir_def *at = nir_iadd(b, nir_load_workgroup_id(b), nir_load_base_workgroup_id(b, 32)), *all = nir_load_num_workgroups(b);
	nir_def *row = nir_iadd(b, nir_channel(b, at, 1), nir_imul(b, nir_channel(b, at, 2), nir_channel(b, all, 1)));
	return nir_iadd(b, nir_channel(b, at, 0), nir_imul(b, row, nir_channel(b, all, 0)));
}

/* The address of a part of the draw's memory: V3DC_MESH_GRIDS and so on */
static nir_def *
part_of_job(struct translator *t, unsigned part)
{
	return of_the_draw(&t->b, AIR_MESH_WORD + part);
}

static nir_def *
words_at(struct translator *t, unsigned part, nir_def *at, unsigned n, unsigned align_mul, unsigned align_offset)
{
	return nir_load_global(&t->b, n, 32, nir_iadd(&t->b, part_of_job(t, part), at), .align_mul = align_mul, .align_offset = align_offset,
			       .access = ACCESS_CAN_REORDER | ACCESS_NON_WRITEABLE);
}

/* Before the arguments: which group this is of its grid, and where its things are */
void
mesh_begins(struct translator *t, bool mesh, LLVMValueRef *arguments, unsigned count)
{
	nir_builder *b = &t->b;
	t->group = own_group(t);
	t->payload_of = t->group;
	if (!mesh)
		return;
	t->mesh = shape_of(t, arguments, count);
	if (t->mesh != NULL && !t->failed)
		t->out->mesh = (struct air_mesh){ .bytes = t->mesh->bytes, .vertices = t->mesh->vertices, .primitives = t->mesh->primitives, .corners = t->mesh->corners };
	if (t->failed || !t->kernel->after_objects)
		return;
	/* the group's record says which object group wants it, and as which one of its grid, whose size that one has said */
	nir_def *record = words_at(t, V3DC_MESH_RECORDS, nir_imul_imm(b, t->group, 8), 2, 8, 0);
	t->payload_of = nir_channel(b, record, 0);
	nir_def *index = nir_channel(b, record, 1);
	t->mesh_grid = words_at(t, V3DC_MESH_GRIDS, nir_imul_imm(b, t->payload_of, 16), 3, 16, 0);
	nir_def *x = nir_channel(b, t->mesh_grid, 0), *y = nir_channel(b, t->mesh_grid, 1), *row = nir_udiv(b, index, x);
	t->mesh_place = nir_vec3(b, nir_umod(b, index, x), nir_umod(b, row, y), nir_udiv(b, row, y));
}

/* What kernel_place() gives for a mesh function whose groups an object function has asked for: NULL for all else */
nir_def *
mesh_place(struct translator *t, const char *kind)
{
	nir_builder *b = &t->b;
	if (t->mesh_grid == NULL)
		return NULL;
	if (strcmp(kind, "air.threadgroup_position_in_grid") == 0)
		return t->mesh_place;
	if (strcmp(kind, "air.threadgroups_per_grid") == 0)
		return t->mesh_grid;
	if (strcmp(kind, "air.threads_per_grid") == 0)
		return nir_imul(b, t->mesh_grid, nir_load_workgroup_size(b));
	if (strcmp(kind, "air.thread_position_in_grid") == 0)
		return nir_iadd(b, nir_imul(b, t->mesh_place, nir_load_workgroup_size(b)), nir_load_local_invocation_id(b));
	return NULL;
}

bool
mesh_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n)
{
	nir_builder *b = &t->b;
	const bool payload = strcmp(kind, "air.payload") == 0;
	if (t->kernel != NULL && strncmp(kind, "air.amplification_", 18) == 0) {
		/* each view of a draw has a dispatch of its own */
		if (t->group == NULL)
			return false;
		set(t, parameter, plain(t, of_the_draw(b, strcmp(kind, "air.amplification_count") == 0 ? AIR_MESH_VIEWS_WORD : AIR_MESH_VIEW_WORD)));
		return true;
	}
	if (t->group == NULL || (!payload && strcmp(kind, "air.mesh") != 0 && strcmp(kind, "air.mesh_grid_properties") != 0))
		return false;
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = POINTER;
	value->space = DEVICE_SPACE;
	value->address = part_of_job(t, payload ? V3DC_MESH_PAYLOADS : V3DC_MESH_SLOTS); /* (the calls do not look at a mesh's) */
	value->def = nir_imm_int(b, 0);
	if (payload) {
		const int bytes = after(list, n, "air.arg_type_size");
		if (bytes <= 0 || bytes > MOST_OF_A_PAYLOAD) {
			fail(t, "a payload of %d bytes", bytes);
			return true;
		}
		const unsigned room = t->kernel != NULL && t->kernel->payload_bytes != 0 ? t->kernel->payload_bytes : (unsigned)bytes;
		if (room < (unsigned)bytes || room > MOST_OF_A_PAYLOAD) {
			fail(t, "a payload of %d bytes in a pipeline with %u for it", bytes, room);
			return true;
		}
		value->def = nir_imul_imm(b, t->payload_of, (room + 15) / 16 * 16);
		t->out->mesh.payload = (uint32_t)bytes;
	}
	set(t, parameter, value);
	return true;
}

static void
put(struct translator *t, unsigned part, nir_def *at, unsigned more, nir_def *value)
{
	nir_builder *b = &t->b;
	for (unsigned k = 0; k < value->num_components; k++)
		nir_store_global(b, nir_channel(b, value, k), nir_iadd_imm(b, nir_iadd(b, part_of_job(t, part), at), more + 4 * k), .align_mul = 16,
				 .align_offset = (more + 4 * k) % 16, .write_mask = 1);
}

/* A number of a vertex, a primitive or an index: one that the mesh does not have must not write over another group's */
static nir_def *
within(struct translator *t, LLVMValueRef v, unsigned count)
{
	return nir_umin(&t->b, number(t, v), nir_imm_int(&t->b, (int)count - 1));
}

bool
mesh_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	if (t->group == NULL || strncmp(name, "air.set_", 8) != 0 || strstr(name, "_mesh") == NULL)
		return false;
	if (strcmp(name, "air.set_threadgroups_per_grid_mesh_properties") == 0) {
		write_begins(t);
		put(t, V3DC_MESH_GRIDS, nir_imul_imm(b, t->group, 16), 0, number(t, LLVMGetOperand(i, 1)));
		write_ends(t);
		return true;
	}
	const struct mesh_shape *s = t->mesh;
	if (s == NULL) {
		fail(t, "a call of %s outside of a mesh function", name);
		return true;
	}
	static const struct { const char *name; enum member_kind kind; bool primitive, which; } sets[] = {
		{ "air.set_position_mesh", POSITION, false, false }, { "air.set_vertex_data_mesh.", DATA, false, true },
		{ "air.set_clip_distance_mesh", CLIP, false, true }, { "air.set_point_size_mesh", POINT_SIZE, false, false },
		{ "air.set_primitive_data_mesh.", DATA, true, true }, { "air.set_primitive_culled_mesh", CULLED, true, false },
		{ "air.set_render_target_array_index_mesh", LAYER, true, false }, { "air.set_viewport_array_index_mesh", VIEWPORT, true, false },
		{ "air.set_primitive_id_mesh", NUMBER, true, false },
	};
	nir_def *slot = nir_imul_imm(b, t->group, s->bytes);
	write_begins(t);
	if (strcmp(name, "air.set_primitive_count_mesh") == 0) {
		put(t, V3DC_MESH_SLOTS, slot, 0, within(t, LLVMGetOperand(i, 1), s->primitives + 1));
	} else if (strncmp(name, "air.set_index_mesh", 18) == 0 || strncmp(name, "air.set_indices_mesh.", 21) == 0) {
		nir_def *first = number(t, LLVMGetOperand(i, 1)), *indices = number(t, LLVMGetOperand(i, 2));
		for (unsigned k = 0; k < indices->num_components; k++) {
			nir_def *at = nir_umin(b, nir_iadd_imm(b, first, k), nir_imm_int(b, (int)(s->primitives * s->corners) - 1));
			nir_store_global(b, nir_u2u8(b, nir_channel(b, indices, k)), nir_iadd_imm(b, nir_iadd(b, part_of_job(t, V3DC_MESH_SLOTS), nir_iadd(b, slot, at)), HEAD),
					 .align_mul = 1, .align_offset = 0, .write_mask = 1);
		}
	} else {
		unsigned k = 0;
		while (k < ARRAY_SIZE(sets) && strncmp(name, sets[k].name, strlen(sets[k].name)) != 0)
			k++;
		if (k == ARRAY_SIZE(sets) || n < (sets[k].which ? 4u : 3u)) {
			fail(t, "a call of %s", name);
			return true;
		}
		const bool primitive = sets[k].primitive;
		LLVMValueRef said = sets[k].which ? LLVMGetOperand(i, 1) : NULL;
		if (said != NULL && !LLVMIsAConstantInt(said)) {
			fail(t, "a call of %s for a member that is chosen while running", name);
			return true;
		}
		const unsigned which = said != NULL ? (unsigned)LLVMConstIntGetZExtValue(said) : 0, more = sets[k].kind == CLIP ? 4 * which : 0;
		const struct member *m = NULL, *all = primitive ? s->primitive : s->vertex;
		for (unsigned j = 0; j < (primitive ? s->primitive_count : s->vertex_count) && m == NULL; j++) {
			if (all[j].kind == sets[k].kind && (sets[k].kind != DATA || all[j].number == which))
				m = &all[j];
		}
		nir_def *element = within(t, LLVMGetOperand(i, sets[k].which ? 2 : 1), primitive ? s->primitives : s->vertices);
		nir_def *value = number(t, LLVMGetOperand(i, sets[k].which ? 3 : 2));
		if (m == NULL || value->bit_size != 32 || value->num_components > m->parts) {
			fail(t, "a call of %s for something that the mesh does not have", name);
			return true;
		}
		nir_def *record = nir_iadd(b, slot, nir_imul_imm(b, element, primitive ? s->primitive_bytes : s->vertex_bytes));
		put(t, V3DC_MESH_SLOTS, record, (primitive ? s->primitives_at : s->vertices_at) + m->at + more, value);
	}
	write_ends(t);
	return true;
}

/* ---- the vertex program */

static nir_variable *
handed(struct translator *t, const char *name, unsigned parts)
{
	const int at = linked(t, name);
	return at < 0 ? NULL : nir_create_variable_with_location(t->b.shader, nir_var_shader_out, at, glsl_vec_type(parts));
}

void
mesh_fetch(struct translator *t, LLVMValueRef *arguments, unsigned count)
{
	nir_builder *b = &t->b;
	const struct mesh_shape *s = shape_of(t, arguments, count);
	if (s == NULL && !t->failed)
		fail(t, "a mesh function without a mesh, of which nothing is drawn");
	if (t->failed)
		return;
	if ((t->thrown & AIR_CORNERS) != 0) { /* (its primitives are lists without indices, as those programs have them) */
		find_corner(t);
		if (t->failed)
			return;
		hand_on_corner(t);
	}
	nir_def *slot = nir_imul_imm(b, nir_iadd(b, nir_load_instance_id(b), nir_load_base_instance(b)), s->bytes);
	nir_def *corner = nir_load_vertex_id(b), *primitive = nir_udiv_imm(b, corner, s->corners);
	nir_def *byte = nir_iadd_imm(b, nir_iadd(b, slot, corner), HEAD);
	nir_def *index = words_at(t, V3DC_MESH_SLOTS, nir_iand_imm(b, byte, ~3), 1, 4, 0);
	index = nir_iand_imm(b, nir_ushr(b, index, nir_ishl_imm(b, nir_iand_imm(b, byte, 3), 3)), 0xff);
	index = nir_umin(b, index, nir_imm_int(b, (int)s->vertices - 1));
	nir_def *records[2] = { nir_iadd_imm(b, nir_iadd(b, slot, nir_imul_imm(b, index, s->vertex_bytes)), s->vertices_at),
				nir_iadd_imm(b, nir_iadd(b, slot, nir_imul_imm(b, primitive, s->primitive_bytes)), s->primitives_at) };
	nir_def *position = NULL, *away = nir_imm_false(b), *layer = NULL, *viewport = NULL, *own = primitive;
	for (unsigned side = 0; side < 2; side++) {
		const struct member *all = side == 0 ? s->vertex : s->primitive;
		for (unsigned k = 0; k < (side == 0 ? s->vertex_count : s->primitive_count) && !t->failed; k++) {
			const struct member *m = &all[k];
			nir_def *parts[8];
			for (unsigned c = 0; c < m->parts && c < 8; c++)
				parts[c] = words_at(t, V3DC_MESH_SLOTS, nir_iadd_imm(b, records[side], m->at + 4 * c), 1, 16, (m->at + 4 * c) % 16);
			nir_def *value = m->parts <= 4 ? nir_vec(b, parts, m->parts) : NULL;
			switch (m->kind) {
			case POSITION: position = value; break;
			case CULLED: away = nir_ior(b, away, nir_ine_imm(b, value, 0)); break;
			case LAYER: layer = value; break;
			case VIEWPORT: viewport = value; break;
			case NUMBER: own = value; break;
			case CLIP:
				for (unsigned c = 0; c < m->parts; c++) {
					char name[AIR_NAME];
					snprintf(name, sizeof(name), AIR_CLIP_NAME "%u", c);
					nir_variable *to = handed(t, name, 1);
					if (to != NULL)
						nir_store_var(b, to, parts[c], 1);
				}
				break;
			case POINT_SIZE:
				nir_store_var(b, nir_create_variable_with_location(b->shader, nir_var_shader_out, VARYING_SLOT_PSIZ, glsl_float_type()),
					      nir_fmin_imm(b, value, 511), 1);
				break;
			case DATA: {
				nir_variable *to = handed(t, m->name, m->parts);
				if (to != NULL) {
					nir_store_var(b, to, value, nir_component_mask(m->parts));
					t->out->link.flat[to->data.location - VARYING_SLOT_VAR0] = side == 1;
				}
				break;
			}
			}
		}
	}
	static const char *const names[3] = { "air.render_target_array_index", "air.viewport_array_index", AIR_PRIMITIVE_NAME };
	nir_def *const more[3] = { layer, viewport, own };
	for (unsigned k = 0; k < 3 && !t->failed; k++) {
		nir_variable *to = more[k] != NULL ? handed(t, names[k], 1) : NULL;
		if (to != NULL)
			nir_store_var(b, to, more[k], 1);
	}
	if (t->thrown & AIR_OTHER_LAYERS)
		away = nir_ior(b, away, of_another(b, layer, AIR_LAYER_WORD));
	if (t->thrown & AIR_OTHER_VIEWPORTS)
		away = nir_ior(b, away, of_another(b, viewport, AIR_VIEWPORT_WORD));
	if (position == NULL || t->failed) {
		fail(t, "a mesh without a position");
		return;
	}
	nir_store_var(b, nir_create_variable_with_location(b->shader, nir_var_shader_out, VARYING_SLOT_POS, glsl_vec4_type()),
		      nir_bcsel(b, away, nir_imm_vec4(b, 1024, 1024, 0, 1), position), 15);
}
