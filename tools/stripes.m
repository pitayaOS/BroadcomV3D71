// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  stripes.m
//
//  stripes [<seed, 1> [<steps, 150>]]: the GPU draws into a program's own memory, which the processor caches, and the caches are written out for the lines that a job loads and stores, and no others. What must not be: stripes of
//  old pixels. So the processor writes into the same memory between the jobs, anywhere, and after each command buffer every byte of it is compared with an account, what is beside the pictures too. The pictures: surfaces of
//  one plane and of two, whose second one begins in the middle, and textures in the middle of a buffer over the program's bytes, whose rows need not end where a line of 64 bytes does, two of them in one buffer. The passes: some in one command buffer,
//  which the driver draws as one, into one picture or two of different sizes, with clears, scissors and small draws at the edges of tiles.
//  And that it is worth something: one dot in a surface of 3840 x 2160 has a small part of it written out (softSynced() of tools/soft/soft.m; STRIPESALL=1: with a kext that knows no parts it is all, twice).
//  With the V3D in software and its caches apart, which ends the program at the first line that nobody asked for: tools/stripes.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <mach/mach.h>

struct Memory {
    IOSurfaceRef surface; // or NULL: `at` is this program's
    uint8_t *at, *should;
    size_t bytes;
    id<MTLBuffer> buffer;
};
struct Picture {
    struct Memory *memory;
    size_t offset, rowBytes;
    unsigned width, height, pixel;
    MTLPixelFormat format;
    id<MTLTexture> texture;
};
enum { kMemories = 5, kPictures = 8 };
static struct Memory gMemories[kMemories];
static struct Picture gPictures[kPictures];
static unsigned gPictureCount, gStep;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static uint64_t gState;

static unsigned any(unsigned below)
{
    gState ^= gState << 13;
    gState ^= gState >> 7;
    gState ^= gState << 17;
    return (unsigned)(gState >> 20) % below;
}

static void failed(const char *what)
{
    printf("stripes: FAILED at step %u: %s\n", gStep, what);
    exit(1);
}

static void locks(struct Memory *m, BOOL reads)
{
    if (m->surface != NULL) {
        IOSurfaceLock(m->surface, reads ? kIOSurfaceLockReadOnly : 0, NULL);
    }
}

static void unlocks(struct Memory *m, BOOL reads)
{
    if (m->surface != NULL) {
        IOSurfaceUnlock(m->surface, reads ? kIOSurfaceLockReadOnly : 0, NULL);
    }
}

/// The processor writes: some runs of bytes anywhere, beside the pictures too
static void writes(struct Memory *m)
{
    locks(m, NO);
    for (unsigned n = 1 + any(6); n > 0; n--) {
        const size_t first = any((unsigned)m->bytes), most = any(3) == 0 ? 20000 : 200, count = MIN(1 + any((unsigned)most), m->bytes - first);
        for (size_t i = first; i < first + count; i++) {
            m->at[i] = m->should[i] = (uint8_t)any(256);
        }
    }
    unlocks(m, NO);
}

/// Every byte is as it should be
static void compares(void)
{
    for (unsigned k = 0; k < kMemories; k++) {
        struct Memory *m = &gMemories[k];
        locks(m, YES);
        for (size_t i = 0; i < m->bytes; i++) {
            if (m->at[i] == m->should[i]) {
                continue;
            }
            printf("stripes: WRONG at step %u: byte %zu of memory %u is 0x%02x and not 0x%02x", gStep, i, k, m->at[i], m->should[i]);
            for (unsigned p = 0; p < gPictureCount; p++) {
                const struct Picture *one = &gPictures[p];
                if (one->memory == m && i >= one->offset && i < one->offset + one->height * one->rowBytes) {
                    printf(": picture %u (%u x %u, %u bytes a pixel, rows of %zu, from %zu on), line %zu, pixel %zu", p, one->width, one->height, one->pixel, one->rowBytes, one->offset, (i - one->offset) / one->rowBytes,
                           (i - one->offset) % one->rowBytes / one->pixel);
                }
            }
            printf("\n");
            exit(1);
        }
        unlocks(m, YES);
    }
}

