#!/usr/bin/env bash
# Toolchain + Builds im Container (Mac + Docker). Aufruf: toolchain/b0.sh [image|radv|ref|diag|all]
#   diag: OpenMCM2-Diagnose-Title (ps5/diag-title) → ps5/diag-title/build/app/PPSA20003
#   game: OpenMCM2 selbst (ps5/game) → ps5/game/build/app/PPSA20002
# Ergebnis: Image openmcm2-ps5-build:b0, RADV-Archiv, RUFFLE5-3a-Referenz-Title (nur Build-Check, nie deployen).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; IMG=openmcm2-ps5-build:b0
run() { docker run --rm --platform linux/amd64 -v "$ROOT":/work -v openmcm2-cargo:/opt/cargo/registry \
          -e LLVM_CONFIG=/usr/bin/llvm-config -e PS5_VULKAN_DIR=/work/third_party/PS5_Vulkan -e JOBS=8 \
          -w "$1" "$IMG" bash -c "$2"; }
step="${1:-all}"
if [[ $step == image || $step == all ]]; then docker build --platform linux/amd64 -t "$IMG" "$ROOT/toolchain"; fi
if [[ $step == radv || $step == all ]]; then
  run /work/third_party/PS5_Vulkan 'bash tools/setup-native-dependencies.sh && bash tools/build-radv.sh release'; fi
if [[ $step == ref || $step == all ]]; then
  run /work/third_party/RUFFLE5/ruffle-ps5-title 'bash ./build-title.sh'; fi
if [[ $step == diag ]]; then
  run /work/ps5 'bash tools/build-title.sh diag-title'; fi
if [[ $step == game ]]; then
  run /work/ps5 'bash tools/build-title.sh game'; fi
