// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  windows.m
//
//  windows: the kext's part and the plug-in's of an OpenGL window, without WindowServer and without OpenGL. This program is the maker's end of a
//  window (client type 0x20) and the renderer's end as well (the device's -newGLDrawable), and what the one draws the other has to see. v3dgl=0 leaves it out. On a
//  GPU that only pretends (macOS in QEMU) the processor draws; on a Pi the GPU does too.
//  As root it stands for WindowServer, whose window is for the first program that comes. As an ordinary user it stands for a program that opens its own
//  (macOS 26's way), and two more programs try to get at that window: neither may see it, draw into it or stand before it.
//

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/graphics/IOAccelSurfaceConnect.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <mach/mach.h>
#import <spawn.h>
#import <sys/wait.h>
#import "BroadcomV3D71Interface.h"

@protocol Drawable
- (int)setDrawableSurface:(uint32_t)number mode:(uint64_t)mode colorDepthMode:(uint32_t)depth face:(uint32_t)face level:(uint32_t)level volatile:(uint32_t)v
              fixedSource:(uint32_t)fixed scaleOptions:(uint32_t)options scaledWidth:(uint32_t)width scaledHeight:(uint32_t)height;
- (int)clearDrawable;
- (uint32_t)width;
- (uint32_t)height;
- (uint32_t)surfaceWidth;
- (uint32_t)surfaceHeight;
- (IOSurfaceRef)lookupIOSurfaceAtIndex:(uint64_t)index CF_RETURNS_RETAINED;
@end
@protocol Windows
- (id<Drawable>)newGLDrawable;
- (int)getSurfaceMode:(uint64_t *)mode width:(uint32_t *)width height:(uint32_t *)height forId:(uint32_t)number;
- (const struct BroadcomV3D71Info *)info;
@end
extern char **environ;

static int gChecks, gFailed;
#define CHECK(what) do { gChecks++; if (!(what)) { gFailed++; printf("line %d: FAILED: %s\n", __LINE__, #what); } } while (0)
enum { kMode = 0x4024, kFirst = 0x7ffe0001 }; // as WindowServer has it, eight bits a colour. The numbers are none that WindowServer gives
static io_service_t gService;
static NSString *gSelf;
static BOOL gOrdinary; // an ordinary user's program, whose windows are for itself alone

#pragma mark WindowServer's end

static io_connect_t windowOf(uint32_t number)
{
    io_connect_t made = IO_OBJECT_NULL; const uint64_t in[] = {number, kMode};
    CHECK(IOServiceOpen(gService, mach_task_self(), 0x20, &made) == KERN_SUCCESS);
    CHECK(IOConnectCallScalarMethod(made, kIOAccelSurfaceSetIDMode, in, 2, NULL, NULL) == KERN_SUCCESS);
    return made;
}
static kern_return_t shape(io_connect_t window, int width, int height)
{
    const uint64_t in[] = {2, 0}; const struct { uint32_t count; int16_t bounds[4], one[4]; } region = {1, {0, 0, (int16_t)width, (int16_t)height}, {0, 0, (int16_t)width, (int16_t)height}};
    return IOConnectCallMethod(window, kIOAccelSurfaceSetShape, in, 2, &region, sizeof(region), NULL, NULL, NULL, NULL);
}
static kern_return_t look(io_connect_t window, uint64_t options, IOAccelSurfaceInformation *information)
{
    size_t size = sizeof(*information); memset(information, 0xee, size);
    return IOConnectCallMethod(window, kIOAccelSurfaceReadLockOptions, &options, 1, NULL, 0, NULL, NULL, information, &size);
}
static kern_return_t control(io_connect_t window, uint64_t what, uint64_t which, uint64_t *out)
{
    const uint64_t in[] = {what, which}; uint32_t outputs = 1; *out = 0;
    return IOConnectCallScalarMethod(window, kIOAccelSurfaceControl, in, 2, out, &outputs);
}
static IOSurfaceRef CF_RETURNS_RETAINED pictureOf(io_connect_t window, uint64_t place)
{
    uint64_t port = 0;
    if (control(window, 20, place, &port) != KERN_SUCCESS) return NULL;
    IOSurfaceRef picture = IOSurfaceLookupFromMachPort((mach_port_t)port); mach_port_deallocate(mach_task_self(), (mach_port_t)port);
    return picture;
}

