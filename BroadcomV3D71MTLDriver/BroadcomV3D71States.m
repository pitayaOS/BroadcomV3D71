// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71States.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71States.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71FunctionTables.h"
#import "BroadcomV3D71KnownDraws.h"
#include "BroadcomV3D71Covered.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71Pixels.h"
#import "BroadcomV3D71RenderPass.h"
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <time.h>

// For the numbers of V3D's attribute types and blending: Mesa's packers, as in BroadcomV3D71RenderPass.m
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "packets.h"
#pragma clang diagnostic pop

// Metal's base classes have the protocols' methods, which the compiler cannot know.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"

// V3D's wrap modes (V3D_WRAP_MODE_) and border colours (V3D_BORDER_COLOR_), which Mesa's header defines only where the commands are packed
enum { kWrapRepeat = 0, kWrapClamp = 1, kWrapMirror = 2, kWrapBorder = 3, kWrapMirrorOnce = 4 };
enum { kBorder0000 = 0, kBorder0001 = 1, kBorder1111 = 2, kBorderFollows = 7 };

/// What Metal's own descriptor has and its header does not: a border of any colour, four 32-bit words for red, green, blue and alpha, whole numbers for a texture of such, and the format
/// of the textures that the sampler is for. Apple's OpenGL sets all of it for a device that says YES to supportsCustomBorderColor.
@interface MTLSamplerDescriptor (WhatOpenGLSets)
- (NSUInteger)borderColorSPI;
- (uint32_t)customBorderColorValue_0;
- (uint32_t)customBorderColorValue_1;
- (uint32_t)customBorderColorValue_2;
- (uint32_t)customBorderColorValue_3;
- (MTLPixelFormat)pixelFormat;
@end
enum { kCustomBorder = 3 }; // of borderColorSPI; the public borderColor then answers 3 as well

struct BroadcomV3D71Sampling BroadcomV3D71SamplingOfBits(uint64_t bits, uint16_t bias)
{
    // 0 clamp to zero, which is a border of nothing; 1 clamp to edge; 2 repeat; 3 mirrored repeat
    static const uint8_t wraps[8] = {kWrapBorder, kWrapClamp, kWrapRepeat, kWrapMirror, kWrapClamp, kWrapClamp, kWrapClamp, kWrapClamp};
    static const uint8_t borders[4] = {kBorder0000, kBorder0001, kBorder1111, kBorder0000};
    const uint16_t least = (uint16_t)(bits >> 24), greatest = (uint16_t)(bits >> 40);
    // less, less or equal, greater, greater or equal, equal, not equal, always from 1 on, which is not the order of MTLCompareFunction
    static const uint8_t compares[16] = {0, MTLCompareFunctionLess, MTLCompareFunctionLessEqual, MTLCompareFunctionGreater, MTLCompareFunctionGreaterEqual,
                                         MTLCompareFunctionEqual, MTLCompareFunctionNotEqual, MTLCompareFunctionAlways}; // 8: none, or never
    _Float16 halves[3];
    memcpy(&halves[0], &least, 2);
    memcpy(&halves[1], &greatest, 2);
    memcpy(&halves[2], &bias, 2);
    return (struct BroadcomV3D71Sampling){
        .wrap = {wraps[bits & 7], wraps[bits >> 3 & 7], wraps[bits >> 6 & 7]},
        .magNearest = (bits >> 9 & 3) == 0,
        .minNearest = (bits >> 11 & 3) == 0,
        .mip = (uint8_t)MIN(bits >> 13 & 3, 2u),
        .pixels = (bits >> 15 & 1) != 0,
        .anisotropy = (uint8_t)((bits >> 20 & 15) + 1),
        .leastLevel = (float)halves[0],
        .greatestLevel = (float)halves[1],
        .border = borders[bits >> 56 & 3],
        .compare = compares[bits >> 16 & 15],
        .bias = (float)halves[2],
        .way = v3dc_own_way(bits),
    };
}

void BroadcomV3D71TakeNearest(struct BroadcomV3D71Sampling *sampling)
{
    sampling->minNearest = sampling->magNearest = YES;
    sampling->mip = MIN(sampling->mip, 1);
    sampling->anisotropy = 1;
    sampling->way = V3DC_WAY_MIX;
}

void BroadcomV3D71TakeFor(struct BroadcomV3D71Sampling *sampling, uint32_t record)
{
    if (record >= V3DC_NEAREST) {
        BroadcomV3D71TakeNearest(sampling);
    }
    if (record >= V3DC_TEXEL) {
        // The program names a pixel, of a level that it has worked out: what is left to the sampler is what a place outside gives
        sampling->mip = 1;
        sampling->leastLevel = 0;
        sampling->greatestLevel = 15;
        sampling->bias = 0;
        sampling->compare = 0;
    }
}

/// MTLSamplerMinMagFilterBicubic, which Metal's header does not have
enum { kBicubic = 2 };

static uint8_t wrapOf(MTLSamplerAddressMode mode)
{
    switch (mode) {
    case MTLSamplerAddressModeClampToEdge: return kWrapClamp;
    case MTLSamplerAddressModeMirrorClampToEdge: return kWrapMirrorOnce;
    case MTLSamplerAddressModeRepeat: return kWrapRepeat;
    case MTLSamplerAddressModeMirrorRepeat: return kWrapMirror;
    case MTLSamplerAddressModeClampToZero: return kWrapBorder;
    case MTLSamplerAddressModeClampToBorderColor: return kWrapBorder;
    }
    return kWrapClamp;
}

_Atomic(BOOL) BroadcomV3D71HasOtherSamplers;

@implementation BroadcomV3D71SamplerState {
    struct BroadcomV3D71Sampling _kept;
    BroadcomV3D71Device *_maker;
    uint32_t _number;
}

- (void)dealloc
{
    [_maker.numbers takeBack:_number];
}

/// The number that stands for the sampler in an argument buffer: BroadcomV3D71Arguments.h
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[_maker.numbers numberOf:self at:&_number]};
}

- (const struct BroadcomV3D71Sampling *)sampling
{
    return &_kept;
}

+ (void)load
{
    static const char *const names[] = {"MTLSamplerStateSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
}

- (instancetype)initWithDevice:(id<MTLDevice>)device samplerDescriptor:(MTLSamplerDescriptor *)descriptor
{
    self = [super initWithDevice:device samplerDescriptor:descriptor];
    if (self != nil) {
        _descriptor = [descriptor copy];
        _maker = (BroadcomV3D71Device *)device;
        // The GPU has one border for all three sides, and so have Apple's: an M4 gives the descriptor's colour past a side that is to be "zero", too.
        // (Metal's checks forbid both kinds of side in one sampler. A colour that nobody set is transparent black.)
        _kept = (struct BroadcomV3D71Sampling){
            .wrap = {wrapOf(descriptor.sAddressMode), wrapOf(descriptor.tAddressMode), wrapOf(descriptor.rAddressMode)},
            .minNearest = descriptor.minFilter == MTLSamplerMinMagFilterNearest,
            .magNearest = descriptor.magFilter == MTLSamplerMinMagFilterNearest,
            .mip = descriptor.mipFilter == MTLSamplerMipFilterLinear ? 2 : descriptor.mipFilter == MTLSamplerMipFilterNearest ? 1 : 0,
            .pixels = !descriptor.normalizedCoordinates,
            .anisotropy = (uint8_t)MIN(MAX(descriptor.maxAnisotropy, 1u), 16u),
            .leastLevel = descriptor.lodMinClamp,
            .greatestLevel = descriptor.lodMaxClamp,
            .border = descriptor.borderColor == MTLSamplerBorderColorTransparentBlack ? kBorder0000
                : descriptor.borderColor == MTLSamplerBorderColorOpaqueBlack ? kBorder0001 : kBorder1111,
            // Metal's compare functions are V3D's numbers; Never is "no compare" to Mesa, as to Metal
            .compare = (uint8_t)descriptor.compareFunction,
            .bias = [descriptor respondsToSelector:@selector(lodBias)] ? descriptor.lodBias : 0,
        };
        if ([descriptor respondsToSelector:@selector(borderColorSPI)] && descriptor.borderColorSPI == kCustomBorder) {
            const uint32_t asked[4] = {descriptor.customBorderColorValue_0, descriptor.customBorderColorValue_1, descriptor.customBorderColorValue_2, descriptor.customBorderColorValue_3};
            _kept.border = kBorderFollows;
            BroadcomV3D71BorderWords([descriptor respondsToSelector:@selector(pixelFormat)] ? descriptor.pixelFormat : MTLPixelFormatInvalid, asked, _kept.colour);
        }
        // Two things that the GPU has not, and a program made for the sampler does (compiler/mixing.c). The least or the greatest is not looked at
        // unless all three filters are linear, as Metal's header has it.
        const BOOL linear = descriptor.minFilter == MTLSamplerMinMagFilterLinear && descriptor.magFilter == MTLSamplerMinMagFilterLinear
            && descriptor.mipFilter == MTLSamplerMipFilterLinear;
        if (descriptor.minFilter == kBicubic || descriptor.magFilter == kBicubic) {
            _kept.way = V3DC_WAY_CUBIC;
        } else if (linear && [descriptor respondsToSelector:@selector(reductionMode)]) {
            _kept.way = descriptor.reductionMode == MTLSamplerReductionModeMinimum ? V3DC_WAY_LEAST
                : descriptor.reductionMode == MTLSamplerReductionModeMaximum ? V3DC_WAY_GREATEST : V3DC_WAY_MIX;
        }
        if (_kept.way != V3DC_WAY_MIX) {
            atomic_store_explicit(&BroadcomV3D71HasOtherSamplers, YES, memory_order_relaxed);
        }
    }
    return self;
}

@end

@implementation BroadcomV3D71DepthStencilState {
    struct BroadcomV3D71DepthStencil _tests;
    BroadcomV3D71Device *_maker;
    uint32_t _number;
}

- (void)dealloc
{
    [_maker.numbers takeBack:_number];
}

/// What stands for it in an argument buffer, for a function that writes lists of commands. (Metal's base class ends the program that asks.)
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[_maker.numbers numberOf:self at:&_number]};
}

