/* Copyright 2026 Alex Garcia
 * SPDX-License-Identifier: Apache-2.0 */

/* How the shader's compiler laid out its types. The translator fills it in. */
#pragma once

#include <stdint.h>
#include <llvm-c/Core.h>

struct own_layout {
	void *context;
	/* the bytes from one of these to the next in an array; 0: the type is not supported */
	uint64_t (*size_of)(void *context, LLVMTypeRef type);
	/* the byte at which a structure's field begins */
	uint64_t (*offset_in)(void *context, LLVMTypeRef structure, unsigned field);
};
