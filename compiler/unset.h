// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* unset.h: buffers that are not set, of a function that goes by addresses: one of several buffers, by a branch or a choice */
#pragma once
#include "air.h"
#include "pipeline.h"

/* The buffers, a bit for each index, that a function may read or write by an address beyond their first V3DC_ZERO_BYTES, as far as can be seen. For a function as
 * air_to_nir() gives it; nothing in it is changed. `kept`: those whose addresses it puts into memory, or takes apart as numbers, or of which it adds
 * the distance to an address: what it reaches by these later is not followed. */
uint32_t unset_reached(nir_shader *s, uint32_t *kept);

/* What the function loads by an address counted from one of the buffers `unset` is 0, whatever way the program took to it; what it stores there goes nowhere, and
 * something atomic there gives 0. Each of these buffers has to have V3DC_ZERO_BYTES of zeros at its address all the same. */
void unset_addresses(nir_shader *s, uint32_t unset);
