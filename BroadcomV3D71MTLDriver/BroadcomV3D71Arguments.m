// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Arguments.m
//  BroadcomV3D71MTLDriver
//

#import <objc/runtime.h>
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71States.h"
#import "BroadcomV3D71Pixels.h"
#import "BroadcomV3D71Texture.h"
#import <objc/message.h>
#import <os/lock.h>
#import <stdatomic.h>
#import "pipeline.h"

#pragma mark Numbers

enum { kSlotBits = 20, kChunkSlots = 1 << 10, kChunks = (1 << kSlotBits) / kChunkSlots };

/// Place 0 is never given, so that no number is 0. The high bits of a number count who had the place.
struct Slot {
    __weak id object;
    uint32_t turn, next; // `next`: the free place after this one, or 0
};

@implementation BroadcomV3D71Numbers {
    os_unfair_lock _lock;
    struct Slot *_chunks[kChunks]; // they stay where they are: a weak reference is known by its place
    uint32_t _used, _free;
}

- (void)dealloc
{
    for (uint32_t i = 0; i < _used; i++) {
        _chunks[i / kChunkSlots][i % kChunkSlots].object = nil;
    }
    for (uint32_t i = 0; i < kChunks; i++) {
        free(_chunks[i]);
    }
}

- (uint32_t)numberOf:(id)object
{
    os_unfair_lock_lock(&_lock);
    uint32_t place = _free;
    if (place == 0) {
        place = _used == 0 ? 1 : _used;
        const uint32_t chunk = place / kChunkSlots;
        if (chunk < kChunks && _chunks[chunk] == NULL) {
            _chunks[chunk] = (struct Slot *)calloc(kChunkSlots, sizeof(struct Slot));
        }
        if (chunk >= kChunks || _chunks[chunk] == NULL) {
            os_unfair_lock_unlock(&_lock);
            return 0; // a million textures, or no memory: it cannot be found in an argument buffer
        }
        _used = place + 1;
    } else {
        _free = _chunks[place / kChunkSlots][place % kChunkSlots].next;
    }
    struct Slot *slot = &_chunks[place / kChunkSlots][place % kChunkSlots];
    slot->object = object;
    const uint32_t number = slot->turn << kSlotBits | place;
    os_unfair_lock_unlock(&_lock);
    return number;
}

