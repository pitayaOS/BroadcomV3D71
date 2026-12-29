// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71LookingDraw.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71LookingDraw.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Device.h"
#import <fcntl.h>

@implementation BroadcomV3D71LookingDraw {
@public
    NSString *_why, *_name;                       // the second: its fragment function's
    struct BroadcomV3D71Reach _reach;
    struct v3dc_regions _regions;                 // the programs may be gone when somebody asks
    uint32_t _flat[V3DC_FLAG_WORDS], _noPerspective[V3DC_FLAG_WORDS];
    struct BroadcomV3D71Looking _looking;
    BroadcomV3D71KeyedDraw *_keyed;
    id _textures[32];                             // of the fragment program, by its numbers
    NSMutableArray *_others;                      // textures of which it is not known where they are read: a vertex program's, and those that are written
    NSMutableData *_spans;                        // struct Span: the buffers that either program reads
    BOOL _finds;                                  // it reads memory by addresses that it finds
}

- (NSString *)unknown
{
    return _why;
}

@end

static BOOL isOn(void)
{
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        on = BroadcomV3D71IsOn("V3DREGIONS", "v3dregions=0");
    });
    return on;
}

static void addBuffer(BroadcomV3D71LookingDraw *looks, const struct Bound *bound)
{
    if (!bound->bound || bound->ours) { // (nothing is there, or what the program handed over with a call)
        return;
    }
    if (bound->bytes == NULL || bound->length == 0) { // an offset past its end: where it reads nobody knows
        looks->_finds = YES;
    } else {
        const uintptr_t at = (uintptr_t)bound->bytes + (uintptr_t)bound->programsAway;
        const struct Span span = {at, at + (bound->length - 1), NO};
        [looks->_spans appendBytes:&span length:sizeof(span)];
    }
}

/// How a lookup's sampler takes places beyond the texture, as the GPU gets it (uniformsOf:)
static BOOL samplingFor(const struct v3dc_lookup *lookup, const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, struct BroadcomV3D71Asked *asked)
{
    if (lookup->counts) {
        return YES;
    }
    const uint32_t sampler = lookup->sampler % V3DC_NEAREST;
    struct BroadcomV3D71Sampling sampling;
    if (lookup->sampler >= V3DC_ALL_SAMPLER_RECORDS) {
        return NO;
    } else if (sampler >= V3DC_SAMPLERS) {
        if (sampler - V3DC_SAMPLERS >= named->own_sampler_count) {
            return NO;
        }
        sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], named->own_biases[sampler - V3DC_SAMPLERS]);
    } else if (textures->samplers[sampler] != nil) {
        sampling = *textures->samplers[sampler].sampling;
    } else {
        return NO;
    }
    BroadcomV3D71TakeFor(&sampling, lookup->sampler);
    asked->wrap[0] = sampling.wrap[0];
    asked->wrap[1] = sampling.wrap[1];
    asked->pixels = sampling.pixels;
    return sampling.anisotropy <= 1; // (such a filter takes pixels from along a line)
}

@implementation BroadcomV3D71RenderCommandEncoder (LookingDraw)

