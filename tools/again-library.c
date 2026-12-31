// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// again-library.c: for tools/again.sh opengl. Put into a program beside tools/soft/soft.m: LACKS=<part of a library's name>:<times>, that one does not load so many times. And the driver's clock goes a hundred
// times as fast, as it tries again once a second at most and the program is soon done. At the end it says how often the library was wanted.
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char name[256];
static _Atomic int left, wanted;
static _Thread_local const char *why;

static void *opens(const char *path, int mode)
{
	if (path != NULL && name[0] != 0 && strstr(path, name) != NULL) {
		wanted++;
		if (left > 0) {
			left--;
			why = "a test says that there is no memory for it";
			return NULL;
		}
	}
	why = NULL;
	return dlopen(path, mode);
}

static char *says(void)
{
	char *own = (char *)why;
	why = NULL;
	return own != NULL ? own : dlerror();
}

static void *hurries(void *later)
{
	for (;;) {
		usleep(10000);
		((void (*)(uint64_t))later)(990000000);
	}
	return NULL;
}

static void tells(void)
{
	fprintf(stderr, "lacks: %s was wanted %d times\n", name, wanted);
}

__attribute__((constructor)) static void begins(void)
{
	const char *said = getenv("LACKS"), *times = said != NULL ? strchr(said, ':') : NULL;
	void *const later = dlsym(RTLD_DEFAULT, "softLater");
	pthread_t thread;
	if (times == NULL || (size_t)(times - said) >= sizeof(name) || later == NULL)
		return;
	memcpy(name, said, (size_t)(times - said));
	left = atoi(times + 1);
	atexit(tells);
	pthread_create(&thread, NULL, hurries, later);
}

#define INSTEAD(ours, theirs) \
	__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *own, *systems; } place_##theirs = {(const void *)(ours), (const void *)(theirs)};
INSTEAD(opens, dlopen)
INSTEAD(says, dlerror)
