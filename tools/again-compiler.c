// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// again-compiler.c: the shader compiler as the plug-in loads it, for tools/again.m: the real one, linked behind this and shown by it, but the next calls of a kind fail when the test says so.
// tools/again.sh puts it into a copy of the plug-in.
#include "pipeline.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum { PIPELINES, KERNELS, KEYS, CHECKS, SECONDS, KINDS }; /* SECONDS: kernels for known arguments */
enum { NOTHING, NO_MEMORY, REFUSED }; /* there is no answer; one that says so; and one that says what the compiler cannot do */
static struct { unsigned how, many, calls; unsigned long long takes; } kinds[KINDS];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* From now on the next `many` calls of that kind fail, each after so many nanoseconds (of the clock that tools/soft/soft.m sets ahead) */
V3DC_SHOWN void compilerFails(unsigned kind, unsigned how, unsigned many, unsigned long long nanoseconds)
{
	pthread_mutex_lock(&lock);
	kinds[kind].how = how;
	kinds[kind].many = many;
	kinds[kind].takes = nanoseconds;
	pthread_mutex_unlock(&lock);
}

V3DC_SHOWN unsigned compilerCalls(unsigned kind)
{
	return kinds[kind].calls;
}

static bool fails(unsigned kind, unsigned *how)
{
	pthread_mutex_lock(&lock);
	kinds[kind].calls++;
	const bool now = kinds[kind].many != 0;
	kinds[kind].many -= now;
	*how = kinds[kind].how;
	const unsigned long long nanoseconds = now ? kinds[kind].takes : 0;
	pthread_mutex_unlock(&lock);
	void (*later)(uint64_t) = (void (*)(uint64_t))dlsym(RTLD_DEFAULT, "softLater");
	if (nanoseconds != 0 && later != NULL)
		later(nanoseconds);
	return now;
}

static const char *words(unsigned how)
{
	return how == REFUSED ? "a test says that this cannot be done" : "no memory for the programs";
}

/* The real one's, by the file that lies beside this */
static void *real(const char *name)
{
	static void *library;
	if (library == NULL) {
		Dl_info here;
		char path[4096];
		dladdr((const void *)real, &here);
		strlcpy(path, here.dli_fname, sizeof(path));
		strlcpy(strrchr(path, '/') + 1, "libReal.dylib", 32);
		library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	}
	return dlsym(library, name);
}
#define REAL(name) ((__typeof__(name) *)real(#name))

struct v3dc_pipeline *
v3dc_pipeline_create(const void *vertex, size_t vertex_bytes, const void *fragment, size_t fragment_bytes, const struct v3dc_options *options)
{
	unsigned how;
	if (options != NULL && fails(PIPELINES, &how)) { /* (without options the plug-in only asks which version this is) */
		struct v3dc_pipeline *none = how == NOTHING ? NULL : calloc(1, sizeof(*none));
		if (none != NULL) {
			none->version = V3DC_VERSION;
			strlcpy(none->error, words(how), sizeof(none->error));
		}
		return none;
	}
	return REAL(v3dc_pipeline_create)(vertex, vertex_bytes, fragment, fragment_bytes, options);
}

struct v3dc_kernel *
v3dc_kernel_create(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options)
{
	unsigned how;
	if (fails(options->known_count != 0 ? SECONDS : KERNELS, &how)) {
		struct v3dc_kernel *none = how == NOTHING ? NULL : calloc(1, sizeof(*none));
		if (none != NULL) {
			none->version = V3DC_VERSION;
			strlcpy(none->error, words(how), sizeof(none->error));
		}
		return none;
	}
	return REAL(v3dc_kernel_create)(bitcode, bytes, options);
}

bool
v3dc_function_keys(const void *bitcode, size_t bytes, uint32_t allowed, struct v3dc_keys *keys)
{
	unsigned how;
	if (fails(KEYS, &how)) {
		memset(keys, 0, sizeof(*keys));
		keys->version = V3DC_VERSION;
		strlcpy(keys->name, how == NOTHING ? "" : "a function", sizeof(keys->name));
		strlcpy(keys->error, words(how), sizeof(keys->error));
		return false;
	}
	return REAL(v3dc_function_keys)(bitcode, bytes, allowed, keys);
}

bool
v3dc_kernel_check(const void *bitcode, size_t bytes, const struct v3dc_kernel_options *options, char error[256])
{
	unsigned how;
	if (fails(CHECKS, &how)) {
		strlcpy(error, words(how), 256);
		return false;
	}
	return REAL(v3dc_kernel_check)(bitcode, bytes, options, error);
}
