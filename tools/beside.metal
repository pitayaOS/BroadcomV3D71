// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// beside.metal: for tools/beside.m. Kernels in which several threads of a SIMD group read the same place of threadgroup memory or of a buffer in each round of a loop, as those that
// multiply matrices do (compiler/sharing.c), and such that read a buffer behind a bounds check (compiler/ahead.c). Whole numbers only: each result is right or wrong.
#include <metal_stdlib>
using namespace metal;

struct Place { uint l; uint2 p; uint2 size; };
static uint of(uint v) { return v; }
static uint of(uint2 v) { return v.x ^ rotate(v.y, 7u); }
static uint of(uint3 v) { return v.x ^ rotate(v.y, 7u) ^ rotate(v.z, 13u); }
static uint of(uint4 v) { return of(v.xy) ^ rotate(of(v.zw), 17u); }

// which of the values a thread wants in round k; each stays below 400
struct Row8 { static uint at(Place t, uint k) { return (t.l >> 3) + k * 36; } };             // 8 threads side by side have the same
struct Low8 { static uint at(Place t, uint k) { return (t.l & 7) + k * 8; } };               // and every 8th
struct Row4 { static uint at(Place t, uint k) { return t.l / 4 + k * 40 + 1; } };
struct Low4 { static uint at(Place t, uint k) { return t.l % 4 * 3 + k * 5; } };
struct Low2 { static uint at(Place t, uint k) { return 390 - (t.l & 1) - k * 17; } };        // steps back
struct Same { static uint at(Place t, uint k) { return t.l / 16 * 9 + k * 2; } };            // all 16 have the same
struct None { static uint at(Place t, uint k) { return t.l + k * 3; } };                     // none has
struct PosX { static uint at(Place t, uint k) { return t.p.x + k * t.size.x % 200; } };
struct PosY { static uint at(Place t, uint k) { return t.p.y * 8 + k; } };
struct Both { static uint at(Place t, uint k) { return (t.p.y >> 1) * 16 + (t.p.x & 3) + k * 4; } };
struct Uneven { static uint at(Place t, uint k) { return (t.l >> 2) + k * k * 5; } };        // steps of 5, 15, 25 ...

template <typename T, typename A, typename B, uint ROUNDS>
kernel void product(device const T *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], threadgroup T *t [[threadgroup(0)]],
                    uint2 at [[thread_position_in_grid]], uint2 p [[thread_position_in_threadgroup]], uint2 size [[threads_per_threadgroup]], uint l [[thread_index_in_threadgroup]],
                    uint2 group [[threadgroup_position_in_grid]])
{
    const Place place = {l, p, size};
    for (uint k = l; k < 400; k += size.x * size.y) t[k] = from[(k + group.x * 7 + group.y * 3) & 1023];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint s = 0, r = 1;
    for (uint k = 0; k < ROUNDS; k++) {
        s += of(t[A::at(place, k)]) * of(t[B::at(place, k)]);
        r = rotate(r, 3u) ^ of(from[A::at(place, k)]) ^ of(from[512 + B::at(place, k)]);
    }
    out[at.y * width + at.x] = s ^ rotate(r, 11u);
}
#define PRODUCT(name, T, A, B, N) template [[host_name(name)]] kernel void product<T, A, B, N>(device const T *, device uint *, constant uint &, threadgroup T *, uint2, uint2, uint2, uint, uint2);
PRODUCT("row8_low8_uint", uint, Row8, Low8, 8)
PRODUCT("row8_low8_uint4", uint4, Row8, Low8, 8)
PRODUCT("low8_row8_uint2", uint2, Low8, Row8, 9)
PRODUCT("row4_low4_uint", uint, Row4, Low4, 7)
PRODUCT("row4_low4_uint3", uint3, Row4, Low4, 8)
PRODUCT("low2_same_uint", uint, Low2, Same, 16)
PRODUCT("none_row8_uint4", uint4, None, Row8, 5)
PRODUCT("x_y_uint", uint, PosX, PosY, 8)
PRODUCT("x_y_uint4", uint4, PosX, PosY, 8)
PRODUCT("both_uneven_uint2", uint2, Both, Uneven, 6)
PRODUCT("same_uneven_uint", uint, Same, Uneven, 8)

