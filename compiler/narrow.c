// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* narrow.c: bytes and 16-bit numbers beside each other come with one lookup.
 *
 * The TMU gives a lane one number of 8 or 16 bits in a lookup, or up to four words, in the same time. So the three bytes of a pixel would take three lookups, and a row of five
 * 16-bit pixels five. Here such a row is read as the words that it lies in, and shifted to where it begins:
 *
 *	word j of the row = (w[j] >> s) | (w[j + 1] << (32 - s)),	s = 8 * (the row's address & 3)
 *
 * (as (w << 1) << (31 - s), for a shift by 32 would be one by 0). What is known of the address makes that shorter: nothing is to be shifted where s is known to be 0.
 *
 * How many words. A row of n bytes lies in (s / 8 + n + 3) / 4 of them, and all lanes ask for as many as the worst s takes. For another s the last word is one that
 * nobody asked for. It is there, unless the row is a buffer's end and the buffer's end that of the memory: the plug-in looks (`behind`), and takes a program without
 * this. It also looks whether the buffer is bound at a multiple of four bytes: what is known here of an address is counted from there.
 *
 * Nothing that may write to a buffer, or waits for others that do, lies between the reads that are put together: they are all done where the first one was. */
#include "compiler/nir/nir_builder.h"
#include "pipeline.h"
#include "narrow.h"

enum { MOST_READS = 128, MOST_TERMS = 6, MOST_WORDS = 4 };

/* A sum of things times constants, and a constant */
struct place {
	unsigned count;
	struct { nir_scalar what; uint32_t times; } term[MOST_TERMS];
	uint32_t at;
};

struct read {
	nir_intrinsic_instr *load;
	struct place place;
	uint32_t buffer;
	unsigned bytes, order;
};

static bool
add_terms(struct place *p, nir_scalar s, uint32_t times, unsigned deep)
{
	s = nir_scalar_chase_movs(s);
	if (nir_scalar_is_const(s)) {
		p->at += times * (uint32_t)nir_scalar_as_uint(s);
		return true;
	}
	if (nir_scalar_is_alu(s) && deep < 8 && s.def->bit_size == 32) {
		const nir_op op = nir_scalar_alu_op(s);
		if (op == nir_op_iadd)
			return add_terms(p, nir_scalar_chase_alu_src(s, 0), times, deep + 1) && add_terms(p, nir_scalar_chase_alu_src(s, 1), times, deep + 1);
		if (op == nir_op_ineg)
			return add_terms(p, nir_scalar_chase_alu_src(s, 0), 0u - times, deep + 1);
		if (op == nir_op_ishl || op == nir_op_imul || op == nir_op_amul) {
			for (unsigned k = op == nir_op_ishl; k < 2; k++) {
				const nir_scalar by = nir_scalar_chase_movs(nir_scalar_chase_alu_src(s, k));
				if (nir_scalar_is_const(by)) {
					const uint32_t n = (uint32_t)nir_scalar_as_uint(by);
					return add_terms(p, nir_scalar_chase_alu_src(s, 1 - k), op == nir_op_ishl ? times << (n & 31) : times * n, deep + 1);
				}
			}
		}
	}
	for (unsigned k = 0; k < p->count; k++) {
		if (nir_scalar_equal(p->term[k].what, s)) {
			p->term[k].times += times;
			return true;
		}
	}
	if (p->count == MOST_TERMS)
		return false;
	p->term[p->count].what = s;
	p->term[p->count++].times = times;
	return true;
}

/* Whether two places differ by a constant alone */
static bool
beside(const struct place *a, const struct place *b)
{
	if (a->count != b->count)
		return false;
	for (unsigned k = 0; k < a->count; k++) {
		bool found = false;
		for (unsigned i = 0; i < b->count && !found; i++)
			found = nir_scalar_equal(a->term[k].what, b->term[i].what) && a->term[k].times == b->term[i].times;
		if (!found)
			return false;
	}
	return true;
}

/* How many lookups a read is by itself */
static unsigned
lookups_alone(const nir_intrinsic_instr *load)
{
	const unsigned align = nir_intrinsic_align(load), bytes = load->def.num_components * load->def.bit_size / 8;
	return align >= 4 && bytes >= 4 ? DIV_ROUND_UP(bytes, 16) + (bytes % 4 != 0) : bytes / MIN2(align, load->def.bit_size / 8);
}

/* The words that a row of `bytes` needs: where it begins in a word is `shift` bytes, or, where that is -1, any multiple of `step` */
static unsigned
words_of(unsigned bytes, int shift, unsigned step)
{
	return ((shift >= 0 ? (unsigned)shift : 4 - step) + bytes + 3) / 4;
}

static int
by_place(const void *a, const void *b)
{
	const struct read *x = a, *y = b;
	const int32_t apart = (int32_t)(x->place.at - y->place.at);
	return apart != 0 ? (apart > 0) - (apart < 0) : (x->order > y->order) - (x->order < y->order);
}

/* `count` reads, in the order of their places, become one of `words` words */
static void
join(nir_builder *b, struct read *r, unsigned count, int shift, unsigned step, unsigned words)
{
	unsigned first = 0, bytes = 0;
	enum gl_access_qualifier access = ACCESS_NON_WRITEABLE | ACCESS_CAN_REORDER | ACCESS_CAN_SPECULATE | ACCESS_NON_READABLE;
	for (unsigned k = 0; k < count; k++) {
		first = r[k].order < r[first].order ? k : first;
		bytes = MAX2(bytes, r[k].place.at - r[0].place.at + r[k].bytes);
		access &= nir_intrinsic_access(r[k].load);
	}
	b->cursor = nir_before_instr(&r[first].load->instr);
	nir_def *at = nir_iadd_imm(b, r[first].load->src[1].ssa, (int32_t)(r[0].place.at - r[first].place.at));
	nir_def *start = shift < 0 ? nir_iand_imm(b, at, ~3u) : nir_iadd_imm(b, at, -shift);
	nir_def *w = nir_load_ssbo(b, words, 32, r[first].load->src[0].ssa, start, .align_mul = 4, .align_offset = 0, .access = access);
	nir_def *by = shift < 0 ? nir_ishl_imm(b, at, 3) : NULL, *back = shift < 0 ? nir_inot(b, by) : NULL; /* (a shift takes the last five bits) */
	nir_def *row[MOST_WORDS] = { NULL };
	for (unsigned j = 0; j * 4 < bytes; j++) {
		const unsigned held = MIN2(bytes - j * 4, 4); /* bytes of this one that anybody wants */
		nir_def *low = nir_channel(b, w, j), *high = NULL;
		if (j + 1 < words && held + (shift < 0 ? 4 - step : (unsigned)shift) > 4)
			high = nir_channel(b, w, j + 1);
		if (shift < 0) {
			row[j] = nir_ushr(b, low, by);
			if (high != NULL)
				row[j] = nir_ior(b, row[j], nir_ishl(b, nir_ishl_imm(b, high, 1), back));
		} else {
			row[j] = nir_ushr_imm(b, low, 8 * shift);
			if (high != NULL)
				row[j] = nir_ior(b, row[j], nir_ishl_imm(b, high, 32 - 8 * shift));
		}
	}
	for (unsigned k = 0; k < count; k++) {
		nir_def *numbers[NIR_MAX_VEC_COMPONENTS];
		const unsigned size = r[k].load->def.bit_size;
		b->cursor = nir_before_instr(&r[k].load->instr);
		for (unsigned c = 0; c < r[k].load->def.num_components; c++) {
			const unsigned e = r[k].place.at - r[0].place.at + c * size / 8;
			numbers[c] = nir_u2uN(b, nir_ushr_imm(b, row[e / 4], 8 * (e % 4)), size);
		}
		nir_def_replace(&r[k].load->def, nir_vec(b, numbers, r[k].load->def.num_components));
	}
}

/* Reads that differ by a constant alone, sorted */
static bool
join_row(nir_builder *b, struct read *r, unsigned count, uint32_t *behind)
{
	bool progress = false;
	for (unsigned from = 0; from < count;) {
		int shift = -1;
		unsigned step = 1, best = 0, words = 0, alone = 0, bytes = 0;
		for (unsigned k = from; k < count; k++) { /* what is known of one read's place holds for the others too */
			const uint32_t mul = nir_intrinsic_align_mul(r[k].load), off = nir_intrinsic_align_offset(r[k].load) - (r[k].place.at - r[from].place.at);
			if (mul >= 4)
				shift = off & 3;
			else if (mul == 2 && (off & 1) == 0)
				step = 2;
		}
		for (unsigned k = from; k < count; k++) {
			const uint32_t e = r[k].place.at - r[from].place.at;
			if (e + r[k].bytes > 4 * MOST_WORDS || e % (r[k].load->def.bit_size / 8) != 0 || r[k].load->def.bit_size != r[from].load->def.bit_size)
				break;
			bytes = MAX2(bytes, e + r[k].bytes);
			const unsigned n = words_of(bytes, shift, step);
			alone += lookups_alone(r[k].load);
			if (n > MOST_WORDS)
				break;
			if ((behind == NULL && shift < 0) || /* (nor is it known then where the buffer begins) */ alone <= (b->shader->reads_on ? 1 : n))
				continue;
			best = k + 1 - from;
			words = n;
		}
		if (best == 0) {
			from++;
			continue;
		}
		if (shift < 0)
			*behind |= 1u << r[from].buffer;
		join(b, r + from, best, shift, step, words);
		from += best;
		progress = true;
	}
	return progress;
}

/* Whether reads before and after it have to stay so */
static bool
is_between(const nir_instr *instr)
{
	if (instr->type == nir_instr_type_call)
		return true;
	if (instr->type != nir_instr_type_intrinsic)
		return false;
	const nir_intrinsic_instr *i = nir_instr_as_intrinsic(instr);
	switch (i->intrinsic) {
	case nir_intrinsic_store_shared: case nir_intrinsic_shared_atomic: case nir_intrinsic_shared_atomic_swap: case nir_intrinsic_store_scratch: case nir_intrinsic_store_reg:
		return false;
	case nir_intrinsic_barrier:
		return true;
	default:
		return !nir_intrinsic_infos[i->intrinsic].has_dest || nir_intrinsic_has_atomic_op(i);
	}
}

static bool
join_some(nir_builder *b, struct read *reads, unsigned count, uint32_t *behind)
{
	bool progress = false, *done = calloc(count, sizeof(bool));
	struct read *row = malloc(count * sizeof(*row));
	for (unsigned k = 0; k < count && done != NULL && row != NULL; k++) {
		unsigned n = 0;
		if (done[k])
			continue;
		for (unsigned i = k; i < count; i++) {
			if (!done[i] && reads[i].buffer == reads[k].buffer && beside(&reads[i].place, &reads[k].place)) {
				row[n++] = reads[i];
				done[i] = true;
			}
		}
		if (n > 1 || row[0].load->def.num_components > 1) {
			qsort(row, n, sizeof(*row), by_place);
			progress |= join_row(b, row, n, behind);
		}
	}
	free(row);
	free(done);
	return progress;
}

bool
join_narrow(nir_shader *s, uint32_t *behind)
{
	nir_function_impl *impl = nir_shader_get_entrypoint(s);
	nir_builder b = nir_builder_create(impl);
	struct read *reads = malloc(MOST_READS * sizeof(*reads));
	bool progress = false;
	nir_foreach_block(block, impl) {
		unsigned count = 0;
		if (reads == NULL)
			break;
		nir_foreach_instr_safe(instr, block) {
			if (is_between(instr) || count == MOST_READS) {
				progress |= join_some(&b, reads, count, behind);
				count = 0;
			}
			if (instr->type != nir_instr_type_intrinsic || nir_instr_as_intrinsic(instr)->intrinsic != nir_intrinsic_load_ssbo)
				continue;
			nir_intrinsic_instr *load = nir_instr_as_intrinsic(instr);
			struct read *r = &reads[count];
			if ((load->def.bit_size != 8 && load->def.bit_size != 16) || !nir_src_is_const(load->src[0]) || nir_src_as_uint(load->src[0]) >= V3DC_PLACES
			    || (nir_intrinsic_access(load) & (ACCESS_VOLATILE | ACCESS_COHERENT)) != 0)
				continue;
			*r = (struct read){ .load = load, .buffer = (uint32_t)nir_src_as_uint(load->src[0]), .bytes = load->def.num_components * load->def.bit_size / 8u, .order = count };
			count += add_terms(&r->place, nir_get_scalar(load->src[1].ssa, 0), 1, 0);
		}
		progress |= join_some(&b, reads, count, behind);
	}
	free(reads);
	return nir_progress(progress, impl, nir_metadata_control_flow);
}
