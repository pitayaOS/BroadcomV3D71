// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_BETWEEN_H
#define BROADCOMV3D71_BETWEEN_H
#include "compiler/nir/nir.h"
/* `x >= 0 && x < limit` and `x < 0 || x >= limit` as one comparison (between.c) */
bool join_limits(nir_shader *s);
/* Of a dispatch whose size is known (nir_shader.most_workgroups): what a comparison of a thread's place with a number says for all of them, and which of the two the lesser or the
 * greater one always is. Only of the places themselves: what a filter adds to them is to stay alike for all of its taps, which share_lookups() asks for.
 * `all`: once that has been, of all numbers */
bool places_within(nir_shader *s, bool all);
#endif
