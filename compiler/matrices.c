// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* matrices.c: matrices of 8 x 8 numbers that the 32 threads of a SIMD group hold together (simdgroup_matrix), two numbers each.
 *
 * Which two is not told by Metal, but functions count on it: they fill a matrix from its threads' numbers (thread_elements()). It is as on an
 * M4 Max, by what public calls show. With the bits of a thread's place in its SIMD group from the lowest on,
 * a b c d e, and a number's place n in the thread: row = b + 2 c + 4 e, column = n + 2 a + 4 d. A row of a matrix is with four threads that differ in
 * a and d, a pair of columns with eight that differ in b, c and e. */
#include "air_inside.h"

struct square { nir_def *lane, *row, *column; };

static struct square
place(nir_builder *b)
{
	nir_def *lane = nir_load_subgroup_invocation(b);
	return (struct square){ .lane = lane,
		.row = nir_ior(b, nir_iand_imm(b, nir_ushr_imm(b, lane, 1), 3), nir_iand_imm(b, nir_ushr_imm(b, lane, 2), 4)),
		.column = nir_ior(b, nir_iand_imm(b, nir_ishl_imm(b, lane, 1), 2), nir_iand_imm(b, nir_ushr_imm(b, lane, 1), 4)) };
}

/* The place of a thread's first number, counted in numbers from the pointer: origin and step along a row's numbers and from row to row, as the call
 * has them; for a transposed matrix they come changed over. `step`: from there to its second.
 *
 * What is compiled for macOS 13 to 15 has the call in another form, with as many arguments: the numbers from one row to the next, where the matrix begins,
 * and whether it is transposed. */
static nir_def *
first_number(struct translator *t, LLVMValueRef i, unsigned at, nir_def **step)
{
	nir_builder *b = &t->b;
	const bool before = LLVMGetTypeKind(LLVMTypeOf(LLVMGetArgOperand(i, at - 1))) == LLVMIntegerTypeKind;
	struct value *steps = get(t, LLVMGetArgOperand(i, before ? at - 1 : at)), *origin = get(t, LLVMGetArgOperand(i, before ? at : at + 1));
	if (before && !t->failed && steps->kind == PLAIN && steps->def->bit_size == 64 && origin->kind == PLAIN && origin->def->num_components == 2) {
		struct value *turned = get(t, LLVMGetArgOperand(i, at + 1));
		if (t->failed || turned->kind != PLAIN || turned->def->bit_size != 1) {
			fail(t, "a matrix of a SIMD group that is transposed or not, by something else than a truth");
			return NULL;
		}
		nir_def *row = steps->def, *one = nir_imm_int64(b, 1), *way = nir_replicate(b, turned->def, 2);
		steps = plain(t, nir_bcsel(b, way, nir_vec2(b, row, one), nir_vec2(b, one, row)));
		origin = plain(t, nir_bcsel(b, way, nir_vec2(b, nir_channel(b, origin->def, 1), nir_channel(b, origin->def, 0)), origin->def));
	}
	if (t->failed || steps->kind != PLAIN || origin->kind != PLAIN || steps->def->num_components != 2 || origin->def->num_components != 2) {
		fail(t, "a matrix of a SIMD group at a place that is not two numbers");
		return NULL;
	}
	nir_def *s = nir_u2u32(b, steps->def), *o = nir_u2u32(b, origin->def);
	const struct square p = place(b);
	*step = nir_channel(b, s, 0);
	return nir_iadd(b, nir_imul(b, nir_iadd(b, nir_channel(b, o, 0), p.column), *step),
			nir_imul(b, nir_iadd(b, nir_channel(b, o, 1), p.row), nir_channel(b, s, 1)));
}

/* A x B + C. Each thread makes two numbers of one row: that row of A, from four threads, by two columns of B, from eight. */
static nir_def *
multiplied(nir_builder *b, nir_def *x, nir_def *y, nir_def *sum)
{
	nir_def *lane = nir_load_subgroup_invocation(b);
	/* (the bit that tells the halves of the SIMD group apart stays where fold.c sees it: as a constant, or as the lane's own) */
	nir_def *row = nir_iand_imm(b, lane, 0x16), *column = nir_iand_imm(b, lane, 9);
	nir_def *r[2] = { nir_channel(b, sum, 0), nir_channel(b, sum, 1) };
	for (unsigned k = 0; k < 8; k += 2) {
		nir_def *left = nir_shuffle(b, x, nir_ior_imm(b, row, (k >> 1 & 1) | (k >> 2) << 3));
		for (unsigned n = 0; n < 2; n++) {
			const unsigned at = k + n;
			nir_def *above = nir_shuffle(b, y, nir_ior_imm(b, column, (at & 3) << 1 | (at >> 2) << 4));
			for (unsigned c = 0; c < 2; c++)
				r[c] = nir_fadd(b, r[c], nir_fmul(b, nir_channel(b, left, n), nir_channel(b, above, c)));
		}
	}
	return nir_vec2(b, r[0], r[1]);
}

