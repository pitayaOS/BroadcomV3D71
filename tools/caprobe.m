// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  caprobe.m
//
//  caprobe <plug-in bundle> [--dump <folder>]: Core Animation's own renderer on the plug-in's device, in this program and on this Mac,
//  with no kext and no GPU. It draws a few layers into a texture of the device, which is what WindowServer does with its windows:
//  the pipelines are QuartzCore's and the draws are its draws. Nothing is drawn without a GPU; what the device says of each thing it
//  was asked for, written and not, is printed. With --dump every pipeline's functions are written there as bitcode, as Metal hands
//  them to the device: <name>.bc, for llvm-dis and for the compiler.
//
//  caprobe --system: the same with the system's device, which on the Pi is the plug-in's with its kext and the GPU, if the bundle
//  is in /Library/GPUBundles, and on a Mac is Apple's. The picture is then read back and printed, a letter for 4 by 4 pixels, with
//  what a few of its pixels are: a Mac's picture says what the Pi's has to be. It passes if the layers that are plain colour are
//  there: the background, the white box and the turned green one.
//
//  caprobe <plug-in bundle> --kext: the bundle from where it is, with the kext and the GPU, and the picture read back likewise. So
//  the GPU draws for this program alone, on a system whose WindowServer knows of no Metal device. The kext lets a program of this
//  name in, whatever the boot argument v3dmetal says.
//

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (id)initWithAcceleratorPort:(io_registry_entry_t)port;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

static CALayer *box(CGRect frame, CGFloat red, CGFloat green, CGFloat blue, CGFloat alpha)
{
    CALayer *layer = [CALayer layer];
    layer.frame = frame;
    CGColorRef colour = CGColorCreateSRGB(red, green, blue, alpha);
    layer.backgroundColor = colour;
    CGColorRelease(colour);
    return layer;
}

/// A picture of four pixels by four, for a layer's contents
static CGImageRef picture(void)
{
    static const uint8_t pixels[4 * 4 * 4] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate((void *)pixels, 4, 4, 8, 16, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    return image;
}

/// caprobe ... --fetch <metallib>: no Core Animation. Three draws of one pass with the functions of tools/fetch.metal, each of which
/// reads what is in the frame: all of it, its left half, its upper half. Every pixel of the four quarters has to be what follows.
/// Then a picture of the frame's size drawn into the frame pixel for pixel. In a frame of one tile, in one whose sizes are no
/// multiples of a tile's, and in one of a screen's size.
static int fetchOfSize(id<MTLDevice> device, const char *path, int width, int height);
static int copyOfSize(id<MTLDevice> device, id<MTLLibrary> library, int width, int height);

static int fetch(id<MTLDevice> device, const char *path)
{
    static const int sizes[3][2] = {{64, 64}, {200, 120}, {1920, 1080}};
    int failed = 0;
    for (int i = 0; i < 3; i++) {
        failed |= fetchOfSize(device, path, sizes[i][0], sizes[i][1]);
    }
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:NULL];
    for (int i = 0; i < 3 && library != nil; i++) {
        failed |= copyOfSize(device, library, sizes[i][0], sizes[i][1]);
    }
    return failed;
}

