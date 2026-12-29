// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DTables.h
//  BroadcomV3D71
//
//  What each program's jobs see of memory. A program has 4 GiB of addresses of its own, so its jobs cannot name another program's memory,
//  nor the kext's. The GPU translates by one flat table with an entry for each page of 4 KiB, 4 MiB in one piece, and the register
//  that says where it lies is written between two jobs.
//
//  4 MiB for each program that has a Metal device would be too much, and pieces like that are hard to get later on. So there are a few
//  tables from the start, for the programs that drew last. The truth is in each program's own entries (V3DSpace::parts), which take
//  4 KiB for each 4 MiB of addresses in use: from them a table is filled when a program comes back that has lost its table.
//

#pragma once

#include "V3DAddressSpace.h"
#include "V3DPlatform.h"
#include "V3DTurns.h"

/// What the GPU did for a connection. Written by V3DJobs, and read from any thread.
struct V3DUsage {
    uint64_t microseconds;  // of the GPU, for all its jobs so far; of one that failed, from its start until it was given up
    uint64_t lastSubmitted; // when its last job came, since the start of the system; 0: there was none
};

/// A program's addresses. V3DMemory makes and destroys it.
struct V3DSpace {
    // with V3DMemory's lock
    V3DAddressSpace addresses;
    uint64_t *map;     // of `addresses`
    V3DSpace *next;    // in the list of all
    uint32_t mappings; // pieces of memory that have addresses here
    uint32_t waiting;  // those of them that are given back, and not forgotten by the GPU yet
    bool closed;       // the program is gone, and this goes with the last of its mappings
    uint64_t serial;   // never 0, and never given again, as an address in memory can be
    V3DLine *line;     // of its program, until the connection is closed
    bool goesFirst;    // it is WindowServer's
    V3DUsage usage;    // without a lock
    // with V3DTables' lock
    uint32_t **parts;  // V3DTables::kParts pointers, each to V3DTables::kPartEntries entries or null
    unsigned table;    // the place of the table that has them, plus one; 0: none
};

/// From any thread, but for load().
class V3DTables {
public:
    static constexpr uint32_t kPage = 4096;
    /// One 32-bit entry a page. Contiguous, 4 KiB aligned.
    static constexpr uint32_t kBytes = 4 << 20;
    static constexpr uint32_t kParts = 1024, kPartEntries = kBytes / 4 / kParts;
    static constexpr unsigned kMost = 8;

    /// false: no memory for the lock. Before anything else, once.
    bool allocateLock() { return _lock.allocate(); }
    void destroyLock() { _lock.destroy(); }
    /// kBytes of zeros at `physical`. Before the first load(); kMost at most.
    void add(const V3DWords &words, uint64_t physical);
    unsigned count() const { return _count; }
    /// The memory of the tables goes away: nothing is written there any more.
    void removeAll();

    /// Maps contiguous memory. The GPU sees it from the program's next job on.
    ///  - kIOReturnNotAligned: not on page boundaries, or of no length
    ///  - kIOReturnNoSpace: past the end of the GPU's addresses, or of the memory it can reach. Page 0 counts too: it stays unmapped,
    ///    so that a null pointer faults.
    ///  - kIOReturnBusy: something is mapped there already
    ///  - kIOReturnNoMemory: for the entries
    IOReturn map(V3DSpace *space, uint32_t address, uint64_t physical, uint32_t length, bool writable);
    /// Takes pages out again, mapped or not. No job of the program may run: the GPU may have read the entries for it.
    ///  - kIOReturnNotAligned, kIOReturnNoSpace: as for map()
    IOReturn unmap(V3DSpace *space, uint32_t address, uint32_t length);
    /// Whether every page that has some of these bytes is mapped, and writable if it `writes`
    bool reaches(const V3DSpace *space, uint64_t address, uint64_t bytes, bool writes);
    /// Where the table with the program's entries lies. If it has none it gets the one whose program has not had a job for the longest
    /// time. Only by whoever has the GPU, with no job running. 0: there are no tables.
    uint64_t load(V3DSpace *space);
    /// Lets go of the program's entries. Its table is empty then and free.
    void drop(V3DSpace *space);
    /// Goes up with every change of a table that the GPU may be using: what it keeps of the entries may be old then
    const uint32_t *changes() const { return &_changes; }
    /// The piece of memory below the kernel's own that a loader may have given it (/chosen/low-memory). Before the first map(), once.
    void setLow(uint64_t start, uint64_t length) { _low = { .start = start, .length = length }; }
    /// The pages of kPage bytes that map() has mapped since the start, those taken out since then too, and how many of them are in that piece
    uint64_t mapped() const { return __atomic_load_n(&_mapped, __ATOMIC_RELAXED); }
    uint64_t mappedLow() const { return __atomic_load_n(&_mappedLow, __ATOMIC_RELAXED); }

private:
    struct Table {
        V3DWords words;
        uint64_t physical;
        V3DSpace *space;
        uint64_t used; // when it was loaded last, by `_loads`
    };
    void changed(const V3DSpace *space);
    static uint32_t entries(uint32_t bytes) { return bytes / kPage; }

    V3DLock _lock;
    Table _tables[kMost] = {};
    unsigned _count = 0;
    uint64_t _loads = 0;
    uint32_t _changes = 0; // read without the lock
    struct { uint64_t start, length; } _low = {};
    uint64_t _mapped = 0, _mappedLow = 0; // likewise
};
