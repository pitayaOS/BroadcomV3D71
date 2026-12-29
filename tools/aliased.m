// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  aliased.m
//
//  Two textures of one size and format at one place of a heap, of which a kernel wrote the first: the driver may have those pixels in the first one's copy for sampling alone. Then the first is let go of.
//  Either the second is looked at, which has the same pixels; or the place was another resource's meanwhile, and what that has there must stay, whoever wrote it, and however the driver was told of it.
//  tools/aliased.sh runs it with the V3D in software.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import "anyv3d.h"
#import <unistd.h>

static NSString *const kFunctions = @
"#include <metal_stdlib>\nusing namespace metal;\n"
"kernel void picture(texture2d<float, access::write> t [[texture(0)]], uint2 p [[thread_position_in_grid]]) { t.write(float4(0, 1, 0, 1), p); }\n"
"kernel void look(texture2d<float> t [[texture(0)]], device uint *b [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { b[p.y * t.get_width() + p.x] = pack_float_to_unorm4x8(t.read(p)); }\n"
"kernel void words(device uint *b [[buffer(0)]], constant uint &rounds [[buffer(1)]], uint k [[thread_position_in_grid]]) { uint x = k; for (uint i = 0; i < rounds; i++) { x = x * 1664525 + 1013904223; } b[k] = x == 1 ? 0x12345678 : 0x12345679; }\n"
"struct Far { device uint *b; };\n"
"kernel void far(constant Far &f [[buffer(0)]], uint k [[thread_position_in_grid]]) { f.b[k] = 0x12345679; }\n";

