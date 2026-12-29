// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  desk.m
//
//  desk <plug-in bundle> <new folder> [<scene>...]: what Core Animation draws for a desktop whose picture changes a little: the jobs of the plug-in on this Mac, without
//  any GPU, for tools/loads.py. Each scene is a whole picture first and then a few that change only what moved, as WindowServer has them: with the update rectangle that
//  Core Animation says itself. <folder>/desk.txt says which jobs are of which picture. The scenes:
//      film        a film (opaque, 4:2:0, 10 bits) over the whole screen
//      smallfilm   a film of 1280 x 720, 8 bits, BT.709, over the whole screen, as browsers show most
//      filmwindow  the film of 10 bits in a window over a desktop
//      scroll      a page of opaque tiles that goes up in a window
//      move        a window with round corners and a shadow that goes over the desktop
//      opaquemove  a window without either
//      login       a picture that is blurred, a clock, a field with a caret that blinks
//  With the software GPU's library put into it (DYLD_INSERT_LIBRARIES=<soft.dylib>, V3DBUNDLE=<plug-in bundle>) its device draws, and each picture is written to
//  <folder>/<scene>-<number>.raw: those of a run with V3DLOADS=1 have to be the same.
//  DESKWIDTH, DESKHEIGHT: the screen (1920 x 1080). V3DBASE, V3DPATCH: as for tools/scenes.m.
//
#import <CoreVideo/CoreVideo.h>
#import <dlfcn.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end
@interface CAFilter : NSObject
+ (id)filterWithType:(NSString *)type;
@end

static id<MTLDevice> gDevice;
static NSString *gFolder;
static NSMutableString *gSaid;

static CGColorRef rgba(double r, double g, double b, double a)
{
    return CGColorCreateSRGB(r, g, b, a);
}

/// A picture without alpha or with it, whose pixels are not all the same
static CGImageRef picture(size_t width, size_t height, unsigned seed, BOOL opaque)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)(opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst) | kCGBitmapByteOrder32Little);
    for (unsigned k = 0; k < 40; k++) {
        CGContextSetRGBFillColor(c, (seed * 7 + k * 13) % 16 / 15.0, (seed * 3 + k * 5) % 16 / 15.0, (seed + k * 11) % 16 / 15.0, 1);
        CGContextFillRect(c, CGRectMake(0, k * height / 40, width - (opaque ? 0 : k * width / 60), height / 40 + 1));
    }
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return image;
}

static CALayer *layer(CGRect frame, id contents, BOOL opaque)
{
    CALayer *l = [CALayer layer];
    l.frame = frame;
    l.contents = contents;
    l.opaque = opaque;
    return l;
}

