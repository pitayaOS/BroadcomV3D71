// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  readers.m
//
//  Who reads what passes draw that are drawn as one, or early, or without their copy for sampling (BroadcomV3D71Together.h): every kind of texture, function and command that can see a pixel, in
//  command buffers that are encoded side by side, before the ones that come before them have run. What is read has to be the same bit for bit as with each pass for itself; tools/readers.sh compares.
//
//  readers <functions, tools/readers.metal> <what comes out> random <seed> <how many groups>    a line for each group of command buffers: a number for each texture by the processor, and as the GPU samples it
//  readers <functions> <what comes out> cases [<name>...]
//  READERSSIZE=<width>x<height>, 300x220 without it. READERSGROUP=<n>[-<n>]: these groups alone. READERSDUMP=<folder>: the pictures too.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdatomic.h>

struct Corner { float at[2], from[2]; };
struct Said { float colour[4], by[4]; };
struct Part { float x, y, w, h; }; // of a picture, from 0 to 1

static uint64_t gChance;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}
static BOOL in(uint32_t many) { return oneOf(many) == 0; }
static float some(void) { return (float)oneOf(1024) / 1023; }

static NSUInteger gWidth = 300, gHeight = 220;
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static NSMutableString *gWhat;
static void says(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void says(NSString *format, ...)
{
    va_list list;
    va_start(list, format);
    [gWhat appendString:[[NSString alloc] initWithFormat:format arguments:list]];
    va_end(list);
}

enum Which {
    kScreen, kTwin, kOwn, kOver, kHalf, kPlain, kPrivate, kRed, kRedGreen, kRedHalf, kTen, kCurved, // large ones, that are drawn into
    kSmall, kFirst, kSecond, kTiny, kLevels, kDeepSmall, kLine, kWhole, kSlices, // small ones, and one as large as a large one
    kView, kNumbers, // of the screen, only sampled
    kPattern, kTextures, kLarge = kSmall, kDrawn = kView
};
static NSString *const kNames[] = {@"screen", @"twin", @"own", @"over", @"half", @"plain", @"private", @"red", @"redgreen", @"redhalf", @"ten", @"curved", @"small", @"first", @"second", @"tiny", @"levels", @"deepsmall",
                                   @"line", @"whole", @"slices", @"view", @"numbers", @"pattern"};

static NSUInteger bytesOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatRGBA16Float ? 8 : format == MTLPixelFormatR8Unorm ? 1 : format == MTLPixelFormatRG8Unorm || format == MTLPixelFormatR16Float ? 2 : 4;
}
/// Textures over the same memory have the same number
static int memoryOf(int k) { return k == kTwin || k == kView || k == kNumbers ? kScreen : k == kOver ? kOwn : k == kSecond ? kFirst : k; }

/// Of the group that is made now: the picture that it goes around; and whether it is an ordinary one, in which small ones take some of it and are drawn into it, and little else happens
static int gMain;
static BOOL gCalm;

static NSLock *gReading; // READERSBESIDE

@interface World : NSObject {
@public
    id<MTLCommandQueue> queue, other;
    IOSurfaceRef surface;
    id<MTLHeap> heap;
    id<MTLTexture> all[kTextures], tile[2], depth, four, vertices; // `vertices`: a line of pixels over `drawn`
    id<MTLBuffer> corners, byKernel, drawn, taken, ofLine, indices;
    NSUInteger used;
    NSMutableDictionary<NSString *, id> *made;
    id<MTLSamplerState> samplers[3];
    NSMutableArray *keep;
}
@end
@implementation World

- (id<MTLTexture>)texture:(MTLPixelFormat)format width:(NSUInteger)width height:(NSUInteger)height usage:(MTLTextureUsage)more at:(NSUInteger)place mode:(MTLStorageMode)mode with:(void (^)(MTLTextureDescriptor *))with
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | more;
    d.storageMode = mode;
    if (with != nil) {
        with(d);
    }
    id<MTLTexture> t = place == NSNotFound ? [gDevice newTextureWithDescriptor:d] : [heap newTextureWithDescriptor:d offset:place];
    if (t == nil) {
        fprintf(stderr, "readers: FAILED: no texture of %lu x %lu, format %lu\n", (unsigned long)width, (unsigned long)height, (unsigned long)format);
        exit(2);
    }
    return t;
}

