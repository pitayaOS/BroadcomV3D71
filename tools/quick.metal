// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// quick.metal: a kernel that takes long to compile, for tools/quick.sh: as in a convolution of many channels all of a row's values are needed for each result, and there are more of them than registers.
// Of whole numbers, so that every right program gives the same, however it groups them.
#include <metal_stdlib>
using namespace metal;

template <uint IN, uint OUT>
static void mixes(device const uint *in, device const uint *weights, device uint *out, uint at, uint lane)
{
    uint v[IN];
    for (uint i = 0; i < IN; i++) {
        v[i] = in[at * IN + i] ^ (lane * 0x9e3779b9u + i);
    }
    for (uint o = 0; o < OUT; o++) {
        uint sum = o;
        for (uint i = 0; i < IN; i++) {
            sum += v[i] * weights[o * IN + i];
        }
        out[at * OUT + o] = sum;
    }
}

/// Some tenths of a second
kernel void quick_long(device const uint *in [[buffer(0)]], device const uint *weights [[buffer(1)]], device uint *out [[buffer(2)]], uint at [[thread_position_in_grid]],
                       uint lane [[thread_index_in_threadgroup]])
{
    mixes<112, 12>(in, weights, out, at, lane);
}

/// And one that does not
kernel void quick_short(device const uint *in [[buffer(0)]], device const uint *weights [[buffer(1)]], device uint *out [[buffer(2)]], uint at [[thread_position_in_grid]],
                        uint lane [[thread_index_in_threadgroup]])
{
    mixes<8, 4>(in, weights, out, at, lane);
}

/// The long one with a number that the program hands over with each dispatch, always the same
kernel void quick_told(device const uint *in [[buffer(0)]], device const uint *weights [[buffer(1)]], device uint *out [[buffer(2)]], constant uint &more [[buffer(3)]],
                       uint at [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]])
{
    mixes<112, 12>(in, weights, out, at, lane);
    for (uint o = 0; o < more; o++) {
        out[at * 12 + o % 12] += o;
    }
}

/// Floats, each row's sum by roots, divisions and powers of the round's number, which a compiler may work out beforehand or leave to the GPU, by other last digits: one pipeline has to stay with one of the two.
/// Metal's front end leaves the loops as they are
kernel void quick_floats(device const uint *in [[buffer(0)]], device const uint *weights [[buffer(1)]], device uint *out [[buffer(2)]], uint at [[thread_position_in_grid]],
                         uint lane [[thread_index_in_threadgroup]])
{
#pragma clang loop unroll(disable)
    for (uint o = 0; o < 12; o++) {
        const float x = float(int(in[at * 112 + o])) * 0x1p-31f + float(lane) * 0.01f, y = float(int(weights[o])) * 0x1p-31f;
        float sum = 0.1f;
#pragma clang loop unroll(disable)
        for (uint k = 0; k < 6; k++) {
            const float n = float(k);
            sum += x * exp(-0.37f * n) / (n + 1.0f) + y * sqrt(n + 0.3f) * 0.7f * 1.3f + fmax(fmin(x * n, 1.0f), 0.0f) * rsqrt(n + 2.0f);
        }
        out[at * 12 + o] = as_type<uint>(sum);
    }
}
