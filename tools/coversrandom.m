// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  coversrandom.m
//
//  coversrandom <folder> <name>: draws each function of <folder>/covers.metallib over noise, as <folder>/cases.txt says (tools/coversrandom.py), and puts all targets into <folder>/<name>.pictures.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { W = 150, H = 140 };

static NSUInteger bytesOf(MTLPixelFormat f)
{
    switch (f) {
    case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Uint: case MTLPixelFormatR8Unorm_sRGB: return 1;
    case MTLPixelFormatRG8Unorm: case MTLPixelFormatR16Float: return 2;
    case MTLPixelFormatRGBA16Float: case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA16Uint: case MTLPixelFormatRGBA16Unorm: case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: return 8;
    case MTLPixelFormatRGBA32Float: case MTLPixelFormatRGBA32Uint: return 16;
    default: return 4;
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 3) {
            return 2;
        }
        NSDictionary<NSString *, NSNumber *> *const formats = @{
            @"BGRA8Unorm": @(MTLPixelFormatBGRA8Unorm), @"RGBA8Unorm": @(MTLPixelFormatRGBA8Unorm), @"BGRA8Unorm_sRGB": @(MTLPixelFormatBGRA8Unorm_sRGB), @"RGB10A2Unorm": @(MTLPixelFormatRGB10A2Unorm),
            @"RGBA16Float": @(MTLPixelFormatRGBA16Float), @"RG11B10Float": @(MTLPixelFormatRG11B10Float), @"R8Unorm": @(MTLPixelFormatR8Unorm), @"RG8Unorm": @(MTLPixelFormatRG8Unorm),
            @"R16Float": @(MTLPixelFormatR16Float), @"RG16Float": @(MTLPixelFormatRG16Float), @"R32Float": @(MTLPixelFormatR32Float), @"RG32Float": @(MTLPixelFormatRG32Float),
            @"RGBA32Float": @(MTLPixelFormatRGBA32Float), @"R8Uint": @(MTLPixelFormatR8Uint), @"RGBA8Uint": @(MTLPixelFormatRGBA8Uint), @"RGBA16Uint": @(MTLPixelFormatRGBA16Uint),
            @"R32Uint": @(MTLPixelFormatR32Uint), @"RGBA32Uint": @(MTLPixelFormatRGBA32Uint), @"RG16Sint": @(MTLPixelFormatRG16Sint), @"RGBA16Unorm": @(MTLPixelFormatRGBA16Unorm), @"BGR10_XR": @(MTLPixelFormatBGR10_XR), @"BGR10_XR_sRGB": @(MTLPixelFormatBGR10_XR_sRGB),
            @"BGRA10_XR": @(MTLPixelFormatBGRA10_XR), @"BGRA10_XR_sRGB": @(MTLPixelFormatBGRA10_XR_sRGB), @"RGBA8Snorm": @(MTLPixelFormatRGBA8Snorm), @"R8Unorm_sRGB": @(MTLPixelFormatR8Unorm_sRGB),
            @"RGB9E5Float": @(MTLPixelFormatRGB9E5Float), @"RG16Unorm": @(MTLPixelFormatRG16Unorm)};
        NSString *const folder = @(argv[1]);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if ([device.name rangeOfString:@"V3D"].location == NSNotFound) {
            printf("coversrandom: FAILED: the device is %s\n", device.name.UTF8String);
            return 1;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:[folder stringByAppendingString:@"/covers.metallib"]] error:NULL];
        NSString *const cases = [NSString stringWithContentsOfFile:[folder stringByAppendingString:@"/cases.txt"] encoding:NSUTF8StringEncoding error:NULL];
        NSMutableData *all = [NSMutableData data];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG8Unorm width:32 height:32 mipmapped:NO];
        id<MTLTexture> sampled = [device newTextureWithDescriptor:d];
        uint8_t wave[2048];
        for (int i = 0; i < 2048; i++) {
            wave[i] = (uint8_t)(i * 37 + i / 64 * 11);
        }
        [sampled replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:wave bytesPerRow:64];
        // 32-bit floats, one in seven of them odd
        d.pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLTexture> tall = [device newTextureWithDescriptor:d];
        uint32_t words[4096];
        const uint32_t odd[] = {0, 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000, 0xffc00000, 1, 0x80000001};
        for (int i = 0; i < 4096; i++) {
            const float ordinary = (float)(i * 37 % 1009) / 250 - 2;
            memcpy(&words[i], &ordinary, 4);
            words[i] = i % 7 == 3 ? odd[i / 7 % (getenv("NONANS") != NULL ? 2 : 8)] : words[i];
        }
        [tall replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:words bytesPerRow:512];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:s];
        d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:W height:H mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> depth = [device newTextureWithDescriptor:d];
        d.textureType = MTLTextureType2DMultisample;
        d.sampleCount = 4;
        id<MTLTexture> depth4 = [device newTextureWithDescriptor:d];
        NSMutableArray<id<MTLFunction>> *outside = [NSMutableArray array];
        for (NSString *name in library.functionNames) {
            if ([name hasPrefix:@"outside"]) {
                [outside addObject:[library newFunctionWithName:name]];
            }
        }
        int refused = 0, drawn = 0;
        for (NSString *line in [cases componentsSeparatedByString:@"\n"]) @autoreleasepool {
            NSArray<NSString *> *const w = [line componentsSeparatedByString:@" "];
            if (w.count < 14) {
                continue;
            }
            const int samples = w[1].intValue, blend = w[3].intValue, mask = w[4].intValue, which = w[5].intValue, test = w[6].intValue, shape = w[7].intValue, draws = w[8].intValue;
            const BOOL idle = ![w[12] isEqualToString:@"none"], ends = w[13].intValue != 0; // a colour more, without memory; draws that end before the pass does
            NSArray<NSString *> *const targets = [w[9] componentsSeparatedByString:@","];
            float k[24];
            int n[4];
            for (int i = 0; i < 24; i++) {
                const uint32_t word = (uint32_t)strtoul([w[10] componentsSeparatedByString:@","][(NSUInteger)i].UTF8String, NULL, 16);
                memcpy(&k[i], &word, 4);
            }
            for (int i = 0; i < 4; i++) {
                n[i] = [w[11] componentsSeparatedByString:@","][(NSUInteger)i].intValue;
            }
            NSArray<NSString *> *const factors = w.count > 14 ? [w[14] componentsSeparatedByString:@","] : @[];
            MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
            p.vertexFunction = [library newFunctionWithName:@"corners"];
            if (outside.count != 0) { // WIDER=1: functions of another file, and constants
                MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
                const float by = 0.7f;
                const int times = 3;
                [values setConstantValue:&by type:MTLDataTypeFloat atIndex:0];
                [values setConstantValue:&times type:MTLDataTypeInt atIndex:1];
                p.fragmentFunction = [library newFunctionWithName:w[0] constantValues:values error:NULL];
                p.fragmentLinkedFunctions = [MTLLinkedFunctions linkedFunctions];
                p.fragmentLinkedFunctions.functions = outside;
            } else {
                p.fragmentFunction = [library newFunctionWithName:w[0]];
            }
            p.rasterSampleCount = (NSUInteger)samples;
            p.alphaToCoverageEnabled = [w[2] isEqualToString:@"alpha"];
            const BOOL tested = test != 0;
            if (tested) {
                p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
            }
            for (NSUInteger i = 0; i < targets.count; i++) {
                p.colorAttachments[i].pixelFormat = (MTLPixelFormat)formats[targets[i]].unsignedIntegerValue;
            }
            if (idle) {
                p.colorAttachments[targets.count].pixelFormat = MTLPixelFormatRGBA8Unorm;
            }
            p.colorAttachments[which].writeMask = (MTLColorWriteMask)mask;
            if (blend) {
                p.colorAttachments[0].blendingEnabled = YES;
                p.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
                p.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                if (factors.count == 6) {
                    p.colorAttachments[0].rgbBlendOperation = (MTLBlendOperation)factors[0].intValue;
                    p.colorAttachments[0].sourceRGBBlendFactor = (MTLBlendFactor)factors[1].intValue;
                    p.colorAttachments[0].destinationRGBBlendFactor = (MTLBlendFactor)factors[2].intValue;
                    p.colorAttachments[0].alphaBlendOperation = (MTLBlendOperation)factors[3].intValue;
                    p.colorAttachments[0].sourceAlphaBlendFactor = (MTLBlendFactor)factors[4].intValue;
                    p.colorAttachments[0].destinationAlphaBlendFactor = (MTLBlendFactor)factors[5].intValue;
                }
            }
            NSError *error = nil;
            id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:p error:&error];
            if (state == nil) {
                refused++;
                fprintf(stderr, "refused %s: %s\n", w[0].UTF8String, error.localizedDescription.UTF8String);
                continue;
            }
            // Noise first, by the processor; four samples get theirs by a pass that copies nothing: the clear colour, and then what the draws before left
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            NSMutableArray<id<MTLTexture>> *read = [NSMutableArray array];
            for (NSUInteger i = 0; i < targets.count; i++) {
                const MTLPixelFormat format = (MTLPixelFormat)formats[targets[i]].unsignedIntegerValue;
                const NSUInteger bytes = bytesOf(format);
                MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:W height:H mipmapped:NO];
                t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                id<MTLTexture> one = [device newTextureWithDescriptor:t];
                NSMutableData *noise = [NSMutableData dataWithLength:W * H * bytes];
                uint32_t seed = 12345 + (uint32_t)i;
                for (NSUInteger b = 0; b < noise.length; b++) {
                    seed = seed * 1664525 + 1013904223;
                    ((uint8_t *)noise.mutableBytes)[b] = (uint8_t)(seed >> 24) & (b % 2 != 0 ? 0x3f : 0xff); // (no NaN)
                }
                for (NSUInteger b = 0; format == MTLPixelFormatRG11B10Float && b < W * H; b++) {
                    ((uint32_t *)noise.mutableBytes)[b] &= 0x7fdffbff; // (nor here: a tile keeps one, but not which)
                }
                [one replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:noise.bytes bytesPerRow:W * bytes];
                [read addObject:one];
                MTLRenderPassColorAttachmentDescriptor *c = pass.colorAttachments[i];
                c.texture = one;
                c.loadAction = MTLLoadActionLoad;
                c.storeAction = MTLStoreActionStore;
                if (samples == 4) {
                    t.textureType = MTLTextureType2DMultisample;
                    t.sampleCount = 4;
                    t.storageMode = MTLStorageModePrivate;
                    c.texture = [device newTextureWithDescriptor:t];
                    c.resolveTexture = one;
                    c.storeAction = MTLStoreActionStoreAndMultisampleResolve;
                    c.clearColor = MTLClearColorMake(0.3, 0.6, 0.1, 0.8);
                }
            }
            if (idle) {
                MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
                t.usage = MTLTextureUsageRenderTarget;
                t.storageMode = MTLStorageModeMemoryless;
                t.textureType = samples == 4 ? MTLTextureType2DMultisample : MTLTextureType2D;
                t.sampleCount = (NSUInteger)samples;
                MTLRenderPassColorAttachmentDescriptor *c = pass.colorAttachments[targets.count];
                c.texture = [device newTextureWithDescriptor:t];
                c.loadAction = MTLLoadActionClear;
                c.storeAction = MTLStoreActionDontCare;
                c.clearColor = MTLClearColorMake(0.4, 0.2, 0.6, 1);
            }
            if (tested) {
                pass.depthAttachment.texture = pass.stencilAttachment.texture = samples == 4 ? depth4 : depth;
                pass.depthAttachment.clearDepth = 0.5;
                pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear;
            }
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            if (samples == 4) {
                for (NSUInteger i = 0; i < targets.count; i++) {
                    pass.colorAttachments[i].loadAction = MTLLoadActionClear;
                }
                [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
                for (NSUInteger i = 0; i < targets.count; i++) {
                    pass.colorAttachments[i].loadAction = MTLLoadActionLoad;
                }
            }
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
            [e setRenderPipelineState:state];
            if (tested) {
                MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
                z.depthCompareFunction = test == 1 ? MTLCompareFunctionLess : MTLCompareFunctionAlways; // (the draw is at 0.5, where nothing is less)
                z.depthWriteEnabled = YES;
                if (test == 2) {
                    z.frontFaceStencil = z.backFaceStencil = [MTLStencilDescriptor new];
                    z.frontFaceStencil.depthStencilPassOperation = z.backFaceStencil.depthStencilPassOperation = MTLStencilOperationIncrementClamp;
                }
                [e setDepthStencilState:[device newDepthStencilStateWithDescriptor:z]];
            }
            [e setFragmentTexture:sampled atIndex:0];
            [e setFragmentTexture:tall atIndex:1];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e setFragmentBytes:k length:sizeof(k) atIndex:1];
            [e setFragmentBytes:n length:sizeof(n) atIndex:2];
            const float left = shape == 1 ? -0.55f : shape == 2 ? 64 * 2.0f / W - 1 : -1, right = ends ? 0.3f : shape == 1 ? 0.9f : 1, top = shape == 3 ? 0.31f : 1, bottom = ends ? 0.12f : -1;
            const float corners[4][4] = {{left, top, 0, 0}, {left, bottom, 0, 1}, {right, top, 1, 0}, {right, bottom, 1, 1}};
            [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
            for (int i = 0; i < draws; i++) {
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            }
            [e endEncoding];
            [buffer commit];
            [buffer waitUntilCompleted];
            if (buffer.error != nil) {
                fprintf(stderr, "failed %s: %s\n", w[0].UTF8String, buffer.error.localizedDescription.UTF8String);
            }
            drawn++;
            for (NSUInteger i = 0; i < targets.count; i++) {
                const NSUInteger bytes = bytesOf(read[i].pixelFormat);
                char name[64] = "";
                snprintf(name, sizeof(name), "%s/%lu", w[0].UTF8String, (unsigned long)i);
                NSMutableData *pixels = [NSMutableData dataWithLength:W * H * bytes];
                [read[i] getBytes:pixels.mutableBytes bytesPerRow:W * bytes fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
                const uint32_t length = (uint32_t)pixels.length;
                [all appendBytes:name length:sizeof(name)];
                [all appendBytes:&length length:sizeof(length)];
                [all appendData:pixels];
            }
        }
        [all writeToFile:[folder stringByAppendingFormat:@"/%s.pictures", argv[2]] atomically:YES];
        printf("coversrandom: %s: %d drawn, %d refused\n", argv[2], drawn, refused);
    }
    return 0;
}