// Between the reads a thread writes one of the places, once in memory that others read then, once behind a barrier; the rounds are not the same for all; and some have left
kernel void changing(device const uint *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], threadgroup uint *t [[threadgroup(0)]],
                     uint2 at [[thread_position_in_grid]], uint2 size [[threads_per_threadgroup]], uint l [[thread_index_in_threadgroup]])
{
    const uint n = size.x * size.y;
    for (uint k = l; k < 400; k += n) t[k] = from[k];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint s = 0;
    for (uint k = 0; k < 6; k++) {
        const uint a = t[(l >> 3) + 32 * k], b = t[(l >> 3) + 32 * k + 32];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if ((l & 7) == 3) t[(l >> 3) + 32 * k + 32] = a + 5;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        s = rotate(s, 5u) + a * b + t[(l >> 3) + 32 * k] + t[(l >> 3) + 32 * k + 32] * 3;
    }
    out[at.y * width + at.x] = s;
}
kernel void leaving(device const uint *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], uint2 at [[thread_position_in_grid]],
                    uint l [[thread_index_in_threadgroup]])
{
    uint s = 0;
    for (uint k = 0; k < (from[at.x & 255] & 15); k++) s = rotate(s, 5u) + from[(l >> 3) + k * 4] * from[(l & 7) + k * 8] + from[(l >> 3) + k * 4 + 2];
    if ((from[at.y + 3] & 3) == 1) { out[at.y * width + at.x] = s; return; }
    if (l % 5 != 2) for (uint k = 0; k < 4; k++) s ^= from[(l & 3) + k * 4] * from[(l & 3) + k * 4 + 100];
    for (uint k = 0; k < 4; k++) s += from[(l & 7) + k * 8] * from[(l >> 3) + k * 5];
    out[at.y * width + at.x] = s;
}

// A window over a row of `count` values, and zeros where it goes over the edge
template <typename T>
kernel void window(device const T *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], constant int &count [[buffer(3)]], device const T *other [[buffer(4)]],
                   constant int &last [[buffer(5)]], uint2 at [[thread_position_in_grid]])
{
    uint s = 0;
    for (int k = -3; k <= last; k++) { // (3, which the compiler does not know: the loop stays one)
        const int x = int(at.x) + k * 2 - 3;
        T v = T(0), w = T(9);
        if (x >= 0 && x < count) v = from[x];
        if (x >= 1 && x <= count) w = other[x - 1];
        s = rotate(s, 5u) + of(v) * 3 + of(w);
    }
    out[at.y * width + at.x] = s;
}
#define WINDOW(name, T) template [[host_name(name)]] kernel void window<T>(device const T *, device uint *, constant uint &, constant int &, device const T *, constant int &, uint2);
WINDOW("window_uint", uint)
WINDOW("window_uint2", uint2)
WINDOW("window_uint4", uint4)

// Loops that take the number of their round apart, as a convolution does (count_rounds_ahead() in compiler/sharing.c). `width` is 256, which no compiler knows
#define ROUNDS_ARGS device const uint *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], uint2 at [[thread_position_in_grid]], \
                    uint2 size [[threads_per_threadgroup]], uint l [[thread_index_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]]

