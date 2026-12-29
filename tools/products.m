// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  products.m: products of matrices by the kernels of a library, each result into a file of its kernel's name. For tools/products.sh.
//
//  products <library> <folder> <first> <step>: of the library's kernels, by name, the one with the number `first` and every `step`th after it.
//  Matrices of 50 x 50, which no block of 32 divides; whole numbers from -8 to 8, so that sums are the same in every order.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 5) {
            return 2;
        }
        enum { SIDE = 50, SPARE = 64 };
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSArray<NSString *> *names = [library.functionNames sortedArrayUsingSelector:@selector(compare:)];
        const uint32_t sizes[8] = { SIDE, SIDE, SIDE, SIDE, SIDE, SIDE, 32, 8 };
        for (NSUInteger n = (NSUInteger)atoi(argv[3]); n < names.count; n += (NSUInteger)atoi(argv[4])) {
            @autoreleasepool {
                const BOOL half_ = [names[n] containsString:@"_half_"];
                const NSUInteger bytes = half_ ? 2 : 4;
                id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:names[n]] error:&error];
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                if (pipeline == nil || encoder == nil) {
                    fprintf(stderr, "%s: no pipeline: %s\n", names[n].UTF8String, error.localizedDescription.UTF8String);
                    return 1;
                }
                [encoder setComputePipelineState:pipeline];
                id<MTLBuffer> product = nil;
                for (NSUInteger i = 0; i < 3; i++) {
                    id<MTLBuffer> buffer = [device newBufferWithLength:SIDE * SIDE * bytes + SPARE options:MTLResourceStorageModeShared];
                    for (NSUInteger k = 0; i < 2 && k < SIDE * SIDE; k++) {
                        const float value = (float)((int)((k * 7919 + i * 13) % 17) - 8);
                        if (half_) {
                            ((__fp16 *)buffer.contents)[k] = (__fp16)value;
                        } else {
                            ((float *)buffer.contents)[k] = value;
                        }
                    }
                    [encoder setBuffer:buffer offset:0 atIndex:i];
                    product = buffer;
                }
                [encoder setBytes:sizes length:sizeof(sizes) atIndex:3];
                [encoder dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                if (commands.error != nil) {
                    fprintf(stderr, "%s: %s\n", names[n].UTF8String, commands.error.localizedDescription.UTF8String);
                    return 1;
                }
                [[NSData dataWithBytes:product.contents length:product.length] writeToFile:[@(argv[2]) stringByAppendingPathComponent:names[n]] atomically:NO];
                printf("%s\n", names[n].UTF8String); // (the job that it was is the next in V3DLISTS)
            }
        }
        printf("end\n");
    }
    return 0;
}
