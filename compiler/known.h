// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* known.h: a function that is compiled for each content of its buffers (v3dc_options.known), copied without what those contents
 * rule out. */
#pragma once
#include "compiler/nir/nir.h"
#include "pipeline.h"

/* The piece of v3dc_options.known that has all of these bytes, or NULL. `bit`: of its first word in v3dc_used */
const struct v3dc_known *known_piece(const struct v3dc_options *options, bool fragment, uint64_t buffer, uint64_t offset, uint64_t bytes, uint64_t *bit);

/* Whether the word there is one that the program is not made for (v3dc_options.fragment_moves) */
static inline bool
known_moves(const struct v3dc_options *options, bool fragment, const struct v3dc_known *piece, uint64_t bit, uint64_t offset)
{
	const uint64_t byte = offset - piece->offset, word = bit + byte / 4;
	return fragment && byte % 4 == 0 && word < 32 * V3DC_USED_WORDS && (options->fragment_moves.words[word / 32] >> word % 32 & 1) != 0;
}

/* The words of that piece, from a byte of the buffer on, taken by a program: marked, and the first of them */
uint32_t known_word(const struct v3dc_known *piece, uint64_t bit, uint64_t offset, struct v3dc_used *used);

/* Once, before known_copy(): numbers for the shader's values and blocks, which stay right as long as nobody changes it */
void known_prepare(nir_shader *kept);

/* A copy of what is left of `kept` when the known contents are put in, as far as numbers alone decide it: a branch whose condition
 * becomes a number is its one way, and what nobody takes then is left out. The rest is for whoever goes on (specialise() in
 * pipeline.c), which gives the same as it does for a copy of the whole. `used`: what of the contents that depends on, added.
 * NULL: the shader has something that is not looked at here; a copy of the whole does as well. `kept` is only read. */
nir_shader *known_copy(nir_shader *kept, const struct v3dc_options *options, bool fragment, struct v3dc_used *used);
