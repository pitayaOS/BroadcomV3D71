// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once
#include <stdbool.h>
#include "compiler/nir/nir.h"

/* The 16 bytes that a lookup in a loop brings are kept for the rounds that follow, where those want their neighbours (lasting.c). True: some are. `spared`: to it is
 * added what 16 threads are spared of QPU clocks beyond what so many lookups take whose lanes are neighbours */
bool lookups_that_last(nir_shader *s, float *spared);
