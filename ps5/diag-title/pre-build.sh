#!/usr/bin/env bash
# Before the diag title builds: the shader corpus must be there (tools/dump-shaders.sh on the Mac).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
[[ -d "$HERE/shaders/rt" ]] || { echo "shaders/ missing: run diag-title/tools/dump-shaders.sh on the Mac" >&2; exit 1; }
echo "   ✓ shader corpus: $(ls "$HERE/shaders"/*.wgsl | wc -l) plain + $(ls "$HERE/shaders/rt"/*.wgsl | wc -l) ray traced"
