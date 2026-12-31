// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* still.h: whether the choice of the pixels that a fragment function gives up hangs on nothing that moves */
#pragma once
#include "compiler/nir/nir.h"
#include "pipeline.h"

/* `input`: as regions_of() has it. Nothing in the function is changed but the numbers of its values */
void still_of(nir_shader *s, int (*input)(const void *data, unsigned location, unsigned component), const void *data, struct v3dc_still *out);
