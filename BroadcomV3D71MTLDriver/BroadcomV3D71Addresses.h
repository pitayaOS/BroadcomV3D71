// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Addresses.h
//  BroadcomV3D71MTLDriver
//
//  From an address of the GPU back to the buffer that has it. Functions follow addresses that they find in memory, and the GPU needs nobody
//  for that; but the driver has to know which memory it is: what a job reads and writes, whose caches are to be written out before it, and who is to
//  be told of new contents after it. Each buffer and heap of a device is in this list for as long as it lives.
//

#import <Foundation/Foundation.h>

/// A buffer's or a heap's place in the list, which it keeps to leave by
struct BroadcomV3D71Living;

@interface BroadcomV3D71Addresses : NSObject

/// `object`, a buffer or (`heap`) a heap, has `length` bytes from this address of the GPU's on, which are at `contents` in the program: the address that the
/// program has the memory at, and not the driver's own (BroadcomV3D71Memory.bytes). NULL: there is nothing to enter, or no memory for it.
- (struct BroadcomV3D71Living *)enter:(id)object heap:(BOOL)heap address:(uint64_t)address length:(NSUInteger)length contents:(const void *)contents;
/// It goes: to be called as its -dealloc begins, before another can get its address
- (void)leave:(struct BroadcomV3D71Living *)living;

/// The memory that belongs to an address, the first byte and the last by the program's addresses: of the buffer that has it, or where several share it (in
/// heaps, by places that the program chooses) of all of them together; or of the heap, if there is no buffer in it there. NO: it is nobody's.
/// Costs no more than a search: nothing is kept.
- (BOOL)find:(uint64_t)address first:(uintptr_t *)first last:(uintptr_t *)last;
/// The same, but where several share it and the caller prefers some of them, of those alone. It is asked with the list's lock held, and by an object's address: the
/// object may be about to go.
- (BOOL)find:(uint64_t)address preferring:(BOOL (NS_NOESCAPE ^)(const void *object))prefers first:(uintptr_t *)first last:(uintptr_t *)last;

/// The buffers that have an address, mostly one, kept for the caller. Nil: there is none. One that another thread lets go of at this moment is
/// among them whole, or not at all.
- (NSArray *)buffersAt:(uint64_t)address;

@end
