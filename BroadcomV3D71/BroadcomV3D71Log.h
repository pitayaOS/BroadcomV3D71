// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Log.h: what the kext prints. What a program or a script has to know is in the registry, not here.
//
//  PiError: whatever failed. PiBasic: one or two lines per start. PiDetail: the rest. With PiLog.h, of a folder of tools that is not in this repository, PiDetail
//  is left out of a release build (-DPI_LOG_MAX=1, tools/build-kext.sh release) and by the boot arguments pilog=1 or log-v3d=1; without it all is printed.
//
#pragma once

#define PI_LOG_NAME "BroadcomV3D71"
#define PI_LOG_SHORT "v3d"
#if __has_include("../../Shared/log/PiLog.h")
#include "../../Shared/log/PiLog.h"
#else // without that folder: all of it, without levels
#include <IOKit/IOLib.h>
#ifndef PI_LOG_MAX
#define PI_LOG_MAX 3
#endif
#define PI_LOG_LEVEL static_assert(true, "")
#define PiLogStart() ((void)0)
#define PiError(format, ...) ((void)printf(PI_LOG_NAME ": " format "\n", ##__VA_ARGS__))
#define PiBasic PiError
#define PiDetail(format, ...) ((void)(PI_LOG_MAX > 1 && (IOLog(PI_LOG_NAME ": " format "\n", ##__VA_ARGS__), true)))
#endif
