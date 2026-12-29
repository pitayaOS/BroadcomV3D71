// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <llvm-c/Core.h>
/* links.c: a function's module out of its bitcode, with the layout of its arguments done that lies behind the bitcode, if one does. As LLVMParseBitcodeInContext2(): true,
 * and no module, if it cannot be read, or not laid out so. */
bool read_function(LLVMContextRef context, const void *bitcode, size_t bytes, LLVMModuleRef *module);
/* The name of such a structure's type */
#define V3DC_LAID_OUT "laid out arguments"
/* air.c: what a texture holds whose kind does not say it, by its use: "int", "uint" or "float"; NULL: it is not used. `depth`: 0 */
const char *holds_by_use(LLVMValueRef texture, unsigned depth);