/* air.simdgroup_async_copy_2d.<to>.<from>(bytes of an element, their multiple, to, elements from one row of it to the next, from one element to the next, columns
 * and rows, from, the same four of it, column and row of that where it begins, clamp): Apple's name for it in Metal is metal::simdgroup_async_copy(). An element that
 * the one side has and the other has not is 0, or with `clamp` the nearest. All threads of a SIMD group come with the same, and each copies its share,
 * element k thread k % 32. When the call is over so is the copy, and all of them see it: the event is null, for which nobody has to wait. */
static void
copied(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	uint64_t bytes = 0, clamp = 0;
	struct value *to = get(t, LLVMGetArgOperand(i, 2)), *from = get(t, LLVMGetArgOperand(i, 6));
	nir_def *n[12] = { NULL };
	for (unsigned k = 0; k < 12 && !t->failed; k++) {
		struct value *v = k != 2 && k != 6 ? get(t, LLVMGetArgOperand(i, k)) : NULL;
		if (v != NULL && !t->failed && v->kind != PLAIN)
			fail(t, "a copy by a SIMD group with something else where a number has to be");
		n[k] = v != NULL ? v->def : NULL;
	}
	if (t->failed)
		return;
	const bool known = known_number(n[0], &bytes) && known_number(n[11], &clamp);
	if (!known || (bytes != 1 && bytes != 2 && bytes != 4 && bytes != 8 && bytes != 16) || clamp > 1 || to->kind != POINTER || from->kind != POINTER
	    || to->space == CONSTANT_SPACE || n[5]->num_components != 2 || n[9]->num_components != 2 || n[10]->num_components != 2) {
		fail(t, "a copy by a SIMD group of elements of a size, or in a way, that is not known");
		return;
	}
	for (unsigned k = 0; k < 11; k++)
		n[k] = n[k] != NULL ? nir_u2u32(b, n[k]) : NULL;
	LLVMTypeRef word = LLVMIntTypeInContext(LLVMGetModuleContext(t->module), bytes < 4 ? (unsigned)bytes * 8 : 32);
	LLVMTypeRef one = bytes > 4 ? LLVMVectorType(word, (unsigned)bytes / 4) : word;

	nir_def *columns = nir_channel(b, n[5], 0), *all = nir_imul(b, columns, nir_channel(b, n[5], 1));
	nir_def *none = nir_ior(b, nir_ieq_imm(b, nir_channel(b, n[9], 0), 0), nir_ieq_imm(b, nir_channel(b, n[9], 1), 0));
	if (clamp != 0)
		all = nir_bcsel(b, none, nir_imm_int(b, 0), all); /* (there is no nearest) */
	nir_variable *at = nir_local_variable_create(b->impl, glsl_uint_type(), "at");
	nir_store_var(b, at, nir_load_subgroup_invocation(b), 1);
	nir_block *head = new_block(t), *some = new_block(t), *after = new_block(t);
	nir_goto(b, head);
	b->cursor = nir_after_block(head);
	nir_goto_if(b, some, nir_ult(b, nir_load_var(b, at), all), after);
	b->cursor = nir_after_block(some);
	nir_def *k = nir_load_var(b, at), *place[2] = { nir_umod(b, k, columns), nir_udiv(b, k, columns) }, *source[2], *outside = nir_imm_false(b);
	for (unsigned c = 0; c < 2; c++) {
		nir_def *size = nir_channel(b, n[9], c), *wanted = nir_iadd(b, place[c], nir_channel(b, n[10], c));
		nir_def *nearest = nir_umin(b, nir_imax_imm(b, wanted, 0), nir_iadd_imm(b, size, -1));
		outside = nir_ior(b, outside, nir_uge(b, wanted, size)); /* (one below 0 is a large one) */
		source[c] = nearest;
	}
	/* (what is outside is not read: of nothing at all the start is) */
	for (unsigned c = 0; c < 2; c++)
		source[c] = nir_bcsel(b, none, nir_imm_int(b, 0), source[c]);
	struct value read = *from, write = *to;
	nir_def *element = nir_iadd(b, nir_imul(b, source[1], n[7]), nir_imul(b, source[0], n[8]));
	nir_def *target = nir_iadd(b, nir_imul(b, place[1], n[3]), nir_imul(b, place[0], n[4]));
	read.def = nir_iadd(b, from->def, nir_imul_imm(b, element, (int64_t)bytes));
	write.def = nir_iadd(b, to->def, nir_imul_imm(b, target, (int64_t)bytes));
	nir_def *x = load(t, &read, one);
	if (x == NULL || t->failed)
		return;
	if (clamp == 0)
		x = nir_bcsel(b, nir_replicate(b, outside, x->num_components), nir_imm_zero(b, x->num_components, x->bit_size), x);
	write_begins(t);
	if (to->variable != NULL)
		memory_store(t, &write, x, one);
	else
		buffer_store(t, &write, x, one);
	write_ends(t);
	nir_store_var(b, at, nir_iadd_imm(b, k, t->width), 1);
	nir_goto(b, head);
	b->cursor = nir_after_block(after);
	nir_barrier(b, .execution_scope = SCOPE_NONE, .memory_scope = SCOPE_SUBGROUP, .memory_semantics = NIR_MEMORY_ACQ_REL,
		    .memory_modes = nir_var_mem_shared | nir_var_mem_ssbo | nir_var_image);
	set(t, i, get(t, LLVMConstNull(LLVMTypeOf(i))));
}

