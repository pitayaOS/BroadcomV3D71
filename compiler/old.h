// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* old.h: what OpenGL's fixed steps do with a fragment between its function and blending, which no GPU of today has as a step of its own */
#pragma once
#include <stdbool.h>
#include "compiler/nir/nir.h"

/* For a fragment function with its outputs as variables, whose first colour is the one that all of this is about.
 * `round`: it is for points, which are round, and whose edges are soft: its alpha becomes the smaller the less of the pixel is within the circle (setPointSmoothEnabled:).
 * `test`: v3dc_options.alpha_test, after that. A fragment whose alpha fails against the word V3DC_ALPHA_WORD is given up. false: nothing was changed. */
bool old_steps(nir_shader *s, uint32_t test, bool round);

/* For a vertex function with its outputs as variables, whose places are pixels: they become what a viewport of `across` pixels each way makes the same pixels of. */
bool old_places(nir_shader *s, unsigned across);
