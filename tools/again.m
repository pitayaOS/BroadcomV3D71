// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  again.m
//
//  again <case>...: a failure is never for good, and the log does not fall silent about it. With the V3D in software (tools/soft/soft.m), whose jobs fail when they are told to and whose clock can be set ahead, and
//  a shader compiler that fails when it is told to (tools/again-compiler.c). Each case in a program of its own: tools/again.sh.
//
//    log       command buffers, draws, dispatches, copies and memory that fail again and again: the 1st, 2nd, 4th ... is said, and once more after a quiet day
//    perf      with V3DPERF=1: the line that counts what failed and what was well again
//    whole     pipelines whose programs are not to be had. For want of memory once: what is drawn with them is missing for a second, and then there. Always: how often they are tried, how much of the time that
//              takes, and that all else is drawn. Refused by the compiler: never tried again. Also those of a kind of draw of their own, those that draw nothing and write a buffer, and those that are
//              compiled for the contents of their buffers. With V3DLATE=1, as WindowServer gets them
//    contents  the same of the programs that such a pipeline has for each content, and of those for points
//    kernels   the same of kernels
//    checks    a kernel is looked at before its pipeline is given: want of memory is no refusal, neither here nor in the next program (V3DCACHE; `checked` is that one)
//    seconds   with V3DKNOWNNOW=1: the program for known arguments that a kernel gets beside its own
//    fair      a kernel that fails always, after 0.3 s each time, is asked for before a pipeline that failed once: that one has its turn all the same
//    library   the compiler's file is not there when it is needed first, for half a minute: tried once a second, and all is drawn when it is back; and how wide a kernel's SIMD groups are, which was asked meanwhile
//    number    the file cannot be read when programs are to get their names: these are not kept, and the next ones are (V3DCACHE; `numbered` is the next program, which finds them)
//    replaced  the driver is replaced by another version while the program runs, before it has needed its compiler: it goes on with the one that it began with (OTHER=<a library of another version>)
//    server    the same for WindowServer half a minute after its start, whose sandbox does not let a file be loaded that was taken away (V3DASWINDOWSERVER=1)
//    closed    the same, but the program has closed the file that the plug-in held open for that, and has another under its number: nothing is loaded by that
//    folder    the folder for kept programs is not there: looked for once a minute (V3DSOFTFOLDER)
//    surface   there is no surface to find out whether IOSurface shows the end of a write
//    opening   the kext does not let the program in when Metal asks for its device: it is waited for, and else comes later, to Metal's own list and to whoever listens for new devices. (Metal's functions are this Mac's, and
//              its own GPU is in the list too: nothing is drawn with that)
//    rest      a kernel whose arguments change all the time is not watched for ten seconds, and then it is again. (This and the next two: V3DPERF=1 V3DSOFTMICROS, each job is said to take so long)
//    slower    a program for known arguments that seemed slower than the general one, by one job of 20 ms, goes, and comes again after four times as much work
//    long      the same in dispatches that take longer than the program was worth: it is waited for longer each time
//    room      one that had to go for others, and had paid for itself, comes again as soon as at first. (Each job takes a millisecond less than the one before it, so the second program seems the faster one)
//    hardly    one that had to go for others, and had saved nothing, is waited for longer
//    deaf      macOS does not tell the program when memory is short: it is asked for that again a minute later (V3DSOFTDEAF=1)
//    keptoff   in a sandbox that lets the program read neither the compiler nor that folder: this is asked once
//
#import "anyv3d.h"
#import <IOKit/IOKitLib.h>
#import <copyfile.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <sys/stat.h>

static void (*softFaults)(unsigned), (*softLater)(uint64_t), (*softNone)(unsigned, unsigned), (*softNoSurfaces)(unsigned);
static NSString *gCompiler; // the library's file
enum Kind { PIPELINES, KERNELS, KEYS, CHECKS, SECONDS }; // tools/again-compiler.c
enum How { NOTHING, NO_MEMORY, REFUSED };
@interface NSObject (WhatMetalCalls)
- (id)initWithAcceleratorPort:(io_registry_entry_t)port;
@end
static void (*compilerFails)(unsigned kind, unsigned how, unsigned many, unsigned long long nanoseconds);
static unsigned (*compilerCalls)(unsigned kind);
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static id<MTLTexture> gPicture;
static unsigned gWrong;
static const char *gCase = "";

static const uint64_t kSecond = 1000000000, kDay = 24 * 3600 * kSecond;

// `which` makes another function of each: the driver keeps the programs of those that it has compiled
static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "constant int which [[function_constant(0)]];\n"
    "struct V { float4 at [[position]]; };\n"
    "vertex V corner(uint k [[vertex_id]]) { V v; v.at = float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); return v; }\n"
    "fragment float4 grey() { return float4(0.25, 0.5, 0.75, 1); }\n"
    "fragment float4 shade() { return float4(which / 255.0, 0, 1, 1); }\n"
    "struct Way { uint kind; };\n"
    "fragment float4 decided(constant Way &way [[buffer(0)]]) {\n"
    "    if (way.kind == 1) return float4(which / 255.0, 1, 0, 1); if (way.kind == 2) return float4(which / 255.0, 0, 0, 1); return float4(which / 255.0, 1, 1, 1); }\n"
    "vertex void writes(uint k [[vertex_id]], device uint *to [[buffer(0)]]) { to[k] = which + k; }\n"
    "struct P { float4 at [[position]]; float size [[point_size]]; };\n"
    "vertex P point(uint k [[vertex_id]]) { P p; p.at = float4(0, 0, 0, 1); p.size = 40; return p; }\n"
    "fragment float4 inside(V v [[stage_in]], float3 w [[barycentric_coord]]) { return float4(which / 255.0, 0, round(w.x + w.y + w.z), 1); }\n"
    "kernel void counts(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = k * 3 + which; }\n"
    "kernel void paints(texture2d<float, access::write> to [[texture(0)]], uint2 at [[thread_position_in_grid]]) { to.write(float4(which / 255.0, 0, 1, 1), at); }\n"
    "kernel void sums(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = simd_sum(1u) + which; }\n"
    "kernel void adds(device uint *to [[buffer(0)]], constant uint *by [[buffer(1)]], uint k [[thread_position_in_grid]]) { uint v = k; for (uint i = 0; i < by[0]; i++) v = v * 3 + by[1]; to[k] = v; }\n";

/// What the work below needs of a device. Nil, or why there is none
static NSString *begins(id<MTLDevice> device)
{
    NSError *error = nil;
    gDevice = device;
    gLibrary = [gDevice newLibraryWithSource:kSource options:nil error:&error];
    gQueue = [gDevice newCommandQueue];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    gPicture = [gDevice newTextureWithDescriptor:d];
    return gLibrary != nil ? nil : error.localizedDescription;
}

static void check(BOOL right, NSString *what)
{
    printf("again: %s: %s: %s\n", gCase, right ? "ok" : "WRONG", what.UTF8String);
    fflush(stdout);
    gWrong += !right;
}

#pragma mark What the driver says

static NSMutableArray<NSString *> *gLines;

