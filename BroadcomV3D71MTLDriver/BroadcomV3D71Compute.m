// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Compute.m
//  BroadcomV3D71MTLDriver
//
//  The dispatch's registers are those of Mesa's v3d_launch_grid() (src/gallium/drivers/v3d/v3dx_draw.c), made by the compiler
//  library from Mesa's own v3d_csd_choose_workgroups_per_supergroup().
//

#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Known.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71CommandList.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71FunctionTables.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71ResidencySet.h"
#import "BroadcomV3D71States.h"
#import "BroadcomV3D71Texture.h"
#import "ProgramsByCircumstances.h"
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <sys/sysctl.h>

enum {
    kMostThreads = 256,    // V3D's in a workgroup
    kMostFolded = 1024,    // and where each does the work of several (V3DC_FOLDS)
    kMostPrograms = 64,    // of one pipeline, for so many shapes of dispatch, before the one that was not used for the longest goes
    kMostFirsts = 512,     // shapes of dispatch that are known to have no program, for one that has none at all
};

@implementation BroadcomV3D71KernelProgram

- (void)dealloc
{
    BroadcomV3D71FreeKernel(kernel);
}

@end

static _Atomic uint64_t firstOnes, fullOnes, fullTaken;
static _Atomic int64_t bestToCome;

/// For tests: kernels that had a first program, those for which another one took its place, how often a dispatch took that, and best ones that are still to be made
void BroadcomV3D71SoonCounts(uint64_t counts[4])
{
    counts[0] = atomic_load(&firstOnes);
    counts[1] = atomic_load(&fullOnes);
    counts[3] = (uint64_t)atomic_load(&bestToCome);
    counts[2] = atomic_load(&fullTaken);
}

/// In the place of a program that is not there yet, or was not to be had for a reason that may pass; and the program as soon as it is there
@interface BroadcomV3D71NoKernelYet : NSObject {
@public
    struct BroadcomV3D71Again again;
    BroadcomV3D71KernelProgram *program;
    BOOL never; // it is refused
}
@end
@implementation BroadcomV3D71NoKernelYet
@end

#pragma mark The pipeline

// Metal's base class answers much of the protocol, which the compiler cannot know
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

@implementation BroadcomV3D71ComputePipelineState {
    BroadcomV3D71Device *_device;
    uint32_t _number; // gpuResourceID; 0: nobody asked
    MTLComputePipelineDescriptor *_descriptor;
    struct v3dc_kernel_options _attributes; // of these the fetches and the indices
    BroadcomV3D71Linked *_linked; // whose memory _attributes.linked points to
    NSString *_misplaced; // or nil: its function is no kernel
    ProgramsByCircumstances *_programs; // BroadcomV3D71KernelProgram or BroadcomV3D71NoKernelYet, by struct Wanted
    NSMutableDictionary<NSData *, BroadcomV3D71NoKernelYet *> *_firsts; // as long as it has no program at all: what was tried, by a struct Wanted that -simplify: has not seen. With @synchronized(self)
    NSMapTable<NSNumber *, BroadcomV3D71Memory *> *_spills; // what the programs put values aside in
    struct Wanted {
        uint16_t size[3];
        uint8_t cut, near;
        uint32_t block[2];
        uint32_t wide;
        struct v3dc_mixing mixing;
        uint32_t lengths[31];
        uint32_t formats[32];
    };
    _Atomic BOOL _compiled;     // a program has been: _images is known
    uint32_t _images;   // the numbers of the textures that the kernel writes
    uint32_t _pixel;    // and the bytes of a pixel of its image block, or 0
    _Atomic BOOL _elsewhere;
    NSUInteger _most, _room;    // the threads of a threadgroup that a program is told it can have at most, and that it can have
    NSUInteger _width;  // threadExecutionWidth, once somebody has asked for it; 0: nobody has, or it was not to be known
    struct BroadcomV3D71Again _widthAgain;
}

+ (void)load
{
    static const char *const names[] = {"MTLComputePipelineStateSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    static const char *const names[] = {"MTLComputePipelineState", "MTLComputePipelineStateSPI"};
    return BroadcomV3D71AnswerNothing(self, selector, names, 2) || [super resolveInstanceMethod:selector];
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLComputePipelineDescriptor *)descriptor checked:(BOOL)checked
{
    self = [self initWithDevice:device descriptor:descriptor checked:checked afterObjects:NO payloadBytes:0];
    if (self != nil && (descriptor.computeFunction.functionType == MTLFunctionTypeMesh || descriptor.computeFunction.functionType == MTLFunctionTypeObject)) {
        _refused = _misplaced = BroadcomV3D71Misplaced(descriptor.computeFunction, MTLFunctionTypeKernel); // it would be translated: to one that has no draw
    }
    return self;
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLComputePipelineDescriptor *)descriptor checked:(BOOL)checked
                  afterObjects:(BOOL)afterObjects payloadBytes:(uint32_t)payloadBytes
{
    self = [super initWithDevice:device pipelineStateDescriptor:descriptor];
    if (self != nil) {
        _attributes.after_objects = afterObjects;
        _attributes.payload_bytes = payloadBytes;
        _device = device;
        _descriptor = [descriptor copy];
        _programs = [[ProgramsByCircumstances alloc] initWithMost:kMostPrograms];
        _spills = [NSMapTable strongToWeakObjectsMapTable];
        NSString *missing = nil;
        _linked = [BroadcomV3D71Linked of:descriptor.linkedFunctions with:descriptor.preloadedLibraries for:descriptor.computeFunction device:device why:&missing];
        if (_linked != nil) {
            _attributes.linked = _linked.list;
        }
        // Where its attributes are, which its programs fetch themselves
        MTLStageInputOutputDescriptor *attributes = descriptor.stageInputDescriptor;
        for (NSUInteger i = 0; i < 31 && attributes != nil; i++) {
            MTLAttributeDescriptor *attribute = attributes.attributes[i];
            if (attribute.format == MTLAttributeFormatInvalid || attribute.bufferIndex >= 31) {
                continue;
            }
            MTLBufferLayoutDescriptor *layout = attributes.layouts[attribute.bufferIndex];
            _attributes.fetches[i] = (struct v3dc_fetch){
                .format = (uint32_t)attribute.format, .buffer = (uint32_t)attribute.bufferIndex, .offset = (uint32_t)attribute.offset,
                .stride = layout.stride == MTLBufferLayoutStrideDynamic ? V3DC_STRIDE_LATER : (uint32_t)layout.stride,
                .step = (uint32_t)layout.stepFunction, .rate = (uint32_t)MIN(layout.stepRate, (NSUInteger)UINT32_MAX)};
            _attributes.index_buffer = (uint32_t)MIN(attributes.indexBufferIndex, (NSUInteger)UINT32_MAX);
            _attributes.index_bytes = attributes.indexType == MTLIndexTypeUInt32 ? 4 : 2;
        }
        const MTLSize fixed = descriptor.requiredThreadsPerThreadgroup;
        const NSUInteger wanted = descriptor.maxTotalThreadsPerThreadgroup ?: BroadcomV3D71MostThreads(device, descriptor.computeFunction);
        if (checked) {
            // threadgroups of 16 threads or fewer are one SIMD group here as on Apple's GPUs, and a function made for groups of 32 is right with them
            struct v3dc_kernel_options asked = _attributes;
            const NSUInteger all = fixed.width * fixed.height * fixed.depth, few = all != 0 ? all : wanted;
            asked.size[0] = few <= 16 ? (uint32_t)few : 0;
            asked.size[1] = asked.size[2] = few != 0 && few <= 16;
            _refused = BroadcomV3D71WhyNoKernel(device, descriptor.computeFunction, &asked);
            if (_refused != nil && missing != nil) {
                _refused = [NSString stringWithFormat:@"%@ (%@)", _refused, missing];
            }
        }
        const NSUInteger most = (BroadcomV3D71Allowed() & V3DC_FOLDS) != 0 ? kMostFolded : kMostThreads;
        if (checked && _refused == nil && fixed.width * fixed.height * fixed.depth > most) {
            _refused = [NSString stringWithFormat:@"it is for threadgroups of %lu x %lu x %lu threads alone, and the GPU has %lu at most", (unsigned long)fixed.width,
                                                  (unsigned long)fixed.height, (unsigned long)fixed.depth, (unsigned long)most];
        }
        // Many programs take the most threads that they are told: 256 that the GPU has are cheaper than 1024, so those get more that name more
        const NSUInteger named = MAX(wanted, wanted == 0 ? fixed.width * fixed.height * fixed.depth : 0);
        _most = wanted == 0 ? MIN(MAX(named, (NSUInteger)kMostThreads), most) : MIN(named, most);
        // One that names no limit may be run with more than it is told: MPSGraph's reductions, a softmax among them, ask for 512 whatever the pipeline says,
        // and all Macs have them
        _room = wanted == 0 ? most : _most;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (BOOL)elsewhere
{
    return _elsewhere;
}

- (id<MTLFunction>)function
{
    return _descriptor.computeFunction;
}

- (NSString *)label
{
    return _descriptor.label;
}

- (NSUInteger)maxTotalThreadsPerThreadgroup
{
    return _most;
}

- (NSString *)whyNotOfSize:(MTLSize)size
{
    if (_misplaced != nil) {
        return _misplaced;
    }
    const MTLSize fixed = _descriptor.requiredThreadsPerThreadgroup;
    const BOOL small = size.width <= _room && size.height <= _room && size.depth <= _room; // so that their product has room
    const BOOL possible = small && size.width * size.height * size.depth != 0 && size.width * size.height * size.depth <= _room;
    const BOOL free = fixed.width * fixed.height * fixed.depth == 0;
    if (possible && (free || (size.width == fixed.width && size.height == fixed.height && size.depth == fixed.depth))) {
        return nil;
    }
    NSString *what = [NSString stringWithFormat:@"of %@: threadgroups of %lu x %lu x %lu threads, and ", _descriptor.computeFunction.name, (unsigned long)size.width,
                                                (unsigned long)size.height, (unsigned long)size.depth];
    if (possible) {
        // A mistake of the program's, which Metal's checking layer ends. Without that an Apple M4 runs it, with right results, and so does this one:
        // each size has a program of its own.
        [_device say:[NSString stringWithFormat:@"a dispatch %@its pipeline is for %lu x %lu x %lu alone (requiredThreadsPerThreadgroup): it runs all the same", what,
                                                (unsigned long)fixed.width, (unsigned long)fixed.height, (unsigned long)fixed.depth]];
        return nil;
    }
    return [what stringByAppendingFormat:@"it can have 1 to %lu of them", (unsigned long)_room];
}

/// The QPUs run 16 threads at once. A function that has to do with SIMD groups has groups of 32, as Apple's GPUs have them: each of the GPU's threads
/// does the work of two (compiler/fold.c).
- (NSUInteger)threadExecutionWidth
{
    @synchronized(self) {
        if (_width == 0 && BroadcomV3D71TriesNow(&_widthAgain)) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            _width = BroadcomV3D71KernelWidth(_device, _descriptor.computeFunction, &_attributes);
            _width == 0 ? BroadcomV3D71FailedForNow(&_widthAgain, kBroadcomV3D71FailedKernels, began) : BroadcomV3D71IsThere(&_widthAgain, kBroadcomV3D71FailedKernels);
        }
        return _width != 0 ? _width : 16;
    }
}

/// The program for one thread and an image block of one pixel, which says what threadgroup memory the function has by itself
- (BroadcomV3D71KernelProgram *)smallest
{
    const uint32_t none[32] = {0};
    const uint32_t pixel[2] = {1, 1};
    return [self compiledForSize:MTLSizeMake(1, 1, 1) lengths:none block:pixel bounded:0 near:NO wide:0 mixing:NULL formats:none];
}

/// `count` pixels of a function's image block in its threadgroup memory
static uint64_t bytesOfBlock(const struct v3dc_kernel *kernel, uint64_t count)
{
    return (kernel->block_bytes * count + 15) / 16 * 16;
}

/// What the function's own threadgroup variables take
- (NSUInteger)staticThreadgroupMemoryLength
{
    BroadcomV3D71KernelProgram *program = self.smallest;
    return program != nil ? program->kernel->shared_bytes - program->kernel->second_bytes - bytesOfBlock(program->kernel, 1) : 0;
}

/// A side of an image block as Apple's GPUs have it: the next power of two. The function is told that, and a slice has so many pixels (so an M1 and an M4;
/// the documentation does not say it). More than any block can have is as good as that: it does not fit.
static uint32_t sideOfBlock(NSUInteger pixels)
{
    uint32_t side = pixels == 0 ? 0 : 1;
    while (side < pixels && side < 1u << 20) {
        side *= 2;
    }
    return side;
}

- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)dimensions
{
    BroadcomV3D71KernelProgram *program = self.smallest;
    return program != nil ? (NSUInteger)program->kernel->block_bytes * sideOfBlock(dimensions.width) * sideOfBlock(dimensions.height) : 0;
}

- (NSString *)whyNotOfBlock:(const uint32_t *)block lengths:(const uint32_t *)lengths
{
    BroadcomV3D71KernelProgram *program = self.smallest;
    const struct v3dc_kernel *kernel = program != nil ? program->kernel : NULL;
    if (kernel == NULL || kernel->block_bytes == 0) {
        return nil;
    }
    NSString *name = _descriptor.computeFunction.name;
    if (block[0] == 0 || block[1] == 0) {
        // Apple's GPUs run it with a block of 0 x 0 pixels, where whatever the function reads and writes of it is undefined
        return [NSString stringWithFormat:@"of %@: its image block has no size, which the encoder has to set, or the command in a list of them (setImageblockWidth:height:)", name];
    }
    uint64_t others = kernel->shared_bytes - kernel->second_bytes - bytesOfBlock(kernel, 1);
    for (int i = 0; i < 31; i++) { // (at the other places are those of the kernels before)
        others += (kernel->threadgroup_buffers & 1u << i) != 0 ? ((uint64_t)lengths[i] + 15) / 16 * 16 : 0;
    }
    const uint64_t bytes = bytesOfBlock(kernel, (uint64_t)block[0] * block[1]);
    return bytes + others <= _device.maxThreadgroupMemoryLength ? nil
        : [NSString stringWithFormat:@"of %@: its image block of %u x %u pixels takes %llu bytes and its other threadgroup memory %llu, and there are %lu for both",
                                     name, block[0], block[1], bytes, others, (unsigned long)_device.maxThreadgroupMemoryLength];
}

- (void)dealloc
{
    [_device.numbers takeBack:_number];
}

/// What stands for it in an argument buffer, for a function that writes lists of commands
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[_device.numbers numberOf:self at:&_number]};
}

- (BOOL)supportIndirectCommandBuffers
{
    return _descriptor.supportIndirectCommandBuffers;
}

#pragma mark Functions called through a pointer (BroadcomV3D71FunctionTables.h)

- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function
{
    return [BroadcomV3D71FunctionHandle of:function among:_linked device:_device];
}

- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name
{
    return [BroadcomV3D71FunctionHandle named:name among:_linked device:_device];
}

- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)descriptor
{
    return [BroadcomV3D71FunctionTable tableOf:descriptor.functionCount device:_device];
}

/// This pipeline and more functions that its tables may have. The numbers of those that it has already stay.
- (id<MTLComputePipelineState>)newComputePipelineStateWithAdditionalBinaryFunctions:(NSArray<id<MTLFunction>> *)functions error:(NSError **)error
{
    if (!BroadcomV3D71HasFunctionTables()) {
        return BroadcomV3D71Lacks(_device, @"functions called through a pointer", error);
    }
    if (!BroadcomV3D71AreVisible(_device, functions, error)) {
        return nil;
    }
    MTLComputePipelineDescriptor *descriptor = [_descriptor copy];
    MTLLinkedFunctions *linked = [_descriptor.linkedFunctions copy] ?: [MTLLinkedFunctions linkedFunctions];
    linked.binaryFunctions = [linked.binaryFunctions ?: @[] arrayByAddingObjectsFromArray:functions ?: @[]];
    descriptor.linkedFunctions = linked;
    return [_device newComputePipelineStateWithDescriptor:descriptor options:0 reflection:nil error:error];
}

- (id<MTLComputePipelineState>)newComputePipelineStateWithAdditionalBinaryFunctions:(NSArray<id<MTLFunction>> *)functions
                                                                   resourceIndices:(NSUInteger *)indices error:(NSError **)error
{
    return [self newComputePipelineStateWithAdditionalBinaryFunctions:functions error:error];
}

