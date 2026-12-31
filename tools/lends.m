// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  lends.m: who draws and has to wait for another thread of the driver lends it his rank (tools/lends.sh)
//
//  Where a thread in the background has begun something that a thread that draws needs, too, the one waits for the other. macOS then gives the other the rank of the one that waits, but only where it
//  knows for whom that is: a lock has an owner; a group, a semaphore and a condition have none. Without that a window stands still for seconds, whenever all processors are busy.
//    lends kernel      two threads need the same program of a kernel: the second waits for the first
//    lends function    two threads make pipelines of the same functions: the second waits until the first has read them
//    lends beside      a pipeline's two vertex programs are made at once, one of them by a thread of the system's. Who asks has a rank of its own here, as WindowServer's threads have, and that
//                      thread has not
//    lends ends        the program ends while a thread of ours is at work: it is waited for
//  The other thread is stopped in the middle of its work, whoever draws comes and waits, and the kernel is asked which rank the one that is stopped has now. So it does not matter what else this Mac does.
//    lends busy kernel|function|beside      how long the one that draws stands, with all processors busy (three times, 2 s each at most): with threads of a rank between the two
//

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <mach/mach.h>
#import <mach/thread_policy.h>
#import <pthread.h>
#import <pthread/qos.h>
#import <stdatomic.h>

static struct thread_extended_info of(mach_port_t thread)
{
    struct thread_extended_info is = {0};
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    (void)thread_info(thread, THREAD_EXTENDED_INFO, (thread_info_t)&is, &count);
    return is;
}

static double seconds(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

/// A rank that is no class's, as that of WindowServer's threads: 31 and this
static void hasRank(int above)
{
    thread_precedence_policy_data_t policy = {.importance = above};
    (void)thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_PRECEDENCE_POLICY, (thread_policy_t)&policy, THREAD_PRECEDENCE_POLICY_COUNT);
}

