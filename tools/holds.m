// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  holds.m
//
//  holds <functions> <folder>: pictures of which somebody asks what a texture holds (BroadcomV3D71Told.h, "holds="). The textures have a shape as glass has it: rows of like pixels along its straight sides, in which
//  the sign of a nought turns in the middle, and other pixels at the ends. The processor, a pass or a kernel has put the numbers there. What was put there, and what is to be told of each picture, is written
//  into the folder; tools/holds.py compares it with what the driver said, and with its files. The request goes into the file that V3DPICTURE names.
//  holds <functions> <folder> late: a request that no picture answers, for a minute.
//  holds <functions> <folder> old: a texture that has other numbers since its copy was made, and whose draw is covered by a later one, so that the copy is not made anew (V3DSTRAIGHT=0 V3DHIDDEN=2 V3DCOVERED=2).
//  Only then the copy is another than the texture when its picture is told: that has the former numbers, and says so; and the next picture, in which the draw is seen, has the new ones.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gColour, gColourOfFloats, gGlass, gIcon, gPuts, gCovers;
static id<MTLComputePipelineState> gWrites;
static id<MTLTexture> gScreen, gBehind;
static FILE *gNotes;
static NSString *gFolder;
static int gTold;

static void stop(NSString *why)
{
    printf("holds: FAILED: WRONG: %s\n", why.UTF8String);
    exit(1);
}

static id<MTLTexture> textureOf(MTLPixelFormat format, NSUInteger width, NSUInteger height, uint32_t surface)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | (surface == 0 ? MTLTextureUsageShaderWrite : 0);
    d.storageMode = MTLStorageModeShared;
    const NSUInteger bytes = format == MTLPixelFormatRGBA16Float ? 8 : 4;
    IOSurfaceRef of = surface == 0 ? NULL : IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @(bytes),
        (id)kIOSurfaceBytesPerRow : @((width * bytes + 63) / 64 * 64), (id)kIOSurfacePixelFormat : @(surface)});
    id<MTLTexture> const t = of != NULL ? [gDevice newTextureWithDescriptor:d iosurface:of plane:0] : [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        stop([NSString stringWithFormat:@"no texture of format %lu", (unsigned long)format]);
    }
    return t;
}

/// Numbers of a shape, `count` for a pixel, of `size` bytes: rows alike from `from` to `until` but for the ends. `odd`: 1: one number in the middle of a row is one step more; 2: the last row, in which there is
/// nothing else, has one number
static NSData *shape(NSUInteger width, NSUInteger height, NSUInteger size, NSUInteger count, NSUInteger from, NSUInteger until, int odd)
{
    NSMutableData *const data = [NSMutableData dataWithLength:width * height * size * count];
    const uint16_t alone = 0x3800;
    if (odd == 2) {
        memcpy((uint8_t *)data.mutableBytes + ((height - 1) * width + (from + until) / 3) * count * size, &alone, sizeof(alone)); // (of halves)
    }
    for (NSUInteger y = 0; y < height; y++) {
        const NSUInteger edge = MIN(y, height - 1 - y);
        for (NSUInteger x = 0; x < width && edge >= height / 8; x++) { // (nothing above and below it)
            const NSUInteger beside = x < from ? from - x : x > until ? x - until : 0;
            // how far it is from the rim, two noughts of a direction, and how much there is of it
            uint16_t numbers[4] = {(uint16_t)(0x3800 + edge * 3 + beside % 64), x < width / 2 ? 0x8000 : 0, (uint16_t)(y < height / 2 ? 0xbc00 : 0x3c00), (uint16_t)(0x3c00 - beside % 32)};
            if (odd == 1 && y == height / 2 && x == (from + until) / 3) {
                numbers[0]++;
            }
            for (NSUInteger k = 0; k < count; k++) {
                const float whole = (float)*(__fp16 *)&numbers[k];
                memcpy((uint8_t *)data.mutableBytes + ((y * width + x) * count + k) * size, size == 2 ? (const void *)&numbers[k] : (const void *)&whole, size);
            }
        }
    }
    return data;
}

