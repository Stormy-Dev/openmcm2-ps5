#!/usr/bin/env bash
# wgpu v30.0.1 into vendor/wgpu with RUFFLE5's surface patch (tools/wgpu-hal-ps5-surface.patch).
# Used by build-title.sh and for `cargo test` on the Mac. Idempotent.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"; V="$HERE/vendor/wgpu"
if [[ ! -f "$V/.fetched-rev" || "$(<"$V/.fetched-rev")" != v30.0.1 ]]; then
  rm -rf "$V"; mkdir -p "$V"
  git -C "$V" init -q; git -C "$V" remote add origin https://github.com/gfx-rs/wgpu.git
  git -C "$V" fetch -q --no-tags --depth 1 origin refs/tags/v30.0.1
  git -C "$V" -c advice.detachedHead=false checkout -q FETCH_HEAD
  echo v30.0.1 > "$V/.fetched-rev"
fi
if ! grep -q PS5_RUFFLE_WGPU_HAL_PATCH_V1 "$V/wgpu-hal/src/vulkan/instance.rs"; then
  git -C "$V" apply "$HERE/tools/wgpu-hal-ps5-surface.patch"
fi
grep -q PS5_RUFFLE_WGPU_HAL_PATCH_V1 "$V/wgpu-hal/src/vulkan/instance.rs"
echo "vendor/wgpu: v30.0.1 + surface patch"
