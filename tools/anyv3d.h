// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  anyv3d.h
//
//  The V3D that a test runs on: the one in software if it is there (tools/soft/soft.m), else the machine's own GPU, but only if that is a V3D: these tests are for no other.
//
#import <dlfcn.h>
#import <Metal/Metal.h>

static inline id<MTLDevice> anyV3D(void)
{
    id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
    id<MTLDevice> const device = soft != NULL ? soft() : MTLCreateSystemDefaultDevice();
    return [device.name rangeOfString:@"V3D"].location != NSNotFound ? device : nil;
}
