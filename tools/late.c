// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* late.c: late <file.v3dca>...: whether a program that known numbers are put into late (V3DC_LATE in compiler/pipeline.h) gives the bits of the one for any numbers, for the fragment functions of
 * recorded pipelines (V3DASKED=1). Each is compiled for any numbers; late without any, which has to be the same program word for word; and for each of several sets of numbers. Program and program then
 * run beside each other in the V3D in software (tools/qpu-run.c) over pictures made at random, and every float that goes to the tile is compared, and which pixels are given up. tools/late.sh starts it.
 * What a lookup gives hangs on every bit of the place and the level that it is asked for, so that another place shows; no picture is needed for that.
 *
 * SETS=<n>: sets of numbers made at random (8); SCENES=<n>: pictures of 16 x 16 pixels for each (6); SEED=<n>; ONLY=<part of the function's name>; V3DPATCH=<7 or 10>; ALLOWMORE=<bits>.
 * PLACES=<bits>: these textures are of 16-bit floats, whose places a program puts to the nearest 1/256 of a pixel; 0xffffffff: all.
 * CHANNELS=<file>: functions whose targets have fewer than four channels, as channels_of() has it.
 * NUMBERS=<file>: sets of numbers beside those, a line each: <function> <buffer>:<file>[,<buffer>:<file>...] and anything behind that: a name.
 * ODD=<a sum>: a V3D that calculates otherwise where a real one may (V3DSOFTODD in tools/qpu-run.c).
 * PLANT=before: the program for the set before runs with each set's numbers: nearly all have to be found (the others do not go by what differs). PLANT=start: numbers put in before the fast arithmetic
 * (what V3DC_LATE is not). PLANT=way: of the two ways of a function the one that the program for any numbers did not take. PLANT=used: words that are said to count for nothing are what they were not. (That
 * one has to find nothing: it is no mistake, and shows that v3dc_pipeline.fragment_used is right.)
 * AGAINST=<bits of v3dc_options.allowed>: something else: no program for known numbers, but the one for any numbers beside the one that comes out with these bits, for all functions, long or not, that differ
 * by it: 0x40000000 (V3DC_ENDS_AS_WRITTEN) for programs that end where no pixel is left.
 * SET=<name>: that one alone, as "random 3". SHOW=1: the NIR and the programs. TRACE=1, with SAYS=1: both programs instruction by instruction in the first group of pixels that differs, and no more.
 * SAYS=1: a line for each function: instructions in the program and those that run for 16 pixels, before and after. */
#define QPURUN_PART
#include "qpu-run.c"
#include "pipeline.h"

enum { CODE = 0x100000, CODES = 0x200000 /* for each of the two */, UNIFORMS = 0x500000, TEXTURES = 0x510000, SAMPLERS = 0x520000, ASIDE = 0x600000, ASIDES = 0x100000, BUFFERS = 0x10000000, TILES = 0x20000000,
       SIDE = 16, BUFFER_BYTES = 0x10000 };

/* ---- what is made at random */
static uint32_t s_random;
static uint32_t mixed(uint32_t x) { x ^= x >> 16; x *= 0x7feb352d; x ^= x >> 15; x *= 0x846ca68b; x ^= x >> 16; return x; }
static uint32_t any(void) { s_random += 0x9e3779b9; return mixed(s_random); }
static float unit(void) { return (float)(any() >> 8) / 16777216.0f; }
static bool one_in(unsigned n) { return any() % n == 0; }

/* ---- the texture unit */
enum style { COLOURS, SLOPE, FLAT, ODD_FLOATS };
static struct texture { enum style style; float at[4], across[4], down[4]; } s_textures[32];
static unsigned long s_samples;
/* Up and down again, by one for each 1/1024 */
static float wave(float x) { const float z = x * 32; return isfinite(z) ? fabsf(z - floorf(z) - 0.5f) * 32 : 0; }

