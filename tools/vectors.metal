// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The kernels of tools/vectors.m: vectors of words that begin at any word. Each thread's lies five words after the one before, so that they begin at every word of
// 16 bytes, and go over the ends of 16 and 64 bytes and of pages. The word between two is nobody's.
#include <metal_stdlib>
using namespace metal;

#define ARGS device const uint *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &from [[buffer(2)]], uint p [[thread_position_in_grid]]
template <typename T> T at(device const uint *in, uint word) { return *reinterpret_cast<device const T *>(in + word); }

kernel void read4(ARGS) { const uint4 v = at<packed_uint4>(in, from + 5 * p); out[4 * p] = v.x; out[4 * p + 1] = v.y; out[4 * p + 2] = v.z; out[4 * p + 3] = v.w; }
kernel void read3(ARGS) { const uint3 v = at<packed_uint3>(in, from + 5 * p); out[4 * p] = v.x; out[4 * p + 1] = v.y; out[4 * p + 2] = v.z; out[4 * p + 3] = p; }
kernel void read2(ARGS) { const uint2 v = at<packed_uint2>(in, from + 5 * p); out[4 * p] = v.x; out[4 * p + 1] = v.y; out[4 * p + 2] = p; out[4 * p + 3] = p; }

kernel void write4(ARGS) { const uint b = in[p]; *reinterpret_cast<device packed_uint4 *>(out + from + 5 * p) = uint4(b, b + 1, b + 2, b + 3); }
kernel void write3(ARGS) { const uint b = in[p]; *reinterpret_cast<device packed_uint3 *>(out + from + 5 * p) = uint3(b, b + 1, b + 2); }
kernel void write2(ARGS) { const uint b = in[p]; *reinterpret_cast<device packed_uint2 *>(out + from + 5 * p) = uint2(b, b + 1); }

// both ways through the threadgroup's memory; 64 threads
kernel void shared4(ARGS, threadgroup uint *t [[threadgroup(0)]], uint l [[thread_index_in_threadgroup]])
{
    const uint b = in[p], other = (l + 17) % 64;
    *reinterpret_cast<threadgroup packed_uint4 *>(t + 1 + 5 * l) = uint4(b, b + 1, b + 2, b + 3);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const uint4 v = *reinterpret_cast<threadgroup packed_uint4 *>(t + 1 + 5 * other);
    out[4 * p] = v.x; out[4 * p + 1] = v.y; out[4 * p + 2] = v.z; out[4 * p + 3] = v.w;
}

// for the time alone: 32 vectors for each thread
kernel void many4(ARGS) { uint4 s = 0; for (uint k = 0; k < 32; k++) { s ^= at<packed_uint4>(in, from + 5 * ((p + 64 * k) & 0x1ffff)); } out[p] = s.x ^ s.y ^ s.z ^ s.w; }
kernel void many3(ARGS) { uint3 s = 0; for (uint k = 0; k < 32; k++) { s ^= at<packed_uint3>(in, from + 5 * ((p + 64 * k) & 0x1ffff)); } out[p] = s.x ^ s.y ^ s.z; }
kernel void lay4(ARGS) { const uint b = in[p]; for (uint k = 0; k < 8; k++) { *reinterpret_cast<device packed_uint4 *>(out + from + 5 * ((p + 0x4000 * k) & 0x1ffff)) = uint4(b, k, b, k); } }