/// Metal's own form of the same
- (id<MTLComputePipelineState>)newComputePipelineStateWithBinaryFunctions:(NSArray *)functions error:(NSError **)error
{
    return [self newComputePipelineStateWithAdditionalBinaryFunctions:functions error:error];
}

- (id)debugInstrumentationData
{
    return BroadcomV3D71InstrumentationOf(_descriptor.computeFunction);
}

- (BroadcomV3D71KernelProgram *)programForSize:(MTLSize)size lengths:(const uint32_t *)lengths bounded:(uint8_t)bounded wide:(uint32_t)wide
{
    const uint32_t none[32] = {0};
    const uint32_t block[2] = {0, 0};
    return [self programForSize:size lengths:lengths block:block bounded:bounded near:NO wide:wide mixing:NULL formats:none];
}

/// `block`: the width and the height of its image block; `near`: v3dc_kernel_options.near; `mixing`: or NULL; textures of which the program mixes the pixels itself
- (BroadcomV3D71KernelProgram *)programForSize:(MTLSize)size lengths:(const uint32_t *)lengths block:(const uint32_t *)block bounded:(uint8_t)bounded
                                          near:(BOOL)near wide:(uint32_t)wide mixing:(const struct v3dc_mixing *)mixing formats:(const uint32_t *)formats
{
    BroadcomV3D71KernelProgram *program = [self compiledForSize:size lengths:lengths block:block bounded:bounded near:near wide:wide mixing:mixing formats:formats];
    if (program == nil && mixing != NULL && (mixing->textures | mixing->unset) != 0 && mixing->must == 0) { // which the log has now: the nearest pixels are better than nothing
        program = [self compiledForSize:size lengths:lengths block:block bounded:bounded near:near wide:wide mixing:NULL formats:formats];
    }
    if (program == nil) {
        return nil;
    }
    // (without memory for the full one, the one that was there soon goes on)
    if (atomic_load_explicit(&program->isFull, memory_order_acquire) && [self intoMemory:program->full]) {
        atomic_fetch_add_explicit(&fullTaken, 1, memory_order_relaxed);
        if (!atomic_exchange_explicit(&program->saidFull, YES, memory_order_relaxed)) {
            [_device note:[NSString stringWithFormat:@"the kernel %@ goes on with its full program", _descriptor.computeFunction.name]];
        }
        return program->full;
    }
    // Into the GPU's memory at its first dispatch, or at a later one if there was none: what was compiled stays
    if (![self intoMemory:program]) {
        [_device say:[NSString stringWithFormat:@"no memory for the program of the kernel %@: its dispatches are left out until there is",
                                                _descriptor.computeFunction.name]];
        return nil;
    }
    return program;
}

- (BOOL)intoMemory:(BroadcomV3D71KernelProgram *)program
{
    @synchronized(program) {
        const struct v3dc_kernel *kernel = program->kernel;
        const NSUInteger bytes = kernel->program.instructions * 8;
        if (program->code == nil) {
            // and a few words of zeros after it, which the QPU reads ahead
            BroadcomV3D71Memory *code = [BroadcomV3D71Memory memoryWithLength:bytes + 64 device:_device];
            if (code != nil) {
                memcpy(code.contents, kernel->program.code, bytes);
            }
            program->code = code;
        }
        if (kernel->program.spill_bytes != 0 && program->spill == nil) {
            program->spill = BroadcomV3D71SpillMemory(_spills, kernel->program.spill_bytes, _device);
        }
        return program->code != nil && (kernel->program.spill_bytes == 0 || program->spill != nil);
    }
}

/// The same, not in the GPU's memory yet. Nil: it does not compile, or not now.
- (BroadcomV3D71KernelProgram *)compiledForSize:(MTLSize)size lengths:(const uint32_t *)lengths block:(const uint32_t *)block bounded:(uint8_t)bounded
                                           near:(BOOL)near wide:(uint32_t)wide mixing:(const struct v3dc_mixing *)mixing formats:(const uint32_t *)formats
{
    struct Wanted key;
    memset(&key, 0, sizeof(key)); // what lies between the numbers, too: it is compared as bytes
    memcpy(key.size, (const uint16_t[3]){(uint16_t)size.width, (uint16_t)size.height, (uint16_t)size.depth}, sizeof(key.size));
    key.cut = bounded;
    key.near = near;
    key.wide = wide;
    if (mixing != NULL) {
        key.mixing = *mixing;
    }
    memcpy(key.lengths, lengths, sizeof(key.lengths));
    memcpy(key.formats, formats, sizeof(key.formats));
    memcpy(key.block, block, sizeof(key.block));
    if (!atomic_load_explicit(&_compiled, memory_order_acquire)) {
        // The first program says which of the textures' formats count, and whether the size of an image block does. So the others wait for it.
        @synchronized(self) {
            if (!_compiled) {
                NSData *const name = [NSData dataWithBytes:&key length:sizeof(key)];
                _firsts = _firsts.count < kMostFirsts ? _firsts ?: [NSMutableDictionary dictionary] : [NSMutableDictionary dictionary];
                BroadcomV3D71NoKernelYet *const tried = _firsts[name] ?: [BroadcomV3D71NoKernelYet new];
                _firsts[name] = tried;
                BroadcomV3D71KernelProgram *first = [self make:tried for:&key];
                if (first == nil) {
                    return nil;
                }
                _images = first->kernel->images;
                _pixel = first->kernel->block_bytes;
                _elsewhere = first->kernel->textures.elsewhere;
                [self simplify:&key];
                [_programs programFor:&key length:sizeof(key) make:^id { return first; }];
                for (NSData *other in _firsts) { // what was refused or missed until now, to be known as such
                    BroadcomV3D71NoKernelYet *const one = _firsts[other];
                    memcpy(&key, other.bytes, sizeof(key));
                    [self simplify:&key];
                    [_programs programFor:&key length:sizeof(key) make:^id { return one->never ? nil : one; }]; // (nothing is made for one that is there)
                }
                _firsts = nil;
                atomic_store_explicit(&_compiled, YES, memory_order_release);
                return first;
            }
        }
    }
    [self simplify:&key];
    const uint64_t began = BroadcomV3D71PerfWanted() ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    __block BOOL own = NO;
    const id found = [_programs programFor:&key length:sizeof(key) make:^id {
        own = YES;
        BroadcomV3D71NoKernelYet *const tried = [BroadcomV3D71NoKernelYet new];
        return [self make:tried for:&key] ?: (tried->never ? nil : tried);
    }];
    const uint64_t waited = began != 0 && !own ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began : 0;
    if (waited >= 1000000) {
        [_device note:[NSString stringWithFormat:@"v3dperf: waited %.1f ms for the program of %@ that another thread was making", waited / 1e6, _descriptor.computeFunction.name]];
    }
    if (object_getClass(found) != BroadcomV3D71NoKernelYet.class) {
        return found;
    }
    @synchronized(found) { // a second dispatch waits for the first one's
        return [self make:found for:&key];
    }
}

/// Its program, which is made now if it is not there and may be tried: what was refused is not asked for again, and what was not to be had is, once a second at most
- (BroadcomV3D71KernelProgram *)make:(BroadcomV3D71NoKernelYet *)it for:(const struct Wanted *)key __attribute__((objc_direct))
{
    if (it->program == nil && !it->never && BroadcomV3D71TriesNow(&it->again)) {
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        it->program = [self makeProgram:key never:&it->never];
        if (it->program != nil) {
            BroadcomV3D71IsThere(&it->again, kBroadcomV3D71FailedKernels);
        } else if (!it->never) {
            BroadcomV3D71FailedForNow(&it->again, kBroadcomV3D71FailedKernels, began);
        }
    }
    return it->program;
}

/// Once there is a program: without what makes no difference to this kernel. A texture's format does only where the kernel writes it, the size of an image block only if it has one.
- (void)simplify:(struct Wanted *)key
{
    for (uint32_t i = 0; i < 32; i++) {
        key->formats[i] = (_images & 1u << i) != 0 ? key->formats[i] : 0;
    }
    if (_pixel == 0) {
        memset(key->block, 0, sizeof(key->block));
    }
}

/// No function of a mesh pipeline: its jobs have more to them than one program
- (void)knows:(BroadcomV3D71KernelProgram *)program options:(const struct v3dc_kernel_options *)options __attribute__((objc_direct))
{
    if (program->kernel->buffers != 0 && _descriptor.computeFunction.functionType == MTLFunctionTypeKernel && BroadcomV3D71KnowsArguments()) {
        program->known = [[BroadcomV3D71KnownSets alloc] initWithDevice:_device function:_descriptor.computeFunction options:options general:program keeper:self];
    }
}

/// Whether one may take the other's place between two dispatches: what the program that uses it can ask for, and what the pipeline has found out by the first (-simplify:), is the same, and so is the way that
/// both have gone: by another one the last digits of floats may be others (as_it_is() in compiler/pipeline.c)
static BOOL areAlike(const struct v3dc_kernel *a, const struct v3dc_kernel *b)
{
    return a->width == b->width && a->hardware == b->hardware && a->images == b->images && a->block_bytes == b->block_bytes && a->textures.elsewhere == b->textures.elsewhere
        && a->shared_bytes - a->second_bytes == b->shared_bytes - b->second_bytes && a->threadgroup_buffers == b->threadgroup_buffers && a->prints == b->prints
        && a->plain == b->plain && a->apart == b->apart && a->rounds == b->rounds;
}

- (void)rested:(uint32_t)milliseconds __attribute__((objc_direct))
{
    if (milliseconds != 0) {
        [_device note:[NSString stringWithFormat:@"the kernel %@ rested %u ms while a better program was made, %s", _descriptor.computeFunction.name, milliseconds, BroadcomV3D71WhyItRested()]];
    }
}

/// In a thread of its own, behind all else: the quickest program that leaves the same bits as the first one, which it replaces (`options` point to what this pipeline has)
- (void)makeFullOf:(BroadcomV3D71KernelProgram *)program options:(struct v3dc_kernel_options)options __attribute__((objc_direct))
{
    const uint32_t rested = BroadcomV3D71HasRested();
    const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernelAlike(_device, _descriptor.computeFunction, &options);
    [self rested:BroadcomV3D71HasRested() - rested];
    BroadcomV3D71KernelProgram *const full = [BroadcomV3D71KernelProgram new];
    full->kernel = kernel;
    if (kernel != NULL && areAlike(program->kernel, kernel)) {
        [self knows:full options:&options];
        // It begins with jobs as large as the other's are now, or would be
        const uint32_t both[2] = {atomic_load(&program->threadsAtOnce[0]), atomic_load(&program->threadsAtOnce[1])};
        for (int k = 0; k < 2; k++) {
            atomic_store(&full->threadsAtOnce[k], both[k]);
        }
        atomic_store(&full->tooLongAt, atomic_load(&program->tooLongAt));
        atomic_store(&full->mostAtOnce, atomic_load(&program->mostAtOnce));
        program->full = full;
        atomic_fetch_add(&fullOnes, 1);
        atomic_store_explicit(&program->isFull, YES, memory_order_release);
    } else if (kernel != NULL) {
        [_device say:[NSString stringWithFormat:@"the kernel %@ stays with its first program in this process: the other one is of another shape", _descriptor.computeFunction.name]];
    }
}

/// For the next pipeline that asks, in this process or another one: it is kept. Once for all pipelines of the kernel, and behind the full programs of all others, for which somebody computes now
- (void)makeBestWith:(struct v3dc_kernel_options)options __attribute__((objc_direct))
{
    const uint32_t rested = BroadcomV3D71HasRested();
    const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernel(_device, _descriptor.computeFunction, &options, NULL);
    [self rested:BroadcomV3D71HasRested() - rested];
    BroadcomV3D71FreeKernel(kernel);
    atomic_fetch_sub(&bestToCome, 1);
}

/// Nil: it does not compile. `never`: nor will it later
- (BroadcomV3D71KernelProgram *)makeProgram:(const struct Wanted *)key never:(BOOL *)never
{
    struct v3dc_kernel_options options = _attributes;
    memcpy(options.size, key->size, sizeof(options.size));
    options.wide = key->wide;
    options.mixing = key->mixing;
    options.bounded = key->cut;
    options.near = key->near;
    memcpy(options.threadgroup_lengths, key->lengths, sizeof(options.threadgroup_lengths));
    memcpy(options.image_formats, key->formats, sizeof(options.image_formats));
    memcpy(options.block, key->block, sizeof(options.block));
    BROADCOMV3D71_LOOKING(looking, _descriptor.binaryArchives);
    const uint64_t began = BroadcomV3D71PerfWanted() ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    // (a mesh pipeline puts its programs together with others when it is made)
    enum BroadcomV3D71Soon soon = kBroadcomV3D71IsBest;
    const BOOL plain = _descriptor.computeFunction.functionType == MTLFunctionTypeKernel;
    const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernelSoon(_device, _descriptor.computeFunction, &options, never, plain ? &soon : NULL);
    if (began != 0 && kernel != NULL) { // (a program that tries several sizes and keeps the quickest has this in the first time of each)
        [_device note:[NSString stringWithFormat:@"v3dperf: made %@ of %u x %u x %u%s in %.1f ms: %u instructions, %u at once, allowed %u%s", _descriptor.computeFunction.name,
                                                 key->size[0], key->size[1], key->size[2], key->cut != 0 ? ", cut" : "", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6,
                                                 kernel->program.instructions - kernel->program.table_words, kernel->program.four_threads ? 4 : 2, options.allowed != 0 ? options.allowed : BroadcomV3D71Allowed(),
                                                 (BroadcomV3D71Allowed() & V3DC_SMALL_AS_WRITTEN) != 0 ? " (small as written)" : ""]];
    }
    BroadcomV3D71KernelProgram *program = nil;
    if (kernel != NULL) {
        program = [BroadcomV3D71KernelProgram new];
        program->kernel = kernel;
        if (soon != kBroadcomV3D71IsBest) {
            atomic_fetch_add(&firstOnes, soon == kBroadcomV3D71IsFirst);
            BroadcomV3D71Device *const device = _device;
            BroadcomV3D71MakesBehindFirst(^{ BroadcomV3D71LoadsCompiler(device); });
            const BOOL mine = BroadcomV3D71AsksForBest(_device, _descriptor.computeFunction, &options);
            atomic_fetch_add(&bestToCome, mine);
            const dispatch_block_t best = ^{ BroadcomV3D71MakesBehind(device.acceleratorPort, ^{ [self makeBestWith:options]; }); };
            if (soon == kBroadcomV3D71IsFull) {
                [self knows:program options:&options];
                if (mine) {
                    best();
                }
            } else if (mine) {
                BroadcomV3D71MakesBehind(_device.acceleratorPort, ^{
                    [self makeFullOf:program options:options];
                    best();
                });
            } else { // (another pipeline has it made before this one's turn comes; and if this one is gone by then, nobody needs it, nor the memory of its program)
                __weak BroadcomV3D71ComputePipelineState *const me = self;
                __weak BroadcomV3D71KernelProgram *const its = program;
                BroadcomV3D71MakesBehind(_device.acceleratorPort, ^{
                    BroadcomV3D71ComputePipelineState *const still = me;
                    BroadcomV3D71KernelProgram *const there = its;
                    if (still != nil && there != nil) {
                        [still makeFullOf:there options:options];
                    }
                });
            }
        } else {
            [self knows:program options:&options];
        }
    } else if (key->mixing.must != 0) {
        [_device say:[NSString stringWithFormat:@"the kernel %@ has no program for a sampler that takes the least or the greatest of the pixels, or a bicubic mix "
                                                @"of them: its dispatches with such a sampler are left out", _descriptor.computeFunction.name]];
    } else if (key->mixing.textures != 0) {
        [_device say:[NSString stringWithFormat:@"the kernel %@ has no program that mixes the pixels of its textures of 32-bit floats: it gets the nearest "
                                                @"pixel of each, which is not what its samplers say", _descriptor.computeFunction.name]];
    }
    return program;
}

@end

#pragma clang diagnostic pop

#pragma mark The encoder

/// A buffer as a dispatch finds it: the GPU's address of the byte that the program named, the same byte for this program, and how many follow
struct Argument {
    BOOL bound;
    uint32_t address;
    uint32_t length;
    const uint8_t *bytes;
    BOOL lost; // bytes that the program handed over, for which there was no memory
};

