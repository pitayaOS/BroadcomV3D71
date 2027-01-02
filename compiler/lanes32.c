// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* lanes32.c: functions that count on SIMD groups of 32 threads.
 *
 * Apple's GPUs have 32 threads in a SIMD group and this one has 16. A function can ask how many there are, and then all is well. Many that are
 * written for Apple's GPUs alone do not ask: each of the 32 threads takes every 32nd column of a matrix, the threads add up what they have over
 * distances of 16, 8, 4, 2 and 1, and the first one writes the sum. With 16 threads half of the columns are left out, and nobody is told.
 *
 * They are found here by what they do with the numbers and not by a 32 somewhere in them: for each whole number of the function it is worked out
 * how it depends on the thread's place in its SIMD group (its lane), for all of the places 0 to 31. What tells is
 *   - a step, of a loop or from one group to the next, that is filled without gaps by what 32 lanes make of it, and only half by 16;
 *   - which half of 32 the lane is in, taken out of it as a number;
 *   - a call for the value of a thread that a group of 32 has and one of 16 has not, where every thread of a group of 32 would find one;
 *   - a branch or a choice that only some of the lanes 16 to 31 take, or in which they have work of their own.
 * Once the size of the threadgroups is known, also
 *   - a sum of a SIMD group that is written for a whole threadgroup, where that is one SIMD group of 32 and two of 16.
 * What this does not find is what only the program knows, that has set the size of its threadgroups with 32 in mind. */
#include <stdlib.h>
#include "air_inside.h"

enum { THEIRS = 32, MOST_TERMS = 6, DEEPEST = 200, PARTS = 4 };

/* A whole number, or one of a vector of them, as a sum: what the lane makes of it, and other values, each so many times */
struct sum {
	bool known;                     /* false: something else, or not a number */
	bool lane;                      /* by_lane is not the same for all lanes */
	int64_t by_lane[THEIRS];
	unsigned count;
	struct term {
		LLVMValueRef value;
		unsigned part;          /* which one of its numbers, if it is a vector */
		int64_t times;
	} terms[MOST_TERMS];
};

struct looking {
	void *memory;
	struct hash_table *sums[PARTS]; /* LLVM's value to its struct sum, of the function that is looked at now; of a vector for each part */
	struct hash_table *steps;       /* a loop's counter to the step that it takes (int64_t), likewise */
	unsigned calls;
	const char *found;              /* what tells, or NULL */
};

static const struct sum *sum_of(struct looking *l, LLVMValueRef v, unsigned part, unsigned depth);

static bool
one_for_all(const struct sum *s)
{
	return s->known && !s->lane && s->count == 0;
}

static struct sum *
new_sum(struct looking *l)
{
	return rzalloc(l->memory, struct sum);
}

/* A value of which nothing is known but that it is one: a term of its own */
static struct sum *
itself(struct looking *l, LLVMValueRef v, unsigned part)
{
	struct sum *s = new_sum(l);
	s->known = true;
	s->count = 1;
	s->terms[0] = (struct term){ v, part, 1 };
	return s;
}

static void
see_lanes(struct sum *s)
{
	s->lane = false;
	for (unsigned k = 1; k < THEIRS; k++)
		s->lane |= s->by_lane[k] != s->by_lane[0];
}

static struct sum *
number(struct looking *l, int64_t n)
{
	struct sum *s = new_sum(l);
	s->known = true;
	for (unsigned k = 0; k < THEIRS; k++)
		s->by_lane[k] = n;
	return s;
}

/* a + b * times, or NULL if that has too many parts */
static struct sum *
added(struct looking *l, const struct sum *a, const struct sum *b, int64_t times)
{
	struct sum *s = new_sum(l);
	*s = *a;
	for (unsigned k = 0; k < THEIRS; k++)
		s->by_lane[k] += b->by_lane[k] * times;
	for (unsigned i = 0; i < b->count; i++) {
		unsigned k = 0;
		while (k < s->count && (s->terms[k].value != b->terms[i].value || s->terms[k].part != b->terms[i].part))
			k++;
		if (k == MOST_TERMS)
			return NULL;
		if (k == s->count)
			s->terms[s->count++] = (struct term){ b->terms[i].value, b->terms[i].part, 0 };
		s->terms[k].times += b->terms[i].times * times;
		if (s->terms[k].times == 0)
			s->terms[k] = s->terms[--s->count];
	}
	see_lanes(s);
	return s;
}

/* The bits of a whole number, or of each of a vector's; 0: something else */
static unsigned
width_of(LLVMValueRef v)
{
	LLVMTypeRef type = LLVMTypeOf(v);
	if (LLVMGetTypeKind(type) == LLVMVectorTypeKind)
		type = LLVMGetElementType(type);
	return LLVMGetTypeKind(type) == LLVMIntegerTypeKind && LLVMGetIntTypeWidth(type) <= 64 ? LLVMGetIntTypeWidth(type) : 0;
}

/* What one of a vector's numbers was put in as, or is taken from: a value of one number, or a vector and the number's place in it */
static LLVMValueRef
part_of(LLVMValueRef v, unsigned *part)
{
	for (unsigned turn = 0; turn < DEEPEST; turn++) {
		if (LLVMGetTypeKind(LLVMTypeOf(v)) == LLVMVectorTypeKind && LLVMIsAConstant(v) && !LLVMIsUndef(v)) {
			LLVMValueRef one = LLVMGetAggregateElement(v, *part);
			if (one == NULL)
				return v;
			v = one;
			*part = 0;
		} else if (LLVMIsAInsertElementInst(v) && LLVMIsAConstantInt(LLVMGetOperand(v, 2))) {
			const bool here = LLVMConstIntGetZExtValue(LLVMGetOperand(v, 2)) == *part;
			v = LLVMGetOperand(v, here ? 1 : 0);
			*part = here ? 0 : *part;
		} else if (LLVMIsAExtractElementInst(v) && LLVMIsAConstantInt(LLVMGetOperand(v, 1))) {
			*part = (unsigned)LLVMConstIntGetZExtValue(LLVMGetOperand(v, 1));
			v = LLVMGetOperand(v, 0);
		} else if (LLVMIsAShuffleVectorInst(v)) {
			const unsigned n = LLVMGetVectorSize(LLVMTypeOf(LLVMGetOperand(v, 0)));
			const int from = *part < LLVMGetNumMaskElements(v) ? LLVMGetMaskValue(v, *part) : -1;
			if (from < 0)
				return v;
			v = LLVMGetOperand(v, (unsigned)from < n ? 0 : 1);
			*part = (unsigned)from % n;
		} else {
			return v;
		}
	}
	return v;
}

