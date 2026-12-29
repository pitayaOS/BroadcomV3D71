// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Blit.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Blit.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71CommandList.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Counters.h"
#import "BroadcomV3D71Pixels.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Unpacked.h"

// Metal's base class has part of the protocol, which the compiler cannot know; and what is not written here is answered by
// +resolveInstanceMethod: below.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

static const char *const kProtocols[] = {"MTLBlitCommandEncoder", "MTLBlitCommandEncoderSPI", "MTLCommandEncoder", "MTLCommandEncoderSPI"};

/// The bytes of one of our buffers from `offset` on, of which there are at least `length`; NULL otherwise
static char *bufferBytes(id<MTLBuffer> buffer, NSUInteger offset, NSUInteger length)
{
    if (![buffer isKindOfClass:[BroadcomV3D71Buffer class]] || offset > buffer.length || length > buffer.length - offset) {
        return NULL;
    }
    return (char *)[(BroadcomV3D71Buffer *)buffer bytes] + offset;
}

/// Whether the CPU's caches hold the bytes of one of our buffers
static BOOL isCached(id<MTLBuffer> buffer)
{
    BroadcomV3D71Memory *memory = ((BroadcomV3D71Buffer *)buffer).memory;
    return memory.programs && !memory.uncached;
}

/// Not in Metal's headers: Apple's OpenGL ES has it on a copy from a stencil into a texture of R8Uint, to draw with it. The bytes of a pixel are taken as they are, whatever they are
/// in the one texture and in the other
enum { kBytesAsTheyAre = 1 << 29 };

/// What a copy with these options takes of a texture. How many parts: 0 for options that do not go with its format.
static unsigned partsOf(BroadcomV3D71Texture *texture, MTLBlitOption options, enum BroadcomV3D71PartKind parts[2])
{
    const BOOL depth = (options & MTLBlitOptionDepthFromDepthStencil) != 0, stencil = (options & MTLBlitOptionStencilFromDepthStencil) != 0;
    if (options == MTLBlitOptionRowLinearPVRTC) { // rows in the buffer, which the copy makes: it is of whole levels alone
        parts[0] = kBroadcomV3D71Pixels;
        return BroadcomV3D71IsPVRTC(texture.pixelFormat);
    }
    if ((options & ~(MTLBlitOption)(MTLBlitOptionDepthFromDepthStencil | MTLBlitOptionStencilFromDepthStencil)) != 0) {
        return 0;
    }
    unsigned count = 0;
    switch (texture.pixelFormat) {
    case MTLPixelFormatDepth32Float_Stencil8:
        if (depth || !stencil) {
            parts[count++] = kBroadcomV3D71Depth;
        }
        if (stencil || !depth) {
            parts[count++] = kBroadcomV3D71Stencil;
        }
        return count;
    case MTLPixelFormatStencil8: case MTLPixelFormatX32_Stencil8:
        parts[0] = kBroadcomV3D71Stencil;
        return !depth;
    case (MTLPixelFormat)kBroadcomV3D71Planes: case (MTLPixelFormat)kBroadcomV3D71PlanesCurved:
        parts[count++] = kBroadcomV3D71Pixels;
        parts[count++] = kBroadcomV3D71Alpha;
        return depth || stencil ? 0 : count;
    case MTLPixelFormatDepth32Float: case MTLPixelFormatDepth16Unorm:
        parts[0] = kBroadcomV3D71Pixels;
        return !stencil;
    default:
        parts[0] = kBroadcomV3D71Pixels;
        return !depth && !stencil;
    }
}

/// A copy when its command buffer's turn comes; `buffer` hears of one for which there is no memory
static void copyPart(const struct BroadcomV3D71Part *to, const struct BroadcomV3D71Part *from, BroadcomV3D71CommandBuffer *buffer)
{
    if (!BroadcomV3D71CopyPart(to, from)) {
        [buffer lacks:@"a copy is left out: there was no memory for the samples or the blocks of a picture" code:MTLCommandBufferErrorOutOfMemory];
    }
}

@implementation BroadcomV3D71BlitCommandEncoder {
    BroadcomV3D71CommandBuffer *_buffer;
    NSMutableArray<void (^)(void)> *_copies; // in the order of their encoding
    NSMutableArray *_resources;              // what they read and write
    BOOL _ended;
}

