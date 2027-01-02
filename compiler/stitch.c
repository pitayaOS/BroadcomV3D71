// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/*
 * stitch.c
 *
 * What a function made for stitching takes and gives. Metal asks the device's compiler for that when a program wants to know (Core Image
 * does, of each kernel that an app brings), and reads the answer in a form of its own: small numbers of 32 bits and names, one after the
 * other. The types come from the function's bitcode, where Metal's compiler wrote them down for whoever stitches (air.stitching_info).
 * And, of the same kind, what a kernel says of its threadgroups.
 */
#include <stdlib.h>
#include <string.h>
#include <llvm-c/Core.h>
#include "links.h"
#include "pipeline.h"
#include "room.h"

struct answer {
	uint8_t *bytes;
	size_t length, room;
	bool failed;                    /* no memory, or a type that is not known here: no answer is better than a wrong one */
};

static void
put(struct answer *a, const void *bytes, size_t length)
{
	if (a->failed)
		return;
	if (a->length + length > a->room) {
		const size_t room = (a->room + length) * 2;
		uint8_t *more = realloc(a->bytes, room);
		if (more == NULL) {
			a->failed = true;
			return;
		}
		a->bytes = more;
		a->room = room;
	}
	memcpy(a->bytes + a->length, bytes, length);
	a->length += length;
}

static void
number(struct answer *a, uint32_t value)
{
	put(a, &value, 4);
}

static void
text(struct answer *a, const char *s, unsigned length)
{
	put(a, s, length);
	put(a, "", 1);
}

/* The operands of a node of metadata; those beyond `most` are not looked at */
enum { MOST = 256 };

static unsigned
list_of(LLVMValueRef node, LLVMValueRef list[MOST])
{
	if (node == NULL || !LLVMIsAMDNode(node))
		return 0;
	const unsigned n = LLVMGetMDNodeNumOperands(node);
	if (n > MOST)
		return 0;
	LLVMGetMDNodeOperands(node, list);
	return n;
}

static bool
is(LLVMValueRef v, const char *word)
{
	unsigned length = 0;
	const char *s = v != NULL && LLVMIsAMDString(v) ? LLVMGetMDString(v, &length) : NULL;
	return s != NULL && length == strlen(word) && memcmp(s, word, length) == 0;
}

static uint32_t
whole(LLVMValueRef v)
{
	return v != NULL && LLVMIsAConstantInt(v) ? (uint32_t)LLVMConstIntGetZExtValue(v) : 0;
}

static void
name_of(struct answer *a, LLVMValueRef v)
{
	unsigned length = 0;
	const char *s = v != NULL && LLVMIsAMDString(v) ? LLVMGetMDString(v, &length) : NULL;
	text(a, s != NULL ? s : "", s != NULL ? length : 0);
}

/* A type in Metal's numbers (MTLDataType), and what Metal's form says beside: a number in each place that means nothing for the type is 0 */
enum { UNSAID = 0, STRUCT = 1, ARRAY = 2, TEXTURE = 58, SAMPLER = 59, POINTER = 60, VOID = 61, MATRIX = 136, VECTOR = 137 };
struct type {
	uint32_t kind, size, align, element, texture, inner, access, count;
	LLVMValueRef structure;         /* the node of the structure that the type is, points to or repeats */
};

static const struct { const char *name; uint32_t one, matrix; } simple[] = {
	{ "air.float_type", 3, 7 }, { "air.half_type", 16, 20 }, { "air.int_type", 29, 0 }, { "air.uint_type", 33, 0 }, { "air.short_type", 37, 0 },
	{ "air.ushort_type", 41, 0 }, { "air.char_type", 45, 0 }, { "air.uchar_type", 49, 0 }, { "air.bool_type", 53, 0 }, { "air.long_type", 81, 0 },
	{ "air.ulong_type", 85, 0 }, { "air.bfloat_type", 121, 0 },
};