static bool sample(struct batch *t, unsigned waddr, const uint32_t s[LANES], const uint32_t un[LANES], const bool active[LANES])
{
	const uint32_t p0 = t->tmuc[0], p1 = t->tmucs > 1 ? t->tmuc[1] : 4, p2 = t->tmucs > 2 ? t->tmuc[2] : 0xf00000, given = t->placed;
	(void)un;
	if (t->tmucs == 0 || t->tmucs > 3) DIE("a sample with %u words that say of what", t->tmucs);
	const uint32_t number = ((p0 & ~31u) - TEXTURES) / 32;
	if (number >= 32) DIE("a sample of no texture: %x", p0);
	struct texture *of = &s_textures[number];
	const bool wide = p1 & 1, by_slopes = waddr == V3D_QPU_WADDR_TMUS || waddr == V3D_QPU_WADDR_TMUSCM;
	unsigned words = 0; for (unsigned k = 0; k < 4; k++) words += p0 >> k & 1;
	if (t->last - t->first + words > FIFO) DIE("too many results wait");
	t->tmucs = 0; t->placed = 0; s_samples++;
	if (s_says) { printf(" {texture %u, register %u, words %x %x %x, places %02x:", number, waddr, p0 & 31, p1 & 31, p2, given); for (unsigned k = 0; k < 8; k++) if (given >> k & 1) printf(" %08x", t->place[k][s_lane]); printf(" and %08x}", s[s_lane]); }
	const bool masked = p1 & 4; /* nothing for pixels that only run along for the others of their square: no part of the question, but what they get is none */
	EACH {
		/* an offset in pixels may come in the words that say of what, if it is known; and nought added to a level is as good as nothing */
		const uint32_t offset = given & 32 ? t->place[5][l] & 0xfff : p2 >> 8 & 0xfff;
		const bool whole = waddr == V3D_QPU_WADDR_TMUSF; const float x = f32(s[l]), y = given & 1 ? f32(t->place[0][l]) : 0;
#define PLACE(w) (!whole && (w) == 0x80000000 ? 0 : (w)) /* (-0 is where 0 is) */
		float c[4]; uint32_t h = mixed(PLACE(s[l])) ^ mixed(waddr * 7 + number * 77) ^ mixed((p2 & ~0xfff00u) + 5) ^ mixed((p1 & 27) + 3) ^ mixed(offset + 11);
		for (unsigned k = 0; k < 8; k++) if ((given >> k & 1) && k != 5 && !(k == 3 && by_slopes && f32(t->place[k][l]) == 0)) h = mixed(h ^ mixed(PLACE(t->place[k][l]) + 0x9e3779b9 * (k + 1)));
		if (by_slopes) for (int n = 0; n < 3; n++) { /* the level goes by the places of three of the square's pixels */
			h = mixed(h ^ PLACE(s[(l & ~3) + n])); if (given & 1) h = mixed(h ^ PLACE(t->place[0][(l & ~3) + n]) * 3);
		}
		for (int k = 0; k < 4; k++) {
			h = mixed(h + 0x51ed270b);
			if (of->style == SLOPE) c[k] = of->at[k] + of->across[k] * wave(x) + of->down[k] * wave(y);
			else if (of->style == FLAT) c[k] = of->at[k];
			else c[k] = (float)(h >> 8) / 16777216.0f * ((h & 255) < 6 ? 1e-4f : 1);
			if (of->style == ODD_FLOATS && (h & 31) < 7) c[k] = (const float[]){ 0, -0.0f, INFINITY, -INFINITY, NAN, 1e-42f, -3 }[h & 31];
		}
		if (of->style == COLOURS) { /* a colour with its alpha in it, now and then nothing and often whole */
			if ((h & 0xff00) < 0x1800) c[3] = 0; else if ((h & 0xff00) > 0x8000) c[3] = 1;
			for (int k = 0; k < 3; k++) c[k] *= c[3];
		}
		uint32_t got[4]; unsigned w = 0;
		for (unsigned k = 0; k < 4; k++) if (p0 >> k & 1) got[w++] = wide ? u32(c[k]) : k < 2 ? to_half(c[2 * k]) | to_half(c[2 * k + 1]) << 16 : 0;
		if (masked ? !active[l] : !t->square[l]) for (w = 0; w < 4; w++) got[w] = noise();
		for (w = 0; w < words; w++) { t->fifo[(t->last + w) % FIFO][l] = got[w]; t->un_fifo[(t->last + w) % FIFO][l] = 0; }
	}
	t->last += words;
	return true;
}

