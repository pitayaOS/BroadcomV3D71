// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* kernels.c: kernels [name...]: small kernels of OpenCL's on the first GPU that it has, each with what comes out as words, for tools/opencl.sh: this Mac's GPU by Apple's driver, and
 * the driver's device under the same renderer of Apple's. Prints "<name>: <words>". With LIST in the environment the names alone. */
#include <OpenCL/opencl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { N = 64 };
static const char source[] =
"kernel void simple(global float *a, float k) { size_t i = get_global_id(0); a[i] = a[i] * k + 1.0f; }\n"
"kernel void mads(global float *a, float k) { float x = k, y = (float)get_local_id(0); for (int i = 0; i < 16; i++) { x = mad(y, 0.5f, x) * 0.5f; y = mad(x, 0.25f, y) * 0.5f; } a[get_global_id(0)] = y; }\n"
"kernel void mads16(global float *a, float k) { float16 x = (float16)(k), y = x * 0.5f + (float)get_global_id(0); for (int i = 0; i < 4; i++) x = mad(x, (float16)0.5f, y); a[get_global_id(0)] = x.s0 + x.sf; }\n"
"kernel void fmas(global float *a, float k) { size_t i = get_global_id(0); a[i] = fma(a[i], k, a[i]) - a[i] * k; }\n"
// (the second is built with -cl-fast-relaxed-math, which lets an fma() be a product and a sum; its numbers are whole, so that both ways give the same)
"kernel void loose(global float *a, float k) { size_t i = get_global_id(0); float4 s = (float4)((int)a[i] & 3, i & 3, 2, k * 2); for (int n = 0; n < 3; n++) s = fma(s, s.yzwx, s.wxyz); a[i] = s.x + s.y + s.z + s.w; }\n"
/* Divisions of a thread's place, to which the program adds an offset: a small one, the largest that a program counts on (V3DC_MOST_PLACES), one more, and two that a float has not */
"#define DIVIDED(name) kernel void name(global int *a, float k) { int id = get_global_id(0), j = id - (int)get_global_offset(0), n = (int)(k * 9), m = (int)(k * 37); int all = m * n, row = id / all, rest = id % all;"
"  a[j] = a[j] * 31 + row + 3 * (rest / n) + 5 * (rest % n) + 7 * (row / m) + 11 * (row % m) + 13 * (id / 7) + 17 * (id % 1000) + (int)(get_global_id(0) / 77); }\n"
"DIVIDED(divided) DIVIDED(divided_most) DIVIDED(divided_more) DIVIDED(divided_far) DIVIDED(divided_last)\n"
"kernel void ints(global int *a, float k) { size_t i = get_global_id(0); a[i] = mad24(a[i], 3, (int)i) + mad_hi(a[i], 0x40000000, 5) + (int)rotate((uint)a[i], 7u) + clz(a[i]) + popcount(a[i]); }\n"
"kernel void longs(global long *a, float k) { size_t i = get_global_id(0); if (i < 32) a[i] = a[i] * 3 + (long)(a[i] / 7) - (a[i] >> 9); }\n"
"kernel void shorts(global short *a, float k) { size_t i = get_global_id(0); a[i] = add_sat(a[i], (short)30000) - (short)i; }\n"
"kernel void chars(global uchar4 *a, float k) { size_t i = get_global_id(0); float4 f = convert_float4(a[i]) / 255.f; a[i] = convert_uchar4_sat_rte(f * 300.f); }\n"
"kernel void halves(global half *a, float k) { size_t i = get_global_id(0); vstore_half(vload_half(i, a) * 0.5f + 1.0f, i, a); }\n"
"kernel void locals(global int *a, float k, local int *l) { l[get_local_id(0)] = get_group_id(0) * 100 + get_local_id(0); barrier(CLK_LOCAL_MEM_FENCE); a[get_global_id(0)] = l[(get_local_id(0) + 1) % get_local_size(0)]; }\n"
"kernel void atoms(global int *a, float k) { a[8 + get_global_id(0) % 8] = 0; barrier(CLK_GLOBAL_MEM_FENCE); atomic_inc(a); atomic_max(a + 1, (int)get_global_id(0)); atomic_add(a + 2, 3); atomic_xor(a + 3, 1 << (get_global_id(0) % 31)); }\n"
"kernel void maths(global float *a, float k) { size_t i = get_global_id(0); float x = a[i] * 0.01f; a[i] = rint(1000.f * (sin(x) + exp(x) + pow(fabs(x) + 1.f, 2.5f) + native_sqrt(fabs(x)) + atan2(x, 2.f) + log2(fabs(x) + 2.f))); }\n"
"kernel void places(global int *a, float k) { size_t i = get_global_id(0); a[i] = (int)(get_global_size(0) * 1000 + get_local_size(0) * 10 + get_work_dim() + get_num_groups(0) * 100000 + get_global_offset(0)); }\n"
"typedef struct { float4 p; int n; } S;\n"
"kernel void fixed(global float *a, float k, constant S *s) { a[get_global_id(0)] = dot(s->p, (float4)(1, 2, 3, 4)) * s->n; }\n"
"constant int table[8] = {3, 1, 4, 1, 5, 9, 2, 6};\n"
"kernel void tables(global int *a, float k) { size_t i = get_global_id(0); a[i] = table[a[i] & 7] * 10 + table[i & 7]; }\n"
"kernel void shuffles(global uint4 *a, float k) { size_t i = get_global_id(0); if (i < 16) a[i] = shuffle(a[i], (uint4)(3, 0, 2, 1)) + a[i].wzyx + select(a[i], (uint4)7, (uint4)(0, 0x80000000, 0, 0x80000000)); }\n"
"kernel void image(global float *a, float k, read_only image2d_t im, sampler_t s) { int i = get_global_id(0); float4 c = read_imagef(im, s, (float2)((i % 8 + 0.5f) / 8, (i / 8 + 0.5f) / 8)); a[i] = rint(255 * c.x) + rint(255 * c.y) * 256 + get_image_width(im) * 0.5f; }\n"
"kernel void whole(global float *a, float k, read_only image2d_t im) { const sampler_t s = CLK_NORMALIZED_COORDS_FALSE | CLK_ADDRESS_CLAMP_TO_EDGE | CLK_FILTER_NEAREST; int i = get_global_id(0); a[i] = rint(255 * read_imagef(im, s, (int2)(i % 8, i / 8)).z); }\n"
"kernel void draws(global float *a, float k, write_only image2d_t im) { int i = get_global_id(0); write_imagef(im, (int2)(i % 8, i / 8), (float4)(i / 255.f, 1 - i / 255.f, k * 0.1f, 1)); }\n"
"kernel void prints(global int *a, float k) { if (get_global_id(0) == 3) printf(\"three %d %f\\n\", a[3], k); a[get_global_id(0)] += 1; }\n"
/* What compiler/ahead.c and the groups of rounds change: `if`s that are nearly always taken, one in the other, length() with all that it asks for. b: 32 places, some of them
 * too large or too small for a square. The count of the loops is not known when the kernel is made */
