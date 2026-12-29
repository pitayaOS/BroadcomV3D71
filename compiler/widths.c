// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* widths.c: whole numbers of 33 to 63 and of 65 to 128 bits. Metal has none, but its compiler makes them: `for (uint k = 0; k < n; k++) sum += k;` becomes
 * n * (n - 1) / 2, worked out in 33 bits, and of a loop that counts in 64 bits in 65; and structures are copied in pieces of 5, 6, 7 or 12 bytes.
 *
 * Such a number is a value of a kind of its own (WIDE): a vector of words, the lowest first, with nothing above its own bits. What does not know
 * the kind refuses it. The low words of a sum or a product do not ask for the high ones, so those that nobody reads are dropped with all that made them. */
#include "air_inside.h"

enum { WORDS = 4 };

static unsigned
width_of(LLVMTypeRef type)
{
	return LLVMGetTypeKind(type) == LLVMIntegerTypeKind ? LLVMGetIntTypeWidth(type) : 0;
}

/* The words of a number of an odd width; 0 for every other type */
unsigned
wide_words(LLVMTypeRef type)
{
	const unsigned width = width_of(type);
	return width > 32 && width != 64 && width <= 32 * WORDS ? (width + 31) / 32 : 0;
}

static bool
wide(LLVMValueRef v)
{
	return wide_words(LLVMTypeOf(v)) != 0;
}

/* The constant's words, of the decimal number that LLVM prints: it gives those of 64 bits alone */
static void
constant_words(LLVMValueRef v, uint32_t w[WORDS])
{
	char *text = LLVMPrintValueToString(v), *digit = strrchr(text, ' ');
	const bool negative = digit != NULL && digit[1] == '-';
	memset(w, 0, WORDS * sizeof(w[0]));
	for (digit = digit == NULL ? text : digit + 1 + negative; *digit >= '0' && *digit <= '9'; digit++) {
		uint64_t carry = (uint64_t)(*digit - '0');
		for (unsigned k = 0; k < WORDS; k++) {
			carry += (uint64_t)w[k] * 10;
			w[k] = (uint32_t)carry;
			carry >>= 32;
		}
	}
	for (unsigned k = 0, carry = 1; k < WORDS && negative; k++) {
		w[k] = ~w[k] + carry;
		carry = carry != 0 && w[k] == 0;
	}
	LLVMDisposeMessage(text);
}

/* A number of any width as so many words of its own, without what is above its bits, or with its sign there. false after fail(). */
static bool
words_of(struct translator *t, LLVMValueRef v, bool sign, unsigned n, nir_def *w[WORDS])
{
	nir_builder *b = &t->b;
	const unsigned width = width_of(LLVMTypeOf(v)), own = MIN2((width + 31) / 32, n);
	if (wide(v) && LLVMIsAConstantInt(v)) {
		uint32_t c[WORDS];
		constant_words(v, c);
		for (unsigned k = 0; k < own; k++)
			w[k] = nir_imm_int(b, (int)(k == width / 32 ? c[k] & ((1u << width % 32) - 1) : c[k]));
	} else if (wide(v) && (LLVMIsUndef(v) || LLVMIsPoison(v))) {
		for (unsigned k = 0; k < own; k++)
			w[k] = nir_undef(b, 1, 32);
	} else {
		const struct value *value = get(t, v);
		if (t->failed || value->kind != (wide(v) ? WIDE : PLAIN) || width == 0) {
			fail(t, "a number of %u bits that is not to be had", width);
			return false;
		}
		nir_def *whole = value->def->bit_size == 1 ? nir_b2i32(b, value->def) : value->def->bit_size != 64 ? value->def
			: nir_vec2(b, nir_unpack_64_2x32_split_x(b, value->def), nir_unpack_64_2x32_split_y(b, value->def));
		for (unsigned k = 0; k < own; k++)
			w[k] = nir_channel(b, whole, k);
	}
	const unsigned last = (width + 31) / 32 - 1, spare = 32 * (last + 1) - width;
	if (sign && spare != 0 && last < n)
		w[last] = nir_ishr_imm(b, nir_ishl_imm(b, w[last], spare), spare);
	for (unsigned k = own; k < n; k++)
		w[k] = sign ? nir_ishr_imm(b, w[own - 1], 31) : nir_imm_int(b, 0);
	return true;
}

/* The words as the value of `i`, whatever width it has */
static void
give(struct translator *t, LLVMValueRef i, nir_def *w[WORDS])
{
	nir_builder *b = &t->b;
	const unsigned width = width_of(LLVMTypeOf(i)), n = (width + 31) / 32;
	nir_def *cut_off[WORDS];
	for (unsigned k = 0; k < n; k++)
		cut_off[k] = k == width / 32 ? nir_iand_imm(b, w[k], (1u << width % 32) - 1) : w[k];
	if (wide(i)) {
		set(t, i, wide_value(t, nir_vec(b, cut_off, n)));
	} else if (width == 1) {
		set(t, i, plain(t, nir_ine_imm(b, cut_off[0], 0)));
	} else {
		set(t, i, plain(t, width == 64 ? nir_pack_64_2x32_split(b, cut_off[0], cut_off[1]) : cut_off[0]));
	}
}

