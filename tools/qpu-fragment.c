// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* qpu-fragment.c: qpu-fragment <library> <vertex.bc> <fragment.bc> <jobs> <seeds> [floats] [near] [known] [<buffer>=<file>]...: a fragment function
 * compiled by build/compiler/libBroadcomV3D71Compiler.dylib, and a job of its program for build/qpu-run for each seed: a picture of 16 by 16 with random
 * textures, buffers, tile and numbers from the vertices, the same for every program of that function. <jobs> is the jobs' path but for "<seed>.txt". It
 * prints "<instructions> <threads> <bytes put aside> <halves> <the furthest byte read ahead> <name>".
 * floats: for an attachment of 32-bit floats, else for one of 8 bits a channel. near: with v3dc_options.fragment_near. <buffer>=<file>: what a buffer
 * begins with, and with "known" the program is made for what these have in the places that decide the function's ways, as the plug-in does it. */
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include "pipeline.h"

enum { SIDE = 16, TEXELS = 32, WORDS = 4096 };
enum { CODE = 0x100000, UNIFORMS = 0x400000, TEXTURES = 0x500000, SAMPLERS = 0x510000, HELD = 0x520000, MADE = 0x530000, ASIDE = 0x600000, BUFFERS = 0x10000000,
       PIXELS = 0x20000000 };
enum { ZEROS = 65536 };          /* what a file has not, as the plug-in has it */

static uint32_t state;
static uint32_t any(void) { state ^= state << 13; state ^= state >> 17; state ^= state << 5; return state; }
static float unit(void) { return (float)(any() >> 8) / 16777216.0f; }
static uint32_t bits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

static void *
file(const char *path, size_t *bytes)
{
	FILE *f = fopen(path, "rb");
	if (f == NULL) { perror(path); exit(2); }
	fseek(f, 0, SEEK_END); *bytes = (size_t)ftell(f); rewind(f);
	void *data = calloc(1, *bytes + ZEROS);
	if (fread(data, 1, *bytes, f) != *bytes) { perror(path); exit(2); }
	fclose(f);
	return data;
}

static void
field(uint32_t *record, unsigned at, unsigned count, uint32_t value)
{
	for (unsigned k = 0; k < count; k++)
		record[(at + k) / 32] |= (value >> k & 1u) << (at + k) % 32;
}

static void
words(FILE *f, uint32_t at, const uint32_t *w, unsigned count)
{
	fprintf(f, "span %x %x\n", at, count * 4 + 64);
	for (unsigned i = 0; i < count; i += 8) {
		fprintf(f, "@%x ", at + 4 * i);
		for (unsigned k = i; k < count && k < i + 8; k++)
			fprintf(f, "%02x%02x%02x%02x", w[k] & 255, w[k] >> 8 & 255, w[k] >> 16 & 255, w[k] >> 24);
		fputc('\n', f);
	}
}

static uint32_t
uniform(struct v3dc_uniform u, const struct v3dc_program *program)
{
	switch (u.kind) {
	case V3DC_CONSTANT: return u.value;
	case V3DC_BUFFER_ADDRESS: case V3DC_OPTIONAL_ADDRESS: case V3DC_STORAGE_ADDRESS: return BUFFERS + ((uint32_t)u.buffer << 16) + u.value;
	case V3DC_TEXTURE: case V3DC_IMAGE: return TEXTURES + 32u * u.buffer + u.value;
	case V3DC_SAMPLER: return SAMPLERS + 32u * u.buffer + u.value;
	case V3DC_SPILL_ADDRESS: return ASIDE;
	case V3DC_TEXTURE_WIDTH: case V3DC_TEXTURE_HEIGHT: return TEXELS;
	case V3DC_TEXTURE_STEP: return bits(1.0f / (512 * (u.value < 2 ? TEXELS : 1)));
	case V3DC_TEXTURE_DEPTH: case V3DC_TEXTURE_LAYERS: case V3DC_TEXTURE_LEVELS: case V3DC_TEXTURE_SAMPLES: return 1;
	case V3DC_STORAGE_BYTES: return WORDS * 4;
	case V3DC_VIEWPORT_X_SCALE: case V3DC_VIEWPORT_Y_SCALE: return bits(512);
	case V3DC_BLEND_COLOUR: return bits(0.25f);
	case V3DC_PROGRAM_ADDRESS: return CODE + u.value;
	default: return 0;
	}
}

