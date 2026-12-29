// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include <metal_stdlib>
using namespace metal;
#include "divides.h"
struct given { uint32_t from, salt; int32_t a, b, c; };
kernel void reciprocals(device uint *out [[buffer(0)]], constant given &g [[buffer(1)]], uint p [[thread_position_in_grid]])
{
	out[p] = as_type<uint>(1.0f / as_type<float>(g.from + p));
}
kernel void numbers(device uint *out [[buffer(0)]], constant given &g [[buffer(1)]], uint p [[thread_position_in_grid]])
{
	out[p] = divided(p + g.from, g.salt, g.a, g.b, g.c);
}
kernel void places(device uint *out [[buffer(0)]], constant given &g [[buffer(1)]], uint p [[thread_position_in_grid]])
{
	if (p >= g.from) out[p - g.from] = place_divided(p, g.a, g.b, g.c);
}
kernel void rows(device uint *out [[buffer(0)]], constant given &g [[buffer(1)]], uint2 p [[thread_position_in_grid]])
{
	if (p.y >= g.from) out[(p.y - g.from) * 16 + p.x] = place_divided(p.y, g.a, g.b, g.c) + p.x;
}