"kernel void meets(global float *a, float k, global const float4 *b) { int i = get_global_id(0) & 31, n = (int)(k * 21); float3 p = b[i].xyz, dv = 0; for (int j = 0; j < n; j++) { if (j == i) continue;"
"  float3 d = p - b[j].xyz; float far = dot(d, d); if (far < 90 + get_global_id(0)) { float3 w = b[i].yzx - b[j].yzx; float in = dot(w, d); if (in < 0) dv -= d * (in / far); } } a[get_global_id(0)] = rint(100 * (dv.x + 2 * dv.y - dv.z)); }\n"
"kernel void nears(global float *a, float k, global const float4 *b) { int i = get_global_id(0) & 31, n = (int)(k * 21); float4 p = b[i]; float3 dv = 0; for (int j = 0; j < n; j++) { float4 q = b[j]; float3 d = p.xyz - q.xyz;"
"  float far = length(d); if (j != i && far < 9.5f + get_global_id(0) * 0.1f) { float3 u = normalize(d); float in = dot(p.yzx - b[j].yzx, u); if (in < 0) dv -= u * in; } } a[get_global_id(0)] = rint(100 * (dv.x + 2 * dv.y - dv.z)); }\n"
"kernel void bounce(global float *a, float k, global const float4 *b) { int i = get_global_id(0) & 31, n = (int)(k * 21); float2 p = b[i].xy, v = b[i].yz; for (int j = 0; j < n; j++) { if (i == j) continue;"
"  float far = distance(p, b[j].xy); if (far < 5 + (get_global_id(0) >> 5)) { float in = dot(v - b[j].yz, p - b[j].xy); if (in < 0) v -= rint(in * 0.1f); } } a[get_global_id(0)] = v.x * 64 + v.y; }\n"
"kernel void sizes(global float *a, float k, global const float4 *b) { int i = get_global_id(0); float s = i < 32 ? 1 : i < 40 ? 1e30f : i < 48 ? 1e-25f : i < 56 ? INFINITY : NAN; float3 d = b[i & 31].xyz * s; float l = length(d);"
"  float2 e = normalize(d.xy); a[i] = isnan(l) ? -1 : isinf(l) ? -2 : rint(l / s * 1000) + (isnan(e.x) ? 0.25f : rint(e.x * 8 + 0.01f)); }\n"
"kernel void nested(global float *a, float k, global const float4 *b) { int i = get_global_id(0), n = (int)(k * 21) - (i & 3); float t = 0; for (int j = 0; j < n; j++) { float4 q = b[(i + j) & 31]; float r = q.w; if (q.x > 0) { r = q.x * 2; if (q.y > q.x)"
"  r = q.y * 3; } if (q.z < 5) { if (r > 9) { if (j == i) break; t += q.z; } } t += r; } a[i] = t; }\n"
/* What the translator does its own way (known_better() in compiler/air.c): powers and roots, first of ordinary numbers,
 * then of those at the ends. The last 7 of a float's 24 digits are not compared, as OpenCL allows 16 steps, and one that is none is like another. */