static void adds(struct Memory *m, size_t offset, size_t rowBytes, unsigned width, unsigned height, MTLPixelFormat format, unsigned plane)
{
    struct Picture *p = &gPictures[gPictureCount++];
    *p = (struct Picture){.memory = m, .offset = offset, .rowBytes = rowBytes, .width = width, .height = height, .format = format, .pixel = format == MTLPixelFormatBGRA8Unorm ? 4 : format == MTLPixelFormatRG8Unorm ? 2 : 1};
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    p->texture = m->surface != NULL ? [gDevice newTextureWithDescriptor:d iosurface:m->surface plane:plane] : [m->buffer newTextureWithDescriptor:d offset:offset bytesPerRow:rowBytes];
    if (p->texture == nil) {
        failed("there is no texture over a program's memory");
    }
}

static void begins(struct Memory *m)
{
    m->should = malloc(m->bytes);
    locks(m, NO);
    for (size_t i = 0; i < m->bytes; i++) {
        m->at[i] = m->should[i] = (uint8_t)any(256);
    }
    unlocks(m, NO);
}

static void makes(void)
{
    // a surface of one plane; and one of more tiles than the GPU counts groups, so that these are of several
    for (unsigned k = 0; k < 2; k++) {
        const unsigned width = k == 0 ? 40 + any(400) : 1060 + any(100), height = k == 0 ? 60 + any(400) : 1100 + any(200);
        struct Memory *m = &gMemories[k];
        m->surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        m->at = IOSurfaceGetBaseAddress(m->surface);
        m->bytes = IOSurfaceGetAllocSize(m->surface);
        begins(m);
        adds(m, 0, IOSurfaceGetBytesPerRow(m->surface), width, height, MTLPixelFormatBGRA8Unorm, 0);
    }
    // one of two planes: light and colour of a film
    {
        const unsigned width = 2 * (30 + any(150)), height = 2 * (40 + any(150)), row = (width + 63) / 64 * 64, second = row * height + 64 * any(30); // the second plane begins at any line of the caches
        struct Memory *m = &gMemories[2];
        m->surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{
            (id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfacePixelFormat : @((uint32_t)'420f'), (id)kIOSurfaceAllocSize : @(second + row * (height / 2)),
            (id)kIOSurfacePlaneInfo : @[
                @{(id)kIOSurfacePlaneWidth : @(width), (id)kIOSurfacePlaneHeight : @(height), (id)kIOSurfacePlaneBytesPerElement : @1, (id)kIOSurfacePlaneBytesPerRow : @(row), (id)kIOSurfacePlaneOffset : @0,
                    (id)kIOSurfacePlaneSize : @(row * height)},
                @{(id)kIOSurfacePlaneWidth : @(width / 2), (id)kIOSurfacePlaneHeight : @(height / 2), (id)kIOSurfacePlaneBytesPerElement : @2, (id)kIOSurfacePlaneBytesPerRow : @(row),
                    (id)kIOSurfacePlaneOffset : @(second), (id)kIOSurfacePlaneSize : @(row * (height / 2))},
            ],
        });
        if (m->surface == NULL || IOSurfaceGetPlaneCount(m->surface) != 2) {
            failed("there is no surface of two planes");
        }
        m->at = IOSurfaceGetBaseAddress(m->surface);
        m->bytes = IOSurfaceGetAllocSize(m->surface);
        begins(m);
        for (unsigned plane = 0; plane < 2; plane++) {
            adds(m, (size_t)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(m->surface, plane) - m->at), IOSurfaceGetBytesPerRowOfPlane(m->surface, plane), (unsigned)IOSurfaceGetWidthOfPlane(m->surface, plane),
                 (unsigned)IOSurfaceGetHeightOfPlane(m->surface, plane), plane == 0 ? MTLPixelFormatR8Unorm : MTLPixelFormatRG8Unorm, plane);
        }
    }
    // the program's bytes under a buffer, and textures in its middle: the second one's rows end within a line
    for (unsigned k = 3; k < kMemories; k++) {
        struct Memory *m = &gMemories[k];
        const MTLPixelFormat format = MTLPixelFormatBGRA8Unorm;
        const size_t least = [gDevice minimumLinearTextureAlignmentForPixelFormat:format];
        const unsigned width = 20 + any(200), height = 30 + any(300);
        const size_t rowBytes = (width * 4 + least - 1) / least * least + (k == 3 ? 256 : 0), offset = least * (1 + any(500));
        vm_address_t at = 0;
        const size_t second = offset + height * rowBytes + least * any(300); // of the first buffer: another picture behind it, for passes into both
        m->bytes = ((k == 3 ? second : offset) + height * rowBytes + 3 * vm_page_size) / vm_page_size * vm_page_size;
        if (vm_allocate(mach_task_self(), &at, m->bytes, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
            failed("no memory");
        }
        m->at = (uint8_t *)at;
        m->buffer = [gDevice newBufferWithBytesNoCopy:m->at length:m->bytes options:MTLResourceStorageModeShared deallocator:nil];
        begins(m);
        adds(m, offset, rowBytes, width, height, format, 0);
        if (k == 3) {
            adds(m, second, rowBytes, width, height - any(20), format, 0);
        }
    }
}

