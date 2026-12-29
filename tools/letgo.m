// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  letgo.m
//
//  letgo <plug-in bundle> [pictures] [kills]: what becomes of a program's memory, with the real kext and a plug-in that need not be the
//  installed one. Pictures over the program's own bytes are drawn and let go by the thousand; bytes are given back while a picture or a
//  copy still needs them; the GPU's addresses are filled up to a rest, which with a kext that has one set of them for all programs is
//  WindowServer's; and copies of this program are killed while they draw. After each part the GPU must have as much memory as before.
//
//  With a GPU that does not work, as in QEMU, what is drawn is not looked at. Needs scenes.metallib beside it.
//

#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <signal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithAcceleratorPort:(io_registry_entry_t)port;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (id<MTLTexture>)newTextureWithBytesNoCopy:(void *)bytes length:(NSUInteger)length descriptor:(MTLTextureDescriptor *)descriptor
                                deallocator:(void (^)(void *pointer, NSUInteger length))deallocator;
@end

enum {
    kSide = 64,
    kRow = kSide * 4,
    kPicture = kRow * kSide,
    kPiece = 256 << 10,    // around each picture, so that what is not let go adds up
    kLoose = 48 << 20,     // what other programs may take or give back meanwhile
    kRest = 160 << 20,     // of the GPU's addresses, for WindowServer while the others are taken
};

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> pipeline;
static id<MTLSamplerState> nearest;
static io_service_t service;
static BOOL works;
static int failures;

static void check(BOOL holds, NSString *what)
{
    printf("letgo: %s%s\n", holds ? "" : "FAILED: ", what.UTF8String);
    fflush(stdout);
    failures += !holds;
}

/// Of all the properties, not of the one alone: for that one macOS asks the kext in a way that does not have it renew the numbers
/// (IORegistryEntry::copyProperty(const char *), which goes straight to the table), and they stay what they were for ever.
static int64_t number(NSString *key)
{
    CFMutableDictionaryRef properties = NULL;
    if (IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) != KERN_SUCCESS) {
        return -1;
    }
    NSDictionary *all = CFBridgingRelease(properties);
    NSNumber *found = all[@"PerformanceStatistics"][key];
    return found != nil ? found.longLongValue : -1;
}

/// The kext brings its numbers up to date once a second at most, whoever asks: what is read a second after the last thing that this program
/// did has that in it, and what is read before may not.
static int64_t addressesFree(void)
{
    usleep(1100000);
    return number(@"V3DAddressBytesFree");
}

/// Goes down by what programs have the GPU see, all of them together: the free addresses are those of one program, whichever has the most.
static int64_t memoryLeft(void)
{
    usleep(1100000);
    int64_t given = number(@"V3DMappedMemory");
    given = given >= 0 ? given : number(@"Alloc system memory"); // the same, of a kext without that number
    return given >= 0 ? (1ll << 40) - given : -1;
}

/// The addresses that are missing since `before`, once that settles: the kext lets go when the job after is done
static int64_t missing(int64_t before)
{
    int64_t less = 0;
    for (int i = 0; i < 6; i++) {
        less = before - memoryLeft();
        if (less <= kLoose) {
            break;
        }
    }
    return less;
}

/// The kext's number of free addresses goes down by what a buffer takes, and up again. Without that no comparison below says anything.
static void numbersMove(void)
{
    enum { kBytes = 256 << 20 };
    const int64_t before = memoryLeft();
    int64_t with = 0;
    @autoreleasepool {
        id<MTLBuffer> buffer = [device newBufferWithLength:kBytes options:MTLResourceStorageModeShared];
        with = buffer != nil ? before - memoryLeft() : -1;
    }
    const int64_t after = missing(before);
    check(before > 0 && llabs(with - kBytes) <= kLoose && after <= kLoose,
          [NSString stringWithFormat:@"a buffer of 256 MB takes %lld MB of the kext's free addresses, and %lld MB stay missing when it is gone%@", with >> 20, after >> 20,
           llabs(with - kBytes) > (1 << 20) || llabs(after) > (1 << 20) ? @" (the number is of all programs: another one took or gave back some meanwhile)" : @""]);
}

