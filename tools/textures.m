// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  textures.m
//
//  textures <plug-in bundle> [<part of a check's name>]: the copies of textures, the memory of the program's and the flushes of many dispatches, on the
//  device that pretends and on a kext and a GPU that this program plays. A line for each check; exit 0 when all hold.
//
//  The helpers and the kext are those of tools/calls.m, which is included whole; its checks are not run here.
//
#define main checkCallsAlone
#include "calls.m"
#undef main
#import "BroadcomV3D71Tiling.h"

@interface NSObject (WhatThisLooksAt)
- (id)pool;
- (void)dropOlderThan:(uint64_t)nanoseconds fromLook:(BOOL)look;
- (uint32_t)handle;
- (char *)contentsOfRegion:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice rowBytes:(NSUInteger *)row imageBytes:(NSUInteger *)image;
- (void)encodeStartDoWhile;
- (BOOL)encodeEndDoWhile:(id<MTLBuffer>)buffer offset:(NSUInteger)offset comparison:(NSUInteger)comparison referenceValue:(uint32_t)reference;
@end

@interface NSObject (DriversMemoryForJobs)
+ (id)memoryForJobWithLength:(NSUInteger)length device:(id)device;
@end

#pragma mark What a texture is to the texture unit

/// The answer is kept from pass to pass. It has the copy's address, so it may not outlive the copy's memory, and each view has its own.
static void checkKeptAnswers(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:256 height:256 mipmapped:YES];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 3;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    id<MTLTexture> whole = [gOurs newTextureWithDescriptor:d];
    const MTLTextureSwizzleChannels turned = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleBlue, MTLTextureSwizzleOne, MTLTextureSwizzleRed, MTLTextureSwizzleZero);
    NSArray<id<MTLTexture>> *(^views)(void) = ^{
        return @[whole, [whole newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB],
                 [whole newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(1, 2) slices:NSMakeRange(2, 1)],
                 [whole newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2DArray levels:NSMakeRange(0, 4) slices:NSMakeRange(1, 2) swizzle:turned]];
    };
    NSArray<id<MTLTexture>> *const kept = views();
    int right = 0, all = 0, moved = 0;
    NSMutableArray *others = [NSMutableArray array];
    uint64_t addressBefore = 0;
    for (int round = 0; round < 6; round++) {
        NSArray<id<MTLTexture>> *const new = views(); // which have no answer yet
        for (NSUInteger k = 0; k < kept.count; k++) {
            uint32_t first[32] = {0}, again[32] = {0}, slowly[32] = {0};
            @autoreleasepool {
                id one = [(id)kept[k] sampled:first], two = [(id)kept[k] sampled:again], three = [(id)new[k] sampled:slowly];
                const uint64_t from = [one gpuAddress];
                all++;
                right += one != nil && one == two && one == three && memcmp(first, again, sizeof(first)) == 0 && memcmp(first, slowly, sizeof(first)) == 0
                    && first[0] >= from && first[0] < from + [one length];
                if (k == 0) {
                    moved += from != addressBefore;
                    addressBefore = from;
                }
            }
        }
        if (round % 2 == 1) { // the copy goes, and somebody else takes its memory
            [whole setPurgeableState:MTLPurgeableStateEmpty];
            [whole setPurgeableState:MTLPurgeableStateNonVolatile];
            const NSUInteger bytes = 3 * 256 * 256 * 4 * 4 / 3;
            for (int i = 0; i < 4; i++) {
                [others addObject:[NSClassFromString(@"BroadcomV3D71Memory") memoryForJobWithLength:bytes + i * 65536 device:gOurs]];
            }
        }
    }
    check(right == all && moved >= 3, [NSString stringWithFormat:@"a texture and three views of it are to the texture unit what they were, and where the copy is now: %d of %d "
                                                                 @"times, with %d different memories", right, all, moved]);

    // Over a buffer: the program writes there and tells nobody, so each job has the copy made anew
    id<MTLBuffer> buffer = [gOurs newBufferWithLength:256 * 64 options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *lines = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
    lines.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> over = [buffer newTextureWithDescriptor:lines offset:0 bytesPerRow:256];
    MTLTextureDescriptor *elements = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:256 resourceOptions:0 usage:MTLTextureUsageShaderRead];
    id<MTLTexture> line = [buffer newTextureWithDescriptor:elements offset:0 bytesPerRow:1024];
    int fresh = 0, same = 0;
    for (uint32_t round = 0; round < 4; round++) {
        memset(buffer.contents, (int)round + 1, buffer.length);
        uint32_t one[32] = {0}, two[32] = {0};
        [(id)line sampled:one];
        [(id)line sampled:two];
        same += one[0] == (uint32_t)buffer.gpuAddress && memcmp(one, two, sizeof(one)) == 0;
        if (sampleOnce(over)) {
            fresh += *(const uint8_t *)[(id<MTLBuffer>)[(id)over sampledMemory] contents] == round + 1;
        }
    }
    check(fresh == 4 && same == 4, [NSString stringWithFormat:@"a texture over a buffer has what the program last wrote there, %d of 4 times, and one of its elements is the buffer "
                                                              @"itself, %d of 4", fresh, same]);
}

#pragma mark The order of pixels