- (uint32_t)numberOf:(id)object at:(uint32_t *)number
{
    uint32_t known = __atomic_load_n(number, __ATOMIC_ACQUIRE);
    if (known == 0) {
        const uint32_t made = [self numberOf:object];
        if (__atomic_compare_exchange_n(number, &known, made, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            return made;
        }
        [self takeBack:made]; // another thread was faster
    }
    return known;
}

- (void)takeBack:(uint32_t)number
{
    const uint32_t place = number & ((1u << kSlotBits) - 1);
    if (place == 0) {
        return;
    }
    os_unfair_lock_lock(&_lock);
    struct Slot *slot = place < _used ? &_chunks[place / kChunkSlots][place % kChunkSlots] : NULL;
    if (slot != NULL && slot->turn == number >> kSlotBits) {
        slot->object = nil;
        slot->turn = (slot->turn + 1) & ((1u << (32 - kSlotBits)) - 1);
        slot->next = _free;
        _free = place;
    }
    os_unfair_lock_unlock(&_lock);
}

- (id)objectOf:(uint64_t)number
{
    const uint32_t place = (uint32_t)number & ((1u << kSlotBits) - 1);
    if (place == 0 || number > UINT32_MAX) {
        return nil;
    }
    id object = nil;
    os_unfair_lock_lock(&_lock);
    if (place < _used) {
        const struct Slot *slot = &_chunks[place / kChunkSlots][place % kChunkSlots];
        object = slot->turn == (uint32_t)number >> kSlotBits ? slot->object : nil;
    }
    os_unfair_lock_unlock(&_lock);
    return object;
}

@end

#pragma mark Places

/// The 64 bits of a place in an argument buffer; past its end, 0
static uint64_t numberAt(const struct v3dc_place *place, struct BroadcomV3D71Bytes bound)
{
    uint64_t number = 0;
    if (bound.bytes != NULL && place->offset < bound.length && bound.length - place->offset >= sizeof(number)) {
        memcpy(&number, bound.bytes + place->offset, sizeof(number));
    }
    return number;
}

void BroadcomV3D71Find(BroadcomV3D71Device *device, const struct v3dc_textures *named, const struct BroadcomV3D71Textures *table,
                       struct BroadcomV3D71Bytes (^contents)(uint8_t buffer), NSMutableArray *kept, struct BroadcomV3D71Textures *found)
{
    _Static_assert(kBroadcomV3D71SamplerPlaces == V3DC_SAMPLERS, "each sampler of a function has a number");
    *found = (struct BroadcomV3D71Textures){0};
    for (uint32_t i = 0; i < 32; i++) {
        if ((named->textures & 1u << i) == 0) {
            continue;
        }
        const struct v3dc_place *place = &named->texture_places[i];
        id<MTLTexture> texture = nil;
        if (place->buffer == 0xff) {
            texture = place->index < kBroadcomV3D71TexturePlaces ? table->textures[place->index] : nil;
        } else {
            id object = [device.numbers objectOf:numberAt(place, contents(place->buffer))];
            if ([object isKindOfClass:[BroadcomV3D71Texture class]]) {
                texture = object;
                [kept addObject:object];
            }
        }
        found->textures[i] = place->level != 0 && place->level >= texture.mipmapLevelCount ? nil : texture;
    }
    for (uint32_t i = 0; i < V3DC_SAMPLERS; i++) {
        if ((named->samplers & 1u << i) == 0) {
            continue;
        }
        const struct v3dc_place *place = &named->sampler_places[i];
        if (place->buffer != 0xff) {
            id object = [device.numbers objectOf:numberAt(place, contents(place->buffer))];
            if ([object isKindOfClass:[BroadcomV3D71SamplerState class]]) {
                found->samplers[i] = object;
                [kept addObject:object];
            }
        } else if (place->index < kBroadcomV3D71SamplerPlaces) {
            found->samplers[i] = table->samplers[place->index];
            found->clamped[i] = table->clamped[place->index];
            found->least[i] = table->least[place->index];
            found->greatest[i] = table->greatest[place->index];
        }
    }
}

/// A place as it was: the bytes stay where they are as long as the job
struct NumberThen {
    const uint8_t *_Nullable at;
    uint64_t was;
};

/// v3dc_filters() of a sampler
static uint32_t filtersOf(const struct BroadcomV3D71Sampling *sampling)
{
    return v3dc_filters(!sampling->magNearest, !sampling->minNearest, sampling->mip, sampling->pixels);
}

/// The least number that a texture can hold whose greatest is 1, by the type that the GPU has for it (BroadcomV3D71Sampled): 0 or -1. 1: it holds floats
static int leastOf(uint8_t type)
{
    switch (type) {
    case 1: case 3: case 5: case 11: case 13: case 15: case 35: case 37: // R8, RG8, RGBA8, R16, RG16, RGBA16 with a sign; EAC of 11 bits with one
        return -1;
    default:
        return BroadcomV3D71IsSmallFloat(type) ? 1 : 0;
    }
}

BOOL BroadcomV3D71MixesOtherwise(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures)
{
    const BOOL any = atomic_load_explicit(&BroadcomV3D71HasOtherSamplers, memory_order_relaxed);
    for (uint32_t left = any ? named->samplers & ((1u << V3DC_SAMPLERS) - 1) : 0; left != 0; left &= left - 1) {
        __unsafe_unretained BroadcomV3D71SamplerState *sampler = textures->samplers[__builtin_ctz(left)];
        if (sampler != nil && sampler.sampling->way != V3DC_WAY_MIX) {
            return YES;
        }
    }
    for (uint32_t i = 0; i < named->own_sampler_count; i++) {
        if (v3dc_own_way(named->own_samplers[i]) != V3DC_WAY_MIX) {
            return YES;
        }
    }
    return NO;
}

/// The textures that another way than the usual is for, as `mixing` has them
static void otherwise(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t unmixed, struct v3dc_mixing *mixing)
{
    for (uint32_t left = named->textures & ~named->textures_buffer & ~named->textures_ms; left != 0; left &= left - 1) {
        const uint32_t number = (uint32_t)__builtin_ctz(left), bit = 1u << number;
        const BOOL unit = (unmixed & bit) == 0;
        struct BroadcomV3D71Sampled sampled;
        id<MTLTexture> texture = textures->textures[number];
        if (![(id)texture isKindOfClass:[BroadcomV3D71Texture class]] || ![(BroadcomV3D71Texture *)texture sampledKind:&sampled] || (unit && !sampled.filters)) {
            continue; // (nothing to sample, or whole numbers, of which nothing is mixed)
        }
        for (uint32_t met = named->met[number]; met != 0; met &= met - 1) {
            const uint32_t sampler = (uint32_t)__builtin_ctz(met);
            const BOOL own = sampler >= V3DC_SAMPLERS;
            uint32_t way = V3DC_WAY_MIX;
            if (own && sampler - V3DC_SAMPLERS < named->own_sampler_count) {
                way = v3dc_own_way(named->own_samplers[sampler - V3DC_SAMPLERS]);
            } else if (!own && textures->samplers[sampler] != nil) {
                way = textures->samplers[sampler].sampling->way;
            }
            if (way == V3DC_WAY_MIX || (way == V3DC_WAY_CUBIC && (!unit || (named->textures_3d & bit) != 0))) {
                continue;
            }
            if (!own) {
                mixing->filters[sampler / 8] |= filtersOf(textures->samplers[sampler].sampling) << 4 * (sampler % 8);
                mixing->ways |= way << 2 * sampler;
            }
            mixing->textures |= bit;
            mixing->unit |= unit ? bit : 0;
            mixing->must = 1;
            if (way == V3DC_WAY_CUBIC) {
                const int least = leastOf(sampled.type);
                mixing->to_one |= least == 0 ? bit : 0;
                mixing->to_either_one |= least == -1 ? bit : 0;
            }
        }
    }
}

/// The textures `halves` that meet a sampler with two linear filters, as `mixing` has them
static void placed(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t halves, struct v3dc_mixing *mixing)
{
    enum { kBoth = V3DC_MAG_MIXES | V3DC_MIN_MIXES };
    for (uint32_t left = halves & named->textures; left != 0; left &= left - 1) {
        const uint32_t number = (uint32_t)__builtin_ctz(left), bit = 1u << number;
        for (uint32_t met = named->met[number]; met != 0; met &= met - 1) {
            const uint32_t sampler = (uint32_t)__builtin_ctz(met);
            uint32_t filters = 0;
            if (sampler < V3DC_SAMPLERS && textures->samplers[sampler] != nil) {
                const struct BroadcomV3D71Sampling *const sampling = textures->samplers[sampler].sampling;
                filters = sampling->way == V3DC_WAY_MIX ? filtersOf(sampling) : 0;
                mixing->filters[sampler / 8] |= (filters & kBoth) == kBoth ? filters << 4 * (sampler % 8) : 0;
            } else if (sampler >= V3DC_SAMPLERS && sampler - V3DC_SAMPLERS < named->own_sampler_count) {
                const struct BroadcomV3D71Sampling sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], 0);
                filters = sampling.way == V3DC_WAY_MIX ? filtersOf(&sampling) : 0;
            }
            if ((filters & kBoth) == kBoth) {
                mixing->textures |= bit;
                mixing->unit |= bit;
            }
        }
    }
}