/// All that the driver writes from now on, whether for the kernel's log or not, comes here too
static void listens(void)
{
    gLines = [NSMutableArray array];
    Method write = class_getInstanceMethod([gDevice class], @selector(write:toKernel:));
    __block IMP before;
    before = method_setImplementation(write, imp_implementationWithBlock(^(id device, NSString *text, BOOL kernel) {
        @synchronized(gLines) {
            [gLines addObject:text];
        }
        ((void (*)(id, SEL, NSString *, BOOL))before)(device, @selector(write:toKernel:), text, kernel);
    }));
    unsetenv("V3DLOG"); // with which each time is said
    unsetenv("V3DDRAWS");
}

/// Those since the last call that begin so, and the last of them
static NSUInteger lines(NSString *begin, NSString **last)
{
    NSUInteger count = 0;
    @synchronized(gLines) {
        for (NSString *line in gLines) {
            if ([line hasPrefix:begin]) {
                count++;
                *last = line;
            }
        }
        [gLines removeAllObjects];
    }
    return count;
}

enum Failing { kBuffers, kPrograms, kKernels, kSeconds, kCompiler, kNumber, kFolder, kSurface, kOpening }; // enum BroadcomV3D71Failing

/// One of the driver's functions by its name, or NULL
static void *ofDriver(const char *name)
{
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            return dlsym(dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY), name);
        }
    }
    return NULL;
}

/// How often something failed and was well again, as the driver counts it. One without such a count says 0
static void counted(enum Failing kind, uint64_t *failed, uint64_t *well)
{
    void (*const tell)(uint64_t *) = (void (*)(uint64_t *))ofDriver("BroadcomV3D71FailureCounts");
    uint64_t all[64] = {0};
    if (tell != NULL) {
        tell(all);
    }
    *failed = all[2 * kind];
    *well = all[2 * kind + 1];
}

#pragma mark Work

static id<MTLCommandBuffer> run(void (^encode)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    encode(buffer);
    [buffer commit];
    [buffer waitUntilCompleted];
    return buffer;
}

/// One of the functions above, with that number
static id<MTLFunction> function(NSString *name, int which)
{
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValue:&which type:MTLDataTypeInt atIndex:0];
    return [gLibrary newFunctionWithName:name constantValues:values error:nil];
}

static id<MTLComputePipelineState> kernel(NSString *name, int which)
{
    return [gDevice newComputePipelineStateWithFunction:function(name, which) error:nil];
}

static void dispatch(id<MTLCommandBuffer> buffer, id<MTLComputePipelineState> pipeline, id<MTLBuffer> to, NSUInteger threads)
{
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:to offset:0 atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(threads, 1, 1)];
    [encoder endEncoding];
}

static id<MTLRenderPipelineState> drawer(NSString *vertex, NSString *fragment, int which)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = function(vertex, which);
    d.fragmentFunction = fragment != nil ? function(fragment, which) : nil;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.rasterizationEnabled = fragment != nil;
    return [gDevice newRenderPipelineStateWithDescriptor:d error:nil];
}

static void pass(id<MTLCommandBuffer> buffer, void (^draws)(id<MTLRenderCommandEncoder>))
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = gPicture;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:p];
    draws(encoder);
    [encoder endEncoding];
}

/// The colour in the middle of the picture, 0xAARRGGBB
static uint32_t colour(void)
{
    uint32_t pixel = 0;
    [gPicture getBytes:&pixel bytesPerRow:gPicture.width * 4 fromRegion:MTLRegionMake2D(gPicture.width / 2, gPicture.height / 2, 1, 1) mipmapLevel:0];
    return pixel;
}

/// A picture with that pipeline: whether it has that colour
static BOOL picture(id<MTLRenderPipelineState> state, uint32_t right, void (^draws)(id<MTLRenderCommandEncoder>))
{
    run(^(id<MTLCommandBuffer> b) {
        pass(b, ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder setRenderPipelineState:state];
            draws(encoder);
        });
    });
    return colour() == right;
}

static void triangle(id<MTLRenderCommandEncoder> encoder)
{
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

/// A method without arguments of that protocol for which the class has no code, or NULL
static SEL notWritten(Class class, const char *name)
{
    NSMutableSet<NSString *> *written = [NSMutableSet set];
    for (Class c = class; c != Nil; c = class_getSuperclass(c)) {
        unsigned count = 0;
        Method *methods = class_copyMethodList(c, &count);
        for (unsigned k = 0; k < count; k++) {
            [written addObject:NSStringFromSelector(method_getName(methods[k]))];
        }
        free(methods);
    }
    SEL found = NULL;
    for (int required = 0; required < 2 && found == NULL; required++) {
        unsigned count = 0;
        struct objc_method_description *all = protocol_copyMethodDescriptionList(objc_getProtocol(name), required != 0, YES, &count);
        for (unsigned k = 0; k < count && found == NULL; k++) {
            NSString *one = NSStringFromSelector(all[k].name);
            found = [one containsString:@":"] || [written containsObject:one] || strchr("@QqIiBc", all[k].types[0]) == NULL ? NULL : all[k].name;
        }
        free(all);
    }
    return found;
}

#pragma mark The log

/// `does` is done `times` times, and `each` lines that begin with `begin` are in the log then; and one more when it comes again after a quiet day
static void saysAgain(NSString *what, NSString *begin, int times, NSUInteger each, void (^does)(void))
{
    NSString *last = nil;
    lines(@"", &last);
    for (int i = 0; i < times; i++) {
        @autoreleasepool {
            does();
        }
    }
    const NSUInteger first = lines(begin, &last);
    softLater(kDay);
    does();
    const NSUInteger later = lines(begin, &last);
    check(first == each && later == 1, [NSString stringWithFormat:@"%d times %@: %lu lines (%lu), and after a quiet day %lu (1): %@", times, what, (unsigned long)first, (unsigned long)each, (unsigned long)later, last]);
}

static void caseLog(void)
{
    id<MTLComputePipelineState> counts = kernel(@"counts", 1);
    id<MTLRenderPipelineState> grey = drawer(@"corner", @"grey", 0);
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    // The GPU meets an address without memory, another one each time: the first 16 are said, and then the 32nd, 64th ... 2048th of all
    saysAgain(@"a job fails, each at another address", @"a command buffer failed: The GPU failed at a dispatch", 3000, 16 + 7, ^{
        softFaults(1);
        run(^(id<MTLCommandBuffer> b) { dispatch(b, counts, to, 16); });
    });
    // What is left out in the same words each time: 1, 2, 4 ... 512
    void (^large)(void) = ^{ run(^(id<MTLCommandBuffer> b) { dispatch(b, counts, to, 5000); }); };
    saysAgain(@"a dispatch is left out", @"a dispatch is left out: ", 1000, 10, large);
    saysAgain(@"a command buffer fails for it", @"a command buffer failed: a dispatch is left out: ", 1000, 1, large); // (the 1024th, of those that were there before)
    saysAgain(@"a draw is left out", @"a draw is left out: ", 1000, 10, ^{
        picture(grey, 0, ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder setVertexAmplificationCount:3 viewMappings:NULL];
            triangle(encoder);
        });
    });
    saysAgain(@"a copy is left out", @"a copy is left out: ", 1000, 10, ^{
        run(^(id<MTLCommandBuffer> b) {
            id<MTLBlitCommandEncoder> encoder = [b blitCommandEncoder];
            [encoder copyFromBuffer:to sourceOffset:0 toBuffer:to destinationOffset:0 size:1 << 20];
            [encoder endEncoding];
        });
    });
    saysAgain(@"the kext gives no memory", @"no memory from the kext", 1000, 10, ^{
        softNone(0, 1000);
        const id none = [gDevice newBufferWithLength:3 << 20 options:0];
        softNone(UINT32_MAX, 0);
        if (none != nil) {
            check(NO, @"a buffer without memory for it");
        }
    });
    // A method of a protocol of Metal's that this driver has not: a program may call it for each draw
    const SEL missing = notWritten(object_getClass(grey), "MTLRenderPipelineStateSPI");
    if (missing != NULL) {
        saysAgain([NSString stringWithFormat:@"%s is called, which is not written", sel_getName(missing)], @"not written: ", 1000, 10, ^{ ((void *(*)(id, SEL))objc_msgSend)(grey, missing); });
    } else {
        check(NO, @"no method of a pipeline's is not written: this case needs another one");
    }
    NSString *last = nil;
    for (int i = 0; i < 1000; i++) {
        run(^(id<MTLCommandBuffer> b) { dispatch(b, counts, to, 16); });
    }
    const NSUInteger quiet = lines(@"", &last);
    check(quiet == 0, [NSString stringWithFormat:@"1000 command buffers that go well are %lu lines: %@", (unsigned long)quiet, last]);
}