/* a + b + carry, and the carry out of it */
static nir_def *
sum(nir_builder *b, nir_def *x, nir_def *y, nir_def **carry)
{
	nir_def *some = nir_iadd(b, x, y), *all = *carry != NULL ? nir_iadd(b, some, *carry) : some;
	nir_def *out = nir_b2i32(b, nir_ult(b, some, x));
	*carry = *carry != NULL ? nir_ior(b, out, nir_b2i32(b, nir_ult(b, all, some))) : out;
	return all;
}

static void
product(nir_builder *b, nir_def *x[WORDS], nir_def *y[WORDS], unsigned n, nir_def *r[WORDS])
{
	for (unsigned k = 0; k < n; k++)
		r[k] = nir_imm_int(b, 0);
	for (unsigned j = 0; j < n; j++) {
		nir_def *over = nir_imm_int(b, 0);      /* what the word before has too much; it never gets past a word */
		for (unsigned k = 0; j + k < n; k++) {
			nir_def *c1 = NULL, *c2 = NULL;
			nir_def *low = sum(b, r[j + k], nir_imul(b, x[j], y[k]), &c1);
			r[j + k] = sum(b, low, over, &c2);
			if (j + k + 1 < n)
				over = nir_iadd(b, nir_iadd(b, nir_umul_high(b, x[j], y[k]), c1), c2);
		}
	}
}

/* By a number of bits that is known. `fill`: what comes in from above */
static void
shifted(nir_builder *b, nir_def *x[WORDS], unsigned n, unsigned by, bool left, nir_def *fill, nir_def *r[WORDS])
{
	const unsigned whole = by / 32, rest = by % 32;
	for (unsigned k = 0; k < n; k++) {
		nir_def *zero = nir_imm_int(b, 0);
		nir_def *near = left ? (k >= whole ? x[k - whole] : zero) : k + whole < n ? x[k + whole] : fill;
		nir_def *far = left ? (k >= whole + 1 ? x[k - whole - 1] : zero) : k + whole + 1 < n ? x[k + whole + 1] : fill;
		r[k] = rest == 0 ? near : left ? nir_ior(b, nir_ishl_imm(b, near, rest), nir_ushr_imm(b, far, 32 - rest))
					       : nir_ior(b, nir_ushr_imm(b, near, rest), nir_ishl_imm(b, far, 32 - rest));
	}
}

static nir_def *
compared(nir_builder *b, LLVMIntPredicate how, nir_def *x[WORDS], nir_def *y[WORDS], unsigned n)
{
	nir_def *same = nir_imm_true(b), *less = nir_imm_false(b);
	for (unsigned k = 0; k < n; k++) {
		const bool sign = k == n - 1 && how >= LLVMIntSGT;
		less = nir_ior(b, sign ? nir_ilt(b, x[k], y[k]) : nir_ult(b, x[k], y[k]), nir_iand(b, nir_ieq(b, x[k], y[k]), less));
		same = nir_iand(b, same, nir_ieq(b, x[k], y[k]));
	}
	switch (how) {
	case LLVMIntEQ: return same;
	case LLVMIntNE: return nir_inot(b, same);
	case LLVMIntULT: case LLVMIntSLT: return less;
	case LLVMIntULE: case LLVMIntSLE: return nir_ior(b, less, same);
	case LLVMIntUGE: case LLVMIntSGE: return nir_inot(b, less);
	default: return nir_inot(b, nir_ior(b, less, same));
	}
}

/* A number of whole bytes that memory has none of, as a vector of the largest parts that it consists of */
static LLVMTypeRef
in_memory(LLVMTypeRef type)
{
	const unsigned width = width_of(type), part = width % 32 == 0 ? 32 : width % 16 == 0 ? 16 : 8;
	return LLVMVectorType(LLVMIntTypeInContext(LLVMGetTypeContext(type), part), width / part);
}

static bool
moved_in_parts(LLVMTypeRef type)
{
	const unsigned width = width_of(type);
	return width % 8 == 0 && (wide_words(type) != 0 || width == 24);
}

