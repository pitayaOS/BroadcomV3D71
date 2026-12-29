// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  folds.metal
//
//  Copies that a SIMD group makes together, for tools/folds.m. Metal's own library no longer has them, and its compiler takes no names like theirs: tools/folds.sh gives
//  the four functions here the names that macOS's functions call.
//

#include <metal_stdlib>
using namespace metal;

struct event;
extern "C" {
thread event *copy_in(ulong bytes, ulong multiple, threadgroup void *to, ulong toRow, ulong toStep, ulong2 toSize, const device void *from, ulong fromRow, ulong fromStep, ulong2 fromSize,
                   long2 begin, int clamp);
thread event *copy_out(ulong bytes, ulong multiple, device void *to, ulong toRow, ulong toStep, ulong2 toSize, const threadgroup void *from, ulong fromRow, ulong fromStep, ulong2 fromSize,
                   long2 begin, int clamp);
void wait_for(int count, thread event **events);
void yield_for(ushort turns);
}

struct Copy {
    uint toRow, toStep, columns, rows, fromRow, fromStep, wide, high;
    int column, row;
};

// Each SIMD group copies a part of `in` of its own into the threadgroup's memory, where 77 was, and from there all of it out again
#define COPIES(NAME, TYPE, CLAMP)                                                                                                                              \
    kernel void NAME(device TYPE *out [[buffer(0)]], const device TYPE *in [[buffer(1)]], constant Copy &c [[buffer(2)]], uint lane [[thread_index_in_simdgroup]], \
                     uint group [[simdgroup_index_in_threadgroup]], uint at [[thread_index_in_threadgroup]])                                                   \
    {                                                                                                                                                          \
        threadgroup TYPE own[2][512];                                                                                                                          \
        for (uint k = lane; k < 512; k += 32) {                                                                                                                \
            own[group][k] = TYPE(77);                                                                                                                          \
        }                                                                                                                                                      \
        simdgroup_barrier(mem_flags::mem_threadgroup);                                                                                                         \
        thread event *done = copy_in(sizeof(TYPE), alignof(TYPE), own[group], c.toRow, c.toStep, ulong2(c.columns, c.rows), in + group * 1000, c.fromRow, c.fromStep,      \
                                  ulong2(c.wide, c.high), long2(c.column, c.row), CLAMP);                                                                      \
        wait_for(1, &done);                                                                                                                                    \
        yield_for(3);                                                                                                                                          \
        thread event *back = copy_out(sizeof(TYPE), alignof(TYPE), out + group * 512, 32, 1, ulong2(32, 16), own[group], 32, 1, ulong2(32, 16), long2(0), CLAMP);      \
        wait_for(1, &back);                                                                                                                                    \
    }
COPIES(copies_words, uint, 0)
COPIES(copies_words_near, uint, 1)
COPIES(copies_bytes, uchar, 0)
COPIES(copies_halves, ushort, 1)
COPIES(copies_four, uint4, 0)
