// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Device.m
//  BroadcomV3D71MTLDriver
//

#import <dlfcn.h>
#import <ptrauth.h>
#import <os/lock.h>
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71ResidencySet.h"
#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71CommandList.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Counters.h"
#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71Lines.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71States.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Told.h"
#import "BroadcomV3D71TileFunctions.h"
#import "BroadcomV3D71FunctionTables.h"
#import <stdatomic.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <sys/sysctl.h>

/// What the plug-in says of itself in the log; the kext says its own (BroadcomV3D71Accelerator.cpp), which is lower where only the plug-in is new. The commit is known where tools/build-plugin.sh found one
#ifdef BROADCOMV3D71_COMMIT
#define kVersion @"64 (" BROADCOMV3D71_COMMIT ")"
#else
#define kVersion @"64"
#endif

/// Metal's numbers for a set of limits and GPU families. 10000 is the smallest of the Mac's: families Common1, Common2 and Mac1.
static const NSUInteger kFeatureProfileMac1 = 10000, kFeatureProfileMac2 = 10001;
static BOOL isLayer(const void *caller);
/// MTLGPUFamilyMac1, which newer headers call deprecated
static const MTLGPUFamily kFamilyMac1 = (MTLGPUFamily)2001;

// `_MTLDevice` has much of the protocol MTLDevice, which the compiler cannot know from the few lines that we have of it. What is
// still missing of the protocol, tools/mtlprobe counts.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"

/// Whether a program that wants a pipeline out of its archives alone (MTLPipelineOptionFailOnBinaryArchiveMiss) gets nothing. It goes on as Metal means it
/// to, leaves this pipeline out for now or has it compiled beside. Without archives the option says nothing.
static BOOL missesArchives(BroadcomV3D71Looking *looking, NSString *domain, NSString *functions, NSError **error)
{
    if (looking->missed && error != NULL) {
        *error = [NSError errorWithDomain:domain code:3
                                 userInfo:@{NSLocalizedDescriptionKey : [NSString stringWithFormat:@"The pipeline of %@ is not in its binary archives.", functions]}];
    }
    return looking->missed;
}

static BOOL wantsArchivesAlone(BOOL told, MTLPipelineOption options, NSArray *archives)
{
    return told && (options & MTLPipelineOptionFailOnBinaryArchiveMiss) != 0 && archives.count != 0;
}

/// A pipeline that cannot work: nil, and `error` says why
static id refusedPipeline(NSString *domain, NSString *functions, NSString *why, NSError **error)
{
    if (error != NULL) {
        *error = [NSError errorWithDomain:domain code:3
                                 userInfo:@{NSLocalizedDescriptionKey : [NSString stringWithFormat:@"The driver has no program for %@: %@.", functions, why]}];
    }
    return nil;
}

@implementation BroadcomV3D71Device {
    NSObject *_guard;
    io_registry_entry_t _service;
    io_connect_t _connection;
    struct BroadcomV3D71Info _info;
    uint64_t _registryID;
    __weak id _wrapper;
    id _acceleratorService;
    BroadcomV3D71Reflector *_reflector;
    MTLArchitecture *_architecture;
    BOOL _assertions;
    _Atomic int64_t _allocated, _wrappedBytes;
    dispatch_source_t _notices; // of macOS, that memory is short
    os_unfair_lock _shortLock;
    uint64_t _shortAt, _criticalAt; // when -memoryIsShort: did something last, for a notice of either kind and for a critical one. 0: never
}

BOOL BroadcomV3D71IsOn(const char *variable, const char *argument)
{
    const char *said = getenv(variable);
    char arguments[1024] = "";
    size_t size = sizeof(arguments) - 1;
    return said != NULL ? atoi(said) != 0 : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, argument) == NULL;
}

/// Metal adds only a device with the protocols MTLDevice and MTLDeviceSPI. The second has no public header.
+ (void)load
{
    Protocol *private = objc_getProtocol("MTLDeviceSPI");
    if (private != nil) {
        class_addProtocol(self, private);
    }
    BroadcomV3D71AnswerMissing(self);
}

static NSString *dueNow(NSString *text);

/// Where there is no device to say it
static void sayWithoutDevice(NSString *text)
{
    text = dueNow(text);
    if (text != nil) {
        os_log_error(OS_LOG_DEFAULT, "BroadcomV3D71Device: %{public}@", text);
    }
}

/// Whether what kept a program from the GPU may pass: the kernel had no memory for it, say. What the kext or a sandbox refuses it refuses each time
static BOOL mayPass(kern_return_t result)
{
    switch (result) {
    case kIOReturnNoMemory:
    case kIOReturnNoResources:
    case kIOReturnVMError:
    case kIOReturnBusy:
    case kIOReturnNotReady:
    case kIOReturnTimeout:
    case KERN_RESOURCE_SHORTAGE:
    case KERN_NO_SPACE:
    case MACH_SEND_NO_BUFFER:
        return YES;
    default:
        return NO;
    }
}

/// The program's connection to the kext, and what that says of the GPU. IO_OBJECT_NULL: there is none, by `why`
static io_connect_t openKext(io_registry_entry_t port, struct BroadcomV3D71Info *info, kern_return_t *why)
{
    io_connect_t connection = IO_OBJECT_NULL;
    *why = IOServiceOpen(port, mach_task_self(), 0, &connection);
    if (*why != KERN_SUCCESS) {
        sayWithoutDevice([NSString stringWithFormat:@"the kext's service does not open: 0x%x", *why]);
    } else {
        size_t size = sizeof(*info);
        *why = IOConnectCallStructMethod(connection, kBroadcomV3D71GetInfo, NULL, 0, info, &size);
        // a kext of version 3 has no kBroadcomV3D71Sync: what is drawn into a program's own memory is then not sure to be seen
        if (*why == KERN_SUCCESS && size == sizeof(*info) && info->interfaceVersion >= 3 && info->interfaceVersion <= kBroadcomV3D71InterfaceVersion) {
            BroadcomV3D71WentWell(kBroadcomV3D71FailedOpening);
            return connection;
        }
        sayWithoutDevice([NSString stringWithFormat:@"the kext does not answer as version 3 to %d: 0x%x, %zu bytes, version %u", kBroadcomV3D71InterfaceVersion, *why, size, info->interfaceVersion]);
        IOServiceClose(connection);
    }
    if (mayPass(*why)) {
        BroadcomV3D71Failed(kBroadcomV3D71FailedOpening);
    }
    return IO_OBJECT_NULL;
}

/// The device that Metal did not get when it asked, for a reason that may pass. Metal asks once for each service, and a program without a device then has none until it is opened again. But it takes one that comes later,
/// by the function that its own go through, hands it out from then on, and tells whoever listens for new devices: so does WindowServer, which waits for one before it draws without a GPU, or ends.
/// So the kext is asked again: once a second for a minute, and then every ten seconds, until it opens or refuses.
static void comesLater(Class class, io_registry_entry_t port, uint32_t tries)
{
    void (*const add)(id<MTLDevice>) = (void (*)(id<MTLDevice>))dlsym(RTLD_DEFAULT, "MTLAddDevice");
    if (add == NULL) {
        return;
    }
    IOObjectRetain(port);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (tries < 60 ? 1 : 10) * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct BroadcomV3D71Info info = {0};
        kern_return_t why;
        const io_connect_t connection = openKext(port, &info, &why);
        if (connection != IO_OBJECT_NULL) {
            id<MTLDevice> const device = [[class alloc] initWithPort:port connection:connection info:&info];
            BOOL there = device == nil;
            // Metal has a list to add to once it was asked for its devices, and ends a program that adds one before. (It was, unless somebody makes this class without it)
            for (id<MTLDevice> other in MTLCopyAllDevices()) {
                there = there || other.registryID == device.registryID;
            }
            if (!there) {
                add(device);
            }
        } else if (mayPass(why)) {
            comesLater(class, port, tries + 1);
        }
        IOObjectRelease(port);
    });
}

/// What Metal calls with the kext's service. Nil where the kext does not let the program in, which is so for most programs unless
/// the boot argument v3dmetal says otherwise.
- (instancetype)initWithAcceleratorPort:(io_registry_entry_t)port
{
    struct BroadcomV3D71Info info = {0};
    kern_return_t why;
    io_connect_t connection = openKext(port, &info, &why);
    // Most programs ask for a device once, so it is waited for: 0.85 s at most
    for (useconds_t wait = 10000; connection == IO_OBJECT_NULL && mayPass(why) && wait < 1000000; wait *= 4) {
        usleep(wait);
        connection = openKext(port, &info, &why);
    }
    if (connection == IO_OBJECT_NULL && mayPass(why)) {
        comesLater(self.class, port, 0);
    }
    return [self initWithPort:port connection:connection info:&info];
}

/// Nil without a connection, too
- (instancetype)initWithPort:(io_registry_entry_t)port connection:(io_connect_t)connection info:(const struct BroadcomV3D71Info *)given
{
    // Metal's base class first, whatever comes: its -dealloc cannot take an object that its -init has not seen, and the program
    // ends there (WindowServer too).
    const struct BroadcomV3D71Info info = *given;
    self = [self initWithInfo:&info];
    if (self == nil || connection == IO_OBJECT_NULL) {
        if (connection != IO_OBJECT_NULL) {
            IOServiceClose(connection);
        }
        return nil;
    }
    _connection = connection;
    if ((info.works & kBroadcomV3D71Works) == 0 && !BroadcomV3D71IsWindowServer() && !BroadcomV3D71Pretends(self)) {
        os_log_error(OS_LOG_DEFAULT, "BroadcomV3D71Device: no device: the GPU's self-test FAILED");
        return nil; // -dealloc closes the connection
    }
    _pool = [[BroadcomV3D71Pool alloc] initWithConnection:connection];
    _pool.keepsLarge = BroadcomV3D71GoesPastRows();
    _service = port;
    IOObjectRetain(port);
    IORegistryEntryGetRegistryEntryID(port, &_registryID);
    static atomic_flag said = ATOMIC_FLAG_INIT;
    if (!atomic_flag_test_and_set(&said)) {
        [self say:@"plug-in " kVersion]; // once in a process, whatever devices it gets
    }
    [self say:[NSString stringWithFormat:@"a device for V3D 7.1.%u, whose self-test %s", info.patch, (info.works & kBroadcomV3D71Works) != 0 ? "passed" : "FAILED"]];
    const char *checks = getenv("MTL_SHADER_VALIDATION");
    if (checks != NULL && atoi(checks) != 0) {
        [self say:@"MTL_SHADER_VALIDATION: this driver checks nothing inside functions, though Metal says that it is enabled"];
        static atomic_flag told = ATOMIC_FLAG_INIT;
        if (!atomic_flag_test_and_set(&told)) { // where Metal's own line about it goes, for who starts the program in a terminal and reads no log
            fprintf(stderr, "Metal GPU Validation: the driver of this GPU (Broadcom VideoCore VII) checks nothing inside functions\n");
        }
    }
    BroadcomV3D71HoldCompiler(self);
    [self hearNotices];
    return self;
}

