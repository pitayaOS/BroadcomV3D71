// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/*
 * links.c
 *
 * OpenCL kernels with more arguments than Metal has places for. Metal has 31 for buffers, and an argument of OpenCL's that is a number takes one too. Apple's converter
 * leaves such a kernel as it is, with places beyond 30, and says beside it how the driver's compiler is to lay out the arguments:
 *
 *   BINDINGS {<function> {BUFFER(a):BUFFER(b),BUFFER(c);BUFFER(d):*BUFFER(e),*BUFFER(f);COMPLETE_BIND; } }
 *
 * At the function's place a there is now a structure of pointers, to what was at the places b and c, and at place d one that has the numbers themselves which were at e and f.
 * Textures and samplers go into such structures as well. Apple's renderer then fills them with an argument encoder and by the members' places, both of which it has from the
 * function's reflection. So where each member lies is the driver's own to say: one after the other, each at a multiple of its alignment, as in C.
 *
 * The text comes behind the function's bitcode, with its length and a mark (v3dc_with_layout()), so that whoever keeps, compares or names a function by its bytes has it too. Here
 * the function gets a new one around it, which takes the structures, finds the arguments in them and calls it; the list of arguments says what the new one takes. Nothing after
 * this knows of it: it is a function with argument buffers like others.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <llvm-c/BitReader.h>
#include "links.h"
#include "pipeline.h"
#include "room.h"

static const char mark[8] = "V3DLINKS";
enum { MOST_ARGUMENTS = 512, MOST_GROUPS = 8, MOST_WORDS = 64 };

void *
v3dc_with_layout(const void *bitcode, size_t bytes, const char *layout, size_t *length)
{
	if (!has_room()) {
		__block void *made;
		with_room(^{ made = v3dc_with_layout(bitcode, bytes, layout, length); });
		return made;
	}
	const uint32_t said = (uint32_t)strlen(layout);
	uint8_t *all = malloc(bytes + said + 4 + sizeof(mark));
	*length = 0;
	if (all == NULL)
		return NULL;
	memcpy(all, bitcode, bytes);
	memcpy(all + bytes, layout, said);
	memcpy(all + bytes + said, &said, 4);
	memcpy(all + bytes + said + 4, mark, sizeof(mark));
	*length = bytes + said + 4 + sizeof(mark);
	return all;
}

enum kind { A_BUFFER, A_TEXTURE, A_SAMPLER, KINDS };
struct member { enum kind kind; bool itself; unsigned index; };         /* `itself`: not a pointer to it */
struct group { unsigned at, first, count; };
struct layout {
	struct group groups[MOST_GROUPS];
	struct member members[MOST_ARGUMENTS];
	unsigned group_count, member_count;
};

/* BUFFER(3), *BUFFER(3), TEXTURE(3) or SAMPLER(3) */
static bool
read_member(const char **s, struct member *m)
{
	static const char *const words[KINDS] = { "BUFFER(", "TEXTURE(", "SAMPLER(" };
	m->itself = **s == '*';
	*s += m->itself;
	for (unsigned k = 0; k < KINDS; k++) {
		const size_t n = strlen(words[k]);
		if (strncmp(*s, words[k], n) != 0)
			continue;
		char *end = NULL;
		const unsigned long index = strtoul(*s + n, &end, 10);
		if (end == *s + n || *end != ')' || index >= MOST_ARGUMENTS || (m->itself && k != A_BUFFER))
			return false;
		m->kind = (enum kind)k;
		m->index = (unsigned)index;
		*s = end + 1;
		return true;
	}
	return false;
}

/* The part of the text that is for the function `name` */
static bool
read_layout(const char *text, const char *name, struct layout *l)
{
	char head[256];
	if (snprintf(head, sizeof(head), "{%s {", name) >= (int)sizeof(head))
		return false;
	const char *s = strstr(text, head);
	if (s == NULL)
		return false;
	s += strlen(head);
	for (;;) {
		s += strspn(s, " \n\t");
		if (strncmp(s, "COMPLETE_BIND", 13) == 0)
			return l->group_count != 0;
		struct member to;
		if (l->group_count == MOST_GROUPS || !read_member(&s, &to) || to.kind != A_BUFFER || to.itself || to.index >= 31 || *s++ != ':')
			return false;
		struct group *g = &l->groups[l->group_count++];
		*g = (struct group){ .at = to.index, .first = l->member_count };
		do {
			if (l->member_count == MOST_ARGUMENTS || !read_member(&s, &l->members[l->member_count]))
				return false;
			l->member_count++;
			g->count++;
		} while (*s++ == ',');
		if (s[-1] != ';')
			return false;
	}
}

