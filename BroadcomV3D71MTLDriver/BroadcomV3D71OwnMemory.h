// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71OwnMemory.h
//  BroadcomV3D71MTLDriver
//
//  Memory of buffers and textures that the driver makes in the program, so that the kernel counts it for the program, in its footprint and as
//  graphics memory. What the kext makes belongs to nobody. The kext is given it with kBroadcomV3D71CreateBuffer (kBroadcomV3D71TakesOwnMemory).
//

#import <mach/mach.h>

/// `bytes` of new memory, whole pages, which the CPU does not cache. 0: the kernel gives none.
/// Nobody may touch it before the kext has it, which writes the kernel's zeros from the CPU's caches to the memory.
mach_vm_address_t BroadcomV3D71MakeOwnMemory(mach_vm_size_t bytes);

/// From now on all of that memory counts for the program with this token. The answer is the kernel's: KERN_NO_ACCESS for a program that may not give
/// memory to others. The token stays the caller's.
kern_return_t BroadcomV3D71HandOnOwnMemory(mach_vm_address_t at, mach_vm_size_t bytes, task_id_token_t token);
