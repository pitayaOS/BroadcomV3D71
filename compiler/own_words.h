/* Copyright 2026 Alex Garcia
 * SPDX-License-Identifier: Apache-2.0 */

#pragma once

#include "compiler/nir/nir_builder.h"

/* `words`: a local array of 32-bit words of the function that `b` builds. From the function's start on it holds these bytes, little end first; what is left of
 * the last word is 0. May be called at any place of the function; the builder goes on where it was. Nothing else may ever write to the variable. */
void own_words_fill(nir_builder *b, nir_variable *words, const uint8_t *bytes, uint32_t count);

/* Stores the low `bits` (8 or 16) of `value`, 32 bits, at byte `at` of such an array, a multiple of bits / 8. No other byte changes. */
void own_words_store(nir_builder *b, nir_variable *words, nir_def *at, nir_def *value, unsigned bits);