+ (void)load
{
    static const char *const names[] = {"MTLDepthStencilStateSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
}

/// Metal's stencil operations are V3D's but for the first two, which are the other way round
static uint8_t stencilOp(MTLStencilOperation operation)
{
    return operation == MTLStencilOperationKeep ? 1 : operation == MTLStencilOperationZero ? 0 : (uint8_t)operation;
}

static struct BroadcomV3D71Stencil stencilOf(MTLStencilDescriptor *face)
{
    if (face == nil) { // no test, and nothing changes
        return (struct BroadcomV3D71Stencil){.function = MTLCompareFunctionAlways, .fails = 1, .depthFails = 1, .passes = 1, .readMask = 0xff};
    }
    return (struct BroadcomV3D71Stencil){
        .function = (uint8_t)face.stencilCompareFunction, .fails = stencilOp(face.stencilFailureOperation),
        .depthFails = stencilOp(face.depthFailureOperation), .passes = stencilOp(face.depthStencilPassOperation),
        .readMask = (uint8_t)face.readMask, .writeMask = (uint8_t)face.writeMask,
    };
}

static BOOL stencilDoesSomething(const struct BroadcomV3D71Stencil *face)
{
    return face->function != MTLCompareFunctionAlways || (face->writeMask != 0 && (face->fails != 1 || face->depthFails != 1 || face->passes != 1));
}

- (instancetype)initWithDevice:(id<MTLDevice>)device depthStencilDescriptor:(MTLDepthStencilDescriptor *)descriptor
{
    descriptor = [descriptor copy]; // to ask for its faces may give it some: what the program has stays equal to what it was
    self = [super initWithDevice:device depthStencilDescriptor:descriptor];
    if (self != nil) {
        _descriptor = descriptor;
        _maker = (BroadcomV3D71Device *)device;
        _tests.depthFunction = (uint8_t)descriptor.depthCompareFunction; // Never 0 ... Always 7, as V3D counts
        _tests.depthWrites = descriptor.isDepthWriteEnabled;
        _tests.front = stencilOf(descriptor.frontFaceStencil);
        _tests.back = stencilOf(descriptor.backFaceStencil);
        _tests.stencils = stencilDoesSomething(&_tests.front) || stencilDoesSomething(&_tests.back);
    }
    return self;
}

- (const struct BroadcomV3D71DepthStencil *)tests
{
    return &_tests;
}

@end

BroadcomV3D71Memory *BroadcomV3D71SpillMemory(NSMapTable<NSNumber *, BroadcomV3D71Memory *> *spills, uint32_t bytes, BroadcomV3D71Device *device)
{
    @synchronized(spills) {
        BroadcomV3D71Memory *memory = [spills objectForKey:@(bytes)];
        if (memory == nil) {
            // Which part is a thread's is by a number that the GPU makes of the processor's number times four and the thread's, also for a program of one
            // thread: so four parts a processor, as Mesa's v3d_get_compiled_shader() has it. (A quarter of that is too little, and would let the
            // program write over what lies behind: other pipelines' programs and jobs' lists.)
            memory = [BroadcomV3D71Memory memoryWithLength:(NSUInteger)bytes * 4 * MAX(device.info->qpus, 16u) device:device];
            if (memory != nil) {
                memory.lostAfterJob = "what threads put aside";
                [spills setObject:memory forKey:@(bytes)];
            }
        }
        return memory;
    }
}

enum { kStreams = 3 };

/// The streams of a pipeline's programs, in one piece of memory to free(). NULL: there is no memory
static const struct BroadcomV3D71Stream *streamsOf(const struct v3dc_pipeline *programs)
{
    const struct v3dc_program *all[kStreams] = {&programs->bin, &programs->vertex, &programs->fragment};
    size_t words = 0;
    for (int i = 0; i < kStreams; i++) {
        words += 5 * (size_t)all[i]->uniform_count;
    }
    struct BroadcomV3D71Stream *streams = malloc(kStreams * sizeof(*streams) + words * sizeof(uint32_t));
    if (streams == NULL) {
        return NULL;
    }
    uint32_t *next = (uint32_t *)(void *)(streams + kStreams);
    for (int i = 0; i < kStreams; i++) {
        const uint32_t count = all[i]->uniform_count;
        uint32_t *constants = next, *changing = next + count, *samplers = changing + count, *textures = samplers + count, *addresses = textures + count;
        next = addresses + count;
        struct BroadcomV3D71Stream *s = &streams[i];
        *s = (struct BroadcomV3D71Stream){.words = constants, .changing = changing, .samplers = samplers, .textures = textures, .addresses = addresses};
        uint64_t seen[4] = {0}, written[4] = {0}, sampling[4] = {0};
        for (uint32_t k = 0; k < count; k++) {
            const struct v3dc_uniform uniform = all[i]->uniforms[k];
            const uint64_t bit = 1ull << (uniform.buffer & 63);
            const uint32_t word = uniform.buffer >> 6;
            constants[k] = uniform.value;
            if (uniform.kind != V3DC_CONSTANT) {
                changing[s->changes++] = k;
            }
            switch (uniform.kind) {
            case V3DC_CONSTANT: case V3DC_PROGRAM_ADDRESS: case V3DC_SPILL_ADDRESS: case V3DC_BLEND_COLOUR: case V3DC_VIEWPORT_X_SCALE:
            case V3DC_VIEWPORT_Y_SCALE: case V3DC_VIEWPORT_Z_SCALE: case V3DC_VIEWPORT_Z_OFFSET:
                break;
            case V3DC_BUFFER_ADDRESS: case V3DC_STORAGE_ADDRESS: case V3DC_OPTIONAL_ADDRESS: case V3DC_STORAGE_BYTES:
                s->buffers |= uniform.buffer < 31 ? 1u << uniform.buffer : 0;
                addresses[s->addressCount++] = k;
                break;
            case V3DC_TEXTURE: case V3DC_SAMPLER: case V3DC_SAMPLER_LEVEL: case V3DC_TEXTURE_WIDTH: case V3DC_TEXTURE_HEIGHT: case V3DC_TEXTURE_DEPTH:
            case V3DC_TEXTURE_LAYERS: case V3DC_TEXTURE_LEVELS: case V3DC_TEXTURE_SAMPLES: case V3DC_TEXTURE_STEP: case V3DC_HANDED_STEP:
                s->buffers |= kBroadcomV3D71StreamTextures;
                break;
            default: // what the draw says of itself, and textures that it writes
                s->own = YES;
            }
            if (uniform.kind == V3DC_SAMPLER && (sampling[word] & bit) == 0) {
                sampling[word] |= bit;
                samplers[s->samplerCount++] = k;
            }
            uint64_t *all64 = uniform.kind == V3DC_TEXTURE ? seen : uniform.kind == V3DC_IMAGE ? written : NULL;
            if (all64 != NULL && (all64[word] & bit) == 0) {
                all64[word] |= bit;
                textures[s->textureCount++] = k;
            }
        }
    }
    return streams;
}

/// The programs of a pipeline in the GPU's memory, with what a draw needs of them
@interface BroadcomV3D71Programs : NSObject {
@public
    struct BroadcomV3D71Drawing drawing;
    BroadcomV3D71Memory *code, *aside; // `aside`: for values that do not fit in the GPU's registers
    NSMapTable<NSNumber *, BroadcomV3D71Memory *> *spills; // the pipeline's: BroadcomV3D71SpillMemory()
    BroadcomV3D71KnownDraws *known;    // drawing.known
    _Atomic BOOL placed;               // in the GPU's memory
}
@end

/// Whether it is asked which attachments a program reads in the tile. NO: one that reads there counts as reading all of them. For tests, and to compare
static BOOL knowsReads(void)
{
    static BOOL knows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        knows = BroadcomV3D71IsOn("V3DIDLEREADS", "v3didlereads=0");
    });
    return knows;
}

uint8_t BroadcomV3D71Touches(const struct v3dc_pipeline *programs)
{
    const struct v3dc_program *fragment = &programs->fragment;
    const uint32_t instructions = fragment->instructions - fragment->table_words;
    if ((BroadcomV3D71PixelsOf(fragment->code, instructions) & kBroadcomV3D71ReadsTile) == 0) {
        return (uint8_t)programs->render_targets;
    }
    return knowsReads() ? (uint8_t)(programs->render_targets | programs->targets_read | BroadcomV3D71TileReadsOf(fragment->code, instructions, fragment->uniforms, fragment->uniform_count)) : 0xff;
}

@implementation BroadcomV3D71Programs

/// Whether the programs are in the GPU's memory. If there was none for them before it is asked for again: a program that has used up the
/// GPU's addresses for a moment would get pipelines that never draw. That is a call of the kext for each draw as long as there is none, and no
/// more: what was compiled stays.
- (BOOL)inMemoryOf:(BroadcomV3D71Device *)device
{
    if (atomic_load_explicit(&placed, memory_order_acquire)) {
        return YES;
    }
    @synchronized(self) {
        if (!placed && ![self placeFor:device]) {
            [device say:[NSString stringWithFormat:@"no memory for the programs of %s and %s: what is drawn with them is left out until there is",
                                                   drawing.programs->vertex_name, drawing.programs->fragment_name]];
            return NO;
        }
        atomic_store_explicit(&placed, YES, memory_order_release);
        return YES;
    }
}

- (BOOL)placeFor:(BroadcomV3D71Device *)device
{
    // The programs go into memory that the GPU has, each with the word after it that the GPU reads ahead
    const struct v3dc_pipeline *programs = drawing.programs;
    const struct v3dc_program *all[3] = {&programs->fragment, &programs->vertex, &programs->bin};
    uint32_t at[3], bytes = 0;
    for (int i = 0; i < 3; i++) {
        at[i] = bytes;
        bytes += (all[i]->instructions + 1) * 8;
    }
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryWithLength:bytes device:device];
    if (memory == nil) {
        return NO;
    }
    for (int i = 0; i < 3; i++) {
        memcpy((uint8_t *)memory.contents + at[i], all[i]->code, all[i]->instructions * 8);
    }
    // A program that has more values at a time than the GPU has registers puts some aside, each thread in its own piece. (All three
    // that do so have pieces of the same size.)
    const uint32_t spill = MAX(MAX(programs->fragment.spill_bytes, programs->vertex.spill_bytes), programs->bin.spill_bytes);
    if (spill != 0 && aside == nil) {
        aside = BroadcomV3D71SpillMemory(spills, spill, device);
        if (aside == nil) {
            return NO;
        }
        drawing.spill = (uint32_t)aside.gpuAddress;
    }
    code = memory;
    drawing.fragmentCode = (uint32_t)code.gpuAddress + at[0];
    drawing.codeMemory = code;
    drawing.spillMemory = aside;
    drawing.vertexCode = (uint32_t)code.gpuAddress + at[1];
    drawing.binCode = (uint32_t)code.gpuAddress + at[2];
    drawing.pixels = BroadcomV3D71PixelsOf(programs->fragment.code, programs->fragment.instructions - programs->fragment.table_words);
    drawing.asksItsGroup = BroadcomV3D71AsksItsGroup(programs->fragment.code, programs->fragment.instructions - programs->fragment.table_words);
    drawing.touches = BroadcomV3D71Touches(programs);
    return YES;
}

- (void)dealloc
{
    BroadcomV3D71FreePrograms(drawing.programs);
    free((void *)drawing.streams);
}

@end

/// In the place of programs that were not to be had for a reason that may pass
@interface BroadcomV3D71NoProgramsYet : NSObject {
@public
    struct BroadcomV3D71Again again;
}
@end
@implementation BroadcomV3D71NoProgramsYet
@end

/// What a whole pipeline is made of, for one that has none yet: as its maker was given it
@interface BroadcomV3D71Unmade : NSObject {
@public
    struct BroadcomV3D71Again again;
    MTLRenderPipelineDescriptor *descriptor;
    MTLTileRenderPipelineDescriptor *tile;
    uint8_t places[8], corners;
    BOOL mapped, anyStart, pixels; // `mapped`: `places` counts
    BroadcomV3D71RenderPipelineState *made; // once it went well; what is above has gone then
}
@end
@implementation BroadcomV3D71Unmade
@end

enum {
    kLargeBitcode = 16384, // bytes of a fragment function from which on it is asked what decides its way
    kLargeFunction = 2048, // instructions of NIR from which on a function is compiled for the contents it is drawn with
    // The same for a vertex function, which is compiled twice: a large one of SwiftUI's, of 3438, takes nine seconds on a Pi in the
    // first window of every program that uses SwiftUI, and is 150 to 260 instructions for one content of its buffers
    kLargeVertexFunction = 2048,
    kMostContents = 512,   // sets of contents for which a pipeline has programs, before the older ones go
    kMostUsed = 32,        // kinds of contents by what of them the programs depend on
};

NSString *BroadcomV3D71WhyInNoPass(MTLRenderPipelineDescriptor *descriptor)
{
    if (!descriptor.isRasterizationEnabled) {
        return nil;
    }
    for (NSUInteger i = 0; i < 8; i++) {
        const MTLPixelFormat format = descriptor.colorAttachments[i].pixelFormat;
        if (format != MTLPixelFormatInvalid && !BroadcomV3D71DrawsInto(format)) {
            return [NSString stringWithFormat:@"its colour attachment %lu has pixel format %lu, which the GPU does not draw into", (unsigned long)i, (unsigned long)format];
        }
    }
    const MTLPixelFormat deep = descriptor.depthAttachmentPixelFormat, stencil = descriptor.stencilAttachmentPixelFormat;
    return deep == MTLPixelFormatDepth24Unorm_Stencil8 || stencil == MTLPixelFormatDepth24Unorm_Stencil8 || stencil == MTLPixelFormatX24_Stencil8
        ? @"its depth and stencil are of 24 and 8 bits, which the GPU does not draw into: Depth32Float_Stencil8 is what it has" : nil;
}

_Static_assert(sizeof(((struct BroadcomV3D71Drawing *)0)->attributes) / sizeof(((struct BroadcomV3D71Drawing *)0)->attributes[0]) == V3DC_PLACES,
               "a drawing has a place for each attribute that Metal can number");

@implementation BroadcomV3D71RenderPipelineState {
    struct BroadcomV3D71Drawing _kept; // without programs: what every draw with the pipeline needs
    struct BroadcomV3D71Drawing _unplaced; // the same, for a draw whose programs there is no memory for
    struct BroadcomV3D71PatchPipeline _patches; // `kind` 0: it is none for patches
    BroadcomV3D71Programs *_whole;      // the programs, if they do not depend on contents
    struct v3dc_keys _keys;
    BOOL _keyed;                        // they do: _keys says on which
    NSMutableDictionary<NSData *, id> *_byContents; // BroadcomV3D71Programs, NSNull for contents that do not compile, or BroadcomV3D71NoProgramsYet
    NSDictionary<NSData *, id> *_older;
    // Programs are found by what they depend on, and that is known when they are made: a function whose list has one item does not look at
    // the place of the second, where a buffer that draws share has another draw's bytes. So contents are looked up once for each of these,
    // the last one that programs were found with first, with zeros for what is not in it. (Contents that are the same in what some programs
    // depend on give the same programs: the compiler's way is the same for them.)
    struct BroadcomV3D71Used _used[kMostUsed];
    uint32_t _usedCount;
    BroadcomV3D71Device *_ours;
    uint32_t _number;                   // gpuResourceID; 0: nobody asked
    NSString *_names;
    struct BroadcomV3D71Targets _targets;
    _Atomic uint32_t _state;            // 0: not asked for yet
    BroadcomV3D71Linked *_vertexLinked, *_fragmentLinked;
    NSMapTable<NSNumber *, BroadcomV3D71Memory *> *_spills; // what its programs put values aside in
    NSString *_madeFrom;                // or nil: BroadcomV3D71Targets.madeFrom
    NSMutableDictionary<NSData *, BroadcomV3D71RenderPipelineState *> *_mapped; // for maps of attachments and for single draws: mappedBy:anyStart:corners:pixels:
    uint32_t _tileBytes;                // of its fragment function's own for each pixel of the tile
    MTLSize _tileThreads;               // of a tile that its descriptor wants, or 0
    NSUInteger _mostTileThreads;
    BOOL _threadsAreTiles;
    uint8_t _places[5];                 // `beyond`, if there are any
    BroadcomV3D71Unmade *_unmade;       // or nil: `atLast`
}

