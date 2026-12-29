// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#pragma once

#include "V3DPlatform.h"

/// The GPU forgets what it remembers of the page table. The memory unit is on, no job runs, and the table's new words are visible to the GPU.
/// `limit`: microseconds for the whole call. false: the unit did not say in that time that it is done; the GPU then needs a reset.
bool v3dForgetTranslations(const V3DWords &hub, uint32_t limit);
