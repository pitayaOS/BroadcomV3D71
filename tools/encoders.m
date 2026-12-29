// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  encoders.m
//
//  encoders <plug-in bundle> <library>...: every function of these libraries that takes an argument buffer, on the plug-in's device (without
//  a kext) and on this Mac's: the argument encoders that the two make for it have to have the same length and alignment, and the numbers
//  in them the same places, or a program that fills one by hand and one by an encoder has two layouts. Also what the reflection of each
//  function says of what it takes, and what one made for stitching says that it takes and gives. Functions that want constants are finished with none given, and left out where that does not do.
//

#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (id)reflectionWithOptions:(NSUInteger)options;
- (NSArray<id<MTLBinding>> *)bindings;
- (id)returnType;       // of functions made for stitching, what they give: an MTLType
- (NSArray *)arguments; // and take: bindings
- (id)dataTypeDescription;
@end

static void describe(NSMutableString *text, MTLDataType type, id inner, int depth)
{
    [text appendFormat:@"%lu", (unsigned long)type];
    if (inner == nil || depth > 5) {
        return;
    }
    if ([inner isKindOfClass:[MTLStructType class]]) {
        [text appendString:@"{"];
        for (MTLStructMember *m in [(MTLStructType *)inner members]) {
            [text appendFormat:@"%@@%lu#%lu:", m.name, (unsigned long)m.offset, (unsigned long)m.argumentIndex];
            describe(text, m.dataType, m.structType ?: m.arrayType ?: m.pointerType, depth + 1);
            [text appendString:@" "];
        }
        [text appendString:@"}"];
    } else if ([inner isKindOfClass:[MTLArrayType class]]) {
        MTLArrayType *a = inner;
        const BOOL number = a.elementType < MTLDataTypeTexture || a.elementType > MTLDataTypePointer;
        [text appendFormat:@"[%lu*%lu#%lu ", (unsigned long)a.arrayLength, number ? (unsigned long)a.stride : 0, (unsigned long)a.argumentIndexStride];
        describe(text, a.elementType, a.elementStructType ?: a.elementArrayType ?: a.elementPointerType, depth + 1);
        [text appendString:@"]"];
    } else if ([inner isKindOfClass:[MTLPointerType class]]) {
        MTLPointerType *p = inner;
        [text appendFormat:@"->%d,%lu ", p.elementIsArgumentBuffer, (unsigned long)p.dataSize];
        describe(text, p.elementType, p.elementStructType ?: p.elementArrayType, depth + 1);
    }
}

/// The indices of a structure that hold numbers, whose place an encoder tells
static void numbers(MTLStructType *structure, NSUInteger base, NSMutableArray<NSNumber *> *into)
{
    for (MTLStructMember *m in structure.members) {
        if (m.dataType == MTLDataTypeStruct) {
            numbers(m.structType, base + m.argumentIndex, into); // whose members count from it
        } else if (m.dataType != MTLDataTypeArray && m.dataType < MTLDataTypeTexture) {
            [into addObject:@(base + m.argumentIndex)];
        }
    }
}

static void stitched(NSMutableString *text, MTLType *type)
{
    if ([type isKindOfClass:[MTLTextureReferenceType class]]) {
        MTLTextureReferenceType *t = (MTLTextureReferenceType *)type;
        [text appendFormat:@"texture %lu of %lu, access %lu, depth %d", (unsigned long)t.textureType, (unsigned long)t.textureDataType, (unsigned long)t.access, t.isDepthTexture];
        return;
    }
    describe(text, type.dataType, type, 0);
    if ([type isKindOfClass:[MTLPointerType class]]) {
        [text appendFormat:@" at %lu, access %lu", (unsigned long)((MTLPointerType *)type).alignment, (unsigned long)((MTLPointerType *)type).access];
    }
}

/// What a device says of a function made for stitching
static NSString *stitching(id<MTLLibrary> library, NSString *name)
{
    id function = [library newFunctionWithName:name] ?: [library newFunctionWithName:name constantValues:[MTLFunctionConstantValues new] error:NULL];
    NSMutableString *text = [NSMutableString stringWithString:@"gives "];
    stitched(text, [function returnType]);
    for (id argument in [function arguments]) {
        [text appendFormat:@"; %@: kind %lu, access %lu, ", [argument name], (unsigned long)[(id<MTLBinding>)argument type], (unsigned long)[(id<MTLBinding>)argument access]];
        stitched(text, [argument dataTypeDescription]);
    }
    return text;
}

