// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Compiler.m
//  BroadcomV3D71MTLDriver
//

#import <objc/runtime.h>
#import <sys/sysctl.h>
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Told.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <fcntl.h>
#import <libkern/OSByteOrder.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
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
static NSData *compilerDigest; // which build the library is: programs that another compiler made are not this one's
static NSSet<NSData *> *itsNumbers; // of all parts of the file that the digest is from
static _Atomic BOOL anotherCompiler; // and the library that was loaded is of another build: what it makes has no name

/// Each text once in a program's life: a pipeline is made again and again, and what it lacks is the same each time.
static void onceOnly(BroadcomV3D71Device *device, NSString *text, BOOL wrong)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableSet<NSString *> *said;
    os_unfair_lock_lock(&lock);
    said = said ?: [NSMutableSet new];
    const BOOL known = [said containsObject:text];
    if (!known && said.count < 512) {
        [said addObject:text];
    }
    os_unfair_lock_unlock(&lock);
    if (!known && wrong) {
        [device say:text];
    } else if (!known) {
        [device note:text];
    }
}

static void sayOnce(BroadcomV3D71Device *device, NSString *text)
{
    onceOnly(device, text, YES);
}

static void sayPrinting(BroadcomV3D71Device *device, bool nowhere, id<MTLFunction> kernel)
{
    if (nowhere) {
        sayOnce(device, kernel == nil ? @"a vertex or a fragment function writes text to a log (os_log): it runs, and the text goes nowhere"
                        : [NSString stringWithFormat:@"the kernel %@ writes text to a log (os_log) in a way that is not known here: it runs, and that text goes nowhere", kernel.name]);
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

static NSString *compilersPath(void)
{
    return [[NSBundle bundleForClass:[BroadcomV3D71Device class]].bundlePath stringByAppendingPathComponent:@"Contents/Frameworks/libBroadcomV3D71Compiler.dylib"];
}

static NSData *numberIn(const struct mach_header_64 *header)
{
    const uint8_t *command = (const uint8_t *)(header + 1), *end = header->magic == MH_MAGIC_64 ? command + header->sizeofcmds : command;
    while (end - command >= (ptrdiff_t)sizeof(struct uuid_command)) {
        const struct load_command *c = (const void *)command;
        if (c->cmd == LC_UUID) {
            return [NSData dataWithBytes:((const struct uuid_command *)(const void *)c)->uuid length:16];
        }
        command += MAX(c->cmdsize, (uint32_t)sizeof(*c));
    }
    return nil;
}

/// Reads the numbers that the linker gave the library: another for each build, and another for each processor's part of the file. Programs are named
/// after the first part's, whichever is loaded: what a tool makes on a Mac is found on a Pi, and which part the loader takes for a tool is another in
/// each macOS (27.2 takes the arm64e one for an arm64 program too)
static void readNumbers(NSString *path)
{
    NSMutableSet<NSData *> *numbers = [NSMutableSet set];
    enum { kHead = 32768, kMostParts = 8 };
    const int from = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    uint8_t *bytes = from >= 0 ? malloc(kHead) : NULL;
    if (bytes != NULL) {
        off_t parts[kMostParts] = {0};
        uint32_t count = 1;
        struct fat_header fat;
        if (pread(from, &fat, sizeof(fat), 0) == (ssize_t)sizeof(fat) && fat.magic == FAT_CIGAM) {
            struct fat_arch each[kMostParts];
            count = MIN(OSSwapBigToHostInt32(fat.nfat_arch), (uint32_t)kMostParts);
            count = pread(from, each, count * sizeof(each[0]), sizeof(fat)) == (ssize_t)(count * sizeof(each[0])) ? count : 0;
            for (uint32_t i = 0; i < count; i++) {
                parts[i] = OSSwapBigToHostInt32(each[i].offset);
            }
        }
        for (uint32_t i = 0; i < count; i++) {
            const ssize_t got = pread(from, bytes, kHead, parts[i]);
            const struct mach_header_64 *header = (const void *)bytes;
            if (got <= (ssize_t)sizeof(*header) || header->magic != MH_MAGIC_64 || header->sizeofcmds > (size_t)got - sizeof(*header)) {
                continue;
            }
            NSData *number = numberIn(header);
            compilerDigest = i == 0 ? number : compilerDigest;
            if (number != nil) {
                [numbers addObject:number];
            }
        }
        free(bytes);
    }
    if (from >= 0) {
        close(from);
    }
    itsNumbers = numbers;
}

static void knowsNumber(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        readNumbers(compilersPath());
    });
}

