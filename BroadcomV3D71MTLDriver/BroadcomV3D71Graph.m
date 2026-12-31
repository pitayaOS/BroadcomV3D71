// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Graph.m
//  BroadcomV3D71MTLDriver
//
//  MPSGraph's run... has no place for an error: it commits, waits and gives the results back, whatever the command buffer ended with. With a dispatch left out (a kernel that this driver has
//  no program for) those are wrong numbers that nobody hears of, and PyTorch, JAX and TensorFlow would hand them on. So the wait raises an exception with the reason then: a program ends with
//  a message, or catches it.
//
//  Who is concerned: the wait for a command buffer that FAILED, if MPSGraph itself waits, or if what is lacking was asked for by a network of MPSGraph (a program that waits for its own command
//  buffer, as PyTorch does, and seldom looks at its error). Nobody else: not a network that is right, not MPS without MPSGraph, no drawing, and no program that only gives a handler, which
//  gets the error there; the reason is in the log then.
//  Programs of the system go on, with the reason in the log: a picture that Photos searches badly is less than a service that ends again and again. V3DGRAPH=1: they end as well; V3DGRAPH=0:
//  nobody does.
//
//  A run has often several command buffers (-[MPSCommandBuffer commitAndContinue]), and MPSGraph hands the program's handler the error of the last one alone; a program that waits for the last
//  one asks for no other either. So the error of one that goes on is the next one's as well, whoever goes on; only with a network in it does the wait raise the exception.
//
//  What a program does not hear by an exception: a GPU that fails in a command buffer of its own, whose error says it, as with every GPU.
//
#import "BroadcomV3D71Graph.h"
#import "BroadcomV3D71Device.h"
#import <dlfcn.h>
#import <execinfo.h>
#import <objc/runtime.h>
#import <ptrauth.h>

@interface _MTLCommandBuffer (Waiting)
- (void)waitUntilCompleted;
- (void)commit;
- (BOOL)commitAndWaitUntilSubmitted;
- (BOOL)commitAndWaitUntilSubmittedWithDeadline:(uint64_t)deadline;
@end

/// The error of a command buffer that goes on in another, which both have, and whether it is a network's
@interface BroadcomV3D71GraphRun : NSObject
@property(atomic) NSError *error;
@property(atomic) BOOL ofGraph;
@end
@implementation BroadcomV3D71GraphRun
@end

/// The last command buffer that a thread made
@interface BroadcomV3D71GraphNewest : NSObject
@property(weak) BroadcomV3D71CommandBuffer *buffer;
@end
@implementation BroadcomV3D71GraphNewest
@end

static NSString *const kNewest = @"BroadcomV3D71GraphNewest";
/// Of a command buffer: what a network lacks in it, as text; the message was given; the run that it hands its error to, and the one that it goes on from
static const char kOfGraph, kTold, kNext, kBefore;

/// How many images were loaded. (The runtime calls this with its lock held: whoever then looks for a class waits until the image's classes are there)
static _Atomic uint32_t s_images;
static void imageLoaded(const struct mach_header *image)
{
    s_images++;
}

/// Whether a class of MPSGraph is there. (Else no network is, and nobody looks further.) Every command buffer asks several times, and looking for a class that is not there takes 900
/// instructions: so it is looked for again only after something was loaded
static BOOL hasGraph(void)
{
    static _Atomic BOOL has;
    static _Atomic uint32_t without; // so many images were there, and the class was not
    static dispatch_once_t once;
    dispatch_once(&once, ^{ objc_addLoadImageFunc(imageLoaded); });
    const uint32_t images = s_images;
    if (!has && images != without) {
        if (objc_lookUpClass("MPSGraph") != Nil) {
            has = YES;
        } else {
            without = images;
        }
    }
    return has;
}

