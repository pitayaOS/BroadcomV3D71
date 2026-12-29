// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DSelfTest.cpp
//  BroadcomV3D71
//

#include "V3DSelfTest.h"
#include "V3DProgram.h"

namespace {

// the compute buffer: the program, its uniforms, what it writes
constexpr uint32_t kUniforms = 0x1000;
constexpr uint32_t kData = 0x2000;
constexpr uint32_t kDataWords = (V3DSelfTest::kComputeBytes - kData) / 4;
constexpr uint32_t kLimit = 500000; // microseconds

} // namespace

/// The program and its uniforms: it writes to `target`.
void
V3DSelfTest::load(const V3DWords &compute, uint32_t target)
{
    for (uint32_t i = 0; i < v3dStorePattern.instructions; i++) {
        compute.write(8 * i, static_cast<uint32_t>(v3dStorePattern.code[i]));
        compute.write(8 * i + 4, static_cast<uint32_t>(v3dStorePattern.code[i] >> 32));
    }
    for (uint32_t i = 0; i < v3dStorePattern.uniformCount; i++) {
        const V3DUniform &u = v3dStorePattern.uniforms[i];
        compute.write(kUniforms + 4 * i, u.kind == V3DUniform::kBufferAddress ? target + u.value : u.value);
    }
}

IOReturn
V3DSelfTest::fill(V3DGPU &gpu, const V3DWords &compute, uint32_t code)
{
    for (uint32_t i = 0; i < kDataWords; i++) {
        compute.write(kData + 4 * i, 0);
    }
    const V3DComputeJob job = {
        .code = code,
        .threads = v3dStorePattern.threads,
        .singleSegment = v3dStorePattern.singleSegment,
        .uniforms = kComputeAddress + kUniforms,
        .groups = kDataWords / 16,
    };
    result = gpu.compute(job, kLimit, &computeMicroseconds);
    failure = gpu.failure();
    return result;
}

bool
V3DSelfTest::checkPattern(const V3DWords &compute)
{
    v3dMemoryBarrier();
    for (uint32_t i = 0; i < kDataWords; i++) {
        const uint32_t got = compute.read(kData + 4 * i);
        if (got != v3dPattern(i)) {
            mismatch = { i, got, v3dPattern(i) };
            return false;
        }
    }
    return true;
}

V3DSelfTest::Step
V3DSelfTest::run(V3DGPU &gpu, uint32_t patch, const V3DWords &compute, const V3DWords &work, const V3DWords &picture)
{
    *this = {};
    load(compute, kComputeAddress + kData);
    v3dSmallScene.load(work, patch);

    result = gpu.initialize();
    if (result != kIOReturnSuccess) {
        return step = kInitialize;
    }
    if (fill(gpu, compute, kComputeAddress) != kIOReturnSuccess) {
        return step = kCompute;
    }
    if (!checkPattern(compute)) {
        return step = kComputeResult;
    }
    const uint32_t took = computeMicroseconds;
    if (fill(gpu, compute, kUnmappedAddress) != kIOReturnVMError || (failure.address & ~0xfffull) != kUnmappedAddress) {
        return step = kFault;
    }
    result = gpu.recover();
    if (result != kIOReturnSuccess) {
        return step = kRecover;
    }
    if (fill(gpu, compute, kComputeAddress) != kIOReturnSuccess) {
        return step = kComputeAfterRecovery;
    }
    if (!checkPattern(compute)) {
        return step = kComputeResultAfterRecovery;
    }
    computeMicroseconds = took;

    bool binned;
    gpu.learnQueues(true);
    result = v3dSmallScene.draw(gpu, kLimit, &binned, &binMicroseconds, &renderMicroseconds);
    gpu.learnQueues(false);
    failure = gpu.failure();
    if (result != kIOReturnSuccess) {
        return step = binned ? kRender : kBin;
    }
    v3dMemoryBarrier();
    const V3DScene &s = v3dSmallScene;
    const uint32_t at[5][2] = { { s.width / 2, s.height / 8 + 8 }, { s.width * 7 / 8 - 12, s.height * 7 / 8 - 4 },
        { s.width / 8 + 12, s.height * 7 / 8 - 4 }, { 0, 0 }, { s.width / 2, s.height / 2 } };
    for (uint32_t i = 0; i < 5; i++) {
        samples[i] = picture.read(at[i][1] * s.stride + 4 * at[i][0]);
    }
    for (uint32_t y = 0; y < s.height; y++) {
        for (uint32_t x = 0; x < s.width; x++) {
            painted += picture.read(y * s.stride + 4 * x) != V3DScene::kBackground;
        }
    }
    return step = s.check(picture, &mismatch) ? kPassed : kPicture;
}

V3DSelfTest::Probe
V3DSelfTest::probe(V3DGPU &gpu, const V3DWords &compute, const V3DWords &work, const V3DWords &list)
{
    constexpr uint32_t kNothing = 0x01010101; // four empty commands (NOP)
    constexpr uint32_t kReadAhead = 1024;     // the list reader reads ahead of what it runs
    const V3DScene &s = v3dSmallScene;
    Probe probe = {};
    load(compute, kUnmappedAddress);
    probe.write = fill(gpu, compute, kComputeAddress);
    probe.writeAddress = failure.address;
    load(compute, kComputeAddress + kData);
    probe.reset = gpu.recover();
    if (probe.reset != kIOReturnSuccess) {
        return probe;
    }

    // The picture's list is copied byte by byte, as it need not begin at a word.
    const uint32_t bytes = s.renderEnd - s.renderStart;
    const auto byte = [&](uint32_t at) {
        const uint32_t from = s.renderStart - s.base + at;
        return at < bytes ? work.read(from & ~3u) >> (from % 4 * 8) & 0xff : kNothing & 0xff;
    };
    for (uint32_t at = 0; at < kListBytes; at += 4) {
        list.write(at, at >= bytes ? kNothing : byte(at) | byte(at + 1) << 8 | byte(at + 2) << 16 | byte(at + 3) << 24);
    }
    const V3DBinJob job = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists };
    uint32_t microseconds;
    probe.list = gpu.bin(job, kLimit, &microseconds);
    if (probe.list == kIOReturnSuccess) {
        probe.list = gpu.render(kListAddress, kListAddress + kListBytes - kReadAhead, kLimit, &microseconds);
    }
    failure = gpu.failure();
    probe.queue = gpu.queueStatus(V3DGPU::kRenderer);
    probe.reset = gpu.recover();
    if (probe.reset != kIOReturnSuccess) {
        return probe;
    }
    gpu.ignoreInterrupts(true);
    probe.ignored = fill(gpu, compute, kComputeAddress);
    gpu.ignoreInterrupts(false);
    probe.reset = gpu.recover();
    if (probe.reset == kIOReturnSuccess) {
        probe.afterIgnored = fill(gpu, compute, kComputeAddress);
    }
    return probe;
}

const char *
V3DSelfTest::describe(Step step)
{
    switch (step) {
    case kPassed: return "nothing";
    case kInitialize: return "turning translation on";
    case kCompute: return "running a job";
    case kComputeResult: return "checking what the job wrote";
    case kFault: return "catching a fault";
    case kRecover: return "resetting after a fault";
    case kComputeAfterRecovery: return "running a job after the reset";
    case kComputeResultAfterRecovery: return "checking what the job wrote after the reset";
    case kBin: return "sorting a triangle into tiles";
    case kRender: return "drawing a triangle";
    case kPicture: return "checking the triangle";
    }
    return "an unknown step";
}
