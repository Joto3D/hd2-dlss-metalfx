#!/bin/zsh
# Builds Neptune's render server for x86_64 (Intel, run under Rosetta) from vendor/neptune-src, the build Voile ships
# in linux/graphics/x86_64 to drive Apple's D3DMetal. Neptune's own scripts/build-server.sh builds arm64 (DXMT) only.
#
#   ./build-render-server-x86_64.sh     -> vendor/neptune-src/build/x86_64/prefix/{bin,libexec,lib}
#
# libepoxy 1.5.10 comes from the same pinned, checksummed tarball build-server.sh uses, built x86_64 first. Nothing is
# installed: ./voile-dev.sh copies the result into Voile/current when asked.
set -euo pipefail
ROOT="${0:A:h}"
NEPTUNE="${NEPTUNE_SRC:-$ROOT/vendor/neptune-src}"   # NEPTUNE_SRC: another checkout, e.g. a clean one for a release
B="$NEPTUNE/build/x86_64"
PFX="$B/prefix"
DL="$NEPTUNE/build/dl"
EPOXY_URL=https://download.gnome.org/sources/libepoxy/1.5/libepoxy-1.5.10.tar.xz
EPOXY_SHA256=072cda4b59dd098bba8c2363a6247299db1fa89411dc221c8b81b8ee8192e623
export PATH="$ROOT/.venv/bin:/opt/homebrew/bin:$PATH"   # Mako and PyYAML for virglrenderer's generators
mkdir -p "$B" "$DL"

# Meson cross file: Apple's clang targeting x86_64-apple-macos, the same SDK; the result runs under Rosetta.
cat > "$B/cross.ini" <<EOF
[binaries]
c = ['clang', '-arch', 'x86_64']
cpp = ['clang++', '-arch', 'x86_64']
objc = ['clang', '-arch', 'x86_64']
ar = 'ar'
strip = 'strip'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-mmacosx-version-min=13.0']
c_link_args = ['-mmacosx-version-min=13.0']
objc_args = ['-mmacosx-version-min=13.0']

[properties]
needs_exe_wrapper = false

[host_machine]
system = 'darwin'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF

if [[ ! -f "$PFX/lib/libepoxy.0.dylib" ]]; then
  [[ -f "$DL/libepoxy-1.5.10.tar.xz" ]] || curl -fL -o "$DL/libepoxy-1.5.10.tar.xz" "$EPOXY_URL"
  echo "$EPOXY_SHA256  $DL/libepoxy-1.5.10.tar.xz" | shasum -a 256 -c -
  [[ -d "$DL/libepoxy-1.5.10" ]] || tar -xf "$DL/libepoxy-1.5.10.tar.xz" -C "$DL"
  rm -rf "$B/epoxy"
  meson setup "$B/epoxy" "$DL/libepoxy-1.5.10" --cross-file "$B/cross.ini" --prefix="$PFX" -Dtests=false \
    -Dglx=no -Degl=no -Dx11=false --buildtype=release
  ninja -j "${JOBS:-8}" -C "$B/epoxy" && meson install -C "$B/epoxy" >/dev/null
fi

export PKG_CONFIG_LIBDIR="$PFX/lib/pkgconfig"   # only the x86_64 libraries, never Homebrew's arm64 ones
[[ -f "$B/server/build.ninja" ]] || meson setup "$B/server" "$NEPTUNE/virglrenderer" --cross-file "$B/cross.ini" \
  --prefix="$PFX" -Dneptune=true -Dvenus=false -Dvtest=true -Drender-server-mode=process \
  -Drender-server-worker=process -Dtests=false -Dcheck-gl-errors=false --buildtype=release
ninja -j "${JOBS:-8}" -C "$B/server"
meson install -C "$B/server" >/dev/null

# Relative library paths, as Voile's own build has them (@rpath, found beside the binaries), so the files work where
# they are copied, and an ad hoc signature again after the rewrite.
lib="$PFX/lib/libvirglrenderer.1.dylib"
install_name_tool -id @rpath/libvirglrenderer.1.dylib "$lib"
install_name_tool -change "$PFX/lib/libepoxy.0.dylib" @rpath/libepoxy.0.dylib "$lib"
install_name_tool -add_rpath @loader_path "$lib" 2>/dev/null || true
install_name_tool -change "$PFX/lib/libvirglrenderer.1.dylib" @rpath/libvirglrenderer.1.dylib "$PFX/bin/virgl_test_server"
install_name_tool -add_rpath @executable_path/../lib "$PFX/bin/virgl_test_server" 2>/dev/null || true
install_name_tool -id @rpath/libepoxy.0.dylib "$PFX/lib/libepoxy.0.dylib"
for f in "$lib" "$PFX/lib/libepoxy.0.dylib" "$PFX/bin/virgl_test_server" "$PFX/libexec/virgl_render_server"; do
  codesign -s - -f "$f" 2>/dev/null
done
file "$PFX/bin/virgl_test_server" "$PFX/libexec/virgl_render_server" "$PFX/lib/libvirglrenderer.1.dylib"
otool -L "$PFX/bin/virgl_test_server" "$lib" | grep -v "/usr/lib\|/System"