struct Quad {
    float box[4], colour[4], size[2], rest[2];
};

static id<MTLRenderPipelineState> pipeline(MTLPixelFormat first, BOOL two, BOOL looks)
{
    static NSMutableDictionary *all;
    all = all ?: [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%lu %d %d", (unsigned long)first, two, looks];
    if (all[key] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"corner"];
        d.fragmentFunction = [gLibrary newFunctionWithName:looks ? @"looks" : two ? @"both" : @"plain"];
        d.colorAttachments[0].pixelFormat = first;
        d.colorAttachments[1].pixelFormat = two ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatInvalid;
        NSError *error = nil;
        all[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (all[key] == nil) {
            printf("%s\n", error.localizedDescription.UTF8String);
            failed("there is no pipeline");
        }
    }
    return all[key];
}

/// What a colour is in the picture's bytes, in the account
static void paints(const struct Picture *p, const unsigned box[4], const uint8_t rgba[4])
{
    const uint8_t bgra[4] = {rgba[2], rgba[1], rgba[0], rgba[3]}, *const from = p->pixel == 4 ? bgra : rgba;
    for (unsigned y = box[1]; y < MIN(box[3], p->height); y++) {
        for (unsigned x = box[0]; x < MIN(box[2], p->width); x++) {
            memcpy(p->memory->should + p->offset + y * p->rowBytes + x * p->pixel, from, p->pixel);
        }
    }
}

/// A pass into a picture, or into two at once, the smaller of which is the pass's size
static void draws(id<MTLCommandBuffer> buffer, struct Picture *p, struct Picture *q)
{
    const unsigned width = q != NULL ? MIN(p->width, q->width) : p->width, height = q != NULL ? MIN(p->height, q->height) : p->height;
    const unsigned how = q != NULL ? 0 : any(5); // 0 to 2: loaded; 3: cleared; 4: nobody cares, and all is drawn over
    uint8_t rgba[4];
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    for (unsigned k = 0; k < (q != NULL ? 2 : 1); k++) {
        d.colorAttachments[k].texture = k == 0 ? p->texture : q->texture;
        d.colorAttachments[k].loadAction = how < 3 ? MTLLoadActionLoad : how == 3 ? MTLLoadActionClear : MTLLoadActionDontCare;
        d.colorAttachments[k].storeAction = MTLStoreActionStore;
    }
    if (how == 3) {
        for (int c = 0; c < 4; c++) { rgba[c] = (uint8_t)any(256); }
        d.colorAttachments[0].clearColor = MTLClearColorMake(rgba[0] / 255.0, rgba[1] / 255.0, rgba[2] / 255.0, rgba[3] / 255.0);
        paints(p, (unsigned[4]){0, 0, width, height}, rgba);
    }
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:pipeline(p->format, q != NULL, NO)];
    for (unsigned n = how == 4 ? 1 + any(3) : any(4), first = how == 4; n > 0; n--, first = 0) {
        // small ones mostly, and often one line wide, at the edge of a tile or of the picture
        unsigned box[4] = {any(width), any(height), 0, 0};
        box[1] = any(3) == 0 ? MIN(box[1] / 64 * 64 + (any(2) != 0 ? 63 : 0), height - 1) : any(8) == 0 ? height - 1 : box[1];
        box[2] = MIN(width, box[0] + 1 + any(any(4) == 0 ? width : 40));
        box[3] = MIN(height, box[1] + 1 + any(any(4) == 0 ? height : 3));
        if (first) {
            box[0] = box[1] = 0;
            box[2] = width;
            box[3] = height;
        }
        for (int c = 0; c < 4; c++) { rgba[c] = (uint8_t)any(256); }
        const struct Quad r = {{box[0], box[1], box[2], box[3]}, {rgba[0] / 255.0f, rgba[1] / 255.0f, rgba[2] / 255.0f, rgba[3] / 255.0f}, {width, height}, {0, 0}};
        [e setVertexBytes:&r length:sizeof(r) atIndex:0];
        MTLScissorRect s = {0, 0, width, height};
        if (!first && any(3) == 0) {
            s.x = any(width);
            s.y = any(height);
            s.width = 1 + any(width - (unsigned)s.x);
            s.height = 1 + any(height - (unsigned)s.y);
        }
        [e setScissorRect:s];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        const unsigned seen[4] = {MAX(box[0], (unsigned)s.x), MAX(box[1], (unsigned)s.y), MIN(box[2], (unsigned)(s.x + s.width)), MIN(box[3], (unsigned)(s.y + s.height))};
        paints(p, seen, rgba);
        if (q != NULL) {
            paints(q, seen, rgba);
        }
    }
    [e endEncoding];
}

