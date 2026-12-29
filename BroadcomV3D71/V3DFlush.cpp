// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Where the numbers and the order come from: SOURCES.md.

#include "V3DFlush.h"

namespace {

/// One of the unit's two memories of the table: the register that holds its command, and the sign that it is at work.
struct TableMemory {
    uint32_t offset;
    uint32_t forget;
    uint32_t atWork;
};

constexpr TableMemory kWords        = { 0x1000, 1u << 1, 1u << 2 };  // a cache of the table's words, filled from RAM
constexpr TableMemory kTranslations = { 0x1200, 1u << 2, 1u << 7 };  // filled from those words

/// One limit for several waits.
class Deadline {
public:
    explicit Deadline(uint32_t limit) : begin(v3dUptimeMicroseconds()), limit(limit) {}

    /// 0 when the time is over; a wait then still looks once.
    uint32_t left() const
    {
        const uint64_t gone = v3dUptimeMicroseconds() - begin;
        return gone < limit ? uint32_t(limit - gone) : 0;
    }

private:
    uint64_t begin;
    uint32_t limit;
};

/// `value`: the register as it was at the last look.
bool waitForRest(const V3DWords &hub, const TableMemory &memory, const Deadline &deadline, uint32_t &value)
{
    return v3dPoll(deadline.left(), [&] {
        value = hub.read(memory.offset);
        return (value & memory.atWork) == 0;
    });
}

bool forget(const V3DWords &hub, const TableMemory &memory, const Deadline &deadline)
{
    // A command to a unit that is still at work might be lost.
    uint32_t value = 0;
    if (!waitForRest(hub, memory, deadline, value)) {
        return false;
    }

    // The settings share the register with the command: they go back as they were read.
    hub.write(memory.offset, value | memory.forget);

    // The sign may come up a moment after the command. This read's answer is not used; it only puts a way to the GPU and back between the two.
    (void)hub.read(memory.offset);

    return waitForRest(hub, memory, deadline, value);
}

} // namespace

bool v3dForgetTranslations(const V3DWords &hub, uint32_t limit)
{
    const Deadline deadline(limit);

    // In the direction in which the words travel: from RAM into the cache, from there into the translations. The other way round, a translation could be made anew from an old word.
    return forget(hub, kWords, deadline) && forget(hub, kTranslations, deadline);
}
