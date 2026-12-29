// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  meshes.m
//
//  meshes <metallib> <folder> [<case>...]: draws of meshes, each into <folder>/<case>.raw: its pictures (RGBA, 8 bits each, one after the other), and after them the numbers that its functions
//  wrote. With the device that tools/programs/pretend.m gives, so that tools/meshes.sh can compare this Mac's GPU with ours. "same-<case>" is drawn some other way and has to be the picture of
//  <case>. "random<n>": meshes of tools/meshes.metal's o_random, at random by that number. "--list": the names of the cases. "--refused": what ours refuses, and with which words (not for
//  this Mac's GPU).
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);

enum { W = 160, H = 120 };
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary, gLinked; // the second: a function that others are linked with
static NSMutableData *gOut;

static MTLSize size(NSUInteger x, NSUInteger y, NSUInteger z)
{
    return MTLSizeMake(x, y, z);
}

static id<MTLFunction> function(NSString *name)
{
    id<MTLFunction> f = name != nil ? [gLibrary newFunctionWithName:name] : nil;
    if (name != nil && f == nil) {
        printf("FAILED: there is no function %s\n", name.UTF8String);
        exit(1);
    }
    return f;
}

static MTLMeshRenderPipelineDescriptor *descriptor(NSString *object, NSString *mesh, NSString *fragment)
{
    MTLMeshRenderPipelineDescriptor *d = [MTLMeshRenderPipelineDescriptor new];
    d.label = mesh;
    d.objectFunction = function(object);
    d.meshFunction = function(mesh);
    d.fragmentFunction = function(fragment);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    return d;
}

