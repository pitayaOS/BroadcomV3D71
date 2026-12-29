// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  anypass.m
//
//  anypass <functions, tools/anypass.metal> <folder> <seed> <count>: passes made at random of two to five colours, of which one is kept and the others mostly have no memory. Their formats, samples and
//  order, which of them each draw reads, gives, blends or masks, and when that is known: all by the seed. What is kept goes into <folder>/<number>.raw. tools/anypass.sh compares it with the
//  same passes with all their colours. SAY=1: what each pass is.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// Metal's private names: as in tools/idle.m
@interface MTLRenderPipelineDescriptor (Private)
@property (nonatomic, getter=isLogicOperationEnabled) BOOL logicOperationEnabled;
@property (nonatomic) NSUInteger logicOperation;
@property (nonatomic) NSInteger colorAttachmentMappingState;
@end

enum { kWidth = 200, kHeight = 150, kFlags = 12 };
static const struct Format {
    MTLPixelFormat format;
    uint8_t bytes;
    BOOL ofFour, blends; // it can have four samples; it can be blended with
} kFormats[] = {{MTLPixelFormatBGRA8Unorm, 4, YES, YES}, {MTLPixelFormatRGBA16Float, 8, YES, YES}, {MTLPixelFormatRGBA8Unorm_sRGB, 4, YES, YES}, {MTLPixelFormatRG11B10Float, 4, YES, YES},
                {MTLPixelFormatRGB10A2Unorm, 4, YES, YES}, {MTLPixelFormatRGBA32Float, 16, NO, NO}, {MTLPixelFormatRGBA16Unorm, 8, YES, YES}, {MTLPixelFormatRGB9E5Float, 4, YES, YES},
                {MTLPixelFormatA8Unorm, 1, YES, YES}, {MTLPixelFormatRGBA8Snorm, 4, YES, YES}, {MTLPixelFormatBGR10_XR, 4, YES, YES}, {MTLPixelFormatR32Float, 4, NO, NO}};

