// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  pacering.m
//
//  Pictures with known waits in them, for the ring in memory of BroadcomV3D71Pace.h. tools/pacering.sh runs it on the V3D in software and compares what the plug-in told with what is noted here.
//
//  pacering <functions> <what> <notes>    <what>: columns, plain, submitted (queues that commit on this thread, on Metal's, and by commitAndWaitUntilSubmitted), submitted265 (as macOS 26.5 has that one),
//  many, threads, again, silent, odd (pictures that overlap, fail, are never committed ...), released (let go of before the commit returns),
//  toggled (asked for and ended again and again while two threads draw), parts (what lies between a picture's jobs, with a wait inside of each part), told (the same pictures, asked for job by job instead),
//  taken (a kernel's texture whose rows are wanted between the jobs)
//  The file that V3DPICTURE names is written here. Notes: a line for each picture, in microseconds of CLOCK_UPTIME_RAW, all from outside of the calls, so that each of the plug-in's times lies between two.
//  With parts there is a second file, <notes>.waits: a line "<part> <from> <to>" for each wait, by the names of tools/pacering.py, and for what else happened: getting (a job's pictures are
//  made right), copied, set_aside and listed (one was made), flushed (a buffer's memory, before the vertices in it are followed), and told (the program's handler, which commits another command buffer meanwhile).
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <mach/mach_time.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <sys/stat.h>

@interface NSObject (Private)
- (void)setCommitSynchronously:(BOOL)does;
- (BOOL)commitAndWaitUntilSubmitted;
- (BOOL)submitCommandBuffer:(id<MTLCommandBuffer>)buffer;
@end

enum { kSide = 64, kHeavy = 32 << 20 };
static id<MTLDevice> gDevice;
static id<MTLRenderPipelineState> gPipeline, gShows; // one colour; a texture, by corners out of a buffer
static id<MTLComputePipelineState> gFills;           // a texture with one colour
static FILE *gNotes;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000; }

static void ask(const char *text)
{
    NSString *const file = @(getenv("V3DPICTURE"));
    [@(text) writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]; // a new file each time
}

/// What the program asks of the plug-in, timed around the call: `sum` of all since it was 0, and when the first began
struct Calls { uint64_t first, sum; };
#define TIMED(calls, what) ({ const uint64_t from = now(); __typeof__(what) made = (what); (calls)->first = (calls)->first ?: from; (calls)->sum += now() - from + 1; made; })
#define TIMEDVOID(calls, what) ({ const uint64_t from = now(); (what); (calls)->first = (calls)->first ?: from; (calls)->sum += now() - from + 1; })

static MTLTextureDescriptor *descriptorOf(NSUInteger side)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:side height:side mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return d;
}

static id<MTLTexture> textureOf(NSUInteger side, NSString *name, IOSurfaceRef *surface)
{
    *surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(side), (id)kIOSurfaceHeight: @(side), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'), (id)kIOSurfaceName: name});
    return [gDevice newTextureWithDescriptor:descriptorOf(side) iosurface:*surface plane:0];
}

static id<MTLTexture> textureNamed(NSString *name, IOSurfaceRef *surface)
{
    return textureOf(kSide, name, surface);
}

static id<MTLCommandQueue> queueThat(BOOL waits)
{
    MTLCommandQueueDescriptor *d = [MTLCommandQueueDescriptor new];
    if (waits) {
        [(id)d setCommitSynchronously:YES];
    }
    return [gDevice newCommandQueueWithDescriptor:d];
}

static void pass(id<MTLCommandBuffer> buffer, id<MTLTexture> into, int draws, struct Calls *calls)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = TIMED(calls, [buffer renderCommandEncoderWithDescriptor:d]);
    [encoder setRenderPipelineState:gPipeline];
    for (int i = 0; i < draws; i++) {
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    TIMEDVOID(calls, [encoder endEncoding]);
}

/// Another command buffer, as WindowServer has them between its pictures: into a surface of another name, with memory made in a handler that its commit calls
static void another(id<MTLCommandQueue> queue, id<MTLTexture> elsewhere, const void *bytes, struct Calls *calls)
{
    id<MTLCommandBuffer> other = TIMED(calls, [queue commandBufferWithDescriptor:[MTLCommandBufferDescriptor new]]);
    pass(other, elsewhere, 1, calls);
    __block id<MTLBuffer> heavy;
    [other addScheduledHandler:^(id<MTLCommandBuffer> done) {
        heavy = [gDevice newBufferWithBytes:bytes length:kHeavy options:MTLResourceStorageModeShared];
    }];
    TIMEDVOID(calls, [other commit]);
    [other waitUntilCompleted];
}

/// Nothing that is recorded: the plug-in looks after each command buffer whether somebody asked
static void look(id<MTLCommandQueue> queue)
{
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    [buffer commit];
    [buffer waitUntilCompleted];
}

