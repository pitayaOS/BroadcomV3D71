// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* counts.c: do the words of a buffer that the compiler says do not count (v3dc_used) really not count? A kept program is found by the others alone, so a word that is missing among them would be a
 * wrong picture. Functions whose way goes by their buffers, each with contents at random; and each contents twice, in two processes that know nothing of each other:
 *   counts <compiler library> make <seed> <rounds> <function>...             the contents as they are: a line for each, with the words that count and a digest of all that came out
 *   counts <compiler library> fill <seed> <rounds> <lines of make> <filling> <function>...     the same contents, but with other numbers in all words that do not count: the same programs, or it is wrong.
 *     (Other words may be told: where one of two numbers is enough to decide, the first that does is the one that counts, and another number in the other one may be such a one as well)
 *   counts <compiler library> one <seed> <rounds> <lines of make> <function>...    and one word that counts changed at a time: how many of these make another program (all others count for nothing)
 *   counts <compiler library> moves <seed> <rounds> <values> <function>...    numbers that move (v3dc_options.fragment_moves): each number that counts left open, one at a time and then all of them. If that is, with the
 *     present number put in, the very program that is made for it, it has to be that for all others of its kind too: so many tries each, or it is wrong
 *   counts <compiler library> still <function>...    v3dc_pipeline.fragment_still of a function of our own whose buffer 0 has a number at byte 4: of the program that is made for a number, and of one that leaves
 *     it open: as long as the number takes part in which pixels are given up, the second must not say that nothing that moves does. A line for each: both, and whether they are one program
 * <function>: <vertex.bc>+<fragment.bc> of our own, or a file of what a process asked for (*.v3dca, tools/given.sh collect), of which those with contents are taken.
 * With files of the last kind half of the words that are changed get what another file of the same functions has there: numbers that a program of macOS's does put there. */
#include "pipeline.h"
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { MOST = 1024, MOST_BYTES = 1 << 14 };
struct function {
	const char *name;
	void *vertex, *fragment;
	size_t vertex_bytes, fragment_bytes;
	struct v3dc_options options;    /* its known[].bytes are places in `contents` */
	uint8_t contents[MOST_BYTES];
	uint32_t bytes;                 /* of the contents: words of four */
	uint32_t like;                  /* a digest of what it is, without the contents */
};
static struct function *functions[MOST];
static unsigned count;
static struct v3dc_pipeline *(*create)(const void *, size_t, const void *, size_t, const struct v3dc_options *);
static void (*give)(struct v3dc_pipeline *);
static bool (*keys_of)(const void *, size_t, uint32_t, struct v3dc_keys *);

static void
fail(const char *why, const char *name)
{
	printf("counts: FAILED: %s%s%s\n", name != NULL ? name : "", name != NULL ? ": " : "", why);
	exit(1);
}

static void *
file(const char *path, size_t *bytes)
{
	FILE *f = fopen(path, "rb");
	if (f == NULL) fail("cannot be read", path);
	fseek(f, 0, SEEK_END); *bytes = (size_t)ftell(f); rewind(f);
	void *data = malloc(*bytes + 1);
	if (fread(data, 1, *bytes, f) != *bytes) fail("cannot be read", path);
	fclose(f);
	return data;
}

/* xorshift: the same numbers on every Mac */
static uint64_t state;
static uint32_t any(void) { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return (uint32_t)(state >> 16); }
static uint64_t seed_of(uint64_t seed, uint32_t k, uint32_t round) { const uint64_t s = (seed * 1000003 + k) * 1000003 + round + 1; return (s ^ s >> 29) * 0xbf58476d1ce4e5b9ull | 1; }