/* The largest power of two that a value is known to be a multiple of, up to 2^20 */
static int64_t
multiple_of(LLVMValueRef v, unsigned part, unsigned depth)
{
	const int64_t most = 1 << 20;
	v = part_of(v, &part);
	if (LLVMIsAConstantInt(v) && width_of(v) != 0) {
		const uint64_t n = LLVMConstIntGetZExtValue(v);
		return n == 0 ? most : MIN2((int64_t)(n & -n), most);
	}
	if (depth > 8 || !LLVMIsAInstruction(v))
		return 1;
	switch (LLVMGetInstructionOpcode(v)) {
	case LLVMZExt: case LLVMSExt: case LLVMTrunc:
		return multiple_of(LLVMGetOperand(v, 0), part, depth + 1);
	case LLVMAnd:
		return MAX2(multiple_of(LLVMGetOperand(v, 0), part, depth + 1), multiple_of(LLVMGetOperand(v, 1), part, depth + 1));
	case LLVMAdd: case LLVMSub: case LLVMOr:
		return MIN2(multiple_of(LLVMGetOperand(v, 0), part, depth + 1), multiple_of(LLVMGetOperand(v, 1), part, depth + 1));
	case LLVMMul:
		return MIN2(multiple_of(LLVMGetOperand(v, 0), part, depth + 1) * multiple_of(LLVMGetOperand(v, 1), part, depth + 1), most);
	case LLVMShl: {
		LLVMValueRef by = part_of(LLVMGetOperand(v, 1), &(unsigned){ part });
		const int64_t of = multiple_of(LLVMGetOperand(v, 0), part, depth + 1);
		return LLVMIsAConstantInt(by) && LLVMConstIntGetZExtValue(by) < 20 ? MIN2(of << LLVMConstIntGetZExtValue(by), most) : of;
	}
	default:
		return 1;
	}
}

/* What the lanes make of a number, against a step of something else that is added to it: whether 32 lanes fill the step in even parts, each
 * part as often as the others, and 16 lanes reach only half of the parts */
static bool
fills(const int64_t by_lane[THEIRS], int64_t step)
{
	int64_t part[THEIRS];
	unsigned times[THEIRS], parts = 0, ours = 0;
	step = step < 0 ? -step : step;
	if (step < 2)
		return false;
	for (unsigned k = 0; k < THEIRS; k++) {
		const int64_t at = (((by_lane[k] - by_lane[0]) % step) + step) % step;
		unsigned i = 0;
		while (i < parts && part[i] != at)
			i++;
		if (i == parts) {
			part[parts] = at;
			times[parts++] = 0;
		}
		times[i]++;
		if (k == LANES - 1)
			ours = parts;
	}
	if (parts < 2 || ours * 2 != parts || step % parts != 0)
		return false;
	for (unsigned i = 0; i < parts; i++) {
		/* (all different, and each at a multiple of step / parts: then none is missing) */
		if (part[i] % (step / parts) != 0 || times[i] * parts != THEIRS)
			return false;
	}
	return true;
}

/* A number that the lane has a part in and other values too */
static void
look_at_steps(struct looking *l, const struct sum *s)
{
	for (unsigned i = 0; i < s->count && s->lane && l->found == NULL; i++) {
		const struct hash_entry *counter = _mesa_hash_table_search(l->steps, s->terms[i].value);
		const int64_t step = counter != NULL ? *(const int64_t *)counter->data : multiple_of(s->terms[i].value, s->terms[i].part, 0);
		if (fills(s->by_lane, s->terms[i].times * step))
			l->found = "each of 32 threads takes a part of its own of a step, and 16 leave out half";
	}
}

/* A truth that is the same for all of our lanes and not for all of theirs. `half`: it is another one for all of 16 to 31, as "lane < 16" is.
 * Functions that have work for 16 threads alone ask that, and the others wait: they are right with 16. */
static bool
only_theirs(const struct sum *s, bool *half)
{
	if (!s->known || s->count != 0 || !s->lane)
		return false;
	*half = true;
	for (unsigned k = 1; k < THEIRS; k++) {
		if (k < LANES && s->by_lane[k] != s->by_lane[0])
			return false;
		*half &= k < LANES || s->by_lane[k] != s->by_lane[0];
	}
	return true;
}

/* Whether a block that is come to from one branch alone writes or calls something: that is more than to wait */
static bool
does_something(LLVMBasicBlockRef block, LLVMBasicBlockRef from)
{
	for (LLVMUseRef use = LLVMGetFirstUse(LLVMBasicBlockAsValue(block)); use != NULL; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		if (LLVMIsAInstruction(user) && LLVMIsATerminatorInst(user) && LLVMGetInstructionParent(user) != from)
			return false;
	}
	for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL; i = LLVMGetNextInstruction(i)) {
		const LLVMOpcode op = LLVMGetInstructionOpcode(i);
		if (op == LLVMStore || (op == LLVMCall && strncmp(name_of(LLVMGetCalledValue(i)), "llvm.", 5) != 0))
			return true;
	}
	return false;
}

/* A number as one of `bits`, with its sign or without */
static int64_t
cut_to(int64_t n, unsigned bits, bool sign)
{
	if (bits >= 64)
		return n;
	n &= (1ll << bits) - 1;
	return sign && (n >> (bits - 1) & 1) != 0 ? n - (1ll << bits) : n;
}

