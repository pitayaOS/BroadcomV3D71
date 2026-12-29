// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// gaps: what the edges of a five-point stencil cost: the kernels of gaps.metal over a picture of numbers, every result compared with the CPU's; ms, and ns a thread, the shortest
// of five.   gaps [<width> <height>]: once, of that size (for counts in software).
//   xcrun metal -mmacosx-version-min=26.0 -o gaps.metallib tools/gaps.metal
//   xcrun clang -arch arm64 -mmacosx-version-min=26.0 -fobjc-arc -fmodules -framework Metal -framework Foundation -o gaps tools/gaps.m      (gaps.metallib beside it)
#import <Metal/Metal.h>
int main(int argc, char **argv) { @autoreleasepool {
    NSError *e = nil; id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLLibrary> lib = [dev newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"gaps.metallib"] error:&e];
    const uint32_t w = argc > 1 ? atoi(argv[1]) : 1280, h = argc > 2 ? atoi(argv[2]) : 840; const NSUInteger n = w * h * 4;
    id<MTLBuffer> room = [dev newBufferWithLength:n + 8192 * 2 + w * 8 options:0], d = [dev newBufferWithLength:n options:0], o = [dev newBufferWithLength:n options:0]; const NSUInteger off = (w * 4 + 8192) / 256 * 256;
    float *p = (float *)((char *)room.contents + off), *dv = d.contents; for (uint32_t i = 0; i < room.length / 4; i++) ((float *)room.contents)[i] = (float)(i * 7919u % 1001); for (uint32_t i = 0; i < w * h; i++) dv[i] = (float)(i * 31u % 97);
    printf("on %s, %u x %u\n", dev.name.UTF8String, w, h); int bad = lib == nil;
    for (NSString *name in @[@"plain", @"clamped", @"signedclamp", @"centre", @"inside", @"votedclamp"]) { @autoreleasepool {
        id<MTLComputePipelineState> s = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:name] error:&e]; double least = 1e9; const uint32_t size[2] = {w, h};
        for (int k = 0; s && k < (argc > 1 ? 1 : 5); k++) { id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder]; [x setComputePipelineState:s]; [x setBuffer:room offset:off atIndex:0]; [x setBuffer:d offset:0 atIndex:1]; [x setBuffer:o offset:0 atIndex:2]; [x setBytes:size length:8 atIndex:3];
            [x dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(32, 8, 1)]; [x endEncoding]; [c commit]; [c waitUntilCompleted]; if (c.error) { e = c.error; s = nil; } least = MIN(least, (c.GPUEndTime - c.GPUStartTime) * 1e3); }
        uint32_t wrong = s ? 0 : 1; const BOOL clamps = [name containsString:@"clamp"], inside = [name isEqual:@"inside"];
        for (int64_t y = 0; s && y < h; y++) for (int64_t x = 0; x < w; x++) { const int64_t i = y * w + x; float want;
            if (inside && (x == 0 || y == 0 || x == w - 1 || y == h - 1)) want = 0; else { int64_t l = i - 1, r = i + 1, u = i - w, b = i + w; if (clamps) { l = x ? l : i; r = x < w - 1 ? r : i; u = y ? u : i; b = y < h - 1 ? b : i; } if ([name isEqual:@"centre"]) l = i; want = (p[l] + p[r] + p[u] + p[b] - dv[i]) * 0.25f; }
            wrong += ((float *)o.contents)[i] != want; }
        printf("%-14s %8.3f ms %7.3f ns%s\n", name.UTF8String, least, least * 1e6 / w / h, wrong ? "  WRONG" : ""); bad |= wrong != 0; if (!s) printf("%s\n", e.localizedDescription.UTF8String); } }
    printf(bad ? "gaps: FAILED\n" : "gaps: ok\n"); return bad; } }
