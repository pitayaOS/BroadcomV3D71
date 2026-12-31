// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Interface.h
//  BroadcomV3D71
//
//  What the Metal plug-in and the kext say to each other, through BroadcomV3D71UserClient. Plain C, for both sides. A plug-in
//  refuses a kext of a higher version than its own, and one of a version below 3.
//

#pragma once

#include <stdint.h>

enum {
    // 5: kBroadcomV3D71Compute. 4: kBroadcomV3D71Sync. A plug-in runs with a kext of 3, without both, but not with one of a higher number
    // than its own: so that is for what an old plug-in cannot live with. What is only more is a bit of `works` in BroadcomV3D71Info.
    kBroadcomV3D71InterfaceVersion = 5,
    kBroadcomV3D71LogBytes = 200,
    kBroadcomV3D71BufferLimit = 1 << 30, // the most bytes of one buffer
};

/// The selectors of IOConnectCallMethod. Threads of a program may call at the same time on one connection: only jobs wait for each
/// other, those of all programs, in the order in which they come.
enum {
    kBroadcomV3D71GetInfo, // gives a BroadcomV3D71Info
    kBroadcomV3D71Log,     // takes text of up to kBroadcomV3D71LogBytes for the kernel's log, with the boot argument v3dlog=1 or 2 only (kBroadcomV3D71LogsAll)
    // Memory that the GPU and the program share. Each gives three numbers: a handle, the GPU's address, and the bytes mapped there.
    // Each connection has 4 GiB of addresses of its own (kBroadcomV3D71KeepsApart): an address is good in the jobs of the connection that
    // it was given to. In another's it is that one's memory, or none.
    kBroadcomV3D71CreateBuffer, // takes a number of bytes, rounded up to the CPU's page. New zeroed memory, which the program maps with
                                // IOConnectMapMemory64(connection, handle, ...). The CPU does not cache it: reading it is slow.
                                // With kBroadcomV3D71TakesOwnMemory also two numbers, the bytes and the address of whole pages of the program's:
                                // memory that the driver has made there for this buffer, not cached by the CPU, so that the kernel counts it
                                // for the program. It is mapped already; else it is as the kext's: kBroadcomV3D71FreeBuffer does not wait.
    kBroadcomV3D71WrapMemory,   // takes an address and a number of bytes of the program's own memory, an IOSurface's for one. It is
                                // held in place until freed. The address given is that of the first byte, the bytes run to the end of
                                // its last page. The CPU caches this memory and the GPU does not see its caches: kBroadcomV3D71Sync.
    kBroadcomV3D71FreeBuffer,   // takes a handle. The GPU must not be told to use the memory afterwards. A job that runs may go on using
                                // it: the kext keeps the memory until then. This call waits for that only if the memory is the program's
                                // own and the job is of this connection, so that the program can use its memory for something else.
    kBroadcomV3D71Draw,         // takes a BroadcomV3D71Draw, gives a BroadcomV3D71DrawResult. It returns when the GPU is done.
    kBroadcomV3D71Sync,         // takes a handle and one of the two below, for memory of kBroadcomV3D71WrapMemory, all of it. Nothing
                                // to do, and no error, for the kext's own memory.
                                // With kBroadcomV3D71SyncsParts also two numbers, a first byte, counted from the beginning of the page in which the memory
                                // begins, and how many: only the lines of 64 bytes in which they lie. Beyond the end of the last page: refused.
    kBroadcomV3D71Compute,      // takes a BroadcomV3D71Compute, gives a BroadcomV3D71DrawResult (failed: kBroadcomV3D71DrawDone or
                                // kBroadcomV3D71Computing). It returns when the GPU is done.
    // The window of a number that a program draws into with OpenGL (kBroadcomV3D71Windows). WindowServer has made it; the first program that attaches
    // to it has it until that connection closes.
    kBroadcomV3D71AttachWindow, // takes its number and the size that its pictures shall have (0 and 0: the window's; both
                                // UINT32_MAX: only asks, and does not attach). Gives WindowServer's mode, whose
                                // lowest four bits are the kind of pixels (IOAccelSurfaceConnect.h), the width, the height, and a bit for each picture
                                // of that size that this program has given: 1 the one drawn, 2 the one shown
    kBroadcomV3D71GivePicture,  // takes the window's number, the picture's place (0 drawn, 1 shown) and the number of an IOSurface of the size
    kBroadcomV3D71TakePicture,  // takes the window's number and the place, gives the name of a port for IOSurfaceLookupFromMachPort()
    kBroadcomV3D71Move,         // takes a BroadcomV3D71Move, gives a BroadcomV3D71DrawResult (failed: kBroadcomV3D71DrawDone or
                                // kBroadcomV3D71Moving). With kBroadcomV3D71Moves. It returns when the GPU is done.
    kBroadcomV3D71Methods,
};

