// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// aside <functions, tools/aside.metal> <function> <n>: draws 64 x 16 pixels by that function, or runs so many threads if it is a kernel, and says a sum over what they give. For tools/aside.sh
#import <Metal/Metal.h>

enum { kWidth = 64, kHeight = 16, kWords = 1024 + 16 };

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 4 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        id<MTLFunction> function = library != nil ? [library newFunctionWithName:@(argv[2])] : nil;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"all_of_it"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Uint;
        id<MTLRenderPipelineState> state = nil;
        id<MTLComputePipelineState> kernel = function.functionType == MTLFunctionTypeKernel ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        if (function.functionType == MTLFunctionTypeFragment) {
            d.fragmentFunction = function;
            state = [device newRenderPipelineStateWithDescriptor:d error:&error];
        }
        if (state == nil && kernel == nil) {
            fprintf(stderr, "aside: %s\n", error.localizedDescription.UTF8String ?: "aside <functions> <function> <n>");
            return 2;
        }
        id<MTLBuffer> words = [device newBufferWithLength:kWords * 4 options:0], other = [device newBufferWithLength:kWords * 4 options:0], out = [device newBufferWithLength:kWidth * kHeight * 16 options:0];
        for (uint32_t i = 0; i < kWords; i++) {
            ((uint32_t *)words.contents)[i] = i < 1024 ? ((i + 1) * 2654435761u ^ i) | 1 : (uint32_t)atoi(argv[3]);
            ((uint32_t *)other.contents)[i] = (i + 3) * 2246822519u;
        }
        id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
        if (kernel != nil) {
            id<MTLComputeCommandEncoder> runs = [commands computeCommandEncoder];
            [runs setComputePipelineState:kernel];
            [runs setBuffer:words offset:0 atIndex:0];
            [runs setBuffer:other offset:0 atIndex:1];
            [runs setBuffer:out offset:0 atIndex:2];
            [runs dispatchThreads:MTLSizeMake(kWidth * kHeight, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [runs endEncoding];
        } else {
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint width:kWidth height:kHeight mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget;
            t.storageMode = MTLStorageModePrivate;
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = [device newTextureWithDescriptor:t];
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> draws = [commands renderCommandEncoderWithDescriptor:pass];
            [draws setRenderPipelineState:state];
            [draws setFragmentBuffer:words offset:0 atIndex:0];
            [draws setFragmentBuffer:other offset:0 atIndex:1];
            [draws drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [draws endEncoding];
            id<MTLBlitCommandEncoder> copy = [commands blitCommandEncoder];
            [copy copyFromTexture:pass.colorAttachments[0].texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kWidth, kHeight, 1) toBuffer:out destinationOffset:0
                destinationBytesPerRow:kWidth * 16 destinationBytesPerImage:kWidth * kHeight * 16];
            [copy endEncoding];
        }
        [commands commit];
        [commands waitUntilCompleted];
        uint64_t sum = 0xcbf29ce484222325;
        for (size_t i = 0; i < kWidth * kHeight * 4; i++) {
            sum = (sum ^ ((const uint32_t *)out.contents)[i]) * 0x100000001b3;
        }
        printf("%s %s %016llx%s\n", argv[2], argv[3], sum, commands.error != nil ? " FAILED" : "");
        return commands.error != nil;
    }
}
