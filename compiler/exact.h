// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* exact.h: of which textures a function has to have the numbers in 32 bits a channel */
#pragma once
#include "air.h"

/* Those of the textures `whole` (air_function.whole: read as floats of 32 bits) whose numbers the function calculates with, a bit for each unit; what it only shows is not
 * among them. `precise`: the colour attachments, a bit each, that hold more digits than a float of 16 bits. A fragment function has to have its outputs as store_output, or
 * all that it gives counts as calculated. Nothing in the function is changed but the numbers of its values. */
uint32_t exact_units(nir_shader *s, uint32_t whole, uint32_t precise);

/* A texture that a function both reads and writes is not read by a unit whose width the key says: Mesa's compiler goes by the format that the load names, and one that
 * names none gives 32 bits a channel. So the loads of the textures `units` name none, where the format has whole numbers from 0 or -1 to 1; floats of 16 bits gain nothing. */
void exact_images(nir_shader *s, uint32_t units);
