// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pictures.h
//  BroadcomV3D71
//
//  What is used of Apple's IOSurface family (com.apple.iokit.IOSurface), which has no header: finding a surface by its number for a program that has it,
//  handing it to another program as a port, and counting its references. V3DWindows keeps such surfaces without knowing what they are.
//

#pragma once

#include <IOKit/IOService.h>

class IOSurface;
class IOSurfaceRoot;

namespace BroadcomV3D71Pictures {
/// The service, to be released, or nullptr: it is not there (yet).
IOSurfaceRoot *copyRoot();
void releaseRoot(IOSurfaceRoot *root);
/// Held for the kext, also when the program that made it is gone. nullptr: the program has no surface of this number.
void *copy(IOSurfaceRoot *root, uint32_t number, task_t program);
uint32_t width(const void *picture);
uint32_t height(const void *picture);
void hold(void *picture);
void release(void *picture);
/// The name of a new right to the surface in `program`, for IOSurfaceLookupFromMachPort()
IOReturn copyPort(IOSurfaceRoot *root, void *picture, task_t program, uint32_t *name);
}