- (instancetype)initWithInfo:(const struct BroadcomV3D71Info *)info
{
    self = [super init];
    _guard = [NSObject new];
    if (self != nil) {
        _shortLock = OS_UNFAIR_LOCK_INIT;
        _info = *info;
        _copies = [BroadcomV3D71Copies new];
        _surfaces = [BroadcomV3D71Surfaces new];
        _addresses = [BroadcomV3D71Addresses new];
        _numbers = [BroadcomV3D71Numbers new];
        _pool = [[BroadcomV3D71Pool alloc] initWithConnection:IO_OBJECT_NULL];
        _pool.keepsLarge = BroadcomV3D71GoesPastRows();
    }
    return self;
}

- (void)dealloc
{
    if (_notices != nil) {
        dispatch_source_cancel(_notices);
    }
    [_pool empty]; // while there is a connection
    if (_connection != IO_OBJECT_NULL) {
        IOServiceClose(_connection);
    }
    if (_service != IO_OBJECT_NULL) {
        IOObjectRelease(_service);
    }
}

#pragma mark Bring-up

- (const struct BroadcomV3D71Info *)info
{
    return &_info;
}

uint64_t BroadcomV3D71Second(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_SEC;
}

/// A sentence as it is to be said now, with its number, or nil if it was said often enough: BroadcomV3D71Lines.h. A texture that is refused is refused again for the next window, and a pass in every frame.
static NSString *dueNow(NSString *text)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static struct BroadcomV3D71Lines lines;
    const char *bytes = text.UTF8String ?: "";
    bool others = false;
    os_unfair_lock_lock(&lock);
    const uint64_t time = BroadcomV3D71LineNow(&lines, bytes, BroadcomV3D71Second(), &others);
    os_unfair_lock_unlock(&lock);
    return time == 0 ? nil : others ? [text stringByAppendingFormat:@" (the %lluth with other numbers)", time] : time == 1 ? text : [text stringByAppendingFormat:@" (time %llu)", time];
}

/// What is refused, missing or failed. Who asks for every line gets it: v3dlog=2, and the tools' V3DLOG and V3DDRAWS
- (void)say:(NSString *)text
{
    if ((_info.works & kBroadcomV3D71LogsAll) == 0 && getenv("V3DLOG") == NULL && getenv("V3DDRAWS") == NULL) {
        text = dueNow(text);
    }
    if (text != nil) {
        [self write:text toKernel:YES];
    }
}

- (void)say:(NSString *)text time:(uint64_t)time
{
    [self write:time > 1 ? [text stringByAppendingFormat:@" (time %llu)", time] : text toKernel:YES];
}

- (void)note:(NSString *)text
{
    const BOOL perf = ([text hasPrefix:@"v3dperf: "] || [text hasPrefix:@"v3dpicture "]) && BroadcomV3D71PerfWay() == 2;
    [self write:text toKernel:!perf && (_info.works & kBroadcomV3D71LogsAll) != 0];
    if (!perf) {
        return;
    }
    // The call returns when the line is out: 14 ms for each piece with a serial console. A commit tells what it measured, so it must not wait for that: the pictures stood for 100 to 200 ms every
    // five seconds. Whoever tells slowly on a queue of its own (BroadcomV3D71TellsOn()) may wait, and is not to run ahead of the log.
    if (BroadcomV3D71OnTellsQueue()) {
        [self tellKernelWhole:text];
        return;
    }
    enum { kMostWaiting = 1024 };
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    static _Atomic unsigned waiting, leftOut;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("BroadcomV3D71 kernel's log", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    if (atomic_fetch_add(&waiting, 1) >= kMostWaiting) {
        atomic_fetch_sub(&waiting, 1);
        atomic_fetch_add(&leftOut, 1);
        return;
    }
    dispatch_async(queue, ^{
        const unsigned lost = atomic_exchange(&leftOut, 0);
        if (lost != 0) {
            [self tellKernelWhole:[NSString stringWithFormat:@"v3dperf: (%u lines are not here: the kernel's log was too slow for them)", lost]];
        }
        [self tellKernelWhole:text];
        atomic_fetch_sub(&waiting, 1);
    });
}

- (void)tellKernelWhole:(NSString *)text
{
    // The kext takes 200 bytes at once: what is longer goes in pieces, which end between words, and no other thread's between them (tools/kernel-lines.py puts them together)
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock);
    for (NSString *rest = text; rest.length > 0;) {
        enum { kMost = 180 };
        NSUInteger most = rest.length;
        if (most > kMost) {
            const NSRange space = [rest rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(kMost / 2, kMost / 2)];
            most = space.location == NSNotFound ? kMost : space.location + 1;
        }
        [self tellKernel:rest == text ? [rest substringToIndex:most] : [@"v3dperf+ " stringByAppendingString:[rest substringToIndex:most]]];
        rest = [rest substringFromIndex:most];
    }
    os_unfair_lock_unlock(&lock);
}

- (void)write:(NSString *)text toKernel:(BOOL)kernel
{
    os_log(OS_LOG_DEFAULT, "BroadcomV3D71Device: %{public}@", text);
    // For the tools that try a device without a kext: they set V3DLOG and read what it says
    static dispatch_once_t once;
    static BOOL aloud;
    dispatch_once(&once, ^{
        aloud = getenv("V3DLOG") != NULL;
    });
    if (aloud) {
        fprintf(stderr, "BroadcomV3D71Device: %s\n", text.UTF8String);
    }
    if (kernel) {
        [self tellKernel:text];
    }
}

- (void)tellKernel:(NSString *)text
{
    if (_connection != IO_OBJECT_NULL) {
        const char *bytes = text.UTF8String;
        IOConnectCallStructMethod(_connection, kBroadcomV3D71Log, bytes, MIN(strlen(bytes) + 1, (size_t)kBroadcomV3D71LogBytes), NULL, NULL);
    }
}

#pragma mark What Metal asks while it adds the device

/// Metal's object for the kext's service. It keeps the notifications of the service's end.
- (void)_setAcceleratorService:(id)service
{
    _acceleratorService = service;
}

/// What Metal hands out for this device: the device itself, or what a layer above put around it. MTLCopyDeviceForRegistryID()
/// answers with it, and with nil when there is none, as Metal's own class for devices without Apple's kernel part does. The
/// login window's process, which uses VFX, ends over that nil as soon as it is to show
/// the picture of a user.
- (id)_deviceWrapper
{
    return _wrapper ?: self;
}

- (void)_setDeviceWrapper:(id)wrapper
{
    _wrapper = wrapper;
}

- (io_registry_entry_t)acceleratorPort
{
    return _service;
}

- (uint64_t)registryID
{
    return _registryID;
}

/// The limits and the families of Metal's base class come from it. Metal's layer for checks (macOS 27.2's; 26.5's does not ask) counts the residency sets of a
/// command buffer by it when it is committed: 32 for Mac2's, and none for Mac1's, with which it ends a program that has one.
- (NSUInteger)featureProfile
{
    return isLayer(__builtin_return_address(0)) ? kFeatureProfileMac2 : kFeatureProfileMac1;
}

- (MTLArgumentBuffersTier)argumentBuffersSupport
{
    return MTLArgumentBuffersTier1;
}

/// A quarter of the GPU's 4 GiB of addresses, which every program has for itself.
- (NSUInteger)maxBufferLength
{
    return 1 << 30;
}

#pragma mark What the GPU is

// The one GPU of the board, soldered on, with the screen's connectors behind another chip.

- (BOOL)isHeadless
{
    return NO;
}

- (BOOL)isLowPower
{
    return NO;
}

- (BOOL)isRemovable
{
    return NO;
}

- (MTLDeviceLocation)location
{
    return MTLDeviceLocationBuiltIn;
}

- (NSUInteger)locationNumber
{
    return 0;
}

- (uint64_t)maxTransferRate
{
    return 0; // Metal's value for a built-in GPU
}

- (uint64_t)peerGroupID
{
    return 0;
}

- (uint32_t)peerIndex
{
    return 0;
}

- (uint32_t)peerCount
{
    return 0;
}

#pragma mark Memory

/// Not of Metal's public side: Apple's OpenCL asks for it and says it as the number of compute units, 8 if nobody answers. As in the registry
/// (gpu-core-count) these are the QPUs.
- (NSUInteger)gpuCoreCount
{
    return self.info->qpus;
}

- (BOOL)hasUnifiedMemory
{
    return YES;
}

/// The Mac's memory
static uint64_t memorySize(void)
{
    uint64_t bytes = 0;
    size_t size = sizeof(bytes);
    return sysctlbyname("hw.memsize", &bytes, &size, NULL, 0) == 0 ? bytes : 0;
}

/// A third of the memory, which is what the kext makes for one program (V3DBudget.h), and no more than half of the 4 GiB of addresses that a program has: what the GPU still uses keeps its addresses after a program let it go.
- (uint64_t)recommendedMaxWorkingSetSize
{
    return MIN(memorySize() / 3, 2ull << 30);
}

- (uint64_t)sharedMemorySize
{
    return self.recommendedMaxWorkingSetSize;
}

- (uint64_t)dedicatedMemorySize
{
    return 0;
}

- (void)allocated:(int64_t)bytes
{
    atomic_fetch_add(&_allocated, bytes);
}

- (void)wrapped:(int64_t)bytes
{
    atomic_fetch_add(&_wrappedBytes, bytes);
}

- (NSUInteger)wrappedBytes
{
    return (NSUInteger)atomic_load(&_wrappedBytes);
}

- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds
{
    [_copies dropUnusedFor:nanoseconds];
}