static id<MTLRenderPipelineState> made(MTLMeshRenderPipelineDescriptor *d)
{
    NSError *error = nil;
    id<MTLRenderPipelineState> p = [gDevice newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:NULL error:&error];
    if (p == nil) {
        printf("FAILED: no pipeline of %s: %s\n", d.label.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return p;
}

static id<MTLRenderPipelineState> meshes(NSString *object, NSString *mesh, NSString *fragment)
{
    return made(descriptor(object, mesh, fragment));
}

static id<MTLRenderPipelineState> plain(NSString *vertex, NSString *fragment, MTLPixelFormat depth)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = function(vertex);
    d.fragmentFunction = function(fragment);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.depthAttachmentPixelFormat = depth;
    return [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
}

static id<MTLTexture> picture(MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger layers, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = usage;
    d.storageMode = format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared;
    if (layers > 1) {
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = layers;
    }
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLTexture> target(NSUInteger layers)
{
    return picture(MTLPixelFormatRGBA8Unorm, W, H, layers, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
}

static MTLRenderPassDescriptor *pass(id<MTLTexture> into)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1);
    p.renderTargetArrayLength = into.arrayLength > 1 ? into.arrayLength : 0;
    return p;
}

static void keepPicture(id<MTLTexture> t)
{
    const NSUInteger line = t.width * 4, bytes = line * t.height;
    for (NSUInteger layer = 0; layer < t.arrayLength; layer++) {
        const NSUInteger at = gOut.length;
        [gOut increaseLengthBy:bytes];
        [t getBytes:(uint8_t *)gOut.mutableBytes + at bytesPerRow:line bytesPerImage:bytes fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 slice:layer];
    }
}

/// So many numbers, all 0
static id<MTLBuffer> numbers(NSUInteger count)
{
    id<MTLBuffer> b = [gDevice newBufferWithLength:count * 4 options:MTLResourceStorageModeShared];
    memset(b.contents, 0, count * 4);
    return b;
}

static id<MTLBuffer> these(const void *bytes, NSUInteger length)
{
    return [gDevice newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
}

static void keepNumbers(id<MTLBuffer> b)
{
    [gOut appendBytes:b.contents length:b.length];
}

static id<MTLCommandBuffer> commands(void)
{
    MTLCommandBufferDescriptor *d = [MTLCommandBufferDescriptor new];
    d.errorOptions = MTLCommandBufferErrorOptionEncoderExecutionStatus; // with it Metal says more of what fails
    return [gQueue commandBufferWithDescriptor:d];
}

static void finish(id<MTLCommandBuffer> c)
{
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        printf("FAILED: %s\n", c.error.localizedDescription.UTF8String);
    }
}

/// One pass over the whole of a picture, which is kept
static void draw(id<MTLTexture> into, void (^block)(id<MTLRenderCommandEncoder>))
{
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass(into)];
    block(e);
    [e endEncoding];
    finish(c);
    keepPicture(into);
}

static void rect(id<MTLRenderCommandEncoder> e, float left, float top, float right, float bottom, float r, float g, float b, float depth)
{
    const float corners[4] = {left, top, right, bottom}, colour[4] = {r, g, b, depth};
    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [e setVertexBytes:colour length:sizeof(colour) atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

#pragma mark A sheet of rows

struct Asked { uint32_t rows, most, kind; float height; };
static const struct Asked kAsked = {10, 5, 0, 11};
static const uint32_t kCounts[10] = {3, 0, 5, 1, 0, 0, 4, 2, 5, 1};

static void setRows(id<MTLRenderCommandEncoder> e, id<MTLBuffer> counts)
{
    [e setObjectBytes:&kAsked length:sizeof(kAsked) atIndex:0];
    [e setObjectBuffer:counts offset:0 atIndex:1];
}

static void drawRows(id<MTLRenderCommandEncoder> e)
{
    [e drawMeshThreadgroups:size(10, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
}

static void sheet(NSString *fragment, void (^change)(MTLMeshRenderPipelineDescriptor *))
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", fragment);
    if (change != nil) {
        change(d);
    }
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:made(d)];
        setRows(e, these(kCounts, sizeof(kCounts)));
        drawRows(e);
    });
}

static void rows(void) { sheet(@"f_seen", nil); }
static void nothing(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
        setRows(e, numbers(10)); // each object threadgroup asks for none
        drawRows(e);
        [e drawMeshThreadgroups:size(0, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
        rect(([e setRenderPipelineState:plain(@"v_rect", @"f_plain", MTLPixelFormatInvalid)], e), 20, 20, 40, 41, 1, 1, 0, 0.5f);
    });
}
/// Blended over each other, so that the order counts: the sheet twice, and a rectangle between
static void blended(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", @"f_half");
    d.colorAttachments[0].blendingEnabled = YES;
    d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        struct Asked asked = kAsked;
        id<MTLRenderPipelineState> state = made(d);
        [e setRenderPipelineState:state];
        setRows(e, these(kCounts, sizeof(kCounts)));
        drawRows(e);
        rect(([e setRenderPipelineState:plain(@"v_rect", @"f_plain", MTLPixelFormatInvalid)], e), 20, 5, 60, 90, 0, 0.5f, 0.75f, 0.5f);
        [e setRenderPipelineState:state];
        asked.height = 7;
        [e setObjectBytes:&asked length:sizeof(asked) atIndex:0];
        drawRows(e);
    });
}
static void scissored(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
        [e setScissorRect:(MTLScissorRect){17, 13, 70, 71}];
        [e setViewport:(MTLViewport){8, 4, W, H, 0, 1}];
        setRows(e, these(kCounts, sizeof(kCounts)));
        drawRows(e);
    });
}
/// Without a fragment function: only depth, which a rectangle behind shows
static void depthOnly(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", nil);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatInvalid;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
    s.depthCompareFunction = MTLCompareFunctionLess;
    s.depthWriteEnabled = YES;
    MTLRenderPassDescriptor *p = pass(target(1));
    p.depthAttachment.texture = picture(MTLPixelFormatDepth32Float, W, H, 1, MTLTextureUsageRenderTarget);
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.storeAction = MTLStoreActionStore;
    MTLRenderPassDescriptor *first = [MTLRenderPassDescriptor renderPassDescriptor];
    first.depthAttachment = p.depthAttachment;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:first];
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:s]];
    [e setRenderPipelineState:made(d)];
    setRows(e, these(kCounts, sizeof(kCounts)));
    drawRows(e);
    [e endEncoding];
    p.depthAttachment.loadAction = MTLLoadActionLoad;
    e = [c renderCommandEncoderWithDescriptor:p];
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:s]];
    [e setRenderPipelineState:plain(@"v_rect", @"f_plain", MTLPixelFormatDepth32Float)];
    rect(e, 0, 0, W, H, 0.5f, 1, 0.25f, 0.75f);
    [e endEncoding];
    finish(c);
    keepPicture(p.colorAttachments[0].texture);
}
static void numbered(void) { sheet(@"f_number", nil); }
static void samples4(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", @"f_seen");
    d.rasterSampleCount = 4;
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
    t.textureType = MTLTextureType2DMultisample;
    t.sampleCount = 4;
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModePrivate;
    id<MTLTexture> into = target(1);
    MTLRenderPassDescriptor *p = pass([gDevice newTextureWithDescriptor:t]);
    p.colorAttachments[0].resolveTexture = into;
    p.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:made(d)];
    setRows(e, these(kCounts, sizeof(kCounts)));
    drawRows(e);
    [e endEncoding];
    finish(c);
    keepPicture(into);
}

#pragma mark The same picture by other ways

