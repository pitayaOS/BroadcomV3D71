// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fill.m
//
//  fill [<case>...]: what another program draws into an IOSurface is what this one samples, though the GPU makes the copy for sampling of it (fills() in BroadcomV3D71Texture.m). The other
//  program is one: this file once more ("fill writes"), which locks the surface, writes bytes and unlocks it; and where the surface has to go at once, this process itself. Each byte of a picture
//  follows from its place and the picture's number, a draw shows the texture pixel by pixel, and every byte of what it drew is compared. How many copies the GPU made says the driver
//  (BroadcomV3D71FillCounts): as many as there were pictures, and none with V3DFILL=0.
//
//    sizes   five formats, 3840 x 2160 and less, sizes that are no multiple of 64 or 16, rows further apart than they are long; two pictures each, and the second looked at twice
//    small   the same with sizes and distances by chance (FILLSEED), for V3DFILL=4096
//    planes  a surface of two planes, a texture for each; and one whose second plane begins where the GPU cannot (the processor copies that)
//    turns   three surfaces in turn; their textures stay, or are made anew for each picture
//    anew    one surface with a texture for each picture; then a surface for each picture, too
//    drawn   this program draws into the surface as well, in passes as large as it, smaller, and reading what they have drawn, and writes into a part of its texture: no more is copied than is old
//    half    looked at while the other program has written half of a picture, and when it is through
//    during  the other program writes the next picture while the GPU makes the copy: it is seen the next time
//    atonce  the other program writes the next picture just as the copy begins, FILLROUNDS (40) times: it is seen whole the next time
//    pool    the other program takes the surface for its next picture as soon as it is not in use (IOSurfaceIsInUse): the picture before it is shown whole
//    argued  the same with a texture that the draw finds in an argument buffer, named by useResource, and not named
//    givenup the copy is given up, by the program (setPurgeableState), for want of memory, and while a job has it: the GPU makes it again. And each piece of memory that it takes is refused in turn
//    dies    the other program ends between its lock and its unlock
//    letgo   texture and surface are let go of right after the commit, and another surface comes in their place
//    threads two threads look at one surface at the same time
//    limit   with V3DFILLMOST=40000000 and V3DFILLRESTS=600000: the second surface of 3840 x 2160 gets no address, and gets one when the first has gone
//    accident, inrow, always, shortage    passes that fail (BroadcomV3D71Rests.h), with V3DFILL=4096, each in a program of its own: one failure, and 1000 pictures (FILLPICTURES) after it; three in a row, after
//            which that shape rests for a second and another does not; a shape that always fails; and no room for the lists, which counts for nothing
//    leaves  this program ends while its jobs run (what a kext does then no software shows)
//    rest    more than five seconds, and a picture after them: for V3DPERF=1's line
//
//  FILLSMALL=1: all but `sizes` with small pictures. FILLLOW=1: one of the queues has a low rank. FILLLOOSE=1: the GPU may make more copies than there were pictures (V3DGIVEBACKAT, V3DSEEDONLY). With the V3D in software: tools/fill.sh.
//  On a Raspberry Pi: build/fill beside nothing else, as it is.
//
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <mach-o/dyld.h>
#import <stdatomic.h>

@interface NSObject (WhatMetalCalls)
- (BOOL)setGPUPriority:(NSUInteger)priority; // 0 high, 1 as usual, 2 and 3 low
@end
@interface NSObject (WhatTheDriverHas)
- (id)memory; // of a texture: where its pixels are
- (id)sampledMemory; // and its copy for sampling, if there is one
- (BOOL)mapped; // of memory: whether the GPU has an address for it
- (id)pool; // of the device: memory that waits for jobs
- (void)empty;
@end

#pragma mark Pictures

static const struct Kind { const char *name; MTLPixelFormat format; uint32_t bytes, code; } kKinds[] = {
    {"BGRA8", MTLPixelFormatBGRA8Unorm, 4, 'BGRA'}, {"RGBA8", MTLPixelFormatRGBA8Unorm, 4, 'RGBA'}, {"RGBA16F", MTLPixelFormatRGBA16Float, 8, 'RGhA'},
    {"R8", MTLPixelFormatR8Unorm, 1, 'L008'}, {"RG8", MTLPixelFormatRG8Unorm, 2, '2C08'}};
enum { kBGRA, kRGBA, kFloat, kR, kRG, kKindCount };

/// A row of a picture. Floats are numbers, and none so small that a GPU may take it for 0
static void row(uint32_t kind, uint32_t picture, uint32_t y, uint32_t width, uint8_t *to)
{
    const uint32_t start = y * 0x85ebca77u + picture * 0xc2b2ae3du, bytes = kKinds[kind].bytes;
    for (uint32_t x = 0; x < width; x++) {
        uint32_t v = x * 0x9e3779b1u ^ start;
        v = (v ^ v >> 15) * 0x2c1b3c6du;
        v ^= v >> 13;
        if (bytes == 1) {
            to[x] = (uint8_t)(v >> 24);
        } else if (bytes == 2) {
            ((uint16_t *)(void *)to)[x] = (uint16_t)(v >> 16);
        } else if (bytes == 4) {
            ((uint32_t *)(void *)to)[x] = v;
        } else {
            const uint32_t w = v * 0x297a2d39u ^ v >> 7;
            const uint16_t parts[4] = {(uint16_t)v, (uint16_t)(v >> 16), (uint16_t)w, (uint16_t)(w >> 16)};
            for (int k = 0; k < 4; k++) {
                ((uint16_t *)(void *)to)[4 * x + (uint32_t)k] = (uint16_t)((parts[k] & 0x83ff) | (1 + (parts[k] >> 10 & 31) % 30) << 10);
            }
        }
    }
}

#pragma mark The other program

struct Order { uint32_t surface, plane, kind, picture, from, to; uint32_t begins, ends, whenFree, dies; }; // rows `from` to `to`; `begins`, `ends`: the lock

static BOOL carriesOut(const struct Order *o, IOSurfaceRef surface)
{
    if (surface == NULL) {
        return NO;
    }
    for (int k = 0; o->whenFree && IOSurfaceIsInUse(surface); k++) {
        if (k == 1200000) { // a minute
            return NO;
        }
        usleep(50);
    }
    if (o->begins && IOSurfaceLock(surface, 0, NULL) != KERN_SUCCESS) {
        return NO;
    }
    uint8_t *const base = IOSurfaceGetBaseAddressOfPlane(surface, o->plane);
    const size_t distance = IOSurfaceGetBytesPerRowOfPlane(surface, o->plane);
    for (uint32_t y = o->from; y < o->to; y++) {
        row(o->kind, o->picture, y, (uint32_t)IOSurfaceGetWidthOfPlane(surface, o->plane), base + y * distance);
    }
    if (o->dies) {
        _exit(7);
    }
    return !o->ends || IOSurfaceUnlock(surface, 0, NULL) == KERN_SUCCESS;
}

/// The other process: orders from its input, a byte for each when it is done
static int writes(void)
{
    struct Order order;
    NSMutableDictionary<NSNumber *, id> *const known = [NSMutableDictionary dictionary];
    while (fread(&order, sizeof(order), 1, stdin) == 1) {
        if (known[@(order.surface)] == nil) {
            known[@(order.surface)] = CFBridgingRelease(IOSurfaceLookup(order.surface));
        }
        const char done = carriesOut(&order, (__bridge IOSurfaceRef)known[@(order.surface)]) ? 'y' : 'n';
        if (write(STDOUT_FILENO, &done, 1) != 1) {
            return 1;
        }
    }
    return 0;
}

#pragma mark What is seen

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue, gOther;
static id<MTLRenderPipelineState> gShows[kKindCount], gPaints, gMoves, gArgued;
static id<MTLArgumentEncoder> gArguments;
static _Atomic unsigned gWrong, gPictures;
static BOOL gOn, gLoose, gSmall;
static NSUInteger gLeast; // bytes of a picture from which on the GPU makes the copy
static const char *gCase = "";
static NSTask *gTask;

static void wrong(NSString *what)
{
    if (atomic_fetch_add(&gWrong, 1) < 40) {
        printf("fill: %s: WRONG: %s\n", gCase, what.UTF8String);
        fflush(stdout);
    }
}

