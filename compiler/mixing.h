// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* mixing.h: smooth pictures of 32-bit floats, which V3D's texture unit does not mix, and samplers that it does not have, by a function that reads
 * the pixels and mixes them */
#pragma once
#include "air.h"
#include "pipeline.h"

/* Every sample of a texture in `how->textures` with a sampler that mixes (for those in `how->unit`: in another way than the unit) becomes reads of the pixels around the place, and their mix. For a
 * function as air_to_nir() gives it, before Mesa's passes. All else stays as it is; without such a texture nothing is looked at. */
void mix_floats(nir_shader *s, const struct air_function *function, const struct v3dc_mixing *how);
/* Whether a number is what mix_floats() adds to a place so that the unit takes the nearest 1/256 of a pixel: less than 1/511 of one */
bool is_step(nir_scalar s);
