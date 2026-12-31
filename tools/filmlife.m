// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  filmlife.m
//
//  filmlife <films.metallib> <case> <pictures>: a program that shows films for long, with the driver deciding itself when it makes programs for known numbers (BroadcomV3D71KnownDraws.h).
//  Each picture's bytes are summed up, a line for each; tools/filmlife.sh compares the lines with those of V3DKNOWN=0, and counts what was made.
//      scenes   the numbers stay for seven pictures and then are others for good, as those of a film whose brightness is said scene by scene
//      middle   the matrix changes in the middle of a film, and later back
//      twins    two pipelines of the same functions, each with numbers of its own, that change places
//      threads  three threads draw with one pipeline, each with a buffer that it changes until it commits
//      short    pipelines that are let go of while programs for them are made
//      kept     one setting for long, and one that is only passed at the end (tools/filmkept.sh, with one folder for several processes)
//      other    a third one
//  And at the end how many such programs were made, how many were there from an earlier process, and how many draws had one.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <mach/mach.h>
#import "fillformats.h"

enum { kSide = 2048, kSeen = 200 };
struct Curve { float until[4], slope[4], start[4], scale[4], shift[4], power[4], add[4]; };
struct Film { float yuv[12]; struct Curve toLight; float screen[12]; struct Curve toScreen; };

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLTexture> gPlanes[2];
static id<MTLSamplerState> gSampler;

static struct Film numbers(int kind)
{
    const float some = 0.0007f * (float)kind;
    struct Film f = {.yuv = {1.1644f, 1.1644f, 1.1644f, 0, -0.2132f - some, 2.1124f, 1.7927f - some, -0.5329f, 0, -0.9729f + some, 0.3015f, -1.1334f},
                     .screen = {0.8225f - some, 0.0332f, 0.0171f, 0.1774f + some, 0.9669f, 0.0724f, 0, 0, 0.9108f, 0, 0, 0}};
    for (int i = 0; i < 4; i++) {
        f.toLight.until[i] = 0.081f; f.toLight.slope[i] = 1 / 4.5f; f.toLight.scale[i] = 1 / 1.099f; f.toLight.shift[i] = 0.099f / 1.099f; f.toLight.power[i] = 1 / 0.45f;
        f.toScreen.until[i] = 0.0031308f; f.toScreen.slope[i] = 12.92f; f.toScreen.scale[i] = powf(1.055f, 2.4f); f.toScreen.power[i] = 1 / 2.4f; f.toScreen.add[i] = -0.055f;
    }
    return f;
}

static id<MTLRenderPipelineState> pipeline(void)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:@"corners"];
    d.fragmentFunction = [gLibrary newFunctionWithName:@"film"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    return [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
}

static id<MTLTexture> target(void)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSide height:kSide mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    return [gDevice newTextureWithDescriptor:t];
}

/// A picture into a corner of the target: with `kind`'s numbers, which are in the buffer only just before the commit if `late` says what else to put there first
static NSData *draw(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> state, id<MTLTexture> into, id<MTLBuffer> buffer, int kind, int late)
{
    *(struct Film *)buffer.contents = numbers(late >= 0 ? late : kind);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:state];
    [e setFragmentSamplerState:gSampler atIndex:0];
    [e setFragmentTexture:gPlanes[0] atIndex:0];
    [e setFragmentTexture:gPlanes[1] atIndex:1];
    [e setFragmentBuffer:buffer offset:0 atIndex:1];
    const float right = 2.0f * kSeen / kSide - 1, corners[4][4] = {{-1, 1, 0, 0}, {-1, -right, 0, 1}, {right, 1, 1, 0}, {right, -right, 1, 1}};
    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e endEncoding];
    *(struct Film *)buffer.contents = numbers(kind);
    [b commit];
    [b waitUntilCompleted];
    NSMutableData *pixels = [NSMutableData dataWithLength:kSeen * kSeen * 4];
    [into getBytes:pixels.mutableBytes bytesPerRow:kSeen * 4 fromRegion:MTLRegionMake2D(0, 0, kSeen, kSeen) mipmapLevel:0];
    return pixels;
}

static double megabytes(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS ? (double)info.phys_footprint / 1e6 : 0;
}

