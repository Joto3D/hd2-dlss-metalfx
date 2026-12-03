#!/bin/zsh
# Run games on our Voile changes, or go back to the release.
#
#   ./voile-dev.sh on           Voile/current = APFS clone of the installed release + our Neptune d3d11/dxgi/d3d12.dll
#                               (vendor/neptune-src; ./build-voile.sh neptune). Obelisk prefers Voile/current over every
#                               release (Obelisk crates/game-runtime/src/voile.rs) and copies those DLLs into the game's
#                               prefix before every launch (crates/game-runtime/src/wine/linux_engine.rs, ready()).
#   ./voile-dev.sh on --engine  Also our fexdarwin-run (vendor/voile-lkd-src; ./build-voile.sh engine).
#   ./voile-dev.sh on --render-server
#                               Also our x86_64 render server, the one that drives D3DMetal (vendor/neptune-src;
#                               ./build-render-server-x86_64.sh): it carries the NGX (DLSS -> MetalFX) handler. Flags combine.
#   ./voile-dev.sh off          Removes Voile/current: the next launch runs the release again, its DLLs included.
#   ./voile-dev.sh status       What Obelisk will run.
#
# Applies to every Windows game Obelisk starts on the Linux engine, not only HD2. Quit games before switching.
# A/B in one build: put `guest NPT_PERF=no_d3d12_query_cache` in Voile/current/linux/engine/fexdarwin.env to turn
# the D3D12 query cache off.
set -euo pipefail
ROOT="${0:A:h}"
LIB="$HOME/Library/Application Support/com.zagrios.obelisk/Voile"
DEV="$LIB/current"
ENGINE="$ROOT/vendor/voile-lkd-src/fexdarwin/build/host/fexdarwin-run"
NEPTUNE="$ROOT/vendor/neptune-src/build/client/src/virtio/neptune"
RELEASE="$(/bin/ls -d "$LIB"/v* 2>/dev/null | sort -V | tail -1)"
SERVER="$ROOT/vendor/neptune-src/build/x86_64/prefix"
SERVER_FILES=(bin/virgl_test_server libexec/virgl_render_server lib/libvirglrenderer.1.dylib)

running() { pgrep -x fexdarwin-run >/dev/null && { echo "Quit the game first."; exit 1; }; return 0; }
short() { shasum -a 256 "$1" | cut -c1-12; }

case "${1:-status}" in
  on)
    running
    [[ -n "$RELEASE" ]] || { echo "No Voile release under $LIB"; exit 1; }
    [[ -f "$NEPTUNE/d3d12.dll" ]] || { echo "No Neptune build: ./build-voile.sh neptune"; exit 1; }
    if [[ ! -d "$DEV" ]]; then
      echo "Cloning $(basename "$RELEASE") -> current (APFS clone, almost no disk space)"
      cp -cR "$RELEASE" "$DEV"
    fi
    for dll in d3d11.dll dxgi.dll d3d12.dll; do cp "$NEPTUNE/$dll" "$DEV/linux/windows/$dll"; done
    echo "Our Neptune on: d3d12.dll $(short "$DEV/linux/windows/d3d12.dll"), source $(git -C "$ROOT/vendor/neptune-src" describe --always --dirty)"
    want_engine=0 want_server=0
    for flag in "${@:2}"; do
      case "$flag" in
        --engine) want_engine=1 ;;
        --render-server) want_server=1 ;;
        *) echo "unknown flag: $flag"; exit 2 ;;
      esac
    done
    if (( want_engine )); then
      [[ -x "$ENGINE" ]] || { echo "No engine build: ./build-voile.sh engine"; exit 1; }
      cp "$ENGINE" "$DEV/linux/engine/fexdarwin-run"
      echo "Our engine on: fexdarwin-run $(short "$DEV/linux/engine/fexdarwin-run")"
    else
      cp "$RELEASE/linux/engine/fexdarwin-run" "$DEV/linux/engine/fexdarwin-run"
      echo "Engine: the release's"
    fi
    for f in "${SERVER_FILES[@]}"; do
      if (( want_server )); then
        [[ -f "$SERVER/$f" ]] || { echo "No render server build: ./build-render-server-x86_64.sh"; exit 1; }
        cp "$SERVER/$f" "$DEV/linux/graphics/x86_64/$f"
      else
        cp "$RELEASE/linux/graphics/x86_64/$f" "$DEV/linux/graphics/x86_64/$f"
      fi
    done
    (( want_server )) && echo "Our render server on: virgl_render_server $(short "$DEV/linux/graphics/x86_64/libexec/virgl_render_server")" ||
      echo "Render server: the release's"
    ;;
  off)
    running
    if [[ -d "$DEV" ]]; then rm -rf "$DEV"; echo "Dev runtime removed; Obelisk uses $(basename "$RELEASE")."; else echo "Already off."; fi
    ;;
  status)
    if [[ -d "$DEV" ]]; then
      cmp -s "$DEV/linux/windows/d3d12.dll" "$RELEASE/linux/windows/d3d12.dll" && n="release" || n="ours ($(short "$DEV/linux/windows/d3d12.dll"))"
      cmp -s "$DEV/linux/engine/fexdarwin-run" "$RELEASE/linux/engine/fexdarwin-run" && e="release" || e="ours"
      cmp -s "$DEV/linux/graphics/x86_64/lib/libvirglrenderer.1.dylib" "$RELEASE/linux/graphics/x86_64/lib/libvirglrenderer.1.dylib" && r="release" || r="ours"
      echo "Dev runtime ON: Neptune $n, engine $e, render server $r"
    else
      echo "Release ($(basename "$RELEASE")), nothing of ours"
    fi
    ;;
  *) echo "usage: $0 on [--engine] [--render-server] | off | status"; exit 2 ;;
esac