- (BroadcomV3D71RenderPipelineState *)atLast
{
    return __builtin_expect(_unmade == nil, YES) ? self : [self madeAnew];
}

- (BroadcomV3D71RenderPipelineState *)madeAnew __attribute__((objc_direct))
{
    BroadcomV3D71Unmade *const unmade = _unmade;
    @synchronized(unmade) { // a second encoder waits for the first one's
        if (unmade->made == nil && BroadcomV3D71TriesNow(&unmade->again)) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            BROADCOMV3D71_LOOKING(looking, unmade->descriptor.binaryArchives);
            BroadcomV3D71RenderPipelineState *const made = [[BroadcomV3D71RenderPipelineState alloc] initWithDevice:_ours pipelineStateDescriptor:unmade->descriptor meshes:_meshes
                places:unmade->mapped ? unmade->places : NULL anyStart:unmade->anyStart corners:unmade->corners pixels:unmade->pixels madeFrom:_madeFrom tile:unmade->tile];
            if (made == nil || made->_unmade != nil) {
                BroadcomV3D71TriesLater(&unmade->again, began); // (its maker has counted that)
            } else {
                unmade->made = made; // (or it is refused now, which stays so)
                unmade->descriptor = nil;
                unmade->tile = nil;
                if (made.refused == nil) {
                    BroadcomV3D71IsThere(&unmade->again, kBroadcomV3D71FailedPrograms);
                }
            }
        }
        return unmade->made ?: self;
    }
}

- (const uint8_t *)beyond
{
    return (_places[0] | _places[1] | _places[2] | _places[3] | _places[4]) != 0 ? _places : NULL;
}

/// The compiler does not know where the vertices come from: a place that a buffer of theirs has is not free, and there is no other then
- (void)takesBeyond:(const uint8_t *)beyond descriptor:(MTLRenderPipelineDescriptor *)descriptor __attribute__((objc_direct))
{
    if ((beyond[0] | beyond[1] | beyond[2] | beyond[3] | beyond[4]) == 0) {
        return;
    }
    memcpy(_places, beyond, sizeof(_places));
    for (NSUInteger i = 0; i < 31; i++) {
        MTLVertexAttributeDescriptor *attribute = descriptor.vertexDescriptor.attributes[i];
        for (int k = 0; k < 5 && attribute.format != MTLVertexFormatInvalid; k++) {
            if (_places[k] == attribute.bufferIndex + 1) {
                _placesClash = YES;
            }
        }
    }
}

- (const struct BroadcomV3D71Drawing *)drawing
{
    return _whole == nil ? &_kept : [_whole inMemoryOf:_ours] ? &_whole->drawing : &_unplaced;
}

- (uint32_t)state
{
    const uint32_t known = atomic_load_explicit(&_state, memory_order_relaxed);
    return known != 0 ? known : [self findState];
}

/// By all that putStateOf: takes of a pipeline. (Most programs have a hundred pipelines and three or four ways to blend.)
- (uint32_t)findState
{
    static NSMutableDictionary<NSData *, NSNumber *> *numbers;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    struct {
        __typeof__(_kept.targets) targets;
        uint32_t stencil, stencilValue;
        uint8_t samples, sampleMask, rasterizes, writesDepth;
    } all;
    memset(&all, 0, sizeof(all));
    memcpy(all.targets, _kept.targets, sizeof(all.targets));
    all.stencil = (uint32_t)_stencil;
    all.stencilValue = _stencilValue;
    all.samples = _kept.samples;
    all.sampleMask = _kept.sampleMask;
    all.rasterizes = _rasterizes;
    all.writesDepth = _whole != nil && _whole->drawing.programs->writes_z;
    NSData *name = [NSData dataWithBytes:&all length:sizeof(all)];
    os_unfair_lock_lock(&lock);
    numbers = numbers ?: [NSMutableDictionary new];
    NSNumber *number = numbers[name];
    if (number == nil) {
        number = @(numbers.count + 1);
        numbers[name] = number;
    }
    os_unfair_lock_unlock(&lock);
    atomic_store_explicit(&_state, number.unsignedIntValue, memory_order_relaxed);
    return number.unsignedIntValue;
}

- (const struct BroadcomV3D71PatchPipeline *)patches
{
    return _patches.kind != V3DC_PATCH_NONE ? &_patches : NULL;
}

- (BOOL)withoutVertices
{
    return _withoutPixels || _patches.kind != V3DC_PATCH_NONE || _meshes != nil || _of != kOfDraws;
}

/// What a pass has to have for its function's own data (MTLRenderPassDescriptor.imageblockSampleLength). The colours are not in it, which Apple's GPUs count: they have
/// render targets of their own here, whatever the pass says
- (NSUInteger)imageblockSampleLength
{
    return _whole != nil ? _whole->drawing.programs->tile_bytes : _tileBytes;
}

/// A pixel's colours as they are in the tile, and its function's own data
- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)dimensions
{
    NSUInteger bytes = self.imageblockSampleLength;
    for (NSUInteger i = 0; i < 8 && _of != kOfDraws; i++) {
        bytes += BroadcomV3D71BytesInTile(_descriptor.colorAttachments[i].pixelFormat);
    }
    return bytes * dimensions.width * dimensions.height;
}

enum { kMostTileThreads = 32 * 32 }; // Metal's largest tile
- (NSUInteger)maxTotalThreadsPerThreadgroup
{
    return _of == kOfDraws ? 0 : _mostTileThreads != 0 ? MIN(_mostTileThreads, (NSUInteger)kMostTileThreads) : kMostTileThreads;
}

- (BOOL)threadgroupSizeMatchesTileSize
{
    return _threadsAreTiles;
}

- (MTLSize)requiredThreadsPerTileThreadgroup
{
    return _tileThreads;
}

- (const struct v3dc_keys *)keys
{
    return _keyed ? &_keys : NULL;
}

/// The programs, not in the GPU's memory yet. nil: nothing is drawn with them, and if that can `never` be the log says why.
- (BroadcomV3D71Programs *)load:(const struct v3dc_pipeline *)programs never:(BOOL *)never
{
    *never = NO;
    BroadcomV3D71Device *ours = _ours;
    NSString *names = _names;
    BroadcomV3D71Programs *loaded = [BroadcomV3D71Programs new];
    loaded->drawing = _kept;
    loaded->spills = _spills;
    loaded->drawing.programs = programs; // from here on it frees them
    loaded->drawing.streams = streamsOf(programs);
    if (loaded->drawing.streams == NULL) {
        return nil;
    }
    MTLVertexDescriptor *vertices = _descriptor.vertexDescriptor;
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        const struct v3dc_attribute attribute = programs->attributes[i];
        if ((attribute.values != 0 || attribute.bin_values != 0) && !_kept.attributes[attribute.location].known) {
            const NSUInteger format = vertices.attributes[attribute.location].format;
            NSString *why = format == MTLVertexFormatInvalid
                ? [NSString stringWithFormat:@"its vertex function reads attribute %u, which its vertex descriptor does not describe", attribute.location]
                : [NSString stringWithFormat:@"attribute %u has no format that the GPU reads (%lu)", attribute.location, (unsigned long)format];
            [ours say:[NSString stringWithFormat:@"nothing is drawn with the pipeline of %@: %@", names, why]];
            _refused = _refused ?: why;
            *never = YES;
            return nil;
        }
        if (attribute.floats) { // the GPU makes floats of whole numbers, for a function that takes them so
            loaded->drawing.attributes[attribute.location].integer = NO;
        }
    }
    return loaded;
}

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

/// Whether known numbers are put into a program late, where all arithmetic is settled (V3DC_LATE). NO: as before that, early, and only into a function that fast arithmetic has not changed
static BOOL putsInLate(void)
{
    static BOOL late;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        late = BroadcomV3D71IsOn("V3DLATENUMBERS", "v3dlatenumbers=0");
    });
    return late;
}

/// Programs for known numbers beside these, which were made for any numbers with `targets`
- (void)watch:(BroadcomV3D71Programs *)programs targets:(const struct BroadcomV3D71Targets *)targets __attribute__((objc_direct))
{
    if (programs == nil || _of != kOfDraws || _meshes != nil || _patches.kind != V3DC_PATCH_NONE) {
        return;
    }
    const uint32_t given = programs->drawing.programs->render_targets;
    for (NSUInteger i = 0; i < 8; i++) { // (the sign and the digits of what is no number may be others in a program for known numbers: x * -1 has become -x)
        if ((given >> i & 1) != 0 && BroadcomV3D71FormatKeepsBits(_descriptor.colorAttachments[i].pixelFormat)) {
            return;
        }
    }
    const struct BroadcomV3D71Targets same = *targets; // (what it points to the pipeline holds)
    __weak BroadcomV3D71RenderPipelineState *weak = self;
    __weak BroadcomV3D71Programs *general = programs;
    // Programs for known numbers beside the general ones, of whose vertices' programs theirs are the same. They are its own, whatever it answers
    const BroadcomV3D71DrawingTaker taker = ^id(const struct v3dc_pipeline *made, const struct BroadcomV3D71Drawing **drawing) {
        BroadcomV3D71RenderPipelineState *of = weak;
        BroadcomV3D71Programs *others = general;
        if (of == nil || others == nil) {
            BroadcomV3D71FreePrograms(made);
            return nil;
        }
        BOOL never = NO;
        BroadcomV3D71Programs *loaded = [of load:made never:&never];
        if (loaded == nil || ![loaded inMemoryOf:of->_ours]) {
            return never ? NSNull.null : nil;
        }
        // If the numbers change before the job runs, the general program draws after all. So what is said of this one's pixels is what is true of that: this one may do less with them, but no more
        struct BroadcomV3D71Drawing *const its = &loaded->drawing;
        const struct BroadcomV3D71Drawing *const those = &others->drawing;
        if ((its->pixels & ~those->pixels) != 0 || (its->touches & ~those->touches) != 0 || (its->asksItsGroup && !those->asksItsGroup)) {
            return NSNull.null;
        }
        its->pixels = those->pixels;
        its->touches = those->touches;
        its->asksItsGroup = those->asksItsGroup;
        its->general = those->programs->fragment.instructions - those->programs->fragment.table_words;
        *drawing = its;
        return loaded;
    };
    programs->known = [BroadcomV3D71KnownDraws of:&programs->drawing device:_ours maker:^id(const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Drawing **drawing) {
        BroadcomV3D71RenderPipelineState *of = weak;
        BroadcomV3D71Programs *others = general;
        if (of == nil || others == nil) {
            return nil;
        }
        BOOL never = NO;
        const struct v3dc_pipeline *was = others->drawing.programs,
                                   *made = putsInLate() ? BroadcomV3D71CompileLate(of->_ours, of->_descriptor.vertexFunction, of->_descriptor.fragmentFunction, same, known, count, was->fragment_way, &never)
                                       : BroadcomV3D71CompileExactly(of->_ours, of->_descriptor.vertexFunction, of->_descriptor.fragmentFunction, same, known, count, &never);
        const BOOL right = made != NULL && (count == 0 ? sameProgram(&made->fragment, &was->fragment) : sameProgram(&made->vertex, &was->vertex) && sameProgram(&made->bin, &was->bin));
        if (!right || count == 0) {
            BroadcomV3D71FreePrograms(made);
            return right ? others : made != NULL || never ? NSNull.null : nil;
        }
        return taker(made, drawing);
    } taker:putsInLate() ? taker : nil];
    programs->drawing.known = programs->known;
}

/// Where each piece of the contents belongs. (They are as long as the keys say: whoever has them has looked)
- (void)pieces:(struct v3dc_known[V3DC_KEYS])pieces of:(NSData *)contents __attribute__((objc_direct))
{
    uint32_t at = 0;
    for (uint32_t i = 0; i < _keys.count; i++) {
        pieces[i] = (struct v3dc_known){.fragment = !_keys.keys[i].vertex, .buffer = _keys.keys[i].buffer, .offset = _keys.keys[i].offset,
                                        .bytes = (const uint8_t *)contents.bytes + at, .count = _keys.keys[i].bytes};
        at += _keys.keys[i].bytes;
    }
}

