// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Memory.m
//  BroadcomV3D71MTLDriver
//

#import <sys/sysctl.h>
#import <os/lock.h>
#import <stdatomic.h>
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71OwnMemory.h"
#import "BroadcomV3D71Pace.h"
#import <mach/mach.h>
#import <objc/runtime.h>

void BroadcomV3D71AddProtocols(Class class, const char *const *names, unsigned count)
{
    for (unsigned i = 0; i < count; i++) {
        Protocol *protocol = objc_getProtocol(names[i]);
        if (protocol != nil) {
            class_addProtocol(class, protocol);
        }
    }
}

static BOOL protocolHas(Protocol *protocol, SEL selector, const char **types)
{
    for (int required = 1; required >= 0; required--) {
        const struct objc_method_description d = protocol_getMethodDescription(protocol, selector, required != 0, YES);
        if (d.name != NULL) {
            *types = d.types;
            return YES;
        }
    }
    return NO;
}

static BOOL startsWithOneOf(const char *name, const char *const *starts, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        if (strncmp(name, starts[i], strlen(starts[i])) == 0) {
            return YES;
        }
    }
    return NO;
}

/// Whether a call by that name is work for a command buffer, whose absence shows in what the program gets from it. `quietly`: WindowServer
/// is not told of it
static BOOL asksForWork(SEL selector, BOOL *quietly)
{
    static const char *const starts[] = {"draw", "dispatch", "copy", "fill", "generate", "resolve", "execute", "build", "refit", "write"};
    // what is encoded that is no command of the GPU's (events, jumps), samples of counters, and what changes the draws or attachments
    static const char *const more[] = {
        "encode", "sample", "setColorResolveTexture", "setDepthResolveTexture", "setStencilResolveTexture",
    };
    // hints and statistics, without which all is as it would be
    static const char *const hints[] = {"encodeCacheHint", "encodeDashboard"};
    const char *name = sel_getName(selector);
    *quietly = NO;
    if (startsWithOneOf(name, starts, sizeof(starts) / sizeof(starts[0])) || strstr(name, "CommandEncoder") != NULL) {
        return YES;
    }
    *quietly = YES;
    return startsWithOneOf(name, more, sizeof(more) / sizeof(more[0])) && !startsWithOneOf(name, hints, sizeof(hints) / sizeof(hints[0]));
}

/// `object` did nothing where it was asked for `selector`: if that is work, the command buffer that it is or encodes for says so
static void tellCommandBuffer(id object, SEL selector)
{
    BOOL quietly;
    if (!asksForWork(selector, &quietly) || (quietly && BroadcomV3D71IsWindowServer())) {
        return;
    }
    id buffer = [object isKindOfClass:[_MTLCommandEncoder class]] ? [(_MTLCommandEncoder *)object commandBuffer] : object;
    if ([buffer isKindOfClass:[BroadcomV3D71CommandBuffer class]]) {
        NSString *why = [NSString stringWithFormat:@"The driver does not have %s of %s.", sel_getName(selector), object_getClassName(object)];
        buffer == object ? [(BroadcomV3D71CommandBuffer *)buffer lacksEncoder:why] : [(BroadcomV3D71CommandBuffer *)buffer lacks:why];
    }
}

/// Whose log is the object's, or nil
static BroadcomV3D71Device *deviceOf(id object)
{
    id device = [object isKindOfClass:[BroadcomV3D71Device class]] ? object : [object respondsToSelector:@selector(device)] ? [object device] : nil;
    return [device isKindOfClass:[BroadcomV3D71Device class]] ? device : nil;
}

BOOL BroadcomV3D71AnswerNothing(Class class, SEL selector, const char *const *names, unsigned count)
{
    const char *types = NULL;
    BOOL found = NO;
    for (unsigned i = 0; i < count && !found; i++) {
        Protocol *protocol = objc_getProtocol(names[i]);
        found = protocol != nil && protocolHas(protocol, selector, &types);
    }
    // A method that returns a structure in memory would leave that memory as it was: none of those is answered here.
    if (!found || types == NULL || types[0] == '{') {
        return NO;
    }
    __block struct BroadcomV3D71Said said = {0}; // (counted here: a program may call it for each draw)
    // The arguments are not looked at, whatever they are: the block's own are the receiver and nothing else.
    IMP nothing = imp_implementationWithBlock(^void *(id object) {
        const uint64_t time = BroadcomV3D71SaidNow(&said, BroadcomV3D71Second());
        if (time != 0) {
            [deviceOf(object) say:[NSString stringWithFormat:@"not written: %s of %s", sel_getName(selector), class_getName(class)] time:time];
        }
        tellCommandBuffer(object, selector);
        return NULL;
    });
    return class_addMethod(class, selector, nothing, types);
}

static void sayNotWritten(id object, SEL selector)
{
    [deviceOf(object) say:[NSString stringWithFormat:@"not written: %s of %s", sel_getName(selector), object_getClassName(object)]];
}

/// -doesNotRecognizeSelector: of our classes. It has a result, which NSObject's has not: a method of Metal's base classes that only
/// refuses ends with this call, and what this leaves in the register for results is then what the program gets from that method.
static void *refused(id object, SEL command, SEL selector)
{
    // The runtime calls this too, for what no class and no protocol of the object has. There is no way back from there.
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    const char *types = method != NULL ? method_getTypeEncoding(method) : NULL;
    if (types != NULL && strchr("{(dfD", types[0]) == NULL) {
        sayNotWritten(object, selector);
        tellCommandBuffer(object, selector);
        return NULL;
    }
    [deviceOf(object) say:[NSString stringWithFormat:@"no method %s of %s", sel_getName(selector), object_getClassName(object)]];
    ((void (*)(id, SEL, SEL))class_getMethodImplementation([NSObject class], command))(object, command, selector);
    return NULL;
}

/// How a method that is not written would look, if one of the class's protocols has it and it can be answered. NULL otherwise.
static const char *typesOfMissing(Class class, SEL selector)
{
    const char *types = NULL;
    for (; class != Nil && types == NULL; class = class_getSuperclass(class)) {
        unsigned count = 0;
        Protocol *__unsafe_unretained *protocols = class_copyProtocolList(class, &count);
        for (unsigned i = 0; i < count && types == NULL; i++) {
            if (!protocolHas(protocols[i], selector, &types)) {
                types = NULL;
            }
        }
        free(protocols);
    }
    // whoever hands over a block waits until it is called
    const char *name = sel_getName(selector), *last = "ompletionHandler:";
    const size_t length = strlen(name), tail = strlen(last);
    return types == NULL || strchr("{(dfD", types[0]) != NULL || (length >= tail && strcmp(name + length - tail, last) == 0) ? NULL : types;
}

