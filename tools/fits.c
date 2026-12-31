// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fits.c
//
//  fits <libBroadcomV3D71Compiler.dylib>: whether this compiler is the one that the sources of the plug-in beside it want: the same version (V3DC_VERSION), and structures as long as theirs (V3DC_SIZES).
//  tools/build-plugin.sh asks before it hands a bundle on. With another one the plug-in draws nothing at all, and says so in the log alone: then a test that compares pictures finds them all alike, as all are empty.
//
#include "pipeline.h"
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <stdio.h>

int main(int argc, char **argv)
{
	void *const library = argc == 2 ? dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) : NULL;
	__typeof__(&v3dc_pipeline_create) create = library != NULL ? (__typeof__(create))dlsym(library, "v3dc_pipeline_create") : NULL;
	if (create == NULL) {
		printf("fits: FAILED: %s\n", argc != 2 ? "which library?" : library == NULL ? dlerror() : "it has no v3dc_pipeline_create()");
		return 1;
	}
	struct v3dc_pipeline *const nothing = create(NULL, 0, NULL, 0, NULL); // (which says of itself which version it is)
	Dl_info where;
	unsigned long size = 0;
	const struct v3dc_made *made = NULL;
	if (dladdr((const void *)create, &where) != 0) {
		static const char *const segments[] = { "__TEXT", "__DATA_CONST", "__DATA" };
		for (int i = 0; i < 3 && made == NULL; i++)
			made = (const struct v3dc_made *)(const void *)getsectiondata(where.dli_fbase, segments[i], "__v3dmade", &size);
	}
	if (nothing == NULL || nothing->version != V3DC_VERSION) {
		printf("fits: FAILED: the compiler is of version %u, and these sources want %u\n", nothing != NULL ? nothing->version : 0, V3DC_VERSION);
		return 1;
	}
	if (made == NULL || size < sizeof(*made) || made->sizes != V3DC_SIZES) {
		printf("fits: FAILED: the compiler is of version %u like these sources, but %s\n", V3DC_VERSION, made == NULL || size < sizeof(*made) ? "it does not say how long its structures are" : "its structures are others");
		return 1;
	}
	printf("fits: ok: version %u, and its structures\n", V3DC_VERSION);
	return 0;
}