+ (void)load
{
    static const char *const names[] = {"MTLBlitCommandEncoderSPI", "MTLCommandEncoderSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    return BroadcomV3D71AnswerNothing(self, selector, kProtocols, sizeof(kProtocols) / sizeof(kProtocols[0])) || [super resolveInstanceMethod:selector];
}

- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer
{
    self = [super initWithCommandBuffer:buffer];
    if (self != nil) {
        _buffer = buffer;
        _copies = [NSMutableArray new];
        _resources = [NSMutableArray new];
    }
    return self;
}

/// A copy that cannot be made is left out: said to the log, once in the same words, and to the program by the command buffer's error.
- (void)refuse:(NSString *)what
{
    static NSMutableSet<NSString *> *said;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        said = [NSMutableSet set];
    });
    NSString *text = [@"a copy is left out: " stringByAppendingString:what];
    BOOL known;
    @synchronized(said) {
        known = [said containsObject:what];
        if (!known && said.count < 512) {
            [said addObject:what];
        }
    }
    if (!known) {
        [(BroadcomV3D71Device *)_buffer.device say:text];
    }
    [_buffer lacks:text];
}

- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)sourceOffset toBuffer:(id<MTLBuffer>)destination
     destinationOffset:(NSUInteger)destinationOffset size:(NSUInteger)size
{
    if (bufferBytes(source, sourceOffset, size) == NULL || bufferBytes(destination, destinationOffset, size) == NULL) {
        [self refuse:@"from buffer to buffer, past an end"];
        return;
    }
    [_resources addObjectsFromArray:@[source, destination]];
    [_copies addObject:^{
        memmove(bufferBytes(destination, destinationOffset, size), bufferBytes(source, sourceOffset, size), size);
        [(BroadcomV3D71Buffer *)destination contentsChanged];
    }];
}

- (void)fillBuffer:(id<MTLBuffer>)buffer range:(NSRange)range value:(uint8_t)value
{
    if (bufferBytes(buffer, range.location, range.length) == NULL) {
        [self refuse:@"a buffer's filling, past its end"];
        return;
    }
    [_resources addObject:buffer];
    [_copies addObject:^{
        memset(bufferBytes(buffer, range.location, range.length), value, range.length);
        [(BroadcomV3D71Buffer *)buffer contentsChanged];
    }];
}

/// Times that were taken, 8 bytes each, as they are when the copy is made
- (void)resolveCounters:(id<MTLCounterSampleBuffer>)samples inRange:(NSRange)range destinationBuffer:(id<MTLBuffer>)buffer
      destinationOffset:(NSUInteger)offset
{
    if (![samples isKindOfClass:[BroadcomV3D71CounterSamples class]] || range.location > samples.sampleCount || range.length > samples.sampleCount - range.location
        || bufferBytes(buffer, offset, range.length * sizeof(uint64_t)) == NULL) {
        [self refuse:@"counters into a buffer, past an end"];
        return;
    }
    [_resources addObject:buffer];
    [_copies addObject:^{
        [[samples resolveCounterRange:range] getBytes:bufferBytes(buffer, offset, range.length * sizeof(uint64_t)) length:range.length * sizeof(uint64_t)];
        [(BroadcomV3D71Buffer *)buffer contentsChanged];
    }];
}

// How often functions read each tile of a sparse texture. There are none, so nobody counts; and the buffer would keep what is in it.

- (void)getTextureAccessCounters:(id<MTLTexture>)texture region:(MTLRegion)region mipLevel:(NSUInteger)level slice:(NSUInteger)slice resetCounters:(BOOL)reset
                  countersBuffer:(id<MTLBuffer>)buffer countersBufferOffset:(NSUInteger)offset
{
    [self refuse:@"counters of what is read of a texture, which this GPU has not"];
}

- (void)resetTextureAccessCounters:(id<MTLTexture>)texture region:(MTLRegion)region mipLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    [self refuse:@"counters of what is read of a texture set back, which this GPU has not"];
}

/// Four bytes over and over
- (void)fillBuffer:(id<MTLBuffer>)buffer range:(NSRange)range pattern4:(uint32_t)pattern
{
    if (bufferBytes(buffer, range.location, range.length) == NULL) {
        [self refuse:@"a buffer's filling with a pattern, past its end"];
        return;
    }
    [_resources addObject:buffer];
    [_copies addObject:^{
        char *to = bufferBytes(buffer, range.location, range.length);
        const NSUInteger whole = range.length / 4 * 4;
        memset_pattern4(to, &pattern, whole);
        memcpy(to + whole, &pattern, range.length - whole);
        [(BroadcomV3D71Buffer *)buffer contentsChanged];
    }];
}