static BOOL load(BroadcomV3D71Device *device)
{
    static dispatch_once_t once;
    knowsNumber();
    dispatch_once(&once, ^{
        void *library = dlopen(compilersPath().fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        if (library == NULL) {
            [device say:[NSString stringWithFormat:@"no compiler, so nothing is drawn: %s", dlerror() ?: "it does not load"]];
            return;
        }
        create = dlsym(library, "v3dc_pipeline_create");
        release = dlsym(library, "v3dc_pipeline_free");
        // The library may come long after the plug-in, which another version has replaced meanwhile, compiler and all. Its structures are others then:
        // what it writes lies beside ours, and a kept kernel is not what it takes for one. So nothing of it is called but this, which only says which it is.
        struct v3dc_pipeline *nothing = create != NULL && release != NULL ? create(NULL, 0, NULL, 0, NULL) : NULL;
        const BOOL fits = nothing != NULL && nothing->version == V3DC_VERSION;
        if (nothing != NULL) {
            release(nothing);
        }
        if (!fits) {
            [device say:create == NULL || release == NULL ? @"the compiler in the bundle has not the functions of pipeline.h, so nothing is drawn"
                                                          : @"the compiler in the bundle is of another version than this plug-in, so only what is kept is drawn"];
            anotherCompiler = YES;
            create = NULL;
            return;
        }
        // Somebody may have put another build into the bundle since its number was read: what this one makes is not kept under that
        Dl_info where;
        if (dladdr((void *)create, &where) != 0) {
            NSData *number = numberIn(where.dli_fbase); // of whichever part the loader took: not always that of the plug-in's own
            anotherCompiler = compilerDigest == nil || number == nil || ![itsNumbers containsObject:number];
        }
        if (anotherCompiler) {
            [device say:@"the compiler in the bundle has no number of its own, or is another by now: its programs are not kept"];
        }
        keysOf = dlsym(library, "v3dc_function_keys");
        createKernel = dlsym(library, "v3dc_kernel_create");
        releaseKernel = dlsym(library, "v3dc_kernel_free");
        checkKernel = dlsym(library, "v3dc_kernel_check");
        dispatchOf = dlsym(library, "v3dc_kernel_dispatch");
        keepFunctions = dlsym(library, "v3dc_keep_functions");
        if (keepFunctions != NULL) {
            keepFunctionsInFolder();
        }
        unpack = dlsym(library, "v3dc_unpack");
        stitching = dlsym(library, "v3dc_stitching");
        withLayout = dlsym(library, "v3dc_with_layout");
        description = dlsym(library, "v3dc_description");
        mostThreads = dlsym(library, "v3dc_most_threads");
        meshSays = dlsym(library, "v3dc_mesh_says");
        widthOf = dlsym(library, "v3dc_kernel_width");
        patchesOf = dlsym(library, "v3dc_patches");
    });
    return create != NULL;
}

/// Whether it is known which compiler is in the bundle, which names its programs. That is enough where they are all kept: to load it takes three
/// quarters of what a process does for its first pipeline then. (Not by a digest of the file: on a Pi that came out different in each
/// program, and never as the file's, so that it is no way to name programs.)
static BOOL knowsCompiler(BroadcomV3D71Device *device)
{
    knowsNumber();
    return compilerDigest != nil || load(device);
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
/// It also tells what it did (a list of properties), which the renderer reads from the pipeline's reflection. Nil: there is no such library, or it
/// does not take these bytes. `phones`: they are of the renderer for OpenGL ES (AppleMetalGLRenderer, for iPhone and iPad programs), whose form is
/// another one and has a library of its own, beside OpenGL ES; that one takes nothing more, and tells nothing. The other library ends the program on them.
static NSData *airOfRenderers(NSData *code, NSData *more, BOOL phones, NSData *__autoreleasing *told)
{
    static void *(*newContext)(void), (*endContext)(void *), *(*newBuffer)(void *), (*endBuffer)(void *), (*endModule)(void *);
    static const char *(*start)(void *);
    static size_t (*size)(void *);
    static void *(*generate)(void *context, const void *code, unsigned long bytes, const void *more, unsigned long moreBytes, void **told, unsigned long *toldBytes);
    static void *(*generateES)(void *context, const void *code, unsigned long bytes);
    static NSObject *guard;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        guard = [NSObject new];
        void *llvm = dlopen("/System/Library/PrivateFrameworks/GPUCompiler.framework/Versions/32023/Libraries/libLLVM.dylib", RTLD_NOW | RTLD_LOCAL);
        void *renderer = dlopen("/System/Library/Extensions/AppleMetalOpenGLRenderer.bundle/Contents/PlugIns/libGLDPlugin32023.dylib", RTLD_NOW | RTLD_LOCAL);
        void *forES = dlopen("/System/iOSSupport/System/Library/Frameworks/OpenGLES.framework/Libraries/libGLVMPlugin32023.dylib", RTLD_NOW | RTLD_LOCAL);
        if (llvm == NULL) {
            return;
        }
        newContext = dlsym(llvm, "LLVMContextCreate");
        endContext = dlsym(llvm, "LLVMContextDispose");
        newBuffer = dlsym(llvm, "LLVMWriteBitcodeToMemoryBuffer");
        endBuffer = dlsym(llvm, "LLVMDisposeMemoryBuffer");
        endModule = dlsym(llvm, "LLVMDisposeModule");
        start = dlsym(llvm, "LLVMGetBufferStart");
        size = dlsym(llvm, "LLVMGetBufferSize");
        if (newContext == NULL || endContext == NULL || newBuffer == NULL || endBuffer == NULL || endModule == NULL || start == NULL || size == NULL) {
            return;
        }
        void (*begin)(void) = renderer != NULL ? dlsym(renderer, "oglCodeGenServiceInitialize") : NULL;
        if (begin != NULL) {
            begin();
            generate = dlsym(renderer, "oglCodeGenServiceGenerateIRWithPluginDataAndPluginReturnData");
        }
        void (*beginES)(void) = forES != NULL ? dlsym(forES, "oglCodeGenServiceInitialize") : NULL;
        if (beginES != NULL) {
            beginES();
            generateES = dlsym(forES, "oglCodeGenServiceGenerateIR");
        }
    });
    if ((phones ? generateES == NULL : generate == NULL) || code.length == 0) {
        return nil;
    }
    @synchronized(guard) { // (nothing says that the library is made for several threads at once)
        void *context = newContext();
        void *said = NULL;
        unsigned long saidBytes = 0;
        void *module = phones ? generateES(context, code.bytes, code.length) : generate(context, code.bytes, code.length, more.bytes, more.length, &said, &saidBytes);
        *told = said != NULL && saidBytes != 0 ? [NSData dataWithBytes:said length:saidBytes] : nil;
        void *buffer = module != NULL ? newBuffer(module) : NULL;
        NSData *air = buffer != NULL ? [NSData dataWithBytes:start(buffer) length:size(buffer)] : nil;
        if (buffer != NULL) {
            endBuffer(buffer);
        }
        if (module != NULL) {
            endModule(module);
        }
        endContext(context);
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
/// fills, and leaves it to the driver's compiler to change the function: it gets the text behind the code (compiler/links.c).
static NSData *laidOut(id<MTLFunction> function, NSData *air, NSData *told)
{
    NSDictionary *says = told.length != 0 && air.length != 0 ? [NSPropertyListSerialization propertyListWithData:told options:0 format:NULL error:NULL] : nil;
    NSString *layout = [says isKindOfClass:[NSDictionary class]] ? says[@"LinkerScript_module"] : nil;
    if (![layout isKindOfClass:[NSString class]] || layout.length == 0 || !load((BroadcomV3D71Device *)function.device) || withLayout == NULL) {
        return air;
    }
    size_t length = 0;
    void *bytes = withLayout(air.bytes, air.length, layout.UTF8String, &length);
    return bytes != NULL ? [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES] : air;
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
            air = airOfRenderers(code, [(id)function respondsToSelector:@selector(pluginData)] ? [(id)function pluginData] : nil,
                                 [(id)function bitcodeType] == 3, &told) ?: [NSData data];
            air = laidOut(function, air, told);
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
// which checks what it reads. A file has a digest before them (readFile()): these checks alone took a file with a wrong bit for good.

struct Kept {
    uint32_t magic, version, bytes, pipelineBytes;
    struct v3dc_pipeline pipeline; // its pointers mean nothing
    // then the three programs' instructions, then their uniforms: fragment, vertex, bin
};
enum { kMagic = 0x43443356, kMostOfEach = 1 << 20 };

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
    if (head.magic != kMagic || head.version != V3DC_VERSION || head.pipelineBytes != sizeof(struct v3dc_pipeline) || head.bytes != bytes.length
        || head.pipeline.version != V3DC_VERSION || head.pipeline.error[0] != 0 || head.pipeline.attribute_count > V3DC_ATTRIBUTES) {
        return NULL;
    }
    size_t rest = sizeof(head);
    for (int i = 0; i < 3; i++) {
        if (three[i]->instructions > kMostOfEach || three[i]->uniform_count > kMostOfEach) {
            return NULL;
        }
        rest += (size_t)three[i]->instructions * sizeof(uint64_t) + (size_t)three[i]->uniform_count * sizeof(struct v3dc_uniform);
    }
    if (rest != bytes.length) {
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
    struct v3dc_pipeline *programs = malloc(first + bytes.length - sizeof(head));
    if (programs == NULL) {
        return NULL;
    }
    uint8_t *to = (uint8_t *)programs + first;
    memcpy(to, (const uint8_t *)bytes.bytes + sizeof(head), bytes.length - sizeof(head));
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
    if (head.magic != kKernelMagic || head.version != V3DC_VERSION || head.kernelBytes != sizeof(struct v3dc_kernel) || head.bytes != bytes.length
        || head.kernel.version != V3DC_VERSION || head.kernel.error[0] != 0 || program->instructions > kMostOfEach || program->uniform_count > kMostOfEach
        || sizeof(head) + (size_t)program->instructions * sizeof(uint64_t) + (size_t)program->uniform_count * sizeof(struct v3dc_uniform) != bytes.length) {
        return NULL;
    }
    head.kernel.name[sizeof(head.kernel.name) - 1] = 0;
    const size_t first = (sizeof(struct v3dc_kernel) + 7) & ~(size_t)7;
    struct v3dc_kernel *kernel = malloc(first + bytes.length - sizeof(head));
    if (kernel == NULL) {
        return NULL;
    }
    uint8_t *to = (uint8_t *)kernel + first;
    memcpy(to, (const uint8_t *)bytes.bytes + sizeof(head), bytes.length - sizeof(head));
    program->code = (const uint64_t *)(void *)to;
    program->uniforms = (const struct v3dc_uniform *)(void *)(to + (size_t)program->instructions * sizeof(uint64_t));
    *kernel = head.kernel;
    return kernel;
}

static NSString *digestOf(CC_SHA256_CTX *sum)
{
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, sum);
    char name[2 * sizeof(digest)];
    for (size_t i = 0; i < sizeof(digest); i++) {
        name[2 * i] = "0123456789abcdef"[digest[i] >> 4];
        name[2 * i + 1] = "0123456789abcdef"[digest[i] & 15];
    }
    return [[NSString alloc] initWithBytes:name length:sizeof(name) encoding:NSASCIIStringEncoding];
}

static void sumLinked(CC_SHA256_CTX *sum, const struct v3dc_linked *linked)
{
    CC_SHA256_Update(sum, &linked->count, sizeof(linked->count));
    for (uint32_t k = 0; k < linked->count; k++) {
        const uint64_t length = linked->bytes[k];
        CC_SHA256_Update(sum, linked->names[k], (CC_LONG)strlen(linked->names[k]) + 1);
        CC_SHA256_Update(sum, &length, sizeof(length));
        CC_SHA256_Update(sum, linked->bitcode[k], (CC_LONG)length);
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

static NSString *nameOfKernel(NSData *bitcode, const struct v3dc_kernel_options *options)
{
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    // every option, one by one: what lies between them in the structure is nobody's
    const uint32_t numbers[14] = {V3DC_VERSION, options->gpu_patch, options->allowed, options->size[0], options->size[1], options->size[2], options->wide,
                                 options->bounded, (uint32_t)bitcode.length, options->index_buffer, options->index_bytes,
                                 options->after_objects, options->payload_bytes, options->near};
    CC_SHA256_Update(&sum, "kernel", 6);
    CC_SHA256_Update(&sum, compilerDigest.bytes, (CC_LONG)compilerDigest.length);
    CC_SHA256_Update(&sum, numbers, sizeof(numbers));
    CC_SHA256_Update(&sum, options->threadgroup_lengths, sizeof(options->threadgroup_lengths));
    CC_SHA256_Update(&sum, options->block, sizeof(options->block));
    CC_SHA256_Update(&sum, options->image_formats, sizeof(options->image_formats));
    CC_SHA256_Update(&sum, &options->mixing, sizeof(options->mixing)); // (it has no gaps)
    CC_SHA256_Update(&sum, options->fetches, sizeof(options->fetches));
    sumLinked(&sum, &options->linked);
    for (uint32_t i = 0; i < options->known_count; i++) {
        const uint32_t piece[3] = {options->known[i].buffer, options->known[i].offset, options->known[i].count};
        CC_SHA256_Update(&sum, piece, sizeof(piece));
        CC_SHA256_Update(&sum, options->known[i].bytes, options->known[i].count);
    }
    if (options->known_count != 0) {
        const uint8_t way[3] = {options->known_plain, options->known_apart, options->known_rounds};
        CC_SHA256_Update(&sum, way, sizeof(way));
    }
    CC_SHA256_Update(&sum, bitcode.bytes, (CC_LONG)bitcode.length);
    return digestOf(&sum);
}

static NSString *nameOf(NSData *vertex, NSData *fragment, const struct v3dc_options *options)
{
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    // every option that makes other programs: programs for points, and for the formats of the textures written, are others
    const uint32_t numbers[26] = {V3DC_VERSION, options->gpu_patch, options->allowed, options->render_targets, options->float32_targets, options->samples,
                                  options->alpha_to_coverage, options->vertex_wide, options->fragment_wide, (uint32_t)vertex.length,
                                  (uint32_t)fragment.length, options->points, options->layers, options->viewports,
                                  options->alpha_to_one, options->views, options->stencil_alone, options->points_up, options->corners, options->fragment_near, options->of_tile, options->covers,
                                  options->alpha_test, options->round_points, options->pixels, options->clips_off};
    CC_SHA256_Update(&sum, compilerDigest.bytes, (CC_LONG)compilerDigest.length);
    CC_SHA256_Update(&sum, numbers, sizeof(numbers));
    CC_SHA256_Update(&sum, options->vertex_image_formats, sizeof(options->vertex_image_formats));
    CC_SHA256_Update(&sum, options->fragment_image_formats, sizeof(options->fragment_image_formats));
    CC_SHA256_Update(&sum, options->packed_attributes, sizeof(options->packed_attributes));
    CC_SHA256_Update(&sum, &options->patch, sizeof(options->patch)); // (it has no gaps)
    CC_SHA256_Update(&sum, &options->vertex_mixing, sizeof(options->vertex_mixing)); // (likewise)
    CC_SHA256_Update(&sum, &options->fragment_mixing, sizeof(options->fragment_mixing));
    CC_SHA256_Update(&sum, &options->targets, sizeof(options->targets));
    CC_SHA256_Update(&sum, vertex.bytes, (CC_LONG)vertex.length);
    CC_SHA256_Update(&sum, fragment.bytes, (CC_LONG)fragment.length);
    sumLinked(&sum, &options->vertex_linked);
    sumLinked(&sum, &options->fragment_linked);
    for (uint32_t i = 0; i < options->known_count; i++) {
        const uint32_t piece[4] = {options->known[i].fragment, options->known[i].buffer, options->known[i].offset, options->known[i].count};
        CC_SHA256_Update(&sum, piece, sizeof(piece));
        CC_SHA256_Update(&sum, options->known[i].bytes, options->known[i].count);
    }
    return digestOf(&sum);
}

static os_unfair_lock keptLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSData *> *kept;

/// Why programs are kept nowhere, to be said once. Only folderOfKept() writes it, before anybody reads it: pipelines are made on many threads.
static NSString *folderRefused;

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

static NSString *folderOfKept(void)
{
    static NSString *folder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *named = getenv("V3DCACHE");
        char users[PATH_MAX] = "";
        if (named != NULL) {
            folder = named[0] != 0 ? @(named) : nil;
        } else if (confstr(_CS_DARWIN_USER_CACHE_DIR, users, sizeof(users)) > 0) {
            NSString *const all = [@(users) stringByAppendingPathComponent:@"BroadcomV3D71"], *const name = NSBundle.mainBundle.bundleIdentifier;
            folder = usableFolder(all);
            const int why = errno;
            if (folder == nil && name.length > 0 && name.pathComponents.count == 1 && ![name hasPrefix:@"."]) {
                NSString *const own = [@(users) stringByAppendingPathComponent:name];
                folder = usableFolder(own) != nil ? usableFolder([own stringByAppendingPathComponent:@"BroadcomV3D71"]) : nil;
            }
            if (folder == nil) {
                folderRefused = [NSString stringWithFormat:@"%@ cannot be used: %s", all, strerror(why)];
            }
        } else {
            folderRefused = [NSString stringWithFormat:@"this user has no folder for caches: %s", strerror(errno)];
        }
    });
    return folder;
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

void BroadcomV3D71KeepToldJob(int picture, unsigned number, BroadcomV3D71Job *job)
{
    NSString *folder = [folderOfKept() stringByAppendingPathComponent:@"told"];
    if (folder == nil || job.told == nil || job.told->draws == nil || (mkdir(folder.fileSystemRepresentation, 0700) != 0 && errno != EEXIST)) {
        return;
    }
    @autoreleasepool {
        [job.dumpWithoutPictures writeToFile:[folder stringByAppendingFormat:@"/picture-%d-%d-%02u.txt", getpid(), picture, number] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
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

/// What writeKept() put into the file for that name. Nil: there is no such file, or it is not as it was written. A disk may lose a part of
/// it, and anything may write into the folder. Programs with a wrong bit would go to the GPU, or end this process while a draw is written
/// with them; and as WindowServer finds the same file at each start, nobody could log in any more. So nothing of a file is used before its
/// digest is right. The caller makes the programs again and writes the file anew. `ours`: in the folder that this process writes into, too
static NSData *readFile(NSString *file, NSString *name, BOOL ours)
{
    // (not to wait for what is no plain file)
    const int from = file != nil ? open(file.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC) : -1;
    if (from < 0) {
        return nil;
    }
    NSMutableData *bytes = nil;
    struct FileHead head;
    struct stat is;
    if (fstat(from, &is) == 0 && S_ISREG(is.st_mode) && is.st_size > (off_t)sizeof(head) && is.st_size <= kMostFileBytes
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
    static NSString *folder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *named = getenv("V3DCACHE");
        NSString *here = [[NSBundle bundleForClass:[BroadcomV3D71Device class]].bundlePath stringByAppendingPathComponent:@"Contents/Resources/Programs"];
        folder = (named == NULL || named[0] != 0) && here != nil && access(here.fileSystemRepresentation, X_OK) == 0 ? here : nil;
    });
    return folder;
}

/// The bytes of that name, from the process's own folder or from what came with the plug-in (`came`, unless NULL), which needs no folder of its own.
/// `kind`: what the file's name has behind .v3dc
static NSData *readKept(NSString *name, const char *kind, BOOL *came)
{
    if (compilerDigest == nil) {
        return nil;
    }
    NSString *file = [NSString stringWithFormat:@"%@.v3dc%s", name, kind];
    NSString *folder = folderOfKept();
    NSData *bytes = folder != nil ? readFile([folder stringByAppendingPathComponent:file], name, YES) : nil;
    if (bytes == nil && (folder = folderOfGiven()) != nil) {
        bytes = readFile([folder stringByAppendingPathComponent:file], name, NO);
        if (came != NULL) {
            *came = bytes != nil;
        }
    }
    return bytes;
}

struct KeptFile {
    char name[80]; // a digest in 64 digits, and .v3dc or .v3dcc, .v3dcf, .v3dck, .v3dcw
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
/// has asked for the longest (readFile() says when). A new build of the compiler finds no file of the one before, whose files would stay for ever.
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
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
                @autoreleasepool {
                    cleanKept(folder, most);
                }
            });
        }
    });
}

