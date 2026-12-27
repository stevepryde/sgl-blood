#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the default and example Velox styles with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/embed-velox.py pkg/velox/shaders/slang/style.slang \
    --namespace sgl.velox --name DEFAULT_STYLE --public -o pkg/velox/shaders/style.blood
python3 scripts/embed-velox.py examples/velox/thalassa.slang \
    --namespace demo --name THALASSA -o examples/velox/thalassa.blood
