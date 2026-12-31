// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* carried.h: places in textures that come from the vertices as they are, and what the vertices do for them */
#pragma once
#include "air.h"

enum { MOST_CARRIED = 16 };
/* A number that the vertices hand on (a varying's slot and its component) and that is nothing but the place, along one axis, of lookups in one texture by one sampler */
struct carried {
	uint8_t slot, component, texture, sampler, axis;
};
/* No gaps: it is a part of a name */
struct carried_all {
	uint8_t count, none[3];
	uint32_t textures;              /* those of which every lookup with a filter has both its numbers in here */
	struct carried all[MOST_CARRIED];
};

/* Of a fragment function whose inputs are loads by their slots (nir_lower_io) */
void carried_of(nir_shader *fragment, const struct air_function *function, struct carried_all *out);

/* The vertex function adds 1/512 of a pixel of the fragment function's texture to each of these where it stores them (AIR_HANDED_WORD), and true; or one is stored in a way that is not understood, or not at
 * all: then it stays as it is, and false */
bool carry(nir_shader *vertex, const struct carried_all *all);
