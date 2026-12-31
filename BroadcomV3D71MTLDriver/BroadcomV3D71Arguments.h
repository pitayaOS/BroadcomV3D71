// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Arguments.h
//  BroadcomV3D71MTLDriver
//
//  Argument buffers: buffers that hold what a function takes besides numbers. Each buffer, texture and sampler has 64 bits there, as a
//  program that writes them itself expects (Metal 3): a buffer's gpuAddress, a texture's and a sampler's gpuResourceID.
//
//  An address the GPU follows itself. For a texture or a sampler V3D wants the address of its record in the program's stream of
//  uniforms, so the number in the argument buffer is one that this driver looks up, when the job is about to run: which place of which
//  buffer it is the compiler's programs say (v3dc_textures.texture_places). So the functions that choose a texture out of a buffer in a
//  way that is known only when they run are refused, and the device says tier 1.
//
//  Metal knows from its libraries what an argument buffer's structure is; what is here puts that together with the rest: the layouts and
//  encoders that Metal asks a device for, and what a function or a pipeline takes (reflection), without which there is no encoder.
//

#import "BroadcomV3D71Metal.h"

@class BroadcomV3D71Buffer, BroadcomV3D71Device, BroadcomV3D71Texture, BroadcomV3D71SamplerState, BroadcomV3D71Memory;
struct v3dc_textures;
struct v3dc_mixing;
struct BroadcomV3D71Sampled;

NS_ASSUME_NONNULL_BEGIN

/// The numbers of a device's textures and samplers. A number is never 0, fits 32 bits, and means one object: who is gone leaves its place
/// to another with another number.
@interface BroadcomV3D71Numbers : NSObject
/// A new number for an object, which is not kept. The object's -dealloc gives it back.
- (uint32_t)numberOf:(id)object;
/// The same once for each object, which keeps it at `number` (0 before that), whichever threads ask
- (uint32_t)numberOf:(id)object at:(uint32_t *)number;
- (void)takeBack:(uint32_t)number;
/// The object that the 64 bits of an argument buffer mean. Nil: none, or one that is gone.
- (nullable id)objectOf:(uint64_t)number;
@end

enum { kBroadcomV3D71TexturePlaces = 128, kBroadcomV3D71SamplerPlaces = 16 };

/// The textures and samplers of a stage: by the places of the stage's table, as the program set them; or by the numbers that a function's
/// program has for them. Somebody else keeps them.
struct BroadcomV3D71Textures {
    __unsafe_unretained id<MTLTexture> _Nullable textures[kBroadcomV3D71TexturePlaces];
    __unsafe_unretained BroadcomV3D71SamplerState *_Nullable samplers[kBroadcomV3D71SamplerPlaces];
    BOOL clamped[kBroadcomV3D71SamplerPlaces];              // the encoder's levels in the place of the sampler's
    float least[kBroadcomV3D71SamplerPlaces], greatest[kBroadcomV3D71SamplerPlaces];
    uint8_t textureCount, samplerCount;                     // of an encoder's: no place from there on was ever set
};

/// What a buffer that is set has, from the byte that the program named on
struct BroadcomV3D71Bytes {
    const uint8_t *_Nullable bytes;
    uint32_t length;
};

/// What is now at the places that a function's textures and samplers have (`named`), by their numbers: out of the stage's table, or out of
/// the argument buffers, whose bytes `contents` gives. `kept` gets what comes out of argument buffers. A place without a texture, or without
/// the level that is written there, is nil.
void BroadcomV3D71Find(BroadcomV3D71Device *device, const struct v3dc_textures *named, const struct BroadcomV3D71Textures *table,
                       struct BroadcomV3D71Bytes (^contents)(uint8_t buffer), NSMutableArray *kept, struct BroadcomV3D71Textures *found);

/// What a program has to mix itself, as the texture unit does not: the pixels of the textures `unmixed` (a bit for each number; those of 32-bit
/// floats, BroadcomV3D71Sampled) that a function samples with a sampler which wants them mixed, as bound now; and of any texture those that it
/// samples with a sampler which wants another thing made of them (BroadcomV3D71Sampling.way)
/// `halves`: the textures of small floats (BroadcomV3D71IsSmallFloat); of these the texture unit does the mix, from a place that the program puts to the nearest 1/256 of a pixel, as an
/// Apple GPU does. The unit cuts it: 1/256 of a pixel that is an infinity, or a very large number, is seen
void BroadcomV3D71MixingOf(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t unmixed, uint32_t halves, struct v3dc_mixing *mixing);
/// Whether numbers of this type of V3D's (BroadcomV3D71Sampled.type) are floats of 16 bits or less, which the texture unit mixes and which may be far beyond 1
static inline BOOL BroadcomV3D71IsSmallFloat(uint8_t type)
{
    return type >= 16 && type <= 20; // R16F, RG16F, RGBA16F, R11F_G11F_B10F, RGB9_E5
}
/// Whether there is a sampler of that kind, so that the above has to be asked also where no texture is of 32-bit floats
BOOL BroadcomV3D71MixesOtherwise(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures);
/// V3DC_TEXTURE_STEP: 1/512 of a pixel of the texture as it is bound, a view as the view, along `axis`; 0 without a texture
float BroadcomV3D71StepOf(id<MTLTexture> _Nullable texture, uint32_t axis);
/// V3DC_HANDED_STEP: what a vertex program adds to a place in texture `buffer` of the fragment function (`named`, `textures`), which is `mixed` by the texture unit: the same, or 0 where the sampler
/// has not two linear filters and the usual way
float BroadcomV3D71HandedStepOf(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t buffer, uint32_t value, BOOL mixed);
/// What such a program asks of the stage's sampler `sampler` (V3DC_SAMPLER_LEVEL): `which` of V3DC_LEAST_LEVEL and so on
float BroadcomV3D71LevelOf(const struct BroadcomV3D71Textures *textures, uint32_t sampler, uint32_t which);

