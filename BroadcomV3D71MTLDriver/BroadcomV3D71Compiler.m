// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Compiler.m
//  BroadcomV3D71MTLDriver
//

#import <objc/runtime.h>
#import <sys/sysctl.h>
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Covered.h"
#import "BroadcomV3D71Known.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Same.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Told.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <fcntl.h>
#import <libkern/OSByteOrder.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <unistd.h>
#import <time.h>
#import <os/lock.h>
#import <stdatomic.h>

static struct v3dc_pipeline *(*create)(const void *, size_t, const void *, size_t, const struct v3dc_options *);
static void (*release)(struct v3dc_pipeline *);
static bool (*checkKernel)(const void *, size_t, const struct v3dc_kernel_options *, char[256]);
static bool (*keysOf)(const void *, size_t, uint32_t, struct v3dc_keys *);
static struct v3dc_kernel *(*createKernel)(const void *, size_t, const struct v3dc_kernel_options *);
static void (*stopsWith)(const volatile bool *);
static void (*breathesWith)(void (*)(void));
static void (*releaseKernel)(struct v3dc_kernel *);
static uint32_t (*dispatchOf)(const struct v3dc_kernel *, uint32_t, const uint32_t[3], uint32_t, uint32_t[7]);
static void (*unpack)(enum v3dc_packed, void *, size_t, const void *, size_t, unsigned, unsigned);
static void *(*stitching)(const void *, size_t, size_t *);
static void *(*withLayout)(const void *, size_t, const char *, size_t *);
static void *(*description)(const void *, size_t, size_t *);
static uint32_t (*mostThreads)(const void *, size_t);
static bool (*meshSays)(const void *, size_t, struct v3dc_mesh *, uint32_t *);
static uint32_t (*widthOf)(const void *, size_t, const struct v3dc_kernel_options *);
static uint32_t (*patchesOf)(const void *bitcode, size_t bytes, uint32_t *points);
static void (*keepFunctions)(v3dc_find_function *, v3dc_keep_function *);
static void keepFunctionsInFolder(void);
static const struct v3dc_made *made; // what the compiler in the bundle says of itself: names are made of its making. NULL: not known yet, and once it is it stays
static struct v3dc_made loadedMade; // and what the library says that was loaded. All 0: nothing
static _Atomic BOOL anotherCompiler; // which makes other programs than the file says: what it makes has no name
static _Atomic BOOL otherSources; // or the same programs, but of other sources: functions as it reads them are not this one's
static os_unfair_lock compilersLock = OS_UNFAIR_LOCK_INIT; // for whoever finds these out

/// What is as it should be, each text once: a pipeline is made again and again. (What is wrong -say: counts)
static void noteOnce(BroadcomV3D71Device *device, NSString *text)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableSet<NSString *> *noted;
    os_unfair_lock_lock(&lock);
    if (noted == nil || noted.count >= 512) {
        noted = [NSMutableSet new]; // whoever has so many begins anew
    }
    const BOOL known = [noted containsObject:text];
    [noted addObject:text];
    os_unfair_lock_unlock(&lock);
    if (!known) {
        [device note:text];
    }
}

static void sayPrinting(BroadcomV3D71Device *device, bool nowhere, id<MTLFunction> kernel)
{
    if (nowhere) {
        [device say:kernel == nil ? @"a vertex or a fragment function writes text to a log (os_log): it runs, and the text goes nowhere"
                                  : [NSString stringWithFormat:@"the kernel %@ writes text to a log (os_log) in a way that is not known here: it runs, and that text goes nowhere", kernel.name]];
    }
}

/// Why the translator refused a function, if that was the program's mistake, which its own words do not name: the function is of another kind
/// than its place wants, or its constants were left open. Else nil.
NSString *BroadcomV3D71Misplaced(id<MTLFunction> function, MTLFunctionType wanted)
{
    static NSString *const kinds[] = {[MTLFunctionTypeVertex] = @"a vertex function", [MTLFunctionTypeFragment] = @"a fragment function", [MTLFunctionTypeKernel] = @"a kernel",
                                      [MTLFunctionTypeVisible] = @"a visible function", [MTLFunctionTypeMesh] = @"a mesh function", [MTLFunctionTypeObject] = @"an object function"};
    const MTLFunctionType is = function.functionType;
    if (is != wanted && is < sizeof(kinds) / sizeof(kinds[0]) && kinds[is] != nil) {
        return [NSString stringWithFormat:@"%@ is %@, where the pipeline needs %@", function.name, kinds[is], kinds[wanted]];
    }
    return nil;
}

static NSString *mistakeWith(id<MTLFunction> function, MTLFunctionType wanted)
{
    NSString *misplaced = BroadcomV3D71Misplaced(function, wanted);
    if (misplaced != nil) {
        return misplaced;
    }
    if ([(id)function respondsToSelector:@selector(needsFunctionConstantValues)] && [(id)function needsFunctionConstantValues]) {
        return [NSString stringWithFormat:@"the function constants of %@ have no values (newFunctionWithName:constantValues:error: gives them)", function.name];
    }
    return nil;
}

static NSString *bundlesCompiler(void);

// The library is loaded when a program first needs it, which for WindowServer may be weeks after the plug-in. If the driver was replaced meanwhile another version lies in its place, with other structures, and what is not kept
// would not be drawn until the program is started again, or for the screen itself until somebody logs out. So its file stays open from the start. One that is taken away can be read as long as somebody has it open, and the
// loader takes it by that, as /dev/fd/<number>. Not in a sandbox that says from which folders code may come, as WindowServer's does: such a file is in none, and the loader takes the new one. So WindowServer, which nobody
// can start again without logging out, loads the library soon after its own start.
static int itsFile = -1;      // with compilersLock, both
static struct stat itsFileIs; // a program may close all of its files, and have another under this number later

static BOOL isSame(const struct stat *one, const struct stat *other)
{
    return one->st_dev == other->st_dev && one->st_ino == other->st_ino;
}

/// (with compilersLock) Whether another file lies in the library's place than when the program got its device, or none, and that one can still be had
static BOOL isReplaced(void)
{
    struct stat held, there;
    return itsFile >= 0 && fstat(itsFile, &held) == 0 && isSame(&held, &itsFileIs) && (stat(bundlesCompiler().fileSystemRepresentation, &there) != 0 || !isSame(&there, &itsFileIs));
}

/// (with compilersLock) Where the library is that fits this plug-in
static NSString *compilersPath(void)
{
    return isReplaced() ? [NSString stringWithFormat:@"/dev/fd/%d", itsFile] : bundlesCompiler();
}

static NSString *bundlesCompiler(void)
{
    return [[NSBundle bundleForClass:[BroadcomV3D71Device class]].bundlePath stringByAppendingPathComponent:@"Contents/Frameworks/libBroadcomV3D71Compiler.dylib"];
}

/// Where a library has what it says of itself, by the head of one part of its file, or of the part as it was loaded: the bytes from the part's beginning, 0 if it says nothing.
static uint64_t placeOfMade(const struct mach_header_64 *header, BOOL loaded)
{
    const uint8_t *command = (const uint8_t *)(header + 1), *end = header->magic == MH_MAGIC_64 ? command + header->sizeofcmds : command;
    uint64_t base = 0;
    while (end - command >= (ptrdiff_t)sizeof(struct load_command)) {
        const struct load_command *c = (const void *)command;
        const struct segment_command_64 *segment = (const void *)c;
        if (c->cmdsize < sizeof(*c) || c->cmdsize > (size_t)(end - command)) {
            return 0;
        }
        if (c->cmd == LC_SEGMENT_64 && c->cmdsize >= sizeof(*segment) && strncmp(segment->segname, "__TEXT", sizeof(segment->segname)) == 0) {
            const struct section_64 *section = (const void *)(segment + 1);
            base = segment->vmaddr;
            for (uint32_t i = 0; i < segment->nsects && (const uint8_t *)(section + i + 1) <= command + c->cmdsize; i++) {
                if (strncmp(section[i].sectname, "__v3dmade", sizeof(section[i].sectname)) == 0 && section[i].size >= sizeof(struct v3dc_made)) {
                    return loaded ? section[i].addr - base : section[i].offset;
                }
            }
        }
        command += c->cmdsize;
    }
    return 0;
}

static BOOL isMade(const struct v3dc_made *is)
{
    return memcmp(is->magic, V3DC_MADE_MAGIC, sizeof(is->magic)) == 0 && is->before_count <= V3DC_BEFORE;
}

/// How a look goes that is taken when something is needed for the first time
enum Look {
    kThere,
    kNotNow, // another time, perhaps
    kNever,  // a sandbox does not let this program look, or what is there is of no use
};

/// Reads what the library says of itself (struct v3dc_made) without loading it, which would take three quarters of what a process does for its first pipeline. All parts of the
/// file say the same, so that what a tool makes on a Mac is found on a Pi
static enum Look readMade(NSString *path)
{
    enum Look look = kNotNow;
    struct v3dc_made is = {0};
    enum { kHead = 32768 };
    const int from = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (from < 0 && errno == EPERM) {
        return kNever;
    }
    uint8_t *bytes = from >= 0 ? malloc(kHead) : NULL;
    if (bytes != NULL) {
        off_t part = 0;
        struct {
            struct fat_header fat;
            struct fat_arch first;
        } parts;
        if (pread(from, &parts, sizeof(parts), 0) == (ssize_t)sizeof(parts) && parts.fat.magic == FAT_CIGAM) {
            part = OSSwapBigToHostInt32(parts.first.offset);
        }
        const ssize_t got = pread(from, bytes, kHead, part);
        const struct mach_header_64 *header = (const void *)bytes;
        look = got == kHead ? kNever : look; // (a library that says nothing)
        if (got > (ssize_t)sizeof(*header) && header->magic == MH_MAGIC_64 && header->sizeofcmds <= (size_t)got - sizeof(*header)) {
            const uint64_t at = placeOfMade(header, NO);
            if (at != 0 && pread(from, &is, sizeof(is), part + (off_t)at) != (ssize_t)sizeof(is)) {
                look = kNotNow;
            }
        }
        free(bytes);
    }
    if (from >= 0) {
        close(from);
    }
    if (!isMade(&is)) {
        return look;
    }
    static struct v3dc_made kept;
    kept = is;
    atomic_thread_fence(memory_order_release); // (whoever reads the next has no lock)
    made = &kept;
    return kThere;
}

/// By the loader's words why a library did not load
static enum Look lookAgain(const char *why)
{
    return strstr(why, "blocked by sandbox") != NULL || strstr(why, "sandbox blocked") != NULL ? kNever : kNotNow; // (its two ways to say it)
}

static _Atomic int loaded; // enum Look, and 1 more. 0: nobody has looked

/// (with compilersLock) When both are known: whether somebody has put another compiler into the bundle between the one and the other. What that makes is not kept under the file's making
static void compareMade(void)
{
    if (made != NULL && atomic_load(&loaded) == kThere + 1) {
        atomic_store(&anotherCompiler, memcmp(loadedMade.making, made->making, sizeof(made->making)) != 0);
        atomic_store(&otherSources, memcmp(loadedMade.sources, made->sources, sizeof(made->sources)) != 0);
    }
}

/// What the compiler says of itself, if it is known or can be read now
static const struct v3dc_made *itsMade(void)
{
    static enum Look look = kNotNow;
    static struct BroadcomV3D71Again again;
    if (__builtin_expect(made == NULL, NO)) {
        BOOL now = NO;
        os_unfair_lock_lock(&compilersLock);
        if (made == NULL && look == kNotNow && BroadcomV3D71IsDue(&again)) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            look = readMade(compilersPath());
            if (look == kNotNow) {
                BroadcomV3D71FailedForNow(&again, kBroadcomV3D71FailedNumber, began);
            } else if (look == kThere) {
                now = again.next != 0;
                BroadcomV3D71IsThere(&again, kBroadcomV3D71FailedNumber);
                compareMade();
            }
        }
        os_unfair_lock_unlock(&compilersLock);
        if (now) {
            keepFunctionsInFolder();
        }
    }
    return made;
}

/// Loads the library, and finds its functions
static enum Look loadLibrary(BroadcomV3D71Device *device)
{
    const BOOL replaced = isReplaced();
    void *library = dlopen(compilersPath().fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL) ?: replaced ? dlopen(bundlesCompiler().fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL) : NULL;
    if (library == NULL) {
        const char *why = dlerror() ?: "it does not load";
        [device say:[NSString stringWithFormat:@"no compiler, so only what is kept is drawn: %s", why]];
        return lookAgain(why);
    }
    create = dlsym(library, "v3dc_pipeline_create");
    release = dlsym(library, "v3dc_pipeline_free");
    // The library may come long after the plug-in, which another version has replaced meanwhile, compiler and all. Its structures are others then:
    // what it writes lies beside ours, and a kept kernel is not what it takes for one. So nothing of it is called but this, which only says which it is.
    // (Within a version structures get longer at their ends: how long they are the library says itself.)
    Dl_info where;
    const uint64_t at = create != NULL && dladdr((void *)create, &where) != 0 ? placeOfMade(where.dli_fbase, YES) : 0;
    if (at != 0) {
        memcpy(&loadedMade, (const uint8_t *)where.dli_fbase + at, sizeof(loadedMade));
    }
    struct v3dc_pipeline *nothing = create != NULL && release != NULL ? create(NULL, 0, NULL, 0, NULL) : NULL;
    const BOOL fits = nothing != NULL && nothing->version == V3DC_VERSION && (!isMade(&loadedMade) || loadedMade.sizes == 0 || loadedMade.sizes == V3DC_SIZES);
    if (nothing != NULL) {
        release(nothing);
    }
    if (!fits) {
        [device say:create == NULL || release == NULL ? @"the compiler in the bundle has not the functions of pipeline.h, so only what is kept is drawn"
                                                      : @"the compiler in the bundle is of another version than this plug-in, so only what is kept is drawn: the driver has been replaced while this program ran, "
                                                        @"which has to be started again, or for the screen itself somebody has to log out and in"];
        atomic_store(&anotherCompiler, YES);
        create = NULL;
        return kNever;
    }
    keysOf = dlsym(library, "v3dc_function_keys");
    createKernel = dlsym(library, "v3dc_kernel_create");
    stopsWith = dlsym(library, "v3dc_stops_with");
    breathesWith = dlsym(library, "v3dc_breathes_with");
    releaseKernel = dlsym(library, "v3dc_kernel_free");
    checkKernel = dlsym(library, "v3dc_kernel_check");
    dispatchOf = dlsym(library, "v3dc_kernel_dispatch");
    keepFunctions = dlsym(library, "v3dc_keep_functions");
    unpack = dlsym(library, "v3dc_unpack");
    stitching = dlsym(library, "v3dc_stitching");
    withLayout = dlsym(library, "v3dc_with_layout");
    description = dlsym(library, "v3dc_description");
    mostThreads = dlsym(library, "v3dc_most_threads");
    meshSays = dlsym(library, "v3dc_mesh_says");
    widthOf = dlsym(library, "v3dc_kernel_width");
    patchesOf = dlsym(library, "v3dc_patches");
    if (replaced) {
        [device say:@"the driver has been replaced while this program ran, which goes on all the same"];
    }
    return kThere;
}

static BOOL load(BroadcomV3D71Device *device);

/// Loads it in so many seconds, if nobody has needed it by then. If that fails for now, once more a minute later
static void loadsIn(BroadcomV3D71Device *device, unsigned seconds)
{
    __weak BroadcomV3D71Device *weak = device;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BroadcomV3D71Device *its = weak;
        if (its != nil && !load(its) && atomic_load(&loaded) != kNever + 1) {
            loadsIn(its, 60);
        }
    });
}

void BroadcomV3D71HoldCompiler(BroadcomV3D71Device *device)
{
    enum { kHigh = 64 }; // some programs count on having the lowest numbers
    os_unfair_lock_lock(&compilersLock);
    if (itsFile < 0) {
        const int low = open(bundlesCompiler().fileSystemRepresentation, O_RDONLY | O_CLOEXEC), high = low >= 0 ? fcntl(low, F_DUPFD_CLOEXEC, kHigh) : -1;
        if (low >= 0 && high >= 0) {
            close(low);
        }
        itsFile = high >= 0 ? high : low;
        if (itsFile >= 0 && fstat(itsFile, &itsFileIs) != 0) {
            close(itsFile);
            itsFile = -1;
        }
    }
    os_unfair_lock_unlock(&compilersLock);
    static atomic_flag asked = ATOMIC_FLAG_INIT;
    if (BroadcomV3D71IsWindowServer() && !atomic_flag_test_and_set(&asked)) {
        loadsIn(device, 30); // the first seconds of a login are busy
    }
}

/// Whether the compiler is there. If it did not load it is tried again when somebody needs it, once a second at most
static BOOL load(BroadcomV3D71Device *device)
{
    static struct BroadcomV3D71Again again;
    const int is = atomic_load_explicit(&loaded, memory_order_acquire);
    if (__builtin_expect(is == kThere + 1, YES)) {
        return YES;
    }
    if (is == kNever + 1) {
        return NO;
    }
    itsMade();
    BOOL first = NO;
    os_unfair_lock_lock(&compilersLock);
    if (atomic_load(&loaded) != kThere + 1 && atomic_load(&loaded) != kNever + 1 && BroadcomV3D71IsDue(&again)) {
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const enum Look look = loadLibrary(device);
        atomic_store_explicit(&loaded, look + 1, memory_order_release);
        if (look == kNotNow) {
            BroadcomV3D71FailedForNow(&again, kBroadcomV3D71FailedCompiler, began);
        } else if (look == kThere) {
            BroadcomV3D71IsThere(&again, kBroadcomV3D71FailedCompiler);
            compareMade();
            first = YES;
        }
    }
    const BOOL there = atomic_load(&loaded) == kThere + 1;
    os_unfair_lock_unlock(&compilersLock);
    if (first) {
        if (made == NULL || atomic_load(&anotherCompiler)) {
            [device say:@"the compiler in the bundle does not say which it is, or is another by now: its programs are not kept"];
        }
        keepFunctionsInFolder();
    }
    return there;
}

/// Whether it is known which making of programs the compiler in the bundle is, by which they are named. That is enough where they are all kept: it need not be loaded then
static BOOL knowsCompiler(BroadcomV3D71Device *device)
{
    return itsMade() != NULL || load(device);
}

BOOL BroadcomV3D71Unpack(BroadcomV3D71Device *device, enum v3dc_packed kind, void *to, NSUInteger toRow, const void *from, NSUInteger fromRow,
                         uint32_t width, uint32_t height)
{
    if (!load(device) || unpack == NULL) {
        return NO;
    }
    unpack(kind, to, toRow, from, fromRow, width, height);
    return YES;
}

/// What Apple's renderer for OpenGL and OpenCL (AppleMetalOpenGLRenderer) makes a pipeline of is no AIR: it is in a form of its own, and a library
/// beside the renderer makes AIR of that. Metal's compiler asks it for Apple's drivers; ours has a function's bytes as they are, and asks itself.
/// It also tells what it did (a list of properties), which the renderer reads from the pipeline's reflection. `phones`: they are of the renderer for OpenGL ES (AppleMetalGLRenderer, for iPhone and iPad programs),
/// whose form is another one and has a library of its own, beside OpenGL ES; that one takes nothing more, and tells nothing. The other library ends the program on them.
/// One that did not load is tried again when a function needs it next, once a second at most.
struct Converter {
    void *(*newContext)(void), (*endContext)(void *), *(*newBuffer)(void *), (*endBuffer)(void *), (*endModule)(void *);
    const char *(*start)(void *);
    size_t (*size)(void *);
    void *(*generate)(void *context, const void *code, unsigned long bytes, const void *more, unsigned long moreBytes, void **told, unsigned long *toldBytes); // OpenGL's
    void *(*generateES)(void *context, const void *code, unsigned long bytes);
    enum Look look; // kNotNow at first
    struct BroadcomV3D71Again again;
};

static enum Look loadConverter(struct Converter *to, BOOL phones, const char **why)
{
    void *llvm = dlopen("/System/Library/PrivateFrameworks/GPUCompiler.framework/Versions/32023/Libraries/libLLVM.dylib", RTLD_NOW | RTLD_LOCAL);
    void *library = llvm == NULL ? NULL
        : dlopen(phones ? "/System/iOSSupport/System/Library/Frameworks/OpenGLES.framework/Libraries/libGLVMPlugin32023.dylib"
                        : "/System/Library/Extensions/AppleMetalOpenGLRenderer.bundle/Contents/PlugIns/libGLDPlugin32023.dylib", RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        *why = dlerror() ?: "it does not load";
        return lookAgain(*why);
    }
    to->newContext = dlsym(llvm, "LLVMContextCreate");
    to->endContext = dlsym(llvm, "LLVMContextDispose");
    to->newBuffer = dlsym(llvm, "LLVMWriteBitcodeToMemoryBuffer");
    to->endBuffer = dlsym(llvm, "LLVMDisposeMemoryBuffer");
    to->endModule = dlsym(llvm, "LLVMDisposeModule");
    to->start = dlsym(llvm, "LLVMGetBufferStart");
    to->size = dlsym(llvm, "LLVMGetBufferSize");
    void (*begin)(void) = dlsym(library, "oglCodeGenServiceInitialize");
    to->generate = phones ? NULL : dlsym(library, "oglCodeGenServiceGenerateIRWithPluginDataAndPluginReturnData");
    to->generateES = phones ? dlsym(library, "oglCodeGenServiceGenerateIR") : NULL;
    if (to->newContext == NULL || to->endContext == NULL || to->newBuffer == NULL || to->endBuffer == NULL || to->endModule == NULL || to->start == NULL || to->size == NULL || begin == NULL
        || (to->generate == NULL && to->generateES == NULL)) {
        *why = "it has other functions than this driver knows";
        return kNever;
    }
    begin();
    return kThere;
}

/// Nil: it does not take these bytes, or, with `later`, it is not to be had now
static NSData *airOfRenderers(BroadcomV3D71Device *device, NSData *code, NSData *more, BOOL phones, NSData *__autoreleasing *told, BOOL *later)
{
    static struct Converter converters[2] = {{.look = kNotNow}, {.look = kNotNow}};
    static NSObject *guard;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        guard = [NSObject new];
    });
    struct Converter *const by = &converters[phones];
    @synchronized(guard) { // (nothing says that the library is made for several threads at once)
        if (by->look == kNotNow && BroadcomV3D71IsDue(&by->again)) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            const char *why = "";
            by->look = loadConverter(by, phones, &why);
            if (by->look == kNotNow) {
                BroadcomV3D71FailedForNow(&by->again, kBroadcomV3D71FailedConverter, began);
            } else if (by->look == kThere) {
                BroadcomV3D71IsThere(&by->again, kBroadcomV3D71FailedConverter);
            }
            if (by->look != kThere) {
                [device say:[NSString stringWithFormat:@"nothing is drawn by OpenGL%s, as Apple's converter for its functions does not load: %s", phones ? " ES" : "", why]];
            }
        }
        *later = by->look == kNotNow;
        if (by->look != kThere || code.length == 0) {
            return nil;
        }
        void *context = by->newContext();
        void *said = NULL;
        unsigned long saidBytes = 0;
        void *module = phones ? by->generateES(context, code.bytes, code.length) : by->generate(context, code.bytes, code.length, more.bytes, more.length, &said, &saidBytes);
        *told = said != NULL && saidBytes != 0 ? [NSData dataWithBytes:said length:saidBytes] : nil;
        void *buffer = module != NULL ? by->newBuffer(module) : NULL;
        NSData *air = buffer != NULL ? [NSData dataWithBytes:by->start(buffer) length:by->size(buffer)] : nil;
        if (buffer != NULL) {
            by->endBuffer(buffer);
        }
        if (module != NULL) {
            by->endModule(module);
        }
        by->endContext(context);
        return air;
    }
}

static const char toldKey; // what the converter told of a function

/// Whether a function's bytes are in the form of Apple's renderer for OpenGL and OpenCL
static BOOL isOfRenderer(id<MTLFunction> function)
{
    return [(id)function respondsToSelector:@selector(bitcodeType)] && [(id)function bitcodeType] != 0;
}

/// OpenCL's kernels may have more arguments than Metal has places for. The converter then tells how they are to lie in argument buffers, which the renderer
/// fills, and leaves it to the driver's compiler to change the function: it gets the text behind the code (compiler/links.c). Nil: not now, for want of that compiler or of memory
static NSData *laidOut(id<MTLFunction> function, NSData *air, NSData *told)
{
    NSDictionary *says = told.length != 0 && air.length != 0 ? [NSPropertyListSerialization propertyListWithData:told options:0 format:NULL error:NULL] : nil;
    NSString *layout = [says isKindOfClass:[NSDictionary class]] ? says[@"LinkerScript_module"] : nil;
    if (![layout isKindOfClass:[NSString class]] || layout.length == 0) {
        return air;
    }
    size_t length = 0;
    void *bytes = load((BroadcomV3D71Device *)function.device) && withLayout != NULL ? withLayout(air.bytes, air.length, layout.UTF8String, &length) : NULL;
    return bytes != NULL ? [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES] : nil;
}

