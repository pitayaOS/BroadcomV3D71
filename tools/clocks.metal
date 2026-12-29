// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The kernels of tools/clocks.m, each with a loop that does one thing `n.x` times. n.y: a mask for places, in words. Results go out, so that nothing is left out.
#include <metal_stdlib>
using namespace metal;
#define ARGS device const uint *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint4 &n [[buffer(2)]], uint p [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]]
#define LOOP for (uint k = 0; k < n.x; k++)

kernel void nothing(ARGS) { out[p] = p; }
kernel void sums(ARGS) { float a = p, b = l; LOOP { a = a * 1.5f + b; b = b * 0.5f + a; a = a * 0.75f + b; b = b * 0.25f + a; a = a * 1.25f + b; b = b * 0.5f + a; a = a * 0.5f + b; b = b * 0.125f + a; } out[p] = as_type<uint>(a + b); }
kernel void shuffles(ARGS, uint s [[thread_index_in_simdgroup]]) { uint a = in[l], w = (s * 5 + 3) & 15; LOOP { a += simd_shuffle(a, w); a ^= simd_shuffle(a, s ^ 1); a += simd_shuffle(a, s ^ 7); a ^= simd_shuffle(a, w); } out[p] = a; }

// reading: neighbours in a SIMD group read neighbours in memory, round by round further on
template <typename T, uint words> uint reads(device const uint *in, constant uint4 &n, uint p) { T s = 0; uint at = p * words; LOOP { s ^= *reinterpret_cast<device const T *>(in + (at & n.y & ~(words - 1))); at += 16 * words; } uint r = 0; for (uint c = 0; c < words; c++) { r ^= s[c]; } return r; }
kernel void read1(ARGS) { uint s = 0, at = p; LOOP { s ^= in[at & n.y]; at += 16; } out[p] = s; }
kernel void read2(ARGS) { out[p] = reads<uint2, 2>(in, n, p); }
kernel void read4(ARGS) { out[p] = reads<uint4, 4>(in, n, p); }
// all 16 threads the same four words, and all the same one
kernel void same4(ARGS) { uint4 s = 0; uint at = p / 16 * 4; LOOP { s ^= *reinterpret_cast<device const uint4 *>(in + (at & n.y & ~3u)); at += 4; } out[p] = s.x ^ s.y ^ s.z ^ s.w; }
// each thread anywhere
kernel void far1(ARGS) { uint s = 0, at = p * 2654435761u; LOOP { s ^= in[(at >> 7) & n.y]; at = at * 1664525u + 1013904223u; } out[p] = s; }
kernel void far4(ARGS) { uint4 s = 0; uint at = p * 2654435761u; LOOP { s ^= *reinterpret_cast<device const uint4 *>(in + ((at >> 7) & n.y & ~3u)); at = at * 1664525u + 1013904223u; } out[p] = s.x ^ s.y ^ s.z ^ s.w; }
// each place comes out of the lookup before: how long one takes
kernel void chase(ARGS) { uint at = l; LOOP { at = in[(at * 16 + l) & n.y] + k * 37; } out[p] = at; }

kernel void write1(ARGS) { uint at = p; LOOP { out[at & n.y] = k; at += 16; } }
kernel void write4(ARGS) { uint at = p * 4; LOOP { *reinterpret_cast<device uint4 *>(out + (at & n.y & ~3u)) = uint4(k, p, k, p); at += 64; } }

