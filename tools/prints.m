// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  prints.m
//
//  prints <plug-in bundle> <build/prints.metallib> <folder>: what functions print (tools/prints.metal), without a Pi. Each kernel runs on this Mac's GPU, and as a
//  job of the plug-in in build/qpu-run, one instruction of the V3D after the other. What that leaves in the job's log the plug-in puts into Metal's own
//  log state, as after a job on a V3D. Both sides' handlers have to hear the same, in any order. tools/prints.sh runs it.
//
//  Built with WHOLEWAY and tools/soft's library, whose device is then the only one: prints <build/prints.metallib> [<folder>]: the whole way, with the software GPU behind
//  the plug-in: what many dispatches of a command buffer, one that never stops, several threads at once, and one that fails leave in the logs, and in the memory beside them.
//  With a folder for the jobs' files: how many logs there were for them, too; but after a failure all jobs run then, so that is left out.
//
#import <dlfcn.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (void)setInternalLogBufferResidencySet:(id)set;
- (void)decodeLog;
- (void *)contents;
- (NSUInteger)length;
@end

static id<MTLLogState> logOf(id<MTLDevice> device, MTLLogLevel level, NSInteger size, NSMutableArray<NSString *> *heard)
{
    MTLLogStateDescriptor *d = [MTLLogStateDescriptor new];
    d.level = level;
    d.bufferSize = size;
    NSError *error = nil;
    id<MTLLogState> log = [device newLogStateWithDescriptor:d error:&error];
    if (log == nil) {
        printf("prints: FAILED: no log of %s: %s\n", object_getClassName(device), error.localizedDescription.UTF8String);
        exit(1);
    }
    [log addLogHandler:^(NSString *subsystem, NSString *category, MTLLogLevel of, NSString *message) {
        @synchronized(heard) {
            [heard addObject:[NSString stringWithFormat:@"%@|%@|%ld|%@", subsystem, category, (long)of, message]];
        }
    }];
    return log;
}

#ifdef WHOLEWAY
extern id<MTLDevice> pretendDevice(void);

/// How many logs there were for the jobs in the folder that `before` has not (each job's file says where its is), and how many jobs
static NSUInteger logsOf(NSString *folder, NSSet *before, unsigned *jobs)
{
    NSMutableSet *places = [NSMutableSet set];
    *jobs = 0;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
        if ([before containsObject:file] || ![file hasPrefix:@"compute-"]) {
            continue;
        }
        NSString *job = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:file] encoding:NSUTF8StringEncoding error:NULL];
        const NSRange at = [job rangeOfString:@"\nstored log "];
        (*jobs)++;
        if (at.location != NSNotFound) {
            [places addObject:[[job substringFromIndex:NSMaxRange(at)] componentsSeparatedByString:@" "].firstObject];
        }
    }
    return places.count;
}