static const struct { const char *name; uint32_t type; } textures[] = {
	{ "1d", 0 }, { "1d_array", 1 }, { "2d", 2 }, { "2d_array", 3 }, { "2d_ms", 4 }, { "cube", 5 }, { "cube_array", 6 }, { "3d", 7 },
	{ "2d_ms_array", 8 }, { "buffer_1d", 9 },
};

static uint32_t
address_space(LLVMValueRef qualifiers)
{
	LLVMValueRef all[MOST], one[MOST];
	const unsigned n = list_of(qualifiers, all);
	for (unsigned i = 0; i < n; i++)
		if (list_of(all[i], one) >= 2 && is(one[0], "air.address_space"))
			return whole(one[1]);
	return 0;
}

/* !{!"air.<kind>_type", size, alignment, qualifiers or null, what belongs to the kind} */
static bool
read_type(LLVMValueRef node, struct type *t)
{
	LLVMValueRef x[MOST];
	const unsigned n = list_of(node, x);
	memset(t, 0, sizeof(*t));
	if (n < 4)
		return false;
	t->size = whole(x[1]);
	t->align = whole(x[2]);
	for (unsigned i = 0; i < sizeof(simple) / sizeof(simple[0]); i++) {
		if (is(x[0], simple[i].name)) {
			t->kind = simple[i].one;
			return true;
		}
	}
	const bool matrix = is(x[0], "air.matrix_type");
	if (matrix || is(x[0], "air.vector_type") || is(x[0], "air.packed_vector_type")) {
		LLVMValueRef element[MOST];
		if (n < (matrix ? 7u : 6u) || list_of(x[4], element) < 1)
			return false;
		const uint32_t columns = whole(x[5]), rows = matrix ? whole(x[6]) : 2;
		if (columns < (matrix ? 2u : 1u) || columns > 4 || rows < 2 || rows > 4)
			return false;
		for (unsigned i = 0; i < sizeof(simple) / sizeof(simple[0]); i++) {
			if (is(element[0], simple[i].name) && (!matrix || simple[i].matrix != 0)) {
				t->kind = matrix ? simple[i].matrix + (columns - 2) * 3 + rows - 2 : simple[i].one + columns - 1;
				return true;
			}
		}
		return false;
	}
	if (is(x[0], "air.void_type")) {
		t->kind = VOID;
		return true;
	}
	if (is(x[0], "air.enum_type") || is(x[0], "air.array_of_type")) {
		memset(t, 0, sizeof(*t));       /* Metal says nothing of an enum, nor of an array<> */
		return true;
	}
	if (is(x[0], "air.array_type") && n >= 6) {
		struct type of;
		LLVMValueRef element[MOST];
		if (!read_type(x[4], &of) || list_of(x[4], element) < 1)
			return false;
		t->kind = ARRAY;
		t->element = is(element[0], "air.matrix_type") ? MATRIX
			: is(element[0], "air.vector_type") || is(element[0], "air.packed_vector_type") ? VECTOR : of.kind;
		t->count = whole(x[5]);
		return true;
	}
	if (is(x[0], "air.struct_type")) {
		t->kind = STRUCT;
		t->structure = node;
		return n >= 6;
	}
	if (is(x[0], "air.sampler_type")) {
		*t = (struct type){ .kind = SAMPLER };
		return true;
	}
	if ((is(x[0], "air.pointer_type") || is(x[0], "air.lvalue_reference_type")) && n >= 5) {
		LLVMValueRef target[MOST];
		struct type to;
		if (!read_type(x[4], &to) || list_of(x[4], target) < 4)
			return false;
		*t = (struct type){ .kind = POINTER, .size = to.size, .align = to.align, .element = to.kind, .inner = to.element,
				    .access = address_space(target[3]), .structure = to.kind == STRUCT ? to.structure : NULL };
		return to.kind != TEXTURE;
	}
	unsigned length = 0;
	const char *name = x[0] != NULL && LLVMIsAMDString(x[0]) ? LLVMGetMDString(x[0], &length) : "";
	const bool depth = length > 10 && memcmp(name, "air.depth_", 10) == 0;
	if ((depth || (length > 12 && memcmp(name, "air.texture_", 12) == 0)) && n >= 6) {
		const unsigned from = depth ? 10 : 12;
		static const char *const uses[] = { "sample", "read", "write", "read_write" }; /* sample and read are both reading */
		static const uint32_t accesses[] = { 0, 0, 2, 1 };
		struct type of;
		if (!read_type(x[4], &of))
			return false;
		for (unsigned i = 0; i < sizeof(textures) / sizeof(textures[0]); i++) {
			const size_t own = strlen(textures[i].name);
			if (length != from + own + 5 || memcmp(name + from, textures[i].name, own) != 0)
				continue;
			for (unsigned k = 0; k < 4; k++) {
				if (is(x[5], uses[k])) {
					*t = (struct type){ .kind = TEXTURE, .element = of.kind, .texture = textures[i].type | (depth ? 0x10000 : 0), .access = accesses[k] };
					return true;
				}
			}
		}
	}
	return false;
}