/// A function's bitcode as Metal has it: the function alone in a module, with its constants put in
static NSData *bitcodeOf(id<MTLFunction> function)
{
    if (![(id)function respondsToSelector:@selector(bitcodeData)]) {
        return nil;
    }
    NSData *code = (NSData *)[(id)function bitcodeData]; // a dispatch_data_t is an NSData
    if (!isOfRenderer(function)) {
        return code;
    }
    static const char key; // made once for each function
    @synchronized(function) {
        NSData *air = objc_getAssociatedObject(function, &key);
        if (air == nil) {
            NSData *told = nil;
            BOOL later = NO;
            air = airOfRenderers((BroadcomV3D71Device *)function.device, code, [(id)function respondsToSelector:@selector(pluginData)] ? [(id)function pluginData] : nil,
                                 [(id)function bitcodeType] == 3, &told, &later);
            air = later ? nil : laidOut(function, air ?: [NSData data], told);
            if (air == nil) {
                return nil; // (nothing is kept: the next one asks again. Without its layout it would be another function)
            }
            objc_setAssociatedObject(function, &toldKey, told, OBJC_ASSOCIATION_RETAIN);
            objc_setAssociatedObject(function, &key, air, OBJC_ASSOCIATION_RETAIN);
        }
        return air.length != 0 ? air : nil;
    }
}

NSData *BroadcomV3D71Bitcode(id<MTLFunction> function)
{
    return bitcodeOf(function);
}

NSData *BroadcomV3D71Told(id<MTLFunction> function)
{
    return isOfRenderer(function) && bitcodeOf(function) != nil ? objc_getAssociatedObject(function, &toldKey) : nil;
}

MTLPatchType BroadcomV3D71PatchType(BroadcomV3D71Device *device, id<MTLFunction> function, NSInteger *points)
{
    *points = function.patchControlPointCount;
    if (function.patchType != MTLPatchTypeNone || !isOfRenderer(function)) {
        return function.patchType;
    }
    NSData *bitcode = load(device) && patchesOf != NULL ? bitcodeOf(function) : nil;
    uint32_t said = 0;
    const uint32_t kind = bitcode.length != 0 ? patchesOf(bitcode.bytes, bitcode.length, &said) : V3DC_PATCH_NONE;
    *points = kind != V3DC_PATCH_NONE ? said : *points;
    return kind == V3DC_PATCH_TRIANGLE ? MTLPatchTypeTriangle : kind == V3DC_PATCH_QUAD ? MTLPatchTypeQuad : MTLPatchTypeNone;
}

NSObject<OS_dispatch_data> *BroadcomV3D71Description(BroadcomV3D71Device *device, id<MTLFunction> function)
{
    NSData *bitcode = load(device) && description != NULL ? bitcodeOf(function) : nil;
    size_t length = 0;
    void *bytes = bitcode.length != 0 ? description(bitcode.bytes, bitcode.length, &length) : NULL;
    return bytes != NULL ? dispatch_data_create(bytes, length, NULL, DISPATCH_DATA_DESTRUCTOR_FREE) : nil;
}

NSObject<OS_dispatch_data> *BroadcomV3D71Stitching(BroadcomV3D71Device *device, id<MTLFunction> function)
{
    NSData *bitcode = load(device) && stitching != NULL ? bitcodeOf(function) : nil;
    size_t length = 0;
    void *bytes = bitcode.length != 0 ? stitching(bitcode.bytes, bitcode.length, &length) : NULL;
    return bytes != NULL ? dispatch_data_create(bytes, length, NULL, DISPATCH_DATA_DESTRUCTOR_FREE) : nil;
}

NSUInteger BroadcomV3D71MostThreads(BroadcomV3D71Device *device, id<MTLFunction> function)
{
    // Few kernels say it, and the words are in the bitcode of those that do: the others are not read for it
    static const char words[] = "air.max_work_group_size";
    NSData *bitcode = bitcodeOf(function);
    if (bitcode.length == 0 || memmem(bitcode.bytes, bitcode.length, words, sizeof(words) - 1) == NULL || !load(device) || mostThreads == NULL) {
        return 0;
    }
    return mostThreads(bitcode.bytes, bitcode.length);
}

NSString *BroadcomV3D71MeshSays(BroadcomV3D71Device *device, id<MTLFunction> function, BOOL object, struct v3dc_mesh *mesh, NSUInteger *mostGroups)
{
    *mesh = (struct v3dc_mesh){0};
    *mostGroups = 0;
    NSString *why = mistakeWith(function, object ? MTLFunctionTypeObject : MTLFunctionTypeMesh);
    if (why != nil) {
        return why;
    }
    NSData *bitcode = bitcodeOf(function);
    uint32_t groups = 0;
    if (bitcode.length == 0 || !load(device) || meshSays == NULL || !meshSays(bitcode.bytes, bitcode.length, mesh, &groups)) {
        return [NSString stringWithFormat:@"there is no code of %@ that the driver reads", function.name];
    }
    *mostGroups = groups;
    return nil;
}

#pragma mark Programs kept

// Compiling takes long: Core Animation's general pair of functions three minutes on a Pi 5. So a pipeline's programs are kept
// as bytes under a name that is a digest of all they were made from: in the program's memory, since Metal's users make the same
// pipeline again and again, and with V3DCACHE=<folder> in the environment in a file there, which a later program finds, and
// which may come from another computer. Every pipeline's programs are read from such bytes, compiled just now or not: one way,
// which checks what it reads. A file has a digest before them (readFile()): these checks alone would take a file with a wrong bit for good.
//
// THE RULE OF NAMES (kRule). A name is made of all that makes another program, and of nothing else:
//   - the functions, by what they are (BroadcomV3D71Same.h), for each macOS brings the same ones in other bytes;
//   - the options; the kind of the GPU (v3dc_chip()); and the making of programs that the compiler is (struct v3dc_made), not which build;
//   - of the contents of buffers that a program was made for, the words that count (struct v3dc_used). What lies in the others is another in each process: a leftover, half an address.
// Which words count is known only when a program has been made. So beside a pipeline's programs there is a list of the kinds that there have been (kindsOf()), and the contents asked for
// are looked for under the name that they have by each of these. A list that is lost costs a program that is made once more.
// That a word that counts cannot be missing in a name is not a matter of luck: the compiler makes the program of these words alone (once_more() in compiler/known.c).
// Beside the programs stands what they were made from and by which rule (struct Origin), and whoever finds some compares that with what was asked for.
// An option more goes at the end of the numbers in a name, where 0 has to be what was before: noughts at the end say nothing (sumSome()), so the names stay as they are.

struct Kept {
    uint32_t magic, version, bytes, pipelineBytes;
    struct v3dc_pipeline pipeline; // its pointers mean nothing
    // then the three programs' instructions, then their uniforms: fragment, vertex, bin
};
enum { kMagic = 0x43443356, kMostOfEach = 1 << 20 };
enum { kReadsFrom = 60 }; // V3DC_VERSION from which on kept programs are read: later versions have added to the ends of the structures alone, and 0 there is "not said"

enum { kRule = 1, kOriginMagic = 0x4f443356 };
/// What programs were made from: the last bytes of what is kept of them. Before it stand the contents that they were made for, the words that count, and 0 in the place of the others
struct Origin {
    uint32_t magic, rule;
    uint32_t chip;                                       // v3dc_chip()
    uint32_t contents;                                   // bytes
    uint8_t making[16], sources[16];                     // struct v3dc_made: `sources` is for people who look for who made one
    uint8_t base[CC_SHA256_DIGEST_LENGTH];               // the functions and options: the name without the contents
};
/// What is asked for. `made` in the compiler's own making, or in one before it
struct Wanted {
    struct Origin origin;
    BOOL numbered;                                       // the making is known: else the names are good for this process alone
    const struct v3dc_known *known;                      // the contents, as they are now
    uint32_t count;
};

/// Whether the compiler's words are of something that may be otherwise the next time. It has no other such words: each want of memory has these in it, and nothing that it refuses has
static BOOL mayPass(const char *error)
{
    return strstr(error, "no memory") != NULL;
}

/// More than programsOf() and kernelOf() take. (Else they lack memory for what keep() and keepKernel() make)
static BOOL isTooLarge(const struct v3dc_program *program)
{
    return program->instructions > kMostOfEach || program->uniform_count > kMostOfEach;
}

static NSData *keep(const struct v3dc_pipeline *programs)
{
    const struct v3dc_program *three[3] = {&programs->fragment, &programs->vertex, &programs->bin};
    struct Kept head = {.magic = kMagic, .version = V3DC_VERSION, .pipelineBytes = sizeof(struct v3dc_pipeline), .pipeline = *programs};
    NSMutableData *bytes = [NSMutableData dataWithLength:sizeof(head)];
    for (int i = 0; i < 3; i++) {
        [bytes appendBytes:three[i]->code length:(NSUInteger)three[i]->instructions * sizeof(uint64_t)];
    }
    for (int i = 0; i < 3; i++) {
        [bytes appendBytes:three[i]->uniforms length:(NSUInteger)three[i]->uniform_count * sizeof(struct v3dc_uniform)];
    }
    head.pipeline.fragment.code = head.pipeline.vertex.code = head.pipeline.bin.code = NULL;
    head.pipeline.fragment.uniforms = head.pipeline.vertex.uniforms = head.pipeline.bin.uniforms = NULL;
    head.bytes = (uint32_t)bytes.length;
    memcpy(bytes.mutableBytes, &head, sizeof(head));
    return bytes;
}

/// The programs in one piece of memory, to free with free(). NULL: the bytes are not what keep() makes.
static struct v3dc_pipeline *programsOf(NSData *bytes)
{
    struct Kept head;
    if (bytes.length < sizeof(head)) {
        return NULL;
    }
    memcpy(&head, bytes.bytes, sizeof(head));
    struct v3dc_program *three[3] = {&head.pipeline.fragment, &head.pipeline.vertex, &head.pipeline.bin};
    if (head.magic != kMagic || head.version < kReadsFrom || head.version > V3DC_VERSION || head.pipelineBytes > sizeof(struct v3dc_pipeline)
        || head.pipelineBytes < offsetof(struct v3dc_pipeline, vertex_used) + sizeof(head.pipeline.vertex_used) || head.bytes > bytes.length
        || head.pipeline.version != head.version || head.pipeline.error[0] != 0 || head.pipeline.attribute_count > V3DC_ATTRIBUTES) {
        return NULL;
    }
    // (one of an earlier version: what has come since is not said)
    const size_t before = offsetof(struct Kept, pipeline) + head.pipelineBytes;
    memset((uint8_t *)&head + before, 0, sizeof(head) - before);
    head.pipeline.version = V3DC_VERSION;
    size_t rest = before;
    for (int i = 0; i < 3; i++) {
        if (three[i]->instructions > kMostOfEach || three[i]->uniform_count > kMostOfEach) {
            return NULL;
        }
        rest += (size_t)three[i]->instructions * sizeof(uint64_t) + (size_t)three[i]->uniform_count * sizeof(struct v3dc_uniform);
    }
    if (rest != head.bytes) { // (behind that stands what they were made from: isWanted())
        return NULL;
    }
    for (uint32_t i = 0; i < head.pipeline.attribute_count; i++) {
        if (head.pipeline.attributes[i].location >= V3DC_PLACES) {
            return NULL;
        }
    }
    // the names end, whatever the file has
    head.pipeline.vertex_name[sizeof(head.pipeline.vertex_name) - 1] = head.pipeline.fragment_name[sizeof(head.pipeline.fragment_name) - 1] = 0;
    const size_t first = (sizeof(struct v3dc_pipeline) + 7) & ~(size_t)7; // instructions are words of 64 bits
    struct v3dc_pipeline *programs = malloc(first + head.bytes - before);
    if (programs == NULL) {
        return NULL;
    }
    uint8_t *to = (uint8_t *)programs + first;
    memcpy(to, (const uint8_t *)bytes.bytes + before, head.bytes - before);
    for (int i = 0; i < 3; i++) {
        three[i]->code = (const uint64_t *)(void *)to;
        to += (size_t)three[i]->instructions * sizeof(uint64_t);
    }
    for (int i = 0; i < 3; i++) {
        three[i]->uniforms = (const struct v3dc_uniform *)(void *)to;
        to += (size_t)three[i]->uniform_count * sizeof(struct v3dc_uniform);
    }
    *programs = head.pipeline;
    return programs;
}

/// The same for a kernel: one program
struct KeptKernel {
    uint32_t magic, version, bytes, kernelBytes;
    struct v3dc_kernel kernel; // its pointers mean nothing
    // then the instructions, then the uniforms
};
enum { kKernelMagic = 0x4b443356 };

static NSData *keepKernel(const struct v3dc_kernel *kernel)
{
    struct KeptKernel head = {.magic = kKernelMagic, .version = V3DC_VERSION, .kernelBytes = sizeof(struct v3dc_kernel), .kernel = *kernel};
    NSMutableData *bytes = [NSMutableData dataWithLength:sizeof(head)];
    [bytes appendBytes:kernel->program.code length:(NSUInteger)kernel->program.instructions * sizeof(uint64_t)];
    [bytes appendBytes:kernel->program.uniforms length:(NSUInteger)kernel->program.uniform_count * sizeof(struct v3dc_uniform)];
    head.kernel.program.code = NULL;
    head.kernel.program.uniforms = NULL;
    head.bytes = (uint32_t)bytes.length;
    memcpy(bytes.mutableBytes, &head, sizeof(head));
    return bytes;
}

/// The kernel in one piece of memory, to free with free(). NULL: the bytes are not what keepKernel() makes.
static struct v3dc_kernel *kernelOf(NSData *bytes)
{
    struct KeptKernel head;
    if (bytes.length < sizeof(head)) {
        return NULL;
    }
    memcpy(&head, bytes.bytes, sizeof(head));
    struct v3dc_program *program = &head.kernel.program;
    const size_t before = offsetof(struct KeptKernel, kernel) + (size_t)head.kernelBytes;
    if (head.magic != kKernelMagic || head.version < kReadsFrom || head.version > V3DC_VERSION || head.kernelBytes > sizeof(struct v3dc_kernel)
        || head.kernelBytes < offsetof(struct v3dc_kernel, small_places) + sizeof(head.kernel.small_places) || head.bytes > bytes.length
        || head.kernel.version != head.version || head.kernel.error[0] != 0 || program->instructions > kMostOfEach || program->uniform_count > kMostOfEach
        || before + (size_t)program->instructions * sizeof(uint64_t) + (size_t)program->uniform_count * sizeof(struct v3dc_uniform) != head.bytes) {
        return NULL;
    }
    memset((uint8_t *)&head + before, 0, sizeof(head) - before); // (as in programsOf())
    head.kernel.version = V3DC_VERSION;
    head.kernel.name[sizeof(head.kernel.name) - 1] = 0;
    const size_t first = (sizeof(struct v3dc_kernel) + 7) & ~(size_t)7;
    struct v3dc_kernel *kernel = malloc(first + head.bytes - before);
    if (kernel == NULL) {
        return NULL;
    }
    uint8_t *to = (uint8_t *)kernel + first;
    memcpy(to, (const uint8_t *)bytes.bytes + before, head.bytes - before);
    program->code = (const uint64_t *)(void *)to;
    program->uniforms = (const struct v3dc_uniform *)(void *)(to + (size_t)program->instructions * sizeof(uint64_t));
    *kernel = head.kernel;
    return kernel;
}

/// Numbers of which there may be more in a later version: noughts at the end say nothing, so what has come since and is not used changes no name
static void sumSome(CC_SHA256_CTX *sum, const void *numbers, size_t length)
{
    const uint8_t *bytes = numbers;
    while (length != 0 && bytes[length - 1] == 0) {
        length--;
    }
    const uint32_t count = (uint32_t)length;
    CC_SHA256_Update(sum, &count, sizeof(count));
    CC_SHA256_Update(sum, bytes, count);
}

/// What each name begins with. `making`: the compiler's, or one before it; NULL: that is not known yet
static void beginName(CC_SHA256_CTX *sum, const char *kind, const uint8_t making[16])
{
    const uint32_t rule = kRule;
    CC_SHA256_Init(sum);
    CC_SHA256_Update(sum, kind, (CC_LONG)strlen(kind) + 1);
    CC_SHA256_Update(sum, &rule, sizeof(rule));
    if (making != NULL) {
        CC_SHA256_Update(sum, making, 16);
    }
}

/// A digest in 64 digits. `numbered`: the making is in it. A name in which it is not has another sign in front, by which no file or archive ever gets it: another compiler would find it there
static NSString *digitsOf(const uint8_t digest[CC_SHA256_DIGEST_LENGTH], BOOL numbered)
{
    char name[1 + 2 * CC_SHA256_DIGEST_LENGTH] = "-";
    for (size_t i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        name[1 + 2 * i] = "0123456789abcdef"[digest[i] >> 4];
        name[2 + 2 * i] = "0123456789abcdef"[digest[i] & 15];
    }
    return [[NSString alloc] initWithBytes:name + numbered length:sizeof(name) - numbered encoding:NSASCIIStringEncoding];
}

static NSString *digestOf(CC_SHA256_CTX *sum, BOOL numbered)
{
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, sum);
    return digitsOf(digest, numbered);
}

static BOOL isNumbered(NSString *name)
{
    return ![name hasPrefix:@"-"];
}

/// Which function some bitcode is, in 32 bytes
static NSData *sameOf(const void *bitcode, size_t bytes)
{
    NSMutableData *same = [NSMutableData dataWithLength:kBroadcomV3D71SameBytes];
    BroadcomV3D71Same(bitcode, bytes, same.mutableBytes);
    return same;
}

/// Which function it is, in 32 bytes, worked out once for each. No bytes: there is no function. Nil: Metal gives no bitcode for it
static NSData *sameFunction(id<MTLFunction> function)
{
    static const char key;
    if (function == nil) {
        return [NSData data];
    }
    NSData *known = objc_getAssociatedObject(function, &key);
    if (known == nil) {
        NSData *bitcode = bitcodeOf(function);
        if (bitcode.length == 0) {
            return nil;
        }
        objc_setAssociatedObject(function, &key, known = sameOf(bitcode.bytes, bitcode.length), OBJC_ASSOCIATION_RETAIN);
    }
    return known;
}

/// The same of functions that are linked: 32 bytes for each, by the list of their bitcode, which is there as long as its BroadcomV3D71Linked. A name is asked
/// for with the programs of every draw, and the module of a library may have half a megabyte
static os_unfair_lock linkedLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSValue *, NSData *> *linkedSame;

static void sumLinked(CC_SHA256_CTX *sum, const struct v3dc_linked *linked)
{
    CC_SHA256_Update(sum, &linked->count, sizeof(linked->count));
    if (linked->count == 0) {
        return;
    }
    os_unfair_lock_lock(&linkedLock);
    NSData *known = linkedSame[[NSValue valueWithPointer:linked->bitcode]];
    os_unfair_lock_unlock(&linkedLock);
    for (uint32_t k = 0; k < linked->count; k++) { // (those of a file of what was asked for are in no list)
        NSData *one = known == nil ? sameOf(linked->bitcode[k], linked->bytes[k]) : nil;
        CC_SHA256_Update(sum, linked->names[k], (CC_LONG)strlen(linked->names[k]) + 1);
        CC_SHA256_Update(sum, one != nil ? one.bytes : (const uint8_t *)known.bytes + kBroadcomV3D71SameBytes * k, kBroadcomV3D71SameBytes);
    }
}

uint32_t BroadcomV3D71Allowed(void)
{
    static uint32_t bits;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DALLOW");
        bits = said != NULL ? (uint32_t)strtoul(said, NULL, 0)
                            : V3DC_FOLDS | V3DC_MESHES | V3DC_TILE_DATA | V3DC_COMMANDS | V3DC_FUNCTION_TABLES | V3DC_PRINTS | V3DC_TRAPS | V3DC_KERNELS_AHEAD | V3DC_READS_ON | V3DC_WRITES_ON | V3DC_STREAMS;
        // Each of the newest has a start argument that takes it away again, to find a fault without another build. What programs hear with the first
        // two: supportsMeshShaders, supportsMeshShadersInICB; supportsFunctionPointers, supportsFunctionPointersFromRender. (All programs are compiled anew then.)
        const struct {
            const char *argument;
            uint32_t bit;
        } without[] = {{"v3dmeshes=0", V3DC_MESHES}, {"v3dlists=0", V3DC_COMMANDS}, {"v3dtables=0", V3DC_FUNCTION_TABLES}, {"v3dahead=0", V3DC_KERNELS_AHEAD}, {"v3dwords=0", V3DC_READS_ON | V3DC_WRITES_ON},
                       {"v3dstreams=0", V3DC_STREAMS}}; // (words all lanes share: from the stream of uniforms or looked up, whichever is quicker in the loop)
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        if (said == NULL && !BroadcomV3D71IsOn("V3DENDSEARLY", "v3dendsearly=0")) {
            bits |= V3DC_ENDS_AS_WRITTEN; // a fragment program goes on to its end though none of its 16 pixels is left
        }
        if (said == NULL && sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0) {
            for (size_t k = 0; k < sizeof(without) / sizeof(without[0]); k++) {
                bits &= strstr(arguments, without[k].argument) != NULL ? ~without[k].bit : ~0u;
            }
            bits |= strstr(arguments, "v3dsaves=0") != NULL ? V3DC_FIRST_ORDER : 0; // the order that saves registers
            bits |= strstr(arguments, "v3dshort=0") != NULL ? V3DC_DIVISIONS_AS_WRITTEN : 0; // short divisions of small numbers
            bits |= strstr(arguments, "v3dnarrow=0") != NULL ? V3DC_NARROW_AS_WRITTEN : 0; // bytes and 16-bit numbers one by one
            bits |= strstr(arguments, "v3dorder=0") != NULL ? V3DC_FIRST_SCHEDULE : 0; // instructions in the first order that is found
            bits |= strstr(arguments, "v3drows=0") != NULL ? V3DC_ROWS_AS_WRITTEN : 0; // a lookup for each row and each tap of a filter
            bits |= strstr(arguments, "v3dturns=0") != NULL ? V3DC_ONE_TABLE : 0; // one table, and two waits, in each round of a loop that fills it
            bits |= strstr(arguments, "v3difs=0") != NULL ? V3DC_IFS_AS_WRITTEN : 0; // ifs with one condition stay apart where something is calculated between them
            bits |= strstr(arguments, "v3dzeros=0") != NULL ? V3DC_ZEROS_AS_WRITTEN : 0; // atomics that change nothing are done too
            bits |= strstr(arguments, "v3dhalves=0") != NULL ? V3DC_HALVES_AS_WRITTEN : 0; // half floats kept as such in threadgroup memory
        }
    });
    return bits;
}

/// How long, and the bytes
static void sumWhole(CC_SHA256_CTX *sum, NSData *data)
{
    const uint32_t count = (uint32_t)data.length;
    CC_SHA256_Update(sum, &count, sizeof(count));
    CC_SHA256_Update(sum, data.bytes, count);
}

/// `making`: the one that the compiler is, or one before it, or NULL; `same`: sameFunction() of the kernel
static void baseOfKernel(uint8_t base[CC_SHA256_DIGEST_LENGTH], const uint8_t *making, NSData *same, const struct v3dc_kernel_options *options)
{
    CC_SHA256_CTX sum;
    beginName(&sum, "kernel", making);
    // every option, one by one: what lies between them in the structure is nobody's. (One more goes at the end, and 0 is what was before)
    const uint32_t numbers[] = {v3dc_chip(options->gpu_patch), options->allowed, options->size[0], options->size[1], options->size[2], options->wide, options->bounded, options->index_buffer,
                                options->index_bytes, options->after_objects, options->payload_bytes, options->near};
    sumSome(&sum, numbers, sizeof(numbers));
    sumSome(&sum, options->threadgroup_lengths, sizeof(options->threadgroup_lengths));
    sumSome(&sum, options->block, sizeof(options->block));
    sumSome(&sum, options->image_formats, sizeof(options->image_formats));
    sumSome(&sum, &options->mixing, sizeof(options->mixing)); // (it has no gaps)
    sumSome(&sum, options->fetches, sizeof(options->fetches));
    sumLinked(&sum, &options->linked);
    for (uint32_t i = 0; i < options->known_count; i++) {
        const uint32_t piece[3] = {options->known[i].buffer, options->known[i].offset, options->known[i].count};
        CC_SHA256_Update(&sum, piece, sizeof(piece));
        CC_SHA256_Update(&sum, options->known[i].bytes, options->known[i].count);
    }
    if (options->known_count != 0 || options->known_plain) {
        const uint8_t way[3] = {options->known_plain, options->known_apart, options->known_rounds};
        CC_SHA256_Update(&sum, way, sizeof(way));
    }
    sumWhole(&sum, same);
    CC_SHA256_Final(base, &sum);
}