/// A pass that looks at a picture of the program's: what it sees is what the processor has written, and what other passes have
static void looksAt(struct Picture *p)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:p->format width:p->width height:p->height mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModePrivate;
    id<MTLTexture> into = [gDevice newTextureWithDescriptor:t];
    const NSUInteger rowBytes = (p->width * p->pixel + 255) / 256 * 256;
    id<MTLBuffer> bytes = [gDevice newBufferWithLength:rowBytes * p->height options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
    const struct Quad r = {{0, 0, p->width, p->height}, {0, 0, 0, 0}, {p->width, p->height}, {0, 0}};
    [e setRenderPipelineState:pipeline(p->format, NO, YES)];
    [e setVertexBytes:&r length:sizeof(r) atIndex:0];
    [e setFragmentTexture:p->texture atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e endEncoding];
    id<MTLBlitCommandEncoder> b = [buffer blitCommandEncoder];
    [b copyFromTexture:into sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(p->width, p->height, 1) toBuffer:bytes destinationOffset:0 destinationBytesPerRow:rowBytes
        destinationBytesPerImage:0];
    [b endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        failed("a command buffer that looks at a picture");
    }
    for (unsigned y = 0; y < p->height; y++) {
        const uint8_t *is = (const uint8_t *)bytes.contents + y * rowBytes, *should = p->memory->should + p->offset + y * p->rowBytes;
        if (memcmp(is, should, p->width * p->pixel) != 0) {
            printf("stripes: WRONG at step %u: line %u of picture %u is seen otherwise by a function than it was written\n", gStep, y, (unsigned)(p - gPictures));
            exit(1);
        }
    }
}

