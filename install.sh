#!/bin/zsh
# HellForge on macOS, with DLSS through MetalFX — one installer for everything published with it:
#   Joto3D/voile-lkd (offline-mode engine), Joto3D/neptune (DLSS bridge), Joto3D/HellForge (macOS port), this repository.
#
#   ./install.sh            install: engine, Neptune and render server into Obelisk's runtime, Neptune Control, then
#                           HellForge's setup
#   ./install.sh dlss       after HellForge's setup: DLSS in HellForge's prefix, signed with your own certificate
#   ./install.sh uninstall  undoes both (HellForge itself and its game copy stay; see the README to remove them)
#   ./install.sh status
#
# Offline play only. Never use the DLSS core in Obelisk's online HELLDIVERS 2: Easy Anti-Cheat may kick or ban.
# Everything is checksummed; every file replaced is backed up first; nothing needs administrator rights.
set -euo pipefail

VOILE_VERSION=v26.3.0-26
typeset -A URL SHA
URL[engine]=https://github.com/Joto3D/voile-lkd/releases/download/offline-engine-1/voile-lkd-offline-engine.zip
SHA[engine]=9f489dc0b9e3ce4444b7b215b683923bd284e7837d78398b199ae6221037054c
URL[neptune]=https://github.com/Joto3D/neptune/releases/download/ngx-framegen-1/neptune-ngx-framegen.zip
SHA[neptune]=ef28fff1af4d5f5716b1330f272c15cd868cf52c6c0e08c63d45e316f823dcaf
URL[hellforge]=https://github.com/Joto3D/HellForge/releases/download/macos-0.5.0-1/HellForge-macOS.zip
SHA[hellforge]=2ef75ecc9e3edc1f8b2e4fbbfa5c08c9c8ad6a4dc1316ead961a8887e0ac2115
URL[core]=https://github.com/Joto3D/hd2-dlss-metalfx/releases/download/v0.2.0/hd2-dlss-core.zip
SHA[core]=4028a84ac3470f9951f2af72f77acda441336a63156f8ce91dd1ac0ce412220b

HERE="${0:A:h}"
SUPPORT="$HOME/Library/Application Support"
OBELISK="$SUPPORT/com.zagrios.obelisk"
VOILE="$OBELISK/Voile"
CURRENT="$VOILE/current"
HF="$SUPPORT/HellForge"
PREFIX_ROOT="$HF/prefix"
STATE="$HF/installer"
CACHE="$HOME/Library/Caches/HellForge/installer"
SIGNING="$HF/ngx-signing"
DOCK_APP="$HOME/Applications/HellForge.app"
CONTROL_APP="$HOME/Applications/Neptune Control.app"
RUNTIME_FILES=(linux/engine/fexdarwin-run linux/windows/d3d11.dll linux/windows/dxgi.dll linux/windows/d3d12.dll
               linux/graphics/x86_64/bin/virgl_test_server linux/graphics/x86_64/libexec/virgl_render_server
               linux/graphics/x86_64/lib/libvirglrenderer.1.dylib)
DLSS_DLLS=(nvngx.dll _nvngx.dll nvapi64.dll)

say()  { print -r -- "==> $*" >&2; }
die()  { print -r -- "install.sh: $*" >&2; exit 1; }
ask()  { local a; read -r "a?$1 [y/N] "; [[ $a == [yY]* ]]; }

# ---- checks ----------------------------------------------------------------------------------------------------------

