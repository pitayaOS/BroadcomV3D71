// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* leaks.c: whether the compiler gives back all memory that it took for a program. WindowServer makes programs for days. */
#include <dlfcn.h>
#include <malloc/malloc.h>
#include <stdio.h>
#include <stdlib.h>
#include "pipeline.h"
static void *whole(const char *path, size_t *bytes)
{
	FILE *f = fopen(path, "rb");
	if (f == NULL) { perror(path); exit(1); }
	fseek(f, 0, SEEK_END); *bytes = (size_t)ftell(f); rewind(f);
	void *b = malloc(*bytes);
	if (fread(b, 1, *bytes, f) != *bytes) exit(1);
	fclose(f);
	return b;
}
int main(int count, char **words)
{
	if (count < 4) { fprintf(stderr, "leaks <libBroadcomV3D71Compiler.dylib> <vertex.bc> <fragment.bc>...\n"); return 1; }
	void *library = dlopen(words[1], RTLD_NOW);
	__typeof__(v3dc_pipeline_create) *create = library ? dlsym(library, "v3dc_pipeline_create") : NULL;
	__typeof__(v3dc_pipeline_free) *give = library ? dlsym(library, "v3dc_pipeline_free") : NULL;
	if (create == NULL || give == NULL) { fprintf(stderr, "leaks: %s\n", dlerror()); return 1; }
	int wrong = 0;
	size_t vertex_bytes; void *vertex = whole(words[2], &vertex_bytes);
	for (int k = 3; k < count; k++) {
		size_t bytes; void *fragment = whole(words[k], &bytes);
		size_t before = 0, after = 0;
		uint32_t instructions = 0, aside = 0;
		for (int round = 0; round < 12; round++) {  /* the first ones make tables that stay */
			malloc_statistics_t now;
			if (round == 4) { malloc_zone_statistics(NULL, &now); before = now.size_in_use; }
			struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = 10, .render_targets = 1, .samples = 1, .targets.unorm8 = 1 };
			struct v3dc_pipeline *p = create(vertex, vertex_bytes, fragment, bytes, &options);
			if (p == NULL || p->error[0] != 0) { printf("leaks: %s: %s\n", words[k], p ? p->error : "nothing"); return 1; }
			instructions = p->fragment.instructions; aside = p->fragment.spill_bytes;
			give(p);
			malloc_zone_statistics(NULL, &now); after = now.size_in_use;
		}
		const long stays = (long)(after - before) / 8;
		printf("%s: %u instructions, %u bytes put aside; %ld bytes stay behind for each time\n", words[k], instructions, aside, stays);
		if (stays > 1024) wrong++;
		free(fragment);
	}
	if (wrong) printf("leaks: %d functions leave memory behind\n", wrong); else printf("leaks: all as it should be\n");
	return wrong != 0;
}
