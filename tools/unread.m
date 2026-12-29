// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  unread.m
//
//  unread <unread.metallib> [<case>]: each case is a pass that reads a picture in some way, and is drawn twice: once as it is, and once after every pixel of the picture was changed that no draw of the pass
//  may read by the plug-in's answer (BroadcomV3D71LookingDraw.h). Both have to be the same: whoever has only the named pixels finished gets the right pixels. So this finds what tools/regions.py cannot
//  see, as it hears of the texture unit alone: pictures that are read as a buffer, or by a texture whose pixels are of another size, and draws that nobody noted (`looksAll`). An answer of "unknown" is
//  right for all of them but those that are marked here as known.
//
//  A line for each case; exit 0 when all hold.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

extern id<MTLDevice> pretendDevice(void);

struct Box {    // struct BroadcomV3D71Box
    uint16_t left, top, right, bottom;
    uint8_t covers;
    bool drawn;
};
struct Vertex {
    float at[4], uv[2];
};
struct Args {
    float offset[2];
    int pixels[2];
};

@interface NSObject (BroadcomV3D71Job)
- (uint32_t)tilesOf:(id)texture level:(NSUInteger)level slice:(NSUInteger)slice width:(uint32_t)width height:(uint32_t)height readBy:(id)draw into:(struct Box *)boxes why:(NSString **)why;
- (NSArray *)looking;
- (BOOL)looksAll;
@end

enum { kSide = 64 }; // pixels of the pictures that are read, and of those that are drawn

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static const char *gOnly;
static unsigned gCases, gFailed;

#pragma mark What the plug-in says

static id<MTLTexture> gAskedFor; // nil: nobody asks now
static NSUInteger gLevel, gSlice;
static uint32_t gWidth = 1, gHeight = 1; // of the tiles that are asked for, in pixels
static NSMutableData *gBoxes;    // struct Box
static BOOL gUnknown, gAsked;
static IMP gDrawPass;

static void asks(NSObject *job)
{
    gAsked = YES;
    gUnknown |= !job.looksAll;
    for (id draw in job.looking) {
        struct Box boxes[8];
        NSString *why = nil;
        const uint32_t count = [job tilesOf:gAskedFor level:gLevel slice:gSlice width:gWidth height:gHeight readBy:draw into:boxes why:&why];
        if (count == UINT32_MAX) {
            gUnknown = YES;
        } else {
            for (uint32_t k = 0; k < count; k++) {
                const struct Box b = {.left = (uint16_t)(boxes[k].left * gWidth), .top = (uint16_t)(boxes[k].top * gHeight), .right = (uint16_t)(boxes[k].right * gWidth), .bottom = (uint16_t)(boxes[k].bottom * gHeight)};
                [gBoxes appendBytes:&b length:sizeof(b)];
            }
        }
    }
}

/// In the place of -[BroadcomV3D71Job tellsReads], which it calls before the GPU runs if it noted a draw
static void tellsReads(id job, __unused SEL command)
{
    if (gAskedFor != nil) {
        asks(job);
    }
}

/// And of -drawPass: a job that noted none says so by `looksAll`
static id drawPass(NSObject *job, SEL command)
{
    if (gAskedFor != nil && job.looking == nil) {
        asks(job);
    }
    return ((id (*)(id, SEL))gDrawPass)(job, command);
}

#pragma mark Pictures

static uint8_t any(void)
{
    static uint64_t seed = 5;
    seed = seed * 6364136223846793005ull + 1442695040888963407ull;
    return (uint8_t)(seed >> 40);
}

static NSUInteger bytesOf(MTLPixelFormat format)
{
    return format == MTLPixelFormatR8Unorm ? 1 : format == MTLPixelFormatRGBA16Float ? 8 : 4;
}

/// Gives a level of a texture new pixels, but for those in `boxes`
static void fill(id<MTLTexture> t, NSUInteger level, NSUInteger slice, NSData *boxes)
{
    const NSUInteger width = MAX(t.width >> level, 1), height = MAX(t.height >> level, 1), each = bytesOf(t.pixelFormat);
    const MTLRegion all = MTLRegionMake2D(0, 0, width, height);
    NSMutableData *data = [NSMutableData dataWithLength:width * height * each];
    uint8_t *pixels = data.mutableBytes;
    [t getBytes:pixels bytesPerRow:width * each bytesPerImage:0 fromRegion:all mipmapLevel:level slice:slice];
    const struct Box *const kept = boxes.bytes;
    for (NSUInteger k = 0; k < width * height; k++) {
        const NSUInteger x = k % width, y = k / width;
        bool keeps = false;
        for (NSUInteger b = 0; b < boxes.length / sizeof(struct Box); b++) {
            keeps |= x >= kept[b].left && x < kept[b].right && y >= kept[b].top && y < kept[b].bottom;
        }
        for (NSUInteger n = 0; n < each && !keeps; n++) {
            pixels[k * each + n] = each == 8 && n % 2 != 0 ? any() % 60 : any(); // (halves that are numbers)
        }
    }
    [t replaceRegion:all mipmapLevel:level slice:slice withBytes:pixels bytesPerRow:width * each bytesPerImage:0];
}