/// The numbers of the rows and the grid come from kernels before the pass
static void sameIndirect(void)
{
    id<MTLBuffer> counts = numbers(10), grid = numbers(8);
    id<MTLCommandBuffer> c = commands();
    id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
    [k setComputePipelineState:[gDevice newComputePipelineStateWithFunction:function(@"k_counts") error:NULL]];
    [k setBuffer:counts offset:0 atIndex:0];
    [k dispatchThreads:size(10, 1, 1) threadsPerThreadgroup:size(10, 1, 1)];
    [k setComputePipelineState:[gDevice newComputePipelineStateWithFunction:function(@"k_grid") error:NULL]];
    [k setBuffer:grid offset:16 atIndex:0];
    [k dispatchThreads:size(1, 1, 1) threadsPerThreadgroup:size(1, 1, 1)];
    [k endEncoding];
    id<MTLTexture> into = target(1);
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass(into)];
    [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
    setRows(e, counts);
    [e drawMeshThreadgroupsWithIndirectBuffer:grid indirectBufferOffset:16 threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    [e endEncoding];
    finish(c);
    keepPicture(into);
}
static void direct(void) // what "same-direct" is to be like
{
    static const uint32_t counts[10] = {0, 4, 2, 3, 0, 1, 2, 3, 0, 1};
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
        setRows(e, these(counts, sizeof(counts)));
        [e drawMeshThreadgroups:size(6, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    });
}
static void sameThreads(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
        setRows(e, these(kCounts, sizeof(kCounts)));
        [e drawMeshThreads:size(10, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    });
}
/// What is set is changed after each draw, and set back: a draw has what was set when it was encoded
static void sameSet(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        id<MTLBuffer> counts = these(kCounts, sizeof(kCounts)), none = numbers(100);
        id<MTLRenderPipelineState> state = meshes(@"o_rows", @"m_cells", @"f_seen");
        [e setObjectBuffers:(const id<MTLBuffer>[]){none, none} offsets:(const NSUInteger[]){0, 0} withRange:NSMakeRange(0, 2)];
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e setMeshBuffer:none offset:4 atIndex:7];
        drawRows(e);
        [e setObjectBuffer:none offset:0 atIndex:1];
        [e setObjectBufferOffset:40 atIndex:1];
        drawRows(e);
    });
}
/// Commands of a list, with buffers of their own or the encoder's, and one that is replaced
static void listed(BOOL inherits)
{
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDrawMeshThreadgroups | MTLIndirectCommandTypeDrawMeshThreads;
    l.inheritBuffers = l.inheritPipelineState = inherits;
    l.maxObjectBufferBindCount = 2;
    l.maxMeshBufferBindCount = l.maxVertexBufferBindCount = l.maxFragmentBufferBindCount = 1;
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", @"f_seen");
    d.supportIndirectCommandBuffers = YES;
    id<MTLRenderPipelineState> state = made(d);
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:4 options:MTLResourceStorageModeShared];
    if (list == nil) {
        printf("FAILED: no list of commands\n");
        return;
    }
    id<MTLBuffer> asked = these(&kAsked, sizeof(kAsked)), counts = these(kCounts, sizeof(kCounts)), none = numbers(16);
    for (int i = 0; i < 3; i++) {
        id<MTLIndirectRenderCommand> one = [list indirectRenderCommandAtIndex:i];
        if (!inherits) {
            [one setRenderPipelineState:state];
            [one setObjectBuffer:asked offset:0 atIndex:0];
            [one setObjectBuffer:i == 2 ? counts : none offset:0 atIndex:1];
        }
        if (i == 1) {
            [one drawMeshThreadgroups:size(4, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
        } else if (!inherits || i == 2) {
            [one drawMeshThreads:size(10, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
        }
    }
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e useResources:(const id<MTLResource>[]){asked, counts, none} count:3 usage:MTLResourceUsageRead stages:MTLRenderStageObject | MTLRenderStageMesh];
        if (inherits) {
            [e setRenderPipelineState:state];
            setRows(e, counts);
        }
        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 4)];
        setRows(e, none); // behind the list: not for it
    });
}
static void sameListed(void) { listed(NO); }
static void sameInherited(void) { listed(YES); }
static void sameParallel(void)
{
    id<MTLCommandBuffer> c = commands();
    id<MTLTexture> into = target(1);
    id<MTLParallelRenderCommandEncoder> all = [c parallelRenderCommandEncoderWithDescriptor:pass(into)];
    id<MTLRenderPipelineState> state = meshes(@"o_rows", @"m_cells", @"f_seen");
    id<MTLRenderCommandEncoder> parts[3];
    for (int i = 0; i < 3; i++) {
        parts[i] = [all renderCommandEncoder];
    }
    __strong id<MTLRenderCommandEncoder> *each = parts;
    dispatch_apply(3, DISPATCH_APPLY_AUTO, ^(size_t i) {
        uint32_t counts[10] = {0};
        for (int k = 0; k < 10; k++) {
            counts[k] = k % 3 == (int)i ? kCounts[k] : 0;
        }
        [each[i] setRenderPipelineState:state];
        setRows(each[i], these(counts, sizeof(counts)));
        drawRows(each[i]);
        [each[i] endEncoding];
    });
    [all endEncoding];
    finish(c);
    keepPicture(into);
}
/// A pipeline from an archive, and one that is made in the background
static void sameArchived(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", @"f_seen");
    NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"meshes-%d.archive", getpid()]]];
    NSError *error = nil;
    id<MTLBinaryArchive> archive = [gDevice newBinaryArchiveWithDescriptor:[MTLBinaryArchiveDescriptor new] error:&error];
    if (![archive addMeshRenderPipelineFunctionsWithDescriptor:d error:&error] || ![archive serializeToURL:file error:&error]) {
        printf("FAILED: an archive: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    MTLBinaryArchiveDescriptor *a = [MTLBinaryArchiveDescriptor new];
    a.url = file;
    archive = [gDevice newBinaryArchiveWithDescriptor:a error:&error];
    [[NSFileManager defaultManager] removeItemAtURL:file error:NULL];
    d.binaryArchives = archive != nil ? @[archive] : nil;
    __block id<MTLRenderPipelineState> state = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [gDevice newRenderPipelineStateWithMeshDescriptor:d options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                    completionHandler:^(id<MTLRenderPipelineState> now, MTLRenderPipelineReflection *reflection, NSError *why) {
        state = now;
        if (now == nil) {
            printf("FAILED: from an archive: %s\n", why.localizedDescription.UTF8String);
        }
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, these(kCounts, sizeof(kCounts)));
        drawRows(e);
    });
}

#pragma mark Without an object function

