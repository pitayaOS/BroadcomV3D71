// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// reach.c: reach <the compiler's library> <a function's bitcode>...: whether the compiler finds all addresses by which a kernel writes, and how long some kernels are: tools/reach.metal,
// whose names say what is expected. The driver has to know every buffer that a job writes. tools/columns.sh starts it. The last line is "reach: ok", or FAILED
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "pipeline.h"

int main(int argc, char **argv)
{
	void *library = argc > 2 ? dlopen(argv[1], RTLD_NOW) : NULL;
	struct v3dc_kernel *(*create)(const void *, size_t, const struct v3dc_kernel_options *) = library != NULL ? dlsym(library, "v3dc_kernel_create") : NULL;
	int wrong = create == NULL;
	for (int n = 2; n < argc && create != NULL; n++) {
		static char code[1 << 20];
		FILE *f = fopen(argv[n], "rb");
		const size_t bytes = f != NULL ? fread(code, 1, sizeof(code), f) : 0;
		if (f != NULL) fclose(f);
		const char *slash = strrchr(argv[n], '/'), *name = slash != NULL ? slash + 1 : argv[n];
		const bool most = strncmp(name, "most_", 5) == 0;
		struct v3dc_kernel_options o = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = 1055359, .size = { most ? 1 : 16, 1, 1 } };
		struct v3dc_kernel *k = create(code, bytes, &o);
		bool good = k != NULL && k->error[0] == 0;
		if (good && most) {
			good = k->program.instructions <= strtoul(name + 5, NULL, 10);
		} else if (good) {
			unsigned wanted = 0;
			for (const char *at = strstr(name, "at_") + 3; *at >= '0' && *at <= '9'; wanted++) {
				char *end; const unsigned offset = (unsigned)strtoul(at, &end, 10);
				bool found = false;
				for (unsigned i = 0; i < k->puts.count; i++) found |= k->puts.at[i].buffer == 0 && k->puts.at[i].offset == offset;
				good &= found;
				at = end + (*end == '_');
			}
			good &= !k->puts.all && k->puts.count == wanted;
		}
		if (!good) {
			wrong++;
			printf("WRONG: %s: %s; %u instructions; writes by %u addresses%s:", name, k == NULL ? "no memory" : k->error, k != NULL ? k->program.instructions : 0, k != NULL ? k->puts.count : 0, k != NULL && k->puts.all ? ", and anywhere" : "");
			for (unsigned i = 0; k != NULL && i < k->puts.count; i++) printf(" buffer %u, byte %u;", k->puts.at[i].buffer, (unsigned)k->puts.at[i].offset);
			printf("\n");
		}
	}
	printf(wrong == 0 ? "reach: ok, %d kernels\n" : "reach: FAILED\n", argc - 2);
	return wrong != 0;
}
