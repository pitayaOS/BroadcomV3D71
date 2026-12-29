// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DHolding.h
//  BroadcomV3D71
//
//  A program's own pages, held in place for the GPU: the order in which it is done, and undone where it fails half way. What holds them is the kernel's,
//  and here only a `Kernel` with these, so that the tests can have one of their own:
//
//    typename Memory *          a piece that is described, and may be held
//    Memory *describe(first, bytes)           pages at a program's address; nullptr: no memory for that
//    IOReturn prepare(Memory *)               holds them; complete(Memory *) lets them go
//    Memory *join(Memory **pieces, count)     one that has them all, held as they are. It has a hold on each, and lets all go when it is let go of itself
//    void release(Memory *)
//    uint64_t bytes(Memory *)
//    at(Memory *)                             what V3DWirings::count() asks for the physical addresses
//

#pragma once

#include "V3DWirings.h"

template <typename Kernel>
class V3DHolding {
public:
    using Memory = typename Kernel::Memory;
    static constexpr uint64_t kPiece = static_cast<uint64_t>(V3DWirings::kPiece) * V3DWirings::kPage; // 128 MiB
    static constexpr unsigned kPieces = 8; // a buffer has 1 GiB at most

    V3DHolding(Kernel kernel, V3DWirings &wirings, const void *program, bool windowServer)
        : _kernel(kernel), _wirings(wirings), _program(program), _windowServer(windowServer) {}

    /// Held and counted, or nullptr and nothing is. `bytes` are whole pages.
    Memory *
    hold(uint64_t first, uint64_t bytes, IOReturn *result)
    {
        Memory *pieces[kPieces] = {};
        unsigned count = 0;
        *result = bytes != 0 && bytes <= kPiece * kPieces ? kIOReturnSuccess : kIOReturnBadArgument;
        for (uint64_t done = 0; done < bytes && *result == kIOReturnSuccess; done += kPiece) {
            const uint64_t length = bytes - done < kPiece ? bytes - done : kPiece;
            pieces[count] = holdPiece(first + done, length, result);
            count += pieces[count] != nullptr ? 1 : 0;
        }
        Memory *memory = nullptr;
        if (*result == kIOReturnSuccess) {
            memory = count == 1 ? pieces[0] : _kernel.join(pieces, count);
            *result = memory != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
        }
        for (unsigned i = 0; i < count; i++) {
            if (memory == nullptr) {
                letGo(pieces[i]);
            } else if (count > 1) {
                _kernel.release(pieces[i]); // `memory` has it
            }
        }
        return memory;
    }

    /// The end of that
    void
    letGo(Memory *memory)
    {
        const uint64_t bytes = _kernel.bytes(memory);
        const uint32_t pages = static_cast<uint32_t>(bytes / V3DWirings::kPage);
        _wirings.enterToLeave(_windowServer, pages);
        _wirings.uncount(bytes, _kernel.at(memory));
        _kernel.complete(memory);
        _wirings.leave(nullptr, _windowServer, pages);
        _kernel.release(memory);
    }

private:
    Memory *
    holdPiece(uint64_t first, uint64_t length, IOReturn *result)
    {
        const uint32_t pages = static_cast<uint32_t>(length / V3DWirings::kPage);
        *result = kIOReturnNoMemory;
        Memory *piece = _kernel.describe(first, length);
        if (piece == nullptr) {
            return nullptr;
        }
        if (_wirings.enter(_program, _windowServer, pages)) {
            *result = _kernel.prepare(piece);
            if (*result == kIOReturnSuccess && !_wirings.count(_windowServer, length, _kernel.at(piece))) {
                _kernel.complete(piece);
                *result = kIOReturnNoMemory;
            }
            _wirings.leave(_program, _windowServer, pages);
        }
        if (*result != kIOReturnSuccess) {
            _kernel.release(piece);
            return nullptr;
        }
        return piece;
    }

    Kernel _kernel;
    V3DWirings &_wirings;
    const void *_program;
    bool _windowServer;
};
