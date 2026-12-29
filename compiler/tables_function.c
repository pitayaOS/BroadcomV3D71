// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* tables_function.c: tables of functions (visible_function_table), and calls of what is in them.
 *
 * V3D could jump to an address that a program has worked out, but Mesa's compiler has no functions: it puts them all into their caller. So a function in
 * a table is a number, the place of the function among those linked to the pipeline and one more, 0 for none; and a call by a table is a choice among
 * the linked functions of the type that the call has, each translated in the place of the call. Threads of one SIMD group may choose differently.
 *
 * A table is memory of the GPU's: how many places it has, three words of nothing, a word for each place, and one more word of 0, for a place past the
 * end. It is bound as a buffer is, or its address is in an argument buffer. */
#include "air_inside.h"

enum { TABLE_COUNT = 0, TABLE_FIRST = 16, MOST_IN_PLACE = 64 };

static nir_def *
word_at(struct translator *t, const struct value *table, nir_def *at)
{
	struct value from = *table;
	from.def = nir_iadd(&t->b, table->def, at);
	from.layout = NULL;
	return load(t, &from, LLVMInt32TypeInContext(LLVMGetModuleContext(t->module)));
}

bool
table_argument(struct translator *t, LLVMValueRef parameter, const char *kind, LLVMValueRef *list, unsigned n)
{
	if ((t->allowed & V3DC_FUNCTION_TABLES) == 0 || strcmp(kind, "air.visible_function_table") != 0)
		return false;
	const int at = after(list, n, "air.location_index");
	if (at < 0 || at >= 31) {
		fail(t, "a table of functions without a place");
		return true;
	}
	struct value *value = rzalloc(t->b.shader, struct value);
	value->kind = POINTER;
	value->buffer = (unsigned)at;
	value->space = CONSTANT_SPACE;
	value->def = nir_imm_int(&t->b, 0);
	set(t, parameter, value);
	return true;
}

bool
table_call(struct translator *t, LLVMValueRef i, const char *name)
{
	nir_builder *b = &t->b;
	static const char tail[] = "_visible_function_table";
	const size_t length = strlen(name);
	if ((t->allowed & V3DC_FUNCTION_TABLES) == 0 || strncmp(name, "air.", 4) != 0 || length < sizeof(tail) || strcmp(name + length - sizeof(tail) + 1, tail) != 0)
		return false;
	struct value *table = LLVMGetNumArgOperands(i) != 0 ? get(t, LLVMGetOperand(i, 0)) : NULL;
	if (t->failed)
		return true;
	if (table == NULL || table->kind != POINTER || table->variable != NULL) {
		fail(t, "a table of functions that is not out of a buffer");
	} else if (strncmp(name, "air.is_null", 11) == 0) {
		if (table->address == NULL && !table->null)
			t->out->optional |= 1u << table->buffer;
		set(t, i, plain(t, nir_ieq_imm(b, number_of(t, table), 0)));
	} else if (strncmp(name, "air.get_size", 12) == 0) {
		set(t, i, plain(t, word_at(t, table, nir_imm_int(b, TABLE_COUNT))));
	} else if (strncmp(name, "air.get_function_pointer", 24) == 0) {
		struct value *index = get(t, LLVMGetOperand(i, 1)), *function = rzalloc(b->shader, struct value);
		if (index->kind != PLAIN) {
			fail(t, "a place in a table of functions that is not a number");
			return true;
		}
		nir_def *kept = nir_umin(b, index->def, word_at(t, table, nir_imm_int(b, TABLE_COUNT)));
		/* the function's number, as a pointer has its address: so it is compared with null, chosen and passed on as one */
		function->kind = POINTER;
		function->space = DEVICE_SPACE;
		function->def = nir_imm_int(b, 0);
		function->address = word_at(t, table, nir_iadd_imm(b, nir_ishl_imm(b, kept, 2), TABLE_FIRST));
		set(t, i, function);
	} else {
		fail(t, "a call of %s", name);
	}
	return true;
}