/// Parts of pictures between lines and the GPU's order, against the same moved pixel by pixel
static void checkTwoBlocks(void)
{
    int right = 0, all = 0;
    uint32_t seed = 7;
    for (uint32_t cpp = 1; cpp <= 16; cpp *= 2) {
        for (int size = 0; size < 3; size++) {
            const uint32_t width = (uint32_t[]){333, 1000, 96}[size], height = (uint32_t[]){200, 130, 300}[size];
            struct BroadcomV3D71Miptree tree;
            if (!BroadcomV3D71MiptreeMake(width, height, 1, 1, 1, NO, (struct BroadcomV3D71Block){cpp, 1, 1}, &tree)) {
                check(NO, @"no layout for a picture");
                return;
            }
            const NSUInteger row = (NSUInteger)width * cpp;
            NSData *const source = noise(MAX(tree.bytes, row * height), NO);
            for (int part = 0; part < 12; part++) {
                struct BroadcomV3D71Rect rect = {0, 0, width, height};
                if (part != 0) {
                    seed = seed * 1103515245 + 12345;
                    rect.x = (seed >> 8) % width & (part % 3 == 0 ? ~15u : ~0u);
                    rect.y = (seed >> 16) % height & (part % 3 == 0 ? ~7u : ~0u);
                    rect.width = 1 + (seed >> 5) % (width - rect.x);
                    rect.height = 1 + (seed >> 11) % (height - rect.y);
                }
                for (int to = 0; to < 2; to++) {
                    const NSUInteger bytes = to ? tree.bytes : row * height;
                    NSMutableData *one = [NSMutableData dataWithLength:bytes], *other = [NSMutableData dataWithLength:bytes];
                    void (^move)(struct BroadcomV3D71Rect, NSMutableData *) = ^(struct BroadcomV3D71Rect r, NSMutableData *into) {
                        uint8_t *lines = (to ? (uint8_t *)source.bytes : (uint8_t *)into.mutableBytes) + r.y * row + (NSUInteger)r.x * cpp;
                        BroadcomV3D71MoveRectOf(&tree.level[0], cpp, r, lines, row, to ? (uint8_t *)into.mutableBytes : (uint8_t *)source.bytes, to, part % 2);
                    };
                    move(rect, one);
                    for (uint32_t y = rect.y; y < rect.y + rect.height; y++) {
                        for (uint32_t x = rect.x; x < rect.x + rect.width; x++) {
                            move((struct BroadcomV3D71Rect){x, y, 1, 1}, other);
                        }
                    }
                    all++;
                    right += [one isEqual:other];
                    // and the same where the CPU's caches are between it and the picture: here memory of its own, full of what was there before. The picture is written into what there is.
                    NSMutableData *caches = [NSMutableData dataWithLength:tree.bytes], *memory = [NSMutableData dataWithLength:tree.bytes], *lines = [NSMutableData dataWithLength:row * height];
                    memset(caches.mutableBytes, 0xa5, tree.bytes);
                    if (!to) {
                        memcpy(memory.mutableBytes, source.bytes, tree.bytes);
                    }
                    const ptrdiff_t past = (uint8_t *)memory.mutableBytes - (uint8_t *)caches.mutableBytes;
                    BroadcomV3D71MoveRectPast(&tree.level[0], cpp, rect, (to ? (uint8_t *)source.bytes : (uint8_t *)lines.mutableBytes) + rect.y * row + (NSUInteger)rect.x * cpp, row,
                                              caches.mutableBytes, to, part % 2, &past);
                    all++;
                    right += [to ? memory : lines isEqual:other];
                }
            }
        }
    }
    check(right == all, [NSString stringWithFormat:@"parts of pictures of 1 to 16 bytes a pixel are moved into the GPU's order and out of it as pixel by pixel: %d of %d", right, all]);
}

#pragma mark Memory that others had

static int gKextCalls;

static kern_return_t countedCall(mach_port_t connection, uint32_t selector, const uint64_t *in, uint32_t inputs, uint64_t *out, uint32_t *outputs)
{
    gKextCalls++;
    return scalarCall(connection, selector, in, inputs, out, outputs);
}

static BOOL allZero(const void *bytes, NSUInteger length)
{
    const uint8_t *b = bytes;
    for (NSUInteger i = 0; i < length; i++) {
        if (b[i] != 0) {
            return NO;
        }
    }
    return YES;
}

static void usedMemory(void)
{
    if (!replace((void *)scalarCall, (void *)countedCall)) {
        check(NO, @"the kext's calls cannot be counted");
        return;
    }
    int right = 0, all = 0;
    NSMutableString *calls = [NSMutableString string];
    for (int kind = 0; kind < 3; kind++) {
        gKextCalls = 0;
        for (int i = 0; i < 100; i++) {
            @autoreleasepool {
                const NSUInteger length = 5000 + 40 * (NSUInteger)i;
                uint8_t *from, *to;
                NSUInteger written = 0;
                if (kind == 2) {
                    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:YES];
                    id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
                    from = memoryOf(t);
                    to = from + [(id)t memoryLength];
                } else {
                    uint8_t bytes[128];
                    memset(bytes, 0x77, sizeof(bytes));
                    id<MTLBuffer> b = kind == 0 ? [gOurs newBufferWithLength:length options:0] : [gOurs newBufferWithBytes:bytes length:sizeof(bytes) options:0];
                    written = kind == 0 ? 0 : sizeof(bytes);
                    from = b.contents;
                    to = from + [(id<MTLBuffer>)[(id)b memory] length]; // a kernel may reach the end of the page
                    if (written != 0 && memcmp(from, bytes, written) != 0) {
                        written = 0; // which is counted as wrong
                    }
                }
                all++;
                right += allZero(from + written, (NSUInteger)(to - from) - written);
                memset(from, 0xee, (size_t)(to - from)); // what the next one must not see
            }
        }
        [calls appendFormat:@"%s%d", kind == 0 ? "" : ", ", gKextCalls];
        all++;
        right += gKextCalls <= 12;
    }
    replace((void *)countedCall, (void *)scalarCall);
    check(right == all, [NSString stringWithFormat:@"100 new buffers, 100 with bytes and 100 textures, each let go before the next, have zeros where nothing was written, for %@ calls of "
                                                   @"the kext: %d of %d", calls, right, all]);
}

static void checkUsedMemory(void)
{
    withKext(^{
        usedMemory();
    });
}

static uint64_t gMadeBytes;

static kern_return_t weighedCall(mach_port_t connection, uint32_t selector, const uint64_t *in, uint32_t inputs, uint64_t *out, uint32_t *outputs)
{
    gMadeBytes += selector == kBroadcomV3D71CreateBuffer ? in[0] : 0;
    return scalarCall(connection, selector, in, inputs, out, outputs);
}

/// A program that lets go of more small buffers for each picture than the device keeps pieces does not have the large ones of its passes made anew
static void checkManyPieces(void)
{
    withKext(^{
        enum { kSmall = 600, kLarge = 12, kLargeBytes = 540 << 10 };
        if (!replace((void *)scalarCall, (void *)weighedCall)) {
            check(NO, @"the kext's calls cannot be weighed");
            return;
        }
        [[(id)gOurs pool] dropOlderThan:0 fromLook:NO];
        for (int picture = 0; picture < 4; picture++) {
            gMadeBytes = 0; // the last picture's counts
            @autoreleasepool {
                NSMutableArray *small = [NSMutableArray array];
                @autoreleasepool {
                    NSMutableArray *passes = [NSMutableArray array];
                    for (int i = 0; i < kLarge; i++) {
                        [passes addObject:[NSClassFromString(@"BroadcomV3D71Memory") memoryForJobWithLength:kLargeBytes device:gOurs]];
                    }
                    for (int i = 0; i < kSmall; i++) {
                        [small addObject:[gOurs newBufferWithLength:4096 options:0]];
                    }
                }
            }
        }
        replace((void *)weighedCall, (void *)scalarCall);
        const uint64_t smalls = (uint64_t)kSmall * 16384;
        check(gMadeBytes < smalls, [NSString stringWithFormat:@"a picture with %d small buffers that are let go and %d large pieces of its passes: the kext makes %llu KB anew, of at most %llu",
                                                              kSmall, kLarge, gMadeBytes >> 10, smalls >> 10]);
    });
}