/* What an operation makes of two numbers; `good` false: nothing that is known */
static int64_t
calculated(LLVMValueRef v, LLVMOpcode op, int64_t a, int64_t b, unsigned bits, bool *good)
{
	const int64_t ua = cut_to(a, bits, false), ub = cut_to(b, bits, false);
	a = cut_to(a, bits, true);
	b = cut_to(b, bits, true);
	switch (op) {
	case LLVMAdd: return a + b;
	case LLVMSub: return a - b;
	case LLVMMul: return a * b;
	case LLVMAnd: return ua & ub;
	case LLVMOr: return ua | ub;
	case LLVMXor: return ua ^ ub;
	case LLVMShl: *good &= ub < bits; return ub < bits ? cut_to((int64_t)((uint64_t)ua << ub), bits, false) : 0;
	case LLVMLShr: *good &= ub < bits; return ub < bits ? ua >> ub : 0;
	case LLVMAShr: *good &= ub < bits; return ub < bits ? a >> ub : 0;
	case LLVMUDiv: *good &= ub > 0; return ub > 0 ? ua / ub : 0;
	case LLVMURem: *good &= ub > 0; return ub > 0 ? ua % ub : 0;
	case LLVMSDiv: *good &= b > 0; return b > 0 ? a / b : 0;
	case LLVMSRem: *good &= b > 0; return b > 0 ? a % b : 0;
	case LLVMICmp:
		switch (LLVMGetICmpPredicate(v)) {
		case LLVMIntEQ: return ua == ub;
		case LLVMIntNE: return ua != ub;
		case LLVMIntUGT: return ua > ub;
		case LLVMIntUGE: return ua >= ub;
		case LLVMIntULT: return ua < ub;
		case LLVMIntULE: return ua <= ub;
		case LLVMIntSGT: return a > b;
		case LLVMIntSGE: return a >= b;
		case LLVMIntSLT: return a < b;
		case LLVMIntSLE: return a <= b;
		default: break;
		}
		FALLTHROUGH;
	default:
		*good = false;
		return 0;
	}
}

/* A place in memory: the pointer that it is counted from, and the bytes behind it */
static const struct sum *
place_of(struct looking *l, LLVMValueRef v, unsigned depth)
{
	LLVMTypeRef type = LLVMGetGEPSourceElementType(v);
	const struct sum *s = sum_of(l, LLVMGetOperand(v, 0), 0, depth + 1);
	const unsigned n = LLVMGetNumOperands(v);
	for (unsigned i = 1; i < n && s != NULL && s->known; i++) {
		LLVMValueRef index = LLVMGetOperand(v, i);
		uint64_t inner = 0, bytes;
		if (i > 1 && LLVMGetTypeKind(type) == LLVMStructTypeKind) {
			if (!LLVMIsAConstantInt(index))
				return NULL;
			const unsigned field = (unsigned)LLVMConstIntGetZExtValue(index);
			s = added(l, s, number(l, (int64_t)offset_in(type, field)), 1);
			type = LLVMStructGetTypeAtIndex(type, field);
			continue;
		}
		if (i > 1)
			type = LLVMGetElementType(type);
		bytes = size_of(type, &inner);
		const struct sum *at = sum_of(l, index, 0, depth + 1);
		if (bytes == 0 || !at->known)
			return NULL;
		s = added(l, s, at, (int64_t)bytes);
	}
	return s;
}

/* A number of several ways. A loop's counter is what it starts with and a step for each time round; everything else is a value of its own. */
static const struct sum *
phi_of(struct looking *l, LLVMValueRef v, unsigned part, unsigned depth)
{
	/* (while it is looked at what comes round, it is a value of its own) */
	struct sum *own = itself(l, v, part);
	_mesa_hash_table_insert(l->sums[part], v, own);
	const unsigned ways = LLVMCountIncoming(v);
	LLVMValueRef start = NULL;
	int64_t step = 0;
	for (unsigned k = 0; k < ways; k++) {
		const struct sum *round = sum_of(l, LLVMGetIncomingValue(v, k), part, depth + 1);
		const bool counts = round->known && !round->lane && round->count == 1 && round->terms[0].value == v && round->terms[0].times == 1 && round->by_lane[0] != 0;
		if (counts ? step != 0 && step != round->by_lane[0] : start != NULL)
			return own;
		if (counts)
			step = round->by_lane[0];
		else
			start = LLVMGetIncomingValue(v, k);
	}
	if (start == NULL || step == 0 || part != 0)
		return own;     /* (a vector that counts: only the first of its numbers is taken for a counter) */
	int64_t *kept = ralloc(l->memory, int64_t);
	*kept = step;
	_mesa_hash_table_insert(l->steps, v, kept);
	const struct sum *first = sum_of(l, start, part, depth + 1), *all = first->known ? added(l, first, own, 1) : NULL;
	return all != NULL ? all : own;
}