- (instancetype)init
{
    self = [super init];
    const NSUInteger w = gWidth, h = gHeight, none = NSNotFound;
    const MTLStorageMode shared = MTLStorageModeShared;
    queue = [gDevice newCommandQueue];
    other = [gDevice newCommandQueue];
    surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @((w * 4 + 63) / 64 * 64),
                                                          (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    all[kScreen] = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    all[kTwin] = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    all[kView] = [all[kScreen] newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
    d.pixelFormat = MTLPixelFormatR32Uint;
    d.usage = MTLTextureUsageShaderRead;
    all[kNumbers] = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    MTLHeapDescriptor *heapOf = [MTLHeapDescriptor new];
    heapOf.type = MTLHeapTypePlacement;
    heapOf.storageMode = shared;
    const NSUInteger large = (w * h * 4 * 5 / 4 + (1 << 20)) >> 20 << 20;
    heapOf.size = 2 * large + (1 << 20);
    heap = [gDevice newHeapWithDescriptor:heapOf];
    const MTLTextureUsage writes = MTLTextureUsageShaderWrite;
    all[kOwn] = [self texture:MTLPixelFormatBGRA8Unorm width:w height:h usage:0 at:0 mode:shared with:nil];
    all[kOver] = [self texture:MTLPixelFormatBGRA8Unorm width:w height:h usage:0 at:0 mode:shared with:nil];
    all[kHalf] = [self texture:MTLPixelFormatRGBA16Float width:w height:h usage:writes at:none mode:shared with:nil];
    all[kPlain] = [self texture:MTLPixelFormatRGBA8Unorm width:w height:h usage:writes at:none mode:shared with:nil];
    all[kPrivate] = [self texture:MTLPixelFormatBGRA8Unorm width:w height:h usage:writes at:none mode:MTLStorageModePrivate with:nil];
    all[kRed] = [self texture:MTLPixelFormatR8Unorm width:w height:h usage:0 at:none mode:shared with:nil];
    all[kRedGreen] = [self texture:MTLPixelFormatRG8Unorm width:w height:h usage:0 at:none mode:shared with:nil];
    all[kRedHalf] = [self texture:MTLPixelFormatR16Float width:w height:h usage:0 at:none mode:shared with:nil];
    all[kTen] = [self texture:MTLPixelFormatRGB10A2Unorm width:w height:h usage:0 at:none mode:shared with:nil];
    all[kCurved] = [self texture:MTLPixelFormatBGRA8Unorm_sRGB width:w height:h usage:0 at:none mode:shared with:nil];
    all[kSmall] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:writes at:none mode:shared with:nil];
    all[kFirst] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:0 at:large mode:shared with:nil];
    all[kSecond] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:0 at:large mode:shared with:nil];
    all[kTiny] = [self texture:MTLPixelFormatBGRA8Unorm width:54 height:54 usage:writes at:none mode:shared with:nil];
    all[kLevels] = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 usage:0 at:none mode:shared with:^(MTLTextureDescriptor *l) { l.mipmapLevelCount = 3; }];
    all[kDeepSmall] = [self texture:MTLPixelFormatRGBA16Float width:120 height:90 usage:writes at:none mode:shared with:nil];
    all[kWhole] = [self texture:MTLPixelFormatBGRA8Unorm width:w height:h usage:writes at:none mode:shared with:nil];
    all[kSlices] = [self texture:MTLPixelFormatBGRA8Unorm width:70 height:50 usage:0 at:none mode:shared with:^(MTLTextureDescriptor *l) { l.textureType = MTLTextureType2DArray; l.arrayLength = 3; }];
    all[kPattern] = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 usage:0 at:none mode:shared with:nil];
    ofLine = [gDevice newBufferWithLength:512 * 60 options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *line = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:100 height:60 mipmapped:NO];
    line.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    line.storageMode = shared;
    all[kLine] = [ofLine newTextureWithDescriptor:line offset:0 bytesPerRow:512];
    drawn = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    line.pixelFormat = MTLPixelFormatRGBA32Float;
    line.width = 6;
    line.height = 1;
    vertices = [drawn newTextureWithDescriptor:line offset:0 bytesPerRow:256];
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeMemoryless;
    tile[0] = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatRGBA16Float;
    tile[1] = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float;
    depth = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    four = [gDevice newTextureWithDescriptor:d];
    corners = [gDevice newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared];
    byKernel = [gDevice newBufferWithLength:65536 options:MTLResourceStorageModeShared];
    taken = [gDevice newBufferWithLength:MAX(w * h, (NSUInteger)120 * 90) * 16 options:MTLResourceStorageModeShared];
    indices = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    for (uint16_t k = 0; k < 6; k++) {
        ((uint16_t *)indices.contents)[k] = (uint16_t)(5 - k);
    }
    made = [NSMutableDictionary dictionary];
    keep = [NSMutableArray array];
    for (int k = 0; k < 3; k++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = k == 1 ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
        s.mipFilter = MTLSamplerMipFilterNearest;
        s.sAddressMode = s.tAddressMode = k == 2 ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        s.supportArgumentBuffers = YES;
        samplers[k] = [gDevice newSamplerStateWithDescriptor:s];
    }
    for (int k = 0; k < kPattern; k++) { // (of a heap's texture that nobody has written the driver says that there is whatever is there: so once by each of the two)
        if (memoryOf(k) == kOwn || memoryOf(k) == kFirst) {
            [self write:k region:MTLRegionMake2D(0, 0, all[k].width, all[k].height / 2)];
        }
    }
    [self fill];
    return self;
}

static void someBytes(uint8_t *to, MTLRegion r, NSUInteger bytes, BOOL half)
{
    const uint32_t a = oneOf(200), b = 1 + oneOf(7);
    for (NSUInteger y = 0; y < r.size.height; y++) {
        for (NSUInteger x = 0; x < r.size.width; x++) {
            for (NSUInteger k = 0; k < bytes; k++) {
                to[(y * r.size.width + x) * bytes + k] = (uint8_t)(half ? (k % 2 == 0 ? x * b + y : 0x30 + (x / 16 + y / 16 + k) % 11) : a + x * b * (k + 1) + y * (k + 2));
            }
        }
    }
}

