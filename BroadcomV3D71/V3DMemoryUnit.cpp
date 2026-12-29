// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Where the numbers and the order come from: SOURCES.md.

#include "V3DMemoryUnit.h"
#include "V3DFlush.h"

namespace {

constexpr uint32_t kWordCache   = 0x1000;
constexpr uint32_t kWordCacheOn = 1u << 0;
constexpr uint32_t kUnit        = 0x1200;
constexpr uint32_t kUnitOn      = 1u << 0;
/// What happens at bad accesses. Measured with all seven together: it is told, and goes to the spare page.
constexpr uint32_t kStopAndTell = 1u << 10 | 1u << 11 | 1u << 16 | 1u << 18 | 1u << 19 | 1u << 25 | 1u << 26;
constexpr uint32_t kTablePlace  = 0x1204;
constexpr uint32_t kSpare       = 0x1230;
constexpr uint32_t kSpareInUse  = 1u << 31;

constexpr uint32_t kPageShift   = 12;
constexpr uint64_t kPageBytes   = 1ull << kPageShift;
constexpr uint64_t kTableBytes  = 4ull << 20;
/// An entry of the table has 28 bits for a page's number.
constexpr uint64_t kReach       = 1ull << (28 + kPageShift);

/// The request's second, less what the few accesses to registers may take.
constexpr uint32_t kForgetLimit = 900000;

bool fits(uint64_t address, uint64_t bytes)
{
    return (address & (kPageBytes - 1)) == 0 && address <= kReach - bytes;
}

} // namespace

IOReturn v3dStartMemoryUnit(const V3DWords &hub, uint64_t table, uint64_t spare)
{
    if (!fits(table, kTableBytes) || !fits(spare, kPageBytes)) {
        return kIOReturnNotAligned;
    }

    // The unit may read the table as soon as it is on.
    v3dMemoryBarrier();

    // All that it needs is in place before it is on.
    hub.write(kTablePlace, uint32_t(table >> kPageShift));
    hub.write(kSpare, uint32_t(spare >> kPageShift) | kSpareInUse);
    hub.write(kWordCache, hub.read(kWordCache) | kWordCacheOn);

    // One write, so that the unit is never on without them.
    hub.write(kUnit, hub.read(kUnit) | kStopAndTell | kUnitOn);
    if ((hub.read(kUnit) & kUnitOn) == 0) {
        return kIOReturnNotResponding;
    }

    // Last, since the unit must be on for it. No job runs, so nothing used an old translation in between.
    return v3dForgetTranslations(hub, kForgetLimit) ? kIOReturnSuccess : kIOReturnNotResponding;
}
