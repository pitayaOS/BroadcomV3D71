// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_TRIPS_H
#define BROADCOMV3D71_TRIPS_H
#include "compiler/nir/nir.h"
/* Loops whose number of rounds is known, but not from their form, count them in a form that shows it (trips.c) */
bool count_by_trying(nir_shader *s);
#endif