#pragma mark The program's end

static id<MTLDevice> device(void)
{
    static id<MTLDevice> found;
    if (found == nil) for (id<MTLDevice> d in MTLCopyAllDevices()) if ([d respondsToSelector:@selector(info)]) found = d;
    if (found == nil) { printf("FAILED: Metal has no device of ours\n"); exit(1); }
    return found;
}
static int attach(id<Drawable> drawable, uint32_t number) { return [drawable setDrawableSurface:number mode:0 colorDepthMode:4 face:0 level:0 volatile:0 fixedSource:0 scaleOptions:1 scaledWidth:0 scaledHeight:0]; }
static uint32_t shade(int x, int y, uint32_t seed) { return 0xff000000u | ((uint32_t)(x * 7 + y * 131) * 2654435761u + seed) >> 8; }
static void draw(IOSurfaceRef picture, uint32_t seed)
{
    IOSurfaceLock(picture, 0, NULL); uint8_t *at = IOSurfaceGetBaseAddress(picture); const size_t row = IOSurfaceGetBytesPerRow(picture);
    for (int y = 0; y < (int)IOSurfaceGetHeight(picture); y++) for (int x = 0; x < (int)IOSurfaceGetWidth(picture); x++) ((uint32_t *)(void *)(at + y * row))[x] = shade(x, y, seed);
    IOSurfaceUnlock(picture, 0, NULL);
}
static BOOL drawn(IOSurfaceRef picture, uint32_t seed)
{
    if (picture == NULL) return NO;
    IOSurfaceLock(picture, kIOSurfaceLockReadOnly, NULL); const uint8_t *at = IOSurfaceGetBaseAddress(picture); const size_t row = IOSurfaceGetBytesPerRow(picture); int wrong = 0;
    for (int y = 0; y < (int)IOSurfaceGetHeight(picture); y++) for (int x = 0; x < (int)IOSurfaceGetWidth(picture); x++) wrong += ((const uint32_t *)(const void *)(at + y * row))[x] != shade(x, y, seed);
    IOSurfaceUnlock(picture, kIOSurfaceLockReadOnly, NULL);
    return wrong == 0;
}