enum { kNots = 9, kNotRows = 3, kNotParts = 4, kNotMost = 6, kNotNoAddress = 7 }; // as in fills()
struct Counts { uint64_t byGPU, not[kNots]; };
static void (*told(const char *name))(uint64_t *)
{
    void (*tell)(uint64_t *) = NULL;
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            tell = (void (*)(uint64_t *))dlsym(dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY), name);
        }
    }
    return tell;
}

/// Areas of 64 x 64 that passes without a draw have copied, whoever asked: the copy of a texture that this program has drawn into is made by -makesRight:of:, not by fills(), and V3DFILL says nothing of that
static uint64_t brought(void)
{
    uint64_t all[8] = {0};
    void (*const tell)(uint64_t *) = told("BroadcomV3D71TogetherCounts");
    if (tell == NULL) {
        wrong(@"the driver has no BroadcomV3D71TogetherCounts");
        exit(1);
    }
    tell(all);
    return all[6];
}

static struct Counts counts(void)
{
    static void (*tell)(uint64_t *);
    tell = tell ?: told("BroadcomV3D71FillCounts");
    struct Counts now = {0};
    if (tell == NULL) {
        wrong(@"the driver has no BroadcomV3D71FillCounts");
        exit(1);
    }
    tell(&now.byGPU);
    return now;
}

/// So many copies the GPU has made since then
static void counted(struct Counts before, uint64_t many, NSString *what)
{
    const uint64_t made = counts().byGPU - before.byGPU;
    const uint64_t right = gOn ? many : 0;
    if (gOn && gLoose ? made < right : made != right) {
        wrong([NSString stringWithFormat:@"%@: %llu copies by the GPU, not %llu", what, made, right]);
    }
}

/// Whether the GPU makes the copy of such a picture. (Of very few areas of 64 x 64 it does not: nothing is said of these)
static BOOL isFor(uint32_t kind, uint32_t width, uint32_t height)
{
    return (NSUInteger)width * height * kKinds[kind].bytes >= gLeast && (width + 63) / 64 * ((height + 63) / 64) >= 16;
}

static IOSurfaceRef surfaceOf(uint32_t kind, uint32_t width, uint32_t height, uint32_t more)
{
    const uint32_t bytes = kKinds[kind].bytes, distance = (width * bytes + 63) / 64 * 64 + more;
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @(bytes),
        (id)kIOSurfaceBytesPerRow : @(distance), (id)kIOSurfacePixelFormat : @(kKinds[kind].code), (id)kIOSurfaceIsGlobal : @YES});
    if (surface == NULL || IOSurfaceGetBytesPerRow(surface) != distance) {
        wrong([NSString stringWithFormat:@"no surface of %u x %u, %s, rows %u bytes apart", width, height, kKinds[kind].name, distance]);
        exit(1);
    }
    return surface;
}

static id<MTLTexture> textureOf(IOSurfaceRef surface, uint32_t kind, uint32_t plane, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kKinds[kind].format width:IOSurfaceGetWidthOfPlane(surface, plane) height:IOSurfaceGetHeightOfPlane(surface, plane) mipmapped:NO];
    d.usage = usage;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d iosurface:surface plane:plane];
    if (texture == nil) {
        wrong([NSString stringWithFormat:@"no texture of %lu x %lu, %s, over a surface", (unsigned long)d.width, (unsigned long)d.height, kKinds[kind].name]);
        exit(1);
    }
    return texture;
}

static void starts(void)
{
    gTask = [NSTask new];
    gTask.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
    gTask.arguments = @[@"writes"];
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    [environment removeObjectForKey:@"DYLD_INSERT_LIBRARIES"]; // it has nothing to do with the GPU
    gTask.environment = environment;
    gTask.standardInput = [NSPipe pipe];
    gTask.standardOutput = [NSPipe pipe];
    NSError *error = nil;
    if (![gTask launchAndReturnError:&error]) {
        wrong([NSString stringWithFormat:@"no second process: %@", error.localizedDescription]);
        exit(1);
    }
}

static void tells(struct Order order)
{
    if (gTask == nil) {
        starts();
    }
    [[gTask.standardInput fileHandleForWriting] writeData:[NSData dataWithBytes:&order length:sizeof(order)]];
}

static void hears(void)
{
    char said = 0;
    if (read([gTask.standardOutput fileHandleForReading].fileDescriptor, &said, 1) != 1 || said != 'y') {
        wrong(said == 'n' ? @"the other program could not write (it does not find the surface, or the surface stays in use)" : @"the other program is gone");
        exit(1);
    }
}

static struct Order whole(IOSurfaceRef surface, uint32_t kind, uint32_t plane, uint32_t picture)
{
    return (struct Order){.surface = IOSurfaceGetID(surface), .plane = plane, .kind = kind, .picture = picture, .to = (uint32_t)IOSurfaceGetHeightOfPlane(surface, plane), .begins = 1, .ends = 1};
}

/// Another program writes a picture; or this one, past Metal
static void writesPicture(IOSurfaceRef surface, uint32_t kind, uint32_t plane, uint32_t picture, BOOL here)
{
    const struct Order order = whole(surface, kind, plane, picture);
    if (!here) {
        tells(order);
        hears();
    } else if (!carriesOut(&order, surface)) {
        wrong(@"the surface could not be written");
    }
}

@interface Look : NSObject {
@public
    id<MTLCommandBuffer> buffer;
    id<MTLTexture> to;
    uint32_t kind;
    BOOL none; // there was no encoder, which tells the program that memory is short
}
@end
@implementation Look
@end

/// What a draw that shows a texture draws into
static Look *lookOf(id<MTLTexture> texture, uint32_t kind)
{
    Look *const look = [Look new];
    @autoreleasepool {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kKinds[kind].format width:texture.width height:texture.height mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        look->to = [gDevice newTextureWithDescriptor:d];
        look->kind = kind;
    }
    return look;
}