/// The file, whole or not there at all: under another name first. Not by NSData, which calls fsync(): a program whose sandbox refuses that
/// call kept none. A file that a power cut has damaged is noticed by whoever reads it.
static BOOL writeWhole(NSString *file, NSData *bytes, NSError **error)
{
    static atomic_uint count;
    NSString *aside = [NSString stringWithFormat:@"%@.%d-%u.new", file, getpid(), atomic_fetch_add(&count, 1)];
    const char *path = aside.fileSystemRepresentation;
    int failed = 0;
    const int to = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (to < 0) {
        failed = errno;
    } else {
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

/// NO: the folder does not take it. (What a build of the compiler has made that the name does not say is written nowhere: load() has said so)
static BOOL writeKept(NSString *file, NSString *name, NSData *bytes, NSError **error)
{
    if (anotherCompiler) {
        return YES;
    }
    cleanKeptOnce();
    const struct FileHead head = headOf(name, bytes.bytes, bytes.length);
    NSMutableData *whole = [NSMutableData dataWithBytes:&head length:sizeof(head)];
    [whole appendData:bytes];
    return writeWhole(file, whole, error);
}

static NSString *fileOf(NSString *name)
{
    NSString *folder = folderOfKept();
    return folder == nil || compilerDigest == nil ? nil : [NSString stringWithFormat:@"%@/%@.v3dc", folder, name];
}

#pragma mark Functions as read

// Core Animation's general function takes a Pi a second to read, and every process that draws reads it: for its first contents that no
// program is kept for. So the compiler's own form of the large functions is in the folder beside the programs (<name>.v3dcf, 0.6 MB
// for that one), which is read in a twentieth of the time.

static NSString *nameOfFunction(const uint64_t name[2])
{
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    CC_SHA256_Update(&sum, "function", 8);
    CC_SHA256_Update(&sum, compilerDigest.bytes, (CC_LONG)compilerDigest.length);
    CC_SHA256_Update(&sum, name, 16);
    return digestOf(&sum);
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

static _Atomic int compiling; // programs, and functions that are being written: see BroadcomV3D71Compile()

/// Written by a thread of its own: whoever compiles, a frame may wait for.
static void keepFunction(const uint64_t given[2], const void *data, size_t count)
{
    @autoreleasepool {
        NSString *name = nameOfFunction(given);
        NSString *file = [fileOf(name) stringByAppendingString:@"f"];
        NSData *bytes = file != nil ? [NSData dataWithBytes:data length:count] : nil;
        if (bytes != nil) {
            atomic_fetch_add(&compiling, 1);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                writeKept(file, name, bytes, NULL); // (that the folder takes no files is said with the programs)
                atomic_fetch_sub(&compiling, 1);
            });
        }
    }
}

static void keepFunctionsInFolder(void)
{
    if ((fileOf(@"") != nil || (compilerDigest != nil && folderOfGiven() != nil)) && !anotherCompiler) {
        keepFunctions(findFunction, keepFunction);
    }
}

#pragma mark Archives

// A pipeline may name archives (BroadcomV3D71Archive.h), which are looked in before all else. What comes from one stays with the pipelines that name it: it goes
// neither into the process's own memory of programs nor into the folder, for the file may be anybody's.

NSData *BroadcomV3D71CompilerDigest(void)
{
    return anotherCompiler ? nil : compilerDigest;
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
    if (looking != nil) {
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
    os_unfair_lock_unlock(&keptLock);
    BROADCOMV3D71_LOOKING(looking, archives);
    NSMutableDictionary<NSString *, NSData *> *programs = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        // (an archive's last: nobody has looked at its bytes here, and those that were refused have been compiled since)
        programs[name] = keptBytes(name) ?: readKept(name, "", NULL) ?: archived(name, ^BOOL(NSData *bytes) { return YES; });
    }
    return programs;
}

/// A function's bitcode in 32 bytes, worked out once for each function
static NSData *shortOf(id<MTLFunction> function)
{
    static const char key;
    if (function == nil) {
        return [NSData data];
    }
    NSData *known = objc_getAssociatedObject(function, &key);
    if (known == nil) {
        NSData *bitcode = bitcodeOf(function);
        NSMutableData *digest = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(bitcode.bytes, (CC_LONG)bitcode.length, digest.mutableBytes);
        objc_setAssociatedObject(function, &key, known = digest, OBJC_ASSOCIATION_RETAIN);
    }
    return known;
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
    return nameOf(shortOf(vertex), shortOf(fragment), &options);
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
    return nameOfKernel(shortOf(function), &options);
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
    writeWhole(file, whole, NULL);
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
                                           NSString *madeFrom, NSString **why);

NSString *BroadcomV3D71MakeAsked(BroadcomV3D71Device *device, NSString *file, BOOL *made)
{
    *made = NO;
    NSData *all = readFile(file, file.lastPathComponent.stringByDeletingPathExtension, NO);
    struct AskedHead head;
    if (all.length < sizeof(head)) {
        return nil;
    }
    memcpy(&head, all.bytes, sizeof(head));
    head.process[sizeof(head.process) - 1] = 0;
    const size_t wanted = head.kind == kAskedPipeline ? sizeof(struct v3dc_options) : head.kind == kAskedKeys ? 0 : sizeof(struct v3dc_kernel_options);
    if (head.version != V3DC_VERSION || head.kind < kAskedPipeline || head.kind > kAskedKeys || head.optionBytes != wanted
        || wanted > all.length - sizeof(head) || head.functions == 0 || head.functions > (head.kind == kAskedPipeline ? 2 : 1)) {
        return nil;
    }
    size_t at = sizeof(head) + wanted;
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
        memcpy(&options, (const uint8_t *)all.bytes + sizeof(head), sizeof(options));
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
        const struct v3dc_pipeline *programs = options.covers != 0 ? compile(device, nil, first, &options, nil, NULL) : compile(device, first, second, &options, nil, NULL);
        *made = programs != NULL;
        free((void *)programs);
    } else if (head.kind == kAskedKeys) {
        struct v3dc_keys keys;
        *made = BroadcomV3D71Keys(device, first, &keys);
    } else {
        struct v3dc_kernel_options options;
        memcpy(&options, (const uint8_t *)all.bytes + sizeof(head), sizeof(options));
        if (!readLinked(all, &at, &options.linked, &linked[0], held)) {
            return nil;
        }
        if (head.kind == kAskedCheck) {
            *made = BroadcomV3D71WhyNoKernel(device, first, &options) == nil;
            BroadcomV3D71KernelWidth(device, first, &options);
        } else {
            const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernel(device, first, &options);
            *made = kernel != NULL;
            BroadcomV3D71FreeKernel(kernel);
        }
    }
    static NSString *const kinds[] = {nil, @"pipeline", @"kernel", @"check", @"keys"};
    return [NSString stringWithFormat:@"%s: %@ %@%@%@", head.process, kinds[head.kind], first.name, second != nil ? @" " : @"", second.name ?: @""];
}