/// This program once more, as somebody else: "stranger" may have nothing of the window, "guest" draws into it and ends, "neighbour" opens a window of its own
/// under the same number, which has nothing of the other's
static int another(const char *part, uint32_t number)
{
    char text[16]; snprintf(text, sizeof(text), "%u", number); const char *const arguments[] = {gSelf.UTF8String, part, text, NULL}; pid_t child; int status = -1;
    fflush(stdout);
    if (posix_spawn(&child, gSelf.UTF8String, NULL, NULL, (char *const *)arguments, environ) == 0) waitpid(child, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}
static int other(const char *part, uint32_t number)
{
    id<Drawable> drawable = [(id<Windows>)device() newGLDrawable]; uint64_t mode; uint32_t width, height; const BOOL guest = strcmp(part, "guest") == 0;
    CHECK(drawable != nil);
    if (strcmp(part, "neighbour") == 0) {
        io_connect_t window = windowOf(number); IOAccelSurfaceInformation information; uint64_t out; CHECK(shape(window, 64, 32) == KERN_SUCCESS);
        CHECK(pictureOf(window, 1) == NULL && pictureOf(window, 0) == NULL && control(window, 20, 1, &out) != KERN_SUCCESS && look(window, 6, &information) == KERN_SUCCESS && information.address[0] == 0);
        CHECK(attach(drawable, number) == 0 && drawable.width == 64 && drawable.height == 32); IOSurfaceRef front = [drawable lookupIOSurfaceAtIndex:1]; CHECK(front != NULL && IOSurfaceGetWidth(front) == 64);
        if (front != NULL) { draw(front, 99); IOSurfaceRef seen = pictureOf(window, 1); CHECK(drawn(seen, 99)); }
        return gFailed != 0;
    }
    const int result = attach(drawable, number);
    if (guest) {
        CHECK(result == 0); IOSurfaceRef front = [drawable lookupIOSurfaceAtIndex:1]; CHECK(front != NULL);
        if (front != NULL) draw(front, 77);
        _exit(gFailed != 0); // as a program that is killed: nothing is given back
    }
    CHECK(result != 0 && [drawable lookupIOSurfaceAtIndex:1] == NULL && [(id<Windows>)device() getSurfaceMode:&mode width:&width height:&height forId:number] != 0);
    io_connect_t ours = IO_OBJECT_NULL; CHECK(IOServiceOpen(gService, mach_task_self(), 0, &ours) == KERN_SUCCESS); // and past the plug-in
    const uint64_t take[] = {number, 1}; uint64_t port = 0; uint32_t outputs = 1; CHECK(IOConnectCallScalarMethod(ours, kBroadcomV3D71TakePicture, take, 2, &port, &outputs) != KERN_SUCCESS && port == 0);
    return gFailed != 0;
}

static void colour(id<MTLTexture> texture, double red, double green, double blue)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = texture; pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(red, green, blue, 1); static id<MTLCommandQueue> queue; if (queue == nil) queue = [device() newCommandQueue];
    id<MTLCommandBuffer> buffer = [queue commandBuffer]; [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding]; [buffer commit]; [buffer waitUntilCompleted];
    CHECK(buffer.status == MTLCommandBufferStatusCompleted);
}