/// After a rest WindowServer has the memory of one picture's passes still, and any other program none. (A process each: the name is asked once.)
static void restChild(void)
{
    @autoreleasepool {
        NSMutableArray *held = [NSMutableArray array];
        for (int i = 0; i < 24; i++) {
            [held addObject:[NSClassFromString(@"BroadcomV3D71Memory") memoryForJobWithLength:1 << 20 device:gOurs]];
        }
    }
    id pool = [(id)gOurs pool];
    NSUInteger (^bytes)(void) = ^{ return [[pool valueForKey:@"bytes"] unsignedIntegerValue]; };
    const NSUInteger before = bytes();
    [pool dropOlderThan:0 fromLook:YES];
    const NSUInteger rest = bytes();
    [pool dropOlderThan:0 fromLook:NO]; // for want of memory
    printf("%lu %lu %lu\n", (unsigned long)before >> 20, (unsigned long)rest >> 20, (unsigned long)bytes() >> 20);
}

static void checkRest(void)
{
    NSMutableArray<NSString *> *said = [NSMutableArray array];
    for (int k = 0; k < 2; k++) {
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@(gProgram)];
        task.arguments = @[@(gBundle), @"child:rest"];
        NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
        environment[@"V3DASWINDOWSERVER"] = k == 1 ? @"1" : nil;
        task.environment = environment;
        NSPipe *pipe = [NSPipe pipe];
        task.standardOutput = pipe;
        [task launchAndReturnError:NULL];
        NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
        [said addObject:[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]];
    }
    check([said isEqual:(@[@"24 0 0", @"24 16 0"])] || [said isEqual:(@[@"24 0 0", @"24 15 0"])], // (16 MB at most, whole pieces)
          [NSString stringWithFormat:@"megabytes that wait for jobs, before a rest, after it, and when memory is short: a program %@, WindowServer %@",
                                                                                 said[0], said[1]]);
}

#pragma mark A blur's levels