/// Pictures with a wait at each place that a column stands for
static void columns(NSString *way, int count)
{
    id<MTLCommandQueue> queue = queueThat([way isEqualToString:@"columns"]), others = queueThat(YES);
    IOSurfaceRef surface, another_;
    id<MTLTexture> screen = textureNamed(@"CA Framebuffer", &surface), elsewhere = textureNamed(@"CA Whatever", &another_);
    void *bytes = calloc(1, kHeavy);
    ask("pace");
    look(queue);
    for (int i = 0; i < count; i++) {
        @autoreleasepool {
            struct Calls before = {0}, since = {0};
            usleep(4000); // the program's own time, in no column of calls
            id<MTLBuffer> heavy = TIMED(&before, [gDevice newBufferWithBytes:bytes length:kHeavy options:MTLResourceStorageModeShared]);
            another(others, elsewhere, bytes, &before);
            usleep(6000);
            const uint64_t made0 = now();
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            const uint64_t made1 = now();
            since.sum += made1 - made0 + 1;
            usleep(8000);
            // Three waits in the run itself: before the first job, between the two and after the last
            id<MTLSharedEvent> event = [gDevice newSharedEvent];
            [buffer encodeWaitForEvent:event value:1];
            pass(buffer, screen, 1, &since);
            usleep(5000); // between encoders
            [buffer encodeWaitForEvent:event value:2];
            pass(buffer, screen, 2, &since);
            [buffer encodeWaitForEvent:event value:3];
            heavy = i % 2 == 0 ? TIMED(&since, [gDevice newBufferWithBytes:bytes length:kHeavy options:MTLResourceStorageModeShared]) : heavy;
            uint64_t signalled[3], *const at = signalled;
            dispatch_group_t group = dispatch_group_create();
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                for (uint64_t k = 0; k < 3; k++) {
                    usleep(30000);
                    at[k] = now();
                    event.signaledValue = k + 1;
                }
            });
            const uint64_t commit0 = now();
            if ([way hasPrefix:@"submitted"]) {
                [(id)buffer commitAndWaitUntilSubmitted];
            } else {
                [buffer commit];
            }
            const uint64_t commit1 = now();
            [buffer waitUntilCompleted];
            const uint64_t done = now();
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
            fprintf(gNotes, "0 %u %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu\n", IOSurfaceGetID(surface), made0, made1, commit0, commit1, done, before.first, before.sum, since.sum, at[0], at[1], at[2], (uint64_t)(buffer.error != nil));
        }
    }
    ask("pace end");
    look(queue);
    free(bytes);
}

static void *runs(void *block)
{
    @autoreleasepool {
        ((__bridge void (^)(void))block)();
    }
    return NULL;
}

/// On a new thread, which has ended when this returns
static void onThread(void (^block)(void))
{
    pthread_t thread;
    pthread_create(&thread, NULL, runs, (__bridge void *)block);
    pthread_join(thread, NULL);
}

/// `count` small pictures of one thread. `heavy`: with much to do for the plug-in before each; `given`: another thread commits it
static void small(id<MTLCommandQueue> queue, id<MTLTexture> screen, uint32_t surface, int count, int thread, const void *heavy, BOOL given)
{
    for (int i = 0; i < count; i++) {
        @autoreleasepool {
            struct Calls before = {0}, since = {0};
            id<MTLBuffer> made = heavy != NULL ? TIMED(&before, [gDevice newBufferWithBytes:heavy length:kHeavy / 8 options:MTLResourceStorageModeShared]) : nil;
            (void)made;
            const uint64_t made0 = now();
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            const uint64_t made1 = now();
            since.sum += made1 - made0 + 1;
            pass(buffer, screen, 1, &since);
            __block uint64_t commit0, commit1;
            void (^commits)(void) = ^{
                commit0 = now();
                [buffer commit];
                commit1 = now();
            };
            if (given) {
                onThread(commits);
            } else {
                commits();
            }
            [buffer waitUntilCompleted];
            @synchronized(gDevice) {
                fprintf(gNotes, "%d %u %llu %llu %llu %llu %llu %llu %llu %llu 0 0 0 %d\n", thread, surface, made0, made1, commit0, commit1, now(), before.first, before.sum, since.sum, buffer.error != nil);
            }
        }
    }
}

static void heavyOn(const void *bytes)
{
    (void)[gDevice newBufferWithBytes:bytes length:kHeavy / 8 options:MTLResourceStorageModeShared];
}