static void casePerf(void)
{
    id<MTLRenderPipelineState> grey = drawer(@"corner", @"grey", 0);
    void (^one)(void) = ^{ picture(grey, 0, ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); }); };
    NSString *last = nil, *const begin = @"v3dperf: what failed since the program began: ";
    one();
    softLater(6 * kSecond);
    one();
    const NSUInteger before = lines(begin, &last);
    for (int i = 0; i < 6; i++) { // three fail, and after each one goes well
        softFaults(i % 2 == 0);
        one();
    }
    softLater(6 * kSecond);
    one();
    const NSUInteger said = lines(begin, &last);
    softLater(6 * kSecond);
    one();
    NSString *none = nil;
    const NSUInteger again = lines(begin, &none);
    check(before == 0 && said == 1 && again == 0 && [last containsString:@"command buffers 3 times, well again 3 times"],
          [NSString stringWithFormat:@"before a failure %lu lines (0), after three %lu (1), and %lu more (0) when nothing new has failed: %@", (unsigned long)before, (unsigned long)said, (unsigned long)again, last]);
}

#pragma mark Programs that do not compile

/// `next` takes another thing, whose program nobody has compiled yet, and `works` does one picture with it and says whether it came out right.
/// `made`: the thing is there before anything fails, and its programs are what is compiled when it is first used
static void triesAgain(NSString *what, enum Kind kind, enum How how, enum Failing counts, BOOL made, void (^next)(void), BOOL (^works)(void))
{
    id<MTLRenderPipelineState> grey = drawer(@"corner", @"grey", 0);
    BOOL (^beside)(void) = ^BOOL { return picture(grey, 0xff4080bf, ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); }); };
    uint64_t failed[3], well[3];
    counted(counts, &failed[0], &well[0]);
    // Once
    made ? next() : (void)0;
    compilerFails(kind, how, 1, 0);
    made ? (void)0 : next();
    const BOOL first = works(), second = works();
    const unsigned calls = compilerCalls(kind);
    softLater(kSecond / 2);
    const BOOL third = works();
    const unsigned more = compilerCalls(kind) - calls;
    softLater(kSecond);
    int right = 0;
    for (int k = 0; k < 100; k++) {
        right += works();
    }
    counted(counts, &failed[1], &well[1]);
    // (a kernel has a quick first program: one that fails once is the other one's turn, and nobody sees a failure. V3DQUICK=0: as for everything else)
    const BOOL two = kind == KERNELS && how == NOTHING && !(getenv("V3DQUICK") != NULL && atoi(getenv("V3DQUICK")) == 0);
    check((two ? first && second && third : !first && !second && !third) && more == 0 && right == 100, [NSString stringWithFormat:@"%@ fails once: missing for a second (%d), tried %u times in it, and then of 100 pictures %d are right", what, !first && !second && !third,
                                                                                                more, right]);
    check(two || (failed[1] == failed[0] + 1 && well[1] == well[0] + 1), [NSString stringWithFormat:@"  counted: %llu failure, %llu time well again", failed[1] - failed[0], well[1] - well[0]]);
    // Always, and it takes a tenth of a second each time: half a minute of sixty pictures a second
    enum { kPictures = 1800 };
    made ? next() : (void)0;
    const unsigned before = compilerCalls(kind);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    compilerFails(kind, how, UINT32_MAX, kSecond / 10);
    made ? (void)0 : next();
    int others = 0, wrong = 0;
    for (int k = 0; k < kPictures; k++) {
        @autoreleasepool {
            wrong += works();
            others += beside();
            softLater(kSecond / 60);
        }
    }
    const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9;
    const unsigned tries = compilerCalls(kind) - before;
    compilerFails(kind, NOTHING, 0, 0);
    // (a tenth of the time, and before that one try for each thing that is asked for: a kernel's program for the texture's format, for any, and the smallest)
    check(tries >= 20 && tries <= seconds + (two ? 10 : 4) && wrong == 0 && others == kPictures,
          [NSString stringWithFormat:@"  fails always, after 0.1 s each time: tried %u times in %.0f s, %.0f %% of the time; of %d pictures of something else in between %d are right", tries, seconds, tries * 10 / seconds, kPictures, others]);
    softLater(2 * kSecond);
    for (int k = 0; k < 16 && !works(); k++) { // (a kernel that gets a first program is tried twice each time, and so waits for twice as long)
        softLater(kSecond / 2);
    }
    const BOOL there = works() && works();
    counted(counts, &failed[2], &well[2]);
    check(there && (two ? failed[2] - failed[1] >= tries / 2 : failed[2] - failed[1] == tries) && well[2] > well[1], [NSString stringWithFormat:@"  and does not fail any more: %s; counted: %llu failures, %llu time well again", there ? "it is there" : "it is not there",
                                                                                                         failed[2] - failed[1], well[2] - well[1]]);
}

/// The compiler says that it cannot do it: that is asked for once
static void staysRefused(NSString *what, enum Kind kind, unsigned most, BOOL made, void (^next)(void), BOOL (^works)(void))
{
    made ? next() : (void)0;
    compilerFails(kind, REFUSED, UINT32_MAX, 0);
    const unsigned before = compilerCalls(kind);
    made ? (void)0 : next();
    int right = 0;
    for (int k = 0; k < 600; k++) {
        @autoreleasepool {
            right += works();
            softLater(kSecond / 60);
        }
    }
    const unsigned tries = compilerCalls(kind) - before;
    compilerFails(kind, NOTHING, 0, 0);
    softLater(5 * kSecond);
    right += works();
    check(tries >= 1 && tries <= most && right == 0, [NSString stringWithFormat:@"%@ is refused: asked for %u times (%u) in ten seconds, and never there (%d)", what, tries, most, right]);
}

static int gNumber = 1; // of the function that is used now
static id<MTLRenderPipelineState> gState;
static id<MTLComputePipelineState> gKernel;

static uint32_t shaded(uint32_t rest)
{
    return 0xff000000 | (uint32_t)MIN(gNumber, 255) << 16 | rest;
}