/// That draw, committed
enum How { kBound, kArgued, kUnnamed }; // set for the draw; in an argument buffer, and named by useResource; or in one, and not named
static void draws(Look *look, id<MTLCommandQueue> queue, id<MTLTexture> texture, enum How how)
{
    @autoreleasepool {
        look->buffer = [queue commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = look->to;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [look->buffer renderCommandEncoderWithDescriptor:pass];
        look->none = e == nil;
        if (how != kBound) {
            id<MTLBuffer> const arguments = [gDevice newBufferWithLength:gArguments.encodedLength options:0];
            [gArguments setArgumentBuffer:arguments offset:0];
            [gArguments setTexture:texture atIndex:0];
            [e setRenderPipelineState:gArgued];
            [e setFragmentBuffer:arguments offset:0 atIndex:0];
            if (how == kArgued) {
                [e useResource:texture usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            }
        } else {
            [e setRenderPipelineState:gShows[look->kind]];
            [e setFragmentTexture:texture atIndex:0];
        }
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        [look->buffer commit];
    }
}

static Look *looksHow(id<MTLCommandQueue> queue, id<MTLTexture> texture, uint32_t kind, enum How how)
{
    Look *const look = lookOf(texture, kind);
    draws(look, queue, texture, how);
    return look;
}

static Look *looksIn(id<MTLCommandQueue> queue, id<MTLTexture> texture, uint32_t kind)
{
    return looksHow(queue, texture, kind, kBound);
}

static Look *looks(id<MTLTexture> texture, uint32_t kind)
{
    return looksIn(gQueue, texture, kind);
}

/// Rows above `split` are of picture `upper`, the others of `lower`; `either`: each pixel is of one or the other. `box`: left, top, width, height of what has one colour instead.
/// `image`, if not nil: all of it, BGRA8
struct Want { uint32_t upper, lower, split; BOOL either; uint32_t box[4]; uint8_t colour[4]; __unsafe_unretained NSData *image; };
static struct Want all(uint32_t picture) { return (struct Want){.upper = picture, .lower = picture}; }

static void shows(Look *look, struct Want want, NSString *what)
{
    @autoreleasepool {
        [look->buffer waitUntilCompleted];
        const uint32_t width = (uint32_t)look->to.width, height = (uint32_t)look->to.height, bytes = kKinds[look->kind].bytes;
        NSString *const which = [NSString stringWithFormat:@"%@ (%u x %u, %s, picture %u)", what, width, height, kKinds[look->kind].name, want.upper];
        if (look->none || look->buffer.status != MTLCommandBufferStatusCompleted) {
            wrong([NSString stringWithFormat:@"%@: %@", which, look->none ? @"there was no encoder" : [@"the command buffer failed: " stringByAppendingString:look->buffer.error.localizedDescription ?: @"without a reason"]]);
        }
        NSMutableData *const got = [NSMutableData dataWithLength:(NSUInteger)width * height * bytes], *const first = [NSMutableData dataWithLength:width * bytes], *const second = [NSMutableData dataWithLength:width * bytes];
        [look->to getBytes:got.mutableBytes bytesPerRow:width * bytes fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        uint64_t others = 0, before = 0; // `before`: those of them that are as in the picture before this one
        uint32_t x0 = 0, y0 = 0, y1 = 0;
        for (uint32_t y = 0; y < height; y++) {
            const uint8_t *const line = (const uint8_t *)got.bytes + (size_t)y * width * bytes;
            uint8_t *const right = first.mutableBytes;
            row(look->kind, want.either || y < want.split ? want.upper : want.lower, y, width, right);
            if (want.image != nil) {
                memcpy(right, (const uint8_t *)want.image.bytes + (size_t)y * width * bytes, width * bytes);
            }
            for (uint32_t x = want.box[0]; y >= want.box[1] && y < want.box[1] + want.box[3] && x < want.box[0] + want.box[2]; x++) {
                memcpy(right + x * bytes, want.colour, bytes);
            }
            if (memcmp(line, right, width * bytes) == 0) {
                continue;
            }
            row(look->kind, want.either ? want.lower : want.upper - 1, y, width, second.mutableBytes);
            for (uint32_t x = 0; x < width; x++) {
                if (memcmp(line + x * bytes, right + x * bytes, bytes) != 0 && (!want.either || memcmp(line + x * bytes, (const uint8_t *)second.bytes + x * bytes, bytes) != 0)) {
                    x0 = others == 0 ? x : x0;
                    y0 = others == 0 ? y : y0;
                    y1 = y;
                    others++;
                    before += memcmp(line + x * bytes, (const uint8_t *)second.bytes + x * bytes, bytes) == 0;
                }
            }
        }
        if (others != 0) {
            wrong([NSString stringWithFormat:@"%@: %llu of %llu pixels are others, the first at %u, %u, the last in row %u; %llu of them are the picture's before it", which, others, (uint64_t)width * height, x0, y0, y1, before]);
        }
        atomic_fetch_add(&gPictures, 1);
    }
}

/// A rectangle over what is there. `width`, `height`: the pass is no larger than that; 0: it is as large as the texture. `moved`, if not NULL: and then, behind a barrier, the same pass shows in that other
/// rectangle (left, top, width, height) what the texture has so much further to the left and above (its last two)
static void paintsIn(id<MTLTexture> into, const uint32_t box[4], const uint8_t colour[4], uint32_t width, uint32_t height, const uint32_t *moved)
{
    @autoreleasepool {
        const float bgra[4] = {colour[2] / 255.f, colour[1] / 255.f, colour[0] / 255.f, colour[3] / 255.f};
        id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = into;
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.renderTargetWidth = width;
        pass.renderTargetHeight = height;
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:gPaints];
        [e setScissorRect:(MTLScissorRect){box[0], box[1], box[2], box[3]}];
        [e setFragmentBytes:bgra length:sizeof(bgra) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        if (moved != NULL) {
            [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
            [e setRenderPipelineState:gMoves];
            [e setScissorRect:(MTLScissorRect){moved[0], moved[1], moved[2], moved[3]}];
            [e setFragmentBytes:&moved[4] length:2 * sizeof(moved[4]) atIndex:0];
            [e setFragmentTexture:into atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [e endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.status != MTLCommandBufferStatusCompleted) {
            wrong(@"the program's own draw into the surface failed");
        }
    }
}

static void paints(id<MTLTexture> into, const uint32_t box[4], const uint8_t colour[4])
{
    paintsIn(into, box, colour, 0, 0, NULL);
}

#pragma mark The cases

static const MTLTextureUsage kRead = MTLTextureUsageShaderRead;
static uint32_t across(void) { return gSmall ? 520 : 1920; }
static uint32_t down(void) { return gSmall ? 280 : 1080; }

static uint64_t gChance = 1;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}

static void size(uint32_t kind, uint32_t width, uint32_t height, uint32_t more, BOOL here)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kind, width, height, more);
        id<MTLTexture> texture = textureOf(surface, kind, 0, kRead);
        const struct Counts before = counts();
        NSString *const what = [NSString stringWithFormat:@"rows %zu bytes apart", IOSurfaceGetBytesPerRow(surface)];
        writesPicture(surface, kind, 0, width + 1, here);
        shows(looks(texture, kind), all(width + 1), what);
        writesPicture(surface, kind, 0, width + 2, here);
        shows(looks(texture, kind), all(width + 2), [what stringByAppendingString:@", the second"]);
        shows(looks(texture, kind), all(width + 2), [what stringByAppendingString:@", the second once more"]);
        if (isFor(kind, width, height)) {
            counted(before, 2, [NSString stringWithFormat:@"two pictures of %u x %u, %s", width, height, kKinds[kind].name]);
        }
        CFRelease(surface);
    }
}

static void sizes(void)
{
    size(kBGRA, 3840, 2160, 0, NO);
    size(kRGBA, 1800, 1200, 0, NO);
    size(kBGRA, 1920, 1080, 256, NO);
    size(kFloat, 1920, 1080, 0, NO);
    size(kFloat, 3840, 2160, 0, YES);
    size(kR, 3840, 2160, 0, NO);
    size(kRG, 1920, 1080, 128, NO);
    size(kBGRA, 1807, 1203, 64, YES);
    size(kRGBA, 1001, 777, 1024, NO);
    size(kR, 1923, 1081, 0, YES);
    size(kRG, 1366, 769, 0, NO);
    size(kFloat, 1025, 771, 192, YES);
    size(kBGRA, 3840, 2001, 0, NO);
    size(kRGBA, 1920, 1081, 0, NO);
}

static void small(void)
{
    gChance = getenv("FILLSEED") != NULL ? strtoull(getenv("FILLSEED"), NULL, 0) : 1;
    for (uint32_t i = 0; i < 60; i++) {
        size(i % kKindCount, 1 + oneOf(700), 1 + oneOf(500), 16 * oneOf(20), oneOf(2) == 0);
    }
}

static void planesAt(uint32_t more, BOOL fits) // so many bytes behind the first plane begins the second
{
    @autoreleasepool {
        const uint32_t width = gSmall ? 1040 : 3840, height = gSmall ? 560 : 2160, first = (width + 63) / 64 * 64 + 64, second = first + 64, at = first * height + more;
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfacePixelFormat : @((uint32_t)'420f'), (id)kIOSurfaceIsGlobal : @YES,
            (id)kIOSurfaceAllocSize : @(at + second * (height / 2)), (id)kIOSurfacePlaneInfo : @[
                @{(id)kIOSurfacePlaneWidth : @(width), (id)kIOSurfacePlaneHeight : @(height), (id)kIOSurfacePlaneBytesPerElement : @1, (id)kIOSurfacePlaneBytesPerRow : @(first), (id)kIOSurfacePlaneOffset : @0,
                  (id)kIOSurfacePlaneSize : @(first * height)},
                @{(id)kIOSurfacePlaneWidth : @(width / 2), (id)kIOSurfacePlaneHeight : @(height / 2), (id)kIOSurfacePlaneBytesPerElement : @2, (id)kIOSurfacePlaneBytesPerRow : @(second), (id)kIOSurfacePlaneOffset : @(at),
                  (id)kIOSurfacePlaneSize : @(second * (height / 2))}]});
        if (surface == NULL) {
            wrong(@"no surface of two planes");
            return;
        }
        id<MTLTexture> const light = textureOf(surface, kR, 0, kRead), colours = textureOf(surface, kRG, 1, kRead);
        if ((size_t)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, 1) - (uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, 0)) != at) {
            wrong(@"the second plane is not where it was asked for");
        }
        for (uint32_t n = 1; n <= 3; n++) {
            const struct Counts before = counts();
            writesPicture(surface, kR, 0, n, NO);
            writesPicture(surface, kRG, 1, 100 + n, NO);
            shows(looks(light, kR), all(n), @"the first plane");
            shows(looks(colours, kRG), all(100 + n), @"the second plane");
            if (isFor(kRG, width / 2, height / 2)) {
                counted(before, fits ? 2 : 1, @"two planes");
                if (gOn && !fits && counts().not[kNotRows] == before.not[kNotRows]) {
                    wrong(@"nothing is said of rows that do not lie as the GPU needs them");
                }
                if (gOn && ([[(id)colours memory] mapped] != fits || ![[(id)light memory] mapped])) {
                    wrong(fits ? @"a plane that the GPU copied has no address" : @"a plane that the GPU cannot copy was given an address, for which its pages are held");
                }
            }
        }
        CFRelease(surface);
    }
}