/* ---- a recorded pipeline */
struct head { char magic[8]; uint8_t digest[32]; };
struct asked { uint32_t version, kind, functions, option_bytes; char process[32]; };
struct request { struct v3dc_options options; const void *code[2]; size_t bytes[2]; char name[128]; };
static void *whole(const char *path, size_t *bytes)
{
	FILE *f = fopen(path, "rb"); if (f == NULL) { perror(path); exit(2); }
	fseek(f, 0, SEEK_END); *bytes = (size_t)ftell(f); rewind(f);
	uint8_t *b = calloc(1, *bytes + 64); if (fread(b, 1, *bytes, f) != *bytes) { perror(path); exit(2); }
	fclose(f); return b;
}
#define PIECE(q) memcpy(&len, p + at_, 4); void *q = p + at_ + 4; at_ += 4 + len
static size_t linked(uint8_t *p, size_t at_, struct v3dc_linked *l)
{
	uint32_t len; const char **names = calloc(l->count + 1, sizeof(*names)); const void **codes = calloc(l->count + 1, sizeof(*codes)); size_t *lens = calloc(l->count + 1, sizeof(*lens));
	for (uint32_t i = 0; i < l->count; i++) { PIECE(nm); names[i] = nm; PIECE(bc); codes[i] = bc; lens[i] = len; }
	l->names = (void *)names; l->bitcode = (void *)codes; l->bytes = (void *)lens;
	return at_;
}
/* False: it is no pipeline with a fragment function that is compiled for any numbers; `contents`: or for those that its buffers have at a few places */
static bool request_of(const char *path, struct request *r, bool contents)
{
	size_t n; uint8_t *p = whole(path, &n); struct asked a; uint32_t len;
	memcpy(&a, p + sizeof(struct head), sizeof(a)); size_t at_ = sizeof(struct head) + sizeof(a);
	if (a.kind != 1 || a.functions != 2) return false;
	if (a.option_bytes != sizeof(struct v3dc_options)) { fprintf(stderr, "late: %s is of another version of the compiler's interface\n", path); exit(2); }
	memset(r, 0, sizeof(*r)); memcpy(&r->options, p + at_, a.option_bytes); at_ += a.option_bytes;
	if (r->options.known_count != 0 && !contents) return false;
	for (uint32_t i = 0; i < 2; i++) { PIECE(name); if (i == 1) snprintf(r->name, sizeof(r->name), "%.*s", (int)len, (char *)name); PIECE(type); (void)type; PIECE(bc); r->code[i] = bc; r->bytes[i] = len; }
	at_ = linked(p, at_, &r->options.vertex_linked); at_ = linked(p, at_, &r->options.fragment_linked);
	for (uint32_t i = 0; i < r->options.known_count; i++) { PIECE(known); r->options.known[i].bytes = known; }
	r->options.version = V3DC_VERSION; r->options.print = getenv("SHOW") != NULL; r->options.fragment_way = 0;
	if (getenv("PLACES")) { /* as for textures of 16-bit floats: each place is put to the nearest 1/256 of a pixel (v3dc_mixing.unit) */
		struct v3dc_mixing *m = &r->options.fragment_mixing; m->unit |= (uint32_t)strtoul(getenv("PLACES"), NULL, 0) & ~r->options.fragment_wide; m->textures |= m->unit;
		for (unsigned k = 0; k < sizeof(m->filters) / sizeof(m->filters[0]); k++) if (m->filters[k] == 0) m->filters[k] = 0x33333333;
	}
	if (getenv("V3DPATCH")) r->options.gpu_patch = (uint32_t)atoi(getenv("V3DPATCH"));
	if (getenv("ALLOWMORE")) r->options.allowed |= (uint32_t)strtoul(getenv("ALLOWMORE"), NULL, 0);
	return true;
}
static struct v3dc_pipeline *compiled(const struct request *r, uint32_t more, uint32_t way, const struct v3dc_known *known, uint32_t count)
{
	struct v3dc_options o = r->options; o.allowed |= more; o.fragment_way = way;
	for (uint32_t i = 0; i < count; i++) o.known[o.known_count++] = known[i];
	return v3dc_pipeline_create(r->code[0], r->bytes[0], r->code[1], r->bytes[1], &o);
}

/* What BroadcomV3D71KnownDraws.m asks of a program that may get others for known numbers, but for its length (LEAST) */
static bool may_have(const struct v3dc_pipeline *p)
{
	const struct v3dc_program *f = &p->fragment;
	return f->instructions - f->table_words >= (getenv("LEAST") ? (uint32_t)atoi(getenv("LEAST")) : 40) && (p->fragment_buffers & 0x7fffffff) != 0 && p->fragment_written == 0 && p->fragment_images == 0
		&& p->fragment_keeps == 0 && p->fragment_takes.count == 0 && !p->fragment_takes.all && !p->fragment_textures.elsewhere && p->stencil == V3DC_STENCIL_NONE && p->tile_bytes == 0
		&& p->threadgroup_buffers == 0 && !p->prints;
}
static bool same_program(const struct v3dc_program *a, const struct v3dc_program *b)
{
	if (a->instructions != b->instructions || a->table_words != b->table_words || a->uniform_count != b->uniform_count || a->four_threads != b->four_threads || a->single_segment != b->single_segment
	    || a->spill_bytes != b->spill_bytes || memcmp(a->code, b->code, a->instructions * sizeof(a->code[0])) != 0) return false;
	for (uint32_t i = 0; i < a->uniform_count; i++) if (memcmp(&(uint32_t[3]){ a->uniforms[i].kind, a->uniforms[i].buffer, a->uniforms[i].value }, &(uint32_t[3]){ b->uniforms[i].kind, b->uniforms[i].buffer, b->uniforms[i].value }, 12) != 0) return false;
	return true;
}