/// The same for a pipeline, without the contents that its programs are made for: only where these lie. `vertex`, `fragment`: sameFunction() of each, no bytes for one that is not there
static void baseOf(uint8_t base[CC_SHA256_DIGEST_LENGTH], const uint8_t *making, NSData *vertex, NSData *fragment, const struct v3dc_options *options)
{
    CC_SHA256_CTX sum;
    beginName(&sum, "pipeline", making);
    // every option that makes other programs: programs for points, and for the formats of the textures written, are others. (One more goes at the end, and 0 is what was before)
    const uint32_t numbers[] = {v3dc_chip(options->gpu_patch), options->allowed, options->render_targets, options->float32_targets, options->samples, options->alpha_to_coverage,
                                options->vertex_wide, options->fragment_wide, options->points, options->layers, options->viewports, options->alpha_to_one, options->views,
                                options->stencil_alone, options->points_up, options->corners, options->fragment_near, options->of_tile, options->covers, options->alpha_test,
                                options->round_points, options->pixels, options->clips_off, options->fragment_way};
    sumSome(&sum, numbers, sizeof(numbers));
    sumSome(&sum, options->vertex_image_formats, sizeof(options->vertex_image_formats));
    sumSome(&sum, options->fragment_image_formats, sizeof(options->fragment_image_formats));
    sumSome(&sum, options->packed_attributes, sizeof(options->packed_attributes));
    sumSome(&sum, &options->patch, sizeof(options->patch)); // (it has no gaps)
    sumSome(&sum, &options->vertex_mixing, sizeof(options->vertex_mixing)); // (likewise)
    sumSome(&sum, &options->fragment_mixing, sizeof(options->fragment_mixing));
    sumSome(&sum, &options->targets, sizeof(options->targets));
    sumWhole(&sum, vertex);
    sumWhole(&sum, fragment);
    sumLinked(&sum, &options->vertex_linked);
    sumLinked(&sum, &options->fragment_linked);
    CC_SHA256_Update(&sum, &options->known_count, sizeof(options->known_count));
    for (uint32_t i = 0; i < options->known_count; i++) {
        const uint32_t piece[4] = {options->known[i].fragment, options->known[i].buffer, options->known[i].offset, options->known[i].count};
        CC_SHA256_Update(&sum, piece, sizeof(piece));
    }
    CC_SHA256_Final(base, &sum);
}

// Numbers that move. SwiftUI's renderer has among the contents that decide its functions' way a word that one way takes for flags and another one for a plain number, and that number is not always the
// same: values between 8.34 and 8.42 were seen. Each was a program of its own, 17 to 37 ms on a Pi. The compiler can leave such a number open (v3dc_options.fragment_moves): it makes the
// program without it, so that this is right for each, and says which uniforms are to have it. So when programs were made for contents that differ from others of late in nothing but such numbers, one more
// is made beside, with these open. If that is, with the present numbers put in, word for word the one that was just made, it is kept, and whoever comes with other numbers has these put in: a few
// words in a list, and the very program that would be made. If it is another one, all stays as it was.

//
// It is off: the open program is right for each number, as it was made without any, but not always the very one that is made for it, and then it is not certain that both give the same bits. Two things are not asked:
// - of which kind a number is. The compiler goes by its sign, by whether it is below 1, and by whether it is whole (enum fp_class_bit in Mesa's nir_range_analysis.h). Opened with 1.7, asked for -0.001: another program.
// - whether the word is used for a number with a fraction alone. One that a function takes for a whole number or for bits stays open in the library too, and may be the same for the number at hand by chance.
// When the library refuses the second and names go by the first, this can be YES. Until then tools/counts.sh and tools/found.sh do not ask for it either; `counts.sh moves` does, and finds such numbers.
static const BOOL kOpensNumbers = NO;

enum { kOpenWord = 0x3f9e3779 }; // stands in names, and beside the programs, for whatever number is there

/// Whether all of these words are numbers in whose place others may stand. Of none: yes. (So a program with open numbers that is kept from before is not used either while it is off)
static BOOL areNumbers(const struct v3dc_known *known, uint32_t count, const struct v3dc_used *moves)
{
    for (uint32_t bit = 0; bit < 32 * V3DC_USED_WORDS; bit++) {
        uint32_t word;
        if ((moves->words[bit / 32] >> bit % 32 & 1) != 0 && (!kOpensNumbers || !v3dc_word_of(known, count, bit, &word) || !v3dc_moves(word))) {
            return NO;
        }
    }
    return YES;
}

/// The numbers of these contents into programs that were made without them: from then on they are like any others, for these contents alone. NO: they are not those that would be made
static BOOL putIn(struct v3dc_pipeline *programs, const struct v3dc_known *known, uint32_t count)
{
    static const struct v3dc_used none;
    // (the uniforms are in the programs' own memory: programsOf())
    if (!v3dc_put_in((struct v3dc_uniform *)programs->fragment.uniforms, programs->fragment.uniform_count, &programs->fragment_moves, known, count)
        || !v3dc_put_in((struct v3dc_uniform *)programs->vertex.uniforms, programs->vertex.uniform_count, &none, known, count)
        || !v3dc_put_in((struct v3dc_uniform *)programs->bin.uniforms, programs->bin.uniform_count, &none, known, count)) {
        return NO;
    }
    programs->fragment_moves = none;
    return YES;
}

void BroadcomV3D71Counting(uint8_t *to, const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Used *used)
{
    uint32_t bits[2] = {0, 0}; // of the vertex function's pieces, and of the fragment function's: struct v3dc_used
    for (uint32_t i = 0; i < count; i++) {
        const struct v3dc_used *of = known[i].fragment ? &used->fragment : &used->vertex;
        uint32_t *const bit = &bits[known[i].fragment];
        memcpy(to, known[i].bytes, known[i].count);
        for (uint32_t at = 0; at < known[i].count; at += 4, ++*bit) {
            if (*bit < 32 * V3DC_USED_WORDS && (of->words[*bit / 32] & 1u << *bit % 32) == 0) {
                memset(to + at, 0, MIN(known[i].count - at, 4));
            } else if (known[i].fragment && *bit < 32 * V3DC_USED_WORDS && (used->moves.words[*bit / 32] & 1u << *bit % 32) != 0 && known[i].count - at >= 4) {
                // (only for a number: a word that is none stays, whatever is asked for, or other contents would have its name)
                uint32_t word;
                memcpy(&word, to + at, 4);
                word = v3dc_moves(word) ? kOpenWord : word;
                memcpy(to + at, &word, 4);
            }
        }
        to += known[i].count;
    }
}

/// What is asked for, in the names of a making: the compiler's or one before it
static struct Wanted wantedIn(const uint8_t *making, const struct v3dc_known *known, uint32_t count, uint32_t gpuPatch)
{
    struct Wanted wanted = {.origin = {.magic = kOriginMagic, .rule = kRule, .chip = v3dc_chip(gpuPatch)}, .numbered = making != NULL, .known = known, .count = count};
    for (uint32_t i = 0; i < count; i++) {
        wanted.origin.contents += known[i].count;
    }
    if (making != NULL) {
        memcpy(wanted.origin.making, making, sizeof(wanted.origin.making));
        memcpy(wanted.origin.sources, itsMade()->sources, sizeof(wanted.origin.sources));
    }
    return wanted;
}

static const struct BroadcomV3D71Used kAllOfThem = {.fragment = {{~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u}}, .vertex = {{~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u}}};
_Static_assert(V3DC_USED_WORDS == 8, "a word for each");

/// The name of the programs for the contents that are asked for, if they go by `used` of them; and `contents`: these words, with noughts in the place of the others. Without contents it is the
/// digest of the rest
static NSString *nameFor(const struct Wanted *wanted, const struct BroadcomV3D71Used *used, NSData *__strong *contents)
{
    *contents = nil;
    if (wanted->origin.contents == 0) {
        return digitsOf(wanted->origin.base, wanted->numbered);
    }
    NSMutableData *counting = [NSMutableData dataWithLength:wanted->origin.contents];
    BroadcomV3D71Counting(counting.mutableBytes, wanted->known, wanted->count, used);
    CC_SHA256_CTX sum;
    beginName(&sum, "contents", NULL); // (the making is in what follows)
    CC_SHA256_Update(&sum, wanted->origin.base, sizeof(wanted->origin.base));
    sumSome(&sum, used, sizeof(*used)); // (there may be more to say of a kind one day)
    sumWhole(&sum, counting);
    *contents = counting;
    return digestOf(&sum, wanted->numbered);
}

/// And that of the list of its kinds: kindsOf()
static NSString *nameOfKinds(const struct Wanted *wanted)
{
    CC_SHA256_CTX sum;
    beginName(&sum, "kinds", NULL);
    CC_SHA256_Update(&sum, wanted->origin.base, sizeof(wanted->origin.base));
    return digestOf(&sum, wanted->numbered);
}

/// How many of the bytes that are kept are the programs themselves: both kinds have that in their third number. What is behind them says what they were made from
static size_t bytesOfPrograms(NSData *bytes)
{
    uint32_t head[3] = {0};
    if (bytes.length >= sizeof(head)) {
        memcpy(head, bytes.bytes, sizeof(head));
    }
    return MIN(head[2], bytes.length);
}

/// What keep() or keepKernel() made, with what it was made from behind it
static NSData *withOrigin(NSData *programs, const struct Wanted *wanted, NSData *contents)
{
    NSMutableData *all = [NSMutableData dataWithCapacity:programs.length + contents.length + sizeof(wanted->origin)];
    [all appendBytes:programs.bytes length:bytesOfPrograms(programs)];
    [all appendData:contents ?: [NSData data]];
    [all appendBytes:&wanted->origin length:sizeof(wanted->origin)];
    return all;
}

/// Whether what is kept was made from what is asked for. Its name says so too; but a name is made here, and a mistake in that would be a wrong picture
static BOOL isWanted(NSData *bytes, const struct Wanted *wanted, NSData *contents)
{
    const size_t programs = bytesOfPrograms(bytes);
    struct Origin origin;
    if (programs == 0 || bytes.length - programs != contents.length + sizeof(origin) || contents.length != wanted->origin.contents) {
        return NO;
    }
    const uint8_t *behind = (const uint8_t *)bytes.bytes + programs;
    memcpy(&origin, behind + contents.length, sizeof(origin));
    memcpy(origin.sources, wanted->origin.sources, sizeof(origin.sources)); // (whichever made it)
    return memcmp(&origin, &wanted->origin, sizeof(origin)) == 0 && (contents.length == 0 || memcmp(behind, contents.bytes, contents.length) == 0);
}

/// The programs that are kept, if they are those that are asked for, with the numbers that they leave open put in; to free with free(). NULL: they are not, or they are damaged
static struct v3dc_pipeline *wantedOf(NSData *bytes, const struct Wanted *wanted, const struct BroadcomV3D71Used *used, NSData *contents)
{
    struct v3dc_pipeline *programs = isWanted(bytes, wanted, contents) ? programsOf(bytes) : NULL;
    static const struct v3dc_used none;
    if (programs != NULL && ((contents != nil && (memcmp(&programs->fragment_used, &used->fragment, sizeof(used->fragment)) != 0 || memcmp(&programs->vertex_used, &used->vertex, sizeof(used->vertex)) != 0))
                             || memcmp(&programs->fragment_moves, contents != nil ? &used->moves : &none, sizeof(none)) != 0 || !putIn(programs, wanted->known, wanted->count))) {
        free(programs);
        return NULL;
    }
    return programs;
}

static os_unfair_lock keptLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSData *> *kept;

static os_unfair_lock foldersLock = OS_UNFAIR_LOCK_INIT; // for whoever looks for one of the two folders below
static NSString *folderRefused; // why programs are kept nowhere, or nil. With that lock

/// Where programs are kept between one program's run and the next: the folder that V3DCACHE names, for tools; without it the
/// user's own folder for such things, where Metal keeps its own too (each user has one, WindowServer's included). An empty
/// V3DCACHE: nowhere.
/// A program in a sandbox may mostly write there only into the folder with its own bundle's name, as Metal does for every program (browsers' GPU processes
/// are such): it has its programs there, for itself alone.
static NSString *usableFolder(NSString *folder)
{
    if (mkdir(folder.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
        return nil;
    }
    return access(folder.fileSystemRepresentation, R_OK | W_OK | X_OK) == 0 ? folder : nil;
}

static enum Look lookForFolder(NSString **folder, NSString **refused)
{
    const char *named = getenv("V3DCACHE");
    if (named != NULL) {
        *folder = named[0] != 0 ? @(named) : nil;
        return *folder != nil ? kThere : kNever;
    }
    char users[PATH_MAX] = "";
    if (confstr(_CS_DARWIN_USER_CACHE_DIR, users, sizeof(users)) == 0) {
        *refused = [NSString stringWithFormat:@"this user has no folder for caches: %s", strerror(errno)];
        return kNotNow;
    }
    NSString *const all = [@(users) stringByAppendingPathComponent:@"BroadcomV3D71"], *const name = NSBundle.mainBundle.bundleIdentifier;
    *folder = usableFolder(all);
    int why = *folder == nil ? errno : 0, then = why;
    if (*folder == nil && name.length > 0 && name.pathComponents.count == 1 && ![name hasPrefix:@"."]) {
        NSString *const own = [@(users) stringByAppendingPathComponent:name];
        *folder = usableFolder(own) != nil ? usableFolder([own stringByAppendingPathComponent:@"BroadcomV3D71"]) : nil;
        then = *folder == nil ? errno : 0;
    }
    if (*folder != nil) {
        return kThere;
    }
    *refused = [NSString stringWithFormat:@"%@ cannot be used: %s", all, strerror(why)];
    return why == EPERM && then == EPERM ? kNever : kNotNow; // (what a sandbox says; a full disk, or a folder that nobody has made yet, says something else)
}

/// Looked for when it is needed, and once a minute at most as long as it cannot be used
static NSString *folderOfKept(void)
{
    static NSString *there; // which stays, once it is
    static enum Look look = kNotNow;
    static struct BroadcomV3D71Again again;
    if (__builtin_expect(there != nil, YES)) {
        return there;
    }
    BOOL late = NO;
    os_unfair_lock_lock(&foldersLock);
    if (look == kNotNow && BroadcomV3D71IsDue(&again)) {
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        NSString *folder = nil, *refused = nil;
        look = lookForFolder(&folder, &refused);
        folderRefused = refused;
        if (look == kThere) {
            late = again.next != 0;
            BroadcomV3D71IsThere(&again, kBroadcomV3D71FailedFolder);
            atomic_thread_fence(memory_order_release); // (it is read without the lock)
            there = folder;
        } else if (look == kNotNow) {
            BroadcomV3D71FailedForNow(&again, kBroadcomV3D71FailedFolder, began);
            again.next = began + 60 * NSEC_PER_SEC;
        }
    }
    os_unfair_lock_unlock(&foldersLock);
    if (late) {
        keepFunctionsInFolder();
    }
    return there;
}

static NSString *whyNoFolder(void)
{
    os_unfair_lock_lock(&foldersLock);
    NSString *const refused = folderRefused;
    os_unfair_lock_unlock(&foldersLock);
    return refused;
}

/// For tools: a folder in the one of kept programs, if the environment has `variable` or the boot arguments have `argument`, for programs that
/// launchd starts. Else nil
static NSString *folderForTools(const char *variable, const char *argument, NSString *name)
{
    char arguments[1024] = "";
    size_t size = sizeof(arguments) - 1;
    if (getenv(variable) == NULL && (sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, argument) == NULL)) {
        return nil;
    }
    NSString *folder = [folderOfKept() stringByAppendingPathComponent:name];
    return folder != nil && (mkdir(folder.fileSystemRepresentation, 0700) == 0 || errno == EEXIST) ? folder : nil;
}

/// The bitcode of functions that do not compile goes here. Linked functions with them.
static NSString *failedFolder(void)
{
    static dispatch_once_t once;
    static NSString *folder;
    dispatch_once(&once, ^{
        folder = folderForTools("V3DFAILED", "v3dfailed=1", @"failed");
    });
    return folder;
}

void BroadcomV3D71KeepFailedJob(NSString *(^dump)(void), NSString *why)
{
    NSString *folder = failedFolder();
    static _Atomic unsigned count;
    const unsigned n = folder != nil ? atomic_fetch_add(&count, 1) : 99;
    if (n < 16) {
        [[NSString stringWithFormat:@"# %@\n%@", why, dump()] writeToFile:[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"job-%u-%02u.txt", getpid(), n]]
                                                            atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}

void BroadcomV3D71KeepFailed(id<MTLFunction> function, NSArray<id<MTLFunction>> *linked)
{
    NSString *folder = failedFolder();
    if (folder == nil || function == nil) {
        return;
    }
    for (id<MTLFunction> f in [@[function] arrayByAddingObjectsFromArray:linked ?: @[]]) {
        if ([(id)f respondsToSelector:@selector(bitcodeData)]) {
            NSString *name = f.name.length != 0 ? f.name : [NSString stringWithFormat:@"unnamed-%p", (__bridge void *)f];
            [(NSData *)[(id)f bitcodeData] writeToFile:[folder stringByAppendingPathComponent:[name stringByAppendingString:@".bc"]] atomically:YES];
        }
    }
}

/// What the process has kept lately. In two halves: when the newer is full the older goes, with what nobody has asked for since. So a process
/// that has made thousands of programs, as WindowServer may in days, still keeps its last ones.
enum { kMostKept = 512, kMostKeptBytes = 16 << 20 }; // of each half
static NSMutableDictionary<NSString *, NSData *> *keptBefore;
static NSUInteger keptLength;

static void keepLocked(NSString *name, NSData *bytes)
{
    if (kept[name] != nil) {
        return;
    }
    if (kept == nil || kept.count >= kMostKept || keptLength + bytes.length > kMostKeptBytes) {
        keptBefore = kept;
        kept = [NSMutableDictionary new];
        keptLength = 0;
    }
    kept[name] = bytes;
    keptLength += bytes.length;
}

static void keepBytes(NSString *name, NSData *bytes)
{
    os_unfair_lock_lock(&keptLock);
    keepLocked(name, bytes);
    os_unfair_lock_unlock(&keptLock);
}

static NSData *keptBytes(NSString *name)
{
    os_unfair_lock_lock(&keptLock);
    NSData *bytes = kept[name];
    if (bytes == nil && (bytes = keptBefore[name]) != nil) {
        keepLocked(name, bytes);
    }
    os_unfair_lock_unlock(&keptLock);
    return bytes;
}

/// What a file of kept programs, or of a function's keys, has before them
struct FileHead {
    char magic[8];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH]; // of the file's name and of all bytes after this
};
static const char kFileMagic[8] = "V3Dkept";
enum { kMostFileBytes = 128 << 20 }; // more than kMostOfEach allows is no file of ours

static struct FileHead headOf(NSString *name, const void *bytes, size_t count)
{
    struct FileHead head;
    memcpy(head.magic, kFileMagic, sizeof(head.magic));
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    CC_SHA256_Update(&sum, name.UTF8String, (CC_LONG)strlen(name.UTF8String));
    CC_SHA256_Update(&sum, bytes, (CC_LONG)count);
    CC_SHA256_Final(head.digest, &sum);
    return head;
}

/// A file or folder of that user's that nobody else may write
static BOOL onlyFor(const struct stat *is, uid_t owner)
{
    return is->st_uid == owner && (is->st_mode & (S_IWGRP | S_IWOTH)) == 0;
}

/// What writeKept() put into the file for that name. Nil: there is no such file, or it is not as it was written. A disk may lose a part of
/// it, and anything may write into the folder. Programs with a wrong bit would go to the GPU, or end this process while a draw is written
/// with them; and as WindowServer finds the same file at each start, nobody could log in any more. So nothing of a file is used before its
/// digest is right. The caller makes the programs again and writes the file anew. `ours`: in the folder that this process writes into, too.
/// `owner`, unless NULL: only a file of this user's that nobody else may write, and no link: for one that has a digest too may have been made to do harm
static NSData *readFile(NSString *file, NSString *name, BOOL ours, const uid_t *owner)
{
    // (not to wait for what is no plain file)
    const int from = file != nil ? open(file.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (owner != NULL ? O_NOFOLLOW : 0)) : -1;
    if (from < 0) {
        return nil;
    }
    NSMutableData *bytes = nil;
    struct FileHead head;
    struct stat is;
    if (fstat(from, &is) == 0 && S_ISREG(is.st_mode) && is.st_size > (off_t)sizeof(head) && is.st_size <= kMostFileBytes
        && (owner == NULL || onlyFor(&is, *owner))
        && read(from, &head, sizeof(head)) == (ssize_t)sizeof(head)) {
        const size_t count = (size_t)is.st_size - sizeof(head);
        bytes = [NSMutableData dataWithLength:count];
        size_t done = 0;
        for (ssize_t got = 1; bytes != nil && done < count && got > 0; done += got > 0 ? (size_t)got : 0) {
            got = read(from, (uint8_t *)bytes.mutableBytes + done, count - done);
        }
        const struct FileHead right = headOf(name, bytes.bytes, count);
        if (done != count || memcmp(&head, &right, sizeof(head)) != 0) {
            bytes = nil;
        } else if (ours && labs(time(NULL) - is.st_mtimespec.tv_sec) > 24 * 60 * 60) {
            futimes(from, NULL); // asked for today: see cleanKept(). (Where the folder is only to be read, nothing happens)
        }
    }
    close(from);
    return bytes;
}

/// Programs that came with the plug-in, Contents/Resources/Programs in the bundle, in files as the kept ones are (tools/given.sh puts them there). An
/// app in a sandbox has a folder for caches of its own, and so has each user: without these each of them compiles what all others have compiled.
/// Only who may replace the plug-in may write here, and what may load the plug-in may read it. Nil: none came, or V3DCACHE is empty
static NSString *folderOfGiven(void)
{
    static NSString *there;
    static _Atomic uint64_t next; // when it is looked for again: once a minute, as nothing tells a bundle without such programs from one that cannot be read now
    const uint64_t now = there != nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (there != nil || now < atomic_load_explicit(&next, memory_order_relaxed)) {
        return there;
    }
    BOOL late = NO;
    os_unfair_lock_lock(&foldersLock);
    if (there == nil && now >= atomic_load(&next)) {
        const char *named = getenv("V3DCACHE");
        NSString *here = [[NSBundle bundleForClass:[BroadcomV3D71Device class]].bundlePath stringByAppendingPathComponent:@"Contents/Resources/Programs"];
        if ((named == NULL || named[0] != 0) && here != nil && access(here.fileSystemRepresentation, X_OK) == 0) {
            late = atomic_load(&next) != 0;
            atomic_thread_fence(memory_order_release);
            there = here;
        }
        atomic_store(&next, now + 60 * NSEC_PER_SEC);
    }
    os_unfair_lock_unlock(&foldersLock);
    if (late) {
        keepFunctionsInFolder();
    }
    return there;
}

// THE FOLDER OF ROOT'S PROGRAMS. Each user has a folder of kept programs, and a new user's is empty. So what a process of root's compiles goes into a second folder besides, which every
// process may read: the setup of macOS shows its first pages as root and the last ones as the new user, with the same functions, and has no time to compile them twice.
// Whoever writes a file there gives programs to the GPU in the name of whoever reads it: they see the memory that this process has for the GPU, and can hold the GPU up. No digest helps against
// that, as anybody can make one. So the folder and each file have to be root's, and nobody else may write them; and the folder lies in one that is root's alone, or another user could make it
// first (as in /Library/Caches). WindowServer does without: it has the pictures of all programs, and one that ends lets nobody log in.
struct Shared {
    NSString *folder;
    uid_t owner; // root
};

/// V3DSHARED=<folder>:<user's number> in the environment, for tests, which are not root: root's processes do not look at it. And with V3DCACHE there is none else
static struct Shared sharedPlace(void)
{
    static struct Shared place;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = geteuid() != 0 ? getenv("V3DSHARED") : NULL, *colon = said != NULL ? strrchr(said, ':') : NULL;
        if (colon != NULL && colon != said) {
            place = (struct Shared){[[NSString alloc] initWithBytes:said length:(NSUInteger)(colon - said) encoding:NSUTF8StringEncoding], (uid_t)strtoul(colon + 1, NULL, 10)};
        } else if (said == NULL && getenv("V3DCACHE") == NULL) {
            place = (struct Shared){@"/Library/Application Support/BroadcomV3D71", 0};
        }
        if (BroadcomV3D71IsWindowServer()) {
            place.folder = nil;
        }
    });
    return place;
}

/// Whether nobody else may put another folder in its place, or make it
static BOOL liesWell(struct Shared place)
{
    struct stat above;
    return place.folder != nil && stat(place.folder.stringByDeletingLastPathComponent.fileSystemRepresentation, &above) == 0 && onlyFor(&above, place.owner);
}

