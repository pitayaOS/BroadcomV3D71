// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
/* moving.h: numbers that a program is not to be made for (moving.c) */
#pragma once
#include "compiler/nir/nir_builder.h"
#include "air.h"

/* The word of the fragment function's known contents with this bit in v3dc_used, as a uniform that nobody looks into */
nir_def *moving_word(nir_builder *b, unsigned bit);
/* The negative of such a word is one as well, and no calculation. True: something changed */
bool moving_turned(nir_shader *s);
/* nir_shader.when_settled of a program with such words */
void moving_settled(nir_shader *s, void *compile, void *data);
/* Which word a uniform of the finished program is: its bit, and 256 more for its negative; -1: none. `constant`: it is a number of the program's, else AIR_KNOWN_WORD and so on.
 * Only for programs with such words */
int moving_of(bool constant, uint32_t value);
