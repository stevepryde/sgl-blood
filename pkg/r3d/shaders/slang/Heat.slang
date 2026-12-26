// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "HeatBase.slang"

bool heat_water_allows(int2 _pixel, float _depth) { return true; }
bool heat_water_tap_allows(int2 _pixel, int2 _tap, float _depth) { return true; }
