// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  hidden.m
//
//  Draws that a later one covers, and draws of which only a frame shows (BroadcomV3D71Hidden.h): whether they are left out or not, every picture has to be the same bit for bit. tools/hidden.sh compares.
//
//  hidden <functions, tools/hidden.metal> <what comes out> cases [<name>...]          a line for each: numbers for all that somebody can read then. What may not be left out has a case of its own for each
//                                                                                     reason, beside one where it may. HIDDENEXPECT=1: how many draws are left out and how many go through windows has
//                                                                                     to be what is said here (V3DHIDDEN=2, passes as one wherever they can be), and of the cases film-... how
//                                                                                     many textures got no copy for sampling, as only draws that are left out sample them. HIDDENSPARED=1: only
//                                                                                     that, with each pass for itself; 0: none at all (V3DUNSEENCOPIES=1)
//  hidden <functions> <what comes out> random <seed> <how many>                       command buffers of passes and draws of all these kinds
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <simd/simd.h>

@interface MTLRenderPipelineDescriptor (NotPublic)
@property (nonatomic, getter=isLogicOperationEnabled) BOOL logicOperationEnabled;
@property (nonatomic) NSUInteger logicOperation;
@end

enum { kWidth = 512, kHeight = 384, kFilmWidth = 200, kFilmHeight = 140 };
struct Corner { simd_float2 at, from; };
struct Said { simd_float4 colour; simd_float2 size; float depth, shift; };
/// How a draw goes on what is there: not at all, blended, blended the other way, some channels alone, a logic operation
enum { kOpaque, kBlends, kLess, kSome, kLogic };
struct Fill { const char *what; int how; float x, y, right, bottom; };

static uint64_t gChance;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}
static BOOL in(uint32_t many) { return oneOf(many) == 0; }

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static NSMutableString *gWhat;

/// Draws left out, draws through windows, pixels; then textures that got no copy for sampling, and their bytes
static void counts(uint64_t to[5])
{
    static void (*tell)(uint64_t *), (*copies)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            void *image = dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY);
            tell = (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71HiddenCounts");
            copies = (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71UnseenCopies");
        }
    }
    memset(to, 0, 5 * sizeof(*to));
    if (tell != NULL) {
        tell(to);
    }
    if (copies != NULL) {
        copies(to + 3);
    }
}

@interface World : NSObject {
@public
    id<MTLCommandQueue> queue;
    id<MTLTexture> screen, half, ten, curved, red, eleven, plain; // of one size; `screen` is over a surface
    id<MTLTexture> small, second, noted, pattern, depth, four, fourDepth;
    id<MTLTexture> laid;  // a second colour that is stored
    id<MTLTexture> large; // of 1280 x 1024, for the cases that need so many tiles; else nil
    id<MTLTexture> film, secondFilm, again, sheet, drawn; // what others draw: two surfaces, a second texture over the first of these, a texture that the program fills, and one that passes draw into
    id<MTLTexture> fresh; // a surface that nobody has sampled yet
    BOOL films;     // at random: these are sampled too
    id<MTLBuffer> count, visible, taken, corners, indices, indirect;
    NSUInteger cornersUsed;
    NSMutableDictionary<NSString *, id<MTLRenderPipelineState>> *pipelines;
    id<MTLComputePipelineState> tint;
    id<MTLSamplerState> sampler;
    id<MTLDepthStencilState> nearer, writes, stencils, equals;
    // of the pass that is encoded
    MTLPixelFormat first, other;
    BOOL hasDepth;
    NSUInteger samples;
    uint32_t colours; // each draw has another colour
    NSString *vertex;
    float depthNow, shift;
}
@end
@implementation World

static NSUInteger bytesOf(MTLPixelFormat format) { return format == MTLPixelFormatRGBA16Float ? 8 : format == MTLPixelFormatR8Unorm ? 1 : 4; }

- (id<MTLTexture>)texture:(MTLPixelFormat)format width:(NSUInteger)width height:(NSUInteger)height usage:(MTLTextureUsage)usage mode:(MTLStorageMode)mode samples:(NSUInteger)many
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = usage;
    d.storageMode = mode;
    d.textureType = many > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.sampleCount = many;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        fprintf(stderr, "hidden: FAILED: no texture of format %lu\n", (unsigned long)format);
        exit(2);
    }
    return t;
}

- (instancetype)init
{
    self = [super init];
    queue = [gDevice newCommandQueue];
    const MTLTextureUsage all = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(kWidth), (id)kIOSurfaceHeight: @(kHeight), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(kWidth * 4),
                                                                       (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
    d.usage = all;
    screen = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    const MTLStorageMode shared = MTLStorageModeShared, none = MTLStorageModeMemoryless;
    half = [self texture:MTLPixelFormatRGBA16Float width:kWidth height:kHeight usage:all mode:shared samples:1];
    ten = [self texture:MTLPixelFormatRGB10A2Unorm width:kWidth height:kHeight usage:all mode:shared samples:1];
    curved = [self texture:MTLPixelFormatBGRA8Unorm_sRGB width:kWidth height:kHeight usage:all mode:shared samples:1];
    red = [self texture:MTLPixelFormatR8Unorm width:kWidth height:kHeight usage:all mode:shared samples:1];
    eleven = [self texture:MTLPixelFormatRG11B10Float width:kWidth height:kHeight usage:all mode:shared samples:1];
    plain = [self texture:MTLPixelFormatRGBA8Unorm width:kWidth height:kHeight usage:all mode:shared samples:1];
    small = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 usage:all | MTLTextureUsageShaderWrite mode:shared samples:1];
    noted = [self texture:MTLPixelFormatRGBA8Unorm width:64 height:64 usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite mode:shared samples:1];
    pattern = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 usage:MTLTextureUsageShaderRead mode:shared samples:1];
    second = [self texture:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight usage:MTLTextureUsageRenderTarget mode:none samples:1];
    laid = [self texture:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight usage:all mode:shared samples:1];
    depth = [self texture:MTLPixelFormatDepth32Float_Stencil8 width:kWidth height:kHeight usage:MTLTextureUsageRenderTarget mode:none samples:1];
    four = [self texture:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight usage:MTLTextureUsageRenderTarget mode:MTLStorageModePrivate samples:4];
    film = [self surface];
    secondFilm = [self surface];
    d.width = kFilmWidth, d.height = kFilmHeight;
    again = [gDevice newTextureWithDescriptor:d iosurface:film.iosurface plane:0];
    sheet = [self texture:MTLPixelFormatBGRA8Unorm width:kFilmWidth height:kFilmHeight usage:MTLTextureUsageShaderRead mode:shared samples:1];
    drawn = [self surfaceFor:all]; // (what a program writes into a texture of its own goes into the copy at once, and that is never old)
    count = [gDevice newBufferWithLength:256 options:MTLResourceStorageModeShared];
    visible = [gDevice newBufferWithLength:256 options:MTLResourceStorageModeShared];
    taken = [gDevice newBufferWithLength:kWidth * kHeight * 4 options:MTLResourceStorageModeShared];
    corners = [gDevice newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared];
    const uint16_t six[] = {0, 1, 2, 1, 3, 2};
    indices = [gDevice newBufferWithBytes:six length:sizeof(six) options:MTLResourceStorageModeShared];
    const MTLDrawPrimitivesIndirectArguments once = {6, 1, 0, 0};
    indirect = [gDevice newBufferWithBytes:&once length:sizeof(once) options:MTLResourceStorageModeShared];
    pipelines = [NSMutableDictionary dictionary];
    NSError *error = nil;
    tint = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"tint"] error:&error];
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
    sampler = [gDevice newSamplerStateWithDescriptor:s];
    MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
    z.depthCompareFunction = MTLCompareFunctionLess;
    z.depthWriteEnabled = YES;
    nearer = [gDevice newDepthStencilStateWithDescriptor:z];
    z.depthCompareFunction = MTLCompareFunctionAlways;
    writes = [gDevice newDepthStencilStateWithDescriptor:z];
    z.depthWriteEnabled = NO;
    z.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationReplace;
    z.backFaceStencil = z.frontFaceStencil;
    stencils = [gDevice newDepthStencilStateWithDescriptor:z];
    z.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationKeep;
    z.frontFaceStencil.stencilCompareFunction = MTLCompareFunctionEqual;
    z.backFaceStencil = z.frontFaceStencil;
    equals = [gDevice newDepthStencilStateWithDescriptor:z];
    return self;
}

- (id<MTLTexture>)surface { return [self surfaceFor:MTLTextureUsageShaderRead]; }
- (id<MTLTexture>)surfaceFor:(MTLTextureUsage)usage
{
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(kFilmWidth), (id)kIOSurfaceHeight: @(kFilmHeight), (id)kIOSurfaceBytesPerElement: @4,
                                                                       (id)kIOSurfaceBytesPerRow: @(kFilmWidth * 4), (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kFilmWidth height:kFilmHeight mipmapped:NO];
    d.usage = usage;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    CFRelease(surface);
    return t;
}