/// Metal's own of macOS 26.5, as it stands there: -commit puts the buffer into the queue and comes back, and then the queue runs it. NO: this Metal has not what it needs
static BOOL submitsAs265(void)
{
    Class buffers = objc_getClass("_MTLCommandBuffer");
    Ivar wakes = class_getInstanceVariable(buffers, "_wakeOnCommit"), queue = class_getInstanceVariable(buffers, "_queue");
    Method own = class_getInstanceMethod(buffers, @selector(commitAndWaitUntilSubmitted));
    if (wakes == NULL || queue == NULL || own == NULL || ![objc_getClass("_MTLCommandQueue") instancesRespondToSelector:@selector(submitCommandBuffer:)]) {
        return NO;
    }
    method_setImplementation(own, imp_implementationWithBlock(^BOOL(id self) {
        *((BOOL *)((char *)(__bridge void *)self + ivar_getOffset(wakes))) = NO;
        [self commit];
        return [object_getIvar(self, queue) submitCommandBuffer:self];
    }));
    return YES;
}

/// All calls of this thread, one after the other, so that pictures may overlap
static struct Calls gAll;
struct Noted { uint64_t made0, made1, commit0, commit1, before, first, sum; }; // `sum`: gAll's when it was made

static id<MTLCommandBuffer> made(id<MTLCommandQueue> queue, struct Noted *noted, uint64_t since)
{
    noted->before = gAll.sum - since;
    noted->first = gAll.first;
    noted->sum = gAll.sum;
    noted->made0 = now();
    id<MTLCommandBuffer> buffer = TIMED(&gAll, [queue commandBuffer]);
    noted->made1 = now();
    return buffer;
}

static void put(int kind, IOSurfaceRef surface, const struct Noted *n, uint64_t since, id<MTLCommandBuffer> buffer)
{
    [buffer waitUntilCompleted];
    fprintf(gNotes, "%d %u %llu %llu %llu %llu %llu %llu %llu %llu 0 0 0 %d\n", kind, IOSurfaceGetID(surface), n->made0, n->made1, n->commit0, n->commit1, now(), n->before != 0 ? n->first : 0, n->before, since, buffer.error != nil);
}

/// The commit; the next picture's calls count from its end. The time of the calls since the buffer was made
static uint64_t commit(id<MTLCommandBuffer> buffer, struct Noted *n, uint64_t *from)
{
    const uint64_t since = gAll.sum - n->sum;
    n->commit0 = now();
    TIMEDVOID(&gAll, [buffer commit]);
    n->commit1 = now();
    *from = gAll.sum;
    gAll.first = 0;
    return since;
}

/// What a drag has not, and a program may do. The first number of each note says which it is
static void odd(IOSurfaceRef surface, id<MTLTexture> screen, const void *bytes)
{
    id<MTLCommandQueue> queue = queueThat(YES), others = queueThat(YES);
    uint64_t from = 0, since;
    struct Noted a = {0}, b = {0};
    // 0: the GPU fails (V3DSOFTFAIL=1:late)
    id<MTLCommandBuffer> first = made(queue, &a, from), second;
    pass(first, screen, 1, &gAll);
    since = commit(first, &a, &from);
    put(0, surface, &a, since, first);
    // 1, 2: made before the other is committed, with much to do before that. Between them one that never is
    first = made(queue, &a, from);
    id<MTLBuffer> heavy = TIMED(&gAll, [gDevice newBufferWithBytes:bytes length:kHeavy options:MTLResourceStorageModeShared]);
    pass(first, screen, 1, &gAll);
    second = made(queue, &b, from);
    pass(second, screen, 1, &gAll);
    @autoreleasepool {
        pass(TIMED(&gAll, [queue commandBuffer]), screen, 1, &gAll);
    }
    since = commit(first, &a, &from);
    put(1, surface, &a, since, first);
    since = commit(second, &b, &from);
    put(2, surface, &b, since, second);
    // 3, 4: one that a handler makes and commits, in the middle of the other's commit
    usleep(3000);
    first = made(queue, &a, from);
    pass(first, screen, 1, &gAll);
    __block struct Noted inner = {0};
    __block id<MTLCommandBuffer> third;
    __block uint64_t innerSince;
    [first addScheduledHandler:^(id<MTLCommandBuffer> done) { // all of this is in a call of ours
        usleep(4000);
        struct Calls calls = {0};
        inner.made0 = now();
        third = [others commandBuffer];
        inner.made1 = now();
        usleep(2000);
        pass(third, screen, 1, &calls);
        inner.commit0 = now();
        [third commit];
        inner.commit1 = now();
        innerSince = inner.commit0 - inner.made0 + 1;
        usleep(3000);
    }];
    since = commit(first, &a, &from);
    inner.first = a.made0;
    inner.before = inner.made1 - a.made0;
    put(3, surface, &a, since, first);
    put(4, surface, &inner, innerSince, third);
    // 5: an ordinary one after that
    first = made(queue, &a, from);
    pass(first, screen, 1, &gAll);
    since = commit(first, &a, &from);
    put(5, surface, &a, since, first);
    // 6: the thread that made it has ended when another one commits it. (The next thread's own variables may lie where the last one's lay)
    for (int i = 0; i < 20; i++) {
        @autoreleasepool {
            __block struct Noted n = {0};
            __block id<MTLCommandBuffer> buffer;
            onThread(^{
                heavyOn(bytes);
                n.made0 = now();
                buffer = [queue commandBuffer];
                n.made1 = now();
                struct Calls calls = {0};
                pass(buffer, screen, 1, &calls);
            });
            onThread(^{
                n.commit0 = now();
                [buffer commit];
                n.commit1 = now();
            });
            put(6, surface, &n, 0, buffer);
        }
    }
    (void)heavy;
}