static BOOL start(const char *bundlePath, const char *program)
{
    NSError *error = nil;
    NSBundle *bundle = [NSBundle bundleWithPath:@(bundlePath)];
    Class class = [bundle loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
    service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator"));
    if (class == Nil || service == IO_OBJECT_NULL) {
        printf("letgo: FAILED: %s\n", class == Nil ? error.description.UTF8String : "there is no BroadcomV3D71Accelerator, or its GPU failed the self-test (v3dpretend=1 offers it all the same)");
        return NO;
    }
    io_connect_t connection = IO_OBJECT_NULL;
    struct BroadcomV3D71Info info = {0};
    size_t size = sizeof(info);
    if (IOServiceOpen(service, mach_task_self(), 0, &connection) == KERN_SUCCESS) {
        IOConnectCallStructMethod(connection, kBroadcomV3D71GetInfo, NULL, 0, &info, &size);
        IOServiceClose(connection);
    }
    works = (info.works & kBroadcomV3D71Works) != 0;
    device = [[class alloc] initWithAcceleratorPort:service];
    if (device == nil) {
        printf("letgo: FAILED: the kext does not let this program in\n");
        return NO;
    }
    [(id)device _setAcceleratorService:nil];
    [(id)device initLimits];
    [(id)device initFeatureQueries];
    [(id)device initWorkarounds];
    NSString *shaders = [[@(program) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"scenes.metallib"];
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:shaders] error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"scene_vertex"];
    d.fragmentFunction = [library newFunctionWithName:@"scene_sample"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
    v.attributes[0].format = MTLVertexFormatFloat3;
    v.attributes[1].format = MTLVertexFormatFloat4;
    v.attributes[1].offset = 12;
    v.layouts[0].stride = 28;
    d.vertexDescriptor = v;
    pipeline = library != nil ? [device newRenderPipelineStateWithDescriptor:d error:&error] : nil;
    nearest = [device newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    queue = [device newCommandQueue];
    if (pipeline == nil || queue == nil) {
        printf("letgo: FAILED: nothing to draw with: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    return YES;
}

static MTLTextureDescriptor *described(MTLPixelFormat format, NSUInteger side)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:side height:side mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead;
    return d;
}

/// Draws the picture over a target of `side`, whose first 64 by 64 pixels are then the picture's
static id<MTLTexture> draw(id<MTLTexture> picture, NSUInteger side)
{
    static const float corners[3][7] = {{-1, -1, 0.5f, 1, 1, 1, 1}, {3, -1, 0.5f, 1, 1, 1, 1}, {-1, 3, 0.5f, 1, 1, 1, 1}};
    const float level = 0;
    MTLTextureDescriptor *d = described(MTLPixelFormatBGRA8Unorm, side);
    d.usage |= MTLTextureUsageRenderTarget;
    id<MTLTexture> target = [device newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:pipeline];
    [encoder setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [encoder setFragmentTexture:picture atIndex:0];
    [encoder setFragmentSamplerState:nearest atIndex:0];
    [encoder setFragmentBytes:&level length:sizeof(level) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    return !works || commands.error == nil ? target : nil;
}

static BOOL shows(id<MTLTexture> target, const void *bytes)
{
    if (!works) {
        return YES;
    }
    static uint8_t has[kPicture];
    memset(has, 0, sizeof(has));
    [target getBytes:has bytesPerRow:kRow fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
    return target != nil && memcmp(has, bytes, kPicture) == 0;
}

static mach_vm_address_t memory(mach_vm_size_t bytes)
{
    mach_vm_address_t at = 0;
    return mach_vm_allocate(mach_task_self(), &at, bytes, VM_FLAGS_ANYWHERE) == KERN_SUCCESS ? at : 0;
}

static void paint(void *bytes, uint32_t seed)
{
    for (uint32_t i = 0; i < kPicture / 4; i++) {
        ((uint32_t *)bytes)[i] = (i + 1) * 2654435761u + seed * 40503u;
    }
}

static int regions(void)
{
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return info.region_count;
}

/// A picture over the program's bytes, by one of two ways
static id<MTLTexture> over(void *bytes, int way, void (^done)(void *, NSUInteger))
{
    if (way == 0) {
        return [[device newBufferWithBytesNoCopy:bytes length:kPiece options:MTLResourceStorageModeShared deallocator:done]
            newTextureWithDescriptor:described(MTLPixelFormatBGRA8Unorm, kSide) offset:0 bytesPerRow:kRow];
    }
    return [(id)device newTextureWithBytesNoCopy:bytes length:kPiece descriptor:described(MTLPixelFormatBGRA8Unorm, kSide) deallocator:done];
}

static void manyPictures(int count)
{
    enum { kPlaces = 16 };
    const mach_vm_address_t at = memory(kPlaces * kPiece);
    __block int done = 0;
    int wrong = 0;
    int64_t before = 0;
    int mappings = 0;
    for (int i = -100; i < count; i++) { // the first hundred leave behind what the device keeps for good
        if (i == 0) {
            before = memoryLeft();
            mappings = regions();
            done = wrong = 0;
        }
        @autoreleasepool {
            void *bytes = (void *)(at + (mach_vm_address_t)((i + 100) % kPlaces) * kPiece);
            paint(bytes, (uint32_t)i);
            id<MTLTexture> picture = over(bytes, i & 1, ^(void *p, NSUInteger n) { done++; });
            wrong += picture == nil || !shows(draw(picture, kSide), bytes);
        }
    }
    const int64_t less = missing(before);
    const int more = regions() - mappings;
    check(wrong == 0 && done == count && less <= kLoose && more < 200,
          [NSString stringWithFormat:@"%d pictures over this program's bytes: %d wrong, %d given back; %lld KB of the GPU's addresses missing, %d mappings more",
                                     count, wrong, done, less >> 10, more]);
    mach_vm_deallocate(mach_task_self(), at, kPlaces * kPiece);
}

/// The bytes are the program's to give back, also while a picture or a copy still needs them; and others can come to their address
static void givenBack(void)
{
    int wrong = 0;
    static uint8_t first[kPicture];
    for (int i = 0; i < 40; i++) {
        @autoreleasepool {
            mach_vm_address_t at = memory(kPiece);
            paint((void *)at, 1000 + (uint32_t)i);
            memcpy(first, (void *)at, kPicture);
            id<MTLTexture> picture = i % 3 < 2 ? over((void *)at, i % 3, nil) : nil, target = nil;
            id<MTLBuffer> source = nil;
            id<MTLCommandBuffer> commands = nil;
            if (picture == nil) { // a copy, which can end WindowServer if its source is gone
                source = [device newBufferWithBytesNoCopy:(void *)at length:kPiece options:MTLResourceStorageModeShared deallocator:nil];
                target = [device newTextureWithDescriptor:described(MTLPixelFormatBGRA8Unorm, kSide)];
                commands = [queue commandBuffer];
                id<MTLBlitCommandEncoder> encoder = [commands blitCommandEncoder];
                [encoder copyFromBuffer:source sourceOffset:0 sourceBytesPerRow:kRow sourceBytesPerImage:kPicture sourceSize:MTLSizeMake(kSide, kSide, 1)
                              toTexture:target destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
                [encoder endEncoding];
            }
            mach_vm_deallocate(mach_task_self(), at, kPiece);
            const BOOL others = i & 1 && mach_vm_allocate(mach_task_self(), &at, kPiece, VM_FLAGS_FIXED) == KERN_SUCCESS;
            if (others) {
                memset((void *)at, 0x55, kPiece);
            }
            if (commands != nil) {
                [commands commit];
                [commands waitUntilCompleted];
            } else {
                target = draw(picture, kSide);
            }
            wrong += !shows(target, first);
            if (others) {
                mach_vm_deallocate(mach_task_self(), at, kPiece);
            }
        }
    }
    check(wrong == 0, [NSString stringWithFormat:@"40 times bytes given back before they were drawn or copied: %d wrong", wrong]);
}

/// The GPU has 4 GiB of addresses for a program. The same memory is wrapped over and over, each time a page further on.
static void noRoom(void)
{
    enum { kLarge = 128 << 20, kSmall = 32 << 20, kShift = 16384, kMost = 200 };
    const mach_vm_address_t at = memory(kLarge + kMost * kShift);
    const int64_t before = memoryLeft();
    int refused = 0, made = 0;
    __block int done = 0;
    // Counted here, since the kext's number is a second old. A kext that has addresses for each program tells what is left to the one with the
    // most memory, which is this one only once it has filled its own.
    const BOOL apart = number(@"V3DPrograms") > 0;
    int64_t rest = apart ? (1ll << 32) - 0x02000000 - (int64_t)device.currentAllocatedSize : addressesFree();
    @autoreleasepool {
        NSMutableArray *held = [NSMutableArray array];
        for (int i = 0; i < kMost; i++) {
            const int64_t bytes = rest >= kRest + kLarge ? kLarge : rest >= kRest + kSmall ? kSmall : 0;
            if (bytes == 0) {
                break;
            }
            id<MTLBuffer> buffer = [device newBufferWithBytesNoCopy:(void *)(at + (mach_vm_address_t)i * kShift) length:(NSUInteger)bytes
                                                            options:MTLResourceStorageModeShared deallocator:nil];
            if (buffer == nil) {
                refused++;
                break;
            }
            [held addObject:buffer];
            rest -= bytes;
        }
        const int64_t told = addressesFree();
        // a picture that is larger than what is left: its 256 MB are the same 128 MB twice
        const NSUInteger side = 4096, bytes = side * side * 16;
        mach_vm_address_t twice = memory(bytes);
        for (NSUInteger k = 0; k < bytes / kLarge; k++) {
            mach_vm_address_t part = twice + k * kLarge;
            vm_prot_t now = 0, most = 0;
            mach_vm_remap(mach_task_self(), &part, kLarge, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), at, FALSE, &now, &most, VM_INHERIT_NONE);
        }
        const int mappings = regions();
        for (int i = 0; i < 5; i++) {
            @autoreleasepool {
                id<MTLTexture> large = [(id)device newTextureWithBytesNoCopy:(void *)twice length:bytes descriptor:described(MTLPixelFormatRGBA32Float, side)
                                                                 deallocator:^(void *p, NSUInteger n) { done++; }];
                made += large != nil;
            }
        }
        const int left = regions() - mappings;
        const mach_vm_address_t small = memory(kPiece);
        paint((void *)small, 7);
        BOOL drawn = NO;
        @autoreleasepool {
            drawn = shows(draw(over((void *)small, 1, nil), kSide), (void *)small);
        }
        check(refused == 0 && rest < kRest + kSmall && llabs(told - rest) <= kLoose && made == 0 && done == 0 && left < 10 && drawn,
              [NSString stringWithFormat:@"%lu buffers fill the GPU's addresses up to %lld MB, the kext says %lld; 5 pictures of %lu MB more: %d made, %d told that they are done with, "
                                         @"%d mappings left; a small one is %s", (unsigned long)held.count, rest >> 20, told >> 20, (unsigned long)(bytes >> 20), made, done,
                                         left, drawn ? "still drawn" : "NOT drawn"]);
        mach_vm_deallocate(mach_task_self(), small, kPiece);
        mach_vm_deallocate(mach_task_self(), twice, bytes);
    }
    const int64_t less = missing(before);
    check(less <= kLoose, [NSString stringWithFormat:@"and all given back: %lld KB of the GPU's addresses missing", less >> 10]);
    mach_vm_deallocate(mach_task_self(), at, kLarge + kMost * kShift);
}

/// What a copy of this program does until it is killed: 64 MB of its own memory wrapped, and large pictures drawn without a pause
static int child(void)
{
    enum { kLarge = 64 << 20, kLargeSide = 2048 };
    const mach_vm_address_t at = memory(kLarge);
    memset((void *)at, 0x31, kLarge);
    MTLTextureDescriptor *d = described(MTLPixelFormatBGRA8Unorm, kLargeSide);
    id<MTLTexture> picture = [(id)device newTextureWithBytesNoCopy:(void *)at length:kLarge descriptor:d deallocator:nil];
    if (picture == nil) {
        printf("no picture\n");
        return 1;
    }
    for (int i = 0;; i++) {
        @autoreleasepool {
            if (i == 1) {
                printf("draws\n");
                fflush(stdout);
            }
            if (draw(picture, kLargeSide) == nil) {
                return 1;
            }
        }
    }
}

static void killed(const char *program, const char *bundle, int count)
{
    const int64_t before = memoryLeft(), failed = number(@"V3DFailedJobs"), stuck = number(@"V3DFailedResets");
    int ended = 0;
    for (int i = 0; i < count; i++) {
        @autoreleasepool {
            NSTask *task = [NSTask new];
            NSPipe *pipe = [NSPipe pipe];
            task.executableURL = [NSURL fileURLWithPath:@(program)];
            task.arguments = @[@(bundle), @"--child"];
            task.standardOutput = pipe;
            if (![task launchAndReturnError:NULL]) {
                continue;
            }
            const BOOL drew = [[pipe.fileHandleForReading availableData] isEqual:[@"draws\n" dataUsingEncoding:NSUTF8StringEncoding]];
            usleep(1000 * (1 + (uint32_t)(i * 7) % 23)); // at another place of its work each time
            kill(task.processIdentifier, SIGKILL);
            [task waitUntilExit];
            ended += drew && task.terminationReason == NSTaskTerminationReasonUncaughtSignal && task.terminationStatus == SIGKILL;
        }
    }
    const int64_t less = missing(before);
    const int64_t faults = number(@"V3DFailedJobs") - failed, resets = number(@"V3DFailedResets") - stuck;
    check(ended == count && less <= kLoose && (!works || (faults == 0 && resets == 0)),
          [NSString stringWithFormat:@"%d of %d programs killed while they drew; %lld KB of the GPU's addresses missing, %lld jobs failed, %lld resets failed",
                                     ended, count, less >> 10, faults, resets]);
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 2) {
            printf("letgo <plug-in bundle> [pictures] [kills]\n");
            return 2;
        }
        const BOOL isChild = argc > 2 && strcmp(argv[2], "--child") == 0;
        if (!start(argv[1], argv[0])) {
            return 1;
        }
        if (isChild) {
            return child();
        }
        const int pictures = argc > 2 ? atoi(argv[2]) : 5000, kills = argc > 3 ? atoi(argv[3]) : 20;
        NSDate *began = [NSDate date];
        printf("letgo: the kext's GPU %s; %lld MB of its addresses are free, %lld jobs failed so far\n",
               works ? "works" : "does NOT work: nothing drawn is looked at", addressesFree() >> 20, number(@"V3DFailedJobs"));
        numbersMove();
        givenBack();
        manyPictures(pictures);
        noRoom();
        killed(argv[0], argv[1], kills);
        manyPictures(100); // and all is as it was
        printf("letgo: %s after %.0f s\n", failures == 0 ? "all holds" : "FAILED", -began.timeIntervalSinceNow);
    }
    return failures != 0;
}