/// Has -memoryIsShort: called when macOS says so, on a queue of its own: no thread of the program's waits for it. V3DPRESSURE=0, v3dpressure=0: never
- (void)hearNotices
{
    if (!BroadcomV3D71IsOn("V3DPRESSURE", "v3dpressure=0")) {
        return;
    }
    // Not a lower class: whoever needs a texture whose rows are being brought waits for it, 8 to 12 ms instead of 2 with all cores busy (on a Mac)
    dispatch_queue_t queue = dispatch_queue_create("BroadcomV3D71 short memory", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_t notices = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, queue);
    __weak BroadcomV3D71Device *weak = self;
    if (notices == nil) { // in a minute, perhaps
        [self say:@"macOS does not tell this program when memory is short"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [weak hearNotices]; });
        return;
    }
    __weak dispatch_source_t itself = notices; // which has the block
    dispatch_source_set_event_handler(notices, ^{
        dispatch_source_t source = itself;
        if (source != nil) {
            [weak memoryIsShort:(dispatch_source_get_data(source) & DISPATCH_MEMORYPRESSURE_CRITICAL) != 0];
        }
    });
    _notices = notices;
    dispatch_activate(notices);
}

// What goes is made again when it is needed: a copy by the CPU, 11 ms for a screen of 4K. So not more often than every five seconds, however many notices come; but
// one that says "critical" is heard after one that did not. And what was sampled within the last second stays, if memory is not critical: it is needed for the next picture.
//
// WindowServer draws the desktop all the time. It keeps what the last second needed even then, and at a warning the 16 MB of its pool that it always keeps, the
// passes of one picture: all that would be taken back for the next picture, while the program that has filled the memory keeps its own.
- (BOOL)memoryIsShort:(BOOL)critical
{
    enum : uint64_t { kSecond = 1000000000, kEvery = 5 * kSecond };
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_shortLock);
    const uint64_t last = critical ? _criticalAt : _shortAt;
    const BOOL due = last == 0 || now - last >= kEvery;
    if (due) {
        _shortAt = now;
        _criticalAt = critical ? now : _criticalAt;
    }
    os_unfair_lock_unlock(&_shortLock);
    if (!due) {
        return NO;
    }
    @autoreleasepool {
        const BOOL server = BroadcomV3D71IsWindowServer();
        const NSUInteger had = self.currentAllocatedSize, waited = _pool.bytes;
        [self dropCopiesUnusedFor:critical && !server ? 0 : kSecond];
        [_surfaces empty];
        server && !critical ? [_pool emptyAsAtRest] : [_pool empty]; // after them: what they had is there now
        const NSUInteger has = self.currentAllocatedSize, waits = _pool.bytes;
        [self note:[NSString stringWithFormat:@"memory is %@: of %lu MB and %lu MB that waited for jobs there are %lu and %lu now", critical ? @"nearly gone" : @"short",
                                              (unsigned long)had >> 20, (unsigned long)waited >> 20, (unsigned long)has >> 20, (unsigned long)waits >> 20]];
    }
    return YES;
}

/// What this program has of the GPU's memory
- (NSUInteger)currentAllocatedSize
{
    return (NSUInteger)atomic_load(&_allocated);
}

#pragma mark Buffers, textures and heaps

- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForProgramWithLength:length written:0 device:self];
    return memory == nil ? nil : [[BroadcomV3D71Buffer alloc] initWithDevice:self memory:memory offset:0 length:length options:options heap:nil];
}

- (id<MTLBuffer>)newBufferWithBytes:(const void *)bytes length:(NSUInteger)length options:(MTLResourceOptions)options
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForProgramWithLength:length written:length device:self];
    if (memory == nil) {
        return nil;
    }
    memcpy(memory.contents, bytes, length);
    return [[BroadcomV3D71Buffer alloc] initWithDevice:self memory:memory offset:0 length:length options:options heap:nil];
}

/// The program's own pages, which the kext holds in place for the GPU.
- (id<MTLBuffer>)newBufferWithBytesNoCopy:(void *)bytes length:(NSUInteger)length options:(MTLResourceOptions)options
                              deallocator:(void (^)(void *, NSUInteger))deallocator
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryWithBytes:bytes length:length device:self done:deallocator == nil ? nil : ^{
        deallocator(bytes, length);
    }];
    return memory == nil ? nil : [[BroadcomV3D71Buffer alloc] initWithDevice:self memory:memory offset:0 length:length options:options heap:nil];
}

/// The same by a descriptor, which Metal has no public header for. What the driver has no way to do, a place in the GPU's memory that the program
/// chooses or pages that come later, gets nothing.
- (id<MTLBuffer>)newBufferWithDescriptor:(MTLBufferDescriptor *)descriptor
{
    if (descriptor.pinnedGPUAddress != 0 || descriptor.parentGPUAddress != 0 || descriptor.placementSparsePageSize != 0
        || descriptor.alignment > PAGE_SIZE) {
        [self say:@"not written: a buffer at an address that the program chooses"];
        return nil;
    }
    if (descriptor.iosurface != NULL) {
        return [self newBufferWithIOSurface:descriptor.iosurface];
    }
    const MTLResourceOptions options = (MTLResourceOptions)descriptor.resourceOptions;
    if (descriptor.contents == NULL) {
        return [self newBufferWithLength:descriptor.length options:options];
    }
    return descriptor.noCopy
        ? [self newBufferWithBytesNoCopy:descriptor.contents length:descriptor.length options:options deallocator:descriptor.deallocator]
        : [self newBufferWithBytes:descriptor.contents length:descriptor.length options:options];
}

// Pipelines. Metal's base class would send these to a compiler of the device's: a pipeline is what the program asked for, kept. See
// BroadcomV3D71RenderPipelineState.

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                                           options:(MTLPipelineOption)options
                                                        reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                                             error:(NSError **)error
{
    BROADCOMV3D71_OWN_CALL;
    // A copy, as the ones with a handler have: to ask a descriptor for its vertexDescriptor or linkedFunctions gives it empty ones, and it is not
    // equal to what it was. Apple's OpenGL looks its own pipelines up by descriptor, and would make the one that resolves samples anew for each frame.
    return [self renderPipelineWithDescriptor:[descriptor copy] meshes:nil options:options reflection:reflection told:BroadcomV3D71TellsCaller() error:error];
}

/// For V3DDUMP: a function's code in <folder>/<name>.bc. Another function of that name (OpenGL's are all __main) goes into <name>-2.bc and so on.
static void keepCode(id<MTLFunction> function, const char *folder, const char *part)
{
    NSData *code = BroadcomV3D71Bitcode(function);
    for (unsigned i = 1; i < 1000; i++) {
        NSString *path = [NSString stringWithFormat:i == 1 ? @"%s/%@%s.bc" : @"%s/%@%s-%u.bc", folder, function.name, part, i];
        NSData *there = [NSData dataWithContentsOfFile:path];
        if (there == nil || [there isEqualToData:code]) {
            [code writeToFile:path atomically:YES];
            return;
        }
    }
}

/// `told`: who asked is told of a pipeline that cannot work (BroadcomV3D71TellsCaller() on their thread)
/// `meshes`: or nil, of a pipeline of a mesh function, whose `descriptor` is +renderPartOf: its own
- (id<MTLRenderPipelineState>)renderPipelineWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor meshes:(BroadcomV3D71MeshPipeline *)meshes
                                                   options:(MTLPipelineOption)options
                                                reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection told:(BOOL)told
                                                     error:(NSError **)error __attribute__((ns_returns_retained))
{
    if (reflection != NULL) {
        *reflection = nil;
    }
    if (error != NULL) {
        *error = nil;
    }
    if (descriptor.vertexFunction == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"MTLRenderPipelineError" code:1
                                     userInfo:@{NSLocalizedDescriptionKey : @"A render pipeline needs a function for its vertices."}];
        }
        return nil;
    }
    NSString *const functions = [NSString stringWithFormat:@"%@ and %@", descriptor.vertexFunction.name, descriptor.fragmentFunction.name ?: @"no fragment function"];
    NSString *const nowhere = told ? BroadcomV3D71WhyInNoPass(descriptor) : nil;
    if (nowhere != nil) {
        [self say:[NSString stringWithFormat:@"no pipeline of %@: %@", functions, nowhere]];
        return refusedPipeline(@"MTLRenderPipelineError", functions, nowhere, error);
    }
    BROADCOMV3D71_LOOKING(looking, descriptor.binaryArchives);
    looking->only = wantsArchivesAlone(told, options, descriptor.binaryArchives);
    // Which functions programs draw with is what the compiler has to take first: the log has them
    [self note:[NSString stringWithFormat:@"a pipeline \"%@\" of %@ and %@, to format %lu, %lu samples", descriptor.label ?: @"",
                                         descriptor.vertexFunction.name, descriptor.fragmentFunction.name ?: @"nothing",
                                         (unsigned long)descriptor.colorAttachments[0].pixelFormat, (unsigned long)descriptor.rasterSampleCount]];
    // For tools/caprobe: the functions as Metal hands them over, constants put in, one file of bitcode each
    const char *folder = getenv("V3DDUMP");
    for (id<MTLFunction> function in folder != NULL ? @[descriptor.vertexFunction, descriptor.fragmentFunction ?: descriptor.vertexFunction] : @[]) {
        if ([function respondsToSelector:@selector(bitcodeData)]) {
            const BOOL second = function == descriptor.fragmentFunction && [function.name isEqualToString:descriptor.vertexFunction.name]; // MoltenVK: both main0
            keepCode(function, folder, second ? "-fragment" : "");
        }
    }
    BroadcomV3D71RenderPipelineState *state = [[BroadcomV3D71RenderPipelineState alloc] initWithDevice:self pipelineStateDescriptor:descriptor meshes:meshes];
    if (missesArchives(looking, @"MTLRenderPipelineError", functions, error)) {
        return nil;
    }
    if (state.refused == nil || !told) {
        // Only now: Metal ends the program over a descriptor that says of the attributes what cannot be, which the driver refuses before
        if ((options & (MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo)) != 0 && reflection != NULL) {
            *reflection = meshes == nil ? BroadcomV3D71ReflectionOfPipeline(self, descriptor, options)
                : BroadcomV3D71ReflectionOfMeshes(self, meshes.descriptor, options);
        }
        return state;
    }
    return refusedPipeline(@"MTLRenderPipelineError", functions, state.refused, error);
}

