// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// filters.metal: for tools/filters.sh: kernels that go down or along the lines of a picture, each lane beside the next one, whose lookups the compiler joins (share_lookups() in
// compiler/sharing.c): fewer_: there must be fewer of them than with one for each number. same_: what is in between forbids it, or nothing is gained: the same number. any_: only the results count
#include <metal_stdlib>
using namespace metal;
struct Sizes { int width, height, radius, stride; };
#define ARGS uint2 g [[thread_position_in_grid]], device float *in [[buffer(0)]], device float *out [[buffer(1)]], device const float *w [[buffer(2)]], constant Sizes &s [[buffer(3)]], \
             constant float *cw [[buffer(4)]], device uint *more [[buffer(5)]]
#define ARGS_BUT device float *in [[buffer(0)]], device float *out [[buffer(1)]], device const float *w [[buffer(2)]], constant Sizes &s [[buffer(3)]]
#define GO const int x = g.x, y = g.y, r = s.radius; float a = 0
#define EACH for (int k = -r; k <= r; k++)
#define PUT out[y * s.stride + x] = a
#define AT(X, Y) in[(Y) * s.stride + (X)]
#define DOWN clamp(y + k, 0, s.height - 1)
#define ALONG clamp(x + k, 0, s.width - 1)

kernel void fewer_down(ARGS) { GO; EACH { a += AT(x, y + k + r) * w[k + r]; } PUT; }
kernel void fewer_down_clamped(ARGS) { GO; EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void fewer_down_constant(ARGS) { GO; EACH { a += AT(x, DOWN) * cw[k + r]; } PUT; }
kernel void fewer_down_mirrored(ARGS) { GO; EACH { int b = abs(y + k); b = b >= s.height ? 2 * s.height - b - 2 : b; a += AT(x, clamp(b, 0, s.height - 1)) * w[k + r]; } PUT; }
kernel void fewer_down_pairs(ARGS) { GO; float2 c = 0; EACH { c += reinterpret_cast<device float2 *>(in)[(y + k + r) * (s.stride / 2) + x] * w[k + r]; } a = c.x * 3 + c.y; PUT; }
kernel void any_down_fours(ARGS) { GO; float4 c = 0; EACH { c += reinterpret_cast<device float4 *>(in)[(y + k + r) * (s.stride / 4) + x] * w[k + r]; } a = c.x * 3 + c.y + c.z * 5 + c.w * 7; PUT; }
kernel void any_down_bytes(ARGS) { GO; EACH { a += reinterpret_cast<device uchar *>(in)[DOWN * s.stride + x] * w[k + r]; } PUT; }
kernel void any_down_shorts(ARGS) { GO; EACH { a += reinterpret_cast<device ushort *>(in)[DOWN * s.stride + x] * w[k + r]; } PUT; }
kernel void fewer_down_range(ARGS) { GO; for (int j = max(y - r, 0); j <= min(y + r, s.height - 1); j++) { a += AT(x, j) * w[j - y + r]; } PUT; }
kernel void fewer_down_steps(ARGS) { GO; int at = y * s.stride + x; for (int k = 0; k <= 2 * r; k++) { a += in[at] * w[k]; at += s.stride; } PUT; }
kernel void any_down_one_way(ARGS) { const int i = g.y * uint(s.stride) + g.x, x = i % s.stride, y = i / s.stride, r = s.radius; float a = 0; EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void any_down_inside(ARGS) { GO; EACH { const int b = y + k; if (b >= 0 && b < s.height) { a += AT(x, b) * w[k + r]; } } PUT; }
kernel void any_down_short(ARGS) { GO; for (short k = -r; k <= r; k++) { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void any_down_until(ARGS) { GO; EACH { if (y + k >= s.height) { break; } a += AT(x, max(y + k, 0)) * w[k + r]; } PUT; }
kernel void fewer_down_colours(ARGS) { GO; float4 c = 0; EACH { c += float4(as_type<uchar4>(AT(x, DOWN))) * w[k + r]; } a = c.x + c.y * 3 + c.z * 5 + c.w * 7; PUT; }
kernel void fewer_two_pictures(ARGS) { GO; EACH { a += AT(x, DOWN) * w[k + r] - out[(DOWN + s.height * 2) * s.stride + x]; } more[y * s.stride + x] = as_type<uint>(a); }

// the picture's edges for the thread's own place too, which only the size of the grid says to be never reached
kernel void fewer_down_edges(ARGS) { GO; EACH { a += AT(clamp(x, 0, s.width - 1), DOWN) * w[k + r]; } PUT; }
kernel void any_down_edges_short(uint2 u [[thread_position_in_grid]], ARGS_BUT) { const ushort2 g = ushort2(u); GO; EACH { a += AT(clamp(x, 0, s.width - 1), DOWN) * w[k + r]; } PUT; }
kernel void any_down_returns(ARGS) { if (g.x >= uint(s.width) || g.y >= uint(s.height)) { return; } GO; EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void any_down_returns_early(ARGS) { GO; if (x < 0 || s.width - 1 < x || !(y <= s.height - 1)) { more[y * s.stride + x] = 5; return; } EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void any_down_before_edge(ARGS) { GO; EACH { a += AT(min(x, s.width - 3), DOWN) * w[k + r] + AT(max(x, 2), DOWN); } PUT; }
kernel void any_down_border(ARGS) { GO; if (x < 2 || x >= s.width - 2 || y >= s.height - 1) { out[y * s.stride + x] = -1; return; } EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
kernel void any_limits(ARGS) { GO; a = min(x, s.width) + 3 * max(x, s.width) + 5 * min(x, 0) + 7 * max(-1, x) + 11 * (s.width > x) + 13 * (0 > x) + 17 * (x >= s.width - 1) + 19 * (g.x < uint(s.width))
    + 23 * (g.y >= uint(s.height - 1)) + 29 * min(g.y, uint(s.height)) + 31 * max(uint(s.height - 1), g.y) + r; PUT; }

kernel void any_along(ARGS) { GO; EACH { a += AT(x + k + r, y) * w[k + r]; } PUT; }
kernel void fewer_along_clamped(ARGS) { GO; EACH { a += AT(ALONG, y) * w[k + r]; } PUT; }
kernel void fewer_along_constant(ARGS) { GO; EACH { a += AT(ALONG, y) * cw[k + r]; } PUT; }
kernel void fewer_along_mirrored(ARGS) { GO; EACH { int b = abs(x + k); b = b >= s.width ? 2 * s.width - b - 2 : b; a += AT(clamp(b, 0, s.width - 1), y) * w[k + r]; } PUT; }
kernel void fewer_along_colours(ARGS) { GO; float4 c = 0; EACH { c += float4(as_type<uchar4>(AT(ALONG, y))) * w[k + r]; } a = c.x + c.y * 3 + c.z * 5 + c.w * 7; PUT; }
kernel void any_along_range(ARGS) { GO; for (int j = max(x - r, 0); j <= min(x + r, s.width - 1); j++) { a += AT(j, y) * w[j - x + r]; } PUT; }
kernel void fewer_backwards(ARGS) { GO; EACH { a += AT(clamp(s.width - 1 - x + k, 0, s.width - 1), y) * w[k + r]; } PUT; }
kernel void any_twice_as_far(ARGS) { GO; EACH { a += AT(clamp(2 * x + k, 0, s.width - 1), y) * w[k + r]; } PUT; }
kernel void any_far_apart(ARGS) { GO; EACH { a += AT(clamp(x + 7 * k, 0, s.width - 1), y) * w[k + r]; } PUT; }
kernel void any_uneven(ARGS) { GO; const int far[9] = { -23, -9, -8, 0, 1, 1, 13, 29, 30 }; for (int k = 0; k < 9; k++) { a += AT(clamp(x + far[k], 0, s.width - 1), y) * w[k]; } PUT; }
kernel void any_wrapped(ARGS) { GO; EACH { a += AT((x + k) & 31, y) * w[k + r]; } PUT; }
kernel void any_of_a_square(ARGS) { GO; for (int j = -1; j <= 1; j++) { for (int k = -1; k <= 1; k++) { a += AT(ALONG, clamp(y + j, 0, s.height - 1)) * w[(j + 1) * 3 + k + 1]; } } PUT; }
kernel void any_of_a_wide_square(ARGS) { GO; for (int j = 0; j < 5; j++) { for (int k = 0; k < 5; k++) { a += AT(x + k, y + j) * (w[j] * w[k]); } } PUT; }

// One of the numbers may have changed in between, or says where the next one is
kernel void any_stores(ARGS) { GO; EACH { a += AT(x, DOWN) * w[k + r]; more[y * s.stride + x] = uint(a); } PUT; }
kernel void same_volatile(ARGS) { GO; EACH { a += static_cast<device volatile float *>(in)[DOWN * s.stride + x] * w[k + r]; } PUT; }
kernel void any_followed(ARGS) { GO; int at = y * s.stride + x; for (int k = 0; k < 6; k++) { a += in[at] * w[k]; at = (y + (int(in[at]) & 3)) * s.stride + x; } PUT; }
kernel void any_followed_along(ARGS) { GO; int on = 0; for (int k = 0; k < 6; k++) { const float v = AT(clamp(x + k + on, 0, s.width - 1), y), u = AT(clamp(x + k + on + 1, 0, s.width - 1), y); a += v * 3 + u; on = int(w[k]) & 3; } PUT; }
kernel void any_branches(ARGS) { GO; EACH { if (((x + k) & 5) != 1) { a += AT(ALONG, y) * w[k + r]; } } PUT; }
kernel void any_own_edge(ARGS) { GO; if (x < r || x >= s.width - r) { a = AT(x, y); } else { EACH { a += AT(x + k, y) * w[k + r]; } } PUT; }
kernel void any_after_leaving(ARGS) { GO; if (x % 5 == 3) { return; } EACH { a += AT(x, DOWN) * w[k + r]; } PUT; }