static void put_structure(struct answer *a, LLVMValueRef node, int depth);

static void
put_type(struct answer *a, LLVMValueRef node, int depth)
{
	struct type t;
	if (depth > 16 || !read_type(node, &t)) {
		a->failed = true;
		return;
	}
	const uint32_t words[8] = { t.kind, t.size, t.align, t.element, t.texture, t.inner, t.access, t.count };
	put(a, words, sizeof(words));
	if (t.structure != NULL)
		put_structure(a, t.structure, depth + 1);
}

/* The name, how many members, and of each its name, its place, the render target that it is for (none) and its type */
static void
put_structure(struct answer *a, LLVMValueRef node, int depth)
{
	LLVMValueRef x[MOST], members[MOST], field[MOST];
	if (list_of(node, x) < 6 || (LLVMIsAMDNode(x[5]) && LLVMGetMDNodeNumOperands(x[5]) > MOST)) {
		a->failed = true;
		return;
	}
	const unsigned n = list_of(x[5], members);
	name_of(a, x[4]);
	number(a, n);
	for (unsigned i = 0; i < n && !a->failed; i++) {
		if (list_of(members[i], field) < 5 || !is(field[0], "air.record_field")) {
			a->failed = true;
			return;
		}
		name_of(a, field[4]);
		number(a, whole(field[1]));
		number(a, UINT32_MAX);
		put_type(a, field[3], depth + 1);
	}
}

static void
place(struct answer *a, LLVMValueRef name)
{
	name_of(a, name);
	number(a, 0x14);                /* the kind of argument that alone is read here */
	number(a, 0);
	number(a, 0);
}

/* An argument without a place of its own (what is stitched has none), and the type out of !{!"air.stitching_type", type, functions} */
static void
put_argument(struct answer *a, LLVMValueRef name, LLVMValueRef stitching)
{
	LLVMValueRef x[MOST];
	if (list_of(stitching, x) < 2 || !is(x[0], "air.stitching_type")) {
		a->failed = true;
		return;
	}
	place(a, name);
	put_type(a, x[1], 0);
}

