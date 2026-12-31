// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Role.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Role.h"
#import <objc/message.h>
#import <IOKit/IOKitLib.h>
#import <libproc.h>
#import <stdatomic.h>
#import <sys/resource.h>
#import <unistd.h>
#import "BroadcomV3D71Device.h"

// The program's role as macOS's RunningBoard has set it (xnu, bsd/sys/resource_private.h). A hidden app has the same as one that is seen and not
// in front, so of those AppKit says it.
enum { kDarwinRole = 6, kHeldBack = 5, kHeldBackNoApp = 6 };
enum { kSeen = 1 << 1 }; // NSApplicationOcclusionStateVisible

static _Atomic BOOL gUnseen;
// The kernel does not say the role, and is not asked again: this is asked for every command buffer, and there are sandboxes that report each system
// call that they refuse.
static _Atomic BOOL gUntold;

/// AppKit posts this on the main thread. Until the first one an app counts as seen: before its windows are there it has nothing to hide.
static void listensToAppKit(void)
{
    [NSNotificationCenter.defaultCenter addObserverForName:@"NSApplicationDidChangeOcclusionStateNotification" object:nil queue:nil
                                                usingBlock:^(NSNotification *notification) {
        const SEL state = sel_registerName("occlusionState");
        id app = notification.object;
        if ([app respondsToSelector:state]) {
            gUnseen = (((NSUInteger(*)(id, SEL))objc_msgSend)(app, state) & kSeen) == 0;
        }
    }];
}

BOOL BroadcomV3D71InBackground(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        listensToAppKit();
    });
    if (BroadcomV3D71IsWindowServer()) {
        return NO;
    }
    if (gUnseen) {
        return YES;
    }
    if (gUntold) {
        return NO;
    }
    const int role = getpriority(kDarwinRole, 0);
    gUntold = role == -1;
    return role == kHeldBack || role == kHeldBackNoApp;
}

#pragma mark Programs that end

static _Atomic uint64_t gEnded; // when the last one did, in ns since the start of the machine
static _Atomic uint32_t gHelpers; // how many ended of which nobody is told
static _Atomic BOOL gAsked;     // somebody wanted to know since the last look at who is there

/// Whether a process may have windows of its own: an app, or a program that somebody has started. macOS's helpers and those of browsers have none, and some of them end every few seconds
static BOOL mayHaveWindows(pid_t process)
{
    char path[PROC_PIDPATHINFO_MAXSIZE] = "";
    if (proc_pidpath(process, path, sizeof(path)) <= 0) {
        return YES; // nothing is known of it
    }
    static const char *const helpers[] = {".xpc/", ".appex/", "/Frameworks/", "/PrivateFrameworks/", "/Helpers/", "/usr/libexec/", "/usr/sbin/"};
    for (size_t i = 0; i < sizeof(helpers) / sizeof(helpers[0]); i++) {
        if (strstr(path, helpers[i]) != NULL) {
            return NO;
        }
    }
    const char *const app = strstr(path, ".app/");
    if (app != NULL && strstr(app + 1, ".app/") != NULL) {
        return NO; // an app within an app: a browser's pages
    }
    return strncmp(path, "/System/Library/", 16) != 0 || app != NULL;
}

/// From here on it is known when this process ends, at once and however it does. (One that has gone already is told of at once, too)
static void watch(pid_t process, BOOL tells, NSMutableDictionary<NSNumber *, dispatch_source_t> *watched, dispatch_queue_t queue)
{
    dispatch_source_t const source = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)process, DISPATCH_PROC_EXIT, queue);
    if (source == nil) {
        return;
    }
    watched[@(process)] = source;
    dispatch_source_set_event_handler(source, ^{
        if (tells) {
            atomic_store(&gEnded, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        } else {
            atomic_fetch_add(&gHelpers, 1);
        }
        dispatch_source_cancel(source);
        [watched removeObjectForKey:@(process)];
    });
    dispatch_resume(source);
}

/// The programs that have a connection to the kext now: its clients in the registry say whose they are ("pid 412, Finder")
static void looksWhoIsThere(uint64_t registryID, NSMutableDictionary<NSNumber *, dispatch_source_t> *watched, dispatch_queue_t queue)
{
    const io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID));
    io_iterator_t clients = IO_OBJECT_NULL;
    if (service != IO_OBJECT_NULL && IORegistryEntryGetChildIterator(service, kIOServicePlane, &clients) == KERN_SUCCESS) {
        for (io_registry_entry_t client; (client = IOIteratorNext(clients)) != IO_OBJECT_NULL; IOObjectRelease(client)) {
            id const creator = CFBridgingRelease(IORegistryEntryCreateCFProperty(client, CFSTR("IOUserClientCreator"), kCFAllocatorDefault, 0));
            int process = 0;
            if ([creator isKindOfClass:[NSString class]] && sscanf([creator UTF8String], "pid %d", &process) == 1 && process > 0 && process != getpid() && watched[@(process)] == nil) {
                watch(process, mayHaveWindows(process), watched, queue);
            }
        }
        IOObjectRelease(clients);
    }
    if (service != IO_OBJECT_NULL) {
        IOObjectRelease(service);
    }
}

uint64_t BroadcomV3D71ProgramEnded(uint64_t registryID)
{
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t const queue = dispatch_queue_create("BroadcomV3D71 programs that end", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        NSMutableDictionary<NSNumber *, dispatch_source_t> *const watched = [NSMutableDictionary new];
        const char *const said = getenv("V3DENDS"); // for tools: this process, or these ("<process>,<process>"), and nobody in the registry; "?<process>": if it may have windows
        if (said != NULL) {
            for (const char *at = said; at != NULL; at = strchr(at, ',') != NULL ? strchr(at, ',') + 1 : NULL) {
                const pid_t process = atoi(at + (at[0] == '?'));
                const BOOL tells = at[0] != '?' || mayHaveWindows(process);
                dispatch_async(queue, ^{ watch(process, tells, watched, queue); });
            }
            return;
        }
        // Once a second, and only while there are pictures: a program that lives for less has hardly had a window
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{
            if (atomic_exchange(&gAsked, NO)) {
                looksWhoIsThere(registryID, watched, queue);
            }
        });
        dispatch_resume(timer);
    });
    atomic_store_explicit(&gAsked, YES, memory_order_relaxed);
    return atomic_load_explicit(&gEnded, memory_order_relaxed);
}

uint32_t BroadcomV3D71HelpersEnded(void)
{
    return atomic_load(&gHelpers);
}
