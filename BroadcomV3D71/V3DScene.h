// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DScene.h
//  BroadcomV3D71
//
//  One triangle, red at the top, green and blue at the bottom: a picture that can be checked pixel by pixel. V3DScenes.cpp has the
//  command lists, programs and vertices, made by tools/shaders.sh and packed for fixed GPU addresses.
//

#pragma once

#include "V3DGPU.h"

struct V3DMismatch {
    uint32_t index, got, want; // the first wrong word, or pixel
};

struct V3DScene {
    static constexpr uint32_t kBackground = 0xff203040;

    uint32_t base;                  // where the image goes; then tile state and tile lists, to `end`
    uint32_t target;                // the picture: 32 bits a pixel, blue in the lowest byte, `stride` bytes a row
    uint32_t width, height, stride;
    uint32_t tileState, tileLists, end;
    uint32_t binStart, binEnd, renderStart, renderEnd;
    const uint32_t *image;
    uint32_t imageWords;
    // The draw's shader record in the image, as V3D 7.1.7 reads it, and what goes there for V3D 7.1.10, which has the same fields in other places. With the wrong one of
    // the two the triangle is drawn, but its program gets the triangle's number as its first value and every other one place later: colours for a picture that is not checked.
    uint32_t record, laterRecord[8];
    static constexpr uint32_t kLaterPatch = 10;

    uint32_t workBytes() const { return roundToPage(end - base); }
    uint32_t targetBytes() const { return roundToPage(stride * height); }

    /// Fills in the memory that is mapped at `base`, workBytes() of zeros, for the GPU V3D 7.1.`patch`.
    void load(const V3DWords &work, uint32_t patch) const;
    /// After load(), as often as you like. `binned` says which half an error is from.
    IOReturn draw(V3DGPU &gpu, uint32_t limit, bool *binned, uint32_t *binMicroseconds, uint32_t *renderMicroseconds) const;
    /// What a pixel should be; false within an eighth of a pixel of an edge, where triangle and background are both right.
    bool expectedPixel(uint32_t x, uint32_t y, uint32_t *pixel) const;
    /// Looks at every pixel. `picture` is the memory at `target`.
    bool check(const V3DWords &picture, V3DMismatch *mismatch) const;

private:
    static constexpr uint32_t roundToPage(uint32_t bytes) { return (bytes + 4095) & ~4095u; }
};

extern const V3DScene v3dSmallScene;  // in memory, for the self-test to check
extern const V3DScene v3dScreenScene; // on the firmware's 1920x1080 screen