static uint32_t
like(const struct function *f)
{
	uint8_t digest[CC_SHA256_DIGEST_LENGTH];
	uint32_t first;
	CC_SHA256_CTX sum;
	CC_SHA256_Init(&sum);
	CC_SHA256_Update(&sum, f->vertex, (CC_LONG)f->vertex_bytes);
	CC_SHA256_Update(&sum, f->fragment, (CC_LONG)f->fragment_bytes);
	for (uint32_t i = 0; i < f->options.known_count; i++) {
		const struct v3dc_known *k = &f->options.known[i];
		const uint32_t piece[4] = { k->fragment, k->buffer, k->offset, k->count };
		CC_SHA256_Update(&sum, piece, sizeof(piece));
	}
	CC_SHA256_Final(digest, &sum);
	memcpy(&first, digest, 4);
	return first;
}

/* Of our own: what decides its way is asked, as the plug-in does it */
static bool
of_ours(struct function *f, char *names)
{
	char *plus = strchr(names, '+');
	*plus = 0;
	f->vertex = file(names, &f->vertex_bytes);
	f->fragment = file(plus + 1, &f->fragment_bytes);
	*plus = '+';
	f->options = (struct v3dc_options){ .version = V3DC_VERSION, .gpu_patch = 10, .allowed = V3DC_FOLDS | V3DC_PRINTS, .render_targets = 1, .float32_targets = 1, .samples = 1, .targets.unorm8 = 1 };
	for (int stage = 0; stage < 2; stage++) {
		static struct v3dc_keys keys;
		if (!keys_of(stage == 0 ? f->vertex : f->fragment, stage == 0 ? f->vertex_bytes : f->fragment_bytes, f->options.allowed, &keys)) fail(keys.error, names);
		for (uint32_t i = 0; i < keys.count; i++) {
			if (f->options.known_count == V3DC_KNOWN || f->bytes + keys.keys[i].bytes > MOST_BYTES) return false;
			f->options.known[f->options.known_count++] = (struct v3dc_known){ .fragment = stage == 1, .buffer = keys.keys[i].buffer, .offset = keys.keys[i].offset, .bytes = f->contents + f->bytes,
			                                                                  .count = keys.keys[i].bytes };
			f->bytes += keys.keys[i].bytes;
		}
	}
	return f->options.known_count != 0;     /* (else nothing decides its way) */
}

static const uint8_t *
piece(const uint8_t *all, size_t bytes, size_t *at, uint32_t *length)
{
	memcpy(length, all + *at, 4);
	if (*length > bytes - *at - 4) return NULL;
	const uint8_t *data = all + *at + 4;
	*at += 4 + *length;
	return data;
}

/* What a process asked for: struct AskedHead in BroadcomV3D71Compiler.m, behind 40 bytes of the file's own. Of an earlier version of the interface too, if options have only come behind its own */
static bool
asked_for(struct function *f, const char *path)
{
	struct { uint32_t version, kind, functions, option_bytes; char process[32]; } head;
	size_t bytes, at = 40 + sizeof(head);
	const uint8_t *all = file(path, &bytes), *data[6];
	uint32_t length[6];
	if (bytes < at) fail("is no such file", path);
	memcpy(&head, all + 40, sizeof(head));
	if (head.kind != 1 || head.functions != 2 || head.option_bytes > sizeof(f->options)) return false;
	memcpy(&f->options, all + at, head.option_bytes);
	f->options.version = V3DC_VERSION;
	at += head.option_bytes;
	for (int k = 0; k < 6; k++)
		if ((data[k] = piece(all, bytes, &at, &length[k])) == NULL) fail("ends too early", path);
	f->vertex = (void *)data[2]; f->vertex_bytes = length[2];
	f->fragment = (void *)data[5]; f->fragment_bytes = length[5];
	if (f->options.known_count == 0 || f->options.vertex_linked.count + f->options.fragment_linked.count != 0) return false;
	for (uint32_t i = 0; i < f->options.known_count; i++) {
		uint32_t n;
		const uint8_t *contents = piece(all, bytes, &at, &n);
		if (contents == NULL || n != f->options.known[i].count || n % 4 != 0 || f->bytes + n > MOST_BYTES) fail("has contents of another size", path);
		memcpy(f->contents + f->bytes, contents, n);
		f->options.known[i].bytes = f->contents + f->bytes;
		f->bytes += n;
	}
	return true;
}