/// A dispatch: what its encoder had when the program asked for it, and what -find makes of that, which the job needs.
///
/// -find has to know the textures: a kernel's program depends on their formats. Those of the encoder's table are known at once. For one in
/// an argument buffer there is a number that the program may still write until the commit, and an earlier job until this one runs. So the
/// job of a dispatch with such textures calls -find again just before it runs, and what was found first has only had the kernel compiled.
@interface BroadcomV3D71Dispatch : NSObject {
@public
    BroadcomV3D71Device *device;
    BroadcomV3D71ComputePipelineState *pipeline;
    MTLSize size;
    uint8_t bounded;                    // the sides on which the grid is cut (V3DC_CUT_X and so on)
    uint32_t counts[3];                 // threadgroups; 0: not known yet, they are in a buffer
    uint32_t lengths[31];
    uint32_t block[2];                  // the width and the height of an image block
    struct Argument arguments[31];
    __unsafe_unretained BroadcomV3D71Buffer *buffers[31]; // of `arguments`, those that are the program's; the job keeps them
    struct BroadcomV3D71Textures table; // the job keeps what is in it
    // found:
    BroadcomV3D71KernelProgram *program;
    BroadcomV3D71KnownArguments *known; // what hears how long its jobs took, or nil
    BOOL second;                        // `program` is the one for these arguments alone
    BOOL later;                         // some textures or samplers are in argument buffers, or `size` is in a buffer
    struct BroadcomV3D71Textures found; // by the program's numbers
    struct BroadcomV3D71Sampled sampled[32];
    uint8_t samplers[V3DC_ALL_SAMPLER_RECORDS * 32];
    NSMutableArray<BroadcomV3D71Texture *> *textures, *images; // which the kernel reads, and writes
    NSMutableArray<BroadcomV3D71Texture *> *rowed; // which it writes right where they are (v3dc_kernel.rows)
    struct { uint32_t address, bytes; } rows[32];  // the first of these, and from one to the next
    NSMutableArray *kept;               // whose addresses the job has
    BroadcomV3D71Memory *zeros;         // or nil: what is in the place of buffers that are not set
}
/// Nil, or why there is nothing to run
- (NSString *)find;
/// Zeros in the place of the buffers that the program found needs and the encoder has not. Nil, or why it cannot run
- (NSString *)fill;
@end

@implementation BroadcomV3D71Dispatch

/// Whether the GPU has memory wherever the program may read ahead of its kernel (v3dc_kernel.ahead)
- (BOOL)reachesAhead:(const struct v3dc_ahead *)ahead __attribute__((objc_direct))
{
    for (uint32_t bits = ahead->buffers & 0x7fffffff; bits != 0; bits &= bits - 1) {
        const int k = __builtin_ctz(bits);
        if (arguments[k].bound && !BroadcomV3D71Reaches(arguments[k].address, arguments[k].length, ahead->ends[k])) {
            return NO;
        }
    }
    for (uint32_t bits = ahead->behind; bits != 0; bits &= bits - 1) {
        const int k = __builtin_ctz(bits);
        const uint64_t last = (uint64_t)arguments[k].address + arguments[k].length, end = ((last + 3) & ~(uint64_t)3) + 4;
        if (arguments[k].bound && ((arguments[k].address & 3) != 0 || (end > ((last + 4095) & ~(uint64_t)4095) && end > buffers[k].memory.gpuEnd))) {
            return NO;
        }
    }
    return YES;
}

/// Whether a thread's place in the grid, or that with what an OpenCL program adds to it, is more than such a kernel's program counts on (v3dc_kernel.small_places,
/// .most_groups)
- (BOOL)tooManyPlacesFor:(const struct v3dc_kernel *)kernel __attribute__((objc_direct))
{
    for (int side = 0; side < 3; side++) {
        if (kernel->most_groups[side] != 0 && counts[side] > kernel->most_groups[side]) {
            return YES;
        }
    }
    if (!kernel->small_places) {
        return NO;
    }
    const uint64_t sizes[3] = {size.width, size.height, size.depth};
    uint32_t added[3] = {0};
    if (kernel->offsets != 0) {
        const uint32_t k = kernel->offsets - 1;
        if (k >= 31 || !arguments[k].bound || arguments[k].bytes == NULL || arguments[k].length < sizeof(added) || buffers[k] != nil) {
            return YES; // (Apple's OpenCL hands them over as bytes; what is in a buffer may change)
        }
        memcpy(added, arguments[k].bytes, sizeof(added));
    }
    for (int side = 0; side < 3; side++) {
        if (sizes[side] * counts[side] + added[side] > V3DC_MOST_PLACES) {
            return YES;
        }
    }
    return NO;
}

/// Instead of `program`, the one that was made for just these bytes from setBytes, if there is one. What is in a buffer counts for nothing here: it may change after
/// the dispatch was encoded, and what is in _bytes nobody writes again
- (void)findKnown __attribute__((objc_direct))
{
    known = nil;
    second = NO;
    if (program->known == nil) {
        return;
    }
    struct BroadcomV3D71Piece pieces[31];
    uint32_t count = 0;
    for (uint32_t bits = program->kernel->buffers & 0x7fffffff; bits != 0; bits &= bits - 1) {
        const uint32_t k = (uint32_t)__builtin_ctz(bits);
        if (arguments[k].bound && arguments[k].bytes != NULL && buffers[k] == nil) {
            pieces[count++] = (struct BroadcomV3D71Piece){k, arguments[k].length, arguments[k].bytes};
        }
    }
    BroadcomV3D71KernelProgram *own = nil;
    known = [program->known setOf:pieces count:count groups:counts program:&own];
    if (own != nil && [self reachesAhead:&own->kernel->ahead] && ![self tooManyPlacesFor:own->kernel]) {
        program = own;
        second = YES;
    }
}

/// V3DC_IMAGE() of a texture, or 0 of none
static uint32_t writtenAs(BroadcomV3D71Texture *texture)
{
    return texture == nil ? 0 : texture.written | ([texture liesInRows:NULL] ? V3DC_IMAGE_ROWS : 0);
}

- (NSString *)find
{
    NSString *name = pipeline.function.name;
    kept = [NSMutableArray array];
    textures = [NSMutableArray array];
    images = [NSMutableArray array];
    rowed = [NSMutableArray array];
    memset(sampled, 0, sizeof(sampled));
    // The formats by the places of the table, which are the numbers of most kernels' textures. A kernel for which they are not may write a
    // texture whose number is the place of another that cannot be written: so without formats, if it has no program with them.
    uint32_t formats[32] = {0};
    for (uint32_t i = 0; i < 32; i++) {
        formats[i] = writtenAs((BroadcomV3D71Texture *)table.textures[i]);
    }
    program = pipeline.elsewhere ? nil
        : [pipeline programForSize:size lengths:lengths block:block bounded:bounded near:NO wide:0 mixing:NULL formats:formats];
    if (program == nil) {
        memset(formats, 0, sizeof(formats));
        program = [pipeline programForSize:size lengths:lengths block:block bounded:bounded near:NO wide:0 mixing:NULL formats:formats];
        if (program == nil || !program->kernel->textures.elsewhere) {
            program = nil;
            return [pipeline whyNotOfBlock:block lengths:lengths] ?: [NSString stringWithFormat:@"its kernel %@ has no program, or there is no memory for it", name];
        }
    }
    const struct v3dc_textures *named = &program->kernel->textures;
    BroadcomV3D71BeginPacking();
    if (named->elsewhere) {
        struct BroadcomV3D71Bytes (^contents)(uint8_t) = ^struct BroadcomV3D71Bytes(uint8_t buffer) {
            return buffer < 31 && self->arguments[buffer].bound ? (struct BroadcomV3D71Bytes){self->arguments[buffer].bytes, self->arguments[buffer].length}
                                                                : (struct BroadcomV3D71Bytes){0};
        };
        BroadcomV3D71Find(device, named, &table, contents, kept, &found);
        later = BroadcomV3D71NumbersNow(named, contents) != nil;
        for (uint32_t i = 0; i < 32; i++) {
            formats[i] = (program->kernel->images & 1u << i) != 0 ? writtenAs((BroadcomV3D71Texture *)found.textures[i]) : 0;
        }
    } else {
        found = table;
    }
    // textures whose channels come back as 32 bits: a program made for them
    uint32_t wide = 0, unmixed = 0, halves = 0;
    BOOL usable[32] = {NO};
    for (uint32_t i = 0; i < 32; i++) {
        if ((named->textures & 1u << i) == 0 || found.textures[i] == nil) {
            continue;
        }
        BroadcomV3D71Memory *copy = BroadcomV3D71SampledAs((BroadcomV3D71Texture *)found.textures[i], named, i, &sampled[i]);
        if (copy == nil) {
            continue;
        }
        [kept addObject:copy];
        usable[i] = YES;
        unmixed |= sampled[i].wide && !sampled[i].filters ? 1u << i : 0;
        halves |= BroadcomV3D71IsSmallFloat(sampled[i].type) && !sampled[i].cube ? 1u << i : 0;
        for (uint32_t unit = 0; sampled[i].wide && unit < 32; unit++) {
            wide |= named->units[unit] == i ? 1u << unit : 0;
        }
    }
    // Of a buffer that is not set a program reads zeros from memory, and there are so many of those: one that may go beyond them has no such buffer
    uint32_t unset = program->kernel->far_buffers;
    for (uint32_t left = unset; left != 0; left &= left - 1) {
        const int k = __builtin_ctz(left);
        unset &= arguments[k].bound || arguments[k].lost ? ~(1u << k) : ~0u;
    }
    // and where a buffer's memory ends before what the program may read of it, one that reads nothing ahead
    // (nor one that counts on fewer threads than there are)
    BOOL near = ![self reachesAhead:&program->kernel->ahead] || [self tooManyPlacesFor:program->kernel];
    // and of 32-bit floats the program mixes the pixels itself, where a sampler wants them mixed; of all where one is of a kind that the GPU has not. And of 16-bit floats it puts the place
    // where the texture unit would cut it
    struct v3dc_mixing mixing = {0};
    if (halves != 0) {
        BroadcomV3D71MixingOf(named, &found, unmixed, halves, &mixing);
    }
    if (mixing.textures != 0 || wide != 0 || unset != 0 || near || (named->elsewhere && program->kernel->images != 0) || BroadcomV3D71MixesOtherwise(named, &found)) {
        if (halves == 0) {
            BroadcomV3D71MixingOf(named, &found, unmixed, 0, &mixing);
        }
        mixing.unset = unset;
        BroadcomV3D71KernelProgram *fitting = [pipeline programForSize:size lengths:lengths block:block bounded:bounded near:near wide:wide mixing:&mixing
                                                               formats:formats];
        if (fitting != nil && !near && (![self reachesAhead:&fitting->kernel->ahead] || [self tooManyPlacesFor:fitting->kernel])) { // (it may read ahead what the other one did not)
            fitting = [pipeline programForSize:size lengths:lengths block:block bounded:bounded near:YES wide:wide mixing:&mixing formats:formats];
        }
        if (fitting == nil) {
            // (`program` stays: it says where the textures are, which are perhaps others when the job runs)
            return [NSString stringWithFormat:@"its kernel %@ has no program for its textures, or there is no memory for it", name];
        }
        program = fitting;
        named = &program->kernel->textures;
    }
    [self findKnown];
    named = &program->kernel->textures;
    // and of the textures and samplers what the program names
    const struct v3dc_program *code = &program->kernel->program;
    BOOL made[V3DC_ALL_SAMPLER_RECORDS] = {NO};
    for (uint32_t i = 0; i < code->uniform_count; i++) {
        const struct v3dc_uniform u = code->uniforms[i];
        if ((u.kind == V3DC_TEXTURE || u.kind == V3DC_IMAGE) && u.buffer < 32) {
            if (found.textures[u.buffer] == nil && u.kind == V3DC_IMAGE) {
                // The program has set none, and what is written goes nowhere. (Where it is asked for its size it is still none.)
                BroadcomV3D71Texture *nowhere = BroadcomV3D71Nowhere(device, named, u.buffer);
                BroadcomV3D71Memory *copy = [nowhere sampled:&sampled[u.buffer]];
                if (copy == nil) {
                    return [NSString stringWithFormat:@"of %@: texture %u is not set, and there is no memory for one of nothing", name, u.buffer];
                }
                [kept addObject:copy];
                [kept addObject:nowhere];
                usable[u.buffer] = YES;
                [images addObject:nowhere];
            }
            if (found.textures[u.buffer] == nil) {
                continue; // read, it is a texture of nothing
            }
            if (!usable[u.buffer]) {
                return [NSString stringWithFormat:@"of %@: it %@ texture %u%@", name, u.kind == V3DC_IMAGE ? @"writes" : @"reads", u.buffer,
                                                  BroadcomV3D71WhyNotSampled((BroadcomV3D71Texture *)found.textures[u.buffer])];
            }
            NSMutableArray *list = u.kind == V3DC_IMAGE ? images : textures;
            if ([list indexOfObjectIdenticalTo:found.textures[u.buffer]] == NSNotFound) {
                [list addObject:found.textures[u.buffer]];
            }
        } else if (u.kind == V3DC_ROWS_ADDRESS && u.buffer < 32) {
            BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)found.textures[u.buffer];
            struct BroadcomV3D71Picture picture;
            if (texture == nil || ![texture liesInRows:&picture]) {
                return [NSString stringWithFormat:@"of %@: it writes texture %u, which has no memory that the GPU reaches", name, u.buffer];
            }
            rows[u.buffer].address = (uint32_t)picture.address;
            rows[u.buffer].bytes = (uint32_t)picture.rowBytes;
            if ([rowed indexOfObjectIdenticalTo:texture] == NSNotFound) {
                [rowed addObject:texture];
                [kept addObject:texture.memory];
            }
        } else if (u.kind == V3DC_SAMPLER && u.buffer < V3DC_ALL_SAMPLER_RECORDS && !made[u.buffer]) {
            made[u.buffer] = YES;
            const uint32_t sampler = u.buffer % V3DC_NEAREST;
            struct BroadcomV3D71Sampling sampling = BroadcomV3D71SamplingOfBits(0x7bff0000080049, 0);
            if (sampler >= V3DC_SAMPLERS) {
                if (sampler - V3DC_SAMPLERS < named->own_sampler_count) {
                    sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], named->own_biases[sampler - V3DC_SAMPLERS]);
                }
            } else if (found.samplers[sampler] != nil) {
                sampling = *found.samplers[sampler].sampling;
                if (found.clamped[sampler]) {
                    sampling.leastLevel = found.least[sampler];
                    sampling.greatestLevel = found.greatest[sampler];
                }
            }
            BroadcomV3D71TakeFor(&sampling, u.buffer);
            BroadcomV3D71SamplerRecord(&sampling, samplers + 32 * u.buffer);
            samplers[32 * u.buffer + 31] = sampling.pixels; // a note for the job, after the record
        }
    }
    return BroadcomV3D71Unpacked();
}

- (NSString *)fill
{
    const struct v3dc_kernel *kernel = program->kernel;
    NSString *name = pipeline.function.name;
    for (uint32_t i = 0; i < 31; i++) {
        if (arguments[i].lost && ((kernel->buffers | kernel->device_buffers | kernel->optional_buffers) & (1u << i)) != 0) {
            return [NSString stringWithFormat:@"of %@: there was no memory for the bytes of buffer %u", name, i];
        }
        if (((kernel->buffers | kernel->device_buffers) & ~kernel->optional_buffers & (1u << i)) != 0 && !arguments[i].bound) {
            // Metal Performance Shaders leaves out what a kernel need not look at. Zeros of the job's own, as a kernel may write there
            if (zeros == nil) {
                zeros = [BroadcomV3D71Memory memoryForJobWithLength:kBroadcomV3D71BeforeZeros + kBroadcomV3D71ZeroBytes device:device];
                if (zeros == nil) {
                    return [NSString stringWithFormat:@"of %@: buffer %u is not set, and there is no memory for zeros", name, i];
                }
                memset(zeros.contents, 0, kBroadcomV3D71BeforeZeros + kBroadcomV3D71ZeroBytes);
                [kept addObject:zeros];
            }
            arguments[i].address = (uint32_t)zeros.gpuAddress + kBroadcomV3D71BeforeZeros; // still not `bound`: what decides programs goes by that
            BroadcomV3D71TellsOfKept(device, name, kernel->keeps_buffers & (1u << i));
        }
    }
    return nil;
}

@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

static const char *const kEncoderProtocols[] = {"MTLComputeCommandEncoder", "MTLComputeCommandEncoderSPI", "MTLCommandEncoder",
                                                "MTLCommandEncoderSPI"};

