// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Another library with two functions of outer.metal's names: which are taken says which library is looked into first
#include <metal_stdlib>
using namespace metal;
struct Pair { float a; uint b; };
float outer_mix(Pair p) { return p.a - 1000; }
float4 outer_colour(float2 at) { return float4(0.5, at, 1); }
