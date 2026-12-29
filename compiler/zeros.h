// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_ZEROS_H
#define BROADCOMV3D71_ZEROS_H
#include "compiler/nir/nir.h"
/* An atomic that would change nothing is not done (zeros.c). When all else is settled: a round with a condition in it is not as easily put together with others. */
bool leave_out_zeros(nir_shader *s);
#endif