static uint64_t gChance;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 5 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            fprintf(stderr, "anypass: %s\n", error.localizedDescription.UTF8String ?: "anypass <functions> <folder> <seed> <count>");
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        const BOOL says = getenv("SAY") != NULL;
        for (int n = 0; n < atoi(argv[4]); n++) {
            @autoreleasepool {
                gChance = (uint64_t)atoi(argv[3]) * 1000003 + (uint64_t)n * 7919 + 17;
                oneOf(2), oneOf(2), oneOf(2);
                const uint32_t colours = 2 + oneOf(4), kept = oneOf(3) != 0 ? 0 : oneOf(colours), samples = oneOf(6) == 0 ? 4 : 1;
                const BOOL mapped = oneOf(5) == 0;
                NSMutableString *what = [NSMutableString stringWithFormat:@"%d: %u samples%s, colour %u of", n, samples, mapped ? ", mapped" : "", kept];
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.supportColorAttachmentMapping = mapped;
                struct Format formats[5];
                id<MTLTexture> picture = nil;
                for (uint32_t i = 0; i < colours; i++) {
                    do {
                        formats[i] = kFormats[i == kept ? oneOf(2) : oneOf(sizeof(kFormats) / sizeof(kFormats[0]))];
                    } while (samples > 1 && !formats[i].ofFour);
                    [what appendFormat:@" %lu", (unsigned long)formats[i].format];
                    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[i].format width:kWidth height:kHeight mipmapped:NO];
                    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                    if (i == kept) {
                        picture = [device newTextureWithDescriptor:d];
                    }
                    MTLRenderPassColorAttachmentDescriptor *c = pass.colorAttachments[i];
                    c.clearColor = MTLClearColorMake(0.15 + 0.15 * i, 0.5, 0.9 - 0.15 * i, 1);
                    c.loadAction = MTLLoadActionClear;
                    c.storeAction = i != kept ? MTLStoreActionDontCare : samples > 1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
                    c.resolveTexture = i == kept && samples > 1 ? picture : nil;
                    d.usage = MTLTextureUsageRenderTarget;
                    d.storageMode = i != kept && oneOf(9) == 0 ? MTLStorageModePrivate : MTLStorageModeMemoryless; // (one with memory stays, whoever uses it)
                    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
                    d.sampleCount = samples;
                    c.texture = i == kept && samples == 1 ? picture : [device newTextureWithDescriptor:d];
                }
                id<MTLCommandBuffer> buffer = [queue commandBuffer];
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
                NSMutableArray<id<MTLBuffer>> *ways = [NSMutableArray array];
                uint32_t places[5] = {0, 1, 2, 3, 4}; // of each of the function's colours its attachment
                const uint32_t draws = 1 + oneOf(5), touched = oneOf(4) == 0 ? 31 : oneOf(32); // the attachments that any draw has to do with, beside the one that is kept
                for (uint32_t k = 0; k < draws; k++) {
                    if (mapped && oneOf(2) == 0) {
                        MTLLogicalToPhysicalColorAttachmentMap *map = [MTLLogicalToPhysicalColorAttachmentMap new];
                        for (uint32_t i = colours - 1; i > 0; i--) {
                            const uint32_t other = oneOf(i + 1), place = places[i];
                            places[i] = places[other];
                            places[other] = place;
                        }
                        for (uint32_t i = 0; i < 5; i++) {
                            [map setPhysicalIndex:places[i] forLogicalIndex:i];
                        }
                        [e setColorAttachmentMap:map];
                    }
                    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
                    p.rasterSampleCount = samples;
                    if (mapped) {
                        p.colorAttachmentMappingState = 1;
                    }
                    const BOOL logic = oneOf(10) == 0;
                    if (logic) {
                        p.logicOperationEnabled = YES;
                        p.logicOperation = oneOf(16);
                    }
                    bool flags[kFlags] = {false};
                    uint32_t reads = 0, gives = 0;
                    for (uint32_t i = 0; i < colours; i++) {
                        const uint32_t at = places[i];
                        const BOOL has = at == kept || (touched >> at & 1) != 0;
                        flags[i] = has && oneOf(3) == 0;
                        flags[5 + i] = at == kept ? k == draws - 1 || oneOf(2) == 0 : has && oneOf(3) == 0;
                        reads |= (uint32_t)flags[i] << at;
                        gives |= (uint32_t)flags[5 + i] << at;
                        MTLRenderPipelineColorAttachmentDescriptor *c = p.colorAttachments[i];
                        c.pixelFormat = formats[at].format;
                        c.writeMask = formats[at].format == MTLPixelFormatRGB9E5Float || at == kept || oneOf(2) == 0 ? MTLColorWriteMaskAll : oneOf(16); // (three channels in one word go together)
                        if (formats[at].blends && !logic && oneOf(3) == 0) {
                            c.blendingEnabled = YES;
                            c.sourceRGBBlendFactor = oneOf(2) == 0 ? MTLBlendFactorOne : MTLBlendFactorSourceAlpha;
                            c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = oneOf(2) == 0 ? MTLBlendFactorOneMinusSourceAlpha : MTLBlendFactorDestinationColor;
                        }
                    }
                    flags[10] = oneOf(3) == 0;
                    flags[11] = oneOf(5) == 0;
                    [what appendFormat:@"%s reads %x%s gives %x", k == 0 ? ":" : ",", reads, flags[10] ? " late" : "", gives];
                    MTLFunctionConstantValues *constants = [MTLFunctionConstantValues new];
                    [constants setConstantValues:flags type:MTLDataTypeBool withRange:NSMakeRange(0, kFlags)];
                    p.vertexFunction = [library newFunctionWithName:@"corner"];
                    p.fragmentFunction = [library newFunctionWithName:@"any" constantValues:constants error:&error];
                    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:p error:&error];
                    if (state == nil) {
                        printf("%d: FAILED: %s\n", n, error.localizedDescription.UTF8String);
                        break;
                    }
                    const float left = -1 + 0.1f * (float)oneOf(8), bottom = -1 + 0.1f * (float)oneOf(8);
                    const float box[4] = {left, bottom, left + 0.4f + 0.1f * (float)oneOf(16), bottom + 0.4f + 0.1f * (float)oneOf(16)}, colour[4] = {0.5f + 0.05f * (float)oneOf(10), 0.9f, 1, 1};
                    id<MTLBuffer> way = [device newBufferWithLength:4 options:MTLResourceStorageModeShared];
                    *(uint32_t *)way.contents = oneOf(32);
                    [ways addObject:way];
                    [e setRenderPipelineState:state];
                    [e setVertexBytes:box length:sizeof(box) atIndex:0];
                    [e setFragmentBytes:colour length:sizeof(colour) atIndex:0];
                    [e setFragmentBuffer:way offset:0 atIndex:1];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                }
                [e endEncoding];
                for (id<MTLBuffer> way in ways) { // other ones than while the pass was encoded
                    *(uint32_t *)way.contents = oneOf(32);
                }
                const NSUInteger row = kWidth * formats[kept].bytes;
                id<MTLBuffer> after = [device newBufferWithLength:row * kHeight options:MTLResourceStorageModeShared];
                id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
                [blit copyFromTexture:picture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kWidth, kHeight, 1) toBuffer:after destinationOffset:0
                    destinationBytesPerRow:row destinationBytesPerImage:row * kHeight];
                [blit endEncoding];
                [buffer commit];
                [buffer waitUntilCompleted];
                [[NSData dataWithBytes:after.contents length:after.length] writeToFile:[NSString stringWithFormat:@"%s/%d.raw", argv[2], n] atomically:NO];
                printf("%s: %s\n", says ? what.UTF8String : [NSString stringWithFormat:@"%d", n].UTF8String,
                       buffer.error == nil ? "drawn" : [@"FAILED: " stringByAppendingString:buffer.error.localizedDescription].UTF8String);
            }
        }
    }
    return 0;
}
