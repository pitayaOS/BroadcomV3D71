// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// columns.metal: for tools/columns.sh, by the program of tools/loops.m: numbers that a kernel puts together and takes apart again (compiler/columns.c), at and beyond the limits up to which
// that gives the parts back. fewer_: in fewer instructions than as written. same_: here a part is NOT what comes out for some threads; the results say so if the compiler thinks it is
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], constant int &n [[buffer(3)]]
#define GO(...) uint s = 0; for (int k = 0; k < n; k++) { const uint w = d[(i * 5 + k) & 4095]; __VA_ARGS__; } out[i] = s;
#define ADD(v) s = s * 31 + uint(v)
// x below 32, y below 64: rows and columns. seen_: Metal's own compiler sees the masks and does it itself
kernel void same_seen_unsigned(ARGS) { GO(const uint x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 32); ADD(me % 32)) }
kernel void same_seen_signed(ARGS) { GO(const int x = int(w & 31), y = int((w >> 7) & 63), me = y * 32 + x; ADD(me / 32); ADD(me % 32)) }
kernel void fewer_other_width(ARGS) { GO(const uint x = w % 24, y = (w >> 7) & 63, me = y * 24 + x; ADD(me / 24); ADD(me % 24)) }
kernel void fewer_signed_other_width(ARGS) { GO(const int x = int((w & 0xffff) % 24), y = int((w >> 17) & 63), me = y * 24 + x; ADD(me / 24); ADD(me % 24)) }
kernel void same_seen_three(ARGS) { GO(const uint x = w & 7, y = (w >> 7) & 15, z = (w >> 20) & 31, me = (z * 16 + y) * 8 + x; ADD(me / 128); ADD(me / 8 % 16); ADD(me % 8)) }
kernel void same_seen_long(ARGS) { GO(const ulong x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 32); ADD(me % 32); ADD(me >> 32)) }
kernel void same_seen_signed_long(ARGS) { GO(const long x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 32); ADD(me % 32)) }
kernel void same_seen_half_row(ARGS) { GO(const uint x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 16); ADD(me & 15)) }
kernel void same_seen_mask(ARGS) { GO(const uint x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me & ~31u); ADD(me - (me & ~31u))) }
// one more than fits: x may be 32 and more, or below 0
kernel void same_too_wide(ARGS) { GO(const uint x = w & 63, y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 32); ADD(me % 32)) }
kernel void same_one_more(ARGS) { GO(const uint x = min(w & 63, 32u), y = (w >> 7) & 63, me = y * 32 + x; ADD(me / 32); ADD(me % 32)) }
kernel void same_two_parts(ARGS) { GO(const uint x = w & 31, z = (w >> 13) & 1, y = (w >> 7) & 63, me = y * 32 + x + z; ADD(me / 32); ADD(me % 32)) }
kernel void same_below_nothing(ARGS) { GO(const int x = int(w & 31) - 16, y = int((w >> 7) & 63) - 32, me = y * 32 + x; ADD(me / 32); ADD(me % 32); ADD(me >> 5); ADD(me & 31)) }
kernel void same_other_row(ARGS) { GO(const uint x = w & 31, y = (w >> 7) & 63, me = y * 48 + x; ADD(me / 32); ADD(me % 32)) }
// beyond 2^32 and 2^31: the sum is cut
kernel void same_cut(ARGS) { GO(const uint x = w & 31, y = w >> 4, me = y * 32 + x; ADD(me / 32); ADD(me % 32); ADD(me / 64)) }
kernel void same_cut_shift(ARGS) { GO(const uint x = w & 31, y = w >> 4, me = (y << 5) + x; ADD(me >> 5); ADD(me & 31)) }
kernel void same_carry(ARGS) { GO(const uint a = w | 0xf0000000u, b = w >> 2; const ulong me = ulong(a) + b; ADD(me / 32); ADD(me >> 32); ADD(me % 32)) }
kernel void same_large_product(ARGS) { GO(const ulong me = ulong(w) * (w >> 3); ADD(me >> 32); ADD(me / 32)) }
kernel void same_sign(ARGS) { GO(const int me = int((w >> 5) * 32 + (w & 31)); ADD(me / 32); ADD(me % 32); ADD(abs(me)); ADD(me < 0)) }
kernel void same_edge_of_int(ARGS) { GO(const uint y = 0x03fffffeu + (w & 3), x = (w >> 9) & 31; const int me = int(y * 32 + x); ADD(me / 32); ADD(me % 32); ADD(me < 0 ? 3 : 5)) }
kernel void same_minus(ARGS) { GO(const uint x = w & 31, y = (w >> 7) & 63, me = y * 32 + x; ADD(me - ((me + 1) & ~31u)); ADD(me - y * 16)) }
// where the group's width and a thread's place in it, l below 64, are what the rows are made of: only our compiler knows how large they are
// (without a sign and with a power of two Mesa's last rules come to the same length)
#define PLACE , uint l [[thread_position_in_threadgroup]], uint t [[threads_per_threadgroup]]
kernel void same_place(ARGS PLACE) { GO(const uint me = (w & 63) * t + l; ADD(me / t); ADD(me % t)) }
kernel void same_place_64(ARGS PLACE) { GO(const uint me = (w & 63) * 64 + l; ADD(me / 64); ADD(me % 64); ADD(t)) }
kernel void fewer_place_signed(ARGS PLACE) { GO(const int me = int(w & 63) * int(t) + int(l); ADD(me / int(t)); ADD(me % int(t))) }
kernel void fewer_place_signed_64(ARGS PLACE) { GO(const int me = int(w & 63) * 64 + int(l); ADD(me / 64); ADD(me % 64); ADD(t)) }
kernel void same_place_long(ARGS PLACE) { GO(const ulong me = ulong(w & 63) * t + l; ADD(me / t); ADD(me % t)) }
kernel void same_place_three(ARGS PLACE) { GO(const uint me = ((w & 63) * 128 + ((w >> 9) & 1) * 64) + l; ADD(me / 128); ADD(me / 64 % 2); ADD(me % 64); ADD(t)) }
kernel void same_place_to_the_end(ARGS PLACE) { GO(const uint y = 0x03fffffcu + (w & 3), me = y * 64 + l; ADD(me / 64); ADD(me % 64); ADD(t)) }
kernel void same_place_signed_to_the_end(ARGS PLACE) { GO(const int me = int((0x01fffffcu + (w & 3)) * 64 + l); ADD(me / 64); ADD(me % 64); ADD(me < 0 ? 3 : t)) }
kernel void same_place_beyond(ARGS PLACE) { GO(const uint y = 0x03fffffcu + (w & 7), me = y * 64 + l; ADD(me / 64); ADD(me / 32); ADD(t)) }
kernel void same_place_signed_beyond(ARGS PLACE) { GO(const int me = int((0x01fffffcu + (w & 7)) * 64 + l); ADD(me / 64); ADD(me % 64); ADD(me < 0 ? 3 : t); ADD(abs(me))) }
kernel void same_place_one_more(ARGS PLACE) { GO(const uint me = (w & 63) * 64 + l + 1; ADD(me / 64); ADD(me % 64); ADD(t)) }
kernel void same_place_32(ARGS PLACE) { GO(const uint me = (w & 63) * 32 + l; ADD(me / 32); ADD(me % 32); ADD(t)) }
kernel void same_place_below(ARGS PLACE) { GO(const int me = (int(w & 63) - 32) * 64 + int(l); ADD(me / 64); ADD(me % 64); ADD(me >> 6); ADD(me & 63); ADD(t)) }
kernel void same_place_carry(ARGS PLACE) { GO(const ulong me = ulong(w | 0xffffff00u) + l * 8; ADD(me / 64); ADD(me >> 32); ADD(t)) }
// numbers that change places in a loop: what is below 64 in the first round is not in the second. V: of parts that the compiler sees changing places only as a vector
#define V(x, y) select(uint2(x, y), uint2(0), uint2(n) == 0u)
kernel void same_swap(ARGS) { uint2 v = V(0, 64); GO(ADD(v.x / 64); ADD(w); v = v.yx) }
kernel void same_swap_place(ARGS PLACE) { uint2 v = V(0, 64); GO(const uint me = v.x + l; ADD(me / 64); ADD(me % 64); ADD(w + t); v = v.yx) }
kernel void same_swap_sum(ARGS) { uint2 v = V(0, 1); GO(ADD(v.x & 15); ADD(v.x / 16); ADD(w); v = uint2(v.y, v.x + v.y)) }
kernel void same_swap_three(ARGS) { uint3 v = uint3(V(0, 70), 5000); GO(ADD(v.x / 64); ADD(v.x % 64); ADD(w); v = v.yzx) }
kernel void same_swap_signed(ARGS) { int2 v = int2(V(3, -5)); GO(ADD(abs(v.x)); ADD(max(v.x, 0)); ADD(v.x < 0); ADD(w); v = v.yx) }
kernel void same_swap_larger(ARGS) { uint2 v = V(i & 7, i * 5); GO(ADD(v.x / 8); ADD(w); if (v.x < v.y) v = v.yx) }
kernel void same_swap_low_bits(ARGS) { uint2 v = V(i * 64, i * 5); GO(ADD((v.x | (w & 31)) - v.x); ADD(v.x & 63); v = v.yx) }
// Euclid's; and where nothing is put together: three parts, each made of another, in divisions by small numbers (right_: the results only)
kernel void same_swap_rest(ARGS) { uint2 v = V((i & 7) + 1, i * 5 + 3); GO(ADD(v.x >> 3); ADD(w); if (v.y != 0) v = uint2(v.y, v.x % v.y)) s += v.x; out[i] = s; }
kernel void right_swap_small(ARGS) { uint3 v = uint3(V(64, i % 4), i % 10); GO(ADD(w); v = uint3(v.x * 2, v.x, v.y % 10)) out[i] = s * 31 + v.x + v.y * 7 + v.z * 3; }
// the second part is the first one of the round before, and the division leaves time between the calculation of a part and its place
kernel void right_swap_taken_over(ARGS PLACE)
{
    uint r0 = 1u, r1 = 2u, r3 = t;
    uint3 v = select(uint3(l % 24u, l * 4u, i * 5u), uint3(0), uint3(n) == 0u);
    for (uint k = 0; k < uint(n); k++) {
        const uint me = i * 24u + v.z;
        r1 = r1 * 31u + v.z;
        r3 = r3 * 31u + uint(short(me) / short(-127));
        r0 = r0 * 31u + me;
        v = uint3(v.y / 24u + 3, v.x, v.x * 2u);
    }
    out[i] = r0 + r1 * 5 + r3 * 7 + d[0];
}
// a random generator whose numbers are places: each is asked for by all after it. Without compiler/sharing.c it takes 27 s to compile
kernel void right_generator(ARGS) { uint q = d[i & 4095], s = uint(n); for (uint k = 0; k < 16; k++) { q = q * 1664525u + 1013904223u; s += d[(q >> 16) & 4095]; } out[i] = s; }
// and one whose number is in each sum twice: Mesa's own search for the terms of an address takes twice as long with each step, minutes for these (compiler/mesa.patch, 65)
kernel void right_long_chain(ARGS)
{
    uint r = uint(n); uint2 v = uint2(uint(n) * 77u, uint(n) + 5u);
#define STEP v = v.yx + (v << uint2(3, 5));
    STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP STEP
    if ((v.x & 3u) != 1u) { const uint2 e = ((device const uint2 *)d)[(v.x % 9u) & 2047u]; r = r * 31u + e.x + e.y; }
    out[i] = r + i;
}