static void oneWindow(void)
{
    const uint32_t number = kFirst; IOAccelSurfaceInformation information; uint64_t out; const BOOL works = ([(id<Windows>)device() info]->works & kBroadcomV3D71Works) != 0;
    io_connect_t window = windowOf(number); id<Drawable> drawable = [(id<Windows>)device() newGLDrawable]; CHECK(drawable != nil);
    CHECK(attach(drawable, number) != 0); // it has no size yet
    CHECK(shape(window, 641, 480) == KERN_SUCCESS && shape(window, -5, 480) != KERN_SUCCESS);
    CHECK(look(window, 6, &information) == KERN_SUCCESS && information.address[0] == 0 && information.width == 641 && information.height == 480);
    CHECK(control(window, 17, 0, &out) == KERN_SUCCESS && out == 2 && control(window, 20, 1, &out) != KERN_SUCCESS && control(window, 99, 0, &out) != KERN_SUCCESS);
    CHECK(look(window, 0, &information) != KERN_SUCCESS); // with addresses: there are none
    CHECK(attach(drawable, number) == 0 && drawable.width == 641 && drawable.height == 480 && drawable.surfaceWidth == 641 && drawable.surfaceHeight == 480);
    CHECK([drawable setDrawableSurface:number mode:0 colorDepthMode:15 face:0 level:0 volatile:0 fixedSource:0 scaleOptions:1 scaledWidth:0 scaledHeight:0] != 0);
    uint64_t mode = 0; uint32_t width = 0, height = 0; CHECK([(id<Windows>)device() getSurfaceMode:&mode width:&width height:&height forId:number] == 0 && (mode & 15) == 4 && width == 641 && height == 480);
    CHECK(attach(drawable, number) == 0);
    IOSurfaceRef back = [drawable lookupIOSurfaceAtIndex:0], front = [drawable lookupIOSurfaceAtIndex:1], again = [drawable lookupIOSurfaceAtIndex:1];
    CHECK(back != NULL && front != NULL && front == again && back != front && [drawable lookupIOSurfaceAtIndex:13] == NULL);
    if (back == NULL || front == NULL) return;
    draw(front, 1); draw(back, 2);
    IOSurfaceRef seen = pictureOf(window, 1), behind = pictureOf(window, 0); CHECK(drawn(seen, 1) && drawn(behind, 2)); CHECK(pictureOf(window, 2) == NULL);
    CHECK(look(window, 6, &information) == KERN_SUCCESS && information.address[0] != 0 && information.address[2] == 1 && information.pixelFormat == 4 && information.width == 641);
    CHECK(IOConnectCallMethod(window, kIOAccelSurfaceReadUnlock, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL) == KERN_SUCCESS);

    // what the renderer makes of a picture: a texture of these kinds, and the GPU's drawing is seen by the other end
    MTLTextureDescriptor *kind = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:641 height:480 mipmapped:NO]; kind.usage = 23; kind.storageMode = MTLStorageModeManaged;
    id<MTLTexture> texture = [device() newTextureWithDescriptor:kind iosurface:front plane:0]; CHECK(texture != nil);
    colour(texture, 1, 0, 0);
    if (works) { IOSurfaceLock(seen, kIOSurfaceLockReadOnly, NULL); const uint32_t *p = IOSurfaceGetBaseAddress(seen); CHECK(p[0] == 0xffff0000 && p[640] == 0xffff0000); IOSurfaceUnlock(seen, kIOSurfaceLockReadOnly, NULL); }
    CHECK(another("stranger", number) == 0);
    if (gOrdinary) { // (root's windows are WindowServer's to the kext: for the first program that comes, and the newest of a number counts)
        draw(front, 8); CHECK(another("neighbour", number) == 0); IOSurfaceRef still = pictureOf(window, 1); CHECK(drawn(still, 8) && attach(drawable, number) == 0 && drawable.width == 641);
        if (still != NULL) CFRelease(still);
    }

    // attached again without a change: the same pictures. Then another size: the old one stays to see until the next is there
    CHECK(attach(drawable, number) == 0); IOSurfaceRef same = [drawable lookupIOSurfaceAtIndex:1]; CHECK(same == front);
    draw(front, 3); CHECK(shape(window, 1300, 700) == KERN_SUCCESS); IOSurfaceRef old = pictureOf(window, 1); CHECK(drawn(old, 3));
    CHECK(look(window, 6, &information) == KERN_SUCCESS && information.address[0] != 0 && information.width == 641 && information.height == 480);
    CHECK(attach(drawable, number) == 0 && drawable.width == 1300 && drawable.height == 700); IOSurfaceRef larger = [drawable lookupIOSurfaceAtIndex:1]; CHECK(larger != NULL && larger != front);
    draw(larger, 4); IOSurfaceRef now = pictureOf(window, 1); CHECK(drawn(now, 4) && drawn(old, 3));
    CHECK(look(window, 6, &information) == KERN_SUCCESS && information.width == 1300 && information.height == 700);

    // a size of the program's own; another object for the same window has the same pictures
    CHECK([drawable setDrawableSurface:number mode:0 colorDepthMode:~0u face:0 level:0 volatile:0 fixedSource:1 scaleOptions:3 scaledWidth:320 scaledHeight:200] == 0 && drawable.width == 320 && drawable.height == 200);
    IOSurfaceRef own = [drawable lookupIOSurfaceAtIndex:1]; CHECK(own != NULL && IOSurfaceGetWidth(own) == 320 && IOSurfaceGetHeight(own) == 200);
    CHECK(attach(drawable, number) == 0 && drawable.width == 1300); IOSurfaceRef mine = [drawable lookupIOSurfaceAtIndex:1]; draw(mine, 5);
    id<Drawable> second = [(id<Windows>)device() newGLDrawable]; CHECK(attach(second, number) == 0); IOSurfaceRef shared = [second lookupIOSurfaceAtIndex:1]; CHECK(drawn(shared, 5) && IOSurfaceGetID(shared) == IOSurfaceGetID(mine));

    // WindowServer closes first: the program keeps what it has
    CHECK([second clearDrawable] == 0 && IOServiceClose(window) == KERN_SUCCESS); usleep(100000); CHECK(drawn(mine, 5) && attach(drawable, number) != 0); draw(mine, 6); CHECK(drawn(mine, 6) && [drawable clearDrawable] == 0);
    for (IOSurfaceRef *s = (IOSurfaceRef[]){back, front, again, seen, behind, same, old, larger, now, own, mine, shared, NULL}; *s != NULL; s++) CFRelease(*s);
}