static void alone(BOOL threads)
{
    id<MTLTexture> map = picture(MTLPixelFormatRGBA8Unorm, 4, 5, 1, MTLTextureUsageShaderRead);
    uint32_t texels[20];
    float moves[41][2] = {{0}};
    for (uint32_t i = 0; i < 20; i++) {
        texels[i] = i * 7 % 23;
        moves[i + 1][0] = i % 3;
        moves[i + 1][1] = i % 4;
    }
    [map replaceRegion:MTLRegionMake2D(0, 0, 4, 5) mipmapLevel:0 withBytes:texels bytesPerRow:16];
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.minFilter = s.magFilter = MTLSamplerMinMagFilterNearest;
    id<MTLBuffer> moved = these(moves, sizeof(moves));
    id<MTLSamplerState> look = [gDevice newSamplerStateWithDescriptor:s];
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        const float at[4] = {3, 2, 36, 22};
        [e setRenderPipelineState:meshes(nil, @"m_alone", @"f_seen")];
        [e setMeshBytes:at length:sizeof(at) atIndex:0];
        [e setMeshBuffer:moved offset:0 atIndex:3];
        [e setMeshBufferOffset:8 atIndex:3];
        [e setMeshTextures:(const id<MTLTexture>[]){map} withRange:NSMakeRange(1, 1)];
        [e setMeshSamplerStates:(const id<MTLSamplerState>[]){look} withRange:NSMakeRange(2, 1)];
        if (threads) {
            [e drawMeshThreads:size(16 + 3, 4 * 5, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(4, 4, 1)]; // (4 across, and 3 threads more)
        } else {
            [e drawMeshThreadgroups:size(4, 5, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
        }
    });
}
static void aloneGroups(void) { alone(NO); }
static void aloneThreads(void) { alone(YES); }

static void points(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        const uint32_t least = 5;
        [e setRenderPipelineState:meshes(nil, @"m_points", @"f_drawn")];
        [e setMeshBytes:&least length:4 atIndex:0];
        [e drawMeshThreadgroups:size(6, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(20, 1, 1)];
    });
}
static void lines(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(nil, @"m_lines", @"f_drawn")];
        [e drawMeshThreadgroups:size(2, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(12, 1, 1)];
    });
}

/// `how`: which primitives are culled, how many layers, how many viewports
static void told(id<MTLTexture> into, uint32_t culled, uint32_t layers, uint32_t ports, MTLCullMode cull, MTLWinding winding, NSUInteger groups)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(nil, @"m_told", @"f_known");
    draw(into, ^(id<MTLRenderCommandEncoder> e) {
        const uint32_t how[4] = {culled, layers, ports, 0};
        const MTLViewport views[2] = {{0, 0, W / 2, H, 0, 1}, {W / 2, 0, W / 2, H, 0, 1}};
        [e setRenderPipelineState:made(d)];
        if (ports > 1) {
            [e setViewports:views count:2];
        }
        [e setCullMode:cull];
        [e setFrontFacingWinding:winding];
        [e setMeshBytes:how length:sizeof(how) atIndex:0];
        [e drawMeshThreadgroups:size(groups, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(24, 1, 1)];
    });
}
static void culled(void) { told(target(1), 0x5a, 1, 1, MTLCullModeNone, MTLWindingClockwise, 1); }
static void backs(void) { told(target(1), 0, 1, 1, MTLCullModeBack, MTLWindingClockwise, 1); }
static void fronts(void) { told(target(1), 1, 1, 1, MTLCullModeFront, MTLWindingCounterClockwise, 3); }
static void layered(void) { told(target(3), 4, 3, 1, MTLCullModeNone, MTLWindingClockwise, 2); }
static void ported(void) { told(target(1), 0, 1, 2, MTLCullModeNone, MTLWindingClockwise, 2); }

static void corners(void) { sheet(@"f_corners", nil); }

static void heavy(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_heavy", @"m_heavy", @"f_seen");
    d.payloadMemoryLength = 16384;
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:made(d)];
        [e drawMeshThreadgroups:size(3, 1, 1) threadsPerObjectThreadgroup:size(64, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    });
}
static void most(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(nil, @"m_most", @"f_seen")];
        [e drawMeshThreadgroups:size(2, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(32, 1, 1)];
    });
}

static void wideGroups(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_wide", @"m_wide", @"f_seen");
    d.payloadMemoryLength = 4096;
    id<MTLBuffer> sums = numbers(8);
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:made(d)];
        [e setObjectThreadgroupMemoryLength:16 atIndex:0];
        [e setMeshBuffer:sums offset:0 atIndex:4];
        [e drawMeshThreadgroups:size(2, 1, 1) threadsPerObjectThreadgroup:size(35, 20, 1) threadsPerMeshThreadgroup:size(512, 1, 1)];
    });
    keepNumbers(sums);
}

#pragma mark What a program is told of them