static NSMethodSignature *signatureOf(id object, SEL command, SEL selector)
{
    NSMethodSignature *signature =
        ((NSMethodSignature * (*)(id, SEL, SEL))class_getMethodImplementation([NSObject class], command))(object, command, selector);
    if (signature == nil) {
        const char *types = typesOfMissing(object_getClass(object), selector);
        signature = types != NULL ? [NSMethodSignature signatureWithObjCTypes:types] : nil;
    }
    return signature;
}

static void forwarded(id object, SEL command, NSInvocation *invocation)
{
    const SEL selector = invocation.selector;
    sayNotWritten(object, selector);
    NSMethodSignature *signature = invocation.methodSignature;
    // the place for an error is the last argument
    const NSUInteger arguments = signature.numberOfArguments;
    const char *name = sel_getName(selector);
    const size_t length = strlen(name);
    NSError *__autoreleasing *error = NULL;
    if (length > 6 && strcmp(name + length - 6, "error:") == 0 && arguments > 2 && strcmp([signature getArgumentTypeAtIndex:arguments - 1], "^@") == 0) {
        [invocation getArgument:&error atIndex:(NSInteger)arguments - 1];
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"BroadcomV3D71" code:1
                                     userInfo:@{NSLocalizedDescriptionKey : [NSString stringWithFormat:@"The driver does not have %s.", name]}];
        }
    }
    if (signature.methodReturnLength != 0) {
        uint64_t nothing[2] = {0};
        [invocation setReturnValue:nothing];
    }
}

void BroadcomV3D71AnswerMissing(Class class)
{
    class_replaceMethod(class, @selector(doesNotRecognizeSelector:), (IMP)refused, "v@::");
    class_replaceMethod(class, @selector(methodSignatureForSelector:), (IMP)signatureOf, "@@::");
    class_replaceMethod(class, @selector(forwardInvocation:), (IMP)forwarded, "v@:@");
}

/// Without a kext no GPU has the memory, and no job runs. It still gets an address that no other memory of the program has, as the
/// kext would give one, so that what a job would tell the GPU can be written and read by tools on a Mac. After 3 GiB they start again, and
/// may then be another memory's too; but none has a part of its memory beyond the 4 GiB that an address of 32 bits reaches.
static uint64_t pretendedAddress(uint64_t bytes)
{
    // V3DBASE: where they start, for tools/gpu-linux.py, which puts a job's memory at the same addresses on a Pi's Linux
    static _Atomic uint64_t next;
    static uint64_t first;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *base = getenv("V3DBASE");
        next = first = base != NULL ? strtoull(base, NULL, 0) : 0x40000000;
    });
    uint64_t at = atomic_load(&next), address;
    do {
        address = at + bytes <= 1ull << 32 ? at : first;
    } while (!atomic_compare_exchange_weak(&next, &at, address + bytes));
    return address;
}

/// The kext's memory (without a kext the program's own), with its place in this program and for the GPU
struct Piece {
    uint64_t handle, address;
    mach_vm_address_t map;
    mach_vm_size_t mapped;
    uint64_t since; // when it was put into the pool
    BOOL programs;  // from a buffer or texture of the program's, and not from a job
    BOOL own;       // made here and not by the kext, which only holds it: BroadcomV3D71OwnMemory.h
    BOOL cached;    // the CPU caches it: -memoryForPictureWithLength:
};

static void freePiece(io_connect_t connection, const struct Piece *piece)
{
    const uint64_t began = piece->handle != 0 ? BroadcomV3D71PaceGiving() : 0;
    if (piece->handle == 0 && piece->mapped != 0) {
        mach_vm_deallocate(mach_task_self(), piece->map, piece->mapped);
    } else if (piece->map != 0 && !piece->own) {
        IOConnectUnmapMemory64(connection, (uint32_t)piece->handle, mach_task_self(), piece->map);
    }
    if (piece->handle != 0) {
        IOConnectCallScalarMethod(connection, kBroadcomV3D71FreeBuffer, &piece->handle, 1, NULL, NULL);
    }
    BroadcomV3D71PaceGave(began);
    if (piece->own && piece->handle != 0) { // a job that runs may go on using it: the kext holds the pages
        mach_vm_deallocate(mach_task_self(), piece->map, piece->mapped);
    }
}

/// What waits for the next job. One picture of Core Animation's can be 20 passes, and all of them give their memory back at the end of its
/// command buffer: about 60 pieces, 540 KB for each pass's tile lists. What does not fit here is made anew for the next picture, zeroed,
/// mapped and unmapped by the kernel: with 48 pieces that takes a tenth of a core at the login window. After a rest nothing waits.
/// What a program's own buffers and textures leave has only the room that jobs do not need: some programs let go of hundreds for each picture.
enum : uint64_t { kMostPieces = 256, kMostPooled = 64ull << 20, kPooledFor = 5000000000 };
/// Larger pieces than kLarge are the copies of photos, which a program makes and lets go of one after the other: 27 ms for the zeros of 87 MB, each time. They
/// have a room of their own, a 32nd of the machine's memory and 256 MB at most, and go as the others do.
enum : uint64_t { kLarge = kMostPooled / 2, kMostLarge = 256ull << 20 };
static uint64_t roomForLarge(void)
{
    return MIN((uint64_t)NSProcessInfo.processInfo.physicalMemory / 32, (uint64_t)kMostLarge);
}
/// But WindowServer keeps this much, the passes of one picture: else the first picture after each rest has all of it made anew
enum : uint64_t { kStays = 16ull << 20 };

extern uint32_t IOSurfaceGetCacheMode(IOSurfaceRef surface); // the kIOMap...Cache that the surface was made with

BOOL BroadcomV3D71SurfaceIsUncached(IOSurfaceRef surface)
{
    const uint32_t mode = IOSurfaceGetCacheMode(surface) & kIOMapCacheMask;
    const BOOL uncached = mode == kIOMapWriteCombineCache || mode == kIOMapInhibitCache;
    BroadcomV3D71PerfMapped(surface, uncached);
    return uncached;
}

@implementation BroadcomV3D71Pool {
    os_unfair_lock _lock;
    io_connect_t _connection;
    struct Piece _pieces[kMostPieces]; // the oldest first
    unsigned _count;
    NSUInteger _bytes, _large, _reused, _made; // `_large`: of the pieces beyond kLarge, which `_bytes` does not count
    BOOL _looks;                       // a look for what waits for too long is to come
}