/// Whether MPSGraph called, by itself or through MPS: the first on the stack that is neither this plug-in nor Metal, MPS's other libraries or the system's queues.
/// (Only where something went wrong or a run goes on: a look at the stack is slow)
static BOOL graphCalls(void)
{
    void *frames[96];
    Dl_info ours, metal, info;
    dladdr((const void *)graphCalls, &ours);
    dladdr((__bridge const void *)objc_lookUpClass("_MTLDevice"), &metal);
    const int count = backtrace(frames, 96);
    for (int k = 0; k < count; k++) {
        if (dladdr(frames[k], &info) == 0 || info.dli_fbase == ours.dli_fbase || info.dli_fbase == metal.dli_fbase || info.dli_fname == NULL) {
            continue;
        }
        const char *slash = strrchr(info.dli_fname, '/'), *name = slash != NULL ? slash + 1 : info.dli_fname;
        if (strcmp(name, "MetalPerformanceShadersGraph") == 0) {
            return YES;
        }
        if (strncmp(name, "MPS", 3) != 0 && strcmp(name, "MetalPerformanceShaders") != 0 && strcmp(name, "MetalTools") != 0 && strcmp(name, "libdispatch.dylib") != 0) {
            return NO;
        }
    }
    return NO;
}

/// Whether this is the place in -[MPSCommandBuffer commitAndContinue] that a call came from. (By the method's address: dladdr() gives another name for it.) It ends where the
/// next method begins: a commit that comes from another one goes on in nothing, and what the thread made last is somebody else's
static BOOL isCommitAndContinue(const char *place)
{
    static const char *_Atomic method, *_Atomic end;
    const char *at = method;
    if (at == NULL) {
        Class buffers = objc_lookUpClass("MPSCommandBuffer");
        Method found = class_getInstanceMethod(buffers, NSSelectorFromString(@"commitAndContinue"));
        if (found == NULL) {
            return NO;
        }
        at = ptrauth_strip((const void *)method_getImplementation(found), ptrauth_key_function_pointer);
        const char *next = at + 1024;
        unsigned count = 0;
        Method *all = class_copyMethodList(buffers, &count);
        for (unsigned k = 0; k < count; k++) {
            const char *other = ptrauth_strip((const void *)method_getImplementation(all[k]), ptrauth_key_function_pointer);
            if (other > at && other < next) {
                next = other;
            }
        }
        free(all);
        end = next;
        method = at; // (after `end`, which whoever finds this one reads)
    }
    return place > at && place <= end;
}

/// Whether the program ends with it: every one but the system's own
static BOOL raises(void)
{
    static BOOL does;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *set = getenv("V3DGRAPH");
        NSString *path = NSBundle.mainBundle.executablePath ?: @"";
        // (/System/Volumes/Data is where a program's own files are, by another way)
        const BOOL system = ([path hasPrefix:@"/System/"] && ![path hasPrefix:@"/System/Volumes/Data/"]) || [path hasPrefix:@"/Library/Apple/"] || [path hasPrefix:@"/sbin/"] || ([path hasPrefix:@"/usr/"] && ![path hasPrefix:@"/usr/local/"]);
        does = set != NULL ? atoi(set) != 0 : !system;
    });
    return does;
}

/// The message, in the log once for a command buffer
static NSString *tells(BroadcomV3D71CommandBuffer *buffer, NSString *reason)
{
    NSString *why = [@"The results of this MPSGraph are not right: " stringByAppendingString:reason ?: @"its command buffer failed"];
    @synchronized(buffer) {
        if (objc_getAssociatedObject(buffer, &kTold) != nil) {
            return why;
        }
        objc_setAssociatedObject(buffer, &kTold, @YES, OBJC_ASSOCIATION_RETAIN);
    }
    [(BroadcomV3D71Device *)buffer.device say:why];
    return why;
}

