// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// fourk: what a compositor's pictures cost at 3840 x 2160, drawn into surfaces as WindowServer has them, without a screen of that size. Each case is a command buffer; the middle of the
// rounds in ms: from the commit to the end, and of that the GPU's own time. Each is drawn once in peace, once beside a thread that reads 2 GB/s, as a screen of 3840 x 2160 at 60 Hz
// takes them from the memory, and once beside one that reads all it can. The surface is one that the CPU's caches hold, or not (write-combined), and the pictures have to be the same.
//   fourk [<width> <height> [<rounds, 15>]]        fourk 1920 1080: the same with everything half as wide and high, to compare
//   fourk pause [<width> <height>]                 five of the cases after rests of 0 to 100 ms: whether the GPU or the memory has to wake up first
//   xcrun metal -mmacosx-version-min=26.0 -o fourk.metallib tools/fourk.metal; xcrun clang -arch arm64 -mmacosx-version-min=26.0 -O2 -fobjc-arc -fmodules -framework Metal \
//      -framework IOSurface -framework Foundation -o fourk tools/fourk.m             (fourk.metallib beside it)
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <arm_neon.h>
#import <pthread.h>
#import <stdatomic.h>

struct Quad { float place[4], from[4], screen[2], opacity, radius; };
static float W, H, S; // the screen, and how many of its pixels a point is, 2 at 3840
static _Atomic double wanted; // bytes a second that the other thread reads; 0: none, less: all it can
static _Atomic uint64_t have;
static id<MTLRenderPipelineState> sOver[5], sPlain[5];
enum { kFlat, kPicture, kWindow, kShadow, kBlurred };