/// How many bytes a dot in a large surface has written out
static int amount(void)
{
    void (*const synced)(uint64_t *times, uint64_t *bytes) = (void (*)(uint64_t *, uint64_t *))dlsym(RTLD_DEFAULT, "softSynced");
    if (synced == NULL) {
        failed("this is not the V3D in software");
    }
    const unsigned width = 3840, height = 2160;
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    const uint64_t all = IOSurfaceGetAllocSize(surface);
    int wrong = 0;
    for (unsigned place = 0; place < 3; place++) {
        uint64_t times[2], bytes[2];
        for (unsigned round = 0; round < 2; round++) { // the first one makes what is needed once
            synced(&times[0], &bytes[0]);
            id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = texture;
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
            const float y = (float[]){0, 1000, 2159}[place];
            const struct Quad r = {{1000, y, 1001, y + 1}, {1, 0, 0, 1}, {width, height}, {0, 0}};
            [e setRenderPipelineState:pipeline(MTLPixelFormatBGRA8Unorm, NO, NO)];
            [e setVertexBytes:&r length:sizeof(r) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            [e endEncoding];
            [buffer commit];
            [buffer waitUntilCompleted];
            synced(&times[1], &bytes[1]);
        }
        const uint64_t its = bytes[1] - bytes[0];
        const BOOL whole = getenv("STRIPESALL") != NULL, right = whole ? its >= 2 * all : its != 0 && its <= all / 8;
        printf("stripes: a dot at line %u of %u: %llu of %llu bytes written out, in %llu calls%s\n", (unsigned[]){0, 1000, 2159}[place], height, its, all, times[1] - times[0], right ? "" : ": WRONG");
        wrong += !right;
    }
    CFRelease(surface);
    return wrong;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        const unsigned seed = argc > 1 ? (unsigned)atoi(argv[1]) : 1, steps = argc > 2 ? (unsigned)atoi(argv[2]) : 150;
        gState = 0x9e3779b97f4a7c15ull * (seed + 1);
        gDevice = anyV3D();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
                                                  "struct Quad { float4 box; float4 colour; float2 size; float2 rest; };\n"
                                                  "struct Place { float4 at [[position]]; float4 colour [[flat]]; };\n"
                                                  "vertex Place corner(uint n [[vertex_id]], constant Quad &r [[buffer(0)]]) {\n"
                                                  "    const float2 p = float2((n & 1) != 0 ? r.box.z : r.box.x, (n & 2) != 0 ? r.box.w : r.box.y);\n"
                                                  "    return { float4(2 * p.x / r.size.x - 1, 1 - 2 * p.y / r.size.y, 0, 1), r.colour };\n"
                                                  "}\n"
                                                  "fragment float4 plain(Place v [[stage_in]]) { return v.colour; }\n"
                                                  "struct Two { float4 a [[color(0)]]; float4 b [[color(1)]]; };\n"
                                                  "fragment Two both(Place v [[stage_in]]) { return { v.colour, v.colour }; }\n"
                                                  "fragment float4 looks(Place v [[stage_in]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(v.at.xy)); }\n"
                                         options:nil error:&error];
        if (gQueue == nil || gLibrary == nil) {
            printf("stripes: FAILED: %s\n", gQueue == nil ? "no V3D" : error.localizedDescription.UTF8String);
            return 1;
        }
        makes();
        unsigned passes = 0, together = 0;
        for (gStep = 0; gStep < steps; gStep++) {
            @autoreleasepool {
                for (unsigned n = any(4); n > 0; n--) {
                    writes(&gMemories[any(kMemories)]);
                }
                if (any(4) == 0) {
                    looksAt(&gPictures[any(gPictureCount)]);
                }
                id<MTLCommandBuffer> last = nil;
                for (unsigned buffers = 1 + (any(4) == 0); buffers > 0; buffers--) {
                    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
                    struct Picture *p = &gPictures[any(gPictureCount)];
                    for (unsigned n = 1 + any(4); n > 0; n--, passes++) {
                        struct Picture *q = p->pixel == 4 && any(5) == 0 ? &gPictures[any(gPictureCount)] : NULL;
                        for (unsigned k = 0; k < gPictureCount && p->pixel == 4 && any(4) == 0; k++) { // the other one in the same memory, if there is one
                            q = gPictures[k].memory == p->memory && &gPictures[k] != p ? &gPictures[k] : q;
                        }
                        q = q != NULL && q != p && q->pixel == 4 ? q : NULL;
                        draws(buffer, p, q);
                        const BOOL again = any(10) < 7; // mostly the same one: the driver draws those passes as one
                        together += again && n > 1;
                        p = again ? p : &gPictures[any(gPictureCount)];
                    }
                    [buffer commit];
                    last = buffer;
                }
                [last waitUntilCompleted];
                if (last.status != MTLCommandBufferStatusCompleted) {
                    failed("a command buffer");
                }
                compares();
            }
        }
        const int wrong = amount();
        printf("stripes: %s: seed %u, %u steps, %u passes, %u of them behind one into the same picture\n", wrong == 0 ? "ok" : "WRONG", seed, steps, passes, together);
        return wrong != 0;
    }
}
