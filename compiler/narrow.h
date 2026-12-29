// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_NARROW_H
#define BROADCOMV3D71_NARROW_H
#include "compiler/nir/nir.h"
/* Bytes and 16-bit numbers that lie beside each other in a buffer are read as words, with one lookup (narrow.c). `behind`: gets a bit for each buffer whose last word the
 * program may also read the next one of, and which has to be bound at a multiple of four bytes (v3dc_ahead.behind); NULL: neither may be counted on. */
bool join_narrow(nir_shader *s, uint32_t *behind);
#endif