void *
v3dc_stitching(const void *bitcode, size_t bytes, size_t *length)
{
	if (!has_room()) {
		__block void *made;
		with_room(^{ made = v3dc_stitching(bitcode, bytes, length); });
		return made;
	}
	struct answer a = { 0 };
	*length = 0;
	LLVMContextRef context = LLVMContextCreate();
	LLVMModuleRef module = NULL;
	if (read_function(context, bitcode, bytes, &module)) {
		LLVMContextDispose(context);
		return NULL;
	}
	/* !air.visible = !{!{ptr @function, !{results}, !{arguments}, !{!"air.stitching_info", what it gives, arguments}}} */
	LLVMValueRef node = NULL, x[MOST], info[MOST], argument[MOST];
	unsigned n = 0, arguments = 0;
	if (LLVMGetNamedMetadataNumOperands(module, "air.visible") == 1) {
		LLVMGetNamedMetadataOperands(module, "air.visible", &node);
		n = list_of(node, x);
	}
	for (unsigned i = 1; i < n && arguments == 0; i++) {
		const unsigned m = list_of(x[i], info);
		if (m >= 2 && is(info[0], "air.stitching_info"))
			arguments = m - 1;
	}
	if (arguments != 0) {
		number(&a, 0);
		number(&a, 0);          /* where the arguments end, below */
		number(&a, arguments);
		for (unsigned i = 1; i < arguments; i++) {
			if (list_of(info[i + 1], argument) < 3 || !is(argument[0], "air.stitching_argument"))
				a.failed = true;
			else
				put_argument(&a, argument[2], argument[1]);
		}
		/* what the function gives comes last, without a name */
		if (info[1] != NULL) {
			put_argument(&a, NULL, info[1]);
		} else {
			const uint32_t nothing[8] = { VOID };
			place(&a, NULL);
			put(&a, nothing, sizeof(nothing));
		}
		const uint32_t end = (uint32_t)a.length;
		if (!a.failed)
			memcpy(a.bytes + 4, &end, 4);
		number(&a, UINT32_MAX);
	}
	LLVMDisposeModule(module);
	LLVMContextDispose(context);
	if (a.failed || arguments == 0) {
		free(a.bytes);
		return NULL;
	}
	*length = a.length;
	return a.bytes;
}

uint32_t
v3dc_most_threads(const void *bitcode, size_t bytes)
{
	if (!has_room()) {
		__block uint32_t made;
		with_room(^{ made = v3dc_most_threads(bitcode, bytes); });
		return made;
	}
	LLVMContextRef context = LLVMContextCreate();
	LLVMModuleRef module = NULL;
	uint32_t most = 0;
	if (!read_function(context, bitcode, bytes, &module)) {
		/* !air.kernel = !{!{ptr @function, !{}, !{arguments}, !{!"air.max_work_group_size", i32 64}}} */
		static const char *const entries[] = { "air.kernel", "air.mesh", "air.object" };
		LLVMValueRef node = NULL, x[MOST], said[MOST];
		unsigned n = 0;
		for (unsigned i = 0; i < 3 && n == 0; i++) {
			if (LLVMGetNamedMetadataNumOperands(module, entries[i]) == 1) {
				LLVMGetNamedMetadataOperands(module, entries[i], &node);
				n = list_of(node, x);
			}
		}
		for (unsigned i = 1; i < n; i++) {
			if (list_of(x[i], said) >= 2 && is(said[0], "air.max_work_group_size"))
				most = whole(said[1]);
		}
		LLVMDisposeModule(module);
	}
	LLVMContextDispose(context);
	return most;
}

bool
v3dc_mesh_says(const void *bitcode, size_t bytes, struct v3dc_mesh *mesh, uint32_t *most_groups)
{
	if (!has_room()) {
		__block bool made;
		with_room(^{ made = v3dc_mesh_says(bitcode, bytes, mesh, most_groups); });
		return made;
	}
	LLVMContextRef context = LLVMContextCreate();
	LLVMModuleRef module = NULL;
	unsigned n = 0;
	*mesh = (struct v3dc_mesh){ 0 };
	*most_groups = 0;
	if (!read_function(context, bitcode, bytes, &module)) {
		LLVMValueRef node = NULL, x[MOST], arguments[MOST], argument[MOST], said[MOST];
		for (unsigned i = 0; i < 2 && n == 0; i++) {
			const char *entry = i == 0 ? "air.mesh" : "air.object";
			if (LLVMGetNamedMetadataNumOperands(module, entry) == 1) {
				LLVMGetNamedMetadataOperands(module, entry, &node);
				n = list_of(node, x);
			}
		}
		const unsigned count = n > 2 ? list_of(x[2], arguments) : 0;
		for (unsigned i = 0; i < count; i++) {
			const unsigned words = list_of(arguments[i], argument);
			if (words > 2 && is(argument[1], "air.mesh") && list_of(argument[2], said) > 5) {
				/* !{!"air.mesh_type_info", !vertex, !primitive, i32 8, i32 6, !"air.triangle"} */
				mesh->vertices = whole(said[3]);
				mesh->primitives = whole(said[4]);
				mesh->corners = is(said[5], "air.triangle") ? 3 : is(said[5], "air.line") ? 2 : 1;
			}
			for (unsigned k = 2; k + 1 < words && is(argument[1], "air.payload"); k++) {
				if (is(argument[k], "air.arg_type_size"))
					mesh->payload = whole(argument[k + 1]);
			}
		}
		for (unsigned i = 3; i < n; i++) {
			if (list_of(x[i], said) >= 2 && is(said[0], "air.max_mesh_work_groups"))
				*most_groups = whole(said[1]);
		}
		LLVMDisposeModule(module);
	}
	LLVMContextDispose(context);
	return n > 2;
}