/// Whether the folder is there and as it has to be, and so the one that it lies in
static BOOL isShared(struct Shared place)
{
    struct stat is;
    return liesWell(place) && lstat(place.folder.fileSystemRepresentation, &is) == 0 && S_ISDIR(is.st_mode) && onlyFor(&is, place.owner);
}

/// Root's programs, or nil. Looked for once a minute as long as they are not there: a process of root's may make the folder while this one runs
static NSString *folderOfShared(void)
{
    static NSString *there;
    static _Atomic uint64_t next;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock);
    const uint64_t now = there != nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (there == nil && now >= atomic_load(&next)) {
        const struct Shared place = sharedPlace();
        there = isShared(place) ? place.folder : nil;
        atomic_store(&next, now + 60 * NSEC_PER_SEC);
    }
    NSString *const folder = there;
    os_unfair_lock_unlock(&lock);
    return folder;
}

static atomic_bool tookShared; // for the log

static void noteShared(BroadcomV3D71Device *device)
{
    if (atomic_exchange(&tookShared, false)) {
        noteOnce(device, [NSString stringWithFormat:@"programs that root has compiled are taken from %@", sharedPlace().folder]);
    }
}

static void writeLater(size_t bytes, void (^write)(void));
static void writeShared(NSString *file, NSString *name, NSData *bytes);

enum Place { kOwn, kGiven, kShared };
/// The bytes of that name out of a folder: the process's own, that of what came with the plug-in, or root's. `kind`: what the file's name has behind .v3dc
static NSData *readFrom(enum Place where, NSString *name, const char *kind)
{
    NSString *folder = !isNumbered(name) ? nil : where == kOwn ? folderOfKept() : where == kGiven ? folderOfGiven() : folderOfShared();
    const uid_t root = sharedPlace().owner;
    NSData *const bytes = folder != nil ? readFile([NSString stringWithFormat:@"%@/%@.v3dc%s", folder, name, kind], name, where == kOwn, where == kShared ? &root : NULL) : nil;
    if (bytes != nil && where == kShared) {
        atomic_store(&tookShared, true);
    } else if (bytes != nil && where == kOwn && sharedPlace().folder != nil && geteuid() == root) {
        // root has it from a time when there was no such folder, or somebody has emptied that, or the file there is damaged
        NSString *const file = [NSString stringWithFormat:@"%@.v3dc%s", name, kind];
        if (readFile([sharedPlace().folder stringByAppendingPathComponent:file], name, NO, &root) == nil) {
            writeLater(bytes.length, ^{ writeShared(file, name, bytes); });
        }
    }
    return bytes;
}

/// The same from the first of them that has it. `came`, unless NULL: with the plug-in, which needs no folder of its own
static NSData *readKept(NSString *name, const char *kind, BOOL *came)
{
    NSData *bytes = readFrom(kOwn, name, kind);
    if (bytes == nil && (bytes = readFrom(kGiven, name, kind)) != nil && came != NULL) {
        *came = YES;
    }
    return bytes ?: readFrom(kShared, name, kind);
}

enum From { kNowhere, kMemory, kFolder, kPlugin, kRoot };
/// The bytes of a name for which `right` says YES: what the process has in its memory, in its own folder, what came with the plug-in, or what root has compiled. A file that is damaged, or of something else, is passed over
static NSData *elsewhere(NSString *name, enum From *from, BOOL (^right)(NSData *bytes))
{
    for (enum From where = kMemory; where <= kRoot; where++) {
        NSData *bytes = where == kMemory ? keptBytes(name) : readFrom(where == kFolder ? kOwn : where == kPlugin ? kGiven : kShared, name, "");
        if (bytes != nil && right(bytes)) {
            *from = where;
            return bytes;
        }
    }
    *from = kNowhere;
    return nil;
}

struct KeptFile {
    char name[128]; // a digest in 64 digits, and .v3dc or .v3dcc, .v3dcf, .v3dck, .v3dcn, .v3dcu, .v3dcw; or as isToldName() has it
    off_t bytes;
    time_t asked;
};

static int longestUnasked(const void *a, const void *b)
{
    const time_t x = ((const struct KeptFile *)a)->asked, y = ((const struct KeptFile *)b)->asked;
    return x < y ? -1 : x > y;
}

/// By its whole path: there are sandboxes that let a program call unlink(), but not unlinkat()
static BOOL takeAway(NSString *folder, const char *name)
{
    char path[PATH_MAX];
    const int length = snprintf(path, sizeof(path), "%s/%s", folder.fileSystemRepresentation, name);
    if (length < 0 || (size_t)length >= sizeof(path)) {
        errno = ENAMETOOLONG;
        return NO;
    }
    return unlink(path) == 0;
}

/// Takes files out of the folder if all together have more than `most` bytes, until they have three quarters of that: those first that nobody
/// has asked for the longest (readFile() says when). What another making of programs has left, nobody asks for: it would stay for ever.
/// By size and not by age, as a Pi without a battery for its clock may start in another year. Only files with names as fileOf() gives them.
/// Other processes may read, write and clean the same folder: a file that is open is still read to its end, and one that is gone is made anew.
static void cleanKept(NSString *folder, off_t most)
{
    DIR *all = opendir(folder.fileSystemRepresentation);
    if (all == NULL) {
        return;
    }
    struct KeptFile *files = NULL;
    size_t count = 0, room = 0;
    off_t bytes = 0;
    for (struct dirent *entry; (entry = readdir(all)) != NULL;) {
        const size_t digits = strspn(entry->d_name, "0123456789abcdef");
        const char *end = entry->d_name + digits;
        struct stat is;
        if (digits != 2 * CC_SHA256_DIGEST_LENGTH || strncmp(end, ".v3dc", 5) != 0
            || fstatat(dirfd(all), entry->d_name, &is, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISREG(is.st_mode)) {
            continue;
        }
        if (strlen(end) > 6) { // writeWhole()'s, of a process that ended while it wrote: nobody writes one for an hour
            if (strcmp(end + strlen(end) - 4, ".new") == 0 && is.st_mtimespec.tv_sec < time(NULL) - 3600) {
                takeAway(folder, entry->d_name);
            }
            continue;
        }
        if (count == room) {
            struct KeptFile *more = realloc(files, (room = room * 2 + 256) * sizeof(*files));
            if (more == NULL) {
                break;
            }
            files = more;
        }
        strlcpy(files[count].name, entry->d_name, sizeof(files[count].name));
        files[count].bytes = is.st_size;
        files[count++].asked = is.st_mtimespec.tv_sec;
        bytes += is.st_size;
    }
    if (bytes > most) {
        qsort(files, count, sizeof(*files), longestUnasked);
        for (size_t i = 0; i < count && bytes > most / 4 * 3; i++) {
            if (takeAway(folder, files[i].name) || errno == ENOENT) {
                bytes -= files[i].bytes;
            }
        }
    }
    free(files);
    closedir(all);
}

/// Once in a process, when it first writes a file, by a thread that nobody waits for. A folder that V3DCACHE names is its owner's to clean, but for
/// V3DCACHEMOST=<bytes> in the environment, which is for tests and holds for either folder.
static void cleanKeptOnce(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DCACHEMOST");
        const off_t most = said != NULL ? strtoll(said, NULL, 10) : getenv("V3DCACHE") != NULL ? 0 : (off_t)128 << 20;
        NSString *folder = folderOfKept();
        if (most > 0 && folder != nil) {
            // Not while the program begins (but for tests). And nothing of ours runs at QOS_CLASS_BACKGROUND: with all processors busy such a thread may wait for its turn for seconds, and for that long
            // a program stands that puts another one in its own place (exec): macOS has every thread of the old one run once more, to end.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, said != NULL ? 0 : 20 * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                @autoreleasepool {
                    cleanKept(folder, most);
                }
            });
        }
    });
}

/// The file, whole or not there at all: under another name first. Not by NSData, which calls fsync(): a program whose sandbox refuses that
/// call kept none. A file that a power cut has damaged is noticed by whoever reads it.
static BOOL writeWhole(NSString *file, NSData *bytes, mode_t mode, NSError **error)
{
    static atomic_uint count;
    NSString *aside = [NSString stringWithFormat:@"%@.%d-%u.new", file, getpid(), atomic_fetch_add(&count, 1)];
    const char *path = aside.fileSystemRepresentation;
    int failed = 0;
    const int to = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (to < 0) {
        failed = errno;
    } else {
        if (mode != 0600 && fchmod(to, mode) != 0) { // (whatever this process's umask is)
            failed = errno;
        }
        const char *next = bytes.bytes;
        for (size_t left = bytes.length; left != 0 && failed == 0;) {
            const ssize_t written = write(to, next, left);
            if (written > 0) {
                next += written;
                left -= (size_t)written;
            } else if (written == 0 || errno != EINTR) {
                failed = written == 0 ? EIO : errno;
            }
        }
        if (close(to) != 0 && failed == 0 && errno != EINTR) {
            failed = errno;
        }
        if (failed == 0 && rename(path, file.fileSystemRepresentation) != 0) {
            failed = errno;
        }
        if (failed != 0) {
            unlink(path);
        }
    }
    if (failed != 0 && error != NULL) {
        *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failed userInfo:nil];
    }
    return failed == 0;
}

#pragma mark What a told picture writes

// Whoever asked for it takes it away, or it goes by itself: BroadcomV3D71Compiler.h
static const off_t kMostTold = (off_t)1 << 30, kLeastFree = (off_t)5 << 30;
enum { kShareOfDisk = 20, kToldSeconds = 7 * 24 * 3600 };

/// Whether a name is like this one, where # stands for digits
static BOOL isLike(const char *name, const char *like)
{
    for (; *like != 0; like++) {
        const size_t digits = strspn(name, "0123456789");
        if (*like == '#' ? digits == 0 || digits > 10 : *name != *like) {
            return NO;
        }
        name += *like == '#' ? digits : 1;
    }
    return *name == 0;
}

/// The names that we give there, also those of files that a process did not write to their end (writeWhole())
static BOOL isToldName(const char *name)
{
    return isLike(name, "picture-#-#-#.txt") || isLike(name, "holds-#-#-T#-#x#-#.raw") || isLike(name, "picture-#-#-#.txt.#-#.new") || isLike(name, "holds-#-#-T#-#x#-#.raw.#-#.new");
}

/// Takes files that we wrote out of the folder: all that are older than `before`, and then the oldest until those that stay have `most` bytes together. Returns how many they have; -1: it cannot be read.
/// Files of others stay, and so do folders and links, whatever their names are
static off_t cleanTold(NSString *folder, off_t most, time_t before)
{
    DIR *all = opendir(folder.fileSystemRepresentation);
    if (all == NULL) {
        return -1;
    }
    struct KeptFile *files = NULL;
    size_t count = 0, room = 0;
    off_t bytes = 0;
    for (struct dirent *entry; (entry = readdir(all)) != NULL;) {
        struct stat is;
        if (!isToldName(entry->d_name) || fstatat(dirfd(all), entry->d_name, &is, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISREG(is.st_mode) || is.st_uid != geteuid()
            || (is.st_mtimespec.tv_sec < before && takeAway(folder, entry->d_name))) {
            continue;
        }
        bytes += is.st_size;
        if (count == room) {
            struct KeptFile *more = realloc(files, (room = room * 2 + 256) * sizeof(*files));
            if (more == NULL) {
                break;
            }
            files = more;
        }
        strlcpy(files[count].name, entry->d_name, sizeof(files[count].name));
        files[count].bytes = is.st_size;
        files[count++].asked = is.st_mtimespec.tv_sec;
    }
    if (bytes > most) {
        qsort(files, count, sizeof(*files), longestUnasked);
        for (size_t i = 0; i < count && bytes > most; i++) {
            if (takeAway(folder, files[i].name) || errno == ENOENT) {
                bytes -= files[i].bytes;
            }
        }
    }
    free(files);
    closedir(all);
    return bytes;
}

/// The folder "told", which has to be one and this user's own: a link there could lead anywhere
static NSString *toldFolder(BOOL makes, NSString *__autoreleasing *why)
{
    NSString *const kept = folderOfKept(), *const folder = [kept stringByAppendingPathComponent:@"told"];
    if (folder == nil) {
        *why = whyNoFolder() ?: @"there is no folder for it";
        return nil;
    }
    struct stat is;
    if ((makes && mkdir(folder.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) || lstat(folder.fileSystemRepresentation, &is) != 0) {
        *why = [NSString stringWithFormat:@"%@: %s", folder, strerror(errno)];
        return nil;
    }
    if (!S_ISDIR(is.st_mode) || is.st_uid != geteuid()) {
        *why = [folder stringByAppendingString:@" is no folder of this user's own"];
        return nil;
    }
    return folder;
}

/// What is free of the disk that the folder is on, and what it has in all. V3DTOLDDISK=<bytes free>,<bytes in all>, for tests: as if it were so
static BOOL diskOf(NSString *folder, off_t *left, off_t *all)
{
    const char *said = getenv("V3DTOLDDISK");
    if (said != NULL) {
        return sscanf(said, "%lld,%lld", left, all) == 2;
    }
    struct statfs disk;
    if (statfs(folder.fileSystemRepresentation, &disk) != 0) {
        return NO;
    }
    *left = (off_t)disk.f_bavail * disk.f_bsize;
    *all = (off_t)disk.f_blocks * disk.f_bsize;
    return YES;
}

/// How much is in the folder it looks once for each `picture`, as others may write there too. (A picture has a hundred jobs, and the folder may have thousands of files)
static NSString *keepTold(NSString *name, NSData *bytes, int picture, NSString *__autoreleasing *why)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static off_t has;
    static int looked; // (pictures count from 1)
    NSString *const folder = toldFolder(YES, why);
    if (folder == nil) {
        return nil;
    }
    off_t left = 0, all = 0;
    if (!diskOf(folder, &left, &all)) {
        *why = [NSString stringWithFormat:@"nobody says how much of the disk is free: %s", strerror(errno)];
        return nil;
    }
    const off_t wanted = (off_t)bytes.length, least = MAX(kLeastFree, all / kShareOfDisk), most = MIN(kMostTold, left / kShareOfDisk);
    if (left - wanted < least) {
        *why = [NSString stringWithFormat:@"%.1f GB of the disk's %.0f are free, and with less than %.1f nothing is written", left / 1e9, all / 1e9, least / 1e9];
        return nil;
    }
    NSString *const file = [folder stringByAppendingPathComponent:name];
    struct stat is;
    if (lstat(file.fileSystemRepresentation, &is) == 0 && !S_ISREG(is.st_mode)) {
        *why = [file stringByAppendingString:@" is there, and no file"];
        return nil;
    }
    NSError *error = nil;
    os_unfair_lock_lock(&lock);
    has = picture != looked ? cleanTold(folder, LLONG_MAX, 0) : has;
    looked = picture;
    if (has + wanted > most && wanted <= most) { // (a little more goes than has to, so that the next need not look again)
        has = cleanTold(folder, MIN(most - wanted, most / 4 * 3), 0);
    }
    const BOOL fits = has >= 0 && has + wanted <= most, wrote = fits && writeWhole(file, bytes, 0600, &error);
    has += wrote ? wanted : 0;
    const off_t there = has;
    os_unfair_lock_unlock(&lock);
    if (!wrote) {
        *why = error.localizedDescription ?: there < 0 ? [folder stringByAppendingString:@" cannot be read"]
            : [NSString stringWithFormat:@"it has %.1f MB, and all of them together may have %.1f: %.1f are there", wanted / 1e6, most / 1e6, there / 1e6];
        return nil;
    }
    return file;
}

NSUInteger BroadcomV3D71KeepToldJob(int picture, unsigned number, BroadcomV3D71Job *job, NSString *__autoreleasing *folder, NSString *__autoreleasing *why)
{
    if (job.told == nil || job.told->draws == nil) {
        return 0;
    }
    NSString *file = nil, *not = nil;
    NSUInteger length = 0;
    @autoreleasepool {
        NSData *const text = [job.dumpWithoutPictures dataUsingEncoding:NSUTF8StringEncoding];
        length = text.length;
        NSString *because = nil;
        file = text != nil ? keepTold([NSString stringWithFormat:@"picture-%d-%d-%02u.txt", getpid(), picture, number], text, picture, &because) : nil;
        not = because;
    }
    *why = file == nil ? not ?: @"there is no memory for its text" : *why;
    *folder = file.stringByDeletingLastPathComponent ?: *folder;
    return file != nil ? length : 0;
}

NSString *BroadcomV3D71KeepToldBytes(NSString *name, NSData *bytes, NSString *__autoreleasing *why)
{
    static _Atomic int counted;
    return keepTold(name, bytes, -1 - atomic_fetch_add(&counted, 1), why); // (each by itself)
}

void BroadcomV3D71TakeOldToldAway(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *why = nil, *const folder = toldFolder(NO, &why);
        if (folder != nil) {
            cleanTold(folder, LLONG_MAX, time(NULL) - kToldSeconds);
        }
    });
}

#pragma mark Programs in the folder

static NSData *joinedKinds(NSData *first, NSData *second);

enum { kMostShared = 64 << 20 };
/// By a process of root's: the same file into the folder that all may read (struct Shared), which it makes if there is none. Whatever is wrong with that folder, the programs are in the process's own.
/// Not on a volume in memory, as macOS's installer and the page for FileVault's password have one: there it would only take memory. Nor numbers of single draws (.v3dcn)
static void writeShared(NSString *file, NSString *name, NSData *bytes)
{
    const struct Shared place = sharedPlace();
    struct statfs volume;
    if (geteuid() != place.owner || !liesWell(place) || [file hasSuffix:@"n"]
        || statfs(place.folder.stringByDeletingLastPathComponent.fileSystemRepresentation, &volume) != 0 || strcmp(volume.f_fstypename, "tmpfs") == 0) {
        return;
    }
    const char *path = place.folder.fileSystemRepresentation;
    if (mkdir(path, 0755) == 0) {
        const int made = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (made >= 0) {
            fchmod(made, 0755); // (whatever this process's umask is)
            close(made);
        }
    }
    if (!isShared(place)) {
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ // as cleanKeptOnce()
            @autoreleasepool {
                cleanKept(place.folder, kMostShared);
            }
        });
    });
    NSString *const to = [place.folder stringByAppendingPathComponent:file.lastPathComponent];
    NSData *const all = [file hasSuffix:@"u"] ? joinedKinds(bytes, readFile(to, name, NO, &place.owner)) : bytes; // (another program of root's has its kinds there)
    const struct FileHead head = headOf(name, all.bytes, all.length);
    NSMutableData *whole = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [whole appendData:all];
    writeWhole(to, whole, 0644, NULL);
}

/// NO: the folder does not take it. (What a compiler has made that is another than the names say is written nowhere: load() has said so)
static BOOL writeKept(NSString *file, NSString *name, NSData *bytes, NSError **error)
{
    if (anotherCompiler) {
        return YES;
    }
    cleanKeptOnce();
    writeShared(file, name, bytes);
    const struct FileHead head = headOf(name, bytes.bytes, bytes.length);
    NSMutableData *whole = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [whole appendData:bytes];
    return writeWhole(file, whole, 0600, error);
}

/// The same, and the log says if the folder does not take it. (By the folder's name: by the file's each program would be a sentence of its own)
static void writeOrSay(BroadcomV3D71Device *device, NSString *file, NSString *name, NSData *bytes)
{
    NSError *error = nil;
    if (!writeKept(file, name, bytes, &error)) {
        [device say:[NSString stringWithFormat:@"programs are not kept for the next start: %@ takes no file: %@", file.stringByDeletingLastPathComponent, error.localizedDescription]];
    }
}

static NSString *fileOf(NSString *name)
{
    NSString *folder = isNumbered(name) ? folderOfKept() : nil;
    return folder == nil ? nil : [NSString stringWithFormat:@"%@/%@.v3dc", folder, name];
}

static _Atomic int compiling; // programs, and files that are being written: a tool waits for them at its end
static _Atomic size_t waiting; // bytes that are held until they are written
enum { kMostWaiting = 32 << 20 };

/// With a folder named to keep programs in, a program that ends waits for what is being compiled and written: a tool that has drawn its frames
/// with the small programs would else never leave the large one there. V3DNOWAIT=1: it does not, for tests of a program that waits by itself
static void waitsAtTheEnd(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (getenv("V3DCACHE") != NULL && getenv("V3DNOWAIT") == NULL && folderOfKept() != nil) {
            atexit_b(^{
                while (atomic_load(&compiling) > 0) {
                    usleep(10000);
                }
            });
        }
    });
}