/// As few numbers as tell a picture that is another by more than last digits: the sums of 16 x 16 parts
static void say(const char *name, int n, NSData *pixels)
{
    NSMutableString *line = [NSMutableString stringWithFormat:@"%s-%d", name, n];
    const uint8_t *p = pixels.bytes;
    for (int y = 0; y < kSeen; y += 50) {
        for (int x = 0; x < kSeen; x += 50) {
            unsigned sum[3] = {0};
            for (int k = 0; k < 2500; k++) {
                for (int c = 0; c < 3; c++) {
                    sum[c] += p[((y + k / 50) * kSeen + x + k % 50) * 4 + c];
                }
            }
            [line appendFormat:@" %u %u %u", sum[0], sum[1], sum[2]];
        }
    }
    @synchronized(gDevice) {
        printf("%s\n", line.UTF8String);
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 4) {
            return 2;
        }
        NSString *const name = @(argv[2]);
        const int pictures = atoi(argv[3]);
        gDevice = MTLCreateSystemDefaultDevice();
        fprintf(stderr, "filmlife: on %s\n", gDevice.name.UTF8String);
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        for (int k = 0; k < 2; k++) {
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:k == 0 ? MTLPixelFormatR8Unorm : MTLPixelFormatRG8Unorm width:64 height:64 mipmapped:NO];
            gPlanes[k] = [gDevice newTextureWithDescriptor:t];
            uint8_t bytes[64 * 128];
            for (int i = 0; i < 64 * 128; i++) {
                bytes[i] = (uint8_t)(40 + (i % 128 * 3 + i / 128 * 2) % 180);
            }
            [gPlanes[k] replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:bytes bytesPerRow:128];
        }
        gSampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        id<MTLBuffer> one = [gDevice newBufferWithLength:4096 options:0], other = [gDevice newBufferWithLength:4096 options:0];
        id<MTLRenderPipelineState> state = pipeline(), second = [name isEqualToString:@"twins"] ? pipeline() : nil;
        id<MTLTexture> into = target();
        const double before = megabytes();
        if ([name isEqualToString:@"threads"]) {
            dispatch_apply(3, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t t) {
                id<MTLCommandQueue> own = [gDevice newCommandQueue];
                id<MTLBuffer> buffer = [gDevice newBufferWithLength:4096 options:0];
                id<MTLTexture> to = target();
                for (int n = 0; n < pictures; n++) {
                    @autoreleasepool { // (each four of ten sets of numbers for a while, and now and then others in the buffer until the commit)
                        say(t == 0 ? "a" : t == 1 ? "b" : "c", n, draw(own, state, to, buffer, 100 * ((n / 12 + (int)t) % 10), n % 3 == 2 ? 100 * (n % 10) : -1));
                    }
                }
            });
        }
        for (int n = 0; n < pictures && ![name isEqualToString:@"threads"]; n++) {
            @autoreleasepool {
                if ([name isEqualToString:@"scenes"]) {
                    say("scenes", n, draw(queue, state, into, one, n / 7, -1));
                } else if ([name isEqualToString:@"middle"]) {
                    say("middle", n, draw(queue, state, into, one, n >= pictures / 3 && n < 2 * pictures / 3 ? 300 : 0, n == pictures / 3 ? 0 : -1));
                    usleep(20000);
                } else if ([name isEqualToString:@"twins"]) {
                    say("first", n, draw(queue, state, into, one, n < pictures / 2 ? 0 : 300, -1));
                    say("second", n, draw(queue, second, into, other, n < pictures / 2 ? 300 : 0, -1));
                    usleep(10000);
                } else if ([name isEqualToString:@"kept"] || [name isEqualToString:@"other"]) {
                    say(name.UTF8String, n, draw(queue, state, into, one, [name isEqualToString:@"other"] ? 100 : n < pictures - 20 ? 0 : 300, -1));
                    usleep(n < 20 ? 20000 : 0); // (what was kept is looked for beside the drawing)
                } else if ([name isEqualToString:@"short"]) {
                    say("short", n, draw(queue, state, into, one, n / 7, -1));
                    if (n % 7 == 5) { // just as its programs are being made
                        state = pipeline();
                    }
                }
                if (n % 250 == 249) {
                    fprintf(stderr, "filmlife: %d pictures, %.1f MB more\n", n + 1, megabytes() - before);
                }
            }
        }
        fprintf(stderr, "filmlife: at the end %.1f MB more\n", megabytes() - before);
        const Tells tell = driverTells("BroadcomV3D71KnownDrawsCounts");
        uint64_t counts[5] = {0};
        if (tell != NULL) {
            tell(counts);
        }
        fprintf(stderr, "filmlife: made %llu, of no use %llu, kept before %llu, draws without %llu, with %llu\n", counts[0], counts[1], counts[4], counts[2], counts[3]);
        usleep(300000); // (what is kept is written beside)
    }
    return 0;
}
