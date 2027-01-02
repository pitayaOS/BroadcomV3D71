// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* room.c: a large stack for the thread that compiles: see room.h */
#include <stddef.h>
#include <stdint.h>
#include <sys/mman.h>
#include "room.h"

/* Only what is used of it takes memory, and that goes with the work. Some 200 bytes for a value that waits for another one, in several frames: air.c's MOST_VALUES have room */
enum { ROOM = 512 << 20, GUARD = 1 << 16 };

static _Thread_local bool roomy;

#if defined(__aarch64__) && !(defined(__has_feature) && __has_feature(address_sanitizer)) /* (the sanitizer knows the thread's own stack) */
bool
has_room(void)
{
	return roomy;
}

static void
begin(void *work)
{
	((void (^)(void))work)();
}

/* The frames hang together (x29), so whoever reads a crash sees who had called */
static __attribute__((noinline)) void
on_stack(void *work, void *top)
{
	register void *what __asm__("x0") = work;
	register void (*go)(void *) __asm__("x9") = begin;
	register void *to __asm__("x10") = top;
	__asm__ volatile("mov x19, sp\n\tmov sp, x10\n\t"
#if defined(__arm64e__)
			 "blraaz x9\n\t"
#else
			 "blr x9\n\t"
#endif
			 "mov sp, x19"
			 : "+r"(what), "+r"(go), "+r"(to)
			 :
			 : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x19", "x30", "cc", "memory",
			   "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23", "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31");
}

void
with_room(void (^work)(void))
{
	uint8_t *room = mmap(NULL, ROOM, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE | MAP_NORESERVE, -1, 0);
	roomy = true;
	if (room == MAP_FAILED) {       /* then with what the thread has, as it always was */
		work();
	} else {
		mprotect(room, GUARD, PROT_NONE);
		on_stack((void *)work, room + ROOM);
		munmap(room, ROOM);
	}
	roomy = false;
}
#else
bool
has_room(void)
{
	return true;
}

void
with_room(void (^work)(void))
{
	work();
}
#endif