static int wholeWay(NSString *metallib, NSString *folder)
{
    if (folder != nil) {
        setenv("V3DLISTS", folder.fileSystemRepresentation, 1);
    }
    id<MTLDevice> device = pretendDevice();
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:metallib] error:&error];
    NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *states = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"counted", @"talks", @"fails", @"together"]) {
        id<MTLFunction> function = [library newFunctionWithName:name];
        states[name] = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        if (states[name] == nil) {
            printf("prints: FAILED: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
            return 1;
        }
    }
    // the program's memory on both sides of whatever the driver makes: nobody may write there
    NSMutableArray<id<MTLBuffer>> *others = [NSMutableArray array];
    id<MTLBuffer> (^guard)(void) = ^{
        id<MTLBuffer> b = [device newBufferWithLength:1 << 16 options:0];
        memset(b.contents, 0x5a, b.length);
        [others addObject:b];
        return b;
    };
    guard();
    id<MTLBuffer> out = [device newBufferWithLength:4096 options:0];
    void (^encode)(id<MTLComputeCommandEncoder>, NSString *, uint32_t) = ^(id<MTLComputeCommandEncoder> e, NSString *name, uint32_t number) {
        [e setComputePipelineState:states[name]];
        [e setBuffer:out offset:0 atIndex:0];
        [e setBytes:&number length:4 atIndex:1];
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    };
    __block int failed = 0;
    void (^say)(BOOL, NSString *) = ^(BOOL good, NSString *what) {
        failed += !good;
        printf("prints: %s: %s\n", what.UTF8String, good ? "ok" : "FAILED");
    };
    // whether the lines are "thread 0" to "thread <count - 1>", each once, in any order; or, if `some`, whether they are among these, and none twice
    BOOL (^threads)(NSArray *, NSUInteger, BOOL) = ^BOOL(NSArray *heard, NSUInteger count, BOOL some) {
        NSMutableSet *all = [NSMutableSet setWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            [all addObject:[NSString stringWithFormat:@"(null)|(null)|%ld|thread %lu", (long)MTLLogLevelNotice, (unsigned long)i]];
        }
        NSSet *got = [NSSet setWithArray:heard];
        return got.count == heard.count && (some ? got.count != 0 && [got isSubsetOfSet:all] : [got isEqualToSet:all]);
    };
    id<MTLCommandBuffer> (^buffer)(id<MTLCommandQueue>, id<MTLLogState>) = ^(id<MTLCommandQueue> queue, id<MTLLogState> log) {
        MTLCommandBufferDescriptor *d = [MTLCommandBufferDescriptor new];
        d.logState = log;
        return [queue commandBufferWithDescriptor:d];
    };
    id<MTLCommandQueue> queue = [device newCommandQueue];
    NSSet *(^files)(void) = ^{
        return [NSSet setWithArray:[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]];
    };

    // many dispatches: one log for all of them
    NSSet *before = files();
    NSMutableArray *heard = [NSMutableArray array];
    id<MTLCommandBuffer> b = buffer(queue, logOf(device, MTLLogLevelDebug, 1 << 20, heard));
    for (uint32_t k = 0; k < 20; k++) {
        id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
        encode(e, @"counted", 64 * k);
        [e endEncoding];
    }
    guard();
    [b commit];
    [b waitUntilCompleted];
    unsigned jobs;
    NSUInteger logs = logsOf(folder, before, &jobs);
    say(b.error == nil && (folder == nil || (jobs == 20 && logs == 1)) && threads(heard, 20 * 64, NO),
        [NSString stringWithFormat:@"20 dispatches of a command buffer%@: %lu lines", folder != nil ? [NSString stringWithFormat:@", %u jobs with %lu log(s)", jobs, (unsigned long)logs] : @"",
                                    (unsigned long)heard.count]);

    // no log state: nobody hears, and there is no memory for it
    before = files();
    b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    encode(e, @"counted", 0);
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    logs = logsOf(folder, before, &jobs);
    say(b.error == nil && (folder == nil || (jobs == 1 && logs == 0)) && ((const uint32_t *)out.contents)[63] == 63, @"without a log state the kernel runs, and no log is made");

    // a loop that says far more than there is room for, a dispatch after it, and the same log in the next command buffer
    heard = [NSMutableArray array];
    id<MTLLogState> log = logOf(device, MTLLogLevelDebug, 1 << 14, heard);
    b = buffer(queue, log);
    e = [b computeCommandEncoder];
    encode(e, @"talks", 1000);
    encode(e, @"counted", 64000);
    [e endEncoding];
    guard();
    [b commit];
    [b waitUntilCompleted];
    const NSUInteger first = heard.count;
    BOOL good = b.error == nil && threads(heard, 64064, YES);
    [heard removeAllObjects];
    b = buffer(queue, log);
    e = [b computeCommandEncoder];
    encode(e, @"counted", 0);
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    say(good && b.error == nil && threads(heard, 64, NO),
        [NSString stringWithFormat:@"64064 lines into a log of 16 KiB: %lu heard, none twice; %lu of the next command buffer's", (unsigned long)first, (unsigned long)heard.count]);

    // four threads, each with a queue of its own, one log for all
    heard = [NSMutableArray array];
    log = logOf(device, MTLLogLevelDebug, 1 << 20, heard);
    __block _Atomic int errors = 0;
    dispatch_apply(4, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t t) {
        MTLCommandQueueDescriptor *q = [MTLCommandQueueDescriptor new];
        q.logState = t % 2 != 0 ? log : nil;
        id<MTLCommandQueue> mine = [device newCommandQueueWithDescriptor:q];
        for (uint32_t k = 0; k < 10; k++) {
            id<MTLCommandBuffer> own = t % 2 != 0 ? [mine commandBuffer] : buffer(mine, log);
            id<MTLComputeCommandEncoder> encoder = [own computeCommandEncoder];
            encode(encoder, @"counted", (uint32_t)(64 * (10 * t + k)));
            [encoder endEncoding];
            [own commit];
            [own waitUntilCompleted];
            errors += own.error != nil;
        }
    });
    say(errors == 0 && threads(heard, 4 * 10 * 64, NO), [NSString stringWithFormat:@"four threads with one log: %lu lines", (unsigned long)heard.count]);

    // a kernel with all of it at once: SIMD groups of 32, a texture's bytes in 32 bits, a buffer that is unset and then is not, and lines
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:8 mipmapped:NO];
    id<MTLTexture> bytes = [device newTextureWithDescriptor:t];
    uint8_t pixels[128][4];
    double sums[4] = {0};
    for (uint32_t i = 0; i < 128; i++) {
        memset(pixels[i], (int)(i * 37 % 256), 4);
        sums[i / 32] += i * 37 % 256;
    }
    [bytes replaceRegion:MTLRegionMake2D(0, 0, 16, 8) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
    id<MTLBuffer> two[2] = {[device newBufferWithLength:4 * 40128 options:0], [device newBufferWithLength:4 * 40128 options:0]};
    for (uint32_t i = 0; i < 128; i++) {
        ((float *)two[0].contents)[40000 + i] = i + 1;
        ((float *)two[1].contents)[40000 + i] = 1000 + i;
    }
    for (int set = 0; set < 2; set++) {
        heard = [NSMutableArray array];
        b = buffer(queue, logOf(device, MTLLogLevelDebug, 1 << 16, heard));
        e = [b computeCommandEncoder];
        [e setComputePipelineState:states[@"together"]];
        [e setTexture:bytes atIndex:0];
        [e setBuffer:out offset:0 atIndex:0];
        [e setBuffer:two[0] offset:0 atIndex:2];
        [e setBuffer:set ? two[1] : nil offset:0 atIndex:3];
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        [e endEncoding];
        guard();
        [b commit];
        [b waitUntilCompleted];
        unsigned wrong = 0, said = 0;
        for (uint32_t i = 0; i < 128; i++) {
            const double should = sums[i / 32] + (i % 3 != 0 ? i + 1 : set ? 1000 + i : 0);
            wrong += fabs(((const float *)out.contents)[i] - should) > 0.01;
        }
        for (uint32_t k = 0; k < 4; k++) {
            said += [heard containsObject:[NSString stringWithFormat:@"(null)|(null)|%ld|group %u sum %u", (long)MTLLogLevelNotice, k, (unsigned)(sums[k] * 16)]];
        }
        say(b.error == nil && wrong == 0 && said == 4 && heard.count == 4, [NSString stringWithFormat:@"a kernel that has all at once, one of its two buffers %s: %u of 128 numbers wrong, "
                                                                             @"%u of 4 lines right of %lu", set ? "set" : "unset", wrong, said, (unsigned long)heard.count]);
    }

    if (folder == nil) {
        // a dispatch that fails in the middle: what was said until then is told, what comes after it does not run, and the next buffer works
        heard = [NSMutableArray array];
        log = logOf(device, MTLLogLevelDebug, 1 << 20, heard);
        b = buffer(queue, log);
        e = [b computeCommandEncoder];
        encode(e, @"counted", 0);
        encode(e, @"fails", 64);
        encode(e, @"counted", 128);
        [e endEncoding];
        guard();
        [b commit];
        [b waitUntilCompleted];
        NSString *last = [NSString stringWithFormat:@"(null)|(null)|%ld|thread 128", (long)MTLLogLevelNotice];
        good = b.error != nil && heard.count > 64 && threads(heard, 128, YES) && ![heard containsObject:last];
        const NSUInteger until = heard.count;
        [heard removeAllObjects];
        b = buffer(queue, log);
        e = [b computeCommandEncoder];
        encode(e, @"counted", 0);
        [e endEncoding];
        [b commit];
        [b waitUntilCompleted];
        say(good && b.error == nil && threads(heard, 64, NO), [NSString stringWithFormat:@"a dispatch that fails: %lu lines until then, %lu of the next command buffer's",
                                                                                          (unsigned long)until, (unsigned long)heard.count]);
    }
    NSUInteger spoilt = 0;
    for (id<MTLBuffer> other in others) {
        for (NSUInteger i = 0; i < other.length; i++) {
            spoilt += ((const uint8_t *)other.contents)[i] != 0x5a;
        }
    }
    say(spoilt == 0, [NSString stringWithFormat:@"the program's own memory beside the logs: %lu bytes are others", (unsigned long)spoilt]);
    printf("prints: the whole way: %d failed\n", failed);
    return failed != 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        return argc < 2 ? 2 : wholeWay(@(argv[1]), argc > 2 ? @(argv[2]) : nil);
    }
}