static void planes(void)
{
    planesAt(192, YES);
    planesAt(208, NO);
}

static void turns(void)
{
    for (int way = 0; way < 2; way++) {
        IOSurfaceRef surfaces[3];
        id<MTLTexture> textures[3];
        for (int k = 0; k < 3; k++) {
            surfaces[k] = surfaceOf(kBGRA, across(), down(), 0);
            textures[k] = way == 0 ? textureOf(surfaces[k], kBGRA, 0, kRead) : nil;
        }
        const struct Counts before = counts();
        for (uint32_t n = 0; n < 9; n++) {
            @autoreleasepool {
                writesPicture(surfaces[n % 3], kBGRA, 0, 200 + n, NO);
                shows(looks(textures[n % 3] ?: textureOf(surfaces[n % 3], kBGRA, 0, kRead), kBGRA), all(200 + n), way == 0 ? @"three in turn" : @"three in turn, a texture for each picture");
            }
        }
        counted(before, 9, @"nine pictures in three surfaces");
        for (int k = 0; k < 3; k++) {
            CFRelease(surfaces[k]);
        }
    }
}

static void anew(void)
{
    IOSurfaceRef surface = surfaceOf(kBGRA, gSmall ? 450 : 1800, gSmall ? 300 : 1200, 64);
    struct Counts before = counts();
    for (uint32_t n = 0; n < 6; n++) {
        @autoreleasepool {
            writesPicture(surface, kBGRA, 0, 300 + n, NO);
            shows(looks(textureOf(surface, kBGRA, 0, kRead), kBGRA), all(300 + n), @"a texture for each picture");
        }
    }
    counted(before, 6, @"a texture for each of six pictures");
    CFRelease(surface);
    before = counts();
    for (uint32_t n = 0; n < 6; n++) {
        @autoreleasepool {
            IOSurfaceRef other = surfaceOf(kBGRA, gSmall ? 450 : 1800, gSmall ? 300 : 1200, 64);
            writesPicture(other, kBGRA, 0, 310 + n, YES);
            shows(looks(textureOf(other, kBGRA, 0, kRead), kBGRA), all(310 + n), @"a surface for each picture");
            CFRelease(other);
        }
    }
    counted(before, 6, @"a surface for each of six pictures");
}

static void drawn(void)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead | MTLTextureUsageRenderTarget);
        const uint32_t box[4] = {across() / 5 + 3, down() / 4 + 1, across() / 3, down() / 3};
        const uint8_t colour[4] = {0x11, 0x77, 0xcc, 0xff}, other[4] = {0xee, 0x20, 0x31, 0xff};
        const uint64_t before = brought(), cells = (uint64_t)((across() + 63) / 64) * ((down() + 63) / 64);
        const struct Counts then = counts();
        struct Want want = all(400);
        memcpy(want.box, box, sizeof(box));
        NSMutableData *const bytes = [NSMutableData dataWithLength:4 * box[2] * box[3]];
        memset_pattern4(bytes.mutableBytes, other, bytes.length);
        // Before the program has drawn into it: of what it wrote into a part no more is copied than that part, by the processor. Twice: the second time the GPU makes a copy anew that the processor wrote into
        for (uint32_t n = 390; n < 392; n++) {
            writesPicture(surface, kBGRA, 0, n, NO);
            shows(looks(texture, kBGRA), all(n), @"before the program writes into a part");
            [texture replaceRegion:MTLRegionMake2D(box[0], box[1], box[2], box[3]) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:4 * box[2]];
            memcpy(want.colour, other, 4);
            want.upper = want.lower = n;
            const struct Counts parts = counts();
            shows(looks(texture, kBGRA), want, @"the program wrote into a part, and has drawn nothing yet");
            if (gOn && !gLoose && (counts().byGPU != parts.byGPU || counts().not[kNotParts] != parts.not[kNotParts] + 1)) {
                wrong(@"the GPU copied all of a surface of which only a part was old");
            }
        }
        for (int round = 0; round < 2; round++) {
            const uint32_t n = 400 + 10 * (uint32_t)round;
            memcpy(want.colour, colour, 4);
            writesPicture(surface, kBGRA, 0, n, NO);
            const uint64_t asked = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            shows(looks(texture, kBGRA), all(n), @"before the program draws into it");
            const uint64_t areas = brought(), pictures = counts().byGPU;
            paints(texture, box, colour);
            const BOOL soon = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - asked < 1800000000; // the driver stores into a copy that was sampled within two seconds, and this V3D may take longer
            want.upper = want.lower = n;
            shows(looks(texture, kBGRA), want, @"after the program's own draw");
            if (!gLoose && soon && (4 * (brought() - areas) > 3 * cells || counts().byGPU != pictures)) { // (the draw covers a ninth of it)
                wrong([NSString stringWithFormat:@"%llu of %llu areas were copied after a small draw", brought() - areas, cells]);
            }
            writesPicture(surface, kBGRA, 0, n + 1, NO);
            shows(looks(texture, kBGRA), all(n + 1), @"another program's picture over the draw");
            writesPicture(surface, kBGRA, 0, n + 2, NO);
            paints(texture, box, colour); // nobody has looked between the two
            want.upper = want.lower = n + 2;
            shows(looks(texture, kBGRA), want, @"another program's picture, and at once a draw");
            writesPicture(surface, kBGRA, 0, n + 3, NO);
            shows(looks(texture, kBGRA), all(n + 3), @"another program's picture after both");
            [texture replaceRegion:MTLRegionMake2D(box[0], box[1], box[2], box[3]) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:4 * box[2]];
            memcpy(want.colour, other, 4);
            want.upper = want.lower = n + 3;
            shows(looks(texture, kBGRA), want, @"after the program's own write into a part");
            writesPicture(surface, kBGRA, 0, n + 4, NO);
            [texture replaceRegion:MTLRegionMake2D(box[0], box[1], box[2], box[3]) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:4 * box[2]];
            want.upper = want.lower = n + 4;
            shows(looks(texture, kBGRA), want, @"another program's picture, and at once a write into a part");
        }
        // A pass that is smaller than the surface: what is beyond it stays, in the rows and in the copy
        const uint32_t width = across() - 3 * 64 - 17, height = down() - 64 - 9, corner[4] = {width - 90, height - 50, 90, 50};
        writesPicture(surface, kBGRA, 0, 430, NO);
        shows(looks(texture, kBGRA), all(430), @"before a pass that is smaller than the surface");
        paintsIn(texture, corner, colour, width, height, NULL);
        want.upper = want.lower = 430;
        memcpy(want.box, corner, sizeof(corner));
        memcpy(want.colour, colour, 4);
        shows(looks(texture, kBGRA), want, @"after a pass that is smaller than the surface");
        writesPicture(surface, kBGRA, 0, 431, NO);
        paintsIn(texture, corner, colour, width, height, NULL);
        want.upper = want.lower = 431;
        shows(looks(texture, kBGRA), want, @"another program's picture, and at once a pass that is smaller than the surface");
        // A pass that reads behind a barrier what it has drawn: the box, and what is beside it, once more further down
        for (uint32_t n = 440; n < 442; n++) {
            const uint32_t moved[6] = {box[0] - 35, box[1] + box[3] + 10, box[2], box[3], 5, box[3] + 30};
            writesPicture(surface, kBGRA, 0, n, NO);
            if (n == 440) { // once with a copy that is as the picture, and once with an old one
                shows(looks(texture, kBGRA), all(n), @"before a pass that reads what it draws");
            }
            paintsIn(texture, box, colour, 0, 0, moved);
            NSMutableData *const image = [NSMutableData dataWithLength:4ull * across() * down()];
            uint32_t *const pixels = image.mutableBytes;
            for (uint32_t y = 0; y < down(); y++) {
                row(kBGRA, n, y, across(), (uint8_t *)(pixels + (size_t)y * across()));
                for (uint32_t x = box[0]; y >= box[1] && y < box[1] + box[3] && x < box[0] + box[2]; x++) {
                    memcpy(&pixels[(size_t)y * across() + x], colour, 4);
                }
            }
            for (uint32_t y = moved[1]; y < moved[1] + moved[3]; y++) { // (it reads nothing that it writes)
                memcpy(&pixels[(size_t)y * across() + moved[0]], &pixels[(size_t)(y - moved[5]) * across() + moved[0] - moved[4]], 4 * moved[2]);
            }
            struct Want both = all(n);
            both.image = image;
            shows(looks(texture, kBGRA), both, @"a pass that reads behind a barrier what it has drawn");
        }
        const uint64_t made = brought() - before;
        printf("fill: drawn: the GPU copied %llu areas of 64 x 64, a picture has %llu; %llu whole pictures of them by fills()\n", made, cells, counts().byGPU - then.byGPU);
        if (gOn && made < 8 * cells) { // ten pictures of the other program's, some without what this one drew over them at once
            wrong(@"the GPU copied too little of a surface that is drawn into as well");
        }
        CFRelease(surface);
    }
}

