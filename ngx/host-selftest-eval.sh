#!/bin/zsh
# Builds and runs ngx/host-selftest-eval.c (real resources + EvaluateFeature + readback) with the same environment as host-selftest.sh.
set -euo pipefail
ROOT="${0:A:h:h}"
VOILE="${HELLFORGE_VOILE:-$HOME/Library/Application Support/com.zagrios.obelisk/Voile/current}"
OUT="$ROOT/ngx/out/host-selftest-eval"
clang -arch x86_64 -std=c11 -O1 -Wall -Wextra -Werror -o "$OUT" "$ROOT/ngx/host-selftest-eval.c"
export D3DMETAL_FRAMEWORK_PATH="$VOILE/lib/external/D3DMetal.framework"
export DMN_LIBRARY="$VOILE/linux/graphics/x86_64/lib/libd3dmetal-native.dylib"
export DYLD_LIBRARY_PATH="$VOILE/linux/graphics/x86_64/lib"
export D3DM_ENABLE_METALFX=1 D3DM_VENDOR_ID=0x10DE D3DM_DEVICE_ID=0x2786
exec arch -x86_64 "$OUT"
