// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DStart.h
//  BroadcomV3D71
//
//  The start of the GPU as a whole: clock, power and reset (V3DPower), then its identity, a few times if need be. Reading the hub or the core before all of it is
//  done is a bus error, which is a panic here.
//
//  Nothing here or in V3DPower ever pulls the reset line of a GPU that is powered: a V3D 7.1.10 whose line was pulled so, as a deeper reset, never
//  came back: its power controller was not idle again, and no reset helped any more until the machine was started anew.
//

#pragma once

#include "V3DIdentity.h"
#include "V3DPower.h"

/// What a start needs
struct V3DStart {
    V3DFirmwareFunction firmware; // null: there is none to ask, and the clock is taken to run
    void *context;
    V3DWords pm, sms, hub, core;

    static constexpr unsigned kTries = 5;
    static constexpr uint32_t kPause = 200000; // microseconds between two tries: the firmware may be busy, and power may need a while
    enum Step : unsigned { kClock, kPower, kIdentity, kDone };
    struct Report {
        Step failedAt;     // of the last try; kDone if that went well
        unsigned tries;
        Step firstFailure; // of the first try; kDone if there was none
        IOReturn first;
    };

    /// Clock, power, reset and identity, in this order, up to kTries times: nobody asks again later, and without a GPU there is no desktop.
    /// The hub and the core are read only if all before that went well.
    /// `hertz` stays as it is without a firmware. On failure `identity` has the words that were read last, if any were.
    IOReturn run(uint32_t *hertz, V3DIdentity *identity, Report *report) const;
    static const char *describe(Step step);

private:
    IOReturn tryOnce(uint32_t *hertz, V3DIdentity *identity, Step *step) const;
};

/// To see what a start does whose firmware does not answer, also where there is none: V3DStart's firmware, with this as the context.
struct V3DBusyFirmware {
    V3DFirmwareFunction firmware; // the one that there is, or null: then a clock of 1 Hz is told
    void *context;
    uint32_t busy; // the first so many questions, one for each try, are not answered

    static IOReturn ask(void *busyFirmware, uint32_t tag, uint32_t *words, uint32_t count);
};