/* ---- a set of numbers: what each buffer has in its first bytes */
enum { kMost = 1024 };
struct set { uint8_t bytes[31][kMost]; uint32_t length[31]; char name[64]; };
static void words_at_random(uint8_t *to, uint32_t bytes)
{
	const bool halves = one_in(2);
	for (uint32_t k = 0; k + 4 <= bytes; k += 4) {
		uint32_t w = 0;
		if (one_in(12)) w = any() % 5;                                            /* a small whole number */
		else if (one_in(40)) w = (const uint32_t[]){ 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000, 1, 0x3c003c00, 0xbc003c00, 0x7c007e00 }[any() % 8];
		else if (halves ? !one_in(8) : one_in(8)) for (int i = 0; i < 2; i++) w |= to_half(one_in(4) ? 0 : one_in(4) ? 1 : one_in(3) ? 60 * unit() - 30 : 2.3f * unit() - 1) << 16 * i;
		else w = u32(one_in(4) ? 0 : one_in(4) ? 1 : one_in(6) ? (float)(any() % 9) / 4 : one_in(3) ? 120 * unit() - 60 : 2.3f * unit() - 1);
		memcpy(to + k, &w, 4);
	}
}
static uint32_t pieces_of(const struct set *set, uint32_t buffers, struct v3dc_known *pieces)
{
	uint32_t count = 0;
	for (uint32_t bits = buffers; bits != 0 && count < V3DC_KNOWN; bits &= bits - 1) {
		const uint32_t b = (uint32_t)__builtin_ctz(bits);
		if (set->length[b] != 0) pieces[count++] = (struct v3dc_known){ .fragment = true, .buffer = (uint8_t)b, .bytes = set->bytes[b], .count = set->length[b] };
	}
	return count;
}