static const struct sum *
instruction(struct looking *l, LLVMValueRef v, unsigned part, unsigned depth)
{
	const LLVMOpcode op = LLVMGetInstructionOpcode(v);
	const struct sum *a, *b, *r = NULL;
	switch (op) {
	case LLVMPHI:
		return phi_of(l, v, part, depth);
	case LLVMGetElementPtr:
		return place_of(l, v, depth);
	case LLVMBitCast: case LLVMFreeze: case LLVMPtrToInt: case LLVMIntToPtr: case LLVMAddrSpaceCast:
		return width_of(v) == 0 && LLVMGetTypeKind(LLVMTypeOf(v)) != LLVMPointerTypeKind ? NULL : sum_of(l, LLVMGetOperand(v, 0), part, depth + 1);
	case LLVMZExt: case LLVMSExt: case LLVMTrunc: {
		if (width_of(v) == 0)
			return NULL;
		a = sum_of(l, LLVMGetOperand(v, 0), part, depth + 1);
		if (!a->known || a->count != 0)
			return a;       /* (a sum that grows beyond its bits is not what is looked for) */
		struct sum *s = new_sum(l);
		*s = *a;
		const unsigned bits = op == LLVMTrunc ? width_of(v) : width_of(LLVMGetOperand(v, 0));
		for (unsigned k = 0; k < THEIRS; k++)
			s->by_lane[k] = cut_to(a->by_lane[k], bits, op == LLVMSExt);
		see_lanes(s);
		return s;
	}
	case LLVMSelect: {
		if (width_of(v) == 0)
			return NULL;
		const struct sum *truth = sum_of(l, LLVMGetOperand(v, 0), LLVMGetTypeKind(LLVMTypeOf(LLVMGetOperand(v, 0))) == LLVMVectorTypeKind ? part : 0, depth + 1);
		a = sum_of(l, LLVMGetOperand(v, 1), part, depth + 1);
		b = sum_of(l, LLVMGetOperand(v, 2), part, depth + 1);
		if (!truth->known || truth->count != 0 || !a->known || a->count != 0 || !b->known || b->count != 0)
			return NULL;
		struct sum *s = number(l, 0);
		for (unsigned k = 0; k < THEIRS; k++)
			s->by_lane[k] = truth->by_lane[k] != 0 ? a->by_lane[k] : b->by_lane[k];
		see_lanes(s);
		return s;
	}
	case LLVMAdd: case LLVMSub: case LLVMMul: case LLVMAnd: case LLVMOr: case LLVMXor: case LLVMShl: case LLVMLShr: case LLVMAShr:
	case LLVMUDiv: case LLVMSDiv: case LLVMURem: case LLVMSRem: case LLVMICmp:
		break;
	default:
		return NULL;
	}
	const unsigned bits = width_of(LLVMGetOperand(v, 0));
	if (bits == 0)
		return NULL;
	a = sum_of(l, LLVMGetOperand(v, 0), part, depth + 1);
	b = sum_of(l, LLVMGetOperand(v, 1), part, depth + 1);
	if (!a->known || !b->known)
		return NULL;
	if (a->count == 0 && b->count == 0) {
		struct sum *s = number(l, 0);
		bool good = true;
		for (unsigned k = 0; k < THEIRS; k++)
			s->by_lane[k] = calculated(v, op, a->by_lane[k], b->by_lane[k], bits, &good);
		see_lanes(s);
		return good ? s : NULL;
	}
	if (op == LLVMAdd || op == LLVMSub)
		return added(l, a, b, op == LLVMAdd ? 1 : -1);
	if (op == LLVMMul && (one_for_all(a) || one_for_all(b)))
		return added(l, number(l, 0), one_for_all(a) ? b : a, one_for_all(a) ? a->by_lane[0] : b->by_lane[0]);
	if (op == LLVMShl && one_for_all(b) && b->by_lane[0] >= 0 && b->by_lane[0] < 32)
		return added(l, number(l, 0), a, 1ll << b->by_lane[0]);
	if (op == LLVMOr) {
		/* a sum, where one has nothing in the bits that the other has something in */
		for (unsigned k = 0; k < 2 && r == NULL; k++) {
			const struct sum *few = k == 0 ? a : b, *other = k == 0 ? b : a;
			int64_t most = 0;
			bool below = few->count == 0;
			for (unsigned i = 0; i < THEIRS; i++) {
				below &= few->by_lane[i] >= 0;
				most = MAX2(most, few->by_lane[i]);
			}
			if (below && !other->lane && other->by_lane[0] == 0 && most < multiple_of(LLVMGetOperand(v, k == 0 ? 1 : 0), part, 0))
				r = added(l, few, other, 1);
		}
	}
	return r;
}

/* The number, or the vector's number `part` */
static const struct sum *
sum_of(struct looking *l, LLVMValueRef v, unsigned part, unsigned depth)
{
	v = part_of(v, &part);
	if (part >= PARTS)
		return new_sum(l);
	const struct hash_entry *seen = _mesa_hash_table_search(l->sums[part], v);
	if (seen != NULL)
		return seen->data;
	const unsigned bits = width_of(v);
	const struct sum *s = NULL;
	if (LLVMIsAConstantInt(v)) {
		if (bits != 0)
			s = number(l, bits == 1 ? LLVMConstIntGetZExtValue(v) != 0 : cut_to((int64_t)LLVMConstIntGetZExtValue(v), bits, true));
	} else if (LLVMIsAInstruction(v) && depth < DEEPEST) {
		s = instruction(l, v, part, depth);
		if (s != NULL && s->known)
			look_at_steps(l, s);
		bool half = false;
		const LLVMOpcode op = LLVMGetInstructionOpcode(v);
		if (s != NULL && bits > 1 && l->found == NULL && (op == LLVMAnd || op == LLVMLShr || op == LLVMUDiv) && only_theirs(s, &half) && half)
			l->found = "the threads 16 to 31 are told from the first 16, to have a part of their own";
	}
	if (s == NULL)
		s = bits != 0 || LLVMGetTypeKind(LLVMTypeOf(v)) == LLVMPointerTypeKind ? itself(l, v, part) : new_sum(l);
	_mesa_hash_table_insert(l->sums[part], v, (void *)s);
	return s;
}

/* ---- the values that a loop's own counter goes through, where they are all known */

/* What `v` is while the phi is `n`; `good` false: something else has a part in it */
static int64_t
while_it_is(LLVMValueRef v, LLVMValueRef phi, int64_t n, bool *good, unsigned depth)
{
	const unsigned bits = width_of(v);
	if (v == phi)
		return n;
	if (LLVMIsAConstantInt(v) && bits != 0)
		return cut_to((int64_t)LLVMConstIntGetZExtValue(v), bits, bits > 1);
	if (!LLVMIsAInstruction(v) || depth > 12 || bits == 0) {
		*good = false;
		return 0;
	}
	const LLVMOpcode op = LLVMGetInstructionOpcode(v);
	if (op == LLVMZExt || op == LLVMSExt || op == LLVMTrunc || op == LLVMFreeze) {
		LLVMValueRef from = LLVMGetOperand(v, 0);
		return cut_to(while_it_is(from, phi, n, good, depth + 1), op == LLVMTrunc || op == LLVMFreeze ? bits : width_of(from), op == LLVMSExt);
	}
	if (LLVMGetNumOperands(v) != 2 || op == LLVMPHI || op == LLVMCall || width_of(LLVMGetOperand(v, 0)) == 0) {
		*good = false;
		return 0;
	}
	const int64_t a = while_it_is(LLVMGetOperand(v, 0), phi, n, good, depth + 1), b = while_it_is(LLVMGetOperand(v, 1), phi, n, good, depth + 1);
	return *good ? calculated(v, op, a, b, width_of(LLVMGetOperand(v, 0)), good) : 0;
}