static IOSurfaceRef surface(size_t width, size_t height)
{
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfaceBytesPerElement: @4,
                                                                 (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    IOSurfaceLock(s, 0, NULL);
    static uint8_t seed;
    seed += 37; // each has another content, and other lines
    for (size_t y = 0; y < height; y++) {
        memset((uint8_t *)IOSurfaceGetBaseAddress(s) + y * IOSurfaceGetBytesPerRow(s), (int)((seed + y) & 0xff), IOSurfaceGetBytesPerRow(s));
    }
    IOSurfaceUnlock(s, 0, NULL);
    return s;
}

static CVPixelBufferRef film(size_t width, size_t height, int number, BOOL small)
{
    CVPixelBufferRef p = NULL;
    CVPixelBufferCreate(NULL, width, height, small ? '420v' : 'x420', (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &p);
    CVPixelBufferLockBaseAddress(p, 0);
    for (size_t plane = 0; plane < 2; plane++) {
        for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(p, plane); y++) {
            uint16_t *line = (uint16_t *)((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(p, plane) + y * CVPixelBufferGetBytesPerRowOfPlane(p, plane));
            for (size_t x = 0; x < width; x++) {
                const size_t brightness = 200 + (x / 8 + y / 4 + (size_t)number * 60) % 500;
                if (small) {
                    ((uint8_t *)line)[x] = (uint8_t)(brightness >> 2);
                } else {
                    line[x] = (uint16_t)(brightness << 6);
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(p, 0);
    if (small) {
        CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        return p;
    }
    // (as an HDR film has them: with these Core Animation takes the planes one by one; those of a small one only for WindowServer: V3DASWINDOWSERVER=1)
    CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVAttachmentMode_ShouldPropagate);
    return p;
}

static unsigned jobs(void)
{
    unsigned n = 0;
    while ([NSFileManager.defaultManager fileExistsAtPath:[gFolder stringByAppendingFormat:@"/job-%03u.txt", n]]) {
        n++;
    }
    return n;
}

/// One picture: `change` makes it another one than the last. `whole`: all of the screen is drawn
static void frame(CARenderer *renderer, id<MTLTexture> screen, NSString *name, int number, BOOL whole, void (^change)(void))
{
    const unsigned first = jobs();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    change();
    [CATransaction commit];
    [CATransaction flush];
    [renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
    const CGRect part = whole ? renderer.bounds : [renderer updateBounds];
    [renderer addUpdateRect:part];
    [renderer render];
    [renderer endFrame];
    [NSThread sleepForTimeInterval:0.3]; // the renderer commits on a queue of its own
    const unsigned end = jobs();
    [gSaid appendFormat:@"%@ %d %u %u %g %g %g %g\n", name, number, first, end, part.origin.x, part.origin.y, part.size.width, part.size.height];
    printf("%s %d: jobs %u to %u, %g x %g at %g, %g\n", name.UTF8String, number, first, end, part.size.width, part.size.height, part.origin.x, part.origin.y);
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "desk <plug-in bundle> <new folder> [<scene>...]\n");
            return 2;
        }
        gFolder = @(argv[2]);
        gSaid = [NSMutableString new];
        [NSFileManager.defaultManager createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:NULL];
        setenv("V3DLISTS", argv[2], 1);
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = (uint32_t)atoi(getenv("V3DPATCH") ?: "10"), .cores = 1, .slices = 4,
                                               .qpus = 12, .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        [[NSBundle bundleWithPath:@(argv[1])] load];
        gDevice = soft != NULL ? soft() : [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        if (soft == NULL) {
            [(id)gDevice _setAcceleratorService:nil];
            [(id)gDevice initLimits];
            [(id)gDevice initFeatureQueries];
            [(id)gDevice initWorkarounds];
        }
        if (gDevice == nil) {
            printf("desk: FAILED: no device\n");
            return 1;
        }
        const size_t w = (size_t)atoi(getenv("DESKWIDTH") ?: "1920"), h = (size_t)atoi(getenv("DESKHEIGHT") ?: "1080");
        NSMutableArray *scenes = [NSMutableArray array];
        for (int k = 3; k < argc; k++) {
            [scenes addObject:@(argv[k])];
        }
        for (NSString *name in scenes.count != 0 ? scenes : @[@"film", @"filmwindow", @"scroll", @"move", @"opaquemove", @"login"]) @autoreleasepool {
            IOSurfaceRef pixels = surface(w, h);
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            id<MTLTexture> screen = [gDevice newTextureWithDescriptor:t iosurface:pixels plane:0];
            CARenderer *renderer = [CARenderer rendererWithMTLTexture:screen options:nil];
            CALayer *root = [CALayer layer];
            root.frame = CGRectMake(0, 0, w, h);
            const BOOL small = [name isEqualToString:@"smallfilm"], whole = small || [name isEqualToString:@"film"];
            CALayer *desktop = layer(root.frame, (__bridge_transfer id)picture(w, h, 1, YES), YES), *moving = nil, *window = nil;
            if (!whole) {
                [root addSublayer:desktop];
                CALayer *bar = [CALayer layer];
                bar.frame = CGRectMake(0, h - 24, w, 24);
                bar.backgroundColor = rgba(1, 1, 1, 0.6);
                [root addSublayer:bar];
            }
            const CGRect middle = CGRectMake(floor(w * 0.16) + 3, floor(h * 0.12) + 5, floor(w * 0.6), floor(h * 0.7));
            NSMutableArray *frames = [NSMutableArray array];
            if (small || [name hasPrefix:@"film"]) {
                moving = layer(whole ? root.frame : middle, nil, YES);
                moving.contentsGravity = kCAGravityResize;
                [root addSublayer:moving];
                for (int k = 0; k < 4; k++) {
                    CVPixelBufferRef p = small ? film(1280, 720, k, YES) : film(1920, 1080, k, NO);
                    [frames addObject:(__bridge id)CVPixelBufferGetIOSurface(p)];
                }
            } else if ([name isEqualToString:@"scroll"]) {
                window = layer(middle, (__bridge_transfer id)picture(64, 64, 3, YES), YES);
                window.masksToBounds = YES;
                [root addSublayer:window];
                moving = [CALayer layer];
                moving.frame = CGRectMake(0, 0, middle.size.width, 4096);
                for (int y = 0; y < 8; y++) {
                    for (int x = 0; x * 512 < middle.size.width; x++) {
                        [moving addSublayer:layer(CGRectMake(x * 512, y * 512, 512, 512), (__bridge id)surface(512, 512), YES)];
                    }
                }
                [window addSublayer:moving];
            } else if ([name hasSuffix:@"move"]) {
                const BOOL plain = [name isEqualToString:@"opaquemove"];
                moving = layer(middle, (__bridge id)surface((size_t)middle.size.width, (size_t)middle.size.height), plain);
                if (!plain) {
                    moving.cornerRadius = 12;
                    moving.shadowOpacity = 0.4f;
                    moving.shadowRadius = 20;
                }
                [root addSublayer:moving];
            } else {
                CALayer *behind = [NSClassFromString(@"CABackdropLayer") layer]; // as a login window blurs its picture
                behind.frame = root.frame;
                id blur = [NSClassFromString(@"CAFilter") filterWithType:@"gaussianBlur"];
                [blur setValue:@30 forKey:@"inputRadius"];
                behind.filters = blur != nil ? @[blur] : nil;
                [root addSublayer:behind];
                CATextLayer *clock = [CATextLayer layer];
                clock.frame = CGRectMake(w / 2 - 300, h * 0.7, 600, 160);
                clock.string = @"23:59";
                clock.fontSize = 120;
                clock.alignmentMode = kCAAlignmentCenter;
                [root addSublayer:clock];
                CALayer *field = [CALayer layer];
                field.frame = CGRectMake(w / 2 - 110, h * 0.2, 220, 32);
                field.backgroundColor = rgba(1, 1, 1, 0.3);
                field.cornerRadius = 16;
                [root addSublayer:field];
                moving = [CALayer layer];
                moving.frame = CGRectMake(20, 8, 2, 16);
                moving.backgroundColor = rgba(1, 1, 1, 1);
                [field addSublayer:moving];
            }
            renderer.layer = root;
            renderer.bounds = root.bounds;
            for (int n = 0; n < 4; n++) {
                frame(renderer, screen, name, n, n == 0, ^{
                    if (frames.count != 0) {
                        moving.contents = frames[(NSUInteger)n];
                    } else if ([name isEqualToString:@"login"]) {
                        moving.hidden = n % 2 != 0;
                    } else if ([name isEqualToString:@"scroll"]) {
                        moving.position = CGPointMake(moving.position.x, moving.position.y - 27);
                    } else {
                        moving.position = CGPointMake(moving.position.x + 9 * (n != 0), moving.position.y + 7 * (n != 0));
                    }
                });
                if (soft != NULL) {
                    IOSurfaceLock(pixels, kIOSurfaceLockReadOnly, NULL);
                    [[NSData dataWithBytesNoCopy:IOSurfaceGetBaseAddress(pixels) length:IOSurfaceGetAllocSize(pixels) freeWhenDone:NO]
                        writeToFile:[gFolder stringByAppendingFormat:@"/%@-%d.raw", name, n] atomically:YES];
                    IOSurfaceUnlock(pixels, kIOSurfaceLockReadOnly, NULL);
                }
            }
        }
        [gSaid writeToFile:[gFolder stringByAppendingString:@"/desk.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    return 0;
}