"constant float ends[8] = {0.0f, -0.0f, 1, -1, -2.5f, INFINITY, -INFINITY, NAN}; constant int whole_ends[8] = {0, 1, -1, 2, -3, 16777217, -16777217, 0x7fffffff};\n"
"uint about(float r) { return isnan(r) ? 12345u : (as_uint(r) + 64u) >> 7; }\n"
"kernel void powers(global uint *a, float k) { int i = get_global_id(0), n = i % 11 - 5; float x = (i + 1) * 0.37f, y = (i % 13 - 6) * k * 0.7f, u = ends[i & 7], v = ends[i >> 3]; int w = whole_ends[i >> 3];"
"  uint r = about(pow(x, y)) ^ rotate(about(powr(x, y)), 3u) ^ rotate(about(pown(-x, n)), 7u) ^ rotate(about(rootn(x, n)), 11u) ^ rotate(about(rootn(-x, n | 1)), 15u) ^ rotate(about(pown(1 + x * 1e-7f, 16777217 + i)), 19u);"
"  r += about(pow(u, v)) * 3u + about(powr(u, v)) * 5u + about(pown(u, w)) * 7u + about(rootn(u, w)) * 11u + about(pow(x, 5.0f)) * 13u + about(pow(-x, 7.0f)) * 17u; a[i] = r; }\n"
/* normalize() at the ends of what a float can hold: b as it is, by 2^60, 2^-60, 2^-75 and 2^-100, and with parts that are 0, infinite or none; lanes of one batch differ. (What is
 * smaller than a float of full digits counts as 0: Apple's GPU makes it that, a V3D keeps it) */
"kernel void units(global uint *a, float k, global const float4 *b) { const float by[8] = {1, 0x1p60f, 0x1p-60f, 0x1p-75f, 0x1p-100f, 0, INFINITY, NAN}; int i = get_global_id(0); float4 v = b[i & 31] * by[(i * 5 >> 2) & 7]; if (i % 9 == 0) v.x = by[i >> 3];"
"  uint r = 0; float4 n4 = normalize(v); float3 n3 = normalize(v.xyz); float2 n2 = normalize(v.xy); float all[9] = {n4.x, n4.y, n4.z, n4.w, n3.x, n3.y, n3.z, n2.x, n2.y}; for (int j = 0; j < 9; j++) r = r * 31 + (isnan(all[j]) ? 99999u : fabs(all[j]) < 0x1p-126f ? 0u : as_uint(all[j]) + 512u >> 10); a[i] = r; }\n"
/* Vectors of bytes and of numbers of 16 bits, which compiler/air.c reads and writes by whole words where they lie at a multiple of 4: each size, one after the other on the 64 bytes that a
 * group of 16 has, with neighbours that must stay as they are, one part changed alone, parts that lie where they like (vload), and the same from the threadgroup's memory */
"#define NEXT barrier(CLK_GLOBAL_MEM_FENCE | CLK_LOCAL_MEM_FENCE)\n"
"kernel void smalls(global uint *a, float k, local ushort4 *l) { int i = get_global_id(0), j = get_local_id(0); a += get_group_id(0) * 16; global uchar4 *c = (global uchar4 *)a + j; uchar4 was = *c; *c = c->wzyx + (uchar4)(1, 2, 3, 250); NEXT;"
"  global ushort2 *s = (global ushort2 *)a + j; *s = s->yx * (ushort2)(3, 5); NEXT; global uchar3 *h = (global uchar3 *)a + j; *h = h->zxy ^ (uchar3)(i, 7, 255); NEXT;"
"  global uchar2 *t = (global uchar2 *)a + j; *t = t->yx + (uchar2)i; NEXT; t += 16; *t = rotate(*t, (uchar2)(j, 3)); NEXT;"
"  if (j < 8) { global short4 *v = (global short4 *)a + j; *v = convert_short4_sat(convert_int4(*v) * 3 - i); if (j & 1) v->y = i; } NEXT; if (j < 8) { global char8 *w = (global char8 *)a + j; *w = add_sat(*w, (char8)(i, -i, 100, -100, 5, 6, 7, 8)); } NEXT;"
"  if (j < 8) { global short3 *v = (global short3 *)a + j; *v = v->zxy - (short3)(i, 1, 9); } NEXT; if (j < 4) { global uchar16 *q = (global uchar16 *)a + j; *q = q->s0f1e2d3c4b5a6978 + (uchar)i; } NEXT;"
"  global uchar *u = (global uchar *)a + 1 + 3 * j; vstore3(vload3(0, u).yzx + (uchar)i, 0, u); NEXT; if (j < 4) { global ushort8 *q = (global ushort8 *)a + j; *q = q->s70615243 * (ushort)(i + 3); } NEXT;"
"  if (j < 15) { global ushort *o = (global ushort *)a + 1 + 2 * j; vstore2(vload2(0, o).yx + (ushort2)(i, 77), 0, o); } NEXT;"
"  l[j] = (ushort4)(i, i * 300, was.x, was.y * 257); NEXT; ushort4 m = l[j ^ 1]; ((local uchar4 *)l)[2 * j] = convert_uchar4_sat(m); NEXT; a[j] ^= as_uint2(l[(j + 3) & 15]).x * 31 + m.w; }\n"
/* Small arrays of the function's own that short loops go through: a window of 3 x 3 whose places are known once a loop is written out, the middle one of nine by exchanging, sums by a number
 * that is known and by one that is not, an array read back in another order, and one that a loop of unknown length goes through */