/// The bindings of two pipelines and what the pipelines say of themselves, as text. (Not what is another GPU's: how many threads a threadgroup may have, how wide a SIMD group is, at which
/// addresses constants may lie)
static void reflected(void)
{
    NSMutableString *text = [NSMutableString string];
    NSString *const all[][3] = {{@"o_rows", @"m_cells", @"f_seen"}, {@"o_writes", @"m_writes", @"f_seen"}, {nil, @"m_alone", @"f_seen"}, {nil, @"m_told", @"f_known"}, {@"o_named", @"m_named", @"f_seen"}};
    for (int k = 0; k < 4; k++) {
        MTLRenderPipelineReflection *r = nil;
        MTLMeshRenderPipelineDescriptor *d = descriptor(all[k][0], all[k][1], all[k][2]);
        d.rasterizationEnabled = k != 1;
        d.fragmentFunction = k != 1 ? d.fragmentFunction : nil;
        id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithMeshDescriptor:d options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:NULL];
        [text appendFormat:@"%@: %d\n", all[k][1], state != nil];
        for (NSArray<id<MTLBinding>> *some in @[r.objectBindings ?: @[], r.meshBindings ?: @[], r.vertexBindings ?: @[], r.fragmentBindings ?: @[]]) {
            [text appendString:@"-\n"];
            for (id<MTLBinding> b in some) {
                [text appendFormat:@"%@ %ld at %lu, access %lu, used %d", b.name, (long)b.type, (unsigned long)b.index, (unsigned long)b.access, b.used];
                if (b.type == MTLBindingTypeBuffer) {
                    id<MTLBufferBinding> of = (id<MTLBufferBinding>)b;
                    [text appendFormat:@", %lu, %lu members", (unsigned long)of.bufferDataSize, (unsigned long)of.bufferStructType.members.count];
                } else if (b.type == MTLBindingTypeTexture) {
                    [text appendFormat:@", %lu", (unsigned long)((id<MTLTextureBinding>)b).textureType];
                } else if (b.type == MTLBindingTypeObjectPayload) {
                    id<MTLObjectPayloadBinding> of = (id<MTLObjectPayloadBinding>)b;
                    [text appendFormat:@", %lu of %lu", (unsigned long)of.objectPayloadDataSize, (unsigned long)of.objectPayloadAlignment];
                }
                [text appendString:@"\n"];
            }
        }
    }
    if (getenv("MESHTEXT") != NULL) {
        printf("%s", text.UTF8String);
    }
    NSMutableData *bytes = [[text dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    bytes.length = 4096;
    [gOut appendData:bytes];
}

#pragma mark What they write

/// The grid of threads is no multiple of the threadgroup: the object threadgroups at its end are smaller
static void writes(void)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_writes", @"m_writes", nil);
    d.payloadMemoryLength = 1024;
    d.rasterizationEnabled = NO;
    id<MTLBuffer> sums = numbers(8), seen = numbers(17 * 10), ran = numbers(256);
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:made(d)];
        [e setObjectBuffer:sums offset:0 atIndex:4];
        [e setMeshBuffer:sums offset:0 atIndex:4];
        [e setObjectBuffer:seen offset:0 atIndex:5];
        [e setMeshBuffer:ran offset:0 atIndex:6];
        [e setObjectThreadgroupMemoryLength:16 atIndex:1];
        [e drawMeshThreads:size(17, 10, 1) threadsPerObjectThreadgroup:size(6, 4, 1) threadsPerMeshThreadgroup:size(4, 2, 1)];
    });
    keepNumbers(sums);
    keepNumbers(seen);
    keepNumbers(ran);
}
static void both(void)
{
    id<MTLBuffer> sums = numbers(8);
    id<MTLTexture> into = picture(MTLPixelFormatRGBA8Unorm, 16, 8, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    uint32_t zeros[128] = {0};
    [into replaceRegion:MTLRegionMake2D(0, 0, 16, 8) mipmapLevel:0 withBytes:zeros bytesPerRow:64];
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(nil, @"m_both", @"f_seen")];
        [e setMeshBuffer:sums offset:0 atIndex:4];
        [e setMeshTexture:into atIndex:0];
        [e drawMeshThreadgroups:size(5, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    });
    keepPicture(into);
    keepNumbers(sums);
}
/// A fragment function writes how many meshes the rows behind the barrier have; in two passes for "same-barrier"
static void behind(BOOL twice, BOOL indirect)
{
    id<MTLBuffer> counts = numbers(10);
    ((uint32_t *)counts.contents)[1] = 1;
    id<MTLTexture> into = target(1);
    id<MTLCommandBuffer> c = commands();
    MTLRenderPassDescriptor *p = pass(into);
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:plain(@"v_rect", @"f_counts", MTLPixelFormatInvalid)];
    [e setFragmentBuffer:counts offset:0 atIndex:0];
    rect(e, 0, 0, 90, 51, 0.5f, 0.25f, 0.5f, 0.5f);
    if (twice) {
        [e endEncoding];
        p.colorAttachments[0].loadAction = MTLLoadActionLoad;
        e = [c renderCommandEncoderWithDescriptor:p];
    } else {
        [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageObject];
    }
    [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
    setRows(e, indirect ? these(kCounts, sizeof(kCounts)) : counts);
    if (indirect) {
        [e drawMeshThreadgroupsWithIndirectBuffer:counts indirectBufferOffset:0 threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    } else {
        drawRows(e);
    }
    [e endEncoding];
    finish(c);
    keepPicture(into);
}
/// The same in two encoders of a parallel one, with the barrier in the second
static void behindInParts(void)
{
    id<MTLBuffer> counts = numbers(10);
    ((uint32_t *)counts.contents)[1] = 1;
    id<MTLTexture> into = target(1);
    id<MTLCommandBuffer> c = commands();
    id<MTLParallelRenderCommandEncoder> all = [c parallelRenderCommandEncoderWithDescriptor:pass(into)];
    id<MTLRenderCommandEncoder> first = [all renderCommandEncoder], second = [all renderCommandEncoder];
    [second memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageMesh];
    [second setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
    setRows(second, counts);
    drawRows(second);
    [second endEncoding];
    [first setRenderPipelineState:plain(@"v_rect", @"f_counts", MTLPixelFormatInvalid)];
    [first setFragmentBuffer:counts offset:0 atIndex:0];
    rect(first, 0, 0, 90, 51, 0.5f, 0.25f, 0.5f, 0.5f);
    [first endEncoding];
    [all endEncoding];
    finish(c);
    keepPicture(into);
}
/// The same with counts that the object function finds behind two addresses. This Mac's GPU is told of the buffers, as Metal wants it; ours is not, and has to be careful
static void behindUnnamed(void)
{
    id<MTLBuffer> counts = numbers(10);
    ((uint32_t *)counts.contents)[1] = 1;
    const uint64_t first = counts.gpuAddress;
    id<MTLBuffer> inner = these(&first, sizeof(first));
    const uint64_t second = inner.gpuAddress;
    id<MTLBuffer> outer = these(&second, sizeof(second));
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:plain(@"v_rect", @"f_counts", MTLPixelFormatInvalid)];
        [e setFragmentBuffer:counts offset:0 atIndex:0];
        rect(e, 0, 0, 90, 51, 0.5f, 0.25f, 0.5f, 0.5f);
        [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageObject];
        [e setRenderPipelineState:meshes(@"o_far", @"m_cells", @"f_seen")];
        if (![NSStringFromClass([(id)gDevice class]) hasPrefix:@"BroadcomV3D71"]) {
            [e useResource:counts usage:MTLResourceUsageRead stages:MTLRenderStageObject];
            [e useResource:inner usage:MTLResourceUsageRead stages:MTLRenderStageObject];
        }
        setRows(e, outer);
        drawRows(e);
    });
}
static void barrier(void) { behind(YES, NO); }
static void sameBarrier(void) { behind(NO, NO); }
static void barrierIndirect(void) { behind(YES, YES); }
static void sameBarrierIndirect(void) { behind(NO, YES); }