/// A depth or a stencil in each pixel of a region, of one sample
- (void)fill:(BroadcomV3D71Texture *)to level:(NSUInteger)level slice:(NSUInteger)slice region:(MTLRegion)region kind:(enum BroadcomV3D71PartKind)kind value:(const void *)value
{
    struct BroadcomV3D71Part part;
    if (to.sampleCount != 1 || ![to part:&part kind:kind region:region level:level slice:slice]) {
        [self refuse:[NSString stringWithFormat:@"a texture's filling with a depth or a stencil, format %lu, %lux%lu pixels, %lu samples", (unsigned long)to.pixelFormat,
                                                (unsigned long)region.size.width, (unsigned long)region.size.height, (unsigned long)to.sampleCount]];
        return;
    }
    uint8_t pattern[16];
    for (NSUInteger i = 0; i < sizeof(pattern); i++) {
        pattern[i] = ((const uint8_t *)value)[i % part.pixelBytes];
    }
    NSData *sixteen = [NSData dataWithBytes:pattern length:sizeof(pattern)];
    __weak BroadcomV3D71CommandBuffer *buffer = _buffer; // which has the copies
    [_resources addObject:to];
    [_copies addObject:^{
        [to bringRows];
        const NSUInteger line = part.width * part.pixelBytes; // one line, over and over
        uint8_t *lines = malloc(MAX(line, 1u) * part.height);
        if (lines == NULL) {
            [buffer lacks:@"a copy is left out: there was no memory for a texture's filling" code:MTLCommandBufferErrorOutOfMemory];
            return;
        }
        memset_pattern16(lines, sixteen.bytes, line * part.height); // (a line is whole pixels, and 16 bytes are)
        const struct BroadcomV3D71Part from = {.bytes = lines, .pixelBytes = part.pixelBytes, .rowBytes = line, .width = part.width, .height = part.height, .depth = 1};
        copyPart(&part, &from, buffer);
        free(lines);
        [to contentsChangedIn:region level:level slice:slice by:kBroadcomV3D71Filled];
    }];
}

