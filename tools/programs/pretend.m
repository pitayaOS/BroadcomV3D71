// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  pretend.m
//
//  The plug-in's device as the only Metal device of a process, for every library in it: a library that programs link, or that
//  DYLD_INSERT_LIBRARIES puts into one that allows it. V3DBUNDLE names the plug-in. There is no kext and no GPU: jobs are said to be done and
//  nothing is drawn (V3DPRETEND), and the log says what would have been left out. V3DREAL=1: this Mac's own device, for what a picture has to be.
//  See tools/programs.sh. V3DNUMBER=1, with the GPU in software alone: the device has the number of this Mac's own GPU among the services, by which Apple's OpenGL looks
//  for its device (tools/opengl-pictures.sh).
//

#import <CoreGraphics/CoreGraphics.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"
#ifdef SOFT
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#endif

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (id)initWithAcceleratorPort:(uint32_t)port;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

extern uint32_t softService(void);

static BOOL isReal(void)
{
    return getenv("V3DREAL") != NULL;
}

static id<MTLDevice> theDevice(void)
{
    static dispatch_once_t once;
    static id<MTLDevice> device;
    dispatch_once(&once, ^{
#ifndef SOFT
        setenv("V3DPRETEND", "1", 1);
#endif
        setenv("V3DCACHE", "", 0);
        setenv("V3DLOG", "1", 0);
        NSError *error = nil;
        NSBundle *bundle = [NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")];
        if (![bundle loadAndReturnError:&error]) {
            fprintf(stderr, "programs: FAILED: no plug-in in V3DBUNDLE: %s\n", error.localizedDescription.UTF8String);
            exit(99);
        }
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
#ifdef SOFT // tools/soft/soft.m is in this library: a kext that is there, and a GPU in software behind it
        (void)info;
        id ours = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithAcceleratorPort:softService()];
#else
        id ours = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
#endif
        [ours _setAcceleratorService:nil];
        [ours initLimits];
        [ours initFeatureQueries];
        [ours initWorkarounds];
#ifdef SOFT
        if (getenv("V3DNUMBER") != NULL) {
            uint64_t number = 0;
            io_service_t gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator")); // (only its number is read)
            IORegistryEntryGetRegistryEntryID(gpu, &number);
            IOObjectRelease(gpu);
            class_replaceMethod([ours class], @selector(registryID), imp_implementationWithBlock(^uint64_t(id me) { return number; }), "Q@:");
        }
#endif
#ifdef SOFT
        if (getenv("V3DSOFTOTHERS") != NULL) {
            class_replaceMethod([ours class], @selector(acceleratorPort), imp_implementationWithBlock(^io_registry_entry_t(id me) { return 1; }), "I@:");
        }
#endif
        device = ours;
    });
    return device;
}

/// The device, for programs that ask here
__attribute__((visibility("default"))) id<MTLDevice> pretendDevice(void)
{
    return isReal() ? MTLCreateSystemDefaultDevice() : theDevice();
}

// In the place of the system's functions for every library but this one, which still calls those

__attribute__((ns_returns_retained)) static id<MTLDevice> defaultDevice(void)
{
    return pretendDevice();
}

__attribute__((ns_returns_retained)) static NSArray<id<MTLDevice>> *allDevices(void)
{
    return isReal() ? MTLCopyAllDevices() : [[NSArray alloc] initWithObjects:theDevice(), nil];
}

__attribute__((ns_returns_retained)) static NSArray<id<MTLDevice>> *allDevicesWatched(id __strong *observer, MTLDeviceNotificationHandler handler)
{
    if (isReal()) {
        return MTLCopyAllDevicesWithObserver(observer, handler);
    }
    if (observer != NULL) {
        *observer = [NSObject new];
    }
    return [[NSArray alloc] initWithObjects:theDevice(), nil];
}

__attribute__((ns_returns_retained)) static id<MTLDevice> deviceOfDisplay(CGDirectDisplayID display)
{
    return isReal() ? CGDirectDisplayCopyCurrentMetalDevice(display) : theDevice();
}

extern id<MTLDevice> MTLCopyDeviceForRegistryID(uint64_t number) __attribute__((ns_returns_retained));

__attribute__((ns_returns_retained)) static id<MTLDevice> deviceOfNumber(uint64_t number)
{
    return isReal() ? MTLCopyDeviceForRegistryID(number) : theDevice();
}

#define IN_PLACE_OF(system, own) \
    __attribute__((used, section("__DATA,__interpose"))) static const struct { const void *own, *systems; } place_##system = {(const void *)(own), (const void *)(system)};
IN_PLACE_OF(MTLCreateSystemDefaultDevice, defaultDevice)
IN_PLACE_OF(MTLCopyAllDevices, allDevices)
IN_PLACE_OF(MTLCopyAllDevicesWithObserver, allDevicesWatched)
IN_PLACE_OF(CGDirectDisplayCopyCurrentMetalDevice, deviceOfDisplay)
IN_PLACE_OF(MTLCopyDeviceForRegistryID, deviceOfNumber)
