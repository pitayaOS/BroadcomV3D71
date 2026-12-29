// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// What a kernel of knowns.metal makes of its arguments, for the GPU and for the processor beside it: every byte of them counts, and they decide branches and rounds
#ifndef KNOWNS_H
#define KNOWNS_H
struct sizes { uint32_t of[16]; };
enum { kMore = 8, kThreads = 256 };
// (each word by its name, not in a loop: a loop reads them where they are, and a program made for other bytes would still be right)
#define KNOWNS_ONE(a, i) s_ = (s_ ^ (a).of[i]) * 16777619u;
#define KNOWNS_MORE(more, i) s_ = (s_ << 5 | s_ >> 27) + (more)[i];
#define KNOWNS_FOUR(what, a, i) what(a, i) what(a, i + 1) what(a, i + 2) what(a, i + 3)
#define KNOWNS_RESULT(a, more, p, out) do { \
    uint32_t s_ = (p) * 2654435761u; \
    if ((a).of[0] & 1) s_ ^= (a).of[1] * 31u; else s_ += (a).of[1] ^ (a).of[2]; \
    for (uint32_t round_ = 0; round_ < ((a).of[3] & 7u) + 1u; round_++) s_ = s_ * ((a).of[4] | 1u) + (a).of[5] + round_; \
    KNOWNS_FOUR(KNOWNS_ONE, a, 0) KNOWNS_FOUR(KNOWNS_ONE, a, 4) KNOWNS_FOUR(KNOWNS_ONE, a, 8) KNOWNS_FOUR(KNOWNS_ONE, a, 12) \
    KNOWNS_FOUR(KNOWNS_MORE, more, 0) KNOWNS_FOUR(KNOWNS_MORE, more, 4) \
    s_ += (p) / (((a).of[6] & 15u) + 1u); \
    (out) = s_; } while (0)
#endif