/// Pictures that a handler lets go of while the commit has not come back: it takes longer here than it does, on a thread that nobody else holds the buffer for. With NSZombieEnabled=YES whoever touches one then ends
static void released(id<MTLTexture> screen, IOSurfaceRef surface)
{
    Method own = class_getInstanceMethod(objc_getClass("_MTLCommandBuffer"), @selector(commit));
    void (*const commits)(id, SEL) = (void (*)(id, SEL))method_getImplementation(own);
    method_setImplementation(own, imp_implementationWithBlock(^(__unsafe_unretained id self) {
        commits(self, @selector(commit));
        usleep(30000);
    }));
    id<MTLCommandQueue> queue = queueThat(NO);
    for (int i = 0; i < 5; i++) {
        const void *held;
        dispatch_semaphore_t gone = dispatch_semaphore_create(0);
        @autoreleasepool {
            struct Calls calls = {0};
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            pass(buffer, screen, 1, &calls);
            held = CFBridgingRetain(buffer);
            [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
                CFRelease(held);
                dispatch_semaphore_signal(gone);
            }];
        }
        ((void (*)(const void *, SEL))objc_msgSend)(held, @selector(commit));
        dispatch_semaphore_wait(gone, DISPATCH_TIME_FOREVER);
        fprintf(gNotes, "0 %u 0 0 0 0 0 0 0 0 0 0 0 0\n", IOSurfaceGetID(surface));
    }
}

#pragma mark What lies between the jobs

/// Waits inside of the plug-in's own methods: in one that the method in question calls, so that whatever begins and ends with that one has the wait in it. By name, as the plug-in's headers are not here
enum { kWait = 1000, kMostNoted = 200000 }; // microseconds
struct Wait { const char *what; uint64_t from, to; };
static struct Wait gNoted[kMostNoted];
static _Atomic unsigned gNotedCount;
static _Atomic BOOL gWaits;
static _Thread_local const char *gInside; // the method in question that this thread is in, where the one it calls is called by others too
static _Thread_local int gElsewhere;      // this thread has to do with another command buffer in the middle of the picture's. 1: nothing waits; 2: it runs, waits like this one, and nothing of it is noted

static void notes(const char *what, uint64_t from, uint64_t to)
{
    const unsigned n = gWaits && gElsewhere != 2 ? gNotedCount++ : kMostNoted;
    if (n < kMostNoted) {
        gNoted[n] = (struct Wait){what, from, to};
    }
}

static void waits(const char *what)
{
    // (what the other one's jobs held goes back when it has run, which is this one's time again, and no wait of the picture's own)
    if (gWaits && (gElsewhere == 0 || (gElsewhere == 2 && strcmp(what, "gives_back") != 0))) {
        const uint64_t from = now();
        usleep(kWait);
        notes(what, from, now());
    }
}

/// `block` gets the method as it was and gives the one that is there from now on
static void instead(const char *class, BOOL ofClass, const char *selector, id (^block)(IMP own, SEL selector))
{
    Class const its = ofClass ? object_getClass(objc_getClass(class)) : objc_getClass(class);
    const SEL name = sel_registerName(selector);
    Method const method = class_getInstanceMethod(its, name);
    if (its == Nil || method == NULL) {
        fprintf(stderr, "pacering: FAILED: the plug-in has no %s %s any more\n", class, selector);
        exit(2);
    }
    method_setImplementation(method, imp_implementationWithBlock(block(method_getImplementation(method), name)));
}

/// While this method runs `gInside` says so
static void marks(const char *class, const char *selector, const char *inside)
{
    instead(class, NO, selector, ^id(IMP own, SEL name) {
        return ^uint64_t(id self, uint64_t a, uint64_t b) { // whatever it returns, and takes: two registers of pointers at most
            const char *const before = gInside;
            gInside = inside;
            const uint64_t from = now(), got = ((uint64_t (*)(id, SEL, uint64_t, uint64_t))own)(self, name, a, b);
            gInside = before;
            if (strcmp(inside, "copies") == 0) {
                notes("getting", from, now());
            }
            return got;
        };
    });
}

/// Waits before a method that takes no more than registers of pointers and numbers and returns one or none. `inside`: only there. `counts`: each call of it is noted, too
static void waitsIn(const char *class, BOOL ofClass, const char *selector, const char *what, const char *inside, const char *counts)
{
    instead(class, ofClass, selector, ^id(IMP own, SEL name) {
        return ^uint64_t(id self, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e) {
            if (inside == NULL || (gInside != NULL && strcmp(inside, gInside) == 0)) {
                waits(what);
                if (counts != NULL) {
                    notes(counts, now(), now());
                }
            }
            return ((uint64_t (*)(id, SEL, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t))own)(self, name, a, b, c, d, e);
        };
    });
}

