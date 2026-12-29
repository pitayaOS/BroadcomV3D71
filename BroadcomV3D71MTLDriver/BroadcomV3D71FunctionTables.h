// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71FunctionTables.h
//  BroadcomV3D71MTLDriver
//
//  Functions called by a pointer. The compiler makes of such a call a choice among the functions that are linked to the pipeline (compiler/tables_function.c), so a
//  function's handle is a number: its place among them and one more. A table is a buffer with those numbers.
//

#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Compiler.h"

/// Whether the compiler takes tables of functions: BroadcomV3D71Allowed()
BOOL BroadcomV3D71HasFunctionTables(void);

/// Whether all of `functions` are for tables, as those have to be that come to a pipeline later. With NO `error` says which is not
BOOL BroadcomV3D71AreVisible(BroadcomV3D71Device *device, NSArray<id<MTLFunction>> *functions, NSError **error);

@interface BroadcomV3D71FunctionHandle : NSObject <MTLFunctionHandle>
/// Nil: the function is not among those of `linked` that may be in a table
+ (instancetype)of:(id<MTLFunction>)function among:(BroadcomV3D71Linked *)linked device:(BroadcomV3D71Device *)device;
/// The same by the function's name
+ (instancetype)named:(NSString *)name among:(BroadcomV3D71Linked *)linked device:(BroadcomV3D71Device *)device;
@property (readonly, nonatomic) uint32_t number;
@end

/// What the program sees is a table; for the driver it is a buffer, bound and kept as every other
@interface BroadcomV3D71FunctionTable : BroadcomV3D71Buffer <MTLVisibleFunctionTable>
/// Nil: there is no memory, or no place in the table
+ (instancetype)tableOf:(NSUInteger)count device:(BroadcomV3D71Device *)device;
@end