- (instancetype)initWithConnection:(io_connect_t)connection
{
    self = [super init];
    if (self != nil) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _connection = connection;
    }
    return self;
}

/// The smallest piece of `length` bytes or up to a quarter more, of the program's own memory or of the kext's. NO: none
- (BOOL)take:(struct Piece *)piece length:(NSUInteger)length own:(BOOL)own cached:(BOOL)cached
{
    os_unfair_lock_lock(&_lock);
    unsigned best = _count;
    for (unsigned k = 0; k < _count; k++) {
        if (_pieces[k].own == own && _pieces[k].cached == cached && _pieces[k].mapped >= length && _pieces[k].mapped <= round_page(length) + length / 4 && (best == _count || _pieces[k].mapped <= _pieces[best].mapped)) {
            best = k; // of equal ones the last put here, which the caches know best
        }
    }
    const BOOL found = best != _count;
    if (found) {
        *piece = _pieces[best];
        [self remove:best];
        _reused++;
    } else {
        _made++;
    }
    os_unfair_lock_unlock(&_lock);
    return found;
}

/// With the lock held
- (void)remove:(unsigned)k
{
    *(_pieces[k].mapped > kLarge ? &_large : &_bytes) -= _pieces[k].mapped;
    _count--;
    memmove(&_pieces[k], &_pieces[k + 1], (_count - k) * sizeof(_pieces[0]));
}

- (void)put:(struct Piece)piece
{
    struct Piece old[kMostPieces + 1];
    unsigned freed = 0;
    piece.since = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_lock);
    if (piece.mapped > kLarge) {
        const uint64_t most = _keepsLarge ? roomForLarge() : 0;
        for (unsigned k = 0; k < _count;) { // the oldest go first
            if (_pieces[k].mapped > kLarge && _large + piece.mapped > most) {
                old[freed++] = _pieces[k];
                [self remove:k];
            } else {
                k++;
            }
        }
        if (_large + piece.mapped <= most && _count < kMostPieces) {
            _pieces[_count++] = piece;
            _large += piece.mapped;
        } else {
            old[freed++] = piece;
        }
    } else {
        BOOL room = YES;
        while (room && (_count == kMostPieces || (_bytes != 0 && _bytes + piece.mapped > kMostPooled))) {
            unsigned k = 0; // the oldest that was a program's; for a job's piece also the oldest of all
            while (k < _count && !_pieces[k].programs) {
                k++;
            }
            room = k < _count || !piece.programs;
            if (room) {
                for (k = k < _count ? k : 0; _pieces[k].mapped > kLarge && k + 1 < _count && _count != kMostPieces;) {
                    k++; // (the large ones make no room here)
                }
                old[freed++] = _pieces[k];
                [self remove:k];
            }
        }
        if (room) {
            _pieces[_count++] = piece;
            _bytes += piece.mapped;
        } else {
            old[freed++] = piece;
        }
    }
    const BOOL look = _count != 0 && !_looks;
    _looks = _looks || look;
    os_unfair_lock_unlock(&_lock);
    for (unsigned k = 0; k < freed; k++) {
        freePiece(_connection, &old[k]);
    }
    if (look) {
        [self lookLater];
    }
}

/// What nobody took for five seconds goes back: a program that draws nothing now holds nothing
- (void)lookLater
{
    __weak BroadcomV3D71Pool *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)kPooledFor), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weak dropOlderThan:kPooledFor / 2 fromLook:YES];
    });
}

- (void)dropOlderThan:(uint64_t)nanoseconds fromLook:(BOOL)look
{
    [self dropOlderThan:nanoseconds keeping:look && BroadcomV3D71IsWindowServer() ? kStays : 0 fromLook:look];
}

- (void)dropOlderThan:(uint64_t)nanoseconds keeping:(NSUInteger)stays fromLook:(BOOL)look
{
    struct Piece old[kMostPieces];
    unsigned freed = 0;
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_lock);
    for (unsigned k = 0; k < _count && now - _pieces[k].since >= nanoseconds;) { // the oldest first
        if (_pieces[k].mapped > kLarge || _bytes > stays) {
            old[freed++] = _pieces[k];
            [self remove:k];
        } else {
            k++;
        }
    }
    const BOOL again = look && (_bytes > stays || _large != 0);
    if (look) {
        _looks = again;
    }
    os_unfair_lock_unlock(&_lock);
    for (unsigned k = 0; k < freed; k++) {
        freePiece(_connection, &old[k]);
    }
    if (again) {
        [self lookLater];
    }
}

- (void)empty
{
    [self dropOlderThan:0 fromLook:NO];
}

- (void)emptyAsAtRest
{
    [self dropOlderThan:0 keeping:BroadcomV3D71IsWindowServer() ? kStays : 0 fromLook:NO];
}

- (NSUInteger)bytes
{
    os_unfair_lock_lock(&_lock);
    const NSUInteger bytes = _bytes + _large;
    os_unfair_lock_unlock(&_lock);
    return bytes;
}

- (NSUInteger)reused
{
    return _reused;
}

- (NSUInteger)made
{
    return _made;
}

- (void)dealloc
{
    [self empty];
}

@end

@implementation BroadcomV3D71Memory {
    BroadcomV3D71Device *_device;
    uint64_t _handle;        // the kext's, or 0
    mach_vm_address_t _map;  // of the kext's memory in this program, with its size
    mach_vm_size_t _mapped;
    void (^_done)(void);
    BroadcomV3D71Pool *_pool; // where it goes when this object goes
    BOOL _programs;          // whether that is after a buffer or texture of the program's
    BOOL _own;               // made here and not by the kext
    _Atomic BOOL _handed;    // to another program, which it counts for: nobody else gets it
    BOOL _wrapped;           // the program's own memory, which the kext holds in place
    BOOL _later;             // which it does when somebody asks for its address
    _Atomic BOOL _promised;  // new memory that nobody has asked for yet: `_length` bytes, and nothing else is there
    mach_vm_address_t _alias; // the program's pages once more, for this driver alone, or 0
    mach_vm_size_t _aliased;
    mach_vm_address_t _apart; // for tools: what the CPU has instead of `_map` (cachesPictures()), or 0
    os_unfair_lock _laterLock;
    // Of memory that is mapped when somebody asks for its address, with that lock: whether somebody has who may keep it, so that it stays; how many passes that copy it have it now; and when the last of those was
    // done. (Only of such passes is it known when they are through with it)
    BOOL _others;
    uint32_t _copying;
    uint64_t _copied;
}

