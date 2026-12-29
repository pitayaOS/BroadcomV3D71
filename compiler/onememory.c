// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* onememory.c: pointers that lead now to one, now to another of the function's own variables: `thread uint *p = condition ? a : b;`, two arrays that a loop
 * swaps, a pointer that is null until something was found.
 *
 * An array or a structure of the function's own is a variable of NIR's, and a pointer into it is a place in that. NIR has no choice between variables.
 * So those that one pointer may lead to become one variable, one after the other, and the choice is one between places. Which ones do, is seen only on the
 * way: the translation goes on to its end as if they were one, notes what met, is thrown away, and is done again with what it knows then (struct ahead,
 * as for textures). Variables that meet no other stay by themselves, for Mesa cannot keep a memory in registers once a place in it is chosen while running.
 *
 * A small constant table of the module's is such a variable, too (global_constant()). One that meets something else goes to the program's own memory
 * instead, where it has an address as buffers have. */
#include "air_inside.h"

/* The variables are known by the order in which a translation comes to them, which is the same each time */
static unsigned
first_of(const struct ahead *ahead, unsigned one)
{
	while (ahead->with[one] != 0)
		one = ahead->with[one] - 1u;
	return one;
}

/* A place in memory of the function's own of so many bytes, for a variable of that type (NULL: it says nothing of what is there). NULL: too much */
struct value *
own_memory(struct translator *t, LLVMValueRef variable, uint32_t size)
{
	nir_builder *b = &t->b;
	struct ahead *ahead = t->ahead;
	const unsigned one = t->own_count++, first = one < AIR_OWN ? first_of(ahead, one) : one;
	uint32_t all = 0, at = 0;       /* of those that are one memory, and where this one is in it */
	unsigned members = 0;
	bool pointers = false, nullable = false;
	if (one < AIR_OWN) {
		ahead->bytes[one] = (size + 15) / 16 * 16;
		ahead->holds[one] = has_pointers(LLVMGetAllocatedType(variable));
		nullable = ahead->nullable[first];
		all = at = nullable ? 16 : 0;   /* nothing is at 0 then */
		for (unsigned k = 0; k < AIR_OWN && k < ahead->own_count; k++) {
			if (first_of(ahead, k) != first)
				continue;
			at += k < one ? ahead->bytes[k] : 0;
			all += ahead->bytes[k];
			pointers |= ahead->holds[k];
			members++;
		}
		ahead->own_count = MAX2(ahead->own_count, one + 1);
	}
	const bool alone = members < 2 && !nullable;
	if ((alone ? size : all) > AIR_OWN_BYTES)
		return NULL;
	struct value *value = rzalloc(b->shader, struct value);
	value->kind = POINTER;
	value->own = one < AIR_OWN ? one + 1 : 0;
	value->def = nir_imm_int(b, (int)at);
	value->made = LLVMGetAllocatedType(variable);
	/* What a union holds its type does not say, it is that of the largest part. Alone it is as memory of bytes: what is
	 * loaded and stored there says it, see settle(). Beside pointers: as if it had some. */
	value->pointers = has_pointers(value->made);
	if (!alone) {
		value->nullable = nullable;
		value->pointers |= pointers;
		value->made = NULL;
		if (t->own_first[first] != NULL) {
			value->variable = t->own_first[first]->variable;
			value->start = t->own_first[first]->start;
			t->own_first[one] = value;
			return value;
		}
	}
	value->variable = nir_local_variable_create(b->impl, glsl_array_type(glsl_uint_type(), ((alone ? size : all) + 3) / 4, 4), "memory");
	/* (none is at 0, no two are at one place, and what an address is a multiple of can be asked) */
	t->own_end += 16;
	value->start = t->own_end;
	t->own_end += ((alone ? size : all) + 15) / 16 * 16;
	if (one < AIR_OWN)
		t->own_first[first] = t->own_first[one] = value;
	return value;
}

/* Whether a small constant table of the module's, the next one that the function names, has to have an address. `number`: what a pointer into it says of it */
bool
table_apart(struct translator *t, unsigned *number)
{
	const unsigned one = t->small_tables++;
	*number = one < AIR_OWN ? one + 1 : 0;
	return one < AIR_OWN && t->ahead->apart[one];
}

/* A pointer as one into the same memory as another, which has a variable or is beside one that has: so that one_place() holds of both, or both have an
 * address. NULL: they have nothing in common. What has to be known earlier for it is noted, and this translation is not the last. */
struct value *
beside(struct translator *t, struct value *pointer, const struct value *other)
{
	struct ahead *ahead = t->ahead;
	if (pointer->kind != POINTER || other->kind != POINTER || pointer->listed != 0 || other->listed != 0)
		return NULL;
	if (pointer->variable == other->variable)
		return pointer;
	struct value *value = rzalloc(t->b.shader, struct value);
	*value = *pointer;
	if (pointer->variable != NULL && pointer->small_table != 0) {
		ahead->apart[pointer->small_table - 1] = true;
		t->joins = true;
		value->variable = NULL;
		value->buffer = AIR_TABLES;
		value->space = CONSTANT_SPACE;
		return value;
	}
	if (other->variable != NULL && other->small_table != 0)
		return pointer->variable == NULL ? pointer : NULL;
	if (pointer->unsettled != 0 && other->own != 0) {
		if (ahead->leads[pointer->unsettled - 1] != 0)
			return NULL;    /* known already, and the variable is not made yet where the pointer is: no translation would come further */
		ahead->leads[pointer->unsettled - 1] = other->own;
		ahead->nullable[first_of(ahead, other->own - 1)] = t->joins = true;
		*value = *other;
		value->nullable = true;
		return value;
	}
	if (pointer->own != 0 && other->unsettled != 0)
		return pointer;
	if (pointer->null && pointer->variable == NULL && other->own != 0) {
		/* nought is where nothing else is */
		if (!other->nullable)
			ahead->nullable[first_of(ahead, other->own - 1)] = t->joins = true;
		*value = *other;
		value->def = nir_imm_int(&t->b, 0);
		value->nullable = true;
		return value;
	}
	if (pointer->own != 0 && other->null && other->variable == NULL)
		return pointer;
	if (pointer->own == 0 || other->own == 0)
		return NULL;
	const unsigned a = first_of(ahead, pointer->own - 1), b = first_of(ahead, other->own - 1);
	if (a != b) {
		ahead->with[MAX2(a, b)] = (uint16_t)(MIN2(a, b) + 1);
		ahead->nullable[MIN2(a, b)] |= ahead->nullable[MAX2(a, b)];
	}
	t->joins = true;
	value->variable = other->variable;
	return value;
}

/* A pointer after a branch, whose first way in gave null, and a later one, in a loop, a place in memory of the function's own: it is one into that, which
 * was made before. If nothing is known of it, null, and whoever finds something out can say so. */
struct value *
null_of_own(struct translator *t, unsigned phi)
{
	const unsigned one = phi < AIR_OWN ? t->ahead->leads[phi] : 0;
	struct value *value = rzalloc(t->b.shader, struct value);
	if (one == 0 || t->own_first[one - 1] == NULL) {
		value->kind = POINTER;
		value->null = true;
		value->unsettled = phi < AIR_OWN ? phi + 1 : 0;
		return value;
	}
	*value = *t->own_first[one - 1];
	value->nullable = true;
	return value;
}

/* At the end: what met on the way was taken for one, and was not. */
void
joined(struct translator *t)
{
	if (!t->joins)
		return;
	t->ahead->retry = true;
	fail(t, "a pointer into one of several variables of the function's own");
}
