// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_ROOTS_H
#define BROADCOMV3D71_ROOTS_H
#include "compiler/nir/nir.h"
/* Divisions by what a root is taken of, or by the root, made of the reciprocal root that is there (roots.c). For functions with fast math. */
bool divide_by_roots(nir_shader *s);
#endif