/// The places of `named` in argument buffers that may change until the job runs, as they are now: for BroadcomV3D71NumbersHold() to say
/// whether they still are. Nil: there are none.
NSData *_Nullable BroadcomV3D71NumbersNow(const struct v3dc_textures *named, struct BroadcomV3D71Bytes (^contents)(uint8_t buffer));
BOOL BroadcomV3D71NumbersHold(NSData *_Nullable numbers);
/// Whether a pass writes one of them
BOOL BroadcomV3D71NumbersMeet(NSData *_Nullable numbers, NSArray<BroadcomV3D71Buffer *> *_Nullable stored);

/// What the GPU samples or writes of a texture that has the number `number`: of what is written, the one level that its place says. Nil: it
/// cannot be sampled, or is of another kind than the function takes (of several samples for one, of three dimensions for two), which the GPU
/// would read as if it were of that kind
BroadcomV3D71Memory *_Nullable BroadcomV3D71SampledAs(BroadcomV3D71Texture *texture, const struct v3dc_textures *named, uint32_t number,
                                                      struct BroadcomV3D71Sampled *sampled);
/// Why that is nil, for a message that has named the texture: ", ..." and its kind
NSString *BroadcomV3D71WhyNotSampled(BroadcomV3D71Texture *texture);

/// A texture of one pixel for what a program writes where no texture is (`number` of its written ones): the GPU has nothing of its own to
/// write to. Nil: no memory.
BroadcomV3D71Texture *_Nullable BroadcomV3D71Nowhere(BroadcomV3D71Device *device, const struct v3dc_textures *named, uint32_t number);

/// Of the buffers `kept`, a bit each, which are not set and whose addresses the function `name` keeps (v3dc_kernel.keeps_buffers): a line in the log for each.
/// (Not an error: Metal Performance Shaders leaves out buffers that a function then does not look at.)
void BroadcomV3D71TellsOfKept(BroadcomV3D71Device *device, NSString *_Nullable name, uint32_t kept);

/// Metal's layout of an argument buffer, of which it keeps the structure, and its encoder. The device makes both.
@interface BroadcomV3D71ArgumentLayout : _MTLIndirectArgumentBufferLayout
- (instancetype)initWithStructType:(MTLStructType *)type;
@property (readonly, nonatomic) MTLStructType *structType;
@end

@interface BroadcomV3D71ArgumentEncoder : _MTLIndirectArgumentEncoder <MTLArgumentEncoder>
- (instancetype)initWithLayout:(BroadcomV3D71ArgumentLayout *)layout device:(BroadcomV3D71Device *)device;
@end

/// What Metal calls a device's compiler. It answers what a function takes, and nothing else
@interface BroadcomV3D71Reflector : NSObject
@end

/// What a pipeline's functions take, from their library, and where its attributes come from
MTLComputePipelineReflection *_Nullable BroadcomV3D71ReflectionOfKernel(BroadcomV3D71Device *device, MTLComputePipelineDescriptor *descriptor,
                                                                        MTLPipelineOption options);
MTLRenderPipelineReflection *_Nullable BroadcomV3D71ReflectionOfMeshes(BroadcomV3D71Device *device, MTLMeshRenderPipelineDescriptor *descriptor,
                                                                       MTLPipelineOption options);
MTLRenderPipelineReflection *_Nullable BroadcomV3D71ReflectionOfTile(BroadcomV3D71Device *device, MTLTileRenderPipelineDescriptor *descriptor, MTLPipelineOption options);
MTLRenderPipelineReflection *_Nullable BroadcomV3D71ReflectionOfPipeline(BroadcomV3D71Device *device, MTLRenderPipelineDescriptor *descriptor,
                                                                         MTLPipelineOption options);

/// Of a pipeline's function, for Metal's layer that checks functions while they run. Nil: no function, or nothing is known of it.
id _Nullable BroadcomV3D71InstrumentationOf(id<MTLFunction> _Nullable function);

NS_ASSUME_NONNULL_END