static double now(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

/// Reads memory that no cache holds, in pieces of 256 KB, at the pace that is asked for
static void *reader(void *bytes)
{
    const size_t all = 128 << 20, piece = 256 << 10;
    double next = now();
    for (size_t at = 0;; at = (at + piece) % all) {
        const double pace = atomic_load(&wanted);
        if (pace == 0) {
            usleep(1000);
            next = now();
            continue;
        }
        uint8x16_t sum = vdupq_n_u8(0);
        for (const uint8_t *p = (uint8_t *)bytes + at, *end = p + piece; p < end; p += 64) {
            const uint8x16x4_t line = vld1q_u8_x4(p);
            sum = veorq_u8(sum, veorq_u8(veorq_u8(line.val[0], line.val[1]), veorq_u8(line.val[2], line.val[3])));
        }
        __asm__ volatile("" : : "w"(sum));
        atomic_fetch_add(&have, piece);
        next += pace > 0 ? (double)piece / pace * 1e3 : 0;
        const double ahead = pace > 0 ? next - now() : 0;
        if (ahead > 0.2) {
            usleep((useconds_t)(ahead * 1e3));
        } else if (ahead < -5) {
            next = now(); // it was held up: it does not run after what is lost
        }
    }
    return NULL;
}

static void draw(id<MTLRenderCommandEncoder> e, int kind, BOOL over, id<MTLTexture> t, float x, float y, float w, float h, float opacity, float radius, const float *from)
{
    struct Quad r = {.place = {x, y, w, h}, .from = {0, 0, 1, 1}, .screen = {W, H}, .opacity = opacity, .radius = radius};
    if (from != NULL) {
        memcpy(r.from, from, sizeof(r.from));
    }
    [e setRenderPipelineState:over ? sOver[kind] : sPlain[kind]];
    [e setVertexBytes:&r length:sizeof(r) atIndex:0];
    [e setFragmentBytes:&r length:sizeof(r) atIndex:0];
    if (t != nil) {
        [e setFragmentTexture:t atIndex:0];
    }
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

static id<MTLTexture> surface(id<MTLDevice> device, NSUInteger w, NSUInteger h, uint32_t mode, IOSurfaceRef *made)
{
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfaceBytesPerRow : @((w * 4 + 63) & ~63ul), (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA'), (id)kIOSurfaceCacheMode : @(mode)});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> t = s != NULL ? [device newTextureWithDescriptor:d iosurface:s plane:0] : nil;
    if (s != NULL) {
        uint8_t *p = IOSurfaceGetBaseAddress(s);
        IOSurfaceLock(s, 0, NULL);
        for (NSUInteger y = 0; y < h; y++) {
            uint32_t *row = (uint32_t *)(p + y * IOSurfaceGetBytesPerRow(s));
            for (NSUInteger x = 0; x < w; x++) {
                row[x] = 0xff000000 | (uint32_t)(x * 255 / w) << 16 | (uint32_t)(y * 255 / h) << 8 | (uint32_t)((x / 32 + y / 32) % 2 * 90);
            }
        }
        IOSurfaceUnlock(s, 0, NULL);
    }
    *made = s;
    return t;
}

static uint64_t sum(IOSurfaceRef s)
{
    uint64_t a = 1469598103934665603ull;
    IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
    const uint8_t *p = IOSurfaceGetBaseAddress(s);
    for (size_t y = 0; y < IOSurfaceGetHeight(s); y++) {
        for (size_t x = 0; x < IOSurfaceGetWidth(s) * 4; x += 8) {
            uint64_t word;
            memcpy(&word, p + y * IOSurfaceGetBytesPerRow(s) + x, 8);
            a = (a ^ word) * 1099511628211ull;
        }
    }
    IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
    return a;
}

static int upwards(const void *a, const void *b) { return *(const double *)a < *(const double *)b ? -1 : *(const double *)a > *(const double *)b; }

int main(int argc, char **argv)
{
    @autoreleasepool {
        const char *const program = argv[0];
        const BOOL rests = argc > 1 && strcmp(argv[1], "pause") == 0;
        argc -= rests;
        argv += rests;
        setenv("V3DTIMES", "1", 1); // the GPU's own time, whatever the start argument says
        const int rounds = argc > 3 ? MAX(atoi(argv[3]), 1) : 15;
        W = argc > 2 ? atoi(argv[1]) : 3840;
        H = argc > 2 ? atoi(argv[2]) : 2160;
        S = W / 1920;
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(program)] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"fourk.metallib"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSArray<NSString *> *names = @[ @"plain", @"picture", @"window", @"shadow", @"blurred" ];
        for (NSUInteger k = 0; k < 5 && library != nil; k++) {
            for (int over = 0; over < 2; over++) {
                MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
                d.vertexFunction = [library newFunctionWithName:@"corners"];
                d.fragmentFunction = [library newFunctionWithName:names[k]];
                d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
                d.colorAttachments[0].blendingEnabled = over;
                d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:&error];
                *(over ? &sOver[k] : &sPlain[k]) = state;
                if (state == nil) {
                    library = nil;
                    break;
                }
            }
        }
        void *memory = mmap(NULL, 128 << 20, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (library == nil || memory == MAP_FAILED) {
            printf("fourk: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no memory");
            return 1;
        }
        memset(memory, 1, 128 << 20);
        pthread_t thread;
        pthread_create(&thread, NULL, reader, memory);
        IOSurfaceRef made[4];
        const uint32_t modes[2] = {kIOSurfaceDefaultCache, kIOSurfaceMapWriteCombineCache};
        const float w = 800 * S, h = 700 * S, edge = 40 * S;
        id<MTLTexture> screens[2] = {surface(device, W, H, modes[0], &made[0]), surface(device, W, H, modes[1], &made[1])}, wall = surface(device, W, H, modes[0], &made[2]),
                       own = surface(device, w, h, modes[0], &made[3]);
        MTLTextureDescriptor *small = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:(NSUInteger)(W / 4) height:(NSUInteger)(100 * S) mipmapped:NO];
        small.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        small.storageMode = MTLStorageModePrivate;
        id<MTLTexture> glass = [device newTextureWithDescriptor:small];
        if (screens[0] == nil || screens[1] == nil || wall == nil || own == nil || glass == nil) {
            printf("fourk: FAILED: no surfaces\n");
            return 1;
        }
        printf("on %s, %.0f x %.0f, a window of %.0f x %.0f, %d rounds: ms from the commit to the end, and the GPU's\n%-34s %22s %22s %22s\n", device.name.UTF8String, W, H, w, h, rounds, "",
               "in peace", "beside 2 GB/s", "beside all it can");
        typedef void (^Pass)(MTLLoadAction, id<MTLTexture>, void (^)(id<MTLRenderCommandEncoder>));
        typedef void (^Case)(id<MTLTexture> screen, float x, float y, Pass);
        // The window with what lies below it, in the part that a move changes: the wallpaper, the shadow, the window
        void (^below)(id<MTLRenderCommandEncoder>, float, float) = ^(id<MTLRenderCommandEncoder> e, float x, float y) {
            const float l = x - edge, t = y - edge, across = w + 2 * edge, down = h + 2 * edge, from[4] = {l / W, t / H, across / W, down / H};
            draw(e, kPicture, NO, wall, l, t, across, down, 1, 0, from);
        };
        NSArray *cases = @[
            @[ @"cleared", ^(id<MTLTexture> s, float x, float y, Pass pass) { pass(MTLLoadActionClear, s, ^(id<MTLRenderCommandEncoder> e) {}); } ],
            @[ @"loaded and stored, one dot", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kFlat, YES, nil, x, y, 8, 8, 0.5f, 0, NULL); }); } ],
            @[ @"flat over all, opaque", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kFlat, NO, nil, 0, 0, W, H, 1, 0, NULL); }); } ],
            @[ @"flat over all, blended", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kFlat, YES, nil, 0, 0, W, H, 0.01f, 0, NULL); }); } ],
            @[ @"wallpaper over all", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kPicture, NO, wall, 0, 0, W, H, 1, 0, NULL); }); } ],
            @[ @"a whole picture, three windows", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) {
                    draw(e, kPicture, NO, wall, 0, 0, W, H, 1, 0, NULL);
                    for (int i = 0; i < 3; i++) {
                        const float l = 60 * S + 450 * S * (float)i, t = 60 * S + 80 * S * (float)i;
                        draw(e, kShadow, YES, nil, l - edge, t - edge, w + 2 * edge, h + 2 * edge, 1, edge, NULL);
                        draw(e, kWindow, YES, own, l, t, w, h, 1, 12 * S, NULL);
                    }
                }); } ],
            @[ @"a dragged window, one pass", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) {
                    below(e, x, y);
                    draw(e, kShadow, YES, nil, x - edge, y - edge, w + 2 * edge, h + 2 * edge, 1, edge, NULL);
                    draw(e, kWindow, YES, own, x, y, w, h, 1, 12 * S, NULL);
                }); } ],
            @[ @"the same in three passes", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { below(e, x, y); });
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kShadow, YES, nil, x - edge, y - edge, w + 2 * edge, h + 2 * edge, 1, edge, NULL); });
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kWindow, YES, own, x, y, w, h, 1, 12 * S, NULL); }); } ],
            @[ @"the window alone, translucent", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kWindow, YES, own, x, y, w, h, 0.9f, 12 * S, NULL); }); } ],
            @[ @"glass: the surface is sampled", ^(id<MTLTexture> s, float x, float y, Pass pass) {
                static float from[4];
                memcpy(from, (float[4]){0.3f, 0.4f, 0.25f, 100 * S / H}, sizeof(from));
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kWindow, YES, own, x, y, w, h, 1, 12 * S, NULL); }); // a window has moved: what lies below the glass has changed
                pass(MTLLoadActionDontCare, glass, ^(id<MTLRenderCommandEncoder> e) { draw(e, kBlurred, NO, s, 0, 0, W, H, 1, 0, from); });
                pass(MTLLoadActionLoad, s, ^(id<MTLRenderCommandEncoder> e) { draw(e, kPicture, NO, glass, 0.3f * W, 0.4f * H, W / 4, 100 * S, 1, 0, NULL); }); } ],
        ];
        if (rests) {
            // Does the same picture take longer after a rest? The GPU rests in both, the processor in one of them alone
            static const int ms[] = {0, 1, 3, 8, 16, 33, 100, 0};
            printf("the GPU's ms (and from the commit to the end) after a rest of so many ms, in which this thread sleeps, or in which it counts\n%-30s", "");
            for (int k = 0; k < 8; k++) {
                printf(" %14d", ms[k]);
            }
            printf("\n");
            for (NSArray *one in cases) {
                if (![@[ @"cleared", @"loaded and stored, one dot", @"flat over all, blended", @"a dragged window, one pass", @"the same in three passes" ] containsObject:one[0]]) {
                    continue;
                }
                for (int counts = 0; counts < 2; counts++) {
                    printf("%-20.20s %-9s", [one[0] UTF8String], counts ? "counting" : "asleep");
                    for (int k = 0; k < 8; k++) {
                        double all[64], gpu[64];
                        const int count = getenv("ROUNDS") != NULL ? MIN(MAX(atoi(getenv("ROUNDS")), 1), 60) : 21;
                        for (int r = -2; r < count; r++) {
                            @autoreleasepool {
                                const double until = now() + ms[k];
                                if (counts) {
                                    while (now() < until) {
                                        __asm__ volatile("yield");
                                    }
                                } else if (ms[k] != 0) {
                                    usleep((useconds_t)ms[k] * 1000);
                                }
                                id<MTLCommandBuffer> buffer = [queue commandBuffer];
                                const float x = floorf(300 * S + 7 * S * (float)((r + 2) % 5)), y = floorf(160 * S + 3 * S * (float)((r + 2) % 5));
                                ((Case)one[1])(screens[1], x, y, ^(MTLLoadAction load, id<MTLTexture> into, void (^draws)(id<MTLRenderCommandEncoder>)) {
                                    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                                    p.colorAttachments[0].texture = into;
                                    p.colorAttachments[0].loadAction = load;
                                    p.colorAttachments[0].storeAction = MTLStoreActionStore;
                                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                                    draws(e);
                                    [e endEncoding];
                                });
                                const double from = now();
                                [buffer commit];
                                [buffer waitUntilCompleted];
                                if (r >= 0) {
                                    all[r] = now() - from;
                                    gpu[r] = (buffer.GPUEndTime - buffer.GPUStartTime) * 1e3;
                                }
                            }
                        }
                        qsort(all, (size_t)count, sizeof(double), upwards);
                        qsort(gpu, (size_t)count, sizeof(double), upwards);
                        printf("  %5.2f (%5.2f)", gpu[count / 2], all[count / 2]);
                        fflush(stdout);
                    }
                    printf("\n");
                }
            }
            printf("fourk: ok\n");
            return 0;
        }
        BOOL wrong = NO;
        for (NSArray *one in cases) {
            uint64_t sums[2] = {0, 0};
            for (int k = 0; k < 2; k++) {
                char line[64];
                snprintf(line, sizeof(line), "%s%s", [one[0] UTF8String], k == 0 ? "" : ", uncached");
                printf("%-42s", line);
                for (int beside = 0; beside < 3; beside++) {
                    atomic_store(&wanted, beside == 0 ? 0 : beside == 1 ? 2e9 : -1);
                    usleep(20000);
                    double all[64], gpu[64];
                    const uint64_t before = atomic_load(&have);
                    const double began = now();
                    const int count = MIN(rounds, 63);
                    for (int r = -1; r < count; r++) { // the first is not counted: it makes the copies and the programs
                        @autoreleasepool {
                            id<MTLCommandBuffer> buffer = [queue commandBuffer];
                            const float x = floorf(300 * S + 7 * S * (float)((r + 1) % 5)), y = floorf(160 * S + 3 * S * (float)((r + 1) % 5));
                            ((Case)one[1])(screens[k], x, y, ^(MTLLoadAction load, id<MTLTexture> into, void (^draws)(id<MTLRenderCommandEncoder>)) {
                                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                                p.colorAttachments[0].texture = into;
                                p.colorAttachments[0].loadAction = load;
                                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                                draws(e);
                                [e endEncoding];
                            });
                            const double from = now();
                            [buffer commit];
                            [buffer waitUntilCompleted];
                            if (r >= 0) {
                                all[r] = now() - from;
                                gpu[r] = (buffer.GPUEndTime - buffer.GPUStartTime) * 1e3;
                            }
                            if (buffer.error != nil) {
                                printf(" FAILED: %s", buffer.error.localizedDescription.UTF8String);
                                wrong = YES;
                            }
                        }
                    }
                    const double took = now() - began;
                    qsort(all, (size_t)count, sizeof(double), upwards);
                    qsort(gpu, (size_t)count, sizeof(double), upwards);
                    printf("  %7.2f %6.2f", all[count / 2], gpu[count / 2]);
                    printf(beside == 0 ? "       " : " (%3.1f)", (double)(atomic_load(&have) - before) / took / 1e6); // GB/s that the other had
                }
                atomic_store(&wanted, 0);
                sums[k] = sum(made[k]);
                if (getenv("SAVE") != NULL && k == 0) { // the pixels, blue green red alpha, to look at
                    [[NSData dataWithBytes:IOSurfaceGetBaseAddress(made[k]) length:IOSurfaceGetAllocSize(made[k])] writeToFile:[NSString stringWithFormat:@"%s/%@.bgra", getenv("SAVE"), one[0]] atomically:NO];
                }
                printf("\n");
                fflush(stdout);
            }
            if (sums[0] != sums[1]) {
                printf("    ANOTHER PICTURE in the surface that no cache holds\n");
                wrong = YES;
            }
        }
        printf("fourk: %s\n", wrong ? "FAILED" : "ok");
        return wrong;
    }
}
