// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71OwnMemory.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71OwnMemory.h"
#import <mach/mach_vm.h>
#import <mach/memory_entry.h>

// Not cached by the CPU: the GPU does not see its caches. (MAP_MEM_WCOMB itself is a number for the uppermost byte. Among the lower bits it is VM_PROT_EXECUTE, and
// the memory is cached.)
static const vm_prot_t kUncached = MAP_MEM_NAMED_CREATE | MAP_MEM_LEDGER_TAGGED | MAP_MEM_WCOMB << 24 | VM_PROT_DEFAULT;

enum { kGraphics = 4 }; // VM_LEDGER_TAG_GRAPHICS, which the SDK's headers do not have

mach_vm_address_t BroadcomV3D71MakeOwnMemory(mach_vm_size_t bytes)
{
    memory_object_size_t size = bytes;
    mach_port_t entry = MACH_PORT_NULL;
    mach_vm_address_t at = 0;
    if (mach_make_memory_entry_64(mach_task_self(), &size, 0, kUncached, &entry, MACH_PORT_NULL) != KERN_SUCCESS) {
        return 0;
    }
    if (size != bytes || mach_memory_entry_ownership(entry, TASK_NULL, kGraphics, 0) != KERN_SUCCESS
        || mach_vm_map(mach_task_self(), &at, bytes, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, VM_PROT_DEFAULT, VM_PROT_DEFAULT, VM_INHERIT_NONE)
               != KERN_SUCCESS) {
        at = 0;
    }
    mach_port_deallocate(mach_task_self(), entry); // or the memory would count for as long as the entry is there
    return at;
}

kern_return_t BroadcomV3D71HandOnOwnMemory(mach_vm_address_t at, mach_vm_size_t bytes, task_id_token_t token)
{
    memory_object_size_t size = bytes;
    mach_port_t entry = MACH_PORT_NULL;
    kern_return_t result = mach_make_memory_entry_64(mach_task_self(), &size, at, VM_PROT_DEFAULT, &entry, MACH_PORT_NULL);
    if (result != KERN_SUCCESS) {
        return result;
    }
    // the kernel gives an entry for less where the program has changed what may be done with a part of it, and refuses to hand on a part
    result = size == bytes ? mach_memory_entry_ownership(entry, token, kGraphics, 0) : KERN_INVALID_ARGUMENT;
    mach_port_deallocate(mach_task_self(), entry);
    return result;
}
