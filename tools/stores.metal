// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// stores.metal: for tools/stores.m. Each round has eight accesses to a threadgroup's memory that do not wait for each other. `step` words lie between one thread's and the next one's,
// so that the 16 lanes of a SIMD group touch 1 to 16 lines of 64 bytes. Every word holds its own number, whoever writes it, so the threads may meet.
#include <metal_stdlib>
using namespace metal;
struct Setup { uint rounds, step, shift; };
enum { kWords = 4096 };

// 0: sums alone, 1: reads, 2: writes, 3: writes of four words
template <int WAY> static void
work(device uint *out, constant Setup &s, threadgroup uint *words, uint at, uint lane)
{
    for (uint i = lane; i < kWords; i += 128) words[i] = i;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint sum = 0, place = lane * s.step;
    for (uint r = 0; r < s.rounds; r++) {
#define EACH(J) { \
        const uint p = (place + (J) * s.shift) & (WAY == 3 ? kWords - 4 : kWords - 1); \
        if (WAY == 1) sum += words[p]; else sum += p; \
        if (WAY == 2) words[p] = p; \
        if (WAY == 3) *(threadgroup uint4 *)(words + p) = uint4(p, p + 1, p + 2, p + 3); }
        EACH(0) EACH(1) EACH(2) EACH(3) EACH(4) EACH(5) EACH(6) EACH(7)
        place += 8 * s.shift;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    bool right = true;
    for (uint i = lane; i < kWords; i += 128) right = right && words[i] == i;
    out[at] = right ? sum : ~0u;
}
#define WORK(NAME, WAY) \
kernel void NAME(device uint *out [[buffer(0)]], constant Setup &s [[buffer(1)]], threadgroup uint *words [[threadgroup(0)]], \
                 uint at [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]]) { work<WAY>(out, s, words, at, lane); }
WORK(sums, 0)
WORK(reads, 1)
WORK(writes, 2)
WORK(fours, 3)
