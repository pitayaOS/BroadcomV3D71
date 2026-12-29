// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Shared.m
//  BroadcomV3D71MTLDriver
//
//  Textures that a program hands to another one (-newSharedTextureWithDescriptor:, and a MTLSharedTextureHandle that goes over XPC). Metal's handle holds a
//  surface: IOSurface brings its memory into the other program. So a texture's memory, laid out as any other's, is a surface here that has no picture of its
//  own, only bytes, and says in the properties that it was made with which texture it is, by the names that Apple's GPUs use for them (seen on macOS 27.2,
//  with IOSurfaceCopyAllValues). Metal finds the device by one of them.
//

#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Texture.h"

// (functions, for a category would have a method of the class's own protocol)

/// Metal's own, which is in no header
@interface MTLSharedTextureHandle (BroadcomV3D71Shared)
- (IOSurfaceRef)ioSurface;
@end

/// The numbers of a descriptor that make a texture, and what they may be: what another program sends is looked at before it is believed
static const struct {
    const char *name;
    NSUInteger least, most;
} kNumbers[] = {
    {"kMetalTexturePixelFormat", 1, 1024}, {"kMetalTextureType", 0, 16}, {"kMetalTextureWidth", 1, 1u << 28}, {"kMetalTextureHeight", 1, 1u << 14}, {"kMetalTextureDepth", 1, 1u << 11},
    {"kMetalTextureMipmapLevelCount", 1, 15}, {"kMetalTextureSampleCount", 1, 8}, {"kMetalTextureArrayLength", 1, 1u << 11}, {"kMetalTextureUsage", 0, 0xffff},
    {"kMetalTextureSwizzleKey", 0, UINT32_MAX},
};
enum { kFormat, kType, kWidth, kHeight, kDepth, kLevels, kSamples, kLayers, kUsage, kSwizzle, kCount };
_Static_assert(kCount == sizeof(kNumbers) / sizeof(kNumbers[0]), "a name for each");

static NSString *const kDeviceKey = @"kMetalRegistryID";

static NSDictionary *numbersOf(MTLTextureDescriptor *d, uint64_t device)
{
    uint32_t swizzle;
    const MTLTextureSwizzleChannels channels = d.swizzle;
    _Static_assert(sizeof(channels) == sizeof(swizzle), "four bytes");
    memcpy(&swizzle, &channels, sizeof(swizzle));
    const NSUInteger numbers[kCount] = {d.pixelFormat, d.textureType, d.width, d.height, d.depth, d.mipmapLevelCount, d.sampleCount, d.arrayLength, d.usage, swizzle};
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithObject:@(device) forKey:kDeviceKey];
    for (int i = 0; i < kCount; i++) {
        all[@(kNumbers[i].name)] = @(numbers[i]);
    }
    return all;
}

/// Nil, and `why`: these are not the numbers of a texture of this device
static MTLTextureDescriptor *descriptorOf(NSDictionary *all, uint64_t device, NSString **why)
{
    if (![all isKindOfClass:[NSDictionary class]] || ![all[kDeviceKey] isKindOfClass:[NSNumber class]]) {
        *why = @"it says of no device";
        return nil;
    }
    if ([all[kDeviceKey] unsignedLongLongValue] != device) {
        *why = @"it is another device's";
        return nil;
    }
    NSUInteger numbers[kCount];
    for (int i = 0; i < kCount; i++) {
        NSNumber *number = all[@(kNumbers[i].name)];
        numbers[i] = [number isKindOfClass:[NSNumber class]] ? number.unsignedIntegerValue : NSUIntegerMax;
        if (numbers[i] < kNumbers[i].least || numbers[i] > kNumbers[i].most) {
            *why = [NSString stringWithFormat:@"its %s is %@", kNumbers[i].name, number];
            return nil;
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = numbers[kType];
    d.pixelFormat = numbers[kFormat];
    d.width = numbers[kWidth];
    d.height = numbers[kHeight];
    d.depth = numbers[kDepth];
    d.mipmapLevelCount = numbers[kLevels];
    d.sampleCount = numbers[kSamples];
    d.arrayLength = numbers[kLayers];
    d.usage = numbers[kUsage];
    d.storageMode = MTLStorageModePrivate;
    const uint32_t swizzle = (uint32_t)numbers[kSwizzle];
    MTLTextureSwizzleChannels channels;
    memcpy(&channels, &swizzle, sizeof(swizzle));
    for (int i = 0; i < 4; i++) {
        if ((swizzle >> 8 * i & 0xff) > MTLTextureSwizzleAlpha) {
            *why = @"its swizzle is none";
            return nil;
        }
    }
    d.swizzle = channels;
    return d;
}

/// A private texture of any kind, as on Apple's GPUs, which give nil for any other storage. Its memory is a surface's.
id<MTLTexture> BroadcomV3D71NewShared(BroadcomV3D71Device *device, MTLTextureDescriptor *descriptor)
{
    if (descriptor.storageMode != MTLStorageModePrivate || descriptor.textureType == MTLTextureTypeTextureBuffer) {
        [device say:[NSString stringWithFormat:@"no texture for other programs of type %lu in storage mode %lu: only a private one can be handed over", (unsigned long)descriptor.textureType,
                                             (unsigned long)descriptor.storageMode]];
        return nil;
    }
    const NSUInteger bytes = [BroadcomV3D71Texture bytesForDescriptor:descriptor bytesPerRow:0];
    const NSUInteger page = NSPageSize(), whole = (bytes + page - 1) / page * page;
    NSMutableDictionary *properties = [numbersOf(descriptor, device.registryID) mutableCopy];
    [properties addEntriesFromDictionary:@{
        (id)kIOSurfaceAllocSize : @(whole), (id)kIOSurfaceName : @"Metal", // (and the processor does not cache it, as it does not a private texture of one program)
        (id)kIOSurfaceCacheMode : @(kIOSurfaceMapWriteCombineCache)}];
    IOSurfaceRef surface = bytes == 0 ? NULL : IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    // (a format that this device has not says so there)
    id<MTLTexture> texture = [[BroadcomV3D71Texture alloc] initWithDevice:device descriptor:descriptor shared:surface];
    if (surface != NULL) {
        CFRelease(surface);
    }
    return texture;
}

id<MTLTexture> BroadcomV3D71OpenShared(BroadcomV3D71Device *device, MTLSharedTextureHandle *handle)
{
    IOSurfaceRef surface = [handle respondsToSelector:@selector(ioSurface)] ? handle.ioSurface : NULL;
    NSString *why = @"it has no surface";
    NSDictionary *properties = surface == NULL ? nil : CFBridgingRelease(IOSurfaceCopyValue(surface, CFSTR("CreationProperties")));
    MTLTextureDescriptor *descriptor = surface == NULL ? nil : descriptorOf(properties, device.registryID, &why);
    if (descriptor == nil) {
        [device say:[NSString stringWithFormat:@"no texture of another program's handle: %@", why]];
        return nil;
    }
    return [[BroadcomV3D71Texture alloc] initWithDevice:device descriptor:descriptor shared:surface];
}