static void clips(void)
{
    draw(target(1), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(nil, @"m_clips", @"f_seen")];
        [e drawMeshThreadgroups:size(3, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(4, 1, 1)];
    });
}
/// Over a picture that the pass loads, with a part of it covered before and a part after
static void over(void)
{
    id<MTLTexture> into = target(1);
    uint32_t *texels = malloc(W * H * 4), seed = 7;
    for (int i = 0; i < W * H; i++) {
        seed = seed * 1664525 + 1013904223;
        texels[i] = seed >> 7 | 0xff000000;
    }
    [into replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:texels bytesPerRow:W * 4];
    free(texels);
    MTLRenderPassDescriptor *p = pass(into);
    p.colorAttachments[0].loadAction = MTLLoadActionLoad;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:meshes(@"o_rows", @"m_cells", @"f_seen")];
    setRows(e, these(kCounts, sizeof(kCounts)));
    drawRows(e);
    [e setRenderPipelineState:plain(@"v_rect", @"f_plain", MTLPixelFormatInvalid)];
    rect(e, 0, 64, 64, 120, 0.5f, 0.25f, 0.5f, 0.5f);
    [e endEncoding];
    finish(c);
    keepPicture(into);
}
/// Addresses in a buffer, some of which go on in the payload, a linked function in each of the two, and a picture that a pass of the same command buffer drew before
static void named(void)
{
    const float places[5][2][2] = {{{4, 4}}, {{12, 30}}, {{6, 58}}, {{20, 84}}, {{44, 3}}};
    id<MTLBuffer> at = these(places, sizeof(places)), wrote = numbers(16), all = numbers(6);
    id<MTLTexture> texels = picture(MTLPixelFormatRGBA8Unorm, 16, 4, 1, MTLTextureUsageShaderRead), before = target(1), into = target(1);
    uint32_t bytes[64];
    for (uint32_t i = 0; i < 64; i++) {
        bytes[i] = 40 + i;
    }
    [texels replaceRegion:MTLRegionMake2D(0, 0, 16, 4) mipmapLevel:0 withBytes:bytes bytesPerRow:64];
    uint64_t *words = all.contents;
    const MTLResourceID texture = texels.gpuResourceID;
    words[0] = at.gpuAddress;
    words[1] = wrote.gpuAddress;
    memcpy(&words[2], &texture, 8);
    MTLLinkedFunctions *linked = [MTLLinkedFunctions linkedFunctions];
    MTLFunctionDescriptor *f = [MTLFunctionDescriptor functionDescriptor];
    f.name = @"linked_move";
    linked.privateFunctions = @[[gLinked newFunctionWithDescriptor:f error:NULL]];
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_named", @"m_named", @"f_seen");
    d.objectLinkedFunctions = d.meshLinkedFunctions = linked;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass(before)];
    [e setRenderPipelineState:plain(@"v_rect", @"f_plain", MTLPixelFormatInvalid)];
    rect(e, 0, 20, 64, 101, 60 / 255.f, 0.25f, 0.5f, 0.5f);
    [e endEncoding];
    e = [c renderCommandEncoderWithDescriptor:pass(into)];
    [e setRenderPipelineState:made(d)];
    [e setObjectBuffer:all offset:0 atIndex:2];
    [e setMeshBuffer:all offset:0 atIndex:2];
    [e setMeshTexture:before atIndex:4];
    [e useResource:at usage:MTLResourceUsageRead stages:MTLRenderStageObject | MTLRenderStageMesh];
    [e useResource:texels usage:MTLResourceUsageRead stages:MTLRenderStageObject];
    [e useResource:wrote usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageObject | MTLRenderStageMesh];
    [e drawMeshThreadgroups:size(4, 1, 1) threadsPerObjectThreadgroup:size(1, 1, 1) threadsPerMeshThreadgroup:size(16, 1, 1)];
    [e endEncoding];
    finish(c);
    keepPicture(into);
    keepNumbers(wrote);
}

