// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  IOReturn.h: the names of errors that the kext and its tests use, with macOS's numbers, for a run of the tests where there is no macOS (tools/held.sh)
//

#pragma once

#include <stdint.h>
#include <string.h>

typedef int32_t IOReturn;
enum : int32_t {
    kIOReturnSuccess = 0,
    kIOReturnBadArgument = static_cast<int32_t>(0xe00002c2),
    kIOReturnBusy = static_cast<int32_t>(0xe00002d5),
    kIOReturnDeviceError = static_cast<int32_t>(0xe00002e9),
    kIOReturnError = static_cast<int32_t>(0xe00002bc),
    kIOReturnExclusiveAccess = static_cast<int32_t>(0xe00002c5),
    kIOReturnNoMemory = static_cast<int32_t>(0xe00002bd),
    kIOReturnNoSpace = static_cast<int32_t>(0xe00002db),
    kIOReturnNotAligned = static_cast<int32_t>(0xe00002d0),
    kIOReturnNotReady = static_cast<int32_t>(0xe00002d8),
    kIOReturnNotResponding = static_cast<int32_t>(0xe00002ed),
    kIOReturnOffline = static_cast<int32_t>(0xe00002d7),
    kIOReturnStillOpen = static_cast<int32_t>(0xe00002d2),
    kIOReturnTimeout = static_cast<int32_t>(0xe00002d6),
    kIOReturnUnsupported = static_cast<int32_t>(0xe00002c7),
    kIOReturnVMError = static_cast<int32_t>(0xe00002c8),
};