/* Which words of the contents count, a bit for each: through all pieces */
static bool
counts(const struct function *f, const struct v3dc_used used[2], uint32_t word)
{
	uint32_t bit[2] = { 0, 0 }, at = 0;
	for (uint32_t i = 0; i < f->options.known_count; i++) {
		const struct v3dc_known *k = &f->options.known[i];
		const uint32_t words = (k->count + 3) / 4;
		if (word < at + words) {
			const uint32_t b = bit[k->fragment] + word - at;
			return b >= 32 * V3DC_USED_WORDS || (used[k->fragment].words[b / 32] >> b % 32 & 1) != 0;
		}
		at += words;
		bit[k->fragment] += words;
	}
	return true;
}

static uint32_t
number_for(const struct function *f, uint32_t word)
{
	static const uint32_t plain[] = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 15, 16, 31, 64, 0xff, 0x100, 0xffff, 0x10000, 0x01010101, 0x80000000, 0xffffffff, 0x3f800000, 0xbf800000, 0x40000000, 0x3f000000, 0x7f800000, 0x7fc00000,
	                                  0x41055c29, 0x42c80000 };
	if (any() % 2 == 0) { /* what another one of these functions has there */
		unsigned tries = 8;
		while (tries-- != 0) {
			const struct function *o = functions[any() % count];
			uint32_t w;
			if (o == f || o->like != f->like) continue;
			memcpy(&w, o->contents + 4 * word, 4);
			return w;
		}
	}
	switch (any() % 4) {
	case 0: return plain[any() % (sizeof(plain) / 4)];
	case 1: return any() % 12;
	case 2: { float x = (float)((int)(any() % 2001) - 1000) / 64; uint32_t w; memcpy(&w, &x, 4); return w; }
	default: return any();
	}
}

/* The contents of a round: those of the file in round 0, and then some of the words changed */
static void
contents_of(const struct function *f, uint64_t seed, uint32_t k, uint32_t round, uint8_t *to)
{
	memcpy(to, f->contents, f->bytes);
	state = seed_of(seed, k, round);
	const unsigned share = 1 + any() % 8;
	for (uint32_t w = 0; w < f->bytes / 4; w++) {
		const uint32_t n = number_for(f, w);
		if (round != 0 && any() % 8 < share) memcpy(to + 4 * w, &n, 4);
	}
}

/* All that comes out, as one digest, but for the words that count, which are told apart; its error, if there is no program */
static void
made(const struct function *f, const uint8_t *contents, struct v3dc_used used[2], char digits[33])
{
	struct v3dc_options options = f->options;
	uint32_t at = 0;
	for (uint32_t i = 0; i < options.known_count; i++) {
		options.known[i].bytes = contents + at;
		at += options.known[i].count;
	}
	struct v3dc_pipeline *p = create(f->vertex, f->vertex_bytes, f->fragment, f->fragment_bytes, &options);
	if (p == NULL) fail("no memory", f->name);
	uint8_t digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256_CTX sum;
	CC_SHA256_Init(&sum);
	used[0] = p->vertex_used;
	used[1] = p->fragment_used;
	if (p->error[0] != 0) {
		memset(used, 0xff, 2 * sizeof(*used)); /* (which does not say what of them it goes by) */
		CC_SHA256_Update(&sum, p->error, (CC_LONG)strlen(p->error));
	} else {
		const struct v3dc_program *all[3] = { &p->fragment, &p->vertex, &p->bin };
		for (int k = 0; k < 3; k++) {
			CC_SHA256_Update(&sum, all[k]->code, all[k]->instructions * 8);
			for (uint32_t i = 0; i < all[k]->uniform_count; i++) {
				const uint32_t u[3] = { all[k]->uniforms[i].kind, all[k]->uniforms[i].buffer, all[k]->uniforms[i].value };
				CC_SHA256_Update(&sum, u, sizeof(u));
			}
		}
		p->fragment.code = p->vertex.code = p->bin.code = NULL;
		p->fragment.uniforms = p->vertex.uniforms = p->bin.uniforms = NULL;
		memset(&p->fragment_used, 0, sizeof(p->fragment_used));
		memset(&p->vertex_used, 0, sizeof(p->vertex_used));
		CC_SHA256_Update(&sum, p, sizeof(*p));
	}
	CC_SHA256_Final(digest, &sum);
	for (int i = 0; i < 16; i++) snprintf(digits + 2 * i, 3, "%02x", digest[i]);
	give(p);
}