int
main(int argc, char **argv)
{
	if (argc < 6) { fprintf(stderr, "qpu-fragment <library> <vertex.bc> <fragment.bc> <jobs> <seeds> [floats] [near] [known] [<buffer>=<file>]...\n"); return 2; }
	void *library = dlopen(argv[1], RTLD_NOW);
	struct v3dc_pipeline *(*create)(const void *, size_t, const void *, size_t, const struct v3dc_options *) = library != NULL ? dlsym(library, "v3dc_pipeline_create") : NULL;
	if (create == NULL) { fprintf(stderr, "%s\n", dlerror()); return 2; }
	size_t vertex_bytes, fragment_bytes;
	void *vertex = file(argv[2], &vertex_bytes), *fragment = file(argv[3], &fragment_bytes);
	struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = 10, .render_targets = 1, .float32_targets = 1, .samples = 1 };
	options.targets.unorm8 = 1;
	const uint32_t *given[31] = { NULL };
	size_t given_bytes[31] = { 0 };
	bool known = false;
	for (int i = 6; i < argc; i++) {
		const char *equals = strchr(argv[i], '=');
		if (strcmp(argv[i], "floats") == 0) options.targets.unorm8 = 0;
#ifndef BEFORE_NEAR             /* (for a library that does not have it: the header is its own then) */
		else if (strcmp(argv[i], "near") == 0) options.fragment_near = true;
#endif
		else if (strcmp(argv[i], "known") == 0) known = true;
		else if (equals != NULL && atoi(argv[i]) < 31) given[atoi(argv[i])] = file(equals + 1, &given_bytes[atoi(argv[i])]);
		else { fprintf(stderr, "qpu-fragment: %s?\n", argv[i]); return 2; }
	}
	static struct v3dc_keys keys;
	bool (*keys_of)(const void *, size_t, uint32_t, struct v3dc_keys *) = dlsym(library, "v3dc_function_keys");
	if (known && (keys_of == NULL || !keys_of(fragment, fragment_bytes, options.allowed, &keys))) { printf("FAILED to find what decides its ways\n"); return 3; }
	for (uint32_t k = 0; k < keys.count; k++) {
		const uint32_t b = keys.keys[k].buffer, from = keys.keys[k].offset, count = keys.keys[k].bytes;
		if (b < 31 && given[b] != NULL && from + count <= given_bytes[b] + ZEROS && options.known_count < V3DC_KNOWN)
			options.known[options.known_count++] = (struct v3dc_known){ .fragment = true, .buffer = (uint8_t)b, .offset = from,
			                                                            .bytes = (const char *)given[b] + from, .count = count };
	}
	struct v3dc_pipeline *p = create(vertex, vertex_bytes, fragment, fragment_bytes, &options);
	if (p == NULL || p->error[0] != 0) { printf("FAILED %s\n", p != NULL ? p->error : "no memory"); return 3; }
	const struct v3dc_program *q = &p->fragment;
#ifdef BEFORE_NEAR
	const uint32_t ahead = 0;
#else
	uint32_t ahead = 0;
	for (uint32_t b = 0; b < V3DC_PLACES; b++)
		if ((p->fragment_ahead.buffers >> b & 1) != 0 && p->fragment_ahead.ends[b] > ahead)
			ahead = p->fragment_ahead.ends[b];