/* Whether two types are one, whatever their structures are called: each module has its own names */
static bool
alike(LLVMTypeRef x, LLVMTypeRef y, unsigned depth)
{
	if (x == y)
		return true;
	const LLVMTypeKind kind = LLVMGetTypeKind(x);
	if (kind != LLVMGetTypeKind(y) || depth > 8)
		return false;
	if (kind == LLVMStructTypeKind) {
		const unsigned n = LLVMCountStructElementTypes(x);
		if (n != LLVMCountStructElementTypes(y))
			return false;
		for (unsigned k = 0; k < n; k++)
			if (!alike(LLVMStructGetTypeAtIndex(x, k), LLVMStructGetTypeAtIndex(y, k), depth + 1))
				return false;
		return true;
	}
	if (kind == LLVMArrayTypeKind)
		return LLVMGetArrayLength2(x) == LLVMGetArrayLength2(y) && alike(LLVMGetElementType(x), LLVMGetElementType(y), depth + 1);
	if (kind != LLVMFunctionTypeKind || LLVMCountParamTypes(x) != LLVMCountParamTypes(y) || LLVMCountParamTypes(x) > 64
	    || !alike(LLVMGetReturnType(x), LLVMGetReturnType(y), depth + 1))
		return false;
	LLVMTypeRef a[64], b[64];
	LLVMGetParamTypes(x, a);
	LLVMGetParamTypes(y, b);
	for (unsigned k = 0; k < LLVMCountParamTypes(x); k++)
		if (!alike(a[k], b[k], depth + 1))
			return false;
	return true;
}

/* A call of what a pointer says. One that is null, or of another type, gives noughts: Metal leaves open what that does. */
void
call_by_number(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	struct value *function = get(t, LLVMGetCalledValue(i));
	nir_def *which = t->failed ? NULL : function->kind == POINTER && function->variable == NULL ? number_of(t, function) : NULL;
	LLVMTypeRef type = LLVMTypeOf(i);
	const bool nothing = LLVMGetTypeKind(type) == LLVMVoidTypeKind;
	struct value *holder = nothing ? NULL : holder_of(t, type);
	if (t->failed)
		return;
	if (which == NULL || (!nothing && holder == NULL)) {
		fail(t, "a call by a pointer that is not out of a table of functions, or of functions whose result is not written");
		return;
	}
	if (holder != NULL && !hold(t, holder, get(t, LLVMConstNull(type)))) {
		fail(t, "a call by a table of functions whose result is not written");
		return;
	}
	/* each function is there once more for each place that calls it, and again in each of those that call by a table themselves */
	unsigned known = 0;
	for (unsigned k = 0; k < t->linked_count; k++) {
		LLVMValueRef one = strcmp(t->linked_names[k], V3DC_OF_LIBRARY) != 0 ? visible_of(t->linked[k]) : NULL;
		known += one != NULL && alike(LLVMGlobalGetValueType(one), LLVMGetCalledFunctionType(i), 0);
	}
	if (known == 0) {
		fail(t, "a call by a table of functions, and none of that type is linked to the pipeline");
		return;
	}
	t->calls_by_table++;
	if ((t->in_place += known) > MOST_IN_PLACE) {
		fail(t, "calls by a table of functions: %u functions at %u places are more than the program has room for", known, t->calls_by_table);
		return;
	}
	nir_block *after = new_block(t);
	for (unsigned k = 0; k < t->linked_count && !t->failed; k++) {
		LLVMValueRef one = strcmp(t->linked_names[k], V3DC_OF_LIBRARY) != 0 ? visible_of(t->linked[k]) : NULL;
		if (one == NULL || !alike(LLVMGlobalGetValueType(one), LLVMGetCalledFunctionType(i), 0))
			continue;
		nir_block *yes = new_block(t), *no = new_block(t);
		nir_goto_if(b, yes, nir_ieq_imm(b, which, k + 1), no);
		b->cursor = nir_after_block(yes);
		call_own(t, i, one);
		if (!t->failed && holder != NULL && !hold(t, holder, get(t, i)))
			fail(t, "a function in a table that gives back something else than it says");
		nir_goto(b, after);
		b->cursor = nir_after_block(no);
	}
	nir_goto(b, after);
	b->cursor = nir_after_block(after);
	if (!t->failed && holder != NULL)
		set(t, i, held(t, holder));
}