// n rounds from START on, STEP further each time: quotients and remainders by two numbers, one within the other
template <int START, int STEP, uint MOST>
kernel void rounds(ROUNDS_ARGS)
{
    const uint a = (width >> 6) + 1, b = (width >> 7) + group.x * 3 + 1, n = 1 + (size.x * size.y / 8 * 5 + group.y * 7) % MOST;
    uint sum = l, i = uint(START);
    for (uint k = 0; k < n; k++, i += uint(STEP)) {
        const uint q = i / a, r = i % a, s = r / b, t = i % b;
        sum = rotate(sum, 5u) ^ from[(q % 512 * 8 + s * 3 + l + k) & 4095];
        sum += t * (l + 1) + mulhi(i, 0x9e3779b9u + width) + (q & 1 ? l : r);
    }
    out[at.y * width + at.x] = sum;
}
template [[host_name("rounds_up")]] kernel void rounds<0, 1, 40>(ROUNDS_ARGS);
template [[host_name("rounds_from7")]] kernel void rounds<7, 1, 18>(ROUNDS_ARGS);
template [[host_name("rounds_by13")]] kernel void rounds<1000, 13, 37>(ROUNDS_ARGS);
template [[host_name("rounds_down")]] kernel void rounds<77, -2, 38>(ROUNDS_ARGS);
template [[host_name("rounds_over")]] kernel void rounds<-9, 1, 33>(ROUNDS_ARGS);

// signed numbers, a yes or no, a round that ends the loop for all threads, and one that only some leave out
kernel void rounds_ends(ROUNDS_ARGS)
{
    const int a = int(width >> 5) - 3, b = -int(width >> 7) - 1;
    const uint n = 20 + size.x % 17, last = (width >> 4) + size.y + group.x;
    int sum = int(l);
    for (uint k = 0; k < n; k++) {
        const int i = int(k) - 11, q = i / a, r = i % b;
        const bool odd = ((i * i / a) & 1) != 0 && q != 2;
        if (k == last) break;
        if (odd) sum = sum * 31 + r * int(l & 3); else sum ^= q * 17 + int(from[(k * 5 + l) & 4095] >> 9);
        if (((l + k) & 7) < 3) sum += max(q * r, i) * 7;
    }
    out[at.y * width + at.x] = uint(sum);
}

// a loop in a loop, each with divisions of its own, and one that threads leave one by one
kernel void rounds_within(ROUNDS_ARGS)
{
    const uint a = (width >> 6) + 3, b = (width >> 5) + 1, n = 3 + group.y * 16;
    uint sum = l + 1;
    for (uint y = 0; y < n; y++) {
        const uint q = y * 37 / a, r = y * 11 % b;
        for (uint x = 0; x < 5 + r; x++) {
            const uint p = (x * 7 + q) / b, m = (x + r * 3) % a;
            sum = rotate(sum, 3u) + (p ^ (m * l)) + from[(p * 64 + m * 16 + (l & 15)) & 4095];
        }
        sum ^= q * r;
    }
    for (uint k = 0; k < 64; k++) {
        const uint q = k / a, r = k % b;
        if (((sum >> (k & 15)) & 7) == q) break;
        sum = rotate(sum, 9u) + r * q + k;
    }
    out[at.y * width + at.x] = sum;
}