/* What patches a vertex function is for, V3DC_PATCH_..., and how many control points they have by its word (0: it does not say) */
uint32_t
v3dc_patches(const void *bitcode, size_t bytes, uint32_t *points)
{
	if (!has_room()) {
		__block uint32_t made;
		with_room(^{ made = v3dc_patches(bitcode, bytes, points); });
		return made;
	}
	LLVMContextRef context = LLVMContextCreate();
	LLVMModuleRef module = NULL;
	uint32_t kind = V3DC_PATCH_NONE;
	*points = 0;
	if (!read_function(context, bitcode, bytes, &module)) {
		/* !{ptr @function, !{results}, !{arguments}, !{!"air.patch", !"triangle", !"air.patch_control_point", i32 3}} */
		LLVMValueRef node = NULL, x[MOST], said[MOST];
		unsigned n = 0;
		if (LLVMGetNamedMetadataNumOperands(module, "air.vertex") == 1) {
			LLVMGetNamedMetadataOperands(module, "air.vertex", &node);
			n = list_of(node, x);
		}
		for (unsigned i = 3; i < n; i++) {
			const unsigned words = list_of(x[i], said);
			if (words >= 2 && is(said[0], "air.patch"))
				kind = is(said[1], "triangle") ? V3DC_PATCH_TRIANGLE : V3DC_PATCH_QUAD;
			if (words >= 4 && kind != V3DC_PATCH_NONE && is(said[2], "air.patch_control_point"))
				*points = whole(said[3]);
		}
		LLVMDisposeModule(module);
	}
	LLVMContextDispose(context);
	return kind;
}

/*
 * What a function takes, for Metal's reflection. Metal's compiler writes it into the libraries it makes, but not into those of OpenCL, and what
 * Apple's renderer for OpenGL and OpenCL makes a pipeline of is converted afterwards and takes more than its library's function. The form is a
 * FlatBuffer of the kind AIRR: a list of nodes, the function first, with the numbers of the nodes of its arguments. A structure's members are not
 * described, but for those that links.c makes, nor what the GPU itself gives a function.
 */
struct field { unsigned index; uint32_t value; LLVMValueRef text; };

static void
half(struct answer *a, uint32_t value)
{
	const uint16_t v = (uint16_t)value;
	put(a, &v, 2);
}

/* The number at `at`, written before what it points to: how far that is from it */
static void
point(struct answer *a, size_t at)
{
	const uint32_t far = (uint32_t)(a->length - at);
	if (!a->failed)
		memcpy(a->bytes + at, &far, 4);
}

static void
level(struct answer *a)
{
	while (!a->failed && a->length % 4 != 0)
		put(a, "", 1);
}

/* A table with a word for each field: its list of places first, the table after it, then the texts that its fields point to */
static void
table(struct answer *a, size_t pointer, const struct field *fields, unsigned count)
{
	unsigned most = 0;
	for (unsigned i = 0; i < count; i++)
		most = fields[i].index >= most ? fields[i].index + 1 : most;
	const unsigned places = 4 + 2 * most, before = places % 4;
	half(a, places);
	half(a, 4 + 4 * count);
	for (unsigned k = 0; k < most; k++) {
		unsigned place = 0;
		for (unsigned i = 0; i < count; i++)
			if (fields[i].index == k)
				place = 4 + 4 * i;
		half(a, place);
	}
	level(a);
	point(a, pointer);
	const size_t start = a->length;
	number(a, places + before);
	for (unsigned i = 0; i < count; i++)
		number(a, fields[i].value);
	for (unsigned i = 0; i < count; i++) {
		if (fields[i].text == NULL)
			continue;
		unsigned length = 0;
		const char *s = LLVMIsAMDString(fields[i].text) ? LLVMGetMDString(fields[i].text, &length) : "";
		point(a, start + 4 + 4 * i);
		number(a, length);
		text(a, s, length);
		level(a);
	}
}

