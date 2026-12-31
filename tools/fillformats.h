// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/fillformats.m and tools/fillonpi.m: the pixel formats that a texture of a surface may have, surfaces of all shapes, what is written into them, and how the driver is asked for its counts
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

/// `bytes`: of a pixel in the surface's lines. `converted`: of a pixel in the copy for sampling where the processor makes other pixels for it than the surface has, so that the copy stays with it; 0: the copy has the
/// surface's own, and the GPU can make it
struct SurfaceFormat {
    uint16_t number;
    uint8_t bytes, converted;
    const char *name;
};
static const struct SurfaceFormat kSurfaceFormats[] = {
    {1, 1, 0, "A8Unorm"}, {10, 1, 0, "R8Unorm"}, {11, 1, 0, "R8Unorm_sRGB"}, {12, 1, 0, "R8Snorm"}, {13, 1, 0, "R8Uint"}, {14, 1, 0, "R8Sint"},
    {20, 2, 0, "R16Unorm"}, {22, 2, 0, "R16Snorm"}, {23, 2, 0, "R16Uint"}, {24, 2, 0, "R16Sint"}, {25, 2, 0, "R16Float"},
    {30, 2, 0, "RG8Unorm"}, {31, 2, 0, "RG8Unorm_sRGB"}, {32, 2, 0, "RG8Snorm"}, {33, 2, 0, "RG8Uint"}, {34, 2, 0, "RG8Sint"},
    {40, 2, 0, "B5G6R5Unorm"}, {41, 2, 0, "A1BGR5Unorm"}, {42, 2, 0, "ABGR4Unorm"}, {43, 2, 0, "BGR5A1Unorm"},
    {53, 4, 0, "R32Uint"}, {54, 4, 0, "R32Sint"}, {55, 4, 0, "R32Float"}, {60, 4, 0, "RG16Unorm"}, {62, 4, 0, "RG16Snorm"}, {63, 4, 0, "RG16Uint"}, {64, 4, 0, "RG16Sint"}, {65, 4, 0, "RG16Float"},
    {70, 4, 0, "RGBA8Unorm"}, {71, 4, 0, "RGBA8Unorm_sRGB"}, {72, 4, 0, "RGBA8Snorm"}, {73, 4, 0, "RGBA8Uint"}, {74, 4, 0, "RGBA8Sint"}, {80, 4, 0, "BGRA8Unorm"}, {81, 4, 0, "BGRA8Unorm_sRGB"},
    {90, 4, 0, "RGB10A2Unorm"}, {91, 4, 0, "RGB10A2Uint"}, {92, 4, 0, "RG11B10Float"}, {93, 4, 0, "RGB9E5Float"}, {94, 4, 0, "BGR10A2Unorm"},
    {103, 8, 0, "RG32Uint"}, {104, 8, 0, "RG32Sint"}, {105, 8, 0, "RG32Float"}, {110, 8, 0, "RGBA16Unorm"}, {112, 8, 0, "RGBA16Snorm"}, {113, 8, 0, "RGBA16Uint"}, {114, 8, 0, "RGBA16Sint"}, {115, 8, 0, "RGBA16Float"},
    {123, 16, 0, "RGBA32Uint"}, {124, 16, 0, "RGBA32Sint"}, {125, 16, 0, "RGBA32Float"},
    // without an alpha: these numbers are in no header
    {300, 4, 0, "RGBX8Unorm"}, {301, 4, 0, "RGBX8Unorm_sRGB"}, {302, 4, 0, "RGBX8Snorm"}, {303, 4, 0, "RGBX8Uint"}, {304, 4, 0, "RGBX8Sint"},
    {313, 8, 0, "RGBX16Uint"}, {314, 8, 0, "RGBX16Sint"}, {315, 8, 0, "RGBX16Float"}, {323, 16, 0, "RGBX32Uint"}, {324, 16, 0, "RGBX32Sint"}, {325, 16, 0, "RGBX32Float"},
    // two pixels in four bytes
    {240, 2, 4, "GBGR422"}, {241, 2, 4, "BGRG422"},
    // films, whole: the bytes are the brightness', and the colours are in a second plane (in no header either)
    {540, 1, 4, "YCBCR8_420_2P"}, {541, 1, 4, "YCBCR8_422_2P"}, {542, 1, 4, "YCBCR8_444_2P"}, {543, 2, 4, "YCBCR10_420_2P"}, {544, 2, 4, "YCBCR10_422_2P"}, {545, 2, 4, "YCBCR10_444_2P"},
    // wide colours in ten bits, the first two with the alpha in a plane of its own (in no header)
    {550, 4, 8, "RGB10A8_2P_XR10"}, {551, 4, 8, "RGB10A8_2P_XR10_sRGB"}, {552, 8, 8, "BGRA10_XR"}, {553, 8, 8, "BGRA10_XR_sRGB"}, {554, 4, 8, "BGR10_XR"}, {555, 4, 8, "BGR10_XR_sRGB"},
};
enum { kSurfaceFormatCount = sizeof(kSurfaceFormats) / sizeof(kSurfaceFormats[0]) };

/// NULL: it is none that a texture of a surface is known to have
__attribute__((unused)) static const struct SurfaceFormat *surfaceFormat(NSUInteger number)
{
    for (size_t i = 0; i < kSurfaceFormatCount; i++) {
        if (kSurfaceFormats[i].number == number) {
            return &kSurfaceFormats[i];
        }
    }
    return NULL;
}