#pragma mark Pipelines

/// A function's keys from their bytes. NO: they are none
static BOOL keysIn(NSData *bytes, struct v3dc_keys *keys)
{
    if (bytes.length != sizeof(*keys) || ((const struct v3dc_keys *)bytes.bytes)->version != V3DC_VERSION
        || ((const struct v3dc_keys *)bytes.bytes)->count > V3DC_KEYS) {
        return NO;
    }
    memcpy(keys, bytes.bytes, sizeof(*keys));
    keys->name[sizeof(keys->name) - 1] = keys->error[sizeof(keys->error) - 1] = 0;
    return YES;
}

/// The answer is kept like programs are: to find it out the whole function is translated, which takes a Pi long enough for
/// Core Animation to have drawn its first frame without the pipeline.
BOOL BroadcomV3D71Keys(BroadcomV3D71Device *device, id<MTLFunction> fragment, struct v3dc_keys *keys)
{
    NSData *bitcode = knowsCompiler(device) ? bitcodeOf(fragment) : nil;
    if (bitcode.length == 0) {
        notMade();
        return NO;
    }
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    const uint32_t numbers[3] = {V3DC_VERSION, (uint32_t)bitcode.length, BroadcomV3D71Allowed()}; // (with a bit less it may not translate at all)
    CC_SHA256_Update(&sum, "keys", 4);
    CC_SHA256_Update(&sum, compilerDigest.bytes, (CC_LONG)compilerDigest.length);
    CC_SHA256_Update(&sum, numbers, sizeof(numbers));
    CC_SHA256_Update(&sum, bitcode.bytes, (CC_LONG)bitcode.length);
    NSString *name = digestOf(&sum);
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
    BOOL fresh = NO;
    if (!keysIn(bytes, keys)) {
        ask(kAskedKeys, name, @[fragment], NULL, NULL);
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        // That it does not translate alone, as one that calls linked functions, is an answer too: else each process would load the compiler for it.
        // (Without a name nothing was read of it: there was no memory)
        if (!load(device) || keysOf == NULL || (!keysOf(bitcode.bytes, bitcode.length, BroadcomV3D71Allowed(), keys) && keys->name[0] == 0) || keys->version != V3DC_VERSION) {
            return NO;
        }
        [device note:[NSString stringWithFormat:@"what decides the way of %@ took %llu ms to find", fragment.name,
                                               (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
        bytes = [NSData dataWithBytes:keys length:sizeof(*keys)];
        fresh = YES;
    }
    keepBytes(name, bytes);
    if (keys->error[0] == 0) {
        take(name, bytes);
    }
    NSError *error = nil;
    NSString *refused = folderRefused;
    if (fresh && file != nil && !writeKept(file, name, bytes, &error)) {
        refused = [NSString stringWithFormat:@"%@ is not written: %@", file, error.localizedDescription];
    }
    if (refused != nil) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            [device say:[NSString stringWithFormat:@"programs are not kept for the next start: %@", refused]];
        });
    } else if (fresh && file != nil) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            [device note:[NSString stringWithFormat:@"programs are kept in %@", file.stringByDeletingLastPathComponent]];
        });
    }
    return keys->error[0] == 0;
}