/// The `n`th picture of a film: into a surface as another program does it, past Metal
- (void)paints:(id<MTLTexture>)t picture:(int)n
{
    NSMutableData *data = [NSMutableData dataWithLength:kFilmWidth * kFilmHeight * 4];
    uint8_t *to = data.mutableBytes;
    for (int y = 0; y < kFilmHeight; y++) {
        for (int x = 0; x < kFilmWidth; x++, to += 4) {
            to[0] = (uint8_t)(x + 71 * n), to[1] = (uint8_t)(y * 2 + 113 * n), to[2] = (uint8_t)((x / 16 + y / 16) % 2 * 90 + 37 * n), to[3] = 255;
        }
    }
    if (t.iosurface == NULL) {
        [t replaceRegion:MTLRegionMake2D(0, 0, kFilmWidth, kFilmHeight) mipmapLevel:0 withBytes:data.bytes bytesPerRow:kFilmWidth * 4];
        return;
    }
    IOSurfaceLock(t.iosurface, 0, NULL);
    for (int y = 0; y < kFilmHeight; y++) {
        memcpy((uint8_t *)IOSurfaceGetBaseAddress(t.iosurface) + (size_t)y * IOSurfaceGetBytesPerRow(t.iosurface), (const uint8_t *)data.bytes + y * kFilmWidth * 4, kFilmWidth * 4);
    }
    IOSurfaceUnlock(t.iosurface, 0, NULL);
}

- (NSArray<id<MTLTexture>> *)all
{
    NSArray<id<MTLTexture>> *const all = @[screen, half, ten, curved, red, eleven, plain, small, noted, laid];
    return large != nil ? [all arrayByAddingObject:large] : all;
}

- (void)fill
{
    for (id<MTLTexture> t in [[self all] arrayByAddingObject:pattern]) {
        const NSUInteger row = t.width * bytesOf(t.pixelFormat);
        NSMutableData *data = [NSMutableData dataWithLength:row * t.height];
        uint8_t *to = data.mutableBytes;
        for (NSUInteger i = 0; i < data.length; i++) {
            to[i] = (uint8_t)(bytesOf(t.pixelFormat) == 8 ? (i % 2 == 0 ? i / 8 : 0x30 + i / 128 % 11) : i / 3 + i / row * 5);
        }
        for (NSUInteger i = 0; t == eleven && i < data.length / 4; i++) {
            ((uint32_t *)to)[i] &= ~(1u << 10 | 1u << 21 | 1u << 31); // all of them numbers: for what is none there are many patterns, and a tile that is loaded and stored for nothing would have the GPU's
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 withBytes:data.bytes bytesPerRow:row];
    }
    for (id<MTLTexture> t in @[film, secondFilm, sheet, drawn]) {
        [self paints:t picture:0];
    }
    memset(count.contents, 0, count.length);
    memset(visible.contents, 0, visible.length);
    memset(taken.contents, 0, taken.length);
}

- (id<MTLRenderPipelineState>)pipeline:(const char *)fragment how:(int)how
{
    NSString *key = [NSString stringWithFormat:@"%@ %s %d %lu %lu %d %lu", vertex, fragment, how, (unsigned long)first, (unsigned long)other, hasDepth, (unsigned long)samples];
    id<MTLRenderPipelineState> state = pipelines[key];
    if (state == nil) {
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [gLibrary newFunctionWithName:vertex];
        p.fragmentFunction = [gLibrary newFunctionWithName:@(fragment)];
        p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = hasDepth ? MTLPixelFormatDepth32Float_Stencil8 : MTLPixelFormatInvalid;
        p.rasterSampleCount = samples;
        if (how == kLogic) {
            p.logicOperationEnabled = YES;
            p.logicOperation = 6; // exclusive or
        }
        for (int i = 0; i < 2; i++) {
            MTLRenderPipelineColorAttachmentDescriptor *c = p.colorAttachments[i];
            c.pixelFormat = i == 0 ? first : other;
            if (c.pixelFormat == MTLPixelFormatInvalid) {
                continue;
            }
            c.blendingEnabled = i == 0 && (how == kBlends || how == kLess);
            c.rgbBlendOperation = how == kLess ? MTLBlendOperationReverseSubtract : MTLBlendOperationAdd;
            c.sourceRGBBlendFactor = c.sourceAlphaBlendFactor = MTLBlendFactorOne;
            c.destinationRGBBlendFactor = how == kLess ? MTLBlendFactorOne : MTLBlendFactorOneMinusSourceAlpha;
            c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            c.writeMask = how == kSome ? MTLColorWriteMaskRed | MTLColorWriteMaskGreen : MTLColorWriteMaskAll;
        }
        NSError *error = nil;
        state = pipelines[key] = [gDevice newRenderPipelineStateWithDescriptor:p error:&error];
        if (state == nil) {
            fprintf(stderr, "hidden: FAILED: %s: %s\n", key.UTF8String, error.localizedDescription.UTF8String);
            exit(2);
        }
    }
    return state;
}

/// A pass that loads what is there and stores it. `more`: what else it has
enum { kNothing = 0, kSecond = 1, kDepth = 2, kFour = 4, kCounts = 8, kClears = 16 };
- (id<MTLRenderCommandEncoder>)into:(id<MTLTexture>)t with:(int)more on:(id<MTLCommandBuffer>)b
{
    MTLRenderPassDescriptor *p = [self passInto:t with:more];
    return [b renderCommandEncoderWithDescriptor:p];
}
- (MTLRenderPassDescriptor *)passInto:(id<MTLTexture>)t with:(int)more
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = (more & kFour) != 0 ? four : t;
    p.colorAttachments[0].loadAction = (more & kClears) != 0 ? MTLLoadActionClear : MTLLoadActionLoad;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.5, 0.4, 1);
    p.colorAttachments[0].storeAction = (more & kFour) != 0 ? MTLStoreActionStoreAndMultisampleResolve : MTLStoreActionStore;
    p.colorAttachments[0].resolveTexture = (more & kFour) != 0 ? t : nil;
    if ((more & kSecond) != 0) {
        p.colorAttachments[1].texture = second;
        p.colorAttachments[1].loadAction = MTLLoadActionClear;
        p.colorAttachments[1].clearColor = MTLClearColorMake(0.3, 0.8, 0.1, 1);
        p.colorAttachments[1].storeAction = MTLStoreActionDontCare;
    }
    if ((more & kDepth) != 0) {
        p.depthAttachment.texture = p.stencilAttachment.texture = depth;
        p.depthAttachment.loadAction = p.stencilAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = p.stencilAttachment.storeAction = MTLStoreActionDontCare;
    }
    p.visibilityResultBuffer = (more & kCounts) != 0 ? visible : nil;
    first = t.pixelFormat;
    other = (more & kSecond) != 0 ? second.pixelFormat : MTLPixelFormatInvalid;
    hasDepth = (more & kDepth) != 0;
    samples = (more & kFour) != 0 ? 4 : 1;
    vertex = @"corners";
    depthNow = 0.5f;
    shift = 0;
    return p;
}

- (void)sets:(id<MTLRenderCommandEncoder>)e fill:(struct Fill)f
{
    const uint32_t n = colours++;
    const float alpha = f.how == kOpaque ? 1 : 0.4f + 0.05f * (float)(n % 7);
    struct Said said = {.colour = {(float)(n * 37 % 101) / 100 * alpha, (float)(n * 61 % 97) / 96 * alpha, (float)(n * 23 % 89) / 88 * alpha, alpha}, .size = {2.0f / kWidth, 2.0f / kHeight}, .depth = depthNow, .shift = shift};
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setRenderPipelineState:[self pipeline:f.what how:f.how]];
    [e setFragmentTexture:films ? @[pattern, film, secondFilm, sheet, drawn, again][n % 6] : pattern atIndex:0];
    [e setFragmentTexture:noted atIndex:1];
    [e setFragmentSamplerState:sampler atIndex:0];
    [e setFragmentBuffer:count offset:0 atIndex:1];
    [gWhat appendFormat:@" %s%d (%.1f, %.1f)-(%.1f, %.1f)", f.what, f.how, f.x, f.y, f.right, f.bottom];
}

static void six(struct Corner c[6], struct Fill f)
{
    const struct Corner a = {{f.x, f.y}, {0, 0}}, b = {{f.right, f.y}, {1, 0}}, d = {{f.x, f.bottom}, {0, 1}}, g = {{f.right, f.bottom}, {1, 1}};
    c[0] = a, c[1] = b, c[2] = d, c[3] = b, c[4] = g, c[5] = d;
}

