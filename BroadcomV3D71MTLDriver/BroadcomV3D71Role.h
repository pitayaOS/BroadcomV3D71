// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Role.h
//  BroadcomV3D71MTLDriver
//
//  Whether this program works in the background: nobody sees what it draws, so other programs' jobs go before its own.
//

#import <Foundation/Foundation.h>

/// For the jobs that start now: the queue's background priority counts then. Any thread.
/// True for a program that macOS holds back in the background, a browser's helper whose window is hidden for one, and for an app none of whose windows can be seen.
/// Never for WindowServer, and not for services without windows: some of those draw for a window that is seen.
BOOL BroadcomV3D71InBackground(void);

/// For WindowServer: when a program that has this GPU and may have windows ended last (CLOCK_UPTIME_RAW in ns), or 0. The first call begins to watch them. `registryID`: the device's
uint64_t BroadcomV3D71ProgramEnded(uint64_t registryID);
/// And how many others that have it ended until now: helpers without windows, of which that does not tell
uint32_t BroadcomV3D71HelpersEnded(void);
