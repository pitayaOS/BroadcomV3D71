// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  handed.m
//
//  handed [<rounds, 100>] [<passes that draw over each other, 60>]: a surface that one program draws and another reads, on the GPU, right after the commit.
//
//  Each round the first program clears a surface to a colour of the round's own, in many passes of which only the last has the right colour, commits, and tells the second by a pipe:
//    at once             right after the commit, as no program should
//    scheduled           after waitUntilScheduled, as Apple asks for
//    done                after waitUntilCompleted
//  The second copies the surface with its own GPU queue, waits for the end, and says whether every pixel had the last colour. Printed is in how many rounds not.
//  "handed: ok" when none was wrong after "scheduled" and "done"; what "at once" gives is only told: a Mac promises nothing there.
//
//   xcrun clang -fobjc-arc -framework Metal -framework Foundation -framework IOSurface -o handed tools/handed.m
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <spawn.h>
#import <unistd.h>

extern char **environ;
enum { kSide = 1024 };
struct Word { uint32_t surface, colour; };

static id<MTLTexture> textureOf(id<MTLDevice> device, IOSurfaceRef surface)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return [device newTextureWithDescriptor:d iosurface:surface plane:0];
}

static int reader(id<MTLDevice> device, int from, int to)
{
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLBuffer> into = [device newBufferWithLength:kSide * kSide * 4 + 64 options:MTLResourceStorageModeShared];
    IOSurfaceRef surface = NULL;
    id<MTLTexture> texture;
    struct Word word;
    while (read(from, &word, sizeof(word)) == sizeof(word)) {
        @autoreleasepool {
            if (surface == NULL) {
                surface = IOSurfaceLookup(word.surface);
                texture = surface != NULL ? textureOf(device, surface) : nil;
            }
            uint32_t wrong = UINT32_MAX;
            if (texture != nil) {
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
                [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kSide, kSide, 1)
                             toBuffer:into destinationOffset:0 destinationBytesPerRow:kSide * 4 destinationBytesPerImage:kSide * kSide * 4];
                [blit endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                wrong = commands.error != nil ? UINT32_MAX : 0;
                for (uint32_t k = 0; k < kSide * kSide && wrong != UINT32_MAX; k++) {
                    wrong += ((const uint32_t *)into.contents)[k] != word.colour;
                }
            }
            if (write(to, &wrong, sizeof(wrong)) != sizeof(wrong)) {
                return 1;
            }
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (argc == 2 && strcmp(argv[1], "reader") == 0) {
            return reader(device, 3, 4);
        }
        const unsigned rounds = argc > 1 ? (unsigned)atoi(argv[1]) : 100, passes = argc > 2 ? (unsigned)atoi(argv[2]) : 60;
        int there[2], back[2];
        if (device == nil || pipe(there) != 0 || pipe(back) != 0) {
            printf("handed: FAILED: no device or no pipe\n");
            return 1;
        }
        posix_spawn_file_actions_t files;
        posix_spawn_file_actions_init(&files);
        const int in = fcntl(there[0], F_DUPFD, 20), out = fcntl(back[1], F_DUPFD, 20); // not in each other's way
        posix_spawn_file_actions_adddup2(&files, in, 3);
        posix_spawn_file_actions_adddup2(&files, out, 4);
        for (int k = 5; k < 30; k++) {
            if (fcntl(k, F_GETFD) != -1) {
                posix_spawn_file_actions_addclose(&files, k);
            }
        }
        pid_t child;
        char *const arguments[] = {argv[0], "reader", NULL};
        if (posix_spawn(&child, argv[0], &files, NULL, arguments, environ) != 0) {
            printf("handed: FAILED: no second program\n");
            return 1;
        }
        close(there[0]); close(back[1]); close(in); close(out);
        // (global, as the second program looks it up by its number)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(kSide), (id)kIOSurfaceHeight : @(kSide), (id)kIOSurfaceBytesPerElement : @4,
            (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA'), (id)kIOSurfaceIsGlobal : @YES});
#pragma clang diagnostic pop
        id<MTLTexture> texture = textureOf(device, surface);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        static const char *const names[] = {"at once", "scheduled", "done"};
        printf("on %s, %u rounds of %u passes\n", device.name.UTF8String, rounds, passes);
        bool right = true;
        uint32_t colour = 0;
        for (int way = 0; way < 3; way++) {
            unsigned early = 0, broken = 0;
            double commit = 0, whole = 0;
            for (unsigned round = 0; round < rounds; round++) {
                @autoreleasepool {
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    for (unsigned pass = 0; pass < passes; pass++) {
                        colour++;
                        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                        d.colorAttachments[0].texture = texture;
                        d.colorAttachments[0].loadAction = MTLLoadActionClear;
                        d.colorAttachments[0].storeAction = MTLStoreActionStore;
                        d.colorAttachments[0].clearColor = MTLClearColorMake((colour >> 16 & 255) / 255.0, (colour >> 8 & 255) / 255.0, (colour & 255) / 255.0, 1);
                        [[commands renderCommandEncoderWithDescriptor:d] endEncoding];
                    }
                    const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    [commands commit];
                    commit += (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6;
                    if (way == 1) {
                        [commands waitUntilScheduled];
                    } else if (way == 2) {
                        [commands waitUntilCompleted];
                    }
                    const struct Word word = {IOSurfaceGetID(surface), 0xff000000 | (colour & 0xffffff)};
                    uint32_t wrong = UINT32_MAX;
                    if (write(there[1], &word, sizeof(word)) != sizeof(word) || read(back[0], &wrong, sizeof(wrong)) != sizeof(wrong)) {
                        printf("handed: FAILED: the second program has gone\n");
                        return 1;
                    }
                    [commands waitUntilCompleted];
                    whole += (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6;
                    broken += wrong == UINT32_MAX || commands.error != nil;
                    early += wrong != UINT32_MAX && wrong != 0;
                }
            }
            printf("%-10s commit %8.3f ms, until all is done %8.3f ms; read too early in %u rounds, failed in %u\n", names[way], commit / rounds, whole / rounds, early, broken);
            right = right && broken == 0 && (way == 0 || early == 0);
        }
        printf(right ? "handed: ok\n" : "handed: FAILED\n");
        return !right;
    }
}