/// The same bytes for each pixel of a region
- (void)fill:(id<MTLTexture>)texture level:(NSUInteger)level slice:(NSUInteger)slice region:(MTLRegion)region pixel:(const uint8_t *)pixel
       bytes:(NSUInteger)bytes
{
    BroadcomV3D71Texture *to = [texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
    struct BroadcomV3D71Part part;
    if (bytes == 0 || bytes != BroadcomV3D71BytesPerPixel(to.pixelFormat)
        || ![to part:&part kind:kBroadcomV3D71Pixels region:region level:level slice:slice] || part.blockRows != 0) {
        [self refuse:[NSString stringWithFormat:@"a texture's filling, format %lu, %lux%lux%lu pixels, %lu samples", (unsigned long)texture.pixelFormat,
                                                (unsigned long)region.size.width, (unsigned long)region.size.height,
                                                (unsigned long)region.size.depth, (unsigned long)texture.sampleCount]];
        return;
    }
    uint8_t pattern[16];
    for (NSUInteger i = 0; i < sizeof(pattern); i++) {
        pattern[i] = pixel[i % bytes];
    }
    NSData *sixteen = [NSData dataWithBytes:pattern length:sizeof(pattern)];
    [_resources addObject:to];
    [_copies addObject:^{
        [to bringRows];
        for (NSUInteger z = 0; z < part.depth; z++) {
            for (NSUInteger y = 0; y < part.height; y++) {
                memset_pattern16(part.bytes + part.imageBytes * z + part.rowBytes * y, sixteen.bytes, part.width * bytes);
            }
        }
        [to contentsChangedIn:region level:level slice:slice by:kBroadcomV3D71Filled];
    }];
}

- (void)fillTexture:(id<MTLTexture>)texture level:(NSUInteger)level slice:(NSUInteger)slice region:(MTLRegion)region color:(MTLClearColor)colour
{
    [self fillTexture:texture level:level slice:slice region:region color:colour pixelFormat:texture.pixelFormat];
}

/// The colour as a texture of `format` has it, which a view of this one would be
- (void)fillTexture:(id<MTLTexture>)texture level:(NSUInteger)level slice:(NSUInteger)slice region:(MTLRegion)region color:(MTLClearColor)colour
        pixelFormat:(MTLPixelFormat)format
{
    uint8_t pixel[16];
    const NSUInteger bytes = BroadcomV3D71PixelOfColour(format, colour, pixel);
    if (bytes == 0 && format == texture.pixelFormat && [texture isKindOfClass:[BroadcomV3D71Texture class]]) {
        // Red is the depth, or the stencil. Which number would be the stencil beside a depth nothing says, so that is refused.
        const float depth = (float)colour.red;
        const uint16_t sixteen = (uint16_t)(fmin(fmax(colour.red, 0), 1) * 65535 + 0.5);
        const uint8_t stencil = (uint8_t)fmin(fmax(colour.red, 0), 255);
        const void *value = format == MTLPixelFormatDepth32Float ? (const void *)&depth : format == MTLPixelFormatDepth16Unorm ? (const void *)&sixteen
            : format == MTLPixelFormatStencil8 || format == MTLPixelFormatX32_Stencil8 ? &stencil : NULL;
        if (value != NULL) {
            [self fill:(BroadcomV3D71Texture *)texture level:level slice:slice region:region
                  kind:value == (const void *)&stencil ? kBroadcomV3D71Stencil : kBroadcomV3D71Pixels value:value];
            return;
        }
    }
    [self fill:texture level:level slice:slice region:region pixel:pixel bytes:bytes];
    struct BroadcomV3D71Part alphas;
    BroadcomV3D71Texture *to = (BroadcomV3D71Texture *)texture;
    if (BroadcomV3D71HasPlanes(format) && [texture isKindOfClass:[BroadcomV3D71Texture class]]
        && [to part:&alphas kind:kBroadcomV3D71Alpha region:region level:level slice:slice]) {
        uint8_t alpha[16];
        BroadcomV3D71PixelOfColour(MTLPixelFormatA8Unorm, colour, alpha);
        const uint8_t value = alpha[0];
        [_copies addObject:^{
            [to bringRows];
            for (NSUInteger y = 0; y < alphas.height; y++) {
                memset(alphas.bytes + alphas.rowBytes * y, value, alphas.width);
            }
            [to contentsChangedIn:region level:level slice:slice by:kBroadcomV3D71Filled];
        }];
    }
}

/// `length` bytes for each pixel, or fewer than it has: then they are repeated in it
- (void)fillTexture:(id<MTLTexture>)texture level:(NSUInteger)level slice:(NSUInteger)slice region:(MTLRegion)region bytes:(const void *)bytes
             length:(NSUInteger)length
{
    uint8_t pixel[16] = {0};
    for (NSUInteger i = 0; i < sizeof(pixel) && length != 0; i++) {
        pixel[i] = ((const uint8_t *)bytes)[i % length];
    }
    if (texture.pixelFormat == MTLPixelFormatStencil8 && length != 0 && [texture isKindOfClass:[BroadcomV3D71Texture class]]) {
        [self fill:(BroadcomV3D71Texture *)texture level:level slice:slice region:region kind:kBroadcomV3D71Stencil value:pixel];
        return;
    }
    [self fill:texture level:level slice:slice region:region pixel:pixel bytes:length == 0 ? 0 : BroadcomV3D71BytesPerPixel(texture.pixelFormat)];
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)sourceSlice sourceLevel:(NSUInteger)sourceLevel
           sourceOrigin:(MTLOrigin)sourceOrigin sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination
       destinationSlice:(NSUInteger)destinationSlice destinationLevel:(NSUInteger)destinationLevel destinationOrigin:(MTLOrigin)destinationOrigin
{
    [self copyFromTexture:source sourceSlice:sourceSlice sourceLevel:sourceLevel sourceOrigin:sourceOrigin sourceSize:size toTexture:destination
         destinationSlice:destinationSlice destinationLevel:destinationLevel destinationOrigin:destinationOrigin options:MTLBlitOptionNone];
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)sourceSlice sourceLevel:(NSUInteger)sourceLevel
           sourceOrigin:(MTLOrigin)sourceOrigin sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination
       destinationSlice:(NSUInteger)destinationSlice destinationLevel:(NSUInteger)destinationLevel destinationOrigin:(MTLOrigin)destinationOrigin
                options:(MTLBlitOption)options
{
    if (![source isKindOfClass:[BroadcomV3D71Texture class]] || ![destination isKindOfClass:[BroadcomV3D71Texture class]]) {
        [self refuse:@"between textures that are not this device's"];
        return;
    }
    BroadcomV3D71Texture *from = (BroadcomV3D71Texture *)source, *to = (BroadcomV3D71Texture *)destination;
    enum BroadcomV3D71PartKind kinds[2], toKinds[2];
    const BOOL raw = (options & kBytesAsTheyAre) != 0;
    options &= ~(MTLBlitOption)kBytesAsTheyAre;
    const unsigned count = partsOf(from, options, kinds);
    BOOL fits = count != 0 && partsOf(to, options, toKinds) == count && from.sampleCount == to.sampleCount;
    struct BroadcomV3D71Part in[2], out[2];
    for (unsigned i = 0; i < count && fits; i++) {
        fits = (kinds[i] == toKinds[i] || (raw && count == 1)) && [from part:&in[i] kind:kinds[i] region:(MTLRegion){sourceOrigin, size} level:sourceLevel slice:sourceSlice]
            && [to part:&out[i] kind:toKinds[i] region:(MTLRegion){destinationOrigin, size} level:destinationLevel slice:destinationSlice]
            && in[i].pixelBytes == out[i].pixelBytes
            // blocks of the same bytes can have other pixels, and a region that does not begin at a block has more of them
            && in[i].width == out[i].width && in[i].height == out[i].height && in[i].depth == out[i].depth;
    }
    if (!fits) {
        [self refuse:[NSString stringWithFormat:@"from texture to texture, formats %lu and %lu, %lu and %lu samples, %lux%lux%lu pixels, options %lu",
                                                (unsigned long)from.pixelFormat, (unsigned long)to.pixelFormat, (unsigned long)from.sampleCount,
                                                (unsigned long)to.sampleCount, (unsigned long)size.width, (unsigned long)size.height,
                                                (unsigned long)size.depth, (unsigned long)options | (raw ? kBytesAsTheyAre : 0)]];
        return;
    }
    [_resources addObjectsFromArray:@[from, to]];
    __weak BroadcomV3D71CommandBuffer *buffer = _buffer; // which has the copies
    for (unsigned i = 0; i < count; i++) {
        const struct BroadcomV3D71Part a = in[i], b = out[i];
        [_copies addObject:^{
            [from bringRows];
            [to bringRows];
            copyPart(&b, &a, buffer);
            [to contentsChangedIn:(MTLRegion){destinationOrigin, size} level:destinationLevel slice:destinationSlice by:kBroadcomV3D71FromTexture];
        }];
    }
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)sourceSlice sourceLevel:(NSUInteger)sourceLevel
              toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)destinationSlice destinationLevel:(NSUInteger)destinationLevel
             sliceCount:(NSUInteger)slices levelCount:(NSUInteger)levels
{
    for (NSUInteger level = 0; level < levels; level++) {
        const MTLSize size = {MAX(source.width >> (sourceLevel + level), (NSUInteger)1), MAX(source.height >> (sourceLevel + level), (NSUInteger)1),
                              MAX(source.depth >> (sourceLevel + level), (NSUInteger)1)};
        for (NSUInteger slice = 0; slice < slices; slice++) {
            [self copyFromTexture:source sourceSlice:sourceSlice + slice sourceLevel:sourceLevel + level sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:size toTexture:destination destinationSlice:destinationSlice + slice destinationLevel:destinationLevel + level
                destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
    }
}

static NSUInteger slicesOf(id<MTLTexture> texture)
{
    const MTLTextureType type = texture.textureType;
    return (type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray ? 6 : 1) * MAX(texture.arrayLength, (NSUInteger)1);
}

/// The levels that the two have in the same size, as Apple's drivers copy them: from the largest of those on. None: nothing.
- (void)copyFromTexture:(id<MTLTexture>)source toTexture:(id<MTLTexture>)destination
{
    const NSUInteger levels = source.mipmapLevelCount, toLevels = destination.mipmapLevelCount;
    NSUInteger level = 0, toLevel = 0;
    while (level < levels && toLevel < toLevels) {
        const NSUInteger width = MAX(source.width >> level, (NSUInteger)1), toWidth = MAX(destination.width >> toLevel, (NSUInteger)1);
        const NSUInteger height = MAX(source.height >> level, (NSUInteger)1), toHeight = MAX(destination.height >> toLevel, (NSUInteger)1);
        if (width == toWidth && height == toHeight) {
            [self copyFromTexture:source sourceSlice:0 sourceLevel:level toTexture:destination destinationSlice:0 destinationLevel:toLevel
                       sliceCount:MIN(slicesOf(source), slicesOf(destination)) levelCount:MIN(levels - level, toLevels - toLevel)];
            return;
        }
        if (width > toWidth || height > toHeight) {
            level++;
        } else {
            toLevel++;
        }
    }
}

/// The two ends of a copy between a buffer and a texture: the texture's one part that the options name, and the buffer's lines, which
/// have that part's bytes a pixel (4 of a depth, 1 of a stencil). Of several samples a pixel the buffer has all of a pixel one after the other, as Apple's
/// GPUs do: OpenGL takes a stencil out of a picture of four so (glBlitFramebuffer). NO: one of them has not what the copy asks for.
- (BOOL)lines:(struct BroadcomV3D71Part *)lines ofBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset rowBytes:(NSUInteger)row
   imageBytes:(NSUInteger)image part:(struct BroadcomV3D71Part *)part ofTexture:(id<MTLTexture>)texture region:(MTLRegion)region
        level:(NSUInteger)level slice:(NSUInteger)slice options:(MTLBlitOption)options
{
    BroadcomV3D71Texture *ours = [texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
    enum BroadcomV3D71PartKind kinds[2];
    // of a colour with its alpha apart a buffer gets the colour, and gives it, as on Apple's GPUs
    if (ours == nil || partsOf(ours, options, kinds) != (BroadcomV3D71HasPlanes(ours.pixelFormat) ? 2 : 1)
        || ![ours part:part kind:kinds[0] region:region level:level slice:slice]) {
        return NO;
    }
    if (BroadcomV3D71IsPVRTC(ours.pixelFormat)) {
        // Its level is one row of blocks (Texture.m). What the buffer has is said by the bytes of its lines and not by MTLBlitOptionRowLinearPVRTC, on an Apple M4:
        // rows of blocks, or, with 0, the blocks in turns with the bits of the column first, which is another order than -replaceRegion: takes
        const NSUInteger wide = BroadcomV3D71BlockOf(ours.pixelFormat).width, across = MAX((ours.width >> level) / wide, 2u), down = part->width / across, bytes = across * part->pixelBytes;
        const BOOL column = row == 0 && wide == 8 && (ours.width >> level) < 16; // two blocks, one below the other, and as many that say nothing: as in memory
        image = row == 0 ? bytes * down : row * (down - 1) + bytes;
        *lines = (struct BroadcomV3D71Part){.bytes = (uint8_t *)bufferBytes(buffer, offset, image), .pixelBytes = part->pixelBytes, .rowBytes = column ? image : row, .imageBytes = image,
                                            .width = column ? part->width : across, .height = column ? 1 : down, .depth = 1};
        return lines->bytes != NULL && (row == 0 || row >= bytes);
    }
    const uint32_t samples = ours.sampleCount > 1 ? (uint32_t)ours.sampleCount : 0; // (such a part is twice the pixels each way, of 2 samples too)
    const NSUInteger line = (samples != 0 ? part->width / 2 * samples : part->width) * part->pixelBytes, rows = samples != 0 ? part->height / 2 : part->height;
    row = row != 0 ? row : line;
    image = image != 0 ? image : row * rows;
    const NSUInteger bytes = line == 0 || rows == 0 || part->depth == 0 ? 0 : image * (part->depth - 1) + row * (rows - 1) + line;
    *lines = (struct BroadcomV3D71Part){.bytes = (uint8_t *)bufferBytes(buffer, offset, bytes), .pixelBytes = part->pixelBytes, .rowBytes = row,
                                        .imageBytes = image, .width = part->width, .height = part->height, .depth = part->depth, .samples = samples};
    return lines->bytes != NULL && row >= line;
}

- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)offset sourceBytesPerRow:(NSUInteger)sourceRow
   sourceBytesPerImage:(NSUInteger)sourceImage sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice
      destinationLevel:(NSUInteger)level destinationOrigin:(MTLOrigin)origin options:(MTLBlitOption)options
{
    struct BroadcomV3D71Part in, out;
    if (![self lines:&in ofBuffer:source offset:offset rowBytes:sourceRow imageBytes:sourceImage part:&out ofTexture:destination
              region:(MTLRegion){origin, size} level:level slice:slice options:options]) {
        [self refuse:[NSString stringWithFormat:@"from buffer to texture, format %lu, %lu samples, %lux%lux%lu pixels, options %lu", (unsigned long)destination.pixelFormat,
                                                (unsigned long)destination.sampleCount, (unsigned long)size.width, (unsigned long)size.height, (unsigned long)size.depth, (unsigned long)options]];
        return;
    }
    [_resources addObjectsFromArray:@[source, destination]];
    const BOOL turns = BroadcomV3D71IsPVRTC(destination.pixelFormat);
    __weak BroadcomV3D71CommandBuffer *buffer = _buffer; // which has the copies
    const BOOL cached = isCached(source);
    [_copies addObject:^{
        BroadcomV3D71Texture *const to = (BroadcomV3D71Texture *)destination;
        if (!turns && [to movePastRows:(MTLRegion){origin, size} level:level slice:slice lines:&in cached:cached toTexture:YES by:kBroadcomV3D71FromBuffer]) {
            return;
        }
        [to bringRows];
        if (turns && in.height > 1) {
            BroadcomV3D71PVRTCRows(in.bytes, out.bytes, (uint32_t)in.width, (uint32_t)in.height, in.rowBytes, 0);
        } else {
            copyPart(&out, &in, buffer);
        }
        [(BroadcomV3D71Texture *)destination contentsChangedIn:(MTLRegion){origin, size} level:level slice:slice by:kBroadcomV3D71FromBuffer];
    }];
}

- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)offset sourceBytesPerRow:(NSUInteger)sourceRow
   sourceBytesPerImage:(NSUInteger)sourceImage sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice
      destinationLevel:(NSUInteger)level destinationOrigin:(MTLOrigin)origin
{
    [self copyFromBuffer:source sourceOffset:offset sourceBytesPerRow:sourceRow sourceBytesPerImage:sourceImage sourceSize:size toTexture:destination
        destinationSlice:slice destinationLevel:level destinationOrigin:origin options:MTLBlitOptionNone];
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)slice sourceLevel:(NSUInteger)level sourceOrigin:(MTLOrigin)origin
             sourceSize:(MTLSize)size toBuffer:(id<MTLBuffer>)destination destinationOffset:(NSUInteger)offset
    destinationBytesPerRow:(NSUInteger)destinationRow destinationBytesPerImage:(NSUInteger)destinationImage options:(MTLBlitOption)options
{
    struct BroadcomV3D71Part in, out;
    if (![self lines:&out ofBuffer:destination offset:offset rowBytes:destinationRow imageBytes:destinationImage part:&in ofTexture:source
              region:(MTLRegion){origin, size} level:level slice:slice options:options]) {
        [self refuse:[NSString stringWithFormat:@"from texture to buffer, format %lu, %lu samples, %lux%lux%lu pixels, options %lu", (unsigned long)source.pixelFormat,
                                                (unsigned long)source.sampleCount, (unsigned long)size.width, (unsigned long)size.height, (unsigned long)size.depth, (unsigned long)options]];
        return;
    }
    [_resources addObjectsFromArray:@[source, destination]];
    const BOOL turns = BroadcomV3D71IsPVRTC(source.pixelFormat);
    __weak BroadcomV3D71CommandBuffer *buffer = _buffer; // which has the copies
    [_copies addObject:^{
        BroadcomV3D71Texture *const from = (BroadcomV3D71Texture *)source;
        if (!turns && [from movePastRows:(MTLRegion){origin, size} level:level slice:slice lines:&out cached:NO toTexture:NO by:kBroadcomV3D71Nobody]) {
            [(BroadcomV3D71Buffer *)destination contentsChanged];
            return;
        }
        [from bringRows];
        if (turns && out.height > 1) {
            BroadcomV3D71PVRTCRows(out.bytes, in.bytes, (uint32_t)out.width, (uint32_t)out.height, out.rowBytes, 1);
        } else {
            copyPart(&out, &in, buffer);
        }
        [(BroadcomV3D71Buffer *)destination contentsChanged];
    }];
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)slice sourceLevel:(NSUInteger)level sourceOrigin:(MTLOrigin)origin
             sourceSize:(MTLSize)size toBuffer:(id<MTLBuffer>)destination destinationOffset:(NSUInteger)offset
    destinationBytesPerRow:(NSUInteger)destinationRow destinationBytesPerImage:(NSUInteger)destinationImage
{
    [self copyFromTexture:source sourceSlice:slice sourceLevel:level sourceOrigin:origin sourceSize:size toBuffer:destination destinationOffset:offset
        destinationBytesPerRow:destinationRow destinationBytesPerImage:destinationImage options:MTLBlitOptionNone];
}

// The program and the GPU have the same memory: there is nothing to bring over.

/// Each level made from the one above, on the CPU
- (void)generateMipmapsForTexture:(id<MTLTexture>)texture
{
    BroadcomV3D71Texture *ours = [texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
    const NSUInteger levels = ours.mipmapLevelCount, slices = slicesOf(ours);
    if (ours == nil || levels < 2) {
        return;
    }
    const MTLPixelFormat format = ours.pixelFormat;
    MTLRegion (^whole)(NSUInteger) = ^(NSUInteger level) {
        return MTLRegionMake3D(0, 0, 0, MAX(ours.width >> level, (NSUInteger)1), MAX(ours.height >> level, (NSUInteger)1),
                               MAX(ours.depth >> level, (NSUInteger)1));
    };
    struct BroadcomV3D71Part first;
    if (!BroadcomV3D71CanMakeLevels(format) || ![ours part:&first kind:kBroadcomV3D71Pixels region:whole(0) level:0 slice:0]) {
        [self refuse:[NSString stringWithFormat:@"mipmaps of pixel format %lu (not written)", (unsigned long)format]];
        return;
    }
    [_resources addObject:ours];
    [_copies addObject:^{
        [ours bringRows];
        for (NSUInteger slice = 0; slice < slices; slice++) {
            struct BroadcomV3D71Part above, level;
            [ours part:&above kind:kBroadcomV3D71Pixels region:whole(0) level:0 slice:slice];
            for (NSUInteger l = 1; l < levels; l++) {
                [ours part:&level kind:kBroadcomV3D71Pixels region:whole(l) level:l slice:slice];
                BroadcomV3D71MakeLevel(format, &level, &above);
                above = level;
                struct BroadcomV3D71Part alphas[2]; // of a colour that has them apart
                if ([ours part:&alphas[0] kind:kBroadcomV3D71Alpha region:whole(l) level:l slice:slice]
                    && [ours part:&alphas[1] kind:kBroadcomV3D71Alpha region:whole(l - 1) level:l - 1 slice:slice]) {
                    BroadcomV3D71MakeLevel(MTLPixelFormatA8Unorm, &alphas[0], &alphas[1]);
                }
                [ours contentsChangedIn:whole(l) level:l slice:slice by:kBroadcomV3D71Filled];
            }
        }
    }];
}

// A texture is in memory as the CPU and the GPU's render passes have it, and in a copy as the GPU samples it: there is no other way
// to have it that would be faster for the one or the other.

- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture
{
}

- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture
{
}

- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

// Lists of commands are the processor's too: what is done with them is one of the copies

- (void)resetCommandsInBuffer:(id<MTLIndirectCommandBuffer>)list withRange:(NSRange)range
{
    if (![(id)list isKindOfClass:[BroadcomV3D71CommandList class]] || ![(BroadcomV3D71CommandList *)list has:range]) {
        [self refuse:@"the reset of a list of commands that is not this device's, or has fewer"];
        return;
    }
    [_resources addObject:list];
    [_copies addObject:^{
        [list resetWithRange:range];
    }];
}

- (void)copyIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)source sourceRange:(NSRange)range destination:(id<MTLIndirectCommandBuffer>)destination
                 destinationIndex:(NSUInteger)index
{
    BroadcomV3D71CommandList *from = (BroadcomV3D71CommandList *)source, *to = (BroadcomV3D71CommandList *)destination;
    if (![(id)from isKindOfClass:[BroadcomV3D71CommandList class]] || ![(id)to isKindOfClass:[BroadcomV3D71CommandList class]] || ![from has:range]
        || ![to has:NSMakeRange(index, range.length)] || ![from isLike:to]) {
        [self refuse:@"from a list of commands to another, which are not this device's, not made alike or have fewer"];
        return;
    }
    [_resources addObjectsFromArray:@[from, to]];
    __weak BroadcomV3D71CommandBuffer *buffer = _buffer; // which has the copies
    [_copies addObject:^{
        if (![to takes:from range:range to:index]) {
            [buffer lacks:@"a copy is left out: there was no memory for the commands of a list" code:MTLCommandBufferErrorOutOfMemory];
        }
    }];
}

/// There is nothing in one that would be better in another way.
- (void)optimizeIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)list withRange:(NSRange)range
{
    if (![(id)list isKindOfClass:[BroadcomV3D71CommandList class]] || ![(BroadcomV3D71CommandList *)list has:range]) {
        [self refuse:@"the optimizing of a list of commands that is not this device's, or has fewer"];
    }
}

// The copies run in order, on the CPU, when the command buffer's jobs do: nothing more to wait for
- (void)updateFence:(id<MTLFence>)fence
{
}

- (void)waitForFence:(id<MTLFence>)fence
{
}

- (void)synchronizeResource:(id<MTLResource>)resource
{
}

- (void)synchronizeTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

- (void)endEncoding
{
    if (!_ended) {
        _ended = YES;
        NSArray<void (^)(void)> *copies = [_copies copy];
        _copies = nil;
        if (copies.count != 0) {
            BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * {
                for (void (^copy)(void) in copies) {
                    copy(); // which sees to the rows of its textures (-bringRows)
                }
                return nil;
            }];
            job.resources = _resources;
            [_buffer add:job orFailure:nil];
        }
    }
    [super endEncoding];
}

@end

#pragma clang diagnostic pop
