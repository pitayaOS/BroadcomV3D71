// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// knowns-gain.metal: for tools/knowns-gain.m: what a program for known arguments is for: a loop whose rounds are known is written out, and a branch that is known is gone
#include <metal_stdlib>
using namespace metal;
kernel void sums(device const float *in [[buffer(0)]], device float *out [[buffer(1)]], constant int &rounds [[buffer(2)]], device const float *w [[buffer(3)]], uint i [[thread_position_in_grid]])
{ float sum = 0; for (int k = 0; k < rounds; k++) sum += in[i + k] * w[k]; out[i] = sum; }
kernel void clamped(device const float *in [[buffer(0)]], device float *out [[buffer(1)]], constant int &rounds [[buffer(2)]], device const float *w [[buffer(3)]], uint i [[thread_position_in_grid]])
{ float sum = 0; for (int k = -rounds; k <= rounds; k++) sum += in[clamp(int(i) + k, 0, 255)] * w[k + rounds]; out[i] = sum; }