static int copyOfSize(id<MTLDevice> device, id<MTLLibrary> library, int width, int height)
{
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"fetch_vertex"];
    d.fragmentFunction = [library newFunctionWithName:@"read_texture"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.vertexDescriptor = [MTLVertexDescriptor vertexDescriptor];
    d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat2;
    d.vertexDescriptor.layouts[0].stride = 8;
    id<MTLRenderPipelineState> state = d.fragmentFunction != nil ? [device newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    if (state == nil) {
        printf("caprobe: FAILED: no pipeline that reads a texture: %s\n", error.description.UTF8String ?: "the library has not the function");
        return 1;
    }
    // every pixel says where it is: no two near each other are the same
    uint32_t *picture = malloc((size_t)width * height * 4), *drawn = calloc((size_t)width * height, 4);
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            picture[y * width + x] = 0xff000000u | (uint32_t)(x & 255) << 16 | (uint32_t)(y & 255) << 8 | (uint32_t)((x >> 8) | (y >> 8) << 4);
        }
    }
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> source = [device newTextureWithDescriptor:descriptor];
    [source replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:picture bytesPerRow:width * 4];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> target = [device newTextureWithDescriptor:descriptor];
    static const float corners[12] = {-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1};
    id<MTLBuffer> vertices = [device newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:state];
    [encoder setVertexBuffer:vertices offset:0 atIndex:0];
    [encoder setFragmentTexture:source atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [encoder endEncoding];
    if (target.storageMode == MTLStorageModeManaged) {
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit synchronizeResource:target];
        [blit endEncoding];
    }
    [commands commit];
    [commands waitUntilCompleted];
    int failed = 1;
    if (commands.error != nil) {
        printf("caprobe: FAILED: the pass that draws a picture of %d x %d: %s\n", width, height, commands.error.localizedDescription.UTF8String);
    } else {
        [target getBytes:drawn bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        unsigned wrong = 0;
        int firstX = -1, firstY = -1;
        for (int i = 0; i < width * height; i++) {
            if (drawn[i] != picture[i]) {
                if (wrong++ == 0) {
                    firstX = i % width;
                    firstY = i / width;
                }
            }
        }
        printf("caprobe: %sa picture of %d x %d drawn pixel for pixel: %u of %d pixels are not the picture's", wrong != 0 ? "FAILED: " : "", width,
               height, wrong, width * height);
        if (wrong != 0) {
            printf("; the first at (%d, %d): %08x, not %08x", firstX, firstY, drawn[firstY * width + firstX], picture[firstY * width + firstX]);
        }
        printf("\n");
        failed = wrong != 0;
    }
    free(picture);
    free(drawn);
    return failed;
}