/* ---- running */
static void put_word(uint32_t a, uint32_t w) { memcpy(at(a, 4), &w, 4); }
static bool placed(const struct v3dc_pipeline *p, int nth)
{
	const struct v3dc_program *q = &p->fragment; const uint32_t code = CODE + CODES * (uint32_t)nth, uniforms = UNIFORMS + 0x8000 * (uint32_t)nth;
	if (8 * q->instructions > CODES || q->uniform_count > 0x2000) DIE("a program of %u instructions and %u uniforms", q->instructions, q->uniform_count);
	for (uint32_t i = 0; i < q->instructions; i++) memcpy(at(code + 8 * i, 8), &q->code[i], 8);
	for (uint32_t i = 0; i < q->uniform_count; i++) {
		const struct v3dc_uniform u = q->uniforms[i]; uint32_t w = u.value;
		switch (u.kind) {
		case V3DC_CONSTANT: break;
		case V3DC_BUFFER_ADDRESS: case V3DC_OPTIONAL_ADDRESS: case V3DC_STORAGE_ADDRESS: w += BUFFERS + u.buffer * (uint32_t)BUFFER_BYTES; break;
		case V3DC_STORAGE_BYTES: w = BUFFER_BYTES; break;
		case V3DC_TEXTURE: w += TEXTURES + 32u * u.buffer; break;
		case V3DC_SAMPLER: w += SAMPLERS + 32u * u.buffer; break;
		case V3DC_SPILL_ADDRESS: w = ASIDE; break;
		case V3DC_PROGRAM_ADDRESS: w += code; break;
		case V3DC_TEXTURE_WIDTH: w = 640; break;
		case V3DC_TEXTURE_HEIGHT: w = 480; break;
		case V3DC_TEXTURE_DEPTH: case V3DC_TEXTURE_LAYERS: w = 4; break;
		case V3DC_TEXTURE_LEVELS: w = 5; break;
		case V3DC_TEXTURE_SAMPLES: w = 1; break;
		case V3DC_BLEND_COLOUR: w = u32(0.25f * (float)(u.buffer + 1)); break;
		case V3DC_SAMPLER_LEVEL: w = u32(u.value == V3DC_GREATEST_LEVEL ? 4 : 0); break;
		case V3DC_TEXTURE_STEP: w = u32(1.0f / (512 * (u.value == 0 ? 640 : u.value == 1 ? 480 : 4))); break;
		case V3DC_PARAMETER: w = 0; break;
		default: DIE("a uniform of the kind %u", u.kind);
		}
		put_word(uniforms + 4 * i, w);
	}
	return true;
}
struct result { uint32_t tile[8][SIDE * SIDE * 4]; unsigned long steps, batches, samples; };
static bool drawn(const struct v3dc_pipeline *p, int nth, struct result *r)
{
	s_steps = 0; s_batches = 0; s_samples = 0; strayed = false;
	const struct pixels v = { SIDE, SIDE, CODE + CODES * (uint32_t)nth, UNIFORMS + 0x8000 * (uint32_t)nth, p->fragment.single_segment, 0 };
	for (uint32_t k = 0; k < 8; k++) for (uint32_t w = 0; w < SIDE * SIDE * 4; w++) put_word(TILES + 0x100000 * k + 0x80000 + 4 * w, 0);
	if (!run_pixels(&v)) return false;
	for (uint32_t k = 0; k < 8; k++) for (uint32_t w = 0; w < SIDE * SIDE * 4; w++) r->tile[k][w] = word(TILES + 0x100000 * k + 0x80000 + 4 * w);
	r->steps = s_steps; r->batches = s_batches; r->samples = s_samples;
	return true;
}
static void scene(uint32_t seed, const struct set *set, uint32_t buffers, const struct v3dc_options *options)
{
	const bool floats = options->fragment_wide != 0;
	s_random = seed; s_edge = one_in(3); s_varyings = 64; s_tiled = true; s_deep = one_in(2); s_depth = unit();
	const float step = one_in(3) ? 1.0f : 1.0f / 1024;
	for (unsigned k = 0; k < 64; k++) { s_varying[k][0] = unit(); s_varying[k][1] = one_in(3) ? 0 : (unit() - 0.5f) * step; s_varying[k][2] = one_in(3) ? 0 : (unit() - 0.5f) * step; }
	for (int k = 0; k < 32; k++) {
		struct texture *of = &s_textures[k]; const uint32_t kind = any() % 8;
		of->style = kind < 4 ? COLOURS : kind < 6 ? SLOPE : kind < 7 ? FLAT : floats ? ODD_FLOATS : COLOURS;
		for (int c = 0; c < 4; c++) { of->at[c] = one_in(4) ? 1 : c == 0 && one_in(2) ? 100 * unit() - 80 : 2 * unit() - 1; of->across[c] = one_in(3) ? 0 : 2 * unit() - 1; of->down[c] = one_in(3) ? 0 : 2 * unit() - 1; }
	}
	for (uint32_t b = 0; b < 31; b++) { /* what is known, and behind that what nobody has said */
		uint8_t *to = at(BUFFERS + b * (uint32_t)BUFFER_BYTES, 4);
		if ((buffers >> b & 1) == 0) continue;
		words_at_random(to, BUFFER_BYTES / 16);
		memcpy(to, set->bytes[b], set->length[b]);
	}
	for (uint32_t i = 0; i < options->known_count; i++) { /* and where the program is for some contents alone these */
		const struct v3dc_known *k = &options->known[i];
		if (k->fragment && k->buffer < 31 && k->offset + k->count <= BUFFER_BYTES) memcpy(at(BUFFERS + k->buffer * (uint32_t)BUFFER_BYTES + k->offset, 1), k->bytes, k->count);
	}
	for (uint32_t k = 0; k < 8; k++) for (uint32_t w = 0; w < SIDE * SIDE * 4; w++) put_word(TILES + 0x100000 * k + 4 * w, u32(floorf(255 * unit() + 0.5f) / 255));
	for (int k = 0; k < 8; k++) s_tiles[k] = (struct tile){ 1, TILES + 0x100000 * (uint32_t)k, TILES + 0x100000 * (uint32_t)k + 0x80000 };
}
/* 0: every bit is the same; 1: but for the sign of a nought or what is no number, which no target of 8 or 10 bits shows; 2: other numbers */
static int s_channels[8]; /* of each target: what the function gives it. The tile gets pairs of 16-bit floats, and nobody looks at the second one of a single channel */
static int differs(const struct result *a, const struct result *b)
{
	int most = 0;
	for (int k = 0; k < 8 && most < 2; k++) for (int w = 0; w < SIDE * SIDE * 4; w++) {
		if (w % 4 >= s_channels[k]) continue;
		const uint32_t x = a->tile[k][w], y = b->tile[k][w]; const float p = f32(x), q = f32(y);
		if (x != y) most = MAX2(most, p == q || (p != p && q != q) ? 1 : 2);
	}
	return most;
}
#undef MAX2
#define MAX2(a, b) ((a) > (b) ? (a) : (b))