static NSError *failure(MTLCommandBufferError code, NSString *text)
{
    return [NSError errorWithDomain:MTLCommandBufferErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: text}];
}

// A dispatch as the GPU's jobs. V3D counts to 65,535 threadgroups along a side and to 2^32 threads, the kext ends a job after 2 s, and no other
// program's job runs before one is over. Threadgroups promise nothing about their order, so any part of them may be a job of its own.

static const uint64_t kLongestDispatch = 120 * NSEC_PER_SEC; // then it is an error, as after a GPU's time limit

// What a job may take, in microseconds. One of WindowServer's own a picture at 60 Hz and a little: nobody goes before the desktop. Any other program's keeps everybody from the GPU until it is through, WindowServer too, which has ten
// jobs and more for a picture and may wait anew after each of them. So these are short. The program itself pays for that: 2 to 5 % if its threads are short and alike,
// more if they are long or take very different times, as a part lasts as long as its longest one; and beside others who draw it has less of the GPU than with long jobs.
// V3DPARTS=<n>, v3dparts=<n>, or while a program runs "pace parts=<n>" in /var/tmp/v3dpicture (BroadcomV3D71Told.h): so many microseconds; 0: as WindowServer's; 1: as without a word
enum { kPartOfWindowServer = 20000, kPartOfOthers = 2000, kLeastPart = 200, kFull = 20000 };

// The first job of a kernel whose time is not known yet. Without a loop the count of instructions says enough: a million threads of 4096
// instructions take the GPU about 0.07 s, and many times that if they wait for memory. With a loop it says nothing, so the first job is as many
// threads as the GPU holds at once (16 QPUs, 4 threads of 16 each): fewer take no less time.
// Where the parts are short the first one is, too: 65,536 threads of 1024 instructions are 1.2 ms, and some 4 if they wait for memory.
static const uint32_t kFirstThreads = 1u << 20, kFirstInstructions = 4096, kFirstOfLoop = 1024, kFirstShort = 1u << 16, kFirstShortInstructions = 1024;
static const uint32_t kGrowth = 16;                          // how many times the last job the next one may be: other places may be slower

/// Whether the program goes back: a branch (operation 0, signals 16 to 23) to where it is or before, or to a place that is worked out
static BOOL loops(const struct v3dc_program *program)
{
    for (uint32_t i = 0; i < program->instructions - program->table_words; i++) { // (what is after them would be taken for some)
        const uint64_t code = program->code[i];
        if (code >> 58 != 0 || (code >> 53 & 24) != 16) {
            continue;
        }
        const int32_t distance = (int32_t)((uint32_t)(code >> 35 & 0x1fffff) << 3 | (uint32_t)(code >> 24 & 0xff) << 24);
        if ((code >> 12 & 3) != 1 || distance < 0) { // (1: as far as the distance says)
            return YES;
        }
    }
    return NO;
}

static _Atomic int gPartsTake = -1; // since somebody has said it while this program runs; -1: nobody has

void BroadcomV3D71PartsTake(int microseconds)
{
    atomic_store_explicit(&gPartsTake, microseconds == 1 ? -1 : MAX(microseconds, 0), memory_order_relaxed);
}

static uint32_t partMicroseconds(void)
{
    static int first;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DPARTS");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        if (said == NULL && sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0 && (said = strstr(arguments, "v3dparts=")) != NULL) {
            said += strlen("v3dparts=");
        }
        first = said != NULL && atoi(said) != 1 ? MAX(atoi(said), 0) : kPartOfOthers;
    });
    const int now = atomic_load_explicit(&gPartsTake, memory_order_relaxed), goal = now >= 0 ? now : first;
    return BroadcomV3D71IsWindowServer() || goal == 0 ? kPartOfWindowServer : (uint32_t)MIN(MAX(goal, kLeastPart), kPartOfWindowServer);
}

// Short parts are for others who wait. So as long as nobody does a program has its long ones: it has had the GPU for kQuiet, one part right after the other, and none of them waited for its turn. One that waits, or a pause,
// and they are short again: whoever comes then has to wait for the long part that runs, and for the one that is handed over right behind it, and no more.
// Half of the desktop's jobs take less than 0.03 ms, so a wait is often short, and is not seen each time: a second of the GPU's without one, and little is taken for one. A wrong guess costs the program speed, and nobody else.
enum { kQuiet = 1000000, kOwnWay = 200, kPause = 100000 }; // microseconds; the way into the kernel and back takes 67 to 100
static _Atomic uint64_t gQuiet, gLastEnd;                 // microseconds of the GPU's since then; and when the last part ended, in ns

static void noteTurn(uint64_t began, uint64_t took, uint32_t microseconds)
{
    const uint64_t last = atomic_exchange_explicit(&gLastEnd, began + took, memory_order_relaxed);
    if (took > ((uint64_t)microseconds + kOwnWay) * NSEC_PER_USEC || (began > last && began - last > kPause * NSEC_PER_USEC)) {
        atomic_store_explicit(&gQuiet, 0, memory_order_relaxed);
    } else {
        atomic_fetch_add_explicit(&gQuiet, microseconds, memory_order_relaxed);
    }
}

/// For how many microseconds the next part of this kernel is to have the GPU. In the minute after one that took too long it is as long as WindowServer's, too: ten times as many of those would be no help to anybody
static uint32_t goalOf(BroadcomV3D71KernelProgram *program)
{
    static BOOL never; // V3DALONE=0: for tests, as if somebody waited all the time
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DALONE");
        never = said != NULL && strcmp(said, "0") == 0;
    });
    const BOOL alone = !never && atomic_load_explicit(&gQuiet, memory_order_relaxed) >= kQuiet
        && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - atomic_load_explicit(&gLastEnd, memory_order_relaxed) <= kPause * NSEC_PER_USEC;
    return alone || atomic_load_explicit(&program->mostAtOnce, memory_order_relaxed) != 0 ? kPartOfWindowServer : partMicroseconds();
}

uint32_t BroadcomV3D71FirstThreads(const struct v3dc_program *program, BOOL isShort)
{
    const uint64_t first = isShort ? kFirstShort : kFirstThreads, instructions = isShort ? kFirstShortInstructions : kFirstInstructions;
    return loops(program) ? kFirstOfLoop : (uint32_t)MIN(first, first * instructions / MAX(program->instructions - program->table_words, 1u));
}

struct Parts {
    uint32_t counts[3];
    uint32_t box[3], boxSize[3]; // the dispatch in boxes of at most 65,535 a side; within one the parts go along x, then y, then z
    uint32_t in[3];              // where the next part begins in its box
    uint32_t first[3], size[3];  // the part
    bool begun;
};

/// The next part, of at most `most` threadgroups (at least one). NO: there are no more
static BOOL nextPart(struct Parts *p, uint32_t most)
{
    most = MAX(most, 1u);
    if (p->begun) {
        // after the last part
        if (p->in[2] == p->boxSize[2]) {
            memset(p->in, 0, sizeof(p->in));
            int side = 0;
            for (; side < 3; side++) {
                p->box[side] += p->boxSize[side];
                if (p->box[side] < p->counts[side]) {
                    break;
                }
                p->box[side] = 0;
            }
            if (side == 3) {
                return NO;
            }
        }
    }
    p->begun = true;
    for (int side = 0; side < 3; side++) {
        const uint32_t boxes = (uint32_t)(((uint64_t)p->counts[side] + 65534) / 65535), each = (uint32_t)(((uint64_t)p->counts[side] + boxes - 1) / boxes);
        p->boxSize[side] = MIN(each, p->counts[side] - p->box[side]);
    }
    const uint32_t *const box = p->boxSize;
    // whole layers if they fit, else whole rows, else a piece of a row: pieces of about the same size
    const uint64_t layer = (uint64_t)box[0] * box[1];
    uint32_t *const size = p->size;
    int along = p->in[0] != 0 || most < box[0] ? 0 : p->in[1] != 0 || most < layer ? 1 : 2;
    const uint32_t rest = box[along] - p->in[along], fits = (uint32_t)(along == 0 ? most : along == 1 ? most / box[0] : most / layer);
    const uint32_t pieces = (uint32_t)(((uint64_t)rest + fits - 1) / fits);
    size[0] = along == 0 ? 0 : box[0];
    size[1] = along == 0 ? 1 : box[1];
    size[2] = 1;
    size[along] = (uint32_t)(((uint64_t)rest + pieces - 1) / pieces);
    for (int side = 0; side < 3; side++) {
        p->first[side] = p->box[side] + p->in[side];
    }
    p->in[along] += size[along];
    for (int side = along; side < 2 && p->in[side] == box[side]; side++) {
        p->in[side] = 0;
        p->in[side + 1]++;
    }
    return YES;
}

/// How many threads of a kernel one job runs that is to take `goal`. `measured`: a GPU runs it, and learn() hears how long it took. `holds`: as many as the GPU has at work at a time. Where threads wait for memory fewer than
/// those take no less time, and a job at whose end only some of them are at work wastes the others: so a short part has them all, once or several times. (Without that a kernel whose threads take 5 ms each had one threadgroup
/// at a time, and took sixteen times as long.) If all of them together take longer than kFull it has as many as take that, and one of the threads of each QPU at least: up to those take no longer than one (learn()).
static uint32_t atOnce(BroadcomV3D71KernelProgram *program, uint32_t holds, BOOL measured, uint32_t goal)
{
    static uint32_t given; // for tools: small parts of every dispatch, which must come to the same
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *text = getenv("V3DPART");
        given = text != NULL ? (uint32_t)strtoul(text, NULL, 0) : 0;
    });
    const BOOL isShort = goal < kPartOfWindowServer;
    uint32_t known = atomic_load_explicit(&program->threadsAtOnce[isShort], memory_order_relaxed);
    if (known == 0) { // but of parts of the other length something may be known
        const uint64_t other = atomic_load_explicit(&program->threadsAtOnce[!isShort], memory_order_relaxed);
        known = (uint32_t)(isShort && other != 0 ? MAX(other * goal / kPartOfWindowServer, 1ull) : other);
    }
    const uint32_t most = known != 0 ? known : measured ? BroadcomV3D71FirstThreads(&program->kernel->program, isShort) : kFirstThreads;
    if (given != 0 || !isShort || most >= 16 * holds) {
        return given != 0 ? given : most;
    }
    if (most >= holds) {
        return most / holds * holds;
    }
    return known == 0 ? most : (uint32_t)MIN((uint64_t)holds, MAX((uint64_t)most * kFull / goal, (uint64_t)(holds / MAX((uint32_t)program->kernel->threads, 1u))));
}

static const uint64_t kForgiven = 60 * NSEC_PER_SEC; // as the kext forgives a program its time limits

// What the GPU's time goes to, for v3dperf: for each kernel how often it ran, for how many threads, and how long, in the last ten seconds. By its name and its program's length:
// many functions of one name are not the same (MPSGraph's convolution with each of its activations), and each has a line of its own.
static os_unfair_lock perfKernelLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *perfKernels; // times, the GPU's microseconds, nanoseconds of the calls, threads; instructions, threads of a QPU, bytes that a thread puts aside; the most bytes of its buffers
static NSMutableDictionary<NSString *, NSString *> *perfLookups; // and what it goes to memory for

static const NSUInteger kTold = 60; // kernels that have a line

static void perfTellKernels(BroadcomV3D71Device *device)
{
    os_unfair_lock_lock(&perfKernelLock);
    NSDictionary<NSString *, NSArray<NSNumber *> *> *all = perfKernels;
    NSDictionary<NSString *, NSString *> *lookups = perfLookups;
    perfKernels = nil;
    perfLookups = nil;
    os_unfair_lock_unlock(&perfKernelLock);
    NSArray<NSString *> *order = [all keysSortedByValueUsingComparator:^(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) { return [b[1] compare:a[1]]; }];
    for (NSString *name in [order subarrayWithRange:NSMakeRange(0, MIN(order.count, kTold))]) {
        NSArray<NSNumber *> *sum = all[name];
        const double times = sum[0].doubleValue, gpu = sum[1].doubleValue / 1e3;
        [device note:[NSString stringWithFormat:@"v3dperf: kernel %@: %.0f times, %.1f ms on the GPU, %.3f ms each for %.0f threads of %@ instructions, %@ at once, %@ bytes put aside; %.1f ms more in the calls; %.0f KB of buffers; lookups in its program and in loops:%@", [name componentsSeparatedByString:@"\n"][0], times, gpu,
                                                gpu / times, sum[3].doubleValue / times, sum[4], sum[5], sum[6], MAX(sum[2].doubleValue / 1e6 - gpu, 0.0), sum[7].doubleValue / 1024, lookups[name]]];
    }
    if (order.count > kTold) {
        [device note:[NSString stringWithFormat:@"v3dperf: and %lu kernels more, which took less", (unsigned long)(order.count - kTold)]];
    }
    NSString *second = BroadcomV3D71KnownSaid(), *const failed = BroadcomV3D71FailureText();
    if (second != nil) {
        [device note:[@"v3dperf: programs for known arguments: " stringByAppendingString:second]];
    }
    if (failed != nil) {
        [device note:failed];
    }
}

/// " 3 + 2 reads, 0 + 1 texels", or " none"
static NSString *lookupsOf(const struct v3dc_kernel *kernel)
{
    static const char *const names[V3DC_LOOKUP_KINDS] = {"reads", "writes", "counts", "own reads", "own writes", "own counts", "texels", "pixels", "of them with 16 bits or less"};
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    for (int k = 0; k < V3DC_LOOKUP_KINDS; k++) {
        const uint16_t once = kernel->lookups.of[0][k], often = kernel->lookups.of[1][k];
        if (once + often != 0) {
            [all addObject:[NSString stringWithFormat:@" %u + %u %s", once, often, names[k]]];
        }
    }
    // The loops that the program has now, by their instructions, and how many rounds the compiler wrote out: the same source takes three times as long one way as another
    NSMutableString *loops = [NSMutableString string];
    for (uint32_t i = 0; i < kernel->program.instructions - kernel->program.table_words && loops.length < 60; i++) {
        const uint64_t word = kernel->program.code[i];
        if (word >> 58 != 0 || (word >> 53 & 24) != 16 || (word >> 12 & 3) != 1) { // a branch to a place so far from itself
            continue;
        }
        const int32_t bytes = (int32_t)((uint32_t)(word >> 35 & 0x1fffff) << 3 | (uint32_t)(word >> 24 & 0xff) << 24);
        if (bytes < 0) {
            [loops appendFormat:@" %d", -bytes / 8];
        }
    }
    return [NSString stringWithFormat:@"%@; loops of%@ instructions, way %u%s", all.count != 0 ? [all componentsJoinedByString:@","] : @" none", loops.length != 0 ? loops : @" no",
                                      kernel->rounds, kernel->plain ? ", plain" : ""];
}

static void perfKernelRan(BroadcomV3D71Device *device, NSString *name, const struct v3dc_kernel *kernel, uint64_t bytes, uint64_t threads, uint32_t microseconds, uint64_t nanoseconds)
{
    const struct v3dc_program *program = &kernel->program;
    name = [NSString stringWithFormat:@"%@\n%u %u", name ?: @"without a name", program->instructions - program->table_words, program->uniform_count];
    os_unfair_lock_lock(&perfKernelLock);
    const BOOL first = perfKernels == nil;
    perfKernels = perfKernels ?: [NSMutableDictionary dictionary];
    perfLookups = perfLookups ?: [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *sum = perfKernels[name] ?: [NSMutableArray arrayWithObjects:@0, @0, @0, @0, @0, @0, @0, @0, nil];
    const uint64_t more[4] = {1, microseconds, nanoseconds, threads};
    for (NSUInteger i = 0; i < 4; i++) {
        sum[i] = @(sum[i].unsignedLongLongValue + more[i]);
    }
    perfLookups[name] = perfLookups[name] ?: lookupsOf(kernel);
    sum[4] = @(program->instructions - program->table_words);
    sum[5] = @(program->four_threads ? 4 : 2);
    sum[6] = @(program->spill_bytes);
    sum[7] = @(MAX(sum[7].unsignedLongLongValue, bytes));
    perfKernels[name] = sum;
    os_unfair_lock_unlock(&perfKernelLock);
    if (first) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ perfTellKernels(device); });
    }
}

