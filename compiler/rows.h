// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* rows.h: pixels that a kernel stores into rows in memory: V3DC_IMAGE_ROWS */
#pragma once
#include "air.h"

/* Whether pixels of this format can be stored so */
bool rows_take(enum pipe_format format);

/* The stores into these images, all of two dimensions and of formats that rows_take(), become stores into memory at AIR_ROWS_WORD. After exact_units(), which knows what goes into an
 * image for something that is only seen: a pixel that comes from a texture stays in halves then. */
bool pixels_into_rows(nir_shader *s, uint32_t rows);