/* The pipeline for these contents, with some numbers left open or not */
static struct v3dc_pipeline *
pipeline_for(const struct function *f, const uint8_t *contents, const struct v3dc_used *moves, struct v3dc_options *options)
{
	uint32_t at = 0;
	*options = f->options;
	for (uint32_t i = 0; i < options->known_count; i++) {
		options->known[i].bytes = contents + at;
		at += options->known[i].count;
	}
	if (moves != NULL)
		options->fragment_moves = *moves;
	struct v3dc_pipeline *p = create(f->vertex, f->vertex_bytes, f->fragment, f->fragment_bytes, options);
	if (p == NULL) fail("no memory", f->name);
	return p;
}

/* Whether they are the same but for where they lie, and for what `both` has no use for: the words that count, if it says so */
static bool
is_same(const struct v3dc_pipeline *a, const struct v3dc_pipeline *b, bool words)
{
	struct v3dc_pipeline x = *a, y = *b;
	struct v3dc_program *const px[3] = { &x.fragment, &x.vertex, &x.bin }, *const py[3] = { &y.fragment, &y.vertex, &y.bin };
	for (int k = 0; k < 3; k++) {
		if (px[k]->instructions != py[k]->instructions || px[k]->uniform_count != py[k]->uniform_count || memcmp(px[k]->code, py[k]->code, px[k]->instructions * 8) != 0) return false;
		for (uint32_t i = 0; i < px[k]->uniform_count; i++) {
			const struct v3dc_uniform u = px[k]->uniforms[i], v = py[k]->uniforms[i];
			if (u.kind != v.kind || u.buffer != v.buffer || u.value != v.value) return false;
		}
		px[k]->code = py[k]->code = NULL;
		px[k]->uniforms = py[k]->uniforms = NULL;
	}
	if (!words) y.fragment_used = x.fragment_used, y.vertex_used = x.vertex_used;
	y.fragment_moves = x.fragment_moves;
	return memcmp(&x, &y, sizeof(x)) == 0;
}

/* The open program with the numbers of these contents in it, against the one that is made for them: 1 the same, 0 another one, -1 it is not for these contents, as it says */
static int
stands_for(const struct function *f, const struct v3dc_pipeline *open, const uint8_t *contents, bool words)
{
	struct v3dc_options options;
	struct v3dc_pipeline *made = pipeline_for(f, contents, NULL, &options), with = *open;
	if (made->error[0] != 0) { give(made); return -1; }
	struct v3dc_uniform *uniforms = malloc((open->fragment.uniform_count + 1) * sizeof(*uniforms));
	memcpy(uniforms, open->fragment.uniforms, open->fragment.uniform_count * sizeof(*uniforms));
	with.fragment.uniforms = uniforms;
	const int result = !v3dc_put_in(uniforms, open->fragment.uniform_count, &open->fragment_moves, options.known, options.known_count) ? -1 : is_same(made, &with, words);
	free(uniforms);
	give(made);
	return result;
}