enum How { kBeside, kLooked, kLookedLate, kByPointer, kByKernel, kByAddress, kWhileKernel, kByOtherTexture, kHows };
static const char *const kNames[] = {"the other texture is looked at before that", "the other texture is looked at", "the other one is looked at after a third one that is alike has come and gone", "the processor wrote a buffer there", "a kernel wrote a buffer there",
                                     "a kernel wrote a buffer there by its address", "a kernel writes a buffer there meanwhile", "the processor wrote a smaller texture there"};

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    int wrong = 0;
    enum { W = 512, H = 256, COUNT = W * H };
    @autoreleasepool {
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")] load];
        id<MTLDevice> const device = anyV3D();
        if (device == nil) {
            printf("aliased: FAILED: no V3D\n");
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kFunctions options:nil error:&error];
        id<MTLComputePipelineState> (^const made)(NSString *) = ^(NSString *name) {
            NSError *why = nil;
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&why];
            if (state == nil) {
                printf("aliased: FAILED: %s: %s\n", name.UTF8String, why.localizedDescription.UTF8String);
                exit(2);
            }
            return state;
        };
        id<MTLComputePipelineState> const picture = made(@"picture"), look = made(@"look"), words = made(@"words"), far = made(@"far");
        id<MTLCommandQueue> const queue = [device newCommandQueue];
        id<MTLCommandBuffer> (^const runs)(id<MTLComputePipelineState>, MTLSize, void (^)(id<MTLComputeCommandEncoder>)) = ^(id<MTLComputePipelineState> state, MTLSize size, void (^sets)(id<MTLComputeCommandEncoder>)) {
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
            [e setComputePipelineState:state];
            sets(e);
            [e dispatchThreads:size threadsPerThreadgroup:MTLSizeMake(size.height > 1 ? 8 : 64, size.height > 1 ? 8 : 1, 1)];
            [e endEncoding];
            [buffer commit];
            return buffer;
        };
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        d.storageMode = MTLStorageModeShared;
        const MTLSizeAndAlign size = [device heapTextureSizeAndAlignWithDescriptor:d];
        for (int alone = 0; alone < 2; alone++) { // whether the first texture is the only one of its kind there
            for (int how = 0; how < kHows; how++) {
                if (alone && how <= kLookedLate) {
                    continue;
                }
                @autoreleasepool {
                    MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
                    hd.type = MTLHeapTypePlacement;
                    hd.storageMode = MTLStorageModeShared;
                    hd.size = 2 * size.size;
                    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
                    id<MTLTexture> first = [heap newTextureWithDescriptor:d offset:0], second = alone ? nil : [heap newTextureWithDescriptor:d offset:0];
                    const MTLSize all = MTLSizeMake(W, H, 1), one = MTLSizeMake(COUNT, 1, 1);
                    @autoreleasepool {
                        [runs(picture, all, ^(id<MTLComputeCommandEncoder> e) { [e setTexture:first atIndex:0]; }) waitUntilCompleted];
                    }
                    id<MTLBuffer> there = how >= kByPointer ? [heap newBufferWithLength:COUNT * 4 options:MTLResourceStorageModeShared offset:0] : nil;
                    uint32_t want = 0x12345679, *has = there.contents;
                    static uint32_t small[64 * 64];
                    id<MTLTexture> other = nil;
                    __block id<MTLCommandBuffer> last = nil;
                    const uint32_t rounds = how == kWhileKernel ? 400 : 1;
                    switch (how) {
                    case kByPointer:
                        for (int k = 0; k < COUNT; k++) {
                            has[k] = want;
                        }
                        break;
                    case kByKernel: case kWhileKernel:
                        @autoreleasepool {
                            last = runs(words, one, ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:there offset:0 atIndex:0]; [e setBytes:&rounds length:4 atIndex:1]; });
                        }
                        break;
                    case kByAddress:
                        @autoreleasepool {
                            last = runs(far, one, ^(id<MTLComputeCommandEncoder> e) { const uint64_t at = there.gpuAddress; [e setBytes:&at length:8 atIndex:0]; [e useHeap:heap]; });
                        }
                        break;
                    case kByOtherTexture: {
                        MTLTextureDescriptor *o = [d copy];
                        o.width = o.height = 64;
                        other = [heap newTextureWithDescriptor:o offset:0];
                        for (int k = 0; k < 64 * 64; k++) {
                            small[k] = want;
                        }
                        [other replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:small bytesPerRow:256];
                        break;
                    }
                    }
                    if (how == kWhileKernel) {
                        usleep(30000);
                    } else {
                        [last waitUntilCompleted];
                    }
                    __attribute__((objc_precise_lifetime, unused)) id<MTLTexture> stays = how == kBeside ? first : nil;
                    first = nil; // here it goes
                    [last waitUntilCompleted];
                    if (how == kLookedLate) {
                        @autoreleasepool {
                            id<MTLTexture> third = [heap newTextureWithDescriptor:d offset:0];
                            if (third.width != W) {
                                wrong++;
                            }
                            third = nil;
                        }
                    }
                    int bad = 0, count = COUNT;
                    if (how <= kLookedLate) {
                        id<MTLBuffer> seen = [device newBufferWithLength:COUNT * 4 options:MTLResourceStorageModeShared];
                        [runs(look, all, ^(id<MTLComputeCommandEncoder> e) { [e setTexture:second atIndex:0]; [e setBuffer:seen offset:0 atIndex:0]; }) waitUntilCompleted];
                        has = seen.contents;
                        want = 0xff00ff00;
                    } else if (how == kByOtherTexture) {
                        count = 64 * 64;
                        [other getBytes:has = small bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
                    }
                    for (int k = 0; k < count; k++) {
                        bad += has[k] != want;
                    }
                    if (bad != 0 || last.error != nil) {
                        printf("aliased: WRONG: a texture goes%s, and %s: %d of %d words%s%s\n", alone ? ", the only one of its kind" : "", kNames[how], bad, count, last.error != nil ? ", " : "", last.error.localizedDescription.UTF8String ?: "");
                        wrong++;
                    }
                }
            }
        }
    }
    printf("aliased: %d of %d cases are wrong\n", wrong, 2 * kHows - 3);
    return wrong != 0;
}
