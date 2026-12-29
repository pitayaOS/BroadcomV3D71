// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* commands.h: how a list of commands (MTLIndirectCommandBuffer) lies in the GPU's memory, for the functions that write into it (commands.c) and for
 * the plug-in, which makes jobs of what is there: BroadcomV3D71CommandList.h has the same as a structure, and checks that it is the same. What stands
 * for a list in an argument buffer is the address of its header. */
#pragma once

/* The header, in bytes; the commands follow it, each `stride` bytes, a multiple of 16, and one more, for what is written where there is nothing */
enum { LIST_COUNT = 0, LIST_STRIDE = 4, LIST_BUFFERS = 8, LIST_FRAGMENT_BUFFERS = 12, LIST_LENGTHS = 16, LIST_HEADER = 64 };

/* A command, in bytes. Its buffers follow it, 16 bytes each (the address in 64 bits, the stride or 0, nothing): the vertex function's or the kernel's,
 * then the fragment function's; and then the lengths of threadgroup memory. COMMAND_WHY is the plug-in's: two numbers of reasons why the command cannot be
 * done. Of all that a function calls only a reset and a copy of a whole command change them. */
enum { COMMAND_KIND = 0, COMMAND_WAITS = 4, COMMAND_PIPELINE = 8, COMMAND_DEPTH_STENCIL = 16, COMMAND_PRIMITIVE = 24, COMMAND_COUNT = 28,
       COMMAND_INSTANCES = 32, COMMAND_FIRST = 36, COMMAND_BASE_INSTANCE = 40, COMMAND_BASE_VERTEX = 44, COMMAND_INDICES = 48, COMMAND_INDEX_TYPE = 56,
       COMMAND_CULL = 60, COMMAND_WINDING = 64, COMMAND_DEPTH_CLIP = 68, COMMAND_FILL = 72, COMMAND_BIAS = 76, COMMAND_GRID = 88, COMMAND_GROUP = 100,
       COMMAND_ORIGIN = 112, COMMAND_SIZE = 124, COMMAND_BLOCK = 136, COMMAND_WHY = 144, COMMAND_BYTES = 160, COMMAND_BUFFER_BYTES = 16 };
enum { COMMAND_NOTHING, COMMAND_VERTICES, COMMAND_INDEXED, COMMAND_GROUPS, COMMAND_THREADS };