/* Whether the compiler asks nothing of one of the two that it would answer otherwise for the other: it goes by the sign, by whether a number is below 1, and by whether it is whole (enum fp_class_bit in Mesa's
 * nir_range_analysis.h). Below 4,096 none that v3dc_moves() lets through is whole */
static bool
of_one_kind(uint32_t a, uint32_t b)
{
	const uint32_t x = a & 0x7fffffff, y = b & 0x7fffffff;
	return (a ^ b) >> 31 == 0 && (x < 0x3f800000) == (y < 0x3f800000) && x < 0x45800000 && y < 0x45800000;
}

/* A number that may move: of any size, near the one that was there, or one that another word has. `alike`: and of its kind */
static uint32_t
number_that_moves(const struct function *f, const uint8_t *contents, uint32_t was, bool alike)
{
	for (;;) {
		uint32_t n;
		float x;
		memcpy(&x, &was, 4);
		switch (any() % 4) {
		case 0: memcpy(&n, contents + any() % (f->bytes / 4) * 4, 4); break;
		case 1: x *= 1 + (float)((int)(any() % 2001) - 1000) / 65536; memcpy(&n, &x, 4); break;
		default: n = (any() & 0x807fffff) | (111 + any() % 32) << 23; break;
		}
		if (v3dc_moves(n) && (!alike || of_one_kind(n, was))) return n;
		if (!alike && any() % 16 == 0) return 0x41055c29;
	}
}

static void
moving(const struct function *f, uint8_t *contents, uint32_t values, unsigned long *tried, unsigned long *stay, unsigned long *compared, unsigned long *anew)
{
	struct v3dc_options options;
	struct v3dc_pipeline *made = pipeline_for(f, contents, NULL, &options);
	struct v3dc_used all = { { 0 } };
	uint32_t numbers = 0, place[32 * V3DC_USED_WORDS] = { 0 };
	if (made->error[0] != 0) { give(made); return; }
	for (uint32_t i = 0, bit = 0, at = 0; i < options.known_count; at += options.known[i++].count)
		for (uint32_t k = 0; k < options.known[i].count && options.known[i].fragment; k += 4, bit++)
			if (bit < 32 * V3DC_USED_WORDS) place[bit] = at + k;
	for (uint32_t bit = 0; bit < 32 * V3DC_USED_WORDS; bit++) {
		uint32_t word;
		if ((made->fragment_used.words[bit / 32] >> bit % 32 & 1) != 0 && v3dc_word_of(options.known, options.known_count, bit, &word) && v3dc_moves(word) && of_one_kind(word, word)) {
			all.words[bit / 32] |= 1u << bit % 32;
			numbers++;
		}
	}
	for (uint32_t bit = 0; bit <= 32 * V3DC_USED_WORDS && numbers != 0; bit++) {
		struct v3dc_used one = all;
		if (bit < 32 * V3DC_USED_WORDS) {
			if ((all.words[bit / 32] >> bit % 32 & 1) == 0) continue;
			memset(&one, 0, sizeof(one));
			one.words[bit / 32] = 1u << bit % 32;
		} else if (numbers < 2) {
			break;
		}
		struct v3dc_options with;
		struct v3dc_pipeline *open = pipeline_for(f, contents, &one, &with);
		if (open->error[0] != 0) fail(open->error, f->name);
		(*tried)++;
		if (memcmp(&open->fragment_moves, &one, sizeof(one)) == 0 && stands_for(f, open, contents, true) == 1) {
			(*stay)++;
			for (uint32_t v = 0; v < values; v++) {
				uint8_t others[MOST_BYTES];
				memcpy(others, contents, f->bytes);
				for (uint32_t k = 0; k < 32 * V3DC_USED_WORDS; k++) {
					uint32_t was, n;
					if ((one.words[k / 32] >> k % 32 & 1) == 0) continue;
					memcpy(&was, contents + place[k], 4);
					n = number_that_moves(f, contents, was, true);
					memcpy(others + place[k], &n, 4);
				}
				const int is = stands_for(f, open, others, false);
				if (is == 0) {
					uint32_t n;
					memcpy(&n, others + place[bit % (32 * V3DC_USED_WORDS)], 4);
					printf("counts: FAILED: %s: word %u open: for %08x (%g) another program is made\n", f->name, bit, n, *(float *)&n);
					exit(1);
				}
				if (is > 0) (*compared)++; else (*anew)++;
			}
		}
		give(open);
	}
	give(made);
}

