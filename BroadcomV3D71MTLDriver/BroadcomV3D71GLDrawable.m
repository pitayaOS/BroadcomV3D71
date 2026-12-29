// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71GLDrawable.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71GLDrawable.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/graphics/IOAccelSurfaceConnect.h>
#import <mach/mach.h>

/// Of Metal's base class for devices
@protocol BroadcomV3D71Rows
@property (readonly) NSUInteger iosurfaceReadOnlyTextureAlignmentBytes;
@end

enum { kDrawn, kShown, kPictures };
static const uint64_t kAsItIs = UINT32_MAX; // for a size: only asks

struct Window {
    uint32_t mode, width, height, has;
};

static int attach(BroadcomV3D71Device *device, uint32_t number, uint64_t width, uint64_t height, struct Window *window)
{
    if (device.connection == IO_OBJECT_NULL || (device.info->works & kBroadcomV3D71Windows) == 0) {
        return kIOReturnUnsupported;
    }
    const uint64_t in[] = {number, width, height};
    uint64_t out[4] = {0};
    uint32_t outputs = 4;
    const kern_return_t result = IOConnectCallScalarMethod(device.connection, kBroadcomV3D71AttachWindow, in, 3, out, &outputs);
    if (result == KERN_SUCCESS) {
        *window = (struct Window){(uint32_t)out[0], (uint32_t)out[1], (uint32_t)out[2], (uint32_t)out[3]};
    }
    return result;
}

/// Pixels of a window by the lowest four bits of its mode
static BOOL pixelsOf(uint32_t mode, uint32_t *format, uint32_t *bytes)
{
    switch (mode & kIOAccelSurfaceModeColorDepthBits) {
    case kIOAccelSurfaceModeColorDepth8888: *format = 'BGRA'; *bytes = 4; return YES;
    case kIOAccelSurfaceModeColorDepth2101010: *format = 'l10r'; *bytes = 4; return YES;
    case kIOAccelSurfaceModeColorDepth1555: *format = '5551'; *bytes = 2; return YES;
    case 11: *format = 'l64r'; *bytes = 8; return YES;
    case 12: *format = 'RGhA'; *bytes = 8; return YES;
    case 13: *format = 'RGfA'; *bytes = 16; return YES;
    default: return NO;
    }
}