static void caseWhole(void)
{
    void (^next)(void) = ^{ gState = drawer(@"corner", @"shade", ++gNumber); };
    BOOL (^works)(void) = ^BOOL { return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); }); };
    triesAgain(@"a pipeline", PIPELINES, NOTHING, kPrograms, NO, next, works);
    triesAgain(@"a pipeline, in the compiler's words,", PIPELINES, NO_MEMORY, kPrograms, NO, next, works);
    staysRefused(@"a pipeline", PIPELINES, 1, NO, next, works);
    // A fragment function that asks where in its triangle it is, drawn with indices: a pipeline of its own that the first makes
    const uint16_t three[3] = {0, 1, 2};
    id<MTLBuffer> indices = [gDevice newBufferWithBytes:three length:sizeof(three) options:0];
    void (^inside)(void) = ^{ gState = drawer(@"corner", @"inside", ++gNumber); };
    BOOL (^indexed)(void) = ^BOOL {
        return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0];
        });
    };
    triesAgain(@"a pipeline for one kind of draw", PIPELINES, NOTHING, kPrograms, YES, inside, indexed);
    // One that a list of commands has, which is made once and drawn again and again
    __block id<MTLIndirectCommandBuffer> list = nil;
    triesAgain(@"a pipeline in a list of commands", PIPELINES, NOTHING, kPrograms, NO, ^{
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = function(@"corner", ++gNumber);
        d.fragmentFunction = function(@"shade", gNumber);
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        d.supportIndirectCommandBuffers = YES;
        gState = [gDevice newRenderPipelineStateWithDescriptor:d error:nil];
        MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
        l.commandTypes = MTLIndirectCommandTypeDraw;
        l.inheritPipelineState = NO;
        l.maxVertexBufferBindCount = l.maxFragmentBufferBindCount = 1;
        list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:0];
        [[list indirectRenderCommandAtIndex:0] setRenderPipelineState:gState];
        [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0];
    }, ^BOOL { return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { [encoder executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)]; }); });
    // One that draws no pixels, and whose vertices write into a buffer
    id<MTLBuffer> to = [gDevice newBufferWithLength:64 options:0];
    void (^without)(void) = ^{ gState = drawer(@"writes", nil, ++gNumber); };
    BOOL (^written)(void) = ^BOOL {
        memset(to.contents, 0, to.length);
        picture(gState, 0, ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder setVertexBuffer:to offset:0 atIndex:0];
            triangle(encoder);
        });
        const uint32_t *const words = to.contents;
        return words[0] == (uint32_t)gNumber && words[2] == (uint32_t)gNumber + 2;
    };
    triesAgain(@"a pipeline without pixels", KEYS, NOTHING, kPrograms, NO, without, written);
    triesAgain(@"its programs", PIPELINES, NOTHING, kPrograms, NO, without, written);
    // One that is to be compiled for the contents of its buffers: whole that would take minutes for some
    setenv("V3DKEYED", "1", 1);
    void (^keyed)(void) = ^{ gState = drawer(@"corner", @"decided", ++gNumber); };
    BOOL (^decided)(void) = ^BOOL {
        return picture(gState, shaded(0xff00), ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder setFragmentBytes:(uint32_t[1]){1} length:4 atIndex:0];
            triangle(encoder);
        });
    };
    const unsigned whole = compilerCalls(PIPELINES);
    triesAgain(@"what decides the way of a pipeline", KEYS, NOTHING, kPrograms, NO, keyed, decided);
    const unsigned calls = compilerCalls(PIPELINES) - whole;
    check(calls == 2, [NSString stringWithFormat:@"  and it is never compiled whole: %u programs for two pipelines (2)", calls]);
    unsetenv("V3DKEYED");
    // Eight threads draw with one that fails three times, each into a picture of its own
    enum { kThreads = 8, kEach = 120 };
    compilerFails(PIPELINES, NOTHING, 3, 0);
    next();
    const unsigned before = compilerCalls(PIPELINES);
    static _Atomic int wrong, right;
    dispatch_apply(kThreads, DISPATCH_APPLY_AUTO, ^(size_t thread) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:32 height:32 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> own = [gDevice newTextureWithDescriptor:d];
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        for (int k = 0; k < kEach; k++) {
            @autoreleasepool {
                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                p.colorAttachments[0].texture = own;
                p.colorAttachments[0].loadAction = MTLLoadActionClear;
                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLCommandBuffer> b = [queue commandBuffer];
                id<MTLRenderCommandEncoder> encoder = [b renderCommandEncoderWithDescriptor:p];
                [encoder setRenderPipelineState:gState];
                triangle(encoder);
                [encoder endEncoding];
                [b commit];
                [b waitUntilCompleted];
                uint32_t pixel = 0;
                [own getBytes:&pixel bytesPerRow:128 fromRegion:MTLRegionMake2D(16, 16, 1, 1) mipmapLevel:0];
                if (pixel == shaded(0xff)) {
                    atomic_fetch_add(&right, 1);
                } else if (pixel != 0xff000000 || k >= kEach - 10) { // as it was cleared, and at the end not that any more
                    atomic_fetch_add(&wrong, 1);
                }
                softLater(kSecond / 60);
            }
        }
    });
    check(wrong == 0 && right > 0 && compilerCalls(PIPELINES) - before == 3, [NSString stringWithFormat:@"eight threads draw with a pipeline that fails three times: %d of their %d pictures have it, none is wrong (%d), and it was tried %u times more (3)",
                                                                              (int)right, kThreads * kEach, (int)wrong, compilerCalls(PIPELINES) - before]);
}

static void caseContents(void)
{
    setenv("V3DKEYED", "1", 1);
    void (^next)(void) = ^{ gState = drawer(@"corner", @"decided", ++gNumber); };
    BOOL (^of)(uint32_t, uint32_t) = ^BOOL(uint32_t kind, uint32_t rest) {
        return picture(gState, shaded(rest), ^(id<MTLRenderCommandEncoder> encoder) {
            [encoder setFragmentBytes:&kind length:4 atIndex:0];
            triangle(encoder);
        });
    };
    BOOL (^one)(void) = ^BOOL { return of(1, 0xff00); };
    triesAgain(@"a content", PIPELINES, NOTHING, kPrograms, YES, next, one);
    triesAgain(@"a content, in the compiler's words,", PIPELINES, NO_MEMORY, kPrograms, YES, next, one);
    staysRefused(@"a content", PIPELINES, 1, YES, next, one);
    // Other contents of the same pipeline do not wait for one that failed
    next();
    compilerFails(PIPELINES, NOTHING, 1, 0);
    const BOOL first = one(), other = of(2, 0), third = of(3, 0xffff);
    softLater(2 * kSecond);
    const BOOL again = one();
    int right = 0;
    for (uint32_t k = 0; k < 300; k++) { // and they are found, however they come one after the other
        right += of(1 + k % 3, k % 3 == 0 ? 0xff00 : k % 3 == 1 ? 0 : 0xffff);
    }
    check(!first && other && third && again && right == 300, [NSString stringWithFormat:@"beside a content that fails the others are drawn (%d, %d), later it is (%d), and then all of 300 pictures in turn (%d)", other, third, again, right]);
    unsetenv("V3DKEYED");
    // Points whose function gives their size have programs beside those for triangles
    triesAgain(@"a pipeline's programs for points", PIPELINES, NOTHING, kPrograms, YES, ^{ gState = drawer(@"point", @"shade", ++gNumber); },
               ^BOOL { return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { [encoder drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1]; }); });
}