"kernel void windows(global uint *a, float k) { int i = get_global_id(0); a += i & 0x30; barrier(CLK_GLOBAL_MEM_FENCE); uint t[9], v[9], h[4] = {0}, g[8], z[16]; for (int j = 0; j < 9; j++) t[j] = a[(i + j % 3 + j / 3 * 5) & 15] >> (j & 7);"
"  int x = (int)(t[2] + 2 * t[5] + t[8] - t[0] - 2 * t[3] - t[6]), y = (int)(t[6] + 2 * t[7] + t[8] - t[0] - 2 * t[1] - t[2]); for (int j = 0; j < 9; j++) v[j] = t[j] & 0xffff; for (int p = 0; p < 5; p++) for (int q = p + 1; q < 9; q++)"
"  if (v[q] < v[p]) { uint e = v[p]; v[p] = v[q]; v[q] = e; } for (int j = 0; j < 12; j++) h[j & 3] += t[j % 9] ^ j; for (int j = 0; j < 8; j++) g[j] = 0; for (int j = 0; j < 9; j++) g[t[j] & 7] += j + 1; uint r = 0;"
"  for (int j = 7; j >= 0; j--) r = r * 5 + g[j] + h[j >> 1]; int n = (int)(k * 6) + (i & 3); for (int j = 0; j < 16; j++) z[j] = t[j >> 1] * j; for (int j = 0; j < n; j++) r ^= z[15 - j] + j; barrier(CLK_GLOBAL_MEM_FENCE); a[i & 15] = r + v[4] * 7 + x * 3 + y; }\n"
/* Places that LLVM writes with an "or" in the place of a sum: rows of 4, 8 and 16, one whose lowest bits are not known to be 0, and an "or" that is none */
"kernel void strides(global uint *a, float k) { int i = get_global_id(0); global uint *g = a + (i & 0x30); int l = i & 3; uint w[4]; barrier(CLK_GLOBAL_MEM_FENCE); w[0] = g[l * 4]; w[1] = g[l * 4 + 1]; w[2] = g[l * 4 + 2]; w[3] = g[l * 4 + 3];"
"  uint r = w[0] + w[1] * 3 + w[2] * 5 + w[3] * 7; for (int j = 0; j < 8; j++) r = r * 3 ^ g[(l & 1) * 8 + j]; int o = (int)(k * 2) + l; r += g[(o | 1) & 15] * 11 + g[((o << 2) | 5) & 15] * 13 + g[((o * 6) | 2) & 15] * 17 + ((l << 4) | 0x13) + ((l * 12) | 3);"
"  for (int j = 0; j < 4; j++) r ^= g[((l << 2) | j) ^ 1] << j; barrier(CLK_GLOBAL_MEM_FENCE); g[i & 15] = r; }\n"
/* More arguments than Metal has places for: they come in argument buffers (compiler/links.c). Numbers of all kinds, with a buffer, an image, a sampler, constants and shared memory */
"kernel void many(global uint *a, float k, global const uint *b, read_only image2d_t p, sampler_t s, local uint *l, constant uint *c, int n0, float n1, uint4 n2, ushort n3, uchar n4, uchar3 n5, float2 n6, long n7, short2 n8, char16 n9, int n10, float n11, uint4 n12,"
"  ushort n13, uchar n14, uchar3 n15, float2 n16, long n17, short2 n18, char16 n19, int n20, float n21, uint4 n22, ushort n23, uchar n24, uchar3 n25, float2 n26, long n27, short2 n28, char16 n29, int n30, float n31, uint4 n32) {"
"  int i = get_global_id(0), j = get_local_id(0); l[j] = a[i] ^ b[i & 127]; barrier(CLK_LOCAL_MEM_FENCE); uint4 t = read_imageui(p, s, (int2)(i & 7, i >> 3 & 7)); uint r = l[j ^ 1] + t.x + t.w * 7 + c[i & 15];"
"   r = r * 5 + (uint)n0; r = r * 5 + as_uint(n1); r = r * 5 + n2.x + n2.w * 3; r = r * 5 + n3; r = r * 5 + n4; r = r * 5 + n5.y + n5.z; r = r * 5 + as_uint(n6.y); r = r * 5 + (uint)(n7 >> 5);"
"  r = r * 5 + (uint)n8.y; r = r * 5 + as_uint4(n9).z; r = r * 5 + (uint)n10; r = r * 5 + as_uint(n11); r = r * 5 + n12.x + n12.w * 3; r = r * 5 + n13; r = r * 5 + n14; r = r * 5 + n15.y +"
"  n15.z; r = r * 5 + as_uint(n16.y); r = r * 5 + (uint)(n17 >> 5); r = r * 5 + (uint)n18.y; r = r * 5 + as_uint4(n19).z; r = r * 5 + (uint)n20; r = r * 5 + as_uint(n21); r = r * 5 + n22.x +"
"  n22.w * 3; r = r * 5 + n23; r = r * 5 + n24; r = r * 5 + n25.y + n25.z; r = r * 5 + as_uint(n26.y); r = r * 5 + (uint)(n27 >> 5); r = r * 5 + (uint)n28.y; r = r * 5 + as_uint4(n29).z; r = r"
"  * 5 + (uint)n30; r = r * 5 + as_uint(n31); r = r * 5 + n32.x + n32.w * 3;"
"  a[i] = r + as_uint(k); }\n"
/* And with 32 images of all three kinds: from that number on they reach the driver in a structure */
"kernel void pictures(global uint *a, float k, read_only image2d_t p0, read_only image2d_t p1, read_only image2d_t p2, read_only image2d_t p3, read_only image2d_t p4, read_only image2d_t p5, "
"read_only image2d_t p6, read_only image2d_t p7, read_only image2d_t p8, read_only image2d_t p9, read_only image2d_t p10, read_only image2d_t p11, read_only image2d_t p12, read_only image2d_t"
" p13, read_only image2d_t p14, read_only image2d_t p15, read_only image2d_t p16, read_only image2d_t p17, read_only image2d_t p18, read_only image2d_t p19, read_only image2d_t p20, read_only"
" image2d_t p21, read_only image2d_t p22, read_only image2d_t p23, read_only image2d_t p24, read_only image2d_t p25, read_only image2d_t p26, read_only image2d_t p27, read_only image2d_t p28,"
" read_only image2d_t p29, read_only image2d_t p30, read_only image2d_t p31) {"
"  int i = get_global_id(0); int2 w = (int2)(i & 7, i >> 3); uint4 t = a[i];"
"   t = t * 3 + read_imageui(p0, w); t = t * 3 + as_uint4(read_imagei(p1, w.yx)); t = t * 3 + as_uint4(read_imagef(p2, w ^ 1)); t = t * 3 + read_imageui(p3, w); t = t * 3 +"
"  as_uint4(read_imagei(p4, w.yx)); t = t * 3 + as_uint4(read_imagef(p5, w ^ 1)); t = t * 3 + read_imageui(p6, w); t = t * 3 + as_uint4(read_imagei(p7, w.yx)); t = t * 3 +"
"  as_uint4(read_imagef(p8, w ^ 1)); t = t * 3 + read_imageui(p9, w); t = t * 3 + as_uint4(read_imagei(p10, w.yx)); t = t * 3 + as_uint4(read_imagef(p11, w ^ 1)); t = t * 3 + read_imageui(p12,"
"  w); t = t * 3 + as_uint4(read_imagei(p13, w.yx)); t = t * 3 + as_uint4(read_imagef(p14, w ^ 1)); t = t * 3 + read_imageui(p15, w); t = t * 3 + as_uint4(read_imagei(p16, w.yx)); t = t * 3 +"
"  as_uint4(read_imagef(p17, w ^ 1)); t = t * 3 + read_imageui(p18, w); t = t * 3 + as_uint4(read_imagei(p19, w.yx)); t = t * 3 + as_uint4(read_imagef(p20, w ^ 1)); t = t * 3 +"
"  read_imageui(p21, w); t = t * 3 + as_uint4(read_imagei(p22, w.yx)); t = t * 3 + as_uint4(read_imagef(p23, w ^ 1)); t = t * 3 + read_imageui(p24, w); t = t * 3 + as_uint4(read_imagei(p25,"
"  w.yx)); t = t * 3 + as_uint4(read_imagef(p26, w ^ 1)); t = t * 3 + read_imageui(p27, w); t = t * 3 + as_uint4(read_imagei(p28, w.yx)); t = t * 3 + as_uint4(read_imagef(p29, w ^ 1)); t = t *"
"  3 + read_imageui(p30, w); t = t * 3 + as_uint4(read_imagei(p31, w.yx));"
"  a[i] = t.x ^ t.y * 3 ^ t.z * 5 ^ t.w * 7 ^ as_uint(k); }\n"
/* The same with 35 buffers, two of which it writes, and reads again behind a barrier */
"kernel void pointers(global uint *a, float k, global uint *q0, global uint *q1, global uint *q2, global uint *q3, global uint *q4, global uint *q5, global uint *q6, global uint *q7, global uint *q8, global uint *q9, global uint *q10, global uint *q11, global uint *q12, global uint *q13, global uint *q14, global uint *q15, global uint *q16, global uint *q17, global uint *q18, global uint *q19, global uint *q20, global uint *q21, global uint *q22, global uint *q23, global uint *q24, global uint *q25, global uint *q26, global uint *q27, global uint *q28, global uint *q29, global uint *q30, global uint *q31, global uint *q32, global uint *q33) {"
"  int i = get_global_id(0); uint r = a[i] + as_uint(k);"
"   r = r * 3 + q0[i]; r = r * 3 + q1[i]; r = r * 3 + q2[i]; r = r * 3 + q3[i]; r = r * 3 + q4[i]; r = r * 3 + q5[i]; r = r * 3 + q6[i]; r = r * 3 + q7[i]; r = r * 3 + q8[i]; r = r * 3 + q9[i];"
"  r = r * 3 + q10[i]; r = r * 3 + q11[i]; r = r * 3 + q12[i]; r = r * 3 + q13[i]; r = r * 3 + q14[i]; r = r * 3 + q15[i]; r = r * 3 + q16[i]; r = r * 3 + q17[i]; r = r * 3 + q18[i]; r = r * 3"
"  + q19[i]; r = r * 3 + q20[i]; r = r * 3 + q21[i]; r = r * 3 + q22[i]; r = r * 3 + q23[i]; r = r * 3 + q24[i]; r = r * 3 + q25[i]; r = r * 3 + q26[i]; r = r * 3 + q27[i]; r = r * 3 + q28[i];"
"  r = r * 3 + q29[i]; r = r * 3 + q30[i]; r = r * 3 + q31[i]; r = r * 3 + q32[i]; r = r * 3 + q33[i];"
"  int o = (i & 0x70) | (i + 1 & 15); q33[i] = r; q20[i] = r ^ 77; barrier(CLK_GLOBAL_MEM_FENCE); a[i] = q33[o] + q20[o] * 3 + r; }\n"
/* shuffle2() of vectors of 16 parts, which reach the driver as one vector of 32: each type, with a mask that is known, one that is not (more than its low 5 bits do not count) and
 * a short one. And prefetch(), which asks for nothing that a result shows. What they leave, processor() below works out too */
