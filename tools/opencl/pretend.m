// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  pretend.m
//
//  A library to put into a program (DYLD_INSERT_LIBRARIES): the driver's device that pretends is then the process's only Metal device, for every
//  framework in it. Apple's OpenCL and OpenGL look for a device by the number that the system's own GPU has among the services, so it has that one.
//  V3DBUNDLE: the plug-in's bundle. Never for a Pi, and never put into a program that is not a test.
//
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "BroadcomV3D71Interface.h"

extern id MTLCopyDeviceForRegistryID(uint64_t number) __attribute__((ns_returns_retained));

static id<MTLDevice> device(void)
{
    static id<MTLDevice> made;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const bool real = getenv("V3DREAL") != NULL; // on a Pi: the kext's GPU by this bundle, whatever bundle is installed
        if (!real) {
            setenv("V3DPRETEND", "1", 1);
        }
        NSError *error = nil;
        NSBundle *bundle = [NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")];
        if (![bundle loadAndReturnError:&error]) {
            fprintf(stderr, "pretend: %s\n", error.description.UTF8String);
            exit(99);
        }
        const char *const patch = getenv("V3DPATCH"); // as tools/scenes.m
        struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch != NULL ? (uint32_t)atoi(patch) : 7, .cores = 1,
                                         .slices = 4, .qpus = 16, .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        Class class = NSClassFromString(@"BroadcomV3D71Device");
        io_service_t gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(real ? "BroadcomV3D71Accelerator" : "IOAccelerator"));
        made = real ? ((id (*)(id, SEL, io_service_t))objc_msgSend)([class alloc], sel_registerName("initWithAcceleratorPort:"), gpu)
                    : ((id (*)(id, SEL, void *))objc_msgSend)([class alloc], sel_registerName("initWithInfo:"), &info);
        if (made == nil) {
            fprintf(stderr, "pretend: no device\n");
            exit(99);
        }
        for (NSString *name in @[@"_setAcceleratorService:", @"initLimits", @"initFeatureQueries", @"initWorkarounds"]) {
            ((void (*)(id, SEL, id))objc_msgSend)(made, NSSelectorFromString(name), nil);
        }
        uint64_t number = 0;
        IORegistryEntryGetRegistryEntryID(gpu, &number);
        IOObjectRelease(gpu);
        class_replaceMethod(class, @selector(registryID), imp_implementationWithBlock(^uint64_t(id me) { return number; }), "Q@:");
    });
    return made;
}

static id one(void) __attribute__((ns_returns_retained));
static id one(void)
{
    return device();
}

static NSArray *all(void) __attribute__((ns_returns_retained));
static NSArray *all(void)
{
    return [[NSArray alloc] initWithObjects:device(), nil];
}

static NSArray *watched(id<NSObject> __strong *observer, id handler) __attribute__((ns_returns_retained));
static NSArray *watched(id<NSObject> __strong *observer, id handler)
{
    if (observer != NULL) {
        *observer = [NSObject new];
    }
    return all();
}

static id shown(CGDirectDisplayID display) __attribute__((ns_returns_retained));
static id shown(CGDirectDisplayID display)
{
    return device();
}

static id numbered(uint64_t number) __attribute__((ns_returns_retained));
static id numbered(uint64_t number)
{
    return device();
}

#define INSTEAD(ours, theirs) \
    __attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } s_##theirs = {(const void *)(ours), (const void *)(theirs)};
INSTEAD(one, MTLCreateSystemDefaultDevice)
INSTEAD(all, MTLCopyAllDevices)
INSTEAD(watched, MTLCopyAllDevicesWithObserver)
INSTEAD(shown, CGDirectDisplayCopyCurrentMetalDevice)
INSTEAD(numbered, MTLCopyDeviceForRegistryID)