static const struct v3dc_pipeline *compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, const struct v3dc_options *given,
                                           NSString *madeFrom, NSString **why)
{
    if (!knowsCompiler(device)) {
        return (__bridge void *)notMade();
    }
    // without a fragment function a pipeline draws into the depth and the stencil only: no bytes
    const BOOL covers = given->covers != 0; // and that of a tile function has no vertex function
    NSData *vertexBitcode = covers ? [NSData data] : bitcodeOf(vertex), *fragmentBitcode = fragment != nil ? bitcodeOf(fragment) : [NSData data];
    if ((!covers && vertexBitcode.length == 0) || (fragment != nil && fragmentBitcode.length == 0)) {
        sayOnce(device, [NSString stringWithFormat:@"no programs for %@ and %@: Metal gives no bitcode for one of them", vertex.name,
                                                   fragment.name ?: @"no fragment function"]);
        return (__bridge void *)notMade();
    }
    const struct v3dc_options options = *given;
    NSString *name = nameOf(vertexBitcode, fragmentBitcode, &options), *file = fileOf(name);
    __block struct v3dc_pipeline *ready = NULL;
    const BOOL patches = options.patch.kind != V3DC_PATCH_NONE;
    NSData *bytes = archived(name, ^BOOL(NSData *found) {
        ready = programsOf(found);
        if (ready != NULL && !BroadcomV3D71SoundPipeline(ready, patches || (options.corners & V3DC_UNSHARED) != 0)) {
            free(ready);
            ready = NULL;
        }
        return ready != NULL;
    });
    if (ready == NULL && !elsewhereToo()) {
        return NULL;
    }
    remember(madeFrom ?: pipelineOf(vertex, fragment, options), name);
    if (ready != NULL) {
        take(name, bytes);
        sayPrinting(device, ready->prints, nil);
        onceOnly(device, [NSString stringWithFormat:@"the programs for %@ and %@ are from an archive", vertex.name, fragment.name], NO);
        return ready;
    }
    bytes = keptBytes(name);
    BOOL fromFile = NO, came = NO;
    if (bytes == nil) {
        bytes = readKept(name, "", &came);
        fromFile = bytes != nil;
    }
    ready = bytes != nil ? programsOf(bytes) : NULL;
    if (ready != NULL) {
        take(name, bytes);
        sayPrinting(device, ready->prints, nil);
        if (fromFile) {
            keepBytes(name, bytes);
            onceOnly(device, [NSString stringWithFormat:@"the programs for %@ and %@ %@", vertex.name, fragment.name,
                                                       came ? @"came with the plug-in" : @"are from the folder of kept ones"], NO);
        }
        return ready;
    }
    // For tools: what a name is made from, since a Pi's first program after a start has compiled what its second compiled again
    if (file != nil) {
        uint8_t v[CC_SHA256_DIGEST_LENGTH], f[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(vertexBitcode.bytes, (CC_LONG)vertexBitcode.length, v);
        CC_SHA256(fragmentBitcode.bytes, (CC_LONG)fragmentBitcode.length, f);
        const uint8_t *c = compilerDigest.bytes;
        [device note:[NSString stringWithFormat:@"the programs %@ are not kept yet: compiler %02x%02x%02x%02x, GPU %u, targets 0x%x, of floats "
                                               @"0x%x, %@ %02x%02x%02x%02x of %lu bytes, %@ %02x%02x%02x%02x of %lu bytes",
                                               [name substringToIndex:8], c[0], c[1], c[2], c[3], options.gpu_patch, options.render_targets,
                                               options.float32_targets, vertex.name,
                                               v[0], v[1], v[2], v[3], (unsigned long)vertexBitcode.length, fragment.name, f[0], f[1], f[2],
                                               f[3], (unsigned long)fragmentBitcode.length]];
    }
    ask(kAskedPipeline, name, covers ? @[fragment] : fragment != nil ? @[vertex, fragment] : @[vertex], &options, NULL);
    if (!load(device)) {
        return (__bridge void *)notMade();
    }
    // With a folder named to keep programs in, a program that ends waits for what is being compiled: a tool that has drawn its frames
    // with the small programs would else never leave the large one there
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (getenv("V3DCACHE") != NULL && fileOf(@"") != nil) {
            atexit_b(^{
                while (atomic_load(&compiling) > 0) {
                    usleep(100000);
                }
            });
        }
    });
    atomic_fetch_add(&compiling, 1);
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    struct v3dc_pipeline *programs = create(vertexBitcode.bytes, vertexBitcode.length, fragmentBitcode.bytes, fragmentBitcode.length, &options);
    const uint64_t milliseconds = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000;
    if (programs == NULL || programs->version != V3DC_VERSION || programs->error[0] != 0) {
        sayOnce(device, [NSString stringWithFormat:@"no programs for %@ and %@: %s", vertex.name, fragment.name,
                                                   programs == NULL ? "no memory" : programs->version != V3DC_VERSION
                                                           ? "the compiler in the bundle is of another version" : programs->error]);
        if (why != NULL && programs != NULL && programs->version == V3DC_VERSION) {
            *why = mistakeWith(vertex, vertex.functionType == MTLFunctionTypeMesh ? MTLFunctionTypeMesh : MTLFunctionTypeVertex) ?: (fragment != nil ? mistakeWith(fragment, options.of_tile != 0 ? MTLFunctionTypeKernel : MTLFunctionTypeFragment) : nil)
                ?: @(programs->error) ?: @"its functions are not translated";
        }
        BroadcomV3D71KeepFailed(vertex, nil);
        BroadcomV3D71KeepFailed(fragment, nil);
        if (programs != NULL) {
            release(programs);
        }
        atomic_fetch_sub(&compiling, 1);
        return (__bridge void *)notMade();
    }
    if (milliseconds >= 1000) {
        onceOnly(device, [NSString stringWithFormat:@"compiling %@ and %@ took %llu ms: %u instructions for fragments", vertex.name, fragment.name,
                                                   milliseconds, programs->fragment.instructions - programs->fragment.table_words], NO);
    }
    bytes = keep(programs);
    release(programs);
    ready = programsOf(bytes);
    if (ready == NULL) {
        sayOnce(device, [NSString stringWithFormat:@"no programs for %@ and %@: they are larger than the plug-in takes", vertex.name, fragment.name]);
        atomic_fetch_sub(&compiling, 1);
        return (__bridge void *)notMade();
    }
    sayPrinting(device, ready->prints, nil);
    keepBytes(name, bytes);
    take(name, bytes);
    if (file != nil && !writeKept(file, name, bytes, NULL)) {
        sayOnce(device, [NSString stringWithFormat:@"the folder of kept programs does not take a file: %@", file]);
    }
    atomic_fetch_sub(&compiling, 1);
    return ready;
}

