// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Graph.h
//  BroadcomV3D71MTLDriver
//
//  A network of MPSGraph whose numbers are wrong says so, and ends its program: see the .m file.
//  All of these cost next to nothing in a program without MPSGraph.
//

#import "BroadcomV3D71CommandQueue.h"

/// From a new command buffer, on the thread that asked for it
void BroadcomV3D71GraphBegins(BroadcomV3D71CommandBuffer *buffer);

/// From a command buffer that lacks something, on the thread that encodes: whether it is a network of MPSGraph that asked for it, which the wait for the buffer then says
void BroadcomV3D71GraphLacks(BroadcomV3D71CommandBuffer *buffer, NSString *why);

/// From a command buffer that ran, with its error or none, before anybody is told: the error that it ends with. (That of the one before, if a network went on from it.)
NSError *BroadcomV3D71GraphRan(BroadcomV3D71CommandBuffer *buffer, NSError *error);