static id<MTLRenderCommandEncoder> passInto(id<MTLCommandBuffer> b, id<MTLTexture> into)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = MTLLoadActionLoad;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    return [b renderCommandEncoderWithDescriptor:p];
}

static void draws(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, id<MTLTexture> texture)
{
    [e setRenderPipelineState:state];
    if (state == gGlass) {
        [e setFragmentTexture:gBehind atIndex:3];
        [e setFragmentTexture:texture atIndex:4];
    } else if (texture != nil) {
        [e setFragmentTexture:texture atIndex:0];
    }
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

static void done(id<MTLCommandBuffer> b)
{
    [b commit];
    [b waitUntilCompleted];
    if (b.error != nil) {
        stop(b.error.localizedDescription);
    }
}

enum How { kProcessor, kPass, kKernel };
static void fills(id<MTLTexture> t, NSData *numbers, NSUInteger pixel, enum How how)
{
    uint32_t width = (uint32_t)t.width;
    if (how == kProcessor) {
        [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 withBytes:numbers.bytes bytesPerRow:t.width * pixel];
        return;
    }
    id<MTLBuffer> const from = [gDevice newBufferWithBytes:numbers.bytes length:numbers.length options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> const b = [gQueue commandBuffer];
    if (how == kPass) {
        id<MTLRenderCommandEncoder> const e = passInto(b, t);
        [e setFragmentBuffer:from offset:0 atIndex:0];
        [e setFragmentBytes:&width length:sizeof(width) atIndex:1];
        draws(e, gPuts, nil);
        [e endEncoding];
    } else {
        id<MTLComputeCommandEncoder> const e = [b computeCommandEncoder];
        [e setComputePipelineState:gWrites];
        [e setTexture:t atIndex:0];
        [e setBuffer:from offset:0 atIndex:0];
        [e setBytes:&width length:sizeof(width) atIndex:1];
        [e dispatchThreads:MTLSizeMake(t.width, t.height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
        [e endEncoding];
    }
    done(b);
}

/// A picture: a pass into the screen that shows these by the glass, others by another function, and one that a pass of the same picture has drawn
static void picture(NSArray<id<MTLTexture>> *glass, NSArray<id<MTLTexture>> *icons, id<MTLTexture> drawn)
{
    @autoreleasepool {
        id<MTLCommandBuffer> const b = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = nil;
        if (drawn != nil) {
            e = passInto(b, drawn);
            draws(e, gColourOfFloats, nil);
            [e endEncoding];
        }
        e = passInto(b, gScreen);
        draws(e, gColour, nil);
        for (id<MTLTexture> t in icons) {
            draws(e, gIcon, t);
        }
        for (id<MTLTexture> t in drawn != nil ? [glass arrayByAddingObject:drawn] : glass) {
            draws(e, gGlass, t);
        }
        [e endEncoding];
        done(b);
    }
}

static void asks(const char *text)
{
    [@(text) writeToFile:@(getenv("V3DPICTURE")) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    done([gQueue commandBuffer]); // (it is looked for after each command buffer)
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        gFolder = argc >= 3 ? @(argv[2]) : @".";
        gNotes = argc >= 3 ? fopen([gFolder stringByAppendingPathComponent:@"notes"].fileSystemRepresentation, "w") : NULL;
        NSError *error = nil;
        id<MTLLibrary> const library = argc >= 3 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil || gNotes == NULL || getenv("V3DPICTURE") == NULL) {
            stop(@"holds <functions> <folder>, and V3DPICTURE names a file");
        }
        id<MTLRenderPipelineState> (^const with)(NSString *, MTLPixelFormat) = ^(NSString *name, MTLPixelFormat format) {
            MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
            p.vertexFunction = [library newFunctionWithName:@"corner"];
            p.fragmentFunction = [library newFunctionWithName:name];
            p.colorAttachments[0].pixelFormat = format;
            return [gDevice newRenderPipelineStateWithDescriptor:p error:NULL];
        };
        gColour = with(@"colour", MTLPixelFormatBGRA8Unorm), gGlass = with(@"glass_shows", MTLPixelFormatBGRA8Unorm), gIcon = with(@"icon_shows", MTLPixelFormatBGRA8Unorm);
        gPuts = with(@"puts", MTLPixelFormatRGBA16Float);
        gWrites = [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:@"writes"] error:&error];
        gScreen = textureOf(MTLPixelFormatBGRA8Unorm, 512, 384, 'BGRA');
        gBehind = textureOf(MTLPixelFormatBGRA8Unorm, 64, 64, 0);
        gColourOfFloats = with(@"colour", MTLPixelFormatRGBA16Float);
        MTLRenderPipelineDescriptor *const covers = [MTLRenderPipelineDescriptor new];
        covers.vertexFunction = [library newFunctionWithName:@"corners"];
        covers.fragmentFunction = [library newFunctionWithName:@"colour"];
        covers.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        gCovers = [gDevice newRenderPipelineStateWithDescriptor:covers error:NULL];
        NSData *const some = shape(80, 40, 2, 4, 20, 60, 0);
        id<MTLTexture> const icon = textureOf(MTLPixelFormatRGBA16Float, 80, 40, 0), window = textureOf(MTLPixelFormatRGBA16Float, 80, 40, 'RGhA'), drawn = textureOf(MTLPixelFormatRGBA16Float, 80, 40, 0);
        fills(icon, some, 8, kProcessor);
        fills(window, some, 8, kProcessor);
        fills(drawn, some, 8, kProcessor);
        if (argc == 4 && strcmp(argv[3], "old") == 0) {
            NSData *const both[2] = {shape(640, 90, 2, 4, 60, 500, 0), shape(640, 90, 2, 4, 100, 600, 1)};
            id<MTLTexture> const t = textureOf(MTLPixelFormatRGBA16Float, 640, 90, 0);
            for (int k = 0; k < 2; k++) {
                NSString *const file = [gFolder stringByAppendingPathComponent:[NSString stringWithFormat:@"put-%d", k]];
                [both[k] writeToFile:file atomically:NO];
                fprintf(gNotes, "%d %s 640 90 115 %s\n", k + 1, k == 0 ? "old" : "holds", file.UTF8String);
            }
            fills(t, both[0], 8, kProcessor);
            picture(@[t], @[], nil);
            fills(t, both[1], 8, kProcessor);
            asks("1 1 holds=glass");
            id<MTLCommandBuffer> const b = [gQueue commandBuffer];
            id<MTLRenderCommandEncoder> const e = passInto(b, gScreen);
            draws(e, gGlass, t);
            const float corners[4][4] = {{-1, 1, 0, 0}, {1, 1, 1, 0}, {-1, -1, 0, 1}, {1, -1, 1, 1}};
            [e setRenderPipelineState:gCovers];
            [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            [e endEncoding];
            done(b);
            asks("1 1 holds=glass");
            picture(@[t], @[], nil);
            gTold = 2;
        } else if (argc == 4) {
            asks("1 1 holds=glass");
            picture(@[window], @[icon], drawn);
            sleep(61);
            done([gQueue commandBuffer]);
            asks("1 1 holds=glass"); // and it is as if nobody had asked
            picture(@[icon], @[], nil);
            NSString *const file = [gFolder stringByAppendingPathComponent:@"put"];
            [some writeToFile:file atomically:NO];
            fprintf(gNotes, "%d holds 80 40 115 %s\n", ++gTold, file.UTF8String);
        }
        // The Dock's size first, as each of the three puts it there; then odd sizes and other formats, one of them with a pixel that breaks the run
        const struct { MTLPixelFormat format; NSUInteger width, height, size, count, from, until; int odd; enum How how; } all[] = {
            {MTLPixelFormatRGBA16Float, 3776, 320, 2, 4, 190, 3587, 0, kPass}, {MTLPixelFormatRGBA16Float, 3776, 320, 2, 4, 190, 3587, 1, kKernel}, {MTLPixelFormatRGBA16Float, 301, 57, 2, 4, 40, 259, 0, kProcessor},
            {MTLPixelFormatRGBA16Float, 301, 57, 2, 4, 40, 259, 2, kPass}, {MTLPixelFormatRGBA16Float, 640, 90, 2, 4, 0, 639, 0, kKernel}, {MTLPixelFormatRG16Float, 333, 64, 2, 2, 50, 300, 1, kProcessor},
            {MTLPixelFormatR16Float, 500, 33, 2, 1, 9, 480, 0, kProcessor}, {MTLPixelFormatRGBA32Float, 200, 70, 4, 4, 30, 170, 1, kProcessor}, {MTLPixelFormatR32Float, 129, 48, 4, 1, 1, 126, 0, kProcessor},
        };
        for (size_t k = 0; argc == 3 && k < sizeof(all) / sizeof(all[0]); k++) {
            @autoreleasepool {
                NSData *const numbers = shape(all[k].width, all[k].height, all[k].size, all[k].count, all[k].from, all[k].until, all[k].odd);
                NSString *const file = [gFolder stringByAppendingPathComponent:[NSString stringWithFormat:@"put-%zu", k]];
                [numbers writeToFile:file atomically:NO];
                id<MTLTexture> const t = textureOf(all[k].format, all[k].width, all[k].height, 0);
                fills(t, numbers, all[k].size * all[k].count, all[k].how);
                picture(@[t], @[], nil); // (as a rule its copy is there already, from the picture before)
                const BOOL bySize = k % 3 == 1;
                asks(bySize ? [NSString stringWithFormat:@"2 1 holds=%lux%lu", (unsigned long)t.width, (unsigned long)t.height].UTF8String : k % 3 == 0 ? "2 1 holds=glass" : "2 1 jobs holds=glass_sh");
                picture(@[], @[icon], nil); // which reads nothing that is asked for: it is not told
                picture(@[window], @[], drawn); // nor is this, of which nothing may be told
                gTold++;
                fprintf(gNotes, "%d holds %lu %lu %lu %s\n", gTold, (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat, file.UTF8String);
                if (bySize) {
                    picture(@[window], @[icon, t], nil); // whoever reads it
                } else {
                    picture(@[t, window, t], @[icon], drawn);
                    fprintf(gNotes, "%d not it is a surface\n%d not a pass of this picture draws into it\n", gTold, gTold);
                }
                picture(@[t], @[], nil); // the second of the two that were asked for: told as ever
                fprintf(gNotes, "%d nothing\n", ++gTold);
                picture(@[t], @[], nil); // and nobody asks any more
            }
        }
        // as before: "jobs" alone, and nothing behind the numbers
        for (int k = 0; argc == 3 && k < 2; k++) {
            asks(k == 0 ? "1 1 jobs" : "1 1");
            picture(@[window], @[icon], nil);
            fprintf(gNotes, "%d nothing\n", ++gTold);
        }
        fclose(gNotes);
        for (int k = 0; k < 600; k++) { // until the last one's lines are out: they go slowly, on a thread beside
            usleep(50000);
            NSString *const log = [NSString stringWithContentsOfFile:[gFolder stringByAppendingPathComponent:@"log"] encoding:NSUTF8StringEncoding error:NULL];
            if ([log rangeOfString:@" END" options:NSBackwardsSearch].location != NSNotFound && [log componentsSeparatedByString:@" END\n"].count > (NSUInteger)gTold) {
                break;
            }
        }
        return 0;
    }
}