"#define PAIRED(name, T, U) kernel void name(global uint *a, float k) { int i = get_global_id(0); prefetch(a + (i ^ 1), 1); int16 z = (int16)(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15) * (int)(k * 26) + (int)(a[i] % 1009u);"
"  T##16 x = convert_##T##16(z & 127), y = convert_##T##16((z * 5 & 127) - 128); U##16 m = convert_##U##16(z * 7 & 255);"
"  T##16 r = shuffle2(x, y, (U##16)(3, 19, 0, 31, 8, 24, 15, 16, 7, 23, 1, 17, 30, 14, 9, 28)), q = shuffle2(x, y, m); T##4 s = shuffle2(x, y, (U##4)(29, m.s3, 2, m.s9)), t = shuffle2(y, x, m.s4567);"
"  int16 w = convert_int16(r) * (int16)(1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27, 29, 31) + convert_int16(q) * (int16)(33, 35, 37, 39, 41, 43, 45, 47, 49, 51, 53, 55, 57, 59, 61, 63);"
"  int8 v = w.lo + w.hi + convert_int16((T##16)(s, t, s, t)).lo * (int8)(65, 67, 69, 71, 73, 75, 77, 79); int4 u = v.lo + v.hi; a[i] = (uint)(u.x + u.y + u.z + u.w); }\n"
"PAIRED(paired_char, char, uchar) PAIRED(paired_short, short, ushort) PAIRED(paired_int, int, uint) PAIRED(paired_float, float, uint)\n"
"kernel void ahead(global uint *a, float k, global const float4 *b) { int i = get_global_id(0); prefetch(b + (i & 31), 2); prefetch((global const char *)a + i, 64); a[i] = a[i] * 3 + (uint)(int)b[i & 31].x; }\n"
/* A place that is not there is read by nobody: b[j] with j == i for places beyond the end */
"kernel void absent(global int *a, float k, global const int *b) { int i = get_global_id(0), far = i * 0x3000000, t = 0; for (int j = 0; j < (int)(k * 21); j++) { if (j + far == i + far * 2) continue; int at = i < 40 ? j : (i == j ? far : j); if (at != i) t += b[at & 127] ^ j; } a[i] = t; }\n";