- (BroadcomV3D71LookingDraw *)looksOf:(const struct BroadcomV3D71Drawing *)drawing reach:(const struct BroadcomV3D71Reach *)reach keyed:(BroadcomV3D71KeyedDraw *)keyed
                              indices:(id<MTLBuffer>)indices
{
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    // A picture may be read as a buffer too, by either program, as attributes or as indices; and a buffer or an image that a program writes it may also read
    const BOOL samples = programs == NULL || (programs->fragment_textures.textures | programs->vertex_textures.textures | programs->fragment_images | programs->vertex_images) != 0
        || programs->fragment_textures.table_count != 0 || programs->vertex_textures.table_count != 0;
    if (!samples && (programs->fragment_buffers | programs->vertex_buffers | programs->fragment_written | programs->vertex_written) == 0 && programs->attribute_count == 0 && indices == nil) {
        return nil;
    }
    BroadcomV3D71LookingDraw *looks = [BroadcomV3D71LookingDraw new];
    looks->_name = _pipeline.descriptor.fragmentFunction.name ?: @"none";
    if (programs == NULL) {
        looks->_why = @"its programs are not known before the job runs";
        return looks;
    }
    if (_pass.layers > 1) {
        looks->_why = @"a pass of several layers";
        return looks;
    }
    if (reach->record == 0) {
        looks->_why = @"a kind of draw whose vertices are not followed";
        return looks;
    }
    looks->_reach = *reach;
    looks->_keyed = keyed;
    looks->_regions = programs->fragment_regions;
    looks->_others = [NSMutableArray array];
    looks->_spans = [NSMutableData data];
    memcpy(looks->_flat, programs->flat, sizeof(looks->_flat));
    memcpy(looks->_noPerspective, programs->no_perspective, sizeof(looks->_noPerspective));
    // What else it reads than textures by its fragments: that may be the memory of a texture too
    looks->_finds = programs->vertex_finds.all || programs->vertex_finds.count != 0 || programs->vertex_takes.all || programs->vertex_takes.count != 0 || programs->fragment_takes.all
        || programs->fragment_takes.count != 0 || ((programs->vertex_written | programs->fragment_written) & V3DC_ELSEWHERE) != 0 || programs->vertex_textures.table_count != 0;
    for (uint32_t i = 0; i < 31; i++) {
        if (((programs->vertex_buffers | programs->vertex_written) >> i & 1) != 0) {
            addBuffer(looks, &_vertexBuffers[i]);
        }
        if (((programs->fragment_buffers | programs->fragment_written) >> i & 1) != 0) {
            addBuffer(looks, &_fragmentBuffers[i]);
        }
        const struct Bound *bound = &_fragmentBuffers[i];
        looks->_looking.buffers[i].address = bound->bound ? bound->address : 0;
        looks->_looking.buffers[i].length = bound->bound ? bound->length : 0;
    }
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        addBuffer(looks, &_vertexBuffers[drawing->attributes[programs->attributes[i].location].buffer]);
    }
    if (indices != nil) {
        BroadcomV3D71Buffer *buffer = (BroadcomV3D71Buffer *)indices;
        const uintptr_t at = (uintptr_t)buffer.bytes + (uintptr_t)buffer.programsAway;
        const struct Span span = {at, at + (MAX(buffer.length, (NSUInteger)1) - 1), NO};
        [looks->_spans appendBytes:&span length:sizeof(span)];
    }
    for (uint32_t i = 0; i < 32; i++) {
        id<MTLTexture> texture = _fragmentNamed->textures[i];
        looks->_textures[i] = (programs->fragment_textures.textures >> i & 1) != 0 ? texture : nil;
        if ((programs->fragment_images >> i & 1) != 0 && texture != nil) {
            [looks->_others addObject:texture];
        }
        if (((programs->vertex_textures.textures | programs->vertex_images) >> i & 1) != 0 && _vertexNamed->textures[i] != nil) {
            [looks->_others addObject:_vertexNamed->textures[i]];
        }
    }
    if (!samples && !looks->_finds && looks->_spans.length == 0) {
        return nil; // all that it reads came with calls
    }
    for (uint32_t i = 0; i < looks->_regions.lookup_count; i++) {
        const struct v3dc_lookup *lookup = &looks->_regions.lookups[i];
        struct BroadcomV3D71Asked *asked = &looks->_looking.asked[i];
        id<MTLTexture> texture = lookup->texture < 32 ? looks->_textures[lookup->texture] : nil;
        const MTLTextureType type = texture.textureType;
        asked->width = (uint32_t)texture.width;
        asked->height = (uint32_t)texture.height;
        // (one with more levels is read at one or two of them, by the slopes of the places)
        asked->understood = texture.mipmapLevelCount == 1 && texture.sampleCount == 1
            && (type == MTLTextureType2D || type == MTLTextureType2DArray || type == MTLTextureType1D || type == MTLTextureType1DArray)
            && samplingFor(lookup, &programs->fragment_textures, _fragmentNamed, asked);
    }
    return looks;
}

@end

#pragma mark When the job runs

