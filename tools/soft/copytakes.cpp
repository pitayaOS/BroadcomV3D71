// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// copytakes.cpp: whether the kext takes a copy by the GPU's unit: its own V3DCopy::make(), for soft.m
#include "V3DCopy.h"
#include "BroadcomV3D71Interface.h"

extern "C" uint32_t
softCopyTakes(const BroadcomV3D71Move *move)
{
    V3DCopy copy;
    return static_cast<uint32_t>(copy.make(*move));
}
