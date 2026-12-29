// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/loops.m: parts of words in a function's own memory (compiler/own_words.c) and the bytes of its constants (compiler/own_bytes.c). Which place is meant comes out of the
// data, so none of these arrays can be kept in registers. All of an array is written before it is read, or it has its first contents from its declaration.
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], \
             device const uint *w [[buffer(2)]], constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]], threadgroup uint *t [[threadgroup(0)]]
#define HASH(a, b) (((a) * 16777619u) ^ ((b) * 3u))

kernel void bytes_kept(ARGS) { uchar a[24]; for (uint k = 0; k < 24; k++) { a[k] = uchar(d[i + k] >> 5); } for (int k = 0; k < n; k++) { a[d[i + k] % 24] ^= uchar(w[i + k] >> 9); }
    uint s = 0; for (uint k = 0; k < 24; k++) { s = HASH(s, uint(a[k])); } out[i] = s; }
kernel void bytes_signed(ARGS) { char a[13]; for (uint k = 0; k < 13; k++) { a[k] = char(d[i + k]); } int s = 0; for (int k = 0; k <= n; k++) { s = s * 31 + a[w[i + k] % 13]; a[d[i + k] % 13] = char(s); } out[i] = uint(s); }
kernel void shorts_kept(ARGS) { ushort a[17]; for (uint k = 0; k < 17; k++) { a[k] = ushort(d[i + k] >> 7); } for (int k = 0; k < n; k++) { a[w[i + k] % 17] += ushort(a[d[i + k] % 17] * 3); }
    uint s = 0; for (uint k = 0; k < 17; k++) { s = HASH(s, uint(a[k])); } out[i] = s; }
kernel void shorts_signed(ARGS) { short a[9]; for (uint k = 0; k < 9; k++) { a[k] = short(d[i + k]); } int s = 0; for (int k = 0; k <= n; k++) { s = s * 7 + a[w[i + k] % 9]; a[d[i + k] % 9] = short(s >> 3); } out[i] = uint(s); }
kernel void halves_kept(ARGS) { half a[11]; for (uint k = 0; k < 11; k++) { a[k] = half(d[i + k] & 255); } for (int k = 0; k < min(n, 6); k++) { a[w[i + k] % 11] = a[d[i + k] % 11] + 1.0h; }
    uint s = 0; for (uint k = 0; k < 11; k++) { s = HASH(s, uint(a[k])); } out[i] = s; }
kernel void neighbours_stay(ARGS) { uchar a[16] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}; a[d[i] & 15] = 0xa5; a[w[i] & 15] = 0x5a; uint s = 0;
    for (uint k = 0; k < 16; k++) { s = HASH(s, uint(a[k])); } out[i] = s; }
kernel void bytes_in_fours(ARGS) { uchar4 a[7]; for (uint k = 0; k < 7; k++) { a[k] = as_type<uchar4>(d[i + k]); } for (int k = 0; k < n; k++) { a[w[i + k] % 7][d[i + k] & 3] = uchar(w[i + k] >> 11); }
    uint s = 0; for (uint k = 0; k < 7; k++) { s = HASH(s, as_type<uint>(a[k])); } out[i] = s; }
kernel void bytes_in_threes(ARGS) { packed_uchar3 a[9]; for (uint k = 0; k < 9; k++) { a[k] = packed_uchar3(uchar3(d[i + k] & 255, d[i + k] >> 8 & 255, d[i + k] >> 16 & 255)); }
    for (int k = 0; k < n; k++) { a[w[i + k] % 9] = packed_uchar3(uchar3(a[d[i + k] % 9]) + uchar3(1, 2, 3)); } uint s = 0; for (uint k = 0; k < 9; k++) { s = HASH(s, uint(a[k][0]) | uint(a[k][1]) << 8 | uint(a[k][2]) << 16); } out[i] = s; }
kernel void shorts_in_threes(ARGS) { packed_ushort3 a[5]; for (uint k = 0; k < 5; k++) { a[k] = packed_ushort3(ushort3(d[i + k] & 65535, d[i + k] >> 16, w[i + k] & 65535)); }
    for (int k = 0; k < n; k++) { a[w[i + k] % 5] = packed_ushort3(ushort3(a[d[i + k] % 5]) ^ ushort3(7, 11, 13)); } uint s = 0; for (uint k = 0; k < 5; k++) { s = HASH(s, uint(a[k][0]) + uint(a[k][1]) * 5 + uint(a[k][2]) * 9); } out[i] = s; }
