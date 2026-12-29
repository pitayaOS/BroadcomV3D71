// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  untile.m
//
//  untile <a texture's copy in the GPU's order> <what it is>: the copy's pixels line after line to the standard output, slice after slice,
//  in each level after level. What it is, is a file with "width height depth levels slices deep bytes" of a pixel. For tools/linux-gpu.sh, to
//  compare what a program wrote into the levels and slices of a texture. (That the order is the GPU's own, the pictures sampled show.)
//
#import "BroadcomV3D71Tiling.h"

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSData *copy = argc == 3 ? [NSData dataWithContentsOfFile:@(argv[1])] : nil;
        const char *text = argc == 3 ? [NSString stringWithContentsOfFile:@(argv[2]) encoding:NSUTF8StringEncoding error:NULL].UTF8String : NULL;
        uint32_t n[7];
        struct BroadcomV3D71Miptree tree;
        if (copy == nil || text == NULL || sscanf(text, "%u %u %u %u %u %u %u", &n[0], &n[1], &n[2], &n[3], &n[4], &n[5], &n[6]) != 7
            || !BroadcomV3D71MiptreeMake(n[0], n[1], n[2], n[3], n[4], n[5] != 0, (struct BroadcomV3D71Block){n[6], 1, 1}, &tree) || copy.length < tree.bytes) {
            fprintf(stderr, "untile <copy> <what it is>\n");
            return 1;
        }
        for (uint32_t slice = 0; slice < tree.layers; slice++) {
            for (uint32_t level = 0; level < tree.levels; level++) {
                const NSUInteger row = (NSUInteger)tree.level[level].width * tree.pixelBytes;
                NSMutableData *picture = [NSMutableData dataWithLength:row * tree.level[level].height];
                for (uint32_t z = 0; z < tree.level[level].depth; z++) {
                    BroadcomV3D71Untile(&tree, level, slice, z, copy.bytes, picture.mutableBytes, row);
                    fwrite(picture.bytes, 1, picture.length, stdout);
                }
            }
        }
        return 0;
    }
}