/// What this thread has a pass copy, which asks for its address and does not keep it: -beginsCopying
static _Thread_local __unsafe_unretained BroadcomV3D71Memory *gCopying;

@synthesize gpuAddress = _gpuAddress, contents = _contents;

/// The kext gives no more: said with what this program has, which is another each time. So it is counted here, whatever was asked for
static void sayNoMemory(BroadcomV3D71Device *device, NSString *what, NSUInteger length, kern_return_t result)
{
    static struct BroadcomV3D71Said said;
    const uint64_t time = BroadcomV3D71SaidNow(&said, BroadcomV3D71Second());
    if (time != 0) {
        [device say:[NSString stringWithFormat:@"%@ of %lu bytes: 0x%x; this program has %lu MB of the kext's memory, %lu MB that waits for "
                                               @"jobs, and %lu MB of its own mapped for the GPU", what, (unsigned long)length, result,
                                               (unsigned long)device.currentAllocatedSize >> 20, (unsigned long)device.pool.bytes >> 20,
                                               (unsigned long)device.wrappedBytes >> 20] time:time];
    }
}

static BOOL isShortage(kern_return_t result)
{
    return result == kIOReturnNoSpace || result == kIOReturnNoMemory || result == kIOReturnNoResources;
}

/// One of the kext's calls that take addresses and one of its handles: when there are none, the memory that waits for jobs goes back, and copies of textures that wait to be sampled again are given up,
/// first those that have not been for a second, then all
static kern_return_t callForAddresses(BroadcomV3D71Device *device, uint32_t selector, const uint64_t *in, uint32_t inputs, uint64_t out[3])
{
    kern_return_t result = KERN_FAILURE;
    for (int attempt = 0; attempt < 3; attempt++) {
        uint32_t outputs = 3;
        result = IOConnectCallScalarMethod(device.connection, selector, in, inputs, out, &outputs);
        if (!isShortage(result) || attempt == 2) {
            break;
        }
        [device dropCopiesUnusedFor:attempt == 0 ? 1000000000 : 0];
        [device.surfaces empty]; // those that wait
        [device.pool empty]; // after them: what they had is there now
    }
    return result;
}

/// Maps the program's pages a second time. An Apple GPU reads the pages that it was given, and programs count on it: Core Animation gives
/// the bytes of a layer's picture back while there is still a texture over them. By their address the driver would copy whatever is
/// there by that time.
- (void)alias
{
    const mach_vm_address_t first = trunc_page((mach_vm_address_t)_contents);
    const mach_vm_size_t bytes = round_page((mach_vm_address_t)_contents + _length) - first;
    vm_prot_t now = VM_PROT_NONE, most = VM_PROT_NONE;
    mach_vm_address_t alias = 0;
    const kern_return_t result = mach_vm_remap(mach_task_self(), &alias, bytes, 0, VM_FLAGS_ANYWHERE, mach_task_self(), first, NO, &now, &most, VM_INHERIT_NONE);
    if (result == KERN_SUCCESS && (now & VM_PROT_READ) != 0) {
        _alias = alias;
        _aliased = bytes;
        return;
    }
    if (result == KERN_SUCCESS) {
        mach_vm_deallocate(mach_task_self(), alias, bytes);
    }
    // then by the program's address, as long as that holds
    [_device say:[NSString stringWithFormat:@"the program's memory of %lu bytes does not map a second time: 0x%x", (unsigned long)_length, result]];
}

/// Has the kext hold the program's memory in place for the GPU. NO, and the log says why, if it does not.
- (BOOL)wrap
{
    if (_device.connection != IO_OBJECT_NULL) {
        const uint64_t in[2] = {(uint64_t)self.bytes, _length};
        uint64_t out[3] = {0, 0, 0};
        const kern_return_t result = callForAddresses(_device, kBroadcomV3D71WrapMemory, in, 2, out);
        if (result != KERN_SUCCESS) {
            sayNoMemory(_device, @"the kext does not take the program's memory", _length, result);
            return NO;
        }
        _handle = out[0];
        _gpuAddress = out[1];
        [_device wrapped:(int64_t)_length];
    } else {
        _gpuAddress = pretendedAddress(round_page(_length + ((uintptr_t)_contents & PAGE_MASK))) + ((uintptr_t)_contents & PAGE_MASK);
    }
    return YES;
}

- (uint64_t)gpuAddress
{
    [self keepPromise];
    if (!_later) {
        return _gpuAddress;
    }
    os_unfair_lock_lock(&_laterLock);
    if (_gpuAddress == 0) {
        [self wrap];
    }
    const uint64_t address = _gpuAddress;
    _others = _others || gCopying != self;
    os_unfair_lock_unlock(&_laterLock);
    return address;
}

- (uint64_t)beginsCopying
{
    if (!_later) {
        return self.gpuAddress;
    }
    os_unfair_lock_lock(&_laterLock);
    if (_gpuAddress == 0) {
        [self wrap];
    }
    const uint64_t address = _gpuAddress;
    _copying += address != 0;
    os_unfair_lock_unlock(&_laterLock);
    gCopying = address != 0 ? self : nil;
    return address;
}

- (void)endsCopying
{
    if (!_later) {
        return;
    }
    gCopying = nil;
    os_unfair_lock_lock(&_laterLock);
    _copying--;
    _copied = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_unlock(&_laterLock);
}

/// With _laterLock: whether nobody but copying passes ever had the address, and none has it now
- (BOOL)isIdle
{
    return _gpuAddress != 0 && !_others && _copying == 0;
}

- (uint64_t)idleSince
{
    if (!_later) {
        return 0;
    }
    os_unfair_lock_lock(&_laterLock);
    const uint64_t since = [self isIdle] ? _copied : 0;
    os_unfair_lock_unlock(&_laterLock);
    return since;
}

- (BOOL)givesAddressBack
{
    if (!_later) {
        return NO;
    }
    struct Piece piece = {0};
    os_unfair_lock_lock(&_laterLock);
    const BOOL can = [self isIdle];
    if (can) {
        piece.handle = _handle;
        _handle = _gpuAddress = 0;
    }
    os_unfair_lock_unlock(&_laterLock);
    if (piece.handle != 0) {
        freePiece(_device.connection, &piece);
        [_device wrapped:-(int64_t)_length];
    }
    return can;
}

- (BOOL)mapped
{
    if (!_later) {
        return _gpuAddress != 0;
    }
    os_unfair_lock_lock(&_laterLock);
    const BOOL mapped = _gpuAddress != 0;
    os_unfair_lock_unlock(&_laterLock);
    return mapped;
}