/// Files are written one after the other by a thread of their own, of low rank: a draw may be waiting for whoever has compiled, and a card, or a disk that is busy or fails, takes its time.
/// A process that ends before that makes the program once more. `bytes`: what is held for it. If a disk takes nothing any more the memory for that has an end, and what comes then is not kept
static void writeLater(size_t bytes, void (^write)(void))
{
    static dispatch_queue_t writer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        writer = dispatch_queue_create("BroadcomV3D71.kept", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    if (atomic_fetch_add(&waiting, bytes) > kMostWaiting) {
        atomic_fetch_sub(&waiting, bytes);
        return;
    }
    waitsAtTheEnd();
    atomic_fetch_add(&compiling, 1);
    dispatch_async(writer, ^{
        const char *const late = getenv("V3DWRITESLATE"); // =<milliseconds> before each file, for tests of what a program does that ends: a busy disk
        if (late != NULL) {
            usleep((useconds_t)atoi(late) * 1000);
        }
        @autoreleasepool {
            write();
        }
        atomic_fetch_sub(&waiting, bytes);
        atomic_fetch_sub(&compiling, 1);
    });
}

/// For tests, which count files, and for BroadcomV3D71Ahead, which ends behind it: when this comes back, all is written that was to be by now
void BroadcomV3D71AllIsWritten(void)
{
    while (atomic_load(&compiling) > 0) {
        usleep(1000);
    }
}

#pragma mark Kinds of contents

// Of a pipeline whose programs are made for the contents of its buffers: which words of these its programs go by, one kind after the other, the newest first. In memory for as long as the
// process lives, and in a file beside the programs (<name>.v3dcu), which each process reads once, and again before it compiles: another one may have added a kind.

enum { kKindsMagic = 0x55443356, kMostKinds = 32, kMostLists = 1024 };
struct Kinds {
    uint32_t magic, count, each, nothing; // `each`: bytes of one. A version that has more to say of a kind puts that at the end, and 0 there is "not said"
    // then so many struct BroadcomV3D71Used, each as long as it was in the version that wrote it
};

static NSData *listOfKinds(const struct BroadcomV3D71Used *of, uint32_t count)
{
    const struct Kinds head = {.magic = kKindsMagic, .count = count, .each = sizeof(*of)};
    NSMutableData *list = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [list appendBytes:of length:count * sizeof(*of)];
    return list;
}

/// How many there are, into `of`. 0: none, or these bytes are no such list. (Of a later version: none, as what it says more of them is not known here)
static uint32_t kindsIn(NSData *list, struct BroadcomV3D71Used of[kMostKinds])
{
    const struct Kinds *kinds = list.bytes;
    if (list.length < sizeof(*kinds) || kinds->magic != kKindsMagic || kinds->count > kMostKinds || kinds->each > sizeof(*of) || kinds->each < 2 * sizeof(struct v3dc_used)
        || list.length != sizeof(*kinds) + (size_t)kinds->count * kinds->each) {
        return 0;
    }
    memset(of, 0, kMostKinds * sizeof(*of));
    for (uint32_t i = 0; i < kinds->count; i++) {
        memcpy(&of[i], (const uint8_t *)(kinds + 1) + i * (size_t)kinds->each, kinds->each);
    }
    return kinds->count;
}

/// The first list, and what the second one has besides
static NSData *joinedKinds(NSData *first, NSData *second)
{
    struct BroadcomV3D71Used all[kMostKinds];
    uint32_t have = 0;
    for (int k = 0; k < 2; k++) {
        struct BroadcomV3D71Used from[kMostKinds];
        const uint32_t count = kindsIn(k == 0 ? first : second, from);
        for (uint32_t i = 0; i < count; i++) {
            BOOL there = NO;
            for (uint32_t j = 0; j < have && !there; j++) {
                there = memcmp(&all[j], &from[i], sizeof(from[i])) == 0;
            }
            if (!there && have < kMostKinds) {
                all[have++] = from[i];
            }
        }
    }
    return listOfKinds(all, have);
}

BOOL BroadcomV3D71IsKinds(NSData *bytes)
{
    uint32_t magic = 0;
    if (bytes.length >= sizeof(struct Kinds)) {
        memcpy(&magic, bytes.bytes, sizeof(magic));
    }
    return magic == kKindsMagic;
}

NSData *BroadcomV3D71JoinedKinds(NSData *first, NSData *second)
{
    return joinedKinds(first, second);
}

static os_unfair_lock kindsLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSData *> *kindsKnown;

/// Adds to what the process knows, `first` in front, and gives all of it
static NSData *addKinds(NSString *name, NSData *first)
{
    os_unfair_lock_lock(&kindsLock);
    if (kindsKnown == nil || (kindsKnown.count >= kMostLists && kindsKnown[name] == nil)) {
        kindsKnown = [NSMutableDictionary dictionary]; // whoever has so many begins anew, with the files
    }
    NSData *const all = joinedKinds(first, kindsKnown[name]);
    kindsKnown[name] = all;
    os_unfair_lock_unlock(&kindsLock);
    return all;
}

/// `anew`: another process may have written since
static NSData *kindsOf(NSString *name, BOOL anew)
{
    os_unfair_lock_lock(&kindsLock);
    NSData *const known = kindsKnown[name];
    os_unfair_lock_unlock(&kindsLock);
    if (known != nil && !anew) {
        return known;
    }
    NSData *const own = joinedKinds(readFrom(kOwn, name, "u"), readFrom(kShared, name, "u"));
    return addKinds(name, known == nil ? joinedKinds(own, readFrom(kGiven, name, "u")) : own);
}

#pragma mark Functions as read

// Core Animation's general function takes a Pi a second to read, and every process that draws reads it: for its first contents that no
// program is kept for. So the compiler's own form of the large functions is in the folder beside the programs (<name>.v3dcf, 0.6 MB
// for that one), which is read in a twentieth of the time.

/// They mean something to the sources alone that they were read with, not to a making of programs: another one may make the same of them
static NSString *nameOfFunction(const uint64_t name[2])
{
    CC_SHA256_CTX sum;
    beginName(&sum, "function", made != NULL ? made->sources : NULL);
    CC_SHA256_Update(&sum, name, 16);
    return digestOf(&sum, made != NULL);
}

static void *findFunction(const uint64_t given[2], size_t *count)
{
    @autoreleasepool {
        NSString *name = nameOfFunction(given);
        NSData *bytes = readKept(name, "f", NULL);
        void *copy = bytes.length != 0 ? malloc(bytes.length) : NULL;
        if (copy != NULL) {
            memcpy(copy, bytes.bytes, bytes.length);
            *count = bytes.length;
        }
        return copy;
    }
}

static void keepFunction(const uint64_t given[2], const void *data, size_t count)
{
    @autoreleasepool {
        NSString *name = nameOfFunction(given);
        NSString *file = [fileOf(name) stringByAppendingString:@"f"];
        NSData *bytes = file != nil ? [NSData dataWithBytes:data length:count] : nil;
        if (bytes != nil) {
            writeLater(count, ^{ writeKept(file, name, bytes, NULL); }); // (that the folder takes no files is said with the programs)
        }
    }
}

/// Once the compiler is loaded, its number known, and there is a folder: whichever of these comes last
static void keepFunctionsInFolder(void)
{
    if (atomic_load(&loaded) == kThere + 1 && keepFunctions != NULL && made != NULL && !atomic_load(&otherSources) && (folderOfKept() != nil || folderOfGiven() != nil || folderOfShared() != nil)) {
        keepFunctions(findFunction, keepFunction);
    }
}

#pragma mark Archives

// A pipeline may name archives (BroadcomV3D71Archive.h), which are looked in before all else. What comes from one stays with the pipelines that name it: it goes
// neither into the process's own memory of programs nor into the folder, for the file may be anybody's.

NSData *BroadcomV3D71Making(void)
{
    return anotherCompiler || made == NULL ? nil : [NSData dataWithBytes:made->making length:sizeof(made->making)];
}

BOOL BroadcomV3D71ReadsMaking(uint32_t version, const uint8_t making[16])
{
    if (version < kReadsFrom || version > V3DC_VERSION || made == NULL) {
        return NO;
    }
    BOOL known = memcmp(making, made->making, sizeof(made->making)) == 0;
    for (uint32_t i = 0; i < made->before_count; i++) {
        known |= memcmp(making, made->before[i].making, sizeof(made->before[i].making)) == 0;
    }
    return known;
}

void BroadcomV3D71LoadCompiler(BroadcomV3D71Device *device)
{
    knowsCompiler(device);
}

/// The bytes of that name in the archives that are looked in now, the first for which `right` says YES. Nil: there are none
static NSData *archived(NSString *name, BOOL (^right)(NSData *bytes))
{
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    for (id archive in looking != nil ? looking->archives : nil) {
        const BOOL ours = [archive isKindOfClass:[BroadcomV3D71BinaryArchive class]] || [archive isKindOfClass:[BroadcomV3D71ArchivedPrograms class]];
        NSData *bytes = ours ? [archive bytesOf:name] : nil;
        if (bytes != nil && right(bytes)) {
            return bytes;
        }
    }
    return nil;
}

/// Whether what is not in the archives may be had in another way. NO is noted: the pipeline is not made then.
static BOOL elsewhereToo(void)
{
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    if (looking == nil || !looking->only) {
        return YES;
    }
    looking->missed = YES;
    return NO;
}

/// For the archive that a pipeline is being added to
static void take(NSString *name, NSData *bytes)
{
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    if (looking != nil && isNumbered(name)) {
        looking->taken[name] = bytes;
    }
}

static id notMade(void)
{
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    if (looking != nil) {
        looking->failed = YES;
    }
    return nil;
}

/// The names of the programs that were asked for, by the pipelines that they are of: an archive takes those that a draw or a dispatch had made, too. Under
/// keptLock. (Names alone. The programs are kept for as long as others are, or in the folder.)
static NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *madeFor;
static NSUInteger madeCount;
enum { kMostMade = 16384 };
static NSMutableDictionary<NSString *, NSNumber *> *notBefore; // likewise: full and best programs that could not be made, and when that may be tried again (failedBehind())
static NSMutableSet<NSString *> *bestAsked; // likewise: kernels whose best program is being made, or waits for its turn (BroadcomV3D71AsksForBest())
static NSMutableSet<NSString *> *firstOnly; // likewise: kernels whose best program is not made yet (BroadcomV3D71CompileKernelSoon())

static void remember(NSString *pipeline, NSString *name)
{
    os_unfair_lock_lock(&keptLock);
    if (madeFor == nil || madeCount >= kMostMade) {
        madeFor = [NSMutableDictionary dictionary];
        madeCount = 0;
    }
    NSMutableSet<NSString *> *names = madeFor[pipeline];
    if (names == nil) {
        madeFor[pipeline] = names = [NSMutableSet set];
    }
    if (![names containsObject:name]) {
        [names addObject:name];
        madeCount++;
    }
    os_unfair_lock_unlock(&keptLock);
}

NSDictionary<NSString *, NSData *> *BroadcomV3D71ProgramsOf(NSString *pipeline, NSArray *archives)
{
    os_unfair_lock_lock(&keptLock);
    NSSet<NSString *> *names = [madeFor[pipeline] copy];
    const BOOL waits = [firstOnly intersectsSet:names ?: [NSSet set]];
    os_unfair_lock_unlock(&keptLock);
    if (waits) {
        BroadcomV3D71WaitsForBehind();
    }
    BROADCOMV3D71_LOOKING(looking, archives);
    NSMutableDictionary<NSString *, NSData *> *programs = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        if ([name hasSuffix:@"u"]) { // a list of kinds: rememberFor()
            NSString *const list = [name substringToIndex:name.length - 1];
            programs[list] = kindsOf(list, NO);
            continue;
        }
        // (an archive's last: nobody has looked at its bytes here, and those that were refused have been compiled since)
        programs[name] = keptBytes(name) ?: readKept(name, "", NULL) ?: archived(name, ^BOOL(NSData *bytes) { return YES; });
    }
    return programs;
}

/// Every list of kinds that the archives have under that name, joined
static NSData *archivedKinds(NSString *name)
{
    __block NSData *all = nil;
    archived(name, ^BOOL(NSData *bytes) {
        all = joinedKinds(all, bytes);
        return NO; // (all of them)
    });
    return all;
}

/// A name for all programs of a pipeline: made from what the pipeline says, without what a draw adds to that
static NSString *pipelineOf(id<MTLFunction> vertex, id<MTLFunction> fragment, struct v3dc_options options)
{
    options.vertex_wide = options.fragment_wide = 0;
    options.vertex_mixing = options.fragment_mixing = (struct v3dc_mixing){0};
    options.points = options.points_up = options.layers = options.viewports = options.stencil_alone = options.fragment_near = options.pixels = false;
    options.targets.unorm8 = 0;
    options.patch.any_start = 0;
    options.corners = 0; // indices and strips have another number here, and the attributes with it (V3DC_UNSHARED)
    if (options.patch.kind == V3DC_PATCH_NONE) {
        memset(options.patch.fetches, 0, sizeof(options.patch.fetches));
    }
    memset(options.vertex_image_formats, 0, sizeof(options.vertex_image_formats));
    memset(options.fragment_image_formats, 0, sizeof(options.fragment_image_formats));
    options.known_count = 0;
    uint8_t base[CC_SHA256_DIGEST_LENGTH];
    baseOf(base, made != NULL ? made->making : NULL, sameFunction(vertex), sameFunction(fragment), &options);
    return digitsOf(base, made != NULL);
}

/// The same for a kernel's
static NSString *pipelineOfKernel(id<MTLFunction> function, struct v3dc_kernel_options options)
{
    memset(options.size, 0, sizeof(options.size));
    memset(options.threadgroup_lengths, 0, sizeof(options.threadgroup_lengths));
    memset(options.image_formats, 0, sizeof(options.image_formats));
    memset(options.block, 0, sizeof(options.block));
    options.mixing = (struct v3dc_mixing){0};
    options.wide = 0;
    options.bounded = 0;
    options.near = false;
    uint8_t base[CC_SHA256_DIGEST_LENGTH];
    baseOfKernel(base, made != NULL ? made->making : NULL, sameFunction(function), &options);
    return digitsOf(base, made != NULL);
}

static struct v3dc_options optionsOf(BroadcomV3D71Device *device, struct BroadcomV3D71Targets drawn)
{
    struct v3dc_options options = {.version = V3DC_VERSION, .gpu_patch = device.info->patch, .allowed = BroadcomV3D71Allowed(), .render_targets = drawn.present, .float32_targets = drawn.floats,
                                   .samples = MAX(drawn.samples, (uint8_t)1), .alpha_to_coverage = drawn.alphaToCoverage, .points = drawn.points,
                                   .points_up = drawn.points && drawn.pointsUp, .alpha_test = drawn.alphaTest, .round_points = drawn.roundPoints, .pixels = drawn.pixels, .clips_off = drawn.clipsOff,
                                   .layers = drawn.layers, .viewports = drawn.viewports, .alpha_to_one = drawn.alphaToOne, .views = drawn.views,
                                   .stencil_alone = drawn.stencilAlone, .fragment_near = drawn.near, .vertex_wide = drawn.wideVertex, .fragment_wide = drawn.wideFragment,
                                   .vertex_mixing = drawn.mixingVertex, .fragment_mixing = drawn.mixingFragment};
    options.targets = drawn.kinds;
    memcpy(options.vertex_image_formats, drawn.imageFormats[0], sizeof(options.vertex_image_formats));
    memcpy(options.fragment_image_formats, drawn.imageFormats[1], sizeof(options.fragment_image_formats));
    memcpy(options.packed_attributes, drawn.packedAttributes, sizeof(options.packed_attributes));
    options.patch = drawn.patch;
    options.corners = drawn.corners;
    options.covers = drawn.covers;
    options.of_tile = drawn.ofTile;
    options.vertex_linked = drawn.vertexLinked != nil ? drawn.vertexLinked.list : (struct v3dc_linked){0};
    options.fragment_linked = drawn.fragmentLinked != nil ? drawn.fragmentLinked.list : (struct v3dc_linked){0};
    return options;
}

NSString *BroadcomV3D71NameOfPipeline(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, struct BroadcomV3D71Targets drawn)
{
    return knowsCompiler(device) ? drawn.madeFrom ?: pipelineOf(vertex, fragment, optionsOf(device, drawn)) : nil;
}

void BroadcomV3D71Adds(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, struct BroadcomV3D71Targets drawn)
{
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    NSString *name = looking != nil && looking->pipelines != nil ? BroadcomV3D71NameOfPipeline(device, vertex, fragment, drawn) : nil;
    if (name != nil) {
        [looking->pipelines addObject:name];
    }
}

#pragma mark What is asked for

// For tools: with V3DASKED in the environment, or the boot argument v3dasked=1, a process writes down whatever it has to compile, whole, with the functions
// and the options, into "asked" in its folder of kept programs (<name>.v3dca). tools/given.sh makes the programs of such files on any Mac, with any build
// of this version of the compiler and for each kind of the GPU, to go with the plug-in; tools/profile.sh trains the compiler with them. Not the programs
// themselves are taken from a Pi: their names hold for one build and one kind of GPU. The files have macOS's and programs' functions in them.

enum Asked { kAskedPipeline = 1, kAskedKernel, kAskedCheck, kAskedKeys };
struct AskedHead {
    uint32_t version, kind, functions, optionBytes;
    char process[32]; // who asked first
    // Then the options as they are in memory, their pointers 0, and each with its length in 32 bits before it: of each function its name, its
    // MTLFunctionType and its bitcode; of each linked function its name with the 0 at its end, and its bitcode; the known contents
};

static void addPiece(NSMutableData *to, const void *bytes, size_t length)
{
    const uint32_t count = (uint32_t)length;
    [to appendBytes:&count length:sizeof(count)];
    [to appendBytes:bytes length:count];
}

static void addLinked(NSMutableData *to, const struct v3dc_linked *linked)
{
    for (uint32_t i = 0; i < linked->count; i++) {
        addPiece(to, linked->names[i], strlen(linked->names[i]) + 1);
        addPiece(to, linked->bitcode[i], linked->bytes[i]);
    }
}

static void ask(enum Asked kind, NSString *name, NSArray<id<MTLFunction>> *functions, const struct v3dc_options *options, const struct v3dc_kernel_options *kernel)
{
    static dispatch_once_t once;
    static NSString *folder;
    dispatch_once(&once, ^{
        folder = folderForTools("V3DASKED", "v3dasked=1", @"asked");
    });
    NSString *file = [folder stringByAppendingFormat:@"/%@.v3dca", name];
    if (file == nil || access(file.fileSystemRepresentation, F_OK) == 0) {
        return;
    }
    struct AskedHead head = {.version = V3DC_VERSION, .kind = kind, .functions = (uint32_t)functions.count,
                             .optionBytes = options != NULL ? sizeof(*options) : kernel != NULL ? sizeof(*kernel) : 0};
    strlcpy(head.process, getprogname() ?: "", sizeof(head.process));
    NSMutableData *bytes = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    if (options != NULL) {
        struct v3dc_options plain = *options;
        plain.vertex_linked = (struct v3dc_linked){.count = options->vertex_linked.count};
        plain.fragment_linked = (struct v3dc_linked){.count = options->fragment_linked.count};
        for (uint32_t i = 0; i < V3DC_KNOWN; i++) {
            plain.known[i].bytes = NULL;
        }
        [bytes appendBytes:&plain length:sizeof(plain)];
    } else if (kernel != NULL) {
        struct v3dc_kernel_options plain = *kernel;
        plain.linked = (struct v3dc_linked){.count = kernel->linked.count};
        plain.known = NULL; // (none of those is ever asked for)
        plain.known_count = 0;
        plain.known_plain = plain.known_apart = false;
        plain.known_rounds = 0;
        [bytes appendBytes:&plain length:sizeof(plain)];
    }
    for (id<MTLFunction> function in functions) {
        NSData *bitcode = bitcodeOf(function);
        const uint32_t type = (uint32_t)function.functionType;
        const char *called = function.name.UTF8String ?: "";
        addPiece(bytes, called, strlen(called));
        addPiece(bytes, &type, sizeof(type));
        addPiece(bytes, bitcode.bytes, bitcode.length);
    }
    if (options != NULL) {
        addLinked(bytes, &options->vertex_linked);
        addLinked(bytes, &options->fragment_linked);
        for (uint32_t i = 0; i < options->known_count; i++) {
            addPiece(bytes, options->known[i].bytes, options->known[i].count);
        }
    } else if (kernel != NULL) {
        addLinked(bytes, &kernel->linked);
    }
    const struct FileHead sum = headOf(name, bytes.bytes, bytes.length);
    NSMutableData *whole = [NSMutableData dataWithBytes:&sum length:sizeof(sum)];
    [whole appendData:bytes];
    writeWhole(file, whole, 0600, NULL);
}

/// A function as such a file has it: what is asked of one here
@interface BroadcomV3D71AskedFunction : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) MTLFunctionType functionType;
@property(nonatomic) NSData *bitcodeData;
@end
@implementation BroadcomV3D71AskedFunction
@end

/// The next piece. Nil: the file ends before it does
static NSData *nextPiece(NSData *all, size_t *at)
{
    uint32_t count = 0;
    if (all.length - *at < sizeof(count)) {
        return nil;
    }
    memcpy(&count, (const uint8_t *)all.bytes + *at, sizeof(count));
    if (count > all.length - *at - sizeof(count)) {
        return nil;
    }
    NSData *piece = [all subdataWithRange:NSMakeRange(*at + sizeof(count), count)];
    *at += sizeof(count) + count;
    return piece;
}

enum { kMostLinked = 256 };
struct AskedLinked {
    const char *names[kMostLinked];
    const void *bitcode[kMostLinked];
    size_t bytes[kMostLinked];
};

/// `held` keeps the pieces
static BOOL readLinked(NSData *all, size_t *at, struct v3dc_linked *linked, struct AskedLinked *into, NSMutableArray<NSData *> *held)
{
    if (linked->count > kMostLinked) {
        return NO;
    }
    for (uint32_t i = 0; i < linked->count; i++) {
        NSData *name = nextPiece(all, at), *bitcode = nextPiece(all, at);
        if (name.length == 0 || ((const char *)name.bytes)[name.length - 1] != 0 || bitcode == nil) {
            return NO;
        }
        [held addObjectsFromArray:@[name, bitcode]];
        into->names[i] = name.bytes;
        into->bitcode[i] = bitcode.bytes;
        into->bytes[i] = bitcode.length;
    }
    linked->names = into->names;
    linked->bitcode = into->bitcode;
    linked->bytes = into->bytes;
    return YES;
}

static const struct v3dc_pipeline *compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, const struct v3dc_options *given,
                                           NSString *madeFrom, NSString **why, BOOL *never);

NSString *BroadcomV3D71MakeAsked(BroadcomV3D71Device *device, NSString *file, BOOL *made)
{
    *made = NO;
    NSData *all = readFile(file, file.lastPathComponent.stringByDeletingPathExtension, NO, NULL);
    struct AskedHead head;
    if (all.length < sizeof(head)) {
        return nil;
    }
    memcpy(&head, all.bytes, sizeof(head));
    head.process[sizeof(head.process) - 1] = 0;
    // (of an earlier version too: options have only been added at the ends since, and 0 is what was before)
    const size_t most = head.kind == kAskedPipeline ? sizeof(struct v3dc_options) : head.kind == kAskedKeys ? 0 : sizeof(struct v3dc_kernel_options);
    if (head.version < kReadsFrom || head.version > V3DC_VERSION || head.kind < kAskedPipeline || head.kind > kAskedKeys || head.optionBytes > most
        || (head.version == V3DC_VERSION && head.optionBytes != most) || head.optionBytes > all.length - sizeof(head) || head.functions == 0
        || head.functions > (head.kind == kAskedPipeline ? 2 : 1)) {
        return nil;
    }
    size_t at = sizeof(head) + head.optionBytes;
    NSMutableArray<BroadcomV3D71AskedFunction *> *functions = [NSMutableArray array];
    for (uint32_t i = 0; i < head.functions; i++) {
        BroadcomV3D71AskedFunction *function = [BroadcomV3D71AskedFunction new];
        NSData *name = nextPiece(all, &at), *type = nextPiece(all, &at);
        function.bitcodeData = nextPiece(all, &at);
        if (name == nil || type.length != sizeof(uint32_t) || function.bitcodeData == nil) {
            return nil;
        }
        function.name = [[NSString alloc] initWithData:name encoding:NSUTF8StringEncoding] ?: @"";
        function.functionType = *(const uint32_t *)type.bytes;
        [functions addObject:function];
    }
    id<MTLFunction> const first = (id<MTLFunction>)functions.firstObject, second = functions.count > 1 ? (id<MTLFunction>)functions[1] : nil;
    NSMutableArray<NSData *> *held __attribute__((objc_precise_lifetime)) = [NSMutableArray array];
    struct AskedLinked linked[2];
    if (head.kind == kAskedPipeline) {
        struct v3dc_options options;
        memset(&options, 0, sizeof(options));
        memcpy(&options, (const uint8_t *)all.bytes + sizeof(head), head.optionBytes);
        options.version = V3DC_VERSION;
        options.gpu_patch = device.info->patch;
        if (options.known_count > V3DC_KNOWN || !readLinked(all, &at, &options.vertex_linked, &linked[0], held)
            || !readLinked(all, &at, &options.fragment_linked, &linked[1], held)) {
            return nil;
        }
        for (uint32_t i = 0; i < options.known_count; i++) {
            NSData *piece = nextPiece(all, &at);
            if (piece.length != options.known[i].count) {
                return nil;
            }
            [held addObject:piece];
            options.known[i].bytes = piece.bytes;
        }
        const struct v3dc_pipeline *programs = options.covers != 0 ? compile(device, nil, first, &options, nil, NULL, NULL) : compile(device, first, second, &options, nil, NULL, NULL);
        *made = programs != NULL;
        free((void *)programs);
    } else if (head.kind == kAskedKeys) {
        struct v3dc_keys keys;
        *made = BroadcomV3D71Keys(device, first, &keys, NULL);
    } else {
        struct v3dc_kernel_options options;
        memset(&options, 0, sizeof(options));
        memcpy(&options, (const uint8_t *)all.bytes + sizeof(head), head.optionBytes);
        if (!readLinked(all, &at, &options.linked, &linked[0], held)) {
            return nil;
        }
        if (head.kind == kAskedCheck) {
            *made = BroadcomV3D71WhyNoKernel(device, first, &options) == nil;
            BroadcomV3D71KernelWidth(device, first, &options);
        } else {
            const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernel(device, first, &options, NULL);
            *made = kernel != NULL;
            BroadcomV3D71FreeKernel(kernel);
        }
    }
    static NSString *const kinds[] = {nil, @"pipeline", @"kernel", @"check", @"keys"};
    return [NSString stringWithFormat:@"%s: %@ %@%@%@", head.process, kinds[head.kind], first.name, second != nil ? @" " : @"", second.name ?: @""];
}

#pragma mark Pipelines

// An answer holds for a making of programs, as they do. But that the compiler refuses a function holds for the very sources that said so: another one may have learned it. So behind a
// refusal stands whose it is, and any other compiler asks anew.

/// Whether these 16 bytes name the sources of the compiler in the bundle
static BOOL areItsSources(const void *sources)
{
    return made != NULL && memcmp(sources, made->sources, sizeof(made->sources)) == 0;
}

/// A function's keys from their bytes: the structure, as long as it was in the version that wrote it, and the sources. NO: they are none
static BOOL keysIn(NSData *bytes, struct v3dc_keys *keys)
{
    enum { kSources = sizeof(((struct v3dc_made *)0)->sources) };
    struct v3dc_keys found = {0};
    if (bytes.length < offsetof(struct v3dc_keys, error) + sizeof(found.error) + kSources || bytes.length > sizeof(found) + kSources) {
        return NO;
    }
    memcpy(&found, bytes.bytes, bytes.length - kSources);
    if (found.version < kReadsFrom || found.version > V3DC_VERSION || found.count > V3DC_KEYS || (found.error[0] != 0 && !areItsSources((const uint8_t *)bytes.bytes + bytes.length - kSources))) {
        return NO;
    }
    *keys = found;
    keys->version = V3DC_VERSION;
    keys->name[sizeof(keys->name) - 1] = keys->error[sizeof(keys->error) - 1] = 0;
    return YES;
}

/// An answer's name in a making: which question, what is allowed, which function
static NSString *nameOfKeys(const uint8_t *making, NSData *same)
{
    CC_SHA256_CTX sum;
    beginName(&sum, "keys", making);
    const uint32_t numbers[] = {BroadcomV3D71Allowed()}; // (with a bit less it may not translate at all)
    sumSome(&sum, numbers, sizeof(numbers));
    sumWhole(&sum, same);
    return digestOf(&sum, making != NULL);
}

/// Such an answer of a making before this one, for which `right` says YES. Those rules that there are (enum v3dc_rule) are about programs alone
static NSData *ofBefore(const char *kind, NSString *(^nameIn)(const uint8_t *making), BOOL (^right)(NSData *bytes))
{
    for (uint32_t i = 0; made != NULL && i < made->before_count; i++) {
        if (made->before[i].rule != V3DC_RULE_DROPS) {
            continue;
        }
        NSData *const bytes = readKept(nameIn(made->before[i].making), kind, NULL);
        if (bytes != nil && right(bytes)) {
            return bytes;
        }
    }
    return nil;
}

