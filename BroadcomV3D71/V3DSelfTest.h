// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DSelfTest.h
//  BroadcomV3D71
//
//  Proof that memory, jobs, interrupts, recovery and drawing work. A program compiled by Mesa fills a buffer, the same at an address
//  without memory must fault, after a reset the first does its work again; then a triangle is drawn and every pixel checked. And, when
//  asked, two questions about the GPU to which only the hardware has the answer: probe().
//

#pragma once

#include "V3DScene.h"

struct V3DSelfTest {
    // where the memory is for the GPU; the triangle's addresses are v3dSmallScene's
    static constexpr uint32_t kComputeAddress = 0x00100000;
    static constexpr uint32_t kComputeBytes = 0x4000;
    static constexpr uint32_t kUnmappedAddress = 0x08000000;

    enum Step : uint32_t {
        kPassed,
        kInitialize,
        kCompute,
        kComputeResult,
        kFault,          // the job that should have faulted did not
        kRecover,
        kComputeAfterRecovery,
        kComputeResultAfterRecovery,
        kBin,
        kRender,
        kPicture,
    };

    Step step;           // the one that failed
    IOReturn result;     // of its job
    V3DFailure failure;
    V3DMismatch mismatch;
    uint32_t computeMicroseconds, binMicroseconds, renderMicroseconds;
    // The picture as it came out, to tell what is wrong with it: its corners' and its centre's pixels (top, right, left, as in
    // V3DScene.cpp; the top left of the picture; the middle), and how many pixels are not the background's colour.
    uint32_t samples[5], painted;

    /// The CPU's view of the memory: kComputeBytes, v3dSmallScene.workBytes() and .targetBytes(), zeros, mapped for the GPU too.
    /// The GPU is V3D 7.1.`patch`.
    Step run(V3DGPU &gpu, uint32_t patch, const V3DWords &compute, const V3DWords &work, const V3DWords &picture);

    /// Where the list for probe() goes, between the compute job's memory and the triangle's
    static constexpr uint32_t kListAddress = 0x00180000;
    static constexpr uint32_t kListBytes = 0x40000;
    struct Probe {
        // A program that writes to kUnmappedAddress. Should be kIOReturnVMError with that address.
        IOReturn write;
        uint64_t writeAddress;
        // The triangle again, with empty commands after the one that ends the picture, as many as fit. If the GPU goes on with them,
        // `queue.microseconds` says for how long, and this is kIOReturnTimeout if that is too long for V3DGPU. If it is next to nothing,
        // the GPU stops at the end of the picture whatever follows.
        IOReturn list;
        V3DGPU::QueueStatus queue; // the renderer's after it
        // A job whose interrupt the handler leaves as it is. Should be kIOReturnDeviceError: the line was given up. And the job after the reset
        // that follows, which must run.
        IOReturn ignored, afterIgnored;
        IOReturn reset;            // the worst of the resets that follow
    };
    /// After run() has passed, with its memory and `list`, kListBytes at kListAddress. The GPU is as after recover().
    Probe probe(V3DGPU &gpu, const V3DWords &compute, const V3DWords &work, const V3DWords &list);
    static const char *describe(Step step);

private:
    void load(const V3DWords &compute, uint32_t target);
    IOReturn fill(V3DGPU &gpu, const V3DWords &compute, uint32_t code);
    bool checkPattern(const V3DWords &compute);
};
