// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// streams.metal: for tools/streams.m: the same words, the same for all lanes, once from a constant buffer (this GPU reads them in a stream, ldunifa) and once from a device buffer (a lookup)
#include <metal_stdlib>
using namespace metal;
#define ARGS(space) space const uint4 *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint4 &n [[buffer(2)]], uint p [[thread_position_in_grid]]
#define LOOP for (uint k = 0; k < n.x; k++)
#define END out[p] = s.x ^ s.y ^ s.z ^ s.w
// one vector after the other. n.y: how far places go, in vectors. (A place that the threadgroup's number is in is not the same for all lanes: small groups share them. So all threads
// read the same words here, as a filter's weights are read.)
#define AFTER(name, space) kernel void name(ARGS(space)) { uint4 s = p; LOOP { s = (s ^ in[k & n.y]) + s.yzwx; } END; }
AFTER(after_stream, constant) AFTER(after_lookup, device)
// a new line of 64 bytes each time
#define LINES(name, space) kernel void name(ARGS(space)) { uint4 s = p; LOOP { s = (s ^ in[(k * 4) & n.y]) + s.yzwx; } END; }
LINES(lines_stream, constant) LINES(lines_lookup, device)
// far from the last one, so that nothing can be fetched ahead
#define JUMPS(name, space) kernel void name(ARGS(space)) { uint4 s = p; uint at = n.x * 2654435761u; LOOP { s = (s ^ in[(at >> 9) & n.y]) + s.yzwx; at = at * 1664525u + 1013904223u; } END; }
JUMPS(jumps_stream, constant) JUMPS(jumps_lookup, device)
// a new line each round, and some 64 instructions beside it: does the reading go on behind them?
#define BESIDE(name, space) kernel void name(ARGS(space)) { float4 s = p; LOOP { const float4 x = as_type<float4>((in[(k * 4) & n.y] & 0x7fffff) | 0x3f000000); \
	for (uint i = 0; i < 8; i++) { s = s * x + x.yzwx; } } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
BESIDE(beside_stream, constant) BESIDE(beside_lookup, device)
// a filter: a pixel of its own for each lane, and a weight for all of them
#define FILTERS(name, space) kernel void name(space const float *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint4 &n [[buffer(2)]], device const float *pixels [[buffer(3)]], uint p [[thread_position_in_grid]]) \
{ float s = 0; LOOP { s += pixels[(p + k) & 0xfff] * in[(k * 4) & n.y]; } out[p] = as_type<uint>(s); }
FILTERS(filter_stream, constant) FILTERS(filter_lookup, device)
// all of a buffer to its last word, n.x vectors: what lies behind it is not the program's
kernel void whole(ARGS(constant)) { uint4 s = 0; LOOP { s += in[k]; } out[p] = s.x + s.y + s.z + s.w; }
kernel void last(constant uint *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint4 &n [[buffer(2)]], uint p [[thread_position_in_grid]]) { out[p] = in[n.x * 4 - 1]; }
