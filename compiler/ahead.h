// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* ahead.h: what stands behind an `if` that is nearly always taken, or that a second `if` follows, goes in front of it */
#pragma once
#include "compiler/nir/nir.h"

/* For one function of a copy that webs.c has cleaned: scalars only, no `if` that is always decided. True: it changed something */
bool goes_ahead(nir_function_impl *impl);

/* What a loop reads of a buffer behind a bounds check is read without the branch, but not of the buffers `optional`, a bit each. `beyond` gets what has to be there of the
 * others. After read_ahead() */
struct v3dc_ahead;
bool reads_without_branches(nir_shader *s, uint32_t optional, struct v3dc_ahead *beyond);
