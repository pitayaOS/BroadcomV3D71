// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  glass.m
//
//  glass --system <out.raw>: AppKit's glass (NSGlassEffectView: Core Animation's backdrop layer with its glassBackground filter, and
//  its shapes) over coloured stripes, drawn by Core Animation into a texture of 320 x 200 with this Mac's GPU; the picture's
//  pixels (BGRA, line by line) into <out.raw>.
//  glass <plug-in bundle> <folder>: the same with the plug-in, without a kext: the jobs into <folder> (V3DLISTS), for
//  tools/gpu-linux.py on a Pi, and the GPU's address of the picture printed. tools/linux-gpu.sh glass does both and compares.
//
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <ptrauth.h>
#import <CoreImage/CoreImage.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
// GLASSSTEPS=<folder> with --system: every texture that Core Animation draws into on this Mac's GPU, recorded as its render passes
// begin, and saved after the first frame as <folder>/step-<n>-<width>x<height>-L<level>.raw, for setting beside the Pi's steps
static NSMutableArray *gDrawnInto;
static id (*gMakeEncoder)(id, SEL, MTLRenderPassDescriptor *);
static id recordingEncoder(id buffer, SEL selector, MTLRenderPassDescriptor *pass)
{
    if (pass.colorAttachments[0].texture != nil) {
        @synchronized(gDrawnInto) {
            [gDrawnInto addObject:@[pass.colorAttachments[0].texture, @(pass.colorAttachments[0].level)]];
        }
    }
    return gMakeEncoder(buffer, selector, pass);
}