/* Where a node begins: what it is, and a pointer to its table, which comes right after */
static size_t
node(struct answer *a, size_t pointer, uint32_t kind)
{
	half(a, 8);
	half(a, 12);
	half(a, 4);
	half(a, 8);
	point(a, pointer);
	number(a, 8);
	number(a, kind);
	const size_t at = a->length;
	number(a, 0);
	return at;
}

static LLVMValueRef
after_word(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned i = 0; i + 1 < n; i++)
		if (is(list[i], word))
			return list[i + 1];
	return NULL;
}

static bool
has(LLVMValueRef *list, unsigned n, const char *word)
{
	for (unsigned i = 0; i < n; i++)
		if (is(list[i], word))
			return true;
	return false;
}

enum { BUFFERS = 0x40000, SAMPLERS = 0x40001, TEXTURES = 0x40002, VALUES = 0x40003, INSIDE = 0 };

static uint32_t
bound(LLVMValueRef *list, unsigned n)
{
	if (n < 2 || after_word(list, n, "air.location_index") == NULL)
		return INSIDE;
	if (is(list[1], "air.buffer") || is(list[1], "air.indirect_buffer"))
		return BUFFERS;
	if (is(list[1], "air.constant"))
		return VALUES;          /* OpenCL's, given by value */
	return is(list[1], "air.texture") ? TEXTURES : is(list[1], "air.sampler") ? SAMPLERS : INSIDE;
}

/* What a structure of links.c has in it: for each member its place, its bytes, its type and its name, and "air.indirect_argument" with what it points to, or not */
static unsigned
members_of(LLVMValueRef *list, unsigned n, LLVMValueRef member[MOST][6])
{
	LLVMValueRef words[MOST * 7];
	LLVMValueRef node = after_word(list, n, "air.struct_type_info");
	if (!is(after_word(list, n, "air.arg_type_name"), V3DC_LAID_OUT) || node == NULL || !LLVMIsAMDNode(node) || LLVMGetMDNodeNumOperands(node) > MOST * 7)
		return 0;
	const unsigned all = LLVMGetMDNodeNumOperands(node);
	unsigned count = 0;
	LLVMGetMDNodeOperands(node, words);
	for (unsigned i = 0; i + 5 <= all && count < MOST; count++) {
		const bool points = i + 7 <= all && is(words[i + 5], "air.indirect_argument");
		for (unsigned k = 0; k < 5; k++)
			member[count][k] = words[i + k];
		member[count][5] = points ? words[i + 6] : NULL;
		i += points ? 7 : 5;
	}
	return count;
}

/* A structure's node: a table with the list of its members, each a table. `next`: the number of the first node for what they point to */
static void
structure(struct answer *a, size_t pointer, LLVMValueRef member[MOST][6], unsigned count, uint32_t next)
{
	const struct field all = { 0, 0, NULL };
	const size_t inner = node(a, pointer, 0x80001);
	table(a, inner, &all, 1);
	point(a, a->length - 4);
	number(a, count);
	const size_t list = a->length;
	for (unsigned i = 0; i < count; i++)
		number(a, 0);
	for (unsigned i = 0; i < count; i++) {
		struct field f[5];
		unsigned k = 0;
		if (whole(member[i][0]) != 0)
			f[k++] = (struct field){ 1, whole(member[i][0]), NULL };
		f[k++] = (struct field){ 2, whole(member[i][1]), NULL };
		f[k++] = (struct field){ 4, 0, member[i][3] };
		f[k++] = (struct field){ 5, 0, member[i][4] };
		if (member[i][5] != NULL)
			f[k++] = (struct field){ 7, next++, NULL };
		table(a, list + 4 * i, f, k);
	}
}