static void caseKernels(void)
{
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    BOOL (^of)(NSUInteger) = ^BOOL(NSUInteger threads) {
        memset(to.contents, 0, to.length);
        run(^(id<MTLCommandBuffer> b) { dispatch(b, gKernel, to, threads); });
        const uint32_t *const words = to.contents;
        return words[threads - 1] == (threads - 1) * 3 + (uint32_t)gNumber;
    };
    void (^next)(void) = ^{ gKernel = kernel(@"counts", ++gNumber); };
    BOOL (^works)(void) = ^BOOL { return of(16); };
    triesAgain(@"a kernel", KERNELS, NOTHING, kKernels, YES, next, works);
    triesAgain(@"a kernel, in the compiler's words,", KERNELS, NO_MEMORY, kKernels, YES, next, works);
    staysRefused(@"a kernel", KERNELS, 2, YES, next, works); // (for that size, and for the smallest, which says whether an image block is what is wrong)
    // One that has run already, for another size of its threadgroups
    triesAgain(@"another size of a kernel", KERNELS, NOTHING, kKernels, YES, ^{ next(); works(); }, ^BOOL { return of(32); });
    staysRefused(@"another size of a kernel", KERNELS, 2, YES, ^{ next(); works(); }, ^BOOL { return of(32); });
    // One whose program is for the format of the texture that it writes, which nobody knows before the first is there
    triesAgain(@"a kernel that writes a texture", KERNELS, NOTHING, kKernels, YES, ^{ gKernel = kernel(@"paints", ++gNumber); }, ^BOOL {
        picture(drawer(@"corner", @"grey", 0), 0, ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); });
        run(^(id<MTLCommandBuffer> b) {
            id<MTLComputeCommandEncoder> encoder = [b computeCommandEncoder];
            [encoder setComputePipelineState:gKernel];
            [encoder setTexture:gPicture atIndex:0];
            [encoder dispatchThreadgroups:MTLSizeMake(8, 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [encoder endEncoding];
        });
        return colour() == shaded(0xff);
    });
}

/// The pipeline of a kernel that is looked at first, and whether it runs: in this program, and in the next one, which finds what this one has kept
static void caseChecks(void)
{
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    NSError *error = nil;
    compilerFails(CHECKS, NO_MEMORY, 1, 0);
    id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithFunction:function(@"counts", 7) error:&error];
    const unsigned calls = compilerCalls(CHECKS);
    if (state != nil) {
        run(^(id<MTLCommandBuffer> b) { dispatch(b, state, to, 16); });
    }
    check(calls == 1 && state != nil && ((const uint32_t *)to.contents)[15] == 45 + 7, [NSString stringWithFormat:@"a kernel that there was no memory to look at has a pipeline, and runs: %@", error.localizedDescription ?: @"no error"]);
    compilerFails(CHECKS, REFUSED, 1, 0);
    state = [gDevice newComputePipelineStateWithFunction:function(@"counts", 8) error:&error];
    check(state == nil && [error.localizedDescription containsString:@"cannot be done"], [NSString stringWithFormat:@"one that is refused has none: %@", error.localizedDescription]);
}

static void caseChecked(void)
{
    NSError *error = nil;
    id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithFunction:function(@"counts", 7) error:&error];
    check(state != nil, [NSString stringWithFormat:@"the next program that wants it gets one: %@", error.localizedDescription ?: @"no error"]);
    state = [gDevice newComputePipelineStateWithFunction:function(@"counts", 8) error:&error];
    check(state == nil && compilerCalls(CHECKS) <= 1, [NSString stringWithFormat:@"and what was refused is known, and not looked at again: %@", error.localizedDescription]);
}

static void caseSeconds(void)
{
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    static uint32_t by[2] = {3, 1};
    gKernel = kernel(@"adds", 0);
    BOOL (^works)(void) = ^BOOL {
        run(^(id<MTLCommandBuffer> b) {
            id<MTLComputeCommandEncoder> encoder = [b computeCommandEncoder];
            [encoder setComputePipelineState:gKernel];
            [encoder setBuffer:to offset:0 atIndex:0];
            [encoder setBytes:by length:sizeof(by) atIndex:1];
            [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
            [encoder endEncoding];
        });
        uint32_t right = 5;
        for (uint32_t k = 0; k < by[0]; k++) {
            right = right * 3 + by[1];
        }
        return ((const uint32_t *)to.contents)[5] == right;
    };
    uint64_t failed[3], well[3];
    counted(kSeconds, &failed[0], &well[0]);
    compilerFails(SECONDS, NOTHING, 1, 0);
    int right = 0;
    for (int k = 0; k < 100; k++) {
        right += works();
    }
    const unsigned once = compilerCalls(SECONDS);
    softLater(2 * kSecond);
    for (int k = 0; k < 100; k++) {
        right += works();
    }
    const unsigned then = compilerCalls(SECONDS);
    counted(kSeconds, &failed[1], &well[1]);
    check(right == 200 && once == 1 && then == 2 && failed[1] == failed[0] + 1 && well[1] == well[0] + 1,
          [NSString stringWithFormat:@"the second program fails once: the first does the work (%d of 200 right), and it is made later: tried %u times (1) and %u (2); counted: %llu failure, %llu time well again", right, once, then,
                                     failed[1] - failed[0], well[1] - well[0]]);
    by[1] = 2;
    compilerFails(SECONDS, NO_MEMORY, UINT32_MAX, kSecond / 10);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    right = 0;
    for (int k = 0; k < 1800; k++) {
        @autoreleasepool {
            right += works();
            softLater(kSecond / 60);
        }
    }
    const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9;
    const unsigned tries = compilerCalls(SECONDS) - then;
    check(right == 1800 && tries >= 20 && tries <= seconds + 2, [NSString stringWithFormat:@"it always fails: tried %u times in %.0f s, and %d of 1800 dispatches are right", tries, seconds, right]);
}

static void caseFair(void)
{
    compilerFails(KERNELS, NO_MEMORY, UINT32_MAX, 3 * kSecond / 10);
    id<MTLComputePipelineState> counts = kernel(@"counts", ++gNumber);
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    for (int k = 0; k < 600; k++) { // ten seconds, in which it is tried again and again
        @autoreleasepool {
            run(^(id<MTLCommandBuffer> b) { dispatch(b, counts, to, 64); });
            softLater(kSecond / 60);
        }
    }
    compilerFails(PIPELINES, NO_MEMORY, 1, 0);
    gState = drawer(@"corner", @"shade", gNumber);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    BOOL right = NO;
    uint32_t pictures = 0;
    for (; pictures < 3600 && !right; pictures++) { // a minute
        @autoreleasepool {
            run(^(id<MTLCommandBuffer> b) { dispatch(b, counts, to, 64); });
            right = picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); });
            softLater(kSecond / 60);
        }
    }
    const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / kSecond;
    check(right && seconds < 10, [NSString stringWithFormat:@"a pipeline that failed once is there (%d) after %.1f s and %u pictures, though a kernel that is asked for before it fails always, 0.3 s each time (%u tries)", right, seconds, pictures,
                                                           compilerCalls(KERNELS)]);
    compilerFails(KERNELS, NOTHING, 0, 0);
}

