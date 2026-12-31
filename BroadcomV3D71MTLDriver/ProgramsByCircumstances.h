// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Programs by the circumstances for which they were compiled. Any thread may ask.
@interface ProgramsByCircumstances : NSObject

/// `most`: programs that are kept. One that has to go is only let go of: it lives as long as somebody has it, and is found again for as long.
- (instancetype)initWithMost:(NSUInteger)most NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// The program for `circumstances` (the same bytes for the same circumstances), or what `make` gives. `make` is called once for each set, and no lock is held then but one of this set's own;
/// other threads that ask for the same one wait for it and lend the thread that makes it their priority. Nil is an answer too, and is not asked for again.
/// `make` may ask for other circumstances, but not for the same ones, and must not throw.
- (nullable id)programFor:(const void *)circumstances length:(size_t)length make:(id _Nullable (NS_NOESCAPE ^)(void))make;

@end

NS_ASSUME_NONNULL_END