void BroadcomV3D71MixingOf(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t unmixed, uint32_t halves, struct v3dc_mixing *mixing)
{
    *mixing = (struct v3dc_mixing){0};
    placed(named, textures, halves & ~unmixed, mixing);
    if (BroadcomV3D71MixesOtherwise(named, textures)) {
        otherwise(named, textures, unmixed, mixing);
    }
    for (uint32_t left = unmixed & named->textures; left != 0; left &= left - 1) {
        const uint32_t number = (uint32_t)__builtin_ctz(left);
        for (uint32_t met = named->met[number]; met != 0; met &= met - 1) {
            const uint32_t sampler = (uint32_t)__builtin_ctz(met);
            uint32_t filters = 0; // a place without a sampler samples the nearest pixel
            if (sampler < V3DC_SAMPLERS) {
                filters = textures->samplers[sampler] != nil ? filtersOf(textures->samplers[sampler].sampling) : 0;
                mixing->filters[sampler / 8] |= filters << 4 * (sampler % 8);
            } else if (sampler - V3DC_SAMPLERS < named->own_sampler_count) {
                const struct BroadcomV3D71Sampling sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], 0);
                filters = filtersOf(&sampling);
            }
            mixing->textures |= filters != 0 ? 1u << number : 0;
        }
    }
}

float BroadcomV3D71StepOf(id<MTLTexture> texture, uint32_t axis)
{
    const NSUInteger side = texture == nil ? 0 : axis == 0 ? texture.width : axis == 1 ? texture.height : texture.depth;
    return side != 0 ? 1.0f / (512 * (float)side) : 0;
}

float BroadcomV3D71HandedStepOf(const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t buffer, uint32_t value, BOOL mixed)
{
    enum { kBoth = V3DC_MAG_MIXES | V3DC_MIN_MIXES };
    const uint32_t sampler = value >> 8;
    struct BroadcomV3D71Sampling sampling;
    if (!mixed) {
        return 0;
    } else if (sampler < V3DC_SAMPLERS && textures->samplers[sampler] != nil) {
        sampling = *textures->samplers[sampler].sampling;
    } else if (sampler >= V3DC_SAMPLERS && sampler - V3DC_SAMPLERS < named->own_sampler_count) {
        sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], 0);
    } else {
        return 0;
    }
    return sampling.way != V3DC_WAY_MIX || (filtersOf(&sampling) & kBoth) != kBoth ? 0 : sampling.pixels ? 1.0f / 512 : BroadcomV3D71StepOf(textures->textures[buffer], value & 255);
}

float BroadcomV3D71LevelOf(const struct BroadcomV3D71Textures *textures, uint32_t sampler, uint32_t which)
{
    if (sampler >= V3DC_SAMPLERS || textures->samplers[sampler] == nil) {
        return 0;
    }
    // with the limits of the GPU's own record of a sampler (BroadcomV3D71SamplerRecord())
    const struct BroadcomV3D71Sampling *sampling = textures->samplers[sampler].sampling;
    const float least = textures->clamped[sampler] ? textures->least[sampler] : sampling->leastLevel;
    const float greatest = textures->clamped[sampler] ? textures->greatest[sampler] : sampling->greatestLevel;
    return which == V3DC_LEVEL_BIAS ? MIN(MAX(sampling->bias, -16.0f), 16.0f)
        : which == V3DC_LEAST_LEVEL ? MIN(MAX(least, 0.0f), 15.0f) : MIN(MAX(MAX(greatest, least), 0.0f), 15.0f);
}

NSData *BroadcomV3D71NumbersNow(const struct v3dc_textures *named, struct BroadcomV3D71Bytes (^contents)(uint8_t buffer))
{
    NSMutableData *numbers = nil;
    for (uint32_t i = 0; i < 32 + V3DC_SAMPLERS; i++) {
        const BOOL sampler = i >= 32;
        const struct v3dc_place *place = sampler ? &named->sampler_places[i - 32] : &named->texture_places[i];
        if (((sampler ? named->samplers >> (i - 32) : named->textures >> i) & 1) == 0 || place->buffer == 0xff) {
            continue;
        }
        const struct BroadcomV3D71Bytes bound = contents(place->buffer);
        if (bound.bytes == NULL || place->offset >= bound.length || bound.length - place->offset < sizeof(uint64_t)) {
            continue; // not there, and will not be
        }
        const struct NumberThen then = {bound.bytes + place->offset, numberAt(place, bound)};
        numbers = numbers ?: [NSMutableData data];
        [numbers appendBytes:&then length:sizeof(then)];
    }
    return numbers;
}

BOOL BroadcomV3D71NumbersHold(NSData *numbers)
{
    const struct NumberThen *then = numbers.bytes;
    for (NSUInteger i = 0; i < numbers.length / sizeof(*then); i++) {
        if (memcmp(then[i].at, &then[i].was, sizeof(then[i].was)) != 0) {
            return NO;
        }
    }
    return YES;
}