static void half(void)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        writesPicture(surface, kBGRA, 0, 500, NO);
        shows(looks(texture, kBGRA), all(500), @"the first");
        for (uint32_t n = 501; n < 504; n++) {
            struct Order order = whole(surface, kBGRA, 0, n);
            order.to = down() / 2 + 7;
            order.ends = 0;
            tells(order);
            hears();
            shows(looks(texture, kBGRA), (struct Want){.upper = n, .lower = n - 1, .split = order.to}, @"while the other program has written half of it");
            order.from = order.to;
            order.to = down();
            order.begins = 0;
            order.ends = 1;
            tells(order);
            hears();
            shows(looks(texture, kBGRA), all(n), @"when the other program is through");
        }
        CFRelease(surface);
    }
}

static void during(void)
{
    @autoreleasepool {
        const uint32_t width = gSmall ? 1040 : 3840, height = gSmall ? 560 : 2160;
        IOSurfaceRef surface = surfaceOf(kBGRA, width, height, 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        writesPicture(surface, kBGRA, 0, 600, NO);
        shows(looks(texture, kBGRA), all(600), @"the first");
        // how long a copy takes from the commit on
        writesPicture(surface, kBGRA, 0, 601, NO);
        const struct Counts before = counts();
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        Look *look = looks(texture, kBGRA);
        while (counts().byGPU == before.byGPU && look->buffer.status < MTLCommandBufferStatusCompleted) {
            usleep(20);
        }
        const uint64_t took = gOn ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began : 20000000;
        shows(look, all(601), @"the second");
        unsigned within = 0;
        for (uint32_t k = 0; k < 6; k++) {
            const uint32_t n = 610 + 2 * k;
            writesPicture(surface, kBGRA, 0, n, NO);
            const struct Counts then = counts();
            look = looks(texture, kBGRA);
            usleep((useconds_t)(took * k / 6 / 1000));
            within += counts().byGPU == then.byGPU && look->buffer.status < MTLCommandBufferStatusCompleted;
            writesPicture(surface, kBGRA, 0, n + 1, NO);
            shows(look, (struct Want){.upper = n, .lower = n + 1, .either = YES}, @"each pixel old or new");
            shows(looks(texture, kBGRA), all(n + 1), @"the one that came while the copy was made");
        }
        printf("fill: during: a copy took %.1f ms from the commit on; %u of 6 pictures came before it was done\n", (double)took / 1e6, within);
        if (gOn && within < 2) {
            wrong(@"too few pictures came while the copy was made: this says nothing");
        }
        CFRelease(surface);
    }
}

/// A draw of 16 x 16 pixels: the whole copy is made for it all the same
static id<MTLCommandBuffer> touches(id<MTLTexture> texture)
{
    @autoreleasepool {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:d];
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:gShows[kBGRA]];
        [e setFragmentTexture:texture atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        [buffer commit];
        return buffer;
    }
}