void BroadcomV3D71GraphBegins(BroadcomV3D71CommandBuffer *buffer)
{
    if (!hasGraph()) {
        return;
    }
    NSMutableDictionary *here = NSThread.currentThread.threadDictionary;
    BroadcomV3D71GraphNewest *newest = here[kNewest];
    if (newest == nil) {
        here[kNewest] = newest = [BroadcomV3D71GraphNewest new];
    }
    newest.buffer = buffer;
}

void BroadcomV3D71GraphLacks(BroadcomV3D71CommandBuffer *buffer, NSString *why)
{
    if (hasGraph() && objc_getAssociatedObject(buffer, &kOfGraph) == nil && graphCalls()) {
        objc_setAssociatedObject(buffer, &kOfGraph, why, OBJC_ASSOCIATION_RETAIN);
    }
}

NSError *BroadcomV3D71GraphRan(BroadcomV3D71CommandBuffer *buffer, NSError *error)
{
    if (!hasGraph()) {
        return error;
    }
    BroadcomV3D71GraphRun *const from = objc_getAssociatedObject(buffer, &kBefore), *const next = objc_getAssociatedObject(buffer, &kNext);
    NSError *const before = from.error;
    if (before != nil) {
        if (from.ofGraph) {
            objc_setAssociatedObject(buffer, &kOfGraph, before.localizedDescription, OBJC_ASSOCIATION_RETAIN);
        }
        error = error ?: before;
    }
    if (error != nil) {
        next.ofGraph |= objc_getAssociatedObject(buffer, &kOfGraph) != nil;
        next.error = error;
        if (objc_getAssociatedObject(buffer, &kOfGraph) != nil) {
            tells(buffer, error.localizedDescription);
        }
    }
    return error;
}

@implementation BroadcomV3D71CommandBuffer (Graph)

- (void)commit
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71CommandBuffer *const paced = [self paceCommits];
    if (hasGraph() && isCommitAndContinue(ptrauth_strip(__builtin_return_address(0), ptrauth_key_return_address))) {
        // MPS has made the next one already, on this thread
        BroadcomV3D71CommandBuffer *next = [(BroadcomV3D71GraphNewest *)NSThread.currentThread.threadDictionary[kNewest] buffer];
        if (next != nil && next != self) {
            BroadcomV3D71GraphRun *run = [BroadcomV3D71GraphRun new];
            run.ofGraph = objc_getAssociatedObject(self, &kOfGraph) != nil || graphCalls();
            objc_setAssociatedObject(self, &kNext, run, OBJC_ASSOCIATION_RETAIN);
            objc_setAssociatedObject(next, &kBefore, run, OBJC_ASSOCIATION_RETAIN);
        }
    }
    [self noteCommit];
    [super commit];
    [paced paceReturns];
}

// How Core Animation commits WindowServer's pictures. In macOS 26.5 Metal's own calls -commit, which only puts the buffer into the queue, and then has the queue run it; in 27.3 it does not go through
// -commit. So these two are here for the times alone: the return is the outer one's

- (BOOL)commitAndWaitUntilSubmitted
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71CommandBuffer *const paced = [self paceCommits];
    const BOOL submitted = [super commitAndWaitUntilSubmitted];
    [paced paceReturns];
    return submitted;
}

- (BOOL)commitAndWaitUntilSubmittedWithDeadline:(uint64_t)deadline
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71CommandBuffer *const paced = [self paceCommits];
    const BOOL submitted = [super commitAndWaitUntilSubmittedWithDeadline:deadline];
    [paced paceReturns];
    return submitted;
}

- (void)waitUntilCompleted
{
    [super waitUntilCompleted];
    if (self.status != MTLCommandBufferStatusError || !hasGraph() || (objc_getAssociatedObject(self, &kOfGraph) == nil && !graphCalls())) {
        return;
    }
    NSString *why = tells(self, self.error.localizedDescription);
    if (raises()) {
        [NSException raise:@"BroadcomV3D71GraphException" format:@"%@ (V3DGRAPH=0 in the environment: go on with them)", why];
    }
}

@end