BOOL BroadcomV3D71NumbersMeet(NSData *numbers, NSArray<BroadcomV3D71Buffer *> *stored)
{
    const struct NumberThen *then = numbers.bytes;
    for (NSUInteger i = 0; i < numbers.length / sizeof(*then); i++) {
        for (BroadcomV3D71Buffer *b in stored) {
            const uint8_t *bytes = (const uint8_t *)b.bytes;
            if (then[i].at + sizeof(uint64_t) > bytes && then[i].at < bytes + b.length) {
                return YES;
            }
        }
    }
    return NO;
}

BroadcomV3D71Memory *BroadcomV3D71SampledAs(BroadcomV3D71Texture *texture, const struct v3dc_textures *named, uint32_t number,
                                            struct BroadcomV3D71Sampled *sampled)
{
    BroadcomV3D71Memory *copy = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? [texture sampled:sampled] : nil;
    if (copy != nil && number < 32
        && (sampled->line != ((named->textures_buffer >> number & 1) != 0) || sampled->four != ((named->textures_ms >> number & 1) != 0)
            || sampled->deep != ((named->textures_3d >> number & 1) != 0))) {
        return nil;
    }
    const uint8_t level = number < 32 ? named->texture_places[number].level : 0;
    if (copy != nil && level != 0) {
        sampled->baseLevel = sampled->maxLevel = (uint8_t)MIN(sampled->baseLevel + level, sampled->maxLevel);
    }
    return copy;
}

NSString *BroadcomV3D71WhyNotSampled(BroadcomV3D71Texture *texture)
{
    struct BroadcomV3D71Sampled sampled;
    const BOOL lacked = BroadcomV3D71CopyLacksMemory(); // when the draw asked: by now somebody may have given some back
    const BOOL can = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] && [texture sampled:&sampled] != nil;
    return [NSString stringWithFormat:@"%@: type %lu, format %lu, %lu x %lu, %lu samples, %lu levels",
                                      can && lacked ? @", and there was no memory for what is sampled of it"
                                          : can ? @", which is of another kind than the function takes"
                                          : texture.sampleCount > 1 && BroadcomV3D71IsExtended(texture.pixelFormat) ? @", whose single samples no function can read in this format for wide colour (resolved they can be)"
                                          : BroadcomV3D71CopyLacksMemory() ? @", and there is no memory for what is sampled of it" : @", of a kind that is not written",
                                      (unsigned long)texture.textureType, (unsigned long)texture.pixelFormat, (unsigned long)texture.width,
                                      (unsigned long)texture.height, (unsigned long)texture.sampleCount, (unsigned long)texture.mipmapLevelCount];
}

void BroadcomV3D71TellsOfKept(BroadcomV3D71Device *device, NSString *name, uint32_t kept)
{
    for (; kept != 0; kept &= kept - 1) {
        [device say:[NSString stringWithFormat:@"%@ keeps the address of the buffer at %d, which is not set: beyond %d bytes it reads other memory of its program there",
                                               name ?: @"a function", __builtin_ctz(kept), V3DC_ZERO_BYTES]];
    }
}

BroadcomV3D71Texture *BroadcomV3D71Nowhere(BroadcomV3D71Device *device, const struct v3dc_textures *named, uint32_t number)
{
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor new];
    descriptor.pixelFormat = number < 32 ? named->formats[number] : MTLPixelFormatRGBA8Unorm;
    descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (number < 32 && (named->textures_buffer >> number & 1) != 0) {
        descriptor.textureType = MTLTextureTypeTextureBuffer;
    } else if (number < 32 && (named->textures_3d >> number & 1) != 0) {
        descriptor.textureType = MTLTextureType3D;
    }
    return [[BroadcomV3D71Texture alloc] initWithDevice:device descriptor:descriptor memory:nil offset:0 bytesPerRow:0 limit:0];
}

#pragma mark Layouts

/// The bytes of a number of Metal's kinds, and what its place is a multiple of. NO: no number. `details`: what Metal says of it, if it does
/// (descriptors have none, and no packed vectors).
static BOOL sizeOf(MTLDataType type, id details, NSUInteger *size, NSUInteger *align)
{
    static Class constant; // Metal's others have these methods too, and end the program in them
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        constant = NSClassFromString(@"MTLIndirectConstantArgument");
    });
    if (constant != Nil && [details isKindOfClass:constant] && [details indirectConstantAlignment] != 0 && [details indirectConstantDataSize] != 0) {
        *size = [details indirectConstantDataSize];
        *align = [details indirectConstantAlignment];
        return YES;
    }
    // scalars and vectors of two to four, one after the other: a vector of three takes the room of four
    static const struct { MTLDataType first; uint8_t bytes; } vectors[] = {
        {MTLDataTypeFloat, 4}, {MTLDataTypeHalf, 2}, {MTLDataTypeInt, 4}, {MTLDataTypeUInt, 4}, {MTLDataTypeShort, 2}, {MTLDataTypeUShort, 2},
        {MTLDataTypeChar, 1}, {MTLDataTypeUChar, 1}, {MTLDataTypeBool, 1}, {MTLDataTypeLong, 8}, {MTLDataTypeULong, 8}, {MTLDataTypeBFloat, 2}};
    for (size_t i = 0; i < sizeof(vectors) / sizeof(vectors[0]); i++) {
        if (type >= vectors[i].first && type < vectors[i].first + 4) {
            const NSUInteger n = type - vectors[i].first + 1;
            *size = *align = vectors[i].bytes * (n == 3 ? 4 : n);
            return YES;
        }
    }
    // matrices, by columns: 2x2, 2x3, 2x4, 3x2 ...
    const BOOL whole = type >= MTLDataTypeFloat2x2 && type <= MTLDataTypeFloat4x4;
    if (whole || (type >= MTLDataTypeHalf2x2 && type <= MTLDataTypeHalf4x4)) {
        const NSUInteger k = type - (whole ? MTLDataTypeFloat2x2 : MTLDataTypeHalf2x2), columns = 2 + k / 3, rows = 2 + k % 3;
        *align = (whole ? 4 : 2) * (rows == 3 ? 4 : rows);
        *size = columns * *align;
        return YES;
    }
    return NO;
}