#pragma mark Pipelines of mesh functions

// Metal's own makers turn the descriptor into a private one of a render pipeline, which the length of the payload is not in; and without V3DC_MESHES they
// say of the GPU what is not the reason, or end the program.

/// `told`: as above. A copy of the descriptor
- (id<MTLRenderPipelineState>)meshPipelineWithDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                              reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection told:(BOOL)told
                                                   error:(NSError **)error __attribute__((ns_returns_retained))
{
    if (reflection != NULL) {
        *reflection = nil;
    }
    if (!BroadcomV3D71MakesMeshes()) {
        return BroadcomV3D71Lacks(self, @"mesh and object functions", error);
    }
    if (descriptor.meshFunction == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"MTLRenderPipelineError" code:1
                                     userInfo:@{NSLocalizedDescriptionKey : @"A mesh render pipeline needs a mesh function."}];
        }
        return nil;
    }
    NSString *const functions = descriptor.objectFunction == nil ? descriptor.meshFunction.name
        : [NSString stringWithFormat:@"%@ and %@", descriptor.objectFunction.name, descriptor.meshFunction.name];
    BROADCOMV3D71_LOOKING(looking, descriptor.binaryArchives);
    looking->only = wantsArchivesAlone(told, options, descriptor.binaryArchives);
    const char *folder = getenv("V3DDUMP");
    if (folder != NULL && [descriptor.objectFunction respondsToSelector:@selector(bitcodeData)]) {
        keepCode(descriptor.objectFunction, folder, "");
    }
    NSString *why = nil;
    BroadcomV3D71MeshPipeline *meshes = [BroadcomV3D71MeshPipeline of:descriptor device:self checked:told why:&why];
    if (missesArchives(looking, @"MTLRenderPipelineError", functions, error)) {
        return nil;
    }
    if (meshes == nil) {
        [self say:[NSString stringWithFormat:@"no pipeline of %@: %@", functions, why]];
        return refusedPipeline(@"MTLRenderPipelineError", functions, why, error);
    }
    return [self renderPipelineWithDescriptor:[BroadcomV3D71MeshPipeline renderPartOf:descriptor] meshes:meshes options:options reflection:reflection
                                         told:told error:error];
}

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                                            reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                                                 error:(NSError **)error
{
    BROADCOMV3D71_OWN_CALL;
    return [self meshPipelineWithDescriptor:[descriptor copy] options:options reflection:reflection told:BroadcomV3D71TellsCaller() error:error];
}

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    BROADCOMV3D71_OWN_CALL;
    return [self meshPipelineWithDescriptor:[descriptor copy] options:MTLPipelineOptionNone reflection:NULL told:BroadcomV3D71TellsCaller() error:error];
}

- (void)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor completionHandler:(MTLNewRenderPipelineStateCompletionHandler)handler
{
    [self newRenderPipelineStateWithMeshDescriptor:descriptor options:MTLPipelineOptionNone
                                 completionHandler:^(id<MTLRenderPipelineState> state, MTLRenderPipelineReflection *reflection, NSError *error) {
                                     handler(state, error);
                                 }];
}

- (void)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                               completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    BROADCOMV3D71_OWN_CALL;
    descriptor = [descriptor copy];
    const BOOL told = BroadcomV3D71TellsCaller();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MTLRenderPipelineReflection *reflection = nil;
        NSError *error = nil;
        id<MTLRenderPipelineState> state = [self meshPipelineWithDescriptor:descriptor options:options reflection:&reflection told:told error:&error];
        handler(state, reflection, error);
    });
}

#pragma mark Argument buffers

// Metal's makers of argument encoders (of a function, of descriptors, of a binding) find the structure and end in these two. What a
// function's structure is they ask -compiler.

// (No lock of ours is an object that a program has: MoltenVK holds the device's own while it waits for a function to be made, and for that Metal
// comes here on another thread.)

- (id)compiler
{
    @synchronized(_guard) {
        if (_reflector == nil) {
            _reflector = [BroadcomV3D71Reflector new];
        }
        return _reflector;
    }
}

- (_MTLIndirectArgumentBufferLayout *)newIndirectArgumentBufferLayoutWithStructType:(MTLStructType *)type
{
    return [[BroadcomV3D71ArgumentLayout alloc] initWithStructType:type];
}

- (id<MTLArgumentEncoder>)newArgumentEncoderWithLayout:(_MTLIndirectArgumentBufferLayout *)layout
{
    return [layout isKindOfClass:[BroadcomV3D71ArgumentLayout class]]
        ? [[BroadcomV3D71ArgumentEncoder alloc] initWithLayout:(BroadcomV3D71ArgumentLayout *)layout device:self] : nil;
}

- (id<MTLArgumentEncoder>)newIndirectArgumentEncoderWithLayout:(_MTLIndirectArgumentBufferLayout *)layout
{
    return [self newArgumentEncoderWithLayout:layout];
}

#pragma mark Compute pipelines

- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                                             options:(MTLPipelineOption)options
                                                          reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                                               error:(NSError **)error
{
    BROADCOMV3D71_OWN_CALL;
    return [self computePipelineWithDescriptor:[descriptor copy] options:options reflection:reflection told:BroadcomV3D71TellsCaller() error:error]; // (a copy: see there)
}

- (id<MTLComputePipelineState>)computePipelineWithDescriptor:(MTLComputePipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                                  reflection:(MTLAutoreleasedComputePipelineReflection *)reflection told:(BOOL)told
                                                       error:(NSError **)error __attribute__((ns_returns_retained))
{
    if (reflection != NULL) {
        *reflection = nil;
    }
    if (error != NULL) {
        *error = nil;
    }
    if (descriptor.computeFunction == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"MTLComputePipelineError" code:1
                                     userInfo:@{NSLocalizedDescriptionKey : @"A compute pipeline needs a kernel."}];
        }
        return nil;
    }
    BROADCOMV3D71_LOOKING(looking, descriptor.binaryArchives);
    looking->only = wantsArchivesAlone(told, options, descriptor.binaryArchives);
    [self note:[NSString stringWithFormat:@"a compute pipeline \"%@\" of %@", descriptor.label ?: @"", descriptor.computeFunction.name]];
    const char *folder = getenv("V3DDUMP");
    if (folder != NULL && [(id)descriptor.computeFunction respondsToSelector:@selector(bitcodeData)]) {
        keepCode(descriptor.computeFunction, folder, "");
    }
    BroadcomV3D71ComputePipelineState *state = [[BroadcomV3D71ComputePipelineState alloc] initWithDevice:self descriptor:descriptor checked:told];
    if (missesArchives(looking, @"MTLComputePipelineError", descriptor.computeFunction.name, error)) {
        return nil;
    }
    if (state.refused == nil) {
        if ((options & (MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo)) != 0 && reflection != NULL) {
            *reflection = BroadcomV3D71ReflectionOfKernel(self, descriptor, options); // now, as a render pipeline's
        }
        return state;
    }
    return refusedPipeline(@"MTLComputePipelineError", descriptor.computeFunction.name, state.refused, error);
}

- (id<MTLComputePipelineState>)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                                           options:(MTLPipelineOption)options
                                                        reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                                             error:(NSError **)error
{
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = function;
    return [self newComputePipelineStateWithDescriptor:descriptor options:options reflection:reflection error:error];
}

- (id<MTLComputePipelineState>)newComputePipelineStateWithFunction:(id<MTLFunction>)function error:(NSError **)error
{
    return [self newComputePipelineStateWithFunction:function options:MTLPipelineOptionNone reflection:NULL error:error];
}

// Metal's own forms without options, which the public headers do not name: _MTLDevice's answer nil without asking the device
// (macOS 26.5's Core Animation makes its compute pipelines so, one of which finds whether the menu bar and the glass
// over a backdrop are light or dark; WindowServer stops on a nil)
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self newComputePipelineStateWithDescriptor:descriptor options:MTLPipelineOptionNone reflection:NULL error:error];
}

- (void)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                            completionHandler:(MTLNewComputePipelineStateCompletionHandler)handler
{
    [self newComputePipelineStateWithDescriptor:descriptor options:MTLPipelineOptionNone
                              completionHandler:^(id<MTLComputePipelineState> state, MTLComputePipelineReflection *reflection, NSError *error) {
                                  handler(state, error);
                              }];
}

- (void)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                      options:(MTLPipelineOption)options
                            completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)handler
{
    BROADCOMV3D71_OWN_CALL;
    descriptor = [descriptor copy];
    const BOOL told = BroadcomV3D71TellsCaller();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MTLComputePipelineReflection *reflection = nil;
        NSError *error = nil;
        id<MTLComputePipelineState> state = [self computePipelineWithDescriptor:descriptor options:options reflection:&reflection told:told error:&error];
        handler(state, reflection, error);
    });
}

- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                    options:(MTLPipelineOption)options
                          completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)handler
{
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = function;
    [self newComputePipelineStateWithDescriptor:descriptor options:options completionHandler:handler];
}

- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function completionHandler:(MTLNewComputePipelineStateCompletionHandler)handler
{
    [self newComputePipelineStateWithFunction:function options:MTLPipelineOptionNone
                            completionHandler:^(id<MTLComputePipelineState> state, MTLComputePipelineReflection *reflection, NSError *error) {
                                handler(state, error);
                            }];
}

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self newRenderPipelineStateWithDescriptor:descriptor options:MTLPipelineOptionNone reflection:NULL error:error];
}

- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                     options:(MTLPipelineOption)options
                           completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    BROADCOMV3D71_OWN_CALL;
    descriptor = [descriptor copy];
    const BOOL told = BroadcomV3D71TellsCaller();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // For tools, V3DSLOW=<milliseconds>,<text>: a pipeline asked for in this way, whose label has not the text, is made that
        // much later. Core Animation draws with its general functions ("Xg") until the pipeline for what a layer is has been made.
        const char *slow = getenv("V3DSLOW"), *comma = slow != NULL ? strchr(slow, ',') : NULL;
        if (comma != NULL && ![descriptor.label containsString:@(comma + 1)]) {
            usleep((useconds_t)MIN(MAX(atoi(slow), 0), 60000) * 1000);
        }
        MTLRenderPipelineReflection *reflection = nil;
        NSError *error = nil;
        id<MTLRenderPipelineState> state = [self renderPipelineWithDescriptor:descriptor meshes:nil options:options reflection:&reflection told:told error:&error];
        handler(state, reflection, error);
    });
}

- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                           completionHandler:(MTLNewRenderPipelineStateCompletionHandler)handler
{
    [self newRenderPipelineStateWithDescriptor:descriptor options:MTLPipelineOptionNone
                             completionHandler:^(id<MTLRenderPipelineState> state, MTLRenderPipelineReflection *reflection, NSError *error) {
                                 handler(state, error);
                             }];
}

/// A buffer that is a surface's memory, held in place as long as the buffer lives
- (id<MTLBuffer>)newBufferWithIOSurface:(IOSurfaceRef)surface
{
    BROADCOMV3D71_OWN_CALL;
    if (surface == NULL) {
        return nil;
    }
    const NSUInteger length = IOSurfaceGetAllocSize(surface);
    CFRetain(surface);
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForLaterWithBytes:IOSurfaceGetBaseAddress(surface) length:length device:self done:^{
        CFRelease(surface);
    }];
    if (memory == nil) {
        CFRelease(surface);
        return nil;
    }
    memory.uncached = BroadcomV3D71SurfaceIsUncached(surface);
    if (memory.gpuAddress == 0) { // now: a buffer has its address from the start
        return nil;
    }
    BroadcomV3D71Buffer *buffer = [[BroadcomV3D71Buffer alloc] initWithDevice:self memory:memory offset:0 length:length
                                                                      options:MTLResourceStorageModeShared heap:nil];
    [buffer isOfSurface:surface];
    return buffer;
}

/// A texture in the program's own bytes, its lines one after the other without a gap
- (id<MTLTexture>)newTextureWithBytesNoCopy:(void *)bytes length:(NSUInteger)length descriptor:(MTLTextureDescriptor *)descriptor
                                deallocator:(void (^)(void *, NSUInteger))deallocator
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryWithBytes:bytes length:length device:self done:deallocator == nil ? nil : ^{
        deallocator(bytes, length);
    }];
    return memory == nil ? nil : [[BroadcomV3D71Texture alloc] initWithDevice:self descriptor:descriptor memory:memory offset:0 bytesPerRow:0 limit:length];
}

/// The same with lines that are so far apart and begin so far in, and nobody to tell when the texture goes: whoever made it keeps
/// the bytes. Core Animation makes the textures of a layer's picture so.
- (id<MTLTexture>)newTiledTextureWithBytesNoCopy:(void *)bytes length:(NSUInteger)length descriptor:(MTLTextureDescriptor *)descriptor
                                          offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Memory *memory = offset < length ? [BroadcomV3D71Memory memoryWithBytes:bytes length:length device:self done:nil] : nil;
    return memory == nil ? nil : [[BroadcomV3D71Texture alloc] initWithDevice:self descriptor:descriptor memory:memory offset:offset bytesPerRow:bytesPerRow limit:length - offset];
}

- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    return [[BroadcomV3D71Texture alloc] initWithDevice:self descriptor:descriptor memory:nil offset:0 bytesPerRow:0 limit:0];
}

- (BOOL)supportsSharedTextureHandles
{
    return YES;
}

- (id<MTLTexture>)newSharedTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    return BroadcomV3D71NewShared(self, descriptor);
}

- (id<MTLTexture>)newSharedTextureWithHandle:(MTLSharedTextureHandle *)handle
{
    BROADCOMV3D71_OWN_CALL;
    return BroadcomV3D71OpenShared(self, handle);
}

- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor iosurface:(IOSurfaceRef)surface plane:(NSUInteger)plane
{
    BROADCOMV3D71_OWN_CALL;
    return [[BroadcomV3D71Texture alloc] initWithDevice:self descriptor:descriptor surface:surface plane:plane];
}

/// A surface with several slices is a cube or an array in one, which the driver does not lay out: its first slice is the surface.
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor iosurface:(IOSurfaceRef)surface plane:(NSUInteger)plane slice:(NSUInteger)slice
{
    if (slice != 0) {
        [self say:[NSString stringWithFormat:@"no texture of slice %lu of a surface", (unsigned long)slice]];
        return nil;
    }
    return [self newTextureWithDescriptor:descriptor iosurface:surface plane:plane];
}

- (id<MTLResidencySet>)newResidencySetWithDescriptor:(MTLResidencySetDescriptor *)descriptor error:(NSError **)error
{
    return [[BroadcomV3D71ResidencySet alloc] initWithDevice:self descriptor:descriptor];
}

- (id<MTLHeap>)newHeapWithDescriptor:(MTLHeapDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    return [[BroadcomV3D71Heap alloc] initWithDevice:self descriptor:descriptor];
}

/// Nil for a list that is not possible here, and the log says why: Metal has no error for it.
- (id<MTLIndirectCommandBuffer>)newIndirectCommandBufferWithDescriptor:(MTLIndirectCommandBufferDescriptor *)descriptor maxCommandCount:(NSUInteger)count
                                                               options:(MTLResourceOptions)options
{
    return [[BroadcomV3D71CommandList alloc] initWithDevice:self descriptor:descriptor count:count options:options];
}

- (MTLSizeAndAlign)heapBufferSizeAndAlignWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    return (MTLSizeAndAlign){(length + kBroadcomV3D71HeapUnit - 1) / kBroadcomV3D71HeapUnit * kBroadcomV3D71HeapUnit, kBroadcomV3D71HeapUnit};
}

- (MTLSizeAndAlign)heapTextureSizeAndAlignWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    const NSUInteger bytes = [BroadcomV3D71Texture bytesForDescriptor:descriptor bytesPerRow:0];
    return (MTLSizeAndAlign){(bytes + kBroadcomV3D71HeapUnit - 1) / kBroadcomV3D71HeapUnit * kBroadcomV3D71HeapUnit, kBroadcomV3D71TextureAlignment};
}

#pragma mark Work

- (id<MTLCommandQueue>)newCommandQueueWithDescriptor:(MTLCommandQueueDescriptor *)descriptor
{
    return [[BroadcomV3D71CommandQueue alloc] initWithDevice:self descriptor:descriptor];
}

/// What a command buffer can say about its failure without Metal's help. Metal's own way to find the encoder that failed needs
/// much of every encoder (it draws and computes on the side); a job of ours says where it failed.
- (MTLCommandBufferErrorOption)getSupportedCommandBufferErrorOptions
{
    return MTLCommandBufferErrorOptionEncoderExecutionStatus;
}

#pragma mark States

- (id<MTLSamplerState>)newSamplerStateWithDescriptor:(MTLSamplerDescriptor *)descriptor
{
    return [[BroadcomV3D71SamplerState alloc] initWithDevice:self samplerDescriptor:descriptor];
}

- (id<MTLDepthStencilState>)newDepthStencilStateWithDescriptor:(MTLDepthStencilDescriptor *)descriptor
{
    return [[BroadcomV3D71DepthStencilState alloc] initWithDevice:self depthStencilDescriptor:descriptor];
}

- (id<MTLFence>)newFence
{
    return [[BroadcomV3D71Fence alloc] initWithDevice:self];
}

/// (Metal's own knows no device. -newSharedEvent stays Metal's: such an event belongs to no device on Apple's GPUs either)
- (id<MTLEvent>)newEvent
{
    return [[BroadcomV3D71Event alloc] initWithDevice:self];
}

/// Nil, as -supportsRasterizationRateMapWithLayerCount: says; and for a program that did not ask, the log has the reason
- (id<MTLRasterizationRateMap>)newRasterizationRateMapWithDescriptor:(MTLRasterizationRateMapDescriptor *)descriptor
{
    [self say:@"no map of the drawing rate: V3D draws all of a picture alike"];
    return nil;
}

#pragma mark What there is not

BOOL BroadcomV3D71IsWindowServer(void)
{
    static dispatch_once_t once;
    static BOOL is;
    dispatch_once(&once, ^{
        is = strcmp(getprogname(), "WindowServer") == 0 || getenv("V3DASWINDOWSERVER") != NULL;
    });
    return is;
}

BOOL BroadcomV3D71Pretends(BroadcomV3D71Device *device)
{
    static dispatch_once_t once;
    static BOOL asked;
    dispatch_once(&once, ^{
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        asked = getenv("V3DPRETEND") != NULL;
        if (!asked && sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0) {
            for (char *rest = arguments, *word; (word = strsep(&rest, " \t")) != NULL;) {
                asked |= strcmp(word, "v3dpretend=1") == 0;
            }
        }
    });
    if (!asked || (device.connection != IO_OBJECT_NULL && (device.info->works & kBroadcomV3D71Works) != 0)) {
        return NO;
    }
    static dispatch_once_t said;
    dispatch_once(&said, ^{
        [device say:@"v3dpretend: jobs that this GPU cannot run are said to be done, and nothing is drawn"];
    });
    return YES;
}

id BroadcomV3D71Lacks(BroadcomV3D71Device *device, NSString *what, NSError **error)
{
    [device say:[@"not written: " stringByAppendingString:what]];
    if (error != NULL) {
        *error = [NSError errorWithDomain:@"BroadcomV3D71" code:1
                                 userInfo:@{NSLocalizedDescriptionKey : [@"The driver does not have " stringByAppendingFormat:@"%@.", what]}];
    }
    return nil;
}

- (id<MTLBinaryArchive>)newBinaryArchiveWithDescriptor:(MTLBinaryArchiveDescriptor *)descriptor error:(NSError **)error
{
    return (id<MTLBinaryArchive>)[[BroadcomV3D71BinaryArchive alloc] initWithDevice:self descriptor:descriptor error:error];
}

// Functions that others call through a pointer, compiled apart. Metal's own way asks -compiler and calls nobody when that has no answer:
// whoever waits for the handler waits for ever. Here they are compiled with the pipeline that they are linked to: there is nothing to do before that.

- (void)compileVisibleFunction:(id)function withDescriptor:(id)descriptor completionHandler:(void (^)(NSError *))handler
{
    NSError *error = nil;
    [self compileVisibleFunction:function withDescriptor:descriptor error:&error];
    if (handler != nil) {
        handler(error);
    }
}

- (void)compileVisibleFunction:(id)function withDescriptor:(id)descriptor error:(NSError **)error
{
    if (!BroadcomV3D71HasFunctionTables()) {
        BroadcomV3D71Lacks(self, @"functions compiled apart", error);
    }
}

