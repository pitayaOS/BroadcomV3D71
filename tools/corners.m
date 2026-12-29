// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  corners.m
//
//  corners <new folder> [<step>...]: three windows with round corners as WindowServer has them at one pixel a point, one over the other, drawn by Core Animation with the V3D in software:
//  each change is drawn into three surfaces by turns, only what changed since the surface was last drawn, and then whole into a fourth. Both have to be the same.
//  Run with DYLD_INSERT_LIBRARIES=<soft.dylib> V3DBUNDLE=<plug-in bundle> V3DASWINDOWSERVER=1. CORNERSFLAGS: what the windows are made of, see window().
//
#import <dlfcn.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

@interface CAFilter : NSObject
+ (id)filterWithType:(NSString *)type;
@end
@interface CALayer (Inside)
@property BOOL allowsGroupBlending, continuousCorners;
@end

static NSString *gFolder;
static unsigned gFlags;
static BOOL gClears; // bring() begins with a clear

/// The same numbers in each run of a seed
static uint32_t arc4random_uniform_of(uint32_t n)
{
    static uint64_t state;
    if (state == 0) {
        state = strtoull(getenv("CORNERSSEED") ?: "1", NULL, 10) * 0x9e3779b97f4a7c15ull + 1;
    }
    state = state * 6364136223846793005ull + 1442695040888963407ull;
    return (uint32_t)(state >> 33) % n;
}

static CGColorRef rgba(double r, double g, double b, double a)
{
    return CGColorCreateSRGB(r, g, b, a);
}