/// One of a structure's members, or of an array's elements, which are described alike
struct Member {
    MTLDataType type;
    NSUInteger offset, index;
    MTLStructType *__unsafe_unretained inner;
    MTLArrayType *__unsafe_unretained array;
    MTLPointerType *__unsafe_unretained pointer;
    id __unsafe_unretained details;
};

static id detailsOf(id type, SEL ask)
{
    return [type respondsToSelector:ask] ? ((id (*)(id, SEL))objc_msgSend)(type, ask) : nil;
}

/// Calls `each` for all that a structure has at an index of its own (buffers, textures, samplers, numbers), those in structures and arrays
/// in it too, until it returns YES. An array of numbers has one index. `end` and `align` grow to what the structure needs.
static BOOL walk(struct Member member, NSUInteger *end, NSUInteger *align, BOOL (^each)(struct Member member))
{
    if (member.type == MTLDataTypeStruct && member.inner != nil) {
        for (MTLStructMember *m in member.inner.members) {
            const struct Member part = {.type = m.dataType, .offset = member.offset + m.offset, .index = member.index + m.argumentIndex,
                                        .inner = m.structType, .array = m.arrayType, .pointer = m.pointerType,
                                        .details = detailsOf(m, @selector(indirectArgumentType))};
            if (walk(part, end, align, each)) {
                return YES;
            }
        }
        *end = (*end + *align - 1) / *align * *align; // as large as its members' alignment asks, for one after the other
        return NO;
    }
    if (member.type == MTLDataTypeArray && member.array != nil) {
        MTLArrayType *a = member.array;
        NSUInteger size = 8, by = 8;
        const BOOL number = sizeOf(a.elementType, detailsOf(a, @selector(elementIndirectArgumentType)), &size, &by);
        const NSUInteger stride = a.stride != 0 ? a.stride : size; // (Metal says 0 for textures and the like)
        // An array that descriptors tell of has 0 here for buffers, textures and samplers too, and each still has an index of its own
        const NSUInteger step = a.argumentIndexStride != 0 || number || a.elementType == MTLDataTypeStruct ? a.argumentIndexStride : 1;
        for (NSUInteger k = 0; k < a.arrayLength; k++) {
            const struct Member part = {.type = a.elementType, .offset = member.offset + k * stride, .index = member.index + k * step,
                                        .inner = a.elementStructType, .array = a.elementArrayType, .pointer = a.elementPointerType,
                                        .details = detailsOf(a, @selector(elementIndirectArgumentType))};
            if (number && k > 0 && a.argumentIndexStride == 0) {
                *end = MAX(*end, member.offset + a.arrayLength * stride);
                break;
            }
            if (walk(part, end, align, each)) {
                return YES;
            }
        }
        return NO;
    }
    NSUInteger size = 8, by = 8;
    sizeOf(member.type, member.details, &size, &by); // all else is 64 bits: an address, or a number of a texture or a sampler
    *align = MAX(*align, by);
    *end = MAX(*end, member.offset + size);
    return each != nil && each(member);
}

@implementation BroadcomV3D71ArgumentLayout {
    NSUInteger _length, _alignment;
}

- (instancetype)initWithStructType:(MTLStructType *)type
{
    self = [super init];
    if (self != nil) {
        _structType = type;
        _alignment = 1; // a structure of small numbers is as small as in the functions, which step from one to the next by its size
        walk((struct Member){.type = MTLDataTypeStruct, .inner = type}, &_length, &_alignment, nil);
    }
    return self;
}

- (NSUInteger)encodedLength
{
    return _length;
}

- (NSUInteger)alignment
{
    return _alignment;
}

/// The places are those that the functions' structures have
- (BOOL)bufferLayoutMatchesFrontEndLayout
{
    return YES;
}

/// What is at an index of the structure. NO: nothing.
- (BOOL)member:(struct Member *)member atIndex:(NSUInteger)index
{
    __block struct Member found = {0};
    NSUInteger end = 0, align = 1;
    const BOOL has = walk((struct Member){.type = MTLDataTypeStruct, .inner = _structType}, &end, &align, ^BOOL(struct Member m) {
        found = m;
        return m.index == index;
    });
    *member = found;
    return has;
}

- (NSUInteger)constantOffsetAtIndex:(NSUInteger)index
{
    struct Member member;
    return [self member:&member atIndex:index] ? member.offset : NSUIntegerMax;
}

- (id)bufferLayoutForResourceAtIndex:(NSUInteger)index
{
    struct Member member;
    MTLStructType *inner = [self member:&member atIndex:index] ? member.pointer.elementStructType : nil;
    return inner != nil ? [[BroadcomV3D71ArgumentLayout alloc] initWithStructType:inner] : nil;
}