static BroadcomV3D71Texture *ownOf(id<MTLTexture> texture)
{
    return [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
}

/// The texture that has the memory, and which of its levels and slices is the first that this one has
static BroadcomV3D71Texture *rootOf(BroadcomV3D71Texture *texture, NSUInteger *level, NSUInteger *slice)
{
    for (BroadcomV3D71Texture *parent; (parent = ownOf(texture.parentTexture)) != nil; texture = parent) {
        *level += texture.parentRelativeLevel;
        *slice += texture.parentRelativeSlice;
    }
    return texture;
}

/// The bytes of a texture, by this program's addresses. NO: nobody has asked yet where they are, so nobody else has them
static BOOL bytesOf(BroadcomV3D71Texture *root, struct Span *span)
{
    BroadcomV3D71Memory *memory = root.memory;
    if (memory == nil || memory.putOff || root.memoryLength == 0) {
        return NO;
    }
    const uintptr_t at = (uintptr_t)memory.contents + root.memoryOffset;
    *span = (struct Span){at, at + (root.memoryLength - 1), NO};
    return YES;
}

/// How another texture lies to one: not over its memory at all; over it, each pixel where the other has the same one; or in another way
enum Lies { kApart, kAlike, kCrossing };
static enum Lies liesTo(BroadcomV3D71Texture *a, BroadcomV3D71Texture *b)
{
    if (a == b) {
        return kAlike;
    }
    struct Span one, other;
    if (!BroadcomV3D71Overlap(a, b) && (!bytesOf(a, &one) || !bytesOf(b, &other) || one.last < other.first || other.last < one.first)) {
        return kApart;
    }
    struct BroadcomV3D71Picture p, q;
    // (each of one picture, or the levels and slices would have to be told apart; and pixels of the same size, or one's are not where the other has the same)
    return a.mipmapLevelCount == 1 && b.mipmapLevelCount == 1 && a.arrayLength == 1 && b.arrayLength == 1 && a.textureType == MTLTextureType2D && b.textureType == MTLTextureType2D
        && [a picture:&p atLevel:0 slice:0 depthPlane:0] && [b picture:&q atLevel:0 slice:0 depthPlane:0] && p.address == q.address && p.rowBytes == q.rowBytes && p.width == q.width
        && p.height == q.height && p.blockRows == 0 && q.blockRows == 0 && p.samples == 1 && q.samples == 1 && a.width == b.width && a.height == b.height
        && BroadcomV3D71BlockOf(a.pixelFormat).bytes == BroadcomV3D71BlockOf(b.pixelFormat).bytes ? kAlike : kCrossing;
}

@implementation BroadcomV3D71Job (LookingDraw)

- (uint32_t)tilesOf:(BroadcomV3D71Texture *)texture level:(NSUInteger)level slice:(NSUInteger)slice width:(uint32_t)width height:(uint32_t)height readBy:(BroadcomV3D71LookingDraw *)draw
               into:(struct BroadcomV3D71Box *)boxes why:(NSString **)why
{
#define UNKNOWN(because) do { if (why != NULL) { *why = (because); } return kBroadcomV3D71Unknown; } while (0)
    if (!isOn()) {
        UNKNOWN(@"switched off");
    }
    if (draw == nil) {
        return 0;
    }
    if (draw->_why != nil) {
        UNKNOWN(draw->_why);
    }
    if (draw->_keyed != nil && !draw->_keyed->same) {
        UNKNOWN(@"it has got other programs");
    }
    // (what a pass writes its vertices and its uniforms may be read from)
    if (self.stored.count != 0 || self.imaged.count != 0 || self.vertexWrites) {
        UNKNOWN(@"its pass writes memory");
    }
    if (draw->_finds) {
        UNKNOWN(@"it reads by addresses out of memory");
    }
    BroadcomV3D71Texture *root = rootOf(texture, &level, &slice);
    struct Span own;
    if (bytesOf(root, &own)) {
        const struct Spans read = spansIn(draw->_spans), one = {.list = &own, .count = 1};
        if (spansMeet(&read, &one)) {
            UNKNOWN(@"it reads the texture's memory as a buffer");
        }
    }
    for (id<MTLTexture> other in draw->_others) {
        NSUInteger ignored[2] = {0, 0};
        BroadcomV3D71Texture *its = ownOf(other);
        if (its == nil || liesTo(rootOf(its, &ignored[0], &ignored[1]), root) != kApart) {
            UNKNOWN(@"its vertices read the texture, or it writes it");
        }
    }
    uint32_t which = 0;
    for (uint32_t k = 0; k < 32; k++) {
        BroadcomV3D71Texture *its = ownOf(draw->_textures[k]);
        if (its == nil) {
            if (draw->_textures[k] != nil) {
                UNKNOWN(@"it samples a texture that is not ours");
            }
            continue;
        }
        NSUInteger itsLevel = 0, itsSlice = 0;
        BroadcomV3D71Texture *itsRoot = rootOf(its, &itsLevel, &itsSlice);
        const enum Lies lies = liesTo(itsRoot, root);
        if (lies == kApart || (draw->_regions.told && draw->_regions.textures[k] == V3DC_REGION_NONE)) {
            continue;
        }
        if (lies == kCrossing) {
            UNKNOWN(@"it samples the texture's memory in another shape");
        }
        const NSUInteger slices = (its.textureType == MTLTextureTypeCube || its.textureType == MTLTextureTypeCubeArray ? 6 : 1) * MAX(its.arrayLength, (NSUInteger)1);
        if (its.textureType != MTLTextureType3D && root.textureType != MTLTextureType3D
            && (level < itsLevel || level >= itsLevel + its.mipmapLevelCount || slice < itsSlice || slice >= itsSlice + slices)) {
            continue;
        }
        if (!draw->_regions.told || draw->_regions.textures[k] == V3DC_REGION_UNKNOWN) {
            UNKNOWN(@"its function looks where only it knows");
        }
        if (its.width != MAX(root.width >> itsLevel, (NSUInteger)1) || its.height != MAX(root.height >> itsLevel, (NSUInteger)1)) {
            UNKNOWN(@"it samples the texture's memory in another shape");
        }
        for (uint32_t i = 0; i < draw->_regions.lookup_count; i++) {
            if (draw->_regions.lookups[i].texture == k) {
                which |= 1u << i;
                if (!draw->_looking.asked[i].understood) {
                    UNKNOWN(@"a texture of several levels, or a sampler of a kind that is not followed");
                }
            }
        }
    }
    if (which == 0) {
        return 0;
    }
    draw->_looking.regions = &draw->_regions;
    draw->_looking.flat = draw->_flat;
    draw->_looking.noPerspective = draw->_noPerspective;
    struct Looks looks = {.kept = self.resources, .seen = CFSetCreateMutable(NULL, 0, NULL)};
    const uint32_t count = BroadcomV3D71Regions(&draw->_reach, &draw->_looking, which, BroadcomV3D71LookedAt, &looks, boxes);
    CFRelease(looks.seen);
    if (count == kBroadcomV3D71Unknown) {
        UNKNOWN(@"its vertices or its uniforms cannot be followed");
    }
#undef UNKNOWN
    if (width <= 1 && height <= 1) {
        return count;
    }
    // Two pixels apart may be one tile: put together again
    struct BroadcomV3D71Box tiles[kBroadcomV3D71MostRegions];
    uint32_t all = 0;
    for (uint32_t i = 0; i < count; i++) {
        const struct BroadcomV3D71Box b = {.left = (uint16_t)(boxes[i].left / width), .top = (uint16_t)(boxes[i].top / height), .right = (uint16_t)((boxes[i].right + width - 1) / width),
                                           .bottom = (uint16_t)((boxes[i].bottom + height - 1) / height)};
        all = BroadcomV3D71AddRegion(tiles, all, b);
    }
    memcpy(boxes, tiles, all * sizeof(*tiles));
    return all;
}

#pragma mark For tools

static const char *readsFile(void)
{
    static const char *file;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *named = getenv("V3DREADS");
        file = named != NULL ? strdup(named) : NULL;
    });
    return file;
}