checks() {
  [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || die "this needs a Mac with Apple silicon."
  /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null ||
    die "Rosetta 2 is needed (D3DMetal runs under it): softwareupdate --install-rosetta --agree-to-license"
  [[ -d /Applications/Obelisk.app ]] || die "install Obelisk in /Applications and open it once, signed in to Steam."
  [[ -d "$VOILE/$VOILE_VERSION/linux/engine" ]] ||
    die "Obelisk's Voile runtime $VOILE_VERSION was not found. These builds are made for exactly that version."
  local newest; newest=$(/bin/ls -d "$VOILE"/v* 2>/dev/null | sort -V | tail -1)
  [[ "${newest:t}" == "$VOILE_VERSION" ]] ||
    die "Obelisk now has Voile ${newest:t}; these builds are for $VOILE_VERSION. Wait for a matching release."
}

not_running() {
  pgrep -x fexdarwin-run >/dev/null && die "quit HELLDIVERS 2, HellForge's game and every Obelisk game first."
  return 0
}

# ---- downloads -------------------------------------------------------------------------------------------------------

fetch() { # <name> -> folder with the archive's contents
  local name=$1 zip="$CACHE/${URL[$1]:t}" out="$CACHE/$1"
  mkdir -p "$CACHE"
  if [[ ! -f "$zip" ]] || [[ "$(shasum -a 256 "$zip" | cut -d' ' -f1)" != "${SHA[$name]}" ]]; then
    say "Downloading ${URL[$name]:t}"
    curl -fL --retry 3 -o "$zip.part" "${URL[$name]}" || die "download failed: ${URL[$name]}"
    mv "$zip.part" "$zip"
  fi
  [[ "$(shasum -a 256 "$zip" | cut -d' ' -f1)" == "${SHA[$name]}" ]] || { rm -f "$zip"; die "${zip:t}: checksum mismatch."; }
  rm -rf "$out"; mkdir -p "$out"; ditto -x -k "$zip" "$out"
  print -r -- "$out"
}

# ---- runtime: engine, Neptune, render server -------------------------------------------------------------------------

runtime_install() {
  local engine neptune f src
  engine=$(fetch engine); neptune=$(fetch neptune)
  mkdir -p "$STATE/runtime-backup"
  if [[ -d "$CURRENT" ]]; then
    if [[ ! -f "$STATE/runtime-made" && ! -f "$STATE/runtime-backup/.done" ]]; then
      say "Obelisk already has a development runtime (Voile/current): backing up the files this replaces"
      for f in $RUNTIME_FILES; do
        mkdir -p "$STATE/runtime-backup/${f:h}"; cp -p "$CURRENT/$f" "$STATE/runtime-backup/$f"
      done
      touch "$STATE/runtime-backup/.done"
    fi
  else
    say "Creating Obelisk's development runtime (Voile/current) from $VOILE_VERSION"
    cp -cR "$VOILE/$VOILE_VERSION" "$CURRENT"
    touch "$STATE/runtime-made"
  fi
  cp "$engine/engine/fexdarwin-run" "$CURRENT/linux/engine/fexdarwin-run"
  for f in d3d11.dll dxgi.dll d3d12.dll; do cp "$neptune/neptune/windows/$f" "$CURRENT/linux/windows/$f"; done
  for f in bin/virgl_test_server libexec/virgl_render_server lib/libvirglrenderer.1.dylib; do
    cp "$neptune/neptune/graphics/x86_64/$f" "$CURRENT/linux/graphics/x86_64/$f"
  done
  say "Runtime installed: offline-mode engine, Neptune with the DLSS bridge and frame generation, render server (every Obelisk Linux-engine game uses this runtime; nothing changes for them unless they ask for it)"
}

runtime_uninstall() {
  if [[ -f "$STATE/runtime-made" ]]; then
    rm -rf "$CURRENT" "$STATE/runtime-backup"; rm -f "$STATE/runtime-made"; say "Removed Voile/current: Obelisk runs its release again"
  elif [[ -f "$STATE/runtime-backup/.done" ]]; then
    local f; for f in $RUNTIME_FILES; do cp -p "$STATE/runtime-backup/$f" "$CURRENT/$f"; done
    rm -rf "$STATE/runtime-backup"; say "Restored Voile/current's previous files"
  fi
}

# ---- Neptune Control -------------------------------------------------------------------------------------------------

# The menu-bar app (frame-rate box, render scale, frame generation, stutter profiler, these install steps), built here
# from app/ with swiftc. Inside the app this script has no app/ next to it, and leaves the app alone.
control_install() {
  [[ -x "$HERE/app/build.sh" ]] || return 0
  command -v swiftc >/dev/null || { say "Skipping Neptune Control: swiftc is needed (xcode-select --install)"; return 0; }
  local fresh=0; [[ -e "$CONTROL_APP" ]] || fresh=1
  pkill -x "Neptune Control" 2>/dev/null || true
  say "Building Neptune Control into ~/Applications"
  "$HERE/app/build.sh" "$HOME/Applications" >/dev/null || die "Neptune Control did not build."
  [[ $fresh == 1 ]] && touch "$STATE/control-made"
  open "$CONTROL_APP"
  say "Neptune Control is in the menu bar (FPS): frame-rate box, render scale, frame generation, stutter profiler"
}

# ---- HellForge -------------------------------------------------------------------------------------------------------

hf_install_root() { local r=("$PREFIX_ROOT"/pfx/drive_c/users/*/Documents/HellForge(N/)); print -r -- "${r[1]:-}"; }

hellforge_install() {
  local root; root=$(hf_install_root)
  if [[ -n "$root" && -f "$root/app/app-build.json" ]]; then
    say "HellForge is already installed ($root)"
    return
  fi
  local pkg; pkg=$(fetch hellforge)
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/HellForge Setup"; mv "$pkg/HellForge" "$HOME/Applications/HellForge Setup"
  say "Opening HellForge's setup: install into its prefix, let it download the supported game build (~24 GB) and"
  say "confirm Steam ownership (a QR code for the Steam app on your phone). Then quit HellForge and run: ./install.sh dlss"
  open "$HOME/Applications/HellForge Setup/HellForge.app"
}

dock_app() {
  [[ -e "$DOCK_APP" ]] && return 0
  local launcher; launcher="$(hf_install_root)/app/launcher-macos/HellForge.Launcher"
  [[ -x "$launcher" ]] || return 0
  mkdir -p "$DOCK_APP/Contents/MacOS" "$DOCK_APP/Contents/Resources"
  cat > "$DOCK_APP/Contents/MacOS/HellForge" <<EOF
#!/bin/zsh
launcher="$launcher"
[[ -x "\$launcher" ]] || { osascript -e 'display alert "HellForge is not installed"' >/dev/null; exit 1; }
cd "\${launcher:h}" && exec "\$launcher" "\$@"
EOF
  chmod +x "$DOCK_APP/Contents/MacOS/HellForge"
  cat > "$DOCK_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>HellForge</string><key>CFBundleIdentifier</key><string>dev.hellforge.launcher.local</string>
  <key>CFBundleExecutable</key><string>HellForge</string><key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
EOF
  codesign -s - --force "$DOCK_APP" 2>/dev/null || true
  touch "$STATE/dock-made"
  say "Added $DOCK_APP (drag it to the Dock)"
}

# ---- DLSS ------------------------------------------------------------------------------------------------------------

signing_ready() {
  if ! command -v osslsigncode >/dev/null; then
    command -v brew >/dev/null || die "osslsigncode is needed to sign the DLSS core: install Homebrew, then: brew install osslsigncode"
    ask "osslsigncode (GPL, from Homebrew) is needed to sign the DLSS core. Install it now?" ||
      die "install it with: brew install osslsigncode"
    brew install osslsigncode
  fi
  [[ -f "$SIGNING/leaf.key" && -f "$SIGNING/root.crt" && -f "$SIGNING/leaf.crt" ]] && return
  say "Creating your own signing certificate (it never leaves this Mac): $SIGNING"
  mkdir -p "$SIGNING"; chmod 700 "$SIGNING"
  (
    cd "$SIGNING"; umask 077
    printf '[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=v3\n[dn]\nCN=HellForge Local Test Root (this Mac only)\n[v3]\nbasicConstraints=critical,CA:true,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' > root.cnf
    printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=HellForge Local NGX\n[v3]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=codeSigning\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' > leaf.cnf
    openssl req -x509 -newkey rsa:3072 -sha256 -days 730 -nodes -keyout root.key -out root.crt -config root.cnf 2>/dev/null
    openssl req -new -newkey rsa:3072 -sha256 -nodes -keyout leaf.key -out leaf.csr -config leaf.cnf 2>/dev/null
    openssl x509 -req -in leaf.csr -CA root.crt -CAkey root.key -CAcreateserial -sha256 -days 730 \
      -extfile leaf.cnf -extensions v3 -out leaf.crt 2>/dev/null
    rm -f leaf.csr
  )
}

dlss_install() {
  local root sys32 core f
  root=$(hf_install_root)
  [[ -n "$root" && -f "$root/app/app-build.json" ]] || die "install HellForge first (./install.sh), then run its setup."
  command -v python3 >/dev/null || die "python3 is needed: xcode-select --install"
  sys32="$PREFIX_ROOT/pfx/drive_c/windows/system32"
  [[ -d "$sys32" ]] || die "HellForge's Wine prefix is not set up yet: finish HellForge's setup first."
  core=$(fetch core)
  signing_ready
  say "Signing the DLSS core with your certificate"
  cat "$SIGNING/leaf.crt" "$SIGNING/root.crt" > "$CACHE/chain.pem"
  rm -f "$CACHE/nvngx-signed.dll"
  osslsigncode sign -certs "$CACHE/chain.pem" -key "$SIGNING/leaf.key" -h sha256 -n "HellForge NGX bridge" \
    -in "$core/core/nvngx.dll" -out "$CACHE/nvngx-signed.dll" >/dev/null
  rm -f "$CACHE/chain.pem"
  osslsigncode verify -CAfile "$SIGNING/root.crt" -in "$CACHE/nvngx-signed.dll" 2>&1 | grep -q "Signature verification: ok" ||
    die "the signed core does not verify."

  mkdir -p "$STATE/dlss-backup"
  for f in $DLSS_DLLS; do
    if [[ -f "$sys32/$f" && ! -e "$STATE/dlss-backup/$f" && ! -e "$STATE/dlss-backup/$f.absent" ]]; then
      cp -p "$sys32/$f" "$STATE/dlss-backup/$f"
    elif [[ ! -f "$sys32/$f" ]]; then
      touch "$STATE/dlss-backup/$f.absent"
    fi
  done
  cp "$CACHE/nvngx-signed.dll" "$sys32/nvngx.dll"; cp "$CACHE/nvngx-signed.dll" "$sys32/_nvngx.dll"
  cp "$core/core/nvapi64.dll" "$sys32/nvapi64.dll"

  say "Trusting your certificate in HellForge's prefix only, and pointing NVIDIA's NGX loader at the core"
  [[ -f "$STATE/system.reg.bak" ]] || cp -p "$PREFIX_ROOT/pfx/system.reg" "$STATE/system.reg.bak"
  local added; added=$(python3 -I "$HERE/ngx/prefix_reg.py" on "$PREFIX_ROOT/pfx/system.reg" "$SIGNING/root.crt")
  if [[ -n "$added" ]]; then   # only keys this added are removed on uninstall
    cp "$SIGNING/root.crt" "$STATE/trusted-root.crt"; print -r -- "$added" >> "$STATE/reg-added"
  fi

  # HELLDIVERS 2 starts DLSS only on an NVIDIA adapter: D3DMetal reports one for HellForge's sessions only.
  mkdir -p "$HF"; touch "$HF/graphics.env"
  for f in D3DM_ENABLE_METALFX=1 D3DM_VENDOR_ID=0x10DE D3DM_DEVICE_ID=0x2786; do
    grep -qxF "$f" "$HF/graphics.env" || { print -r -- "$f" >> "$HF/graphics.env"; print -r -- "$f" >> "$STATE/graphics-added"; }
  done
  touch "$STATE/dlss-done"
  dock_app
  say "DLSS is installed for HellForge. Open HellForge, PLAY, and pick DLSS in the game's graphics options."
  say "The first DLSS start can stay black for a while as MetalFX builds its pipelines."
}

dlss_uninstall() {
  [[ -f "$STATE/dlss-done" ]] || return 0
  local sys32="$PREFIX_ROOT/pfx/drive_c/windows/system32" f
  for f in $DLSS_DLLS; do
    if [[ -f "$STATE/dlss-backup/$f" ]]; then cp -p "$STATE/dlss-backup/$f" "$sys32/$f"
    elif [[ -f "$STATE/dlss-backup/$f.absent" ]]; then rm -f "$sys32/$f"; fi
  done
  if [[ -f "$PREFIX_ROOT/pfx/system.reg" && -f "$STATE/reg-added" ]]; then
    python3 -I "$HERE/ngx/prefix_reg.py" off "$PREFIX_ROOT/pfx/system.reg" "$STATE/trusted-root.crt" $(<"$STATE/reg-added") >/dev/null
  fi
  if [[ -f "$STATE/graphics-added" && -f "$HF/graphics.env" ]]; then
    grep -vxF -f "$STATE/graphics-added" "$HF/graphics.env" > "$HF/graphics.env.tmp" || true
    mv "$HF/graphics.env.tmp" "$HF/graphics.env"
    [[ -s "$HF/graphics.env" ]] || rm -f "$HF/graphics.env"
  fi
  rm -rf "$STATE/dlss-backup" "$STATE/dlss-done" "$STATE/trusted-root.crt" "$STATE/reg-added" "$STATE/system.reg.bak" "$STATE/graphics-added"
  say "Removed DLSS from HellForge's prefix (your signing certificate stays in $SIGNING)"
}

# ---- status ----------------------------------------------------------------------------------------------------------

status() {
  local f=0 root; root=$(hf_install_root)
  print "Obelisk:            $([[ -d /Applications/Obelisk.app ]] && echo installed || echo missing)"
  print "Voile runtime:      $(/bin/ls -d "$VOILE"/v* 2>/dev/null | sort -V | tail -1 | xargs -I{} basename {}) (builds are for $VOILE_VERSION)"
  if [[ -d "$CURRENT" ]]; then
    grep -aq FEXDARWIN_NET_POLICY "$CURRENT/linux/engine/fexdarwin-run" && f=1
    print "Voile/current:      present, offline-mode engine $([[ $f == 1 ]] && echo yes || echo no), DLSS bridge $(grep -aq NptNgx "$CURRENT/linux/windows/d3d12.dll" && echo yes || echo no), frame generation $(grep -aq NptFrameGen "$CURRENT/linux/windows/d3d12.dll" && echo yes || echo no)"
  else
    print "Voile/current:      absent (Obelisk runs its release)"
  fi
  print "HellForge:          ${root:-not installed}"
  print "DLSS in HellForge:  $([[ -f "$STATE/dlss-done" ]] && echo installed || echo "not installed")"
  print "Dock app:           $([[ -e "$DOCK_APP" ]] && echo "$DOCK_APP" || echo none)"
  print "Neptune Control:    $([[ -e "$CONTROL_APP" ]] && echo "$CONTROL_APP" || echo none)"
}

# ---- main ------------------------------------------------------------------------------------------------------------

case "${1:-install}" in
  install)   checks; not_running; mkdir -p "$STATE"; runtime_install; control_install; hellforge_install; dock_app ;;
  dlss)      checks; not_running; mkdir -p "$STATE"; dlss_install ;;
  uninstall) not_running; dlss_uninstall; runtime_uninstall
             if [[ -f "$STATE/dock-made" ]]; then rm -rf "$DOCK_APP" "$STATE/dock-made"; fi
             if [[ -f "$STATE/control-made" ]]; then
               pkill -x "Neptune Control" 2>/dev/null || true; rm -rf "$CONTROL_APP" "$STATE/control-made"
             fi
             rmdir "$STATE" 2>/dev/null || true
             say "Done. HellForge and its game copy stay: remove $PREFIX_ROOT and ~/Applications/HellForge Setup to delete them." ;;
  status)    status ;;
  *)         die "usage: ./install.sh [install | dlss | uninstall | status]" ;;
esac