static void atonce(void)
{
    @autoreleasepool {
        const unsigned rounds = getenv("FILLROUNDS") != NULL ? (unsigned)atoi(getenv("FILLROUNDS")) : 40;
        IOSurfaceRef surface = surfaceOf(kBGRA, 1040, 560, 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        writesPicture(surface, kBGRA, 0, 1600, NO);
        shows(looks(texture, kBGRA), all(1600), @"the first");
        for (unsigned k = 0; k < rounds; k++) {
            const uint32_t n = 1602 + 2 * k;
            writesPicture(surface, kBGRA, 0, n - 1, NO);
            const struct Order order = whole(surface, kBGRA, 0, n);
            id<MTLCommandBuffer> buffer;
            if (k % 2 == 0) { // the other program is a little before the copy, or a little after its begin: the two meet somewhere in the picture
                tells(order);
                usleep(oneOf(300));
                buffer = touches(texture);
            } else {
                buffer = touches(texture);
                tells(order);
            }
            hears();
            [buffer waitUntilCompleted];
            shows(looks(texture, kBGRA), all(n), @"the one that was written as the copy began");
        }
        CFRelease(surface);
    }
}

static void pools(enum How how)
{
    @autoreleasepool {
        const uint32_t width = gSmall ? 1040 : 3840, height = gSmall ? 560 : 2160;
        IOSurfaceRef surface = surfaceOf(kBGRA, width, height, 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        writesPicture(surface, kBGRA, 0, 700, NO);
        for (uint32_t n = 700; n < 706; n++) {
            Look *const look = looksHow(gQueue, texture, kBGRA, how);
            if (!IOSurfaceIsInUse(surface)) { // (the draw of such a picture takes far longer than the way to here)
                wrong(@"the surface is not in use right after the commit");
            }
            struct Order order = whole(surface, kBGRA, 0, n + 1);
            order.whenFree = 1;
            tells(order);
            shows(look, all(n), @"while the other program waits for the surface");
            hears();
        }
        shows(looks(texture, kBGRA), all(706), @"the last");
        if (IOSurfaceIsInUse(surface)) {
            wrong(@"the surface stays in use");
        }
        CFRelease(surface);
    }
}

static void pool(void) { pools(kBound); }
static void argued(void) { pools(kArgued); pools(kUnnamed); }

/// Whether the driver has let go of the copy for sampling. To be asked once: who asks while somebody still has it brings it back, and so this waits until no job is left that had it
static BOOL losesCopy(id<MTLTexture> texture)
{
    @autoreleasepool {
        usleep(30000);
        return [(id)texture sampledMemory] == nil;
    }
}

static void givenup(void)
{
    enum { kSurfaces = 4, kSide = 512 }; // 1 MiB each
    IOSurfaceRef surfaces[kSurfaces];
    NSMutableArray<id<MTLTexture>> *const textures = [NSMutableArray array];
    uint32_t n = 1700, shown[kSurfaces];
    for (int k = 0; k < kSurfaces; k++) {
        surfaces[k] = surfaceOf(kBGRA, kSide, kSide, 0);
        [textures addObject:textureOf(surfaces[k], kBGRA, 0, kRead)];
        shown[k] = n++;
        writesPicture(surfaces[k], kBGRA, 0, shown[k], YES);
        shows(looks(textures[k], kBGRA), all(shown[k]), @"the first");
    }
    // By the program: the same picture, which nobody has written anew, is copied once more
    id<MTLTexture> const one = textures[0];
    struct Counts before = counts();
    [one setPurgeableState:MTLPurgeableStateVolatile];
    [one setPurgeableState:MTLPurgeableStateNonVolatile];
    shows(looks(one, kBGRA), all(shown[0]), @"when it was only volatile");
    counted(before, 0, @"a copy that was only volatile");
    [one setPurgeableState:MTLPurgeableStateEmpty];
    if (!losesCopy(one)) {
        wrong(@"the copy is still there when the texture was given up");
    }
    [one setPurgeableState:MTLPurgeableStateNonVolatile];
    shows(looks(one, kBGRA), all(shown[0]), @"given up by the program");
    counted(before, 1, @"a copy that was given up");
    // While a job has it: before the copy is made, while the GPU makes it, and while it is sampled
    static const useconds_t waits[] = {0, 1000, 3000, 6000, 10000, 20000, 60000, 120000};
    for (size_t k = 0; k < sizeof(waits) / sizeof(waits[0]); k++) {
        shown[0] = n++;
        writesPicture(surfaces[0], kBGRA, 0, shown[0], NO);
        Look *const look = looks(one, kBGRA);
        usleep(waits[k]);
        [one setPurgeableState:MTLPurgeableStateEmpty];
        [one setPurgeableState:MTLPurgeableStateNonVolatile];
        shows(look, all(shown[0]), @"given up while a job has it");
        shows(looks(one, kBGRA), all(shown[0]), @"given up while a job had it");
    }
    void (*const none)(unsigned, unsigned) = (void (*)(unsigned, unsigned))dlsym(RTLD_DEFAULT, "softNone");
    unsigned (*const asks)(void) = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "softAsks");
    if (none == NULL || asks == NULL) {
        printf("fill: givenup: memory is short when it is to only in the V3D in software\n");
    } else {
        // For want of memory: the kext refuses twice, and all copies go
        for (int k = 0; k < kSurfaces; k++) {
            shows(looks(textures[k], kBGRA), all(shown[k]), @"before memory is short");
        }
        before = counts();
        none(0, 2);
        id<MTLBuffer> const buffer = [gDevice newBufferWithLength:16 << 20 options:0];
        const BOOL there = buffer.contents != NULL && buffer.gpuAddress != 0; // (it may be made only now)
        none(UINT32_MAX, 0);
        for (int k = 0; k < kSurfaces; k++) {
            if (!there || !losesCopy(textures[k])) {
                wrong(@"memory was short, and a copy that nobody has is still there, or the program got no buffer");
            }
        }
        for (int k = 0; k < kSurfaces; k++) {
            shows(looks(textures[k], kBGRA), all(shown[k]), @"given up for want of memory");
        }
        counted(before, kSurfaces, @"copies that were given up for want of memory");
        // Each piece in turn that the copy and its draw ask for is refused: once, and nobody notices; or for good, and the program is told or the picture is right
        unsigned refused = 0, tolds = 0, without = 0;
        for (int way = 0; way < 4; way++) { // `way & 1`: for good; `way & 2`: a surface that the driver sees for the first time
            const BOOL good = (way & 1) != 0, fresh = (way & 2) != 0;
            for (unsigned after = 0; after < 64; after++) {
                BOOL reached;
                @autoreleasepool {
                    IOSurfaceRef const surface = fresh ? surfaceOf(kBGRA, kSide, kSide, 0) : (IOSurfaceRef)CFRetain(surfaces[1]);
                    id<MTLTexture> const texture = fresh ? textureOf(surface, kBGRA, 0, kRead) : textures[1];
                    const uint32_t picture = n++;
                    writesPicture(surface, kBGRA, 0, picture, YES);
                    Look *const look = lookOf(texture, kBGRA);
                    [[(id)gDevice pool] empty];
                    const struct Counts now = counts();
                    const unsigned then = asks();
                    none(after, good ? 3 : 1); // (the driver asks three times)
                    draws(look, gQueue, texture, kBound);
                    [look->buffer waitUntilCompleted];
                    none(UINT32_MAX, 0);
                    reached = asks() - then > after;
                    const BOOL fails = look->none || look->buffer.status == MTLCommandBufferStatusError, noAddress = counts().not[kNotNoAddress] != now.not[kNotNoAddress];
                    refused += reached;
                    tolds += fails;
                    if (fails && (!reached || !good)) {
                        wrong([NSString stringWithFormat:@"piece %u was refused once at most, and the program is told: %@", after, look->buffer.error.localizedDescription]);
                    }
                    if (!fails) {
                        shows(look, all(picture), [NSString stringWithFormat:@"piece %u was refused %s", after, good ? "for good" : "once"]);
                    }
                    if (!good) {
                        counted(now, 1, @"a picture for which one piece was refused once");
                    }
                    shows(looks(texture, kBGRA), all(picture), @"when there is memory again");
                    if (noAddress) { // it is asked for again after a second
                        without++;
                        usleep(1200000);
                        const struct Counts later = counts();
                        writesPicture(surface, kBGRA, 0, n, YES);
                        shows(looks(texture, kBGRA), all(n), @"a second after an address was refused");
                        counted(later, 1, @"a surface that was refused an address a second ago");
                        n++;
                    }
                    CFRelease(surface);
                }
                if (!reached) {
                    break;
                }
            }
        }
        printf("fill: givenup: %u pieces of memory were refused in turn, %u times the program was told, %u times a surface got no address\n", refused, tolds, without);
        if (refused < 8 || (gOn && !gLoose && without == 0)) {
            wrong(@"too few pieces were refused, or never an address: this says nothing");
        }
    }
    for (int k = 0; k < kSurfaces; k++) {
        CFRelease(surfaces[k]);
    }
}

static void dies(void)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        for (uint32_t n = 800; n < 804; n += 2) {
            writesPicture(surface, kBGRA, 0, n, NO);
            shows(looks(texture, kBGRA), all(n), @"before");
            struct Order order = whole(surface, kBGRA, 0, n + 1);
            order.to = down() / 2 + 7;
            order.dies = 1;
            tells(order);
            [gTask waitUntilExit];
            gTask = nil;
            shows(looks(texture, kBGRA), (struct Want){.upper = n + 1, .lower = n, .split = order.to}, @"after the other program has ended in the middle of a picture");
        }
        writesPicture(surface, kBGRA, 0, 810, NO);
        shows(looks(texture, kBGRA), all(810), @"a new program's picture");
        CFRelease(surface);
    }
}

static void letgo(void)
{
    for (uint32_t n = 900; n < 908; n++) {
        Look *look;
        IOSurfaceRef other;
        @autoreleasepool {
            IOSurfaceRef surface = surfaceOf(kBGRA, gSmall ? 1040 : 3840, gSmall ? 560 : 2160, 0);
            writesPicture(surface, kBGRA, 0, n, YES);
            id<MTLTexture> texture = textureOf(surface, kBGRA, 0, kRead);
            look = looks(texture, kBGRA);
            texture = nil;
            CFRelease(surface);
        }
        other = surfaceOf(kBGRA, gSmall ? 1040 : 3840, gSmall ? 560 : 2160, 0); // where the first one was, if that is free
        writesPicture(other, kBGRA, 0, n + 50, YES);
        shows(look, all(n), @"texture and surface were let go of after the commit");
        @autoreleasepool {
            shows(looks(textureOf(other, kBGRA, 0, kRead), kBGRA), all(n + 50), @"the surface after it");
        }
        CFRelease(other);
    }
}

static void threads(void)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead), second = textureOf(surface, kBGRA, 0, kRead);
        const struct Counts before = counts();
        for (uint32_t n = 1000; n < 1006; n++) {
            writesPicture(surface, kBGRA, 0, n, NO);
            dispatch_apply(2, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t k) {
                shows(looksIn(k == 0 ? gQueue : gOther, k == 0 ? texture : second, kBGRA), all(n), @"two threads at once");
            });
        }
        counted(before, 6, @"six pictures, each looked at by two threads");
        CFRelease(surface);
    }
}