/// The processor writes something into a texture
- (void)write:(int)which region:(MTLRegion)r
{
    id<MTLTexture> t = all[which];
    const NSUInteger bytes = bytesOf(t.pixelFormat);
    NSMutableData *data = [NSMutableData dataWithLength:r.size.width * r.size.height * bytes];
    someBytes(data.mutableBytes, r, bytes, t.pixelFormat == MTLPixelFormatRGBA16Float || t.pixelFormat == MTLPixelFormatR16Float);
    if (t.storageMode == MTLStorageModePrivate) {
        id<MTLBuffer> from = [gDevice newBufferWithBytes:data.bytes length:data.length options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> b = [queue commandBuffer];
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
        [e copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:r.size.width * bytes sourceBytesPerImage:data.length sourceSize:r.size toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:r.origin];
        [e endEncoding];
        [b commit];
        [b waitUntilCompleted];
        return;
    }
    for (NSUInteger slice = 0; slice < t.arrayLength; slice++) {
        [t replaceRegion:r mipmapLevel:0 slice:slice withBytes:data.bytes bytesPerRow:r.size.width * bytes bytesPerImage:data.length];
    }
}

- (void)fill
{
    for (int k = 0; k < kTextures; k++) {
        if (memoryOf(k) != k) {
            continue;
        }
        id<MTLTexture> t = all[k];
        [self write:k region:MTLRegionMake2D(0, 0, t.width, t.height / 2)]; // (in two halves: tools/once.m)
        [self write:k region:MTLRegionMake2D(0, t.height / 2, t.width, t.height - t.height / 2)];
        for (NSUInteger level = 1; level < t.mipmapLevelCount; level++) {
            NSMutableData *data = [NSMutableData dataWithLength:4096 * 4];
            memset(data.mutableBytes, (int)(60 * level), data.length);
            [t replaceRegion:MTLRegionMake2D(0, 0, t.width >> level, t.height >> level) mipmapLevel:level withBytes:data.bytes bytesPerRow:(t.width >> level) * 4];
        }
    }
    float *c = drawn.contents;
    for (int k = 0; k < 6; k++) {
        c[4 * k] = k % 3 == 1 || k == 4;
        c[4 * k + 1] = k > 1 && k != 3;
        c[4 * k + 2] = c[4 * k] * 0.1f;
        c[4 * k + 3] = c[4 * k + 1] * 0.1f;
    }
}

- (id<MTLRenderPipelineState>)pipeline:(NSString *)vertex with:(NSString *)fragment into:(MTLPixelFormat)first second:(MTLPixelFormat)second depth:(BOOL)hasDepth samples:(NSUInteger)samples how:(uint32_t)how
{
    NSString *key = [NSString stringWithFormat:@"%@ %@ %lu %lu %d %lu %u", vertex, fragment, (unsigned long)first, (unsigned long)second, hasDepth, (unsigned long)samples, how];
    if (made[key] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:vertex];
        d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
        c.pixelFormat = first;
        d.colorAttachments[1].pixelFormat = second;
        d.depthAttachmentPixelFormat = hasDepth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
        d.rasterSampleCount = samples;
        c.blendingEnabled = how != 0 && how != 3 && first != MTLPixelFormatRGBA32Float;
        c.sourceRGBBlendFactor = how == 2 ? MTLBlendFactorBlendColor : how == 4 ? MTLBlendFactorDestinationAlpha : how == 5 ? MTLBlendFactorOneMinusDestinationColor : MTLBlendFactorOne;
        c.destinationRGBBlendFactor = how == 2 ? MTLBlendFactorOneMinusBlendAlpha : how == 4 ? MTLBlendFactorOneMinusDestinationAlpha : MTLBlendFactorOneMinusSourceAlpha;
        c.destinationAlphaBlendFactor = how == 4 ? MTLBlendFactorSourceAlpha : MTLBlendFactorOneMinusSourceAlpha;
        c.rgbBlendOperation = how == 6 ? MTLBlendOperationMax : MTLBlendOperationAdd;
        c.writeMask = how == 3 ? MTLColorWriteMaskGreen | MTLColorWriteMaskAlpha : MTLColorWriteMaskAll;
        NSError *error = nil;
        made[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (made[key] == nil) {
            fprintf(stderr, "readers: FAILED: %s: %s\n", key.UTF8String, error.description.UTF8String);
            exit(2);
        }
    }
    return made[key];
}

- (id<MTLComputePipelineState>)kernel:(NSString *)name
{
    if (made[name] == nil) {
        made[name] = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:NULL];
    }
    return made[name];
}

#pragma mark Draws

static void two(struct Corner *q, struct Part at, struct Part from)
{
    const float l = at.x * 2 - 1, r = (at.x + at.w) * 2 - 1, t = 1 - at.y * 2, b = 1 - (at.y + at.h) * 2;
    const struct Corner a = {{l, t}, {from.x, from.y}}, c = {{r, t}, {from.x + from.w, from.y}}, d = {{l, b}, {from.x, from.y + from.h}}, e = {{r, b}, {from.x + from.w, from.y + from.h}};
    q[0] = a, q[1] = c, q[2] = d, q[3] = c, q[4] = e, q[5] = d;
}

/// A place in the buffer of corners for as many
- (struct Corner *)room:(NSUInteger)count at:(NSUInteger *)offset
{
    if (used + 8192 > corners.length) {
        used = 0;
    }
    *offset = used;
    used += (count * sizeof(struct Corner) + 255) / 256 * 256;
    return (struct Corner *)(void *)((uint8_t *)corners.contents + *offset);
}

/// READERSLEAVE=<file>: the numbers of steps and draws that are not made, to find what a difference takes: they are counted through all groups
static int gStep, gDraw;
static NSMutableIndexSet *left(int which)
{
    static NSMutableIndexSet *sets[2];
    for (int k = 0; k < 2 && sets[k] == nil; k++) {
        sets[k] = [NSMutableIndexSet indexSet];
        NSString *text = getenv("READERSLEAVE") != NULL ? [NSString stringWithContentsOfFile:@(getenv("READERSLEAVE")) encoding:NSUTF8StringEncoding error:NULL] : nil;
        NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
        for (NSString *number in lines.count > (NSUInteger)k ? [lines[(NSUInteger)k] componentsSeparatedByString:@" "] : nil) {
            if (number.length != 0) {
                [sets[k] addIndex:(NSUInteger)number.integerValue];
            }
        }
    }
    return sets[which];
}
static BOOL isLeft(int step) { return [left(0) containsIndex:(NSUInteger)step]; }

static struct Part anywhere(void)
{
    const float w = 0.05f + 0.9f * some() * some(), h = 0.05f + 0.9f * some() * some();
    return (struct Part){(1.1f - w) * some() - 0.05f, (1.1f - h) * some() - 0.05f, w, h};
}
static struct Part fromWhere(void) // what is looked at: mostly little of it
{
    return in(4) ? (struct Part){0, 0, 1, 1} : in(8) ? (struct Part){0.8f, 0.8f, 0.3f, 0.3f} : (struct Part){0.9f * some(), 0.9f * some(), 0.03f + 0.2f * some(), 0.03f + 0.2f * some()};
}

