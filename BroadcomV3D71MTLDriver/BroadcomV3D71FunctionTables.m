// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71FunctionTables.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71FunctionTables.h"
#import "BroadcomV3D71Device.h"

// As compiler/tables_function.c reads it: how many places, three words of nothing, a number for each place (0: none), and one word more of 0 for a place past the end
enum { kCount = 0, kFirst = 4 };

BOOL BroadcomV3D71HasFunctionTables(void)
{
    return (BroadcomV3D71Allowed() & V3DC_FUNCTION_TABLES) != 0;
}

BOOL BroadcomV3D71AreVisible(BroadcomV3D71Device *device, NSArray<id<MTLFunction>> *functions, NSError **error)
{
    for (id<MTLFunction> function in functions) {
        if (function.functionType != MTLFunctionTypeVisible) {
            BroadcomV3D71Lacks(device, [NSString stringWithFormat:@"tables with the function %@, which is not [[visible]]", function.name], error);
            return NO;
        }
    }
    return YES;
}

@implementation BroadcomV3D71FunctionHandle {
    BroadcomV3D71Device *_device;
    NSString *_name;
    MTLFunctionType _type;
    uint32_t _number;
}

+ (instancetype)number:(uint32_t)number of:(id<MTLFunction>)function device:(BroadcomV3D71Device *)device
{
    if (number == 0) {
        [device say:[NSString stringWithFormat:@"no handle of the function %@: it is not linked to the pipeline", function.name]];
        return nil;
    }
    BroadcomV3D71FunctionHandle *handle = [self new];
    handle->_device = device;
    handle->_name = [function.name copy];
    handle->_type = function.functionType;
    handle->_number = number;
    return handle;
}

+ (instancetype)of:(id<MTLFunction>)function among:(BroadcomV3D71Linked *)linked device:(BroadcomV3D71Device *)device
{
    return function == nil ? nil : [self number:[linked numberOf:function] of:function device:device];
}

+ (instancetype)named:(NSString *)name among:(BroadcomV3D71Linked *)linked device:(BroadcomV3D71Device *)device
{
    id<MTLFunction> function = [linked functionNamed:name];
    return function == nil ? nil : [self number:[linked numberOf:function] of:function device:device];
}

- (MTLFunctionType)functionType
{
    return _type;
}

- (NSString *)name
{
    return _name;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (uint32_t)number
{
    return _number;
}

/// Metal gives one only of functions for buffers of intersection functions, which there are not
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){0};
}

@end

@implementation BroadcomV3D71FunctionTable {
    NSUInteger _count;
}

+ (instancetype)tableOf:(NSUInteger)count device:(BroadcomV3D71Device *)device
{
    if (count == 0 || count > 1 << 20) {
        [device say:[NSString stringWithFormat:@"no table of %lu functions", (unsigned long)count]];
        return nil;
    }
    const NSUInteger length = (kFirst + count + 1) * sizeof(uint32_t);
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForProgramWithLength:length written:length device:device];
    if (memory == nil) {
        return nil;
    }
    BroadcomV3D71FunctionTable *table = [[self alloc] initWithDevice:device memory:memory offset:0 length:length options:MTLResourceStorageModeShared heap:nil];
    if (table != nil) {
        memset(table.at, 0, length);
        ((uint32_t *)(void *)table.at)[kCount] = (uint32_t)count;
        table->_count = count;
    }
    return table;
}

- (void)setFunction:(id<MTLFunctionHandle>)function atIndex:(NSUInteger)index
{
    if (index >= _count) {
        [(BroadcomV3D71Device *)self.device say:[NSString stringWithFormat:@"a table of %lu functions has no place %lu", (unsigned long)_count, (unsigned long)index]];
        return;
    }
    const BOOL ours = [(id)function isKindOfClass:[BroadcomV3D71FunctionHandle class]];
    ((uint32_t *)(void *)self.at)[kFirst + index] = ours ? ((BroadcomV3D71FunctionHandle *)function).number : 0;
}

- (void)setFunctions:(const id<MTLFunctionHandle> __unsafe_unretained[])functions withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFunction:functions[i] atIndex:range.location + i];
    }
}

- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){self.address};
}

@end