- (BOOL)programs
{
    return _wrapped;
}

- (BOOL)putOff
{
    return atomic_load_explicit(&_promised, memory_order_acquire);
}

/// Memory that was put off is made now. Without the lock: where memory is short, copies of textures are given up first, and that may ask for the rows of the texture whose
/// memory this is, on this thread. Whoever comes second gives his back.
- (void)keepPromise
{
    if (!atomic_load_explicit(&_promised, memory_order_acquire)) {
        return;
    }
    struct Piece piece = {.own = YES};
    const NSUInteger length = _length - 4; // mappedFor() of which is `_length` again
    if (_device.connection == IO_OBJECT_NULL || [self makeOwn:length piece:&piece] != KERN_SUCCESS) {
        // Without a kext, or there is none, and the log says so. The program's own calls still need bytes; the GPU's jobs are refused then, as they have no address
        piece = (struct Piece){.mapped = _length, .own = YES};
        if (mach_vm_allocate(mach_task_self(), &piece.map, piece.mapped, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
            abort(); // no addresses in this program: what the caller does next would write at 0
        }
        piece.address = _device.connection == IO_OBJECT_NULL ? pretendedAddress(piece.mapped) : 0;
    }
    os_unfair_lock_lock(&_laterLock);
    const BOOL mine = atomic_load(&_promised);
    if (mine) {
        _handle = piece.handle;
        _gpuAddress = piece.address;
        _map = piece.map;
        _mapped = piece.mapped;
        _own = _device.connection != IO_OBJECT_NULL;
        _contents = (void *)_map;
        atomic_store_explicit(&_promised, NO, memory_order_release);
    }
    os_unfair_lock_unlock(&_laterLock);
    if (!mine) {
        freePiece(_device.connection, &piece);
    }
}

- (void *)contents
{
    [self keepPromise];
    return _contents;
}

- (uint8_t *)bytes
{
    [self keepPromise];
    return _alias != 0 ? (uint8_t *)_alias + ((uintptr_t)_contents & PAGE_MASK) : _contents;
}

- (uint32_t)handle
{
    [self keepPromise];
    return (uint32_t)_handle;
}

- (void)syncWritten:(BOOL)written
{
    if (_wrapped && _handle != 0 && !_uncached && _device.info->interfaceVersion >= 4) {
        const uint64_t in[2] = {_handle, written ? kBroadcomV3D71SyncFlush : kBroadcomV3D71SyncStore};
        IOConnectCallScalarMethod(_device.connection, kBroadcomV3D71Sync, in, 2, NULL, NULL);
    }
}

- (BOOL)holds:(uint64_t)address
{
    return _gpuAddress != 0 && address >= _gpuAddress && address - _gpuAddress < _length;
}

- (void)syncWritten:(BOOL)written from:(uint64_t)first to:(uint64_t)end
{
    if (!_wrapped || _handle == 0 || _uncached || (_device.info->works & kBroadcomV3D71SyncsParts) == 0 || ![self holds:first] || end <= first) {
        [self syncWritten:written];
        return;
    }
    // The kext counts from the beginning of the page in which `_contents` is, and what it holds ends with a page. (The last line of a picture may be told longer than its memory is)
    const uint64_t inside = (uintptr_t)_contents & PAGE_MASK, held = round_page(inside + _length), at = inside + (first - _gpuAddress);
    const uint64_t in[4] = {_handle, written ? kBroadcomV3D71SyncFlush : kBroadcomV3D71SyncStore, at, MIN(end - first, held - at)};
    IOConnectCallScalarMethod(_device.connection, kBroadcomV3D71Sync, in, 4, NULL, NULL);
}

/// Whether buffers and textures are made of the program's own memory
static BOOL makesOwn(BroadcomV3D71Device *device)
{
    return device.connection != IO_OBJECT_NULL && (device.info->works & kBroadcomV3D71TakesOwnMemory) != 0;
}

- (uint64_t)gpuEnd
{
    return _wrapped || _mapped == 0 ? 0 : _gpuAddress + _mapped;
}

/// The bytes of whole pages for `length` of them, with a word behind a large buffer's end: a kernel that reads bytes as words may read one more than it needs (v3dc_ahead.behind)
static mach_vm_size_t mappedFor(NSUInteger length)
{
    enum { kSpareFrom = 256 << 10 }; // a page more is a sixteenth at most
    return round_page(length + (length >= kSpareFrom ? 4 : 0));
}

/// New memory of this program's that the kext holds for the GPU. After an error nothing is left of the attempt.
- (kern_return_t)makeOwn:(NSUInteger)length piece:(struct Piece *)piece
{
    const mach_vm_size_t bytes = mappedFor(length);
    const mach_vm_address_t at = BroadcomV3D71MakeOwnMemory(bytes);
    if (at == 0) {
        return kIOReturnUnsupported;
    }
    const uint64_t in[2] = {bytes, at};
    uint64_t out[3] = {0, 0, 0};
    const kern_return_t result = callForAddresses(_device, kBroadcomV3D71CreateBuffer, in, 2, out);
    if (result != KERN_SUCCESS) {
        sayNoMemory(_device, @"the kext does not take new memory of this program", length, result);
        mach_vm_deallocate(mach_task_self(), at, bytes);
        return result;
    }
    *piece = (struct Piece){.handle = out[0], .address = out[1], .map = at, .mapped = bytes, .own = YES};
    return KERN_SUCCESS;
}

- (kern_return_t)makeOwn:(NSUInteger)length
{
    struct Piece piece;
    const kern_return_t result = [self makeOwn:length piece:&piece];
    if (result == KERN_SUCCESS) {
        _handle = piece.handle;
        _gpuAddress = piece.address;
        _map = piece.map;
        _mapped = piece.mapped;
        _own = YES;
    }
    return result;
}

- (kern_return_t)handOnTo:(task_id_token_t)token
{
    if (!MACH_PORT_VALID(token)) {
        return kIOReturnBadArgument;
    }
    [self keepPromise];
    if (!_own) {
        // Memory of the kext's counts for no program, and the program's own is not the driver's to give. Whoever asks takes a refusal for a fault of his.
        [_device say:[NSString stringWithFormat:@"%lu bytes of %@ are to count for another program: they stay as they are", (unsigned long)_length,
                                                _wrapped ? @"the program's memory" : @"the kext's memory"]];
        return KERN_SUCCESS;
    }
    // before: it may be another program's as soon as the kernel has the call. If it refuses, one piece is made anew, no more
    _handed = YES;
    return BroadcomV3D71HandOnOwnMemory(_map, _mapped, token);
}

+ (instancetype)memoryWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device
{
    return [self memoryWithLength:length own:NO device:device];
}

/// New memory of this program's: where makesOwn() says so
+ (instancetype)ownMemoryWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device
{
    return [self memoryWithLength:length own:YES device:device];
}

+ (instancetype)memoryWithLength:(NSUInteger)length own:(BOOL)own device:(BroadcomV3D71Device *)device
{
    BroadcomV3D71Memory *memory = [self new];
    memory->_device = device;
    if (length == 0 || length > kBroadcomV3D71BufferLimit) {
        return nil;
    }
    const kern_return_t made = own ? [memory makeOwn:length] : kIOReturnUnsupported;
    if (isShortage(made)) {
        return nil; // the kext's would come from the same
    }
    if (device.connection == IO_OBJECT_NULL) {
        memory->_mapped = mappedFor(length);
        if (mach_vm_allocate(mach_task_self(), &memory->_map, memory->_mapped, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
            memory->_mapped = 0;
            return nil;
        }
        memory->_gpuAddress = pretendedAddress(memory->_mapped);
    } else if (made != KERN_SUCCESS) {
        const uint64_t in = length;
        uint64_t out[3] = {0, 0, 0};
        kern_return_t result = callForAddresses(device, kBroadcomV3D71CreateBuffer, &in, 1, out);
        if (result != KERN_SUCCESS) {
            sayNoMemory(device, @"no memory from the kext", length, result);
            return nil;
        }
        memory->_handle = out[0];
        memory->_gpuAddress = out[1];
        result = IOConnectMapMemory64(device.connection, (uint32_t)out[0], mach_task_self(), &memory->_map, &memory->_mapped, kIOMapAnywhere);
        if (result != KERN_SUCCESS || memory->_mapped < length) {
            [device say:[NSString stringWithFormat:@"the kext's memory of %lu bytes does not map: 0x%x", (unsigned long)length, result]];
            return nil; // and -dealloc gives back what there is
        }
    }
    memory->_contents = (void *)memory->_map;
    memory->_length = memory->_mapped;
    [device allocated:(int64_t)memory->_length];
    return memory;
}

+ (instancetype)memoryForJobWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device
{
    BOOL used;
    return [self memoryForJobWithLength:length own:NO device:device used:&used];
}

/// `used`: somebody had it before, and what he left is still in it. Else it is zeros.
+ (instancetype)memoryForJobWithLength:(NSUInteger)length own:(BOOL)own device:(BroadcomV3D71Device *)device used:(BOOL *)used
{
    *used = NO;
    // V3DSTALE: for tools: whatever a job gets is full of 0xa5 bytes first, so that what counts on zeros is seen. As a float that is nearly 0, though:
    // V3DSTALE=5a, or another byte, is a large one
    static int stale;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *set = getenv("V3DSTALE");
        const int byte = set != NULL ? (int)strtoul(set, NULL, 16) & 255 : 0;
        stale = set == NULL ? 0 : byte > 1 ? byte : 0xa5;
    });
    BroadcomV3D71Memory *memory = nil;
    struct Piece piece;
    if (length != 0 && [device.pool take:&piece length:length own:own cached:NO]) {
        memory = [self new];
        memory->_device = device;
        memory->_handle = piece.handle;
        memory->_gpuAddress = piece.address;
        memory->_map = piece.map;
        memory->_mapped = piece.mapped;
        memory->_own = piece.own;
        memory->_contents = (void *)piece.map;
        memory->_length = piece.mapped;
        [device allocated:(int64_t)piece.mapped];
        *used = YES;
    } else {
        memory = own ? [self ownMemoryWithLength:length device:device] : [self memoryWithLength:length device:device];
    }
    if (memory != nil) {
        memory->_pool = device.pool;
        if (stale != 0) {
            memset(memory->_contents, stale, memory->_length);
            *used = YES;
        }
    }
    return memory;
}