/* Whether the instruction has to do with such a number. It is done then, or refused. */
bool
wide_instruction(struct translator *t, LLVMValueRef i)
{
	nir_builder *b = &t->b;
	const LLVMOpcode op = LLVMGetInstructionOpcode(i);
	LLVMTypeRef type = LLVMTypeOf(i);
	if (op == LLVMLoad || op == LLVMStore) {
		LLVMTypeRef moved = op == LLVMLoad ? type : LLVMTypeOf(LLVMGetOperand(i, 0));
		if (!moved_in_parts(moved))
			return false;
		struct value *pointer = get(t, LLVMGetOperand(i, op == LLVMLoad ? 0 : 1));
		const unsigned count = LLVMGetVectorSize(in_memory(moved)), part = width_of(moved) / count;
		/* (what is copied of the function's own memory may be a part of a pointer there: air.c follows those only in numbers that Metal has) */
		if (t->failed || pointer->kind != POINTER || pointer->variable != NULL || pointer->null || (op == LLVMStore && pointer->space == CONSTANT_SPACE)) {
			fail(t, "a number of %u bits in memory of the function's own", width_of(moved));
			return true;
		}
		t->access = LLVMGetVolatile(i) ? ACCESS_VOLATILE | ACCESS_COHERENT : 0;
		nir_def *w[WORDS] = { NULL }, *parts[NIR_MAX_VEC_COMPONENTS];
		if (op == LLVMLoad) {
			nir_def *all = load(t, pointer, in_memory(moved));
			for (unsigned k = 0; k < count && !t->failed; k++) {
				nir_def *one = nir_ishl_imm(b, nir_channel(b, all, k), k * part % 32);
				w[k * part / 32] = k * part % 32 == 0 ? one : nir_ior(b, w[k * part / 32], one);
			}
			if (!t->failed)
				give(t, i, w);
		} else if (words_of(t, LLVMGetOperand(i, 0), false, (width_of(moved) + 31) / 32, w)) {
			for (unsigned k = 0; k < count; k++)
				parts[k] = nir_ubitfield_extract_imm(b, w[k * part / 32], k * part % 32, part);
			for (unsigned k = count; k < lanes(count); k++)
				parts[k] = nir_undef(b, 1, 32);
			write_begins(t);
			buffer_store(t, pointer, nir_vec(b, parts, lanes(count)), in_memory(moved));
			write_ends(t);
		}
		t->access = 0;
		return true;
	}
	if (op != LLVMTrunc && op != LLVMZExt && op != LLVMSExt && op != LLVMICmp && op != LLVMSelect && (op < LLVMAdd || op > LLVMXor))
		return false;
	LLVMValueRef first = LLVMGetOperand(i, op == LLVMSelect ? 1 : 0);
	if (!wide(i) && !wide(first))
		return false;
	const unsigned width = MAX2(width_of(type), width_of(LLVMTypeOf(first))), n = (width + 31) / 32;
	const bool sign = op == LLVMSExt || op == LLVMAShr || (op == LLVMICmp && LLVMGetICmpPredicate(i) >= LLVMIntSGT);
	nir_def *x[WORDS], *y[WORDS], *r[WORDS], *carry = NULL;
	if (!words_of(t, first, sign, n, x))
		return true;
	if (op == LLVMTrunc || op == LLVMZExt || op == LLVMSExt) {
		give(t, i, x);
		return true;
	}
	LLVMValueRef second = LLVMGetOperand(i, op == LLVMSelect ? 2 : 1);
	if (op == LLVMShl || op == LLVMLShr || op == LLVMAShr) {
		uint32_t by[WORDS] = { 0 };
		if (LLVMIsAConstantInt(second))
			constant_words(second, by);
		if (!LLVMIsAConstantInt(second) || by[0] >= width) {
			fail(t, "a number of %u bits, shifted by one that is not known", width);
			return true;
		}
		shifted(b, x, n, by[0], op == LLVMShl, op == LLVMAShr ? nir_ishr_imm(b, x[n - 1], 31) : nir_imm_int(b, 0), r);
		give(t, i, r);
		return true;
	}
	if (!words_of(t, second, sign, n, y))
		return true;
	switch (op) {
	case LLVMICmp:
		set(t, i, plain(t, compared(b, LLVMGetICmpPredicate(i), x, y, n)));
		return true;
	case LLVMSelect: {
		const struct value *which = get(t, LLVMGetOperand(i, 0));
		if (t->failed || which->kind != PLAIN)
			return true;
		for (unsigned k = 0; k < n; k++)
			r[k] = nir_bcsel(b, which->def, x[k], y[k]);
		break;
	}
	case LLVMAdd:
		for (unsigned k = 0; k < n; k++)
			r[k] = sum(b, x[k], y[k], &carry);
		break;
	case LLVMSub:
		carry = nir_imm_int(b, 1);      /* x + ~y + 1 */
		for (unsigned k = 0; k < n; k++)
			r[k] = sum(b, x[k], nir_inot(b, y[k]), &carry);
		break;
	case LLVMMul: product(b, x, y, n, r); break;
	case LLVMAnd: case LLVMOr: case LLVMXor:
		for (unsigned k = 0; k < n; k++)
			r[k] = op == LLVMAnd ? nir_iand(b, x[k], y[k]) : op == LLVMOr ? nir_ior(b, x[k], y[k]) : nir_ixor(b, x[k], y[k]);
		break;
	default:
		fail(t, "a number of %u bits, divided", width);
		return true;
	}
	give(t, i, r);
	return true;
}

/* The words of such a number as one vector, for what a block leaves to the next, and the value of what it found there. NULL after fail(). */
nir_def *
wide_number(struct translator *t, LLVMValueRef v)
{
	nir_def *w[WORDS];
	const unsigned n = wide_words(LLVMTypeOf(v));
	return words_of(t, v, false, n, w) ? nir_vec(&t->b, w, n) : NULL;
}

struct value *
wide_value(struct translator *t, nir_def *words)
{
	struct value *value = rzalloc(t->b.shader, struct value);
	value->kind = WIDE;
	value->def = words;
	return value;
}