static void
still(const struct function *f)
{
	struct v3dc_options options;
	struct v3dc_used one = { { 0 } };
	uint8_t contents[MOST_BYTES];
	const float number = 8.34f;
	bool there = false;
	memcpy(contents, f->contents, f->bytes);
	for (uint32_t i = 0, bit = 0, at = 0; i < f->options.known_count; at += f->options.known[i++].count) {
		const struct v3dc_known *k = &f->options.known[i];
		if (!k->fragment) continue;
		if (k->buffer == 0 && k->offset <= 4 && 4 - k->offset + 4 <= k->count) {
			memcpy(contents + at + 4 - k->offset, &number, 4);
			bit += (4 - k->offset) / 4;
			one.words[bit / 32] = 1u << bit % 32;
			there = true;
			break;
		}
		bit += (k->count + 3) / 4;
	}
	if (!there) fail("the number is not among what decides its way", f->name);
	struct v3dc_pipeline *made = pipeline_for(f, contents, NULL, &options), *open = pipeline_for(f, contents, &one, &options);
	if (made->error[0] != 0 || open->error[0] != 0) fail(made->error[0] != 0 ? made->error : open->error, f->name);
	if (memcmp(&open->fragment_moves, &one, sizeof(one)) != 0) fail("the number is not open", f->name);
	printf("%d %d %d\n", made->fragment_still.told, open->fragment_still.told, stands_for(f, open, contents, true) == 1);
	give(made);
	give(open);
}