/* What the kernels of `worked_out` leave of the words that they are given, worked out by the processor: tools/opencl.sh asks for it with PROCESSOR=1, and nothing runs on a GPU here then */
static const char *const worked_out[] = {"paired_char", "paired_short", "paired_int", "paired_float", "ahead"};

static unsigned processor(const char *name, int i, unsigned a)
{
    if (strcmp(name, "ahead") == 0) {
        return a * 3 + (unsigned)((i & 31) * 7 % 11 - 5);
    }
    static const int known[16] = {3, 19, 0, 31, 8, 24, 15, 16, 7, 23, 1, 17, 30, 14, 9, 28}; // (all four types hold the numbers whole)
    int x[32], other[32], m[16], sum = 0;
    for (int j = 0; j < 16; j++) {
        const int z = j * 39 + (int)(a % 1009);
        other[16 + j] = x[j] = z & 127;
        other[j] = x[16 + j] = (z * 5 & 127) - 128;
        m[j] = z * 7 & 31;
    }
    for (int j = 0; j < 16; j++) {
        sum += x[known[j]] * (2 * j + 1) + x[m[j]] * (2 * j + 33);
    }
    const int few[4] = {29, m[3], 2, m[9]};
    for (int j = 0; j < 4; j++) {
        sum += x[few[j]] * (65 + 2 * j) + other[m[4 + j]] * (73 + 2 * j);
    }
    return (unsigned)sum;
}

static cl_int bad;
static void must(cl_int e, const char *what)
{
    if (e != 0) {
        printf("%s: error %d\n", what, e);
        bad = 1;
    }
}

