/* Copyright 2026 Alex Garcia
 * SPDX-License-Identifier: Apache-2.0 */

#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <llvm-c/Core.h>
#include "compiler/nir/nir_builder.h"
#include "own_layout.h"

/* The bytes that a constant of LLVM's has in memory, little end first; bytes between fields are 0. false: of a kind that is not supported, or longer than
 * `room`; `out` then holds nothing of use. */
bool own_bytes_of(const struct own_layout *layout, LLVMValueRef constant, uint8_t *out, uint64_t room);

/* Memory of one thread, as long as the shader lives. No pass may run over the shader between the first of these calls and the last: what was loaded may be
 * loaded in another way later. */
struct own_memory;

/* The largest piece, in bytes */
#define OWN_MEMORY_MOST 16384

/* NULL: none, or more than OWN_MEMORY_MOST */
struct own_memory *own_memory_new(nir_builder *b, uint32_t bytes);
/* The same with given bytes from the function's start on. It can only be read. */
struct own_memory *own_table_new(nir_builder *b, const uint8_t *bytes, uint32_t count);

/* `at`: a byte, 32 bits, a multiple of `bits` / 8; no product or sum in it goes over 32 bits, but for negative numbers. `bits`: 8, 16, 32 or 64 of each part; 1 to 16 parts, one after the other. What lies outside the piece
 * has no certain value. */
nir_def *own_load(nir_builder *b, struct own_memory *memory, nir_def *at, unsigned parts, unsigned bits);
void own_store(nir_builder *b, struct own_memory *memory, nir_def *at, nir_def *value);