BOOL BroadcomV3D71TellsReads(void)
{
    return readsFile() != NULL;
}

- (void)tellsReads
{
    if (self.looking.count == 0 || readsFile() == NULL) {
        return;
    }
    // Lines "texture <memory> <the GPU's address> <the level there>", then for each draw and texture "draw <record> <memory> <which texture> <function>" and "unknown <why>", or its rectangles: left, top, and one
    // past the last. <memory> is one name for a level and slice, whatever textures and views have it
    NSMutableString *text = [NSMutableString stringWithString:@"pass\n"];
    struct Seen {
        __unsafe_unretained BroadcomV3D71Texture *texture;
        NSUInteger level;
    };
    NSMutableData *seen = [NSMutableData data];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (BroadcomV3D71Texture *texture in self.sampled) {
        struct BroadcomV3D71Sampled sampled;
        if ([texture sampled:&sampled] == nil) {
            continue;
        }
        NSUInteger level = 0, slice = 0;
        BroadcomV3D71Texture *root = rootOf(texture, &level, &slice);
        struct Span bytes;
        const uintptr_t at = bytesOf(root, &bytes) ? bytes.first : (uintptr_t)(__bridge void *)root;
        for (NSUInteger k = 0; k < texture.mipmapLevelCount; k++) {
            const struct Seen one = {texture, k};
            [seen appendBytes:&one length:sizeof(one)];
            [names addObject:[NSString stringWithFormat:@"%lx.%lu.%lu", at, (unsigned long)(level + k), (unsigned long)slice]];
            [text appendFormat:@"texture %@ %x %lu\n", names.lastObject, sampled.address & ~63u, (unsigned long)(sampled.baseLevel + k)];
        }
    }
    const struct Seen *all = seen.bytes;
    for (BroadcomV3D71LookingDraw *draw in self.looking) {
        for (NSUInteger n = 0; n < names.count; n++) {
            struct BroadcomV3D71Box boxes[kBroadcomV3D71MostRegions];
            NSString *why = nil;
            const uint32_t count = [self tilesOf:all[n].texture level:all[n].level slice:0 width:1 height:1 readBy:draw into:boxes why:&why];
            [text appendFormat:@"draw %x %@ %lu %@", draw->_reach.record, names[n], (unsigned long)n, draw->_name];
            if (count == kBroadcomV3D71Unknown) {
                [text appendFormat:@" unknown %@\n", why];
                continue;
            }
            for (uint32_t i = 0; i < count; i++) {
                [text appendFormat:@" %u,%u,%u,%u", boxes[i].left, boxes[i].top, boxes[i].right, boxes[i].bottom];
            }
            [text appendString:@"\n"];
        }
    }
    const int file = open(readsFile(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (file < 0 || write(file, bytes.bytes, bytes.length) != (ssize_t)bytes.length) {
        NSLog(@"BroadcomV3D71: V3DREADS: cannot write to %s", readsFile());
    }
    if (file >= 0) {
        close(file);
    }
}

@end