/// What kBroadcomV3D71Sync does with the CPU's caches of a program's memory that the GPU has too
enum {
    kBroadcomV3D71SyncStore, // before a job reads the memory: what the CPU wrote goes to the memory
    kBroadcomV3D71SyncFlush, // before a job writes the memory, and after it before the CPU reads: that, and the caches forget what they
                             // have, so that nothing old is read, or later written over what the GPU wrote
};

enum {
    kBroadcomV3D71Works = 1 << 0,
    kBroadcomV3D71SkipsTiles = 1 << 1, // the second part of BroadcomV3D71Draw
    kBroadcomV3D71KeepsApart = 1 << 2, // no job reaches another connection's memory
    kBroadcomV3D71Windows = 1 << 3,    // kBroadcomV3D71AttachWindow and the two after it. Also without the first bit, for tests in an emulator
    kBroadcomV3D71TakesOwnMemory = 1 << 5, // kBroadcomV3D71CreateBuffer with two numbers. Also without the first bit
    kBroadcomV3D71Moves = 1 << 6,      // kBroadcomV3D71Move. It goes away when the unit has failed once: what is asked for then is refused
    kBroadcomV3D71SyncsParts = 1 << 8, // kBroadcomV3D71Sync with a first byte and how many. Also without the first bit
    kBroadcomV3D71LogsAll = 1 << 4,    // v3dlog=2: the kernel's log is to have what is as it should be, too. For tests: it slows all that draws
};

struct BroadcomV3D71Info {
    uint32_t interfaceVersion; // kBroadcomV3D71InterfaceVersion of the kext
    uint32_t patch;            // V3D 7.1.patch
    uint32_t cores, slices, qpus;
    uint32_t virtualAddressBits, physicalAddressBits;
    uint32_t vertexBytes;      // memory for vertices on their way through
    uint32_t clockHertz;       // 0: not known
    uint32_t works;            // kBroadcomV3D71Works and what it can do. Without that bit the self-test at start failed, and no job will run
};

/// How a job stands to those of other programs, in the top two bits of its `milliseconds`: with a kext that does not know them that is more
/// time than it gives, and so its own limit, as 0 is. WindowServer goes before all of them. Jobs of one program keep their order, and a program
/// of the lowest rank has its turn now and then however many others there are.
enum {
    kBroadcomV3D71RankShift = 30,
    kBroadcomV3D71RankOrdinary = 0,
    kBroadcomV3D71RankHigh = 1 << kBroadcomV3D71RankShift,
    kBroadcomV3D71RankLow = 2u << kBroadcomV3D71RankShift, // what fills it with 3 is this too
    kBroadcomV3D71RankMask = 3u << kBroadcomV3D71RankShift,
};