/* CHANNELS=<file>: how many channels the targets of these functions have, a line each: <function> <channels>[,<channels>...]. All others: four */
static void channels_of(const char *function)
{
	const char *list = getenv("CHANNELS"); char line[256]; for (int k = 0; k < 8; k++) s_channels[k] = 4;
	FILE *f = list != NULL ? fopen(list, "r") : NULL;
	while (f != NULL && fgets(line, sizeof(line), f) != NULL) {
		char name[128], many[64]; if (sscanf(line, "%127s %63s", name, many) != 2 || strcmp(name, function) != 0) continue;
		int k = 0; for (char *rest = many, *one; k < 8 && (one = strsep(&rest, ",")) != NULL; k++) s_channels[k] = atoi(one);
	}
	if (f != NULL) fclose(f);
}

/* The sets of NUMBERS for a function */
static unsigned sets_of(const char *function, struct set *sets, unsigned most)
{
	const char *list = getenv("NUMBERS"); unsigned count = 0; char line[2048], folder[1024] = ".";
	if (list == NULL) return 0;
	FILE *f = fopen(list, "r"); if (f == NULL) { perror(list); exit(2); }
	if (strrchr(list, '/') != NULL) snprintf(folder, sizeof(folder), "%.*s", (int)(strrchr(list, '/') - list), list);
	while (count < most && fgets(line, sizeof(line), f) != NULL) {
		char name[128], files[1024], called[64] = "";
		if (line[0] == '#' || sscanf(line, "%127s %1023s %63s", name, files, called) < 2 || strcmp(name, function) != 0) continue;
		struct set *s = &sets[count++]; memset(s, 0, sizeof(*s)); snprintf(s->name, sizeof(s->name), "%s", called[0] ? called : files);
		for (char *rest = files, *one; (one = strsep(&rest, ",")) != NULL;) {
			char path[2200]; const uint32_t b = (uint32_t)atoi(one); size_t n;
			if (strchr(one, ':') == NULL || b > 30) { fprintf(stderr, "late: %s: what is \"%s\"?\n", list, one); exit(2); }
			snprintf(path, sizeof(path), "%s/%s", folder, strchr(one, ':') + 1);
			uint8_t *bytes = whole(path, &n); s->length[b] = (uint32_t)(n < kMost ? n : kMost) & ~3u; memcpy(s->bytes[b], bytes, s->length[b]); free(bytes);
		}
	}
	fclose(f); return count;
}

