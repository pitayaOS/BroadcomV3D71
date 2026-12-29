// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  nets.m
//
//  nets <file> <part>...: what MetalPerformanceShaders calculates without MPSGraph, on the device that tools/programs/pretend.m gives (V3DREAL=1: this Mac's GPU): rays against triangles
//  (MPSRayIntersector), matrices, the layers of a neural network and a whole small one (MPSNNGraph). The numbers go into <file>, a line for each part, as
//  tools/graph.m has them. "endless": numbers compared with INFINITY, which the rays need: a comparison that is always false would be wrong; tools/graph-compare.py compares two such files, and tools/soft.sh does it all.
//  nets --list: the parts.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>

extern id<MTLDevice> pretendDevice(void);
static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static uint32_t seed = 4711;

static float some(void) // between 0 and 1
{
    seed = seed * 1103515245u + 12345u;
    return (float)(seed >> 8 & 0xffff) / 65536;
}

/// Weights for a convolution or a layer in which all are connected
@interface Weights : NSObject <MPSCNNConvolutionDataSource>
@property MPSCNNConvolutionDescriptor *what;
@property NSMutableData *numbers, *added;
@end
@implementation Weights
- (instancetype)initWith:(MPSCNNConvolutionDescriptor *)what
{
    self = [super init];
    _what = what;
    const NSUInteger count = what.kernelWidth * what.kernelHeight * what.inputFeatureChannels * what.outputFeatureChannels / what.groups;
    _numbers = [NSMutableData dataWithLength:4 * count];
    _added = [NSMutableData dataWithLength:4 * what.outputFeatureChannels];
    for (NSUInteger i = 0; i < count; i++) {
        ((float *)_numbers.mutableBytes)[i] = some() - 0.4f;
    }
    for (NSUInteger i = 0; i < what.outputFeatureChannels; i++) {
        ((float *)_added.mutableBytes)[i] = some();
    }
    return self;
}
- (MPSDataType)dataType { return MPSDataTypeFloat32; }
- (MPSCNNConvolutionDescriptor *)descriptor { return _what; }
- (void *)weights { return _numbers.mutableBytes; }
- (float *)biasTerms { return _added.mutableBytes; }
- (BOOL)load { return YES; }
- (void)purge {}
- (NSString *)label { return @"weights"; }
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

