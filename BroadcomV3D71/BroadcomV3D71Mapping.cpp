// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Mapping.cpp
//  BroadcomV3D71
//

#include "BroadcomV3D71Mapping.h"
#include <IOKit/IOMultiMemoryDescriptor.h>
#include "BroadcomV3D71Interface.h"
#include "V3DHolding.h"

V3DBudget BroadcomV3D71Mapping::budget;
V3DWirings BroadcomV3D71Mapping::wirings;

#pragma mark - What a program has

V3DBudget::Share *
BroadcomV3D71Mapping::openShare(task_t task, bool windowServer)
{
    bool isNew = false;
    V3DBudget::Share *share = budget.open(task, windowServer, &isNew);
    if (share != nullptr && isNew) {
        task_reference(task); // the caller has it too, so this is not too late
    }
    return share;
}

/// The last of the program's connections and memory is gone, or nothing happens.
static void
letGoOf(const void *task)
{
    if (task != nullptr) {
        task_deallocate(static_cast<task_t>(const_cast<void *>(task)));
    }
}

void
BroadcomV3D71Mapping::closeShare(V3DBudget::Share *share)
{
    letGoOf(budget.close(share));
}

void
BroadcomV3D71Mapping::give(V3DBudget::Share *share, V3DBudget::Kind kind, uint64_t bytes)
{
    letGoOf(budget.give(share, kind, bytes));
}

#pragma mark - The program's own pages

namespace {

/// The kernel's part of V3DHolding
struct Descriptors {
    using Memory = IOMemoryDescriptor;
    IODirection direction;

    Memory *describe(uint64_t first, uint64_t bytes) const { return IOMemoryDescriptor::withAddressRange(first, bytes, direction, current_task()); }
    IOReturn prepare(Memory *memory) const { return memory->prepare(); }
    void complete(Memory *memory) const { memory->complete(); }
    // One that is made of prepared ones is prepared: it asks them for everything, and completes them all
    Memory *join(Memory **pieces, unsigned count) const { return IOMultiMemoryDescriptor::withDescriptors(pieces, count, direction); }
    void release(Memory *memory) const { memory->release(); }
    uint64_t bytes(Memory *memory) const { return memory->getLength(); }
    auto
    at(Memory *memory) const
    {
        return [memory](uint64_t offset, uint64_t *bytes) {
            IOByteCount length = 0;
            const addr64_t physical = memory->getPhysicalSegment(offset, &length, kIOMemoryMapperNone);
            *bytes = length;
            return static_cast<uint64_t>(physical);
        };
    }
};

using Holding = V3DHolding<Descriptors>;
static_assert(kBroadcomV3D71BufferLimit <= Holding::kPiece * Holding::kPieces);

} // namespace

IOMemoryDescriptor *
BroadcomV3D71Mapping::holdPages(uint64_t first, uint64_t bytes, IODirection direction, V3DBudget::Share *share, IOReturn *result)
{
    return Holding({ direction }, wirings, share->program, share->windowServer).hold(first, bytes, result);
}

void
BroadcomV3D71Mapping::letPagesGo(IOMemoryDescriptor *memory, V3DBudget::Share *share)
{
    Holding({ kIODirectionNone }, wirings, share->program, share->windowServer).letGo(memory);
}

#pragma mark - Buffers

#define super IOBufferMemoryDescriptor
OSDefineMetaClassAndFinalStructors(BroadcomV3D71Buffer, IOBufferMemoryDescriptor)

BroadcomV3D71Buffer *
BroadcomV3D71Buffer::make(uint64_t bytes, V3DBudget::Share *share)
{
    BroadcomV3D71Buffer *buffer = new BroadcomV3D71Buffer;
    if (buffer == nullptr) {
        BroadcomV3D71Mapping::give(share, V3DBudget::kMade, bytes);
        return nullptr;
    }
    buffer->_taken = bytes;
    buffer->_share = share;
    // What the GPU reaches, 36 bits, in whole pages of the CPU's. Not cached by the CPU, as the GPU does not see its caches.
    const mach_vm_address_t mask = (1ull << 36) - 1 - PAGE_MASK;
    const IOOptionBits options = static_cast<IOOptionBits>(kIODirectionInOut) | static_cast<IOOptionBits>(kIOMapWriteCombineCache)
        | static_cast<IOOptionBits>(kIOMemoryKernelUserShared);
    if (!buffer->initWithPhysicalMask(kernel_task, options, bytes, 1, mask) || buffer->prepare() != kIOReturnSuccess) {
        buffer->release();
        return nullptr;
    }
    bzero(buffer->getBytesNoCopy(), bytes);
    return buffer;
}

void
BroadcomV3D71Buffer::free()
{
    const uint64_t taken = _taken;
    V3DBudget::Share *share = _share;
    super::free(); // the memory first, and then its number
    BroadcomV3D71Mapping::give(share, V3DBudget::kMade, taken);
}
#undef super

#pragma mark - Mappings

#define super OSObject
OSDefineMetaClassAndFinalStructors(BroadcomV3D71Mapping, OSObject)

BroadcomV3D71Mapping *
BroadcomV3D71Mapping::withPreparedMemory(IOMemoryDescriptor *memory, Kind kind, V3DBudget::Share *share)
{
    BroadcomV3D71Mapping *mapping = new BroadcomV3D71Mapping;
    if (mapping == nullptr || !mapping->init()) {
        OSSafeReleaseNULL(mapping);
        if (kind == kMade) {
            memory->complete();
            memory->release();
        } else {
            const uint64_t bytes = memory->getLength();
            letPagesGo(memory, share);
            give(share, account(kind), bytes);
        }
        return nullptr;
    }
    mapping->_memory = memory;
    mapping->_kind = kind;
    mapping->_share = share;
    mapping->gpu.owner = mapping;
    mapping->gpu.made = kind != kWrapped;
    return mapping;
}

void
BroadcomV3D71Mapping::free()
{
    if (_memory != nullptr) {
        if (_kind == kMade) {
            _memory->complete();
            _memory->release();
        } else {
            const uint64_t bytes = _memory->getLength();
            letPagesGo(_memory, _share);
            give(_share, account(_kind), bytes); // the last that needs the share
        }
        _memory = nullptr;
    }
    super::free();
}
