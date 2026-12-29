// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  behind.m
//
//  behind: a command buffer that reads a surface is committed behind another one that still waits for an event. The surface is in use (IOSurfaceIsInUse) from the commit on, or whoever draws into surfaces
//  that are not in use, a pool of video frames for one, takes it for his next frame, and the command buffer reads that. When the buffer is done the surface is free. (tools/inuse.m has the same for a
//  buffer with nothing before it, which Metal hands to the driver at once.) With the V3D in software: see tools/behind.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = anyV3D();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (queue == nil) {
            printf("behind: FAILED: no V3D\n");
            return 1;
        }
        unsigned wrong = 0;
        IOSurfaceRef frame = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @64, (id)kIOSurfaceHeight : @64, (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLSharedEvent> event = [device newSharedEvent];
        id<MTLCommandBuffer> first = [queue commandBuffer], second = [queue commandBuffer];
        [first encodeWaitForEvent:event value:1];
        id<MTLBuffer> to = [device newBufferWithLength:64 * 64 * 4 options:0];
        IOSurfaceLock(frame, 0, NULL);
        memset(IOSurfaceGetBaseAddress(frame), 0x11, IOSurfaceGetAllocSize(frame));
        IOSurfaceUnlock(frame, 0, NULL);
        @autoreleasepool {
            id<MTLBlitCommandEncoder> b = [second blitCommandEncoder];
            [b copyFromTexture:[device newTextureWithDescriptor:d iosurface:frame plane:0] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:to destinationOffset:0
                destinationBytesPerRow:256 destinationBytesPerImage:0];
            [b endEncoding];
        }
        [first commit];
        [second commit];
        if (!IOSurfaceIsInUse(frame)) { // so the next frame goes there
            wrong++;
            printf("behind: WRONG: a surface that a committed command buffer reads is not in use while the one before it waits\n");
            IOSurfaceLock(frame, 0, NULL);
            memset(IOSurfaceGetBaseAddress(frame), 0x22, IOSurfaceGetAllocSize(frame));
            IOSurfaceUnlock(frame, 0, NULL);
        }
        event.signaledValue = 1;
        [second waitUntilCompleted];
        if (*(const uint8_t *)to.contents != 0x11) {
            wrong++;
            printf("behind: WRONG: the command buffer has read the frame after its own\n");
        }
        if (IOSurfaceIsInUse(frame)) {
            wrong++;
            printf("behind: WRONG: the surface is still in use when the command buffer is done\n");
        }
        CFRelease(frame);
        printf("behind: %s\n", wrong == 0 ? "ok" : "WRONG");
        return wrong != 0;
    }
}