/// What a job took says how large the next ones are. Of a short job most of the time is its start, so it says only that more would do. Up to
/// 256 threads take no longer than one: each QPU has 16 of them.
static void learn(BroadcomV3D71KernelProgram *program, uint64_t threads, uint32_t microseconds, uint32_t goal)
{
    _Atomic uint32_t *const own = &program->threadsAtOnce[goal < kPartOfWindowServer]; // (long parts and short ones have a size each)
    const uint64_t known = atomic_load_explicit(own, memory_order_relaxed);
    uint64_t most = atomic_load_explicit(&program->mostAtOnce, memory_order_relaxed);
    if (most != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - atomic_load_explicit(&program->tooLongAt, memory_order_relaxed) > kForgiven) {
        atomic_store_explicit(&program->mostAtOnce, 0, memory_order_relaxed);
        most = 0;
    }
    const uint64_t fit = MAX(threads, 256ull) * goal / MAX(microseconds, 1u), next = MIN(fit, kGrowth * threads);
    uint64_t now = microseconds < MIN(1000u, goal / 2) ? MAX(known, next) : known > next ? MIN(known, fit) : next;
    now = MIN(now, most != 0 ? most : 1ull << 31);
    atomic_store_explicit(own, (uint32_t)MAX(now, 1ull), memory_order_relaxed);
}

/// A job that the kext ended after its 2 s. It is not run again, as it has written some of what it writes: the dispatch fails. The next
/// dispatch begins with a hundredth of it, which is 20 ms if 2 s were nearly enough, and stays far below its size, however fast other parts are. After
/// a minute that is forgiven: what made it slow, one bad number perhaps, may be gone. (Up to 256 threads take no longer than one: learn().)
static void learnTooMany(BroadcomV3D71KernelProgram *program, uint64_t threads)
{
    atomic_store_explicit(&program->tooLongAt, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), memory_order_relaxed);
    atomic_store_explicit(&program->mostAtOnce, (uint32_t)MAX(threads / 16, 256ull), memory_order_relaxed);
    for (int k = 0; k < 2; k++) {
        atomic_store_explicit(&program->threadsAtOnce[k], (uint32_t)MAX(threads / 100, 1ull), memory_order_relaxed);
    }
}

/// What is set for the attributes of a kernel
struct Fetching {
    uint32_t region[4];     // of the attributes, along x and y: where it begins, and how large it is, 0 for all there are
    uint32_t deep[2];       // the same along z, which only a kernel that asks for it is told
    uint32_t strides[32];   // set with the buffers; the last is nobody's
};

/// What is set in an encoder, for commands that are made when its job runs. What it names is held by whoever has it
struct Set {
    __unsafe_unretained BroadcomV3D71ComputePipelineState *pipeline;
    struct Argument arguments[31];
    __unsafe_unretained BroadcomV3D71Buffer *buffers[31];
    uint32_t lengths[31];
    struct BroadcomV3D71Textures table;
    struct Fetching fetching;
    __unsafe_unretained id<MTLBuffer> region;
    NSUInteger regionOffset;
};

@interface BroadcomV3D71ComputeSet : NSObject {
@public
    struct Set set;
    NSArray *kept;
}
@end

@implementation BroadcomV3D71ComputeSet
@end

@implementation BroadcomV3D71ComputeCommandEncoder {
    BroadcomV3D71CommandBuffer *_buffer;                   // until it ends
    __weak BroadcomV3D71CommandBuffer *_ranIn;             // the same afterwards, for the dispatches of a list
    BOOL _late;                                            // which are made now: each runs at once
    NSError *_failed;                                      // and this is what became of the last
    BroadcomV3D71Device *_device;
    BroadcomV3D71ComputePipelineState *_pipeline;
    struct Argument _arguments[31];
    __unsafe_unretained BroadcomV3D71Buffer *_buffers[31]; // held by _held
    id _held[31];                                          // the buffer that is set there, or the memory of its bytes
    uint32_t _lengths[31];
    uint32_t _block[2];                                    // the width and the height of image blocks
    struct BroadcomV3D71Textures _table;                   // held by the next two
    id<MTLTexture> _heldTextures[kBroadcomV3D71TexturePlaces];
    BroadcomV3D71SamplerState *_heldSamplers[kBroadcomV3D71SamplerPlaces];
    NSUInteger _texturesEnd;                               // beyond the last place that ever had a texture
    BroadcomV3D71Memory *_bytes;                           // what setBytes copies into, one after the other
    NSUInteger _bytesUsed;
    NSMutableArray<BroadcomV3D71Buffer *> *_used;          // written through addresses in other buffers, as the program says
    struct Fetching _fetching;
    id<MTLBuffer> _region;      // or the region is in this buffer when the dispatch runs
    NSUInteger _regionOffset;
    NSMutableOrderedSet *_kept;                            // what every dispatch from here on keeps, whatever is set: what the program says that it uses
    NSArray *_taken;                                       // or nil: what the set had that was taken up last, for a draw of meshes in a list
    BOOL _ended;
    NSString *_what;                                       // or nil: what its jobs are for, if that is not a dispatch
    MTLDispatchType _type;                                 // as the program asked for it. The jobs run one after the other all the same, which a concurrent dispatch allows
    struct Block {
        enum { kIf, kElse, kWhile, kDoWhile } kind;
        NSUInteger start;                                  // the job that it begins with
    } *_blocks;                                            // the ifs and whiles that have no end yet, each in the one before it
    uint32_t _blockCount;
    NSMutableArray<BroadcomV3D71Jump *> *_open;            // of each of them the jump over what follows, whose target its end is; of a do-while one that is not used
}

+ (void)load
{
    static const char *const names[] = {"MTLComputeCommandEncoderSPI", "MTLCommandEncoderSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    return BroadcomV3D71AnswerNothing(self, selector, kEncoderProtocols, sizeof(kEncoderProtocols) / sizeof(kEncoderProtocols[0]))
        || [super resolveInstanceMethod:selector];
}

- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer dispatchType:(MTLDispatchType)type
{
    self = [super initWithCommandBuffer:buffer];
    if (self != nil) {
        _buffer = buffer;
        _type = type;
        _device = (BroadcomV3D71Device *)buffer.device;
        _kept = [NSMutableOrderedSet orderedSet];
    }
    return self;
}

/// Metal's base class hears nothing of this one: to it the encoder of the pass is the open one.
- (instancetype)initInside:(BroadcomV3D71CommandBuffer *)buffer what:(NSString *)what
{
    self = [super init];
    if (self != nil) {
        _ranIn = buffer;
        _what = [what copy];
        _device = (BroadcomV3D71Device *)buffer.device;
        _kept = [NSMutableOrderedSet orderedSet];
    }
    return self;
}

- (void)keepsOnly:(NSArray *)objects written:(NSArray<BroadcomV3D71Buffer *> *)written
{
    if (_taken != nil) { // for a draw of a list, whose set is held here
        _kept = [NSMutableOrderedSet orderedSetWithArray:_taken];
        [_kept addObjectsFromArray:objects ?: @[]];
    } else if (objects.count != _kept.count) { // (they only become more)
        _kept = [NSMutableOrderedSet orderedSetWithArray:objects ?: @[]];
    }
    _used = [written mutableCopy];
}

- (id<MTLDevice>)device
{
    return _device;
}

- (MTLDispatchType)dispatchType
{
    return _type;
}

- (void)setComputePipelineState:(id<MTLComputePipelineState>)state
{
    _pipeline = [(id)state isKindOfClass:[BroadcomV3D71ComputePipelineState class]] ? (BroadcomV3D71ComputePipelineState *)state : nil;
}

/// OpenCL's renderer says with it that a kernel may be given no buffer at some place, which it always may be here
- (void)enableNullBufferBinds:(BOOL)enable
{
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index >= 31) {
        return;
    }
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]]) {
        _arguments[index] = (struct Argument){.bound = NO};
        _buffers[index] = nil;
        _held[index] = nil;
        return;
    }
    _arguments[index] = (struct Argument){YES, (uint32_t)(buffer.gpuAddress + MIN(offset, buffer.length)), offset < buffer.length ? (uint32_t)(buffer.length - offset) : 0,
                                          offset < buffer.length ? [(BroadcomV3D71Buffer *)buffer bytes] + offset : NULL, NO};
    _buffers[index] = (BroadcomV3D71Buffer *)buffer;
    _held[index] = buffer;
}

- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atBufferIndex:(NSUInteger)index
{
    [self setBuffer:(BroadcomV3D71FunctionTable *)table offset:0 atIndex:index];
}

- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable> __unsafe_unretained[])tables withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVisibleFunctionTable:tables[i] atBufferIndex:range.location + i];
    }
}

- (void)setBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index < 31 && _buffers[index] != nil) {
        [self setBuffer:_buffers[index] offset:offset atIndex:index];
    }
}

// The distance from one attribute to the next is for pipelines that leave it to the buffer (MTLBufferLayoutStrideDynamic).

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset atIndex:index];
    _fetching.strides[index < 31 ? index : 31] = (uint32_t)stride;
}

- (void)setBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets
    attributeStrides:(const NSUInteger[])strides withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setBuffer:buffers[i] offset:offsets[i] attributeStride:strides[i] atIndex:range.location + i];
    }
}

- (void)setBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBufferOffset:offset atIndex:index];
    _fetching.strides[index < 31 ? index : 31] = (uint32_t)stride;
}

- (void)setBytes:(const void *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBytes:bytes length:length atIndex:index];
    _fetching.strides[index < 31 ? index : 31] = (uint32_t)stride;
}

/// All that the dispatch which is encoded now needs, each once: what is set, and what the program says that it uses. Not what was set before, which
/// the jobs of the dispatches before have: with that a hundredth dispatch would hold, and write out of the CPU's caches, all that the others had.
- (NSArray *)keptNow
{
    __unsafe_unretained id all[1 + 31 + kBroadcomV3D71TexturePlaces + kBroadcomV3D71SamplerPlaces];
    NSUInteger count = 0;
    const NSUInteger first = _pipeline != nil;
    if (first != 0) {
        all[count++] = _pipeline;
    }
    for (uint32_t i = 0; i < 31; i++) {
        __unsafe_unretained id object = _held[i];
        BOOL had = object == nil;
        for (NSUInteger k = first; k < count && !had; k++) {
            had = all[k] == object;
        }
        if (!had) {
            all[count++] = object;
        }
    }
    for (NSUInteger i = 0; i < _texturesEnd; i++) {
        if (_heldTextures[i] != nil) {
            all[count++] = _heldTextures[i];
        }
    }
    for (uint32_t i = 0; i < kBroadcomV3D71SamplerPlaces; i++) {
        if (_heldSamplers[i] != nil) {
            all[count++] = _heldSamplers[i];
        }
    }
    NSArray *now = [[NSArray alloc] initWithObjects:all count:count];
    return _kept.count == 0 ? now : BroadcomV3D71Joined(now, _kept.array, nil);
}

/// Bytes of the program's own: a copy in memory of the GPU's, which the job keeps. Small ones share a piece of it, as each piece is a page at least.
- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (index >= 31 || bytes == NULL || length == 0) {
        return;
    }
    enum { kPiece = 16384, kApart = 64 }; // bytes
    const BOOL shares = length <= kPiece / 4;
    if (shares && (_bytes == nil || length > kPiece - _bytesUsed)) {
        _bytes = [BroadcomV3D71Memory memoryForJobWithLength:kPiece device:_device];
        _bytesUsed = 0;
    }
    BroadcomV3D71Memory *memory = shares ? _bytes : [BroadcomV3D71Memory memoryForJobWithLength:length device:_device];
    const NSUInteger offset = shares ? _bytesUsed : 0;
    _bytesUsed += shares ? (length + kApart - 1) / kApart * kApart : 0;
    if (memory == nil) {
        // the dispatches that read them are left out: with zeros in their place, or with what was there before, they would compute something else
        _arguments[index] = (struct Argument){.bound = NO, .lost = YES};
        _buffers[index] = nil;
        _held[index] = nil;
        return;
    }
    uint8_t *place = (uint8_t *)memory.contents + offset;
    memcpy(place, bytes, length);
    _held[index] = memory;
    _arguments[index] = (struct Argument){YES, (uint32_t)(memory.gpuAddress + offset), (uint32_t)length, place, NO};
    _buffers[index] = nil;
}

- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    if (index >= kBroadcomV3D71TexturePlaces) {
        return;
    }
    _table.textures[index] = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? texture : nil;
    _heldTextures[index] = _table.textures[index];
    _texturesEnd = MAX(_texturesEnd, index + 1);
}

- (void)setTextures:(const id<MTLTexture> __unsafe_unretained[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    if (index >= kBroadcomV3D71SamplerPlaces) {
        return;
    }
    _table.samplers[index] = [(id)sampler isKindOfClass:[BroadcomV3D71SamplerState class]] ? (BroadcomV3D71SamplerState *)sampler : nil;
    _table.clamped[index] = NO;
    _heldSamplers[index] = _table.samplers[index];
}

- (void)setSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setSamplerState:samplers[i] atIndex:range.location + i];
    }
}

- (void)setSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest atIndex:(NSUInteger)index
{
    [self setSamplerState:sampler atIndex:index];
    if (index < kBroadcomV3D71SamplerPlaces) {
        _table.clamped[index] = YES;
        _table.least[index] = least;
        _table.greatest[index] = MAX(least, greatest);
    }
}

- (void)setSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])samplers lodMinClamps:(const float[])least
            lodMaxClamps:(const float[])greatest withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setSamplerState:samplers[i] lodMinClamp:least[i] lodMaxClamp:greatest[i] atIndex:range.location + i];
    }
}

- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (index < 31) {
        _lengths[index] = (uint32_t)length;
    }
}

- (void)setImageblockWidth:(NSUInteger)width height:(NSUInteger)height
{
    _block[0] = sideOfBlock(width);
    _block[1] = sideOfBlock(height);
}

// What a job reads and writes is in order already: every job runs after the one before has ended.
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope
{
}

- (void)memoryBarrierWithResources:(const id<MTLResource> __unsafe_unretained[])resources count:(NSUInteger)count
{
}

// (Nil is taken, as Apple's drivers do: a program may list what it has not.)
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
    if (resource != nil) {
        [_kept addObject:resource];
        if ((usage & MTLResourceUsageWrite) != 0 && [(id)resource isKindOfClass:[BroadcomV3D71Buffer class]]) {
            _used = _used ?: [NSMutableArray array];
            [_used addObject:(BroadcomV3D71Buffer *)resource];
        }
    }
}

- (void)useResources:(const id<MTLResource> __unsafe_unretained[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useResource:resources[i] usage:usage];
    }
}

- (void)useHeap:(id<MTLHeap>)heap
{
    if (heap != nil) {
        [_kept addObject:heap];
    }
}

- (void)useHeaps:(const id<MTLHeap> __unsafe_unretained[])heaps count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useHeap:heaps[i]];
    }
}

- (void)updateFence:(id<MTLFence>)fence
{
}

- (void)waitForFence:(id<MTLFence>)fence
{
}

/// Which of its attributes a kernel's threads have: the first thread the one at the origin, and those past the region the last in it
- (void)setStageInRegion:(MTLRegion)region
{
    _fetching.region[0] = (uint32_t)region.origin.x;
    _fetching.region[1] = (uint32_t)region.origin.y;
    _fetching.region[2] = (uint32_t)region.size.width;
    _fetching.region[3] = (uint32_t)region.size.height;
    _fetching.deep[0] = (uint32_t)region.origin.z;
    _fetching.deep[1] = (uint32_t)region.size.depth;
    _region = nil;
}

- (void)setStageInRegionWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    _region = buffer;
    _regionOffset = offset;
    if (buffer != nil) {
        [_kept addObject:buffer];
    }
}

- (void)leftOut:(NSString *)why
{
    [self leftOut:why code:[why containsString:@"no memory"] ? MTLCommandBufferErrorOutOfMemory : MTLCommandBufferErrorInvalidResource];
}

- (void)leftOut:(NSString *)why code:(MTLCommandBufferError)code
{
    NSString *const what = [NSString stringWithFormat:@"%@ is left out: %@", _what ?: @"a dispatch", why];
    [_buffer ?: _ranIn lacks:what code:code];
    [_device say:what];
}

/// A grid of threads in threadgroups: how many there are of these, and on which sides some of their threads are beyond the grid
static MTLSize groupsOf(MTLSize grid, MTLSize size, uint8_t *bounded)
{
    const MTLSize groups = MTLSizeMake((grid.width + size.width - 1) / size.width, (grid.height + size.height - 1) / size.height,
                                       (grid.depth + size.depth - 1) / size.depth);
    *bounded = BroadcomV3D71Cut(grid, groups, size);
    return groups;
}