/// Notes each time that a method said YES
static void saysYes(const char *class, const char *selector, const char *what)
{
    instead(class, NO, selector, ^id(IMP own, SEL name) {
        return ^BOOL(id self, uint64_t a) {
            const uint64_t from = now();
            const BOOL yes = ((BOOL (*)(id, SEL, uint64_t))own)(self, name, a);
            if (yes) {
                notes(what, from, now());
            }
            return yes;
        };
    });
}

static void waitsEverywhere(void)
{
    static const char *const job = "BroadcomV3D71Job", *const together = "BroadcomV3D71Together", *const texture = "BroadcomV3D71Texture";
    marks(job, "seesWhatIsCovered", "covers");
    marks(job, "makesCopyOf:", "copies"); // (one for each texture, from wherever it is asked: some wait until it is known which draws are hidden)
    marks(job, "setsAside:", "aside");
    marks(job, "drawnCells:whole:", "drew");
    marks(job, "countCall:result:", "measures");
    marks(job, "writeLists", "lists");
    marks(job, "drawPass", "draws"); // and in none of the ones above
    waitsIn(job, NO, "trackedOf:", "rest", NULL, NULL); // which -run and -drawPass ask themselves, and so belongs to no part
    waitsIn(texture, NO, "passes:took:", "rest", NULL, NULL);
    waitsIn(together, NO, "takesTooLong:into:", "chooses", NULL, NULL);
    waitsIn(job, NO, "looksWhereDrawn", "looks", NULL, NULL);
    waitsIn(job, YES, "pass:of:", "joins", NULL, NULL);
    waitsIn(together, NO, "storesCopyOf:by:from:plain:asked:", "tracks", NULL, NULL);
    waitsIn("BroadcomV3D71Memory", NO, "cpuBegins", "aside", "aside", NULL);
    waitsIn(texture, NO, "updateSampledIn:", "copies", "copies", NULL);
    waitsIn(job, NO, "vertexWrites", "covers", "covers", NULL);
    waitsIn(job, NO, "expectTriangles:", "late", NULL, NULL);
    waitsIn(job, NO, "putsHidden", "lists", "lists", "listed");
    waitsIn(texture, NO, "beginStoring", "flushes", NULL, NULL);
    waitsIn(texture, NO, "endStoring", "flushes", NULL, NULL);
    waitsIn("BroadcomV3D71Memory", NO, "syncWritten:", "flushes", "draws", NULL);
    waitsIn("BroadcomV3D71Memory", NO, "syncWritten:", "flushes", "covers", "flushed");
    waitsIn(job, NO, "takesDrawnGroups:width:height:", "drew", "drew", NULL);
    waitsIn(job, NO, "takesDrawnGroups:width:height:", "measures", "measures", NULL);
    waitsIn("BroadcomV3D71Copies", NO, "surface:changedBeside:", "written", NULL, NULL);
    waitsIn("BroadcomV3D71Pool", NO, "put:", "gives_back", NULL, NULL); // (a struct of that size comes by its address)
    saysYes(texture, "updateSampledIn:", "copied");
    saysYes(job, "setsAside:", "set_aside");
}

/// Two triangles over a part of what is drawn into, that show a part of a texture; in units of the whole, from the left and the top
struct Quad { float at[4], from[4]; };
static void quad(id<MTLRenderCommandEncoder> encoder, id<MTLBuffer> corners, uint32_t *used, struct Quad q, id<MTLTexture> texture)
{
    float *to = (float *)corners.contents + 24 * *used;
    for (int k = 0; k < 6; k++) {
        const int right = k == 1 || k == 2 || k == 4, low = k == 2 || k == 4 || k == 5;
        const float corner[4] = {q.at[right ? 2 : 0] * 2 - 1, 1 - q.at[low ? 3 : 1] * 2, q.from[right ? 2 : 0], q.from[low ? 3 : 1]};
        memcpy(to + 4 * k, corner, sizeof(corner));
    }
    [encoder setVertexBuffer:corners offset:96 * *used atIndex:0];
    [encoder setFragmentTexture:texture atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    ++*used;
}

static id<MTLRenderCommandEncoder> into(id<MTLCommandBuffer> buffer, id<MTLTexture> texture, MTLLoadAction loads)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = texture;
    d.colorAttachments[0].loadAction = loads;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:d];
    [encoder setRenderPipelineState:gShows];
    return encoder;
}

