// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// halves.metal: for tools/halves.m. Half floats widened into threadgroup memory (compiler/sharing.c, halve_tables()): the first ones may lie there as halves, the others may not
#include <metal_stdlib>
using namespace metal;
#define ARGS device const half *in [[buffer(0)]], device uint4 *out [[buffer(1)]], threadgroup float *t [[threadgroup(0)]], threadgroup float *u [[threadgroup(1)]], \
             uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]]
#define MEET threadgroup_barrier(mem_flags::mem_threadgroup)
#define PAIR const uint k = 2 * ((l / 2 + 17) % 32); const float a = t[k], b = t[k + 1], v = (l & 1) ? b : a
#define SAY(x) out[i] = uint4(as_type<uint>(x), as_type<uint>((x) * 1.5f), as_type<uint>((x) + a), as_type<uint>((x) * b))

// ---- halves may stay halves
kernel void may_widened(ARGS) { t[l] = float(in[i]); MEET; PAIR; SAY(v); }
kernel void may_chosen(ARGS) { t[l] = in[i] > 0.0h ? float(in[i]) : -0.0f; MEET; PAIR; SAY(v); }
kernel void may_checked(ARGS) { float x = 0.25f; if (i % 5 != 0) { x = float(in[i ^ 3]); } t[l] = x; MEET; PAIR; SAY(v); out[i].w = as_type<uint>(a * b + t[2 * ((l / 2 + 3) % 32)] * t[2 * ((l / 2 + 3) % 32) + 1]); }
kernel void may_constants(ARGS) { t[l] = i % 3 == 0 ? INFINITY : i % 3 == 1 ? 65504.0f : 5.9604644775390625e-8f; MEET; PAIR; SAY(v); }
// (what is widened again behind the memory is the same 32 bits, whatever the kernel takes them for)
kernel void may_as_bits(ARGS) { t[l] = float(in[i]); MEET; const uint k = 2 * ((l / 2 + 17) % 32); threadgroup const uint *w = reinterpret_cast<threadgroup const uint *>(t); out[i] = uint4(w[k], w[k + 1], w[k] ^ 1, l); }
kernel void may_one_of_two(ARGS) { t[l] = float(in[i]); u[l] = float(in[i]) * 1.1f; MEET; PAIR; const float c = u[k], d = u[k + 1]; SAY(v); out[i].w = as_type<uint>(c + d); }
kernel void may_rounds(ARGS)
{
    float s = 0;
    for (uint r = 0; r < 4; r++) {
        t[l] = float(in[i ^ r]); MEET;
        const uint k = 2 * ((l / 2 + r) % 32);
        s += t[k] * 0.5f + t[k + 1]; MEET;
    }
    out[i] = uint4(as_type<uint>(s), l, 0, 0);
}

// ---- and may not
kernel void not_a_tenth(ARGS) { t[l] = in[i] > 0.0h ? float(in[i]) : 0.1f; MEET; PAIR; SAY(v); }
kernel void not_calculated(ARGS) { t[l] = l < 32 ? float(in[i]) : float(in[i]) * 1.1f; MEET; PAIR; SAY(v); }
kernel void not_in_parts(ARGS) { t[l] = float(in[i]); MEET; const uint k = 2 * ((l / 2 + 17) % 32); threadgroup const ushort *w = reinterpret_cast<threadgroup const ushort *>(t); out[i] = uint4(w[2 * k], w[2 * k + 1], w[2 * k + 2], as_type<uint>(t[k])); }
kernel void not_written_in_parts(ARGS) { t[l] = float(in[i]); MEET; reinterpret_cast<threadgroup ushort *>(t)[2 * l] = ushort(i); MEET; PAIR; SAY(v); }
kernel void not_with_atomics(ARGS)
{
    t[l] = float(in[i]); MEET;
    atomic_fetch_add_explicit(reinterpret_cast<threadgroup atomic_uint *>(t) + l, i, memory_order_relaxed); MEET;
    PAIR; SAY(v);
}
kernel void not_one_by_one(ARGS) { t[l] = float(in[i]); MEET; const float v = t[(l + 17) % 64], a = v, b = v; SAY(v); }