- (uint32_t)hashSignature
{
    return 0;
}

- (uint32_t)hashOffset
{
    return 0;
}

- (uint32_t)hashMask
{
    return 0;
}

- (uint32_t)hashValue
{
    return 0;
}

@end

#pragma mark The encoder

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

@implementation BroadcomV3D71ArgumentEncoder {
    BroadcomV3D71ArgumentLayout *_layout;
    __unsafe_unretained BroadcomV3D71Device *_ours; // which the base class holds
    BroadcomV3D71Buffer *_buffer;
    NSUInteger _offset;
}

+ (void)load
{
    static const char *const names[] = {"MTLArgumentEncoderSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithLayout:(BroadcomV3D71ArgumentLayout *)layout device:(BroadcomV3D71Device *)device
{
    self = [super initWithLayout:layout device:device];
    if (self != nil) {
        _layout = layout;
        _ours = device;
    }
    return self;
}

- (NSUInteger)encodedLength
{
    return _layout.encodedLength;
}

- (NSUInteger)alignment
{
    return _layout.alignment;
}

- (void)setArgumentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    _buffer = [(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] ? (BroadcomV3D71Buffer *)buffer : nil;
    _offset = offset;
}

- (void)setIndirectArgumentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    [self setArgumentBuffer:buffer offset:offset];
}

- (void)setArgumentBuffer:(id<MTLBuffer>)buffer startOffset:(NSUInteger)start arrayElement:(NSUInteger)element
{
    [self setArgumentBuffer:buffer offset:start + element * _layout.encodedLength];
}

/// 64 bits at an index of the structure, if the buffer has them
- (void)put:(uint64_t)bits atIndex:(NSUInteger)index
{
    struct Member member;
    if (![_layout member:&member atIndex:index]) {
        [_ours say:[NSString stringWithFormat:@"an argument encoder has nothing at index %lu", (unsigned long)index]];
        return;
    }
    const NSUInteger at = _offset + member.offset;
    if (_buffer != nil && at + sizeof(bits) <= _buffer.length) {
        memcpy(_buffer.bytes + at, &bits, sizeof(bits));
    }
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self put:buffer != nil ? buffer.gpuAddress + offset : 0 atIndex:index];
}

- (void)setBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atIndex:(NSUInteger)index
{
    [self put:table != nil ? table.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable> __unsafe_unretained[])tables withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVisibleFunctionTable:tables[i] atIndex:range.location + i];
    }
}

- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self put:texture != nil ? texture.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setTextures:(const id<MTLTexture> __unsafe_unretained[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self put:sampler != nil ? sampler.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setSamplerState:samplers[i] atIndex:range.location + i];
    }
}

// For functions that write lists of commands

- (void)setIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)list atIndex:(NSUInteger)index
{
    [self put:list != nil ? list.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setIndirectCommandBuffers:(const id<MTLIndirectCommandBuffer> __unsafe_unretained[])lists withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setIndirectCommandBuffer:lists[i] atIndex:range.location + i];
    }
}

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)pipeline atIndex:(NSUInteger)index
{
    [self put:pipeline != nil ? pipeline.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setRenderPipelineStates:(const id<MTLRenderPipelineState> __unsafe_unretained[])pipelines withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setRenderPipelineState:pipelines[i] atIndex:range.location + i];
    }
}

- (void)setComputePipelineState:(id<MTLComputePipelineState>)pipeline atIndex:(NSUInteger)index
{
    [self put:pipeline != nil ? pipeline.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setComputePipelineStates:(const id<MTLComputePipelineState> __unsafe_unretained[])pipelines withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setComputePipelineState:pipelines[i] atIndex:range.location + i];
    }
}

- (void)setDepthStencilState:(id<MTLDepthStencilState>)state atIndex:(NSUInteger)index
{
    [self put:state != nil ? state.gpuResourceID._impl : 0 atIndex:index];
}

- (void)setDepthStencilStates:(const id<MTLDepthStencilState> __unsafe_unretained[])states withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setDepthStencilState:states[i] atIndex:range.location + i];
    }
}

- (void *)constantDataAtIndex:(NSUInteger)index
{
    const NSUInteger at = [_layout constantOffsetAtIndex:index];
    return at != NSUIntegerMax && _buffer != nil && _offset + at < _buffer.length ? _buffer.bytes + _offset + at : NULL;
}

- (id<MTLArgumentEncoder>)newArgumentEncoderForBufferAtIndex:(NSUInteger)index
{
    BroadcomV3D71ArgumentLayout *inner = [_layout bufferLayoutForResourceAtIndex:index];
    return inner != nil ? [[BroadcomV3D71ArgumentEncoder alloc] initWithLayout:inner device:_ours] : nil;
}

@end

#pragma clang diagnostic pop

#pragma mark Reflection