/// Whether pictures' copies are memory that the CPU caches: only with V3DCACHED=1 or the start argument v3dcached=1, as it is slower for large pictures on a Raspberry Pi 5. 2, for tools: the CPU has other memory than the GPU, and only the two
/// methods below copy from one to the other, so that a place where one of them is missing shows; 3: the first of them does nothing,
/// which has to show
static int cachesPictures(void)
{
    static int how;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DCACHED");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        how = said != NULL ? atoi(said) : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0 && strstr(arguments, "v3dcached=1") != NULL;
        how = getenv("V3DLISTS") != NULL ? 0 : how; // whose files are written from `contents` while jobs run
    });
    return how;
}

+ (instancetype)memoryForPictureWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device used:(BOOL *)used
{
    const int how = cachesPictures();
    if (how == 0 || length == 0 || length > kBroadcomV3D71BufferLimit || device.connection == IO_OBJECT_NULL || device.info->interfaceVersion < 4) {
        return [self memoryForJobWithLength:length own:NO device:device used:used];
    }
    struct Piece piece = {.own = YES, .cached = YES, .mapped = mappedFor(length)};
    *used = [device.pool take:&piece length:length own:YES cached:YES];
    if (!*used) {
        uint64_t out[3] = {0, 0, 0};
        if (mach_vm_allocate(mach_task_self(), &piece.map, piece.mapped, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
            return [self memoryForJobWithLength:length own:NO device:device used:used];
        }
        const uint64_t in[2] = {piece.map, piece.mapped};
        if (callForAddresses(device, kBroadcomV3D71WrapMemory, in, 2, out) != KERN_SUCCESS) {
            mach_vm_deallocate(mach_task_self(), piece.map, piece.mapped);
            return [self memoryForJobWithLength:length own:NO device:device used:used]; // which says so if there is none either
        }
        piece.handle = out[0];
        piece.address = out[1];
    }
    BroadcomV3D71Memory *memory = [self new];
    memory->_device = device;
    memory->_handle = piece.handle;
    memory->_gpuAddress = piece.address;
    memory->_map = piece.map;
    memory->_mapped = memory->_length = piece.mapped;
    memory->_own = memory->_cached = YES;
    memory->_contents = (void *)piece.map;
    memory->_pool = device.pool;
    if (how >= 2 && mach_vm_allocate(mach_task_self(), &memory->_apart, memory->_length, VM_FLAGS_ANYWHERE) == KERN_SUCCESS) {
        memory->_contents = (void *)memory->_apart;
        memset(memory->_contents, 0xa5, memory->_length);
    }
    [device allocated:(int64_t)memory->_length];
    if (!*used) {
        [memory syncCached]; // the kernel's zeros are in the caches, and would go to the memory later, over what the GPU writes
    }
    return memory;
}

/// To the memory with what the caches have of it that is newer, and they forget the rest
- (void)syncCached
{
    const uint64_t in[2] = {_handle, kBroadcomV3D71SyncFlush};
    IOConnectCallScalarMethod(_device.connection, kBroadcomV3D71Sync, in, 2, NULL, NULL);
}

- (ptrdiff_t)past
{
    return _apart != 0 ? (ptrdiff_t)(_map - _apart) : 0;
}

- (void)cpuBegins
{
    if (_cached) {
        [self syncCached];
        if (_apart != 0 && cachesPictures() != 3) {
            memcpy(_contents, (const void *)_map, _length);
        }
    }
}

- (void)cpuWrote:(NSRange)range
{
    if (_cached) {
        if (_apart != 0) {
            memcpy((uint8_t *)_map + range.location, (const uint8_t *)_contents + range.location, MIN(range.length, _length - range.location));
        }
        [self syncCached];
    }
}

+ (instancetype)memoryForProgramWithLength:(NSUInteger)length written:(NSUInteger)written device:(BroadcomV3D71Device *)device
{
    enum { kMostKept = 1 << 20 }; // of larger ones the zeros are the most of the work, whoever writes them
    if (length > kMostKept) {
        return makesOwn(device) ? [self ownMemoryWithLength:length device:device] : [self memoryWithLength:length device:device];
    }
    BOOL used;
    BroadcomV3D71Memory *memory = [self memoryForJobWithLength:length own:makesOwn(device) device:device used:&used];
    if (memory != nil) {
        memory->_programs = YES;
    }
    if (memory != nil && used) {
        memset((uint8_t *)memory->_contents + written, 0, memory->_length - written);
    }
    return memory;
}

+ (instancetype)memoryForProgramLaterWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device
{
    if (length == 0 || length > kBroadcomV3D71BufferLimit || (device.connection != IO_OBJECT_NULL && !makesOwn(device))) {
        return [self memoryForProgramWithLength:length written:0 device:device];
    }
    BroadcomV3D71Memory *memory = [self new];
    memory->_device = device;
    memory->_length = mappedFor(length);
    memory->_laterLock = OS_UNFAIR_LOCK_INIT;
    atomic_store(&memory->_promised, YES);
    [device allocated:(int64_t)memory->_length]; // from now on, as Metal's currentAllocatedSize has it
    return memory;
}

+ (instancetype)memoryWithBytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device done:(void (^)(void))done
{
    BroadcomV3D71Memory *memory = [self memoryForLaterWithBytes:bytes length:length device:device done:nil];
    if (memory == nil) {
        return nil;
    }
    memory->_later = NO; // now
    [memory alias];      // before: the kext then holds the very pages that the driver reads
    if (![memory wrap]) {
        return nil;
    }
    memory->_done = [done copy]; // only now: a caller who gets nil still has the memory
    return memory;
}

+ (instancetype)memoryForLaterWithBytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device done:(void (^)(void))done
{
    if (bytes == NULL || length == 0 || length > kBroadcomV3D71BufferLimit) {
        return nil;
    }
    BroadcomV3D71Memory *memory = [self new];
    memory->_device = device;
    memory->_contents = bytes;
    memory->_length = length;
    memory->_wrapped = YES;
    memory->_later = YES;
    memory->_laterLock = OS_UNFAIR_LOCK_INIT;
    memory->_done = [done copy];
    return memory;
}

- (void)dealloc
{
    BROADCOMV3D71_PACE(GivesBack);
    const struct Piece piece = {.handle = _handle, .address = _gpuAddress, .map = _map, .mapped = _mapped, .programs = _programs, .own = _own, .cached = _cached};
    if (_pool != nil && !_handed) {
        [_pool put:piece];
    } else {
        freePiece(_device.connection, &piece);
    }
    if (_handle != 0 && _wrapped) {
        [_device wrapped:-(int64_t)_length];
    }
    if ((_mapped != 0 && _contents != NULL) || atomic_load(&_promised)) {
        [_device allocated:-(int64_t)_length];
    }
    if (_apart != 0) {
        mach_vm_deallocate(mach_task_self(), _apart, _length);
    }
    if (_alias != 0) { // after the kext has let go of it
        mach_vm_deallocate(mach_task_self(), _alias, _aliased);
    }
    if (_done != nil) {
        _done();
    }
}

@end

/// A plane of a surface, or as much of it as textures of one size have
@interface BroadcomV3D71SurfaceMemory : NSObject {
@public
    BroadcomV3D71Memory *_memory; // which has the surface
    NSUInteger _textures;
    uint64_t _left; // when the last of them went
}
@end
@implementation BroadcomV3D71SurfaceMemory
@end

@implementation BroadcomV3D71Surfaces {
    os_unfair_lock _lock;
    // By the memory's address: a surface that is held stays where it is
    NSMutableDictionary<NSNumber *, NSMutableArray<BroadcomV3D71SurfaceMemory *> *> *_all;
    NSMutableArray<BroadcomV3D71SurfaceMemory *> *_waiting; // those of them without a texture, the longest first
    NSUInteger _bytes;
    BOOL _looks; // a look for what waits for too long is to come
    // Since the last line about it: taken anew, used again after waiting, gone after two seconds, gone because too much waited
    NSUInteger _taken, _again, _late, _tooMuch;
    __weak BroadcomV3D71Device *_device; // for that line
}

enum : uint64_t { kSurfaceWaits = 2000000000 };
/// What may wait: three pictures of 3840 x 2160 and more, as a window's surfaces take turns, and to give one an address again takes time for each of its pages. Less on a small machine
static NSUInteger mostSurfaceBytes(void)
{
    static NSUInteger most;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        most = (NSUInteger)MAX(64ull << 20, MIN(256ull << 20, NSProcessInfo.processInfo.physicalMemory / 32));
    });
    return most;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _all = [NSMutableDictionary new];
        _waiting = [NSMutableArray new];
    }
    return self;
}