/* air.simdgroup_matrix_8x8_<what>.<types>, and what a SIMD group copies together */
bool
matrix_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	if (strncmp(name, "air.simdgroup_async_copy_2d.", 28) == 0 && n == 12) {
		if (t->width != 32)
			fail(t, "a copy that the 32 threads of a SIMD group make together, which has 16 here");
		else
			copied(t, i);
		return true;
	}
	if (strcmp(name, "air.get_null_simdgroup_event") == 0) {
		set(t, i, get(t, LLVMConstNull(LLVMTypeOf(i))));
		return true;
	}
	if (strcmp(name, "air.is_null_simdgroup_event") == 0) {
		set(t, i, plain(t, nir_imm_true(b)));
		return true;
	}
	if (strcmp(name, "air.wait_simdgroup_events") == 0)
		return true;
	if (strncmp(name, "air.simdgroup_matrix_", 21) != 0)
		return false;
	const char *what = name + 25;
	if (strncmp(name + 21, "8x8_", 4) != 0) {
		fail(t, "a call of %.60s: matrices of a kind that only the newest of Apple's GPUs have", name);
		return true;
	}
	if (t->width != 32) {
		fail(t, "a call of %.60s: matrices are shared out among the 32 threads of a SIMD group, which has 16 here", name);
		return true;
	}
	if ((strncmp(what, "init_diag.", 10) == 0 || strncmp(what, "init_filled.", 12) == 0) && n == 1) {
		struct value *x = get(t, LLVMGetArgOperand(i, 0));
		if (t->failed || x->kind != PLAIN)
			return true;
		nir_def *both[2] = { x->def, x->def };
		const struct square p = place(b);
		for (unsigned k = 0; k < 2 && what[5] == 'd'; k++)
			both[k] = nir_bcsel(b, nir_ieq(b, p.row, nir_iadd_imm(b, p.column, k)), x->def, nir_imm_float(b, 0));
		set(t, i, plain(t, nir_vec(b, both, 2)));
	} else if (strncmp(what, "load.", 5) == 0 && n == 4) {
		LLVMTypeRef one = LLVMGetElementType(LLVMTypeOf(i));
		struct value *from = get(t, LLVMGetArgOperand(i, 0));
		nir_def *step, *at = first_number(t, i, 2, &step), *both[2];
		for (unsigned k = 0; k < 2 && !t->failed; k++) {
			struct value place = *from;
			place.def = nir_iadd(b, from->def, nir_imul_imm(b, k == 0 ? at : nir_iadd(b, at, step), (int64_t)size_of(one, NULL)));
			both[k] = load(t, &place, one);
		}
		if (!t->failed)
			set(t, i, plain(t, nir_vec(b, both, 2)));
	} else if (strncmp(what, "store.", 6) == 0 && n == 5) {
		LLVMTypeRef one = LLVMGetElementType(LLVMTypeOf(LLVMGetArgOperand(i, 0)));
		struct value *stored = get(t, LLVMGetArgOperand(i, 0)), *to = get(t, LLVMGetArgOperand(i, 1));
		nir_def *step, *at = first_number(t, i, 3, &step);
		if (!t->failed && (stored->kind != PLAIN || to->kind != POINTER || to->space == CONSTANT_SPACE))
			fail(t, "a store of a matrix of a SIMD group to where nothing is written");
		for (unsigned k = 0; k < 2 && !t->failed; k++) {
			struct value place = *to;
			place.def = nir_iadd(b, to->def, nir_imul_imm(b, k == 0 ? at : nir_iadd(b, at, step), (int64_t)size_of(one, NULL)));
			write_begins(t);
			if (to->variable != NULL)
				memory_store(t, &place, nir_channel(b, stored->def, k), one);
			else
				buffer_store(t, &place, nir_channel(b, stored->def, k), one);
			write_ends(t);
		}
	} else if (strncmp(what, "multiply_accumulate.", 20) == 0 && n == 3) {
		struct value *a[3];
		for (unsigned k = 0; k < 3; k++) {
			a[k] = get(t, LLVMGetArgOperand(i, k));
			if (t->failed || a[k]->kind != PLAIN || a[k]->def->num_components != 2) {
				fail(t, "a product of matrices that are none");
				return true;
			}
		}
		set(t, i, plain(t, multiplied(b, a[0]->def, a[1]->def, a[2]->def)));
	} else {
		fail(t, "a call of %.60s", name);
	}
	return true;
}