/// Whether a header of Metal's has the number
__attribute__((unused)) static BOOL isInHeader(NSUInteger number)
{
    return (number < 300 || number > 325) && (number < 540 || number > 551);
}

/// Whether Metal has a pixel format of this number. It ends a program that gives a texture's descriptor another one, by the lowest of the flags in what this function of its own says (macOS 27:
/// MTLDebugValidateMTLPixelFormat). Without the function: those that a header has
__attribute__((unused)) static BOOL isFormat(NSUInteger number)
{
    struct Info { const void *name; uint64_t flags, others[30]; }; // (it writes seven words)
    static struct Info (*tell)(NSUInteger);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tell = (struct Info (*)(NSUInteger))dlsym(RTLD_DEFAULT, "MTLPixelFormatGetInfo");
    });
    return tell != NULL ? (tell(number).flags & 1) != 0 : surfaceFormat(number) != NULL && isInHeader(number);
}

/// Random bits, and in each third word something that a conversion would change: floats and halves that are no numbers, quiet and not, infinite, tiny, zero with a sign; all bits, none, and what a sign or a clamp changes
__attribute__((unused)) static void fill(uint8_t *to, NSUInteger bytes)
{
    static uint64_t random = 88172645463325252ull;
    static const uint32_t odd[] = {0x7f800001, 0xffc00000, 0x7fbfffff, 0xff800000, 0x80000000, 0x00000001, 0x7c017c01, 0xfe01fdff, 0xfc007c00, 0x80008000, 0x00010001, 0xffffffff, 0, 0x7fffffff, 0x80808080, 0x7f7f7f7f, 0x807f7f80};
    for (NSUInteger i = 0; i < bytes; i += 4) {
        random ^= random << 13;
        random ^= random >> 7;
        random ^= random << 17;
        const uint32_t word = (random >> 40) % 3 == 0 ? odd[(random >> 8) % (sizeof(odd) / sizeof(odd[0]))] : (uint32_t)random;
        memcpy(to + i, &word, MIN(bytes - i, (NSUInteger)4));
    }
}

__attribute__((unused)) static IOSurfaceRef surfaceOf(NSUInteger width, NSUInteger height, uint32_t bytes, NSUInteger row) CF_RETURNS_RETAINED
{
    return IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfaceBytesPerElement: @(bytes), (id)kIOSurfaceBytesPerRow: @(row),
                                                       (id)kIOSurfaceAllocSize: @(row * height), (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
}

/// Two planes, one behind the other, with room behind the lines of `more` and `more2` pixels; the second begins at a multiple of `place` that is none of twice as much
__attribute__((unused)) static IOSurfaceRef planesOf(uint32_t kind, NSUInteger width, NSUInteger height, uint32_t bytes, NSUInteger more, NSUInteger width2, NSUInteger height2, uint32_t bytes2, NSUInteger more2,
                                                     NSUInteger place) CF_RETURNS_RETAINED
{
    const NSUInteger row = (width + more) * bytes, row2 = (width2 + more2) * bytes2, at = ((row * height + place - 1) / place | 1) * place;
    NSDictionary *const one = @{(id)kIOSurfacePlaneWidth: @(width), (id)kIOSurfacePlaneHeight: @(height), (id)kIOSurfacePlaneBytesPerElement: @(bytes), (id)kIOSurfacePlaneBytesPerRow: @(row),
                                (id)kIOSurfacePlaneOffset: @0, (id)kIOSurfacePlaneSize: @(row * height)};
    NSDictionary *const two = @{(id)kIOSurfacePlaneWidth: @(width2), (id)kIOSurfacePlaneHeight: @(height2), (id)kIOSurfacePlaneBytesPerElement: @(bytes2), (id)kIOSurfacePlaneBytesPerRow: @(row2),
                                (id)kIOSurfacePlaneOffset: @(at), (id)kIOSurfacePlaneSize: @(row2 * height2)};
    return IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfacePixelFormat: @(kind), (id)kIOSurfacePlaneInfo: @[one, two],
                                                       (id)kIOSurfaceAllocSize: @(at + row2 * height2)});
}

/// Whether the plane's lines lie so that the GPU copies them (fills() in BroadcomV3D71Texture.m), and there are so many areas of 64 x 64 pixels that a pass is worth its while (BroadcomV3D71MakesByGPU())
__attribute__((unused)) static BOOL isForGPU(IOSurfaceRef surface, NSUInteger plane, NSUInteger width, NSUInteger height, uint32_t bytes)
{
    return IOSurfaceGetBytesPerRowOfPlane(surface, plane) % bytes == 0 && (uintptr_t)IOSurfaceGetBaseAddressOfPlane(surface, plane) % 64 == 0 && (width + 63) / 64 * ((height + 63) / 64) >= 14;
}

/// The place of our plug-in among this program's images; -1: it is not there
__attribute__((unused)) static int driversImage(void)
{
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *const name = _dyld_get_image_name(i);
        if (name != NULL && strstr(name, "BroadcomV3D71MTLDriver") != NULL) {
            return (int)i;
        }
    }
    return -1;
}

/// One of the functions by which the plug-in tells tools its counts. NULL: this one has it not
typedef void (*Tells)(uint64_t *);
__attribute__((unused)) static Tells driverTells(const char *name)
{
    const int image = driversImage();
    return image < 0 ? NULL : (Tells)dlsym(dlopen(_dyld_get_image_name((uint32_t)image), RTLD_NOLOAD | RTLD_LAZY), name);
}