- (void)compileVisibleFunction:(id)function withDescriptor:(id)descriptor destinationBinaryArchive:(id)archive error:(NSError **)error
{
    BroadcomV3D71Lacks(self, @"functions compiled apart", error);
}

/// The time, at the ends of an encoder's work, as Apple's GPUs have it; between its draws or dispatches nothing. Metal's base class says YES to some.
- (BOOL)supportsCounterSampling:(MTLCounterSamplingPoint)point
{
    return point == MTLCounterSamplingPointAtStageBoundary;
}

- (NSArray<id<MTLCounterSet>> *)counterSets
{
    return @[BroadcomV3D71TimestampSet()];
}

- (id<MTLCounterSampleBuffer>)newCounterSampleBufferWithDescriptor:(MTLCounterSampleBufferDescriptor *)descriptor error:(NSError **)error
{
    return [[BroadcomV3D71CounterSamples alloc] initWithDevice:self descriptor:descriptor error:error];
}

// Textures of which only some tiles have memory: none, and so no size of a tile

- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)type pixelFormat:(MTLPixelFormat)format sampleCount:(NSUInteger)samples
{
    return MTLSizeMake(0, 0, 0);
}

- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)type pixelFormat:(MTLPixelFormat)format sampleCount:(NSUInteger)samples
                          sparsePageSize:(MTLSparsePageSize)page
{
    return MTLSizeMake(0, 0, 0);
}

- (NSUInteger)sparseTileSizeInBytes
{
    return 0;
}

- (NSUInteger)sparseTileSizeInBytesForSparsePageSize:(MTLSparsePageSize)page
{
    return 0;
}

#pragma mark Clocks

/// The times of command buffers are the CPU's clock's, and so is the GPU's here: nanoseconds, both the same.
- (void)sampleTimestamps:(MTLTimestamp *)cpu gpuTimestamp:(MTLTimestamp *)gpu
{
    *cpu = *gpu = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

- (uint64_t)queryTimestampFrequency
{
    return NSEC_PER_SEC;
}

#pragma mark What the GPU can do

/// Depth24Unorm_Stencil8 is not made: as on Apple's GPUs, Depth32Float_Stencil8 is the depth with a stencil
- (BOOL)isDepth24Stencil8PixelFormatSupported
{
    return NO;
}

/// Whether programs are told that a linear sampler mixes the pixels of 32-bit floats. The texture unit does not (Mesa's v3d says so too),
/// so a program does it itself where such a texture meets such a sampler (compiler/mixing.c), for whoever asks and for whoever does not.
/// V3DFLOATMIXING, for tools: 1 or 0. YES, as pictures and functions come out right with it on a V3D 7.1.10, as far as this driver's tests go.
static const BOOL kMixesWideFloats = YES;

static BOOL mixesWideFloats(void)
{
    static dispatch_once_t once;
    static BOOL mixes;
    dispatch_once(&once, ^{
        const char *set = getenv("V3DFLOATMIXING");
        mixes = set != NULL ? atoi(set) != 0 : kMixesWideFloats;
    });
    return mixes;
}

/// interpolant<> in fragment functions: right on a V3D 7.1.10, all its ways
- (BOOL)supportsPullModelInterpolation
{
    return YES;
}

- (BOOL)supports32BitFloatFiltering
{
    return mixesWideFloats();
}

/// The same question by its older name, which Metal itself asks
- (BOOL)isFloat32FilteringSupported
{
    return mixesWideFloats();
}

/// All of them: the GPU has BC1 to BC3, and the others are unpacked for it (BroadcomV3D71Texture.m)
- (BOOL)supportsBCTextureCompression
{
    return YES;
}

- (BOOL)isBCTextureCompressionSupported
{
    return YES;
}

- (BOOL)supports3DBCTextures
{
    return YES;
}

// Metal's base class answers the questions that follow from the families: NO to ordinary programs, which are told Common1 alone, of
// what this driver does; YES to WindowServer, which is told the Mac's families, of what it does not. Here each has the driver's own
// answer, for all programs the same. tools/calls.m has a table of them, and uses what is YES.

- (BOOL)supportsResourceHeaps
{
    return YES;
}

// What Metal's base class says NO to for any device that does not say otherwise. Its checks for developers (MTL_DEBUG_LAYER=1) then end a
// program that uses it, and SceneKit, VFX and RealityKit's renderer leave ways out.
#define DOES(question) - (BOOL)question { return YES; }
DOES(supportsPlacementHeaps)
DOES(supportsSharedStorageTextures)
DOES(supportsNonPrivateMSAATextures)
DOES(supportsTexture2DMultisampleArray)
DOES(supportsLinearTextureFromSharedBuffer)
DOES(supportsRenderToLinearTextures)
DOES(supportsBufferWithIOSurface)
DOES(supportsTextureSwizzle)
DOES(supportsBGR10A2)
DOES(supportsASTCTextureCompression) // V3D reads the blocks of low range itself
DOES(supportsASTCHDRTextureCompression) // the CPU unpacks these, as it does the later BC formats, and PVRTC: BroadcomV3D71Unpacked.h
DOES(supportsPVRTC)
DOES(supportsMirrorClampToEdgeSamplerMode)
DOES(supportsBlackOrWhiteSamplerBorderColors)
/// A border of any colour. It is there (BroadcomV3D71BorderWords()), but it is untried on a V3D, and Apple's OpenGL, which asks, mixes such a border into the picture itself if it hears
/// NO, which is the answer. V3DBORDER=1: YES
- (BOOL)supportsCustomBorderColor
{
    static dispatch_once_t once;
    static BOOL shown;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DBORDER");
        shown = said != NULL && atoi(said) != 0;
    });
    return shown;
}
- (BOOL)isCustomBorderColorSupported
{
    return self.supportsCustomBorderColor;
}
DOES(supportsSamplerCompareFunction)
DOES(supportsRenderTextureWrites)
DOES(supportsFragmentBufferWrites)
DOES(supportsProgrammableBlending)
DOES(supportsDepthClipMode)
DOES(supportsCombinedMSAAStoreAndResolveAction)
DOES(supportsCountingOcclusionQuery)
DOES(supportsComputeMemoryBarrier) // a job begins when the one before has ended
DOES(supportsPartialRenderMemoryBarrier) // what vertex functions wrote, for the fragments
DOES(supportsRenderPassWithoutRenderTarget)
DOES(supportsDynamicAttributeStride)
DOES(supportsSeparateDepthStencil)
DOES(supportsSharedStorageHeapResources)
DOES(supportsMSAADepthResolveFilter)
DOES(supportsMSAAStencilResolve)
DOES(supportsMSAAStencilResolveFilter)
DOES(isPlacementHeapSupported)
DOES(supportsExtendedVertexFormats)
DOES(supportsConcurrentComputeDispatch) // one after the other
DOES(supportsIndirectStageInRegion)
DOES(supportsMipLevelsSmallerThanBlockSize)
DOES(supportsShaderBarycentricCoordinates) // [[barycentric_coord]]: compiler/fetching.c, the scenes "barycentric"
DOES(areBarycentricCoordsSupported)        // the same by its first name
DOES(isASTCPixelFormatsSupported) // SceneKit's and VFX's name for supportsASTCTextureCompression
DOES(supportsNonPrivateDepthStencilTextures)
DOES(supportsFillTexture) // with a colour, bytes, a depth or a stencil
DOES(supportsPublicXR10Formats) // 552 to 555
// Strides, offsets and buffers that begin 1, 2 or 3 bytes behind a multiple of 4, each number at a multiple of its own size: tools/scenes.m, odd1 to
// odd10. Without it SceneKit and VFX want all at multiples of 4
DOES(supportsUnalignedVertexFetch)
// what functions do: tools/calls.m has a function for each
DOES(supportsArgumentBuffers)
DOES(supportsIndirectTextures) // those in argument buffers
DOES(supportsIndirectWritableTextures)
DOES(supportsArrayOfTextures)
DOES(supportsWritableArrayOfTextures)
DOES(supportsArrayOfSamplers)
DOES(supportsReadWriteTextureCubeArguments)
DOES(supportsReadWriteBufferArguments)
DOES(supportsPacked32TextureBufferWrites)
DOES(supportsSIMDGroup)
DOES(supportsSIMDReduction)
DOES(supportsSIMDShufflesAndBroadcast)
DOES(supportsQuadGroup)
DOES(supportsQuadReduction)
DOES(supportsQuadShufflesAndBroadcast)
DOES(supportsBfloat16Buffers)
DOES(supportsQueryTextureLOD)
DOES(supportsShaderMinLODClamp)
DOES(supportsStencilFeedback) // a fragment function's own stencil
DOES(supportsSRGBwrites)
// what follows the families in Metal's base class, so that WindowServer and other programs would hear two answers of one GPU
DOES(supportsBufferlessClientStorageTexture) // -newTiledTextureWithBytesNoCopy:..., by which Core Animation uploads a layer's picture
DOES(supportsMutableTier1ArgumentBuffers) // an argument buffer is read when its job runs, not when it is set
DOES(supportsTextureOutOfBoundsReads) // 0 comes from there: tools/functions.py, line_beyond_read and line_beyond_2d
DOES(supportsRelaxedTextureViewRequirements) // a view with sRGB's curve or without, of a texture whose usage does not speak of views
DOES(supportsLargeFramebufferConfigs) // eight colours of 128 bits
DOES(supportsInvariantVertexPosition) // with preserveInvariance Metal's compiler asks for exact arithmetic, and Mesa changes nothing of that
DOES(supportsBinaryArchives) // of render and compute pipelines: BroadcomV3D71Archive.h
// Lists of draws and of dispatches, which the processor or a function writes: BroadcomV3D71CommandList.h. A function that writes draws of patches or of mesh
// functions into one is refused with an error when its pipeline is made, as Metal has no question for that alone.
DOES(supportsGFXIndirectCommandBuffers)
DOES(supportsCMPIndirectCommandBuffers)
#undef DOES

