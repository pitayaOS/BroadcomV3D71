// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Printing.h
//  BroadcomV3D71MTLDriver
//
//  Text that functions write to a log (os_log, MTLLogState). A program leaves lines of numbers in memory of the driver's (compiler/printing.c); here each becomes a
//  message in the buffer of Metal's own log state, as a function on Apple's GPUs would have put it there. Metal makes the text of it and tells the
//  program's handlers, when it is told that the command buffer is done.
//

#import "BroadcomV3D71Device.h"

@class BroadcomV3D71Memory;

/// Memory for the lines of one job after the other: as large as the state's buffer, and empty. Nil: there is no memory, or the state is none of Metal's own.
BroadcomV3D71Memory *BroadcomV3D71NewLines(BroadcomV3D71Device *device, id<MTLLogState> state);

/// What a job left there, whose program is in `code`, goes to the state, and the lines are empty for the next job.
void BroadcomV3D71TellLines(id<MTLLogState> state, BroadcomV3D71Memory *lines, BroadcomV3D71Memory *code);

/// The first half of that, for tools too: how many lines there were. `code` is what lies at `address` for the GPU.
extern unsigned BroadcomV3D71PutLines(id<MTLLogState> state, const uint8_t *log, NSUInteger length, const uint8_t *code, NSUInteger codeLength, uint32_t address);
