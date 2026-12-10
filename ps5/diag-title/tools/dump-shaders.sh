#!/usr/bin/env bash
# Regenerates shaders/ from OpenMCM2 itself (mm2-viewer's shader_tests::dump_shaders): every shader
# as the game puts it together. Run on the Mac after changing OpenMCM2's shaders.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"; MM2="${OPENMCM2_DIR:-$HERE/../../openmcm2}"
rm -rf "$HERE/shaders"
(cd "$MM2" && MM2_SHADER_DUMP="$HERE/shaders" cargo test -q -p mm2-viewer dump_shaders -- --ignored)
echo "shaders/: $(ls "$HERE/shaders"/*.wgsl | wc -l | tr -d ' ') plain, $(ls "$HERE/shaders/rt"/*.wgsl | wc -l | tr -d ' ') ray traced (OpenMCM2 $(git -C "$MM2" rev-parse --short HEAD))"