// What Metal's base class says YES to for the families above, and what would end in a nil, an error or silence.
#define HAS_NOT(question) - (BOOL)question { return NO; }
HAS_NOT(supportsPipelineLibraries)
HAS_NOT(supportsBinaryLibraries)
HAS_NOT(supportsStatefulDynamicLibraries)
HAS_NOT(supportsForceSeamsOnCubemaps) // the GPU filters across a cube's edges, whatever the sampler says
HAS_NOT(supportsGPUStatistics)
HAS_NOT(supportsPerformanceStateAssertion)
HAS_NOT(supportsRenderMemoryBarrier) // from fragments to fragments: made by cutting the pass in two, which is dear. Apple's own GPUs say NO too
HAS_NOT(supportsOpenCLTextureWriteSwizzles)
HAS_NOT(supportsDepthClipModeClampExtended)
HAS_NOT(supportsHeapAccelerationStructureAllocation)
HAS_NOT(supportsPrimitiveMotionBlur)
// Nobody is known to ask these but Metal's own checks and tools, and nothing shows that a V3D does what they promise. By the family they would be YES.
HAS_NOT(isFixedLinePointFillDepthGradientSupported) // a slope's share of the depth bias, on triangles that are drawn as lines
HAS_NOT(supportsFixedLinePointFillDepthGradient)
HAS_NOT(supportsFloat16InfNanFiltering)
HAS_NOT(supportsFastMathInfNaNPropagation) // fast arithmetic may forget what is infinite or not a number, as Metal lets it
/// Core Animation asks this one, before a CAMetalLayer takes the formats 550 to 555; with NO it raises
/// an exception that says so. The textures work. But a layer's surfaces of the kinds w40a and w30r are for WindowServer to show, which takes them
/// only from a device of Apple2, and with that would take video in formats that there are not here. So a YES would trade the
/// exception for a window that stays empty: tools/glass.m, scene xrsurfaces, with GLASSLIKEOURS=1.
HAS_NOT(supportsExtendedXR10Formats)
// Metal's base class says YES by itself as soon as there are tables of functions: the GPU has no unit for it, and it is the user's to decide
HAS_NOT(supportsRaytracing)
HAS_NOT(supportsRaytracingFromRender)
HAS_NOT(supportsRayTracingBuffersFromTables)
HAS_NOT(supportsRayTracingCurves)
HAS_NOT(supportsRayTracingExtendedVertexFormats)
HAS_NOT(supportsRayTracingGPUTableUpdateBuffers)
HAS_NOT(supportsRayTracingICBs)
HAS_NOT(supportsRayTracingIndirectInstanceAccelerationStructureBuild)
HAS_NOT(supportsRayTracingMultiLevelInstancing)
HAS_NOT(supportsRayTracingPerPrimitiveData)
#undef HAS_NOT

/// NO until V3DC_MESHES is among what the compiler may use (BroadcomV3D71Allowed()): the pipelines are then refused, too
- (BOOL)supportsMeshShaders
{
    return BroadcomV3D71MakesMeshes();
}

/// Lists of the draws of meshes, which the processor makes: BroadcomV3D71CommandList.h
- (BOOL)supportsMeshShadersInICB
{
    return BroadcomV3D71MakesMeshes();
}

- (BOOL)supportsMeshRenderDynamicLibraries
{
    return BroadcomV3D71JoinsLibraries() && BroadcomV3D71MakesMeshes();
}

/// Libraries whose functions those of others call, found by name when a pipeline is made: the compiler joins them then, as it does with linked functions
- (BOOL)supportsDynamicLibraries
{
    return BroadcomV3D71JoinsLibraries();
}

- (BOOL)supportsRenderDynamicLibraries
{
    return BroadcomV3D71JoinsLibraries();
}

