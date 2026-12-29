// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Made by tools/shaders.sh with the V3D compiler of Mesa 26.3.2. Do not edit.
#include "V3DProgram.h"

// buffer[i] = i * 0x01000193 ^ 0x5a5a5a5a for every invocation i, 16 in a group.
static const uint64_t v3dStorePatternCode[] = {
    0x38403186bb03f000, // nop                           ; nop                         ; ldunif
    0x38402184b503f0c0, // and rf4, rf3, rf0             ; nop                         ; ldunif
    0x384021853803f100, // add rf5, rf4, rf0             ; nop                         ; ldunif
    0x39e021877c03f144, // shl rf7, rf5, 4               ; nop
    0x384021867d03f080, // shr rf6, rf2, rf0             ; nop                         ; ldunif
    0x3982e1883803f1c6, // add rf8, rf7, rf6             ; nop                         ; ldunifrf.rf11
    0x29e0218a7c200202, // shl rf10, rf8, 2              ; multop -, rf8, rf0
    0x0c601246bb200000, // nop                           ; umul24 rf9, rf8, rf0        ; thrsw; ldunif
    0x3820318bb703f24b, // xor tmud, rf9, rf11           ; nop                         ; thrsw
    0x3800318c3803f00a, // add tmua, rf0, rf10           ; nop
    0x3800218cbb03f00f, // tmuwt rf12                    ; nop
    0x38203186bb03f000, // nop                           ; nop                         ; thrsw
    0x38003186bb03f000, // nop                           ; nop
    0x38003186bb03f000, // nop                           ; nop
};
static const V3DUniform v3dStorePatternUniforms[] = {
    { V3DUniform::kConstant, 0x0000ffff },
    { V3DUniform::kConstant, 0 }, // the first group is number 0: the driver has no other
    { V3DUniform::kConstant, 0x0000001a },
    { V3DUniform::kConstant, 0x01000193 },
    { V3DUniform::kConstant, 0x5a5a5a5a },
    { V3DUniform::kBufferAddress, 0 },
};
const V3DProgram v3dStorePattern = {
    4, false, v3dStorePatternCode, 14, v3dStorePatternUniforms, 6,
};

// buffer[i] = buffer[i + 0x07f00000 / 4] for every invocation i, 16 in a group.
static const uint64_t v3dCopyWordsCode[] = {
    0x38403186bb03f000, // nop                           ; nop                         ; ldunif
    0x38402184b503f0c0, // and rf4, rf3, rf0             ; nop                         ; ldunif
    0x384021853803f100, // add rf5, rf4, rf0             ; nop                         ; ldunif
    0x39e021877c03f144, // shl rf7, rf5, 4               ; nop
    0x384021867d03f080, // shr rf6, rf2, rf0             ; nop                         ; ldunif
    0x380021883803f1c6, // add rf8, rf7, rf6             ; nop
    0x39e021897c03f202, // shl rf9, rf8, 2               ; nop
    0x3860218a3803f240, // add rf10, rf9, rf0            ; nop                         ; thrsw; ldunif
    0x3800318c3803f00a, // add tmua, rf0, rf10           ; nop
    0x38003186bb03f000, // nop                           ; nop
    0x38a2f186bb03f000, // nop                           ; nop                         ; thrsw; ldtmu.rf11
    0x382032c6bb2c3000, // nop                           ; mov tmud, rf11              ; thrsw
    0x3800318c3803f009, // add tmua, rf0, rf9            ; nop
    0x3800218cbb03f00f, // tmuwt rf12                    ; nop
    0x38203186bb03f000, // nop                           ; nop                         ; thrsw
    0x38003186bb03f000, // nop                           ; nop
    0x38003186bb03f000, // nop                           ; nop
};
static const V3DUniform v3dCopyWordsUniforms[] = {
    { V3DUniform::kConstant, 0x0000ffff },
    { V3DUniform::kConstant, 0 }, // the first group is number 0: the driver has no other
    { V3DUniform::kConstant, 0x0000001a },
    { V3DUniform::kConstant, 0x07f00000 },
    { V3DUniform::kBufferAddress, 0 },
};
const V3DProgram v3dCopyWords = {
    4, false, v3dCopyWordsCode, 17, v3dCopyWordsUniforms, 5,
};

// Until buffer[0x400] is not 0, 16 in a group.
static const uint64_t v3dWaitForEverCode[] = {
    0x39a13186bb03f000, // nop                           ; nop                         ; thrsw; ldunifrf.rf4
    0x38403186bb03f000, // nop                           ; nop                         ; ldunif
    0x3800318c3803f100, // add tmua, rf4, rf0            ; nop
    0x38817186bb03f000, // nop                           ; nop                         ; ldtmu.rf5
    0x39e07186b703f140, // xor.pushz -, rf5, 0           ; nop
    0x02ffffbeff20d000, // bu.anyap  -72, r:unif
    0x38003186bb03f000, // nop                           ; nop
    0x38003186bb03f000, // nop                           ; nop
    0x38003186bb03f000, // nop                           ; nop
    0x38203186bb03f000, // nop                           ; nop                         ; thrsw
    0x38203186bb03f000, // nop                           ; nop                         ; thrsw
    0x38003186bb03f000, // nop                           ; nop
    0x38203186bb03f000, // nop                           ; nop                         ; thrsw
    0x38003186bb03f000, // nop                           ; nop
    0x38003186bb03f000, // nop                           ; nop
};
static const V3DUniform v3dWaitForEverUniforms[] = {
    { V3DUniform::kBufferAddress, 0 },
    { V3DUniform::kConstant, 0x00001000 },
    { V3DUniform::kConstant, 0xfffffff4 },
};
const V3DProgram v3dWaitForEver = {
    4, false, v3dWaitForEverCode, 15, v3dWaitForEverUniforms, 3,
};