static void saveSteps(id<MTLDevice> device, const char *folder)
{
    id<MTLCommandQueue> queue = [device newCommandQueue];
    int n = 0;
    for (NSArray *step in gDrawnInto) {
        id<MTLTexture> t = step[0];
        const NSUInteger level = [step[1] unsignedIntegerValue];
        const NSUInteger w = MAX(t.width >> level, 1u), h = MAX(t.height >> level, 1u);
        if (t.pixelFormat != MTLPixelFormatBGRA8Unorm && t.pixelFormat != MTLPixelFormatRGBA8Unorm) {
            printf("glass: step %d: format %lu, not saved\n", n++, (unsigned long)t.pixelFormat);
            continue;
        }
        id<MTLBuffer> out = [device newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> c = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit copyFromTexture:t sourceSlice:0 sourceLevel:level sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:out
            destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
        [blit endEncoding];
        [c commit];
        [c waitUntilCompleted];
        [[NSData dataWithBytes:out.contents length:w * h * 4] writeToFile:[NSString stringWithFormat:@"%s/step-%02d-%lux%lu-L%lu-f%lu.raw", folder, n++,
                                                                         (unsigned long)w, (unsigned long)h, (unsigned long)level, (unsigned long)t.pixelFormat]
                                                               atomically:YES];
    }
}

// GLASSLIKEOURS=1 with --system: the Mac's device answers supportsFamily: as the plug-in does for WindowServer (Metal's base class),
// so that Core Animation takes the way that it takes on the Pi, and the two pictures are of one recipe
static BOOL (*gOwnFamily)(id, SEL, MTLGPUFamily);
static BOOL familyLikeOurs(id device, SEL selector, MTLGPUFamily family)
{
    Dl_info info;
    if (dladdr(ptrauth_strip(__builtin_return_address(0), ptrauth_key_return_address), &info) != 0 && info.dli_fname != NULL
        && [@(info.dli_fname).lastPathComponent isEqual:@"Metal"]) {
        return gOwnFamily(device, selector, family); // Metal's look at a descriptor for this Mac's own driver, which ends the program at a format of 550
    }
    // what the plug-in answers WindowServer: Mac1, Common1 and Common2, and of Apple's GPUs Apple3 where Core Animation asks, as here
    return family == (MTLGPUFamily)2001 || family == MTLGPUFamilyCommon1 || family == MTLGPUFamilyCommon2 || family == MTLGPUFamilyApple3;
}

// GLASSSKIP=<part of a pipeline's label> with --system: the Mac's GPU leaves out the draws of those pipelines, as V3DSKIP has ours
static const char *gSkip;
static void logVertices(void);
static __thread BOOL gSkipping;
static void (*gSetPipeline)(id, SEL, id);
static void skippingSetPipeline(id encoder, SEL selector, id state)
{
    gSkipping = [[state label] containsString:@(gSkip)];
    if (getenv("GLASSSKIPLOG")) fprintf(stderr, "pipeline %s %s\n", [[state label] UTF8String] ?: "(none)", gSkipping ? "skipped" : "");
    gSetPipeline(encoder, selector, state);
}
static NSMutableDictionary<NSString *, NSValue *> *gDraws;
#define SKIPPING(name, params, args) \
    static void skip_##name params { \
        if (getenv("GLASSDRAWLOG") != NULL) { fprintf(stderr, "glass: draw %s %lu %lu %lu\n", #name, (unsigned long)a, (unsigned long)b, (unsigned long)c); if (gSkipping || strstr(#name, "d")) logVertices(); } \
        if (!gSkipping) ((void (*)params)[gDraws[@#name] pointerValue])args; }
SKIPPING(d3, (id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c), (e, s, a, b, c))
SKIPPING(d4, (id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, NSUInteger d), (e, s, a, b, c, d))
SKIPPING(i5, (id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, id d, NSUInteger f), (e, s, a, b, c, d, f))
SKIPPING(i6, (id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, id d, NSUInteger f, NSUInteger g), (e, s, a, b, c, d, f, g))

// GLASSDRAWLOG: how vertex buffers are bound, and the first vertices' places as the draw reads them
static id gVertexBuffer;
static NSUInteger gVertexOffset;
static void (*gSetVB)(id, SEL, id, NSUInteger, NSUInteger);
static void logSetVB(id e, SEL s, id buffer, NSUInteger offset, NSUInteger index)
{
    if (index == 1) { gVertexBuffer = buffer; gVertexOffset = offset; fprintf(stderr, "glass: setVertexBuffer %p offset %lu\n", (__bridge void *)buffer, (unsigned long)offset); }
    gSetVB(e, s, buffer, offset, index);
}
static void (*gSetVBO)(id, SEL, NSUInteger, NSUInteger);
static void logSetVBO(id e, SEL s, NSUInteger offset, NSUInteger index)
{
    if (index == 1) { gVertexOffset = offset; fprintf(stderr, "glass: setVertexBufferOffset %lu\n", (unsigned long)offset); }
    gSetVBO(e, s, offset, index);
}
static void (*gSetVBytes)(id, SEL, const void *, NSUInteger, NSUInteger);
static void logSetVBytes(id e, SEL s, const void *bytes, NSUInteger length, NSUInteger index)
{
    if (index == 1) { gVertexBuffer = nil; fprintf(stderr, "glass: setVertexBytes %lu bytes\n", (unsigned long)length); }
    gSetVBytes(e, s, bytes, length, index);
}
static void logVertices(void)
{
    if (gVertexBuffer == nil) return;
    const float *f = (const float *)((const uint8_t *)[(id<MTLBuffer>)gVertexBuffer contents] + gVertexOffset);
    fprintf(stderr, "glass:   vertices:");
    for (int k = 0; k < 24; k++) fprintf(stderr, " (%.1f,%.1f)", f[12 * k], f[12 * k + 1]);
    fprintf(stderr, "\n");
}

static void skipDraws(id<MTLDevice> device)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:4 height:4 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> c = [[device newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    Class encoder = [(id)e class];
    [e endEncoding];
    gDraws = [NSMutableDictionary dictionary];
    gSetVB = (void (*)(id, SEL, id, NSUInteger, NSUInteger))method_setImplementation(class_getInstanceMethod(encoder, @selector(setVertexBuffer:offset:atIndex:)), (IMP)logSetVB);
    gSetVBO = (void (*)(id, SEL, NSUInteger, NSUInteger))method_setImplementation(class_getInstanceMethod(encoder, @selector(setVertexBufferOffset:atIndex:)), (IMP)logSetVBO);
    gSetVBytes = (void (*)(id, SEL, const void *, NSUInteger, NSUInteger))method_setImplementation(class_getInstanceMethod(encoder, @selector(setVertexBytes:length:atIndex:)), (IMP)logSetVBytes);
    gSetPipeline = (void (*)(id, SEL, id))method_setImplementation(class_getInstanceMethod(encoder, @selector(setRenderPipelineState:)),
                                                                   (IMP)skippingSetPipeline);
    const struct { SEL selector; IMP replacement; NSString *name; } draws[] = {
        {@selector(drawPrimitives:vertexStart:vertexCount:), (IMP)skip_d3, @"d3"},
        {@selector(drawPrimitives:vertexStart:vertexCount:instanceCount:), (IMP)skip_d4, @"d4"},
        {@selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:), (IMP)skip_i5, @"i5"},
        {@selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:), (IMP)skip_i6, @"i6"},
    };
    for (size_t k = 0; k < sizeof(draws) / sizeof(draws[0]); k++) {
        Method m = class_getInstanceMethod(encoder, draws[k].selector);
        if (m != NULL) {
            gDraws[draws[k].name] = [NSValue valueWithPointer:(void *)method_setImplementation(m, draws[k].replacement)];
        }
    }
}


// The scenes, GLASSSCENE=<name>: what Core Animation draws on a desktop, each over the same stripes, 320 x 200, nothing that moves
static const char *kScenes = "glass visualeffect shadow corners gradient text image blend transform shape mask filters controls spinner formats turning xrsurfaces";

static CGColorRef rgba(double r, double g, double b, double a)
{
    return CGColorCreateGenericRGB(r, g, b, a);
}

/// A picture of its own: rings and a checkerboard, with sharp edges that scaling shows
static CGImageRef picture(size_t side)
{
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, side, side, 8, side * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    for (size_t y = 0; y < side; y++) {
        for (size_t x = 0; x < side; x++) {
            const double dx = (double)x - side / 2.0, dy = (double)y - side / 2.0;
            const int ring = (int)(sqrt(dx * dx + dy * dy) / (side / 16.0)) & 1, check = (int)((x / (side / 8)) + (y / (side / 8))) & 1;
            CGContextSetRGBFillColor(c, ring ? 0.9 : 0.1, check ? 0.8 : 0.2, (x * 255 / side) / 255.0, 1);
            CGContextFillRect(c, CGRectMake(x, y, 1, 1));
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return image;
}

/// The same picture with another kind of pixels: what a program hands Core Animation as it is, and Core Animation the GPU
static CGImageRef pictureOf(size_t side, CFStringRef space, size_t bits, uint32_t info)
{
    CGColorSpaceRef colours = space != NULL ? CGColorSpaceCreateWithName(space) : NULL;
    CGContextRef c = CGBitmapContextCreate(NULL, side, side, bits, 0, colours, (CGBitmapInfo)info);
    if (c == NULL) {
        fprintf(stderr, "glass: no picture of %zu bits, info %#x\n", bits, info);
        return NULL;
    }
    const CGRect all = CGRectMake(0, 0, side, side);
    CGContextClipToRect(c, CGRectInset(all, 4, 4));
    CGContextDrawImage(c, all, picture(side));
    CGContextSetRGBFillColor(c, 1, 1, 1, 0.5);
    CGContextFillEllipseInRect(c, CGRectInset(all, side / 4.0, side / 4.0));
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(colours);
    return image;
}

static CALayer *box(CGRect frame, CGColorRef colour)
{
    CALayer *l = [CALayer layer];
    l.frame = frame;
    l.backgroundColor = colour;
    return l;
}

/// CoreUI's strip of 24 pictures for a turning wheel, on a layer that stands still at one of them. (AppKit's own view does not stay
/// stopped, and two GPUs would draw it at different moments.)
static NSMutableArray<CALayer *> *gWheels; // all of them, for the scene "turning"
static CALayer *wheel(NSAppearanceName look, NSControlSize size, unsigned at, CGRect frame)
{
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 64, 64) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.appearance = [NSAppearance appearanceNamed:look];
    NSProgressIndicator *view = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)];
    view.style = NSProgressIndicatorStyleSpinning;
    view.controlSize = size;
    view.wantsLayer = YES;
    window.contentView = view;
    [view startAnimation:nil];
    [view layoutSubtreeIfNeeded];
    [window displayIfNeeded];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; // (only then has the layer its strip)
    CALayer *turning = view.layer.sublayers.firstObject, *still = [CALayer layer];
    if (turning.contents == nil) {
        fprintf(stderr, "glass: AppKit draws its wheel in another way here\n");
    }
    still.frame = frame;
    still.contents = turning.contents;
    still.contentsScale = turning.contentsScale;
    still.contentsGravity = turning.contentsGravity;
    still.contentsRect = CGRectMake(at % 24 / 24.0, 0, 1 / 24.0, 1);
    [view stopAnimation:nil];
    gWheels = gWheels ?: [NSMutableArray array];
    [gWheels addObject:still];
    return still;
}

/// A surface of a kind for more colours than sRGB's: w30r and w40a, as a CAMetalLayer with the formats 554 and 552 has them, and b3a8 (550), as RenderBox's widgets.
/// Orange without alpha, or where there is one (w40a, b3a8) half there.
static IOSurfaceRef wideSurface(uint32_t kind, size_t side)
{
    const size_t bytes = kind == 'w40a' ? 8 : 4;
    NSMutableDictionary *d = [@{(id)kIOSurfaceWidth : @(side), (id)kIOSurfaceHeight : @(side), (id)kIOSurfacePixelFormat : @(kind)} mutableCopy];
    if (kind == 'b3a8') {
        d[(id)kIOSurfaceAllocSize] = @(side * side * 5);
        d[(id)kIOSurfacePlaneInfo] = @[
            @{(id)kIOSurfacePlaneWidth : @(side), (id)kIOSurfacePlaneHeight : @(side), (id)kIOSurfacePlaneBytesPerElement : @4, (id)kIOSurfacePlaneBytesPerRow : @(side * 4),
              (id)kIOSurfacePlaneOffset : @0, (id)kIOSurfacePlaneSize : @(side * side * 4)},
            @{(id)kIOSurfacePlaneWidth : @(side), (id)kIOSurfacePlaneHeight : @(side), (id)kIOSurfacePlaneBytesPerElement : @1, (id)kIOSurfacePlaneBytesPerRow : @(side),
              (id)kIOSurfacePlaneOffset : @(side * side * 4), (id)kIOSurfacePlaneSize : @(side * side)}];
    } else {
        d[(id)kIOSurfaceBytesPerElement] = @(bytes);
        d[(id)kIOSurfaceBytesPerRow] = @(side * bytes);
    }
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)d);
    IOSurfaceLock(surface, 0, NULL);
    uint32_t (^ten)(double) = ^uint32_t(double v) { return (uint32_t)(v * 510 + 384); }; // ten bits from -0.75 to 1.25
    const double there = kind == 'w30r' ? 1 : 0.5;
    const uint32_t r = ten(1 * there), g = ten(0.5 * there), b = ten(0);
    for (size_t i = 0; i < side * side; i++) {
        if (kind == 'w40a') {
            ((uint64_t *)IOSurfaceGetBaseAddress(surface))[i] = (uint64_t)b << 6 | (uint64_t)g << 22 | (uint64_t)r << 38 | (uint64_t)ten(there) << 54;
        } else {
            ((uint32_t *)(kind == 'b3a8' ? IOSurfaceGetBaseAddressOfPlane(surface, 0) : IOSurfaceGetBaseAddress(surface)))[i] = r << 20 | g << 10 | b;
        }
    }
    if (kind == 'b3a8') {
        memset(IOSurfaceGetBaseAddressOfPlane(surface, 1), 128, side * side);
    }
    IOSurfaceUnlock(surface, 0, NULL);
    return surface;
}

static BOOL buildScene(const char *name, NSView *root)
{
    // a background of stripes, for what is over it to bend, blur and blend
    CALayer *bg = [CALayer layer];
    bg.frame = root.bounds;
    for (int i = 0; i < 16; i++) {
        [bg addSublayer:box(CGRectMake(i * 20, 0, 10, 200), rgba(i % 3 == 0, i % 3 == 1, i % 3 == 2, 1))];
    }
    [root.layer addSublayer:bg];
    CALayer *top = root.layer;
    if (strcmp(name, "glass") == 0) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(60, 40, 200, 120)];
        glass.cornerRadius = 24;
        [root addSubview:glass];
    } else if (strcmp(name, "visualeffect") == 0) {
        // the blur and vibrancy of menus, sidebars and heads-up windows, within the window
        const NSVisualEffectMaterial materials[] = {NSVisualEffectMaterialMenu, NSVisualEffectMaterialSidebar, NSVisualEffectMaterialHUDWindow};
        for (int k = 0; k < 3; k++) {
            NSVisualEffectView *v = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(10 + k * 105, 30, 95, 140)];
            v.material = materials[k];
            v.blendingMode = NSVisualEffectBlendingModeWithinWindow;
            v.state = NSVisualEffectStateActive;
            NSTextField *label = [NSTextField labelWithString:@"Vibrant"];
            label.frame = NSMakeRect(10, 60, 75, 20);
            label.textColor = NSColor.secondaryLabelColor;
            [v addSubview:label];
            [root addSubview:v];
        }
    } else if (strcmp(name, "shadow") == 0) {
        CALayer *a = box(CGRectMake(30, 50, 110, 100), rgba(1, 1, 1, 1));
        a.cornerRadius = 12;
        a.shadowOpacity = 0.8f;
        a.shadowRadius = 14;
        a.shadowOffset = CGSizeMake(4, -6);
        [top addSublayer:a];
        CALayer *b = box(CGRectMake(180, 50, 110, 100), rgba(0.9, 0.9, 0.2, 1));
        b.shadowOpacity = 1;
        b.shadowRadius = 3;
        b.shadowColor = rgba(0, 0, 0.5, 1);
        b.shadowPath = CGPathCreateWithEllipseInRect(CGRectMake(-10, -10, 130, 120), NULL);
        [top addSublayer:b];
    } else if (strcmp(name, "corners") == 0) {
        CALayer *a = box(CGRectMake(20, 30, 120, 140), rgba(0.95, 0.95, 0.95, 1));
        a.cornerRadius = 30;
        a.cornerCurve = kCACornerCurveContinuous;
        a.borderWidth = 3;
        a.borderColor = rgba(0.2, 0.3, 0.9, 1);
        [top addSublayer:a];
        CALayer *b = [CALayer layer];
        b.frame = CGRectMake(170, 30, 130, 140);
        b.contents = (__bridge id)picture(128);
        b.cornerRadius = 40;
        b.masksToBounds = YES;
        b.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMaxYCorner;
        [top addSublayer:b];
    } else if (strcmp(name, "gradient") == 0) {
        NSArray *colours = @[(__bridge id)rgba(1, 0, 0, 1), (__bridge id)rgba(0, 1, 0, 0.5), (__bridge id)rgba(0, 0, 1, 1)];
        NSString *types[] = {kCAGradientLayerAxial, kCAGradientLayerRadial, kCAGradientLayerConic};
        for (int k = 0; k < 3; k++) {
            CAGradientLayer *g = [CAGradientLayer layer];
            g.frame = CGRectMake(10 + k * 105, 40, 95, 120);
            g.type = types[k];
            g.colors = colours;
            g.startPoint = k == 0 ? CGPointMake(0, 0) : CGPointMake(0.5, 0.5);
            g.endPoint = CGPointMake(1, 1);
            [top addSublayer:g];
        }
    } else if (strcmp(name, "text") == 0) {
        NSTextField *big = [NSTextField labelWithString:@"Broadcom V3D 7.1"];
        big.font = [NSFont systemFontOfSize:26 weight:NSFontWeightBold];
        big.frame = NSMakeRect(10, 140, 300, 40);
        big.drawsBackground = YES;
        big.backgroundColor = NSColor.whiteColor;
        [root addSubview:big];
        NSTextField *small = [NSTextField wrappingLabelWithString:@"The quick brown fox jumps over the lazy dog. 0123456789"];
        small.font = [NSFont systemFontOfSize:11];
        small.frame = NSMakeRect(10, 70, 300, 50);
        [root addSubview:small];
        CATextLayer *t = [CATextLayer layer];
        t.frame = CGRectMake(10, 10, 300, 40);
        t.string = @"CATextLayer, 18 points";
        t.fontSize = 18;
        t.foregroundColor = rgba(1, 1, 0.6, 1);
        t.contentsScale = 1;
        [top addSublayer:t];
    } else if (strcmp(name, "image") == 0) {
        // a picture of 256 drawn smaller and larger, with each filter
        CGImageRef image = picture(256);
        NSString *filters[] = {kCAFilterNearest, kCAFilterLinear, kCAFilterTrilinear};
        for (int k = 0; k < 3; k++) {
            CALayer *small = [CALayer layer];
            small.frame = CGRectMake(10 + k * 70, 120, 57, 57);
            small.contents = (__bridge id)image;
            small.minificationFilter = filters[k];
            [top addSublayer:small];
            CALayer *large = [CALayer layer];
            large.frame = CGRectMake(10 + k * 70, 10, 60, 100);
            large.contents = (__bridge id)image;
            large.contentsRect = CGRectMake(0.45, 0.45, 0.06, 0.1);
            large.magnificationFilter = k == 0 ? kCAFilterNearest : kCAFilterLinear;
            [top addSublayer:large];
        }
    } else if (strcmp(name, "blend") == 0) {
        NSString *modes[] = {@"multiplyBlendMode", @"screenBlendMode", @"overlayBlendMode", @"softLightBlendMode", @"differenceBlendMode",
                             @"colorDodgeBlendMode", @"luminosityBlendMode", @"plusL"};
        for (int k = 0; k < 8; k++) {
            CALayer *l = box(CGRectMake(5 + (k % 4) * 78, 105 - (k / 4) * 90, 70, 80), rgba(0.8, 0.5, 0.3, 0.8));
            l.compositingFilter = modes[k];
            [top addSublayer:l];
        }
        // a group: two overlapping halves seen through as one
        CALayer *group = [CALayer layer];
        group.frame = CGRectMake(100, 60, 120, 80);
        group.opacity = 0.5f;
        group.allowsGroupOpacity = YES;
        [group addSublayer:box(CGRectMake(0, 0, 80, 80), rgba(1, 1, 1, 1))];
        [group addSublayer:box(CGRectMake(40, 0, 80, 80), rgba(0, 0, 0, 1))];
        [top addSublayer:group];
    } else if (strcmp(name, "transform") == 0) {
        CALayer *l = [CALayer layer];
        l.frame = CGRectMake(80, 30, 160, 140);
        l.contents = (__bridge id)picture(256);
        l.minificationFilter = kCAFilterTrilinear;
        CATransform3D t = CATransform3DIdentity;
        t.m34 = -1.0 / 300;
        t = CATransform3DRotate(t, 0.9, 0.3, 1, 0);
        l.transform = t;
        l.doubleSided = YES;
        [top addSublayer:l];
        CALayer *flat = box(CGRectMake(10, 10, 50, 30), rgba(1, 1, 1, 1));
        flat.affineTransform = CGAffineTransformMakeRotation(0.4);
        [top addSublayer:flat];
    } else if (strcmp(name, "shape") == 0) {
        CAShapeLayer *a = [CAShapeLayer layer];
        CGMutablePathRef path = CGPathCreateMutable();
        CGPathMoveToPoint(path, NULL, 20, 20);
        CGPathAddCurveToPoint(path, NULL, 80, 190, 160, -20, 300, 170);
        CGPathAddArc(path, NULL, 160, 100, 60, 0, 4, false);
        a.path = path;
        a.fillColor = rgba(0.2, 0.8, 0.9, 0.6);
        a.strokeColor = rgba(1, 1, 1, 1);
        a.lineWidth = 5;
        a.lineDashPattern = @[@14, @6];
        a.lineJoin = kCALineJoinRound;
        a.frame = root.bounds;
        [top addSublayer:a];
    } else if (strcmp(name, "mask") == 0) {
        CALayer *l = [CALayer layer];
        l.frame = CGRectMake(40, 20, 240, 160);
        l.contents = (__bridge id)picture(256);
        CAGradientLayer *m = [CAGradientLayer layer];
        m.frame = l.bounds;
        m.type = kCAGradientLayerRadial;
        m.colors = @[(__bridge id)rgba(0, 0, 0, 1), (__bridge id)rgba(0, 0, 0, 0)];
        m.startPoint = CGPointMake(0.5, 0.5);
        m.endPoint = CGPointMake(1, 1);
        l.mask = m;
        [top addSublayer:l];
    } else if (strcmp(name, "filters") == 0) {
        // Core Image's filters on layers, and a blur of what is behind one
        root.layerUsesCoreImageFilters = YES;
        CALayer *a = [CALayer layer];
        a.frame = CGRectMake(10, 30, 140, 140);
        a.contents = (__bridge id)picture(256);
        CIFilter *blur = [CIFilter filterWithName:@"CIGaussianBlur"];
        [blur setValue:@4 forKey:kCIInputRadiusKey];
        CIFilter *colours = [CIFilter filterWithName:@"CIColorControls"];
        [colours setValue:@1.8 forKey:kCIInputSaturationKey];
        [colours setValue:@0.1 forKey:kCIInputBrightnessKey];
        a.filters = @[blur, colours];
        [top addSublayer:a];
        CALayer *b = box(CGRectMake(170, 30, 140, 140), rgba(1, 1, 1, 0.2));
        CIFilter *behind = [CIFilter filterWithName:@"CIGaussianBlur"];
        [behind setValue:@6 forKey:kCIInputRadiusKey];
        b.backgroundFilters = @[behind];
        b.masksToBounds = YES;
        [top addSublayer:b];
    } else if (strcmp(name, "controls") == 0) {
        NSButton *button = [NSButton buttonWithTitle:@"Button" target:nil action:nil];
        button.frame = NSMakeRect(10, 150, 100, 32);
        [root addSubview:button];
        NSButton *check = [NSButton checkboxWithTitle:@"Check" target:nil action:nil];
        check.state = NSControlStateValueOn;
        check.frame = NSMakeRect(130, 155, 90, 20);
        [root addSubview:check];
        NSSlider *slider = [NSSlider sliderWithValue:0.6 minValue:0 maxValue:1 target:nil action:nil];
        slider.frame = NSMakeRect(10, 110, 200, 24);
        [root addSubview:slider];
        NSSegmentedControl *segments = [NSSegmentedControl segmentedControlWithLabels:@[@"One", @"Two", @"Three"]
                                                                         trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:nil];
        segments.selectedSegment = 1;
        segments.frame = NSMakeRect(10, 70, 220, 28);
        [root addSubview:segments];
        NSSwitch *toggle = [[NSSwitch alloc] initWithFrame:NSMakeRect(240, 70, 60, 28)];
        toggle.state = NSControlStateValueOn;
        [root addSubview:toggle];
        NSTextField *field = [NSTextField textFieldWithString:@"Text field"];
        field.frame = NSMakeRect(10, 25, 200, 24);
        [root addSubview:field];
    } else if (strcmp(name, "spinner") == 0 || strcmp(name, "turning") == 0) {
        // The turning wheel: CoreUI's strip of 24 pictures, for some sizes with grey and alpha alone, of which the layer shows one. The
        // login window has it on a round effect view of 24 points (LUI2SpinnerViewController).
        NSString *looks[] = {NSAppearanceNameAqua, NSAppearanceNameDarkAqua, NSAppearanceNameVibrantDark};
        const NSControlSize sizes[] = {NSControlSizeMini, NSControlSizeSmall, NSControlSizeRegular, NSControlSizeLarge};
        for (unsigned k = 0; k < 12; k++) {
            [top addSublayer:wheel(looks[k / 4], sizes[k % 4], 5 * k, CGRectMake(12 + k % 4 * 40, 20 + k / 4 * 60, 32, 32))];
        }
        CALayer *blue = box(CGRectMake(176, 0, 144, 100), rgba(0.1, 0.3, 0.9, 1));
        blue.cornerRadius = 0;
        [top addSublayer:blue];
        const int across[] = {24, 24, 16, 32, 40, 24, 24, 17, 31, 48};
        for (int k = 0; k < 10; k++) {
            NSVisualEffectView *behind = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(180 + k % 5 * 27, 20 + k / 5 * 90 + k % 2 * 30, across[k], across[k])];
            behind.appearance = [NSAppearance appearanceNamed:NSAppearanceNameVibrantDark];
            behind.material = (NSVisualEffectMaterial)27;
            behind.blendingMode = NSVisualEffectBlendingModeWithinWindow;
            behind.state = NSVisualEffectStateActive;
            behind.wantsLayer = YES;
            behind.layer.masksToBounds = YES;
            behind.layer.cornerRadius = across[k] / 2.0;
            [root addSubview:behind];
            CALayer *turning = wheel(NSAppearanceNameVibrantDark, NSControlSizeSmall, 13 + (unsigned)k, CGRectInset(CGRectMake(0, 0, across[k], across[k]), 4, 4));
            turning.zPosition = 1;
            turning.compositingFilter = @"plusL";
            [behind.layer addSublayer:turning];
        }
    } else if (strcmp(name, "formats") == 0) {
        const uint32_t last = kCGImageAlphaPremultipliedLast, first = kCGImageAlphaPremultipliedFirst, none = kCGImageAlphaNone;
        const CFStringRef sRGB = kCGColorSpaceSRGB, grey = kCGColorSpaceGenericGrayGamma2_2;
        CGImageRef pictures[] = {
            pictureOf(64, grey, 8, none), pictureOf(64, grey, 8, last), pictureOf(64, NULL, 8, kCGImageAlphaOnly), pictureOf(64, grey, 16, none | kCGBitmapByteOrder16Little),
            pictureOf(64, sRGB, 8, last), pictureOf(64, sRGB, 8, first), pictureOf(64, sRGB, 8, kCGImageAlphaNoneSkipLast),
            pictureOf(64, sRGB, 8, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little), pictureOf(64, sRGB, 5, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder16Little),
            pictureOf(64, sRGB, 16, last | kCGBitmapByteOrder16Little), pictureOf(64, kCGColorSpaceExtendedLinearSRGB, 16, last | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little),
            pictureOf(64, kCGColorSpaceExtendedLinearSRGB, 32, last | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little), pictureOf(64, kCGColorSpaceDisplayP3, 8, last),
            pictureOf(64, sRGB, 10, kCGImageAlphaPremultipliedFirst | kCGImagePixelFormatRGBCIF10 | kCGBitmapByteOrder32Little), pictureOf(64, grey, 32, none | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little)};
        for (size_t k = 0; k < sizeof(pictures) / sizeof(pictures[0]); k++) {
            CALayer *l = [CALayer layer];
            l.frame = CGRectMake(4 + k % 5 * 63, 6 + k / 5 * 65, 58, 58);
            l.contents = (__bridge id)pictures[k];
            l.backgroundColor = k % 2 ? rgba(1, 1, 1, 0.3) : NULL;
            [top addSublayer:l];
        }
    } else if (strcmp(name, "xrsurfaces") == 0) {
        // Which of the kinds that a program's layers may have for more colours WindowServer would show, on a device that answers as this one does:
        // with GLASSLIKEOURS=1 only the third, whatever GLASSXR says (Core Animation takes w30r and w40a from Apple2 on, b3a8 from Apple3 on)
        const uint32_t kinds[] = {'w30r', 'w40a', 'b3a8'};
        for (int k = 0; k < 3; k++) {
            CALayer *l = [CALayer layer];
            l.frame = CGRectMake(10 + k * 105, 50, 90, 100);
            l.contents = (__bridge_transfer id)wideSurface(kinds[k], 64);
            [top addSublayer:l];
        }
    } else {
        return NO;
    }
    return YES;
}

