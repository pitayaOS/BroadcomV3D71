// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#ifndef BROADCOMV3D71_COLUMNS_H
#define BROADCOMV3D71_COLUMNS_H
#include "compiler/nir/nir.h"
/* Rows and columns that a kernel makes of one running number are the numbers again that it was made of (columns.c). True: it changed something */
bool columns_again(nir_shader *s);
#endif