static MTLTextureDescriptor *described(MTLPixelFormat format, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSide height:kSide mipmapped:NO];
    d.usage = usage;
    d.storageMode = MTLStorageModeShared;
    return d;
}

#pragma mark Cases

typedef void (^Draws)(id<MTLRenderCommandEncoder> e);

/// One case: `picture` is what is read, or nobody knows how. `known`: that has to be known. `late` runs between the encoding and the commit
static void try(const char *name, id<MTLTexture> picture, BOOL known, void (^late)(void), Draws draws)
{
    if (gOnly != NULL && strcmp(gOnly, name) != 0) {
        return;
    }
    fill(picture, gLevel, gSlice, nil);
    NSMutableData *drawn[2];
    gBoxes = [NSMutableData data];
    gUnknown = gAsked = NO;
    unsigned failed = 0, differ = 0;
    for (int k = 0; k < 2; k++) @autoreleasepool {
        id<MTLTexture> into = [gDevice newTextureWithDescriptor:described(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget)];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = into;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        draws(e);
        [e endEncoding];
        if (late != nil) {
            late();
        }
        gAskedFor = k == 0 ? picture : nil;
        [buffer commit];
        [buffer waitUntilCompleted];
        gAskedFor = nil;
        failed += buffer.status != MTLCommandBufferStatusCompleted;
        drawn[k] = [NSMutableData dataWithLength:4 * kSide * kSide];
        [into getBytes:drawn[k].mutableBytes bytesPerRow:4 * kSide fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
        if (k == 0 && !gUnknown) {
            fill(picture, gLevel, gSlice, gBoxes);
        }
    }
    const uint32_t *const one = drawn[0].bytes, *const other = drawn[1].bytes;
    BOOL same = YES;
    for (unsigned k = 0; k < kSide * kSide; k++) {
        differ += one[k] != other[k];
        same &= one[k] == one[0];
    }
    // (a picture of one colour would say nothing)
    const char *const wrong = failed != 0 ? "a pass failed" : !gAsked ? "nobody asked" : differ != 0 ? "WRONG PIXELS" : same ? "nothing is drawn" : known && gUnknown ? "should be known" : NULL;
    printf("%-22s %s", name, wrong != NULL ? wrong : gUnknown ? "unknown" : "known");
    if (differ != 0) {
        printf(": %u of %u, after it was said that these are read:", differ, kSide * kSide);
        const struct Box *const boxes = gBoxes.bytes;
        for (NSUInteger k = 0; k < gBoxes.length / sizeof(*boxes); k++) {
            printf(" (%u, %u)-(%u, %u)", boxes[k].left, boxes[k].top, boxes[k].right, boxes[k].bottom);
        }
        printf("%s", gBoxes.length == 0 ? " none" : "");
    }
    printf("\n");
    gCases++;
    gFailed += wrong != NULL;
}

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        fprintf(stderr, "unread: %s and %s: %s\n", vertex.UTF8String, fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2 && argc != 3) {
            fprintf(stderr, "unread <unread.metallib> [<case>]\n");
            return 2;
        }
        gOnly = argc == 3 ? argv[2] : NULL;
        setenv("V3DREADS", "/dev/null", 1); // or no draw is noted
        gDevice = pretendDevice();
        Class job = NSClassFromString(@"BroadcomV3D71Job");
        if (gDevice == nil || class_getInstanceMethod(job, @selector(looksAll)) == NULL) {
            fprintf(stderr, "unread: no V3D, or a plug-in that does not say what a draw reads\n");
            return 2;
        }
        method_setImplementation(class_getInstanceMethod(job, NSSelectorFromString(@"tellsReads")), (IMP)tellsReads);
        gDrawPass = method_setImplementation(class_getInstanceMethod(job, NSSelectorFromString(@"drawPass")), (IMP)drawPass);
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        gQueue = [gDevice newCommandQueue];

        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> edge = [gDevice newSamplerStateWithDescriptor:s];
        s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeRepeat;
        id<MTLSamplerState> again = [gDevice newSamplerStateWithDescriptor:s];
        s.mipFilter = MTLSamplerMipFilterLinear;
        id<MTLSamplerState> levels = [gDevice newSamplerStateWithDescriptor:s];

        id<MTLTexture> plain = [gDevice newTextureWithDescriptor:described(MTLPixelFormatBGRA8Unorm, MTLTextureUsageShaderRead)];
        id<MTLTexture> other = [gDevice newTextureWithDescriptor:described(MTLPixelFormatBGRA8Unorm, MTLTextureUsageShaderRead)];
        fill(other, 0, 0, nil);
        // the same picture as a texture and as a buffer
        id<MTLBuffer> memory = [gDevice newBufferWithLength:4 * kSide * kSide options:MTLResourceStorageModeShared];
        id<MTLTexture> picture = [memory newTextureWithDescriptor:described(MTLPixelFormatBGRA8Unorm, MTLTextureUsageShaderRead) offset:0 bytesPerRow:4 * kSide];
        MTLTextureDescriptor *d = described(MTLPixelFormatBGRA8Unorm, MTLTextureUsageShaderRead);
        d.height = kSide / 2;
        id<MTLTexture> below = [memory newTextureWithDescriptor:d offset:4 * kSide * kSide / 2 bytesPerRow:4 * kSide];
        // textures of one size over one buffer: one, and others with pixels of another size, with shorter lines, and that begins twenty lines on
        id<MTLBuffer> lines = [gDevice newBufferWithLength:16 * kSide * kSide options:MTLResourceStorageModeShared];
        id<MTLTexture> (^over)(MTLPixelFormat, NSUInteger, NSUInteger) = ^(MTLPixelFormat format, NSUInteger offset, NSUInteger rowBytes) {
            return [lines newTextureWithDescriptor:described(format, MTLTextureUsageShaderRead) offset:offset bytesPerRow:rowBytes];
        };
        id<MTLTexture> words = over(MTLPixelFormatBGRA8Unorm, 0, 8 * kSide), bytes = over(MTLPixelFormatR8Unorm, 0, 8 * kSide), halves = over(MTLPixelFormatRGBA16Float, 0, 8 * kSide);
        id<MTLTexture> shorter = over(MTLPixelFormatBGRA8Unorm, 0, 4 * kSide), later = over(MTLPixelFormatBGRA8Unorm, 8 * kSide * 20, 8 * kSide);
        // addresses that a function finds in memory
        id<MTLBuffer> finds = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared], names = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
        *(uint64_t *)finds.contents = memory.gpuAddress;
        // a view of a view
        d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:4 * kSide height:4 * kSide mipmapped:YES];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = 5;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> deep = [gDevice newTextureWithDescriptor:d];
        id<MTLTexture> view = [[deep newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2DArray levels:NSMakeRange(1, 3) slices:NSMakeRange(1, 3)]
            newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(1, 1) slices:NSMakeRange(2, 1)];
        id<MTLTexture> small = [deep newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 6) slices:NSMakeRange(0, 1)];

        // A rectangle over all of the pass that looks at the middle of the picture, from a quarter to a half
        void (^quad)(id<MTLRenderCommandEncoder>, NSString *, NSString *, float, float) = ^(id<MTLRenderCommandEncoder> e, NSString *vertex, NSString *fragment, float from, float to) {
            struct Vertex v[6];
            static const uint8_t corners[6] = {0, 1, 2, 2, 1, 3};
            for (int k = 0; k < 6; k++) {
                const int x = corners[k] & 1, y = corners[k] >> 1;
                v[k] = (struct Vertex){{x != 0 ? 1 : -1, y != 0 ? -1 : 1, 0, 1}, {x != 0 ? to : from, y != 0 ? to : from}};
            }
            [e setRenderPipelineState:pipeline(vertex, fragment)];
            [e setVertexBytes:v length:sizeof(v) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        };
#define CASE(name, picture, known, late, ...) try(name, picture, known, late, ^(id<MTLRenderCommandEncoder> e) { [e setFragmentSamplerState:edge atIndex:0]; __VA_ARGS__ })
        CASE("plain", plain, YES, nil, [e setFragmentTexture:plain atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        gWidth = 16;
        gHeight = 8;
        CASE("tiles", plain, YES, nil, [e setFragmentTexture:plain atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.23f, 0.53f););
        gWidth = gHeight = 1;
        // Read as a buffer, by a draw that samples nothing, and by one that samples something else
        CASE("buffer", picture, NO, nil, [e setFragmentBuffer:memory offset:0 atIndex:1]; quad(e, @"v_plain", @"f_buffer", 0, 1););
        CASE("buffer-and-texture", picture, NO, nil, [e setFragmentBuffer:memory offset:0 atIndex:1]; [e setFragmentTexture:other atIndex:0]; quad(e, @"v_plain", @"f_bufferand", 0, 1););
        CASE("vertex-buffer", picture, NO, nil, [e setVertexBuffer:memory offset:0 atIndex:1]; quad(e, @"v_buffer", @"f_colour", 0, 1););
        CASE("found", picture, NO, nil, [e useResource:memory usage:MTLResourceUsageRead stages:MTLRenderStageFragment]; [e setFragmentBuffer:finds offset:0 atIndex:1]; quad(e, @"v_plain", @"f_finds", 0, 1););
        CASE("found-and-texture", picture, NO, nil, [e useResource:memory usage:MTLResourceUsageRead stages:MTLRenderStageFragment]; [e setFragmentBuffer:finds offset:0 atIndex:1];
             [e setFragmentTexture:other atIndex:0]; quad(e, @"v_plain", @"f_findsand", 0, 1););
        CASE("vertex-texture", plain, NO, nil, [e setVertexTexture:plain atIndex:0]; quad(e, @"v_texture", @"f_colour", 0, 1););
        // An argument buffer that names the texture once the pass is encoded
        CASE("named-late", plain, NO, ^{ *(MTLResourceID *)names.contents = plain.gpuResourceID; }, *(MTLResourceID *)names.contents = other.gpuResourceID; [e setFragmentBuffer:names offset:0 atIndex:1];
             [e useResource:plain usage:MTLResourceUsageRead stages:MTLRenderStageFragment]; [e useResource:other usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
             quad(e, @"v_plain", @"f_names", 0, 1););
        // Other textures over the same memory
        CASE("wider-pixels", words, NO, nil, [e setFragmentTexture:halves atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        CASE("smaller-pixels", words, NO, nil, [e setFragmentTexture:bytes atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        CASE("shorter-lines", words, NO, nil, [e setFragmentTexture:shorter atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        CASE("later-lines", words, NO, nil, [e setFragmentTexture:later atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        CASE("half-of-it", picture, NO, nil, [e setFragmentTexture:below atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        gLevel = 2;
        gSlice = 3;
        CASE("view-of-a-view", deep, YES, nil, [e setFragmentTexture:view atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.5f););
        gLevel = 1;
        gSlice = 0;
        CASE("levels", deep, NO, nil, [e setFragmentTexture:small atIndex:0]; [e setFragmentSamplerState:levels atIndex:0]; quad(e, @"v_plain", @"f_plain", 0.25f, 0.75f););
        gLevel = 0;
        // Numbers
        const struct Args least = {{0, 0}, {INT32_MIN, 0}}, far = {{0, 0x1p24f}, {0, 0}};
        d = described(MTLPixelFormatBGRA8Unorm, MTLTextureUsageShaderRead);
        d.height = 27;
        id<MTLTexture> uneven = [gDevice newTextureWithDescriptor:d];
        CASE("opposite-of-least", plain, NO, nil, [e setFragmentTexture:plain atIndex:0]; [e setFragmentBytes:&least length:sizeof(least) atIndex:0]; quad(e, @"v_plain", @"f_opposite", 0, 1););
        CASE("size-of-least", plain, NO, nil, [e setFragmentTexture:plain atIndex:0]; [e setFragmentBytes:&least length:sizeof(least) atIndex:0]; quad(e, @"v_plain", @"f_size", 0, 1););
        CASE("far-away", uneven, NO, nil, [e setFragmentTexture:uneven atIndex:0]; [e setFragmentSamplerState:again atIndex:0]; [e setFragmentBytes:&far length:sizeof(far) atIndex:0];
             quad(e, @"v_plain", @"f_far", 0.25f, 0.5f););
        // What is no draw
        MTLTileRenderPipelineDescriptor *t = [MTLTileRenderPipelineDescriptor new];
        t.tileFunction = [gLibrary newFunctionWithName:@"k_tile"];
        t.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        t.threadgroupSizeMatchesTileSize = YES;
        id<MTLRenderPipelineState> tiles = [gDevice newRenderPipelineStateWithTileDescriptor:t options:MTLPipelineOptionNone reflection:NULL error:&error];
        CASE("tile-function", plain, NO, nil, [e setRenderPipelineState:tiles]; [e setTileTexture:plain atIndex:0]; [e dispatchThreadsPerTile:MTLSizeMake(e.tileWidth, e.tileHeight, 1)];);
        MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
        l.commandTypes = MTLIndirectCommandTypeDraw;
        l.inheritBuffers = l.inheritPipelineState = YES;
        id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:MTLResourceStorageModeShared];
        [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:0];
        CASE("list-of-commands", plain, NO, nil, [e setFragmentTexture:other atIndex:0]; quad(e, @"v_plain", @"f_plain", 0, 1); [e setFragmentTexture:plain atIndex:0];
             [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];);
        printf("unread: %u cases, %u wrong\n", gCases, gFailed);
        return gCases == 0 || gFailed != 0;
    }
}
