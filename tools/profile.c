// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* profile.c: profile <compiler library> <folder>...: compiles every function that tools/library.m has put into the folders, for tools/profile.sh: a kernel for threadgroups of three sizes, a
 * function for fragments with each function for vertices of its folder until one fits. What the compiler refuses counts as work as well. The last line: how many programs, and the time */
#include <dirent.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "pipeline.h"

enum { MOST = 4096 };
static const uint32_t allowed = V3DC_FOLDS | V3DC_MESHES | V3DC_TILE_DATA | V3DC_COMMANDS | V3DC_FUNCTION_TABLES | V3DC_PRINTS | V3DC_TRAPS | V3DC_KERNELS_AHEAD | V3DC_READS_ON | V3DC_WRITES_ON | V3DC_STREAMS;
struct piece { void *bytes; size_t count; };

static struct piece
read_file(const char *folder, const char *name)
{
	char path[4096];
	struct piece p = { 0 };
	snprintf(path, sizeof(path), "%s/%s", folder, name);
	FILE *f = fopen(path, "rb");
	if (f == NULL)
		return p;
	fseek(f, 0, SEEK_END);
	p.count = (size_t)ftell(f);
	rewind(f);
	p.bytes = malloc(p.count + 1);
	if (p.bytes == NULL || fread(p.bytes, 1, p.count, f) != p.count)
		p.count = 0;
	fclose(f);
	return p;
}

static int
by_name(const void *a, const void *b)
{
	return strcmp(*(char *const *)a, *(char *const *)b);
}

int
main(int argc, char *argv[])
{
	void *library = argc > 2 ? dlopen(argv[1], RTLD_NOW) : NULL;
	if (library == NULL) {
		fprintf(stderr, "profile <compiler library> <folder>...: %s\n", argc > 2 ? dlerror() : "");
		return 2;
	}
	struct v3dc_kernel *(*kernel)(const void *, size_t, const struct v3dc_kernel_options *) = dlsym(library, "v3dc_kernel_create");
	void (*free_kernel)(struct v3dc_kernel *) = dlsym(library, "v3dc_kernel_free");
	struct v3dc_pipeline *(*pipeline)(const void *, size_t, const void *, size_t, const struct v3dc_options *) = dlsym(library, "v3dc_pipeline_create");
	void (*free_pipeline)(struct v3dc_pipeline *) = dlsym(library, "v3dc_pipeline_free");
	unsigned kernels = 0, pipelines = 0, refused = 0;
	const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	for (int k = 2; k < argc; k++) {
		static char *names[MOST];
		unsigned count = 0;
		DIR *folder = opendir(argv[k]);
		for (struct dirent *e; folder != NULL && count < MOST && (e = readdir(folder)) != NULL;) {
			if (strstr(e->d_name, ".bc") != NULL)
				names[count++] = strdup(e->d_name);
		}
		if (folder != NULL)
			closedir(folder);
		qsort(names, count, sizeof(names[0]), by_name); /* (always in the same order) */
		for (unsigned i = 0; i < count; i++) {
			static const uint16_t sizes[3][3] = { { 8, 8, 1 }, { 64, 1, 1 }, { 32, 4, 1 } };
			const struct piece p = read_file(argv[k], names[i]);
			for (unsigned s = 0; s < 3 && strstr(names[i], ".kernel.") != NULL; s++) {
				struct v3dc_kernel_options o = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = allowed };
				memcpy(o.size, sizes[s], sizeof(o.size));
				struct v3dc_kernel *made = kernel(p.bytes, p.count, &o);
				kernels += made != NULL && made->error[0] == 0;
				refused += made != NULL && made->error[0] != 0;
				free_kernel(made);
			}
			bool fits = strstr(names[i], ".fragment.") == NULL;
			for (unsigned v = 0; v < count && !fits; v++) {
				if (strstr(names[v], ".vertex.") == NULL)
					continue;
				const struct piece q = read_file(argv[k], names[v]);
				const struct v3dc_options o = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = allowed, .render_targets = 1, .samples = 1 };
				struct v3dc_pipeline *made = pipeline(q.bytes, q.count, p.bytes, p.count, &o);
				fits = made != NULL && made->error[0] == 0;
				pipelines += fits;
				refused += !fits;
				free_pipeline(made);
				free(q.bytes);
			}
			free(p.bytes);
		}
	}
	printf("profile: %u kernels and %u pipelines, %u refused, %.1f s\n", kernels, pipelines, refused, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9);
	return kernels == 0 || pipelines == 0;
}
