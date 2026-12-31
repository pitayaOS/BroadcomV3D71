// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Same.h
//  BroadcomV3D71MTLDriver
//
//  Which function a piece of bitcode is, in 32 bytes, whatever macOS it was made for. The names of kept programs are made of it
//  (BroadcomV3D71Compiler.m), and those of functions as read (compiler/pipeline.c, which has this file in it by compiler/same.c).
//
//  Each macOS brings its functions compiled anew. What changes then is mostly the version in them, and with it the length of numbers, the places
//  of blocks and the order of a table: the bytes are others, and the function is the same. So this reads the module, block by block and
//  record by record, and makes the digest of what it says. Left out of that is
//    - the wrapper around the module, but for its form;
//    - in the module's record TRIPLE, the digits after "macosx": the version of macOS that it is for at least;
//    - the array of numbers of the module flag "SDK Version", if nothing else in the module refers to it;
//    - the text of a string of the list "llvm.ident" that begins with "Apple metal version ", on the same condition;
//    - the text of a string of the list "air.source_file_name" that begins with "/", on the same condition: where the source lay when it was compiled;
//    - the 64 digits in a node !{!"air.module_signature", !"<digits>"} that nothing names but a node "air.linked_constants_signature" or the list
//      in a node "air.stitching_modules_signature": a digest of the bytes of a library's function that this one was made from, by putting in its
//      settings or by stitching (Metal keeps it for itself; what came of that function is all in the module);
//    - the order of the tables of types and of constants, and the number of types: each is told where something refers to it for the first time,
//      and those to which nothing refers at the end (but not the type of the array above, if it is one of these);
//    - what follows from the rest and is only for finding it: the lengths of blocks, how many bits a number has, the abbreviations, the records
//      VSTOFFSET, INDEX_OFFSET and INDEX and the module's table of function bodies (after a check that it names them in their order), and of the
//      block of strings those to which no name refers;
//    - the block SYMTAB, which linkers read and this project's compiler does not.
//  Everything else counts. A module in which anything is not known here, or is not as it has to be, is taken by its bytes as they are.
//
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { kBroadcomV3D71SameBytes = 32 };

/// Any bytes may come: it never reads beyond them. False: `is` is made of the bytes as they are, and says nothing of another macOS's.
bool BroadcomV3D71Same(const void *bitcode, size_t bytes, uint8_t is[kBroadcomV3D71SameBytes]);