/// The buffers that a kernel writes by addresses which it finds in those that are bound. Where only the kernel can tell, those of the residency sets
/// whose new contents others see too, a surface's for one: that they are told once too often costs a copy, and not to be told is an old picture.
static NSArray<BroadcomV3D71Buffer *> *reached(BroadcomV3D71Device *device, const struct v3dc_reach *puts, const struct Argument *arguments,
                                               BroadcomV3D71CommandBuffer *commands)
{
    NSMutableArray<BroadcomV3D71Buffer *> *all = nil;
    BOOL unseen = puts->all;
    for (uint32_t i = 0; i < puts->count; i++) {
        const struct Argument *a = &arguments[puts->at[i].buffer];
        const uint32_t offset = puts->at[i].offset;
        uint32_t address = 0;
        if (a->bound && a->bytes != NULL && a->length >= sizeof(address) && offset <= a->length - sizeof(address)) {
            memcpy(&address, a->bytes + offset, sizeof(address));
        }
        NSArray *found = [device.addresses buffersAt:address];
        unseen |= found == nil && address != 0;
        all = all ?: [NSMutableArray array];
        [all addObjectsFromArray:found ?: @[]];
    }
    NSArray<BroadcomV3D71Buffer *> *const named = unseen && commands.hasResidencySets ? commands.buffersOfSets : nil;
    if (named != nil) {
        all = all ?: [NSMutableArray array];
        [all addObjectsFromArray:named];
    }
    return all;
}

/// Before a job of the GPU: a surface's memory each time, as other programs may write it meanwhile
static void flushBuffer(BroadcomV3D71CommandBuffer *commands, BroadcomV3D71Buffer *buffer)
{
    if (buffer.iosurface != NULL) {
        [buffer.memory syncWritten:YES];
    } else {
        [commands flush:buffer.memory];
    }
}

- (void)dispatch:(MTLSize)groups threads:(MTLSize)size grid:(MTLSize)grid bounded:(uint8_t)bounded indirect:(id<MTLBuffer>)indirect
          offset:(NSUInteger)indirectOffset byThreads:(BOOL)byThreads
{
    if (_ended) {
        return;
    }
    BroadcomV3D71Job *job = [self jobOf:groups threads:size grid:grid bounded:bounded indirect:indirect offset:indirectOffset byThreads:byThreads stage:nil];
    if (job != nil && _late) {
        _failed = [job run];
    } else if (job != nil) {
        [_buffer addDispatch:job];
    }
}