@implementation BroadcomV3D71GLDrawable {
    BroadcomV3D71Device *_device;
    uint32_t _number; // 0: no window
    struct Window _window;
    IOSurfaceRef _pictures[kPictures];
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device
{
    if ((self = [super init]) != nil) {
        _device = device;
    }
    return self;
}

- (void)dealloc
{
    [self dropPictures];
}

- (void)dropPictures
{
    for (int i = 0; i < kPictures; i++) {
        if (_pictures[i] != NULL) {
            CFRelease(_pictures[i]);
            _pictures[i] = NULL;
        }
    }
}

- (int)setDrawableSurface:(uint32_t)number mode:(uint64_t)mode colorDepthMode:(uint32_t)depth face:(uint32_t)face level:(uint32_t)level
                 volatile:(uint32_t)isVolatile fixedSource:(uint32_t)fixedSource scaleOptions:(uint32_t)options
              scaledWidth:(uint32_t)scaledWidth scaledHeight:(uint32_t)scaledHeight
{
    if (number == 0) {
        return [self clearDrawable];
    }
    @synchronized(self) {
        const BOOL fixed = (options & 2) != 0 && scaledWidth != 0 && scaledHeight != 0;
        struct Window window;
        const int result = attach(_device, number, fixed ? scaledWidth : 0, fixed ? scaledHeight : 0, &window);
        uint32_t format, bytes;
        if (result != KERN_SUCCESS) {
            return result;
        }
        if ((depth != UINT32_MAX && depth != (window.mode & kIOAccelSurfaceModeColorDepthBits)) || !pixelsOf(window.mode, &format, &bytes)) {
            return kIOReturnBadArgument; // the renderer asks for the mode then, and comes once more
        }
        if (number != _number || window.width != _window.width || window.height != _window.height
            || ((window.mode ^ _window.mode) & kIOAccelSurfaceModeColorDepthBits) != 0) {
            [self dropPictures];
        }
        _number = number;
        _window = window;
        for (int i = 0; i < kPictures; i++) {
            if (_pictures[i] != NULL && (window.has & 1u << i) == 0) {
                [self givePicture:i]; // WindowServer has made its end anew, and the renderer keeps what it has
            }
        }
        return KERN_SUCCESS;
    }
}

/// The last picture stays in the window until WindowServer closes it.
- (int)clearDrawable
{
    @synchronized(self) {
        [self dropPictures];
        _number = 0;
        _window = (struct Window){0};
        return KERN_SUCCESS;
    }
}

- (uint32_t)width { return _window.width; }
- (uint32_t)height { return _window.height; }
- (uint32_t)surfaceWidth { return _window.width; }
- (uint32_t)surfaceHeight { return _window.height; }
- (uint64_t)windowMode { return _window.mode; }

- (BOOL)givePicture:(int)place
{
    const uint64_t in[] = {_number, (uint64_t)place, IOSurfaceGetID(_pictures[place])};
    const kern_return_t result = IOConnectCallScalarMethod(_device.connection, kBroadcomV3D71GivePicture, in, 3, NULL, NULL);
    if (result != KERN_SUCCESS) { // its size has changed meanwhile: the renderer hears of it and attaches once more
        [_device say:[NSString stringWithFormat:@"picture %d of window %u is not taken: 0x%x", place, _number, result]];
    }
    return result == KERN_SUCCESS;
}

/// One that is there already, of another object for this window. It may be gone since the kext was asked: then NULL.
- (IOSurfaceRef)takePicture:(int)place CF_RETURNS_RETAINED
{
    const uint64_t in[] = {_number, (uint64_t)place};
    uint64_t port = MACH_PORT_NULL;
    uint32_t outputs = 1;
    if (IOConnectCallScalarMethod(_device.connection, kBroadcomV3D71TakePicture, in, 2, &port, &outputs) != KERN_SUCCESS) {
        return NULL;
    }
    IOSurfaceRef picture = IOSurfaceLookupFromMachPort((mach_port_t)port);
    mach_port_deallocate(mach_task_self(), (mach_port_t)port);
    return picture;
}

- (IOSurfaceRef)makePicture CF_RETURNS_RETAINED
{
    uint32_t format, bytes;
    if (!pixelsOf(_window.mode, &format, &bytes)) {
        return NULL;
    }
    // the renderer draws into a surface only if its rows are a multiple of this. Else it takes a texture of its own, and nothing is seen
    const size_t multiple = MAX((size_t)64, (size_t)((id<BroadcomV3D71Rows>)_device).iosurfaceReadOnlyTextureAlignmentBytes);
    const size_t row = (_window.width * (size_t)bytes + multiple - 1) / multiple * multiple;
    return IOSurfaceCreate((__bridge CFDictionaryRef)@{
        (id)kIOSurfaceWidth : @(_window.width),
        (id)kIOSurfaceHeight : @(_window.height),
        (id)kIOSurfaceBytesPerElement : @(bytes),
        (id)kIOSurfaceBytesPerRow : @(row),
        (id)kIOSurfacePixelFormat : @(format),
        (id)kIOSurfaceName : @"OpenGL window",
    });
}

- (IOSurfaceRef)lookupIOSurfaceAtIndex:(uint64_t)index
{
    @synchronized(self) {
        const int place = index == 0 ? kDrawn : index == 1 || index == INT32_MAX ? kShown : kPictures;
        if (_number == 0 || place == kPictures) {
            return NULL; // depth, stencil and auxiliary buffers are textures of the renderer's own
        }
        if (_pictures[place] == NULL && (_window.has & 1u << place) != 0) {
            _pictures[place] = [self takePicture:place];
        }
        if (_pictures[place] == NULL) {
            _pictures[place] = [self makePicture];
            if (_pictures[place] == NULL) {
                [_device say:[NSString stringWithFormat:@"no picture of %u x %u for window %u", _window.width, _window.height, _number]];
                return NULL;
            }
            if ([self givePicture:place]) {
                _window.has |= 1u << place;
            }
        }
        return (IOSurfaceRef)CFRetain(_pictures[place]);
    }
}

// The renderer calls these and does not look at the answers. It exchanges the pictures itself, and tells WindowServer which one to show. How often the screen is to be waited for
// is the system's to see to, and our object has no part in it.
- (int)setSwapInterval:(int)interval limit:(int)limit { return KERN_SUCCESS; }
- (int)setSwapRectX:(uint32_t)x y:(uint32_t)y w:(uint32_t)width h:(uint32_t)height { return KERN_SUCCESS; }
- (int)signalSharedEvent:(id)event value:(uint64_t)value operation:(uint64_t)operation { return kIOReturnUnsupported; } // it never calls this one

@end

@implementation BroadcomV3D71Device (GLDrawable)

- (id)newGLDrawable
{
    if (self.connection == IO_OBJECT_NULL || (self.info->works & kBroadcomV3D71Windows) == 0) {
        [self say:@"no window for OpenGL: the kext has none"];
        return nil;
    }
    return [[BroadcomV3D71GLDrawable alloc] initWithDevice:self];
}

- (int)getSurfaceMode:(uint64_t *)mode width:(uint32_t *)width height:(uint32_t *)height forId:(uint32_t)number
{
    struct Window window;
    const int result = attach(self, number, kAsItIs, kAsItIs, &window);
    if (result == KERN_SUCCESS) {
        *mode = window.mode;
        *width = window.width;
        *height = window.height;
    }
    return result;
}

@end
