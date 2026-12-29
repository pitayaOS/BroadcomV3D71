// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* kept.c: kept <library> <vertex.bc> <fragment.bc> <shape.bc> <clock.bc>: a fragment function of two targets whose first buffer decides its way, made for that buffer's content and
 * for targets of several kinds, one after the other in one process as WindowServer does it. Each must come out as it does when it is the first: the compiler
 * keeps programs by a name, and once two kinds of targets had the same.
 * And <shape.bc> <clock.bc>: what decides the first one's way is found (v3dc_function_keys()), four bytes at 12, and of the second one nothing.
 * And a function that a pipeline has read, with what the plug-in allows, is not read again for its keys: Core Animation's general one takes a second on a Pi. */
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "pipeline.h"

static struct v3dc_pipeline *(*create)(const void *, size_t, const void *, size_t, const struct v3dc_options *);
static void (*give)(struct v3dc_pipeline *);
static void *functions[2];
static size_t bytes[2];

static void *
file(const char *path, size_t *count)
{
	FILE *f = fopen(path, "rb");
	if (f == NULL) { perror(path); exit(2); }
	fseek(f, 0, SEEK_END); *count = (size_t)ftell(f); rewind(f);
	void *data = malloc(*count);
	if (fread(data, 1, *count, f) != *count) exit(2);
	fclose(f);
	return data;
}

/* The program for these targets of 8 bits a channel (the others have 32-bit floats), as one number */
static uint64_t
program(uint8_t unorm8, bool near)
{
	static const uint32_t turns = 2;
	struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = 10, .render_targets = 3, .float32_targets = 3, .samples = 1, .fragment_near = near,
	                                .targets.unorm8 = unorm8, .known_count = 1, .known[0] = { .fragment = true, .bytes = &turns, .count = 4 } };
	struct v3dc_pipeline *p = create(functions[0], bytes[0], functions[1], bytes[1], &options);
	if (p == NULL || p->error[0] != 0) { printf("kept: %s\n", p != NULL ? p->error : "no memory"); exit(2); }
	uint64_t sum = 0xcbf29ce484222325;
	for (uint32_t k = 0; k < p->fragment.instructions; k++)
		sum = (sum ^ ((const uint64_t *)p->fragment.code)[k]) * 0x100000001b3;
	sum = (sum ^ p->fragment_halves) * 0x100000001b3;
	give(p);
	return sum;
}

static unsigned read_anew;       /* functions that the compiler translated, of any size with V3DWORTH=0 */
static void count_one(const uint64_t name[2], const void *data, size_t count) { (void)name; (void)data; (void)count; read_anew++; }

/* In a process that has read nothing before: 0 if the keys come from the functions that the pipeline read */
static int
read_once(void *library)
{
	void (*keep)(v3dc_find_function *, v3dc_keep_function *) = dlsym(library, "v3dc_keep_functions");
	bool (*keys_of)(const void *, size_t, uint32_t, struct v3dc_keys *) = dlsym(library, "v3dc_function_keys");
	static const uint32_t turns = 2;
	static struct v3dc_keys keys;
	struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = V3DC_FOLDS | V3DC_PRINTS, .render_targets = 3, .samples = 1,
	                                .targets.unorm8 = 3, .known_count = 1, .known[0] = { .fragment = true, .bytes = &turns, .count = 4 } };
	if (keep == NULL || keys_of == NULL) return 1;
	setenv("V3DWORTH", "0", 1);
	keep(NULL, count_one);
	struct v3dc_pipeline *p = create(functions[0], bytes[0], functions[1], bytes[1], &options);
	const bool made = p != NULL && p->error[0] == 0 && read_anew == 2;
	const bool found = keys_of(functions[0], bytes[0], options.allowed, &keys) && keys_of(functions[1], bytes[1], options.allowed, &keys);
	if (!made || !found || read_anew != 2)
		printf("kept: a pipeline and the keys of its two functions read %u functions, not 2\n", read_anew);
	fflush(stdout);
	return !made || !found || read_anew != 2;
}

int
main(int argc, char **argv)
{
	if (argc != 6) { fprintf(stderr, "kept <library> <vertex.bc> <fragment.bc> <shape.bc> <clock.bc>\n"); return 2; }
	void *library = dlopen(argv[1], RTLD_NOW);
	create = library != NULL ? dlsym(library, "v3dc_pipeline_create") : NULL;
	give = library != NULL ? dlsym(library, "v3dc_pipeline_free") : NULL;
	if (create == NULL || give == NULL) { fprintf(stderr, "%s\n", dlerror()); return 2; }
	for (int k = 0; k < 2; k++)
		functions[k] = file(argv[2 + k], &bytes[k]);
	uint64_t first[8];
	for (uint8_t k = 0; k < 8; k++) {       /* each in a process that has made nothing before */
		int ends[2];
		if (pipe(ends) != 0) return 2;
		if (fork() == 0) { const uint64_t sum = program(k & 3, k >> 2); _exit(write(ends[1], &sum, 8) == 8 ? 0 : 1); }
		if (read(ends[0], &first[k], 8) != 8) { printf("kept: no program\n"); return 2; }
		wait(NULL); close(ends[0]); close(ends[1]);
	}
	int wrong = 0, ended = 1;
	if (fork() == 0) _exit(read_once(library));
	wait(&ended);
	wrong += ended != 0;
	for (int turn = 0; turn < 2; turn++)
		for (int i = 0; i < 8; i++) {
			const uint8_t k = (uint8_t)(turn == 0 ? 7 - i : i);
			if (program(k & 3, k >> 2) == first[k]) continue;
			printf("kept: targets %u of 8 bits%s: another program than when it is made first\n", k & 3, k >> 2 ? ", near" : "");
			wrong++;
		}
	bool (*keys_of)(const void *, size_t, uint32_t, struct v3dc_keys *) = dlsym(library, "v3dc_function_keys");
	for (int k = 0; k < 2; k++) {
		static struct v3dc_keys keys;
		size_t count;
		void *function = file(argv[4 + k], &count);
		if (keys_of == NULL || !keys_of(function, count, V3DC_FOLDS | V3DC_PRINTS, &keys)) { printf("kept: no keys\n"); return 2; }
		const bool shape = keys.count == 1 && keys.keys[0].buffer == 0 && keys.keys[0].offset == 12 && keys.keys[0].bytes == 4;
		if (k == 0 ? shape : keys.count == 0) continue;
		printf("kept: %s\n", k == 0 ? "the shape that decides a function's way is not found" : "a function is to be compiled for each number that a clock has");
		wrong++;
	}
	return wrong != 0;
}