/// One dispatch: its job, which makes the uniforms when it runs (an indirect dispatch's counts are known then). `byThreads`: the buffer has the
/// grid and the threadgroups' size, and not the count of threadgroups. `stage`: or nil, of the job of an object or a mesh function. Nil: it is left out
- (BroadcomV3D71Job *)jobOf:(MTLSize)groups threads:(MTLSize)size grid:(MTLSize)grid bounded:(uint8_t)bounded indirect:(id<MTLBuffer>)indirect
                     offset:(NSUInteger)indirectOffset byThreads:(BOOL)byThreads stage:(BroadcomV3D71MeshStage *)stage
{
    if (_pipeline == nil) {
        [self leftOut:@"no pipeline is set"];
        return nil;
    }
    NSString *why = byThreads ? nil : [_pipeline whyNotOfSize:size];
    if (why != nil) {
        [self leftOut:why];
        return nil;
    }
    BroadcomV3D71Dispatch *dispatch = [BroadcomV3D71Dispatch new];
    dispatch->device = _device;
    dispatch->pipeline = _pipeline;
    dispatch->size = size;
    dispatch->bounded = bounded;
    if (indirect == nil) {
        dispatch->counts[0] = (uint32_t)groups.width;
        dispatch->counts[1] = (uint32_t)groups.height;
        dispatch->counts[2] = (uint32_t)groups.depth;
    }
    memcpy(dispatch->lengths, _lengths, sizeof(_lengths));
    memcpy(dispatch->block, _block, sizeof(_block));
    memcpy(dispatch->arguments, _arguments, sizeof(_arguments));
    dispatch->table = _table;
    for (uint32_t i = 0; i < 31; i++) {
        dispatch->buffers[i] = _buffers[i];
    }
    if (byThreads) {
        dispatch->later = YES; // there is no program before the size of its threadgroups is known
    } else {
        why = [dispatch find];
        if (dispatch->program == nil || (why != nil && !dispatch->later)) {
            [self leftOut:why];
            return nil;
        }
        // what the job needs of the encoder's state, as it is now
        why = [dispatch fill];
        if (why != nil) {
            [self leftOut:why code:MTLCommandBufferErrorOutOfMemory];
            return nil;
        }
    }
    NSArray *kept = [self keptNow], *used = [_used copy];
    BroadcomV3D71Device *device = _device;
    __weak BroadcomV3D71CommandBuffer *commands = _buffer ?: _ranIn; // which has the job, or that of the list
    const struct Fetching set = _fetching;
    id<MTLBuffer> region = _region;
    const NSUInteger regionOffset = _regionOffset;
    BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * {
        BroadcomV3D71CommandBuffer *const running = commands;
        if (region != nil || indirect != nil || dispatch->later || stage.waits) {
            [running settles:NO]; // this job looks at what those before it wrote: a region, counts, argument buffers
        }
        struct Fetching fetching = set;
        if (region != nil) {
            MTLStageInRegionIndirectArguments now;
            if (![(id)region isKindOfClass:[BroadcomV3D71Buffer class]] || regionOffset + sizeof(now) > region.length) {
                return failure(MTLCommandBufferErrorInvalidResource, @"The buffer of an indirect region of attributes is too short.");
            }
            memcpy(&now, [(BroadcomV3D71Buffer *)region bytes] + regionOffset, sizeof(now));
            memcpy(fetching.region, now.stageInOrigin, 2 * sizeof(uint32_t));
            memcpy(fetching.region + 2, now.stageInSize, 2 * sizeof(uint32_t));
            fetching.deep[0] = now.stageInOrigin[2];
            fetching.deep[1] = now.stageInSize[2];
        }
        uint32_t counts[3] = {(uint32_t)groups.width, (uint32_t)groups.height, (uint32_t)groups.depth};
        MTLSize all = grid;
        if (byThreads) {
            MTLDispatchThreadsIndirectArguments now;
            if (![(id)indirect isKindOfClass:[BroadcomV3D71Buffer class]] || indirectOffset + sizeof(now) > indirect.length) {
                return failure(MTLCommandBufferErrorInvalidResource, @"The buffer of an indirect dispatch by threads is too short.");
            }
            memcpy(&now, [(BroadcomV3D71Buffer *)indirect bytes] + indirectOffset, sizeof(now));
            all = MTLSizeMake(now.threadsPerGrid[0], now.threadsPerGrid[1], now.threadsPerGrid[2]);
            if (all.width == 0 || all.height == 0 || all.depth == 0) {
                return nil; // nothing to do
            }
            const MTLSize each = MTLSizeMake(now.threadsPerThreadgroup[0], now.threadsPerThreadgroup[1], now.threadsPerThreadgroup[2]);
            NSString *why = [dispatch->pipeline whyNotOfSize:each];
            if (why != nil) {
                return failure(MTLCommandBufferErrorInvalidResource, [@"A dispatch is left out: " stringByAppendingString:why]);
            }
            const MTLSize many = groupsOf(all, each, &dispatch->bounded);
            dispatch->size = each;
            counts[0] = (uint32_t)many.width;
            counts[1] = (uint32_t)many.height;
            counts[2] = (uint32_t)many.depth;
        } else if (indirect != nil) {
            // the counts as the buffer has them now that the jobs before have run
            // (often a private buffer, which a kernel or a blit wrote)
            if (![(id)indirect isKindOfClass:[BroadcomV3D71Buffer class]] || indirectOffset + sizeof(counts) > indirect.length) {
                return failure(MTLCommandBufferErrorInvalidResource, @"An indirect dispatch's buffer is too short.");
            }
            memcpy(counts, [(BroadcomV3D71Buffer *)indirect bytes] + indirectOffset, sizeof(counts));
        }
        NSError *wrong = [stage count:counts];
        if (wrong != nil || counts[0] == 0 || counts[1] == 0 || counts[2] == 0) {
            return wrong; // or nothing to do
        }
        memcpy(dispatch->counts, counts, sizeof(counts));
        if (dispatch->later || byThreads || [dispatch tooManyPlacesFor:dispatch->program->kernel]) { // (-find says `later` anew, and in a while of the command buffer this runs again with another size)
            NSString *why = [dispatch find];
            if (why != nil) {
                return failure(MTLCommandBufferErrorInvalidResource, [@"A dispatch is left out: " stringByAppendingString:why]);
            }
            why = [dispatch fill]; // another program than before may need other buffers
            if (why != nil) {
                return failure(MTLCommandBufferErrorOutOfMemory, [@"A dispatch is left out: " stringByAppendingString:why]);
            }
        }
        BroadcomV3D71KernelProgram *program = dispatch->program;
        const struct v3dc_kernel *kernel = program->kernel;
        wrong = [stage takeMemoryFor:kernel counts:counts];
        if (wrong != nil) {
            return wrong;
        }
        const struct Argument *arguments = dispatch->arguments;
        const MTLSize size = dispatch->size;
        NSMutableArray<BroadcomV3D71Buffer *> *written = [NSMutableArray array];
        NSMutableArray<NSNumber *> *writtenSlots = [NSMutableArray array]; // where each is bound, for tools
        for (uint32_t i = 0; i < 31; i++) {
            if ((kernel->device_buffers & (1u << i)) != 0 && dispatch->buffers[i] != nil) {
                [written addObject:dispatch->buffers[i]];
                [writtenSlots addObject:@(i)];
            }
        }
        for (BroadcomV3D71Buffer *b in used) {
            if ([written indexOfObjectIdenticalTo:b] == NSNotFound) {
                [written addObject:b];
                [writtenSlots addObject:@(100 + written.count)]; // which is no place
            }
        }
        if (kernel->puts.count != 0 || dispatch->textures.count + dispatch->images.count + dispatch->rowed.count != 0) {
            [running settles:NO]; // it reads addresses out of buffers, or pixels that may be the program's own memory
        }
        // and what it writes by addresses that it finds, as they are now that the jobs before have run, whether the program names it or not
        NSMutableArray<BroadcomV3D71Buffer *> *unnamed = nil;
        for (BroadcomV3D71Buffer *b in reached(device, &kernel->puts, arguments, commands)) {
            if ([written indexOfObjectIdenticalTo:b] == NSNotFound) {
                [written addObject:b];
                [writtenSlots addObject:@(100 + written.count)];
                unnamed = unnamed ?: [NSMutableArray array];
                [unnamed addObject:b];
            }
        }
        for (BroadcomV3D71Texture *texture in dispatch->rowed) { // the buffers that they lie in, as any other that it writes
            BroadcomV3D71Buffer *b = (BroadcomV3D71Buffer *)texture.buffer;
            if (b != nil && [written indexOfObjectIdenticalTo:b] == NSNotFound) {
                [written addObject:b];
                [writtenSlots addObject:@(100 + written.count)];
                unnamed = unnamed ?: [NSMutableArray array];
                [unnamed addObject:b];
            }
        }
        const struct BroadcomV3D71Textures *found = &dispatch->found;
        NSArray<BroadcomV3D71Texture *> *images = dispatch->images, *both = BroadcomV3D71Joined(dispatch->textures, images, nil);
        const uint32_t perGroup = (uint32_t)(size.width * size.height * size.depth);
        // The memory for threadgroups' own: as many as have a place at once in the largest of the jobs that this dispatch becomes
        const double total = (double)counts[0] * counts[1] * counts[2];
        const uint32_t many[3] = {total > 65535 ? 32768 : (uint32_t)total, total > 65535 ? 2 : 1, 1};
        uint32_t cfg[7];
        const uint32_t places = BroadcomV3D71KernelDispatch(device, kernel, many, (uint32_t)program->code.gpuAddress, cfg);
        if (places == 0) {
            return failure(MTLCommandBufferErrorInternal, [NSString stringWithFormat:@"A dispatch of %@ that the GPU cannot count.", dispatch->pipeline.function.name]);
        }
        BroadcomV3D71Memory *shared = kernel->shared_bytes == 0 ? nil
            : [BroadcomV3D71Memory memoryForJobWithLength:(NSUInteger)kernel->shared_bytes * places device:device];
        shared.lostAfterJob = "threadgroups' own";
        // the textures as the GPU samples and writes them, made now that the jobs before have run
        NSMutableSet *remade = [NSMutableSet set];
        for (BroadcomV3D71Texture *texture in both) {
            if ([texture updateSampled]) {
                [remade addObject:texture];
            }
        }
        // the records first, each at a multiple of 32 bytes: one for each texture, then the samplers', then the uniforms
        const uint32_t samplerRecords = kernel->textures.mixed != 0 ? V3DC_ALL_SAMPLER_RECORDS : V3DC_SAMPLER_RECORDS;
        const NSUInteger recordsBytes = 32 * 32 + samplerRecords * 32;
        BroadcomV3D71Memory *uniforms = [BroadcomV3D71Memory memoryForJobWithLength:recordsBytes + kernel->program.uniform_count * 4 + 64 + (kernel->rows != 0 ? 128 : 0) device:device];
        uint8_t *recordBytes = uniforms.contents;
        BroadcomV3D71BeginPacking();
        for (uint32_t k = 0; uniforms != nil && k < 32; k++) {
            if (dispatch->sampled[k].address != 0) {
                BroadcomV3D71TextureRecord(&dispatch->sampled[k], (kernel->textures.compared & 1u << k) != 0, recordBytes + 32 * k);
            }
        }
        if (uniforms != nil && BroadcomV3D71Unpacked() != nil) {
            return failure(MTLCommandBufferErrorInternal, [NSString stringWithFormat:@"A dispatch of %@ is left out: %@.", dispatch->pipeline.function.name, BroadcomV3D71Unpacked()]);
        }
        if (uniforms != nil) {
            memcpy(recordBytes + 32 * 32, dispatch->samplers, samplerRecords * 32);
        }
        BroadcomV3D71Memory *const log = kernel->prints ? running.lines : nil; // none, and nobody hears of it: as with Apple's GPUs
        if (uniforms == nil || (kernel->shared_bytes != 0 && shared == nil)) {
            return failure(MTLCommandBufferErrorOutOfMemory, @"There was no memory for a dispatch.");
        }
        const uint32_t threads[3] = {(uint32_t)size.width, (uint32_t)size.height, (uint32_t)size.depth};
        const uint32_t whole[3] = {(uint32_t)all.width, (uint32_t)all.height, (uint32_t)all.depth};
        uint32_t *words = (uint32_t *)(recordBytes + recordsBytes);
        const uint32_t records = (uint32_t)uniforms.gpuAddress;
        for (uint32_t i = 0; i < kernel->program.uniform_count; i++) {
            const struct v3dc_uniform u = kernel->program.uniforms[i];
            switch (u.kind) {
            case V3DC_CONSTANT: words[i] = u.value; break;
            case V3DC_PROGRAM_ADDRESS: words[i] = (uint32_t)program->code.gpuAddress + u.value; break;
            case V3DC_BUFFER_ADDRESS: words[i] = arguments[u.buffer < 31 ? u.buffer : 0].address + u.value; break;
            case V3DC_STORAGE_ADDRESS: words[i] = arguments[u.buffer < 31 ? u.buffer : 0].address + u.value; break;
            case V3DC_OPTIONAL_ADDRESS: words[i] = u.buffer < 31 && arguments[u.buffer].bound ? arguments[u.buffer].address + u.value : 0; break;
            case V3DC_STORAGE_BYTES: words[i] = arguments[u.buffer < 31 ? u.buffer : 0].length; break;
            case V3DC_GROUPS: words[i] = counts[u.buffer < 3 ? u.buffer : 0]; break;
            case V3DC_GROUP_FIRST: words[i] = 0; break; // each of its jobs has its own, below
            case V3DC_GROUP_SIZE: words[i] = threads[u.buffer < 3 ? u.buffer : 0]; break;
            case V3DC_SHARED_ADDRESS: words[i] = (uint32_t)shared.gpuAddress; break;
            case V3DC_SHARED_BYTES: words[i] = kernel->shared_bytes; break;
            case V3DC_MESH_ADDRESS: words[i] = stage != nil && u.buffer <= V3DC_MESH_SLOTS ? stage->draw->parts[u.buffer].address + u.value : 0; break;
            case V3DC_PARAMETER:
                // a region of no size has no end: 0 less 1 is the last place there can be
                words[i] = u.value < 3 ? whole[u.value]
                    : u.value == V3DC_LOG_WORD ? (uint32_t)log.gpuAddress
                    : u.value == V3DC_MESH_VIEW_WORD ? 0 // (draws of meshes for several views are refused)
                    : u.value == V3DC_MESH_VIEWS_WORD ? 1
                    : u.value == V3DC_LAST_Z_WORD ? fetching.deep[1] - 1
                    : u.value == V3DC_ORIGIN_Z_WORD ? fetching.deep[0]
                    : u.value >= V3DC_STRIDE_WORD ? fetching.strides[MIN(u.value - V3DC_STRIDE_WORD, 31u)]
                    : u.value >= V3DC_LAST_WORD ? fetching.region[2 + u.value - V3DC_LAST_WORD] - 1
                    : u.value >= V3DC_ORIGIN_WORD ? fetching.region[u.value - V3DC_ORIGIN_WORD] : 0;
                break;
            case V3DC_SPILL_ADDRESS: words[i] = (uint32_t)program->spill.gpuAddress; break;
            case V3DC_ROWS_ADDRESS: words[i] = dispatch->rows[u.buffer < 32 ? u.buffer : 0].address; break;
            case V3DC_ROWS_BYTES: words[i] = dispatch->rows[u.buffer < 32 ? u.buffer : 0].bytes; break;
            case V3DC_NOWHERE: words[i] = (records + (uint32_t)recordsBytes + kernel->program.uniform_count * 4 + 64 + 63) & ~63u; break;
            case V3DC_TEXTURE: case V3DC_IMAGE:
                // without a texture the GPU has one of its own, of nothing, as Mesa's write_tmu_p0() has it
                words[i] = u.buffer < 32 && dispatch->sampled[u.buffer].address != 0 ? (records + 32 * u.buffer) | u.value : u.value & 0xf;
                break;
            case V3DC_SAMPLER: {
                const uint32_t sampler = u.buffer < samplerRecords ? u.buffer : 0;
                words[i] = (records + 32 * 32 + 32 * sampler) | u.value | (dispatch->samplers[32 * sampler + 31] ? 2 : 0);
                break;
            }
            case V3DC_SAMPLER_LEVEL: {
                const float level = BroadcomV3D71LevelOf(found, u.buffer, u.value);
                memcpy(&words[i], &level, sizeof(level));
                break;
            }
            case V3DC_TEXTURE_STEP: {
                const float step = BroadcomV3D71StepOf(u.buffer < 32 ? found->textures[u.buffer] : nil, u.value);
                memcpy(&words[i], &step, sizeof(step));
                break;
            }
            case V3DC_TEXTURE_WIDTH: case V3DC_TEXTURE_HEIGHT: case V3DC_TEXTURE_DEPTH: case V3DC_TEXTURE_LAYERS: case V3DC_TEXTURE_LEVELS:
            case V3DC_TEXTURE_SAMPLES: {
                id<MTLTexture> t = u.buffer < 32 ? found->textures[u.buffer] : nil;
                words[i] = t == nil ? 0 : u.kind == V3DC_TEXTURE_WIDTH ? (uint32_t)t.width : u.kind == V3DC_TEXTURE_HEIGHT ? (uint32_t)t.height
                    : u.kind == V3DC_TEXTURE_DEPTH ? (uint32_t)t.depth : u.kind == V3DC_TEXTURE_LEVELS ? (uint32_t)t.mipmapLevelCount
                    : u.kind == V3DC_TEXTURE_SAMPLES ? (uint32_t)t.sampleCount : (uint32_t)(t.textureType == MTLTextureTypeCube ? 6 : t.arrayLength);
                break;
            }
            default:
                return failure(MTLCommandBufferErrorInternal, [NSString stringWithFormat:@"The program of %@ wants a uniform of a kind that is not "
                                                                                         @"written.", dispatch->pipeline.function.name]);
            }
        }
        const char *folder = BroadcomV3D71ListsFolder();
        const BOOL pretends = BroadcomV3D71Pretends(device), offline = device.connection == IO_OBJECT_NULL || device.info->interfaceVersion < 5;
        if (!pretends && !offline) {
            for (BroadcomV3D71Texture *texture in both) {
                [running flush:texture.sampledMemory];
            }
            // what the CPU wrote of memory of the program's own goes to the memory, and the CPU forgets what it has of it
            for (id object in kept) {
                if ([object isKindOfClass:[BroadcomV3D71Buffer class]]) {
                    flushBuffer(running, object);
                }
            }
            for (BroadcomV3D71Buffer *b in unnamed) {
                flushBuffer(running, b);
            }
            for (BroadcomV3D71Texture *texture in images) {
                [texture beginWriting];
            }
            for (BroadcomV3D71Texture *texture in dispatch->rowed) {
                if (texture.buffer == nil) {
                    [texture.memory syncWritten:YES]; // (a surface's)
                }
            }
        }
        // One job after the other, each of as many threadgroups as the GPU counts and does in a short time, so that other programs' jobs
        // come in between
        NSError *failed = nil;
        NSArray<BroadcomV3D71Texture *> *const marked = pretends || offline ? nil : [images ?: @[] arrayByAddingObjectsFromArray:dispatch->rowed ?: @[]];
        for (BroadcomV3D71Texture *texture in marked) {
            [texture writes:YES];
        }
        struct Parts parts = {.counts = {counts[0], counts[1], counts[2]}};
        uint64_t worked = 0; // nanoseconds of the GPU's own: what the dispatch waits for others is no fault of its own
        // By the job's own words (v3dc_kernel_dispatch()): so many threadgroups, 0 are 16, go together into so many sixteens and one, and each thread of a QPU takes one of these
        const uint32_t together = (cfg[3] >> 8 & 0xf) != 0 ? cfg[3] >> 8 & 0xf : 16, sixteens = (cfg[3] >> 12 & 0xff) + 1;
        const uint32_t holds = MAX(MIN(device.info->qpus, 64u) * MAX((uint32_t)kernel->threads, 1u) * together / sixteens, 1u) * perGroup; // (multiplied first: large threadgroups go together, and more of them than there is room for)
        BOOL ranSome = NO;
        for (uint32_t goal = goalOf(program); nextPart(&parts, atOnce(program, holds, !pretends && !offline, goal) / perGroup); goal = goalOf(program)) {
            if (worked > kLongestDispatch) {
                failed = failure(MTLCommandBufferErrorTimeout, [NSString stringWithFormat:@"A dispatch of %@ of %u x %u x %u threadgroups took "
                                                                @"longer than %llu s.", dispatch->pipeline.function.name, counts[0], counts[1], counts[2], kLongestDispatch / NSEC_PER_SEC]);
                break;
            }
            if (BroadcomV3D71KernelDispatch(device, kernel, parts.size, (uint32_t)program->code.gpuAddress, cfg) == 0) {
                failed = failure(MTLCommandBufferErrorInternal, [NSString stringWithFormat:@"A dispatch of %@ that the GPU cannot count.", dispatch->pipeline.function.name]);
                break;
            }
            for (uint32_t i = 0; i < kernel->program.uniform_count; i++) {
                const struct v3dc_uniform u = kernel->program.uniforms[i];
                if (u.kind == V3DC_GROUP_FIRST) {
                    words[i] = parts.first[u.buffer < 3 ? u.buffer : 0];
                }
            }
            cfg[6] = (uint32_t)uniforms.gpuAddress + (uint32_t)recordsBytes;

            // For tools: the job as a file that tools/gpu-linux.py runs ("compute" and the seven words, then the memory)
            if (folder != NULL) {
                NSMutableString *text = [NSMutableString stringWithFormat:@"0 0 0 0\ncompute %x %x %x %x %x %x %x\n", cfg[0], cfg[1], cfg[2], cfg[3],
                                                                          cfg[4], cfg[5], cfg[6]];
                void (^piece)(uint64_t, const uint8_t *, NSUInteger) = ^(uint64_t address, const uint8_t *bytes, NSUInteger count) {
                    [text appendFormat:@"span %llx %lx\n@%llx ", address, (unsigned long)count, address];
                    for (NSUInteger k = 0; k < count; k++) {
                        [text appendFormat:@"%02x", bytes[k]];
                    }
                    [text appendString:@"\n"];
                };
                piece(program->code.gpuAddress, program->code.contents, program->code.length);
                piece(uniforms.gpuAddress, uniforms.contents, uniforms.length);
                if (log != nil) {
                    [text appendFormat:@"span %llx %lx\n@%llx ", log.gpuAddress, (unsigned long)log.length, log.gpuAddress];
                    for (NSUInteger k = 0; k < sizeof(struct v3dc_log); k++) {
                        [text appendFormat:@"%02x", ((const uint8_t *)log.contents)[k]];
                    }
                    [text appendFormat:@"\nstored log %llx %lx %lx 1 0\n", log.gpuAddress, (unsigned long)log.length, (unsigned long)log.length];
                }
                if (shared != nil) {
                    [text appendFormat:@"span %llx %lx\n%@", shared.gpuAddress, (unsigned long)shared.length, BroadcomV3D71LostNote(shared)];
                }
                if (program->spill != nil) {
                    [text appendFormat:@"span %llx %lx\n%@", program->spill.gpuAddress, (unsigned long)program->spill.length, BroadcomV3D71LostNote(program->spill)];
                }
                NSMutableSet *drawn = [NSMutableSet set]; // the memory of samples that passes before this one drew: as in a render job's file
                for (BroadcomV3D71Texture *texture in both) {
                    if (texture.sampledInPlace && texture.sampleCount > 1 && ![drawn containsObject:texture.memory]) {
                        [drawn addObject:texture.memory];
                        [text appendFormat:@"span %llx %lx\n", texture.memory.gpuAddress, (unsigned long)texture.memory.length];
                    }
                }
                [stage writeInto:text];
                if (dispatch->zeros != nil) { // (memory without bytes is zeros to the tools)
                    [text appendFormat:@"span %llx %lx\n", dispatch->zeros.gpuAddress, (unsigned long)dispatch->zeros.length];
                }
                for (id object in kept) {
                    if ([object isKindOfClass:[BroadcomV3D71Buffer class]]) {
                        BroadcomV3D71Buffer *b = object;
                        piece(b.gpuAddress, b.bytes, b.length);
                    } else if ([object isKindOfClass:[BroadcomV3D71Memory class]] && ![drawn containsObject:object]) {
                        BroadcomV3D71Memory *m = object;
                        piece(m.gpuAddress, m.bytes, m.length);
                    }
                }
                for (BroadcomV3D71Texture *texture in both) {
                    BroadcomV3D71Memory *copy = texture.sampledMemory;
                    if (copy != nil && ![drawn containsObject:copy]) {
                        piece(copy.gpuAddress, copy.contents, copy.length);
                    }
                }
                // the copies made anew for this job, from what the textures hold (for tools/gpu-linux.py: from what jobs before drew
                // into them), and the textures over an IOSurface, as a render job's file has them
                for (BroadcomV3D71Texture *texture in remade) {
                    [text appendString:texture.sampledNote ?: @""];
                }
                for (BroadcomV3D71Texture *texture in both) {
                    struct BroadcomV3D71Picture picture;
                    if (texture.iosurface != NULL && [texture picture:&picture atLevel:0 slice:0 depthPlane:0]) {
                        [text appendFormat:@"surface %x %llx %lx\n", IOSurfaceGetID(texture.iosurface), picture.address,
                                           (unsigned long)MIN(picture.rowBytes * picture.height, texture.memory.length)];
                    }
                }
                for (BroadcomV3D71Texture *texture in images) {
                    BroadcomV3D71Memory *copy = texture.sampledMemory;
                    uint32_t before = 0; // it is image0 if no other has a lower number in the program, and so on. Those that are nowhere are last
                    for (uint32_t k = 0; k < 32 && found->textures[k] != texture; k++) {
                        before += found->textures[k] == nil ? 0 : [images indexOfObjectIdenticalTo:(BroadcomV3D71Texture *)found->textures[k]] != NSNotFound;
                    }
                    [text appendFormat:@"stored image%u %llx %lx %lx 1 0\n", before, copy.gpuAddress,
                                       (unsigned long)copy.length, (unsigned long)copy.length];
                }
                for (NSUInteger k = 0; k < written.count; k++) {
                    BroadcomV3D71Buffer *b = written[k];
                    [text appendFormat:@"stored buffer%lu %llx %lx %lx 1 0\n", writtenSlots[k].unsignedLongValue, b.gpuAddress,
                                       (unsigned long)b.length, (unsigned long)b.length];
                }
                [text appendFormat:@"# order %u\n# gpu 7.1.%u\n", BroadcomV3D71NextJobOrder(), device.info->patch];
                static _Atomic unsigned count;
                [text writeToFile:[NSString stringWithFormat:@"%s/compute-%03u.txt", folder, atomic_fetch_add(&count, 1)] atomically:YES
                         encoding:NSUTF8StringEncoding error:NULL];
            }
            if (pretends || offline) {
                continue;
            }
            const uint64_t ran = (uint64_t)parts.size[0] * parts.size[1] * parts.size[2] * perGroup;
            struct BroadcomV3D71Compute call = {.milliseconds = BroadcomV3D71Rank()};
            memcpy(call.cfg, cfg, sizeof(call.cfg));
            struct BroadcomV3D71DrawResult result = {0};
            const uint64_t callBegan = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            const kern_return_t called = BroadcomV3D71RunOnGPU(device, kBroadcomV3D71Compute, &call, sizeof(call), &result);
            const uint64_t callTook = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - callBegan;
            ranSome = YES;
            if (BroadcomV3D71PerfWanted() && called == KERN_SUCCESS) {
                BROADCOMV3D71_PACE(Measures);
                uint64_t bytes = 0;
                for (uint32_t i = 0; i < 31; i++) {
                    bytes += dispatch->buffers[i] != nil ? arguments[i].length : 0;
                }
                perfKernelRan(device, [NSString stringWithFormat:@"%@%s of %lu x %lu x %lu%s", dispatch->pipeline.function.name, dispatch->second ? "(known)" : "",
                                                                 (unsigned long)size.width, (unsigned long)size.height, (unsigned long)size.depth,
                                                                 dispatch->bounded != 0 ? ", cut" : ""], kernel, bytes, ran, result.renderMicroseconds, callTook);
            }
            if (called != KERN_SUCCESS) {
                failed = failure(called == (kern_return_t)kIOReturnOffline ? MTLCommandBufferErrorDeviceRemoved : MTLCommandBufferErrorInternal, // (the connection has ended)
                               [NSString stringWithFormat:@"The GPU's driver did not take a dispatch: 0x%x.", called]);
                break;
            }
            if (result.failed != kBroadcomV3D71DrawDone) {
                const MTLCommandBufferError code = result.result == (uint32_t)kIOReturnTimeout ? MTLCommandBufferErrorTimeout
                    : result.result == (uint32_t)kIOReturnVMError ? MTLCommandBufferErrorPageFault
                    : result.result == (uint32_t)kIOReturnNoMemory ? MTLCommandBufferErrorOutOfMemory : MTLCommandBufferErrorInternal; // (kIOReturnOffline too: as a drawing's in RenderPass.m)
                failed = failure(code, result.result == (uint32_t)kIOReturnOffline ? @"The GPU has not come back from a reset yet: this was discarded."
                    : [NSString stringWithFormat:@"The GPU failed at a dispatch of %@: 0x%x, address 0x%llx.", dispatch->pipeline.function.name, result.result, result.faultAddress]);
                if (code == MTLCommandBufferErrorTimeout) {
                    learnTooMany(program, ran);
                }
                break;
            }
            worked += result.renderMicroseconds != 0 ? result.renderMicroseconds * NSEC_PER_USEC : callTook; // (0: below)
            noteTurn(callBegan, callTook, result.renderMicroseconds);
            if (result.renderMicroseconds != 0 || pretends) { // 0: when it ended nobody knows (V3DGPU::lostEnds())
                learn(program, ran, result.renderMicroseconds, goal);
                [dispatch->known ran:ran microseconds:result.renderMicroseconds second:dispatch->second];
            }
        }
        // Once for all parts, also if one of them failed: nothing else of this buffer looks at what they write before they are through
        for (BroadcomV3D71Buffer *b in ranSome ? written : nil) {
            if (b.iosurface != NULL) {
                [b.memory syncWritten:YES]; // other programs are told next, and look at it
            } else {
                [running owesFlushOf:b.memory];
            }
            [b contentsChanged];
        }
        if (offline && !pretends) {
            return failure(MTLCommandBufferErrorInternal, device.connection == IO_OBJECT_NULL ? @"There is no GPU to compute with."
                                                                                              : @"The kext has no compute jobs: it is older than the plug-in.");
        }
        // what it printed, of a dispatch that failed too
        if (log != nil && !pretends) {
            [running tellLinesOf:program->code];
        }
        for (BroadcomV3D71Texture *texture in pretends ? @[] : dispatch->rowed) {
            if (texture.buffer == nil) {
                [texture.memory syncWritten:YES];
            }
            [texture rowsWritten];
        }
        // what the kernel wrote of textures, into their own pixels
        if (images.count != 0) {
            [running settles:YES]; // which the CPU writes
        }
        for (BroadcomV3D71Texture *texture in pretends ? @[] : images) {
            [texture.sampledMemory syncWritten:YES];
            [texture takeSampledBack];
        }
        for (BroadcomV3D71Texture *texture in marked) {
            [texture writes:NO];
        }
        return failed;
    }];
    job.resources = BroadcomV3D71Joined(kept, dispatch->kept, nil);
    if (stage != nil) {
        const struct v3dc_kernel *now = dispatch->program->kernel;
        stage->writes = dispatch->later || now->device_buffers != 0 || now->images != 0 || now->puts.count != 0 || now->puts.all || used.count != 0;
    }
    // (as the block says above: a region, counts, argument buffers; buffers whose addresses are in memory; and the copies of textures, which it makes itself)
    job.preparedFromMemory = stage.waits || region != nil || indirect != nil || dispatch->later || dispatch->program->kernel->puts.count != 0
        || dispatch->textures.count + dispatch->images.count + dispatch->rowed.count != 0;
    return job;
}

