// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Role.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Role.h"
#import <objc/message.h>
#import <stdatomic.h>
#import <sys/resource.h>
#import "BroadcomV3D71Device.h"

// The program's role as macOS's RunningBoard has set it (xnu, bsd/sys/resource_private.h). A hidden app has the same as one that is seen and not
// in front, so of those AppKit says it.
enum { kDarwinRole = 6, kHeldBack = 5, kHeldBackNoApp = 6 };
enum { kSeen = 1 << 1 }; // NSApplicationOcclusionStateVisible

static _Atomic BOOL gUnseen;
// The kernel does not say the role, and is not asked again: this is asked for every command buffer, and there are sandboxes that report each system
// call that they refuse.
static _Atomic BOOL gUntold;

/// AppKit posts this on the main thread. Until the first one an app counts as seen: before its windows are there it has nothing to hide.
static void listen(void)
{
    [NSNotificationCenter.defaultCenter addObserverForName:@"NSApplicationDidChangeOcclusionStateNotification" object:nil queue:nil
                                                usingBlock:^(NSNotification *notification) {
        const SEL state = sel_registerName("occlusionState");
        id app = notification.object;
        if ([app respondsToSelector:state]) {
            gUnseen = (((NSUInteger(*)(id, SEL))objc_msgSend)(app, state) & kSeen) == 0;
        }
    }];
}

BOOL BroadcomV3D71InBackground(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        listen();
    });
    if (BroadcomV3D71IsWindowServer()) {
        return NO;
    }
    if (gUnseen) {
        return YES;
    }
    if (gUntold) {
        return NO;
    }
    const int role = getpriority(kDarwinRole, 0);
    gUntold = role == -1;
    return role == kHeldBack || role == kHeldBackNoApp;
}