- (BroadcomV3D71Memory *)memoryOfSurface:(IOSurfaceRef)surface bytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device
{
    NSNumber *const place = @((uintptr_t)bytes);
    os_unfair_lock_lock(&_lock);
    _device = device;
    BroadcomV3D71SurfaceMemory *found = nil;
    for (BroadcomV3D71SurfaceMemory *one in _all[place]) {
        found = one->_memory.length == length ? one : found;
    }
    if (found == nil) {
        CFRetain(surface);
        BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForLaterWithBytes:bytes length:length device:device done:^{
            CFRelease(surface);
        }];
        if (memory == nil) {
            os_unfair_lock_unlock(&_lock);
            CFRelease(surface);
            return nil;
        }
        memory.uncached = BroadcomV3D71SurfaceIsUncached(surface);
        found = [BroadcomV3D71SurfaceMemory new];
        found->_memory = memory;
        _all[place] = _all[place] ?: [NSMutableArray array];
        [_all[place] addObject:found];
        _taken++;
    } else if (found->_textures == 0) {
        _again++;
        [_waiting removeObjectIdenticalTo:found];
        _bytes -= length;
    }
    found->_textures++;
    BroadcomV3D71Memory *const memory = found->_memory;
    os_unfair_lock_unlock(&_lock);
    return memory;
}

