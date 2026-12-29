// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once
#include <stdbool.h>
#include "compiler/nir/nir.h"

/* A loop whose threads fill a table in threadgroup memory together, wait, read it and wait again gets a second table and loses the second wait (turns.c). True: some did */
bool take_turns(nir_shader *s);