/* The one phi that a number comes from, with constants alone beside it; NULL: none */
static LLVMValueRef
counter_of(LLVMValueRef v, unsigned depth)
{
	if (!LLVMIsAInstruction(v) || depth > 12)
		return NULL;
	if (LLVMGetInstructionOpcode(v) == LLVMPHI)
		return v;
	LLVMValueRef found = NULL;
	for (int k = 0; k < LLVMGetNumOperands(v) && found == NULL && LLVMGetInstructionOpcode(v) != LLVMCall; k++)
		found = counter_of(LLVMGetOperand(v, k), depth + 1);
	return found;
}

/* Whether a number, the thread or the distance that a call names, comes to be one of 16 to 31 in a loop that begins with a constant. The loop's
 * end is looked for among the branches on the counter alone, in the block that it comes round from. */
static bool
comes_to_theirs(LLVMValueRef v)
{
	LLVMValueRef phi = counter_of(v, 0);
	if (phi == NULL || LLVMCountIncoming(phi) != 2 || width_of(phi) == 0)
		return false;
	LLVMValueRef way[2] = { LLVMGetIncomingValue(phi, 0), LLVMGetIncomingValue(phi, 1) };
	const unsigned first = LLVMIsAConstantInt(way[0]) ? 0 : 1;
	if (!LLVMIsAConstantInt(way[first]) || LLVMIsAConstantInt(way[1 - first]))
		return false;
	LLVMValueRef end = LLVMGetBasicBlockTerminator(LLVMGetIncomingBlock(phi, 1 - first));
	const bool ends = end != NULL && LLVMGetInstructionOpcode(end) == LLVMCondBr;
	int64_t n = cut_to((int64_t)LLVMConstIntGetZExtValue(way[first]), width_of(phi), true);
	for (unsigned turn = 0; turn < 2 * THEIRS; turn++) {
		bool good = true;
		const int64_t named = while_it_is(v, phi, n, &good, 0);
		if (!good || named < 0 || named >= THEIRS)
			return false;
		if (named >= LANES)
			return true;
		if (!ends)
			return false;   /* nobody knows how far it goes */
		const int64_t next = while_it_is(way[1 - first], phi, n, &good, 0);
		const bool yes = while_it_is(LLVMGetCondition(end), phi, n, &good, 0) != 0;
		if (!good || LLVMGetSuccessor(end, yes ? 0 : 1) != LLVMGetInstructionParent(phi))
			return false;
		n = next;
	}
	return false;
}

static void
look_at_call(struct looking *l, LLVMValueRef v)
{
	const char *name = name_of(LLVMGetCalledValue(v));
	if (strncmp(name, "air.simd_shuffle", 16) != 0 && strncmp(name, "air.simd_broadcast.", 19) != 0)
		return;
	if (LLVMGetNumArgOperands(v) != 2)
		return;
	LLVMValueRef which = LLVMGetArgOperand(v, 1);
	bool theirs = comes_to_theirs(which);
	const struct sum *s = sum_of(l, which, 0, 0);
	if (!theirs && s->known && s->count == 0 && s->lane && (strncmp(name + 16, ".", 1) == 0 || strncmp(name, "air.simd_broadcast.", 19) == 0)) {
		/* a thread for each lane: all 32 find one, and some of ours do not. (Where the last of 32 finds none, as with the next thread, the
		 * function minds that itself or does not care.) */
		bool all = true, beyond = false;
		for (unsigned k = 0; k < THEIRS; k++) {
			all &= s->by_lane[k] >= 0 && s->by_lane[k] < THEIRS;
			beyond |= k < LANES && s->by_lane[k] >= LANES;
		}
		theirs = all && beyond;
	}
	if (theirs)
		l->found = "a thread asks for the value of one of the threads 16 to 31";
}

/* The place of a thread in its SIMD group */
static const struct sum *
the_lane(struct looking *l)
{
	struct sum *s = number(l, 0);
	for (unsigned k = 0; k < THEIRS; k++)
		s->by_lane[k] = k;
	see_lanes(s);
	return s;
}

/* A function's instructions, and those of the functions that it calls. `lane`: its argument that is the lane, or NULL; or it is called with
 * numbers that the lane alone makes, by `call` in the function that `l` is for. */
