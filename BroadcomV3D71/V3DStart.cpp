// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DStart.cpp
//  BroadcomV3D71
//

#include "V3DStart.h"

IOReturn
V3DBusyFirmware::ask(void *busyFirmware, uint32_t tag, uint32_t *words, uint32_t count)
{
    V3DBusyFirmware &b = *static_cast<V3DBusyFirmware *>(busyFirmware);
    if (b.busy > 0) {
        b.busy--;
        return kIOReturnBusy;
    }
    if (b.firmware != nullptr) {
        return b.firmware(b.context, tag, words, count);
    }
    if (tag == 0x00030004 /* what the clock's highest rate is */) {
        words[1] = 1;
    }
    return kIOReturnSuccess;
}

#pragma mark - The whole start

IOReturn
V3DStart::tryOnce(uint32_t *hertz, V3DIdentity *identity, Step *step) const
{
    bool clockFailed;
    *step = kClock;
    IOReturn result = v3dBringUp(firmware, context, pm, sms, hertz, &clockFailed);
    if (result != kIOReturnSuccess) {
        *step = clockFailed ? kClock : kPower;
        return result;
    }
    *step = kIdentity;
    result = identity->read(hub, core);
    if (result == kIOReturnSuccess) {
        *step = kDone;
    }
    return result;
}

IOReturn
V3DStart::run(uint32_t *hertz, V3DIdentity *identity, Report *report) const
{
    *identity = {};
    *report = { .firstFailure = kDone, .first = kIOReturnSuccess };
    for (;;) {
        const IOReturn result = tryOnce(hertz, identity, &report->failedAt);
        report->tries++;
        if (report->tries == 1) {
            report->firstFailure = report->failedAt;
            report->first = result;
        }
        if (result == kIOReturnSuccess || report->tries == kTries) {
            return result;
        }
        v3dDelayMicroseconds(kPause);
    }
}

const char *
V3DStart::describe(Step step)
{
    return step == kClock ? "the clock" : step == kPower ? "power and reset" : step == kIdentity ? "its identity" : "nothing";
}