static void atRandom(uint32_t seed)
{
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_random", @"m_random", seed % 3 == 0 ? @"f_half" : @"f_seen");
    d.payloadMemoryLength = 256;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    if (seed % 3 == 0) {
        d.colorAttachments[0].blendingEnabled = YES;
        d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
    s.depthCompareFunction = seed % 3 == 1 ? MTLCompareFunctionLess : MTLCompareFunctionAlways;
    s.depthWriteEnabled = YES;
    MTLRenderPassDescriptor *p = pass(target(1));
    p.depthAttachment.texture = picture(MTLPixelFormatDepth32Float, W, H, 1, MTLTextureUsageRenderTarget);
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.storeAction = MTLStoreActionDontCare;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:made(d)];
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:s]];
    if (seed % 5 == 0) {
        [e setCullMode:MTLCullModeBack];
    }
    for (uint32_t i = 0; i < 1 + seed % 3; i++) {
        const uint32_t now = seed * 8 + i;
        [e setObjectBytes:&now length:4 atIndex:0];
        [e drawMeshThreadgroups:size(1 + now % 5, 1 + now % 3, 1) threadsPerObjectThreadgroup:size(4, 1, 1) threadsPerMeshThreadgroup:size(10, 1, 1)];
    }
    [e endEncoding];
    finish(c);
    keepPicture(p.colorAttachments[0].texture);
}

#pragma mark What is refused, by ours alone

static int gChecked, gFailed;
static void check(BOOL holds, NSString *what)
{
    gChecked++;
    gFailed += !holds;
    printf("%s: %s\n", holds ? "ok" : "FAILED", what.UTF8String);
}

/// There is no such pipeline, and the reason has these words
static void noPipeline(NSString *words, MTLMeshRenderPipelineDescriptor *d)
{
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:NULL error:&error];
    check(state == nil && [error.localizedDescription containsString:words], [NSString stringWithFormat:@"no pipeline: %@", state != nil ? @"there is one" : error.localizedDescription]);
}

/// The command buffer ends with an error that has these words (nil: with none)
static void ends(NSString *words, MTLRenderPassDescriptor *p, void (^block)(id<MTLRenderCommandEncoder>))
{
    id<MTLTexture> into = p.colorAttachments[0].texture;
    id<MTLCommandBuffer> c = commands();
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    block(e);
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    NSString *said = c.error.localizedDescription;
    gOut = [NSMutableData data];
    keepPicture(into);
    check(words == nil ? said == nil : [said containsString:words], [NSString stringWithFormat:@"a draw: %@", said ?: @"no error"]);
}

