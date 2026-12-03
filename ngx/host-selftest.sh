#!/bin/zsh
# Builds and runs ngx/host-selftest.c as x86_64 (under Rosetta), against the Voile runtime's d3dmetal-native and
# D3DMetal, with HellForge's D3DMetal settings (MetalFX on, NVIDIA identity). Reads Obelisk's files, writes nothing there.
set -euo pipefail
ROOT="${0:A:h:h}"
VOILE="${HELLFORGE_VOILE:-$HOME/Library/Application Support/com.zagrios.obelisk/Voile/current}"
OUT="$ROOT/ngx/out/host-selftest"
clang -arch x86_64 -std=c11 -O1 -Wall -Wextra -Werror -o "$OUT" "$ROOT/ngx/host-selftest.c"
export D3DMETAL_FRAMEWORK_PATH="$VOILE/lib/external/D3DMetal.framework"
export DMN_LIBRARY="$VOILE/linux/graphics/x86_64/lib/libd3dmetal-native.dylib"
export DYLD_LIBRARY_PATH="$VOILE/linux/graphics/x86_64/lib"
export D3DM_ENABLE_METALFX=1 D3DM_VENDOR_ID=0x10DE D3DM_DEVICE_ID=0x2786
exec arch -x86_64 "$OUT"