- (void)dispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)size
{
    [self dispatch:groups threads:size grid:MTLSizeMake(0, 0, 0) bounded:0 indirect:nil offset:0 byThreads:NO];
}

/// Threads of a grid that need not be a multiple of the threadgroup: the program leaves out those beyond it
- (void)dispatchThreads:(MTLSize)grid threadsPerThreadgroup:(MTLSize)size
{
    if (size.width == 0 || size.height == 0 || size.depth == 0) {
        [self dispatch:grid threads:size grid:grid bounded:0 indirect:nil offset:0 byThreads:NO]; // which says so
        return;
    }
    uint8_t bounded;
    const MTLSize groups = groupsOf(grid, size, &bounded);
    [self dispatch:groups threads:size grid:grid bounded:bounded indirect:nil offset:0 byThreads:NO];
}

- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset threadsPerThreadgroup:(MTLSize)size
{
    [self dispatch:MTLSizeMake(0, 0, 0) threads:size grid:MTLSizeMake(0, 0, 0) bounded:0 indirect:buffer offset:offset byThreads:NO];
}

/// Metal's private form by threads: the buffer has the grid, and the size of the threadgroups too (MTLDispatchThreadsIndirectArguments)
- (void)dispatchThreadsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (buffer == nil) {
        [self leftOut:@"it has no buffer with its size"];
        return;
    }
    [self dispatch:MTLSizeMake(0, 0, 0) threads:MTLSizeMake(0, 0, 0) grid:MTLSizeMake(0, 0, 0) bounded:0 indirect:buffer offset:offset byThreads:YES];
}

#pragma mark Lists of dispatches

/// What the program had set where the encoder runs a list. `kept`, beside it, holds the objects.
- (struct Set)set
{
    struct Set set = {.pipeline = _pipeline, .table = _table, .fetching = _fetching, .region = _region, .regionOffset = _regionOffset};
    memcpy(set.arguments, _arguments, sizeof(_arguments));
    memcpy((void *)set.buffers, (const void *)_buffers, sizeof(_buffers));
    memcpy(set.lengths, _lengths, sizeof(_lengths));
    return set;
}

/// `kept` has all objects of the set
- (void)takesUp:(const struct Set *)set keeping:(NSArray *)kept
{
    _kept = [NSMutableOrderedSet orderedSetWithArray:kept];
    for (uint32_t k = 0; k < 31; k++) {
        _held[k] = nil; // `kept` has what the encoder's places had
    }
    _pipeline = set->pipeline;
    _table = set->table;
    _fetching = set->fetching;
    _region = set->region;
    _regionOffset = set->regionOffset;
    memcpy(_arguments, set->arguments, sizeof(_arguments));
    memcpy((void *)_buffers, (const void *)set->buffers, sizeof(_buffers));
    memcpy(_lengths, set->lengths, sizeof(_lengths));
}

/// The buffers of a command, and none but these
- (void)takes:(uint32_t)count buffers:(const struct BroadcomV3D71ListedBuffer *)listed objects:(__unsafe_unretained id const *)objects
{
    memset(_arguments, 0, sizeof(_arguments));
    memset((void *)_buffers, 0, sizeof(_buffers));
    memset(_lengths, 0, sizeof(_lengths));
    memset(_fetching.strides, 0, sizeof(_fetching.strides));
    for (uint32_t k = 0; k < count; k++) {
        BroadcomV3D71Buffer *buffer = objects[k];
        if (buffer != nil) {
            [self setBuffer:buffer offset:listed[k].address - buffer.gpuAddress attributeStride:listed[k].stride atIndex:k];
        }
    }
}

- (BroadcomV3D71ComputeSet *)whatIsSet
{
    BroadcomV3D71ComputeSet *now = [BroadcomV3D71ComputeSet new];
    now->set = [self set];
    now->kept = [self keptNow];
    return now;
}

- (void)takesUp:(BroadcomV3D71ComputeSet *)then buffers:(const struct BroadcomV3D71ListedBuffer *)listed count:(uint32_t)count
        objects:(__unsafe_unretained id const *)objects
{
    static const struct Set nothing;
    _taken = then != nil ? then->kept : @[];
    [self takesUp:then != nil ? &then->set : &nothing keeping:_taken];
    if (listed != NULL) {
        [self takes:count buffers:listed objects:objects];
    }
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)list withRange:(NSRange)range
{
    [self runs:(BroadcomV3D71CommandList *)list range:range from:nil offset:0];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)list indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || offset > buffer.length || buffer.length - offset < sizeof(MTLIndirectCommandBufferExecutionRange)) {
        [self leftOut:@"a list of commands has its range in a buffer that is too short, or none"];
        return;
    }
    [self runs:(BroadcomV3D71CommandList *)list range:NSMakeRange(0, 0) from:(BroadcomV3D71Buffer *)buffer offset:offset];
}

/// A job that makes the dispatches of the list as it is when the job runs, by the same method as those that are encoded, and runs each of them
- (void)runs:(BroadcomV3D71CommandList *)list range:(NSRange)range from:(BroadcomV3D71Buffer *)from offset:(NSUInteger)offset
{
    if (_ended) {
        return;
    }
    if (![list isKindOfClass:[BroadcomV3D71CommandList class]] || !list.dispatches || ![list has:range]) {
        [self leftOut:![list isKindOfClass:[BroadcomV3D71CommandList class]] ? @"a list of commands is none of this device's"
                     : !list.dispatches ? @"a list of commands among dispatches is one of draws"
                                        : @"a list of commands has fewer than the encoder wants of it"];
        return;
    }
    __block struct Set set = [self set];
    NSArray *kept = [self keptNow];
    const BOOL unwritten = list.unwritten; // the program may put it into an argument buffer again, with success, before this one runs
    BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * { // which has the encoder, and that not the buffer any more: endEncoding
        NSRange now = range;
        if (from != nil) {
            MTLIndirectCommandBufferExecutionRange said;
            memcpy(&said, from.bytes + offset, sizeof(said)); // what a kernel wrote is there
            now = NSMakeRange(said.location, said.length);
        }
        if (unwritten || list.unwritten) {
            return failure(MTLCommandBufferErrorOutOfMemory, @"There was no memory for a list of commands that functions write, when it went into an argument buffer.");
        }
        BroadcomV3D71CommandList *commands = [list commandsNow:now];
        if (commands == nil) {
            return [list has:now] ? failure(MTLCommandBufferErrorOutOfMemory, @"There was no memory for a list of commands.")
                                  : failure(MTLCommandBufferErrorInvalidResource, @"A list of commands has fewer than a buffer wants of it.");
        }
        return [self run:commands count:now.length with:&set keeping:kept];
    }];
    job.resources = from != nil ? BroadcomV3D71Joined(kept, nil, from) : kept;
    [_buffer add:job orFailure:nil];
}

/// One after the other, so that a barrier among them is kept too. After one that failed the rest is not run, as with those that are encoded.
- (NSError *)run:(BroadcomV3D71CommandList *)list count:(NSUInteger)count with:(const struct Set *)set keeping:(NSArray *)kept
{
    MTLIndirectCommandBufferDescriptor *inherits = list.descriptor;
    const BOOL all = BroadcomV3D71ListsFolder() != NULL; // for tools: each is written, though there is no GPU to run it
    NSError *error = nil;
    const uint32_t block[2] = {_block[0], _block[1]};
    _late = YES;
    _ended = NO;
    for (NSUInteger i = 0; i < count && (error == nil || all); i++) {
        const struct BroadcomV3D71Listed *command = [list command:i];
        __unsafe_unretained id const *objects = [list objectsOf:i];
        if (command->kind == kListedNothing) {
            continue;
        }
        NSString *why = [list whyNot:i];
        if (why == nil && !inherits.inheritPipelineState && objects[kListedPipeline] == nil) {
            why = @"it has no pipeline in its list of commands, nor does that take the encoder's";
        }
        if (why != nil) {
            [self leftOut:why];
            continue;
        }
        [self takesUp:set keeping:kept];
        _pipeline = inherits.inheritPipelineState ? _pipeline : objects[kListedPipeline];
        const struct BroadcomV3D71ListedBuffer *buffers = BroadcomV3D71BuffersOf(command);
        const uint32_t *lengths = (const uint32_t *)(buffers + list.buffers);
        if (!inherits.inheritBuffers) {
            [self takes:list.buffers buffers:buffers objects:objects + kListedBuffers];
        }
        for (uint32_t k = 0; k < list.lengths; k++) {
            _lengths[k] = lengths[k] != 0 ? lengths[k] : _lengths[k];
        }
        if (command->size[0] != 0) {
            [self setStageInRegion:MTLRegionMake3D(command->origin[0], command->origin[1], command->origin[2], command->size[0], command->size[1], command->size[2])];
        }
        // Each command has an image block of its own size, as an Apple M4 has it: the encoder's is not handed down to it, whatever the list inherits. One that
        // set none, and whose kernel needs one, is refused with that reason, as a dispatch without a list is. The encoder's own is put back below.
        [self setImageblockWidth:command->block[0] height:command->block[1]];
        const MTLSize grid = MTLSizeMake(command->grid[0], command->grid[1], command->grid[2]), group = MTLSizeMake(command->group[0], command->group[1], command->group[2]);
        _failed = nil;
        if (command->kind == kListedThreads) {
            [self dispatchThreads:grid threadsPerThreadgroup:group];
        } else {
            [self dispatchThreadgroups:grid threadsPerThreadgroup:group];
        }
        error = error ?: _failed;
    }
    memcpy(_block, block, sizeof(_block));
    _ended = YES;
    _late = NO;
    _failed = nil;
    _kept = nil;
    return error;
}

#pragma mark If and while

// Metal's private calls for Metal Performance Shaders' graphs: a buffer decides which dispatches run, and how often. A command buffer's jobs run
// one after the other on the CPU's word, which looks at the buffer in between.

- (BroadcomV3D71Jump *)jumpBy:(id<MTLBuffer>)buffer offset:(NSUInteger)offset comparison:(NSUInteger)comparison reference:(uint32_t)reference
{
    BroadcomV3D71Jump *jump = [BroadcomV3D71Jump new];
    if ([(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]]) {
        jump->buffer = (BroadcomV3D71Buffer *)buffer;
        [_kept addObject:buffer];
    } else {
        [self leftOut:@"a condition has no buffer"];
        jump->target = NSNotFound; // no such jump is made
    }
    jump->offset = offset;
    jump->comparison = comparison;
    jump->reference = reference;
    return jump;
}

- (void)begin:(int)kind jump:(BroadcomV3D71Jump *)jump
{
    _blocks = reallocf(_blocks, (_blockCount + 1) * sizeof(*_blocks));
    _open = _open ?: [NSMutableArray array];
    [_open addObject:jump];
    _blocks[_blockCount++] = (struct Block){.kind = kind, .start = [_buffer nextJob]};
}

- (void)encodeStartIf:(id<MTLBuffer>)buffer offset:(NSUInteger)offset comparison:(NSUInteger)comparison referenceValue:(uint32_t)reference
{
    BroadcomV3D71Jump *jump = [self jumpBy:buffer offset:offset comparison:comparison reference:reference];
    jump->whenNot = YES;
    [self begin:kIf jump:jump];
    if (jump->buffer != nil) {
        [_buffer addJump:jump];
    }
}

- (void)encodeStartElse
{
    if (_blockCount == 0 || _blocks[_blockCount - 1].kind != kIf) {
        [self leftOut:@"an else without an if"];
        return;
    }
    BroadcomV3D71Jump *over = [BroadcomV3D71Jump new];
    [_buffer addJump:over];
    _open.lastObject->target = [_buffer nextJob];
    [_open replaceObjectAtIndex:_open.count - 1 withObject:over];
    _blocks[_blockCount - 1].kind = kElse;
}

- (BOOL)encodeEndIf
{
    if (_blockCount == 0 || _blocks[_blockCount - 1].kind > kElse) {
        [self leftOut:@"the end of an if that has not begun"];
        return NO;
    }
    [self endBlock];
    return YES;
}

- (void)encodeStartWhile:(id<MTLBuffer>)buffer offset:(NSUInteger)offset comparison:(NSUInteger)comparison referenceValue:(uint32_t)reference
{
    BroadcomV3D71Jump *jump = [self jumpBy:buffer offset:offset comparison:comparison reference:reference];
    jump->whenNot = YES;
    [self begin:kWhile jump:jump];
    if (jump->buffer != nil) {
        [_buffer addJump:jump];
    }
}

- (BOOL)encodeEndWhile
{
    if (_blockCount == 0 || _blocks[_blockCount - 1].kind != kWhile) {
        [self leftOut:@"the end of a while that has not begun"];
        return NO;
    }
    if (_open.lastObject->buffer != nil) { // (else nothing would end it)
        BroadcomV3D71Jump *back = [BroadcomV3D71Jump new];
        back->target = _blocks[_blockCount - 1].start;
        [_buffer addJump:back];
    }
    [self endBlock];
    return YES;
}

- (void)encodeStartDoWhile
{
    [self begin:kDoWhile jump:[BroadcomV3D71Jump new]];
}

- (BOOL)encodeEndDoWhile:(id<MTLBuffer>)buffer offset:(NSUInteger)offset comparison:(NSUInteger)comparison referenceValue:(uint32_t)reference
{
    if (_blockCount == 0 || _blocks[_blockCount - 1].kind != kDoWhile) {
        [self leftOut:@"the end of a do-while that has not begun"];
        return NO;
    }
    BroadcomV3D71Jump *back = [self jumpBy:buffer offset:offset comparison:comparison reference:reference];
    back->target = _blocks[_blockCount - 1].start;
    if (back->buffer != nil) {
        [_buffer addJump:back];
    }
    [self endBlock];
    return YES;
}

/// What is jumped over ends here
- (void)endBlock
{
    _open.lastObject->target = [_buffer nextJob];
    [_open removeLastObject];
    _blockCount--;
}

- (void)dealloc
{
    free(_blocks);
}

- (void)endEncoding
{
    BROADCOMV3D71_OWN_CALL;
    if (_blockCount != 0) {
        [self leftOut:@"an if or a while has no end"];
        while (_blockCount != 0) {
            [self endBlock];
        }
    }
    _ended = YES;
    _kept = nil;
    _bytes = nil;
    for (uint32_t i = 0; i < 31; i++) {
        _held[i] = nil;
    }
    for (NSUInteger i = 0; i < _texturesEnd; i++) {
        _heldTextures[i] = nil;
    }
    [super endEncoding];
    if (_buffer != nil) {
        _ranIn = _buffer;
        _buffer = nil; // which has the jobs, and one that runs a list has this encoder
    }
}

@end

#pragma clang diagnostic pop