/// Pictures as WindowServer has them, with every part in what lies between their jobs: passes that are one, two between them that read some of it, which is drawn early, and of which the second draws into what the
/// one before is still to be read from; a wait for an event, in which the program is told and commits something else; draws that are made late; and a pass whose copy the GPU makes right
static void parts(id<MTLCommandQueue> queue, int count, const char *asks)
{
    enum { kScreen = 512, kPhoto = 128, kSmall = 84 };
    static const struct Quad kWhole = {{0, 0, 1, 1}, {0, 0, 1, 1}};
    IOSurfaceRef surface, photos[3], unseen;
    id<MTLTexture> screen = textureOf(kScreen, @"CA Framebuffer", &surface), photo[3], large = [gDevice newTextureWithDescriptor:descriptorOf(kScreen)], small = [gDevice newTextureWithDescriptor:descriptorOf(kSmall)];
    for (int i = 0; i < 3; i++) {
        photo[i] = textureOf(kPhoto, @"a photo", &photos[i]);
    }
    id<MTLTexture> elsewhere = textureOf(kSide, @"CA Whatever", &unseen);
    id<MTLCommandQueue> others = queueThat(YES);
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDraw;
    l.inheritPipelineState = l.inheritBuffers = YES;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:MTLResourceStorageModeShared];
    [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:0];
    void *own = NULL; // memory of the program's own, which the processor caches
    posix_memalign(&own, 16384, 16384);
    id<MTLBuffer> corners = [gDevice newBufferWithLength:16384 options:MTLResourceStorageModeShared], cached = [gDevice newBufferWithBytesNoCopy:own length:16384 options:MTLResourceStorageModeShared deallocator:nil];
    waitsEverywhere();
    ask(asks);
    look(queue);
    for (int i = 0; i < count; i++) {
        @autoreleasepool {
            uint32_t used = 0, ownUsed = 0;
            for (int k = 0; k < 3; k++) { // another program's new contents
                IOSurfaceLock(photos[k], 0, NULL);
                memset(IOSurfaceGetBaseAddress(photos[k]), 40 * k + 9 * i, IOSurfaceGetAllocSize(photos[k]));
                IOSurfaceUnlock(photos[k], 0, NULL);
            }
            id<MTLCommandBuffer> first = [queue commandBuffer];
            id<MTLRenderCommandEncoder> e = into(first, large, MTLLoadActionLoad);
            quad(e, corners, &used, kWhole, photo[0]);
            [e endEncoding];
            [first commit];
            [first waitUntilCompleted];
            const uint64_t made0 = now();
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            const uint64_t made1 = now();
            e = into(buffer, screen, MTLLoadActionLoad);
            quad(e, corners, &used, (struct Quad){{0.1f, 0.1f, 0.6f, 0.6f}, {0, 0, 1, 1}}, photo[0]);
            [e endEncoding];
            e = into(buffer, small, MTLLoadActionDontCare);
            quad(e, corners, &used, (struct Quad){{0, 0, 1, 1}, {0.15f, 0.15f, 0.25f, 0.25f}}, screen);
            [e endEncoding];
            e = into(buffer, screen, MTLLoadActionLoad);
            quad(e, corners, &used, (struct Quad){{0.12f, 0.12f, 0.3f, 0.3f}, {0, 0, 1, 1}}, small);
            [e endEncoding];
            e = into(buffer, small, MTLLoadActionDontCare);
            quad(e, corners, &used, (struct Quad){{0, 0, 1, 1}, {0.4f, 0.4f, 0.5f, 0.5f}}, screen);
            [e endEncoding];
            e = into(buffer, screen, MTLLoadActionLoad);
            quad(e, cached, &ownUsed, (struct Quad){{0.4f, 0.4f, 0.55f, 0.55f}, {0, 0, 1, 1}}, small);
            quad(e, cached, &ownUsed, (struct Quad){{0.6f, 0.6f, 0.7f, 0.7f}, {0, 0, 1, 1}}, photo[1]);
            [e endEncoding];
            id<MTLSharedEvent> event = [gDevice newSharedEvent];
            __block id<MTLBuffer> gone = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModeShared];
            [buffer addScheduledHandler:^(id<MTLCommandBuffer> done) {
                const uint64_t from = now();
                gElsewhere = 1; // what this one does counts for no part of the picture's, but the time is the wait's
                @autoreleasepool {
                    id<MTLCommandBuffer> other = [others commandBuffer];
                    struct Calls calls = {0};
                    pass(other, elsewhere, 1, &calls);
                    gElsewhere = 2;
                    [other commit];
                    gElsewhere = 1;
                }
                gElsewhere = 0;
                gone = nil;
                event.signaledValue = 1;
                notes("told", from, now());
            }];
            [buffer encodeWaitForEvent:event value:1];
            e = into(buffer, screen, MTLLoadActionLoad);
            quad(e, corners, &used, (struct Quad){{0, 0, 0.1f, 0.1f}, {0, 0, 1, 1}}, photo[0]);
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
            [e endEncoding];
            e = into(buffer, screen, MTLLoadActionLoad);
            quad(e, corners, &used, (struct Quad){{0.1f, 0.1f, 0.9f, 0.9f}, {0, 0, 1, 1}}, large);
            quad(e, corners, &used, (struct Quad){{0.2f, 0.2f, 0.8f, 0.8f}, {0, 0, 1, 1}}, photo[2]);
            [e endEncoding];
            gWaits = YES;
            const uint64_t commit0 = now();
            [buffer commit];
            const uint64_t commit1 = now();
            gWaits = NO;
            [buffer waitUntilCompleted];
            fprintf(gNotes, "0 %u %llu %llu %llu %llu %llu 0 0 0 0 0 0 %d\n", IOSurfaceGetID(surface), made0, made1, commit0, commit1, now(), buffer.error != nil);
        }
    }
    ask("pace end");
    look(queue);
}

