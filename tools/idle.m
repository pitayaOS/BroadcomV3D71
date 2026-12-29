// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  idle.m
//
//  idle <functions, tools/idle.metal> <folder>: passes with colours that have no memory of their own, as Core Animation makes them: some draw nothing into them, some do, some read them. Each picture
//  goes into <folder>/<case>.raw. tools/idle.sh compares them and looks whether a colour was left out, which must be in the cases whose names begin with "out-" and in no other.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// Metal's private names: a pipeline of Metal 4 has in its descriptor that its colours go where the encoder's map says, and one of OpenGL how bits are put together
@interface MTLRenderPipelineDescriptor (Private)
@property (nonatomic, getter=isLogicOperationEnabled) BOOL logicOperationEnabled;
@property (nonatomic) NSUInteger logicOperation;
@property (nonatomic) NSInteger colorAttachmentMappingState;
@end

enum { kWidth = 200, kHeight = 150 };
typedef void (^Draws)(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *fragment, NSUInteger masked));

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 3 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            fprintf(stderr, "idle: %s\n", error.localizedDescription.UTF8String ?: "idle <functions> <folder>");
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> way = [device newBufferWithLength:4 options:MTLResourceStorageModeShared]; // 0 while a pass is encoded, 1 when it runs
        // others: the colours after the first; kinds: m no memory, s stored
        void (^run)(NSString *, NSString *, NSUInteger, BOOL, Draws) = ^(NSString *name, NSString *kinds, NSUInteger samples, BOOL loads, Draws draws) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            id<MTLTexture> into = [device newTextureWithDescriptor:d];
            NSMutableData *before = [NSMutableData dataWithLength:4 * kWidth * kHeight];
            for (NSUInteger i = 0; i < kWidth * kHeight; i++) {
                ((uint32_t *)before.mutableBytes)[i] = 0xff000000 | (uint32_t)(i * 2654435761u) >> 8;
            }
            [into replaceRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0 withBytes:before.bytes bytesPerRow:4 * kWidth];
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = into;
            pass.colorAttachments[0].loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0.25, 0.5, 0.75, 1);
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            if (samples > 1) {
                d.textureType = MTLTextureType2DMultisample;
                d.sampleCount = samples;
                d.storageMode = MTLStorageModeMemoryless;
                d.usage = MTLTextureUsageRenderTarget;
                pass.colorAttachments[0].resolveTexture = into;
                pass.colorAttachments[0].texture = [device newTextureWithDescriptor:d];
                pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            }
            d.usage = MTLTextureUsageRenderTarget;
            d.pixelFormat = MTLPixelFormatRGBA16Float;
            for (NSUInteger i = 0; i < kinds.length; i++) {
                const BOOL stored = [kinds characterAtIndex:i] == 's';
                d.storageMode = stored ? MTLStorageModePrivate : MTLStorageModeMemoryless;
                pass.colorAttachments[i + 1].texture = [device newTextureWithDescriptor:d];
                pass.colorAttachments[i + 1].loadAction = MTLLoadActionClear;
                pass.colorAttachments[i + 1].clearColor = MTLClearColorMake(0.25 * (double)i, 0.5, 1 - 0.25 * (double)i, 1); // each its own, so that it is seen which of them was read
                pass.colorAttachments[i + 1].storeAction = stored ? MTLStoreActionStore : MTLStoreActionDontCare;
            }
            const BOOL mapped = [name containsString:@"mapped"];
            pass.supportColorAttachmentMapping = mapped;
            *(uint32_t *)way.contents = 0;
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
            draws(e, ^id<MTLRenderPipelineState>(NSString *fragment, NSUInteger masked) {
                MTLRenderPipelineDescriptor *p = [[MTLRenderPipelineDescriptor alloc] init];
                p.vertexFunction = [library newFunctionWithName:@"corner"];
                p.fragmentFunction = [library newFunctionWithName:fragment];
                p.rasterSampleCount = samples;
                p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
                for (NSUInteger i = 1; i <= kinds.length; i++) {
                    p.colorAttachments[i].pixelFormat = MTLPixelFormatRGBA16Float;
                    p.colorAttachments[i].writeMask = masked >> i & 1 ? MTLColorWriteMaskNone : MTLColorWriteMaskAll;
                }
                if (mapped) {
                    p.colorAttachmentMappingState = 1;
                }
                if ([name containsString:@"logic"] && [fragment isEqualToString:@"plain"]) { // the program does it, and reads the first colour for that
                    p.logicOperationEnabled = YES;
                    p.logicOperation = 10; // exclusive or
                }
                NSError *why = nil;
                id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:p error:&why];
                if (state == nil) {
                    printf("%s: FAILED: %s\n", name.UTF8String, why.localizedDescription.UTF8String);
                }
                return state;
            });
            [e endEncoding];
            *(uint32_t *)way.contents = 1;
            [buffer commit];
            [buffer waitUntilCompleted];
            NSMutableData *after = [NSMutableData dataWithLength:4 * kWidth * kHeight];
            [into getBytes:after.mutableBytes bytesPerRow:4 * kWidth fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
            [after writeToFile:[NSString stringWithFormat:@"%s/%@.raw", argv[2], name] atomically:NO];
            printf("%s: %s\n", name.UTF8String, buffer.error == nil ? "drawn" : [@"FAILED: " stringByAppendingString:buffer.error.localizedDescription].UTF8String);
        };
        void (^box)(id<MTLRenderCommandEncoder>, id<MTLRenderPipelineState>, float, float, float, float) = ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, float l, float b, float r, float t) {
            const float at[4] = {l, b, r, t}, colour[4] = {1, 0.5f, 1, 1};
            [e setRenderPipelineState:state];
            [e setVertexBytes:at length:sizeof(at) atIndex:0];
            [e setFragmentBytes:colour length:sizeof(colour) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        };
        Draws one = ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -0.8f, -0.7f, 0.9f, 0.6f);
        };
        run(@"out-one", @"m", 1, NO, one);
        run(@"out-two", @"mm", 1, NO, one);
        run(@"out-loads", @"m", 1, YES, one);
        run(@"out-samples", @"m", 4, NO, one);
        run(@"out-unmasked", @"m", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // it could, and gives no colour for it
            box(e, state(@"plain", 0), -1, -1, 0.5f, 1);
            box(e, state(@"plain", 6), -0.25f, -0.5f, 1, 0.75f);
        });
        run(@"out-middle", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // the third is written, the second is not
            box(e, state(@"writesThird", 0), -1, -1, 0.5f, 0.5f);
            box(e, state(@"plain", 6), -0.5f, -0.5f, 1, 1);
        });
        run(@"out-second", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // what reads the third keeps it, and not the second
            box(e, state(@"writesThird", 0), -1, -1, 0.5f, 0.5f);
            box(e, state(@"readsThird", 0), -0.5f, -0.5f, 1, 1);
        });
        // As the glass is drawn: it reads the picture, and nothing else in the tile
        run(@"out-first-read", @"mm", 1, YES, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 0.5f, 0.5f);
            box(e, state(@"readsFirst", 6), -0.5f, -0.5f, 1, 1);
        });
        run(@"out-first-read-samples", @"m", 4, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 0.5f, 0.5f);
            box(e, state(@"readsFirst", 6), -0.5f, -0.5f, 1, 1);
        });
        run(@"out-logic", @"mm", 1, YES, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -0.75f, -0.75f, 0.75f, 0.5f);
        });
        run(@"out-first-late", @"mm", 1, YES, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 1, 0);
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"choosesFirst", 6), -0.5f, -0.5f, 0.5f, 0.5f);
        });
        run(@"out-third", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // a shadow: into the second, which the next one reads
            box(e, state(@"both", 4), -0.75f, -1, 0.75f, 1);
            box(e, state(@"reads", 6), -0.5f, -0.5f, 1, 0.5f);
        });
        // The second only its program for the 1 reads, which is there when the job runs. The third none can read
        run(@"out-third-late", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 1, 0);
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"chooses", 6), -0.5f, -0.5f, 0.5f, 0.5f);
        });
        run(@"out-second-late", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // gives the third in a way that only the job knows
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"choosesThird", 0), -1, -1, 0.5f, 0.5f);
            box(e, state(@"readsThird", 6), -0.5f, -0.5f, 1, 1);
        });
        // The function's second colour is the pass's third, and the other way round: what counts is the pass's
        void (^turn)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
            MTLLogicalToPhysicalColorAttachmentMap *map = [MTLLogicalToPhysicalColorAttachmentMap new];
            [map setPhysicalIndex:0 forLogicalIndex:0];
            [map setPhysicalIndex:2 forLogicalIndex:1];
            [map setPhysicalIndex:1 forLogicalIndex:2];
            [e setColorAttachmentMap:map];
        };
        run(@"out-mapped", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 1, 1);
            turn(e);
            box(e, state(@"reads", 6), -0.5f, -0.5f, 1, 0.5f);
        });
        run(@"out-mapped-late", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 6), -1, -1, 0.5f, 0.5f);
            turn(e);
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"chooses", 6), -0.5f, -0.5f, 0.5f, 0.75f);
        });
        // Colours that are read and that no draw gives: whether they stay goes by the reading program alone. Two of them, one beyond the third, and one of two by the buffer
        run(@"out-both-read", @"mmm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 14), -0.75f, -1, 0.75f, 1);
            box(e, state(@"readsBoth", 14), -0.5f, -0.5f, 1, 0.5f);
        });
        run(@"out-all-but-fifth", @"mmmm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"plain", 30), -0.75f, -1, 0.75f, 1);
            box(e, state(@"readsFifth", 30), -0.5f, -0.5f, 1, 0.5f);
        });
        run(@"out-rest-late", @"mmmm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // it reads the second now, and the third when it runs
            box(e, state(@"plain", 30), -1, -1, 1, 0);
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"choosesOne", 30), -0.5f, -0.5f, 0.5f, 0.5f);
        });
        run(@"out-tiles", @"mm", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // a function of tiles, which has two of them
            box(e, state(@"both", 4), -0.75f, -1, 0.75f, 0.9f);
            MTLTileRenderPipelineDescriptor *p = [[MTLTileRenderPipelineDescriptor alloc] init];
            p.tileFunction = [library newFunctionWithName:@"takesSecond"];
            p.threadgroupSizeMatchesTileSize = YES;
            p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            p.colorAttachments[1].pixelFormat = p.colorAttachments[2].pixelFormat = MTLPixelFormatRGBA16Float;
            [e setRenderPipelineState:[device newRenderPipelineStateWithTileDescriptor:p options:MTLPipelineOptionNone reflection:nil error:nil]];
            [e dispatchThreadsPerTile:MTLSizeMake(e.tileWidth, e.tileHeight, 1)];
        });
        run(@"stored", @"s", 1, NO, one);
        run(@"masked", @"m", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"both", 6), -0.8f, -0.7f, 0.9f, 0.6f);
        });
        run(@"read", @"m", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // only the clear colour is there
            box(e, state(@"plain", 6), -1, -1, 1, 0);
            box(e, state(@"reads", 6), -0.5f, -0.5f, 0.5f, 0.5f);
        });
        run(@"chosen-late", @"m", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) { // its program for the 0 reads no colour
            box(e, state(@"plain", 6), -1, -1, 1, 0);
            [e setFragmentBuffer:way offset:0 atIndex:1];
            box(e, state(@"chooses", 6), -0.5f, -0.5f, 0.5f, 0.5f);
        });
        run(@"written", @"m", 1, NO, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            box(e, state(@"both", 0), -0.75f, -1, 0.75f, 1);
            box(e, state(@"reads", 6), -0.5f, -0.5f, 1, 0.5f);
        });
        run(@"written-late", @"mm", 1, YES, ^(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> (^state)(NSString *, NSUInteger)) {
            for (int i = 0; i < 20; i++) {
                box(e, state(@"plain", 6), -1 + 0.05f * (float)i, -1, 0.05f * (float)i, 1);
            }
            box(e, state(@"both", 0), -0.75f, -0.9f, 0.75f, 0.9f);
            box(e, state(@"writesThird", 0), -0.9f, -0.2f, 0.9f, 0.3f);
            box(e, state(@"reads", 6), -0.5f, -0.5f, 1, 0.1f);
            box(e, state(@"readsThird", 6), -1, 0, 0.2f, 0.8f);
        });
    }
    return 0;
}