int main(int argc, char **argv)
{
	const unsigned sets = getenv("SETS") ? (unsigned)atoi(getenv("SETS")) : 8, scenes = getenv("SCENES") ? (unsigned)atoi(getenv("SCENES")) : 6, seed = getenv("SEED") ? (unsigned)atoi(getenv("SEED")) : 1;
	const char *plant = getenv("PLANT") ? getenv("PLANT") : "", *only = getenv("ONLY"); const bool says = getenv("SAYS") != NULL; const uint32_t against = getenv("AGAINST") ? (uint32_t)strtoul(getenv("AGAINST"), NULL, 0) : 0;
	s_odd = getenv("ODD") ? (unsigned)atoi(getenv("ODD")) : 0; s_zeros_stay = s_odd & ODD_NOUGHTS; s_halves_cut = s_odd & ODD_HALVES;
	unsigned long functions = 0, may = 0, very = 0, short_ = 0, tried = 0, other = 0, signs = 0, refused = 0, not_run = 0, idle = 0, vertices = 0; double before = 0, after = 0;
	for (uint32_t k = CODE >> 16; k < 0x700000 >> 16; k++) pages[k] = calloc(1, 65536);
	for (uint32_t b = 0; b < 31; b++) pages[(BUFFERS >> 16) + b] = calloc(1, 65536);
	for (uint32_t k = 0; k < 128; k++) pages[(TILES >> 16) + k] = calloc(1, 65536);
	setvbuf(stdout, NULL, _IOLBF, 0);
	for (int n = 1; n < argc; n++) {
		struct request r; if (!request_of(argv[n], &r, against != 0) || (only != NULL && strstr(r.name, only) == NULL)) continue;
		s_job = r.name; functions++; channels_of(r.name);
		struct v3dc_pipeline *general = compiled(&r, 0, 0, NULL, 0);
		if (general->error[0] != 0 || (against == 0 && !may_have(general))) { v3dc_pipeline_free(general); continue; }
		struct v3dc_pipeline *otherwise = against != 0 ? compiled(&r, against, 0, NULL, 0) : NULL;
		if (against != 0 && otherwise->error[0] == 0 && ((otherwise->fragment_way ^ general->fragment_way) >> 16 & 1) != 0) { /* made in the other of two ways, whose arithmetic is another: once more, in the same one */
			v3dc_pipeline_free(otherwise); otherwise = compiled(&r, against | V3DC_LATE, general->fragment_way, NULL, 0);
		}
		if (against != 0 && (otherwise->error[0] != 0 || same_program(&otherwise->fragment, &general->fragment))) { v3dc_pipeline_free(otherwise); v3dc_pipeline_free(general); continue; }
		may++;
		if (against != 0) printf("%-48s %u instructions for %u\n", r.name, general->fragment.instructions, otherwise->fragment.instructions);
		struct v3dc_pipeline *alike = against != 0 ? compiled(&r, 0, 0, NULL, 0) : compiled(&r, V3DC_LATE, general->fragment_way, NULL, 0);
		if (alike->error[0] != 0) { refused++; if (says) printf("%-48s refused: %s\n", r.name, alike->error); v3dc_pipeline_free(alike); v3dc_pipeline_free(general); continue; }
		const bool is_very = same_program(&alike->fragment, &general->fragment); very += is_very;
		if (!is_very) printf("%-48s late without numbers is ANOTHER PROGRAM: %u instructions for %u (%s)\n", r.name, alike->fragment.instructions, general->fragment.instructions, argv[n]);
		v3dc_pipeline_free(alike);
		if (!is_very) { v3dc_pipeline_free(general); continue; }
		static struct set all[256]; unsigned own = sets_of(r.name, all, 128); const uint32_t buffers = general->fragment_buffers & 0x7fffffff;
		const uint32_t room = kMost / (uint32_t)MAX2(__builtin_popcount(buffers), 1) & ~3u;
		for (unsigned k = 0; k < sets && own < 256; k++) {
			struct set *s = &all[own++]; memset(s, 0, sizeof(*s)); snprintf(s->name, sizeof(s->name), "random %u", k); s_random = mixed(seed * 1000 + k) ^ (uint32_t)general->fragment.instructions;
			for (uint32_t bits = buffers; bits != 0; bits &= bits - 1) { const uint32_t b = (uint32_t)__builtin_ctz(bits); s->length[b] = room; words_at_random(s->bytes[b], room); }
		}
		struct v3dc_pipeline *last = NULL; double ran_before = 0, ran_after = 0; unsigned long ran = 0; uint32_t least = ~0u, most = 0; bool runs = placed(general, 0);
		for (unsigned k = 0; k < own && runs; k++) {
			if (getenv("SET") != NULL && strcmp(getenv("SET"), all[k].name) != 0) continue;
			struct v3dc_known pieces[V3DC_KNOWN]; const uint32_t count = pieces_of(&all[k], buffers, pieces);
			const bool at_start = strcmp(plant, "start") == 0, other_way = strcmp(plant, "way") == 0;
			struct v3dc_pipeline *made = against != 0 ? compiled(&r, against, 0, NULL, 0) : at_start ? compiled(&r, 0, 0, pieces, count) : compiled(&r, V3DC_LATE, general->fragment_way ^ (other_way ? 1 << 16 : 0), pieces, count);
			if (made->error[0] != 0) { refused++; v3dc_pipeline_free(made); if (says) printf("%-48s %s: no program: %s\n", r.name, all[k].name, made->error); continue; }
			const uint32_t length = made->fragment.instructions - made->fragment.table_words; least = MIN(least, length); most = MAX2(most, length);
			if (!same_program(&made->vertex, &general->vertex) || !same_program(&made->bin, &general->bin)) { /* fewer of their outputs are taken: the plug-in does not draw with such programs */
				vertices++; if (says) printf("%-48s %s: %u instructions, but OTHER PROGRAMS FOR THE VERTICES (%u varyings for %u)\n", r.name, all[k].name, length, made->varyings, general->varyings);
			}
			struct v3dc_pipeline *runs_now = strcmp(plant, "before") == 0 ? last : made;
			int worst = 0; struct set now = all[k];
			if (strcmp(plant, "used") == 0) { /* what is said to count for nothing is something else now */
				uint32_t bit = 0;
				for (uint32_t i = 0; i < count; i++) for (uint32_t w = 0; w < pieces[i].count; w += 4, bit++)
					if (bit < 32 * V3DC_USED_WORDS) {
						uint8_t *word = now.bytes[pieces[i].buffer] + w, other[4]; words_at_random(other, 4);
						const bool counts = made->fragment_used.words[bit / 32] >> bit % 32 & 1;
						if (!counts || (made->fragment_lower[bit / 32] >> bit % 32 & 1) == 0) memcpy(word, other, 2);
						if (!counts || (made->fragment_upper[bit / 32] >> bit % 32 & 1) == 0) memcpy(word + 2, other + 2, 2);
						idle += counts && ((made->fragment_lower[bit / 32] & made->fragment_upper[bit / 32]) >> bit % 32 & 1) == 0;
					}
			}
			for (unsigned x = 0; x < scenes && runs_now != NULL && runs; x++) {
				static struct result a, b; const uint32_t of = mixed(seed * 7919 + k * 131 + x);
				scene(of, &now, buffers, &r.options);
				runs = drawn(general, 0, &a);
				if (!runs) break;
				if (!placed(runs_now, 1)) { runs = false; break; }
				scene(of, &now, buffers, &r.options);
				if (!drawn(runs_now, 1, &b)) { worst = 2; break; }
				if (says && plant[0] == 0 && differs(&a, &b) == 2) for (int z = 0; z < 8 * SIDE * SIDE * 4; z++) if (a.tile[0][z] != b.tile[0][z]) {
					printf("   %s, picture %u, target %d, pixel %d,%d, channel %d: %g (%08x) is %g (%08x)\n", all[k].name, x, z / (SIDE * SIDE * 4), z / 4 % SIDE, z / 4 / SIDE % SIDE, z % 4, (double)f32(a.tile[0][z]), a.tile[0][z], (double)f32(b.tile[0][z]), b.tile[0][z]);
					if (getenv("TRACE")) { s_lane = z / 4 / SIDE % 2 * 2 + z / 4 % 2 + z / 4 % SIDE % 8 / 2 * 4; for (int e = 0; e < 2; e++) { scene(of, &now, buffers, &r.options); s_says = true; printf("%s\n", e ? "WITH NUMBERS" : "GENERAL"); drawn(e ? runs_now : general, e, e ? &b : &a); s_says = false; } exit(1); }
					break;
				}
				worst = MAX2(worst, differs(&a, &b)); ran_before += (double)a.steps; ran_after += (double)b.steps; ran += a.batches;
			}
			if (runs_now != NULL && runs) { tried++; other += worst == 2; signs += worst == 1; }
			if (worst == 2 && plant[0] == 0) printf("%-48s %s: OTHER BITS (%u instructions for %u; %s)\n", r.name, all[k].name, length, general->fragment.instructions, argv[n]);
			if (last != NULL) v3dc_pipeline_free(last);
			last = made;
		}
		if (last != NULL) v3dc_pipeline_free(last);
		if (!runs) { not_run++; if (says) printf("%-48s does not run here\n", r.name); }
		else if (ran != 0) {
			before += ran_before / (double)ran; after += ran_after / (double)ran; short_ += (uint64_t)most * 16 < (uint64_t)(general->fragment.instructions - general->fragment.table_words) * 15;
			if (says) printf("%-48s %4u instructions, with numbers %u to %u; run for 16 pixels %.1f, %.1f\n", r.name, general->fragment.instructions - general->fragment.table_words, least, most, ran_before / (double)ran, ran_after / (double)ran);
		}
		if (otherwise != NULL) v3dc_pipeline_free(otherwise);
		v3dc_pipeline_free(general);
	}
	printf("late%s%s: %lu functions, %lu that may have such programs; without numbers %lu are the very program, %lu refused; %lu do not run here; %lu sets run: %lu with OTHER BITS, %lu with another sign of nothing; "
	       "shorter by a sixteenth with every set: %lu; run for 16 pixels, all functions: %.0f before, %.0f after\n",
	       plant[0] ? ", planted " : "", plant, functions, may, very, refused, not_run, tried, other, signs, short_, before, after);
	if (vertices != 0) printf("sets with other programs for the vertices: %lu\n", vertices);
	if (strcmp(plant, "used") == 0) printf("words of which one half alone counts: %lu\n", idle);
	return plant[0] == 0 && (other != 0 || very + refused < may);
}
