// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* regions.h: where a fragment function looks in its textures, by what is known before it runs */
#pragma once
#include <stdio.h>
#include "compiler/nir/nir.h"
#include "pipeline.h"

/* `input`: which of the numbers that the vertex program hands on, in their order, component `component` of the input at `location` is; -1: none of them.
 * Nothing in the function is changed but the numbers of its values. */
void regions_of(nir_shader *s, int (*input)(const void *data, unsigned location, unsigned component), const void *data, struct v3dc_regions *out);
/* The same in words, for tools */
void print_regions(FILE *to, const char *name, const struct v3dc_regions *r);