/// The contents with zeros for what `used` has not, `used` itself, and `rest`. (Without `used`, programs that depend on a place where they
/// found a zero would be taken for ones that do not look there.)
- (NSData *)nameOf:(NSData *)contents used:(const struct BroadcomV3D71Used *)used rest:(NSData *)rest
{
    struct v3dc_known pieces[V3DC_KEYS];
    [self pieces:pieces of:contents];
    NSMutableData *name = [NSMutableData dataWithCapacity:contents.length + sizeof(*used) + rest.length];
    name.length = contents.length;
    BroadcomV3D71Counting(name.mutableBytes, pieces, _keys.count, used);
    [name appendBytes:used length:sizeof(*used)];
    [name appendData:rest];
    return name;
}

/// Under _byContents' lock, as the next two
- (id)programsNamed:(NSData *)name
{
    id known = _byContents[name];
    if (known == nil && (known = _older[name]) != nil) {
        _byContents[name] = known;
    }
    return known;
}

/// These are looked at first from now on. (Programs whose place in the list another takes are not found any more: made again if need be.)
- (void)beginWith:(struct BroadcomV3D71Used)used
{
    uint32_t k = 0;
    while (k < _usedCount && memcmp(&_used[k], &used, sizeof(used)) != 0) {
        k++;
    }
    if (k == _usedCount) {
        if (_usedCount < kMostUsed) {
            _usedCount++;
        } else {
            k--;
        }
    }
    memmove(&_used[1], &_used[0], k * sizeof(used));
    _used[0] = used;
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide
{
    return [self drawingForContents:contents wide:wide points:NO];
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points
{
    return [self drawingForContents:contents wide:wide points:points images:nil];
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats
{
    return [self drawingForContents:contents wide:wide points:points images:formats layers:NO viewports:NO];
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports
{
    return [self drawingForContents:contents wide:wide points:points images:formats layers:layers viewports:viewports whole:NO stencilAlone:NO holder:NULL];
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports whole:(BOOL)whole stencilAlone:(BOOL)stencilAlone
                                                   holder:(__strong id *)holder
{
    return [self drawingForContents:contents wide:wide mixing:NULL points:points images:formats layers:layers viewports:viewports whole:whole near:NO
                       stencilAlone:stencilAlone holder:holder];
}

- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide mixing:(const struct v3dc_mixing *)mixing
                                                   points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports whole:(BOOL)whole near:(BOOL)near stencilAlone:(BOOL)stencilAlone
                                                   holder:(__strong id *)holder
{
    layers = layers && _of == kOfDraws; // a tile's function has them all, one after the other
    const BOOL mixes = mixing != NULL && (mixing[0].textures | mixing[1].textures | mixing[0].unset | mixing[1].unset) != 0;
    if (wide == 0 && !mixes && contents == nil && !points && formats == nil && !layers && !viewports && !whole && !near && !stencilAlone && !_keyed) {
        return self.drawing;
    }
    if (contents != nil) {
        uint32_t bytes = 0;
        for (uint32_t i = 0; i < _keys.count; i++) {
            bytes += _keys.keys[i].bytes;
        }
        if (contents.length != bytes) {
            return NULL;
        }
    }
    // What the programs are for beside the contents; without contents they are for any
    const struct {
        uint64_t wide;
        uint16_t points, any, layers, viewports, whole, stencilAlone, near, none; // (no gap, whose bytes could be anything)
    } other = {.wide = wide, .points = points, .any = contents == nil, .layers = layers, .viewports = viewports, .whole = whole, .stencilAlone = stencilAlone,
                 .near = near};
    NSMutableData *rest = [NSMutableData dataWithBytes:&other length:sizeof(other)];
    if (formats != nil) {
        [rest appendData:formats];
    }
    if (mixes) {
        [rest appendBytes:mixing length:2 * sizeof(*mixing)]; // (of another length than the formats, so the two are never taken for each other)
    }
    // one at a time: a second draw with the same contents waits for the first one's programs
    @synchronized(_byContents) {
        NSData *name = contents == nil ? rest : nil; // under which they are
        id known = contents == nil ? [self programsNamed:rest] : nil;
        for (uint32_t k = 0; contents != nil && known == nil && k < _usedCount; k++) {
            const struct BroadcomV3D71Used used = _used[k];
            name = [self nameOf:contents used:&used rest:rest];
            known = [self programsNamed:name];
            if (known != nil && k != 0) {
                [self beginWith:used];
            }
        }
        // Those that were not to be had: now, perhaps
        BroadcomV3D71NoProgramsYet *const missed = object_getClass(known) == BroadcomV3D71NoProgramsYet.class ? known : nil;
        if (missed != nil) {
            known = BroadcomV3D71TriesNow(&missed->again) ? nil : NSNull.null;
        }
        if (known == nil) {
            // Many sets of contents: those not drawn with since the last time that there were as many go. Not at once, since
            // another thread's draw may be with one: the ones of now stay as the older ones.
            if (_byContents.count >= kMostContents) {
                _older = [_byContents copy];
                [_byContents removeAllObjects];
            }
            struct v3dc_known pieces[V3DC_KEYS];
            if (contents != nil) {
                [self pieces:pieces of:contents];
            }
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            struct BroadcomV3D71Targets targets = _targets;
            targets.wideVertex = (uint32_t)(wide >> 32);
            targets.wideFragment = (uint32_t)wide;
            if (mixes) {
                targets.mixingVertex = mixing[0];
                targets.mixingFragment = mixing[1];
            }
            targets.points = points;
            targets.layers = layers;
            targets.viewports = viewports;
            targets.kinds.unorm8 = whole ? 0 : targets.kinds.unorm8;
            targets.stencilAlone = stencilAlone;
            targets.near = near;
            if (formats.length == sizeof(targets.imageFormats)) {
                memcpy(targets.imageFormats, formats.bytes, sizeof(targets.imageFormats));
            }
            BROADCOMV3D71_LOOKING(looking, _descriptor.binaryArchives);
            BOOL never = NO;
            const struct v3dc_pipeline *programs = BroadcomV3D71Compile(_ours, _descriptor.vertexFunction, _descriptor.fragmentFunction, targets, pieces,
                                                                        contents != nil ? _keys.count : 0, NULL, &never);
            if (programs == NULL && mixes && (mixing[0].must | mixing[1].must) != 0) {
                [_ours say:[NSString stringWithFormat:@"the pipeline of %@ has no programs for a sampler that takes the least or the greatest of the pixels, or a "
                                                      @"bicubic mix of them: nothing is drawn with it and such a sampler", _names]];
            } else if (programs == NULL && mixes) {
                [_ours say:[NSString stringWithFormat:@"the pipeline of %@ has no programs that mix the pixels of its textures of 32-bit floats: it is drawn "
                                                      @"with the nearest pixel of each, which is not what its samplers say", _names]];
            }
            struct BroadcomV3D71Used used = {0};
            memset(&used.fragment, 0xff, sizeof(used.fragment)); // contents that do not compile do not say on what of them that depends: on every word, as it is
            memset(&used.vertex, 0xff, sizeof(used.vertex));
            if (programs != NULL) {
                used = (struct BroadcomV3D71Used){.fragment = programs->fragment_used, .vertex = programs->vertex_used};
            }
            known = programs != NULL ? [self load:programs never:&never] : nil;
            if (contents == nil) {
                [self watch:known targets:&targets];
            }
            const BOOL there = known != nil;
            if (there && missed != nil) {
                BroadcomV3D71IsThere(&missed->again, kBroadcomV3D71FailedPrograms);
            } else if (!there && !never) {
                known = missed ?: [BroadcomV3D71NoProgramsYet new];
                BroadcomV3D71FailedForNow(&((BroadcomV3D71NoProgramsYet *)known)->again, kBroadcomV3D71FailedPrograms, began);
            }
            known = known ?: [NSNull null];
            if (contents != nil) {
                [self beginWith:used];
                _byContents[[self nameOf:contents used:&used rest:rest]] = known;
            }
            if (contents == nil || missed != nil) { // (they are found by the name that the lack of them had, too)
                _byContents[name] = known;
            }
            if (there) {
                [_ours note:[NSString stringWithFormat:@"the pipeline of %@ for contents %lu: %u instructions for fragments, %llu ms", _names,
                                                      (unsigned long)_byContents.count, programs->fragment.instructions - programs->fragment.table_words,
                                                      (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000]];
            }
        }
        // The caller gets a pointer into the object, which draws of other threads may push out of the table before it has read it: it lives
        // as long as the caller's autorelease pool
        if (known == [NSNull null] || object_getClass(known) == BroadcomV3D71NoProgramsYet.class) {
            return NULL;
        }
        if (![(BroadcomV3D71Programs *)known inMemoryOf:_ours]) {
            return &_unplaced;
        }
        if (holder != NULL) {
            *holder = known;
            return &((BroadcomV3D71Programs *)known)->drawing;
        }
        return &((__bridge BroadcomV3D71Programs *)CFAutorelease(CFBridgingRetain(known)))->drawing;
    }
}

+ (void)load
{
    static const char *const names[] = {"MTLRenderPipelineStateSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

/// What is not written of a pipeline says so in the log and answers nothing.
+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    static const char *const names[] = {"MTLRenderPipelineState", "MTLRenderPipelineStateSPI"};
    return BroadcomV3D71AnswerNothing(self, selector, names, 2) || [super resolveInstanceMethod:selector];
}

#pragma mark Functions called through a pointer (BroadcomV3D71FunctionTables.h)

- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function stage:(MTLRenderStages)stage
{
    return [BroadcomV3D71FunctionHandle of:function among:stage == MTLRenderStageVertex ? _vertexLinked : _fragmentLinked device:_ours];
}

- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name stage:(MTLRenderStages)stage
{
    return [BroadcomV3D71FunctionHandle named:name among:stage == MTLRenderStageVertex ? _vertexLinked : _fragmentLinked device:_ours];
}

- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)descriptor stage:(MTLRenderStages)stage
{
    return [BroadcomV3D71FunctionTable tableOf:descriptor.functionCount device:_ours];
}

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithAdditionalBinaryFunctions:(MTLRenderPipelineFunctionsDescriptor *)functions
                                                                            error:(NSError **)error
{
    if (!BroadcomV3D71HasFunctionTables() || _of != kOfDraws) {
        return BroadcomV3D71Lacks(_ours, @"functions called through a pointer", error);
    }
    if (!BroadcomV3D71AreVisible(_ours, functions.vertexAdditionalBinaryFunctions, error) || !BroadcomV3D71AreVisible(_ours, functions.fragmentAdditionalBinaryFunctions, error)) {
        return nil;
    }
    MTLRenderPipelineDescriptor *descriptor = [_descriptor copy];
    MTLLinkedFunctions *vertex = [_descriptor.vertexLinkedFunctions copy] ?: [MTLLinkedFunctions linkedFunctions],
                       *fragment = [_descriptor.fragmentLinkedFunctions copy] ?: [MTLLinkedFunctions linkedFunctions];
    vertex.binaryFunctions = [vertex.binaryFunctions ?: @[] arrayByAddingObjectsFromArray:functions.vertexAdditionalBinaryFunctions ?: @[]];
    fragment.binaryFunctions = [fragment.binaryFunctions ?: @[] arrayByAddingObjectsFromArray:functions.fragmentAdditionalBinaryFunctions ?: @[]];
    descriptor.vertexLinkedFunctions = vertex;
    descriptor.fragmentLinkedFunctions = fragment;
    return [_ours newRenderPipelineStateWithDescriptor:descriptor error:error];
}

// Metal's own forms of the same, which leave the error as it is

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithAdditionalBinaryFunctions:(NSArray *)vertex fragmentAdditionalBinaryFunctions:(NSArray *)fragment
                                                                            error:(NSError **)error
{
    return BroadcomV3D71Lacks(_ours, @"functions called through a pointer", error);
}

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithBinaryFunctions:(id)functions error:(NSError **)error
{
    return BroadcomV3D71Lacks(_ours, @"functions called through a pointer", error);
}

- (id<MTLRenderPipelineState>)newTileRenderPipelineStateWithAdditionalBinaryFunctions:(NSArray *)functions error:(NSError **)error
{
    return BroadcomV3D71Lacks(_ours, @"tile render pipelines", error);
}

- (void)dealloc
{
    [_ours.numbers takeBack:_number];
}

/// What stands for it in an argument buffer, for a function that writes lists of commands
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[_ours.numbers numberOf:self at:&_number]};
}

/// A list of commands may have it, or take it from the encoder. (One for patches may not: these are in no list.)
- (BOOL)supportIndirectCommandBuffers
{
    return self.descriptor.supportIndirectCommandBuffers && self.patches == NULL;
}

- (id)vertexDebugInstrumentationData
{
    return _meshes == nil ? BroadcomV3D71InstrumentationOf(_descriptor.vertexFunction) : nil;
}

- (id)meshDebugInstrumentationData
{
    return BroadcomV3D71InstrumentationOf(_meshes.mesh.function);
}

- (id)objectDebugInstrumentationData
{
    return BroadcomV3D71InstrumentationOf(_meshes.object.function);
}

// What the draws of meshes may have: 0 of a pipeline of another kind

- (NSUInteger)maxTotalThreadsPerObjectThreadgroup
{
    return _meshes.object.maxTotalThreadsPerThreadgroup;
}

- (NSUInteger)maxTotalThreadsPerMeshThreadgroup
{
    return _meshes.mesh.maxTotalThreadsPerThreadgroup;
}

- (NSUInteger)objectThreadExecutionWidth
{
    return _meshes.object.threadExecutionWidth;
}

- (NSUInteger)meshThreadExecutionWidth
{
    return _meshes.mesh.threadExecutionWidth;
}

- (NSUInteger)maxTotalThreadgroupsPerMeshGrid
{
    return _meshes.mostGroups;
}

- (MTLSize)requiredThreadsPerObjectThreadgroup
{
    return _meshes != nil ? _meshes.descriptor.requiredThreadsPerObjectThreadgroup : MTLSizeMake(0, 0, 0);
}

- (MTLSize)requiredThreadsPerMeshThreadgroup
{
    return _meshes != nil ? _meshes.descriptor.requiredThreadsPerMeshThreadgroup : MTLSizeMake(0, 0, 0);
}

- (id)fragmentDebugInstrumentationData
{
    return BroadcomV3D71InstrumentationOf(_descriptor.fragmentFunction);
}

/// A vertex format as the GPU reads attributes: Mesa's v3d_vertex_state_create(). NO: not one that it reads, or not written.
static BOOL attributeFormat(MTLVertexFormat format, uint8_t *type, uint8_t *count, BOOL *isSigned, BOOL *normalized, BOOL *integer)
{
    // each family of Metal's formats: its first number, how many sizes it has, and the size of the first
    static const struct {
        MTLVertexFormat first;
        uint8_t sizes, firstSize, type;
        BOOL isSigned, normalized;
    } families[] = {
        {MTLVertexFormatUChar2, 3, 2, ATTRIBUTE_BYTE, NO, NO},
        {MTLVertexFormatChar2, 3, 2, ATTRIBUTE_BYTE, YES, NO},
        {MTLVertexFormatUChar2Normalized, 3, 2, ATTRIBUTE_BYTE, NO, YES},
        {MTLVertexFormatChar2Normalized, 3, 2, ATTRIBUTE_BYTE, YES, YES},
        {MTLVertexFormatUShort2, 3, 2, ATTRIBUTE_SHORT, NO, NO},
        {MTLVertexFormatShort2, 3, 2, ATTRIBUTE_SHORT, YES, NO},
        {MTLVertexFormatUShort2Normalized, 3, 2, ATTRIBUTE_SHORT, NO, YES},
        {MTLVertexFormatShort2Normalized, 3, 2, ATTRIBUTE_SHORT, YES, YES},
        {MTLVertexFormatHalf2, 3, 2, ATTRIBUTE_HALF_FLOAT, NO, NO},
        {MTLVertexFormatFloat, 4, 1, ATTRIBUTE_FLOAT, NO, NO},
        {MTLVertexFormatInt, 4, 1, ATTRIBUTE_INT, YES, NO},
        {MTLVertexFormatUInt, 4, 1, ATTRIBUTE_INT, NO, NO},
        {MTLVertexFormatInt1010102Normalized, 1, 4, ATTRIBUTE_INT2_10_10_10, YES, YES},
        {MTLVertexFormatUInt1010102Normalized, 1, 4, ATTRIBUTE_INT2_10_10_10, NO, YES},
        {MTLVertexFormatUChar, 1, 1, ATTRIBUTE_BYTE, NO, NO},
        {MTLVertexFormatChar, 1, 1, ATTRIBUTE_BYTE, YES, NO},
        {MTLVertexFormatUCharNormalized, 1, 1, ATTRIBUTE_BYTE, NO, YES},
        {MTLVertexFormatCharNormalized, 1, 1, ATTRIBUTE_BYTE, YES, YES},
        {MTLVertexFormatUShort, 1, 1, ATTRIBUTE_SHORT, NO, NO},
        {MTLVertexFormatShort, 1, 1, ATTRIBUTE_SHORT, YES, NO},
        {MTLVertexFormatUShortNormalized, 1, 1, ATTRIBUTE_SHORT, NO, YES},
        {MTLVertexFormatShortNormalized, 1, 1, ATTRIBUTE_SHORT, YES, YES},
        {MTLVertexFormatHalf, 1, 1, ATTRIBUTE_HALF_FLOAT, NO, NO},
    };
    for (size_t i = 0; i < sizeof(families) / sizeof(families[0]); i++) {
        if (format >= families[i].first && format < families[i].first + families[i].sizes) {
            *type = families[i].type;
            *count = (uint8_t)(families[i].firstSize + (format - families[i].first));
            *isSigned = families[i].isSigned;
            *normalized = families[i].normalized;
            *integer = !families[i].normalized && families[i].type != ATTRIBUTE_FLOAT && families[i].type != ATTRIBUTE_HALF_FLOAT;
            return YES;
        }
    }
    return NO; // the BGRA bytes and the packed floats among them, which the vertex program unpacks
}

/// What the fragment program has to know of an attachment of this format, which it writes as attachment `i`: into `kinds`, and
/// whether it gives 32 bits a channel. NO for blends: the GPU's own blending does not work with the format.
static BOOL describeTarget(MTLPixelFormat format, NSUInteger i, struct v3dc_targets *kinds, uint8_t *wide, BOOL *integer)
{
    const uint8_t bit = (uint8_t)(1u << i);
    format = BroadcomV3D71WithAlpha(format);
    *integer = NO;
    switch (format) {
    case MTLPixelFormatA8Unorm:
        kinds->alpha |= bit;
        *wide |= bit;
        return YES;
    // 32-bit floats into the tile also for 8-bit targets: written as 16-bit ones, 0.1 becomes 25 where Apple's GPUs store 26.
    // The compiler makes 16-bit ones of them again where they are numbers of a texture as they come: the nearest half to k / 255 is k again.
    case MTLPixelFormatR8Unorm: case MTLPixelFormatRG8Unorm: case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm:
        kinds->unorm8 |= bit;
        *wide |= bit;
        return YES;
    case MTLPixelFormatB5G6R5Unorm: case MTLPixelFormatABGR4Unorm: case MTLPixelFormatA1BGR5Unorm: case MTLPixelFormatBGR5A1Unorm:
        *wide |= bit;
        return YES;
    case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatRG8Unorm_sRGB:
        kinds->curved |= bit;
        kinds->formats[i] = (uint16_t)format;
        *wide |= bit;
        return NO;
    case MTLPixelFormatR32Float: case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA32Float:
        *wide |= bit;
        return NO;
    case MTLPixelFormatR16Unorm: case MTLPixelFormatRG16Unorm: case MTLPixelFormatRGBA16Unorm:
        kinds->unorm16 |= bit;
        *wide |= bit;
        return NO;
    case MTLPixelFormatR16Snorm: case MTLPixelFormatRG16Snorm: case MTLPixelFormatRGBA16Snorm:
        kinds->snorm16 |= bit;
        *wide |= bit;
        return NO;
    case MTLPixelFormatR8Snorm: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRGBA8Snorm:
        kinds->snorm8 |= bit;
        *wide |= bit;
        return NO;
    case MTLPixelFormatR8Uint: case MTLPixelFormatRG8Uint: case MTLPixelFormatRGBA8Uint: case MTLPixelFormatR16Uint: case MTLPixelFormatRG16Uint:
    case MTLPixelFormatRGBA16Uint: case MTLPixelFormatR32Uint: case MTLPixelFormatRG32Uint: case MTLPixelFormatRGBA32Uint:
    case MTLPixelFormatR8Sint: case MTLPixelFormatRG8Sint: case MTLPixelFormatRGBA8Sint: case MTLPixelFormatR16Sint: case MTLPixelFormatRG16Sint:
    case MTLPixelFormatRGBA16Sint: case MTLPixelFormatR32Sint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA32Sint:
        *wide |= bit;
        *integer = YES;
        return NO;
    case MTLPixelFormatRGB10A2Uint: // the compiler keeps the numbers within the format
        kinds->formats[i] = (uint16_t)format;
        *wide |= bit;
        *integer = YES;
        return NO;
    case MTLPixelFormatRGB9E5Float:
        kinds->shared |= bit;
        *wide |= bit;
        return NO;
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved:
        kinds->planes |= bit;
        kinds->formats[i] = (uint16_t)format;
        *wide |= (uint8_t)(bit << V3DC_ALPHA_PLACE); // the alpha, which has 8 bits: see above
        return NO;
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB:
        kinds->unorm16 |= bit;
        *wide |= bit;
        kinds->planes |= bit;
        kinds->formats[i] = (uint16_t)format;
        return NO;
    case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB:
        kinds->planes |= bit;
        kinds->formats[i] = (uint16_t)format;
        return NO;
    default:
        return YES; // held as 16-bit floats
    }
}

/// A factor of alpha's blending for an attachment that is alpha alone, which the GPU has as red (v3dc_targets.alpha)
static MTLBlendFactor asRed(MTLBlendFactor factor)
{
    switch (factor) {
    case MTLBlendFactorSourceColor: return MTLBlendFactorSourceAlpha;
    case MTLBlendFactorOneMinusSourceColor: return MTLBlendFactorOneMinusSourceAlpha;
    case MTLBlendFactorDestinationAlpha: return MTLBlendFactorDestinationColor;
    case MTLBlendFactorOneMinusDestinationAlpha: return MTLBlendFactorOneMinusDestinationColor;
    case MTLBlendFactorBlendColor: return MTLBlendFactorBlendAlpha;
    case MTLBlendFactorOneMinusBlendColor: return MTLBlendFactorOneMinusBlendAlpha;
    case MTLBlendFactorSourceAlphaSaturated: return MTLBlendFactorOne;
    default: return factor;
    }
}

/// What is missing in a format reads as 1 for alpha; the tile has there what the last draw's function gave
static BOOL hasAlpha(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatR8Unorm: case MTLPixelFormatRG8Unorm: case MTLPixelFormatB5G6R5Unorm: case MTLPixelFormatRG11B10Float:
    case MTLPixelFormatR16Float: case MTLPixelFormatRG16Float:
        return NO;
    default:
        return BroadcomV3D71WithAlpha(format) == format;
    }
}

/// A factor for the GPU's blending where the attachment has no alpha
static MTLBlendFactor withAlphaOne(MTLBlendFactor factor, BOOL ofColour)
{
    switch (factor) {
    case MTLBlendFactorDestinationAlpha: return MTLBlendFactorOne;
    case MTLBlendFactorOneMinusDestinationAlpha: return MTLBlendFactorZero;
    case MTLBlendFactorSourceAlphaSaturated: return ofColour ? MTLBlendFactorZero : MTLBlendFactorOne;
    default: return factor;
    }
}

static BOOL ofSecondColour(MTLBlendFactor factor)
{
    return factor >= MTLBlendFactorSource1Color && factor <= MTLBlendFactorOneMinusSource1Alpha;
}

/// Metal's blend factor in V3D's number. 255: not one that the GPU has (those of a second colour from the fragment function).
static uint8_t blendFactor(MTLBlendFactor factor)
{
    switch (factor) {
    case MTLBlendFactorZero: return V3D_BLEND_FACTOR_ZERO;
    case MTLBlendFactorOne: return V3D_BLEND_FACTOR_ONE;
    case MTLBlendFactorSourceColor: return V3D_BLEND_FACTOR_SRC_COLOR;
    case MTLBlendFactorOneMinusSourceColor: return V3D_BLEND_FACTOR_INV_SRC_COLOR;
    case MTLBlendFactorSourceAlpha: return V3D_BLEND_FACTOR_SRC_ALPHA;
    case MTLBlendFactorOneMinusSourceAlpha: return V3D_BLEND_FACTOR_INV_SRC_ALPHA;
    case MTLBlendFactorDestinationColor: return V3D_BLEND_FACTOR_DST_COLOR;
    case MTLBlendFactorOneMinusDestinationColor: return V3D_BLEND_FACTOR_INV_DST_COLOR;
    case MTLBlendFactorDestinationAlpha: return V3D_BLEND_FACTOR_DST_ALPHA;
    case MTLBlendFactorOneMinusDestinationAlpha: return V3D_BLEND_FACTOR_INV_DST_ALPHA;
    case MTLBlendFactorSourceAlphaSaturated: return V3D_BLEND_FACTOR_SRC_ALPHA_SATURATE;
    case MTLBlendFactorBlendColor: return V3D_BLEND_FACTOR_CONST_COLOR;
    case MTLBlendFactorOneMinusBlendColor: return V3D_BLEND_FACTOR_INV_CONST_COLOR;
    case MTLBlendFactorBlendAlpha: return V3D_BLEND_FACTOR_CONST_ALPHA;
    case MTLBlendFactorOneMinusBlendAlpha: return V3D_BLEND_FACTOR_INV_CONST_ALPHA;
    default: return 255;
    }
}

static uint8_t blendMode(MTLBlendOperation operation)
{
    switch (operation) {
    case MTLBlendOperationAdd: return V3D_BLEND_MODE_ADD;
    case MTLBlendOperationSubtract: return V3D_BLEND_MODE_SUB;
    case MTLBlendOperationReverseSubtract: return V3D_BLEND_MODE_RSUB;
    case MTLBlendOperationMin: return V3D_BLEND_MODE_MIN;
    case MTLBlendOperationMax: return V3D_BLEND_MODE_MAX;
    default: return 255;
    }
}

/// A floating-point attachment, for which logic operations do nothing: it blends as without them
static BOOL holdsFloats(MTLPixelFormat format)
{
    switch (BroadcomV3D71WithAlpha(format)) {
    case MTLPixelFormatR16Float: case MTLPixelFormatRG16Float: case MTLPixelFormatRGBA16Float: case MTLPixelFormatR32Float: case MTLPixelFormatRG32Float:
    case MTLPixelFormatRGBA32Float: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float: case MTLPixelFormatBGRA10_XR:
    case MTLPixelFormatBGRA10_XR_sRGB: case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB:
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved:
        return YES;
    default:
        return NO;
    }
}

/// A pipeline of Apple's OpenGL, which says so of every pipeline that draws, and has only passes with pointCoordYFlipEnabled for them
static BOOL ofOpenGL(MTLRenderPipelineDescriptor *descriptor)
{
    return [descriptor respondsToSelector:@selector(openGLModeEnabled)] && descriptor.openGLModeEnabled;
}

/// The samples that a pipeline's draws may touch. (A part of them is the first so many: an M4 also mixes two neighbouring numbers, by pixel.)
static uint8_t sampleMaskOf(MTLRenderPipelineDescriptor *descriptor, NSUInteger samples)
{
    const uint8_t all = (uint8_t)((1u << samples) - 1);
    if (![descriptor respondsToSelector:@selector(sampleMask)] || ![descriptor respondsToSelector:@selector(sampleCoverage)]) {
        return all;
    }
    const float part = descriptor.sampleCoverage;
    const float count = part >= 1 || isnan(part) ? (float)samples : part <= 0 ? 0 : ceilf(part * (float)samples - 0.5f);
    const uint32_t covered = (1u << (uint32_t)count) - 1;
    const BOOL others = ofOpenGL(descriptor) && descriptor.sampleCoverageInvert;
    return (uint8_t)(descriptor.sampleMask & all & (others ? ~covered : covered));
}

/// The alpha test that Apple's OpenGL ES asks of a pipeline, as v3dc_options.alpha_test has it. One that everything passes is none.
/// (Of what else Metal's own descriptor has for OpenGL three settings change nothing on an Apple M4 either: isPointCoordLowerLeft; isTwoSideEnabled, with either side seen; and isDepthStencilWriteDisabled, which is said as a
/// help, and none is needed.)
static uint8_t alphaTestOf(MTLRenderPipelineDescriptor *descriptor)
{
    if (![descriptor respondsToSelector:@selector(isAlphaTestEnabled)] || ![descriptor respondsToSelector:@selector(alphaTestFunction)] || !descriptor.isAlphaTestEnabled
        || descriptor.alphaTestFunction >= MTLCompareFunctionAlways) {
        return 0;
    }
    return (uint8_t)(1 + descriptor.alphaTestFunction);
}

/// v3dc_options.clips_off. On an Apple M4 the mask counts for the functions of OpenGL ES, and changes nothing for one of Metal's: every distance that it gives cuts.
static uint8_t clipsOff(MTLRenderPipelineDescriptor *descriptor)
{
    return [descriptor respondsToSelector:@selector(clipDistanceEnableMask)] ? (uint8_t)~descriptor.clipDistanceEnableMask : 0;
}

static BOOL roundsPoints(MTLRenderPipelineDescriptor *descriptor)
{
    return [descriptor respondsToSelector:@selector(isPointSmoothEnabled)] && descriptor.isPointSmoothEnabled;
}

/// How a program reads an attribute itself. What it does not go by is 0, so that pipelines that differ in it alone have the same programs.
static struct v3dc_fetch fetchOf(MTLVertexAttributeDescriptor *attribute, MTLVertexBufferLayoutDescriptor *layout)
{
    const MTLVertexStepFunction step = layout.stepFunction;
    return (struct v3dc_fetch){
        .format = (uint32_t)attribute.format, .buffer = (uint32_t)attribute.bufferIndex, .offset = (uint32_t)attribute.offset,
        .stride = step == MTLVertexStepFunctionConstant ? 0 : layout.stride == MTLBufferLayoutStrideDynamic ? V3DC_STRIDE_LATER : (uint32_t)layout.stride,
        .step = (uint32_t)step, .rate = step == MTLVertexStepFunctionPerInstance ? (uint32_t)MIN(layout.stepRate, (NSUInteger)UINT32_MAX) : 0};
}

/// What a pipeline whose vertex function is one for patches says of them: for its draws, and for the compiler, whose programs fetch the pipeline's
/// attributes themselves. Nil, or why there is no such pipeline; `patches` is filled in any case. `buffers`: attributeBuffers
static NSString *patchesOf(BroadcomV3D71Device *device, MTLRenderPipelineDescriptor *descriptor, struct BroadcomV3D71PatchPipeline *patches, struct v3dc_patch *patch,
                           uint32_t *buffers)
{
    id<MTLFunction> function = descriptor.vertexFunction;
    NSInteger points = 0; // -1 and 0: the function does not say
    const MTLPatchType kind = BroadcomV3D71PatchType(device, function, &points);
    const NSUInteger largest = descriptor.maxTessellationFactor;
    const MTLTessellationPartitionMode partition = descriptor.tessellationPartitionMode;
    const MTLTessellationControlPointIndexType indices = descriptor.tessellationControlPointIndexType;
    *patches = (struct BroadcomV3D71PatchPipeline){
        .kind = (uint8_t)kind, .points = (uint8_t)(points > 0 ? MIN(points, 32) : 0), .partition = (uint8_t)partition,
        .largest = (uint8_t)MIN(largest, 64u), .step = (uint8_t)descriptor.tessellationFactorStepFunction,
        .indexBytes = indices == MTLTessellationControlPointIndexTypeUInt16 ? 2 : indices == MTLTessellationControlPointIndexTypeUInt32 ? 4 : 0,
        .counterclockwise = descriptor.tessellationOutputWindingOrder == MTLWindingCounterClockwise, .scales = descriptor.isTessellationFactorScaleEnabled};
    *patch = (struct v3dc_patch){.kind = patches->kind, .points = patches->points, .index_bytes = patches->indexBytes};
    if (kind != MTLPatchTypeTriangle && kind != MTLPatchTypeQuad) {
        return @"its patches are neither triangles nor quads";
    }
    if (points > 32) {
        return [NSString stringWithFormat:@"its patches have %ld control points, and there are 32 at most", (long)points];
    }
    // As Metal has it, which ends the program over an odd limit in the fractional modes, and over one between powers of two in that mode
    if (largest == 0 || largest > 64 || partition > MTLTessellationPartitionModeFractionalEven
        || (partition == MTLTessellationPartitionModePow2 && (largest & (largest - 1)) != 0)
        || (partition >= MTLTessellationPartitionModeFractionalOdd && largest % 2 != 0)) {
        return [NSString stringWithFormat:@"its largest tessellation factor is %lu, which is not one for its way to divide", (unsigned long)largest];
    }
    if (descriptor.tessellationFactorFormat != MTLTessellationFactorFormatHalf || patches->step > MTLTessellationFactorStepFunctionPerPatchAndPerInstance
        || indices > MTLTessellationControlPointIndexTypeUInt32) {
        return @"its tessellation factors or its indices of control points are of a kind that is not known";
    }
    MTLVertexDescriptor *vertices = descriptor.vertexDescriptor;
    for (NSUInteger i = 0; i < 31 && vertices != nil; i++) {
        MTLVertexAttributeDescriptor *attribute = vertices.attributes[i];
        if (attribute.format == MTLVertexFormatInvalid || attribute.bufferIndex >= 31) {
            continue;
        }
        MTLVertexBufferLayoutDescriptor *layout = vertices.layouts[attribute.bufferIndex];
        const MTLVertexStepFunction step = layout.stepFunction;
        if (step == MTLVertexStepFunctionPerVertex || step > MTLVertexStepFunctionPerPatchControlPoint) {
            continue; // Metal takes such a one if the function has no use for it; if it has, the compiler says that nobody describes it
        }
        if (step == MTLVertexStepFunctionPerInstance ? layout.stepRate == 0 : step != MTLVertexStepFunctionConstant && layout.stepRate != 1) {
            return [NSString stringWithFormat:@"its attribute %lu steps at a rate of %lu", (unsigned long)i, (unsigned long)layout.stepRate];
        }
        *buffers |= 1u << attribute.bufferIndex;
        patch->fetches[i] = fetchOf(attribute, layout);
    }
    return nil;
}

- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places
{
    return [self mappedBy:places pixels:NO];
}

- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places pixels:(BOOL)pixels
{
    return [self mappedBy:places anyStart:NO corners:0 pixels:pixels];
}

- (BroadcomV3D71RenderPipelineState *)startingAnywhere:(const uint8_t *)places
{
    return [self mappedBy:places anyStart:YES corners:0 pixels:NO];
}

- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places anyStart:(BOOL)anyStart corners:(uint8_t)corners pixels:(BOOL)pixels
{
    static const uint8_t same[8] = {0, 1, 2, 3, 4, 5, 6, 7};
    if (![_descriptor respondsToSelector:@selector(colorAttachmentMappingState)] || _descriptor.colorAttachmentMappingState != 1
        || (places != NULL && memcmp(places, same, sizeof(same)) == 0)) {
        places = NULL;
    }
    corners = corners != 0 ? corners : _corners;
    pixels = pixels && _of == kOfDraws; // (a function of tiles has no places)
    if (places == NULL && !anyStart && corners == _corners && !pixels) {
        return self.atLast;
    }
    NSMutableData *name = [NSMutableData dataWithBytes:places ?: same length:sizeof(same)];
    [name appendBytes:&anyStart length:sizeof(anyStart)];
    [name appendBytes:&corners length:sizeof(corners)];
    [name appendBytes:&pixels length:sizeof(pixels)];
    @synchronized(_descriptor) { // a second encoder waits for the first one's
        BroadcomV3D71RenderPipelineState *mapped = _mapped[name];
        if (mapped == nil) {
            _mapped = _mapped ?: [NSMutableDictionary dictionary];
            BROADCOMV3D71_LOOKING(looking, _descriptor.binaryArchives);
            // With a map its attachments are other ones, by which an archive that this pipeline was added to would not know the programs
            NSString *from = _madeFrom
                ?: (places != NULL ? BroadcomV3D71NameOfPipeline(_ours, _descriptor.vertexFunction, _descriptor.fragmentFunction, _targets) : nil);
            mapped = [[BroadcomV3D71RenderPipelineState alloc] initWithDevice:_ours pipelineStateDescriptor:_descriptor meshes:_meshes places:places anyStart:anyStart corners:corners
                                                                    pixels:pixels madeFrom:from tile:nil];
            _mapped[name] = mapped;
        }
        return mapped.atLast;
    }
}

- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLRenderPipelineDescriptor *)descriptor
{
    return [self initWithDevice:device pipelineStateDescriptor:descriptor meshes:nil];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLRenderPipelineDescriptor *)descriptor meshes:(BroadcomV3D71MeshPipeline *)meshes
{
    return [self initWithDevice:device pipelineStateDescriptor:descriptor meshes:meshes places:NULL anyStart:NO corners:0 pixels:NO madeFrom:nil tile:nil];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device tileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor drawn:(MTLRenderPipelineDescriptor *)drawn
{
    return [self initWithDevice:device pipelineStateDescriptor:drawn meshes:nil places:NULL anyStart:NO corners:0 pixels:NO madeFrom:nil tile:descriptor];
}

/// `places`: mappedBy:, or NULL. `anyStart`: startingAnywhere: `corners`: as there, 0: those of the primitives that the descriptor is for.
/// `pixels`: v3dc_options.pixels. `madeFrom`: BroadcomV3D71Targets.madeFrom. `tile`: that of a pipeline for tiles, or nil
- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLRenderPipelineDescriptor *)descriptor meshes:(BroadcomV3D71MeshPipeline *)meshes
                        places:(const uint8_t *)places anyStart:(BOOL)anyStart corners:(uint8_t)corners pixels:(BOOL)inPixels madeFrom:(NSString *)madeFrom
                          tile:(MTLTileRenderPipelineDescriptor *)tile
{
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    MTLRenderPipelineDescriptor *const given = descriptor;
    NSString *lacking = nil;
    uint8_t own[8];
    if (places != NULL) {
        MTLRenderPipelineDescriptor *moved = [descriptor copy];
        uint8_t taken = 0;
        for (NSUInteger i = 0; i < 8; i++) {
            moved.colorAttachments[i] = nil; // which is without a format
        }
        for (NSUInteger i = 0; i < 8; i++) {
            if (descriptor.colorAttachments[i].pixelFormat == MTLPixelFormatInvalid) {
                continue;
            }
            if ((taken & 1 << places[i]) != 0) {
                lacking = @"two of its colours go to one attachment";
            }
            taken |= 1 << places[i];
            moved.colorAttachments[places[i]] = descriptor.colorAttachments[i];
        }
        // what the fragment function gives beside these goes to an attachment that the pipeline has no format for
        for (NSUInteger i = 0; i < 8; i++) {
            const BOOL drawn = descriptor.colorAttachments[i].pixelFormat != MTLPixelFormatInvalid;
            own[i] = drawn ? places[i] : (uint8_t)MIN(__builtin_ctz(~(unsigned)taken), 7);
            taken |= 1 << own[i];
        }
        if (descriptor.isAlphaToCoverageEnabled && places[0] != 0) {
            lacking = @"the GPU makes the coverage from the alpha of the first attachment, and that is another colour's";
        }
        descriptor = moved;
    }
    self = [super initWithDevice:device pipelineStateDescriptor:descriptor];
    if (self == nil) {
        return nil;
    }
    _touches = 0xff;
    _byContents = [NSMutableDictionary dictionary];
    _spills = [NSMapTable strongToWeakObjectsMapTable];
    _madeFrom = [madeFrom copy];
    _descriptor = [descriptor copy];
    _meshes = meshes;
    if (tile != nil) {
        _of = tile.tileFunction.functionType == MTLFunctionTypeKernel ? kOfTileKernel : kOfTileFragments;
        _threadsAreTiles = tile.threadgroupSizeMatchesTileSize;
        _mostTileThreads = tile.maxTotalThreadsPerThreadgroup;
        _tileThreads = [tile respondsToSelector:@selector(requiredThreadsPerThreadgroup)] ? tile.requiredThreadsPerThreadgroup : (MTLSize){0, 0, 0};
    }
    BroadcomV3D71Device *ours = (BroadcomV3D71Device *)device;
    // functions that the pipeline's functions call by reference: with V3DFAILED they are kept for tools, whether the pipeline compiles or not
    NSMutableArray<id<MTLFunction>> *linked = [NSMutableArray array];
    for (MTLLinkedFunctions *l in @[descriptor.fragmentLinkedFunctions ?: [MTLLinkedFunctions new], descriptor.vertexLinkedFunctions ?: [MTLLinkedFunctions new]]) {
        [linked addObjectsFromArray:l.functions ?: @[]];
        [linked addObjectsFromArray:l.privateFunctions ?: @[]];
    }
    if (linked.count != 0) {
        BroadcomV3D71KeepFailed(descriptor.fragmentFunction, linked);
    }
    NSString *names = _of != kOfDraws ? [NSString stringWithFormat:@"the function %@ of tiles", descriptor.fragmentFunction.name]
                                      : [NSString stringWithFormat:@"%@ and %@", descriptor.vertexFunction.name, descriptor.fragmentFunction.name];

    // How the pixels go into each colour attachment
    uint8_t targets = 0, floats = 0;
    struct v3dc_targets kinds = {0};
    if (places != NULL) {
        kinds.moved = 1;
        memcpy(kinds.places, own, sizeof(kinds.places));
    }
    // Metal's private setting for OpenGL: 2 is Copy and 4 Noop, for which the GPU does what is needed
    const NSUInteger logic = [descriptor respondsToSelector:@selector(isLogicOperationEnabled)] && descriptor.isLogicOperationEnabled
        ? descriptor.logicOperation : NSNotFound;
    for (NSUInteger i = 0; i < 8; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *colour = descriptor.colorAttachments[i];
        const MTLPixelFormat format = colour.pixelFormat;
        if (format == MTLPixelFormatInvalid) {
            continue;
        }
        targets |= 1 << i;
        BOOL integer = NO;
        const BOOL gpuBlends = describeTarget(format, i, &kinds, &floats, &integer);
        __typeof__(_kept.targets[0]) *t = &_kept.targets[i];
        const BOOL logical = logic != NSNotFound && !holdsFloats(format);
        if (logical && (kinds.curved & 1 << i) != 0) {
            lacking = [NSString stringWithFormat:@"its attachment %lu has sRGB's curve on less than four channels, for which logic operations are not written", (unsigned long)i];
        }
        if (logical && logic != 2 && logic != 4) {
            kinds.logic = (uint8_t)logic;
            kinds.logical |= 1 << i;
            kinds.formats[i] = (uint16_t)BroadcomV3D71WithAlpha(format);
        }
        if (colour.blendingEnabled && !integer && !logical) {
            MTLBlendFactor factors[4] = {colour.sourceRGBBlendFactor, colour.destinationRGBBlendFactor, colour.sourceAlphaBlendFactor,
                                         colour.destinationAlphaBlendFactor};
            MTLBlendOperation operations[2] = {colour.rgbBlendOperation, colour.alphaBlendOperation};
            const BOOL second = ofSecondColour(factors[0]) || ofSecondColour(factors[1]) || ofSecondColour(factors[2]) || ofSecondColour(factors[3]);
            if (!gpuBlends || second) {
                // the fragment program reads the tile and blends itself: for the GPU nothing blends
                kinds.blended |= 1 << i;
                kinds.formats[i] = (uint16_t)BroadcomV3D71WithAlpha(format);
                kinds.blends[i] = (struct v3dc_blend){(uint8_t)operations[0], (uint8_t)factors[0], (uint8_t)factors[1],
                                                      (uint8_t)operations[1], (uint8_t)factors[2], (uint8_t)factors[3]};
            } else {
                if (format == MTLPixelFormatA8Unorm) {
                    factors[0] = asRed(factors[2]);
                    factors[1] = asRed(factors[3]);
                    operations[0] = operations[1];
                }
                for (int k = 0; k < 4 && !hasAlpha(format); k++) {
                    factors[k] = withAlphaOne(factors[k], k < 2);
                }
                t->blends = YES;
                t->colourSource = blendFactor(factors[0]);
                t->colourDestination = blendFactor(factors[1]);
                t->colourMode = blendMode(operations[0]);
                t->alphaSource = blendFactor(factors[2]);
                t->alphaDestination = blendFactor(factors[3]);
                t->alphaMode = blendMode(operations[1]);
                if (t->colourSource == 255 || t->colourDestination == 255 || t->colourMode == 255 || t->alphaSource == 255
                    || t->alphaDestination == 255 || t->alphaMode == 255) {
                    lacking = @"it blends with a factor or an operation that the GPU has not";
                }
            }
        }
        // alpha alone is red to the GPU
        MTLColorWriteMask mask = format != MTLPixelFormatA8Unorm ? colour.writeMask
            : colour.writeMask & MTLColorWriteMaskAlpha ? MTLColorWriteMaskAll : MTLColorWriteMaskNone;
        if (format == MTLPixelFormatRGB9E5Float) {
            // One word to the GPU: all of it is written or nothing, and the program puts back what is to stay. There is no alpha. (Apple's
            // GPUs take no mask of a part here, and Metal ends a program that has one.)
            const MTLColorWriteMask written = mask & (MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue);
            const MTLColorWriteMask channels[3] = {MTLColorWriteMaskRed, MTLColorWriteMaskGreen, MTLColorWriteMaskBlue};
            mask = written != 0 ? MTLColorWriteMaskAll : MTLColorWriteMaskNone;
            for (int c = 0; c < 3 && written != 0; c++) {
                if ((written & channels[c]) == 0) {
                    kinds.kept[c] |= 1 << i;
                    if ((kinds.blended & 1 << i) == 0) { // the colour as it is, over nothing: only to have the old one read
                        kinds.blended |= 1 << i;
                        kinds.formats[i] = (uint16_t)format;
                        kinds.blends[i] = (struct v3dc_blend){MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLBlendOperationAdd, MTLBlendFactorOne,
                                                              MTLBlendFactorZero};
                    }
                }
            }
        }
        t->unwritten = (uint8_t)((mask & MTLColorWriteMaskRed ? 0 : 1) | (mask & MTLColorWriteMaskGreen ? 0 : 2)
                                 | (mask & MTLColorWriteMaskBlue ? 0 : 4) | (mask & MTLColorWriteMaskAlpha ? 0 : 8));
        if (format == MTLPixelFormatBGR10_XR || format == MTLPixelFormatBGR10_XR_sRGB) {
            t->unwritten &= mask != 0 ? 7 : 0xf; // two bits that are nobody's, and always set on an M4
        }
        if (BroadcomV3D71WithAlpha(format) != format) {
            t->unwritten |= 8; // it stays 1, as the pass clears it, for a function that reads the pixel
        }
        if (logical && logic == 4) {
            t->unwritten = 0xf;
        }
    }
    // The alpha of a colour that has it apart is an attachment of its own to the GPU, which has it as red. It blends nothing by itself.
    for (NSUInteger i = 0; i < 8; i++) {
        if ((kinds.planes & 1 << i) == 0 || !BroadcomV3D71HasPlanes(kinds.formats[i])) {
            continue;
        }
        if (i >= V3DC_ALPHA_PLACE || (targets & 1 << (i + V3DC_ALPHA_PLACE)) != 0) {
            lacking = [NSString stringWithFormat:@"its attachment %lu has its alpha apart, for which the GPU has no attachment left", (unsigned long)i];
            continue;
        }
        _kept.targets[i + V3DC_ALPHA_PLACE].unwritten = (descriptor.colorAttachments[i].writeMask & MTLColorWriteMaskAlpha) != 0 ? 0 : 0xf;
    }
    _mostViews = (uint32_t)MIN(descriptor.maxVertexAmplificationCount, (NSUInteger)UINT32_MAX);
    const NSUInteger samples = MAX(descriptor.rasterSampleCount, (NSUInteger)1);
    _rasterizes = descriptor.rasterizationEnabled;
    _kept.samples = (uint8_t)(samples == 2 ? 4 : samples); // two of the program's are four of the GPU's
    _kept.alphaToCoverage = descriptor.isAlphaToCoverageEnabled;
    _kept.sampleMask = sampleMaskOf(descriptor, samples);
    if (meshes == nil) {
        const MTLFunctionType is = descriptor.vertexFunction.functionType;
        lacking = is == MTLFunctionTypeMesh || is == MTLFunctionTypeObject ? BroadcomV3D71Misplaced(descriptor.vertexFunction, MTLFunctionTypeVertex) : lacking;
    }
    if (samples == 2) {
        _kept.sampleMask |= (uint8_t)(_kept.sampleMask << 2);
    } else if (samples != 1 && samples != 4) {
        lacking = [NSString stringWithFormat:@"it draws %lu samples for a pixel, and the GPU 1, 2 or 4", (unsigned long)samples];
    }

    // Where the attributes are in the vertex buffers. Of a pipeline for patches the GPU has two others, which its draws make
    struct v3dc_patch patch = {0};
    NSInteger points = 0;
    if (meshes == nil && BroadcomV3D71PatchType(ours, descriptor.vertexFunction, &points) != MTLPatchTypeNone) {
        lacking = patchesOf(ours, descriptor, &_patches, &patch, &_attributeBuffers) ?: lacking;
        patch.any_start = anyStart;
        __typeof__(_kept.attributes[0]) *position = &_kept.attributes[V3DC_PATCH_POSITION], *record = &_kept.attributes[V3DC_PATCH_RECORD];
        position->known = attributeFormat(MTLVertexFormatFloat2, &position->type, &position->count, &position->isSigned, &position->normalized, &position->integer);
        record->known = attributeFormat(MTLVertexFormatUInt4, &record->type, &record->count, &record->isSigned, &record->normalized, &record->integer);
        position->buffer = record->buffer = kBroadcomV3D71NoVertexBuffer;
    }
    MTLVertexDescriptor *vertices = _patches.kind == V3DC_PATCH_NONE && meshes == nil ? descriptor.vertexDescriptor : nil;
    uint8_t packed[V3DC_PLACES] = {0};
    struct v3dc_fetch fetches[V3DC_PLACES] = {0};
    uint32_t described = 0, among = 0, numbers = 0;
    for (NSUInteger i = 0; i < V3DC_PLACES && vertices != nil; i++) {
        MTLVertexAttributeDescriptor *attribute = vertices.attributes[i];
        if (attribute.format == MTLVertexFormatInvalid || attribute.bufferIndex >= 31) {
            continue;
        }
        fetches[i] = fetchOf(attribute, vertices.layouts[attribute.bufferIndex]);
        described++;
        among |= 1u << attribute.bufferIndex;
        numbers |= attribute.format == (MTLVertexFormat)V3DC_FORMAT_VERTEX_ID || attribute.format == (MTLVertexFormat)V3DC_FORMAT_INSTANCE_ID ? 1u << i : 0;
        _kept.attributes[i].known = attributeFormat(attribute.format, &_kept.attributes[i].type, &_kept.attributes[i].count,
                                                    &_kept.attributes[i].isSigned, &_kept.attributes[i].normalized, &_kept.attributes[i].integer);
        if (attribute.format == MTLVertexFormatUChar4Normalized_BGRA || attribute.format == MTLVertexFormatFloatRG11B10
            || attribute.format == MTLVertexFormatFloatRGB9E5) {
            // a word to the GPU, which the program unpacks
            packed[i] = (uint8_t)attribute.format;
            _kept.attributes[i].known = attributeFormat(MTLVertexFormatUInt, &_kept.attributes[i].type, &_kept.attributes[i].count,
                                                        &_kept.attributes[i].isSigned, &_kept.attributes[i].normalized, &_kept.attributes[i].integer);
        }
        _kept.attributes[i].buffer = (uint8_t)attribute.bufferIndex;
        _kept.attributes[i].offset = (uint32_t)attribute.offset;
        MTLVertexBufferLayoutDescriptor *layout = vertices.layouts[attribute.bufferIndex];
        _kept.slowest |= layout.stepFunction == MTLVertexStepFunctionPerInstance && layout.stepRate > kBroadcomV3D71MostInstances;
    }
    NSData *pixels = _patches.kind == V3DC_PATCH_NONE && descriptor.isRasterizationEnabled ? BroadcomV3D71Bitcode(descriptor.fragmentFunction) : nil;
    if (v3dc_asks_corners(pixels.bytes, pixels.length)) {
        const MTLPrimitiveTopologyClass of = descriptor.inputPrimitiveTopology; // points 1, lines 2, triangles 3; 0: it does not say
        _corners = corners != 0 ? corners : meshes != nil ? (uint8_t)meshes.corners : of != MTLPrimitiveTopologyClassUnspecified && of <= MTLPrimitiveTopologyClassTriangle ? (uint8_t)of : 3;
    }
    // the function may use more than the GPU fetches, and its program then reads the others; or all of them, as it alone knows whose they are
    if (described > V3DC_ATTRIBUTES || (_corners & V3DC_UNSHARED) != 0) {
        memcpy(patch.fetches, fetches, sizeof(fetches));
        patch.any_start = anyStart;
        _attributeBuffers = among;
    } else if (numbers != 0) { // the vertex's or the instance's own number out of a buffer, as Apple's OpenGL ES gives it: the GPU has no such thing
        patch.any_start = anyStart;
        for (uint32_t rest = numbers; rest != 0; rest &= rest - 1) {
            const uint32_t i = (uint32_t)__builtin_ctz(rest);
            patch.fetches[i] = fetches[i];
            _attributeBuffers |= 1u << fetches[i].buffer;
        }
    }
    for (NSUInteger i = 0; i < 31 && vertices != nil; i++) {
        MTLVertexBufferLayoutDescriptor *layout = vertices.layouts[i];
        const BOOL constant = layout.stepFunction == MTLVertexStepFunctionConstant;
        _kept.layouts[i].stride = constant ? 0 : (uint32_t)layout.stride;
        _kept.layouts[i].divisor = layout.stepFunction == MTLVertexStepFunctionPerInstance ? (uint32_t)MIN(layout.stepRate, (NSUInteger)kBroadcomV3D71MostInstances) : 0;
        if (layout.stepFunction > MTLVertexStepFunctionPerInstance) {
            lacking = @"its vertex buffers step by patch";
        }
    }

    _unplaced = _kept;
    _unplaced.noMemory = YES;
    _ours = ours;
    _names = names;
    _vertexLinked = [BroadcomV3D71Linked of:descriptor.vertexLinkedFunctions with:descriptor.vertexPreloadedLibraries
                                        for:_of == kOfDraws ? descriptor.vertexFunction : nil device:ours why:NULL];
    _fragmentLinked = [BroadcomV3D71Linked of:descriptor.fragmentLinkedFunctions with:descriptor.fragmentPreloadedLibraries for:descriptor.fragmentFunction device:ours why:NULL];
    _targets = (struct BroadcomV3D71Targets){.present = targets, .floats = floats, .kinds = kinds, .samples = (uint8_t)samples, .alphaToCoverage = _kept.alphaToCoverage,
                                             .alphaToOne = descriptor.isAlphaToOneEnabled, .pointsUp = ofOpenGL(descriptor), .alphaTest = alphaTestOf(descriptor), .roundPoints = roundsPoints(descriptor), .pixels = inPixels, .clipsOff = clipsOff(descriptor),
                                             .views = _mostViews > 1, .patch = patch, .corners = _corners,
                                             .vertexLinked = _vertexLinked, .fragmentLinked = _fragmentLinked, .madeFrom = _madeFrom,
                                             .covers = _of != kOfDraws, .ofTile = _of == kOfTileKernel};
    memcpy(_targets.packedAttributes, packed, sizeof(packed));
    if (lacking != nil) {
        [ours say:[NSString stringWithFormat:@"nothing is drawn with the pipeline of %@: %@", names, lacking]];
        _refused = lacking;
        return self;
    }
    // Where its programs, or what has to be known for them, are not to be had now for a reason that may pass: it draws nothing, and is made anew when it is used next. Most are not, and keep nothing for it
    BroadcomV3D71RenderPipelineState *(^const notYet)(void) = ^{
        BroadcomV3D71Looking *const looking = BroadcomV3D71LooksNow();
        if (looking != nil && looking->missed) {
            return self; // it was to come out of an archive or not at all: nobody gets it
        }
        BroadcomV3D71Unmade *const unmade = [BroadcomV3D71Unmade new];
        unmade->descriptor = [given copy];
        unmade->tile = [tile copy];
        unmade->mapped = places != NULL;
        if (places != NULL) {
            memcpy(unmade->places, places, sizeof(unmade->places));
        }
        unmade->anyStart = anyStart;
        unmade->corners = corners;
        unmade->pixels = inPixels;
        BroadcomV3D71FailedForNow(&unmade->again, kBroadcomV3D71FailedPrograms, began);
        self->_unmade = unmade;
        self->_keyed = NO;
        return self;
    };
    BOOL never = NO;
    BroadcomV3D71Adds(ours, descriptor.vertexFunction, descriptor.fragmentFunction, _targets);
    // What a mesh function writes its own jobs write. One without a mesh has nothing to draw.
    if (meshes != nil && (!descriptor.isRasterizationEnabled || meshes.corners == 0)) {
        _withoutPixels = YES;
        return self;
    }
    // Without pixels a draw is run for what its vertex function writes into buffers and textures. One that writes nothing has nothing to do.
    // (With linked functions the compiler alone can tell: what a function writes is asked without them.)
    if (!descriptor.isRasterizationEnabled && _vertexLinked == nil) {
        struct v3dc_keys translated = {0};
        const BOOL known = BroadcomV3D71Keys(ours, descriptor.vertexFunction, &translated, &never);
        if (!known && !never) {
            return notYet();
        }
        _withoutPixels = known && translated.written == 0 && !translated.writes_images;
        if (!known && translated.error[0] != 0) {
            _refused = @(translated.error);
        }
        if (!known || _withoutPixels) {
            return self;
        }
    }
    // A large function whose way is decided by a few bytes of its buffers is not compiled whole
    id<MTLFunction> fragment = descriptor.fragmentFunction;
    // The keys of the fragment function, then of the vertex function, each if it is large
    _keys = (struct v3dc_keys){.version = V3DC_VERSION};
    if (getenv("V3DWHOLE") == NULL && _of == kOfDraws) {
        const struct { id<MTLFunction> function; uint32_t large; } functions[2] = {{fragment, kLargeFunction}, {descriptor.vertexFunction, kLargeVertexFunction}};
        const BOOL each = getenv("V3DKEYED") != NULL; // for tools: small functions too, to try this way with all that they draw
        for (int f = 0; f < (meshes != nil ? 1 : 2); f++) {
            struct v3dc_keys keys;
            id<MTLFunction> function = functions[f].function;
            if (![(id)function respondsToSelector:@selector(bitcodeData)] || ([(NSData *)[(id)function bitcodeData] length] < kLargeBitcode && !each)) {
                continue;
            }
            const BOOL known = BroadcomV3D71Keys(ours, function, &keys, &never);
            if (!known && !never) { // (whole it would take minutes)
                return notYet();
            }
            if (known && keys.count != 0 && (keys.size >= functions[f].large || each) && _keys.count + keys.count <= V3DC_KEYS) {
                memcpy(&_keys.keys[_keys.count], keys.keys, keys.count * sizeof(keys.keys[0]));
                _keys.count += keys.count;
                _keys.size += keys.size;
            }
        }
    }
    if (_keys.count != 0) {
        uint32_t bytes = 0;
        for (uint32_t k = 0; k < _keys.count; k++) {
            bytes += _keys.keys[k].bytes;
        }
        _byContents = [NSMutableDictionary new];
        _keyed = YES;
        struct v3dc_keys all; // (kept from above, or for the next process)
        id<MTLFunction> both[2] = {meshes == nil ? descriptor.vertexFunction : nil, fragment};
        uint32_t written[2] = {0, 0};
        BOOL whole = NO, images = NO;
        for (int f = 0; f < 2; f++) {
            all = (struct v3dc_keys){0};
            const BOOL known = both[f] != nil && BroadcomV3D71Keys(ours, both[f], &all, &never);
            if (both[f] != nil && !known && !never) {
                return notYet();
            }
            if (known) {
                written[f] = all.written;
                if (f == 0) {
                    [self takesBeyond:all.beyond descriptor:descriptor];
                }
                whole |= all.writes_stencil;
                images |= f == 0 && all.writes_images;
                if (f == 1 && _fragmentLinked == nil && knowsReads()) { // (a second output of blending is of the same attachment as the first)
                    _touches = 0;
                    for (uint32_t i = 0; i < 8; i++) {
                        _touches |= (all.targets >> i & 1) != 0 ? 1 << (kinds.moved ? kinds.places[i] & 7 : i) : 0;
                    }
                }
                _tileBytes = MAX(_tileBytes, all.tile_bytes);
                if (all.tile_bytes != 0 && samples > 1) { // (the compiler says the same of it, but only at the first draw)
                    _refused = [NSString stringWithFormat:@"%@ keeps data of its own in the tile, which is written for passes of one sample a pixel, not of %lu", both[f].name, (unsigned long)samples];
                }
            } else if (all.error[0] != 0 && (f == 0 ? _vertexLinked : _fragmentLinked) == nil) {
                _refused = @(all.error);
            }
        }
        if (!whole) {
            _vertexWritten = written[0];
            _vertexWritesTextures = images;
            _fragmentWritten = written[1];
            [ours note:[NSString stringWithFormat:@"the pipeline of %@ is compiled for each content of %u bytes of its buffers that it is drawn with: "
                                                 @"it is %u instructions before that", names, bytes, _keys.size]];
            return self;
        }
        // A draw with a stencil value is several draws, which is decided before the buffers' contents are looked at: such a function is
        // compiled whole
        _keys = (struct v3dc_keys){.version = V3DC_VERSION};
        _byContents = [NSMutableDictionary dictionary];
        _keyed = NO;
    }
    NSString *why = nil;
    const struct v3dc_pipeline *programs = BroadcomV3D71Compile(ours, descriptor.vertexFunction, fragment, _targets, NULL, 0, &why, &never);
    if (programs == NULL && !never) {
        return notYet();
    }
    _refused = why;
    if (programs != NULL) {
        [self takesBeyond:programs->vertex_beyond descriptor:descriptor];
    }
    if (programs != NULL && descriptor.stencilAttachmentPixelFormat != MTLPixelFormatInvalid) {
        _stencil = (enum v3dc_stencil)programs->stencil;
        _stencilValue = programs->stencil_value;
    }
    _whole = programs != NULL ? [self load:programs never:&never] : nil;
    if (_whole == nil && !never) {
        return notYet();
    }
    [self watch:_whole targets:&_targets];
    [_whole inMemoryOf:ours]; // or at the first draw that finds memory
    return self;
}


@end

@implementation BroadcomV3D71Fence {
    BroadcomV3D71Device *_device;
}

+ (void)load
{
    static const char *const names[] = {"MTLFenceSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device
{
    self = [super init];
    if (self != nil) {
        _device = device;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _device;
}

@end

@implementation BroadcomV3D71Event {
    BroadcomV3D71Device *_owner; // (Metal's class may have a _device one day)
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device
{
    self = [super initWithOptions:0];
    if (self != nil) {
        _owner = device;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _owner;
}

@end

#pragma clang diagnostic pop