// and with threadgroup memory and barriers between
kernel void rounds_waiting(ROUNDS_ARGS, threadgroup uint *t [[threadgroup(0)]])
{
    const uint a = (width >> 6) + 1, b = (width >> 7) + 1, all = size.x * size.y, n = 9 + all % 29;
    uint sum = 0;
    for (uint k = 0; k < n; k++) {
        const uint q = k / a, r = k - q * a, s = r / b;
        t[l] = from[(q * 96 + r * 32 + l + s) & 4095];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        sum = rotate(sum, 3u) ^ t[(l * 5 + q + r) % all];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    out[at.y * width + at.x] = sum;
}

// Tables in threadgroup memory, whose rows and columns the compiler may exchange (turn_tables() in compiler/sharing.c): threads side by side use words that lie a row apart.
// Several rounds, so that a row and a place in it come from loops too, and the reads are not those of the thread that wrote
template <uint ROWS, uint COLUMNS, uint FROM>
kernel void table(ROUNDS_ARGS)
{
    threadgroup uint t[ROWS][COLUMNS + FROM];
    threadgroup uint guard[8];
    const uint all = size.x * size.y, row = l & (ROWS - 1), column = (l / ROWS) % COLUMNS;
    const bool first = l < ROWS * COLUMNS;
    uint sum = l;
    guard[l & 7] = (l & 7) * 77 + group.x;
    for (uint k = 0; k < 6; k++) {
        if (first) t[row][column + FROM] = from[(l * 3 + k * 129) & 4095] + k;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint r = 0; r < ROWS; r++) {
            const uint c = column + (r & (FROM != 0 ? 1 : 0));
            if (r + c * ROWS < all && c < COLUMNS) sum = rotate(sum, 5u) ^ t[r][c + FROM];
        }
        const uint o = (row + k) & (ROWS - 1);
        if (o + column * ROWS < all) sum += t[o][column + FROM] * (k + 1);
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    out[at.y * width + at.x] = sum ^ guard[l & 1];
}
template [[host_name("table_8x32")]] kernel void table<8, 32, 0>(ROUNDS_ARGS);
template [[host_name("table_8x36")]] kernel void table<8, 32, 4>(ROUNDS_ARGS);
template [[host_name("table_4x9")]] kernel void table<4, 8, 1>(ROUNDS_ARGS);
template [[host_name("table_16x16")]] kernel void table<16, 16, 0>(ROUNDS_ARGS);
template [[host_name("table_2x64")]] kernel void table<2, 64, 3>(ROUNDS_ARGS);

// the same kind of table, but also used where the row and the place are not known apart, by other words, or by atomic changes; and a place that leaves its row on purpose
template <uint KIND>
kernel void table_whole(ROUNDS_ARGS)
{
    threadgroup uint t[8 * 36];
    threadgroup atomic_uint *a = reinterpret_cast<threadgroup atomic_uint *>(t);
    const uint all = size.x * size.y, row = l & 7, column = (l >> 3) & 31;
    if (KIND != 0) { for (uint k = l; k < 288; k += all) t[k] = k * 5; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (l < 256) t[row * 36 + column] = from[(l * 7) & 4095];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint sum = l;
    for (uint r = 0; r < 8; r++) if (KIND != 0 || r + column * 8 < all) sum = rotate(sum, 3u) + t[r * 36 + column];
    if (KIND == 1) sum += t[(sum ^ l) % 288];
    if (KIND == 2) { threadgroup_barrier(mem_flags::mem_threadgroup); atomic_fetch_add_explicit(&a[column * 36 % 288 + row], 3, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup); sum += t[row * 36 + column]; }
    if (KIND == 3) sum += of(*reinterpret_cast<threadgroup uint4 *>(t + row * 36 + (column & 28)));
    if (KIND == 4) sum += t[row * 36 + column + (width >> 6)];       // four further on: into the row's last places
    if (KIND == 5 && row < 7) sum += t[row * 36 + column + 30];      // often the next row
    if (KIND == 6) sum += reinterpret_cast<threadgroup ushort *>(t)[row * 72 + column * 2 + 1];
    out[at.y * width + at.x] = sum;
}
template [[host_name("table_plain")]] kernel void table_whole<0>(ROUNDS_ARGS);
template [[host_name("table_any")]] kernel void table_whole<1>(ROUNDS_ARGS);
template [[host_name("table_atomic")]] kernel void table_whole<2>(ROUNDS_ARGS);
template [[host_name("table_vectors")]] kernel void table_whole<3>(ROUNDS_ARGS);
template [[host_name("table_further")]] kernel void table_whole<4>(ROUNDS_ARGS);
template [[host_name("table_next")]] kernel void table_whole<5>(ROUNDS_ARGS);
template [[host_name("table_halves")]] kernel void table_whole<6>(ROUNDS_ARGS);