const struct v3dc_pipeline *BroadcomV3D71Compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                 struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count,
                                                 NSString **why)
{
    struct v3dc_options options = optionsOf(device, drawn);
    for (uint32_t i = 0; i < count && i < V3DC_KNOWN; i++) {
        options.known[options.known_count++] = known[i];
    }
    return compile(device, vertex, fragment, &options, drawn.madeFrom, why);
}

const struct v3dc_pipeline *BroadcomV3D71CompileExactly(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                        struct BroadcomV3D71Targets drawn, const struct v3dc_known *known, uint32_t count, BOOL *never)
{
    NSData *vertexBitcode = bitcodeOf(vertex), *fragmentBitcode = bitcodeOf(fragment);
    *never = NO;
    if (vertexBitcode.length == 0 || fragmentBitcode.length == 0 || !load(device)) {
        return NULL;
    }
    struct v3dc_options options = optionsOf(device, drawn);
    options.allowed |= V3DC_EXACTLY;
    for (uint32_t i = 0; i < count && i < V3DC_KNOWN; i++) {
        options.known[options.known_count++] = known[i];
    }
    struct v3dc_pipeline *programs = create(vertexBitcode.bytes, vertexBitcode.length, fragmentBitcode.bytes, fragmentBitcode.length, &options);
    const struct v3dc_pipeline *ready = programs != NULL && programs->version == V3DC_VERSION && programs->error[0] == 0 ? programsOf(keep(programs)) : NULL;
    if (programs != NULL) {
        *never = programs->error[0] != 0;
        release(programs);
    }
    return ready;
}