/// The answer is kept like programs are: to find it out the whole function is translated, which takes a Pi long enough for
/// Core Animation to have drawn its first frame without the pipeline.
BOOL BroadcomV3D71Keys(BroadcomV3D71Device *device, id<MTLFunction> fragment, struct v3dc_keys *keys, BOOL *never)
{
    BOOL unused;
    never = never ?: &unused;
    *never = NO;
    NSData *bitcode = knowsCompiler(device) ? bitcodeOf(fragment) : nil;
    if (bitcode.length == 0) {
        notMade();
        return NO;
    }
    NSData *const same = sameFunction(fragment);
    NSString *name = nameOfKeys(made != NULL ? made->making : NULL, same);
    NSString *file = [fileOf(name) stringByAppendingString:@"k"]; // <name>.v3dck
    NSData *bytes = archived(name, ^BOOL(NSData *found) {
        return keysIn(found, keys) && BroadcomV3D71SoundKeys(keys);
    });
    if (bytes != nil) {
        take(name, bytes);
        return YES;
    }
    if (!elsewhereToo()) {
        *keys = (struct v3dc_keys){.version = V3DC_VERSION};
        return NO;
    }
    bytes = keptBytes(name) ?: readKept(name, "k", NULL);
    noteShared(device);
    BOOL fresh = NO;
    if (!keysIn(bytes, keys)
        && (bytes = ofBefore("k", ^(const uint8_t *making) { return nameOfKeys(making, same); }, ^BOOL(NSData *found) { return keysIn(found, keys) && keys->error[0] == 0 && BroadcomV3D71SoundKeys(keys); })) != nil) {
        fresh = YES; // (under this making's name from now on)
    } else if (bytes == nil || !keysIn(bytes, keys)) {
        ask(kAskedKeys, name, @[fragment], NULL, NULL);
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        // That it does not translate alone, as one that calls linked functions, is an answer too: else each process would load the compiler for it.
        // (Without a name nothing was read of it: there was no memory)
        if (!load(device) || keysOf == NULL || (!keysOf(bitcode.bytes, bitcode.length, BroadcomV3D71Allowed(), keys) && (keys->name[0] == 0 || mayPass(keys->error)))
            || keys->version != V3DC_VERSION) {
            return NO;
        }
        [device note:[NSString stringWithFormat:@"what decides the way of %@ took %llu ms to find", fragment.name,
                                               (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
        NSMutableData *answer = [NSMutableData dataWithBytes:keys length:sizeof(*keys)];
        [answer appendBytes:made != NULL ? made->sources : (const uint8_t[16]){0} length:16];
        bytes = answer;
        fresh = YES;
    }
    keepBytes(name, bytes);
    if (keys->error[0] == 0) {
        take(name, bytes);
    }
    NSString *const refused = whyNoFolder();
    if (refused != nil) {
        [device say:[NSString stringWithFormat:@"programs are not kept for the next start: %@", refused]];
    } else if (fresh && file != nil) {
        noteOnce(device, [NSString stringWithFormat:@"programs are to be kept in %@", file.stringByDeletingLastPathComponent]);
        writeLater(bytes.length, ^{ writeOrSay(device, file, name, bytes); });
    }
    *never = keys->error[0] != 0;
    return !*never;
}

/// The programs that are asked for, by whichever of these kinds there are some; without contents there is one name. `look` finds the bytes of a name for which its block says YES; `sound`, or
/// nil: what else has to be right of them. `not`: kinds that have been tried. `is`: the kind of the one that was found
static struct v3dc_pipeline *findWanted(const struct Wanted *wanted, NSData *kinds, NSData *not, NSData *(^look)(NSString *name, BOOL (^right)(NSData *bytes)),
                                        BOOL (^sound)(const struct v3dc_pipeline *programs), NSString *__strong *name, NSData *__strong *bytes, struct BroadcomV3D71Used *is)
{
    struct BroadcomV3D71Used of[kMostKinds] = {{{{0}}, {{0}}, {{0}}}}, tried[kMostKinds];
    uint32_t count = 1, triedCount = 0;
    if (wanted->origin.contents != 0) {
        count = kindsIn(kinds, of);
        triedCount = kindsIn(not, tried);
    }
    for (uint32_t i = 0; i < count; i++) {
        const struct BroadcomV3D71Used used = of[i];
        BOOL before = NO;
        for (uint32_t k = 0; k < triedCount && !before; k++) {
            before = memcmp(&tried[k], &used, sizeof(used)) == 0;
        }
        if (before || !areNumbers(wanted->known, wanted->count, &used.moves)) {
            continue;
        }
        NSData *contents = nil;
        NSString *const one = nameFor(wanted, &used, &contents);
        __block struct v3dc_pipeline *ready = NULL;
        NSData *const there = look(one, ^BOOL(NSData *found) {
            ready = wantedOf(found, wanted, &used, contents);
            if (ready != NULL && sound != nil && !sound(ready)) {
                free(ready);
                ready = NULL;
            }
            return ready != NULL;
        });
        if (ready != NULL) {
            *name = one;
            *bytes = there;
            *is = used;
            return ready;
        }
    }
    return NULL;
}

/// Whether the compiler makes the programs that one of an earlier making has made, word for word: what differs between the two the library says by a rule (struct v3dc_before)
static BOOL isAlike(uint32_t rule, const struct v3dc_pipeline *programs)
{
    return rule == V3DC_RULE_DROPS && (BroadcomV3D71PixelsOf(programs->fragment.code, programs->fragment.instructions - programs->fragment.table_words) & kBroadcomV3D71DropsSamples) == 0;
}

/// V3DFRESH=1, for tools: each program that is found is made once more, of all that was asked for, and the process ends if a word of the two differs
static void compareWithFresh(const struct v3dc_pipeline *found, NSData *vertex, NSData *fragment, const struct v3dc_options *options, BroadcomV3D71Device *device)
{
    static int wants = -1;
    if (wants < 0) {
        const char *said = getenv("V3DFRESH");
        wants = said != NULL && atoi(said) != 0;
    }
    if (wants == 0 || !load(device)) {
        return;
    }
    struct v3dc_pipeline *fresh = create(vertex.bytes, vertex.length, fragment.bytes, fragment.length, options);
    if (fresh != NULL) { // (other words may be told for the same program: where one of two is enough to decide, the first that does is the one that counts)
        fresh->fragment_used = found->fragment_used;
        fresh->vertex_used = found->vertex_used;
    }
    NSData *const one = keep(found), *const other = fresh != NULL && fresh->error[0] == 0 ? keep(fresh) : nil;
    static _Atomic unsigned long compared;
    if (![one isEqual:other]) {
        fprintf(stderr, "V3DFRESH: WRONG: the programs that were found for %s and %s are not those that are made\n", found->vertex_name, found->fragment_name);
        abort();
    }
    fprintf(stderr, "V3DFRESH: %lu found programs are those that are made\n", atomic_fetch_add(&compared, 1) + 1);
    release(fresh);
}

/// A program for contents, and the kind that it is of, for the files: written by another thread
static void writeWanted(BroadcomV3D71Device *device, NSString *name, NSData *bytes, NSString *kinds, NSData *kind)
{
    NSString *const file = fileOf(name);
    if (file == nil) {
        return;
    }
    writeLater(bytes.length, ^{
        writeOrSay(device, file, name, bytes);
        if (kinds == nil) {
            return;
        }
        // (what is there is read again: another process may have added to it. If two write at the same moment one kind is lost, and its program is made once more)
        NSData *const there = readFrom(kOwn, kinds, "u"), *const all = joinedKinds(kind, there);
        if (![all isEqual:there]) {
            writeOrSay(device, [fileOf(kinds) stringByAppendingString:@"u"], kinds, all);
        }
    });
}

/// What programs were made for of late: of each the pipeline, the words that count, and these, as nameFor() has them
struct Seen {
    uint8_t base[CC_SHA256_DIGEST_LENGTH];
    struct BroadcomV3D71Used used;
};
enum { kMostSeen = 64, kMostTried = 4096 };

/// Whether other programs of the same kind were made for contents that differ from these in nothing but numbers: those words. These are remembered then
static BOOL movedSince(const struct Wanted *wanted, const struct BroadcomV3D71Used *used, NSData *contents, struct v3dc_used *moves)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableArray<NSData *> *seen; // the newest last: struct Seen, and behind it the words
    struct Seen head = {.used = *used};
    memcpy(head.base, wanted->origin.base, sizeof(head.base));
    NSMutableData *const now = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [now appendData:contents];
    BOOL moved = NO;
    os_unfair_lock_lock(&lock);
    seen = seen ?: [NSMutableArray array];
    for (NSUInteger k = seen.count; k-- > 0 && !moved;) {
        if (seen[k].length != now.length || memcmp(seen[k].bytes, now.bytes, sizeof(head)) != 0) {
            continue;
        }
        const uint8_t *was = (const uint8_t *)seen[k].bytes + sizeof(head), *is = contents.bytes;
        struct v3dc_used words = {{0}};
        uint32_t bits[2] = {0, 0}, others = 0;
        BOOL numbers = YES;
        for (uint32_t i = 0; i < wanted->count && numbers; i++) {
            uint32_t *const bit = &bits[wanted->known[i].fragment];
            for (uint32_t at = 0; at < wanted->known[i].count && numbers; at += 4, ++*bit) {
                const uint32_t length = MIN(wanted->known[i].count - at, 4);
                if (memcmp(was + at, is + at, length) == 0) {
                    continue;
                }
                uint32_t a, b;
                numbers = wanted->known[i].fragment && length == 4 && *bit < 32 * V3DC_USED_WORDS;
                if (numbers) {
                    memcpy(&a, was + at, 4);
                    memcpy(&b, is + at, 4);
                    numbers = v3dc_moves(a) && v3dc_moves(b);
                    words.words[*bit / 32] |= 1u << *bit % 32;
                    others++;
                }
            }
            was += wanted->known[i].count;
            is += wanted->known[i].count;
        }
        moved = numbers && others != 0;
        if (moved) {
            *moves = words;
            [seen removeObjectAtIndex:k];
        }
    }
    [seen addObject:now];
    if (seen.count > kMostSeen) {
        [seen removeObjectAtIndex:0];
    }
    os_unfair_lock_unlock(&lock);
    return moved;
}

/// The programs `is` were made for these contents, and others for such that differ in the numbers `moves` alone: the same with these open, if they are the same. Beside, as whoever draws has its programs
static void openNumbers(BroadcomV3D71Device *device, const struct Wanted *wanted, const struct v3dc_options *options, const struct BroadcomV3D71Used *used, const struct v3dc_used *moves, NSData *vertex,
                        NSData *fragment, NSData *is, NSString *kinds)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableSet<NSString *> *tried; // the names that they would have: once each, whatever comes of it
    struct BroadcomV3D71Used open = *used;
    open.moves = *moves;
    NSData *counting = nil;
    NSString *const name = nameFor(wanted, &open, &counting);
    // (functions that are linked belong to the pipeline, which may be gone by then)
    BOOL never = options->vertex_linked.count != 0 || options->fragment_linked.count != 0;
    os_unfair_lock_lock(&lock);
    tried = tried ?: [NSMutableSet set];
    never = never || tried.count >= kMostTried || [tried containsObject:name];
    if (!never) {
        [tried addObject:name];
    }
    os_unfair_lock_unlock(&lock);
    if (never) {
        return;
    }
    NSMutableData *const contents = [NSMutableData dataWithLength:wanted->origin.contents]; // (the caller's go with the draw)
    BroadcomV3D71Counting(contents.mutableBytes, wanted->known, wanted->count, &kAllOfThem);
    const struct v3dc_options asked = *options;
    const struct Wanted given = *wanted;
    void (^const make)(void) = ^{
        struct v3dc_options with = asked;
        struct Wanted own = given;
        const uint8_t *at = contents.bytes;
        for (uint32_t i = 0; i < with.known_count; i++) {
            with.known[i].bytes = at;
            at += with.known[i].count;
        }
        own.known = with.known;
        with.fragment_moves = open.moves;
        struct v3dc_pipeline *const programs = create(vertex.bytes, vertex.length, fragment.bytes, fragment.length, &with);
        if (programs != NULL && programs->version == V3DC_VERSION && programs->error[0] == 0) {
            NSData *const bytes = withOrigin(keep(programs), &own, counting);
            struct v3dc_pipeline *const put = wantedOf(bytes, &own, &open, counting), *const was = programsOf(is);
            const BOOL same = put != NULL && was != NULL && [keep(put) isEqual:keep(was)];
            free(put);
            free(was);
            if (same) {
                NSData *const kind = listOfKinds(&open, 1);
                keepBytes(name, bytes);
                addKinds(kinds, kind);
                writeWanted(device, name, bytes, kinds, kind);
            }
            noteOnce(device, [NSString stringWithFormat:@"%s has a number that moves among what decides its way: its program is %@", programs->fragment_name,
                                                       same ? @"the same for each, and is kept for all" : @"another one without it"]);
        }
        if (programs != NULL) {
            release(programs);
        }
    };
    if (BroadcomV3D71KnowsAtOnce()) {
        make();
        return;
    }
    waitsAtTheEnd();
    atomic_fetch_add(&compiling, 1); // (a tool waits for it at its end)
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            make();
        }
        atomic_fetch_sub(&compiling, 1);
    });
}

static const struct v3dc_pipeline *compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, const struct v3dc_options *given,
                                           NSString *madeFrom, NSString **why, BOOL *never)
{
    BOOL unused;
    never = never ?: &unused;
    *never = NO;
    if (!knowsCompiler(device)) {
        return (__bridge void *)notMade();
    }
    // without a fragment function a pipeline draws into the depth and the stencil only: no bytes
    const BOOL covers = given->covers != 0; // and that of a tile function has no vertex function
    NSData *vertexBitcode = covers ? [NSData data] : bitcodeOf(vertex), *fragmentBitcode = fragment != nil ? bitcodeOf(fragment) : [NSData data];
    if ((!covers && vertexBitcode.length == 0) || (fragment != nil && fragmentBitcode.length == 0)) {
        [device say:[NSString stringWithFormat:@"no programs for %@ and %@: Metal gives no bitcode for one of them", vertex.name,
                                               fragment.name ?: @"no fragment function"]];
        return (__bridge void *)notMade();
    }
    const struct v3dc_options options = *given;
    NSData *vertexSame = sameFunction(covers ? nil : vertex), *fragmentSame = sameFunction(fragment);
    struct Wanted wanted = wantedIn(made != NULL ? made->making : NULL, options.known, options.known_count, options.gpu_patch);
    baseOf(wanted.origin.base, made != NULL ? made->making : NULL, vertexSame, fragmentSame, &options);
    NSString *const kinds = wanted.origin.contents != 0 ? nameOfKinds(&wanted) : nil, *const pipeline = madeFrom ?: pipelineOf(vertex, fragment, options);
    const BOOL patches = options.patch.kind != V3DC_PATCH_NONE || (options.corners & V3DC_UNSHARED) != 0;
    NSData *(^const inArchives)(NSString *, BOOL (^)(NSData *)) = ^(NSString *one, BOOL (^right)(NSData *)) { return archived(one, right); };
    __block enum From from = kNowhere;
    NSData *(^const inFiles)(NSString *, BOOL (^)(NSData *)) = ^(NSString *one, BOOL (^right)(NSData *)) {
        enum From where = kNowhere;
        NSData *const found = elsewhere(one, &where, right);
        from = where;
        return found;
    };
    // What was found or made is a program of this pipeline's, for an archive that is written later
    void (^const holds)(NSString *, NSData *) = ^(NSString *one, NSData *found) {
        remember(pipeline, one);
        take(one, found);
        if (kinds != nil) {
            remember(pipeline, [kinds stringByAppendingString:@"u"]);
            take(kinds, kindsOf(kinds, NO));
        }
    };
    NSString *name = nil;
    struct BroadcomV3D71Used is;
    NSData *bytes = nil, *const archivedOnes = kinds != nil ? archivedKinds(kinds) : nil;
    struct v3dc_pipeline *ready = findWanted(&wanted, archivedOnes, nil, inArchives, ^BOOL(const struct v3dc_pipeline *found) { return BroadcomV3D71SoundPipeline(found, patches); }, &name, &bytes, &is);
    if (ready != NULL) {
        if (kinds != nil) {
            addKinds(kinds, archivedOnes);
        }
        holds(name, bytes);
        sayPrinting(device, ready->prints, nil);
        noteOnce(device, [NSString stringWithFormat:@"the programs for %@ and %@ are from an archive", vertex.name, fragment.name]);
        return ready;
    }
    if (!elsewhereToo()) {
        return NULL;
    }
    NSData *const known = kinds != nil ? kindsOf(kinds, NO) : nil;
    ready = findWanted(&wanted, known, nil, inFiles, nil, &name, &bytes, &is);
    if (ready == NULL && kinds != nil) { // another process may have made it since, and another kind with it
        ready = findWanted(&wanted, kindsOf(kinds, YES), known, inFiles, nil, &name, &bytes, &is);
    }
    if (ready != NULL) {
        holds(name, bytes);
        sayPrinting(device, ready->prints, nil);
        if (from != kMemory) {
            keepBytes(name, bytes);
            noteOnce(device, [NSString stringWithFormat:@"the programs for %@ and %@ %@", vertex.name, fragment.name,
                                                       from == kPlugin ? @"came with the plug-in" : from == kRoot ? @"are root's" : @"are from the folder of kept ones"]);
            noteShared(device);
        }
        compareWithFresh(ready, vertexBitcode, fragmentBitcode, &options, device);
        return ready;
    }
    // What a making before this one has made, if this one makes the same: from now on it has a name of ours
    for (uint32_t i = 0; made != NULL && i < made->before_count; i++) {
        const uint32_t rule = made->before[i].rule;
        struct Wanted old = wantedIn(made->before[i].making, options.known, options.known_count, options.gpu_patch);
        baseOf(old.origin.base, made->before[i].making, vertexSame, fragmentSame, &options);
        NSString *const oldKinds = kinds != nil ? nameOfKinds(&old) : nil;
        BOOL (^const alike)(const struct v3dc_pipeline *) = ^BOOL(const struct v3dc_pipeline *found) { return BroadcomV3D71SoundPipeline(found, patches) && isAlike(rule, found); };
        ready = findWanted(&old, oldKinds != nil ? archivedKinds(oldKinds) : nil, nil, inArchives, alike, &name, &bytes, &is)
            ?: findWanted(&old, oldKinds != nil ? kindsOf(oldKinds, NO) : nil, nil, inFiles, alike, &name, &bytes, &is);
        if (ready != NULL) {
            NSData *contents = nil, *const kind = kinds != nil ? listOfKinds(&is, 1) : nil;
            name = nameFor(&wanted, &is, &contents);
            bytes = withOrigin(bytes, &wanted, contents);
            keepBytes(name, bytes);
            if (kinds != nil) {
                addKinds(kinds, kind);
            }
            holds(name, bytes);
            writeWanted(device, name, bytes, kinds, kind);
            sayPrinting(device, ready->prints, nil);
            noteOnce(device, [NSString stringWithFormat:@"the programs for %@ and %@ were made by an earlier version of the compiler, and this one would make the same", vertex.name, fragment.name]);
            compareWithFresh(ready, vertexBitcode, fragmentBitcode, &options, device);
            return ready;
        }
    }
    // For tools: what a name is made from, to see why a program compiles again what one before it has compiled. (Of the contents only how many kinds are known)
    if (fileOf(digitsOf(wanted.origin.base, wanted.numbered)) != nil) {
        const uint8_t none[4] = {0}, *c = wanted.origin.making;
        const uint8_t *v = vertexSame.length != 0 ? vertexSame.bytes : none, *f = fragmentSame.length != 0 ? fragmentSame.bytes : none;
        struct BroadcomV3D71Used all[kMostKinds];
        const uint32_t tried = kindsIn(kinds != nil ? kindsOf(kinds, NO) : nil, all);
        [device note:[NSString stringWithFormat:@"the programs %@ are not kept yet: compiler %02x%02x%02x%02x, GPU %u, targets 0x%x, of floats "
                                               @"0x%x, %@ %02x%02x%02x%02x of %lu bytes, %@ %02x%02x%02x%02x of %lu bytes%@",
                                               [digitsOf(wanted.origin.base, YES) substringToIndex:8], c[0], c[1], c[2], c[3], options.gpu_patch, options.render_targets,
                                               options.float32_targets, vertex.name,
                                               v[0], v[1], v[2], v[3], (unsigned long)vertexBitcode.length, fragment.name, f[0], f[1], f[2],
                                               f[3], (unsigned long)fragmentBitcode.length, kinds != nil ? [NSString stringWithFormat:@", for contents, of which %u kinds are known", tried] : @""]];
    }
    NSArray<id<MTLFunction>> *const functions = covers ? @[fragment] : fragment != nil ? @[vertex, fragment] : @[vertex];
    if (!load(device)) {
        ask(kAskedPipeline, nameFor(&wanted, &kAllOfThem, &bytes), functions, &options, NULL);
        return (__bridge void *)notMade();
    }
    waitsAtTheEnd();
    atomic_fetch_add(&compiling, 1);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), worked = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
    struct v3dc_pipeline *programs = create(vertexBitcode.bytes, vertexBitcode.length, fragmentBitcode.bytes, fragmentBitcode.length, &options);
    const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began, milliseconds = took / 1000000;
    if (BroadcomV3D71PerfWanted()) { // the rest of the time this thread waited: for the one that makes its program for sorting, for one that reads the same function, or for a processor
        [device note:[NSString stringWithFormat:@"v3dperf: compiled %@ and %@ in %.1f ms, %.1f of them at work", vertex.name, fragment.name, took / 1e6,
                                               (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - worked) / 1e6]];
    }
    if (programs == NULL || programs->version != V3DC_VERSION || programs->error[0] != 0) {
        [device say:[NSString stringWithFormat:@"no programs for %@ and %@: %s", vertex.name, fragment.name,
                                               programs == NULL ? "no memory" : programs->version != V3DC_VERSION
                                                       ? "the compiler in the bundle is of another version" : programs->error]];
        *never = programs != NULL && (programs->version != V3DC_VERSION || !mayPass(programs->error));
        if (why != NULL && *never && programs->version == V3DC_VERSION) {
            *why = mistakeWith(vertex, vertex.functionType == MTLFunctionTypeMesh ? MTLFunctionTypeMesh : MTLFunctionTypeVertex) ?: (fragment != nil ? mistakeWith(fragment, options.of_tile != 0 ? MTLFunctionTypeKernel : MTLFunctionTypeFragment) : nil)
                ?: @(programs->error) ?: @"its functions are not translated";
        }
        ask(kAskedPipeline, nameFor(&wanted, &kAllOfThem, &bytes), functions, &options, NULL); // (which words count is not known then)
        BroadcomV3D71KeepFailed(vertex, nil);
        BroadcomV3D71KeepFailed(fragment, nil);
        if (programs != NULL) {
            release(programs);
        }
        atomic_fetch_sub(&compiling, 1);
        return (__bridge void *)notMade();
    }
    if (milliseconds >= 1000) {
        noteOnce(device, [NSString stringWithFormat:@"compiling %@ and %@ took %llu ms: %u instructions for fragments", vertex.name, fragment.name,
                                                   milliseconds, programs->fragment.instructions - programs->fragment.table_words]);
    }
    // Only now it is known which words count, and with that the name
    const struct BroadcomV3D71Used used = {.fragment = programs->fragment_used, .vertex = programs->vertex_used};
    NSData *contents = nil;
    name = nameFor(&wanted, &used, &contents);
    bytes = withOrigin(keep(programs), &wanted, contents);
    ready = wantedOf(bytes, &wanted, &used, contents);
    *never = ready == NULL && (isTooLarge(&programs->fragment) || isTooLarge(&programs->vertex) || isTooLarge(&programs->bin));
    release(programs);
    ask(kAskedPipeline, name, functions, &options, NULL);
    if (ready == NULL) {
        [device say:[NSString stringWithFormat:@"no programs for %@ and %@: %@", vertex.name, fragment.name, *never ? @"they are larger than the plug-in takes" : @"no memory"]];
        atomic_fetch_sub(&compiling, 1);
        return (__bridge void *)notMade();
    }
    sayPrinting(device, ready->prints, nil);
    keepBytes(name, bytes);
    NSData *kind = nil;
    if (kinds != nil) {
        kind = listOfKinds(&used, 1);
        addKinds(kinds, kind);
    }
    holds(name, bytes);
    writeWanted(device, name, bytes, kinds, kind);
    struct v3dc_used moves;
    if (kOpensNumbers && kinds != nil && movedSince(&wanted, &used, contents, &moves)) {
        openNumbers(device, &wanted, &options, &used, &moves, vertexBitcode, fragmentBitcode, bytes, kinds);
    }
    atomic_fetch_sub(&compiling, 1);
    return ready;
}