/// Metal would have the library compiled here. There is nothing to compile before a pipeline is made; but Metal's object has to have some code for the GPU
- (id<MTLDynamicLibrary>)_newDynamicLibraryWithDescriptor:(id)descriptor computeDescriptor:(id)compute error:(NSError **)error
{
    id<MTLLibrary> library = [descriptor respondsToSelector:@selector(library)] ? ((id (*)(id, SEL))objc_msgSend)(descriptor, @selector(library)) : nil;
    if (library == nil) {
        return [super _newDynamicLibraryWithDescriptor:descriptor computeDescriptor:compute error:error];
    }
    static const char mark[16] = "BroadcomV3D71";
    dispatch_data_t data = dispatch_data_create(mark, sizeof(mark), NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    return (id)[[BroadcomV3D71DynamicLibrary alloc] initWithLibrary:library binaryData:(id)data device:self error:error];
}

- (id<MTLDynamicLibrary>)newDynamicLibraryWithURL:(NSURL *)url options:(NSUInteger)options error:(NSError **)error
{
    return [self validateDynamicLibraryURL:url error:error] ? (id)[[BroadcomV3D71DynamicLibrary alloc] initWithURL:url device:self options:options error:error] : nil;
}

/// Tables of functions: NO until V3DC_FUNCTION_TABLES is among what the compiler may use
- (BOOL)supportsFunctionPointers
{
    return BroadcomV3D71HasFunctionTables();
}

- (BOOL)supportsFunctionPointersFromRender
{
    return BroadcomV3D71HasFunctionTables();
}

- (BOOL)supportsFunctionPointersFromMesh
{
    return NO;
}

- (BOOL)requiresMeshShaderEmulation // Metal's own, for GPUs of another kind
{
    return NO;
}

/// -dispatchThreads:threadsPerThreadgroup: with a grid that is no multiple of the threadgroup
- (BOOL)supportsNonUniformThreadgroupSize
{
    return YES;
}

- (BOOL)supportsIndirectDrawAndDispatch
{
    return YES;
}

- (BOOL)supportsBaseVertexInstanceDrawing
{
    return YES;
}

- (BOOL)supportsTextureCubeArray
{
    return YES;
}

- (BOOL)supportsReadWriteTextureArguments
{
    return YES;
}

/// Tier 1: textures of one channel of 32 bits
- (MTLReadWriteTextureTier)readWriteTextureSupport
{
    return MTLReadWriteTextureTier1;
}

/// NO if the boot arguments say v3dfamilies=0: programs then hear of Common1 alone and of no patches
static BOOL promisesMuch(void)
{
    char arguments[1024] = "";
    size_t size = sizeof(arguments) - 1;
    return sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dfamilies=0") == NULL;
}

/// Whether programs are told that patches are drawn. V3DTESSELLATION, for tools: 1 or 0. (One that does not ask gets its pipelines, and its patches
/// are drawn.)
static BOOL promisesTessellation(void)
{
    static dispatch_once_t once;
    static BOOL promises;
    dispatch_once(&once, ^{
        const char *set = getenv("V3DTESSELLATION");
        promises = set != NULL ? atoi(set) != 0 : promisesMuch();
    });
    return promises;
}

- (BOOL)supportsTessellation
{
    return promisesTessellation();
}

- (BOOL)supportsIndirectTessellation
{
    return promisesTessellation();
}

/// A pass of several layers is drawn once for each (BroadcomV3D71RenderPass.m, -turnToLayer:).
- (BOOL)supportsLayeredRendering
{
    return YES;
}

/// A draw whose vertex function chooses among several viewports is made once for each.
- (BOOL)supportsViewportAndScissorArray
{
    return YES;
}

/// The GPU stores the first sample of a depth as its resolve; the nearest and the farthest the CPU finds after the pass.
- (BOOL)supportsMSAADepthResolve
{
    return YES;
}

/// Whether programs are told the families of the Mac and of Apple's first GPUs, beside Common1. V3DFAMILIES, for tools: 1 or 0.

static BOOL promisesFamilies(void)
{
    static dispatch_once_t once;
    static BOOL promises;
    dispatch_once(&once, ^{
        const char *set = getenv("V3DFAMILIES");
        promises = set != NULL ? atoi(set) != 0 : promisesMuch();
    });
    return promises;
}

/// Whether a place that a method returns to is in this library
static BOOL isIn(const void *caller, const char *library)
{
    Dl_info info;
    const char *name = dladdr(ptrauth_strip(caller, ptrauth_key_return_address), &info) != 0 && info.dli_fname != NULL ? strrchr(info.dli_fname, '/') : NULL;
    return name != NULL && strcmp(name, library) == 0;
}

/// Whether it is Apple's renderer for OpenGL and OpenCL that asks, by the place that a method returns to. It ends its program on a
/// device that is of none of the makers it knows and says NO to Apple7 and Apple5. With a YES it takes nothing of those families for granted that
/// is not here: what it needs beyond the usual it asks one by one.
static BOOL isRenderer(const void *caller)
{
    return isIn(caller, "/AppleMetalOpenGLRenderer");
}

/// Whether it is Metal's layer for checks that asks for Apple6, for itself: it ends a program that makes a residency set on
/// a device that says NO, and there are such sets here (BroadcomV3D71ResidencySet.m). It asks so in one other place, before a texture is filled, where a
/// YES lets a depth through, which is then the command buffer's error. What a program asks under the layer is answered to the program's own place, and
/// not to the layer's: it hears NO.
static BOOL isLayer(const void *caller)
{
    return isIn(caller, "/MetalTools");
}

/// What a program may count on. WindowServer gets what Metal's profile for the Mac says, with which it draws its frames.
/// Core Animation there takes surfaces of the kind b3a8, which small widgets are drawn into, only from a device of Apple3, and nothing
/// else of that family is known to be asked for there but pipelines that draw into such surfaces. With a NO the widgets are empty.
/// Any other program gets Common1; and, where promisesFamilies() says so, what programs ask for before they use Metal at all: ANGLE (WebGL),
/// Dawn and WebKit (WebGPU) and SDL ask for Mac2. Metal Performance Shaders ends the program without Apple1 and Apple2 if it is to write sRGB,
/// and without Apple3 if it is to write ten bits a colour; and by those three Metal's layer for checks knows which formats are resolved.
/// These promise more than this GPU does: pictures of 16384, tessellation, lists of commands, places of samples. Each of those has a question
/// of its own, which this class answers with the truth, and a nil or an error for who has not asked.
- (BOOL)supportsFamily:(MTLGPUFamily)family
{
    if (!BroadcomV3D71IsWindowServer()) {
        const BOOL tiles = family == MTLGPUFamilyApple4 && BroadcomV3D71PromisesTiles();
        const BOOL more = tiles || family == MTLGPUFamilyCommon2 || family == kFamilyMac1 || family == MTLGPUFamilyMac2
            || (family >= MTLGPUFamilyApple1 && family <= MTLGPUFamilyApple3);
        return family == MTLGPUFamilyCommon1 || (more && promisesFamilies()) || (family == MTLGPUFamilyApple7 && isRenderer(__builtin_return_address(0)))
            || (family == MTLGPUFamilyApple6 && isLayer(__builtin_return_address(0)));
    }
    BOOL (*base)(id, SEL, MTLGPUFamily) = (BOOL (*)(id, SEL, MTLGPUFamily))class_getMethodImplementation([_MTLDevice class], _cmd);
    return base(self, @selector(supportsFamily:), family) || (family == MTLGPUFamilyApple3 && isIn(__builtin_return_address(0), "/QuartzCore"));
}

/// Functions of tiles, beside the family that has them. (WindowServer hears nothing of it: it asks for families that have them, and is told NO.)
- (BOOL)supportsTileShaders
{
    return !BroadcomV3D71IsWindowServer() && BroadcomV3D71PromisesTiles();
}

- (BOOL)supportsNonSquareTileShaders
{
    return self.supportsTileShaders;
}

- (BOOL)supportsImageBlocks
{
    return self.supportsTileShaders;
}

- (BOOL)supportsImageBlockSampleCoverageControl
{
    return NO;
}

/// The same question as programs asked it before there were families. Metal's base class turns a set into its family; here each has what it names beside
/// that: the second set of the Mac and all after it have patches, the third of Apple3 too. SceneKit asks for the Mac's five (cube arrays and layers,
/// patches, several viewports and any size of grid, the resolve of a depth), and all of that is here.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (BOOL)supportsFeatureSet:(MTLFeatureSet)set
#pragma clang diagnostic pop
{
    switch ((NSUInteger)set) {
    case 10000: // MTLFeatureSet_macOS_GPUFamily1_v1
        return [self supportsFamily:kFamilyMac1];
    case 10001: // macOS_GPUFamily1_v2
    case 10003: // macOS_GPUFamily1_v3
    case 10004: // macOS_GPUFamily1_v4
        return [self supportsFamily:kFamilyMac1] && promisesTessellation();
    case 10005: // macOS_GPUFamily2_v1
        return [self supportsFamily:MTLGPUFamilyMac2] && promisesTessellation();
    case 0: case 2: case 5: case 8: case 12: // iOS_GPUFamily1_v1 to v5
        return [self supportsFamily:MTLGPUFamilyApple1];
    case 1: case 3: case 6: case 9: case 13: // iOS_GPUFamily2_v1 to v5
        return [self supportsFamily:MTLGPUFamilyApple2];
    case 4: // iOS_GPUFamily3_v1
        return [self supportsFamily:MTLGPUFamilyApple3];
    case 7: case 10: case 14: // iOS_GPUFamily3_v2 to v4
        return [self supportsFamily:MTLGPUFamilyApple3] && promisesTessellation();
    case 11: case 15: // iOS_GPUFamily4_v1 and v2
        return [self supportsFamily:MTLGPUFamilyApple4] && promisesTessellation();
    }
    return NO; // 10002 is the second tier of textures that are read and written; the others are later GPUs', and Apple TV's
}

/// A fragment function may read what is in a colour attachment: the GPU draws a tile at a time in memory of its own, which its
/// programs read as they write it. Core Animation blends so in its general functions, and where this says NO it still asks
/// them to, of a colour that is not a number.
- (BOOL)isFramebufferReadSupported
{
    return YES;
}

/// An attachment that lives in the GPU's memory for a tile alone. Core Animation then keeps the corners of rounded windows in a
/// second one, and draws a screen with five windows in one pass; where this says NO, it ends the pass at every such window, copies
/// what is behind its corners, and loads and stores the whole screen again: eleven passes.
- (BOOL)supportsMemorylessRenderTargets
{
    return YES;
}

/// What the GPU draws into and samples. Core Animation cuts a larger picture into tiles when it knows.
- (NSUInteger)maxTextureWidth2D
{
    return kBroadcomV3D71MostPixels;
}

- (NSUInteger)maxTextureHeight2D
{
    return kBroadcomV3D71MostPixels;
}

- (NSUInteger)maxTextureWidth1D
{
    return kBroadcomV3D71MostPixels;
}

- (NSUInteger)maxTextureDimensionCube
{
    return kBroadcomV3D71MostPixelsOfCube;
}

/// A function names its textures by 32 places at most: there are as many bits for them in what the compiler says of a program.
- (NSUInteger)maxVertexTextures
{
    return 32;
}

- (NSUInteger)maxFragmentTextures
{
    return 32;
}

- (NSUInteger)maxComputeTextures
{
    return 32;
}

/// V3D resolves four samples for a pixel, or one.
- (BOOL)supportsSampleCount:(NSUInteger)count
{
    return count == 1 || count == 2 || count == 4;
}

/// Two samples a pixel are four to the GPU, which has no other passes: a program's first is the GPU's first and third, on the left, its second the
/// other two (compiler/pipeline.h). So their places are not those of Apple's GPUs, and this tells them. Chess takes two where it can, and one else.
- (void)getDefaultSamplePositions:(MTLSamplePosition *)positions count:(NSUInteger)count
{
    if (count == 2) {
        positions[0] = MTLSamplePositionMake(.25f, .375f);
        positions[1] = MTLSamplePositionMake(.75f, .625f);
        return;
    }
    [super getDefaultSamplePositions:positions count:count];
}

/// If and while in a compute encoder, whose conditions the CPU looks at between the jobs
- (BOOL)supportsCommandBufferJump
{
    return YES;
}

/// The GPU has none: a draw is made once for each view
- (BOOL)supportsVertexAmplificationCount:(NSUInteger)count
{
    return count >= 1 && count <= kBroadcomV3D71MostViews;
}

- (NSUInteger)maxVertexAmplificationCount
{
    return kBroadcomV3D71MostViews;
}

/// The same by an older name, which Metal's layer for checks asks
- (NSUInteger)maxVertexAmplificationFactor
{
    return kBroadcomV3D71MostViews;
}

/// None can be set (areProgrammableSamplePositionsSupported): Metal's base class says 8
- (NSUInteger)maxCustomSamplePositions
{
    return 0;
}

/// V3D starts compute work in groups of up to 256 threads.
- (MTLSize)maxThreadsPerThreadgroup
{
    return MTLSizeMake(256, 256, 256);
}

/// All dimensions of a threadgroup together
- (NSUInteger)maxTotalComputeThreadsPerThreadgroup
{
    return 256;
}

/// It is memory like any other here. 32 KiB is what Mac2 promises, 16 KiB Metal's least for any GPU.
- (NSUInteger)maxThreadgroupMemoryLength
{
    return promisesFamilies() && !BroadcomV3D71IsWindowServer() ? 32768 : 16384;
}

- (NSUInteger)maxComputeThreadgroupMemory
{
    return self.maxThreadgroupMemoryLength;
}

/// The GPU's record of a texture has room for an address at a multiple of 64 bytes, and a buffer's elements stay where they are.
- (NSUInteger)minimumTextureBufferAlignmentForPixelFormat:(MTLPixelFormat)format
{
    return 64;
}

/// A texture on a buffer has the buffer's lines as they are, and is sampled from a copy.
- (NSUInteger)minimumLinearTextureAlignmentForPixelFormat:(MTLPixelFormat)format
{
    return 16;
}

// The same by three older names, for all formats together: Metal's base class says 256, and its layer for checks ends a program that goes by the 16 above

- (NSUInteger)linearTextureAlignmentBytes
{
    return 16;
}

- (NSUInteger)deviceLinearTextureAlignmentBytes
{
    return 16;
}

- (NSUInteger)deviceLinearReadOnlyTextureAlignmentBytes
{
    return 16;
}

- (NSUInteger)requiredLinearTextureBytesPerRowForDescriptor:(MTLTextureDescriptor *)descriptor
{
    const NSUInteger multiple = [self minimumLinearTextureAlignmentForPixelFormat:descriptor.pixelFormat];
    const struct BroadcomV3D71Block block = BroadcomV3D71BlockOf(descriptor.pixelFormat); // of a pixel, if it is not compressed
    return ((descriptor.width + block.width - 1) / MAX(block.width, 1u) * block.bytes + multiple - 1) / multiple * multiple;
}

- (BOOL)supportsPlacementSparse
{
    return NO;
}

- (BOOL)supportPriorityBand
{
    return NO;
}

// What the bits of these three mean is not known: none is claimed.

- (NSUInteger)halfFPConfig
{
    return 0;
}

- (NSUInteger)singleFPConfig
{
    return 0;
}

- (NSUInteger)doubleFPConfig
{
    return 0;
}

- (BOOL)metalAssertionsEnabled
{
    return _assertions;
}

- (void)setMetalAssertionsEnabled:(BOOL)enabled
{
    _assertions = enabled;
}

#pragma mark Names

- (NSString *)vendorName
{
    return @"Broadcom";
}

- (NSString *)familyName
{
    return @"VideoCore VII";
}

- (NSString *)productName
{
    return [NSString stringWithFormat:@"V3D 7.1.%u", _info.patch];
}

/// By this name programs find what was compiled for a GPU before: Metal has names for Apple's alone, and "Unknown" for this one
- (MTLArchitecture *)architecture
{
    @synchronized(_guard) {
        if (_architecture == nil) {
            _architecture = [[NSClassFromString(@"MTLArchitecture") alloc] initWithCPUType:kBroadcomV3D71CPUType cpuSubtype:71];
            @try {
                [_architecture setValue:@"v3d71" forKey:@"name"];
            } @catch (NSException *exception) {
                [self say:@"the architecture keeps Metal's name for it"];
            }
        }
        return _architecture;
    }
}

/// What compiled programs are for: Metal keeps them in archives by this, as code for a CPU is kept by the CPU's kind in a file for
/// several. Metal's base class answers nothing, and Metal ends a program that then opens an archive, as WindowServer's renderer
/// does at once. The kind is ours: no archive but one made for this GPU has it, so that Metal finds nothing in the others.
- (id)targetDeviceArchitecture
{
    MTLTargetDeviceArchitecture *architecture = [NSClassFromString(@"MTLTargetDeviceArchitecture") new];
    architecture.cpuType = kBroadcomV3D71CPUType;
    architecture.subType = 71;
    architecture.version = (MTLTargetDeviceArchVersion){.major = 7, .minor = 1, .patch = (uint8_t)_info.patch};
    architecture.driverVersion = kBroadcomV3D71InterfaceVersion;
    return architecture;
}

@end

#pragma clang diagnostic pop