#pragma mark What is looked at when it is needed first

/// A new pipeline, and whether a picture with it is right
static BOOL one(void)
{
    gState = drawer(@"corner", @"shade", ++gNumber);
    return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); });
}

/// Programs in the folder that V3DCACHE, or `folder`, names, with those that are still being written
static NSUInteger keptIn(NSString *folder)
{
    void (*const allIsWritten)(void) = (void (*)(void))ofDriver("BroadcomV3D71AllIsWritten");
    if (allIsWritten != NULL) {
        allIsWritten();
    }
    NSUInteger count = 0;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        count += [file.pathExtension isEqual:@"v3dc"];
    }
    return count;
}

/// The number under which the plug-in has its compiler's file open. -1: it has not
static int held(void)
{
    for (int file = 3; file < 1024; file++) {
        char path[4096];
        if (fcntl(file, F_GETPATH, path) == 0 && [@(path).lastPathComponent isEqual:gCompiler.lastPathComponent]) {
            return file;
        }
    }
    return -1;
}

static void caseLibrary(void)
{
    close(held()); // else that one is loaded, wherever the file is
    NSString *const aside = [gCompiler stringByAppendingString:@".aside"];
    rename(gCompiler.fileSystemRepresentation, aside.fileSystemRepresentation);
    id<MTLComputePipelineState> sums = kernel(@"sums", 5);
    const NSUInteger before = sums.threadExecutionWidth;
    gState = drawer(@"corner", @"shade", ++gNumber);
    BOOL (^works)(void) = ^BOOL { return picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); }); };
    int right = 0;
    for (int k = 0; k < 1800; k++) {
        @autoreleasepool {
            right += works();
            softLater(kSecond / 60);
        }
    }
    uint64_t failed[2], well[2];
    counted(kCompiler, &failed[0], &well[0]);
    NSString *last = nil;
    const NSUInteger said = lines(@"no compiler", &last);
    check(right == 0 && failed[0] >= 25 && failed[0] <= 32 && said <= 6, [NSString stringWithFormat:@"without the compiler's file nothing is drawn (%d), it is tried %llu times in half a minute, and %lu lines say so: %@", right, failed[0],
                                                                                                    (unsigned long)said, [last substringToIndex:MIN(last.length, 70ul)]]);
    rename(aside.fileSystemRepresentation, gCompiler.fileSystemRepresentation);
    softLater(2 * kSecond);
    for (int k = 0; k < 100; k++) {
        right += works();
    }
    counted(kCompiler, &failed[1], &well[1]);
    check(right == 100 && well[1] == 1, [NSString stringWithFormat:@"when it is back, %d of 100 pictures are right; counted: %llu time well again", right, well[1]]);
    const NSUInteger after = sums.threadExecutionWidth;
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    run(^(id<MTLCommandBuffer> b) { dispatch(b, sums, to, 64); });
    check(before == 16 && after == 32 && ((const uint32_t *)to.contents)[63] == 32 + 5, [NSString stringWithFormat:@"a kernel with SIMD groups said %lu threads for them then (16), says %lu now (32), and has %u", (unsigned long)before,
                                                                                         (unsigned long)after, ((const uint32_t *)to.contents)[63] - 5]);
}

/// As Documents/Using.md says how a bundle is replaced: the old one is removed, and then another is there
static void replaces(void)
{
    unlink(gCompiler.fileSystemRepresentation);
    copyfile(getenv("OTHER"), gCompiler.fileSystemRepresentation, NULL, COPYFILE_ALL);
}

/// How many of ten pictures of a new pipeline are right, and what a new kernel adds
static int drawsAnew(uint32_t *sum)
{
    id<MTLRenderPipelineState> const state = drawer(@"corner", @"shade", ++gNumber);
    int right = 0;
    for (int k = 0; k < 10; k++) {
        right += picture(state, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); });
    }
    id<MTLBuffer> to = [gDevice newBufferWithLength:4096 options:0];
    id<MTLComputePipelineState> const sums = kernel(@"sums", 5);
    run(^(id<MTLCommandBuffer> b) { dispatch(b, sums, to, 64); });
    *sum = ((const uint32_t *)to.contents)[63];
    return right;
}

static void caseReplaced(void)
{
    const int file = held();
    replaces();
    uint32_t sum;
    const int right = drawsAnew(&sum);
    NSString *last = nil;
    const NSUInteger said = lines(@"the driver has been replaced", &last);
    check(file >= 64 && right == 10 && sum == 32 + 5 && said == 1, [NSString stringWithFormat:@"another version of the driver has taken the place of the one that this program runs with (its compiler's file is number %d): %d of 10 pictures are right, a kernel "
                                                                                               @"adds up to %u (37); said %lu time: %@", file, right, sum, (unsigned long)said, last]);
}

static void caseServer(void)
{
    BOOL there = NO;
    unsigned seconds = 0;
    for (; seconds < 100 && !there; seconds++) { // (macOS may let half a minute be longer)
        sleep(1);
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            there = there || strcmp(_dyld_get_image_name(i), gCompiler.fileSystemRepresentation) == 0;
        }
    }
    replaces();
    uint32_t sum;
    const int right = drawsAnew(&sum);
    check(there && seconds >= 25 && right == 10 && sum == 32 + 5, [NSString stringWithFormat:@"WindowServer has its compiler after %u s, before it needs it (%d). When the driver is replaced then, %d of 10 pictures are right, and a kernel adds up to %u (37)", seconds, there,
                                                                                              right, sum]);
}

static void caseClosed(void)
{
    const int file = held(), another = open("/bin/ls", O_RDONLY);
    dup2(another, file);
    replaces();
    uint32_t sum;
    const int right = drawsAnew(&sum);
    NSString *last = nil;
    const NSUInteger said = lines(@"the compiler in the bundle is of another version", &last);
    check(file >= 64 && right == 0 && said == 1, [NSString stringWithFormat:@"a program that has another file under that number (%d) does not go by it: nothing is drawn (%d), and the log says that it has to be started again (%lu)", file, right, (unsigned long)said]);
}

static void caseNumber(void)
{
    close(held()); // else it is read there
    NSString *const folder = @(getenv("V3DCACHE"));
    chmod(gCompiler.fileSystemRepresentation, 0); // (it is loaded already, by this test)
    int right = one() + one();
    const NSUInteger without = keptIn(folder);
    chmod(gCompiler.fileSystemRepresentation, 0755);
    softLater(2 * kSecond);
    right += one();
    uint64_t failed, well;
    counted(kNumber, &failed, &well);
    check(right == 3 && without == 0 && keptIn(folder) == 1 && failed == 1 && well == 1,
          [NSString stringWithFormat:@"as long as nobody can read which compiler it is, programs are drawn with (%d of 3) and not kept (%lu); then they are (%lu); counted: %llu failure, %llu time well again", right, (unsigned long)without,
                                     (unsigned long)keptIn(folder), failed, well]);
}