const struct v3dc_pipeline *BroadcomV3D71Compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                 struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count,
                                                 NSString **why, BOOL *never)
{
    struct v3dc_options options = optionsOf(device, drawn);
    for (uint32_t i = 0; i < count && i < V3DC_KNOWN; i++) {
        options.known[options.known_count++] = known[i];
    }
    return compile(device, vertex, fragment, &options, drawn.madeFrom, why, never);
}

/// Beside the programs that something is drawn with already: `more` is allowed than for those, and `way` as in v3dc_options.fragment_way
static const struct v3dc_pipeline *compileBeside(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count,
                                                 uint32_t more, uint32_t way, BOOL *never)
{
    NSData *vertexBitcode = bitcodeOf(vertex), *fragmentBitcode = bitcodeOf(fragment);
    *never = NO;
    if (vertexBitcode.length == 0 || fragmentBitcode.length == 0 || !load(device)) {
        return NULL;
    }
    struct v3dc_options options = optionsOf(device, drawn);
    options.allowed |= more;
    options.fragment_way = way;
    for (uint32_t i = 0; i < count && i < V3DC_KNOWN; i++) {
        options.known[options.known_count++] = known[i];
    }
    struct v3dc_pipeline *programs = create(vertexBitcode.bytes, vertexBitcode.length, fragmentBitcode.bytes, fragmentBitcode.length, &options);
    const struct v3dc_pipeline *ready = programs != NULL && programs->version == V3DC_VERSION && programs->error[0] == 0 ? programsOf(keep(programs)) : NULL;
    if (programs != NULL) {
        *never = programs->error[0] != 0 && !mayPass(programs->error);
        release(programs);
    }
    return ready;
}

const struct v3dc_pipeline *BroadcomV3D71CompileExactly(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                        struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count, BOOL *never)
{
    return compileBeside(device, vertex, fragment, drawn, known, count, V3DC_EXACTLY, 0, never);
}

const struct v3dc_pipeline *BroadcomV3D71CompileLate(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                     struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count, uint32_t way, BOOL *never)
{
    return compileBeside(device, vertex, fragment, drawn, known, count, V3DC_LATE, way, never);
}

void BroadcomV3D71FreePrograms(const struct v3dc_pipeline *programs)
{
    free((void *)programs); // one piece of programsOf()
}

#pragma mark Kernels

/// The switch, and what V3DQUICK=2 says, for tests: each kernel is a long one
static int makesSoon(void)
{
    static int makes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DQUICK");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        makes = said != NULL ? atoi(said) : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dquick=0") == NULL;
    });
    return makes;
}

static _Thread_local const volatile bool *stop; // of this thread: what it compiles may be given up
static _Thread_local void (*breathes)(void);    // and it rests now and then

void BroadcomV3D71StopsWith(const volatile bool *when)
{
    stop = when;
    if (stopsWith != NULL) { // (this thread may be another's next)
        stopsWith(when);
    }
}

void BroadcomV3D71BreathesWith(void (*breath)(void))
{
    breathes = breath;
    if (breathesWith != NULL) {
        breathesWith(breath);
    }
}

static const struct v3dc_kernel *compileKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given, BOOL *never, enum BroadcomV3D71Soon *soon, NSString **named);

/// The name of a kernel's first program, or of the full one: both go the way of the function as it is written, and the first one is what this compiler makes with less allowed. `wanted`: with its origin
static NSString *nameAsWritten(id<MTLFunction> function, const struct v3dc_kernel_options *options, BOOL full, struct Wanted *wanted)
{
    struct v3dc_kernel_options its = *options;
    its.allowed = full ? options->allowed : V3DC_SOON(options->allowed);
    its.known_plain = true;
    baseOfKernel(wanted->origin.base, made != NULL ? made->making : NULL, sameFunction(function), &its);
    return digitsOf(wanted->origin.base, wanted->numbered);
}

/// (with keptLock held) Whether a program that is made behind the running work may be tried now
static BOOL mayBeTried(NSString *name)
{
    return notBefore[name] == nil || notBefore[name].unsignedLongLongValue <= clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

/// (with keptLock held) It could not be made. `never`: nor will it be; else, for want of memory or of the compiler, it is tried again after a while, and not by each pipeline that asks meanwhile
static void failedBehind(NSString *name, BOOL never)
{
    enum { kMostNames = 1024 };
    if (notBefore.count >= kMostNames) {
        [notBefore removeAllObjects];
    }
    notBefore = notBefore ?: [NSMutableDictionary dictionary];
    notBefore[name] = @(never ? UINT64_MAX : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 30 * NSEC_PER_SEC);
}

/// For tests: V3DNOTBEHIND=full or best: there is no memory for such programs
static BOOL isToFail(const char *which)
{
    const char *const said = getenv("V3DNOTBEHIND");
    return said != NULL && strcmp(said, which) == 0;
}

/// The file of a program for which there is a better one, `better`: it goes behind all that is being written now, and stays if that one could not be written. Root's copy, too
static void goes(NSString *name, NSString *better)
{
    NSString *const file = fileOf(name), *const there = fileOf(better);
    if (file == nil || there == nil) {
        return;
    }
    writeLater(0, ^{
        if (access(there.fileSystemRepresentation, F_OK) == 0) {
            unlink(file.fileSystemRepresentation);
            const struct Shared place = sharedPlace();
            if (place.folder != nil && geteuid() == place.owner) {
                unlink([place.folder stringByAppendingPathComponent:file.lastPathComponent].fileSystemRepresentation);
            }
        }
    });
}

const struct v3dc_kernel *BroadcomV3D71CompileKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given, BOOL *never)
{
    NSString *name = nil;
    BOOL unused;
    never = never ?: &unused;
    const struct v3dc_kernel *const kernel = compileKernel(device, function, given, never, NULL, &name);
    if (name != nil) { // it is there, or another process had it, or there will be none: nobody is to wait for it any more
        os_unfair_lock_lock(&keptLock);
        const BOOL hadOther = [firstOnly containsObject:name];
        [firstOnly removeObject:name];
        [bestAsked removeObject:name];
        if (kernel == NULL) {
            failedBehind(name, *never);
        }
        os_unfair_lock_unlock(&keptLock);
        if (hadOther && kernel != NULL) {
            struct v3dc_kernel_options options = *given;
            options.version = V3DC_VERSION;
            options.gpu_patch = device.info->patch;
            options.allowed = BroadcomV3D71Allowed();
            struct Wanted wanted = wantedIn(made != NULL ? made->making : NULL, NULL, 0, options.gpu_patch);
            goes(nameAsWritten(function, &options, NO, &wanted), name);
            goes(nameAsWritten(function, &options, YES, &wanted), name);
        }
    }
    return kernel;
}

const struct v3dc_kernel *BroadcomV3D71CompileKernelSoon(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given, BOOL *never, enum BroadcomV3D71Soon *soon)
{
    return compileKernel(device, function, given, never, soon, NULL);
}

BOOL BroadcomV3D71AsksForBest(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given)
{
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    struct Wanted wanted = wantedIn(made != NULL ? made->making : NULL, NULL, 0, options.gpu_patch);
    baseOfKernel(wanted.origin.base, made != NULL ? made->making : NULL, sameFunction(function), &options);
    NSString *const name = digitsOf(wanted.origin.base, wanted.numbered);
    os_unfair_lock_lock(&keptLock);
    bestAsked = bestAsked ?: [NSMutableSet set];
    const BOOL first = ![bestAsked containsObject:name] && mayBeTried(name);
    if (first) {
        [bestAsked addObject:name];
    }
    os_unfair_lock_unlock(&keptLock);
    return first;
}

