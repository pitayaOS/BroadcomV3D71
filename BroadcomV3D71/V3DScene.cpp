// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DScene.cpp
//  BroadcomV3D71
//

#include "V3DScene.h"

void
V3DScene::load(const V3DWords &work, uint32_t patch) const
{
    for (uint32_t i = 0; i < imageWords; i++) {
        work.write(4 * i, image[i]);
    }
    if (patch >= kLaterPatch) {
        for (uint32_t i = 0; i < 8; i++) {
            work.write(record - base + 4 * i, laterRecord[i]);
        }
    }
}

IOReturn
V3DScene::draw(V3DGPU &gpu, uint32_t limit, bool *binned, uint32_t *binMicroseconds, uint32_t *renderMicroseconds) const
{
    const V3DBinJob job = { binStart, binEnd, tileState, tileLists, end - tileLists };
    *binned = false;
    const IOReturn result = gpu.bin(job, limit, binMicroseconds);
    if (result != kIOReturnSuccess) {
        return result;
    }
    *binned = true;
    return gpu.render(renderStart, renderEnd, limit, renderMicroseconds);
}

bool
V3DScene::expectedPixel(uint32_t x, uint32_t y, uint32_t *pixel) const
{
    // in eighths of the picture, as in shaders/triangle.c, and the byte of a pixel that the corner lights
    static constexpr struct { int32_t x, y; uint32_t shift; } kCorners[3] = { { 4, 1, 16 }, { 7, 7, 8 }, { 1, 7, 0 } };
    // in half pixels, so that the centre of a pixel is a whole number
    const int64_t px = 2 * static_cast<int64_t>(x) + 1, py = 2 * static_cast<int64_t>(y) + 1;
    int64_t area[3], whole = 0; // twice the area of the triangle between the pixel and the edge opposite corner i
    bool outside = false, close = false, farOutside = false;
    for (int i = 0; i < 3; i++) {
        const auto &a = kCorners[(i + 1) % 3], &b = kCorners[(i + 2) % 3];
        const int64_t ax = a.x * static_cast<int64_t>(width) / 4, ay = a.y * static_cast<int64_t>(height) / 4;
        const int64_t dx = b.x * static_cast<int64_t>(width) / 4 - ax, dy = b.y * static_cast<int64_t>(height) / 4 - ay;
        area[i] = dx * (py - ay) - dy * (px - ax);
        whole += area[i];
        const bool near = 16 * area[i] * area[i] < dx * dx + dy * dy;
        close |= near;
        outside |= area[i] < 0;
        farOutside |= area[i] < 0 && !near;
    }
    if (outside) {
        *pixel = kBackground;
        return farOutside;
    }
    if (close) {
        return false;
    }
    *pixel = 0xff000000;
    for (int i = 0; i < 3; i++) {
        *pixel |= static_cast<uint32_t>((area[i] * 255 + whole / 2) / whole) << kCorners[i].shift;
    }
    return true;
}

bool
V3DScene::check(const V3DWords &picture, V3DMismatch *mismatch) const
{
    constexpr int32_t kTolerance = 2; // the programs compute with 16-bit floats at the end
    for (uint32_t y = 0; y < height; y++) {
        for (uint32_t x = 0; x < width; x++) {
            uint32_t want;
            if (!expectedPixel(x, y, &want)) {
                continue;
            }
            const uint32_t got = picture.read(y * stride + 4 * x);
            const int32_t allowed = want == kBackground ? 0 : kTolerance;
            for (uint32_t shift = 0; shift < 32; shift += 8) {
                const int32_t off = static_cast<int32_t>(got >> shift & 0xff) - static_cast<int32_t>(want >> shift & 0xff);
                if (off > allowed || off < -allowed) {
                    *mismatch = { y * width + x, got, want };
                    return false;
                }
            }
        }
    }
    return true;
}