static void
look_at(struct looking *l, LLVMValueRef function, LLVMValueRef lane, LLVMValueRef call)
{
	struct looking inner = { .memory = l->memory, .calls = l->calls + 1 };
	inner.steps = _mesa_pointer_hash_table_create(l->memory);
	/* twice: what is counted from a loop's counter may be come to before it is known for one */
	for (unsigned time = 0; time < 2; time++) {
		for (unsigned part = 0; part < PARTS; part++)
			inner.sums[part] = _mesa_pointer_hash_table_create(l->memory);
		inner.found = NULL;
		if (lane != NULL)
			_mesa_hash_table_insert(inner.sums[0], lane, (void *)the_lane(&inner));
		for (unsigned k = 0; call != NULL && k < LLVMGetNumArgOperands(call) && k < LLVMCountParams(function); k++) {
			LLVMValueRef given = LLVMGetArgOperand(call, k);
			if (width_of(given) == 0 || LLVMGetTypeKind(LLVMTypeOf(given)) == LLVMVectorTypeKind)
				continue;
			const struct sum *s = sum_of(l, given, 0, 0);
			if (s->known && s->count == 0)
				_mesa_hash_table_insert(inner.sums[0], LLVMGetParam(function, k), (void *)s);
		}
		for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(function); block != NULL; block = LLVMGetNextBasicBlock(block)) {
			for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL; i = LLVMGetNextInstruction(i)) {
				const unsigned parts = width_of(i) != 0 && LLVMGetTypeKind(LLVMTypeOf(i)) == LLVMVectorTypeKind ? LLVMGetVectorSize(LLVMTypeOf(i)) : 1;
				for (unsigned part = 0; part < MIN2(parts, PARTS); part++)
					sum_of(&inner, i, part, 0);
			}
		}
	}
	for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(function); block != NULL && inner.found == NULL; block = LLVMGetNextBasicBlock(block)) {
		for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL && inner.found == NULL; i = LLVMGetNextInstruction(i)) {
			const LLVMOpcode op = LLVMGetInstructionOpcode(i);
			LLVMValueRef truth = op == LLVMCondBr ? LLVMGetCondition(i) : op == LLVMSelect ? LLVMGetOperand(i, 0) : NULL;
			if (truth != NULL) {
				bool half = false;
				const struct sum *s = sum_of(&inner, truth, 0, 0);
				if (only_theirs(s, &half) && (!half || (op == LLVMCondBr && does_something(LLVMGetSuccessor(i, s->by_lane[0] != 0 ? 1 : 0), block))))
					inner.found = "something is left to the threads 16 to 31";
			}
			if (op != LLVMCall)
				continue;
			look_at_call(&inner, i);
			LLVMValueRef called = LLVMIsAFunction(LLVMGetCalledValue(i));
			if (called != NULL && !LLVMIsDeclaration(called) && inner.calls < AIR_DEPTH)
				look_at(&inner, called, NULL, i);
		}
	}
	if (l->found == NULL)
		l->found = inner.found;
}

/* ---- threadgroups that are one SIMD group of 32 and two of 16
 *
 * A threadgroup of 17 to 32 threads is one SIMD group on Apple's GPUs. A kernel made for that adds up what its threads have with one call, and
 * writes the sum to the threadgroup's place. Here two SIMD groups have half of the sum each, and one of them writes last. Nothing in such a
 * kernel tells it until the size of its threadgroups is known, which is when it is dispatched. */

struct following {
	LLVMValueRef function;
	uint32_t threads;               /* the arguments that are not the same for all threads of a threadgroup, a bit for each */
	uint32_t lanes;                 /* and of these the ones that say which thread of its SIMD group one is */
	LLVMValueRef groups;            /* the argument that says how many SIMD groups a threadgroup has, or NULL */
	struct hash_table *differs;     /* what was found of a value: 1 no, 2 yes */
	struct hash_table *reduced;
};

enum { NO = 1, YES };

static LLVMOpcode
opcode_of(LLVMValueRef v)
{
	return LLVMIsAInstruction(v) ? LLVMGetInstructionOpcode(v) : 0;
}

/* Whether a value may be another one for another thread of the threadgroup. What is not known may. */
static bool
differs(struct following *f, LLVMValueRef v, unsigned depth)
{
	if (LLVMIsAConstant(v) || LLVMIsABasicBlock(v))
		return false;
	for (unsigned k = 0; LLVMIsAArgument(v) && k < LLVMCountParams(f->function); k++) {
		if (LLVMGetParam(f->function, k) == v)
			return k >= 32 || (f->threads >> k & 1) != 0;
	}
	const LLVMOpcode op = opcode_of(v);
	if (op == 0 || depth > DEEPEST)
		return true;
	const struct hash_entry *seen = _mesa_hash_table_search(f->differs, v);
	if (seen != NULL)
		return (uintptr_t)seen->data == YES;
	_mesa_hash_table_insert(f->differs, v, (void *)(uintptr_t)YES);
	bool yes = op == LLVMPHI || op == LLVMAlloca || op == LLVMAtomicRMW || op == LLVMAtomicCmpXchg;
	if (op == LLVMCall)
		yes = strncmp(name_of(LLVMGetCalledValue(v)), "air.get_", 8) != 0 && strncmp(name_of(LLVMGetCalledValue(v)), "air.convert.", 12) != 0
			&& strncmp(name_of(LLVMGetCalledValue(v)), "air.is_null_", 12) != 0;
	if (op == LLVMLoad) /* (what threads have put there is not known) */
		yes = LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(v, 0))) != 2;
	const int n = op == LLVMCall ? (int)LLVMGetNumArgOperands(v) : LLVMGetNumOperands(v);
	for (int k = 0; k < n && !yes; k++)
		yes = differs(f, LLVMGetOperand(v, (unsigned)k), depth + 1);
	_mesa_hash_table_insert(f->differs, v, (void *)(uintptr_t)(yes ? YES : NO));
	return yes;
}

/* Whether what the threads of a SIMD group have together has a part in a value */
static bool
reduced(struct following *f, LLVMValueRef v, unsigned depth)
{
	static const char *const calls[] = { "sum", "product", "min", "max", "and", "or", "xor" };
	const LLVMOpcode op = opcode_of(v);
	if (op == 0 || op == LLVMLoad || depth > DEEPEST)
		return false;
	const struct hash_entry *seen = _mesa_hash_table_search(f->reduced, v);
	if (seen != NULL)
		return (uintptr_t)seen->data == YES;
	_mesa_hash_table_insert(f->reduced, v, (void *)(uintptr_t)NO);
	bool yes = false;
	const char *name = op == LLVMCall ? name_of(LLVMGetCalledValue(v)) : "";
	if (strncmp(name, "air.simd_", 9) == 0) {
		for (unsigned k = 0; k < ARRAY_SIZE(calls); k++)
			yes |= strncmp(name + 9, calls[k], strlen(calls[k])) == 0 && name[9 + strlen(calls[k])] == '.';
		yes &= differs(f, LLVMGetArgOperand(v, 0), 0);
	}
	const int n = op == LLVMCall ? (int)LLVMGetNumArgOperands(v) : LLVMGetNumOperands(v);
	for (int k = 0; k < n && !yes; k++)
		yes = reduced(f, LLVMGetOperand(v, (unsigned)k), depth + 1);
	_mesa_hash_table_insert(f->reduced, v, (void *)(uintptr_t)(yes ? YES : NO));
	return yes;
}