/// What the compiler that made a function's library says of what it takes. A function may be asked before its constants are given (it makes
/// no pipeline then): what only some constant switches on is not there for Apple's devices, so it is described with none given.
/// OpenCL's functions come without, and those of Apple's renderer are converted: of them the driver says it.
static NSObject<OS_dispatch_data> *reflectionDataOf(id<MTLFunction> function)
{
    if (function == nil) {
        return nil;
    }
    if (![(id)function respondsToSelector:@selector(reflectionData)]
        || ([(id)function respondsToSelector:@selector(bitcodeType)] && [(id)function bitcodeType] != 0)) {
        return BroadcomV3D71Description((BroadcomV3D71Device *)function.device, function);
    }
    if ([(id)function respondsToSelector:@selector(needsFunctionConstantValues)] && [(id)function needsFunctionConstantValues]
        && [(id)function respondsToSelector:@selector(newSpecializedFunctionWithDescriptor:destinationArchive:functionCache:error:)]) {
        MTLFunctionDescriptor *descriptor = [MTLFunctionDescriptor functionDescriptor];
        descriptor.name = function.name;
        descriptor.constantValues = [MTLFunctionConstantValues new];
        id<MTLFunction> without = [(id)function newSpecializedFunctionWithDescriptor:descriptor destinationArchive:nil functionCache:nil error:NULL];
        NSObject<OS_dispatch_data> *data = [(id)without reflectionData];
        if (data != nil) {
            return data;
        }
    }
    NSObject<OS_dispatch_data> *data = [(id)function reflectionData];
    return data != nil && dispatch_data_get_size(data) != 0 ? data : BroadcomV3D71Description((BroadcomV3D71Device *)function.device, function);
}

/// Gives a reflection what the converter told, under the name that Metal's class keeps it by
static void tell(id reflection, const char *name, id<MTLFunction> function)
{
    NSData *told = function != nil ? BroadcomV3D71Told(function) : nil;
    Ivar place = told != nil && reflection != nil ? class_getInstanceVariable([reflection class], name) : NULL;
    if (place != NULL) {
        object_setIvarWithStrongDefault(reflection, place, told); // which the reflection lets go of when it ends
    }
}

/// Says in a reflection that the vertex function gives its points a size, as Apple's compiler does: the renderer for OpenGL ES asks for that (it is a bit
/// of the reflection's flags) and leaves out every draw of points without it, and says nothing. The function's own words name such an output.
static void tellOfPoints(id reflection, id<MTLFunction> vertex)
{
    static const char output[] = "air.point_size";
    NSData *code = BroadcomV3D71Bitcode(vertex);
    Ivar place = reflection != nil ? class_getInstanceVariable([reflection class], "_flags") : NULL;
    if (place != NULL && code != nil && memmem(code.bytes, code.length, output, sizeof(output) - 1) != NULL) {
        *(uint64_t *)(void *)((uint8_t *)(__bridge void *)reflection + ivar_getOffset(place)) |= 1u << 7;
    }
}

/// Metal's option for what a function made for stitching takes, which it reads in another form than the rest and ends the program over any other
static const NSUInteger kStitching = 0x20000000;

@implementation BroadcomV3D71Reflector

// Metal asks a device's compiler for much else, on ways that this driver does not go: when it puts constants into a function, for flags.
// It was used to no compiler at all, of which all this is 0; so it is of this one.

- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector
{
    return [super methodSignatureForSelector:selector] ?: [NSMethodSignature signatureWithObjCTypes:"q@:"];
}

- (void)forwardInvocation:(NSInvocation *)invocation
{
    int64_t nothing = 0;
    [invocation setReturnValue:&nothing];
}

/// Metal makes the reflection of the data that `handler` gets: the status, the data, the text of an error
- (void)reflectionWithFunction:(id<MTLFunction>)function options:(NSUInteger)options sync:(BOOL)sync pipelineLibrary:(id)library
             completionHandler:(void (^)(NSUInteger, NSObject<OS_dispatch_data> *, NSString *))handler
{
    [self reflectionWithFunction:function options:options sync:sync completionHandler:handler];
}

- (void)reflectionWithFunction:(id<MTLFunction>)function options:(NSUInteger)options sync:(BOOL)sync binaryArchives:(NSArray *)archives
             completionHandler:(void (^)(NSUInteger, NSObject<OS_dispatch_data> *, NSString *))handler
{
    [self reflectionWithFunction:function options:options sync:sync completionHandler:handler];
}