/// Pictures of two passes. Between them a kernel fills a texture, and a blit wants its rows: the processor brings them back out of the texture's copy, for the one or for the other (V3DROWS=0)
static void taken(id<MTLCommandQueue> queue, id<MTLTexture> screen, IOSurfaceRef surface)
{
    MTLTextureDescriptor *const d = descriptorOf(kSide);
    d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
    id<MTLTexture> filled = [gDevice newTextureWithDescriptor:d];
    id<MTLBuffer> rows = [gDevice newBufferWithLength:kSide * kSide * 4 options:MTLResourceStorageModeShared];
    for (int i = 0; i < 5; i++) {
        @autoreleasepool {
            struct Calls calls = {0};
            const uint64_t made0 = now();
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            const uint64_t made1 = now();
            pass(buffer, screen, 1, &calls);
            id<MTLComputeCommandEncoder> kernel = [buffer computeCommandEncoder];
            [kernel setComputePipelineState:gFills];
            [kernel setTexture:filled atIndex:0];
            [kernel dispatchThreads:MTLSizeMake(kSide, kSide, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [kernel endEncoding];
            id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
            [blit copyFromTexture:filled sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kSide, kSide, 1) toBuffer:rows destinationOffset:0
                destinationBytesPerRow:kSide * 4 destinationBytesPerImage:0];
            [blit endEncoding];
            pass(buffer, screen, 1, &calls);
            const uint64_t commit0 = now();
            [buffer commit];
            const uint64_t commit1 = now();
            [buffer waitUntilCompleted];
            fprintf(gNotes, "0 %u %llu %llu %llu %llu %llu 0 0 0 0 0 0 %d\n", IOSurfaceGetID(surface), made0, made1, commit0, commit1, now(), buffer.error != nil || ((const uint8_t *)rows.contents)[5] != 255);
        }
    }
}

/// Whether the two names of the clock say the same: CLOCK_UPTIME_RAW between two readings of mach_absolute_time(), by the timebase
static BOOL sameClock(void)
{
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    BOOL same = YES;
    for (int i = 0; i < 100000; i++) {
        const uint64_t a = mach_absolute_time(), b = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), c = mach_absolute_time();
        same = same && a * base.numer / base.denom <= b && b <= c * base.numer / base.denom;
    }
    return same;
}