/// A new texture for each picture, whose levels are drawn one after the other, each from the one above: once that was seen for a size, the passes store
/// into the copy, and the CPU copies only what none has drawn when the first of them samples it.
static void checkEarlyLevels(void)
{
    const NSUInteger width = 509, height = 131, levels = 4, areaWidth = 500, areaHeight = 120; // a size that nothing else here has
    __block NSUInteger copied = 0;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:YES];
    d.mipmapLevelCount = levels;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    // what a pass leaves in level `l` of both, as a GPU would: its number, and beyond the pass, up to the tiles' ends, other bytes in each
    void (^draw)(id<MTLTexture>, NSUInteger, MTLLoadAction, uint32_t) = ^(id<MTLTexture> t, NSUInteger l, MTLLoadAction load, uint32_t colour) {
        const NSUInteger across = MAX(width >> l, 1u), down = MAX(height >> l, 1u), w = MAX(areaWidth >> l, 1u), h = MAX(areaHeight >> l, 1u);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = t;
        pass.colorAttachments[0].level = l;
        pass.colorAttachments[0].loadAction = load;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.renderTargetWidth = w;
        pass.renderTargetHeight = h;
        id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
        uint64_t address = 0;
        uint8_t format = 0;
        uint32_t blocks = 0, bytes = 0;
        id<MTLBuffer> copy = [(id)t copyPicture:&address format:&format height:&blocks bytes:&bytes atLevel:l slice:0 depthPlane:0];
        [encoder endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        struct BroadcomV3D71Miptree tree;
        BroadcomV3D71MiptreeMake((uint32_t)width, (uint32_t)height, 1, (uint32_t)levels, 1, NO, (struct BroadcomV3D71Block){4, 1, 1}, &tree);
        const NSUInteger endX = MIN((w + 63) / 64 * 64, across), endY = MIN((h + 63) / 64 * 64, down);
        uint32_t *lines = malloc(endX * endY * 4);
        for (int into = 0; into < 2; into++) {
            for (NSUInteger y = 0; y < endY; y++) {
                for (NSUInteger x = 0; x < endX; x++) {
                    lines[y * endX + x] = x < w && y < h ? colour + (uint32_t)(y * 1000 + x) : 0xdead0000u + (uint32_t)into;
                }
            }
            if (into == 0) { // by the CPU's own way into the texture's pixels, which tells nobody
                NSUInteger row = 0, image = 0;
                char *to = [(id)t contentsOfRegion:MTLRegionMake2D(0, 0, endX, endY) level:l slice:0 rowBytes:&row imageBytes:&image];
                for (NSUInteger y = 0; y < endY; y++) {
                    memcpy(to + y * row, lines + y * endX, endX * 4);
                }
            } else if (copy != nil) {
                BroadcomV3D71MoveRect(&tree.level[l], 4, (struct BroadcomV3D71Rect){0, 0, (uint32_t)endX, (uint32_t)endY}, (uint8_t *)lines, endX * 4,
                                      (uint8_t *)copy.contents + BroadcomV3D71MiptreeOffset(&tree, (uint32_t)l, 0, 0), YES);
            }
        }
        free(lines);
    };
    // what a job copies before it samples the texture: the bytes that change where the copy is all of one byte first
    BOOL (^sample)(id<MTLTexture>) = ^(id<MTLTexture> t) {
        uint64_t record[32];
        [(id)t sampled:record];
        id<MTLBuffer> copy = [(id)t sampledMemory];
        NSMutableData *before = [NSMutableData dataWithBytes:copy.contents length:copy.length];
        NSUInteger most = 0;
        uint8_t *whole = before.mutableBytes;
        memset(copy.contents, 0xa5, copy.length);
        [(id)t updateSampled];
        for (NSUInteger i = 0; i + 4 <= copy.length; i += 4) {
            uint32_t now;
            memcpy(&now, (const uint8_t *)copy.contents + i, 4);
            if (now != 0xa5a5a5a5) {
                most += 4;
                memcpy(whole + i, &now, 4);
            }
        }
        memcpy(copy.contents, whole, before.length);
        copied += most;
        return copyIsRight(t);
    };
    const NSUInteger rest = 4 * (254 * 65 + 127 * 32 + 63 * 16);
    NSUInteger counts[4] = {0}, right = 0;
    for (int k = 0; k < 4; k++) {
        @autoreleasepool {
            id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
            // the third has something of the program's in its last level, which no pass draws over
            const NSUInteger drawn = k == 2 ? levels - 1 : levels;
            if (k == 2) {
                scribble(t, MTLRegionMake2D(0, 0, width >> 3, height >> 3), 3, 0);
            }
            copied = 0;
            for (NSUInteger l = 0; l < drawn; l++) {
                right += l == 0 || sample(t); // the level above is right in the copy, and so is all else
                // the fourth keeps what is in one level: a pass that loads needs what the copy had there
                draw(t, l, k == 3 && l == 2 ? MTLLoadActionLoad : MTLLoadActionClear, 0x01000000u * (uint32_t)(l + 1 + 10 * (NSUInteger)k));
            }
            right += sample(t);
            counts[k] = copied;
        }
    }
    const NSUInteger all = 4 * width * height + rest;
    BOOL less = counts[0] >= all; // the first was not known
    for (int k = 1; k < 4; k++) {
        less = less && counts[k] < rest + 4 * (width * 11 + height * 9) + 4 * (254 * 5 + 65 * 4 + 127 * 2 + 32 * 2 + 63 + 16) * 2 && counts[k] < all / 2;
    }
    check(right == 19 && less, [NSString stringWithFormat:@"four textures of %lu KB whose four levels are drawn one after the other: %lu of 19 times the copy is right, and the CPU copied "
                                                          @"%lu, %lu, %lu and %lu KB", (unsigned long)all >> 10, (unsigned long)right, (unsigned long)counts[0] >> 10,
                                                          (unsigned long)counts[1] >> 10, (unsigned long)counts[2] >> 10, (unsigned long)counts[3] >> 10]);

    // All levels before the first sampling: what the later ones have is not taken for old because an earlier one is smaller or larger
    @autoreleasepool {
        id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
        scribble(t, MTLRegionMake2D(0, 0, width >> 2, height >> 2), 2, 0);
        draw(t, 3, MTLLoadActionClear, 0x71000000);
        draw(t, 0, MTLLoadActionClear, 0x72000000);
        const BOOL one = sample(t);
        for (NSUInteger l = 0; l < levels; l++) {
            scribble(t, MTLRegionMake2D(0, 0, width >> l, height >> l), l, 0);
        }
        draw(t, 3, MTLLoadActionClear, 0x73000000);
        draw(t, 1, MTLLoadActionClear, 0x74000000);
        check(one && sample(t), @"levels that no pass draws are in the copy as the program wrote them, whichever others passes drew before the first sampling");
    }

    // Two levels in one pass: which was drawn from nothing is not taken from the one that kept what it had
    id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
    for (NSUInteger l = 0; l < levels; l++) {
        scribble(t, MTLRegionMake2D(0, 0, width >> l, height >> l), l, 0);
    }
    sampleOnce(t);
    for (NSUInteger l = 0; l < levels; l++) {
        scribble(t, MTLRegionMake2D(0, 0, width >> l, height >> l), l, 0);
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    for (NSUInteger k = 0; k < 2; k++) {
        pass.colorAttachments[k].texture = t;
        pass.colorAttachments[k].level = k + 1;
        pass.colorAttachments[k].loadAction = k == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
        pass.colorAttachments[k].storeAction = MTLStoreActionStore;
    }
    pass.renderTargetWidth = width >> 2;
    pass.renderTargetHeight = height >> 2;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    sampleOnce(t);
    check(copyIsRight(t), @"a pass that draws one level anew and keeps another of the same texture leaves the copy right");
}

/// What the program wrote around the corner of a pass becomes two parts, beside the pass and below it. Where there is no more room for parts, those of other
/// levels are not forgotten.
static void checkCorners(void)
{
    enum { kSize = 2048, kPass = 1024 };
    struct BroadcomV3D71Miptree tree;
    BroadcomV3D71MiptreeMake(kSize, kSize, 1, 3, 1, NO, (struct BroadcomV3D71Block){4, 1, 1}, &tree);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize height:kSize mipmapped:YES];
    d.mipmapLevelCount = 3;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    uint32_t *lines = malloc(kPass * kPass * 4);
    const uint32_t colour = 0x12345678;
    memset_pattern4(lines, &colour, kPass * kPass * 4);
    int right = 0, all = 0;
    for (NSUInteger more = 4; more <= 11; more++) {
        @autoreleasepool {
            id<MTLTexture> t = [gOurs newTextureWithDescriptor:d];
            for (NSUInteger l = 0; l < 3; l++) {
                scribble(t, MTLRegionMake2D(0, 0, kSize >> l, kSize >> l), l, 0);
            }
            sampleOnce(t);
            for (NSUInteger k = 0; k < 5; k++) { // around the corner, each four times as wide as the one before and a quarter as high
                const NSUInteger w = 4ul << 2 * k, h = 1024ul >> 2 * k;
                scribble(t, MTLRegionMake2D(kPass - w / 2, kPass - h / 2, w, h), 0, 0);
            }
            for (NSUInteger k = 0; k < more; k++) { // beside the pass
                scribble(t, MTLRegionMake2D(1800, 20 + 60 * k, 8, 8), 0, 0);
            }
            scribble(t, MTLRegionMake2D(7, 9, 100, 100), 1, 0);
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = t;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.renderTargetWidth = pass.renderTargetHeight = kPass;
            id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
            [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
            uint64_t address = 0;
            uint8_t format = 0;
            uint32_t blocks = 0, bytes = 0;
            id<MTLBuffer> copy = [(id)t copyPicture:&address format:&format height:&blocks bytes:&bytes atLevel:0 slice:0 depthPlane:0];
            [buffer commit];
            [buffer waitUntilCompleted];
            // what the GPU leaves in both
            NSUInteger row = 0, image = 0;
            char *to = [(id)t contentsOfRegion:MTLRegionMake2D(0, 0, kPass, kPass) level:0 slice:0 rowBytes:&row imageBytes:&image];
            for (NSUInteger y = 0; y < kPass; y++) {
                memcpy(to + y * row, lines + y * kPass, kPass * 4);
            }
            if (copy != nil) {
                BroadcomV3D71MoveRect(&tree.level[0], 4, (struct BroadcomV3D71Rect){0, 0, kPass, kPass}, (uint8_t *)lines, kPass * 4,
                                      (uint8_t *)copy.contents + BroadcomV3D71MiptreeOffset(&tree, 0, 0, 0), YES);
            }
            sampleOnce(t);
            all++;
            right += copyIsRight(t);
        }
    }
    free(lines);
    check(right == all, [NSString stringWithFormat:@"many parts around the corner of a pass, and one in another level: %d of %d copies are right", right, all]);
}

/// The sizes of a desktop's passes by turns, new textures each time: each size is known when it comes again, whichever others were there meanwhile
static void checkManySizes(void)
{
    enum { kRounds = 4 };
    int early[kRounds] = {0}, all = 0, pair = 0;
    for (int round = 0; round < kRounds; round++) {
        all = 0;
        for (NSUInteger width = 64; width <= 1024; width *= 2) {
            for (NSUInteger height = 16; height <= 512; height *= 2, all++) {
                @autoreleasepool {
                    id<MTLTexture> t = picture(gOurs, all % 3 == 2 ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm, width, height);
                    run(gOurs, ^(id<MTLCommandBuffer> buffer) {
                        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                        pass.colorAttachments[0].texture = t;
                        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                        [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
                    });
                    const BOOL has = !sampleOnce(t); // the CPU has nothing to copy
                    early[round] += has;
                    pair += round > 0 && has && ((width == 512 && height == 128) || (width == 1024 && height == 64));
                }
            }
        }
    }
    check(early[1] == all && early[2] == all && early[3] == all && pair == 6,
          [NSString stringWithFormat:@"of new textures of %d sizes by turns, drawn and then sampled, the CPU copies all but %d, %d, %d and %d", all, early[0], early[1], early[2], early[3]]);
}

#pragma mark Whose pixels are copied for the first time

static void checkWriters(void)
{
    NSMutableArray<NSString *> *said = [NSMutableArray array];
    const Method method = class_getInstanceMethod([gOurs class], @selector(note:));
    const IMP before = method_setImplementation(method, imp_implementationWithBlock(^(id me, NSString *text) {
        const NSRange by = [text rangeOfString:@", by "];
        if ([text hasPrefix:@"v3dperf: a copy, first"] && by.location != NSNotFound) {
            @synchronized(said) {
                [said addObject:[text substringFromIndex:NSMaxRange(by)]];
            }
        }
    }));
    setenv("V3DPERFEACH", "1", 1);
    __block NSUInteger width = 401; // sizes that nothing else here has
    id<MTLTexture> (^new)(MTLTextureUsage) = ^(MTLTextureUsage usage) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:67 mipmapped:YES];
        d.usage = usage;
        return [gOurs newTextureWithDescriptor:d];
    };
    void (^draw)(id<MTLTexture>, MTLLoadAction) = ^(id<MTLTexture> t, MTLLoadAction load) {
        run(gOurs, ^(id<MTLCommandBuffer> buffer) {
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = t;
            pass.colorAttachments[0].loadAction = load;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
        });
    };
    const MTLTextureUsage both = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLBuffer> bytes = [gOurs newBufferWithLength:4 * 401 * 67 options:0];
    id<MTLTexture> t = new(both);
    sampleOnce(t); // nobody: its copy is zeros without a copying, and nothing is said
    t = new(both);
    scribble(t, MTLRegionMake2D(0, 0, 9, 9), 0, 0);
    sampleOnce(t); // the program
    t = new(both);
    blit(gOurs, ^(id<MTLBlitCommandEncoder> encoder) {
        [encoder copyFromBuffer:bytes sourceOffset:0 sourceBytesPerRow:4 * 401 sourceBytesPerImage:0 sourceSize:MTLSizeMake(401, 67, 1) toTexture:t destinationSlice:0
               destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    });
    sampleOnce(t); // a buffer
    id<MTLTexture> from = t;
    t = new(both);
    blit(gOurs, ^(id<MTLBlitCommandEncoder> encoder) {
        [encoder copyFromTexture:from toTexture:t];
    });
    sampleOnce(t); // a texture
    t = new(both);
    blit(gOurs, ^(id<MTLBlitCommandEncoder> encoder) {
        [encoder generateMipmapsForTexture:t];
    });
    sampleOnce(t); // levels
    t = new(both);
    draw(t, MTLLoadActionLoad);
    sampleOnce(t); // a pass that loads
    t = new(MTLTextureUsageRenderTarget);
    draw(t, MTLLoadActionClear);
    sampleOnce(t); // a pass, not for sampling
    width = 403;
    t = new(both);
    draw(t, MTLLoadActionClear);
    sampleOnce(t); // a pass, the first of this size
    @autoreleasepool {
        id<MTLTexture> unused = new(both);
        draw(unused, MTLLoadActionClear); // has its copy early, and nothing samples it
        unused = nil;
    }
    t = new(both);
    draw(t, MTLLoadActionClear);
    sampleOnce(t); // the last was not sampled
    unsetenv("V3DPERFEACH");
    method_setImplementation(method, before);
    NSArray *wanted = @[@"the program's bytes", @"a blit from a buffer", @"a blit from a texture", @"a blit's filling or levels", @"a pass that loads, a depth or a resolve",
                        @"a pass, not for sampling by its usage", @"a pass, the first sampled of this size", @"a pass, the last of this size was not sampled"];
    check([said isEqual:wanted], [NSString stringWithFormat:@"v3dperf says whose pixels each copy has that is made for the first time: %@", [said componentsJoinedByString:@"; "]]);
}

#pragma mark Many dispatches

/// The memory of the kext's that has a GPU's address, as this program has it
static const uint8_t *atAddress(uint32_t address, NSUInteger length)
{
    for (unsigned k = 1; k <= kPieces; k++) {
        if (gPieces[k].at != 0 && address >= gPieces[k].address && address + length <= gPieces[k].address + gPieces[k].bytes) {
            return (const uint8_t *)gPieces[k].at + (address - gPieces[k].address);
        }
    }
    return NULL;
}

/// Bytes of the program's own for each dispatch, of many lengths: each dispatch reads its own, whatever was set after it, and its jobs keep no more than it needs
static void manyBytes(void)
{
    NSError *error = nil;
    id<MTLLibrary> library = [gOurs newLibraryWithSource:@"kernel void k(device uint *o [[buffer(0)]], const device uint *in [[buffer(1)]], const device uint *more [[buffer(2)]],\n"
                                                         "uint i [[thread_position_in_grid]]) { o[i] = in[i] + more[i]; }" options:nil error:&error];
    id<MTLComputePipelineState> kernel = [gOurs newComputePipelineStateWithFunction:[library newFunctionWithName:@"k"] error:&error];
    if (kernel == nil) {
        check(NO, [NSString stringWithFormat:@"no kernel: %@", error.localizedDescription]);
        return;
    }
    static const NSUInteger lengths[] = {4, 64, 8000, 100, 5000, 4096, 4, 16384, 12, 20000, 4100, 4};
    enum { kLengths = sizeof(lengths) / sizeof(lengths[0]), kMany = 100 };
    __block int right = 0, dispatches = 0;
    gCompute = ^(const struct BroadcomV3D71Compute *call) {
        const uint8_t marked = (uint8_t)(1 + dispatches);
        const NSUInteger length = lengths[dispatches % kLengths];
        const uint32_t *words = (const uint32_t *)atAddress(call->cfg[6], 36);
        BOOL found = NO;
        for (int w = 0; words != NULL && w < 9; w++) {
            const uint8_t *bytes = atAddress(words[w], length);
            BOOL same = bytes != NULL;
            for (NSUInteger i = 0; same && i < length; i++) {
                same = bytes[i] == marked;
            }
            found |= same;
        }
        right += found;
        dispatches++;
    };
    NSMutableArray<id<MTLBuffer>> *outs = [NSMutableArray array];
    for (int i = 0; i < kMany; i++) {
        [outs addObject:[gOurs newBufferWithLength:64 options:0]];
    }
    __block NSUInteger most = 0;
    run(gOurs, ^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:kernel];
        [encoder setBuffer:outs[0] offset:0 atIndex:2];
        for (int i = 0; i < kMany; i++) {
            NSMutableData *bytes = [NSMutableData dataWithLength:lengths[i % kLengths]];
            memset(bytes.mutableBytes, 1 + i, bytes.length);
            [encoder setBuffer:outs[(NSUInteger)i] offset:0 atIndex:0];
            [encoder setBytes:bytes.bytes length:bytes.length atIndex:1];
            [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        }
        [encoder endEncoding];
        for (id job in [(id)commands jobs]) {
            most = MAX(most, [[job valueForKey:@"resources"] count]);
        }
    });
    gCompute = nil;
    check(right == kMany && dispatches == kMany && most <= 8, [NSString stringWithFormat:@"%d of %d dispatches read the bytes that were set for them, and none keeps more than %lu things",
                                                                                          right, dispatches, (unsigned long)most]);
}