/// The program ends first, and what it drew stays to see
static void aProgramThatEnds(void)
{
    io_connect_t window = windowOf(kFirst + 1); CHECK(shape(window, 200, 100) == KERN_SUCCESS && another("guest", kFirst + 1) == 0); usleep(100000);
    IOSurfaceRef left = pictureOf(window, 1); CHECK(drawn(left, 77)); if (left != NULL) CFRelease(left);
    CHECK(another("guest", kFirst + 1) == 0); // the next program may have it now
    CHECK(IOServiceClose(window) == KERN_SUCCESS);
}

static void manyWindows(int count)
{
    for (int i = 0; i < count; i++) @autoreleasepool {
        const uint32_t number = kFirst + 2 + (uint32_t)i; io_connect_t window = windowOf(number); CHECK(shape(window, 1000 + i % 9, 500) == KERN_SUCCESS); id<Drawable> drawable = [(id<Windows>)device() newGLDrawable];
        CHECK(attach(drawable, number) == 0); IOSurfaceRef picture = [drawable lookupIOSurfaceAtIndex:i & 1]; CHECK(picture != NULL); IOSurfaceRef seen = pictureOf(window, i & 1); CHECK(seen != NULL);
        if (picture != NULL) CFRelease(picture);
        if (seen != NULL) CFRelease(seen);
        if (i & 2) [drawable clearDrawable];
        CHECK(IOServiceClose(window) == KERN_SUCCESS);
    }
}

static int living(const char *class) // of the kernel's class, now
{
    int count = -1; NSString *command = [NSString stringWithFormat:@"/usr/sbin/ioclasscount %s", class]; FILE *f = popen(command.UTF8String, "r"); char line[200];
    while (f != NULL && fgets(line, sizeof(line), f) != NULL) { const char *is = strrchr(line, '='); if (is != NULL) count = atoi(is + 1); }
    if (f != NULL) pclose(f);
    return count;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0); gOrdinary = geteuid() != 0 && geteuid() != 88; gSelf = NSProcessInfo.processInfo.arguments[0];
        gService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator")); if (gService == IO_OBJECT_NULL) { printf("FAILED: no kext\n"); return 1; }
        if (argc == 3) return other(argv[1], (uint32_t)strtoul(argv[2], NULL, 10));
        if (([(id<Windows>)device() info]->works & kBroadcomV3D71Windows) == 0) { printf("FAILED: the kext has no windows: the machine was started with v3dgl=0\n"); return 1; }
        for (int type = 1; type < 0x30; type++) { io_connect_t made = IO_OBJECT_NULL; if (type != 0x20) CHECK(IOServiceOpen(gService, mach_task_self(), (uint32_t)type, &made) != KERN_SUCCESS); }
        const int surfaces = living("IOSurface"), clients = living("BroadcomV3D71SurfaceClient");
        oneWindow(); if (!gOrdinary) aProgramThatEnds(); else CHECK(another("stranger", kFirst + 1) == 0);
        manyWindows(500); usleep(500000);
        const int surfacesAfter = living("IOSurface"), clientsAfter = living("BroadcomV3D71SurfaceClient");
        printf("in the kernel: %d and %d surfaces, %d and %d windows, before and after 502 windows\n", surfaces, surfacesAfter, clients, clientsAfter);
        CHECK(clientsAfter == clients && surfacesAfter < surfaces + 20);
        printf("windows: as user %u, %d checks, %d failed: %s\n", geteuid(), gChecks, gFailed, gFailed == 0 ? "GOOD" : "BAD");
        return gFailed != 0;
    }
}