static int fetchOfSize(id<MTLDevice> device, const char *path, int width, int height)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(path)] error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"fetch_vertex"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.vertexDescriptor = [MTLVertexDescriptor vertexDescriptor];
    d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat2;
    d.vertexDescriptor.layouts[0].stride = 8;
    d.fragmentFunction = [library newFunctionWithName:@"fetch_turn"];
    id<MTLRenderPipelineState> turn = d.fragmentFunction != nil ? [device newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    d.fragmentFunction = [library newFunctionWithName:@"fetch_add"];
    id<MTLRenderPipelineState> add = turn != nil ? [device newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    if (add == nil) {
        printf("caprobe: FAILED: no pipelines of %s: %s\n", path, error.description.UTF8String ?: "it has not the functions");
        return 1;
    }
    // two triangles each: the frame, its left half, its upper half
    static const float corners[3][12] = {{-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1},
                                         {-1, -1, 0, -1, -1, 1, -1, 1, 0, -1, 0, 1},
                                         {-1, 0, 1, 0, -1, 1, -1, 1, 1, 0, 1, 1}};
    id<MTLBuffer> vertices = [device newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> target = [device newTextureWithDescriptor:descriptor];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(1, 0.5, 0.25, 1);
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    [encoder setVertexBuffer:vertices offset:0 atIndex:0];
    for (int draw = 0; draw < 3; draw++) {
        [encoder setRenderPipelineState:draw < 2 ? turn : add];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:6 * draw vertexCount:6];
    }
    [encoder endEncoding];
    if (target.storageMode == MTLStorageModeManaged) {
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit synchronizeResource:target];
        [blit endEncoding];
    }
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.error != nil) {
        printf("caprobe: FAILED: the pass that reads the frame: %s\n", commands.error.localizedDescription.UTF8String);
        return 1;
    }
    uint32_t *pixels = malloc((size_t)width * height * 4); // A R G B from the highest byte
    [target getBytes:pixels bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
    // cleared to (1, 1/2, 1/4); turned: (1/2, 1/4, 1); the left half turned again: (1/4, 1, 1/2); the upper half with 1/4 more red
    // and 1/4 less blue
    static const uint8_t expected[2][2][3] = {{{128, 255, 64}, {191, 64, 191}}, {{64, 255, 128}, {128, 64, 255}}}; // [lower][right]
    unsigned wrong = 0;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            const uint8_t *e = expected[y >= height / 2][x >= width / 2];
            const uint32_t p = pixels[y * width + x];
            wrong += abs((int)(p >> 16 & 255) - e[0]) > 3 || abs((int)(p >> 8 & 255) - e[1]) > 3 || abs((int)(p & 255) - e[2]) > 3 || p >> 24 != 255;
        }
    }
    printf("caprobe: a frame of %d x %d read by fragment functions: upper left %08x, upper right %08x, lower left %08x, lower right %08x\n",
           width, height, pixels[height / 4 * width + width / 4], pixels[height / 4 * width + width * 3 / 4],
           pixels[height * 3 / 4 * width + width / 4], pixels[height * 3 / 4 * width + width * 3 / 4]);
    printf("caprobe: expected about: upper left ff80ff40, upper right ffbf40bf, lower left ff40ff80, lower right ff8040ff\n");
    printf("caprobe: %s%u of %d pixels are not what three draws that read the frame leave\n", wrong != 0 ? "FAILED: " : "", wrong, width * height);
    free(pixels);
    return wrong != 0;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "caprobe <plug-in bundle> [--dump <folder> | --kext] [--surface] [--reference <file>] [--fetch <metallib>], or caprobe --system [...]\n");
            return 2;
        }
        const BOOL system = strcmp(argv[1], "--system") == 0, kext = argc > 2 && strcmp(argv[2], "--kext") == 0;
        // The device prints what it says, and writes the functions, when it finds these
        setenv("V3DLOG", "1", 1);
        if (argc > 3 && strcmp(argv[2], "--dump") == 0) {
            setenv("V3DDUMP", argv[3], 1);
            [[NSFileManager defaultManager] createDirectoryAtPath:@(argv[3]) withIntermediateDirectories:YES attributes:nil error:NULL];
        }
        id<MTLDevice> device = nil;
        if (system) {
            device = MTLCreateSystemDefaultDevice();
            if (device == nil) {
                printf("caprobe: FAILED: the system has no Metal device\n");
                return 1;
            }
            printf("caprobe: the system's device is %s\n", device.name.UTF8String);
        } else {
            NSError *error = nil;
            NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
            Class class = [bundle loadAndReturnError:&error] ? NSClassFromString([bundle objectForInfoDictionaryKey:@"MetalPluginClassName"] ?: @"BroadcomV3D71Device") : Nil;
            if (class == Nil) {
                printf("caprobe: FAILED to load %s: %s\n", argv[1], error.description.UTF8String);
                return 1;
            }
            // A Pi 5's GPU that ran no self-test, made ready as Metal makes a device ready
            const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                                   .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
            if (kext) {
                const io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator"));
                device = service != IO_OBJECT_NULL ? [[class alloc] initWithAcceleratorPort:service] : nil;
                if (device == nil) {
                    printf("caprobe: FAILED: %s\n", service == IO_OBJECT_NULL ? "no kext: there is no BroadcomV3D71Accelerator"
                                                                              : "the kext does not let this program in (v3dmetal=0, or a list in v3dclients)");
                    return 1;
                }
            } else {
                device = [[class alloc] initWithInfo:&info];
            }
            [(id)device _setAcceleratorService:nil];
            [(id)device initLimits];
            [(id)device initFeatureQueries];
            [(id)device initWorkarounds];
        }

        for (int i = 2; i + 1 < argc; i++) {
            if (strcmp(argv[i], "--fetch") == 0) {
                return fetch(device, argv[i + 1]);
            }
        }

        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:256 height:128 mipmapped:NO];
        descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        // --surface: into a surface, as WindowServer draws a screen, and the picture read from the surface's memory as a display's
        // driver reads it
        // --reference <file>: what caprobe --system printed on a Mac. Each frame's 2048 letters have to be its last frame's.
        BOOL toSurface = NO;
        NSMutableArray<NSString *> *reference = nil;
        for (int i = 2; i < argc; i++) {
            toSurface |= strcmp(argv[i], "--surface") == 0;
            if (strcmp(argv[i], "--reference") == 0 && i + 1 < argc) {
                reference = [NSMutableArray array];
                NSString *text = [NSString stringWithContentsOfFile:@(argv[i + 1]) encoding:NSUTF8StringEncoding error:NULL];
                for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
                    const NSRange bar = [line rangeOfString:@"caprobe: |"];
                    if (bar.location != NSNotFound && line.length >= NSMaxRange(bar) + 64) {
                        [reference addObject:[line substringWithRange:NSMakeRange(NSMaxRange(bar), 64)]];
                    }
                }
                if (reference.count < 32) {
                    printf("caprobe: FAILED: no picture in %s\n", argv[i + 1]);
                    return 1;
                }
                [reference removeObjectsInRange:NSMakeRange(0, reference.count - 32)];
            }
        }
        IOSurfaceRef surface = !toSurface ? NULL : IOSurfaceCreate((__bridge CFDictionaryRef) @{
            (id)kIOSurfaceWidth: @256, (id)kIOSurfaceHeight: @128, (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'),
        });
        if (toSurface && surface == NULL) {
            printf("caprobe: FAILED: no surface\n");
            return 1;
        }
        id<MTLTexture> target = toSurface ? [device newTextureWithDescriptor:descriptor iosurface:surface plane:0] : [device newTextureWithDescriptor:descriptor];
        CARenderer *renderer = target != nil ? [CARenderer rendererWithMTLTexture:target options:nil] : nil;
        if (renderer == nil) {
            printf("caprobe: FAILED: no %s\n", target == nil ? "texture to draw into" : "renderer of Core Animation's for the device");
            return 1;
        }

        // What a screen of windows is made of: a background, a box with round corners that lets the background through, a picture,
        // a shadow, and a box turned in space
        CALayer *root = box(CGRectMake(0, 0, 256, 128), 1, 0.5, 0.25, 1);
        CALayer *round = box(CGRectMake(20, 20, 100, 60), 0, 0, 1, 0.5);
        round.cornerRadius = 10;
        [root addSublayer:round];
        CALayer *image = [CALayer layer];
        image.frame = CGRectMake(140, 20, 64, 64);
        CGImageRef contents = picture();
        image.contents = (__bridge id)contents;
        CGImageRelease(contents);
        image.magnificationFilter = kCAFilterNearest;
        [root addSublayer:image];
        CALayer *shadowed = box(CGRectMake(30, 90, 60, 20), 1, 1, 1, 1);
        shadowed.shadowOpacity = 0.5;
        shadowed.shadowRadius = 4;
        [root addSublayer:shadowed];
        CALayer *turned = box(CGRectMake(180, 80, 50, 30), 0, 1, 0, 1);
        turned.transform = CATransform3DMakeRotation(0.4, 0, 0, 1);
        [root addSublayer:turned];

        renderer.layer = root;
        renderer.bounds = root.bounds;
        [CATransaction flush];
        // The picture after each frame: Core Animation draws with one general pair of functions until the pipelines for what the
        // layers are have been made, so the first frame and the second are drawn by different programs
        BOOL (^show)(int) = ^BOOL(int frame) {
            // The frames are done when a command buffer that comes after them is: the device runs its work in order
            id<MTLCommandBuffer> last = [[device newCommandQueue] commandBuffer];
            id<MTLBlitCommandEncoder> blit = [last blitCommandEncoder];
            if (target.storageMode == MTLStorageModeManaged) {
                [blit synchronizeResource:target];
            }
            [blit endEncoding];
            [last commit];
            [last waitUntilCompleted];
            [NSThread sleepForTimeInterval:0.5];
            static uint32_t pixels[128][256]; // A R G B from the highest byte
            if (surface != NULL) {
                IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
                const uint8_t *base = IOSurfaceGetBaseAddress(surface);
                const size_t row = IOSurfaceGetBytesPerRow(surface);
                for (int y = 0; y < 128; y++) {
                    memcpy(pixels[y], base + y * row, sizeof(pixels[y]));
                }
                IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
            } else {
                [target getBytes:pixels bytesPerRow:sizeof(pixels[0]) fromRegion:MTLRegionMake2D(0, 0, 256, 128) mipmapLevel:0];
            }
            static const struct {
                char letter;
                uint8_t red, green, blue;
            } known[] = {{'o', 255, 128, 64}, {'W', 255, 255, 255}, {'G', 0, 255, 0}, {'B', 0, 0, 255}, {'R', 255, 0, 0}, {'.', 0, 0, 0},
                         {'b', 128, 64, 160}, {':', 128, 128, 128}};
            unsigned counts[256] = {0}, differing = 0;
            uint32_t sum = 0;
            for (int y = 0; y < 128; y++) {
                for (int x = 0; x < 256; x++) {
                    sum = sum * 31 + pixels[y][x];
                }
            }
            for (int y = 0; y < 128; y += 4) {
                char line[65];
                for (int x = 0; x < 256; x += 4) {
                    const uint32_t pixel = pixels[y + 2][x + 2];
                    const int red = pixel >> 16 & 255, green = pixel >> 8 & 255, blue = pixel & 255;
                    int best = 0, least = INT_MAX;
                    for (int k = 0; k < (int)(sizeof(known) / sizeof(known[0])); k++) {
                        const int apart = abs(red - known[k].red) + abs(green - known[k].green) + abs(blue - known[k].blue);
                        if (apart < least) {
                            least = apart;
                            best = k;
                        }
                    }
                    line[x / 4] = least < 96 ? known[best].letter : '?';
                    counts[(unsigned char)line[x / 4]]++;
                }
                line[64] = 0;
                for (int k = 0; k < 64 && reference != nil; k++) {
                    differing += (unichar)line[k] != [reference[y / 4] characterAtIndex:k];
                }
                printf("caprobe: |%s|\n", line);
            }
            printf("caprobe: pixels: corner %08x, (60, 28) %08x, (60, 100) %08x, (205, 33) %08x, (205, 95) %08x; sum %08x\n", pixels[2][2], pixels[28][60],
                   pixels[100][60], pixels[33][205], pixels[95][205], sum);
            // of 2048 letters the background has most, the white box 15 by 5 and the green one about as many
            const BOOL drawn = counts['o'] > 1000 && counts['W'] >= 40 && counts['G'] >= 40;
            printf("caprobe: frame %d: %s: %u letters of background, %u white, %u green, %u blue, %u unknown\n",
                   frame + 1, drawn ? "the plain layers are drawn" : "FAILED: the plain layers are not all there", counts['o'], counts['W'],
                   counts['G'], counts['B'] + counts['b'], counts['?']);
            if (reference != nil) {
                printf("caprobe: frame %d: %s%u of 2048 letters are not the reference's\n", frame + 1, differing != 0 ? "FAILED: " : "", differing);
            }
            return drawn && differing == 0;
        };
        BOOL drawn = YES; // every frame
        for (int frame = 0; frame < 2; frame++) {
            [renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
            [renderer addUpdateRect:renderer.bounds];
            [renderer render];
            [renderer endFrame];
            if (system || kext) {
                drawn = show(frame) && drawn;
            }
        }
        printf("caprobe: Core Animation drew two frames of five layers with the device\n");
        return drawn ? 0 : 1;
    }
    return 0;
}
