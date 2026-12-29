// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* webs.h: values that go around loops and through branches, and are always the same one */
#pragma once
#include "compiler/nir/nir.h"

/* Makes one value of each web of phis that only one comes into. Before it, what is decided and what nobody reads is taken away: a function as air_to_nir()
 * gives it has one `if` for each jump, most of which are always taken. */
bool one_value_webs(nir_shader *s);
