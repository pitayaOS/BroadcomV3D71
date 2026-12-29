// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// narrow <narrow.metallib>: the kernels of tools/narrow.metal over a buffer that is bound at eight places, that ends in the middle of a page and at a page's end, in the driver's memory
// and in the program's own. A line for each with a sum over its results; tools/narrow.sh compares them. NARROW=<kernel>: this one alone, bound at NARROWAT, for a job's file.
#import <Metal/Metal.h>
#import <sys/mman.h>

enum { kThreads = 4096, kWidth = 97, kPage = 16384 };

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            fprintf(stderr, "narrow <narrow.metallib>: %s\n", error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        const char *only = getenv("NARROW"), *at = getenv("NARROWAT");
        id<MTLCommandQueue> queue = [device newCommandQueue];
        static const char *const kinds[3] = {"loose", "page", "own"};
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            if (only != NULL && ![name isEqual:@(only)]) {
                continue;
            }
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (state == nil) {
                printf("%s FAILED: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                continue;
            }
            const uint32_t step = [name containsString:@"short"] || [name containsString:@"halves"] || [name containsString:@"bayer"] ? 2 : 1;
            for (int kind = 0; kind < 3; kind++) {
                for (uint32_t offset = 0; offset < 8; offset += step) {
                    if (only != NULL && (kind != 0 || (at != NULL && offset != (uint32_t)atoi(at)))) {
                        continue;
                    }
                    @autoreleasepool {
                        // 20 bytes a thread are more than any kernel reads; the buffer's last byte is the last of these, or the last of a page
                        const uint32_t whole = 6 * kPage - (kind == 0 ? 1000 : 0), bytes = (whole - offset) / step * step;
                        void *pages = NULL;
                        id<MTLBuffer> in = nil;
                        if (kind == 2) {
                            pages = mmap(NULL, 7 * kPage, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
                            munmap((char *)pages + 6 * kPage, kPage); // nothing behind it
                            in = [device newBufferWithBytesNoCopy:pages length:whole options:0 deallocator:nil];
                        } else {
                            in = [device newBufferWithLength:whole options:0];
                        }
                        id<MTLBuffer> out = [device newBufferWithLength:kThreads * 4 options:0], own = [device newBufferWithLength:kThreads * 4 options:0];
                        for (uint32_t i = 0; i < whole; i++) {
                            ((uint8_t *)in.contents)[i] = (uint8_t)((i + 1) * 2654435761u >> 21);
                        }
                        id<MTLCommandBuffer> commands = [queue commandBuffer];
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        const int32_t width = kWidth;
                        [encoder setComputePipelineState:state];
                        [encoder setBuffer:in offset:offset atIndex:0];
                        [encoder setBuffer:out offset:0 atIndex:1];
                        [encoder setBytes:&width length:4 atIndex:2];
                        [encoder setBuffer:own offset:0 atIndex:3];
                        [encoder setBytes:&bytes length:4 atIndex:4];
                        [encoder dispatchThreads:MTLSizeMake(kThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                        [encoder endEncoding];
                        [commands commit];
                        [commands waitUntilCompleted];
                        uint64_t sum = 0xcbf29ce484222325;
                        for (size_t i = 0; i < kThreads; i++) {
                            sum = (sum ^ ((const uint32_t *)out.contents)[i]) * 0x100000001b3;
                        }
                        printf("%s %s %u %016llx%s\n", name.UTF8String, kinds[kind], offset, sum, commands.error != nil ? " FAILED" : "");
                        in = nil;
                    }
                }
            }
        }
        return 0;
    }
}