int main(int count, char **names)
{
    for (size_t k = 0; getenv("PROCESSOR") != NULL && k < sizeof(worked_out) / sizeof(worked_out[0]); k++) {
        printf(getenv("LIST") != NULL ? "%s" : "%s:", worked_out[k]);
        for (int i = 0; i < N && getenv("LIST") == NULL; i++) {
            printf(" %08x", processor(worked_out[k], i, (unsigned)(i * 0x01234567 + 99)));
        }
        printf("\n");
    }
    if (getenv("PROCESSOR") != NULL) {
        return 0;
    }
    cl_platform_id platform;
    cl_device_id device;
    cl_uint n = 0;
    cl_int e = 0;
    if (clGetPlatformIDs(1, &platform, NULL) != 0 || (e = clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 1, &device, &n)) != 0) {
        printf("no device: %d\n", e);
        return 1;
    }
    char text[4096];
    clGetDeviceInfo(device, CL_DEVICE_NAME, sizeof(text), text, NULL);
    cl_ulong shared = 0, bytes = 0, most = 0;
    cl_uint units = 0;
    size_t group = 0;
    clGetDeviceInfo(device, CL_DEVICE_LOCAL_MEM_SIZE, 8, &shared, NULL);
    clGetDeviceInfo(device, CL_DEVICE_GLOBAL_MEM_SIZE, 8, &bytes, NULL);
    clGetDeviceInfo(device, CL_DEVICE_MAX_MEM_ALLOC_SIZE, 8, &most, NULL);
    clGetDeviceInfo(device, CL_DEVICE_MAX_COMPUTE_UNITS, 4, &units, NULL);
    clGetDeviceInfo(device, CL_DEVICE_MAX_WORK_GROUP_SIZE, sizeof(group), &group, NULL);
    fprintf(stderr, "opencl: %s, %u units, groups of %zu, %llu KB shared, %llu MB, %llu MB at once\n", text, units, group, shared >> 10, bytes >> 20, most >> 20);
    clGetDeviceInfo(device, CL_DEVICE_EXTENSIONS, sizeof(text), text, NULL);
    fprintf(stderr, "opencl: %s\n", text);
    cl_context context = clCreateContext(NULL, 1, &device, NULL, NULL, &e);
    must(e, "context");
    cl_command_queue queue = clCreateCommandQueue(context, device, 0, &e);
    must(e, "queue");
    const char *lines = source;
    cl_program program = clCreateProgramWithSource(context, 1, &lines, NULL, &e);
    must(e, "program");
    e = clBuildProgram(program, 1, &device, "", NULL, NULL);
    cl_program loose = NULL;
    if (e == 0) {
        loose = clCreateProgramWithSource(context, 1, &lines, NULL, &e);
        must(e, "second program");
        must(clBuildProgram(loose, 1, &device, "-cl-fast-relaxed-math", NULL, NULL), "second build");
    }
    if (e != 0) {
        clGetProgramBuildInfo(program, device, CL_PROGRAM_BUILD_LOG, sizeof(text), text, NULL);
        printf("build: error %d\n%s\n", e, text);
        return 1;
    }
    static const char *const all[] = {"simple", "mads", "mads16", "fmas", "loose", "divided", "divided_most", "divided_more", "divided_far", "divided_last", "ints", "longs", "shorts", "chars", "halves", "locals", "atoms", "maths", "places", "fixed", "tables",
                                      "shuffles", "image", "whole", "draws", "prints", "meets", "nears", "bounce", "sizes", "nested", "powers", "units", "smalls", "windows", "strides", "many", "pictures", "pointers", "absent",
                                      "paired_char", "paired_short", "paired_int", "paired_float", "ahead"};
    for (size_t k = 0; k < sizeof(all) / sizeof(all[0]); k++) {
        int wanted = count < 2;
        for (int i = 1; i < count; i++) {
            wanted |= strcmp(names[i], all[k]) == 0;
        }
        if (!wanted) {
            continue;
        }
        if (getenv("LIST") != NULL) {
            printf("%s\n", all[k]);
            continue;
        }
        bad = 0;
        cl_kernel kernel = clCreateKernel(strcmp(all[k], "loose") == 0 ? loose : program, all[k], &e);
        if (e != 0) {
            printf("%s: no kernel, %d\n", all[k], e);
            continue;
        }
        const int floats = strstr("simple mads mads16 fmas loose maths fixed image whole draws", all[k]) != NULL;
        union { float f[N]; int i[N]; } data;
        for (int i = 0; i < N; i++) {
            if (floats) {
                data.f[i] = (float)(i * 7 % 23) - 5;
            } else {
                data.i[i] = i * 0x01234567 + 99;
            }
        }
        if (strcmp(all[k], "atoms") == 0) {
            memset(&data, 0, sizeof(data));
        }
        const float factor = 1.5f;
        cl_mem buffer = clCreateBuffer(context, CL_MEM_READ_WRITE | CL_MEM_COPY_HOST_PTR, sizeof(data), &data, &e), image = NULL, constants = NULL;
        must(e, "buffer");
        cl_sampler sampler = NULL;
        must(clSetKernelArg(kernel, 0, sizeof(buffer), &buffer), "argument 0");
        must(clSetKernelArg(kernel, 1, sizeof(factor), &factor), "argument 1");
        if (strcmp(all[k], "locals") == 0) {
            must(clSetKernelArg(kernel, 2, 16 * sizeof(int), NULL), "shared memory");
        } else if (strcmp(all[k], "smalls") == 0) {
            must(clSetKernelArg(kernel, 2, 16 * 8, NULL), "shared memory");
        } else if (strcmp(all[k], "fixed") == 0) {
            struct { float p[4]; int n, pad[3]; } s = {{1, 2, 3, 4}, 3, {0}};
            constants = clCreateBuffer(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, sizeof(s), &s, &e);
            must(clSetKernelArg(kernel, 2, sizeof(constants), &constants), "constants");
        } else if (strstr("meets nears bounce sizes nested units absent ahead", all[k]) != NULL) {
            float b[32][4];
            for (int i = 0; i < 32; i++) {
                b[i][0] = (float)(i * 7 % 11) - 5;
                b[i][1] = (float)(i * 5 % 13) - 6;
                b[i][2] = (float)(i * 3 % 17) - 8;
                b[i][3] = (float)(i % 5);
            }
            constants = clCreateBuffer(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, sizeof(b), b, &e);
            must(clSetKernelArg(kernel, 2, sizeof(constants), &constants), "places");
        } else if (strcmp(all[k], "many") == 0) {
            unsigned pixels[8 * 8 * 4], b[128];
            for (int i = 0; i < 8 * 8 * 4; i++) {
                pixels[i] = (unsigned)i * 0x10305 + 3;
            }
            for (int i = 0; i < 128; i++) {
                b[i] = (unsigned)i * 0x8040201 + 5;
            }
            const cl_image_format format = {CL_RGBA, CL_UNSIGNED_INT32};
            const cl_image_desc what = {.image_type = CL_MEM_OBJECT_IMAGE2D, .image_width = 8, .image_height = 8};
            image = clCreateImage(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, &format, &what, pixels, &e);
            must(e, "image");
            constants = clCreateBuffer(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, sizeof(b), b, &e);
            sampler = clCreateSampler(context, CL_FALSE, CL_ADDRESS_CLAMP_TO_EDGE, CL_FILTER_NEAREST, &e);
            must(clSetKernelArg(kernel, 2, sizeof(constants), &constants) | clSetKernelArg(kernel, 3, sizeof(image), &image) | clSetKernelArg(kernel, 4, sizeof(sampler), &sampler)
                 | clSetKernelArg(kernel, 5, 16 * sizeof(int), NULL) | clSetKernelArg(kernel, 6, sizeof(constants), &constants), "the first arguments");
            for (int i = 0; i < 33; i++) {
                static const size_t bytes[10] = {4, 4, 16, 2, 1, 4, 8, 8, 4, 16};
                unsigned char number[16];
                for (int m = 0; m < 16; m++) {
                    number[m] = (unsigned char)(i * 29 + m * 13 + 1);
                }
                must(clSetKernelArg(kernel, (cl_uint)(7 + i), bytes[i % 10], number), "a number");
            }
        } else if (strcmp(all[k], "pictures") == 0) {
            for (int i = 0; i < 32; i++) {
                union { unsigned u[8 * 8 * 4]; float f[8 * 8 * 4]; } p;
                for (int m = 0; m < 8 * 8 * 4; m++) {
                    if (i % 3 == 2) {
                        p.f[m] = (float)(m * 7 % 31 + i) * 0.25f;
                    } else {
                        p.u[m] = (unsigned)(m * 0x10305 + i * 77);
                    }
                }
                static const cl_channel_type types[3] = {CL_UNSIGNED_INT32, CL_SIGNED_INT32, CL_FLOAT};
                const cl_image_format format = {CL_RGBA, types[i % 3]};
                const cl_image_desc what = {.image_type = CL_MEM_OBJECT_IMAGE2D, .image_width = 8, .image_height = 8};
                cl_mem one = clCreateImage(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, &format, &what, &p, &e);
                must(e, "one of its images"); // (it stays until the program ends)
                must(clSetKernelArg(kernel, (cl_uint)(2 + i), sizeof(one), &one), "an image");
            }
        } else if (strcmp(all[k], "pointers") == 0) {
            for (int i = 0; i < 34; i++) {
                unsigned b[N];
                for (int m = 0; m < N; m++) {
                    b[m] = (unsigned)(i * 1000003 + m * 7919);
                }
                cl_mem one = clCreateBuffer(context, CL_MEM_READ_WRITE | CL_MEM_COPY_HOST_PTR, sizeof(b), b, &e);
                must(clSetKernelArg(kernel, (cl_uint)(2 + i), sizeof(one), &one), "a buffer");
                must(e, "one of its buffers"); // (they stay until the program ends: a kernel does not keep its arguments)
            }
        } else if (strcmp(all[k], "image") == 0 || strcmp(all[k], "whole") == 0 || strcmp(all[k], "draws") == 0) {
            unsigned char pixels[8 * 8 * 4];
            for (int i = 0; i < 8 * 8 * 4; i++) {
                pixels[i] = (unsigned char)(i * 5 + 3);
            }
            const cl_image_format format = {CL_RGBA, CL_UNORM_INT8};
            const cl_image_desc what = {.image_type = CL_MEM_OBJECT_IMAGE2D, .image_width = 8, .image_height = 8};
            image = clCreateImage(context, CL_MEM_READ_WRITE | CL_MEM_COPY_HOST_PTR, &format, &what, pixels, &e);
            must(e, "image");
            must(clSetKernelArg(kernel, 2, sizeof(image), &image), "argument 2");
            if (strcmp(all[k], "image") == 0) {
                sampler = clCreateSampler(context, CL_TRUE, CL_ADDRESS_CLAMP_TO_EDGE, CL_FILTER_LINEAR, &e);
                must(clSetKernelArg(kernel, 3, sizeof(sampler), &sampler), "argument 3");
            }
        }
        const size_t global = N, local = 16;
        const size_t offset = strcmp(all[k], "divided") == 0 ? 1000003 : strcmp(all[k], "divided_most") == 0 ? (1 << 24) - 1024 - N : strcmp(all[k], "divided_more") == 0 ? (1 << 24) - 1023 - N
            : strcmp(all[k], "divided_far") == 0 ? 123456789 : strcmp(all[k], "divided_last") == 0 ? 0x7ffffff1 - N : 0;
        must(clEnqueueNDRangeKernel(queue, kernel, 1, offset != 0 ? &offset : NULL, &global, &local, 0, NULL, NULL), "dispatch");
        must(clFinish(queue), "finish");
        if (strcmp(all[k], "draws") == 0) {
            const size_t from[3] = {0}, size[3] = {8, 8, 1};
            must(clEnqueueReadImage(queue, image, CL_TRUE, from, size, 0, 0, &data, 0, NULL, NULL), "read image");
        } else {
            must(clEnqueueReadBuffer(queue, buffer, CL_TRUE, 0, sizeof(data), &data, 0, NULL, NULL), "read");
        }
        printf("%s:", all[k]);
        for (int i = 0; i < N && !bad; i++) {
            printf(" %08x", data.i[i]);
        }
        printf(bad ? " error\n" : "\n");
    }
    return 0;
}