static bool
is(LLVMValueRef v, const char *word)
{
	unsigned length = 0;
	const char *s = v != NULL && LLVMIsAMDString(v) ? LLVMGetMDString(v, &length) : NULL;
	return s != NULL && length == strlen(word) && memcmp(s, word, length) == 0;
}

static unsigned
list_of(LLVMValueRef node, LLVMValueRef *list, unsigned most)
{
	if (node == NULL || !LLVMIsAMDNode(node) || LLVMGetMDNodeNumOperands(node) > most)
		return 0;
	LLVMGetMDNodeOperands(node, list);
	return LLVMGetMDNodeNumOperands(node);
}

/* An argument as its description says: a list of words, some of them with a number or a text after them */
struct argument {
	LLVMValueRef words[MOST_WORDS];
	unsigned count, kind;           /* KINDS: none of the three */
	unsigned index, size, align;
	LLVMValueRef type, name;
};

static unsigned
number_after(const struct argument *a, const char *word, unsigned otherwise)
{
	for (unsigned i = 0; i + 1 < a->count; i++)
		if (is(a->words[i], word) && a->words[i + 1] != NULL && LLVMIsAConstantInt(a->words[i + 1]))
			return (unsigned)LLVMConstIntGetZExtValue(a->words[i + 1]);
	return otherwise;
}

static bool
read_argument(LLVMValueRef node, struct argument *a)
{
	*a = (struct argument){ .kind = KINDS };
	a->count = list_of(node, a->words, MOST_WORDS);
	if (a->count < 2)
		return false;
	const bool buffer = is(a->words[1], "air.buffer") || is(a->words[1], "air.constant") || is(a->words[1], "air.indirect_buffer");
	a->index = number_after(a, "air.location_index", ~0u);
	/* (threadgroup memory has places of its own) */
	if (a->index != ~0u && !(buffer && number_after(a, "air.address_space", 2) == 3))
		a->kind = buffer ? A_BUFFER : is(a->words[1], "air.texture") ? A_TEXTURE : is(a->words[1], "air.sampler") ? A_SAMPLER : KINDS;
	a->size = number_after(a, "air.arg_type_size", 0);
	a->align = number_after(a, "air.arg_type_align_size", 0);
	for (unsigned i = 0; i + 1 < a->count; i++) {
		a->type = is(a->words[i], "air.arg_type_name") ? a->words[i + 1] : a->type;
		a->name = is(a->words[i], "air.arg_name") ? a->words[i + 1] : a->name;
	}
	return true;
}

/* A description that is being written */
struct words { LLVMContextRef context; LLVMMetadataRef all[MOST_ARGUMENTS * 7]; size_t count; };

static void
word(struct words *w, const char *s)
{
	w->all[w->count++] = LLVMMDStringInContext2(w->context, s, strlen(s));
}

static void
number(struct words *w, unsigned v)
{
	w->all[w->count++] = LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(w->context), v, false));
}

static void
other(struct words *w, LLVMValueRef v)
{
	if (v != NULL)
		w->all[w->count++] = LLVMValueAsMetadata(v);
	else
		word(w, "");
}

/* OpenCL's images do not say what they hold ("texture2d<unknown, read>"). An argument's use tells, and a member of a structure has none that one could follow: so it is said here */
static void
say_what_it_holds(LLVMContextRef context, struct argument *a, LLVMValueRef parameter)
{
	unsigned length = 0;
	const char *type = a->kind == A_TEXTURE && a->type != NULL && LLVMIsAMDString(a->type) ? LLVMGetMDString(a->type, &length) : NULL;
	char old[128], known[160];
	if (type == NULL || length >= sizeof(old))
		return;
	memcpy(old, type, length);
	old[length] = 0;
	const char *unknown = strstr(old, "<unknown");
	if (unknown == NULL)
		return;
	const char *holds = holds_by_use(parameter, 0);
	snprintf(known, sizeof(known), "%.*s<%s%s", (int)(unknown - old), old, holds != NULL ? holds : "float", unknown + 8);
	LLVMValueRef now = LLVMMetadataAsValue(context, LLVMMDStringInContext2(context, known, strlen(known)));
	for (unsigned i = 0; i < a->count; i++)
		a->words[i] = a->words[i] == a->type ? now : a->words[i];
	a->type = now;
}

static LLVMMetadataRef
node_of(struct words *w)
{
	LLVMMetadataRef node = LLVMMDNodeInContext2(w->context, w->all, w->count);
	w->count = 0;
	return node;
}

