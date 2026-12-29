// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// turns.metal: for tools/turns.sh, by the program of tools/beside.m. Loops in which the threads of a threadgroup fill a table together, wait, read it, and wait again. turn_: the compiler
// makes two tables of it that take turns, and one wait less (compiler/turns.c). stay_: it must not, for the result would be another one, or nobody could know. Whole numbers only.
#include <metal_stdlib>
using namespace metal;
#define ARGS device const uint4 *from [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &width [[buffer(2)]], threadgroup uint *table [[threadgroup(0)]], \
    uint2 at [[thread_position_in_grid]], uint2 p [[thread_position_in_threadgroup]], uint2 size [[threads_per_threadgroup]], uint l [[thread_index_in_threadgroup]], \
    uint2 group [[threadgroup_position_in_grid]]
#define START const uint count = size.x * size.y, rounds = width / 32 - 1, g = group.x + group.y * 2; uint sum = l; (void)count; (void)p; (void)g;
#define END out[at.y * width + at.x] = sum;
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup);
#define NEW(k) from[((k) * 97 + l * 5 + g * 11) & 4095].x
#define READ sum = sum * 31 + table[(l + 1) % count] + table[count - 1 - l] * 3;
#define EACH for (uint k = 0; k < rounds; k++)

kernel void turn_plain(ARGS) { START EACH { table[l] = NEW(k); WAIT READ WAIT } END }
kernel void turn_mirrored(ARGS) { START EACH { WAIT table[l] = NEW(k); WAIT READ } END }
kernel void turn_steps(ARGS) { START uint k = 0; if (rounds != 0) { do { table[l] = NEW(k); WAIT READ WAIT } while (++k < rounds); } END }
kernel void turn_none(ARGS) { START const uint n = width - 256; for (uint k = 0; k < n; k++) { table[l] = NEW(k); WAIT READ WAIT } END } // no round at all
kernel void turn_vectors(ARGS) { START threadgroup uint4 *wide = (threadgroup uint4 *)table; EACH { wide[l] = from[(k * 97 + l * 5) & 4095]; WAIT const uint4 a = wide[(l + 3) % count]; sum += a.x ^ a.y * 3 ^ a.z * 5 ^ a.w; WAIT } END }
kernel void turn_halves(ARGS) { START threadgroup ushort *small = (threadgroup ushort *)table + 6; EACH { small[l] = ushort(NEW(k)); WAIT sum = sum * 31 + small[(l + 5) % count]; WAIT } END }
kernel void turn_sometimes(ARGS) { START EACH { table[l] = k; if ((NEW(k) & 3) == 0) table[l] = NEW(k + 1); WAIT if ((sum & 1) != 0) { READ } else sum += k + 1; WAIT } END }
kernel void turn_nested(ARGS) { START for (uint j = 0; j < rounds / 2; j++) { EACH { table[l] = NEW(k + j * 9); WAIT READ WAIT } sum ^= j; } END }
kernel void turn_two(ARGS) { START threadgroup uint *more = table + 512; EACH { table[l] = NEW(k); more[(l + 7) % count] = NEW(k + 3); WAIT READ sum ^= more[l]; WAIT } END }
kernel void turn_beside(ARGS) { START threadgroup uint *mine = table + 512; mine[l] = l * 3; WAIT EACH { table[l] = NEW(k); WAIT READ WAIT } sum += mine[(l + 1) % count]; END }
// behind the loop each thread writes over what the others read in its last round: the wait that went from the loop has to come there
kernel void turn_behind(ARGS) { START out[at.y * width + at.x] = l * 7; threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); const uint2 first = at - p;
    EACH { table[l] = NEW(k); threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); READ const uint n = (l + k + 1) % count; sum += out[(first.y + n / size.x) * width + first.x + n % size.x];
        threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); } END }

// some threads write only now and then: what they wrote a round ago is still read
kernel void stay_part(ARGS) { START table[l] = l; WAIT EACH { if ((k + l) % 3 != 0) table[l] = NEW(k); WAIT READ WAIT } END }
kernel void stay_half(ARGS) { START table[l] = l; WAIT EACH { if ((l & 1) == 0) table[l] = NEW(k); WAIT READ WAIT } END }
kernel void stay_more(ARGS) { START table[count + l] = l * 9; WAIT EACH { table[l] = NEW(k); WAIT READ sum += table[count + (l + 1) % count]; WAIT } END }
kernel void stay_after(ARGS) { START table[l] = 5; WAIT EACH { table[l] = NEW(k); WAIT READ WAIT } sum += table[(l + 2) % count]; END }
kernel void stay_before(ARGS) { START table[l] = l * 5; WAIT sum += table[(l + 2) % count]; EACH { WAIT table[l] = NEW(k); WAIT READ } END }
kernel void stay_adds(ARGS) { START table[l] = l; WAIT EACH { table[l] += NEW(k); WAIT READ WAIT } END }
kernel void stay_rounds(ARGS) { START EACH { table[(l + k) % count] = NEW(k); WAIT READ WAIT } END }
kernel void stay_known(ARGS) { START EACH { table[l] = NEW(k); WAIT sum = sum * 31 + table[(from[k].y + l) % count]; WAIT } END }
kernel void stay_writes(ARGS) { START const uint2 first = at - p; EACH { table[l] = NEW(k); out[at.y * width + at.x] = sum; threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); READ
        const uint n = (l + 1) % count; sum += out[(first.y + n / size.x) * width + first.x + n % size.x]; threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); } END }
kernel void stay_counts(ARGS) { START threadgroup atomic_uint *n = (threadgroup atomic_uint *)(table + 600); if (l == 0) atomic_store_explicit(n, 0, memory_order_relaxed); WAIT
    EACH { table[l] = NEW(k); WAIT READ atomic_fetch_add_explicit(n, l, memory_order_relaxed); WAIT } sum += atomic_load_explicit(n, memory_order_relaxed); END }
kernel void stay_three(ARGS) { START EACH { table[l] = NEW(k); WAIT READ WAIT table[l] = sum; WAIT READ WAIT } END }
