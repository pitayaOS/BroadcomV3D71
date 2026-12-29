// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Where the numbers and the order come from: SOURCES.md.

#include "V3DPower.h"

namespace {

// The firmware's mailbox properties
constexpr uint32_t kSetClockState  = 0x00038001;
constexpr uint32_t kGetHighestRate = 0x00030004;
constexpr uint32_t kSetClockRate   = 0x00038002;
constexpr uint32_t kV3DClock       = 5;
constexpr uint32_t kClockOn        = 1u << 0;
constexpr uint32_t kClockMissing   = 1u << 1;

// The power manager
constexpr uint32_t kLines          = 0x304;
constexpr uint32_t kV3DLetGo       = 1u << 6;
constexpr uint32_t kPassword       = 0x5au << 24;
constexpr uint32_t kValueBits      = 0xffffff;

// sms: two registers, each with a command and a state
constexpr uint32_t kReset          = 0x000;
constexpr uint32_t kResetCommand   = 1u << 2;
constexpr uint32_t kPower          = 0x400;
constexpr uint32_t kPowerCommand   = 1u << 29;
constexpr uint32_t kStateBits      = 0xf;
constexpr uint32_t kNotYetReset    = 1u << 9;  // stands while a job hangs and during a reset, and never after one

// Microseconds
constexpr uint32_t kLineSettles    = 10;
constexpr uint32_t kRest           = 10;     // longer than the state on the way stands
constexpr uint32_t kBegunUnseen    = 1000;   // the work has begun by then, also if nobody saw it
constexpr uint32_t kLookClosely    = 20;     // without a pause, at the start and after each sleep
constexpr uint32_t kSleep          = 1000;   // from here up a delay sleeps
constexpr uint32_t kLongestWait    = 400000;

/// Runs the clock at the highest rate that the firmware allows.
IOReturn startClock(V3DFirmwareFunction firmware, void *context, uint32_t *hertz)
{
    uint32_t state[2] = { kV3DClock, kClockOn };
    IOReturn result = firmware(context, kSetClockState, state, 2);
    if (result != kIOReturnSuccess) {
        return result;
    }
    if ((state[1] & (kClockOn | kClockMissing)) != kClockOn) {
        return kIOReturnNotReady;
    }

    uint32_t highest[2] = { kV3DClock, 0 };
    result = firmware(context, kGetHighestRate, highest, 2);
    if (result != kIOReturnSuccess) {
        return result;
    }
    if (highest[1] == 0) {
        return kIOReturnNotReady;
    }

    // The third word, "skip setting turbo": 0, as at every start that worked.
    uint32_t rate[3] = { kV3DClock, highest[1], 0 };
    result = firmware(context, kSetClockRate, rate, 3);
    if (result != kIOReturnSuccess) {
        return result;
    }
    if (rate[1] == 0) {
        return kIOReturnNotReady;
    }
    *hertz = rate[1];
    return kIOReturnSuccess;
}

/// Lets go of the reset line, and never pulls it. The register is shared: only the V3D's bit may change.
IOReturn letGoOfLine(const V3DWords &pm)
{
    const uint32_t lines = pm.read(kLines) & kValueBits;
    if (lines & kV3DLetGo) {
        return kIOReturnSuccess;
    }
    pm.write(kLines, kPassword | lines | kV3DLetGo);
    v3dDelayMicroseconds(kLineSettles);
    return (pm.read(kLines) & kV3DLetGo) ? kIOReturnSuccess : kIOReturnNotResponding;
}

/// Gives a command to sms and waits until it is done, with none of the bits `gone` standing any more.
/// The word goes from the old one through the work and a state on the way to the one at rest, and the old one, the one on the way and the one at rest may look the same.
/// So two looks have to find it: the first when it cannot be the old one any more, as the word has changed or the work must have begun long ago, and the second when
/// the state on the way must be over. What nobody saw between the two does not matter, so a slow machine or a thread that is held up only makes it later.
IOReturn command(const V3DWords &sms, uint32_t offset, uint32_t bit, uint32_t gone)
{
    // The command's bit alone: so it was written at every start that worked.
    uint32_t last = sms.read(offset);
    sms.write(offset, bit);

    const uint64_t begin = v3dUptimeMicroseconds();
    uint64_t first = begin, awake = begin;
    bool begun = false;    // `first` is the time of a first look as above
    bool lastLook = false;
    for (;;) {
        // The time of the first look is taken after it and that of the second before it: a thread that is held up in between must not make the rest longer.
        const uint64_t before = v3dUptimeMicroseconds();
        const uint32_t word = sms.read(offset);
        const uint64_t after = v3dUptimeMicroseconds();
        if (word != last || (!begun && before >= begin + kBegunUnseen)) {
            last = word;
            first = after;
            begun = true;
        } else if (begun && (word & gone) == 0 && before >= first + kRest) {
            return kIOReturnSuccess;
        }
        // At the end of the time a word that may be at rest gets its second look.
        const bool over = before - begin >= kLongestWait;
        if (over && (lastLook || (word & gone) != 0)) {
            return kIOReturnTimeout;
        }
        lastLook = over;
        // The work takes less than a microsecond as a rule. What takes longer is waited for asleep, also if the word never rests.
        if (over || before >= first + kRest || before >= awake + kLookClosely) {
            v3dDelayMicroseconds(kSleep);
            awake = v3dUptimeMicroseconds();
        }
    }
}

} // namespace

IOReturn v3dBringUp(V3DFirmwareFunction firmware, void *context, const V3DWords &pm, const V3DWords &sms, uint32_t *hertz, bool *clockFailed)
{
    *clockFailed = false;
    if (firmware != nullptr) {
        const IOReturn result = startClock(firmware, context, hertz);
        if (result != kIOReturnSuccess) {
            *clockFailed = true;
            return result;
        }
    }

    // sms belongs to the V3D: before it can take a command it needs the clock, and its reset line let go.
    IOReturn result = letGoOfLine(pm);
    if (result == kIOReturnSuccess) {
        // A job of an earlier system may still hang here: only the state counts.
        result = command(sms, kPower, kPowerCommand, kStateBits);
    }
    // Always, as a system before this one may have left a job and its settings.
    return result == kIOReturnSuccess ? v3dReset(sms) : result;
}

IOReturn v3dReset(const V3DWords &sms)
{
    return command(sms, kReset, kResetCommand, kStateBits | kNotYetReset);
}