/// A drawing in the GPU's two halves, each a list of its commands in memory that the GPU has: the binner sorts the triangles by
/// tile, then the tiles are drawn. All addresses are the GPU's. An address that is not mapped ends the job and is told.
struct BroadcomV3D71Draw {
    uint32_t binStart, binEnd;          // the binner's list; its end is past the last command. Equal: there is nothing to sort
    uint32_t tileState;                 // 256 bytes a tile, 4 KiB aligned
    uint32_t tileLists, tileListsBytes; // where the tiles' lists go
    uint32_t renderStart, renderEnd;    // the list that draws the tiles
    uint32_t milliseconds;              // the most for each half; 0: the kext's own limit. And kBroadcomV3D71Rank...

    // With kBroadcomV3D71SkipsTiles; the call takes the first kBroadcomV3D71DrawBytes bytes alone as well. For a pass that leaves a tile as
    // it is where nothing is drawn, because it loads all that it stores: only groups of tiles with something in them are drawn then.
    uint32_t handle;                    // of the memory with the tiles' lists and the renderer's list, a kBroadcomV3D71CreateBuffer. 0:
                                        // the renderer's list is as it is to be, and nothing below counts
    uint16_t tilesAcross, tilesDown;
    uint16_t tileListBytes;             // from the start of a tile's list to the next one's, in rows from the top left
    uint8_t groupWidth, groupHeight;    // in tiles
    uint8_t left, top, right, bottom;   // the groups that the renderer's list names, row by row, right and bottom not among them
    uint32_t coordinates;               // where it names the first. The end of the picture follows the last, and then the list's end.
};
enum { kBroadcomV3D71DrawBytes = 32 };

/// What kBroadcomV3D71Draw failed at
enum {
    kBroadcomV3D71DrawDone,
    kBroadcomV3D71DrawBinning,
    kBroadcomV3D71DrawRendering,
    kBroadcomV3D71Computing,
    kBroadcomV3D71Moving,
};

/// A dispatch of a compute program: the words of the GPU's compute dispatch registers (CSD CFG0..6) as Mesa's v3d_launch_grid()
/// makes them, the program's and its uniforms' addresses among them (the compiler library's v3dc_kernel_dispatch()).
struct BroadcomV3D71Compute {
    uint32_t cfg[7];
    uint32_t milliseconds;              // the most; 0: the kext's own limit. And kBroadcomV3D71Rank...
};

/// The GPU's order of a picture's blocks, as the copy unit and the textures' records number it
enum {
    kBroadcomV3D71MoveUIF = 6,
    kBroadcomV3D71MoveUIFTurned = 7,    // every other column is moved (XOR)
};

/// A picture in rows is copied into the GPU's order by the GPU's unit for that, one level, no bit changed. Everything of both must be memory of the
/// connection, the target memory that jobs may write, and neither in the other: else kIOReturnBadArgument, and nothing runs.
struct BroadcomV3D71Move {
    uint32_t from, to;                  // the GPU's addresses of the first pixels; `to` on a page
    uint32_t width, height;             // pixels, less than 16384
    uint32_t rowBytes;                  // from a row to the next
    uint32_t paddedHeight;              // rows of the target with what is below the picture
    uint8_t pixelBytes, layout;         // 1, 2, 4, 8 or 16; kBroadcomV3D71MoveUIF...
    uint16_t reserved;                  // 0
    uint32_t milliseconds;              // kBroadcomV3D71Rank... alone: the limit is the kext's
};

/// kBroadcomV3D71Draw returns success when the call was understood, and says here how the drawing went.
struct BroadcomV3D71DrawResult {
    uint32_t failed;                    // kBroadcomV3D71DrawDone, or the half that did not end well
    uint32_t result;                    // then an IOReturn: kIOReturnVMError for a bad address, kIOReturnNoSpace for tile lists that
                                        // are full, kIOReturnTimeout; kIOReturnOffline if nothing was run, because the GPU does not
                                        // come back from a reset: the kext tries it again now and then, so a later job may run;
                                        // kIOReturnNoMemory if nothing was run, because there is no page table for the program
    uint64_t faultAddress;
    uint32_t coreStatus, queueStatus;   // the GPU's registers at a timeout
    uint32_t binMicroseconds, renderMicroseconds;
};