/* `inside`: the number of the node with its structure's members, or 0 */
static void
argument(struct answer *a, size_t pointer, LLVMValueRef *list, unsigned n, uint32_t inside)
{
	const uint32_t kind = bound(list, n), unused = has(list, n, "air.arg_unused");
	uint32_t index = 0, count = 1;
	for (unsigned i = 0; i + 2 < n; i++)
		if (is(list[i], "air.location_index")) {
			index = whole(list[i + 1]);
			count = whole(list[i + 2]);
			break;
		}
	uint32_t access = has(list, n, "air.read_write") ? 3 : has(list, n, "air.write") ? 2 : has(list, n, "air.sample") ? 4 : 1;
	LLVMValueRef name = after_word(list, n, "air.arg_name"), type = after_word(list, n, "air.arg_type_name");
	struct field f[12];
	unsigned k = 0;
	/* (0x40004: an argument buffer) */
	const size_t inner = node(a, pointer, inside != 0 && is(list[1], "air.indirect_buffer") ? 0x40004 : kind);
	if (kind == BUFFERS) {
		uint32_t space = whole(after_word(list, n, "air.address_space"));
		if (space == 2)
			access = 1;
		if (has(list, n, "air.buffer_size"))
			f[k++] = (struct field){ 1, whole(after_word(list, n, "air.buffer_size")), NULL };
		f[k++] = (struct field){ 2, index, NULL };
		f[k++] = (struct field){ 3, count, NULL };
		f[k++] = (struct field){ 4, access, NULL };
		f[k++] = (struct field){ 5, space != 0 ? space : 1, NULL };
		if (inside != 0)
			f[k++] = (struct field){ 6, inside, NULL };
		f[k++] = (struct field){ 8, whole(after_word(list, n, "air.arg_type_size")), NULL };
		f[k++] = (struct field){ 9, whole(after_word(list, n, "air.arg_type_align_size")), NULL };
		if (type != NULL)
			f[k++] = (struct field){ 10, 0, type };
		if (name != NULL)
			f[k++] = (struct field){ 11, 0, name };
		if (unused)
			f[k++] = (struct field){ 12, 1, NULL };
	} else if (kind == VALUES) {
		f[k++] = (struct field){ 1, index, NULL };
		f[k++] = (struct field){ 4, whole(after_word(list, n, "air.arg_type_size")), NULL };
		f[k++] = (struct field){ 5, whole(after_word(list, n, "air.arg_type_align_size")), NULL };
		if (type != NULL)
			f[k++] = (struct field){ 6, 0, type };
		if (name != NULL)
			f[k++] = (struct field){ 7, 0, name };
		if (unused)
			f[k++] = (struct field){ 8, 1, NULL };
	} else {
		const unsigned texture = kind == TEXTURES;
		f[k++] = (struct field){ 1, index, NULL };
		f[k++] = (struct field){ 2, count, NULL };
		if (texture)
			f[k++] = (struct field){ 3, access, NULL };
		if (unused)
			f[k++] = (struct field){ texture ? 7 : 5, 1, NULL };
		if (type != NULL)
			f[k++] = (struct field){ texture ? 5 : 3, 0, type };
		if (name != NULL)
			f[k++] = (struct field){ texture ? 6 : 4, 0, name };
	}
	table(a, inner, f, k);
}

