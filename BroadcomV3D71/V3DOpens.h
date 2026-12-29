// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DOpens.h
//  BroadcomV3D71
//
//  Who may open the GPU, and with it gets a Metal device: every program, unless the machine starts with an argument that says otherwise. A program
//  that may not has no GPU, and goes on as on a Mac without one; OpenGL then draws with the processor.
//
//   - always: this driver's own tools, whose names begin with "v3d", "mtlprobe" or "caprobe"
//   - v3dclients=WindowServer,Dock: those programs too, by their names (whole, or cut short as the kernel keeps them), and no others whatever v3dmetal says
//   - else v3dmetal=0: no other program
//   - else v3dmetal=1: every program but WindowServer, which then composites as without a GPU
//   - else, also without any argument: every program
//
//  v3dgl=0: OpenGL, OpenGL ES and OpenCL are not told of the GPU, and draw and count with the processor (OpenGL ES not at all). Metal stays as it is.
//

#pragma once

#include "V3DPlatform.h"

struct V3DOpens {
    static constexpr uint32_t kMetal = 2, kOpenGL = 1; // what v3dmetal and v3dgl are where nobody says it
    static constexpr size_t kName = 32;                // the room for a program's name

    /// `name` is of kName bytes, with a 0 in them. `clients` is what v3dclients says, or null where it is not there.
    static bool
    toProgram(const char *name, const char *clients, uint32_t level)
    {
        const size_t length = strnlen(name, kName);
        if (strncmp(name, "v3d", 3) == 0 || strncmp(name, "mtlprobe", 8) == 0 || strncmp(name, "caprobe", 7) == 0) {
            return true;
        }
        if (clients == nullptr) {
            return level >= 2 || (level == 1 && strncmp(name, "WindowServer", kName) != 0);
        }
        for (const char *at = clients; *at != 0;) {
            const char *end = at;
            while (*end != 0 && *end != ',') {
                end++;
            }
            // a program's name as the kernel keeps it may be cut short (at 15 or 16 letters, as ps shows it): a name in the
            // list matches if they are alike as far as the shorter goes, and that is 15 letters or more
            const size_t given = static_cast<size_t>(end - at), shorter = given < length ? given : length;
            if (length != 0 && strncmp(at, name, shorter) == 0 && (given == length || shorter >= 15)) {
                return true;
            }
            at = *end != 0 ? end + 1 : end;
        }
        return false;
    }

    /// The same for the window server
    static bool
    toWindowServer(const char *clients, uint32_t level)
    {
        const char name[kName] = "WindowServer";
        return toProgram(name, clients, level);
    }
};