static void limit(void)
{
    @autoreleasepool {
        IOSurfaceRef first = surfaceOf(kBGRA, 3840, 2160, 0), second = surfaceOf(kBGRA, 3840, 2160, 0);
        id<MTLTexture> const other = textureOf(second, kBGRA, 0, kRead);
        const struct Counts before = counts();
        @autoreleasepool {
            id<MTLTexture> const texture = textureOf(first, kBGRA, 0, kRead);
            for (uint32_t n = 1100; n < 1102; n++) {
                writesPicture(first, kBGRA, 0, n, YES);
                writesPicture(second, kBGRA, 0, n + 10, YES);
                shows(looks(texture, kBGRA), all(n), @"the one with an address");
                shows(looks(other, kBGRA), all(n + 10), @"the one without");
            }
        }
        const struct Counts then = counts();
        if (then.byGPU - before.byGPU != 2 || then.not[kNotMost] - before.not[kNotMost] != 2) {
            wrong([NSString stringWithFormat:@"%llu copies by the GPU and %llu by the processor for the limit, not 2 and 2", then.byGPU - before.byGPU, then.not[kNotMost] - before.not[kNotMost]]);
        }
        CFRelease(first);
        sleep(5); // the driver keeps the first one's address for two seconds
        writesPicture(second, kBGRA, 0, 1120, YES);
        shows(looks(other, kBGRA), all(1120), @"the second when the first has gone");
        if (counts().byGPU - then.byGPU != 1) {
            wrong(@"the second surface gets no address when the first has gone");
        }
        CFRelease(second);
    }
}

#pragma mark Passes that fail (BroadcomV3D71Rests.h)

static void (*softFails)(const char *how);
static unsigned (*softFailed)(void);
static double gFaster = 1; // the driver's clock for rests
enum { kFirst, kOther, kShapes };

static double restClock(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 * gFaster; } // seconds

struct Rests { uint64_t failures, instead, rests; };
static struct Rests rests(void)
{
    uint64_t all[3] = {0};
    void (*const tell)(uint64_t *) = told("BroadcomV3D71RestCounts");
    if (tell == NULL) {
        wrong(@"the driver has no BroadcomV3D71RestCounts");
        exit(1);
    }
    tell(all);
    return (struct Rests){all[0], all[1], all[2]};
}

/// Two shapes that differ in nothing but the width
struct Shapes { IOSurfaceRef surfaces[kShapes]; __unsafe_unretained id<MTLTexture> textures[kShapes]; uint32_t picture; };
static NSArray *gKept;

static struct Shapes shapes(void)
{
    softFails = (void (*)(const char *))dlsym(RTLD_DEFAULT, "softFailsBringing");
    softFailed = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "softFailedBringing");
    if (softFails == NULL || softFailed == NULL) {
        wrong(@"passes fail when they are to only in the V3D in software");
        exit(1);
    }
    gFaster = getenv("V3DRESTFASTER") != NULL ? MAX(atof(getenv("V3DRESTFASTER")), 1) : 1;
    static const uint32_t sizes[kShapes][3] = {{320, 256, 64}, {336, 256, 0}};
    struct Shapes all = {.picture = 2000};
    NSMutableArray *const kept = [NSMutableArray array];
    for (int k = 0; k < kShapes; k++) {
        all.surfaces[k] = surfaceOf(kBGRA, sizes[k][0], sizes[k][1], sizes[k][2]);
        id<MTLTexture> const texture = textureOf(all.surfaces[k], kBGRA, 0, kRead);
        [kept addObject:texture];
        all.textures[k] = texture;
        if (!isFor(kBGRA, sizes[k][0], sizes[k][1])) {
            wrong(@"these cases need V3DFILL=4096");
            exit(1);
        }
    }
    gKept = kept;
    return all;
}

static void gone(struct Shapes *all)
{
    softFails(NULL);
    gKept = nil;
    for (int k = 0; k < kShapes; k++) {
        CFRelease(all->surfaces[k]);
    }
}

/// Another program's next picture in one of them, looked at. YES: the GPU copied it. `how`: such a pass fails if one is tried
static BOOL next(struct Shapes *all, int k, const char *how)
{
    @autoreleasepool {
        const uint32_t n = all->picture++;
        const struct Counts before = counts();
        softFails(how);
        writesPicture(all->surfaces[k], kBGRA, 0, n, YES);
        shows(looks(all->textures[k], kBGRA), (struct Want){.upper = n, .lower = n}, how != NULL ? @"with a pass that would fail" : @"with a pass that would go well");
        softFails(NULL);
        return counts().byGPU != before.byGPU;
    }
}

static BOOL countsAre(uint64_t failures, uint64_t instead, uint64_t rested, NSString *when)
{
    const struct Rests now = rests();
    const BOOL right = now.failures == failures && now.instead == instead && now.rests == rested;
    if (!right) {
        wrong([NSString stringWithFormat:@"%@: the driver counts %llu failures, %llu copies by the processor instead and %llu rests, not %llu, %llu and %llu", when, now.failures, now.instead, now.rests, failures, instead, rested]);
    }
    return right;
}

static void accident(void)
{
    struct Shapes all = shapes();
    const char *const said = getenv("FILLPICTURES");
    const unsigned many = said != NULL ? (unsigned)atoi(said) : 1000;
    if (!next(&all, kFirst, NULL)) {
        wrong(@"the GPU does not copy before anything failed");
    }
    if (next(&all, kFirst, "none") || softFailed() != 1) {
        wrong([NSString stringWithFormat:@"%u passes failed, not one, or it counts as drawn", softFailed()]);
    }
    unsigned own = 0;
    for (unsigned i = 0; i < many; i++) {
        own += !next(&all, kFirst, NULL);
    }
    printf("fill: accident: after one failure %u pictures of the same shape, %u of them by the processor\n", many, own);
    if (own != 0) {
        wrong([NSString stringWithFormat:@"%u of the %u pictures after one failure are the processor's", own, many]);
    }
    countsAre(1, 1, 0, @"after one failure");
    for (unsigned round = 0; round < 4; round++) { // two of three fail, and never three in a row
        if (next(&all, kFirst, "late") || next(&all, kFirst, "none") || !next(&all, kFirst, NULL)) {
            wrong(@"two failures and a success: not the processor's, the processor's and the GPU's");
        }
    }
    countsAre(9, 9, 0, @"after four times two failures and a success");
    gone(&all);
}

static void inrow(void)
{
    struct Shapes all = shapes();
    if (!next(&all, kFirst, NULL) || !next(&all, kOther, NULL)) {
        wrong(@"the GPU does not copy before anything failed");
    }
    double before = 0;
    for (unsigned i = 0; i < 3; i++) {
        before = restClock();
        if (next(&all, kFirst, "none") || softFailed() != i + 1) {
            wrong([NSString stringWithFormat:@"%u passes failed, not %u, or one counts as drawn", softFailed(), i + 1]);
        }
    }
    const double after = restClock();
    unsigned own = 0, early = 0, late = 0, other = 0, back = 0;
    while (back < 10 && restClock() < after + 8) {
        const double begins = restClock();
        const BOOL byGPU = next(&all, kFirst, NULL);
        own += !byGPU;
        back += byGPU;
        early += byGPU && restClock() < before + 1;
        late += !byGPU && begins > after + 1;
        other += !next(&all, kOther, NULL);
    }
    printf("fill: inrow: after three failures in a row %u pictures by the processor, then %u by the GPU; of another shape beside them %u by the processor\n", own, back, other);
    if (own == 0 || early != 0 || late != 0 || other != 0 || back < 10) {
        wrong([NSString stringWithFormat:@"the shape that failed three times: %u by the processor, %u by the GPU within the second, %u by the processor after it, %u by the GPU in all; the other shape: %u by the processor", own, early, late, back, other]);
    }
    countsAre(3, 3 + own, 1, @"after three failures in a row and a rest");
    gone(&all);
}

static void always(void)
{
    struct Shapes all = shapes();
    const double before = restClock();
    unsigned own = 0, other = 0, pictures = 0;
    while (restClock() < before + 15) {
        own += next(&all, kFirst, "none");
        other += !next(&all, kOther, NULL);
        pictures++;
    }
    const double took = restClock() - before;
    const unsigned tries = softFailed(), most = 3 + (unsigned)took, least = 3 + (unsigned)(took / 2) - 1; // three, and then one after each second; a picture that takes long delays it
    printf("fill: always: %u pictures of each of two shapes in %.1f s: %u tries that failed, at most %u allowed\n", pictures, took, tries, most);
    if (own != 0 || other != 0 || tries > most || tries < least) {
        wrong([NSString stringWithFormat:@"%u tries in %.1f s, not %u to %u; %u that failed count as drawn; the other shape: %u by the processor", tries, took, least, most, own, other]);
    }
    countsAre(tries, pictures, tries - 2, @"while it always fails");
    usleep((useconds_t)(1.1e6 / gFaster));
    if (!next(&all, kFirst, NULL) || !next(&all, kFirst, NULL)) {
        wrong(@"the GPU does not copy again when nothing fails any more");
    }
    gone(&all);
}