/* Whether a block can be come to from another one */
static bool
leads_to(struct looking *l, LLVMBasicBlockRef from, LLVMBasicBlockRef to)
{
	struct hash_table *been = _mesa_pointer_hash_table_create(l->memory);
	LLVMBasicBlockRef waiting[256];
	unsigned count = 0;
	waiting[count++] = from;
	while (count > 0) {
		LLVMBasicBlockRef block = waiting[--count];
		if (block == to)
			return true;
		if (_mesa_hash_table_search(been, block) != NULL)
			continue;
		_mesa_hash_table_insert(been, block, block);
		LLVMValueRef end = LLVMGetBasicBlockTerminator(block);
		for (unsigned k = 0; end != NULL && k < LLVMGetNumSuccessors(end); k++) {
			if (count == ARRAY_SIZE(waiting))
				return true;
			waiting[count++] = LLVMGetSuccessor(end, k);
		}
	}
	return false;
}

/* Whether something out of the threadgroup's memory has a part in a value: the SIMD groups may have put their parts together there */
static bool
out_of_group(struct hash_table *seen, LLVMValueRef v)
{
	const LLVMOpcode op = opcode_of(v);
	if (op == 0 || _mesa_hash_table_search(seen, v) != NULL)
		return false;
	_mesa_hash_table_insert(seen, v, v);
	if (op == LLVMLoad)
		return is_of_group(LLVMTypeOf(LLVMGetOperand(v, 0)));
	const int n = op == LLVMCall ? (int)LLVMGetNumArgOperands(v) : LLVMGetNumOperands(v);
	for (int k = 0; k < n; k++) {
		if (out_of_group(seen, LLVMGetOperand(v, (unsigned)k)))
			return true;
	}
	return false;
}

/* Which way a branch goes that asks how many SIMD groups a threadgroup has, where that is two: 0 or 1, or -1 for any other branch */
static int
way_of_two(struct following *f, LLVMValueRef end)
{
	LLVMValueRef truth = LLVMGetInstructionOpcode(end) == LLVMCondBr ? LLVMGetCondition(end) : NULL;
	if (truth == NULL || opcode_of(truth) != LLVMICmp || f->groups == NULL)
		return -1;
	LLVMValueRef a = LLVMGetOperand(truth, 0), b = LLVMGetOperand(truth, 1);
	while (opcode_of(a) == LLVMZExt || opcode_of(a) == LLVMTrunc)
		a = LLVMGetOperand(a, 0);
	if (a != f->groups || !LLVMIsAConstantInt(b))
		return -1;
	const uint64_t with = LLVMConstIntGetZExtValue(b);
	switch (LLVMGetICmpPredicate(truth)) {
	case LLVMIntEQ: return with == 2 ? 0 : 1;
	case LLVMIntNE: return with != 2 ? 0 : 1;
	case LLVMIntUGT: case LLVMIntSGT: return 2 > with ? 0 : 1;
	case LLVMIntUGE: case LLVMIntSGE: return 2 >= with ? 0 : 1;
	case LLVMIntULT: case LLVMIntSLT: return 2 < with ? 0 : 1;
	case LLVMIntULE: case LLVMIntSLE: return 2 <= with ? 0 : 1;
	default: return -1;
	}
}

/* The blocks that threads come to in a threadgroup of two SIMD groups */
static struct hash_table *
reached_by_two(struct looking *l, struct following *f)
{
	struct hash_table *reached = _mesa_pointer_hash_table_create(l->memory);
	bool more = true;
	_mesa_hash_table_insert(reached, LLVMGetEntryBasicBlock(f->function), l);
	while (more) {
		more = false;
		for (LLVMBasicBlockRef b = LLVMGetFirstBasicBlock(f->function); b != NULL; b = LLVMGetNextBasicBlock(b)) {
			LLVMValueRef end = _mesa_hash_table_search(reached, b) != NULL ? LLVMGetBasicBlockTerminator(b) : NULL;
			const int way = end != NULL ? way_of_two(f, end) : -1;
			for (unsigned k = 0; end != NULL && k < LLVMGetNumSuccessors(end); k++) {
				LLVMBasicBlockRef next = LLVMGetSuccessor(end, k);
				if ((way >= 0 && k != (unsigned)way) || _mesa_hash_table_search(reached, next) != NULL)
					continue;
				_mesa_hash_table_insert(reached, next, l);
				more = true;
			}
		}
	}
	return reached;
}

/* Whether some of a threadgroup's threads are kept from a block by more than their place in the SIMD group: then one of them may be the only one
 * that comes there. That is right with groups of any size if what it writes was put together in the threadgroup's memory (out_of_group()) */
static bool
for_some_threads(struct looking *l, struct following *f, LLVMBasicBlockRef block)
{
	for (LLVMBasicBlockRef b = LLVMGetFirstBasicBlock(f->function); b != NULL; b = LLVMGetNextBasicBlock(b)) {
		LLVMValueRef end = LLVMGetBasicBlockTerminator(b);
		const LLVMOpcode op = end != NULL ? LLVMGetInstructionOpcode(end) : 0;
		if (op == LLVMSwitch && differs(f, LLVMGetOperand(end, 0), 0))
			return true;
		if (op != LLVMCondBr)
			continue;
		LLVMValueRef truth = LLVMGetCondition(end);
		if (!differs(f, truth, 0))
			continue;
		if (opcode_of(truth) == LLVMCall && strncmp(name_of(LLVMGetCalledValue(truth)), "air.simd_is_first", 17) == 0)
			continue;
		const uint32_t threads = f->threads;
		struct hash_table *before = f->differs;
		f->threads &= ~f->lanes;
		f->differs = _mesa_pointer_hash_table_create(l->memory);
		const bool more = differs(f, truth, 0);
		f->threads = threads;
		f->differs = before;
		if (more && leads_to(l, LLVMGetSuccessor(end, 0), block) != leads_to(l, LLVMGetSuccessor(end, 1), block))
			return true;
	}
	return false;
}