/* The function's description again, with another number in the first place, which argument it is; and as a member of a structure with the number in it as its place */
static LLVMMetadataRef
renumbered(struct words *w, const struct argument *a, unsigned argument, bool member)
{
	number(w, argument);
	for (unsigned i = 1; i < a->count; i++) {
		if (member && i >= 2 && is(a->words[i - 1], "air.location_index"))
			number(w, argument);
		else
			other(w, a->words[i]);
	}
	return node_of(w);
}

static bool
lay_out(LLVMContextRef context, LLVMModuleRef module, const char *text)
{
	LLVMValueRef node = NULL, parts[8], *described = calloc(MOST_ARGUMENTS, sizeof(*described));
	struct layout *l = calloc(1, sizeof(*l));
	struct argument *arguments = calloc(MOST_ARGUMENTS, sizeof(*arguments));
	struct words *list = calloc(1, sizeof(*list)), *w = calloc(1, sizeof(*w)), *inside = calloc(1, sizeof(*inside));
	bool done = false;
	if (described == NULL || l == NULL || arguments == NULL || list == NULL || w == NULL || inside == NULL)
		goto end;
	list->context = w->context = inside->context = context;
	/* !air.kernel = !{!{ptr @function, !{}, !{arguments}, more}} */
	if (LLVMGetNamedMetadataNumOperands(module, "air.kernel") != 1)
		goto end;
	LLVMGetNamedMetadataOperands(module, "air.kernel", &node);
	if (list_of(node, parts, 8) < 3)
		goto end;
	LLVMValueRef function = parts[0];
	const unsigned count = list_of(parts[2], described, MOST_ARGUMENTS);
	size_t name_length = 0;
	const char *name = function != NULL && LLVMIsAFunction(function) ? LLVMGetValueName2(function, &name_length) : "";
	char *own_name = strndup(name, name_length);
	if (own_name == NULL || count == 0 || count != LLVMCountParams(function) || !read_layout(text, own_name, l)) {
		free(own_name);
		goto end;
	}
	int member_of[MOST_ARGUMENTS]; /* which of the layout's members an argument is, or -1 */
	bool right = true;
	for (unsigned i = 0; i < count; i++) {
		right = right && read_argument(described[i], &arguments[i]);
		member_of[i] = -1;
		for (unsigned m = 0; m < l->member_count && arguments[i].kind != KINDS; m++)
			if (l->members[m].kind == arguments[i].kind && l->members[m].index == arguments[i].index)
				member_of[i] = (int)m;
		if (right && member_of[i] >= 0)
			say_what_it_holds(context, &arguments[i], LLVMGetParam(function, i));
	}
	/* the new function: what is not in a structure in its order, then the structures */
	LLVMTypeRef types[MOST_ARGUMENTS + MOST_GROUPS], structure = LLVMPointerTypeInContext(context, 2);
	unsigned taken = 0, place_of[MOST_ARGUMENTS], offset_of[MOST_ARGUMENTS];
	for (unsigned i = 0; i < count; i++) {
		if (member_of[i] < 0) {
			place_of[i] = taken;
			types[taken] = LLVMTypeOf(LLVMGetParam(function, i));
			list->all[list->count++] = renumbered(w, &arguments[i], taken++, false);
		}
	}
	const unsigned first = taken;
	for (unsigned g = 0; g < l->group_count && right; g++) {
		const struct group *group = &l->groups[g];
		unsigned size = 0, align = 1;
		bool pointers = false;
		for (unsigned k = 0; k < group->count && right; k++) {
			const struct member *m = &l->members[group->first + k];
			unsigned i = 0;
			while (i < count && member_of[i] != (int)(group->first + k))
				i++;
			const struct argument *a = &arguments[i];
			/* (an argument that the function does not have; a number whose size is not said; a place in no memory) */
			if (i == count || (m->itself && (a->size == 0 || a->align == 0 || (a->align & (a->align - 1)) != 0))
			    || LLVMGetTypeKind(LLVMTypeOf(LLVMGetParam(function, i))) != LLVMPointerTypeKind) {
				right = false;
				break;
			}
			const unsigned bytes = m->itself ? a->size : 8, to = m->itself ? a->align : 8;
			size = (size + to - 1) / to * to;
			offset_of[i] = size;
			place_of[i] = first + g;
			number(inside, size);
			number(inside, bytes);
			number(inside, 0);
			other(inside, a->type);
			other(inside, a->name);
			if (!m->itself) {
				pointers = true;
				word(inside, "air.indirect_argument");
				inside->all[inside->count++] = renumbered(w, a, k, true);
			}
			size += bytes;
			align = to > align ? to : align;
		}
		size = (size + align - 1) / align * align;
		types[taken] = structure;
		LLVMMetadataRef members = node_of(inside);
		number(w, taken++);
		word(w, pointers ? "air.indirect_buffer" : "air.buffer");
		word(w, "air.buffer_size");
		number(w, size);
		word(w, "air.location_index");
		number(w, group->at);
		number(w, 1);
		word(w, "air.read");
		word(w, "air.address_space");
		number(w, 2);
		word(w, "air.struct_type_info");
		w->all[w->count++] = members;
		word(w, "air.arg_type_size");
		number(w, size);
		word(w, "air.arg_type_align_size");
		number(w, align);
		word(w, "air.arg_type_name");
		word(w, V3DC_LAID_OUT); /* (v3dc_description() describes the members of these) */
		word(w, "air.arg_name");
		word(w, pointers ? "pointers" : "numbers");
		list->all[list->count++] = node_of(w);
	}
	if (!right) {
		free(own_name);
		goto end;
	}
	LLVMSetValueName2(function, "linked", 6);
	LLVMTypeRef nothing = LLVMVoidTypeInContext(context), byte = LLVMInt8TypeInContext(context), word64 = LLVMInt64TypeInContext(context);
	LLVMValueRef outer = LLVMAddFunction(module, own_name, LLVMFunctionType(nothing, types, taken, false));
	LLVMBuilderRef b = LLVMCreateBuilderInContext(context);
	LLVMPositionBuilderAtEnd(b, LLVMAppendBasicBlockInContext(context, outer, "entry"));
	LLVMValueRef given[MOST_ARGUMENTS];
	for (unsigned i = 0; i < count; i++) {
		given[i] = LLVMGetParam(outer, place_of[i]);
		if (member_of[i] < 0)
			continue;
		LLVMTypeRef type = LLVMTypeOf(LLVMGetParam(function, i));
		LLVMValueRef at = LLVMConstInt(word64, offset_of[i], false);
		LLVMValueRef in = LLVMBuildInBoundsGEP2(b, byte, given[i], &at, 1, "");
		if (l->members[member_of[i]].itself) {
			given[i] = LLVMGetPointerAddressSpace(type) == 2 ? in : LLVMBuildAddrSpaceCast(b, in, type, "");
		} else {
			given[i] = LLVMBuildLoad2(b, type, in, "");
			LLVMSetAlignment(given[i], 8);
		}
	}
	LLVMValueRef call = LLVMBuildCall2(b, LLVMGlobalGetValueType(function), function, given, count, "");
	LLVMSetInstructionCallConv(call, LLVMGetFunctionCallConv(function));
	LLVMSetFunctionCallConv(outer, LLVMGetFunctionCallConv(function));
	LLVMBuildRetVoid(b);
	LLVMDisposeBuilder(b);
	LLVMReplaceMDNodeOperandWith(node, 0, LLVMValueAsMetadata(outer));
	LLVMReplaceMDNodeOperandWith(node, 2, node_of(list));
	free(own_name);
	done = true;
end:
	free(described);
	free(l);
	free(arguments);
	free(list);
	free(w);
	free(inside);
	return done;
}

bool
read_function(LLVMContextRef context, const void *bitcode, size_t bytes, LLVMModuleRef *module)
{
	const uint8_t *all = bitcode;
	char *text = NULL;
	if (bytes > 4 + sizeof(mark) && memcmp(all + bytes - sizeof(mark), mark, sizeof(mark)) == 0) {
		uint32_t said = 0;
		memcpy(&said, all + bytes - sizeof(mark) - 4, 4);
		if (said > bytes - sizeof(mark) - 4)
			return true;
		bytes -= said + 4 + sizeof(mark);
		text = strndup((const char *)all + bytes, said);
		if (text == NULL)
			return true;
	}
	LLVMMemoryBufferRef buffer = LLVMCreateMemoryBufferWithMemoryRangeCopy(bitcode, bytes, "air");
	bool unread = LLVMParseBitcodeInContext2(context, buffer, module) != 0;
	LLVMDisposeMemoryBuffer(buffer); /* (it is read as a whole) */
	if (!unread && text != NULL && !lay_out(context, *module, text)) {
		LLVMDisposeModule(*module);
		*module = NULL;
		unread = true;
	}
	free(text);
	return unread;
}
