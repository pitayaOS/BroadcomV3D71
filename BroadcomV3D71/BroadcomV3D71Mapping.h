// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Mapping.h
//  BroadcomV3D71
//
//  Memory that a program and the GPU share. It stays where it is for as long as somebody holds on to this object: the program's
//  connection until it frees the memory, a call that is at work with it, and the GPU until it has forgotten it (V3DMemory.h). Whoever
//  lets go last gives the memory back to the system, so nobody has to know who else still needs it.
//

#pragma once

#include <IOKit/IOBufferMemoryDescriptor.h>
#include <libkern/c++/OSObject.h>
#include "V3DBudget.h"
#include "V3DWirings.h"
#include "V3DMemory.h"

/// Memory that the kext makes for a program. It counts for as long as there is any of it: a program can free a buffer and still have it
/// mapped, and then the kernel holds on to this and not to the mapping below.
class BroadcomV3D71Buffer : public IOBufferMemoryDescriptor {
    OSDeclareFinalStructors(BroadcomV3D71Buffer)

public:
    /// Prepared and full of zeros; `bytes` are whole pages, already taken from the budget, and given back also if this returns nullptr.
    static BroadcomV3D71Buffer *make(uint64_t bytes, V3DBudget::Share *share);

protected:
    void free() override;

private:
    uint64_t _taken;
    V3DBudget::Share *_share;
};

class BroadcomV3D71Mapping : public OSObject {
    OSDeclareFinalStructors(BroadcomV3D71Mapping)

public:
    enum Kind {
        kMade,     // a BroadcomV3D71Buffer
        kOwn,      // made in the program by the driver, for a buffer, and used for nothing else: as good as made here, but the kernel has no address for it
        kWrapped,  // the program's, which may use it for something else as soon as it is free
    };
    /// How memory of a kind counts in the budget
    static V3DBudget::Kind account(Kind kind) { return kind == kWrapped ? V3DBudget::kWrapped : V3DBudget::kMade; }

    /// `memory` is prepared, whole pages of the CPU's; it is completed and released in the end. Also if this returns nullptr, at once.
    /// If it is the program's its bytes were taken from the budget, and this gives them back in the end.
    static BroadcomV3D71Mapping *withPreparedMemory(LIBKERN_CONSUMED IOMemoryDescriptor *memory, Kind kind, V3DBudget::Share *share);

    static V3DBudget budget;   // for what programs make and wrap
    static V3DWirings wirings; // of the programs' own pages
    /// Pages of the calling program, held in place and counted, or nullptr. `bytes` are whole pages.
    static IOMemoryDescriptor *holdPages(uint64_t first, uint64_t bytes, IODirection direction, V3DBudget::Share *share, IOReturn *result);
    /// The end of that: the memory is let go of, and the descriptor released.
    static void letPagesGo(LIBKERN_CONSUMED IOMemoryDescriptor *memory, V3DBudget::Share *share);
    /// The share of the program that opens a connection, or nullptr. It holds on to the task, so that no other gets its address meanwhile.
    static V3DBudget::Share *openShare(task_t task, bool windowServer);
    static void closeShare(V3DBudget::Share *share);
    static void give(V3DBudget::Share *share, V3DBudget::Kind kind, uint64_t bytes);

    IOMemoryDescriptor *memory() const { return _memory; }
    Kind kind() const { return _kind; }
    uint32_t address() const { return gpu.address; }
    uint32_t bytes() const { return gpu.bytes; }

    V3DMapping gpu; // the accelerator's

protected:
    void free() override;

private:
    IOMemoryDescriptor *_memory;
    Kind _kind;
    V3DBudget::Share *_share; // the program's memory counts there
};
