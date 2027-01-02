// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once

#include <stdbool.h>

/* room.c: LLVM's reader, Mesa and our own code follow a function's values by calls within calls, one for each value that reads the one before, and a long function has thousands in a row. macOS gives
 * a thread 512 KB for its calls, but for a program's first one, and whoever asks for a pipeline may be on any: so each function of pipeline.h that reads bitcode goes on in a large stack.
 *
 *	if (!has_room()) {
 *		__block struct v3dc_kernel *made;
 *		with_room(^{ made = v3dc_kernel_create(bitcode, bytes, options); });
 *		return made;
 *	}
 *
 * It is the same thread, with its rank, its locks and what is its own: nobody waits for another one. */
bool has_room(void);
void with_room(void (^work)(void));
