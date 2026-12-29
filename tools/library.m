// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  library.m
//
//  library <plug-in bundle> <library.metallib> <folder>: every function of a compiled Metal library as the plug-in gets it from
//  Metal: <folder>/<name>.<kind>.bc, LLVM bitcode. A function with constants (function_constant) is finished by Metal once with 0 for
//  each constant and once with 1: <name>-0 and <name>-1. For tools/refusals.sh, which asks what the compiler cannot take.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (id)bitcodeData;
@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "library <plug-in bundle> <library.metallib> <folder>\n");
            return 2;
        }
        NSError *error = nil;
        Class class = [[NSBundle bundleWithPath:@(argv[1])] loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> device = class != Nil ? [[class alloc] initWithInfo:&info] : nil;
        [(id)device _setAcceleratorService:nil];
        [(id)device initLimits];
        [(id)device initFeatureQueries];
        [(id)device initWorkarounds];
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
        if (library == nil) {
            printf("library: FAILED: %s: %s\n", argv[2], error.localizedDescription.UTF8String);
            return 1;
        }
        NSString *folder = @(argv[3]);
        unsigned written = 0, not = 0, numbers = 0;
        for (NSString *name in library.functionNames) {
            @autoreleasepool {
                id<MTLFunction> plain = [library newFunctionWithName:name];
                NSArray<MTLFunctionConstant *> *constants = plain.functionConstantsDictionary.allValues;
                for (int value = 0; value < (constants.count != 0 ? 2 : 1); value++) {
                    id<MTLFunction> function = plain;
                    if (constants.count != 0) {
                        MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
                        for (MTLFunctionConstant *constant in constants) {
                            // 1 as each kind of number has it, in up to four parts; a bool is a byte
                            const MTLDataType t = constant.type;
                            const BOOL floats = t >= MTLDataTypeFloat && t <= MTLDataTypeFloat4, halves = t >= MTLDataTypeHalf && t <= MTLDataTypeHalf4;
                            const BOOL words = t >= MTLDataTypeInt && t <= MTLDataTypeUInt4, shorts = t >= MTLDataTypeShort && t <= MTLDataTypeUShort4;
                            uint8_t bytes[64] = {0};
                            for (int i = 0; i < 16 && value == 1; i++) {
                                const float one = 1;
                                const uint32_t whole = 1;
                                const uint16_t half = 0x3c00, small = 1;
                                if (floats) { memcpy(bytes + 4 * i, &one, 4); }
                                else if (words) { memcpy(bytes + 4 * i, &whole, 4); }
                                else if (halves) { memcpy(bytes + 2 * i, &half, 2); }
                                else if (shorts) { memcpy(bytes + 2 * i, &small, 2); }
                                else { bytes[i] = 1; }
                            }
                            [values setConstantValue:bytes type:t atIndex:constant.index];
                        }
                        function = [library newFunctionWithName:name constantValues:values error:&error];
                    }
                    NSData *bitcode = [(id)function respondsToSelector:@selector(bitcodeData)] ? [(id)function bitcodeData] : nil;
                    if (bitcode.length == 0) {
                        not++;
                        continue;
                    }
                    NSString *kind = function.functionType == MTLFunctionTypeVertex ? @"vertex" : function.functionType == MTLFunctionTypeFragment ? @"fragment"
                        : function.functionType == MTLFunctionTypeKernel ? @"kernel" : @"other";
                    // two functions can have names that differ in what a file's name cannot hold
                    NSString *safe = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/: "]] componentsJoinedByString:@"_"];
                    safe = safe.length > 150 ? [NSString stringWithFormat:@"%@~%u", [safe substringToIndex:150], numbers++] : safe;
                    NSString *file = [NSString stringWithFormat:@"%@/%@%s.%@.bc", folder, safe, constants.count == 0 ? "" : value == 0 ? "-0" : "-1", kind];
                    written += [bitcode writeToFile:file atomically:NO];
                }
            }
        }
        printf("library: %s: %u functions, %u that Metal does not finish\n", argv[2], written, not);
        return 0;
    }
}