- (void)reflectionWithFunction:(id<MTLFunction>)function options:(NSUInteger)options sync:(BOOL)sync
             completionHandler:(void (^)(NSUInteger, NSObject<OS_dispatch_data> *, NSString *))handler
{
    if ((options & kStitching) != 0) {
        NSObject<OS_dispatch_data> *data = BroadcomV3D71Stitching((BroadcomV3D71Device *)function.device, function);
        if (data == nil) { // Metal lets go of what it got without looking whether it got something: a description of nothing
            static const uint32_t nothing[4] = {0, 12, 0, UINT32_MAX}; // where the arguments end, how many there are
            data = dispatch_data_create(nothing, sizeof(nothing), NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        }
        handler(0, data, nil);
        return;
    }
    handler(0, reflectionDataOf(function), nil);
}

@end

// What a pipeline's functions take. Metal's classes read it from what a compiler gives, and Apple's Metal compiler has written the same into
// the library. The buffers that the vertices come from the function does not name: the pipeline's descriptor has them.

MTLComputePipelineReflection *BroadcomV3D71ReflectionOfKernel(BroadcomV3D71Device *device, MTLComputePipelineDescriptor *descriptor,
                                                              MTLPipelineOption options)
{
    Class class = NSClassFromString(@"MTLComputePipelineReflectionInternal");
    NSObject<OS_dispatch_data> *kernel = reflectionDataOf(descriptor.computeFunction);
    if (kernel == nil || ![class instancesRespondToSelector:@selector(initWithSerializedData:serializedStageInputDescriptor:device:options:flags:)]) {
        return nil;
    }
    NSObject<OS_dispatch_data> *attributes = [descriptor respondsToSelector:@selector(newSerializedComputeDataWithFlags:options:)]
        ? [(id)descriptor newSerializedComputeDataWithFlags:0 options:options] : nil;
    id made = [[class alloc] initWithSerializedData:kernel serializedStageInputDescriptor:attributes device:device options:options flags:0];
    tell(made, "_pluginReturnData", descriptor.computeFunction);
    return made;
}

MTLRenderPipelineReflection *BroadcomV3D71ReflectionOfPipeline(BroadcomV3D71Device *device, MTLRenderPipelineDescriptor *descriptor,
                                                               MTLPipelineOption options)
{
    Class class = NSClassFromString(@"MTLRenderPipelineReflectionInternal");
    NSObject<OS_dispatch_data> *vertex = reflectionDataOf(descriptor.vertexFunction), *fragment = reflectionDataOf(descriptor.fragmentFunction);
    if (vertex == nil || (descriptor.fragmentFunction != nil && fragment == nil)
        || ![class instancesRespondToSelector:@selector(initWithVertexData:fragmentData:serializedVertexDescriptor:device:options:flags:)]) {
        return nil;
    }
    // with the buffers of its attributes, as Metal's own layer for checks asks for them
    const NSUInteger flags = 0x1c;
    NSObject<OS_dispatch_data> *attributes = [descriptor respondsToSelector:@selector(newSerializedVertexDataWithFlags:options:error:)]
        ? [(id)descriptor newSerializedVertexDataWithFlags:flags options:options error:NULL] : nil;
    id made = [[class alloc] initWithVertexData:vertex fragmentData:fragment serializedVertexDescriptor:attributes device:device options:options flags:0];
    tellOfPoints(made, descriptor.vertexFunction);
    tell(made, "_vertexPluginReturnData", descriptor.vertexFunction);
    tell(made, "_fragmentPluginReturnData", descriptor.fragmentFunction);
    return made;
}

MTLRenderPipelineReflection *BroadcomV3D71ReflectionOfMeshes(BroadcomV3D71Device *device, MTLMeshRenderPipelineDescriptor *descriptor, MTLPipelineOption options)
{
    Class class = NSClassFromString(@"MTLRenderPipelineReflectionInternal");
    NSObject<OS_dispatch_data> *object = reflectionDataOf(descriptor.objectFunction), *mesh = reflectionDataOf(descriptor.meshFunction),
                               *fragment = reflectionDataOf(descriptor.fragmentFunction);
    if (mesh == nil || (descriptor.objectFunction != nil && object == nil) || (descriptor.fragmentFunction != nil && fragment == nil)
        || ![class instancesRespondToSelector:@selector(initWithObjectData:meshData:fragmentData:device:options:flags:)]) {
        return nil;
    }
    id made = [[class alloc] initWithObjectData:object meshData:mesh fragmentData:fragment device:device options:options flags:0];
    tell(made, "_objectPluginReturnData", descriptor.objectFunction);
    tell(made, "_meshPluginReturnData", descriptor.meshFunction);
    tell(made, "_fragmentPluginReturnData", descriptor.fragmentFunction);
    return made;
}

MTLRenderPipelineReflection *BroadcomV3D71ReflectionOfTile(BroadcomV3D71Device *device, MTLTileRenderPipelineDescriptor *descriptor, MTLPipelineOption options)
{
    Class class = NSClassFromString(@"MTLRenderPipelineReflectionInternal");
    NSObject<OS_dispatch_data> *tile = reflectionDataOf(descriptor.tileFunction);
    if (tile == nil || ![class instancesRespondToSelector:@selector(initWithTileData:functionType:device:options:flags:)]) {
        return nil;
    }
    return [[class alloc] initWithTileData:tile functionType:descriptor.tileFunction.functionType device:device options:options flags:0];
}

/// What Metal's layer that checks functions while they run (MTL_SHADER_VALIDATION=1) asks of a pipeline about one of its functions. It makes the
/// reflection that the program gets from the first; the rest is of checks that a compiler puts into programs, and this driver's puts in none.
@interface BroadcomV3D71Instrumentation : NSObject
@property (nonatomic) NSObject<OS_dispatch_data> *userReflectionData;
@end

@implementation BroadcomV3D71Instrumentation

- (NSObject<OS_dispatch_data> *)globalConstantsData
{
    return nil;
}

- (NSUInteger)bufferAccessMask
{
    return 0;
}

- (uint32_t)activeThreadgroupMask
{
    return 0;
}

- (uint32_t)threadgroupArgumentOffset
{
    return 0;
}

- (BOOL)hasArgumentBufferInstrumentationFailures
{
    return NO;
}

- (BOOL)hasArgumentLimitsInstrumentationFailures
{
    return NO;
}

- (BOOL)hasGlobalConstantsInstrumentationFailures
{
    return NO;
}

- (NSArray *)linkedDynamicLibraries
{
    return nil;
}

- (void)releaseLinkedDynamicLibraries
{
}

- (NSString *)stringForID:(uint32_t)number
{
    return nil;
}

- (id)debugLocationForID:(uint32_t)number
{
    return nil;
}

- (id)debugSubProgramForID:(uint32_t)number
{
    return nil;
}

@end

id BroadcomV3D71InstrumentationOf(id<MTLFunction> function)
{
    BroadcomV3D71Instrumentation *instrumentation = [BroadcomV3D71Instrumentation new];
    instrumentation.userReflectionData = function != nil ? reflectionDataOf(function) : nil;
    return instrumentation.userReflectionData != nil ? instrumentation : nil;
}