void instrumentObjcMessageSends(BOOL);

// GLASSFRAGMENT=<a .metallib>: on either device, a pipeline whose fragment function has a name that the library has gets the
// library's function of that name instead (functions of one's own, for finding where two GPUs part)
static id<MTLLibrary> gReplacements;
static MTLRenderPipelineDescriptor *replaced(MTLRenderPipelineDescriptor *descriptor)
{
    if (getenv("GLASSBLEND") != NULL) {
        MTLRenderPipelineColorAttachmentDescriptor *a = descriptor.colorAttachments[0];
        fprintf(stderr, "glass: %s: blending %d rgb %lu src %lu dst %lu, alpha %lu src %lu dst %lu, mask %lx, format %lu, samples %lu\n",
                descriptor.label.UTF8String, a.blendingEnabled, (unsigned long)a.rgbBlendOperation, (unsigned long)a.sourceRGBBlendFactor,
                (unsigned long)a.destinationRGBBlendFactor, (unsigned long)a.alphaBlendOperation, (unsigned long)a.sourceAlphaBlendFactor,
                (unsigned long)a.destinationAlphaBlendFactor, (unsigned long)a.writeMask, (unsigned long)a.pixelFormat,
                (unsigned long)descriptor.rasterSampleCount);
    }
    NSString *name = descriptor.fragmentFunction.name;
    if (gReplacements == nil || name == nil || ![gReplacements.functionNames containsObject:name]) {
        return descriptor;
    }
    MTLRenderPipelineDescriptor *copy = [descriptor copy];
    copy.fragmentFunction = [gReplacements newFunctionWithName:name];
    fprintf(stderr, "glass: %s replaced\n", name.UTF8String);
    return copy;
}
static id (*gMake2)(id, SEL, MTLRenderPipelineDescriptor *, NSError **);
static id make2(id device, SEL selector, MTLRenderPipelineDescriptor *descriptor, NSError **error)
{
    return gMake2(device, selector, replaced(descriptor), error);
}
static id (*gMake4)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id *, NSError **);
static id make4(id device, SEL selector, MTLRenderPipelineDescriptor *descriptor, MTLPipelineOption options, id *reflection, NSError **error)
{
    return gMake4(device, selector, replaced(descriptor), options, reflection, error);
}
static void replaceFragments(id<MTLDevice> device, const char *path)
{
    NSError *error = nil;
    gReplacements = [device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:&error];
    if (gReplacements == nil) {
        fprintf(stderr, "glass: %s: %s\n", path, error.description.UTF8String);
        exit(1);
    }
    Class c = [(id)device class];
    gMake2 = (id (*)(id, SEL, MTLRenderPipelineDescriptor *, NSError **))method_setImplementation(
        class_getInstanceMethod(c, @selector(newRenderPipelineStateWithDescriptor:error:)), (IMP)make2);
    gMake4 = (id (*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id *, NSError **))method_setImplementation(
        class_getInstanceMethod(c, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:)), (IMP)make4);
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 3) {
        fprintf(stderr, "glass --system <out.raw>, or glass <plug-in bundle> <folder>\n");
        return 2;
    }
    [NSApplication sharedApplication];
    const BOOL system = strcmp(argv[1], "--system") == 0;
    id<MTLDevice> device = nil;
    if (system) {
        device = MTLCreateSystemDefaultDevice();
    } else {
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        [bundle load];
        const uint32_t patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 7;
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        setenv("V3DLISTS", argv[2], 1);
        setenv("V3DASWINDOWSERVER", "1", 1);
        // the jobs said to be done, as a GPU would have them: what fails, Core Image leaves out
        setenv("V3DPRETEND", "1", 1);
        device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)device _setAcceleratorService:nil];
        [(id)device initLimits];
        [(id)device initFeatureQueries];
        [(id)device initWorkarounds];
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:320 height:200 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [device newTextureWithDescriptor:d];
    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 200)];
    root.wantsLayer = YES;
    const char *scene = getenv("GLASSSCENE") != NULL && *getenv("GLASSSCENE") != 0 ? getenv("GLASSSCENE") : "glass";
    if (!buildScene(scene, root)) {
        fprintf(stderr, "glass: no scene %s; the scenes: %s\n", scene, kScenes);
        return 2;
    }
    NSWindow *window = [[NSWindow alloc] initWithContentRect:root.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.contentView = root;
    [root layoutSubtreeIfNeeded]; [root displayIfNeeded]; [window displayIfNeeded];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
    CALayer *tree = root.layer;
    window.contentView = [[NSView alloc] initWithFrame:root.frame]; // the layers out of the window's context, for the renderer
    [tree removeFromSuperlayer];
    [CATransaction flush];
    if (system && getenv("GLASSLIKEOURS") != NULL) {
        gOwnFamily = (BOOL (*)(id, SEL, MTLGPUFamily))class_getMethodImplementation([(id)device class], @selector(supportsFamily:));
        if (!class_addMethod([(id)device class], @selector(supportsFamily:), (IMP)familyLikeOurs, "B24@0:8q16")) {
            method_setImplementation(class_getInstanceMethod([(id)device class], @selector(supportsFamily:)), (IMP)familyLikeOurs);
        }
        // and Core Animation's other questions: the plug-in's answers
        const BOOL xr = getenv("GLASSXR") != NULL && atoi(getenv("GLASSXR")) != 0; // GLASSXR=1: what a YES to that question would change
        const struct { const char *name; BOOL answer; } answers[] = {
            // (not supportsBufferlessClientStorageTexture, which the plug-in answers YES: Core Animation then uploads pictures through
            // a method that Apple's GPUs have not; it changes how a picture's bytes come to the GPU, not what is drawn)
            {"supportsExtendedXR10Formats", xr}, {"supportsLossyCompression", NO},
            {"supportsMemorylessRenderTargets", YES}, {"supportsNativeHardwareFP16", NO}, {"supportsRasterOrderGroups", NO},
            {"supportsSIMDReduction", YES}, {"supportsSIMDShuffleAndFill", NO}, {"supportsTileShaders", NO},
            {"supportsYCBCRFormats12", NO}, {"supportsYCBCRPackedFormats12", NO},
        };
        for (size_t k = 0; k < sizeof(answers) / sizeof(answers[0]); k++) {
            const BOOL answer = answers[k].answer;
            IMP imp = imp_implementationWithBlock(^BOOL(id self) { return answer; });
            SEL selector = sel_registerName(answers[k].name);
            if (!class_addMethod([(id)device class], selector, imp, "B16@0:8")) {
                method_setImplementation(class_getInstanceMethod([(id)device class], selector), imp);
            }
        }
        printf("glass: the Mac's device answers Apple7 %d, Mac2 %d, Common3 %d\n", [device supportsFamily:MTLGPUFamilyApple7],
               [device supportsFamily:MTLGPUFamilyMac2], [device supportsFamily:MTLGPUFamilyCommon3]);
    }
    if (getenv("GLASSFRAGMENT") != NULL && *getenv("GLASSFRAGMENT") != 0) {
        replaceFragments(device, getenv("GLASSFRAGMENT"));
    }
    gSkip = system ? getenv("GLASSSKIP") : NULL;
    if (gSkip != NULL && *gSkip != 0) {
        skipDraws(device);
    }
    const char *steps = system ? getenv("GLASSSTEPS") : NULL;
    if (steps != NULL) {
        // the class of the GPU's command buffers, as Metal makes them
        id<MTLCommandBuffer> probe = [[device newCommandQueue] commandBuffer];
        Method m = class_getInstanceMethod([(id)probe class], @selector(renderCommandEncoderWithDescriptor:));
        gDrawnInto = [NSMutableArray array];
        gMakeEncoder = (id (*)(id, SEL, MTLRenderPassDescriptor *))method_setImplementation(m, (IMP)recordingEncoder);
    }
    if (getenv("GLASSMESSAGES") != NULL) {
        instrumentObjcMessageSends(YES); // every message from here on into /tmp/msgSends-<pid>
    }
    CARenderer *r = [CARenderer rendererWithMTLTexture:target options:nil];
    r.layer = tree; r.bounds = root.bounds; [CATransaction flush];
    // "turning": as WindowServer draws, which adds nothing to what has changed: after the first picture a third of the wheels turn on
    // for each, and Core Animation draws what lies there anew and keeps the rest
    const BOOL turning = strcmp(scene, "turning") == 0;
    for (int f = 0; f < (turning ? 10 : 3); f++) {
        for (NSUInteger k = 0; turning && f > 0 && k < gWheels.count; k++) {
            if (k % 3 == (NSUInteger)f % 3) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                gWheels[k].contentsRect = CGRectMake((int)(gWheels[k].contentsRect.origin.x * 24 + 5.5) % 24 / 24.0, 0, 1 / 24.0, 1);
                [CATransaction commit];
            }
        }
        [CATransaction flush];
        [r beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
        if (!turning || f == 0) {
            [r addUpdateRect:r.bounds];
        }
        [r render]; [r endFrame];
        if (f == 0 && steps != NULL) {
            id<MTLCommandBuffer> c = [[device newCommandQueue] commandBuffer]; [c commit]; [c waitUntilCompleted]; [NSThread sleepForTimeInterval:0.5];
            saveSteps(device, steps);
        }
    }
    id<MTLCommandBuffer> c = [[device newCommandQueue] commandBuffer]; [c commit]; [c waitUntilCompleted]; [NSThread sleepForTimeInterval:0.5];
    NSMutableData *px = [NSMutableData dataWithLength:320 * 200 * 4];
    [target getBytes:px.mutableBytes bytesPerRow:320 * 4 fromRegion:MTLRegionMake2D(0, 0, 320, 200) mipmapLevel:0];
    if (system) {
        [px writeToFile:@(argv[2]) atomically:YES];
        printf("glass: the picture of this Mac's GPU: %s\n", argv[2]);
    } else {
        printf("glass: jobs in %s\n", argv[2]);
    }
}}