static void caseNumbered(void)
{
    gNumber += 2; // the third of the program before
    const BOOL right = one();
    check(right && compilerCalls(PIPELINES) == 0, [NSString stringWithFormat:@"the next program finds that one (%d), and compiles %u (0)", right, compilerCalls(PIPELINES)]);
}

static void caseFolder(void)
{
    NSString *const users = @(getenv("V3DSOFTFOLDER") ?: ""), *const folder = [users stringByAppendingPathComponent:@"BroadcomV3D71"];
    if (users.length == 0) {
        check(NO, @"no folder in the place of the user's own");
        return;
    }
    unsetenv("V3DCACHE");
    int right = 0;
    for (int k = 0; k < 360; k++) { // an hour, a new program every ten seconds
        @autoreleasepool {
            right += one();
            softLater(10 * kSecond);
        }
    }
    uint64_t failed[2], well[2];
    counted(kFolder, &failed[0], &well[0]);
    mkdir(users.fileSystemRepresentation, 0700);
    softLater(60 * kSecond);
    right += one();
    const NSUInteger kept = keptIn(folder);
    counted(kFolder, &failed[1], &well[1]);
    check(right == 361 && failed[0] >= 50 && failed[0] <= 61 && kept == 1 && well[1] == 1,
          [NSString stringWithFormat:@"without a folder all is drawn (%d of 361), and it is looked for %llu times in an hour; when it is there the next program is kept (%lu); counted: %llu time well again", right, failed[0], (unsigned long)kept, well[1]]);
}

static void caseSurface(void)
{
    BOOL (*const sees)(void) = (BOOL (*)(void))ofDriver("BroadcomV3D71SeesEnds");
    softNoSurfaces(1);
    const BOOL first = sees(), second = sees();
    softLater(kSecond);
    const BOOL third = sees();
    softNoSurfaces(1000);
    const BOOL always = sees();
    uint64_t failed, well;
    counted(kSurface, &failed, &well);
    check(!first && !second && third && always && failed == 1 && well == 1, [NSString stringWithFormat:@"without a surface to ask it of nobody knows whether a write's end shows (%d, %d), a second later it does (%d) and stays so (%d); counted: %llu failure, "
                                                                                                        "%llu time well again", first, second, third, always, failed, well]);
}

static void caseOpening(void)
{
    void (*const noOpens)(unsigned, kern_return_t) = (void (*)(unsigned, kern_return_t))dlsym(RTLD_DEFAULT, "softNoOpens");
    unsigned (*const opens)(void) = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "softOpens");
    const io_registry_entry_t service = ((uint32_t (*)(void))dlsym(RTLD_DEFAULT, "softService"))();
    Class const class = [gDevice class];
    id<MTLDevice> const first = gDevice;
    dispatch_semaphore_t told = dispatch_semaphore_create(0);
    __block id<MTLDevice> added = nil;
    id<NSObject> observer = nil;
    setenv("V3DREAL", "1", 1); // from here on Metal's functions are Metal's own (tools/programs/pretend.m)
    const NSUInteger others = MTLCopyAllDevicesWithObserver(&observer, ^(id<MTLDevice> device, MTLDeviceNotificationName name) {
        if ([name isEqual:MTLDeviceWasAddedNotification] && [device isKindOfClass:class]) {
            added = device;
            dispatch_semaphore_signal(told);
        }
    }).count;
    id<MTLDevice> (^asks)(void) = ^id<MTLDevice> { return [[class alloc] initWithAcceleratorPort:service]; };

    unsigned before = opens();
    noOpens(1, kIOReturnNoMemory);
    const BOOL waited = asks() != nil;
    check(waited && opens() - before == 2, [NSString stringWithFormat:@"a kext that lacks memory once is asked %u times (2), and the program has its device (%d)", opens() - before, waited]);

    before = opens();
    noOpens(UINT32_MAX, kIOReturnNotPermitted);
    const BOOL refused = asks() == nil;
    sleep(3);
    check(refused && opens() - before == 1, [NSString stringWithFormat:@"a program that the kext refuses has none (%d), and asks %u time (1)", refused, opens() - before]);

    before = opens();
    noOpens(UINT32_MAX, kIOReturnNoMemory);
    const BOOL none = asks() == nil;
    const unsigned atOnce = opens() - before;
    sleep(6);
    const unsigned asked = opens() - before;
    noOpens(0, KERN_SUCCESS);
    const BOOL heard = dispatch_semaphore_wait(told, dispatch_time(DISPATCH_TIME_NOW, 3 * (int64_t)kSecond)) == 0;
    NSArray<id<MTLDevice>> *const all = MTLCopyAllDevices();
    BOOL right = NO;
    if (heard && begins(added) == nil) {
        right = one();
    }
    check(none && atOnce == 5 && asked >= 9 && asked <= 11, [NSString stringWithFormat:@"one that the kext has no memory for has none (%d): it asks %u times at once (5) and then once a second (%u in 6 s)", none, atOnce, asked]);
    check(heard && all.count == others + 1 && [all containsObject:added] && right,
          [NSString stringWithFormat:@"  when there is memory Metal tells of its device (%d), has it in its list (%lu of %lu), and it draws (%d)", heard, (unsigned long)all.count, (unsigned long)others + 1, right]);
    uint64_t failed, well;
    counted(kOpening, &failed, &well);
    check(failed == asked + 1 && well == 2, [NSString stringWithFormat:@"  counted: %llu failures (%u), %llu times well again (2)", failed, asked + 1, well]);
    begins(first);
    check(one(), @"  and what the program had before goes on");

    noOpens(6, kIOReturnNoMemory);
    const BOOL again = asks() == nil;
    sleep(4);
    check(again && MTLCopyAllDevices().count == others + 1, @"another one for the same GPU is not added beside it");
    MTLRemoveDeviceObserver(observer);
}