static void checkManyBytes(void)
{
    withKext(^{
        manyBytes();
    });
}

/// An event that looks at memory when it gets its value
@interface Looker : NSObject
@property (nonatomic, copy) void (^looks)(void);
@property (nonatomic) uint64_t signaledValue;
@end
@implementation Looker
- (void)setSignaledValue:(uint64_t)value
{
    _signaledValue = value;
    if (self.looks != nil) {
        self.looks();
    }
}
@end

/// Memory of the program's own, which the CPU caches and the GPU does not see it. Here the GPU has the bytes of the memory itself, the program those of its
/// caches, and only the kext's flushes bring one to the other: whatever is flushed too seldom is a wrong number.
static void flushes(void)
{
    enum { kBytes = 1 << 16 };
    uint8_t *own = mmap(NULL, kBytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    uint8_t *memory = calloc(1, kBytes), *seen = calloc(1, kBytes); // the memory, and what the CPU's caches had at the last flush
    NSError *error = nil;
    id<MTLLibrary> library = [gOurs newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(device uint *n [[buffer(0)]]) { n[0]++; }\n"
        "kernel void s(device uint *n [[buffer(0)]], texture2d<float> t [[texture(0)]]) { n[0] = uint(t.read(uint2(0)).x * 255); }\n"
        "kernel void w(texture2d<float, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(1, at); }\n" options:nil error:&error];
    id<MTLComputePipelineState> states[3];
    for (int i = 0; i < 3; i++) {
        states[i] = [gOurs newComputePipelineStateWithFunction:[library newFunctionWithName:@[@"k", @"s", @"w"][(NSUInteger)i]] error:&error];
        if (states[i] == nil) {
            check(NO, [NSString stringWithFormat:@"no kernel: %@", error.localizedDescription]);
            return;
        }
    }
    id<MTLComputePipelineState> kernel = states[0], samples = states[1], writes = states[2];
    id<MTLBuffer> shared = [gOurs newBufferWithBytesNoCopy:own length:kBytes options:MTLResourceStorageModeShared deallocator:nil];
    id<MTLBuffer> other = [gOurs newBufferWithLength:kBytes options:0];
    const uint32_t handle = [[(id)shared memory] handle];
    __block int calls = 0;
    __block uint32_t groups = 0;
    __block void (^gpu)(uint32_t *) = nil;
    gSync = ^(uint64_t which, uint64_t how) {
        if (which != handle) {
            return;
        }
        calls++;
        for (NSUInteger i = 0; i < kBytes; i += 4) {
            uint32_t *c = (uint32_t *)(own + i), *s = (uint32_t *)(seen + i), *m = (uint32_t *)(memory + i);
            if (*c != *s) {
                *m = *c; // the CPU's lines that it has written
            }
            if (how == kBroadcomV3D71SyncFlush) {
                *c = *m;
            }
            *s = *c;
        }
    };
    gCompute = ^(const struct BroadcomV3D71Compute *call) {
        groups = call->cfg[0] >> 16;
        gpu((uint32_t *)memory);
    };
    NSMutableArray<NSString *> *wrong = [NSMutableArray array];
    __block int all = 0;
    void (^expect)(NSString *, BOOL) = ^(NSString *what, BOOL holds) {
        all++;
        if (!holds) {
            [wrong addObject:what];
        }
    };
    volatile uint32_t *const now = (volatile uint32_t *)own;
    id<MTLCommandBuffer> (^with)(void (^)(id<MTLCommandBuffer>, id<MTLComputeCommandEncoder>)) = ^(void (^encode)(id<MTLCommandBuffer>, id<MTLComputeCommandEncoder>)) {
        return run(gOurs, ^(id<MTLCommandBuffer> commands) {
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:kernel];
            [encoder setBuffer:shared offset:0 atIndex:0];
            encode(commands, encoder);
        });
    };
    const MTLSize one = MTLSizeMake(1, 1, 1);

    // a hundred, one after the other
    now[0] = 5;
    gpu = ^(uint32_t *m) { m[0]++; };
    calls = 0;
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        for (int i = 0; i < 100; i++) {
            [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        }
        [encoder endEncoding];
    });
    const int hundred = calls;
    expect([NSString stringWithFormat:@"a hundred dispatches: %u", now[0]], now[0] == 105);

    // counts that the job before wrote
    now[0] = 1;
    now[1] = now[2] = 1;
    gpu = ^(uint32_t *m) { m[0] = 7; };
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder dispatchThreadgroupsWithIndirectBuffer:shared indirectBufferOffset:0 threadsPerThreadgroup:one];
        [encoder endEncoding];
    });
    expect([NSString stringWithFormat:@"counts of the job before: %u", groups], groups == 7);

    // a loop that ends by what its job writes
    now[0] = 6;
    __block int turns = 0;
    gpu = ^(uint32_t *m) { m[0]--; turns++; };
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        [(id)encoder encodeStartDoWhile];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [(id)encoder encodeEndDoWhile:shared offset:0 comparison:2 referenceValue:0];
        [encoder endEncoding];
    });
    expect([NSString stringWithFormat:@"a loop of six turns: %d", turns], turns == 6);

    // the CPU copies between dispatches what the one wrote, and writes what the other reads
    now[0] = 1;
    now[16] = 0;
    gpu = ^(uint32_t *m) { m[0] = m[0] == 1 ? 0x31323334 : m[16]; };
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder endEncoding];
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit copyFromBuffer:shared sourceOffset:0 toBuffer:other destinationOffset:0 size:4];
        [blit fillBuffer:shared range:NSMakeRange(64, 4) value:9];
        [blit endEncoding];
        encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:kernel];
        [encoder setBuffer:shared offset:0 atIndex:0];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder endEncoding];
    });
    expect(@"a copy between two dispatches", *(uint32_t *)other.contents == 0x31323334);
    expect([NSString stringWithFormat:@"what a copy left for a dispatch: %x", now[0]], now[0] == 0x09090909);

    // who is told by an event, and by the buffer itself, looks at once
    now[0] = 20;
    gpu = ^(uint32_t *m) { m[0]++; };
    Looker *event = [Looker new];
    __block uint32_t atEvent = 0, atSchedule = 0;
    event.looks = ^{
        atEvent = now[0];
        now[1] = 77; // and answers, for the job after it
    };
    __block uint32_t answered = 0;
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        [commands addScheduledHandler:^(id<MTLCommandBuffer> b) { atSchedule = now[0]; }];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder endEncoding];
        [commands encodeSignalEvent:(id<MTLEvent>)event value:1];
        encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:kernel];
        [encoder setBuffer:shared offset:0 atIndex:0];
        gpu = ^(uint32_t *m) { m[0]++; answered = m[1]; };
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder endEncoding];
    });
    expect([NSString stringWithFormat:@"an event's value: %u, and the answer %u", atEvent, answered], atEvent == 21 && answered == 77);
    expect([NSString stringWithFormat:@"a buffer that is scheduled: %u", atSchedule], atSchedule == 22);

    // pixels over the memory: sampled as the job before wrote them, and written by the CPU after a kernel's image
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> over = [shared newTextureWithDescriptor:d offset:0 bytesPerRow:64];
    now[0] = 0;
    __block int job = 0;
    __block uint32_t sampled = 0, written = 0;
    const BOOL straight = getenv("V3DINROWS") == NULL || atoi(getenv("V3DINROWS")) != 0;
    gpu = ^(uint32_t *m) {
        job++;
        id<MTLBuffer> copy = [(id)over sampledMemory];
        if (job == 1) {
            m[0] = 0x44332211;
        } else if (job == 2) {
            memcpy(&sampled, copy.contents, 4);
        } else if (job == 3) {
            memset(straight ? (void *)m : copy.contents, 0x5a, 16 * 16 * 4); // where the kernel writes: into the program's rows, or into the copy (V3DINROWS=0)
        } else {
            written = m[0];
        }
    };
    with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder setTexture:over atIndex:0];
        [encoder setBuffer:other offset:0 atIndex:0];
        [encoder setComputePipelineState:samples];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder setComputePipelineState:writes];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder setBuffer:shared offset:0 atIndex:0];
        [encoder setComputePipelineState:kernel];
        [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        [encoder endEncoding];
    });
    expect([NSString stringWithFormat:@"pixels that the job before wrote: %x", sampled], sampled == 0x44332211);
    expect([NSString stringWithFormat:@"pixels that a kernel wrote: %x", written], written == 0x5a5a5a5a);

    // a dispatch that fails: the ones after it do not run, and what those before it wrote is there
    now[0] = 30;
    gpu = ^(uint32_t *m) { m[0]++; };
    __block int failing = 0;
    gComputes = ^(const struct BroadcomV3D71Compute *call, struct BroadcomV3D71DrawResult *result) {
        if (++failing == 3) {
            result->failed = kBroadcomV3D71Computing;
            result->result = (uint32_t)kIOReturnVMError;
        }
    };
    id<MTLCommandBuffer> failed = with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
        for (int i = 0; i < 5; i++) {
            [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
        }
        [encoder endEncoding];
    });
    expect([NSString stringWithFormat:@"after a dispatch that failed: %u", now[0]], now[0] == 33 && failed.error != nil);

    // and what the program writes between two command buffers
    gComputes = nil;
    uint32_t sum = 0;
    for (uint32_t k = 0; k < 5; k++) {
        now[0] = 100 * k;
        with(^(id<MTLCommandBuffer> commands, id<MTLComputeCommandEncoder> encoder) {
            [encoder dispatchThreadgroups:one threadsPerThreadgroup:one];
            [encoder endEncoding];
        });
        sum += now[0] == 100 * k + 1;
    }
    expect([NSString stringWithFormat:@"five command buffers: %u", sum], sum == 5);

    gSync = nil;
    gCompute = nil;
    check(wrong.count == 0, [NSString stringWithFormat:@"dispatches with the program's own memory, and whoever looks at it between them, have what the other wrote: %@",
                                                       wrong.count == 0 ? [NSString stringWithFormat:@"%d of %d", all, all] : [wrong componentsJoinedByString:@"; "]]);
    check(hundred <= 2, [NSString stringWithFormat:@"a hundred dispatches in a row flush the program's own memory %d times", hundred]);
    free(memory);
    free(seen);
}