/// What a device says of a function's argument buffers; nil: it takes none, or there is no such function without constants
static NSString *said(id<MTLDevice> device, id<MTLLibrary> library, NSString *name)
{
    NSError *error = nil;
    id<MTLFunction> function = [library newFunctionWithName:name];
    if (function == nil || function.functionConstantsDictionary.count != 0) { // as a pipeline takes it
        function = [library newFunctionWithName:name constantValues:[MTLFunctionConstantValues new] error:&error];
    }
    id reflection = function != nil ? [(id)function reflectionWithOptions:3] : nil;
    NSMutableString *text = nil;
    for (id<MTLBufferBinding> argument in [reflection bindings]) {
        if (argument.type != MTLBindingTypeBuffer || !argument.bufferPointerType.elementIsArgumentBuffer) {
            continue;
        }
        text = text ?: [NSMutableString string];
        id<MTLArgumentEncoder> encoder = [function newArgumentEncoderWithBufferIndex:argument.index];
        [text appendFormat:@"%@ at %lu: %lu bytes at multiples of %lu;", argument.name, (unsigned long)argument.index, (unsigned long)encoder.encodedLength,
                           (unsigned long)encoder.alignment];
        if (encoder != nil) {
            id<MTLBuffer> buffer = [device newBufferWithLength:encoder.encodedLength + 256 options:MTLResourceStorageModeShared];
            [encoder setArgumentBuffer:buffer offset:0];
            NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
            numbers(argument.bufferPointerType.elementStructType, 0, indices);
            for (NSNumber *index in indices) {
                [text appendFormat:@" %@@%ld", index, (long)((const uint8_t *)[encoder constantDataAtIndex:index.unsignedIntegerValue] - (const uint8_t *)buffer.contents)];
            }
        }
        [text appendString:@"; "];
        describe(text, argument.bufferDataType, argument.bufferStructType, 0);
        [text appendString:@"\n"];
    }
    return text;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "encoders <plug-in bundle> <library>...\n");
            return 2;
        }
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        Class class = [bundle load] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> ours = [[class alloc] initWithInfo:&info], apples = MTLCreateSystemDefaultDevice();
        [(id)ours _setAcceleratorService:nil];
        [(id)ours initLimits];
        [(id)ours initFeatureQueries];
        [(id)ours initWorkarounds];
        if (ours == nil || apples == nil) {
            printf("encoders: FAILED: no device\n");
            return 1;
        }
        int failed = 0;
        for (int i = 2; i < argc; i++) {
            NSURL *url = [NSURL fileURLWithPath:@(argv[i])];
            id<MTLLibrary> first = [apples newLibraryWithURL:url error:NULL], second = [ours newLibraryWithURL:url error:NULL];
            int functions = 0, with = 0, visible = 0, unlike = 0;
            for (NSString *name in first.functionNames) {
                @autoreleasepool {
                    functions++;
                    if ([first newFunctionWithName:name].functionType == MTLFunctionTypeVisible) {
                        visible++;
                        NSString *theirs = stitching(first, name), *own = stitching(second, name);
                        if (![own isEqual:theirs]) {
                            unlike++;
                            printf("encoders: FAILED: %s\n  ours    %s\n  Apple's %s\n", name.UTF8String, own.UTF8String, theirs.UTF8String);
                        }
                        continue;
                    }
                    NSString *theirs = said(apples, first, name);
                    if (theirs == nil) {
                        continue;
                    }
                    with++;
                    NSString *own = said(ours, second, name);
                    if (![own isEqual:theirs]) {
                        unlike++;
                        printf("encoders: FAILED: %s\n  ours    %s\n  Apple's %s\n", name.UTF8String, own.UTF8String ?: "(none)\n", theirs.UTF8String);
                    }
                }
            }
            failed += unlike;
            printf("encoders: %d functions, %d with argument buffers, %d for stitching or calling, %d unlike Apple's: %s\n", functions, with, visible, unlike,
                   argv[i]);
        }
        return failed != 0;
    }
}