static int refusals(void)
{
    const MTLSize one = size(1, 1, 1), sixteen = size(16, 1, 1);
    check(![gDevice supportsFamily:MTLGPUFamilyApple7], @"the families are as they were");
    // pipelines
    MTLMeshRenderPipelineDescriptor *d = descriptor(@"o_rows", @"m_cells", @"f_seen");
    d.payloadMemoryLength = 16400;
    noPipeline(@"payload is 16400 bytes", d);
    noPipeline(@"o_rows", descriptor(nil, @"o_rows", @"f_seen"));
    noPipeline(@"m_cells", descriptor(@"m_cells", @"m_cells", @"f_seen"));
    d = descriptor(@"o_rows", @"m_cells", @"f_seen");
    d.maxTotalThreadgroupsPerMeshGrid = 1 << 20;
    noPipeline(@"1048576", d);
    NSError *error = nil;
    check([gDevice newComputePipelineStateWithFunction:function(@"m_cells") error:&error] == nil && [error.localizedDescription containsString:@"mesh"],
          [NSString stringWithFormat:@"no kernel: %@", error.localizedDescription]);
    MTLRenderPipelineDescriptor *v = [MTLRenderPipelineDescriptor new];
    v.vertexFunction = function(@"m_cells");
    v.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    check([gDevice newRenderPipelineStateWithDescriptor:v error:&error] == nil && [error.localizedDescription containsString:@"mesh"],
          [NSString stringWithFormat:@"no vertex function: %@", error.localizedDescription]);
    // draws
    id<MTLRenderPipelineState> state = meshes(@"o_rows", @"m_cells", @"f_seen"), vertices = plain(@"v_rect", @"f_plain", MTLPixelFormatInvalid), asks = meshes(@"o_asks", @"m_asked", @"f_seen");
    id<MTLBuffer> counts = these(kCounts, sizeof(kCounts));
    ends(@"no pipeline is set", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:sixteen];
    });
    ends(@"has no mesh function", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:vertices];
        [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:sixteen];
    });
    ends(@"it draws vertices", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        rect(e, 0, 0, 50, 51, 1, 1, 1, 0.5f);
    });
    ends(@"several views", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e setVertexAmplificationCount:2 viewMappings:NULL];
        drawRows(e);
    });
    ends(@"too short", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e drawMeshThreadgroupsWithIndirectBuffer:counts indirectBufferOffset:32 threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:sixteen];
    });
    ends(@"thread", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:size(0, 1, 1)];
    });
    ends(@"thread", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:size(3000, 1, 1) threadsPerMeshThreadgroup:sixteen];
    });
    for (uint32_t n = 4; n < 6; n++) { // as many as the function says, and one more
        ends(n == 4 ? nil : @"5", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
            const uint32_t groups[4] = {n, 1, 1, 0};
            [e setRenderPipelineState:asks];
            [e setObjectBytes:groups length:16 atIndex:0];
            [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:sixteen];
        });
    }
    ends(@"MB", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:meshes(nil, @"m_most", @"f_seen")];
        [e drawMeshThreadgroups:size(100, 100, 10) threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:size(32, 1, 1)];
    });
    ends(@"one over the other", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        const uint32_t how[4] = {0, 1, 2, 0};
        const MTLViewport views[2] = {{0, 0, 100, H, 0, 1}, {50, 0, 100, H, 0, 1}};
        [e setRenderPipelineState:meshes(nil, @"m_told", @"f_known")];
        [e setViewports:views count:2];
        [e setMeshBytes:how length:sizeof(how) atIndex:0];
        [e drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:size(24, 1, 1)];
    });
    // a list that is for vertices alone
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDraw;
    l.inheritBuffers = l.inheritPipelineState = YES;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:MTLResourceStorageModeShared];
    [[list indirectRenderCommandAtIndex:0] drawMeshThreadgroups:one threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:sixteen];
    ends(@"commandTypes", pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
    });
    ends(nil, pass(target(1)), ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        setRows(e, counts);
        drawRows(e);
    });
    gOut = [NSMutableData data];
    printf("refusals: %d checks, %s\n", gChecked, gFailed == 0 ? "all hold" : "FAILED");
    return gFailed != 0;
}

static const struct Case {
    const char *name;
    void (*draw)(void);
} kCases[] = {{"rows", rows}, {"nothing", nothing}, {"blended", blended}, {"scissored", scissored}, {"depth", depthOnly}, {"numbered", numbered}, {"samples", samples4},
    {"direct", direct}, {"same-direct", sameIndirect}, {"same-rows", sameThreads}, {"same-rows-set", sameSet}, {"same-rows-listed", sameListed}, {"same-rows-inherited", sameInherited},
    {"same-rows-parallel", sameParallel}, {"same-rows-archived", sameArchived}, {"alone", aloneGroups}, {"alone-threads", aloneThreads}, {"points", points}, {"lines", lines},
    {"culled", culled}, {"backs", backs}, {"fronts", fronts}, {"layered", layered}, {"ported", ported}, {"corners", corners}, {"heavy", heavy}, {"most", most}, {"wide", wideGroups}, {"reflected", reflected}, {"writes", writes},
    {"both", both}, {"clips", clips}, {"over", over}, {"named", named}, {"barrier", barrier}, {"same-barrier", sameBarrier}, {"same-barrier-parts", behindInParts}, {"same-barrier-unnamed", behindUnnamed}, {"barriers", barrierIndirect}, {"same-barriers", sameBarrierIndirect}};

int main(int argc, const char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc == 2 && strcmp(argv[1], "--list") == 0) {
            for (size_t i = 0; i < sizeof(kCases) / sizeof(kCases[0]); i++) {
                printf("%s\n", kCases[i].name);
            }
            return 0;
        }
        if (argc < 4) {
            printf("meshes <metallib> <folder> <case>...\n");
            return 2;
        }
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        gLinked = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; [[visible]] float2 linked_move(float2 at, uint n) { return at + float2(3 * n, 5 * (n & 1)); }"
                                        options:nil error:NULL];
        NSString *folder = @(argv[2]);
        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        if (strcmp(argv[3], "--refused") == 0) {
            return refusals();
        }
        for (int k = 3; k < argc; k++) {
            @autoreleasepool {
                gOut = [NSMutableData data];
                printf("case %s\n", argv[k]);
                if (strncmp(argv[k], "random", 6) == 0) {
                    atRandom((uint32_t)atoi(argv[k] + 6));
                } else {
                    const struct Case *found = NULL;
                    for (size_t i = 0; i < sizeof(kCases) / sizeof(kCases[0]); i++) {
                        found = strcmp(kCases[i].name, argv[k]) == 0 ? &kCases[i] : found;
                    }
                    if (found == NULL) {
                        printf("FAILED: there is no case %s\n", argv[k]);
                        return 1;
                    }
                    found->draw();
                }
                [gOut writeToFile:[folder stringByAppendingFormat:@"/%s.raw", argv[k]] atomically:NO];
            }
        }
    }
    return 0;
}
