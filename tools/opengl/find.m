// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  find.m
//
//  A library to put into a program (DYLD_INSERT_LIBRARIES), for a Pi or the emulator started with v3dgl=0. macOS's OpenGL and OpenCL look for an
//  IOAccelerator that names Apple's renderer in IOGLBundleName. Our kernel extension has that name, for every program, but not with v3dgl=0: then
//  this library gives the answer to one program alone, whose OpenGL and OpenCL find our GPU, and nothing is changed in the system.
//
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

static NSString *const kKey = @"IOGLBundleName", *const kRenderer = @"AppleMetalOpenGLRenderer";

static BOOL isOurs(io_registry_entry_t entry)
{
    return IOObjectConformsTo(entry, "BroadcomV3D71Accelerator");
}

static CFTypeRef property(io_registry_entry_t entry, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options)
{
    if (key != NULL && CFEqual(key, (__bridge CFStringRef)kKey) && isOurs(entry)) {
        return CFBridgingRetain(kRenderer);
    }
    return IORegistryEntryCreateCFProperty(entry, key, allocator, options);
}

static CFTypeRef searched(io_registry_entry_t entry, const io_name_t plane, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options)
{
    if (key != NULL && CFEqual(key, (__bridge CFStringRef)kKey) && isOurs(entry)) {
        return CFBridgingRetain(kRenderer);
    }
    return IORegistryEntrySearchCFProperty(entry, plane, key, allocator, options);
}

static kern_return_t properties(io_registry_entry_t entry, CFMutableDictionaryRef *all, CFAllocatorRef allocator, IOOptionBits options)
{
    const kern_return_t result = IORegistryEntryCreateCFProperties(entry, all, allocator, options);
    if (result == KERN_SUCCESS && *all != NULL && isOurs(entry)) {
        CFDictionarySetValue(*all, (__bridge CFStringRef)kKey, (__bridge CFStringRef)kRenderer);
    }
    return result;
}

#define INSTEAD(ours, theirs) \
    __attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } s_##theirs = {(const void *)(ours), (const void *)(theirs)};
INSTEAD(property, IORegistryEntryCreateCFProperty)
INSTEAD(searched, IORegistryEntrySearchCFProperty)
INSTEAD(properties, IORegistryEntryCreateCFProperties)