void BroadcomV3D71FreePrograms(const struct v3dc_pipeline *programs)
{
    free((void *)programs); // one piece of programsOf()
}

#pragma mark Kernels

const struct v3dc_kernel *BroadcomV3D71CompileKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *given)
{
    if (!knowsCompiler(device)) {
        return (__bridge void *)notMade();
    }
    NSData *bitcode = bitcodeOf(function);
    if (bitcode.length == 0) {
        sayOnce(device, [NSString stringWithFormat:@"no program for the kernel %@: Metal gives no bitcode for it", function.name]);
        return (__bridge void *)notMade();
    }
    struct v3dc_kernel_options options = *given;
    options.version = V3DC_VERSION;
    options.gpu_patch = device.info->patch;
    options.allowed = BroadcomV3D71Allowed();
    // Kept as pipelines' programs are: Core Image and VideoToolbox make the same kernels again for each picture and in each process
    NSString *name = nameOfKernel(bitcode, &options), *file = fileOf(name);
    // One for known arguments is the driver's own idea: no archive is asked for it or gets it, and that it cannot be made is nobody's fault
    const BOOL own = options.known_count != 0;
    __block struct v3dc_kernel *ready = NULL;
    NSData *bytes = own ? nil : archived(name, ^BOOL(NSData *found) {
        ready = kernelOf(found);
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
        onceOnly(device, [NSString stringWithFormat:@"the kernel %@ is from an archive", function.name], NO);
        return ready;
    }
    bytes = keptBytes(name);
    ready = bytes != nil ? kernelOf(bytes) : NULL;
    BOOL came = NO;
    if (ready == NULL && (bytes = readKept(name, "", &came)) != nil && (ready = kernelOf(bytes)) != NULL) {
        keepBytes(name, bytes);
        onceOnly(device, [NSString stringWithFormat:@"the kernel %@ %@", function.name,
                                                   came ? @"came with the plug-in" : @"is from the folder of kept programs"], NO);
    }
    if (ready != NULL) {
        if (!own) {
            take(name, bytes);
        }
        sayPrinting(device, ready->prints_nowhere, function);
        return ready;
    }
    if (!own) {
        ask(kAskedKernel, name, @[function], NULL, &options);
    }
    if (!load(device) || createKernel == NULL || releaseKernel == NULL || dispatchOf == NULL) {
        sayOnce(device, @"the compiler in the bundle has no kernels: nothing is computed");
        return (__bridge void *)notMade();
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    struct v3dc_kernel *kernel = createKernel(bitcode.bytes, bitcode.length, &options);
    if (kernel == NULL || kernel->error[0] != 0) {
        if (!own) {
            sayOnce(device, [NSString stringWithFormat:@"no program for the kernel %@: %s", function.name, kernel != NULL ? kernel->error : "no memory"]);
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
    bytes = keepKernel(kernel);
    releaseKernel(kernel);
    ready = kernelOf(bytes);
    if (ready == NULL) {
        if (!own) {
            sayOnce(device, [NSString stringWithFormat:@"no program for the kernel %@: it is larger than the plug-in takes", function.name]);
        }
        return (__bridge void *)notMade();
    }
    sayPrinting(device, ready->prints_nowhere, function);
    keepBytes(name, bytes);
    if (!own) {
        take(name, bytes);
    }
    if (file != nil && !writeKept(file, name, bytes, NULL)) {
        sayOnce(device, [NSString stringWithFormat:@"the folder of kept programs does not take a file: %@", file]);
    }
    return ready;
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
    if (!named || !knowsCompiler(device)) {
        return 16;
    }
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    CC_SHA256_Update(&sum, "width", 5);
    NSString *of = nameOfKernel(bitcode, &options);
    CC_SHA256_Update(&sum, of.UTF8String, (CC_LONG)of.length);
    NSString *name = digestOf(&sum);
    NSData *bytes = keptBytes(name) ?: readKept(name, "w", NULL); // <name>.v3dcw: one byte
    if (bytes.length != 1) {
        if (!load(device) || widthOf == NULL) {
            return 16;
        }
        const uint8_t width = (uint8_t)widthOf(bitcode.bytes, bitcode.length, &options);
        bytes = [NSData dataWithBytes:&width length:1];
        NSString *file = [fileOf(name) stringByAppendingString:@"w"];
        if (file != nil) {
            writeKept(file, name, bytes, NULL);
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
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    CC_SHA256_Update(&sum, "check", 5);
    NSString *of = nameOfKernel(bitcode, &options);
    CC_SHA256_Update(&sum, of.UTF8String, (CC_LONG)of.length);
    // One byte, then the reason if there is one
    NSString *name = digestOf(&sum), *file = [fileOf(name) stringByAppendingString:@"c"]; // <name>.v3dcc
    // (an archive says of kernels that can be translated alone that they can: the others are not taken)
    NSData *bytes = archived(name, ^BOOL(NSData *found) { return found.length == 1 && *(const char *)found.bytes == '+'; });
    if (bytes != nil) {
        take(name, bytes);
        return nil;
    }
    if (!elsewhereToo()) {
        return nil;
    }
    bytes = keptBytes(name) ?: readKept(name, "c", NULL);
    if (bytes.length == 0) {
        ask(kAskedCheck, name, @[function], NULL, &options);
        if (!load(device) || checkKernel == NULL) {
            notMade();
            return nil;
        }
        char error[256] = {0};
        const BOOL good = checkKernel(bitcode.bytes, bitcode.length, &options, error);
        error[sizeof(error) - 1] = 0;
        NSMutableData *fresh = [NSMutableData dataWithBytes:good ? "+" : "-" length:1];
        if (!good) {
            [fresh appendBytes:error length:strlen(error)];
            BroadcomV3D71KeepFailed(function, nil);
        }
        bytes = fresh;
        if (file != nil) {
            writeKept(file, name, bytes, NULL);
        }
    }
    keepBytes(name, bytes);
    if (*(const char *)bytes.bytes == '+') {
        take(name, bytes);
        return nil;
    }
    NSString *why = [[NSString alloc] initWithData:[bytes subdataWithRange:NSMakeRange(1, bytes.length - 1)] encoding:NSUTF8StringEncoding];
    const MTLFunctionType is = function.functionType; // (whether an object or a mesh function may be here its pipeline has looked at)
    why = mistakeWith(function, is == MTLFunctionTypeMesh || is == MTLFunctionTypeObject ? is : MTLFunctionTypeKernel) ?: (why.length != 0 ? why : @"it is not translated");
    sayOnce(device, [NSString stringWithFormat:@"no program for the kernel %@: %@", function.name, why]);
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
    const void **_pieces;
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
        NSMutableArray<NSData *> *modules = [NSMutableArray array];
        for (id library in libraries) {
            NSData *air = [library respondsToSelector:@selector(airData)] ? (NSData *)[(_MTLDynamicLibrary *)library airData] : nil;
            [modules addObjectsFromArray:modulesOf(air)];
        }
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
        }
        for (NSData *module in _names != NULL && _pieces != NULL && _lengths != NULL ? modules : @[]) {
            _names[bitcode.count] = strdup(V3DC_OF_LIBRARY);
            _pieces[bitcode.count] = module.bytes;
            _lengths[bitcode.count] = module.length;
            [bitcode addObject:module];
        }
        _bitcode = bitcode;
        _functions = kept;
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