/* One SIMD group of theirs in a threadgroup and two of ours: whether something made of all its threads goes to one place */
static bool
writes_for_all(struct looking *l, struct following *f)
{
	struct hash_table *reached = reached_by_two(l, f);
	for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(f->function); block != NULL; block = LLVMGetNextBasicBlock(block)) {
		if (_mesa_hash_table_search(reached, block) == NULL)
			continue;
		for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != NULL; i = LLVMGetNextInstruction(i)) {
			const LLVMOpcode op = LLVMGetInstructionOpcode(i);
			bool one = false;
			if (op == LLVMStore) {
				one = reduced(f, LLVMGetOperand(i, 0), 0) && LLVMGetPointerAddressSpace(LLVMTypeOf(LLVMGetOperand(i, 1))) != 0
					&& !differs(f, LLVMGetOperand(i, 1), 0);
			} else if (op == LLVMCall && strncmp(name_of(LLVMGetCalledValue(i)), "air.write_texture_", 18) == 0) {
				bool same = true;
				for (unsigned k = 0; k < LLVMGetNumArgOperands(i); k++) {
					const bool made = reduced(f, LLVMGetArgOperand(i, k), 0);
					one |= made;
					same &= made || !differs(f, LLVMGetArgOperand(i, k), 0);
				}
				one &= same;
			}
			if (!one)
				continue;
			struct hash_table *seen = _mesa_pointer_hash_table_create(l->memory);
			bool together = false;
			for (int k = 0; k < LLVMGetNumOperands(i) && !together; k++)
				together = out_of_group(seen, LLVMGetOperand(i, (unsigned)k));
			if (!together || !for_some_threads(l, f, block))
				return true;
		}
	}
	return false;
}

/* The arguments that say which thread it is, and which of them say it within the SIMD group */
static bool
says_thread(const char *kind, bool *lane)
{
	*lane = strcmp(kind, "air.thread_index_in_simdgroup") == 0;
	return *lane || strcmp(kind, "air.simdgroup_index_in_threadgroup") == 0 || strcmp(kind, "air.thread_index_in_threadgroup") == 0
		|| strcmp(kind, "air.thread_position_in_threadgroup") == 0 || strcmp(kind, "air.thread_position_in_grid") == 0
		|| strcmp(kind, "air.thread_index_in_quadgroup") == 0 || strcmp(kind, "air.quadgroup_index_in_threadgroup") == 0 || strcmp(kind, "air.stage_in") == 0;
}

/* The function that is translated is refused if it counts on SIMD groups of 32 threads and does not ask how many they have. `arguments`: what the
 * module says of each of its arguments. */
void
refuse_made_for_32(struct translator *t, LLVMValueRef function, LLVMValueRef *arguments, unsigned count)
{
	LLVMValueRef lane = NULL;
	struct following f = { .function = function };
	/* threadgroups of so few threads are one SIMD group, the same one here as there */
	LLVMAttributeRef most = LLVMGetStringAttributeAtIndex(function, LLVMAttributeFunctionIndex, "max-work-group-size", 19);
	unsigned length = 0;
	if (most != NULL && atoi(LLVMGetStringAttributeValue(most, &length)) <= LANES)
		return;
	const uint16_t *size = t->b.shader->info.workgroup_size;
	const unsigned threads = t->kernel == NULL ? 0 : t->kernel->any_size ? t->kernel->threads_at_most : size[0] * size[1] * size[2];
	if (threads != 0 && threads <= LANES)
		return;
	for (unsigned k = 0; k < count; k++) {
		LLVMValueRef parts[64];
		const unsigned n = arguments[k] != NULL && LLVMIsAMDNode(arguments[k]) != NULL ? LLVMGetMDNodeNumOperands(arguments[k]) : 0;
		if (n < 2 || n > ARRAY_SIZE(parts))
			continue;
		LLVMGetMDNodeOperands(arguments[k], parts);
		const char *kind = parts[1] != NULL ? LLVMGetMDString(parts[1], &length) : NULL;
		if (kind == NULL || parts[0] == NULL || !LLVMIsAConstantInt(parts[0]) || LLVMConstIntGetZExtValue(parts[0]) >= LLVMCountParams(function))
			continue;
		LLVMValueRef argument = LLVMGetParam(function, (unsigned)LLVMConstIntGetZExtValue(parts[0]));
		const bool used = LLVMGetFirstUse(argument) != NULL;
		if (used && (strcmp(kind, "air.threads_per_simdgroup") == 0 || strcmp(kind, "air.thread_execution_width") == 0))
			return;
		if (used && strcmp(kind, "air.thread_index_in_simdgroup") == 0)
			lane = argument;
		if (used && strcmp(kind, "air.simdgroups_per_threadgroup") == 0)
			f.groups = argument;
		bool within;
		const unsigned number = (unsigned)LLVMConstIntGetZExtValue(parts[0]);
		if (says_thread(kind, &within) && number < 32) {
			f.threads |= 1u << number;
			f.lanes |= within ? 1u << number : 0;
		}
	}
	for (LLVMValueRef other = LLVMGetFirstFunction(t->module); other != NULL; other = LLVMGetNextFunction(other)) {
		if (strncmp(name_of(other), "air.get_simdgroup_size.", 23) == 0)
			return;
	}
	struct looking l = { .memory = ralloc_context(NULL) };
	look_at(&l, function, lane, NULL);
	f.differs = _mesa_pointer_hash_table_create(l.memory);
	f.reduced = _mesa_pointer_hash_table_create(l.memory);
	const bool two = l.found == NULL && threads > LANES && threads <= THEIRS && !t->kernel->any_size && writes_for_all(&l, &f);
	ralloc_free(l.memory);
	if (l.found != NULL)
		fail(t, "a function made for SIMD groups of 32 threads, where this GPU's have %u, and it does not ask how many: %s", LANES, l.found);
	else if (two)
		fail(t, "a function made for SIMD groups of 32 threads, where this GPU's have %u, and it does not ask how many: a threadgroup of %u is two of them here, "
		     "and each writes its half to the same place", LANES, threads);
}