static void checkFlushes(void)
{
    withKext(^{
        flushes();
    });
}

static uint32_t gHeard;
static volatile uint32_t *gLooksAt;
static void (*gBytesChanged)(id, SEL, const void *, NSUInteger);

static void hears(id copies, SEL which, const void *bytes, NSUInteger length)
{
    gHeard = *gLooksAt;
    gBytesChanged(copies, which, bytes, length);
}

/// A surface's memory as a buffer by its address, which is the public way: other programs are told of each dispatch that wrote it, and look at once. So the
/// caches have to have forgotten what was there before by then, and not only at the end of the command buffer.
static void surfaceByAddress(void)
{
    IOSurfaceRef surface = newSurface(64, 64);
    id<MTLTexture> texture = textureOf(surface);
    const NSUInteger bytes = IOSurfaceGetAllocSize(surface);
    uint8_t *own = IOSurfaceGetBaseAddress(surface), *memory = calloc(1, bytes), *seen = calloc(1, bytes);
    NSError *error = nil;
    id<MTLLibrary> library = [gOurs newLibraryWithSource:@"kernel void k(device uint *n [[buffer(0)]]) { n[0]++; }\n" options:nil error:&error];
    id<MTLComputePipelineState> kernel = [gOurs newComputePipelineStateWithFunction:[library newFunctionWithName:@"k"] error:&error];
    id<MTLBuffer> buffer = [gOurs newBufferWithBytesNoCopy:own length:bytes options:MTLResourceStorageModeShared deallocator:nil];
    Method method = class_getInstanceMethod(NSClassFromString(@"BroadcomV3D71Copies"), NSSelectorFromString(@"bytes:length:"));
    if (kernel == nil || buffer == nil || texture == nil || method == NULL) {
        check(NO, @"no kernel for a surface's memory");
        return;
    }
    const uint32_t handle = [[(id)buffer memory] handle];
    gSync = ^(uint64_t which, uint64_t how) {
        for (NSUInteger i = 0; which == handle && i + 4 <= bytes; i += 4) {
            uint32_t *c = (uint32_t *)(void *)(own + i), *s = (uint32_t *)(void *)(seen + i), *m = (uint32_t *)(void *)(memory + i);
            if (*c != *s) {
                *m = *c;
            }
            if (how == kBroadcomV3D71SyncFlush) {
                *c = *m;
            }
            *s = *c;
        }
    };
    __block uint32_t ran = 0, right = 0;
    gLooksAt = (volatile uint32_t *)(void *)own;
    gCompute = ^(const struct BroadcomV3D71Compute *call) {
        right += ran != 0 && gHeard == ran; // what was heard after the one before
        ((uint32_t *)(void *)memory)[0]++;
        ran++;
    };
    gLooksAt[0] = 0;
    gBytesChanged = (void (*)(id, SEL, const void *, NSUInteger))method_setImplementation(method, (IMP)hears);
    run(gOurs, ^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:kernel];
        [encoder setBuffer:buffer offset:0 atIndex:0];
        for (int i = 0; i < 5; i++) {
            [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        }
        [encoder endEncoding];
    });
    right += gHeard == ran;
    method_setImplementation(method, (IMP)gBytesChanged);
    gSync = nil;
    gCompute = nil;
    check(ran == 5 && right == 5, [NSString stringWithFormat:@"whoever is told that a kernel wrote a surface, by its address, finds what it wrote: after %u of %u dispatches", right, ran]);
    CFRelease(surface);
    free(memory);
    free(seen);
}

