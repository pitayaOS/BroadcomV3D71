// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// A dynamic library that another one names: tools/libraries.sh
#include <metal_stdlib>
using namespace metal;
extern constant float kShared[4];
constant float kShared[4] = {1, 2, 4, 8};
constant float kTable[4] = {3, 5, 7, 11};
static float hidden(float x) { return x + 0.5; } // (outer.metal has one of this name too)
float inner_scale(float x, uint k) { return x * kTable[k & 3]; }
float inner_hidden(float x) { return hidden(x); }