// the threadgroup's memory, 4 KB
kernel void shared1(ARGS, threadgroup uint *t [[threadgroup(0)]]) { uint s = 0, at = l; t[l] = p; LOOP { s ^= t[at & 1023]; at += 16; } out[p] = s; }
kernel void shared4(ARGS, threadgroup uint4 *t [[threadgroup(0)]]) { uint4 s = 0; uint at = l; t[l] = p; LOOP { s ^= t[at & 255]; at += 16; } out[p] = s.x ^ s.y ^ s.z ^ s.w; }
kernel void lay1(ARGS, threadgroup uint *t [[threadgroup(0)]]) { uint at = l; LOOP { t[at & 1023] = k; at += 16; } out[p] = t[l]; }
kernel void lay4(ARGS, threadgroup uint4 *t [[threadgroup(0)]]) { uint at = l; LOOP { t[at & 255] = k; at += 16; } out[p] = t[l].x; }
kernel void barriers(ARGS, threadgroup uint *t [[threadgroup(0)]]) { uint a = l; LOOP { a = a * 5 + 1; threadgroup_barrier(mem_flags::mem_threadgroup); } t[l] = a; out[p] = t[l]; }
// words of a constant buffer, whose place all threads share
kernel void constants(ARGS, constant uint *c [[buffer(3)]]) { uint s = p; LOOP { s = (s ^ c[(k & 63) * 4]) + c[(k & 63) * 4 + 1]; } out[p] = s; }
// a loop with a branch that half of the threads take
kernel void branches(ARGS) { uint a = p; LOOP { if ((a ^ k) & 1) { a = a * 3 + k; a ^= a >> 3; a = a * 5 + k; a ^= a >> 7; a = a * 7 + k; } else { a += 5; } } out[p] = a; }
// Lookups and calculations in one round, without a barrier: do they run beside each other, or one after the other? Four vectors each round, neighbours beside each other, and
// `steps` times a product and a sum with them
#define ROUND4(k) { FOURS(k, 0), FOURS(k, 1), FOURS(k, 2), FOURS(k, 3) }
#define FOURS(k, i) *reinterpret_cast<device const packed_uint4 *>(in + ((p * 4 + ((k) * 4 + i) * 64) & n.y & ~3u))
template <uint steps> float4 calculate(float4 a, thread const uint4 *x)
{
	for (uint i = 0; i < steps / 4; i++) a = a * as_type<float4>((x[i & 3] & 0x7fffff) | 0x3f000000) + as_type<float4>((x[(i + 1) & 3] >> 9) | 0x3f000000);
	return a;
}
template <uint steps> uint mixed(device const uint *in, constant uint4 &n, uint p) { float4 a = p; LOOP { const uint4 x[4] = ROUND4(k); a = calculate<(steps > 64 ? 64 : steps)>(a, x); if (steps > 64) a = calculate<64>(a, x); } const uint4 r = as_type<uint4>(a); return r.x ^ r.y ^ r.z ^ r.w; }
#define MIXED(steps) kernel void mixed##steps(ARGS) { out[p] = mixed<steps>(in, n, p); }
MIXED(4) MIXED(16) MIXED(32) MIXED(64) MIXED(128)
// textures of 1024 x 1024: r of one 32-bit float, c of four bytes, h of four 16-bit floats. Neighbours in a SIMD group ask for neighbours in a row, round by round further on
#define TEXTURES texture2d<float> r [[texture(0)]], texture2d<float> c [[texture(1)]], texture2d<float> h [[texture(2)]]
#define PLACE const uint2 at = uint2(p + k * 16, (p >> 10) + k) & 1023
constexpr sampler nearest(coord::pixel, address::clamp_to_edge, filter::nearest), mixes(coord::pixel, address::clamp_to_edge, filter::linear);
kernel void texel1(ARGS, TEXTURES) { float s = 0; LOOP { PLACE; s += r.read(at).x; } out[p] = as_type<uint>(s); }
kernel void texel4(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += c.read(at); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void texel4h(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += h.read(at); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void sample4(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += c.sample(nearest, float2(at) + 0.5f); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void mixed4c(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += c.sample(mixes, float2(at) + 0.25f); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void mixed4h(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += h.sample(mixes, float2(at) + 0.25f); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void gather1(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += r.gather(nearest, float2(at) + 1); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
kernel void gather4(ARGS, TEXTURES) { float4 s = 0; LOOP { PLACE; s += c.gather(nearest, float2(at) + 1); } out[p] = as_type<uint>(s.x + s.y + s.z + s.w); }
// the four neighbours of a pixel: with a lookup for each, and with two gathers of four pixels, which have them twice over with what is in the corners
kernel void around(ARGS, TEXTURES) { float s = 0; LOOP { PLACE; s += r.read(max(at, uint2(1, 0)) - uint2(1, 0)).x + r.read(at + uint2(1, 0)).x + r.read(max(at, uint2(0, 1)) - uint2(0, 1)).x + r.read(at + uint2(0, 1)).x; } out[p] = as_type<uint>(s); }
kernel void corners(ARGS, TEXTURES) { float s = 0; LOOP { PLACE; const float2 f = float2(at); const float4 a = r.gather(nearest, f), b = r.gather(nearest, f + 1); s += a.x + a.z + b.x + b.z; } out[p] = as_type<uint>(s); }
kernel void puts4(ARGS, texture2d<float, access::write> w [[texture(3)]]) { LOOP { PLACE; w.write(float4(k & 1), at); } }
kernel void puts1(ARGS, texture2d<float, access::write> w [[texture(4)]]) { LOOP { PLACE; w.write(float4(k & 1), at); } }
// counting: all threads one word, each its own, and in the threadgroup's memory
// atomics where only the first n.y of each 16 lanes take part: does it cost by the lane?
kernel void some(ARGS) { LOOP { if ((l & 15) < n.y) atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out + p), 1, memory_order_relaxed); } }
kernel void own_some(ARGS, threadgroup atomic_uint *t [[threadgroup(0)]]) { LOOP { if ((l & 15) < n.y) atomic_fetch_add_explicit(t + l, 1, memory_order_relaxed); } out[p] = atomic_load_explicit(t + l, memory_order_relaxed); }
kernel void count1(ARGS) { LOOP atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out), 1, memory_order_relaxed); }
kernel void counts(ARGS) { uint at = p; LOOP { atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out + (at & n.y)), 1, memory_order_relaxed); at += 16; } }
kernel void bins(ARGS) { uint at = p * 2654435761u; LOOP { atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out + ((at >> 7) & n.y)), 1, memory_order_relaxed); at = at * 1664525u + 1013904223u; } }
kernel void own_bins(ARGS, threadgroup atomic_uint *t [[threadgroup(0)]]) { uint at = p * 2654435761u; LOOP { atomic_fetch_add_explicit(t + ((at >> 7) & n.y), 1, memory_order_relaxed); at = at * 1664525u + 1013904223u; } out[p] = atomic_load_explicit(t + l, memory_order_relaxed); }
// divisions: of what may be anything, and of a place in the grid
kernel void divides(ARGS) { uint a = p; LOOP a = (a ^ k) * 1664525u / (n.x + k); out[p] = a; }
kernel void divides_place(ARGS) { uint a = 0; LOOP a ^= p / (n.x + k); out[p] = a; }