void *
v3dc_description(const void *bitcode, size_t bytes, size_t *length)
{
	if (!has_room()) {
		__block void *made;
		with_room(^{ made = v3dc_description(bitcode, bytes, length); });
		return made;
	}
	static const struct { const char *name; uint32_t kind, list; } stages[] = { { "air.fragment", 1, 2 }, { "air.kernel", 2, 4 }, { "air.vertex", 3, 5 } };
	struct answer a = { .failed = false };
	LLVMContextRef context = LLVMContextCreate();
	LLVMModuleRef module = NULL;
	bool found = false;
	LLVMContextSetDiagnosticHandler(context, NULL, NULL);
	if (!read_function(context, bitcode, bytes, &module)) {
		for (unsigned s = 0; s < 3 && !found; s++) {
			LLVMValueRef function, parts[MOST], arguments[MOST], list[MOST];
			if (LLVMGetNamedMetadataNumOperands(module, stages[s].name) != 1)
				continue;
			LLVMGetNamedMetadataOperands(module, stages[s].name, &function);
			const unsigned p = list_of(function, parts);
			if (p < 3)
				continue;
			const unsigned n = list_of(parts[2], arguments);
			unsigned count = 0;
			for (unsigned i = 0; i < n; i++) {
				const unsigned words = list_of(arguments[i], list);
				if (bound(list, words) != INSIDE)
					arguments[count++] = arguments[i];
			}
			/* the structures' nodes come after the arguments', each before those of what its members point to */
			static __thread LLVMValueRef member[MOST][6];
			uint32_t more = 0;
			for (unsigned i = 0; i < count; i++) {
				const unsigned words = list_of(arguments[i], list), members = members_of(list, words, member);
				more += members != 0;
				for (unsigned m = 0; m < members; m++)
					more += member[m][5] != NULL;
			}
			found = true;
			number(&a, 0);
			put(&a, "AIRR", 4);
			/* the root: the form's version, the nodes, and which of them are functions of this stage */
			const unsigned places = 4 + 2 * (stages[s].list + 1);
			half(&a, places);
			half(&a, 24);
			for (unsigned k = 0; k <= stages[s].list; k++)
				half(&a, k == 0 ? 4 : k == 1 ? 16 : k == stages[s].list ? 20 : 0);
			level(&a);
			point(&a, 0);
			const size_t root = a.length;
			number(&a, places + places % 4);
			number(&a, 0);
			number(&a, 4);
			number(&a, 0);
			number(&a, 0);
			number(&a, 0);
			point(&a, root + 20);
			number(&a, 1);
			number(&a, 0);
			point(&a, root + 16);
			number(&a, count + 1 + more);
			const size_t nodes = a.length;
			for (unsigned i = 0; i <= count + more; i++)
				number(&a, 0);
			/* the function: its name and its arguments */
			const size_t inner = node(&a, nodes, stages[s].kind);
			size_t name_length = 0;
			LLVMValueRef value = NULL;
			const char *name = "";
			for (value = LLVMGetFirstFunction(module); value != NULL; value = LLVMGetNextFunction(value))
				if (LLVMIsAFunction(parts[0]) == value) {
					name = LLVMGetValueName2(value, &name_length);
					break;
				}
			const uint16_t head[6] = { 10, 12, 4, 0, 8, 0 };
			put(&a, head, sizeof(head));
			point(&a, inner);
			number(&a, 12);
			const size_t fields = a.length;
			number(&a, 0);
			number(&a, 0);
			point(&a, fields + 4);
			number(&a, count);
			for (unsigned i = 0; i < count; i++)
				number(&a, i + 1);
			point(&a, fields);
			number(&a, (uint32_t)name_length);
			text(&a, name, (unsigned)name_length);
			level(&a);
			uint32_t next = count + 1;
			for (unsigned i = 0; i < count; i++) {
				const unsigned words = list_of(arguments[i], list), members = members_of(list, words, member);
				argument(&a, nodes + 4 * (i + 1), list, words, members != 0 ? next : 0);
				if (members == 0)
					continue;
				structure(&a, nodes + 4 * next, member, members, next + 1);
				next++;
				for (unsigned m = 0; m < members; m++) {
					if (member[m][5] == NULL)
						continue;
					const unsigned said = list_of(member[m][5], list);
					argument(&a, nodes + 4 * next++, list, said, 0);
				}
			}
		}
	}
	if (module != NULL)
		LLVMDisposeModule(module);
	LLVMContextDispose(context);
	if (!found || a.failed) {
		free(a.bytes);
		return NULL;
	}
	*length = a.length;
	return a.bytes;
}