/// With the lock. The caller lets it go without the lock: that calls the kext, and may end the surface.
- (void)forget:(BroadcomV3D71SurfaceMemory *)one
{
    NSNumber *const place = @((uintptr_t)one->_memory.contents);
    [_all[place] removeObjectIdenticalTo:one];
    if (_all[place].count == 0) {
        _all[place] = nil;
    }
}

/// With the lock: the first of those that wait goes
- (BroadcomV3D71SurfaceMemory *)forgetFirst
{
    BroadcomV3D71SurfaceMemory *const first = _waiting.firstObject;
    [_waiting removeObjectAtIndex:0];
    _bytes -= first->_memory.length;
    [self forget:first];
    return first;
}

- (void)leave:(BroadcomV3D71Memory *)memory
{
    NSMutableArray *const gone = [NSMutableArray array];
    BOOL look = NO;
    os_unfair_lock_lock(&_lock);
    for (BroadcomV3D71SurfaceMemory *one in _all[@((uintptr_t)memory.contents)]) {
        if (one->_memory != memory) {
            continue;
        }
        if (--one->_textures == 0) {
            [gone addObject:one]; // (so that it lives until the lock is free)
            if (memory.mapped) {
                one->_left = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                [_waiting addObject:one];
                _bytes += memory.length;
                while (_bytes > mostSurfaceBytes()) {
                    [gone addObject:[self forgetFirst]];
                    _tooMuch++;
                }
                look = _waiting.count != 0 && !_looks;
                _looks = _looks || look;
            } else { // the GPU never had it: there is nothing to keep
                [self forget:one];
            }
        }
        break;
    }
    os_unfair_lock_unlock(&_lock);
    if (look) {
        [self lookLater];
    }
}

- (void)lookLater
{
    __weak BroadcomV3D71Surfaces *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)kSurfaceWaits), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weak dropOlderThan:kSurfaceWaits / 2 fromLook:YES];
    });
}

- (void)dropOlderThan:(uint64_t)nanoseconds fromLook:(BOOL)look
{
    NSMutableArray *const gone = [NSMutableArray array];
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_lock);
    while (_waiting.count != 0 && now - _waiting.firstObject->_left >= nanoseconds) {
        [gone addObject:[self forgetFirst]];
        _late++;
    }
    const BOOL again = look && _waiting.count != 0;
    if (look) {
        _looks = again;
    }
    NSString *counts = nil;
    if (look && _taken + _again >= 32) {
        counts = [NSString stringWithFormat:@"surfaces' memory: %lu times taken, %lu times used again, %lu gone after two seconds, %lu because too much waited; %lu KB wait",
                                            (unsigned long)_taken, (unsigned long)_again, (unsigned long)_late, (unsigned long)_tooMuch, (unsigned long)_bytes >> 10];
        _taken = _again = _late = _tooMuch = 0;
    }
    os_unfair_lock_unlock(&_lock);
    if (counts != nil) {
        [_device note:counts];
    }
    if (again) {
        [self lookLater];
    }
}

- (void)empty
{
    [self dropOlderThan:0 fromLook:NO];
}

/// How long nobody has had a surface copied before it gives its address back for another. V3DFILLRESTS=<ms>, for tools
static uint64_t surfacesRest(void)
{
    static uint64_t rests;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *const said = getenv("V3DFILLRESTS");
        rests = said != NULL ? strtoull(said, NULL, 10) * 1000000 : 1000000000;
    });
    return rests;
}

- (BOOL)makesRoomFor:(NSUInteger)length below:(NSUInteger)most device:(BroadcomV3D71Device *)device gone:(NSUInteger *)gone
{
    *gone = 0;
    // First those that no texture is over, the longest first. Each goes without the lock, as that calls the kext
    for (BOOL more = YES; more && device.wrappedBytes + length > most;) {
        @autoreleasepool {
            NSMutableArray *const goes = [NSMutableArray array];
            os_unfair_lock_lock(&_lock);
            more = _waiting.count != 0;
            if (more) {
                [goes addObject:[self forgetFirst]];
                _tooMuch++;
            }
            os_unfair_lock_unlock(&_lock);
        }
    }
    if (device.wrappedBytes + length <= most) {
        return YES;
    }
    // Then those that no pass has copied for longest. (They are asked without the lock too: one that gets its address in this moment has its own, and comes here if the kext has no more to give)
    NSMutableArray<BroadcomV3D71Memory *> *const all = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    for (NSNumber *place in _all) {
        for (BroadcomV3D71SurfaceMemory *one in _all[place]) {
            [all addObject:one->_memory];
        }
    }
    os_unfair_lock_unlock(&_lock);
    while (device.wrappedBytes + length > most) {
        const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), rests = surfacesRest();
        BroadcomV3D71Memory *longest = nil;
        uint64_t since = 0;
        for (BroadcomV3D71Memory *one in all) {
            const uint64_t its = one.idleSince;
            if (its != 0 && now >= its + rests && (longest == nil || its < since)) {
                longest = one;
                since = its;
            }
        }
        if (longest == nil) {
            return NO;
        }
        *gone += [longest givesAddressBack]; // (NO: somebody has it again, and the next look sees that)
    }
    return YES;
}

- (NSUInteger)bytes
{
    os_unfair_lock_lock(&_lock);
    const NSUInteger bytes = _bytes;
    os_unfair_lock_unlock(&_lock);
    return bytes;
}

@end

NSString *BroadcomV3D71LostNote(BroadcomV3D71Memory *memory)
{
    return memory.lostAfterJob == NULL ? @"" : [NSString stringWithFormat:@"# lost %llx %lx %s\n", memory.gpuAddress, (unsigned long)memory.length, memory.lostAfterJob];
}
