// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// WGSL round uses ties to even. Metal round instead rounds away from zero.
float round_even(float v) {
    __target_switch {
    case metal: __intrinsic_asm "rint($0)";
    default: return round(v);
    }
}
float4 round_even(float4 v) {
    __target_switch {
    case metal: __intrinsic_asm "rint($0)";
    default: return round(v);
    }
}
float3 round_even(float3 v) {
    __target_switch {
    case metal: __intrinsic_asm "rint($0)";
    default: return round(v);
    }
}
