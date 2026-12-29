// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_COUNTERS_H
#define BROADCOMV3D71_COUNTERS_H
#include "compiler/nir/nir.h"
/* Loops that count in 64, 16 or 8 bits count in 32, where that is seen to be the same (counters.c). Right behind the translation: before 64 bits become pairs of words. */
bool count_in_words(nir_shader *s);
#endif
