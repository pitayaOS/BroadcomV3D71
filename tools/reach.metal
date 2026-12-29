// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// reach.metal: for tools/reach.c. What a kernel's name says is what the compiler has to find: at_0_8_...: it writes by addresses that lie in buffer 0 at the bytes 0 and 8, or where one of them
// may be; most_60_...: for threadgroups of one thread it has no more than 60 instructions
#include <metal_stdlib>
using namespace metal;
#define ARGS(T) constant T &a [[buffer(0)]], constant uint &n [[buffer(1)]], device uint *o [[buffer(2)]], uint i [[thread_position_in_grid]]
struct Two { ulong2 p; };
struct Four { ulong4 p; };
struct Named { device uint *p, *q; };
kernel void at_0_one(ARGS(Two)) { *(device uint *)a.p.x = n + i; }
kernel void at_8_other(ARGS(Two)) { *(device uint *)(a.p.y + i * 4) = n; }
kernel void at_0_8_numbers(ARGS(Two)) { ulong p = a.p.x, q = a.p.y; for (uint k = 0; k < n + i; k++) { const ulong t = p; p = q; q = t; o[k] = k; } *(device uint *)p = 7; }
kernel void at_0_8_pointers(ARGS(Named)) { device uint *p = a.p, *q = a.q; for (uint k = 0; k < n + i; k++) { device uint *t = p; p = q; q = t; o[k] = k; } *p = 7; }
// the parts of one vector change places from round to round: each of them may be the address in the end
kernel void at_0_8_vector(ARGS(Two)) { ulong2 p = a.p; for (uint k = 0; k < n + i; k++) { p = p.yx + ulong2(16, 32); if (o[k + 9] == 3) p = ulong2(p.y, p.x); o[k] = k; } *(device uint *)p.x = 7; }
kernel void at_0_8_16_24_vector(ARGS(Four)) { ulong4 p = a.p; for (uint k = 0; k < n + i; k++) { p = p.yzwx; o[k] = k; } *(device uint *)p.x = 7; }
// a loop that never runs, as there is only thread 0
kernel void most_60_one_thread(device uint *o [[buffer(0)]], uint g [[thread_position_in_grid]], uint i [[thread_index_in_threadgroup]])
{ uint s = g; for (uint k = 0; k < (i & 3); k++) s = s * 31 + (s >> 5) + o[s & 63]; o[g] = s; }