#else

static void dispatch(id<MTLDevice> device, id<MTLLibrary> library, NSString *name, id<MTLLogState> log, BOOL byBuffer)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    if (pipeline == nil) {
        printf("prints: FAILED: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    MTLCommandQueueDescriptor *q = [MTLCommandQueueDescriptor new];
    MTLCommandBufferDescriptor *b = [MTLCommandBufferDescriptor new];
    if (byBuffer) {
        b.logState = log;
    } else {
        q.logState = log;
    }
    id<MTLCommandBuffer> buffer = [[device newCommandQueueWithDescriptor:q] commandBufferWithDescriptor:b];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:pipeline];
    float numbers[256][4];
    for (int i = 0; i < 1024; i++) {
        numbers[i / 4][i % 4] = (float)(i * 37 % 501 - 250) * 0.171875f;
    }
    [e setBuffer:[device newBufferWithLength:4096 options:0] offset:0 atIndex:0];
    [e setBuffer:[device newBufferWithBytes:numbers length:sizeof(numbers) options:0] offset:0 atIndex:1];
    if ([name isEqualToString:@"waits"]) {
        [e setThreadgroupMemoryLength:128 atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    } else if ([name isEqualToString:@"part"]) {
        [e setThreadgroupMemoryLength:128 atIndex:0];
        [e dispatchThreads:MTLSizeMake(53, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    } else {
        [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    }
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
}

/// The bytes of a line "@<address> <hexadecimal>", the first of the job: its program
static NSData *programOf(NSString *job, uint32_t *address)
{
    const NSUInteger from = [job rangeOfString:@"\n@"].location;
    const char *c = job.UTF8String + from + 2;
    char *end;
    *address = (uint32_t)strtoul(c, &end, 16);
    NSMutableData *bytes = [NSMutableData data];
    for (c = end + 1; c[0] > ' ' && c[1] > ' '; c += 2) {
        const char pair[3] = {c[0], c[1], 0};
        const uint8_t byte = (uint8_t)strtoul(pair, NULL, 16);
        [bytes appendBytes:&byte length:1];
    }
    return bytes;
}

typedef unsigned (*PutLines)(id<MTLLogState> state, const uint8_t *log, NSUInteger length, const uint8_t *code, NSUInteger codeLength, uint32_t address);
typedef id (*NewLines)(id<MTLDevice> device, id<MTLLogState> state);
typedef void (*TellLines)(id<MTLLogState> state, id lines, id code);

/// What a function's stray stores can do to the memory for its lines, and to the log's own: the next dispatch finds the first as it has to be, and nobody writes behind the second.
/// `left`, `program`, `address`: of a job that printed
static int strayStores(id<MTLDevice> device, void *image, PutLines put, NSData *left, NSData *program, uint32_t address)
{
    const NewLines newLines = (NewLines)dlsym(image, "BroadcomV3D71NewLines");
    const TellLines tellLines = (TellLines)dlsym(image, "BroadcomV3D71TellLines");
    NSMutableArray<NSString *> *heard = [NSMutableArray array];
    id<MTLLogState> log = logOf(device, MTLLogLevelDebug, 1 << 16, heard);
    id lines = newLines != NULL ? newLines(device, log) : nil;
    if (lines == nil || tellLines == NULL || left.length == 0) {
        printf("prints: FAILED: no memory for lines, or no job that printed\n");
        return 1;
    }
    uint32_t *head = [lines contents];
    const uint32_t length = (uint32_t)[lines length];
    NSString *wrong = @"";
    // the end of the memory alone; and all of it, as if everything were used
    for (int all = 0; all < 2; all++) {
        head[1] = 0xfffffff0;
        if (all) {
            memset(head, 0xff, length);
        }
        tellLines(log, lines, lines);
        BOOL empty = head[0] == 16 && head[3] == 0;
        for (uint32_t i = 4; i < length / 4; i++) {
            empty &= head[i] == 0;
        }
        if (head[1] != length || !empty) {
            wrong = [wrong stringByAppendingFormat:@" %s: it ends at %#x, not at %#x, and is %s;", all ? "all of it" : "its end", head[1], length, empty ? "empty" : "not empty"];
        }
    }
    // the places in Metal's own ring: size, level, end, start
    uint32_t *ring = ((id<MTLBuffer>)object_getIvar(log, class_getInstanceVariable(object_getClass(log), "_logBuffer"))).contents;
    for (int place = 2; place < 4; place++) {
        const uint32_t before = ring[place];
        ring[place] = ring[0];
        if (put(log, left.bytes, left.length, program.bytes, program.length, address) != 0) {
            wrong = [wrong stringByAppendingFormat:@" the log's own %s behind its memory: it is written all the same;", place == 2 ? "end" : "start"];
        }
        ring[place] = before;
    }
    const unsigned good = put(log, left.bytes, left.length, program.bytes, program.length, address);
    [(id)log decodeLog];
    if (good == 0 || heard.count != good) {
        wrong = [wrong stringByAppendingFormat:@" after that %u lines put and %lu heard;", good, (unsigned long)heard.count];
    }
    printf("prints: stray stores into the memory for lines and into the log:%s %s\n", wrong.UTF8String, wrong.length == 0 ? "ok" : "FAILED");
    return wrong.length != 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "prints <plug-in bundle> <metallib> <folder>\n");
            return 2;
        }
        setenv("V3DLISTS", argv[3], 1);
        NSError *error = nil;
        Class class = [[NSBundle bundleWithPath:@(argv[1])] loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> ours = class != Nil ? [[class alloc] initWithInfo:&info] : nil, theirs = MTLCreateSystemDefaultDevice();
        [(id)ours _setAcceleratorService:nil];
        [(id)ours initLimits];
        [(id)ours initFeatureQueries];
        [(id)ours initWorkarounds];
        // Metal makes this set once in a process, for the first of its devices that has a log: the second one would get no log
        // (the device does not keep it: unless this does, it is gone when the logs are made, and what has its memory gets the messages)
        static id<MTLResidencySet> set;
        set = [ours newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
        [(id)ours setInternalLogBufferResidencySet:set];
        PutLines put = (PutLines)dlsym(RTLD_DEFAULT, "BroadcomV3D71PutLines");
        void *image = RTLD_DEFAULT;
        if (put == NULL && class != Nil) {
            Dl_info where;
            image = dladdr((__bridge void *)class, &where) != 0 ? dlopen(where.dli_fname, RTLD_NOLOAD | RTLD_LAZY) : NULL;
            put = image != NULL ? (PutLines)dlsym(image, "BroadcomV3D71PutLines") : NULL;
        }
        NSURL *url = [NSURL fileURLWithPath:@(argv[2])];
        id<MTLLibrary> library = [ours newLibraryWithURL:url error:&error], reference = [theirs newLibraryWithURL:url error:&error];
        if (library == nil || reference == nil || put == NULL) {
            printf("prints: FAILED: no device, no library, or a plug-in without BroadcomV3D71PutLines: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        // and made from the source while the program runs, by another compiler, in whose libraries Metal's own logs are other variables
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.enableLogging = YES;
        NSString *source = [NSString stringWithContentsOfFile:@"tools/prints.metal" encoding:NSUTF8StringEncoding error:&error];
        id<MTLLibrary> made = [ours newLibraryWithSource:source options:options error:&error], madeToo = [theirs newLibraryWithSource:source options:options error:&error];
        if (made == nil || madeToo == nil) {
            printf("prints: FAILED: no library from the source: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        static const struct { const char *name; MTLLogLevel level; NSInteger size; BOOL byBuffer, bySource; } runs[] = {
            {"simple", MTLLogLevelDebug, 1 << 20, NO}, {"simple", MTLLogLevelDebug, 1 << 20, YES}, {"kinds", MTLLogLevelDebug, 1 << 20, NO}, {"levels", MTLLogLevelDebug, 1 << 20, NO},
            {"levels", MTLLogLevelNotice, 1 << 20, NO}, {"levels", MTLLogLevelFault, 1 << 20, NO}, {"grouped", MTLLogLevelDebug, 1 << 20, NO},
            {"passed", MTLLogLevelDebug, 1 << 20, NO},
            {"chosen", MTLLogLevelDebug, 1 << 20, NO}, {"chosen", MTLLogLevelError, 1 << 20, NO}, {"ofkinds", MTLLogLevelDebug, 1 << 20, NO}, {"ofkinds", MTLLogLevelNotice, 1 << 20, NO},
            {"turns", MTLLogLevelDebug, 1 << 20, NO}, {"chosen", MTLLogLevelDebug, 1 << 20, NO, YES}, {"levels", MTLLogLevelDebug, 1 << 20, NO, YES}, {"waits", MTLLogLevelDebug, 1 << 20, NO}, {"bare", MTLLogLevelInfo, 1 << 20, NO}, {"part", MTLLogLevelInfo, 1 << 20, NO},
            {"simple", MTLLogLevelDebug, 1024, NO},
        };
        int failed = 0;
        NSData *someLeft = nil, *someProgram = nil; // of the first job that printed
        uint32_t someAddress = 0;
        for (size_t k = 0; k < sizeof(runs) / sizeof(runs[0]); k++) {
            NSString *name = @(runs[k].name);
            NSMutableArray<NSString *> *want = [NSMutableArray array], *got = [NSMutableArray array];
            dispatch(theirs, runs[k].bySource ? madeToo : reference, name, logOf(theirs, runs[k].level, runs[k].size, want), runs[k].byBuffer);
            NSFileManager *files = NSFileManager.defaultManager;
            NSSet *before = [NSSet setWithArray:[files contentsOfDirectoryAtPath:@(argv[3]) error:NULL]];
            id<MTLLogState> log = logOf(ours, runs[k].level, runs[k].size, got);
            dispatch(ours, runs[k].bySource ? made : library, name, log, runs[k].byBuffer);
            unsigned lines = 0, jobs = 0;
            uint32_t lost = 0;
            for (NSString *file in [files contentsOfDirectoryAtPath:@(argv[3]) error:NULL]) {
                if ([before containsObject:file] || ![file hasPrefix:@"compute-"]) {
                    continue;
                }
                NSString *path = [@(argv[3]) stringByAppendingPathComponent:file];
                NSTask *task = [NSTask new];
                task.executableURL = [NSURL fileURLWithPath:@"build/qpu-run"];
                task.arguments = @[ @"", path ];
                task.standardOutput = [NSPipe pipe];
                [task launchAndReturnError:&error];
                [task waitUntilExit];
                NSData *left = [NSData dataWithContentsOfFile:[path stringByAppendingString:@".log.raw"]];
                uint32_t address;
                NSData *program = programOf([NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL], &address);
                if (left.length >= 16) {
                    lost += ((const uint32_t *)left.bytes)[3];
                    lines += put(log, left.bytes, left.length, program.bytes, program.length, address);
                    if (someLeft == nil && lines != 0) {
                        someLeft = left;
                        someProgram = program;
                        someAddress = address;
                    }
                }
                [(id)log decodeLog];
                jobs++;
            }
            // macOS 27.2 hears what is written to os_log_disabled as well (with an Apple M-series GPU). Its name says that it is not, and here it is not
            [want filterUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF CONTAINS 'nobody hears' AND NOT SELF CONTAINS 'silent 1'"]];
            BOOL named = YES;
            if ([name isEqualToString:@"chosen"] || [name isEqualToString:@"turns"]) { // see there
                NSArray<NSString *> *names = @[@"(null)|(null)|", @"some.program|numbers|", @"some.program|others|", @"some.program|one|"];
                for (NSString *line in got) {
                    named &= [line hasPrefix:names[(NSUInteger)[line substringFromIndex:line.length - 1].integerValue]];
                }
                for (NSMutableArray<NSString *> *lines in @[want, got]) {
                    for (NSUInteger i = 0; i < lines.count; i++) {
                        NSArray<NSString *> *parts = [lines[i] componentsSeparatedByString:@"|"];
                        lines[i] = [parts[2] stringByAppendingString:parts[3]];
                    }
                }
            }
            [want sortUsingSelector:@selector(compare:)];
            [got sortUsingSelector:@selector(compare:)];
            // a log that is too small loses other lines on the one GPU than on the other: none twice, none that is wrong, and those that are lost are counted
            NSMutableSet *all = [NSMutableSet set];
            for (int i = 0; i < 256; i++) {
                [all addObject:[NSString stringWithFormat:@"(null)|(null)|%ld|thread %d", (long)MTLLogLevelNotice, i]];
            }
            const BOOL small = runs[k].size == 1024;
            const BOOL good = small ? got.count > 0 && lines + lost == 256 && got.count <= lines && [NSSet setWithArray:got].count == got.count && [[NSSet setWithArray:got] isSubsetOfSet:all]
                                    : named && want.count > 0 && [got isEqualToArray:want];
            failed += !good;
            printf("prints: %-7s level %ld, %7ld bytes%s: %lu lines, of this Mac's GPU %lu; %u jobs, %u lines in their logs, %u left out: %s\n", name.UTF8String, (long)runs[k].level,
                   (long)runs[k].size, runs[k].byBuffer ? ", of the buffer" : runs[k].bySource ? ", from its source" : "", (unsigned long)got.count, (unsigned long)want.count, jobs, lines, lost, good ? "ok" : "FAILED");
            if (!named) {
                printf("    a line has another log than it says\n");
            }
            for (NSUInteger i = 0, shown = 0; !good && !small && i < MAX(got.count, want.count) && shown < 6; i++) {
                NSString *a = i < got.count ? got[i] : @"(none)", *b = i < want.count ? want[i] : @"(none)";
                if (![a isEqualToString:b]) {
                    printf("    has   %s\n    wants %s\n", a.UTF8String, b.UTF8String);
                    shown++;
                }
            }
        }
        failed += strayStores(ours, image, put, someLeft, someProgram, someAddress);
        printf("prints: %d of %zu failed\n", failed, sizeof(runs) / sizeof(runs[0]) + 1);
        return failed != 0;
    }
}
#endif