- (id<MTLTexture>)readBesides:(int)into and:(id<MTLTexture>)beside as:(int *)which
{
    for (;;) {
        const int calm = into == gMain ? kSmall + (int)oneOf(kWhole - kSmall) : gMain == kScreen && in(5) ? (in(2) ? kTwin : kView) : gMain;
        const int k = gCalm && !in(6) ? calm : in(3) ? kPattern : in(3) ? (int)oneOf(kLarge) : (int)oneOf(kTextures);
        if (memoryOf(k) != memoryOf(into) && k != kNumbers && k != kSlices && all[k] != beside) {
            *which = k;
            return all[k];
        }
    }
}

- (id<MTLBuffer>)arguments:(id<MTLTexture>)t
{
    id<MTLArgumentEncoder> given = [[gLibrary newFunctionWithName:@"given"] newArgumentEncoderWithBufferIndex:2];
    id<MTLBuffer> arguments = [gDevice newBufferWithLength:MAX(given.encodedLength, 16) options:MTLResourceStorageModeShared];
    [given setArgumentBuffer:arguments offset:0];
    [given setTexture:t atIndex:0];
    return arguments;
}

- (void)draw:(id<MTLRenderCommandEncoder>)e into:(int)into format:(MTLPixelFormat)first second:(id<MTLTexture>)second cleared:(BOOL)cleared depth:(BOOL)hasDepth samples:(NSUInteger)samples width:(NSUInteger)width
      height:(NSUInteger)height
{
    static NSString *const kinds[] = {@"plain", @"take", @"take", @"mixed", @"mixed", @"two", @"beside", @"beside", @"there", @"wave", @"gathers", @"again", @"leaves", @"over", @"given", @"oneof", @"sliced", @"numbered", @"use", @"use"};
    const uint32_t draws = 1 + oneOf(4);
    for (uint32_t n = 0; n < draws; n++) {
        const int draw = gDraw++;
        struct Said said = {{some(), some(), some(), 0.2f + 0.8f * some()}, {0.02f * some(), 0.01f * some(), 0.01f * some(), 0.03f * some()}};
        NSString *fragment = gCalm && !in(12) ? kinds[oneOf(8)] : kinds[oneOf(sizeof(kinds) / sizeof(kinds[0]))], *vertex = gCalm && !in(12) ? @"corners" : in(8) ? @"leaning" : in(14) ? @"looking" : in(12) ? @"drawn" : @"corners";
        const uint32_t how = oneOf(7);
        const struct Part at = in(10) ? (struct Part){0, 0, 1, 1} : anywhere();
        if ([fragment isEqualToString:@"use"] && (second == nil)) {
            fragment = @"mixed";
        }
        if ([fragment isEqualToString:@"numbered"] && memoryOf(into) == kScreen) {
            fragment = @"take";
        }
        if ([fragment isEqualToString:@"sliced"] && into == kSlices) {
            fragment = @"plain";
        }
        if (([fragment isEqualToString:@"over"] && (samples != 1 || first == MTLPixelFormatRGB10A2Unorm || first == MTLPixelFormatBGRA8Unorm_sRGB)) || (into == kLine && [vertex isEqualToString:@"drawn"])) {
            fragment = @"plain";
        }
        int a = kPattern, b = kPattern, c = kPattern;
        id<MTLTexture> const t = [self readBesides:into and:second as:&a], u = [self readBesides:into and:second as:&b], v = [self readBesides:into and:second as:&c];
        if (in(4)) {
            const NSUInteger x = oneOf((uint32_t)width / 2), y = oneOf((uint32_t)height / 2);
            [e setScissorRect:(MTLScissorRect){x, y, 1 + oneOf((uint32_t)(width - x)), 1 + oneOf((uint32_t)(height - y))}];
        }
        if (in(8)) {
            [e setViewport:(MTLViewport){oneOf(20), oneOf(20), width - 30.0, height - 25.0, 0, 1}];
        }
        if (in(4)) {
            [e setBlendColorRed:some() green:some() blue:some() alpha:some()];
        }
        if (in(12)) {
            [e setCullMode:oneOf(2) ? MTLCullModeNone : MTLCullModeFront];
        }
        if (in(12)) {
            [e setFrontFacingWinding:oneOf(2) ? MTLWindingClockwise : MTLWindingCounterClockwise];
        }
        if (in(16)) {
            [e setTriangleFillMode:in(3) ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
        }
        [e setVertexBytes:&said length:sizeof(said) atIndex:1];
        said.by[3] = [fragment isEqualToString:@"oneof"] || [fragment isEqualToString:@"sliced"] ? some() : said.by[3];
        [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
        [e setFragmentSamplerState:samplers[in(6) ? 2 : oneOf(2)] atIndex:0];
        [e setFragmentTexture:[fragment isEqualToString:@"numbered"] ? all[kNumbers] : [fragment isEqualToString:@"sliced"] ? all[kSlices] : t atIndex:0];
        [e setFragmentTexture:u atIndex:1];
        [e setVertexTexture:v atIndex:0];
        if ([fragment isEqualToString:@"given"]) {
            id<MTLBuffer> arguments = [self arguments:t];
            [keep addObject:arguments];
            [e setFragmentBuffer:arguments offset:0 atIndex:2];
            [e useResource:t usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        }
        if ([fragment isEqualToString:@"oneof"]) {
            for (int k = 0; k < 4; k++) {
                [e setFragmentTexture:k == 0 ? t : k == 1 ? u : k == 2 ? v : all[kPattern] atIndex:4 + (NSUInteger)k];
            }
        }
        struct Corner few[6];
        two(few, at, fromWhere());
        const uint32_t way = oneOf(12);
        const NSUInteger instances = in(8) ? 2 : 1;
        NSUInteger offset = 0;
        BOOL indexed = NO, indirect = NO;
        if ([vertex isEqualToString:@"drawn"]) {
            [e setVertexBuffer:drawn offset:0 atIndex:0];
        } else if (way < 5) {
            [e setVertexBytes:few length:sizeof(few) atIndex:0];
        } else if (way == 5) {
            [e setVertexBuffer:byKernel offset:0 atIndex:0]; // where a kernel says, or did
        } else {
            memcpy([self room:12 at:&offset], few, sizeof(few));
            [e setVertexBuffer:corners offset:offset atIndex:0];
            indexed = way == 6;
            indirect = way == 7;
        }
        if ([fragment isEqualToString:@"use"] && !cleared) { // what is laid in the second colour, and then what goes by it, at the same place
            [e setRenderPipelineState:[self pipeline:vertex with:oneOf(2) ? @"lay" : @"both" into:first second:second.pixelFormat depth:hasDepth samples:samples how:0]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:instances];
            indexed = indirect = NO;
        }
        [e setRenderPipelineState:[self pipeline:vertex with:fragment into:first second:second.pixelFormat depth:hasDepth samples:samples how:how]];
        if ([left(1) containsIndex:(NSUInteger)draw]) {
            in(12);
            continue;
        }
        if (getenv("READERSLEAVE") != NULL) {
            says(@" #%d", draw);
        }
        if (indexed) {
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 instanceCount:instances];
        } else if (indirect) {
            NSUInteger place = 0;
            const MTLDrawPrimitivesIndirectArguments its = {.vertexCount = 6, .instanceCount = (uint32_t)instances};
            memcpy([self room:1 at:&place], &its, sizeof(its));
            [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:corners indirectBufferOffset:place];
        } else {
            [e drawPrimitives:in(12) ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:instances];
        }
        says(@" %@/%@%u(%@", vertex, fragment, how, [fragment isEqualToString:@"plain"] || [fragment isEqualToString:@"over"] || [fragment isEqualToString:@"use"] ? @"" : [fragment isEqualToString:@"numbered"] ? @"numbers"
             : [fragment isEqualToString:@"sliced"] ? @"slices" : kNames[a]);
        says(@"%@%@)w%u%s", [fragment isEqualToString:@"two"] || [fragment isEqualToString:@"oneof"] ? [@" " stringByAppendingString:kNames[b]] : @"", [vertex isEqualToString:@"looking"] || [fragment isEqualToString:@"oneof"] ? [@" " stringByAppendingString:kNames[c]] : @"",
             way, instances == 2 ? "x2" : "");
    }
}

- (void)pass:(int)into on:(id<MTLCommandBuffer>)buffer
{
    id<MTLTexture> const t = all[into];
    const BOOL large = into < kLarge || into == kWhole, colour = large && in(4), hasDepth = large && in(20), samples4 = large && in(20) && t.pixelFormat == MTLPixelFormatBGRA8Unorm, parallel = in(16);
    const uint32_t loads = gCalm && !in(6) ? 5 : oneOf(24);
    const int kept = colour && !samples4 && in(4) ? (memoryOf(into) == kPrivate ? kWhole : kPrivate) : -1; // a second picture that is drawn into
    id<MTLTexture> const second = kept >= 0 && into != kWhole ? all[kept] : colour && !samples4 ? tile[in(4)] : nil;
    const BOOL cleared = in(3);
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *c = p.colorAttachments[0];
    c.texture = t;
    c.loadAction = loads == 0 ? MTLLoadActionClear : loads == 1 ? MTLLoadActionDontCare : MTLLoadActionLoad;
    c.storeAction = MTLStoreActionStore;
    c.clearColor = MTLClearColorMake(some(), some(), some(), some());
    c.level = into == kLevels ? oneOf(3) : 0;
    c.slice = into == kSlices ? oneOf(3) : 0;
    NSUInteger width = MAX(t.width >> c.level, 1u), height = MAX(t.height >> c.level, 1u);
    if (samples4) {
        c.resolveTexture = t;
        c.texture = four;
        c.loadAction = MTLLoadActionClear;
        c.storeAction = MTLStoreActionMultisampleResolve;
    } else if (large && in(24) && loads != 1) {
        p.renderTargetWidth = width = width * 2 / 3;
        p.renderTargetHeight = height = height * 3 / 4;
    }
    if (second != nil) {
        p.colorAttachments[1].texture = second;
        p.colorAttachments[1].loadAction = cleared ? MTLLoadActionClear : MTLLoadActionDontCare;
        p.colorAttachments[1].clearColor = MTLClearColorMake(0.6, some(), 0.3, 1);
        p.colorAttachments[1].storeAction = MTLStoreActionDontCare;
        if (second == all[kPrivate] || second == all[kWhole]) {
            p.colorAttachments[1].loadAction = cleared ? MTLLoadActionClear : MTLLoadActionLoad;
            p.colorAttachments[1].storeAction = MTLStoreActionStore;
        }
    }
    if (hasDepth && !samples4) {
        p.depthAttachment.texture = depth;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionDontCare;
    }
    says(@"\n    into %@%s%s%s%s%s:", kNames[into], loads == 0 ? " cleared" : loads == 1 ? " anew" : "", second != nil ? cleared ? " +1 cleared" : " +1" : "", hasDepth ? " depth" : "", samples4 ? " four samples" : "", parallel ? " parallel" : "");
    void (^draws)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
        if (loads == 1 && !samples4) { // all of it first
            struct Corner q[6];
            const struct Said said = {{0.4f, 0.5f, 0.6f, 1}, {0}};
            two(q, (struct Part){0, 0, 1, 1}, (struct Part){0, 0, 1, 1});
            [e setVertexBytes:q length:sizeof(q) atIndex:0];
            [e setVertexBytes:&said length:sizeof(said) atIndex:1];
            [e setRenderPipelineState:[self pipeline:@"corners" with:@"plain" into:t.pixelFormat second:second.pixelFormat depth:hasDepth samples:1 how:0]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
        [self draw:e into:into format:t.pixelFormat second:second cleared:cleared depth:hasDepth && !samples4 samples:samples4 ? 4 : 1 width:width height:height];
    };
    if (parallel) {
        id<MTLParallelRenderCommandEncoder> both = [buffer parallelRenderCommandEncoderWithDescriptor:p];
        id<MTLRenderCommandEncoder> a = [both renderCommandEncoder], b = [both renderCommandEncoder];
        draws(a);
        [self draw:b into:into format:t.pixelFormat second:second cleared:cleared depth:hasDepth && !samples4 samples:samples4 ? 4 : 1 width:width height:height];
        [b endEncoding];
        [a endEncoding];
        [both endEncoding];
        return;
    }
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    if (!in(24) || loads == 1) {
        draws(e);
    }
    [e endEncoding];
}

/// Six corners into the memory that they are read from as a buffer
- (void)drawsCorners:(id<MTLCommandBuffer>)buffer
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = vertices;
    p.colorAttachments[0].loadAction = MTLLoadActionLoad;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:[self pipeline:@"corners" with:@"plain" into:MTLPixelFormatRGBA32Float second:MTLPixelFormatInvalid depth:NO samples:1 how:0]];
    const struct Part at = anywhere(), from = fromWhere();
    says(@"\n    corners at %.2f %.2f %.2f %.2f from %.2f %.2f %.2f %.2f", at.x, at.y, at.w, at.h, from.x, from.y, from.w, from.h);
    for (int k = 0; k < 6; k++) {
        const BOOL right = k % 3 == 1 || k == 4, below = k > 1 && k != 3;
        const struct Said said = {{at.x + right * at.w, at.y + below * at.h, from.x + right * from.w, from.y + below * from.h}, {0}};
        struct Corner q[6];
        two(q, (struct Part){(float)k / 6, 0, 1.0f / 6, 1}, (struct Part){0, 0, 1, 1});
        [e setVertexBytes:q length:sizeof(q) atIndex:0];
        [e setVertexBytes:&said length:sizeof(said) atIndex:1];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    [e endEncoding];
}

- (void)something:(id<MTLCommandBuffer>)buffer around:(int)main
{
    const uint32_t what = gCalm && !in(6) ? oneOf(33) : oneOf(40);
    if (what < 20) {
        [self pass:in(12) ? (int)oneOf(kLarge) : main == kScreen && in(8) ? kTwin : main == kOwn && in(8) ? kOver : main on:buffer];
    } else if (what < 33) {
        [self pass:in(gCalm ? 9 : 3) ? (int)oneOf(kDrawn) : kSmall + (int)oneOf(kDrawn - kSmall) on:buffer];
    } else if (what == 33) {
        [self drawsCorners:buffer];
    } else if (what == 34) {
        static const int writable[] = {kHalf, kPlain, kPrivate, kSmall, kTiny, kDeepSmall, kWhole};
        const int to = writable[oneOf(7)];
        int from = kPattern;
        [self readBesides:to and:nil as:&from];
        says(@"\n    kernel from %@ to %@", kNames[from], kNames[to]);
        id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
        [e setComputePipelineState:[self kernel:@"tint"]];
        [e setTexture:all[from] atIndex:0];
        [e setTexture:all[to] atIndex:1];
        [e dispatchThreads:in(3) ? MTLSizeMake(all[to].width, all[to].height, 1) : MTLSizeMake(70, 40, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
    } else if (what == 35) {
        const struct Said said = {{some(), some(), some(), some()}, {some(), some(), some(), some()}};
        says(@"\n    kernel makes corners");
        id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
        [e setComputePipelineState:[self kernel:@"place"]];
        [e setBuffer:byKernel offset:0 atIndex:0];
        [e setBytes:&said length:sizeof(said) atIndex:1];
        [e dispatchThreads:MTLSizeMake(6, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
        [e endEncoding];
    } else if (what == 36 || what == 37) {
        const int from = (int)oneOf(kLarge);
        id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
        if (what == 36 && all[from].pixelFormat == MTLPixelFormatBGRA8Unorm) {
            const int to = in(3) && memoryOf(from) != kPrivate ? kPrivate : in(2) ? kSmall : kWhole;
            const MTLSize size = to == kSmall ? MTLSizeMake(60, 50, 1) : in(2) ? MTLSizeMake(gWidth, gHeight, 1) : MTLSizeMake(130, 90, 1);
            const BOOL all_ = size.width == gWidth;
            says(@"\n    copy of %@ to %@ %lu", kNames[from], kNames[to], (unsigned long)size.width);
            [e copyFromTexture:all[from] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(all_ ? 0 : oneOf(100), all_ ? 0 : oneOf(80), 0) sourceSize:size toTexture:all[to] destinationSlice:0 destinationLevel:0
                 destinationOrigin:MTLOriginMake(0, 0, 0)];
        } else if (in(2)) {
            says(@"\n    levels");
            [e generateMipmapsForTexture:all[kLevels]];
        } else {
            says(@"\n    copy of %@ to a buffer and back", kNames[from]);
            const NSUInteger row = 100 * bytesOf(all[from].pixelFormat);
            [e copyFromTexture:all[from] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(oneOf(150), oneOf(100), 0) sourceSize:MTLSizeMake(100, 90, 1) toBuffer:taken destinationOffset:0 destinationBytesPerRow:row
                destinationBytesPerImage:row * 90];
            [e copyFromBuffer:taken sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * 90 sourceSize:MTLSizeMake(100, 90, 1) toTexture:all[from] destinationSlice:0 destinationLevel:0
                destinationOrigin:MTLOriginMake(oneOf(150), oneOf(100), 0)];
        }
        [e endEncoding];
    } else if (what == 38) {
        says(@"\n    event");
        id<MTLSharedEvent> event = [gDevice newSharedEvent];
        [keep addObject:event];
        [buffer encodeSignalEvent:event value:1];
    } else {
        [self pass:main on:buffer];
    }
}

#pragma mark What came of it

static uint64_t sumOf(const void *bytes, NSUInteger length)
{
    uint64_t sum = 1469598103934665603u;
    const uint64_t *words = bytes;
    for (NSUInteger i = 0; i < length / 8; i++) {
        sum = (sum ^ words[i]) * 1099511628211u;
        sum ^= sum >> 29;
    }
    return sum;
}

- (uint64_t)byGPU:(int)k
{
    id<MTLTexture> t = all[k];
    memset(taken.contents, 0, taken.length);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:[self kernel:@"whole"]];
    [e setTexture:t atIndex:0];
    [e setBuffer:taken offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(t.width, t.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    return sumOf(taken.contents, t.width * t.height * 16);
}

- (uint64_t)byProcessor:(int)k
{
    id<MTLTexture> t = all[k];
    uint64_t sum = 0;
    NSMutableData *data = [NSMutableData dataWithLength:t.width * t.height * 8];
    for (NSUInteger slice = 0; slice < t.arrayLength; slice++) {
        for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
            const NSUInteger w = t.width >> level, h = t.height >> level, row = w * bytesOf(t.pixelFormat);
            [t getBytes:data.mutableBytes bytesPerRow:row bytesPerImage:row * h fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level slice:slice];
            sum = sum * 31 + sumOf(data.bytes, row * h);
        }
    }
    return sum;
}

- (void)putInto:(FILE *)out name:(NSString *)name error:(NSError *)error
{
    fprintf(out, "%s:", name.UTF8String);
    const BOOL first = in(2);
    for (int way = 0; way < 2; way++) {
        for (int k = 0; k < kNumbers; k++) {
            if ((way == 0) == first) {
                fprintf(out, " %s=%016llx", [kNames[k] stringByAppendingString:@"-gpu"].UTF8String, k == kSlices ? 0 : [self byGPU:k]);
                if (getenv("READERSDUMP") != NULL) {
                    [[NSData dataWithBytes:taken.contents length:all[k].width * all[k].height * 16] writeToFile:[NSString stringWithFormat:@"%s/%@-%@-%lux%lu.raw", getenv("READERSDUMP"), name, kNames[k], (unsigned long)all[k].width, (unsigned long)all[k].height] atomically:NO];
                }
            } else if (all[k].storageMode != MTLStorageModePrivate && k != kView) {
                fprintf(out, " %s=%016llx", kNames[k].UTF8String, [self byProcessor:k]);
            }
        }
    }
    fprintf(out, "%s;%s\n", error != nil ? " FAILED" : "", [gWhat stringByReplacingOccurrencesOfString:@"\n" withString:@" |"].UTF8String);
    if (error != nil) {
        fprintf(stderr, "readers: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    }
    fflush(out);
}

/// Three command buffers, encoded side by side or one after the other, with the processor's writes where a program may write
- (void)group:(FILE *)out number:(int)n
{
    gWhat = [NSMutableString string];
    [keep removeAllObjects];
    const int main = gMain = in(2) ? kScreen : (int)oneOf(kLarge), many = 3;
    gCalm = !in(3);
    const BOOL beside = in(2), late = in(3), turns = in(4); // encoded side by side; all committed at the end; by two queues, one after the other by an event
    id<MTLSharedEvent> const event = [gDevice newSharedEvent];
    says(@"\n  around %@%s%s", kNames[main], beside ? ", side by side" : "", late ? ", committed late" : "");
    says(@"%s", turns ? ", two queues in turns" : "");
    id<MTLCommandBuffer> buffers[3];
    for (int k = 0; k < many; k++) {
        id<MTLCommandQueue> const its = turns && k == 1 ? other : queue;
        buffers[k] = in(4) ? [its commandBufferWithUnretainedReferences] : [its commandBuffer];
        if (beside) {
            [buffers[k] enqueue];
        }
        if (turns && k > 0) {
            [buffers[k] encodeWaitForEvent:event value:(uint64_t)k];
        }
    }
    const uint32_t steps = 6 + oneOf(18);
    NSError *error = nil;
    for (int k = 0; k < many; k++) {
        for (uint32_t s = 0; s < steps / 2; s++) {
            const int to = beside && !in(3) ? k + (int)oneOf((uint32_t)(many - k)) : k;
            const int step = gStep++;
            if (isLeft(step)) { // into a command buffer that never runs
                NSMutableString *const before = gWhat;
                gWhat = [NSMutableString string];
                [self something:[queue commandBuffer] around:main];
                gWhat = before;
                continue;
            }
            says(@"\n   %d", to);
            if (getenv("READERSLEAVE") != NULL) {
                says(@" #%d", step);
            }
            [self something:buffers[to] around:main];
        }
        if (in(6)) { // the picture by another object, and the one before is gone
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:gWidth height:gHeight mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            const BOOL screen = in(2);
            all[screen ? kScreen : kTwin] = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
            all[kView] = [all[kScreen] newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
            says(@"\n   a new texture of the screen");
        }
        if (in(6) && !beside && !late && k > 0) { // as another program would
            [buffers[k - 1] waitUntilCompleted];
            says(@"\n   the processor writes the surface");
            const size_t row = IOSurfaceGetBytesPerRow(surface), from = oneOf((uint32_t)gHeight - 40);
            const int with = (int)oneOf(256);
            [gReading lock];
            IOSurfaceLock(surface, 0, NULL);
            memset((uint8_t *)IOSurfaceGetBaseAddress(surface) + from * row, with, 30 * row);
            IOSurfaceUnlock(surface, 0, NULL);
            [gReading unlock];
        }
        if (in(6) && !beside && k == 0) {
            const int which = in(2) ? main : (int)oneOf(kDrawn);
            const BOOL all_ = in(2);
            id<MTLTexture> t = all[which];
            says(@"\n   the processor writes %@", kNames[which]);
            [gReading lock];
            [self write:which region:all_ ? MTLRegionMake2D(0, 0, t.width, t.height) : MTLRegionMake2D(t.width / 5, t.height / 6, t.width / 3, t.height / 2)];
            [gReading unlock];
        }
        if (turns) {
            [buffers[k] encodeSignalEvent:event value:(uint64_t)k + 1];
        }
        if (!late) {
            [buffers[k] commit];
            if (in(2)) {
                [buffers[k] waitUntilCompleted];
            }
        }
    }
    for (int k = 0; k < many; k++) {
        if (late) {
            [buffers[beside && !turns ? (k + 1) % many : k] commit]; // (their order was said when they were enqueued)
        }
    }
    for (int k = 0; k < many; k++) {
        [buffers[k] waitUntilCompleted];
        error = error ?: buffers[k].error;
    }
    [self putInto:out name:[NSString stringWithFormat:@"%d", n] error:error];
}
@end

static void counts(uint64_t to[8])
{
    static void (*tell)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            void *image = dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY);
            tell = (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71TogetherCounts");
        }
    }
    memset(to, 0, 8 * sizeof(*to));
    if (tell != NULL) {
        tell(to);
    }
}

/// READERSBESIDE=1: another thread samples all pictures all the time, by a queue of its own. What it gets is nobody's business, but nothing else may come to something else by that
static World *gRead;
static void readsOf(World *w)
{
    [gReading lock];
    gRead = w;
    [gReading unlock];
}
static void startsReading(void)
{
    if (getenv("READERSBESIDE") == NULL) {
        return;
    }
    gReading = [NSLock new];
    id<MTLCommandQueue> const own = [gDevice newCommandQueue];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:32 height:32 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> const aside = [gDevice newTextureWithDescriptor:d];
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [gLibrary newFunctionWithName:@"corners"];
    p.fragmentFunction = [gLibrary newFunctionWithName:@"take"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> const takes = [gDevice newRenderPipelineStateWithDescriptor:p error:NULL];
    [NSThread detachNewThreadWithBlock:^{
        for (uint32_t n = 0;; n++) {
            @autoreleasepool {
                [gReading lock];
                World *w = gRead;
                id<MTLTexture> from = w != nil ? w->all[n * 7 % kNumbers] : nil;
                if (from == nil || from.textureType != MTLTextureType2D) {
                    [gReading unlock];
                    usleep(200);
                    continue;
                }
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = aside;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                struct Corner q[6];
                const struct Said said = {{1, 1, 1, 1}, {0}};
                const float x = 0.1f * (float)(n % 7), y = 0.1f * (float)(n % 9);
                two(q, (struct Part){0, 0, 1, 1}, n % 3 == 0 ? (struct Part){0, 0, 1, 1} : (struct Part){x, y, 0.2f, 0.2f});
                id<MTLCommandBuffer> b = [own commandBuffer];
                id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
                [e setVertexBytes:q length:sizeof(q) atIndex:0];
                [e setVertexBytes:&said length:sizeof(said) atIndex:1];
                [e setFragmentTexture:from atIndex:0];
                [e setRenderPipelineState:takes];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                [e endEncoding];
                [b commit];
                [b waitUntilCompleted];
                from = nil;
                [gReading unlock]; // (the processor writes nothing while the GPU may read it)
                usleep(20);
            }
        }
    }];
}

#include "readers-cases.h"

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = argc > 3 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        FILE *out = gLibrary != nil ? fopen(argv[2], "w") : NULL;
        if (out == NULL || (strcmp(argv[3], "random") == 0 && argc != 6)) {
            fprintf(stderr, "readers: %s\n", error.localizedDescription.UTF8String ?: "readers <functions> <what comes out> random <seed> <how many>, or cases");
            return 2;
        }
        const char *size = getenv("READERSSIZE");
        if (size != NULL) {
            gWidth = (NSUInteger)atoi(size);
            gHeight = (NSUInteger)atoi(strchr(size, 'x') + 1);
        }
        World *world = [World new];
        startsReading();
        if (strcmp(argv[3], "cases") == 0) {
            runCases(world, out, argc - 4, argv + 4);
            return 0;
        }
        const uint64_t seed = strtoull(argv[4], NULL, 0);
        const char *const group = getenv("READERSGROUP");
        const int many = atoi(argv[5]);
        const int first = group != NULL ? atoi(group) : 0, end = group == NULL ? many : strchr(group, '-') != NULL ? atoi(strchr(group, '-') + 1) + 1 : first + 1;
        for (int n = first; n < end; n++) {
            @autoreleasepool {
                gChance = seed * 1000003 + (uint64_t)n * 7919 + 17;
                oneOf(2), oneOf(2), oneOf(2);
                world->used = 0;
                if (n % 40 == 0 && n != first) { // new textures: nothing is known of who reads them
                    readsOf(nil);
                    world = [World new];
                }
                readsOf(world);
                [gReading lock];
                [world fill];
                [gReading unlock];
                [world group:out number:n];
            }
        }
        uint64_t told[8];
        counts(told);
        fprintf(stderr, "readers: %d groups; %llu passes drawn with the one before, %llu times some tiles early, %llu copies set aside, %llu could not wait, %llu copies not stored, %llu tiles made by the GPU later\n", many, told[0], told[1], told[3], told[4], told[5], told[6]);
        fprintf(stderr, "readers: %d steps, %d draws\n", gStep, gDraw);
        fclose(out);
        return 0;
    }
}
