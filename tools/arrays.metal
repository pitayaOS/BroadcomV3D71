// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include <metal_stdlib>
using namespace metal;
// Small arrays of a function's own at places that only the thread knows, and loops whose rounds are counted by a number that goes on through two of them: tools/arrays.sh
#define ARGS device const uint *a [[buffer(0)]], device uint *o [[buffer(1)]], constant uint &many [[buffer(2)]], uint p [[thread_position_in_grid]]
constant float4 colors[6] = { float4(1,2,3,4), float4(5,6,7,8), float4(-1,.5,.25,0), float4(9), float4(0,1,0,1), float4(3,1,4,1) };
constant short3 steps[5] = { short3(1,-1,2), short3(-300,7,9), short3(0), short3(32000,1,1), short3(-5,-6,-7) };
constant uchar bytes[7] = { 1, 200, 3, 44, 255, 6, 77 };
kernel void t_colors(ARGS) { float4 c = colors[a[p] % 6], d = colors[(a[p] >> 8) % 6]; o[p] = as_type<uint>(dot(c, d.wzyx) + c.y); }
kernel void t_steps(ARGS) { int3 c = int3(steps[a[p] % 5]) * int3(steps[(a[p] >> 5) % 5]); o[p] = uint(c.x + c.y * 3 + c.z * 7); }
kernel void t_bytes(ARGS) { o[p] = bytes[a[p] % 7] * 1000u + bytes[(a[p] >> 9) % 7]; }
kernel void t_one(ARGS) { uint n[1] = { a[p] }; o[p] = n[(many - many)] + 1; }
kernel void w_place(ARGS) { uint n[8]; for (uint i = 0; i < 8; i++) n[i] = a[p + i]; n[a[p] & 7] = 5; n[a[p + 1] & 7] ^= 77; uint s = 0; for (uint i = 0; i < 8; i++) s = s * 31 + n[i]; o[p] = s; }
kernel void w_sort(ARGS) { uint n[9]; for (uint i = 0; i < 9; i++) n[i] = a[p + i] & 0xffff; for (uint i = 1; i < 9; i++) { uint v = n[i]; int j = int(i) - 1; while (j >= 0 && n[j] > v) { n[j + 1] = n[j]; j--; } n[j + 1] = v; } o[p] = n[4] * 65536 + n[(a[p] >> 20) % 9]; }
kernel void w_hist(ARGS) { ushort n[16] = {}; for (uint i = 0; i < many + (p & 3); i++) n[a[p + i] & 15]++; uint s = 0; for (uint i = 0; i < 16; i++) s = s * 3 + n[i]; o[p] = s; }
kernel void w_branch(ARGS) { float2 n[4] = { float2(1), float2(2), float2(3), float2(4) }; if (a[p] & 1) n[(a[p] >> 1) & 3] = float2(a[p] & 255, 7); else if (a[p] & 2) n[(a[p] >> 3) & 3].y = 9; for (uint i = 0; i < (a[p] >> 5 & 7); i++) { n[i & 3].x += n[(i + 1) & 3].y; if (n[i & 3].x > 60) break; } o[p] = uint(n[0].x * 3 + n[1].x * 5 + n[2].y * 7 + n[3].x * 11); }
kernel void l_two(ARGS) { uint n[9]; int i = 0; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) n[i++] = a[p + 5 + y * 3 + x]; o[p] = n[a[p] % 9] * 3 + n[4]; }
kernel void l_down(ARGS) { uint n[12]; int i = 11; for (int y = 0; y < 4; y++) for (int x = 0; x < 3; x++) n[i--] = a[p + x] + y; o[p] = n[a[p] % 12] - n[(a[p] >> 7) % 12]; }
kernel void l_by2(ARGS) { uint n[8]; uint i = 0; for (int y = 0; y < 2; y++) for (int x = 0; x < 8; x += 2) { n[i] = a[p + x + y]; i += 1; } uint s = 0, k = many; for (int y = 0; y < 5; y++) for (int x = 0; x < 3; x++) { s = s * 7 + (k ^ n[(k + 1) & 7]); k++; } o[p] = s; }
kernel void l_from(ARGS) { uint s = 0, k = a[p] & 1023; for (int y = 0; y < 3; y++) { uint e = k + 4; do { s = s * 5 + a[p + (k & 63)]; k++; } while (k != e); } o[p] = s ^ k; }
kernel void l_wrap(ARGS) { uint s = 0, k = 0xfffffffdu + (a[p] & 7); for (int y = 0; y < 2; y++) { uint e = k + 6; do { s = s * 5 + (k & 255); k += 2; } while (k != e); } o[p] = s; }
kernel void l_leave(ARGS) { uint n[4] = { 0, 0, 0, 0 }, k = 0; for (int y = 0; y < 3; y++) { uint e = k + 4; do { if ((a[p + k] & 15) == 3) break; n[(a[p + k] >> 4) & 3] += k; k++; } while (k != e); } o[p] = n[0] + n[1] * 10 + n[2] * 100 + n[3] * 1000 + (k << 20); }
// A block of 4 x 4 numbers of a product of matrices: with the short loops written out the rows are values, some of them put aside, and without they are an array in memory.
// (Whole numbers, so that the order in which they are added does not matter)
#define ROW(n) float4(uint4(a[(n) & 4095], a[((n) + 1) & 4095], a[((n) + 2) & 4095], a[((n) + 3) & 4095]) & 15)
kernel void m_block(ARGS) {
	float4 r[4] = { 0, 0, 0, 0 };
	for (uint k = 0; k < many; k++) {
		const float4 b0 = ROW((k * 4 + 0) * many + p * 4), b1 = ROW((k * 4 + 1) * many + p * 4), b2 = ROW((k * 4 + 2) * many + p * 4), b3 = ROW((k * 4 + 3) * many + p * 4);
		for (uint i = 0; i < 4; i++) { const float4 x = ROW(((p + i) * many + k) * 4); r[i] += x.x * b0 + x.y * b1 + x.z * b2 + x.w * b3; }
	}
	uint s = 0;
	for (uint i = 0; i < 4; i++) { const uint4 n = uint4(r[i]); s = s * 31 + n.x + n.y * 3 + n.z * 5 + n.w * 7; }
	o[p] = s;
}
// Constants of 192 bytes, once in memory for all threads
constant uint longer[48] = { 535707, 751903, 60828, 976481, 522301, 108744, 328941, 237410, 779707, 983709, 517100, 798507, 213855, 522884, 27502, 454515, 855954, 586117, 381840, 816709, 334714, 150851, 291016, 932888, 265707, 277329, 3722, 11142, 439261, 451896, 347826, 349143, 606716, 657774, 417101, 429453, 380986, 412885, 803677, 626605, 45236, 757470, 870122, 348035, 305559, 553253, 136607, 695949 };
constant float pieces[6][8] = { { -382, 675, 236, 201, -993, 221, 389, 450 }, { -307, -864, -365, -272, 677, -373, -15, 427 }, { -353, -621, -14, -32, 444, -639, -883, -475 }, { 998, 924, -953, 945, 536, -267, 731, -172 }, { -962, 125, 614, -142, -250, -229, 185, 723 }, { -981, -72, -904, 450, -629, 278, 957, 955 } };
kernel void t_longer(ARGS) { o[p] = longer[a[p] % 48] ^ longer[(a[p] >> 9) % 48] ^ longer[5]; }
kernel void t_pieces(ARGS) { const uint k = a[p] % 6; const int x = int(a[p] >> 8 & 3); int s = 0; for (int i = 7; i >= 0; i--) s = s * x + int(pieces[k][i]); o[p] = uint(s); }