static void shortage(void)
{
    struct Shapes all = shapes();
    for (unsigned i = 1; i <= 8; i++) {
        if (next(&all, kFirst, "full") || softFailed() != i) {
            wrong([NSString stringWithFormat:@"%u passes found no room for their lists, not %u: the shape rests for that", softFailed(), i]);
        }
    }
    if (!next(&all, kFirst, NULL) || !next(&all, kOther, NULL)) {
        wrong(@"the GPU does not copy when there is room again");
    }
    countsAre(0, 8, 0, @"after a shortage");
    gone(&all);
}

static void leaves(void)
{
    if (getenv("FILLLEAVES") != NULL) { // the program that ends
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        writesPicture(surface, kBGRA, 0, 1300, YES);
        for (int k = 0; k < 3; k++) {
            looks(textureOf(surface, kBGRA, 0, kRead), kBGRA);
        }
        usleep(1000 * (useconds_t)atoi(getenv("FILLLEAVES")));
        exit(0);
    }
    for (int k = 0; k < 4; k++) {
        NSTask *const task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
        task.arguments = @[@"leaves"];
        NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
        environment[@"FILLLEAVES"] = [NSString stringWithFormat:@"%d", 15 * k];
        task.environment = environment;
        if (![task launchAndReturnError:NULL]) {
            wrong(@"no program to end");
            return;
        }
        [task waitUntilExit];
        if (task.terminationReason != NSTaskTerminationReasonExit || task.terminationStatus != 0) {
            wrong([NSString stringWithFormat:@"a program that ends %d ms after its commit: %s %d", 15 * k, task.terminationReason == NSTaskTerminationReasonExit ? "exit" : "signal", task.terminationStatus]);
        }
    }
}

static void rest(void)
{
    @autoreleasepool {
        IOSurfaceRef surface = surfaceOf(kBGRA, across(), down(), 0);
        id<MTLTexture> const texture = textureOf(surface, kBGRA, 0, kRead);
        for (uint32_t n = 1400; n < 1403; n++) {
            writesPicture(surface, kBGRA, 0, n, NO);
            shows(looks(texture, kBGRA), all(n), @"one after the other");
        }
        usleep(5200000);
        writesPicture(surface, kBGRA, 0, 1410, NO);
        shows(looks(texture, kBGRA), all(1410), @"after a rest");
        shows(looks(texture, kBGRA), all(1410), @"after a rest, once more");
        CFRelease(surface);
    }
}

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "vertex float4 corner(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }\n"
    "fragment float4 shows(float4 at [[position]], texture2d<float> picture [[texture(0)]]) { return picture.read(uint2(at.xy)); }\n"
    "struct Arguments { texture2d<float> picture [[id(0)]]; };\n"
    "fragment float4 argued(float4 at [[position]], constant Arguments &a [[buffer(0)]]) { return a.picture.read(uint2(at.xy)); }\n"
    "fragment float4 moves(float4 at [[position]], texture2d<float> picture [[texture(0)]], constant uint2 &by [[buffer(0)]]) { return picture.read(uint2(at.xy) - by); }\n"
    "fragment float4 paints(constant float4 &colour [[buffer(0)]]) { return colour; }\n";

static id<MTLRenderPipelineState> pipeline(id<MTLLibrary> library, NSString *fragment, MTLPixelFormat format)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"corner"];
    d.fragmentFunction = [library newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        wrong([NSString stringWithFormat:@"no pipeline: %@", error.localizedDescription]);
        exit(1);
    }
    return state;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "writes") == 0) {
            return writes();
        }
        static const struct { const char *name; void (*runs)(void); BOOL always; } cases[] = {{"sizes", sizes, YES}, {"small", small, NO}, {"planes", planes, YES}, {"turns", turns, YES}, {"anew", anew, YES}, {"drawn", drawn, YES},
            {"half", half, YES}, {"during", during, YES}, {"atonce", atonce, YES}, {"pool", pool, YES}, {"argued", argued, YES}, {"givenup", givenup, YES}, {"dies", dies, YES}, {"letgo", letgo, YES}, {"threads", threads, YES}, {"limit", limit, NO}, {"accident", accident, NO}, {"always", always, NO}, {"inrow", inrow, NO}, {"shortage", shortage, NO}, {"leaves", leaves, YES}, {"rest", rest, NO}};
        signal(SIGPIPE, SIG_IGN);
        gDevice = anyV3D();
        gQueue = [gDevice newCommandQueue];
        gOther = [gDevice newCommandQueue];
        if (gQueue == nil) {
            printf("fill: FAILED: no V3D\n");
            return 1;
        }
        const char *const from = getenv("V3DFILL");
        gOn = from == NULL || atoi(from) != 0;
        gLeast = from != NULL && atol(from) > 1 ? (NSUInteger)atol(from) : 1 << 19;
        gLoose = getenv("FILLLOOSE") != NULL;
        if (getenv("FILLLOW") != NULL && !([(id)gQueue setGPUPriority:2] && [(id)gOther setGPUPriority:0])) {
            wrong(@"the queues take no priority");
        }
        gSmall = getenv("FILLSMALL") != NULL;
        NSError *error = nil;
        id<MTLLibrary> const library = [gDevice newLibraryWithSource:kSource options:nil error:&error];
        for (uint32_t k = 0; k < kKindCount; k++) {
            gShows[k] = pipeline(library, @"shows", kKinds[k].format);
        }
        gArgued = pipeline(library, @"argued", MTLPixelFormatBGRA8Unorm);
        gArguments = [[library newFunctionWithName:@"argued"] newArgumentEncoderWithBufferIndex:0];
        gPaints = pipeline(library, @"paints", MTLPixelFormatBGRA8Unorm);
        gMoves = pipeline(library, @"moves", MTLPixelFormatBGRA8Unorm);
        unsigned ran = 0;
        for (size_t k = 0; k < sizeof(cases) / sizeof(cases[0]); k++) {
            BOOL asked = argc == 1 && cases[k].always;
            for (int i = 1; i < argc; i++) {
                asked = asked || strcmp(argv[i], cases[k].name) == 0;
            }
            if (!asked) {
                continue;
            }
            gCase = cases[k].name;
            ran++;
            const unsigned pictures = atomic_load(&gPictures), bad = atomic_load(&gWrong);
            const struct Counts before = counts();
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            @autoreleasepool {
                cases[k].runs();
            }
            const struct Counts now = counts();
            printf("fill: %s: %s, %u pictures compared, %llu copied by the GPU, %.1f s\n", gCase, atomic_load(&gWrong) == bad ? "right" : "WRONG", atomic_load(&gPictures) - pictures, now.byGPU - before.byGPU,
                   (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9);
            fflush(stdout);
        }
        const struct Counts now = counts();
        if (!gOn && now.byGPU != 0) {
            wrong(@"the GPU made copies though V3DFILL is 0");
        }
        if (gTask != nil) {
            [[gTask.standardInput fileHandleForWriting] closeFile];
            [gTask waitUntilExit];
        }
        void (*const limits)(unsigned *) = (void (*)(unsigned *))dlsym(RTLD_DEFAULT, "softLimits");
        unsigned asked[5] = {0};
        if (limits != NULL) { // (a pass that copies and asks for none is not among the first, which are then too few. Others without a draw: where memory was refused, and the draw was left out)
            limits(asked);
            printf("fill: limits: %u passes that copy asked for 200 ms, %u for another limit; %u passes that draw left it to the kext, %u did not; %u drew nothing and left it to the kext\n", asked[0], asked[1], asked[2],
                   asked[3], asked[4]);
            if (asked[1] != 0 || asked[3] != 0 || asked[2] == 0 || asked[0] < now.byGPU) {
                wrong(@"a pass asked for another limit than it should");
            }
        }
        const unsigned bad = atomic_load(&gWrong);
        printf("fill: %s: %u cases, %u pictures compared pixel by pixel, %llu copied by the GPU, %u wrong\n", bad == 0 && ran != 0 ? "ok" : "FAILED", ran, atomic_load(&gPictures), now.byGPU, bad);
        return bad != 0 || ran == 0;
    }
}
