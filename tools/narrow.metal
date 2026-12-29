// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// narrow.metal: for tools/narrow.m: bytes and 16-bit numbers beside each other in a buffer. row_: they come with fewer lookups than there are numbers. one_: they do not.
// (one_four_known: a word, known as such, came as one before. Bound at 1 to 3 it is a question to a V3D: does its TMU read a word there?)
// Each kernel reads buffer 0, of 4,096 threads' numbers and a few more on both sides, and writes a word for each thread
#include <metal_stdlib>
using namespace metal;
#define ARGS(T) device const T *p [[buffer(0)]], device uint *out [[buffer(1)]], constant int &w [[buffer(2)]], device uchar *own [[buffer(3)]], uint g [[thread_position_in_grid]]
#define MIX(x) s = (s ^ uint(x)) * 16777619u
#define BEGIN uint s = 2166136261u; const int i = g + 2 * w + 8
#define END out[g] = s
kernel void row_bytes3(ARGS(uchar)) { BEGIN; MIX(p[i - 1]); MIX(p[i]); MIX(p[i + 1]); END; }
kernel void row_bytes2(ARGS(uchar)) { BEGIN; MIX(p[i - 1]); MIX(p[i + 1]); END; }
kernel void row_bytes5(ARGS(uchar)) { BEGIN; for (int k = -2; k <= 2; k++) MIX(p[i + k]); END; }
kernel void row_bytes13(ARGS(uchar)) { BEGIN; for (int k = -6; k <= 6; k++) MIX(p[i + k]); END; }
kernel void row_bytes16(ARGS(uchar)) { BEGIN; for (int k = -8; k < 8; k++) MIX(p[i + k]); END; }
kernel void row_bytes_far(ARGS(uchar)) { BEGIN; MIX(p[i]); MIX(p[i + 12]); MIX(p[i + 1]); MIX(p[i + 25]); END; }
kernel void row_signed(ARGS(char)) { BEGIN; MIX(int(p[i - 1]) - p[i + 2]); MIX(p[i]); END; }
kernel void row_shorts3(ARGS(ushort)) { BEGIN; MIX(p[i - 1]); MIX(p[i]); MIX(p[i + 1]); END; }
kernel void row_shorts2(ARGS(ushort)) { BEGIN; MIX(p[i]); MIX(p[i + 1]); END; }
kernel void row_shorts7(ARGS(short)) { BEGIN; for (int k = -3; k <= 3; k++) MIX(int(p[i + k])); END; }
kernel void row_shorts9(ARGS(ushort)) { BEGIN; for (int k = -4; k <= 4; k++) MIX(p[i + k]); END; }
kernel void row_halves(ARGS(half)) { BEGIN; const float a = p[i - 1], b = p[i], c = p[i + 1]; MIX(isnan(a) ? 1 : as_type<uint>(a * 0.5f)); MIX(isnan(b) ? 1 : as_type<uint>(b + 0.0f)); MIX(isnan(c) ? 1 : as_type<uint>(c * 2.0f)); END; }
kernel void row_bayer(ARGS(ushort)) { BEGIN; for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) MIX(p[i + y * w + x]); END; }
kernel void row_sobel(ARGS(uchar)) { BEGIN; MIX(p[i - w - 1]); MIX(p[i + w + 1]); MIX(p[i - 1]); MIX(p[i + w - 1]); MIX(p[i + 1]); MIX(p[i - w]); MIX(p[i - w + 1]); MIX(p[i + w]); END; }
kernel void row_rgb(ARGS(uchar)) { BEGIN; const int j = i * 3 / 4 * 3; MIX(p[j]); MIX(p[j + 1]); MIX(p[j + 2]); END; }
kernel void row_packed3(ARGS(packed_uchar3)) { BEGIN; const uint3 v = uint3(p[i / 4]); MIX(v.x); MIX(v.y); MIX(v.z); END; }
kernel void row_packed_shorts(ARGS(packed_ushort3)) { BEGIN; const uint3 v = uint3(p[i / 8]); MIX(v.x); MIX(v.y); MIX(v.z); END; }
kernel void one_four_known(ARGS(uchar)) { BEGIN; const int j = (i & 1023) * 4; MIX(p[j]); MIX(p[j + 1]); MIX(p[j + 3]); END; }
kernel void row_loop(ARGS(uchar)) { BEGIN; for (int k = 0; k < w; k++) { MIX(p[i + k]); MIX(p[i + k + 1]); } END; }
kernel void row_after_store(ARGS(uchar)) { BEGIN; own[g] = uchar(g); MIX(p[i]); MIX(p[i + 1]); MIX(p[i + 2]); END; }
kernel void row_branch(ARGS(uchar)) { BEGIN; if ((g & 5) == 0) { MIX(p[i]); MIX(p[i + 1]); MIX(p[i + 2]); } else { MIX(p[i + 7]); } END; }
kernel void one_alone(ARGS(uchar)) { BEGIN; MIX(p[i]); END; }
kernel void one_apart(ARGS(uchar)) { BEGIN; MIX(p[i]); MIX(p[i + 40]); END; }
kernel void one_store_between(device uchar *p [[buffer(0)]], device uint *out [[buffer(1)]], constant int &w [[buffer(2)]], device uchar *own [[buffer(3)]], uint g [[thread_position_in_grid]]) { BEGIN;
	const uint a = own[g * 4]; own[g * 4 + 1] = uchar(a + g); const uint b = own[g * 4 + 1]; MIX(a); MIX(b); MIX(p[i]); END; }
kernel void one_volatile(ARGS(uchar)) { BEGIN; device const volatile uchar *v = p; MIX(v[i]); MIX(v[i + 1]); END; }
// the last numbers of the buffer, and nothing behind them: thread 0 the very last
kernel void row_last_bytes(ARGS(uchar), constant uint &bytes [[buffer(4)]]) { uint s = 1; const uint i = bytes - 3 - g; MIX(p[i]); MIX(p[i + 1]); MIX(p[i + 2]); END; }
kernel void row_last_shorts(ARGS(ushort), constant uint &bytes [[buffer(4)]]) { uint s = 1; const uint i = bytes / 2 - 2 - g; MIX(p[i]); MIX(p[i + 1]); END; }
kernel void row_first(ARGS(uchar)) { uint s = 1; MIX(p[g]); MIX(p[g + 1]); MIX(p[g + 2]); END; }