- (void)draw:(id<MTLRenderCommandEncoder>)e fill:(struct Fill)f
{
    struct Corner c[6];
    six(c, f);
    [self sets:e fill:f];
    [e setVertexBytes:c length:sizeof(c) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

- (void)draw:(id<MTLRenderCommandEncoder>)e film:(id<MTLTexture>)t x:(float)x y:(float)y right:(float)right bottom:(float)bottom
{
    struct Corner c[6];
    const struct Fill f = {"take", kOpaque, x, y, right, bottom};
    six(c, f);
    [self sets:e fill:f];
    [e setFragmentTexture:t atIndex:0];
    [e setVertexBytes:c length:sizeof(c) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

- (void)draw:(id<MTLRenderCommandEncoder>)e fills:(const struct Fill *)f count:(int)n
{
    for (int i = 0; i < n; i++) {
        [self draw:e fill:f[i]];
    }
}

/// Corners in a buffer, `before` of others first
- (void)place:(id<MTLRenderCommandEncoder>)e corners:(const struct Corner *)c count:(NSUInteger)n
{
    cornersUsed = cornersUsed + 4096 > corners.length ? 0 : cornersUsed;
    memcpy((uint8_t *)corners.contents + cornersUsed, c, n * sizeof(*c));
    [e setVertexBuffer:corners offset:cornersUsed atIndex:0];
    cornersUsed += (n * sizeof(*c) + 255) / 256 * 256;
}

/// Some of a picture into the small one
- (void)take:(id<MTLTexture>)from x:(float)x y:(float)y on:(id<MTLCommandBuffer>)b
{
    id<MTLRenderCommandEncoder> e = [self into:small with:kNothing on:b];
    const float l = x / kWidth, t = y / kHeight, r = (x + 84) / kWidth, d = (y + 84) / kHeight;
    const struct Corner c[6] = {{{0, 0}, {l, t}}, {{kWidth, 0}, {r, t}}, {{0, kHeight}, {l, d}}, {{kWidth, 0}, {r, t}}, {{kWidth, kHeight}, {r, d}}, {{0, kHeight}, {l, d}}};
    [self sets:e fill:(struct Fill){"take", kOpaque, x, y, x + 84, y + 84}];
    [e setVertexBytes:c length:sizeof(c) atIndex:0];
    [e setFragmentTexture:from atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [e endEncoding];
}
/// And the small one somewhere, in a pass of its own or not
- (void)put:(id<MTLRenderCommandEncoder>)e x:(float)x y:(float)y
{
    struct Corner c[6];
    const struct Fill f = {"take", kBlends, x, y, x + 84, y + 84};
    six(c, f);
    [self sets:e fill:f];
    [e setVertexBytes:c length:sizeof(c) atIndex:0];
    [e setFragmentTexture:small atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

- (void)says:(FILE *)out name:(NSString *)name error:(NSError *)error
{
    fprintf(out, "%s:", name.UTF8String);
    for (id<MTLTexture> t in [self all]) {
        const NSUInteger row = t.width * bytesOf(t.pixelFormat);
        NSMutableData *data = [NSMutableData dataWithLength:row * t.height];
        [t getBytes:data.mutableBytes bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
        uint64_t sum = 1469598103934665603u;
        for (NSUInteger i = 0; i < data.length / 8; i++) {
            sum = (sum ^ ((const uint64_t *)data.bytes)[i]) * 1099511628211u;
            sum ^= sum >> 29;
        }
        fprintf(out, " %016llx", sum);
        if (getenv("HIDDENDUMP") != NULL) { // a folder: the pictures as well
            [data writeToFile:[NSString stringWithFormat:@"%s/%@-%lu.raw", getenv("HIDDENDUMP"), name, (unsigned long)[[self all] indexOfObjectIdenticalTo:t]] atomically:YES];
        }
    }
    uint64_t sum = 0;
    for (NSUInteger i = 0; i < 32; i++) {
        sum = sum * 31 + ((const uint64_t *)count.contents)[i] * 7 + ((const uint64_t *)visible.contents)[i];
    }
    for (NSUInteger i = 0; i < taken.length / 8; i++) {
        sum = (sum ^ ((const uint64_t *)taken.contents)[i]) * 1099511628211u;
    }
    if (getenv("HIDDENDUMP") != NULL) {
        for (int k = 0; k < 3; k++) {
            id<MTLBuffer> const one = k == 0 ? count : k == 1 ? visible : taken;
            [[NSData dataWithBytes:one.contents length:one.length] writeToFile:[NSString stringWithFormat:@"%s/%@-%s.raw", getenv("HIDDENDUMP"), name, k == 0 ? "count" : k == 1 ? "visible" : "taken"] atomically:YES];
        }
    }
    fprintf(out, " %016llx%s;%s\n", sum, error != nil ? " FAILED" : "", gWhat.UTF8String);
    if (error != nil) {
        fprintf(stderr, "hidden: %s: FAILED: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    }
    fflush(out);
}

@end

#pragma mark One trap each

/// What covers, what lies under it, and what goes a pixel and a half past it, as smooth edges do
#define COVER 60, 50, 440, 330
#define UNDER 80, 70, 400, 300
#define PAST 58.5f, 48.5f, 441.5f, 331.5f
#define ALL 0, 0, kWidth, kHeight
#define THESE(...) fills:(const struct Fill[]){__VA_ARGS__} count:(int)(sizeof((const struct Fill[]){__VA_ARGS__}) / sizeof(struct Fill))
#define FILLS(...) (const struct Fill[]){__VA_ARGS__}, (int)(sizeof((const struct Fill[]){__VA_ARGS__}) / sizeof(struct Fill))

typedef void (^Steps)(World *w, id<MTLCommandBuffer> b);
/// Of one picture: draws left out, draws through windows, and textures that got no copy with passes as one wherever they can be, and with each for itself. -1: that is not asked
struct Wanted { int leftOut, cut, copies, copiesApart; };
enum { kMostPictures = 3 };

static int runCases(World *w, FILE *out, int asked, char **names)
{
    const BOOL expects = getenv("HIDDENEXPECT") != NULL;
    const char *const spared = getenv("HIDDENSPARED");
    __block int wrong = 0;
    void (^pictures)(NSString *, int, const struct Wanted *, void (^)(World *, id<MTLCommandBuffer>, int)) = ^(NSString *name, int many, const struct Wanted *said, void (^steps)(World *, id<MTLCommandBuffer>, int)) {
        BOOL wanted = asked == 0;
        for (int i = 0; i < asked; i++) {
            wanted |= [name isEqualToString:@(names[i])];
        }
        if (!wanted) {
            return;
        }
        [w fill];
        w->colours = 3;
        for (int picture = 0; picture < many; picture++) {
            @autoreleasepool {
                uint64_t before[5], after[5];
                gWhat = [NSMutableString string];
                id<MTLCommandBuffer> b = [w->queue commandBuffer];
                counts(before);
                steps(w, b, picture);
                [b commit];
                [b waitUntilCompleted];
                counts(after);
                [w says:out name:[name stringByAppendingFormat:@".%d", picture] error:b.error];
                const int gone = (int)(after[0] - before[0]), around = (int)(after[1] - before[1]), copies = (int)(after[3] - before[3]);
                const uint64_t bytes = after[4] - before[4];
                const struct Wanted *const what = &said[picture];
                fprintf(stderr, "hidden: %s.%d: %d left out, %d drawn around what covers them, %llu pixels; %d textures not copied, %llu bytes\n", name.UTF8String, picture, gone, around, after[2] - before[2], copies, bytes);
                if (expects && (gone != what->leftOut || around != what->cut)) {
                    fprintf(stderr, "hidden: %s.%d: UNEXPECTED: that was to be %d and %d\n", name.UTF8String, picture, what->leftOut, what->cut);
                    wrong++;
                }
                const int wanted = expects ? what->copies : spared != NULL && atoi(spared) != 0 ? what->copiesApart : spared != NULL ? 0 : -1;
                if (wanted >= 0 && (copies != wanted || bytes < (uint64_t)wanted * kFilmWidth * kFilmHeight * 4)) {
                    fprintf(stderr, "hidden: %s.%d: UNEXPECTED: %d textures were to get no copy\n", name.UTF8String, picture, wanted);
                    wrong++;
                }
            }
        }
    };
    // `leftOut` draws, and `cut` that go through windows, of two pictures: the first is drawn before anybody has sampled the screen
    void (^one)(NSString *, int, int, Steps) = ^(NSString *name, int leftOut, int cut, Steps steps) {
        const struct Wanted both[2] = {{leftOut, cut, -1, -1}, {leftOut, cut, -1, -1}};
        pictures(name, 2, both, ^(World *w, id<MTLCommandBuffer> b, int picture) { steps(w, b); });
    };
    /// One pass into a picture with these draws
    void (^simple)(NSString *, int, int, NSString *, int, const struct Fill *, int) = ^(NSString *name, int leftOut, int cut, NSString *into, int more, const struct Fill *f, int n) {
        one(name, leftOut, cut, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:[w valueForKey:into] with:more on:b];
            [w draw:e fills:f count:n];
            [e endEncoding];
        });
    };
    // One pass
    simple(@"whole", 1, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"nothing-over", 0, 0, @"screen", 0, FILLS({"plain", kOpaque, COVER}, {"plain", kBlends, UNDER}));
    simple(@"frame", 0, 1, @"screen", 0, FILLS({"ramp", kBlends, PAST}, {"plain", kOpaque, COVER}));
    simple(@"six", 0, 4, @"screen", 0, FILLS({"plain", kBlends, PAST}, {"plain", kOpaque, PAST}, {"plain", kBlends, PAST}, {"plain", kOpaque, PAST}, {"plain", kOpaque, PAST}, {"plain", kBlends, PAST}));
    simple(@"title", 1, 1, @"screen", 0, FILLS({"ramp", kBlends, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, 60, 90, 440, 330}, {"ramp", kOpaque, 60, 50, 440, 90}));
    simple(@"half-over", 0, 1, @"screen", 0, FILLS({"ramp", kBlends, UNDER}, {"plain", kOpaque, 60, 50, 230, 330}));
    simple(@"gap", 0, 1, @"screen", 0, FILLS({"ramp", kBlends, UNDER}, {"plain", kOpaque, 60, 50, 230, 160}, {"plain", kOpaque, 240, 170, 440, 330}, {"plain", kOpaque, 60, 170, 230, 330}));
    simple(@"blends-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"plain", kBlends, COVER}));
    simple(@"drops-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"drops", kOpaque, COVER}));
    simple(@"drops-under", 1, 0, @"screen", 0, FILLS({"drops", kOpaque, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"mask-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"masked", kOpaque, COVER}));
    simple(@"mask-under", 1, 0, @"screen", 0, FILLS({"masked", kOpaque, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"some-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"plain", kSome, COVER}));
    simple(@"some-under", 1, 0, @"screen", 0, FILLS({"plain", kSome, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"logic-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"plain", kLogic, COVER}));
    simple(@"logic-under", 1, 0, @"screen", 0, FILLS({"plain", kLogic, UNDER}, {"plain", kOpaque, COVER}));
    // Who reads the tile. (What a pass draws after such a draw is not counted as covering anything in the same pass: BroadcomV3D71RenderCommandEncoder._readsTile. In the next one it is: "passes-tile")
    simple(@"tile-over", 0, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"over", kOpaque, COVER}));
    simple(@"tile-under", 1, 0, @"screen", 0, FILLS({"over", kOpaque, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"tile-part", 0, 1, @"screen", 0, FILLS({"over", kOpaque, PAST}, {"plain", kOpaque, COVER}));
    simple(@"tile-after", 1, 0, @"screen", 0, FILLS({"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"over", kOpaque, UNDER}));
    simple(@"tile-between", 0, 0, @"screen", kSecond, FILLS({"plain", kBlends, UNDER}, {"keep", kOpaque, UNDER}, {"plain", kOpaque, COVER}, {"use", kOpaque, 100, 90, 380, 280}));
    simple(@"tile-beside", 1, 0, @"screen", kSecond, FILLS({"plain", kBlends, 80, 70, 200, 300}, {"keep", kOpaque, 260, 70, 400, 300}, {"plain", kOpaque, COVER}, {"use", kOpaque, 280, 90, 380, 280}));
    // Functions that go by their square of 2 x 2 pixels, below something whose edges are at odd ones (over two passes: "passes-steps")
    simple(@"group-whole", 1, 0, @"screen", 0, FILLS({"group", kBlends, UNDER}, {"plain", kOpaque, 61, 51, 439, 329}));
    simple(@"group-frame", 0, 0, @"screen", 0, FILLS({"group", kBlends, PAST}, {"plain", kOpaque, 61, 51, 439, 329}));
    // A second colour
    simple(@"second-under", 0, 0, @"screen", kSecond, FILLS({"both", kOpaque, UNDER}, {"plain", kOpaque, COVER}, {"use", kOpaque, 100, 90, 380, 280}));
    simple(@"second-over", 0, 0, @"screen", kSecond, FILLS({"plain", kBlends, UNDER}, {"lay", kOpaque, COVER}, {"use", kOpaque, 300, 90, 380, 280}));
    simple(@"second-beside", 1, 0, @"screen", kSecond, FILLS({"plain", kBlends, UNDER}, {"both", kOpaque, COVER}, {"use", kOpaque, 100, 90, 380, 280}));
    // Formats
    simple(@"half", 1, 1, @"half", 0, FILLS({"plain", kLess, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350}));
    simple(@"ten", 1, 1, @"ten", 0, FILLS({"plain", kLess, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350}));
    simple(@"curved", 1, 1, @"curved", 0, FILLS({"plain", kLess, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350}));
    simple(@"red", 1, 1, @"red", 0, FILLS({"plain", kLess, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350}));
    simple(@"eleven", 1, 1, @"eleven", 0, FILLS({"plain", kLess, PAST}, {"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350}));
    simple(@"samples", 0, 0, @"screen", kFour, FILLS({"plain", kBlends, UNDER}, {"plain", kOpaque, COVER}));
    // What writes has to run
    simple(@"counted-under", 0, 0, @"screen", 0, FILLS({"counted", kOpaque, UNDER}, {"plain", kOpaque, COVER}));
    simple(@"noted-under", 0, 0, @"screen", 0, FILLS({"noted", kOpaque, UNDER}, {"plain", kOpaque, COVER}));
    // More draws than are looked at: what comes behind them reads the tile, or does not
    for (int reads = 0; reads < 2; reads++) {
        one(reads ? @"many-read" : @"many", reads ? 0 : 1, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:kSecond on:b];
            [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
            for (int k = 0; k < 70; k++) {
                [w draw:e fill:(struct Fill){"plain", kBlends, 10 + 6 * k, 4, 14 + 6 * k, 30}];
            }
            [w draw:e fill:(struct Fill){reads ? "keep" : "lay", kOpaque, UNDER}];
            [e endEncoding];
            e = [w into:w->screen with:kSecond on:b];
            [w draw:e THESE({"plain", kOpaque, COVER})];
            [e endEncoding];
        });
    }
    // Depth and stencil
    void (^tested)(NSString *, int, id<MTLDepthStencilState>, id<MTLDepthStencilState>, id<MTLDepthStencilState>) = ^(NSString *name, int leftOut, id<MTLDepthStencilState> under, id<MTLDepthStencilState> over, id<MTLDepthStencilState> then) {
        one(name, leftOut, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:kDepth on:b];
            [e setStencilReferenceValue:1];
            w->depthNow = 0.3f;
            if (under != nil) {
                [e setDepthStencilState:under];
            }
            [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
            if (over != nil) {
                [e setDepthStencilState:over];
            } else if (under != nil) {
                [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:[MTLDepthStencilDescriptor new]]];
            }
            w->depthNow = 0.6f;
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            if (then != nil) {
                [e setDepthStencilState:then];
            }
            w->depthNow = 0.5f;
            [w draw:e fill:(struct Fill){"ramp", kBlends, 20, 100, 500, 200}];
            [e endEncoding];
        });
    };
    tested(@"depth-none", 1, nil, nil, nil);
    tested(@"depth-under", 0, w->writes, nil, w->nearer);
    tested(@"depth-over", 0, w->writes, w->nearer, nil);
    tested(@"depth-tested", 0, w->nearer, nil, nil);
    tested(@"stencil-under", 0, w->stencils, nil, w->equals);
    tested(@"stencil-over", 0, w->stencils, w->equals, nil);
    // Pixels that are counted
    for (int which = 0; which < 2; which++) {
        one(which ? @"counting-over" : @"counting-under", which, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:kCounts on:b];
            [e setVisibilityResultMode:which ? MTLVisibilityResultModeDisabled : MTLVisibilityResultModeCounting offset:0];
            [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
            [e setVisibilityResultMode:which ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:8];
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    // Which triangles are drawn at all
    for (int which = 0; which < 3; which++) {
        one(@[@"culled-over", @"lines-over", @"culled-under"][which], which == 2, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            [e setCullMode:which == 2 ? MTLCullModeFront : MTLCullModeNone];
            [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
            [e setCullMode:which == 0 ? MTLCullModeFront : MTLCullModeNone];
            [e setTriangleFillMode:which == 1 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    // Vertices that nobody can follow
    for (int which = 0; which < 3; which++) {
        one(@[@"bent-over", @"bent-under", @"bent-under-all"][which], which == 2, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            w->vertex = which == 0 ? @"corners" : @"bent";
            [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
            w->vertex = which == 0 ? @"bent" : @"corners";
            [w draw:e fill:which == 2 ? (struct Fill){"plain", kOpaque, ALL} : (struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    // Edges. What lies under a rectangle of its own size is gone as a whole; also if it goes past it by less than half a pixel, where no pixel has its middle. A sixteenth before that it may have one.
    // And what covers may be as much smaller
    const struct { const char *name; float by; int over, less; } edges[] = {{"none", 0, 1, 1}, {"256th", 1.0f / 256, 1, 1}, {"64th", 1.0f / 64, 1, 1}, {"quarter", 0.25f, 1, 1}, {"27", 27.0f / 64, 1, 1},
        {"28", 28.0f / 64, 0, 1}, {"29", 29.0f / 64, 0, 0}, {"31", 31.0f / 64, 0, 0}, {"half", 0.5f, 0, 0}, {"33", 33.0f / 64, 0, 0}, {"pixel", 1, 0, 0}};
    for (size_t k = 0; k < sizeof(edges) / sizeof(edges[0]); k++) {
        const float by = edges[k].by;
        simple([NSString stringWithFormat:@"edge-%s", edges[k].name], edges[k].over, !edges[k].over, @"screen", 0, FILLS({"ramp", kBlends, 60 - by, 50 - by, 440 + by, 330 + by}, {"plain", kOpaque, COVER}));
        simple([NSString stringWithFormat:@"less-%s", edges[k].name], edges[k].less, !edges[k].less, @"screen", 0, FILLS({"ramp", kBlends, COVER}, {"plain", kOpaque, 60 + by, 50 + by, 440 - by, 330 - by}));
        // Edges at a tile's: whether the next one is drawn at all goes by the same numbers. Of four samples the first is an eighth of a pixel from the edge
        simple([NSString stringWithFormat:@"tiles-%s", edges[k].name], 0, 0, @"screen", 0, FILLS({"ramp", kOpaque, 64 - by, 64 - by, 192 + by, 192 + by}));
        simple([NSString stringWithFormat:@"tiles-two-%s", edges[k].name], 0, 0, @"screen", kSecond, FILLS({"both", kOpaque, 64 - by, 96 - by, 192 + by, 160 + by}, {"use", kOpaque, 64 - by, 96 - by, 192 + by, 160 + by}));
        simple([NSString stringWithFormat:@"tiles-four-%s", edges[k].name], 0, 0, @"screen", kFour, FILLS({"ramp", kOpaque, 64 - by / 4, 64 - by / 4, 192 + by / 4, 192 + by / 4}));
    }
    // Only the sides are drawn, half a pixel to both sides of the edge
    one(@"edge-lines", 0, 1, ^(World *w, id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
        [e setTriangleFillMode:MTLTriangleFillModeLines];
        [w draw:e fill:(struct Fill){"plain", kBlends, COVER}];
        [e setTriangleFillMode:MTLTriangleFillModeFill];
        [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [e endEncoding];
    });
    // Several rectangles in one draw under the same: two beside one another that are not one together, a ring of four around a hole, and with a rim of a pixel and a half
    const struct Fill both[] = {{"plain", kOpaque, 60, 50, 230, 330}, {"ramp", kOpaque, 230, 90, 440, 300}};
    const struct Fill ring[] = {{"plain", kOpaque, 60, 50, 440, 120}, {"ramp", kOpaque, 60, 120, 150, 260}, {"plain", kOpaque, 350, 120, 440, 260}, {"ramp", kOpaque, 60, 260, 440, 330}};
    for (int which = 0; which < 3; which++) {
        const struct Fill *const over = which == 0 ? both : ring;
        const int many = which == 0 ? 2 : 4;
        one(@[@"edge-pair", @"edge-ring", @"edge-ring-rim"][(NSUInteger)which], which != 2, which == 2, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            struct Corner c[4 * 6];
            for (int k = 0; k < many; k++) {
                struct Fill f = over[k];
                const float by = which == 2 ? 1.5f : 0;
                f.x -= by, f.y -= by, f.right += by, f.bottom += by;
                six(c + 6 * k, f);
            }
            [w sets:e fill:(struct Fill){"ramp", kBlends, COVER}];
            [w place:e corners:c count:(NSUInteger)(6 * many)];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:(NSUInteger)(6 * many)];
            [w draw:e fills:over count:many];
            [e endEncoding];
        });
    }
    simple(@"edge-hole", 0, 1, @"screen", 0, FILLS({"ramp", kBlends, COVER}, {"plain", kOpaque, 60, 50, 440, 120}, {"ramp", kOpaque, 60, 120, 150, 260}, {"plain", kOpaque, 350, 120, 440, 260}, {"ramp", kOpaque, 60, 260, 440, 330}));
    // It shows in more places than there are windows: around the largest that covers it alone, with four
    simple(@"islands", 0, 1, @"screen", 0, FILLS({"ramp", kBlends, COVER}, {"plain", kOpaque, 60, 50, 91, 71}, {"plain", kOpaque, 410, 50, 440, 70}, {"plain", kOpaque, 101, 91, 401, 261}, {"plain", kOpaque, 60, 300, 90, 330},
                                                  {"plain", kOpaque, 409, 299, 440, 330}));
    // Who reads the tile between a layer and what covers it, in the middle: what lies beside that is hidden all around. And with what lies beside its own pixels in their square of four, which one column of
    // the second layer has
    simple(@"tile-middle", 1, 2, @"screen", kSecond, FILLS({"plain", kBlends, 80, 70, 200, 300}, {"ramp", kBlends, 320, 100, 380, 200}, {"plain", kBlends, 150, 130, 330, 180}, {"keep", kOpaque, 300, 120, 340, 220},
                                                           {"plain", kOpaque, COVER}, {"use", kOpaque, 290, 100, 390, 230}));
    simple(@"tile-edge", 0, 2, @"screen", kSecond, FILLS({"ramp", kOpaque, 20, 20, 480, 360}, {"plain", kBlends, 150, 100, 301, 200}, {"aside", kOpaque, 301, 101, 401, 201}, {"plain", kOpaque, COVER},
                                                         {"use", kOpaque, 290, 95, 410, 210}));
    // With what it read in a second colour that is stored: what was in the tile counts, whoever paints over it later, in the same pass or in the next. (So such a pass is not drawn as one with others)
    for (int which = 0; which < 2; which++) {
        one(which ? @"passes-second-kept" : @"second-kept", 0, 0, ^(World *w, id<MTLCommandBuffer> b) {
            MTLRenderPassDescriptor *p = [w passInto:w->screen with:kSecond];
            p.colorAttachments[1].texture = w->laid;
            p.colorAttachments[1].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            [w draw:e fill:(struct Fill){"keep", kOpaque, UNDER}];
            if (which) {
                [e endEncoding];
                e = [w into:w->screen with:0 on:b];
            }
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    // As many vertices as usual (V3DCOVERED=1), which the first draw's use up, as a window's shadow does. A picture of 1280 x 1024 has 640 tiles with two colours, for 40 vertices, and 320 with one, for 20.
    // Who reads the tile is looked at all the same, or everything below it would count as read; then the plain colours with the fewest vertices
    const BOOL usual = getenv("V3DCOVERED") == NULL || atoi(getenv("V3DCOVERED")) < 2;
    for (int which = 0; which < 2; which++) {
        one(which ? @"beyond-order" : @"beyond-reader", which ? (usual ? 2 : 3) : 0, !which, ^(World *w, id<MTLCommandBuffer> b) {
            if (w->large == nil) {
                w->large = [w texture:MTLPixelFormatBGRA8Unorm width:1280 height:1024 usage:MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead mode:MTLStorageModeShared samples:1];
                NSMutableData *data = [NSMutableData dataWithLength:1280 * 1024 * 4];
                for (NSUInteger i = 0; i < data.length; i++) {
                    ((uint8_t *)data.mutableBytes)[i] = (uint8_t)(i / 7 + i / 5120 * 3);
                }
                [w->large replaceRegion:MTLRegionMake2D(0, 0, 1280, 1024) mipmapLevel:0 withBytes:data.bytes bytesPerRow:5120];
            }
            MTLRenderPassDescriptor *p = [w passInto:w->large with:which ? kNothing : kSecond];
            if (!which) { // (the pass is as large as the smaller of its two)
                p.colorAttachments[1].texture = [w texture:MTLPixelFormatBGRA8Unorm width:1280 height:1024 usage:MTLTextureUsageRenderTarget mode:MTLStorageModeMemoryless samples:1];
            }
            id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
            struct Corner c[20 * 6];
            for (int k = 0; k < 20; k++) {
                six(c + 6 * k, (struct Fill){"take", kBlends, 60 + 18 * (float)k, 30, 76 + 18 * (float)k, 48});
            }
            [w sets:e fill:(struct Fill){"take", kBlends, 60, 30, 418, 48}];
            [w place:e corners:c count:120];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:120];
            if (which) {
                for (int k = 0; k < 7; k++) {
                    six(c + 6 * k, (struct Fill){"plain", kBlends, 80 + 40 * (float)k, 60, 110 + 40 * (float)k, 90});
                }
                [w sets:e fill:(struct Fill){"plain", kBlends, 80, 60, 350, 90}];
                [w place:e corners:c count:42];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:42];
                [w draw:e fill:(struct Fill){"plain", kBlends, 60, 51, 440, 330}];
            }
            [w draw:e fill:(struct Fill){"plain", kBlends, 60, 51, 440, 330}];
            for (int k = 0; k < 4; k++) { // the corners, put aside and back again
                const float x = k % 2 ? 430 : 60, y = k / 2 ? 321 : 51;
                six(c + 6 * k, (struct Fill){"keep", kOpaque, x, y, x + 10, y + 9});
            }
            if (!which) {
                [w sets:e fill:(struct Fill){"keep", kOpaque, 60, 51, 440, 330}];
                [w place:e corners:c count:24];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:24];
            }
            [w draw:e fill:(struct Fill){"ramp", kOpaque, 60, 51, 440, 330}];
            if (!which) {
                [w sets:e fill:(struct Fill){"use", kOpaque, 60, 51, 440, 330}];
                [w place:e corners:c count:24];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:24];
            }
            [e endEncoding];
        });
    }
    w->large = nil;
    // Two triangles that are no rectangle
    one(@"triangles-over", 0, 0, ^(World *w, id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
        [w draw:e fill:(struct Fill){"plain", kBlends, UNDER}];
        struct Corner c[6];
        six(c, (struct Fill){"plain", kOpaque, COVER});
        c[5].at.x += 12;
        [w sets:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [e setVertexBytes:c length:sizeof(c) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
    });
    // Several copies, whose places are not worked out: only under what covers the whole window
    for (int all = 0; all < 2; all++) {
        one(all ? @"copies-under-all" : @"copies-under", all, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            struct Corner c[6];
            const struct Fill f = {"plain", kBlends, 80, 70, 120, 110};
            six(c, f);
            w->shift = 90;
            [w sets:e fill:f];
            [e setVertexBytes:c length:sizeof(c) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:5];
            w->shift = 0;
            [w draw:e fill:all ? (struct Fill){"plain", kOpaque, ALL} : (struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    one(@"indirect-under", 0, 0, ^(World *w, id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
        struct Corner c[6];
        const struct Fill f = {"plain", kBlends, UNDER};
        six(c, f);
        [w sets:e fill:f];
        [e setVertexBytes:c length:sizeof(c) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:w->indirect indirectBufferOffset:0];
        [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [e endEncoding];
    });
    // What a draw that is not there tells for those after it: its programs, the first vertex of its indices, windows, the blend. Both that are left out and that go around
    for (int which = 0; which < 6; which++) {
        const int gone = which % 2 == 0, how = which / 2;
        one([NSString stringWithFormat:@"after-%s-%d", gone ? "whole" : "frame", how], gone ? 1 : 0, gone ? 0 : 1, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            const struct Fill f = gone ? (struct Fill){"ramp", kBlends, UNDER} : (struct Fill){"ramp", kBlends, PAST};
            struct Corner c[4 * 3];
            const struct Fill others[3] = {{"ramp", kBlends, 4, 20, 150, 45}, f, {"ramp", kBlends, 300, 335, 505, 380}};
            for (int k = 0; k < 3; k++) {
                const struct Fill g = others[k];
                c[4 * k] = (struct Corner){{g.x, g.y}, {0, 0}}, c[4 * k + 1] = (struct Corner){{g.right, g.y}, {1, 0}}, c[4 * k + 2] = (struct Corner){{g.x, g.bottom}, {0, 1}}, c[4 * k + 3] = (struct Corner){{g.right, g.bottom}, {1, 1}};
            }
            [w sets:e fill:f];
            [w place:e corners:c count:12];
            if (how == 2) {
                [e setScissorRect:(MTLScissorRect){30, 10, 480, 370}];
                [e setBlendColorRed:0.3f green:0.2f blue:0.9f alpha:0.4f];
            }
            void (^quad)(int) = ^(int k) {
                if (how == 0) {
                    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:w->indices indexBufferOffset:0 instanceCount:1 baseVertex:4 * k baseInstance:0];
                } else {
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:4 * k vertexCount:4];
                }
            };
            quad(1); // which is covered below, and has the first of all programs
            quad(0); // without a first vertex of its own
            quad(2);
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            [w draw:e fill:(struct Fill){"plain", kBlends, 300, 200, 500, 380}];
            [e endEncoding];
        });
    }
    // The last draw that is looked at is covered, and those behind it have its programs
    one(@"after-the-last", 1, 0, ^(World *w, id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
        for (int k = 0; k < 63; k++) {
            [w draw:e fill:(struct Fill){"plain", kBlends, 4 + 7 * k, 4, 9 + 7 * k, 30}];
        }
        const struct Fill f = {"ramp", kBlends, UNDER};
        struct Corner c[4 * 3];
        for (int k = 0; k < 3; k++) {
            const float x = k == 0 ? f.x : 100 * k, y = k == 0 ? f.y : 340, right = k == 0 ? f.right : 100 * k + 90, bottom = k == 0 ? f.bottom : 380;
            c[4 * k] = (struct Corner){{x, y}, {0, 0}}, c[4 * k + 1] = (struct Corner){{right, y}, {1, 0}}, c[4 * k + 2] = (struct Corner){{x, bottom}, {0, 1}}, c[4 * k + 3] = (struct Corner){{right, bottom}, {1, 1}};
        }
        [w sets:e fill:f];
        [w place:e corners:c count:12];
        for (int k = 0; k < 3; k++) {
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:4 * k vertexCount:4];
        }
        [e endEncoding];
        e = [w into:w->screen with:0 on:b];
        [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [e endEncoding];
    });
    // Passes: in the one what the other covers, and who looks between them
    one(@"passes", 1, 1, ^(World *w, id<MTLCommandBuffer> b) {
        id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
        [w draw:e THESE({"ramp", kBlends, PAST}, {"plain", kBlends, UNDER})];
        [e endEncoding];
        e = [w into:w->screen with:kSecond on:b];
        [w draw:e THESE({"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350})];
        [e endEncoding];
    });
    // Who reads the tile in the one before; and with what it read somewhere else, or in the same place
    void (^two)(NSString *, int, const struct Fill *, int, const struct Fill *, int) = ^(NSString *name, int leftOut, const struct Fill *f, int n, const struct Fill *g, int m) {
        one(name, leftOut, 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:kSecond on:b];
            [w draw:e fills:f count:n];
            [e endEncoding];
            MTLRenderPassDescriptor *p = [w passInto:w->screen with:kSecond];
            p.colorAttachments[1].loadAction = MTLLoadActionDontCare;
            e = [b renderCommandEncoderWithDescriptor:p];
            [w draw:e fills:g count:m];
            [e endEncoding];
        });
    };
    two(@"passes-tile", 1, FILLS({"over", kOpaque, UNDER}), FILLS({"plain", kOpaque, COVER}));
    for (int which = 0; which < 2; which++) { // drawn around what covers it; and it reads what is right beside a covered draw, from a window that begins in the middle of a square
        one(which ? @"passes-steps-beside" : @"passes-steps", 0, 1, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            [w draw:e fill:(struct Fill){"ramp", kOpaque, 20, 20, 480, 360}];
            if (which) {
                [e setScissorRect:(MTLScissorRect){439, 0, kWidth - 439, kHeight}];
            }
            [w draw:e fill:(struct Fill){"steps", kOpaque, PAST}];
            [e endEncoding];
            e = [w into:w->screen with:0 on:b];
            [w draw:e fill:(struct Fill){"plain", kOpaque, 61, 51, 439, 329}];
            [e endEncoding];
        });
    }
    two(@"passes-logic", 1, FILLS({"plain", kLogic, UNDER}), FILLS({"plain", kOpaque, COVER}));
    two(@"passes-tile-there", 0, FILLS({"plain", kBlends, UNDER}, {"keep", kOpaque, UNDER}, {"use", kOpaque, 450, 340, 500, 380}), FILLS({"plain", kOpaque, COVER}));
    two(@"passes-tile-beside", 1, FILLS({"plain", kBlends, 80, 70, 200, 300}, {"keep", kOpaque, 300, 70, 400, 300}, {"use", kOpaque, 310, 90, 380, 280}), FILLS({"plain", kOpaque, 60, 50, 290, 330}));
    for (int which = 0; which < 5; which++) { // sampled where it was covered later; beside that; copied; by a kernel; and drawn on in a parallel pass that nobody looks into
        one(@[@"sampled", @"sampled-beside", @"copied", @"kernel", @"parallel"][which], which < 2 ? 1 : 0, which < 2 ? 1 : 0, ^(World *w, id<MTLCommandBuffer> b) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
            [w draw:e THESE({"ramp", kBlends, PAST}, {"plain", kBlends, UNDER})];
            [e endEncoding];
            if (which < 2) {
                [w take:w->screen x:which == 0 ? 150 : 420 y:which == 0 ? 120 : 290 on:b];
            } else if (which == 2) {
                id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
                [c copyFromTexture:w->screen sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kWidth, kHeight, 1) toBuffer:w->taken destinationOffset:0 destinationBytesPerRow:kWidth * 4
                    destinationBytesPerImage:kWidth * 4 * kHeight];
                [c endEncoding];
            } else if (which == 3) {
                id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
                [c setComputePipelineState:w->tint];
                [c setTexture:w->screen atIndex:0];
                [c setTexture:w->small atIndex:1];
                [c dispatchThreads:MTLSizeMake(84, 84, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                [c endEncoding];
            } else {
                id<MTLParallelRenderCommandEncoder> both = [b parallelRenderCommandEncoderWithDescriptor:[w passInto:w->screen with:kSecond]];
                id<MTLRenderCommandEncoder> part = [both renderCommandEncoder];
                [w draw:part THESE({"keep", kOpaque, UNDER}, {"use", kOpaque, 450, 340, 500, 380})];
                [part endEncoding];
                [both endEncoding];
            }
            e = [w into:w->screen with:0 on:b];
            [w draw:e THESE({"plain", kOpaque, COVER}, {"plain", kBlends, 200, 100, 480, 350})];
            if (which < 4) {
                [w put:e x:330 y:200];
            }
            [e endEncoding];
        });
    }
    // As Core Animation fills a window: six times over three passes, with corners that are read between them
    one(@"fills", 0, 6, ^(World *w, id<MTLCommandBuffer> b) {
        for (int pass = 0; pass < 3; pass++) {
            id<MTLRenderCommandEncoder> e = [w into:w->screen with:pass == 1 ? kSecond : 0 on:b];
            if (pass != 0) {
                [w put:e x:pass == 1 ? 40 : 400 y:260];
            }
            [w draw:e fills:pass == 0 ? (const struct Fill[]){{"plain", kBlends, PAST}, {"plain", kOpaque, PAST}} : pass == 1 ? (const struct Fill[]){{"plain", kBlends, PAST}, {"plain", kOpaque, PAST}}
                    : (const struct Fill[]){{"plain", kOpaque, PAST}, {"plain", kBlends, PAST}} count:2];
            [e endEncoding];
            if (pass != 2) {
                [w take:w->screen x:pass == 0 ? 30 : 380 y:pass == 0 ? 20 : 270 on:b];
            }
        }
    });
    // Textures that others draw and that only covered draws sample: they get no copy for sampling, and when the cover has gone what is seen is what was drawn last. (A film is opaque and covers as well: a
    // cover with a film on it is drawn around that)
#define SCREEN(more) [w into:w->screen with:(more) on:b]
#define WANTED(...) (const struct Wanted[kMostPictures]){__VA_ARGS__}
    // Seen; covered, with a new picture; and seen again
    pictures(@"film", 3, WANTED({0, 0, 0, 0}, {1, 0, 1, 1}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
        if (picture == 1) {
            [w paints:w->film picture:1];
        }
        id<MTLRenderCommandEncoder> e = SCREEN(0);
        [w draw:e film:w->film x:80 y:70 right:400 bottom:300];
        if (picture == 1) {
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        }
        [e endEncoding];
    });
    // Its copy has never been made when it is covered
    pictures(@"film-first", 2, WANTED({1, 0, 1, 1}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
        if (picture == 0) {
            w->fresh = [w surface];
            [w paints:w->fresh picture:5];
        }
        id<MTLRenderCommandEncoder> e = SCREEN(0);
        [w draw:e film:w->fresh x:80 y:70 right:400 bottom:300];
        if (picture == 0) {
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        }
        [e endEncoding];
    });
    // As in a browser: what covers them is in the next pass
    pictures(@"film-passes", 3, WANTED({2, 0, 2, 0}, {2, 0, 2, 0}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
        if (picture < 2) {
            [w paints:w->film picture:2 + picture];
            [w paints:w->secondFilm picture:6 + picture];
        }
        id<MTLRenderCommandEncoder> e = SCREEN(0);
        [w draw:e film:w->film x:80 y:70 right:240 bottom:300];
        [w draw:e film:w->secondFilm x:240 y:70 right:400 bottom:300];
        [e endEncoding];
        e = SCREEN(kSecond);
        [w draw:e fill:picture < 2 ? (struct Fill){"plain", kOpaque, COVER} : (struct Fill){"plain", kBlends, 450, 340, 500, 380}];
        [e endEncoding];
    });
    // One is sampled by a draw that is seen as well: in the same pass, or in the last of three
    for (int apart = 0; apart < 2; apart++) {
        pictures(apart ? @"film-both-passes" : @"film-both", 2, apart ? WANTED({2, 1, 1, 0}, {0, 0, 0, 0}) : WANTED({2, 1, 1, 1}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
            if (picture == 0) {
                [w paints:w->film picture:3];
                [w paints:w->secondFilm picture:4];
            }
            id<MTLRenderCommandEncoder> e = SCREEN(0);
            [w draw:e film:w->film x:80 y:70 right:240 bottom:300];
            [w draw:e film:w->secondFilm x:240 y:70 right:400 bottom:300];
            if (picture == 0) {
                if (apart) {
                    [e endEncoding];
                    e = SCREEN(0);
                }
                [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
                if (apart) {
                    [e endEncoding];
                    e = SCREEN(0);
                }
                [w draw:e film:w->film x:8 y:8 right:200 bottom:120];
            }
            [e endEncoding];
        });
    }
    // Two textures over one surface: the one covered and the other seen, or both covered, which is one copy
    for (int both = 0; both < 2; both++) {
        pictures(both ? @"film-twice" : @"film-again", 2, both ? WANTED({2, 0, 1, 1}, {0, 0, 0, 0}) : WANTED({1, 1, 0, 0}, {0, 1, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
            if (picture == 0) {
                [w paints:w->film picture:5];
            }
            id<MTLRenderCommandEncoder> e = SCREEN(0);
            [w draw:e film:w->film x:80 y:70 right:240 bottom:300];
            if (both) {
                [w draw:e film:w->again x:240 y:70 right:400 bottom:300];
            }
            if (picture == 0) {
                [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            }
            if (!both) {
                [w draw:e film:w->again x:8 y:8 right:200 bottom:120];
            }
            [e endEncoding];
        });
    }
    // Covered in part, and drawn nobody knows where
    for (int bent = 0; bent < 2; bent++) {
        pictures(bent ? @"film-bent" : @"film-partly", 2, bent ? WANTED({0, 0, 0, 0}, {0, 0, 0, 0}) : WANTED({0, 1, 0, 0}, {0, 1, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
            [w paints:w->film picture:6 + picture];
            id<MTLRenderCommandEncoder> e = SCREEN(0);
            w->vertex = bent ? @"bent" : @"corners";
            [w draw:e film:w->film x:bent ? 40 : 58.5f y:bent ? 30 : 48.5f right:bent ? 460 : 441.5f bottom:bent ? 350 : 331.5f];
            w->vertex = @"corners";
            [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
            [e endEncoding];
        });
    }
    // More draws than are noted, the last of which samples it and is seen
    pictures(@"film-many", 2, WANTED({1, 0, 0, 0}, {1, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
        [w paints:w->film picture:8 + picture];
        id<MTLRenderCommandEncoder> e = SCREEN(0);
        [w draw:e film:w->film x:80 y:70 right:400 bottom:300];
        for (int k = 0; k < 70; k++) {
            [w draw:e fill:(struct Fill){"plain", kBlends, 10 + 6 * k, 4, 14 + 6 * k, 30}];
        }
        [w draw:e film:w->film x:8 y:336 right:200 bottom:380];
        [e endEncoding];
        e = SCREEN(0);
        [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [e endEncoding];
    });
    // Drawn into after the pass that samples it, and before the one that is drawn with that: seen, or covered. Both times its copy is made before
    for (int covered = 0; covered < 2; covered++) {
        pictures(covered ? @"film-written-under" : @"film-written", 2, covered ? WANTED({1, 0, 0, 0}, {1, 0, 0, 0}) : WANTED({0, 0, 0, 0}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
            [w paints:w->drawn picture:10 + picture];
            id<MTLRenderCommandEncoder> e = SCREEN(0);
            [w draw:e film:w->drawn x:80 y:70 right:240 bottom:300];
            [e endEncoding];
            e = [w into:w->drawn with:0 on:b];
            [w draw:e fill:(struct Fill){"ramp", kOpaque, ALL}];
            [e endEncoding];
            e = SCREEN(0);
            [w draw:e fill:covered ? (struct Fill){"plain", kOpaque, COVER} : (struct Fill){"plain", kOpaque, 260, 50, 440, 330}];
            [w draw:e film:w->drawn x:8 y:336 right:200 bottom:380];
            [e endEncoding];
        });
    }
    // Sampled by somebody else between the two passes, who makes the copy for both: seen, or covered
    for (int covered = 0; covered < 2; covered++) {
        pictures(covered ? @"film-between-under" : @"film-between", 2, covered ? WANTED({1, 0, 0, 0}, {1, 0, 0, 0}) : WANTED({0, 0, 0, 0}, {0, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
            [w paints:w->film picture:14 + picture];
            id<MTLRenderCommandEncoder> e = SCREEN(0);
            [w draw:e film:w->film x:80 y:70 right:240 bottom:300];
            [e endEncoding];
            [w take:w->film x:150 y:120 on:b];
            e = SCREEN(0);
            [w draw:e fill:covered ? (struct Fill){"plain", kOpaque, COVER} : (struct Fill){"plain", kOpaque, 260, 50, 440, 330}];
            [w put:e x:330 y:200];
            [e endEncoding];
        });
    }
    // Looked at between the two passes: some of it is drawn early, with all of its draws
    pictures(@"film-early", 2, WANTED({1, 0, 0, 0}, {1, 0, 0, 0}), ^(World *w, id<MTLCommandBuffer> b, int picture) {
        [w paints:w->film picture:12 + picture];
        id<MTLRenderCommandEncoder> e = SCREEN(0);
        [w draw:e film:w->film x:80 y:70 right:400 bottom:300];
        [e endEncoding];
        [w take:w->screen x:150 y:120 on:b];
        e = SCREEN(0);
        [w draw:e fill:(struct Fill){"plain", kOpaque, COVER}];
        [w put:e x:330 y:200];
        [e endEncoding];
    });
    fclose(out);
    return wrong != 0;
}

#pragma mark At random

static float somewhere(float most) { return in(3) ? (float)(oneOf((uint32_t)most * 4)) / 4 : (float)(oneOf((uint32_t)most / 8) * 8); }
/// Up to a sixteenth of a pixel more or less, in the steps that the GPU has: the places where a pixel more or less is drawn, and those beside them
static float hair(void) { return in(2) ? 0 : ((float)oneOf(9) - 4) / 64; }

static struct Fill some(BOOL depth, BOOL two, MTLPixelFormat format)
{
    static struct Fill last = {"plain", kOpaque, COVER};
    const char *const kinds[] = {"plain", "plain", "plain", "ramp", "take", "over", "drops", "masked"}, *const twos[] = {"plain", "plain", "both", "lay", "use", "keep", "ramp", "aside"};
    struct Fill f = {.what = two ? twos[oneOf(8)] : kinds[in(3) ? oneOf(8) : oneOf(4)], .how = in(2) ? kOpaque : in(2) ? kBlends : (int)oneOf(kSome + 1)};
    f.what = depth && in(4) ? "deep" : in(60) ? (in(2) ? "counted" : "noted") : f.what;
    const BOOL reads = strcmp(f.what, "over") == 0 || strcmp(f.what, "keep") == 0 || strcmp(f.what, "use") == 0 || strcmp(f.what, "aside") == 0;
    f.what = reads && (format == MTLPixelFormatR8Unorm || format == MTLPixelFormatRG11B10Float) ? "plain" : f.what; // (of what these have not nobody says what is read)
    if (in(3)) { // about where the last one was, a little more or less
        const float by = (float)oneOf(9) / 2 - 2 + hair();
        f.x = last.x - by, f.y = last.y - by, f.right = last.right + by, f.bottom = last.bottom + by;
    } else if (in(2)) {
        f.x = (float)oneOf(9) * 16, f.y = (float)oneOf(9) * 16, f.right = kWidth - (float)oneOf(9) * 16, f.bottom = kHeight - (float)oneOf(9) * 16;
    } else {
        const float a = somewhere(kWidth), b = somewhere(kWidth), c = somewhere(kHeight), d = somewhere(kHeight);
        f.x = MIN(a, b), f.right = MAX(a, b) + 3, f.y = MIN(c, d), f.bottom = MAX(c, d) + 3;
    }
    last = f;
    return f;
}

/// A film with a new picture, and what covers it in the next pass: the one texture whose copy for sampling is to be spared for certain, unless somebody else samples it in the same buffer
static void coveredFilm(World *w, id<MTLCommandBuffer> b)
{
    [w paints:w->secondFilm picture:(int)oneOf(16)];
    const float x = (float)oneOf(200), y = (float)oneOf(150);
    id<MTLRenderCommandEncoder> e = [w into:w->screen with:0 on:b];
    [w draw:e film:w->secondFilm x:x y:y right:x + 200 bottom:y + 140];
    [e endEncoding];
    e = [w into:w->screen with:0 on:b];
    [w draw:e fill:(struct Fill){"ramp", kOpaque, x - (float)oneOf(3), y - (float)oneOf(3), x + 200, y + 140 + (float)oneOf(3)}];
    [e endEncoding];
}

static void anything(World *w, id<MTLCommandBuffer> b)
{
    if (w->films && in(4)) {
        coveredFilm(w, b);
        return;
    }
    NSArray<id<MTLTexture>> *const targets = @[w->screen, w->screen, w->screen, w->screen, w->half, w->ten, w->curved, w->red, w->eleven, w->plain];
    id<MTLTexture> const t = targets[oneOf((uint32_t)targets.count)];
    const uint32_t passes = 1 + oneOf(5);
    const BOOL seconds = in(3) && t != w->red && t != w->eleven;
    const uint32_t painted = w->films ? oneOf(16) : 0;
    for (int k = 0; k < 4; k++) {
        if ((painted >> k & 1) != 0) {
            [w paints:@[w->film, w->secondFilm, w->sheet, w->drawn][(NSUInteger)k] picture:(int)oneOf(16)];
        }
    }
    for (uint32_t pass = 0; pass < passes; pass++) {
        const int more = (seconds && !in(3) ? kSecond : 0) | (in(9) ? kDepth : 0) | (in(12) ? kCounts : 0) | (in(25) ? kClears : 0);
        id<MTLRenderCommandEncoder> e = [w into:t with:more on:b];
        [gWhat appendFormat:@" | %d:", more];
        const uint32_t draws = in(15) ? 60 + oneOf(20) : 1 + oneOf(8);
        for (uint32_t n = 0; n < draws; n++) {
            struct Fill f = some((more & kDepth) != 0, (more & kSecond) != 0, t.pixelFormat);
            f.what = w->films && strcmp(f.what, "plain") == 0 && in(2) ? "take" : f.what;
            if (draws > 20 && !in(6)) {
                f.right = MIN(f.right, f.x + 20), f.bottom = MIN(f.bottom, f.y + 20);
            }
            if (in(7)) {
                const NSUInteger x = oneOf(200), y = oneOf(150);
                [e setScissorRect:in(2) ? (MTLScissorRect){0, 0, kWidth, kHeight} : (MTLScissorRect){x, y, kWidth - x - oneOf(200), kHeight - y - oneOf(150)}];
            }
            if (in(15)) {
                [e setCullMode:in(2) ? MTLCullModeNone : MTLCullModeFront];
            }
            if ((more & kDepth) != 0 && in(2)) {
                [e setDepthStencilState:@[w->nearer, w->writes, w->stencils, w->equals][oneOf(4)]];
                [e setStencilReferenceValue:oneOf(2)];
            }
            if ((more & kCounts) != 0 && in(2)) {
                [e setVisibilityResultMode:in(2) ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:8 * n % 128];
            }
            w->depthNow = (float)(1 + oneOf(8)) / 10;
            w->vertex = in(15) ? @"bent" : @"corners";
            if (in(4)) { // by indices, with a first vertex, or the same again beside it, with nothing told between them
                struct Corner c[8];
                for (int k = 0; k < 2; k++) {
                    const float by = 40 * (float)k;
                    c[4 * k] = (struct Corner){{f.x + by, f.y}, {0, 0}}, c[4 * k + 1] = (struct Corner){{f.right + by, f.y}, {1, 0}}, c[4 * k + 2] = (struct Corner){{f.x + by, f.bottom}, {0, 1}},
                    c[4 * k + 3] = (struct Corner){{f.right + by, f.bottom}, {1, 1}};
                }
                [w sets:e fill:f];
                [w place:e corners:c count:8];
                const int how = (int)oneOf(3);
                for (int k = in(2); k >= 0; k--) {
                    if (how == 0) {
                        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:w->indices indexBufferOffset:0 instanceCount:1 baseVertex:4 * k baseInstance:0];
                    } else {
                        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:4 * k vertexCount:4 instanceCount:how == 2 && in(3) ? 2 : 1];
                    }
                }
            } else {
                [w draw:e fill:f];
            }
        }
        [e endEncoding];
        if (w->films && in(4)) { // somebody draws into what was sampled
            e = [w into:w->drawn with:0 on:b];
            [w draw:e fill:(struct Fill){"ramp", in(2) ? kOpaque : kBlends, (float)oneOf(200), (float)oneOf(150), 512, 384}];
            [e endEncoding];
        }
        if (in(2)) { // somebody looks, and it is put somewhere later
            if (in(6)) {
                id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
                [c copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(40, 40, 0) sourceSize:MTLSizeMake(200, 200, 1) toBuffer:w->taken destinationOffset:0 destinationBytesPerRow:200 * 8
                    destinationBytesPerImage:200 * 8 * 200];
                [c endEncoding];
            } else {
                [w take:t x:(float)oneOf(420) y:(float)oneOf(290) on:b];
                e = [w into:t with:0 on:b];
                [w put:e x:(float)oneOf(420) y:(float)oneOf(290)];
                [e endEncoding];
            }
        }
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = argc > 3 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        FILE *out = gLibrary != nil ? fopen(argv[2], "w") : NULL;
        if (out == NULL || (strcmp(argv[3], "random") == 0 && argc != 6)) {
            fprintf(stderr, "hidden: %s\n", error.localizedDescription.UTF8String ?: "hidden <functions> <what comes out> random <seed> <how many>, or cases");
            return 2;
        }
        World *w = [World new];
        if (strcmp(argv[3], "cases") == 0) {
            return runCases(w, out, argc - 4, argv + 4);
        }
        const int many = atoi(argv[5]);
        for (int n = getenv("HIDDENONE") != NULL ? atoi(getenv("HIDDENONE")) : 0; n < many; n++) { // HIDDENONE=<n>: that one alone, if it stands for itself (each eighth does)
            @autoreleasepool {
                gChance = strtoull(argv[4], NULL, 0) * 1000003 + (uint64_t)n * 7919 + 17;
                oneOf(2), oneOf(2), oneOf(2);
                gWhat = [NSMutableString string];
                w->colours = (uint32_t)n;
                w->films = n % 2 != 0;
                if (n % 8 == 0 || getenv("HIDDENONE") != NULL) {
                    [w fill];
                }
                id<MTLCommandBuffer> b = [w->queue commandBuffer];
                anything(w, b);
                [b commit];
                [b waitUntilCompleted];
                [w says:out name:[NSString stringWithFormat:@"%d", n] error:b.error];
                if (getenv("HIDDENONE") != NULL) {
                    break;
                }
            }
        }
        uint64_t told[5];
        counts(told);
        fprintf(stderr, "hidden: %d command buffers; %llu draws left out, %llu drawn around what covers them, %llu pixels less to colour, %llu textures not copied\n", many, told[0], told[1], told[2], told[3]);
        fclose(out);
        return 0;
    }
}