int
main(int argc, char **argv)
{
	const int mode = argc > 3 && strcmp(argv[2], "still") == 0 ? 5 : argc < 6 ? 0 : strcmp(argv[2], "make") == 0 ? 1 : strcmp(argv[2], "fill") == 0 && argc > 7 ? 2 : strcmp(argv[2], "one") == 0 && argc > 6 ? 3 : strcmp(argv[2], "moves") == 0 && argc > 6 ? 4 : 0;
	if (mode == 0) { fprintf(stderr, "counts <library> still <vertex.bc>+<fragment.bc>...\ncounts <library> make|fill|one|moves <seed> <rounds> [<lines of make> [<filling>]|<values>] <vertex.bc>+<fragment.bc>|<file.v3dca>...\n"); return 2; }
	void *library = dlopen(argv[1], RTLD_NOW);
	create = library != NULL ? dlsym(library, "v3dc_pipeline_create") : NULL;
	give = library != NULL ? dlsym(library, "v3dc_pipeline_free") : NULL;
	keys_of = library != NULL ? dlsym(library, "v3dc_function_keys") : NULL;
	if (create == NULL || give == NULL || keys_of == NULL) { fprintf(stderr, "%s\n", dlerror()); return 2; }
	const uint64_t seed = strtoull(argv[3], NULL, 0);
	const uint32_t rounds = mode == 5 ? 0 : (uint32_t)atoi(argv[4]);
	for (int k = mode == 5 ? 3 : mode == 1 ? 5 : mode == 2 ? 7 : 6; k < argc; k++) {
		struct function *f = calloc(1, sizeof(*f));
		f->name = argv[k];
		if (count == MOST) fail("too many functions", NULL);
		if (strchr(argv[k], '+') != NULL ? of_ours(f, argv[k]) : asked_for(f, argv[k])) {
			f->like = like(f);
			functions[count++] = f;
		}
	}
	if (count == 0) fail("no function with contents", NULL);
	if (mode == 5) {
		for (uint32_t k = 0; k < count; k++) still(functions[k]);
		return 0;
	}
	if (mode == 4) {
		unsigned long tried = 0, stay = 0, compared = 0, anew = 0;
		for (uint32_t k = 0; k < count; k++) {
			for (uint32_t round = 0; round < rounds; round++) {
				uint8_t contents[MOST_BYTES];
				contents_of(functions[k], seed, k, round, contents);
				/* (whole numbers and flags as they come, and more numbers with a fraction than others have) */
				for (uint32_t w = 0; w < functions[k]->bytes / 4 && round != 0; w++) {
					const uint32_t n = number_that_moves(functions[k], contents, 0x41055c29, false);
					if (any() % 3 == 0) memcpy(contents + 4 * w, &n, 4);
				}
				moving(functions[k], contents, (uint32_t)atoi(argv[5]), &tried, &stay, &compared, &anew);
			}
		}
		printf("counts: %lu times numbers were left open in %u functions: %lu times it is the program that is made; and so it is for %lu other numbers, %lu more ask for a program of their own\n",
		       tried, count, stay, compared, anew);
		return 0;
	}
	FILE *lines = mode != 1 ? fopen(argv[5], "r") : NULL;
	if (mode != 1 && lines == NULL) fail("cannot be read", argv[5]);
	unsigned long changed = 0, words = 0, filled = 0, all = 0;
	for (uint32_t k = 0; k < count; k++) {
		const struct function *f = functions[k];
		for (uint32_t round = 0; round < rounds; round++) {
			uint8_t contents[MOST_BYTES];
			struct v3dc_used used[2], said[2];
			char digits[33], before[33] = "";
			contents_of(f, seed, k, round, contents);
			if (mode != 1) {
				unsigned a, b;
				if (fscanf(lines, "%u %u %32s", &a, &b, before) != 3 || a != k || b != round) fail("the lines are of other functions", argv[5]);
				for (int w = 0; w < 2 * V3DC_USED_WORDS; w++)
					if (fscanf(lines, "%x", &used[w / V3DC_USED_WORDS].words[w % V3DC_USED_WORDS]) != 1) fail("the lines are of other functions", argv[5]);
				state = seed_of(mode == 2 ? strtoull(argv[6], NULL, 0) : 77, k, round);
			}
			if (mode == 2) {
				for (uint32_t w = 0; w < f->bytes / 4; w++) {
					const uint32_t n = number_for(f, w), now = any() % 3 == 0 ? any() : n;
					all++;
					if (counts(f, used, w)) continue;
					memcpy(contents + 4 * w, &now, 4);
					filled++;
				}
			}
			if (mode == 3) {
				for (uint32_t w = 0; w < f->bytes / 4; w++) {
					uint32_t was, now;
					if (!counts(f, used, w)) continue;
					memcpy(&was, contents + 4 * w, 4);
					bool other = false;
					for (int tries = 0; tries < 4 && !other; tries++) {
						now = tries == 0 ? ~was : tries == 1 ? was ^ 1 : number_for(f, w);
						memcpy(contents + 4 * w, &now, 4);
						made(f, contents, said, digits);
						other = strcmp(digits, before) != 0;
					}
					memcpy(contents + 4 * w, &was, 4);
					words++;
					changed += other;
				}
				continue;
			}
			made(f, contents, said, digits);
			printf("%u %u %s", k, round, digits);
			for (int w = 0; w < 2 * V3DC_USED_WORDS; w++) printf(" %x", said[w / V3DC_USED_WORDS].words[w % V3DC_USED_WORDS]);
			printf("\n");
		}
	}
	if (mode == 2) fprintf(stderr, "%lu words of %lu do not count and had other numbers, in %u contents of %u functions\n", filled, all, count * rounds, count);
	if (mode == 3) printf("counts: of %lu words that count %lu make another program when they alone are changed (four tries each)\n", words, changed);
	return 0;
}