/// The thread that works for the queue of this name, or 0. Takes no lock and no memory of this process: a thread may be stopped that has any of them
static mach_port_t worksFor(const char *name)
{
    thread_act_array_t all;
    mach_msg_type_number_t count = 0;
    mach_port_t found = 0;
    if (task_threads(mach_task_self(), &all, &count) != KERN_SUCCESS) {
        return 0;
    }
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        struct thread_identifier_info is;
        mach_msg_type_number_t size = THREAD_IDENTIFIER_INFO_COUNT;
        uintptr_t queue = 0;
        vm_size_t got = 0;
        char label[64] = "";
        if (found == 0 && thread_info(all[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&is, &size) == KERN_SUCCESS && is.dispatch_qaddr != 0
            && vm_read_overwrite(mach_task_self(), is.dispatch_qaddr, sizeof(queue), (vm_address_t)&queue, &got) == KERN_SUCCESS && queue != 0) {
            const char *const text = dispatch_queue_get_label((__bridge dispatch_queue_t)(void *)queue);
            if (text != NULL && vm_read_overwrite(mach_task_self(), (vm_address_t)text, MIN(sizeof(label) - 1, strlen(name) + 1), (vm_address_t)label, &got) == KERN_SUCCESS && strcmp(label, name) == 0) {
                found = all[i];
                continue; // (its port stays)
            }
        }
        mach_port_deallocate(mach_task_self(), all[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)all, count * sizeof(all[0]));
    return found;
}

struct Meeting {
    _Atomic mach_port_t maker, drawer; // 0: not yet
    _Atomic BOOL mayDraw, made, drawn;
    int before, meanwhile, drawers;    // ranks
};

/// The one that makes is at work: it is stopped, the other comes and waits for it. NO: it did not wait
static BOOL meet(struct Meeting *m)
{
    const mach_port_t maker = m->maker;
    if (thread_suspend(maker) != KERN_SUCCESS) {
        return NO;
    }
    m->before = of(maker).pth_curpri;
    m->mayDraw = YES;
    BOOL waits = NO;
    uint64_t did = 0;
    double since = seconds();
    // (it may come late, on a Mac that has much to do, and has work of its own before it needs the other's)
    for (double end = since + 20, came = 0; !waits && !m->drawn && seconds() < end; usleep(200)) {
        const struct thread_extended_info drawer = m->drawer != 0 ? of(m->drawer) : (struct thread_extended_info){0};
        if (m->drawer != 0 && came == 0) {
            came = seconds();
            end = came + 3;
        }
        if (m->drawer == 0 || drawer.pth_run_state != TH_STATE_WAITING || drawer.pth_user_time + drawer.pth_system_time != did) {
            did = drawer.pth_user_time + drawer.pth_system_time;
            since = seconds();
        }
        waits = seconds() - since > 0.02; // (it has done nothing for so long)
        m->drawers = waits ? drawer.pth_curpri : 0;
    }
    m->meanwhile = of(maker).pth_curpri;
    thread_resume(maker);
    return waits;
}

static int met, lent;

static void tells(const char *name, const struct Meeting *m)
{
    const BOOL lends = m->meanwhile >= m->drawers;
    met++;
    lent += lends;
    char line[200]; // (no printf: a program that ends may have taken its output away)
    const int length = snprintf(line, sizeof(line), "%s%s: who draws waits with rank %d for a thread of rank %d, which has %d meanwhile\n", lends ? "" : "WRONG: ", name, m->drawers, m->before, m->meanwhile);
    (void)write(1, line, (size_t)length);
}

static id<MTLDevice> device;
static id<MTLLibrary> library;
static id<MTLComputePipelineState> state;
static id<MTLCommandQueue> queue;
static id<MTLBuffer> buffer;

static id<MTLComputePipelineState> kernel(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> made = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    if (made == nil) {
        printf("FAILED: %s\n", error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

/// The program for groups of 3 + n threads in a row is made by whoever encodes the first dispatch of these
static void encodes(unsigned n)
{
    @autoreleasepool {
        id<MTLComputeCommandEncoder> encoder = [[queue commandBuffer] computeCommandEncoder];
        [encoder setComputePipelineState:state];
        [encoder setBuffer:buffer offset:0 atIndex:0];
        [encoder setBuffer:buffer offset:0 atIndex:1];
        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(3 + n, 5, 1)];
        [encoder endEncoding];
    }
}

/// `pixels`: with programs. Without them its vertex function is only read, for what it writes, which is nothing: so nothing but the reading takes any time
static void makesPipeline(unsigned n, BOOL pixels)
{
    @autoreleasepool {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:[NSString stringWithFormat:@"vertex_%u", n]];
        d.fragmentFunction = pixels ? [library newFunctionWithName:[NSString stringWithFormat:@"fragment_%u", n]] : nil;
        d.rasterizationEnabled = pixels;
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        NSError *error = nil;
        if ([device newRenderPipelineStateWithDescriptor:d error:&error] == nil) {
            printf("FAILED: %s\n", error.localizedDescription.UTF8String);
            exit(1);
        }
    }
}

enum { kKernel, kFunction, kBeside };

static void does(int what, unsigned n)
{
    what == kKernel ? encodes(n) : makesPipeline(n, what == kBeside);
}

/// The two threads, `n`: which function or size. The one that draws has the highest class, or a rank of its own
static struct Meeting *begins(int what, unsigned n, dispatch_group_t both)
{
    struct Meeting *const m = calloc(1, sizeof(*m)); // (both have it until they end)
    void (^thread)(void (^)(void)) = ^(void (^work)(void)) {
        dispatch_group_enter(both);
        [NSThread detachNewThreadWithBlock:^{
            work();
            dispatch_group_leave(both);
        }];
    };
    if (what != kBeside) {
        thread(^{
            pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);
            m->maker = pthread_mach_thread_np(pthread_self());
            does(what, n);
            m->made = YES;
        });
    }
    thread(^{
        if (what == kBeside) {
            hasRank(30);
        } else {
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        }
        const mach_port_t own = pthread_mach_thread_np(pthread_self());
        if (what == kBeside) {
            m->drawer = own;
        }
        while (!m->mayDraw) {
            usleep(200);
        }
        m->drawer = own;
        does(what, n);
        m->drawn = YES;
    });
    return m;
}

static uint64_t worked(mach_port_t thread)
{
    const struct thread_extended_info is = of(thread);
    return is.pth_user_time + is.pth_system_time;
}

static void tries(int what, const char *name)
{
    for (unsigned n = 0; n < 15 && met < 5; n++) {
        const dispatch_group_t both = dispatch_group_create();
        struct Meeting *const m = begins(what, n, both);
        if (what == kBeside) {
            m->mayDraw = YES;
        }
        while (m->maker == 0 && !m->drawn) {
            if (what == kBeside) {
                m->maker = worksFor("com.apple.root.default-qos");
            } else {
                usleep(100);
            }
        }
        // in the middle: after a few milliseconds of its work, another time later (of a function only the reading is waited for)
        const uint64_t enough = (uint64_t)(1 + n % 4) * 1500000;
        while (m->maker != 0 && !m->made && !m->drawn && worked(m->maker) < enough) {
            usleep(100);
        }
        if (m->maker != 0 && !m->made && !m->drawn && meet(m)) {
            tells(name, m);
        }
        m->mayDraw = YES;
        dispatch_group_wait(both, DISPATCH_TIME_FOREVER);
    }
}

/// The program ends while the thread that makes programs for known arguments is at work
static void ends(void)
{
    state = kernel(@"kernel_rounds");
    static struct Meeting m;
    const uint32_t rounds = 9;
    [NSThread detachNewThreadWithBlock:^{ // which looks on
        hasRank(31);
        while (m.maker == 0) {
            m.maker = worksFor("BroadcomV3D71 known arguments");
            usleep(200);
        }
        while (worked(m.maker) < 1000000) {
            usleep(100);
        }
        if (meet(&m)) {
            tells("ends", &m);
        } else {
            static const char none[] = "WRONG: ends: the program ends, and does not wait for the thread that is at work, or it asks again and again\n";
            (void)write(1, none, sizeof(none) - 1);
        }
        m.mayDraw = YES;
    }];
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    for (const double end = seconds() + 60; !m.mayDraw && seconds() < end;) {
        @autoreleasepool {
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:buffer offset:0 atIndex:0];
            [encoder setBuffer:buffer offset:0 atIndex:1];
            [encoder setBytes:&rounds length:sizeof(rounds) atIndex:2];
            [encoder dispatchThreads:MTLSizeMake(1024, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
        }
    }
    m.drawer = pthread_mach_thread_np(pthread_self());
    exit(0);
}

/// All processors work, for this long at most
static void keepsBusy(int above, qos_class_t class, _Atomic BOOL *over)
{
    const double end = seconds() + 2;
    for (NSUInteger k = 0; k < NSProcessInfo.processInfo.activeProcessorCount; k++) {
        [NSThread detachNewThreadWithBlock:^{
            class != 0 ? (void)pthread_set_qos_class_self_np(class, 0) : hasRank(above);
            while (!*over && seconds() < end) {
            }
        }];
    }
}

static void busy(int what, const char *name)
{
    double most = 0, own = 0;
    for (unsigned n = 0; n < 3; n++) {
        double began = seconds();
        does(what, 10 + n); // one that nobody else makes
        own = MAX(own, seconds() - began);
        const dispatch_group_t both = dispatch_group_create();
        struct Meeting *const m = begins(what, n, both);
        _Atomic BOOL *const over = calloc(1, sizeof(*over));
        while (what != kBeside && worked(m->maker) < 1500000 && !m->made) {
            usleep(100);
        }
        keepsBusy(9, what == kBeside ? 0 : QOS_CLASS_UTILITY, over);
        usleep(2000);
        began = seconds();
        m->mayDraw = YES;
        while (!m->drawn) {
            usleep(200);
        }
        most = MAX(most, seconds() - began);
        *over = YES;
        dispatch_group_wait(both, DISPATCH_TIME_FOREVER);
    }
    printf("busy: %s: who draws has it after %.0f ms at most; made alone it takes %.0f\n", name, most * 1000, own * 1000);
}

int main(int count, char **words)
{
    @autoreleasepool {
        static const char *const names[] = {"kernel", "function", "beside"};
        setvbuf(stdout, NULL, _IOLBF, 0);
        device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        const BOOL loads = count > 3 && strcmp(words[2], "busy") == 0;
        const char *const name = count > 2 ? words[loads ? 3 : 2] : "";
        library = count > 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(words[1])] error:&error] : nil;
        if (library == nil || [device.name rangeOfString:@"VideoCore"].location == NSNotFound) {
            printf("FAILED: lends <library> [busy] kernel|function|beside|ends, with our driver (this is %s): %s\n", device.name.UTF8String, error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        queue = [device newCommandQueue];
        buffer = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared];
        if (strcmp(name, "ends") == 0) {
            ends();
        }
        int what = 0;
        while (what < 3 && strcmp(name, names[what]) != 0) {
            what++;
        }
        if (what == 3) {
            printf("FAILED: there is no %s\n", name);
            return 2;
        }
        if (what == kKernel) {
            state = kernel(@"kernel_long");
            encodes(60); // (the first of all is made with another lock)
        } else {
            makesPipeline(15, YES); // (which loads the compiler)
        }
        if (loads) {
            busy(what, name);
            return 0;
        }
        hasRank(31); // this thread looks on
        tries(what, name);
        printf("%s: %d of %d times\n", met < 2 ? "FAILED: they did not meet" : lent == met ? "lends" : "WRONG: lends nothing", lent, met);
        return met >= 2 && lent == met ? 0 : 1;
    }
}
