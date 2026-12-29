// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once

#include "V3DPlatform.h"

/// From here on the GPU sees memory only through `table`. The GPU was just reset, and no job runs.
/// `table`: the bus address of 4 MiB in one piece, aligned to 4 KiB. `spare`: that of a page of 4 KiB which nobody reads: where a stopped access may go.
/// kIOReturnNotAligned: an address does not fit, and nothing was written. kIOReturnNotResponding: the unit did not answer within a second; no job may run before the next reset.
IOReturn v3dStartMemoryUnit(const V3DWords &hub, uint64_t table, uint64_t spare);