/// The log's thread begins 0.2 s after the end, and has some ms for each line, or many where this Mac has other work: until nothing came for 1.2 s. (The error output is a file)
static void untilTold(void)
{
    off_t last = -1;
    for (int quiet = 0, all = 0; quiet < 12 && all < 600; all++) {
        struct stat now = {0};
        usleep(100000);
        fstat(STDERR_FILENO, &now);
        quiet = now.st_size == last ? quiet + 1 : 0;
        last = now.st_size;
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gNotes = argc > 3 ? fopen(argv[3], "w") : NULL;
        if (gDevice == nil || gNotes == NULL || ![gDevice.name containsString:@"V3D"]) {
            fprintf(stderr, "pacering: FAILED: no V3D, or no place for the notes\n");
            return 2;
        }
        if (!sameClock()) {
            printf("pacering: FAILED: CLOCK_UPTIME_RAW is not mach_absolute_time()\n");
            return 1;
        }
        id<MTLLibrary> library = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"corner"];
        d.fragmentFunction = [library newFunctionWithName:@"colour"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        NSError *error = nil;
        gPipeline = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        d.vertexFunction = [library newFunctionWithName:@"spot"];
        d.fragmentFunction = [library newFunctionWithName:@"shows"];
        d.supportIndirectCommandBuffers = YES;
        gShows = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        gFills = [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:@"fills"] error:&error];
        if (gPipeline == nil || gShows == nil || gFills == nil) {
            printf("pacering: FAILED: no pipeline: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        NSString *const what = @(argv[2]);
        IOSurfaceRef surface, second;
        id<MTLTexture> screen = textureNamed(@"CA Framebuffer", &surface), other = textureNamed(@"CA Framebuffer", &second);
        const uint32_t name = IOSurfaceGetID(surface);
        id<MTLCommandQueue> queue = queueThat(YES);
        void *bytes = calloc(1, kHeavy);
        if ([what isEqualToString:@"many"]) {
            ask("pace");
            look(queue);
            small(queue, screen, name, 700, 0, NULL, NO);
            ask("pace end");
            look(queue);
        } else if ([what isEqualToString:@"threads"]) {
            ask("pace");
            look(queue);
            dispatch_group_t group = dispatch_group_create();
            NSArray<id<MTLCommandQueue>> *const queues = @[queueThat(YES), queueThat(YES)];
            for (int t = 0; t < 2; t++) { // one has much of the plug-in's to do, the other nothing: neither has the other's in its sums
                dispatch_group_async(group, dispatch_get_global_queue(0, 0), ^{
                    small(queues[(NSUInteger)t], t == 0 ? screen : other, t == 0 ? name : IOSurfaceGetID(second), 60, t, t == 0 ? bytes : NULL, NO);
                });
            }
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
            small(queue, screen, name, 5, 2, NULL, YES);
            ask("pace end");
            look(queue);
        } else if ([what isEqualToString:@"toggled"]) {
            __block _Atomic int left = 2;
            NSArray<id<MTLCommandQueue>> *const queues = @[queueThat(YES), queueThat(NO)];
            dispatch_group_t group = dispatch_group_create();
            for (int t = 0; t < 2; t++) {
                dispatch_group_async(group, dispatch_get_global_queue(0, 0), ^{
                    small(queues[(NSUInteger)t], t == 0 ? screen : other, t == 0 ? name : IOSurfaceGetID(second), 3000, t, NULL, NO);
                    left--;
                });
            }
            do {
                ask("pace");
                usleep(40000);
                ask("pace end");
                usleep(40000);
            } while (left > 0);
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
            ask("pace end");
            look(queue);
        } else if ([what isEqualToString:@"again"]) { // stopped twice, begun at once again, and ended by the time (V3DPACEFOR=2)
            ask("pace");
            look(queue);
            small(queue, screen, name, 3, 1, NULL, NO);
            ask("pace"); // it goes on
            look(queue);
            small(queue, screen, name, 1, 1, NULL, NO);
            for (int i = 0; i < 2; i++) {
                ask("pace end");
                look(queue);
            }
            ask("pace");
            for (int i = 0; i < 40; i++) { // the first is still to be told, so it begins a little later
                look(queue);
                usleep(10000);
            }
            small(queue, screen, name, 4, 2, NULL, NO);
            usleep(2500000);
            small(queue, screen, name, 2, 3, NULL, NO); // which nobody asks for any more
            ask("0 1");
            look(queue);
        } else if ([what isEqualToString:@"silent"]) {
            small(queue, screen, name, 5, 0, NULL, NO);
            for (int i = 0; i < 3; i++) {
                ask(i == 1 ? "0 1" : "pace end");
                look(queue);
                small(queue, screen, name, 2, 0, NULL, NO);
            }
        } else if ([what isEqualToString:@"told"]) {
            parts(queue, 3, "2 1 jobs");
        } else if ([what isEqualToString:@"taken"]) {
            ask("pace");
            look(queue);
            taken(queue, screen, surface);
            ask("pace end");
            look(queue);
        } else if ([what isEqualToString:@"parts"]) {
            parts(queue, 9, "pace");
            FILE *const file = fopen([@(argv[3]) stringByAppendingString:@".waits"].fileSystemRepresentation, "w");
            for (unsigned i = 0; i < MIN(gNotedCount, (unsigned)kMostNoted); i++) {
                fprintf(file, "%s %llu %llu\n", gNoted[i].what, gNoted[i].from, gNoted[i].to);
            }
            fclose(file);
        } else if ([what isEqualToString:@"odd"] || [what isEqualToString:@"released"] || [what isEqualToString:@"joined"]) {
            ask("pace");
            look(queue);
            if ([what isEqualToString:@"odd"]) {
                odd(surface, screen, bytes);
            } else if ([what isEqualToString:@"released"]) {
                released(screen, surface);
            } else { // five passes, which the plug-in may draw as one
                struct Noted n = {0};
                uint64_t from = 0;
                id<MTLCommandBuffer> buffer = made(queue, &n, from);
                for (int i = 0; i < 5; i++) {
                    pass(buffer, screen, i + 1, &gAll);
                }
                const uint64_t since = commit(buffer, &n, &from);
                put(0, surface, &n, since, buffer);
            }
            ask("pace end");
            look(queue);
        } else {
            if ([what isEqualToString:@"submitted265"] && !submitsAs265()) {
                printf("pacering: FAILED: this Metal cannot commit as that of macOS 26.5 does\n");
                return 1;
            }
            columns(what, 9);
        }
        untilTold();
        fclose(gNotes);
        return 0;
    }
}