static CGImageRef wallpaper(size_t width, size_t height)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    for (unsigned y = 0; y < height; y += 8) {
        for (unsigned x = 0; x < width; x += 32) {
            CGContextSetRGBFillColor(c, 0.25 + 0.1 * x / width, 0.5 + 0.2 * y / height, 0.75 + ((x / 32 + y / 8) % 4) * 0.05, 1);
            CGContextFillRect(c, CGRectMake(x, y, 32, 8));
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return image;
}

static CGImageRef line(NSString *text, size_t width, size_t height) // a picture with alpha, as a program's text
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    for (NSUInteger k = 0; k < text.length; k++) {
        const unichar ch = [text characterAtIndex:k];
        for (unsigned b = 0; b < 8; b++) {
            if (ch >> b & 1) {
                CGContextFillRect(c, CGRectMake(k * 10 + 1, 1 + b * 2, 7, 1.5));
            }
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return image;
}

static CALayer *plain(CGRect frame, CGColorRef colour)
{
    CALayer *l = [CALayer layer];
    l.frame = frame;
    l.backgroundColor = colour;
    return l;
}

@interface Window : NSObject {
@public
    CALayer *all, *inside, *title, *text, *lights;
}
@end
@implementation Window
@end

/// 1: a second round layer inside the first; 2: title bar; 4: a side bar with corners; 8: an outline above; 16: the shadow is a picture; 32: continuous corners; 64: no group blending
static Window *window(CGRect frame, double grey, double radius)
{
    Window *w = [Window new];
    const CGRect b = CGRectMake(0, 0, frame.size.width, frame.size.height);
    w->all = plain(frame, NULL);
    w->all.shadowOpacity = 0.4f;
    w->all.shadowRadius = 18;
    w->all.shadowOffset = CGSizeMake(0, 10);
    CGPathRef path = CGPathCreateWithRoundedRect(b, radius, radius, NULL);
    w->all.shadowPath = path;
    CGPathRelease(path);
    w->inside = plain(b, rgba(grey, grey + 0.03, grey + 0.05, 1));
    w->inside.cornerRadius = radius;
    w->inside.masksToBounds = YES;
    if (gFlags & 32) {
        w->inside.cornerCurve = kCACornerCurveContinuous;
    }
    [w->all addSublayer:w->inside];
    CALayer *into = w->inside;
    if (gFlags & 1) {
        CALayer *second = plain(b, rgba(grey, grey + 0.03, grey + 0.05, 1));
        second.cornerRadius = radius;
        second.masksToBounds = YES;
        [into addSublayer:second];
        into = second;
    }
    if (gFlags & 2) {
        w->title = plain(CGRectMake(0, 0, b.size.width, 52), rgba(grey, grey + 0.02, grey + 0.06, 1));
        [into addSublayer:w->title];
    }
    if (gFlags & 4) {
        CALayer *side = plain(CGRectMake(8, 8, 200, b.size.height - 16), rgba(grey + 0.03, grey + 0.05, grey + 0.05, 1));
        side.cornerRadius = 18;
        side.masksToBounds = YES;
        [into addSublayer:side];
    }
    w->lights = plain(CGRectMake(20, 20, 14, 14), rgba(0.4, 0.4, 0.4, 1));
    w->lights.cornerRadius = 7;
    [into addSublayer:w->lights];
    w->text = plain(CGRectMake(240, 120, 200, 20), NULL);
    w->text.contents = (__bridge_transfer id)line(@"47 degrees", 200, 20);
    [into addSublayer:w->text];
    if (gFlags & 8) {
        CALayer *edge = plain(b, NULL);
        edge.cornerRadius = radius;
        edge.borderWidth = 1;
        edge.borderColor = rgba(1, 1, 1, 0.3);
        [w->all addSublayer:edge];
    }
    return w;
}

struct Surface { IOSurfaceRef pixels; id<MTLTexture> __strong texture; CGRect old[64]; unsigned count; };

static void add(struct Surface *s, CGRect r)
{
    r = CGRectIntersection(CGRectIntegral(r), CGRectMake(0, 0, IOSurfaceGetWidth(s->pixels), IOSurfaceGetHeight(s->pixels)));
    if (!CGRectIsEmpty(r)) {
        if (s->count == 64) {
            s->count = 1;
            s->old[0] = CGRectMake(0, 0, IOSurfaceGetWidth(s->pixels), IOSurfaceGetHeight(s->pixels));
        } else {
            s->old[s->count++] = r;
        }
    }
}

static struct Surface surface(id<MTLDevice> device, size_t width, size_t height)
{
    struct Surface s = {.count = 0};
    s.pixels = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    s.texture = [device newTextureWithDescriptor:t iosurface:s.pixels plane:0];
    add(&s, CGRectMake(0, 0, width, height));
    return s;
}

/// What is in `r` and not in `cut`, as up to four rectangles
static unsigned without(CGRect r, CGRect cut, CGRect to[4])
{
    const CGRect c = CGRectIntersection(r, cut);
    if (CGRectIsEmpty(c)) {
        to[0] = r;
        return 1;
    }
    const CGRect parts[4] = {CGRectMake(r.origin.x, r.origin.y, r.size.width, c.origin.y - r.origin.y),
                             CGRectMake(r.origin.x, CGRectGetMaxY(c), r.size.width, CGRectGetMaxY(r) - CGRectGetMaxY(c)),
                             CGRectMake(r.origin.x, c.origin.y, c.origin.x - r.origin.x, c.size.height), CGRectMake(CGRectGetMaxX(c), c.origin.y, CGRectGetMaxX(r) - CGRectGetMaxX(c), c.size.height)};
    unsigned n = 0;
    for (int k = 0; k < 4; k++) {
        if (parts[k].size.width > 0 && parts[k].size.height > 0) {
            to[n++] = parts[k];
        }
    }
    return n;
}

/// WindowServer's last pass: what was not drawn now, but since this surface was drawn last, comes from the surface before
static void bring(id<MTLCommandQueue> queue, struct Surface *s, struct Surface *before, const CGRect *now, unsigned nows, const CGRect *since, unsigned sinces)
{
    static id<MTLRenderPipelineState> pipeline;
    if (pipeline == nil) {
        NSError *error = nil;
        id<MTLLibrary> library = [queue.device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct V { float4 at [[position]]; float2 from; };"
            "vertex V v(uint k [[vertex_id]], constant float2 *p [[buffer(0)]], constant float2 &size [[buffer(1)]]) { return { float4(p[k].x / size.x * 2 - 1, 1 - p[k].y / size.y * 2, 0, 1), p[k] }; }"
            "fragment float4 f(V in [[stage_in]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(coord::pixel); return t.sample(s, in.from); }" options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"v"];
        d.fragmentFunction = [library newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        pipeline = [queue.device newRenderPipelineStateWithDescriptor:d error:&error];
        if (pipeline == nil) {
            printf("corners: FAILED: %s\n", error.description.UTF8String);
            exit(1);
        }
    }
    NSMutableData *vertices = [NSMutableData data];
    for (unsigned i = 0; i < sinces; i++) {
        CGRect left[512] = {since[i]};
        unsigned count = 1;
        for (unsigned k = 0; k < nows; k++) {
            CGRect next[512];
            unsigned n = 0;
            for (unsigned j = 0; j < count && n < 508; j++) {
                n += without(left[j], now[k], next + n);
            }
            memcpy(left, next, n * sizeof(CGRect));
            count = n;
        }
        for (unsigned j = 0; j < count; j++) {
            const float x0 = (float)left[j].origin.x, y0 = (float)left[j].origin.y, x1 = (float)CGRectGetMaxX(left[j]), y1 = (float)CGRectGetMaxY(left[j]);
            const float six[12] = {x0, y0, x1, y0, x0, y1, x1, y0, x0, y1, x1, y1};
            [vertices appendBytes:six length:sizeof(six)];
        }
    }
    if (vertices.length == 0) {
        return;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = s->texture;
    pass.colorAttachments[0].loadAction = gClears ? MTLLoadActionClear : MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e setVertexBuffer:[queue.device newBufferWithBytes:vertices.bytes length:vertices.length options:0] offset:0 atIndex:0];
    const float size[2] = {(float)s->texture.width, (float)s->texture.height};
    [e setVertexBytes:size length:sizeof(size) atIndex:1];
    [e setFragmentTexture:before->texture atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertices.length / 8];
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
}

static void draw(CARenderer *renderer, struct Surface *s, id<MTLCommandQueue> queue)
{
    [renderer setDestination:s->texture];
    [renderer beginFrameAtTime:1000 timeStamp:NULL];
    for (unsigned k = 0; k < s->count; k++) {
        [renderer addUpdateRect:s->old[k]];
    }
    [renderer render];
    [renderer endFrame];
    id<MTLCommandBuffer> after = [queue commandBuffer]; // the renderer's have gone before it
    [after commit];
    [after waitUntilCompleted];
}

static void keep(struct Surface *s, NSString *name)
{
    IOSurfaceLock(s->pixels, kIOSurfaceLockReadOnly, NULL);
    [[NSData dataWithBytesNoCopy:IOSurfaceGetBaseAddress(s->pixels) length:IOSurfaceGetBytesPerRow(s->pixels) * IOSurfaceGetHeight(s->pixels) freeWhenDone:NO] writeToFile:[gFolder stringByAppendingFormat:@"/%@.raw", name]
                                                                                                                                                          atomically:YES];
    IOSurfaceUnlock(s->pixels, kIOSurfaceLockReadOnly, NULL);
}

/// The pixels that differ by more than 12 (the edge of a round shape that is cut elsewhere may, by 10) in a colour, and the box around them
static unsigned differ(struct Surface *a, struct Surface *b, int box[4])
{
    unsigned count = 0;
    box[0] = box[1] = 1 << 20;
    box[2] = box[3] = 0;
    IOSurfaceLock(a->pixels, kIOSurfaceLockReadOnly, NULL);
    IOSurfaceLock(b->pixels, kIOSurfaceLockReadOnly, NULL);
    const size_t w = IOSurfaceGetWidth(a->pixels), h = IOSurfaceGetHeight(a->pixels), row = IOSurfaceGetBytesPerRow(a->pixels);
    for (size_t y = 0; y < h; y++) {
        const uint8_t *p = (const uint8_t *)IOSurfaceGetBaseAddress(a->pixels) + y * row, *q = (const uint8_t *)IOSurfaceGetBaseAddress(b->pixels) + y * row;
        for (size_t x = 0; x < w; x++) {
            if (abs(p[x * 4] - q[x * 4]) > 12 || abs(p[x * 4 + 1] - q[x * 4 + 1]) > 12 || abs(p[x * 4 + 2] - q[x * 4 + 2]) > 12) {
                count++;
                box[0] = MIN(box[0], (int)x);
                box[1] = MIN(box[1], (int)y);
                box[2] = MAX(box[2], (int)x + 1);
                box[3] = MAX(box[3], (int)y + 1);
            }
        }
    }
    IOSurfaceUnlock(a->pixels, kIOSurfaceLockReadOnly, NULL);
    IOSurfaceUnlock(b->pixels, kIOSurfaceLockReadOnly, NULL);
    return count;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        gFolder = @(argv[1]);
        gFlags = (unsigned)atoi(getenv("CORNERSFLAGS") ?: "27");
        [NSFileManager.defaultManager createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:NULL];
        setvbuf(stdout, NULL, _IOLBF, 0);
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        if (soft == NULL) {
            printf("corners: FAILED: without the V3D in software\n");
            return 1;
        }
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE"))] load];
        id<MTLDevice> device = soft();
        const size_t w = (size_t)atoi(getenv("DESKWIDTH") ?: "1600"), h = (size_t)atoi(getenv("DESKHEIGHT") ?: "900");
        struct Surface ours[3], whole = surface(device, w, h);
        for (int k = 0; k < 3; k++) {
            ours[k] = surface(device, w, h);
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        CARenderer *renderer = [CARenderer rendererWithMTLTexture:whole.texture options:@{kCARendererMetalCommandQueue: queue}];
        CALayer *root = plain(CGRectMake(0, 0, w, h), NULL);
        root.geometryFlipped = YES;
        CALayer *ground = plain(root.bounds, NULL);
        ground.contents = (__bridge_transfer id)wallpaper(w, h);
        ground.opaque = YES;
        [root addSublayer:ground];
        const double radius = atof(getenv("CORNERSRADIUS") ?: "26");
        // (1021 x 637: the picture that Core Animation of macOS 27.3 keeps of it is 3 larger each way, and its textures are of whole 64 pixels. Then the pass is as large as the texture,
        // as all of them are under 26.5: 1200 x 720, 740 x 625 and 935 x 598 are such sizes.)
        Window *photos = window(CGRectMake(120, 86, 1021, 637), 0.14, radius), *pi = window(CGRectMake(351, 128, 640, 500), 0.16, radius), *settings = window(CGRectMake(700, 400, 640, 460), 0.15, radius);
        if (w == 3840) { // a screen of 3840 x 2160: windows of sizes that they have there
            photos = window(CGRectMake(1320, h - 286 - 720, 1200, 720), 0.14, radius);
            pi = window(CGRectMake(1550, h - 327 - 625, 740, 625), 0.16, radius);
            settings = window(CGRectMake(1251, h - 1174 - 625, 723, 625), 0.15, radius);
        }
        for (Window *each in @[photos, pi, settings]) {
            [root addSublayer:each->all];
        }
        renderer.layer = root;
        renderer.bounds = root.bounds;
        NSArray<NSString *> *steps = argc > 2 ? [@(argv[2]) componentsSeparatedByString:@","] : getenv("CORNERSANY") != NULL ? [[@"start" stringByPaddingToLength:(NSUInteger)atoi(getenv("CORNERSANY")) * 4 + 5 withString:@",any" startingAtIndex:0] componentsSeparatedByString:@","] : @[@"start", @"text", @"text", @"text", @"photos", @"text", @"pi", @"text", @"active", @"text", @"lights", @"text"];
        unsigned wrong = 0;
        for (NSUInteger n = 0; n < steps.count; n++) @autoreleasepool {
            NSString *step = steps[n];
            CGRect box = CGRectZero, more[32];
            unsigned extra = 0;
            if ([step isEqualToString:@"any"]) { // nothing changes, or a text, and any regions are drawn again
                const unsigned rounds = 1 + arc4random_uniform_of(3);
                for (unsigned k = 0; k < rounds; k++) {
                    const CGRect frames[3] = {photos->all.frame, pi->all.frame, settings->all.frame};
                    CGRect f = frames[arc4random_uniform_of(3)];
                    f.origin.y = h - CGRectGetMaxY(f); // as the surface has it
                    const double c = 40 + arc4random_uniform_of(4), l = f.origin.x, t = f.origin.y, r = CGRectGetMaxX(f), d = CGRectGetMaxY(f), o = 60;
                    const CGRect squares[4] = {CGRectMake(l, t, c, c), CGRectMake(r - c, t, c, c), CGRectMake(l, d - c, c, c), CGRectMake(r - c, d - c, c, c)};
                    const unsigned kind = arc4random_uniform_of(5);
                    if (kind == 0) { // what lies under a shadow that changes: a ring and the squares of the corners
                        more[extra++] = CGRectMake(l - o, t - o, r - l + 2 * o, o);
                        more[extra++] = CGRectMake(l - o, d, r - l + 2 * o, o);
                        more[extra++] = CGRectMake(l - o, t, o, d - t);
                        more[extra++] = CGRectMake(r, t, o, d - t);
                    }
                    if (kind <= 1) {
                        for (unsigned j = 0; j < 4; j++) {
                            more[extra++] = squares[j];
                        }
                    } else if (kind == 2) {
                        more[extra++] = f;
                    } else if (kind == 3) {
                        more[extra++] = squares[arc4random_uniform_of(4)];
                    } else {
                        more[extra++] = CGRectOffset(CGRectMake(arc4random_uniform_of(2) ? l : r, arc4random_uniform_of(2) ? t : d, 1 + arc4random_uniform_of(300), 1 + arc4random_uniform_of(200)),
                                                     -(double)arc4random_uniform_of(150), -(double)arc4random_uniform_of(150));
                    }
                }
                static const char *const changes[] = {"text", "text", "lights", "photos", "pi", "active", "title", "none", "none", "fade", "fadepi", "fadein", "keep", "keeppi"};
                step = @(changes[arc4random_uniform_of(14)]);
            }
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if ([step isEqualToString:@"text"]) {
                pi->text.contents = (__bridge_transfer id)line([NSString stringWithFormat:@"%lu degrees", 40 + n * 7], 200, 20);
            } else if ([step isEqualToString:@"photos"]) { // its fill
                photos->inside.backgroundColor = rgba(0.14, 0.17, 0.19 + n * 0.002, 1);
            } else if ([step isEqualToString:@"pi"]) {
                pi->inside.backgroundColor = rgba(0.16, 0.19, 0.21 + n * 0.002, 1);
            } else if ([step isEqualToString:@"active"]) {
                photos->all.shadowOpacity = 0.6f - photos->all.shadowOpacity + 0.4f;
                pi->all.shadowOpacity = 0.3f;
            } else if ([step isEqualToString:@"lights"]) {
                photos->lights.backgroundColor = rgba(0.9, 0.4 + n * 0.01, 0.4, 1);
                pi->lights.backgroundColor = rgba(0.9, 0.4 + n * 0.01, 0.4, 1);
            } else if ([step isEqualToString:@"fade"]) { // as a window that comes or goes: Core Animation draws it into a picture of its own first
                photos->all.opacity = photos->all.opacity == 1 ? 0.9f : 1;
            } else if ([step isEqualToString:@"fadepi"]) {
                pi->all.opacity = pi->all.opacity == 1 ? 0.9f : 1;
            } else if ([step isEqualToString:@"fadein"]) { // without its shadow and outline
                photos->inside.opacity = photos->inside.opacity == 1 ? 0.9f : 1;
            } else if ([step isEqualToString:@"keep"]) {
                photos->inside.shouldRasterize = !photos->inside.shouldRasterize;
            } else if ([step isEqualToString:@"rest"]) { // nothing for five seconds, more than 256 MB, and then another picture is sampled: idle copies are given back
                static id<MTLBuffer> much;
                much = much ?: [device newBufferWithLength:300ul << 20 options:MTLResourceStorageModeShared];
                [NSThread sleepForTimeInterval:5.5];
                box = CGRectMake(0, 0, 1, 1);
                struct Surface one = surface(device, 200, 100), two = surface(device, 200, 100);
                const CGRect all = CGRectMake(0, 0, 200, 100);
                bring(queue, &one, &two, NULL, 0, &all, 1);
            } else if ([step isEqualToString:@"learn"]) { // a picture of that size was drawn and sampled before, as when a window's was made another time: the next one gets its copy with its
                // first pass
                MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1024 height:640 mipmapped:NO];
                t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                struct Surface one = {.texture = [device newTextureWithDescriptor:t]}, two = {.texture = [device newTextureWithDescriptor:t]}, three = surface(device, 200, 100); // (not of that size: one that nobody samples would take it back)
                const CGRect all = CGRectMake(0, 0, 1024, 640);
                gClears = YES;
                bring(queue, &two, &one, NULL, 0, &all, 1);
                gClears = NO;
                bring(queue, &three, &two, NULL, 0, &all, 1);
                box = CGRectMake(0, 0, 1, 1);
            } else if ([step isEqualToString:@"overpi"]) { // the rectangle of the window in front is drawn again
                box = CGRectMake(0, 0, 1, 1);
                more[extra++] = CGRectMake(pi->all.frame.origin.x, h - CGRectGetMaxY(pi->all.frame), pi->all.frame.size.width, pi->all.frame.size.height);
            } else if ([step isEqualToString:@"overphotos"]) { // the four corners of the one behind
                const CGRect f = CGRectMake(photos->all.frame.origin.x, h - CGRectGetMaxY(photos->all.frame), photos->all.frame.size.width, photos->all.frame.size.height);
                box = CGRectMake(0, 0, 1, 1);
                for (int k = 0; k < 4; k++) {
                    more[extra++] = CGRectMake(k % 2 == 0 ? f.origin.x : CGRectGetMaxX(f) - 42, k < 2 ? f.origin.y : CGRectGetMaxY(f) - 42, 42, 42);
                }
            } else if ([step isEqualToString:@"keeppi"]) {
                pi->inside.shouldRasterize = !pi->inside.shouldRasterize;
            } else if ([step isEqualToString:@"title"]) {
                photos->title.backgroundColor = rgba(0.14, 0.16, 0.2 + n * 0.002, 1);
            }
            if ([step isEqualToString:@"none"]) {
                box = CGRectMake(0, 0, 1, 1);
            }
            [CATransaction commit];
            [CATransaction flush];
            [renderer setDestination:ours[n % 3].texture];
            [renderer beginFrameAtTime:1000 timeStamp:NULL];
            CGRect part = [renderer updateBounds];
            [renderer endFrame];
            if (box.size.width == 0) { // a change that is not known: all that Core Animation says
                box = part;
            }
            static const char *brings;
            brings = getenv("CORNERSBRING");
            CGRect since[64];
            const unsigned sinces = ours[n % 3].count;
            memcpy(since, ours[n % 3].old, sinces * sizeof(CGRect));
            if (brings != NULL && n >= 3) {
                ours[n % 3].count = 0;
            }
            for (int k = 0; k < 3; k++) {
                add(&ours[k], box);
            }
            for (unsigned k = 0; k < extra; k++) {
                add(&ours[n % 3], more[k]);
            }
            CGRect now[64];
            const unsigned nows = ours[n % 3].count;
            memcpy(now, ours[n % 3].old, nows * sizeof(CGRect));
            printf("== step %lu %s:", (unsigned long)n, step.UTF8String);
            for (unsigned k = 0; k < ours[n % 3].count; k++) {
                const CGRect r = ours[n % 3].old[k];
                printf(" (%g, %g)-(%g, %g)", r.origin.x, r.origin.y, CGRectGetMaxX(r), CGRectGetMaxY(r));
            }
            printf("\n");
            draw(renderer, &ours[n % 3], queue);
            ours[n % 3].count = 0;
            if (brings != NULL && n >= 3) {
                bring(queue, &ours[n % 3], &ours[(n + 2) % 3], now, nows, since, sinces);
            }
            printf("== whole\n");
            whole.count = 0;
            add(&whole, root.bounds);
            draw(renderer, &whole, queue);
            int d[4];
            const unsigned many = differ(&ours[n % 3], &whole, d);
            printf("step %lu %s: %u pixels differ%s\n", (unsigned long)n, step.UTF8String, many, many == 0 ? "" : [[NSString stringWithFormat:@", in (%d, %d)-(%d, %d)", d[0], d[1], d[2], d[3]] UTF8String]);
            wrong += many != 0;
            if (many != 0 || getenv("CORNERSKEEP") != NULL) {
                keep(&ours[n % 3], [NSString stringWithFormat:@"%02lu-%@", (unsigned long)n, step]);
                keep(&whole, [NSString stringWithFormat:@"%02lu-whole", (unsigned long)n]);
            }
        }
        printf("corners: %s\n", wrong == 0 ? "ok" : "WRONG");
        return wrong != 0;
    }
}