static void adds(id<MTLComputePipelineState> state, uint32_t by)
{
    static id<MTLBuffer> to;
    to = to ?: [gDevice newBufferWithLength:4096 options:0];
    const struct { uint32_t rounds, by; } arguments = {3, by};
    @autoreleasepool {
        run(^(id<MTLCommandBuffer> b) {
            id<MTLComputeCommandEncoder> encoder = [b computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:to offset:0 atIndex:0];
            [encoder setBytes:&arguments length:sizeof(arguments) atIndex:1];
            [encoder dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [encoder endEncoding];
        });
    }
}

/// So many dispatches of `adds` with this argument. How many programs for known ones were made since the last call, beside
static NSUInteger works(id<MTLComputePipelineState> state, uint32_t by, int times)
{
    for (int k = 0; k < times; k++) {
        adds(state, by);
        usleep(20000);
    }
    usleep(100000);
    NSString *last = nil;
    return lines(@"v3dperf: adds(known)", &last);
}

static void caseRest(void)
{
    id<MTLComputePipelineState> state = kernel(@"adds", 0);
    for (uint32_t k = 0; k < 400; k++) {
        adds(state, 1000 + k);
    }
    const NSUInteger resting = works(state, 7, 8);
    softLater(11 * kSecond);
    const NSUInteger after = works(state, 7, 8);
    check(resting == 0 && after == 1, [NSString stringWithFormat:@"after 400 different arguments nobody looks (%lu), and ten seconds later those that come again have their program (%lu)", (unsigned long)resting, (unsigned long)after]);
    for (uint32_t k = 0; k < 400; k++) {
        adds(state, 5000 + k);
    }
    const NSUInteger others = works(state, 8, 8);
    softLater(11 * kSecond);
    const NSUInteger later = works(state, 8, 8);
    check(others == 0 && later == 1, [NSString stringWithFormat:@"  the same where one has a program: others get none for now (%lu), and later they do (%lu)", (unsigned long)others, (unsigned long)later]);
}

static void caseSlower(void)
{
    id<MTLComputePipelineState> state = kernel(@"adds", 0);
    const NSUInteger first = works(state, 7, 6), again = works(state, 7, 30);
    check(first == 1 && again >= 1 && again <= 3, [NSString stringWithFormat:@"a program that seems slower goes, and is made again (%lu, then %lu more in 30 dispatches)", (unsigned long)first, (unsigned long)again]);
}

static void caseLong(void)
{
    id<MTLComputePipelineState> state = kernel(@"adds", 0);
    NSUInteger made = 0;
    for (int k = 0; k < 60; k++) {
        made += works(state, 7, 1);
    }
    check(made >= 2 && made <= 6, [NSString stringWithFormat:@"a program that is the slower one each time, in dispatches longer than it took to have it, is made more and more rarely: %lu times in 60 dispatches (2 to 6)", (unsigned long)made]);
}

/// After how many dispatches a program comes again that had to go for 26 others
static int comesAgain(NSUInteger *first, NSUInteger *others)
{
    id<MTLComputePipelineState> state = kernel(@"adds", 0);
    *first = works(state, 7, 5);
    works(state, 7, 10);
    *others = 0;
    for (uint32_t k = 0; k < 26; k++) {
        *others += works(state, 100 + k, 5);
    }
    int needs = 1;
    while (needs < 30 && works(state, 7, 1) == 0) {
        needs++;
    }
    return needs;
}

static void caseRoom(void)
{
    NSUInteger first, others;
    const int needs = comesAgain(&first, &others);
    check(first == 1 && others == 26 && needs <= 5, [NSString stringWithFormat:@"a program that has paid for itself and had to go for %lu others comes again after %d dispatches (5 at most)", (unsigned long)others, needs]);
}

static void caseHardly(void)
{
    NSUInteger first, others;
    const int needs = comesAgain(&first, &others);
    check(first == 1 && others == 26 && needs >= 8 && needs < 30, [NSString stringWithFormat:@"one that has saved nothing and had to go for %lu others comes again after %d dispatches (8 at least)", (unsigned long)others, needs]);
}

static void caseDeaf(void)
{
    Ivar const notices = class_getInstanceVariable([gDevice class], "_notices");
    const BOOL before = object_getIvar(gDevice, notices) != nil;
    unsigned seconds = 0;
    while (seconds < 120 && object_getIvar(gDevice, notices) == nil) { // (macOS may let a minute be longer)
        sleep(1);
        seconds++;
    }
    check(notices != NULL && !before && seconds >= 50 && seconds < 120, [NSString stringWithFormat:@"a program that does not hear when memory is short (%d) does after %u s", before, seconds]);
}

static void caseKeptOff(void)
{
    unsetenv("V3DCACHE");
    int right = 0;
    for (int k = 0; k < 1800; k++) {
        @autoreleasepool {
            right += k == 0 ? one() : picture(gState, shaded(0xff), ^(id<MTLRenderCommandEncoder> encoder) { triangle(encoder); });
            softLater(kSecond / 10);
        }
    }
    uint64_t failed[3], well;
    counted(kCompiler, &failed[0], &well);
    counted(kNumber, &failed[1], &well);
    counted(kFolder, &failed[2], &well);
    NSString *last = nil;
    const NSUInteger said = lines(@"no compiler", &last);
    check(right == 0 && said == 1 && failed[0] == 0 && failed[1] == 0 && failed[2] == 0,
          [NSString stringWithFormat:@"what a sandbox keeps from the program is asked for once in three minutes: the compiler is said to be missing %lu time; and none of it counts as a failure that may pass (%llu, %llu, %llu)", (unsigned long)said, failed[0],
                                     failed[1], failed[2]]);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = anyV3D();
        softFaults = (void (*)(unsigned))dlsym(RTLD_DEFAULT, "softFaults");
        softLater = (void (*)(uint64_t))dlsym(RTLD_DEFAULT, "softLater");
        softNone = (void (*)(unsigned, unsigned))dlsym(RTLD_DEFAULT, "softNone");
        softNoSurfaces = (void (*)(unsigned))dlsym(RTLD_DEFAULT, "softNoSurfaces");
        gCompiler = [@(getenv("V3DBUNDLE") ?: "") stringByAppendingPathComponent:@"Contents/Frameworks/libBroadcomV3D71Compiler.dylib"];
        const BOOL without = argc > 1 && (strcmp(argv[1], "library") == 0 || strcmp(argv[1], "keptoff") == 0 || strcmp(argv[1], "replaced") == 0 || strcmp(argv[1], "server") == 0 || strcmp(argv[1], "closed") == 0); // these need one that nobody has loaded
        void *const compiler = without ? NULL : dlopen(gCompiler.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        compilerFails = without ? NULL : (void (*)(unsigned, unsigned, unsigned, unsigned long long))dlsym(compiler, "compilerFails");
        compilerCalls = without ? NULL : (unsigned (*)(unsigned))dlsym(compiler, "compilerCalls");
        if (gDevice == nil || softFaults == NULL || softLater == NULL || softNone == NULL || softNoSurfaces == NULL || (!without && (compilerFails == NULL || compilerCalls == NULL))) {
            printf("again: FAILED: this needs the V3D in software and a compiler that fails: tools/again.sh\n");
            return 1;
        }
        NSString *const why = begins(gDevice);
        if (why != nil) {
            printf("again: FAILED: %s\n", why.UTF8String);
            return 1;
        }
        listens();
        const struct { const char *name; void (*does)(void); } cases[] = {
            {"log", caseLog}, {"perf", casePerf}, {"whole", caseWhole}, {"contents", caseContents}, {"kernels", caseKernels}, {"checks", caseChecks}, {"checked", caseChecked}, {"seconds", caseSeconds}, {"fair", caseFair},
            {"library", caseLibrary}, {"number", caseNumber}, {"numbered", caseNumbered}, {"replaced", caseReplaced}, {"server", caseServer}, {"closed", caseClosed}, {"folder", caseFolder}, {"surface", caseSurface}, {"opening", caseOpening}, {"rest", caseRest}, {"slower", caseSlower}, {"long", caseLong}, {"room", caseRoom}, {"hardly", caseHardly}, {"deaf", caseDeaf}, {"keptoff", caseKeptOff}};
        for (int a = 1; a < argc; a++) {
            BOOL found = NO;
            for (size_t k = 0; k < sizeof(cases) / sizeof(cases[0]); k++) {
                if (strcmp(argv[a], cases[k].name) == 0) {
                    gCase = cases[k].name;
                    found = YES;
                    @autoreleasepool {
                        cases[k].does();
                    }
                }
            }
            if (!found) {
                printf("again: FAILED: there is no case %s\n", argv[a]);
                return 1;
            }
        }
        printf("again: %s\n", gWrong == 0 ? "ok" : "FAILED");
        return gWrong != 0;
    }
}