static MPSImage *image(NSUInteger width, NSUInteger height, NSUInteger channels, BOOL filled)
{
    MPSImage *made = [[MPSImage alloc] initWithDevice:device imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:width height:height
                                                                                                                 featureChannels:channels]];
    if (filled) {
        NSMutableData *numbers = [NSMutableData dataWithLength:4 * width * height * channels];
        for (NSUInteger i = 0; i < width * height * channels; i++) {
            ((float *)numbers.mutableBytes)[i] = some();
        }
        [made writeBytes:numbers.bytes dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
    }
    return made;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "nets --list | <file> <part>...\n");
            return 2;
        }
        const BOOL lists = strcmp(argv[1], "--list") == 0;
        FILE *out = lists ? stdout : fopen(argv[1], "a");
        device = lists ? nil : pretendDevice();
        queue = [device newCommandQueue];
        if (!lists) fprintf(stderr, "nets: on %s, MPS supports it: %d\n", device.name.UTF8String, MPSSupportsMTLDevice(device));
        void (^part)(NSString *, NSData * (^)(id<MTLCommandBuffer>, NSData * (^__strong *)(void))) = ^(NSString *name, NSData *(^encode)(id<MTLCommandBuffer>, NSData * (^__strong *)(void))) {
            if (lists) {
                puts(name.UTF8String);
            }
            BOOL asked = NO;
            for (int k = 2; k < argc; k++) {
                asked |= [name isEqual:@(argv[k])];
            }
            if (!asked) {
                return;
            }
            @autoreleasepool {
                seed = 4711;
                fprintf(stderr, "picture %s\n", name.UTF8String);
                id<MTLCommandBuffer> buffer = [queue commandBuffer];
                NSData * (^after)(void) = nil;
                encode(buffer, &after);
                [buffer commit];
                [buffer waitUntilCompleted];
                NSData *numbers = after();
                fprintf(out, "%s%s%s:", name.UTF8String, buffer.error != nil ? " ERROR " : "", buffer.error != nil ? buffer.error.localizedDescription.UTF8String : "");
                for (NSUInteger i = 0; i < numbers.length / 4; i++) {
                    fprintf(out, " %.7g", (double)((const float *)numbers.bytes)[i]);
                }
                fprintf(out, "\n");
                fflush(out);
            }
        };
        NSData * (^pixels)(MPSImage *) = ^(MPSImage *from) {
            NSMutableData *numbers = [NSMutableData dataWithLength:4 * from.width * from.height * from.featureChannels];
            [from readBytes:numbers.mutableBytes dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
            return (NSData *)numbers;
        };

        part(@"endless", ^NSData *(id<MTLCommandBuffer> buffer, NSData * (^__strong *after)(void)) {
            // The compiler may take fast arithmetic's word that no number is endless, but not for INFINITY itself
            NSString *text = @"#include <metal_stdlib>\nusing namespace metal;\n"
                "kernel void compared(device const float *a [[buffer(0)]], device float *o [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
                "    float x = a[i], nearest = INFINITY; float which = -1;\n"
                "    o[8 * i] = max(x, 0.0f) < INFINITY; o[8 * i + 1] = abs(x) < INFINITY; o[8 * i + 2] = !(x * x >= INFINITY);\n"
                "    o[8 * i + 3] = -abs(x) > -INFINITY; o[8 * i + 4] = min(INFINITY, exp(x)) < 1000;\n"
                "    for (int k = 0; k < 8; k++) { float d = (a[k] - x) * (a[k] - x); if (d < nearest && k != int(i)) { nearest = d; which = k; } }\n"
                "    o[8 * i + 5] = nearest; o[8 * i + 6] = which; o[8 * i + 7] = max(-INFINITY, -exp(x)); }\n"
                "kernel void limited(device const float *a [[buffer(0)]], device float *o [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
                "    float x = a[i], y = abs(x);\n"
                "    o[64 + 8 * i] = clamp(x, 0.0f, INFINITY); o[65 + 8 * i] = clamp(x, -INFINITY, 0.0f); o[66 + 8 * i] = min3(y, INFINITY, x + 1); o[67 + 8 * i] = max3(-y, -INFINITY, x - 1);\n"
                "    o[68 + 8 * i] = median3(x, 0.0f, INFINITY); o[69 + 8 * i] = clamp(half(x), 0.0h, half(INFINITY)); o[70 + 8 * i] = min3(INFINITY, y, INFINITY); o[71 + 8 * i] = max(x, 0.0f); }\n";
            NSError *error = nil;
            id<MTLLibrary> library = [device newLibraryWithSource:text options:nil error:&error];
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"compared"] error:&error];
            id<MTLComputePipelineState> limited = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"limited"] error:&error];
            if (state == nil || limited == nil) {
                fprintf(stderr, "nets: %s\n", error.description.UTF8String);
            }
            id<MTLBuffer> from = [device newBufferWithLength:64 options:MTLResourceStorageModeShared], to = [device newBufferWithLength:512 options:MTLResourceStorageModeShared];
            for (int i = 0; i < 8; i++) {
                ((float *)from.contents)[i] = 4 * some() - 2;
            }
            id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:from offset:0 atIndex:0];
            [encoder setBuffer:to offset:0 atIndex:1];
            [encoder dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
            [encoder setComputePipelineState:limited];
            [encoder dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
            [encoder endEncoding];
            *after = ^NSData *(void) { return [NSData dataWithBytes:to.contents length:512]; };
            return nil;
        });
        part(@"rays", ^NSData *(id<MTLCommandBuffer> buffer, NSData * (^__strong *after)(void)) {
            enum { kTriangles = 60, kRays = 256 };
            float corners[kTriangles * 9];
            for (int t = 0; t < kTriangles; t++) {
                const float at[3] = {some() * 8, some() * 8, 2 + some() * 6};
                for (int c = 0; c < 9; c++) {
                    corners[9 * t + c] = at[c % 3] + 1.5f * some();
                }
            }
            MPSTriangleAccelerationStructure *structure = [[MPSTriangleAccelerationStructure alloc] initWithDevice:device];
            structure.vertexBuffer = [device newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
            structure.vertexStride = 12;
            structure.triangleCount = kTriangles;
            [structure rebuild];
            MPSRayOriginDirection rays[kRays];
            for (int r = 0; r < kRays; r++) {
                rays[r] = (MPSRayOriginDirection){.origin = {(r % 16) * 0.55f + 0.1f, (r / 16) * 0.55f + 0.1f, 0}, .direction = {0.05f, 0.02f, 1}};
            }
            MPSRayIntersector *finds = [[MPSRayIntersector alloc] initWithDevice:device];
            finds.rayDataType = MPSRayDataTypeOriginDirection;
            finds.rayStride = sizeof(MPSRayOriginDirection);
            finds.intersectionDataType = MPSIntersectionDataTypeDistancePrimitiveIndex;
            finds.intersectionStride = sizeof(MPSIntersectionDistancePrimitiveIndex);
            id<MTLBuffer> from = [device newBufferWithBytes:rays length:sizeof(rays) options:MTLResourceStorageModeShared];
            id<MTLBuffer> to = [device newBufferWithLength:kRays * sizeof(MPSIntersectionDistancePrimitiveIndex) options:MTLResourceStorageModeShared];
            [finds encodeIntersectionToCommandBuffer:buffer intersectionType:MPSIntersectionTypeNearest rayBuffer:from rayBufferOffset:0 intersectionBuffer:to
                            intersectionBufferOffset:0 rayCount:kRays accelerationStructure:structure];
            *after = ^NSData *(void) {
                NSMutableData *numbers = [NSMutableData dataWithLength:8 * kRays];
                for (int r = 0; r < kRays; r++) {
                    const MPSIntersectionDistancePrimitiveIndex one = ((const MPSIntersectionDistancePrimitiveIndex *)to.contents)[r];
                    ((float *)numbers.mutableBytes)[2 * r] = one.distance;
                    ((float *)numbers.mutableBytes)[2 * r + 1] = one.distance >= 0 ? (float)one.primitiveIndex : -1;
                }
                return numbers;
            };
            return nil;
        });
        part(@"matrix", ^NSData *(id<MTLCommandBuffer> buffer, NSData * (^__strong *after)(void)) {
            enum { kSide = 24 };
            NSMutableArray<MPSMatrix *> *three = [NSMutableArray array];
            for (int m = 0; m < 3; m++) {
                id<MTLBuffer> memory = [device newBufferWithLength:4 * kSide * kSide options:MTLResourceStorageModeShared];
                for (int i = 0; m < 2 && i < kSide * kSide; i++) {
                    ((float *)memory.contents)[i] = some();
                }
                [three addObject:[[MPSMatrix alloc] initWithBuffer:memory descriptor:[MPSMatrixDescriptor matrixDescriptorWithRows:kSide columns:kSide rowBytes:4 * kSide dataType:MPSDataTypeFloat32]]];
            }
            [[[MPSMatrixMultiplication alloc] initWithDevice:device resultRows:kSide resultColumns:kSide interiorColumns:kSide] encodeToCommandBuffer:buffer leftMatrix:three[0]
                                                                                                                                         rightMatrix:three[1] resultMatrix:three[2]];
            *after = ^NSData *(void) { return [NSData dataWithBytes:three[2].data.contents length:4 * kSide * kSide]; };
            return nil;
        });
        MPSCNNConvolutionDescriptor * (^convolution)(NSUInteger, NSUInteger, NSUInteger) = ^(NSUInteger side, NSUInteger in, NSUInteger to) {
            return [MPSCNNConvolutionDescriptor cnnConvolutionDescriptorWithKernelWidth:side kernelHeight:side inputFeatureChannels:in outputFeatureChannels:to];
        };
        NSDictionary<NSString *, MPSCNNKernel * (^)(void)> *layers = @{
            @"convolution" : ^MPSCNNKernel *(void) { return [[MPSCNNConvolution alloc] initWithDevice:device weights:[[Weights alloc] initWith:convolution(3, 6, 8)]]; },
            @"pooling" : ^MPSCNNKernel *(void) { return [[MPSCNNPoolingMax alloc] initWithDevice:device kernelWidth:2 kernelHeight:2 strideInPixelsX:2 strideInPixelsY:2]; },
            @"average" : ^MPSCNNKernel *(void) { return [[MPSCNNPoolingAverage alloc] initWithDevice:device kernelWidth:3 kernelHeight:3 strideInPixelsX:2 strideInPixelsY:2]; },
            @"neuron" : ^MPSCNNKernel *(void) { return [[MPSCNNNeuron alloc] initWithDevice:device neuronDescriptor:[MPSNNNeuronDescriptor cnnNeuronDescriptorWithType:MPSCNNNeuronTypeSigmoid]]; },
            @"softmaxlayer" : ^MPSCNNKernel *(void) { return [[MPSCNNSoftMax alloc] initWithDevice:device]; },
            @"connected" : ^MPSCNNKernel *(void) { return [[MPSCNNFullyConnected alloc] initWithDevice:device weights:[[Weights alloc] initWith:convolution(12, 6, 10)]]; },
        };
        for (NSString *name in [layers.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            part(name, ^NSData *(id<MTLCommandBuffer> buffer, NSData * (^__strong *after)(void)) {
                MPSCNNKernel *layer = layers[name]();
                MPSImage *from = image(12, 12, 6, YES), *to = [name isEqual:@"connected"] ? image(1, 1, 10, NO)
                    : [name isEqual:@"pooling"] || [name isEqual:@"average"] ? image(6, 6, 6, NO) : image(12, 12, [name isEqual:@"convolution"] ? 8 : 6, NO);
                if ([name isEqual:@"connected"]) {
                    layer.offset = (MPSOffset){6, 6, 0};
                }
                [layer encodeToCommandBuffer:buffer sourceImage:from destinationImage:to];
                *after = ^NSData *(void) { return pixels(to); };
                return nil;
            });
        }
        part(@"network", ^NSData *(id<MTLCommandBuffer> buffer, NSData * (^__strong *after)(void)) {
            MPSNNImageNode *in = [MPSNNImageNode nodeWithHandle:nil];
            MPSNNFilterNode *one = [MPSCNNConvolutionNode nodeWithSource:in weights:[[Weights alloc] initWith:convolution(3, 6, 8)]];
            MPSNNFilterNode *two = [MPSCNNNeuronReLUNNode nodeWithSource:one.resultImage];
            MPSNNFilterNode *three = [MPSCNNPoolingMaxNode nodeWithSource:two.resultImage filterSize:2];
            MPSNNFilterNode *four = [MPSCNNConvolutionNode nodeWithSource:three.resultImage weights:[[Weights alloc] initWith:convolution(3, 8, 4)]];
            MPSNNGraph *graph = [MPSNNGraph graphWithDevice:device resultImage:[MPSCNNSoftMaxNode nodeWithSource:four.resultImage].resultImage resultImageIsNeeded:YES];
            graph.outputStateIsTemporary = NO;
            graph.format = MPSImageFeatureChannelFormatFloat32;
            graph.destinationImageAllocator = [MPSImage defaultAllocator];
            MPSImage *to = [graph encodeToCommandBuffer:buffer sourceImages:@[image(12, 12, 6, YES)]];
            *after = ^NSData *(void) { return pixels(to); };
            return nil;
        });
        fclose(out);
    }
    return 0;
}