#endif
	printf("%u %u %u %x %u %s\n", q->instructions - q->table_words, q->four_threads ? 4 : 1, q->spill_bytes, p->fragment_halves, ahead, p->fragment_name);
	for (uint32_t seed = 1; seed <= (uint32_t)atoi(argv[5]); seed++) {
		char path[1024];
		snprintf(path, sizeof(path), "%s%u.txt", argv[4], seed);
		FILE *f = fopen(path, "w");
		if (f == NULL) { perror(path); return 2; }
		fprintf(f, "pixels %d %d %x %x %x 0\n", SIDE, SIDE, CODE, UNIFORMS, q->single_segment);
		for (int k = 0; k < 8; k++)
			if (p->render_targets >> k & 1) fprintf(f, "tile %d 8 %x %x\n", k, HELD, MADE);
		state = seed * 2654435761u ^ 0x5555;
		for (int k = 0; k < 64; k++) {
			const float from = unit(), across = (unit() - 0.3f) / 16, down = (unit() - 0.3f) / 16;
			fprintf(f, "varying %08x %08x %08x\n", bits(from), bits(across), bits(down));
		}
		words(f, CODE, (const uint32_t *)q->code, q->instructions * 2);
		static uint32_t w[8192];
		for (uint32_t i = 0; i < q->uniform_count && i < 8192; i++)
			w[i] = uniform(q->uniforms[i], q);
		words(f, UNIFORMS, w, q->uniform_count < 8192 ? q->uniform_count : 8192);
		fprintf(f, "span %x 10000\nspan %x 10000\nspan %x 100000\nspan %x 10000\n", TEXTURES, SAMPLERS, ASIDE, MADE);
		for (uint32_t k = 0; k < 32; k++) {     /* RGBA8 in plain rows, and the next one's numbers do not depend on whether a program has this one */
			uint32_t record[6] = { 0 };
			const uint32_t at = PIXELS + (k << 16);
			const bool deep = p->fragment_textures.textures_3d >> k & 1;
			field(record, 6, 26, at >> 6); field(record, 33, 24, TEXELS * TEXELS * 4 / 64); field(record, 58, 14, TEXELS); field(record, 72, 14, TEXELS);
			field(record, 86, 14, deep ? 4 : 6); field(record, 100, 7, 4);
			for (unsigned c = 0; c < 4; c++)
				field(record, 108 + 3 * c, 3, 2 + c);
			words(f, TEXTURES + 32 * k, record, 6);
			state = seed * 2654435761u + k * 7919u + 1;
			for (int j = 0; j < 8192; j++)
				w[j] = any();
			if (p->fragment_textures.textures >> k & 1)
				words(f, at, w, 8192);
		}
		for (uint32_t k = 0; k < 128; k++) {    /* the nearest pixel, and the edge's outside */
			uint32_t record[6] = { 0 };
			field(record, 0, 2, 3); field(record, 2, 1, 1); field(record, 20, 12, 0xf00);
			for (unsigned c = 0; c < 3; c++)
				field(record, 48 + 3 * c, 3, 1);
			words(f, SAMPLERS + 32 * k, record, 6);
		}
		for (uint32_t b = 0; b < 31; b++) {
			state = seed * 2654435761u + b * 104729u + 3;
			for (int j = 0; j < WORDS; j++)
				w[j] = bits(unit() * (any() % 4 == 0 ? 4 : 1) - (any() % 5 == 0 ? 1 : 0));
			if (given[b] != NULL)
				memcpy(w, given[b], given_bytes[b] < WORDS * 4 ? given_bytes[b] : WORDS * 4);
			if (((p->fragment_buffers | p->fragment_written) >> b & 1) != 0)
				words(f, BUFFERS + (b << 16), w, WORDS);
		}
		state = seed * 2654435761u ^ 0x77777;
		for (int k = 0; k < SIDE * SIDE * 4; k++)
			w[k] = bits((float)(any() & 255) / 255.0f);
		words(f, HELD, w, SIDE * SIDE * 4);
		fprintf(f, "stored out %x %x\n", MADE, SIDE * SIDE * 16);
		fclose(f);
	}
	return 0;
}
