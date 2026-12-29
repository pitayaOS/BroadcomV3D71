// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once

#include "V3DPlatform.h"

/// A request to the firmware: `count` words of the tag's value, there and back
typedef IOReturn (*V3DFirmwareFunction)(void *context, uint32_t tag, uint32_t *words, uint32_t count);

/// The GPU gets its highest clock and power and is reset, whatever state it was in. Neither the hub nor the core is touched.
/// `clockFailed` says on an error whether it was the clock (true) or the power (false). `firmware` may be null: the clock is taken to run, and `hertz` stays as it is.
IOReturn v3dBringUp(V3DFirmwareFunction firmware, void *context, const V3DWords &pm, const V3DWords &sms, uint32_t *hertz, bool *clockFailed);

/// Resets a GPU that has clock and power. Its registers are then as after v3dBringUp.
IOReturn v3dReset(const V3DWords &sms);