const struct v3dc_kernel *BroadcomV3D71CompileKernelAlike(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given)
{
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    struct Wanted wanted = wantedIn(made != NULL ? made->making : NULL, NULL, 0, options.gpu_patch);
    baseOfKernel(wanted.origin.base, made != NULL ? made->making : NULL, sameFunction(function), &options);
    NSString *const best = digitsOf(wanted.origin.base, wanted.numbered), *const first = nameAsWritten(function, &options, NO, &wanted), *const name = nameAsWritten(function, &options, YES, &wanted);
    __block const struct v3dc_kernel *ready = NULL;
    enum From from = kNowhere;
    NSData *bytes = elsewhere(name, &from, ^BOOL(NSData *found) { // another pipeline has had it made, or another process
        ready = isWanted(found, &wanted, nil) ? kernelOf(found) : NULL;
        return ready != NULL;
    });
    if (ready != NULL) {
        keepBytes(name, bytes);
        return ready;
    }
    os_unfair_lock_lock(&keptLock);
    const BOOL may = mayBeTried(name);
    os_unfair_lock_unlock(&keptLock);
    NSData *const bitcode = may ? bitcodeOf(function) : nil;
    if (bitcode.length == 0 || !load(device) || createKernel == NULL || releaseKernel == NULL || stopsWith == NULL) {
        return NULL;
    }
    options.known_plain = true;
    stopsWith(stop);
    if (breathesWith != NULL) {
        breathesWith(breathes);
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    struct v3dc_kernel *const kernel = createKernel(bitcode.bytes, bitcode.length, &options);
    if (stop != NULL && *stop) {
        [device note:[NSString stringWithFormat:@"the kernel %@, as it is written, is given up after %llu ms, as the process ends", function.name, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
    } else {
        const BOOL there = kernel != NULL && !isToFail("full"), never = there && ((kernel->error[0] != 0 && !mayPass(kernel->error)) || isTooLarge(&kernel->program));
        bytes = there && kernel->error[0] == 0 ? withOrigin(keepKernel(kernel), &wanted, nil) : nil;
        ready = isWanted(bytes, &wanted, nil) ? kernelOf(bytes) : NULL;
        if (ready == NULL) {
            [device note:[NSString stringWithFormat:@"the kernel %@ has no full program%s", function.name, never ? "" : " for now"]];
            os_unfair_lock_lock(&keptLock);
            failedBehind(name, never);
            os_unfair_lock_unlock(&keptLock);
        }
    }
    if (ready != NULL) {
        [device note:[NSString stringWithFormat:@"the kernel %@ for threadgroups of %u x %u x %u, as it is written: %u instructions, %llu ms", function.name, options.size[0], options.size[1], options.size[2],
                                                kernel->program.instructions - kernel->program.table_words, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
        keepBytes(name, bytes);
        NSString *const file = fileOf(best);
        if (keptBytes(best) == nil && (file == nil || access(file.fileSystemRepresentation, F_OK) != 0)) { // (else nobody will ask for this one's file)
            writeWanted(device, name, bytes, nil, nil);
            goes(first, name);
        }
    }
    if (kernel != NULL) {
        releaseKernel(kernel);
    }
    return ready;
}

void BroadcomV3D71LoadsCompiler(BroadcomV3D71Device *device)
{
    load(device);
}

static const struct v3dc_kernel *compileKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given, BOOL *never, enum BroadcomV3D71Soon *soon, NSString **named)
{
    BOOL unused;
    if (soon != NULL) {
        *soon = kBroadcomV3D71IsBest;
    }
    never = never ?: &unused;
    *never = NO;
    if (!knowsCompiler(device)) {
        return (__bridge void *)notMade();
    }
    NSData *bitcode = bitcodeOf(function);
    if (bitcode.length == 0) {
        [device say:[NSString stringWithFormat:@"no program for the kernel %@: Metal gives no bitcode for it", function.name]];
        return (__bridge void *)notMade();
    }
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    // Kept as pipelines' programs are: Core Image and VideoToolbox make the same kernels again for each picture and in each process
    struct Wanted wanted = wantedIn(made != NULL ? made->making : NULL, NULL, 0, options.gpu_patch); // (what is known of its arguments is in the rest of the name, whole)
    baseOfKernel(wanted.origin.base, made != NULL ? made->making : NULL, sameFunction(function), &options);
    NSString *name = digitsOf(wanted.origin.base, wanted.numbered), *file = fileOf(name);
    // One for known arguments is the driver's own idea: no archive is asked for it or gets it, and that it cannot be made is nobody's fault
    const BOOL own = options.known_count != 0;
    if (named != NULL && !own) {
        *named = name;
    }
    __block struct v3dc_kernel *ready = NULL;
    NSData *bytes = own ? nil : archived(name, ^BOOL(NSData *found) {
        ready = isWanted(found, &wanted, nil) ? kernelOf(found) : NULL;
        if (ready != NULL && !BroadcomV3D71SoundKernel(ready, given->size)) {
            free(ready);
            ready = NULL;
        }
        return ready != NULL;
    });
    if (ready == NULL && !own && !elsewhereToo()) {
        return NULL;
    }
    if (!own) {
        remember(pipelineOfKernel(function, options), name);
    }
    if (ready != NULL) {
        take(name, bytes);
        sayPrinting(device, ready->prints_nowhere, function);
        noteOnce(device, [NSString stringWithFormat:@"the kernel %@ is from an archive", function.name]);
        return ready;
    }
    enum From from = kNowhere;
    bytes = elsewhere(name, &from, ^BOOL(NSData *found) {
        ready = isWanted(found, &wanted, nil) ? kernelOf(found) : NULL;
        return ready != NULL;
    });
    if (ready != NULL && from != kMemory) {
        keepBytes(name, bytes);
        noteOnce(device, [NSString stringWithFormat:@"the kernel %@ %@", function.name,
                                                   from == kPlugin ? @"came with the plug-in" : from == kRoot ? @"is root's" : @"is from the folder of kept programs"]);
        noteShared(device);
    }
    // What a making before this one has made: no rule that there is (enum v3dc_rule) is about kernels, so it is what this one makes
    for (uint32_t i = 0; ready == NULL && made != NULL && i < made->before_count; i++) {
        struct Wanted old = wantedIn(made->before[i].making, NULL, 0, options.gpu_patch);
        baseOfKernel(old.origin.base, made->before[i].making, sameFunction(function), &options);
        NSData *const found = made->before[i].rule != V3DC_RULE_DROPS ? nil : elsewhere(digitsOf(old.origin.base, YES), &from, ^BOOL(NSData *there) {
            ready = isWanted(there, &old, nil) ? kernelOf(there) : NULL;
            if (ready != NULL && !BroadcomV3D71SoundKernel(ready, given->size)) {
                free(ready);
                ready = NULL;
            }
            return ready != NULL;
        });
        if (ready != NULL) {
            bytes = withOrigin(found, &wanted, nil);
            keepBytes(name, bytes);
            writeWanted(device, name, bytes, nil, nil);
        }
    }
    if (ready != NULL) {
        if (!own) {
            take(name, bytes);
        }
        sayPrinting(device, ready->prints_nowhere, function);
        return ready;
    }
    // An archive that the pipeline is being added to wants the program that stays
    BroadcomV3D71Looking *const looking = BroadcomV3D71LooksNow();
    const BOOL mayBeSoon = !own && (options.allowed & V3DC_KERNELS_AHEAD) != 0 && makesSoon() != 0, asks = soon != NULL && mayBeSoon && (looking == nil || looking->taken == nil);
    // The first program is what this compiler makes with less allowed, and has the name of that: so nobody takes it for the best one. It is kept until that is there, for a process that ends before is not to
    // compile it again each time
    struct Wanted first = wanted;
    NSString *firstName = nil;
    for (int full = 1; asks && full >= 0; full--) { // what an earlier pipeline or an earlier process has had made until the best one is there: the full one if it came to that
        firstName = nameAsWritten(function, &options, full, &first);
        NSData *const kept = elsewhere(firstName, &from, ^BOOL(NSData *found) {
            ready = isWanted(found, &first, nil) ? kernelOf(found) : NULL;
            return ready != NULL;
        });
        if (ready != NULL) {
            keepBytes(firstName, kept);
            noteOnce(device, [NSString stringWithFormat:@"the kernel %@ begins with its %s program, which was kept", function.name, full ? "full" : "first"]);
            sayPrinting(device, ready->prints_nowhere, function);
            os_unfair_lock_lock(&keptLock);
            firstOnly = firstOnly ?: [NSMutableSet set];
            if (mayBeTried(name)) { // (else there is nothing to wait for)
                [firstOnly addObject:name];
            }
            os_unfair_lock_unlock(&keptLock);
            *soon = full ? kBroadcomV3D71IsFull : kBroadcomV3D71IsFirst;
            return ready;
        }
    }
    if (!own) {
        ask(kAskedKernel, name, @[function], NULL, &options);
    }
    if (!load(device) || createKernel == NULL || releaseKernel == NULL || dispatchOf == NULL) {
        [device say:@"the compiler in the bundle has no kernels: nothing is computed"];
        return (__bridge void *)notMade();
    }
    if (stopsWith != NULL) {
        stopsWith(stop);
    }
    if (breathesWith != NULL) {
        breathesWith(breathes);
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    struct v3dc_kernel *kernel = NULL;
    if (asks && stopsWith != NULL) {
        const uint32_t allowed = options.allowed;
        BOOL isLong = makesSoon() == 2;
        if (!isLong) {
            options.allowed = allowed | V3DC_NOT_IF_LONG;
            kernel = createKernel(bitcode.bytes, bitcode.length, &options);
            isLong = kernel != NULL && strcmp(kernel->error, V3DC_IS_LONG) == 0;
        }
        if (isLong) {
            if (kernel != NULL) {
                releaseKernel(kernel);
            }
            options.allowed = V3DC_SOON(allowed);
            options.known_plain = true;
            kernel = createKernel(bitcode.bytes, bitcode.length, &options);
            options.known_plain = given->known_plain;
            bytes = kernel != NULL && kernel->error[0] == 0 ? withOrigin(keepKernel(kernel), &first, nil) : nil;
            ready = isWanted(bytes, &first, nil) ? kernelOf(bytes) : NULL;
            if (ready != NULL) {
                [device note:[NSString stringWithFormat:@"the kernel %@ for threadgroups of %u x %u x %u takes long to compile: first one of %u instructions, %llu ms", function.name, options.size[0],
                                                        options.size[1], options.size[2], kernel->program.instructions - kernel->program.table_words, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
                releaseKernel(kernel);
                keepBytes(firstName, bytes);
                writeWanted(device, firstName, bytes, nil, nil);
                sayPrinting(device, ready->prints_nowhere, function);
                os_unfair_lock_lock(&keptLock);
                firstOnly = firstOnly ?: [NSMutableSet set];
                if (mayBeTried(name)) {
                    [firstOnly addObject:name];
                }
                os_unfair_lock_unlock(&keptLock);
                *soon = kBroadcomV3D71IsFirst;
                return ready;
            }
            if (kernel != NULL) { // (then it is waited for)
                releaseKernel(kernel);
                kernel = NULL;
            }
        }
        options.allowed = allowed;
    }
    kernel = kernel ?: createKernel(bitcode.bytes, bitcode.length, &options);
    if (named != NULL && kernel != NULL && !own && isToFail("best")) {
        releaseKernel(kernel);
        kernel = NULL;
    }
    if (stop != NULL && *stop) { // the process ends, and this is not to be kept
        [device note:[NSString stringWithFormat:@"the kernel %@%s is given up after %llu ms, as the process ends", function.name, own ? " with known arguments" : "", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
        if (kernel != NULL) {
            releaseKernel(kernel);
        }
        return NULL;
    }
    if (kernel == NULL || kernel->error[0] != 0) {
        *never = kernel != NULL && !mayPass(kernel->error);
        if (!own) {
            [device say:[NSString stringWithFormat:@"no program for the kernel %@: %s", function.name, kernel != NULL ? kernel->error : "no memory"]];
            BroadcomV3D71KeepFailed(function, nil);
        }
        if (kernel != NULL) {
            releaseKernel(kernel);
        }
        return (__bridge void *)notMade();
    }
    [device note:[NSString stringWithFormat:@"the kernel %@%s for threadgroups of %u x %u x %u: %u instructions, %llu ms%s", function.name, own ? " with known arguments" : "",
                                           options.size[0], options.size[1], options.size[2], kernel->program.instructions - kernel->program.table_words,
                                           (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000, kernel->second_bytes != 0 ? ", two tables" : ""]];
    bytes = withOrigin(keepKernel(kernel), &wanted, nil);
    ready = isWanted(bytes, &wanted, nil) ? kernelOf(bytes) : NULL;
    *never = ready == NULL && isTooLarge(&kernel->program);
    releaseKernel(kernel);
    if (ready == NULL) {
        if (!own) {
            [device say:[NSString stringWithFormat:@"no program for the kernel %@: %@", function.name, *never ? @"it is larger than the plug-in takes" : @"no memory"]];
        }
        return (__bridge void *)notMade();
    }
    sayPrinting(device, ready->prints_nowhere, function);
    keepBytes(name, bytes);
    if (!own) {
        take(name, bytes);
    }
    if (file != nil) {
        writeWanted(device, name, bytes, nil, nil);
    }
    return ready;
}

/// The name of an answer about a kernel, in a making. `question`: "width", "check"
static NSString *nameOfAnswer(const char *question, const uint8_t *making, NSData *same, const struct v3dc_kernel_options *options)
{
    uint8_t base[CC_SHA256_DIGEST_LENGTH];
    baseOfKernel(base, making, same, options);
    CC_SHA256_CTX sum;
    beginName(&sum, question, making);
    CC_SHA256_Update(&sum, base, sizeof(base));
    return digestOf(&sum, making != NULL);
}

#pragma mark Programs for known numbers

// What BroadcomV3D71KnownDraws.m makes beside a general program, for numbers that come again and again. The glass of a desktop has the same ones after each login, so they are kept too: of a
// general program one file (<name>.v3dcn) with all of them, the one used last in front, and with the words that they go by. No place where nothing counts is written.
// Such a program gives the bits of one general program and of no other. So the name is a digest of that one itself, word for word, with all that is said of it; and of the compiler's very
// sources, for a compiler may make these otherwise and all others as before (compiler/made.txt says nothing of them).

enum { kNumbersMagic = 0x4e443356, kMostOfNumbers = 32, kMostNumberWords = 32 * V3DC_USED_WORDS };
/// Each of a file. Then `words` masks, as many words under them, struct v3dc_pipeline without its pointers and without the vertices' programs, which are the general one's, and the fragment
/// program's instructions and uniforms
struct NumbersHead {
    uint32_t magic, version, bytes, pipelineBytes, count, words;
    struct {
        uint32_t buffer, words;
    } pieces[V3DC_KNOWN];
};

static BOOL sameProgram(const struct v3dc_program *a, const struct v3dc_program *b)
{
    if (a->instructions != b->instructions || a->table_words != b->table_words || a->uniform_count != b->uniform_count || a->four_threads != b->four_threads
        || a->single_segment != b->single_segment || a->spill_bytes != b->spill_bytes || memcmp(a->code, b->code, a->instructions * sizeof(a->code[0])) != 0) {
        return NO;
    }
    for (uint32_t i = 0; i < a->uniform_count; i++) {
        if (a->uniforms[i].kind != b->uniforms[i].kind || a->uniforms[i].buffer != b->uniforms[i].buffer || a->uniforms[i].value != b->uniforms[i].value) {
            return NO;
        }
    }
    return YES;
}

/// `general`: what keep() makes of it. Nil: nothing is kept, for want of a folder or of a compiler that says which it is
static NSString *nameOfNumbers(NSData *general)
{
    if (made == NULL || atomic_load(&anotherCompiler) || atomic_load(&otherSources) || folderOfKept() == nil) {
        return nil;
    }
    CC_SHA256_CTX sum;
    beginName(&sum, "numbers", made->sources);
    sumWhole(&sum, general);
    return digestOf(&sum, YES);
}

/// Nil: these are no numbers, or more than there is room for
static NSData *bytesOfNumbers(const struct BroadcomV3D71KeptNumbers *one)
{
    struct NumbersHead head = {.magic = kNumbersMagic, .version = V3DC_VERSION, .pipelineBytes = sizeof(struct v3dc_pipeline), .count = one->count};
    if (one->count == 0 || one->count > V3DC_KNOWN || isTooLarge(&one->programs->fragment)) {
        return nil;
    }
    for (uint32_t i = 0; i < one->count; i++) {
        if (one->pieces[i].buffer >= 31 || one->pieces[i].words > kMostNumberWords - head.words) {
            return nil;
        }
        head.pieces[i].buffer = one->pieces[i].buffer;
        head.pieces[i].words = one->pieces[i].words;
        head.words += one->pieces[i].words;
    }
    if (head.words == 0) {
        return nil;
    }
    const struct v3dc_program *const fragment = &one->programs->fragment;
    NSMutableData *all = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [all appendBytes:one->masks length:4 * (size_t)head.words];
    for (uint32_t i = 0; i < head.words; i++) {
        const uint32_t word = one->held[i] & one->masks[i]; // (what does not count is nobody's to know)
        [all appendBytes:&word length:sizeof(word)];
    }
    struct v3dc_pipeline *plain = malloc(sizeof(*plain));
    if (plain == NULL) {
        return nil;
    }
    memcpy(plain, one->programs, sizeof(*plain)); // (with the gaps between its fields)
    memset(&plain->vertex, 0, sizeof(plain->vertex));
    memset(&plain->bin, 0, sizeof(plain->bin));
    plain->fragment.code = NULL;
    plain->fragment.uniforms = NULL;
    [all appendBytes:plain length:sizeof(*plain)];
    free(plain);
    [all appendBytes:fragment->code length:(size_t)fragment->instructions * sizeof(fragment->code[0])];
    [all appendBytes:fragment->uniforms length:(size_t)fragment->uniform_count * sizeof(fragment->uniforms[0])];
    all.length = (all.length + 7) & ~(NSUInteger)7;
    head.bytes = (uint32_t)all.length;
    memcpy(all.mutableBytes, &head, sizeof(head));
    return all;
}

/// The next one of a file from `at` on. NO: there is none that is whole. (The file's check sum is right: this is for one that somebody made up)
static BOOL nextNumbers(NSData *file, size_t *at, struct NumbersHead *head)
{
    if (file.length - *at < sizeof(*head)) {
        return NO;
    }
    memcpy(head, (const uint8_t *)file.bytes + *at, sizeof(*head));
    uint32_t words = 0;
    if (head->magic != kNumbersMagic || head->version != V3DC_VERSION || head->pipelineBytes != sizeof(struct v3dc_pipeline) || head->bytes > file.length - *at || head->bytes % 8 != 0
        || head->count == 0 || head->count > V3DC_KNOWN || head->words == 0 || head->words > kMostNumberWords
        || head->bytes < sizeof(*head) + 8 * (size_t)head->words + sizeof(struct v3dc_pipeline)) {
        return NO;
    }
    for (uint32_t i = 0; i < head->count; i++) {
        if (head->pieces[i].buffer >= 31 || head->pieces[i].words > kMostNumberWords) {
            return NO;
        }
        words += head->pieces[i].words;
    }
    *at += head->bytes;
    return words == head->words;
}

/// The program of such bytes, with the vertices' programs of the general one, in one piece to free. NULL: it is not sound
static struct v3dc_pipeline *programOfNumbers(const uint8_t *bytes, const struct NumbersHead *head, const struct v3dc_pipeline *general)
{
    struct v3dc_pipeline *plain = malloc(sizeof(*plain)), *programs = NULL;
    if (plain == NULL) {
        return NULL;
    }
    const uint8_t *const from = bytes + sizeof(*head) + 8 * (size_t)head->words;
    memcpy(plain, from, sizeof(*plain));
    const size_t code = (size_t)plain->fragment.instructions * sizeof(uint64_t), uniforms = (size_t)plain->fragment.uniform_count * sizeof(struct v3dc_uniform);
    const size_t length = sizeof(*head) + 8 * (size_t)head->words + sizeof(*plain) + code + uniforms;
    if (plain->version == V3DC_VERSION && plain->error[0] == 0 && plain->attribute_count <= V3DC_ATTRIBUTES && !isTooLarge(&plain->fragment) && ((length + 7) & ~(size_t)7) == head->bytes) {
        // (one way to a program: through the bytes that keep() makes, which programsOf() looks at)
        plain->fragment.code = (const uint64_t *)(const void *)(from + sizeof(*plain));
        plain->fragment.uniforms = (const struct v3dc_uniform *)(const void *)(from + sizeof(*plain) + code);
        plain->vertex = general->vertex;
        plain->bin = general->bin;
        programs = programsOf(keep(plain));
        if (programs != NULL && !BroadcomV3D71SoundPipeline(programs, NO)) {
            free(programs);
            programs = NULL;
        }
    }
    free(plain);
    return programs;
}

void BroadcomV3D71KeptFor(BroadcomV3D71Device *device, const struct v3dc_pipeline *general, void (^each)(const struct BroadcomV3D71KeptNumbers *one))
{
    NSData *const whole = keep(general); // (a copy: the caller's may be gone when the queue has its turn)
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ // (a file of some KB; and the first pictures after a login are slower without it)
        @autoreleasepool {
            NSString *const name = nameOfNumbers(whole);
            NSData *const file = name != nil ? readFrom(kOwn, name, "n") : nil;
            struct v3dc_pipeline *const own = file != nil ? programsOf(whole) : NULL;
            struct NumbersHead head;
            uint32_t count = 0;
            for (size_t at = 0, from = 0; own != NULL && count < kMostOfNumbers && nextNumbers(file, &at, &head); from = at, count++) {
                const uint8_t *const bytes = (const uint8_t *)file.bytes + from;
                struct BroadcomV3D71KeptNumbers one = {.count = head.count, .masks = (const uint32_t *)(const void *)(bytes + sizeof(head)), .programs = programOfNumbers(bytes, &head, own)};
                one.held = one.masks + head.words;
                memcpy(one.pieces, head.pieces, sizeof(one.pieces));
                if (one.programs != NULL) {
                    each(&one);
                }
            }
            NSString *const function = own != NULL ? @(own->fragment_name) : nil;
            free(own);
            if (count != 0) {
                noteOnce(device, [NSString stringWithFormat:@"%u programs for known numbers of %s are from the folder of kept ones", count, function.UTF8String]);
            }
            each(NULL);
        }
    });
}

void BroadcomV3D71KeepNumbers(BroadcomV3D71Device *device, const struct v3dc_pipeline *general, const struct BroadcomV3D71KeptNumbers *one)
{
    if (folderOfKept() == nil || !sameProgram(&one->programs->vertex, &general->vertex) || !sameProgram(&one->programs->bin, &general->bin)) {
        return; // (with other programs for the vertices it is not beside this one)
    }
    NSData *const whole = keep(general), *const fresh = bytesOfNumbers(one);
    if (fresh == nil) {
        return;
    }
    writeLater(whole.length + fresh.length, ^{
        NSString *const name = nameOfNumbers(whole);
        NSData *const there = name != nil ? readFrom(kOwn, name, "n") : nil;
        if (name == nil) {
            return;
        }
        // In front, and of those that are there all others, as long as there is room: so the one that has not been used for the longest goes. One that is there already comes to the front only
        // from the second half: else each login would write the file once for each of its programs
        struct NumbersHead head, own;
        memcpy(&own, fresh.bytes, sizeof(own));
        const size_t numbers = offsetof(struct NumbersHead, count), length = sizeof(own) - numbers + 8 * (size_t)own.words; // what they go by
        NSMutableData *all = [fresh mutableCopy];
        uint32_t count = 1;
        for (size_t at = 0, from = 0, k = 0; there != nil && nextNumbers(there, &at, &head); from = at, k++) {
            const uint8_t *const bytes = (const uint8_t *)there.bytes + from;
            const BOOL same = head.words == own.words && memcmp(bytes + numbers, (const uint8_t *)fresh.bytes + numbers, length) == 0;
            if (same && k < kMostOfNumbers / 2) {
                return;
            }
            if (!same && count < kMostOfNumbers) {
                [all appendBytes:bytes length:head.bytes];
                count++;
            }
        }
        writeOrSay(device, [fileOf(name) stringByAppendingString:@"n"], name, all);
    });
}

BOOL BroadcomV3D71TellsCaller(void)
{
    static int always; // 1: everybody, -1: nobody
    static const void *ours, *metal;
    static const void *(*imageOf)(const void *); // dyld's, which looks for no symbol: dladdr() goes through all of an image's for each frame
    static const char *(*pathOf)(const void *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *late = getenv("V3DLATE");
        always = BroadcomV3D71IsWindowServer() ? -1 : late == NULL ? 0 : atoi(late) != 0 ? -1 : 1;
        Dl_info info;
        ours = dladdr((const void *)BroadcomV3D71TellsCaller, &info) != 0 ? info.dli_fbase : NULL;
        metal = dladdr((__bridge const void *)NSClassFromString(@"_MTLDevice"), &info) != 0 ? info.dli_fbase : NULL;
        imageOf = dlsym(RTLD_DEFAULT, "dyld_image_header_containing_address");
        pathOf = dlsym(RTLD_DEFAULT, "dyld_image_path_containing_address");
    });
    if (always != 0) {
        return always > 0;
    }
    // The first on the stack that is neither this plug-in nor Metal, which has ways to make a pipeline that end in this plug-in's
    void *frames[64];
    const int count = backtrace(frames, 64);
    for (int k = 0; k < count; k++) {
        Dl_info info = {0};
        if (imageOf != NULL && pathOf != NULL) {
            info.dli_fbase = (void *)imageOf(frames[k]);
            if (info.dli_fbase == NULL || info.dli_fbase == ours || info.dli_fbase == metal) {
                continue;
            }
            info.dli_fname = pathOf(frames[k]);
        } else if (dladdr(frames[k], &info) == 0) {
            continue;
        }
        if (info.dli_fname == NULL || info.dli_fbase == ours || info.dli_fbase == metal) {
            continue;
        }
        const char *slash = strrchr(info.dli_fname, '/');
        if (slash != NULL && strcmp(slash, "/MetalTools") == 0) {
            continue; // Metal's layers for developers (MTL_DEBUG_LAYER=1), through which a program that Xcode starts calls all of this
        }
        if (slash != NULL && (strcmp(slash, "/libANGLE-shared.dylib") == 0 || strcmp(slash, "/WebGPU") == 0)) {
            return YES; // Safari's WebGL and WebGPU, which hand a nil on to the page as an error, as they do on any GPU
        }
        return strncmp(info.dli_fname, "/System/", 8) != 0 && strncmp(info.dli_fname, "/usr/lib/", 9) != 0;
    }
    return NO;
}

/// Kept like the check is, beside it: else each process that asks a kept kernel how wide it is would load the compiler for that
NSUInteger BroadcomV3D71KernelWidth(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given)
{
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    NSData *bitcode = (options.allowed & V3DC_FOLDS) != 0 ? bitcodeOf(function) : nil;
    BOOL named = v3dc_names_simd(bitcode.bytes, bitcode.length); // most kernels do not, and are not read for it
    for (uint32_t i = 0; i < options.linked.count && bitcode.length != 0 && !named; i++) {
        named = v3dc_names_simd(options.linked.bitcode[i], options.linked.bytes[i]);
    }
    if (!named) {
        return 16;
    }
    if (!knowsCompiler(device)) {
        return 0;
    }
    NSData *const same = sameFunction(function);
    const struct v3dc_kernel_options *const asked = &options;
    NSString *name = nameOfAnswer("width", made != NULL ? made->making : NULL, same, &options);
    NSData *bytes = keptBytes(name) ?: readKept(name, "w", NULL); // <name>.v3dcw: one byte
    if (bytes.length != 1) {
        bytes = ofBefore("w", ^(const uint8_t *making) { return nameOfAnswer("width", making, same, asked); }, ^BOOL(NSData *found) { return found.length == 1; });
        if (bytes == nil) {
            if (!load(device) || widthOf == NULL) {
                return 0;
            }
            const uint8_t width = (uint8_t)widthOf(bitcode.bytes, bitcode.length, &options);
            bytes = [NSData dataWithBytes:&width length:1];
        }
        NSString *file = [fileOf(name) stringByAppendingString:@"w"];
        if (file != nil) {
            NSData *const answer = bytes;
            writeLater(1, ^{ writeKept(file, name, answer, NULL); });
        }
    }
    keepBytes(name, bytes);
    return *(const uint8_t *)bytes.bytes;
}

NSString *BroadcomV3D71WhyNoKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given)
{
    NSData *bitcode = knowsCompiler(device) ? bitcodeOf(function) : nil;
    if (bitcode.length == 0) {
        notMade();
        return nil; // nothing is known of it: its dispatches say what is missing
    }
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    BroadcomV3D71Looking *looking = BroadcomV3D71LooksNow();
    if (looking != nil && looking->pipelines != nil) {
        [looking->pipelines addObject:pipelineOfKernel(function, options)];
    }
    NSData *const same = sameFunction(function);
    const struct v3dc_kernel_options *const asked = &options;
    // A plus; or a minus, the sources of the compiler that says so, and the reason if there is one
    enum { kReason = 1 + sizeof(((struct v3dc_made *)0)->sources) };
    BOOL (^const can)(NSData *) = ^BOOL(NSData *found) { return found.length == 1 && *(const char *)found.bytes == '+'; };
    NSString *name = nameOfAnswer("check", made != NULL ? made->making : NULL, same, &options), *file = [fileOf(name) stringByAppendingString:@"c"]; // <name>.v3dcc
    // (an archive says of kernels that can be translated alone that they can: the others are not taken)
    NSData *bytes = archived(name, can);
    if (bytes != nil) {
        take(name, bytes);
        return nil;
    }
    if (!elsewhereToo()) {
        return nil;
    }
    bytes = keptBytes(name) ?: readKept(name, "c", NULL);
    const BOOL there = bytes != nil && (can(bytes) || (bytes.length >= kReason && *(const char *)bytes.bytes == '-' && (!isNumbered(name) || areItsSources((const uint8_t *)bytes.bytes + 1))));
    if (!there && (bytes = ofBefore("c", ^(const uint8_t *making) { return nameOfAnswer("check", making, same, asked); }, can)) != nil) {
        if (file != nil) {
            NSData *const answer = bytes;
            writeLater(1, ^{ writeKept(file, name, answer, NULL); });
        }
    } else if (!there) {
        ask(kAskedCheck, name, @[function], NULL, &options);
        if (!load(device) || checkKernel == NULL) {
            notMade();
            return nil;
        }
        char error[256] = {0};
        const BOOL good = checkKernel(bitcode.bytes, bitcode.length, &options, error);
        error[sizeof(error) - 1] = 0;
        if (!good && mayPass(error)) { // no answer, and none to be kept
            notMade();
            return nil;
        }
        NSMutableData *fresh = [NSMutableData dataWithBytes:good ? "+" : "-" length:1];
        if (!good) {
            [fresh appendBytes:made != NULL ? made->sources : (const uint8_t[16]){0} length:16];
            [fresh appendBytes:error length:strlen(error)];
            BroadcomV3D71KeepFailed(function, nil);
        }
        bytes = fresh;
        if (file != nil) {
            writeLater(fresh.length, ^{ writeKept(file, name, fresh, NULL); });
        }
    }
    keepBytes(name, bytes);
    if (*(const char *)bytes.bytes == '+') {
        take(name, bytes);
        return nil;
    }
    NSString *why = [[NSString alloc] initWithData:[bytes subdataWithRange:NSMakeRange(kReason, bytes.length - kReason)] encoding:NSUTF8StringEncoding];
    const MTLFunctionType is = function.functionType; // (whether an object or a mesh function may be here its pipeline has looked at)
    why = mistakeWith(function, is == MTLFunctionTypeMesh || is == MTLFunctionTypeObject ? is : MTLFunctionTypeKernel) ?: (why.length != 0 ? why : @"it is not translated");
    [device say:[NSString stringWithFormat:@"no program for the kernel %@: %@", function.name, why]];
    return why;
}

void BroadcomV3D71FreeKernel(const struct v3dc_kernel *kernel)
{
    free((void *)kernel); // one piece of kernelOf()
}

uint32_t BroadcomV3D71KernelDispatch(BroadcomV3D71Device *device, const struct v3dc_kernel *kernel, const uint32_t groups[3], uint32_t code,
                                     uint32_t cfg[7])
{
    return load(device) && dispatchOf != NULL ? dispatchOf(kernel, device.info->patch, groups, code, cfg) : 0;
}

@implementation BroadcomV3D71Linked {
    NSArray<NSData *> *_bitcode;
    NSArray<id<MTLFunction>> *_functions; // as many
    NSArray<id<MTLFunction>> *_private;
    const char **_names;
    const void **_pieces; // also the key in linkedSame
    size_t *_lengths;
}

+ (instancetype)of:(MTLLinkedFunctions *)functions
{
    return [self of:functions libraries:nil];
}

BOOL BroadcomV3D71JoinsLibraries(void)
{
    static dispatch_once_t once;
    static BOOL joins;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DLIBRARIES");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        joins = said != NULL ? atoi(said) != 0 : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dlibraries=0") == NULL;
    });
    return joins;
}

+ (instancetype)of:(MTLLinkedFunctions *)functions with:(NSArray<id<MTLDynamicLibrary>> *)preloaded for:(id<MTLFunction>)function
            device:(BroadcomV3D71Device *)device why:(NSString **)why
{
    if (function == nil || !BroadcomV3D71JoinsLibraries()) {
        return [self of:functions];
    }
    NSError *error = nil;
    NSArray<id<MTLDynamicLibrary>> *found = [device loadDynamicLibrariesForFunction:function insertLibraries:preloaded options:0 error:&error];
    if (found == nil && error != nil && why != NULL) {
        *why = error.localizedDescription;
    }
    // (if one is missing, those that the program gave itself may have all that is called)
    return [self of:functions libraries:found ?: preloaded];
}

/// The modules of a compiled library, each once: Metal's container has a table of functions, and each entry says where the module lies that has its code. Of a
/// dynamic library many functions have one module. `data` may have slices for several GPUs
static NSArray<NSData *> *modulesOf(NSData *data)
{
    const uint8_t *all = data.bytes, *of = all;
    uint64_t length = data.length;
    uint32_t words[5];
    if (length >= 8 && memcmp(all, "\xca\xfe\xba\xbe", 4) == 0) {
        memcpy(words, all + 4, 4);
        const uint32_t slices = OSSwapBigToHostInt32(words[0]);
        for (uint32_t k = 0; k < slices && 8 + 20 * ((uint64_t)k + 1) <= data.length; k++) {
            memcpy(words, all + 8 + 20 * k, sizeof(words));
            const uint64_t at = OSSwapBigToHostInt32(words[2]), bytes = OSSwapBigToHostInt32(words[3]);
            if (at + bytes <= data.length && bytes >= 88 && memcmp(all + at, "MTLB", 4) == 0) {
                of = all + at;
                length = bytes;
                break;
            }
        }
    }
    uint64_t header[9]; // the table of functions is at [1], what the entries call the beginning of the modules at [7]
    if (length < 16 + sizeof(header) || memcmp(of, "MTLB", 4) != 0) {
        return @[];
    }
    memcpy(header, of + 16, sizeof(header));
    NSMutableArray<NSData *> *modules = [NSMutableArray array];
    uint32_t count = 0;
    if (header[1] > length - 4) {
        return @[];
    }
    memcpy(&count, of + header[1], 4);
    for (uint64_t at = header[1] + 4; count != 0 && at + 4 <= length; count--) {
        uint32_t bytes;
        memcpy(&bytes, of + at, 4);
        if (bytes < 4 || bytes > length - at) {
            break;
        }
        uint64_t offsets[3] = {0}, size = 0;
        for (uint64_t p = at + 4; p + 6 <= at + bytes && memcmp(of + p, "ENDT", 4) != 0;) {
            uint16_t body;
            memcpy(&body, of + p + 4, 2);
            if (p + 6 + body > at + bytes) {
                break;
            }
            if (memcmp(of + p, "OFFT", 4) == 0 && body == sizeof(offsets)) {
                memcpy(offsets, of + p + 6, sizeof(offsets));
            } else if (memcmp(of + p, "MDSZ", 4) == 0 && body == sizeof(size)) {
                memcpy(&size, of + p + 6, sizeof(size));
            }
            p += 6 + body;
        }
        if (size != 0 && header[7] <= length && offsets[2] <= length - header[7] && size <= length - header[7] - offsets[2]) {
            NSData *module = [NSData dataWithBytes:of + header[7] + offsets[2] length:size];
            if (![modules containsObject:module]) { // (entries of one module may each have a copy of it)
                [modules addObject:module];
            }
        }
        at += bytes;
    }
    return modules;
}

+ (instancetype)of:(MTLLinkedFunctions *)functions libraries:(NSArray<id<MTLDynamicLibrary>> *)libraries
{
    NSMutableArray<id<MTLFunction>> *all = [NSMutableArray array];
    [all addObjectsFromArray:functions.functions ?: @[]];
    [all addObjectsFromArray:functions.privateFunctions ?: @[]];
    // Metal compiles these before the pipeline; here the bitcode is all that there is of them
    [all addObjectsFromArray:functions.binaryFunctions ?: @[]];
    BroadcomV3D71Linked *linked = all.count != 0 || libraries.count != 0 ? [[self alloc] initWithFunctions:all libraries:libraries] : nil;
    if (linked != nil) {
        linked->_private = [functions.privateFunctions copy] ?: @[]; // (nil would find everything, at 0)
    }
    return linked;
}

- (instancetype)initWithFunctions:(NSArray<id<MTLFunction>> *)functions libraries:(NSArray<id<MTLDynamicLibrary>> *)libraries
{
    self = [super init];
    if (self != nil) {
        NSMutableArray<NSData *> *bitcode = [NSMutableArray array];
        NSMutableArray<id<MTLFunction>> *kept = [NSMutableArray array];
        NSMutableArray<NSData *> *modules = [NSMutableArray array], *same = [NSMutableArray array]; // `same`: sameOf() of each of `modules`
        for (id library in libraries) {
            NSData *air = [library respondsToSelector:@selector(airData)] ? (NSData *)[(_MTLDynamicLibrary *)library airData] : nil;
            NSArray<NSData *> *found = modulesOf(air);
            static const char key; // worked out once for each library
            NSArray<NSData *> *known = objc_getAssociatedObject(library, &key);
            if (known.count != found.count) {
                NSMutableArray<NSData *> *fresh = [NSMutableArray array];
                for (NSData *module in found) {
                    [fresh addObject:sameOf(module.bytes, module.length)];
                }
                objc_setAssociatedObject(library, &key, known = fresh, OBJC_ASSOCIATION_RETAIN);
            }
            [modules addObjectsFromArray:found];
            [same addObjectsFromArray:known];
        }
        NSMutableData *all = [NSMutableData data];
        const NSUInteger room = functions.count + modules.count;
        _names = calloc(room, sizeof(*_names));
        _pieces = calloc(room, sizeof(*_pieces));
        _lengths = calloc(room, sizeof(*_lengths));
        for (id<MTLFunction> function in functions) {
            // one without bitcode is missed when something calls it
            NSData *data = bitcodeOf(function);
            if (data.length == 0 || _names == NULL || _pieces == NULL || _lengths == NULL) {
                continue;
            }
            _names[bitcode.count] = strdup(function.name.UTF8String ?: "");
            _pieces[bitcode.count] = data.bytes;
            _lengths[bitcode.count] = data.length;
            [bitcode addObject:data];
            [kept addObject:function];
            [all appendData:sameFunction(function)];
        }
        for (NSData *module in _names != NULL && _pieces != NULL && _lengths != NULL ? modules : @[]) {
            [all appendData:same[bitcode.count - kept.count]];
            _names[bitcode.count] = strdup(V3DC_OF_LIBRARY);
            _pieces[bitcode.count] = module.bytes;
            _lengths[bitcode.count] = module.length;
            [bitcode addObject:module];
        }
        _bitcode = bitcode;
        _functions = kept;
        if (bitcode.count != 0) {
            os_unfair_lock_lock(&linkedLock);
            linkedSame = linkedSame ?: [NSMutableDictionary dictionary];
            linkedSame[[NSValue valueWithPointer:_pieces]] = all;
            os_unfair_lock_unlock(&linkedLock);
        }
    }
    return self;
}

- (uint32_t)numberOf:(id<MTLFunction>)function
{
    const NSUInteger at = [_functions indexOfObjectIdenticalTo:function];
    if (at != NSNotFound) {
        return [_private indexOfObjectIdenticalTo:function] == NSNotFound ? (uint32_t)at + 1 : 0;
    }
    // the same function asked of its library once more is another object
    NSData *const bitcode = bitcodeOf(function);
    for (NSUInteger k = 0; k < _functions.count; k++) {
        if ([_functions[k].name isEqualToString:function.name] && [_bitcode[k] isEqual:bitcode] && [_private indexOfObjectIdenticalTo:_functions[k]] == NSNotFound) {
            return (uint32_t)k + 1;
        }
    }
    return 0;
}

- (id<MTLFunction>)functionNamed:(NSString *)name
{
    for (id<MTLFunction> function in _functions) {
        if ([function.name isEqualToString:name] && [_private indexOfObjectIdenticalTo:function] == NSNotFound) {
            return function;
        }
    }
    return nil;
}

- (void)dealloc
{
    os_unfair_lock_lock(&linkedLock);
    [linkedSame removeObjectForKey:[NSValue valueWithPointer:_pieces]]; // before the memory can be another's
    os_unfair_lock_unlock(&linkedLock);
    for (NSUInteger i = 0; i < _bitcode.count; i++) {
        free((void *)_names[i]);
    }
    free(_names);
    free(_pieces);
    free(_lengths);
}

- (struct v3dc_linked)list
{
    return (struct v3dc_linked){.count = (uint32_t)_bitcode.count, .names = _names, .bitcode = _pieces, .bytes = _lengths};
}

@end
