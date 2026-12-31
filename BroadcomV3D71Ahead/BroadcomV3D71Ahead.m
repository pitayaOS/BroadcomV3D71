// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Ahead.m
//  BroadcomV3D71
//
//  Compiles ahead what macOS has no time to wait for. launchd starts it once in each start of macOS, as root: what a process of root's compiles is kept where every user's processes find it
//  (struct Shared in BroadcomV3D71Compiler.m).
//
//  Setup Assistant ends with a text that is drawn by a large function. Compiling it takes a Pi some seconds for each of its two programs, and the text's own time runs meanwhile. If that is over
//  before the first picture is out, Setup Assistant takes the end of the text for its end twice, and crashes.
//
//  Nothing of macOS's is in here: the functions are taken from the library where they are, and Metal, the plug-in and its compiler do the rest, as for any program that draws. So what this draws has
//  to ask for the same programs: the same functions, formats, and numbers in the buffers that the function's branches go by. A macOS that has them elsewhere, or not at all, is no error.
//
//  BroadcomV3D71Ahead    exit 0: all is there, or there is nothing to do; 1: something that is there does not draw, or this program does not lie safely
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/stat.h>

static void say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *format, ...)
{
    va_list list;
    va_start(list, format);
    NSString *const text = [[NSString alloc] initWithFormat:format arguments:list];
    va_end(list);
    NSLog(@"%@", text);
}

/// The text at the end of Setup Assistant: nothing of it is to be seen, as all its corners lie in one place
static BOOL drawsText(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    NSString *const path = @"/System/Library/PrivateFrameworks/SetupAssistantSupportUI.framework/Versions/A/Resources/default.metallib";
    id<MTLLibrary> const library = [NSFileManager.defaultManager fileExistsAtPath:path] ? [device newLibraryWithURL:[NSURL fileURLWithPath:path] error:NULL] : nil;
    MTLFunctionConstantValues *const values = [MTLFunctionConstantValues new];
    const BOOL yes = YES;
    [values setConstantValue:&yes type:MTLDataTypeBool withName:@"renderAntialiased"];
    NSError *error = nil;
    id<MTLFunction> const vertex = [library newFunctionWithName:@"textVertex"], fragment = [library newFunctionWithName:@"textFragment" constantValues:values error:&error];
    if (vertex == nil || fragment == nil) {
        say(@"this macOS does not have the text that ends its setup in the place that is known here");
        return YES;
    }
    MTLRenderPipelineDescriptor *const asks = [MTLRenderPipelineDescriptor new];
    asks.vertexFunction = vertex;
    asks.fragmentFunction = fragment;
    asks.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
    id<MTLRenderPipelineState> const pipeline = [device newRenderPipelineStateWithDescriptor:asks error:&error];
    if (pipeline == nil) {
        say(@"the text that ends macOS's setup: %@", error.localizedDescription);
        return NO;
    }
    enum { kBytes = 64 << 10, kSide = 16 };
    MTLTextureDescriptor *const is = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:kSide height:kSide mipmapped:NO];
    is.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    is.storageMode = MTLStorageModePrivate;
    id<MTLTexture> const target = [device newTextureWithDescriptor:is], first = [device newTextureWithDescriptor:is];
    is.pixelFormat = MTLPixelFormatRGBA16Unorm; // (a program goes by the kinds of its textures, too, and the text reads one of each)
    id<MTLTexture> const second = [device newTextureWithDescriptor:is];
    id<MTLBuffer> const zeros = [device newBufferWithLength:kBytes options:MTLResourceStorageModeShared]; // the number that the function's branches go by is 0 for this text
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> const buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:pipeline];
    for (NSUInteger i = 0; i < 8; i++) {
        [encoder setVertexBuffer:zeros offset:0 atIndex:i];
        [encoder setFragmentBuffer:zeros offset:0 atIndex:i];
    }
    [encoder setFragmentTexture:first atIndex:0];
    [encoder setFragmentTexture:second atIndex:1];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        say(@"the text that ends macOS's setup: %@", buffer.error.localizedDescription);
        return NO;
    }
    return YES;
}

/// The plug-in writes its files behind the program's back, by a thread of low rank, and what is not written when this process ends is not there for anybody. NO: this plug-in does not say
static BOOL waitsForFiles(void)
{
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *const name = _dyld_get_image_name(i);
        if (name != NULL && strstr(name, "/BroadcomV3D71MTLDriver") != NULL) {
            void *const image = dlopen(name, RTLD_NOLOAD | RTLD_LAZY);
            void (*const written)(void) = image != NULL ? (void (*)(void))dlsym(image, "BroadcomV3D71AllIsWritten") : NULL;
            if (written != NULL) {
                written();
                return YES;
            }
        }
    }
    return NO;
}

/// As root this runs whatever lies in its place. So its file and the folders above it have to be root's, and nobody else may write them: else somebody else's program could run here the next time
static BOOL liesSafely(void)
{
    char said[PATH_MAX], path[PATH_MAX];
    uint32_t size = sizeof(said);
    if (_NSGetExecutablePath(said, &size) != 0 || realpath(said, path) == NULL) {
        return NO;
    }
    for (;;) {
        struct stat is;
        // (the mode of a folder that only a user's own files can be taken out of, as /tmp's, is not enough: this file is not to be put there)
        if (lstat(path, &is) != 0 || is.st_uid != 0 || (is.st_mode & (S_IWGRP | S_IWOTH)) != 0) {
            say(@"nothing is done: %s has to be root's, and nobody else may write it", path);
            return NO;
        }
        char *const slash = strrchr(path, '/');
        if (slash == path) {
            return YES;
        }
        *slash = 0;
    }
}

int main(void)
{
    @autoreleasepool {
        if (geteuid() == 0 && !liesSafely()) {
            return 1;
        }
        id<MTLDevice> const device = MTLCreateSystemDefaultDevice();
        if (![NSStringFromClass([device class]) hasPrefix:@"BroadcomV3D71"]) {
            say(@"nothing to do: this machine's Metal is not that of a V3D 7.1");
            return 0;
        }
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const BOOL drew = drawsText(device, [device newCommandQueue]);
        if (!waitsForFiles()) {
            say(@"the plug-in does not say when its files are written: this waits half a minute");
            sleep(30);
        }
        say(@"%@ after %.1f s", drew ? @"all is compiled" : @"not all is compiled", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9);
        return drew ? 0 : 1;
    }
}
