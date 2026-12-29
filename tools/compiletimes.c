// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* compiletimes.c <libBroadcomV3D71Compiler.dylib> <rounds> <kernel.bc>...: how long the compiler takes for each kernel (the least of the rounds), and a number for the program that comes
 * out: two compilers that make the same programs print the same numbers. */
#include "pipeline.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

int main(int count, char **names)
{
	void *library = dlopen(names[1], RTLD_NOW);
	struct v3dc_kernel *(*create)(const void *, size_t, const struct v3dc_kernel_options *) = library != NULL ? dlsym(library, "v3dc_kernel_create") : NULL;
	void (*release)(struct v3dc_kernel *) = library != NULL ? dlsym(library, "v3dc_kernel_free") : NULL;
	if (create == NULL || release == NULL) {
		fprintf(stderr, "%s\n", dlerror());
		return 1;
	}
	double all = 0;
	for (int i = 3; i < count; i++) {
		static char bytes[1 << 22];
		FILE *file = fopen(names[i], "rb");
		const size_t length = file != NULL ? fread(bytes, 1, sizeof(bytes), file) : 0;
		if (file != NULL)
			fclose(file);
		double least = 1e9;
		uint64_t sum = 14695981039346656037u;
		unsigned instructions = 0, spill = 0, threads = 0;
		const char *error = "";
		for (int round = 0; round < atoi(names[2]); round++) {
			const struct v3dc_kernel_options options = { .version = V3DC_VERSION, .gpu_patch = 10, .size = { 1, 1, 1 } };
			const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
			struct v3dc_kernel *kernel = create(bytes, length, &options);
			const double took = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6;
			least = took < least ? took : least;
			if (round == 0) {
				error = strdup(kernel->error);
				instructions = kernel->program.instructions;
				spill = kernel->program.spill_bytes;
				threads = kernel->threads;
				const uint8_t *code = (const uint8_t *)kernel->program.code;
				for (size_t k = 0; k < 8ul * instructions; k++)
					sum = (sum ^ code[k]) * 1099511628211u;
				for (uint32_t k = 0; k < kernel->program.uniform_count; k++) {
					const struct v3dc_uniform u = kernel->program.uniforms[k];
					sum = (sum ^ u.kind ^ (uint64_t)u.buffer << 8 ^ (uint64_t)u.value << 16) * 1099511628211u;
				}
			}
			release(kernel);
		}
		all += least;
		fprintf(stderr, "%9.1f ms  %s\n", least, names[i]);
		printf("%016llx %6u instructions, %u threads, %u bytes aside %s %s\n", sum, instructions, threads, spill, names[i], error);
	}
	fprintf(stderr, "%9.1f ms in all\n", all);
	return 0;
}