struct Mixed { uchar a; ushort b; uint c; uchar e[3]; half f; };
kernel void fields(ARGS) { Mixed a[4]; for (uint k = 0; k < 4; k++) { a[k].a = uchar(d[i + k]); a[k].b = ushort(d[i + k] >> 8); a[k].c = w[i + k]; for (uint j = 0; j < 3; j++) { a[k].e[j] = uchar(w[i + k] >> (j * 8)); } a[k].f = half(k); }
    for (int k = 0; k < n; k++) { const uint x = d[i + k] & 3, y = w[i + k] & 3; a[x].e[w[i + k] % 3] = a[y].a; a[y].b ^= ushort(a[x].c); a[x].a += a[y].e[d[i + k] % 3]; }
    uint s = 0; for (uint k = 0; k < 4; k++) { s = HASH(s, a[k].a + a[k].b * 3u + a[k].c + a[k].e[0] * 5u + a[k].e[1] * 7u + a[k].e[2] * 11u + uint(a[k].f)); } out[i] = s; }

constant uchar table_bytes[37] = {3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9, 3, 2, 3, 8, 4, 6, 2, 6, 4, 3, 3, 8, 3, 2, 7, 9, 5, 0, 2, 8, 8, 255};
constant short table_shorts[19] = {-1, 2, -300, 4000, -5000, 6, 32767, -32768, 9, -10, 11, 12, -13, 14, 15, -16, 17, 18, -19};
constant half table_halves[8] = {0.0h, -1.0h, 0.5h, 1024.0h, -0.25h, 65504.0h, 3.0h, -7.0h};
constant Mixed table_fields[3] = {{1, 2, 3, {4, 5, 6}, 7.0h}, {251, 65001, 4000000001u, {249, 248, 247}, -2.0h}, {13, 14, 15, {16, 17, 18}, 0.5h}};
constant packed_float3 table_threes[5] = {packed_float3(1, 2, 3), packed_float3(-4, 5, -6), packed_float3(0.5, 0.25, 0.125), packed_float3(7, 8, 9), packed_float3(-1, 0, 1)};
constant ulong table_longs[4] = {0x0123456789abcdefull, 0xfedcba9876543210ull, 1ull, 0x8000000000000000ull};
kernel void constants_bytes(ARGS) { uint s = 0; for (int k = 0; k <= n; k++) { s = HASH(s, uint(table_bytes[(d[i + k] >> 3) % 37])); } out[i] = s; }
kernel void constants_shorts(ARGS) { int s = 0; for (int k = 0; k <= n; k++) { s = s * 5 + table_shorts[(d[i + k] >> 3) % 19]; } out[i] = uint(s); }
kernel void constants_halves(ARGS) { uint s = 0; for (int k = 0; k <= n; k++) { s = HASH(s, uint(as_type<ushort>(table_halves[d[i + k] & 7]))); } out[i] = s; }
kernel void constants_fields(ARGS) { uint s = 0; for (int k = 0; k <= n; k++) { constant Mixed &m = table_fields[d[i + k] % 3]; s = HASH(s, m.a + m.b * 3u + m.c + m.e[w[i + k] % 3] * 5u + uint(as_type<ushort>(m.f))); } out[i] = s; }
kernel void constants_threes(ARGS) { uint s = 0; for (int k = 0; k <= n; k++) { s = HASH(s, as_type<uint>(table_threes[d[i + k] % 5][w[i + k] % 3])); } out[i] = s; }
kernel void constants_longs(ARGS) { ulong s = 0; for (int k = 0; k <= n; k++) { s = s * 3 + table_longs[d[i + k] & 3]; } out[i] = uint(s) ^ uint(s >> 32); }
kernel void copied_table(ARGS) { uchar a[37]; for (uint k = 0; k < 37; k++) { a[k] = table_bytes[k]; } for (int k = 0; k < n; k++) { a[d[i + k] % 37] += a[w[i + k] % 37]; } uint s = 0; for (uint k = 0; k < 37; k++) { s = HASH(s, uint(a[k])); } out[i] = s; }
kernel void in_a_call(ARGS) { uchar a[8] = {0, 0, 0, 0, 0, 0, 0, 0}; ushort b[8] = {1, 1, 1, 1, 1, 1, 1, 1}; for (int k = 0; k < n; k++) { const uint x = (d[i] + k) & 7; if (w[i + k] & 1) { a[x]++; } else { b[7 - x] = ushort(b[x] * 3 + a[x]); } }
    uint s = 0; for (uint k = 0; k < 8; k++) { s = HASH(s, a[k] * 65536u + b[k]); } out[i] = s; }
