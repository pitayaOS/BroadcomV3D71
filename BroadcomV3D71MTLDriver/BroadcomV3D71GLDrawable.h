// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71GLDrawable.h
//  BroadcomV3D71MTLDriver
//
//  A window for Apple's OpenGL on Metal (AppleMetalOpenGLRenderer). It asks the device for one of these per window, names WindowServer's number for the
//  window's surface, and draws into the pictures that it gets here: two IOSurfaces, which it exchanges by itself at each frame. The kext passes
//  them on to WindowServer (V3DWindows.h). The methods' names and types are those of Apple's IOGPUMetalDevice and its drawable.
//

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import "BroadcomV3D71Device.h"

@interface BroadcomV3D71GLDrawable : NSObject

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device;

/// 0: `number` is attached, and what is below is of it. Else IOKit's error. The size is the window's, or with a fixed source the one given.
- (int)setDrawableSurface:(uint32_t)number mode:(uint64_t)mode colorDepthMode:(uint32_t)depth face:(uint32_t)face level:(uint32_t)level
                 volatile:(uint32_t)isVolatile fixedSource:(uint32_t)fixedSource scaleOptions:(uint32_t)options
              scaledWidth:(uint32_t)scaledWidth scaledHeight:(uint32_t)scaledHeight;
- (int)clearDrawable;

@property (readonly, nonatomic) uint32_t width, height, surfaceWidth, surfaceHeight;
@property (readonly, nonatomic) uint64_t windowMode;

/// The picture that is drawn (0) or shown (1). The same one each time, as long as the size is the same.
- (IOSurfaceRef)lookupIOSurfaceAtIndex:(uint64_t)index CF_RETURNS_RETAINED;

@end

@interface BroadcomV3D71Device (GLDrawable)

/// Nil if the kext has no windows for OpenGL: the program then has an error of OpenGL's, not a wrong picture.
- (id)newGLDrawable;
- (int)getSurfaceMode:(uint64_t *)mode width:(uint32_t *)width height:(uint32_t *)height forId:(uint32_t)number;

@end