static void checkSurfaceByAddress(void)
{
    withKext(^{
        surfaceByAddress();
    });
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "textures <plug-in bundle> [<part of a check's name>]\n");
            return 2;
        }
        (void)checkCallsAlone; // calls.m's, which is not run
        setvbuf(stdout, NULL, _IOLBF, 0);
        setenv("V3DPRETEND", "1", 1);
        setenv("V3DPERF", "1", 1);
        setenv("V3DLOOPS", "1", 0);
        setenv("V3DCACHE", "", 0);
        alarm(120); // rather than wait for ever
        [[NSBundle bundleWithPath:@(argv[1])] load];
        makesAgainWhatIsGivenBack();
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        gOurs = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        if (gOurs == nil) {
            printf("textures: FAILED: %s does not load\n", argv[1]);
            return 1;
        }
        [(id)gOurs _setAcceleratorService:nil];
        [(id)gOurs initLimits];
        [(id)gOurs initFeatureQueries];
        [(id)gOurs initWorkarounds];
        gProgram = argv[0];
        gBundle = argv[1];
        if (argc > 2 && strcmp(argv[2], "child:rest") == 0) {
            restChild();
            return 0;
        }
        gQueue = [gOurs newCommandQueue];
        const struct {
            const char *name;
            void (*run)(void);
        } checks[] = {{"keptanswers", checkKeptAnswers}, {"twoblocks", checkTwoBlocks}, {"usedmemory", checkUsedMemory}, {"manypieces", checkManyPieces}, {"rest", checkRest},
                      {"earlylevels", checkEarlyLevels}, {"corners", checkCorners}, {"manysizes", checkManySizes},
                      {"writers", checkWriters}, {"manybytes", checkManyBytes}, {"flushes", checkFlushes}, {"surfacebyaddress", checkSurfaceByAddress}};
        for (size_t i = 0; i < sizeof(checks) / sizeof(checks[0]); i++) {
            if (argc > 2 && strstr(checks[i].name, argv[2]) == NULL) {
                continue;
            }
            @autoreleasepool {
                @try {
                    checks[i].run();
                } @catch (NSException *exception) {
                    check(NO, [NSString stringWithFormat:@"%s: the program ends: %@", checks[i].name, exception.reason]);
                }
            }
        }
        printf("textures: %d checks, %s\n", gChecked, gChecked == 0 ? "FAILED: no check has that name" : gFailed == 0 ? "all hold" : "FAILED");
        return gFailed != 0 || gChecked == 0;
    }
}
