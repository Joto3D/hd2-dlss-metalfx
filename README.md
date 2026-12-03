# HELLDIVERS 2: DLSS and frame generation on a Mac, through MetalFX

Experimental. HELLDIVERS 2's own DLSS option, upscaled by Apple's MetalFX, for the game running on Obelisk's Linux
engine (Voile) — tested with [HellForge](https://github.com/Joto3D/HellForge/tree/macos-port)'s offline copy of the
game. The game is not changed: it loads a stand-in NVIDIA NGX core, which forwards DLSS to D3DMetal's own NGX
implementation in Neptune's render server. Optional frame generation, a render-scale slider and a frame-rate box come
with **Neptune Control**, a menu-bar app.

```text
game ─ NGX SDK ─▶ nvngx.dll (ngx/nvngx.c, signed by you)
                    │ NptNgx export of Neptune's d3d12.dll
                    ▼
                  Neptune render server (x86_64) ─▶ D3DMetal NVSDK_NGX_D3D12_* ─▶ MetalFX
```

How it works and why: [docs/dlss-metalfx-bridge.md](docs/dlss-metalfx-bridge.md).

## Install

You need an Apple silicon Mac with Rosetta 2, [Obelisk](https://github.com/Zagrios/Obelisk) in `/Applications`
(opened once, signed in to Steam, with its Voile runtime v26.3.0-26), HELLDIVERS 2 owned on Steam, and about 30 GB free.

```bash
git clone https://github.com/Joto3D/hd2-dlss-metalfx && cd hd2-dlss-metalfx
./install.sh
```

That downloads the prebuilt releases, checks their SHA-256, and:

1. Puts the offline-mode engine ([voile-lkd](https://github.com/Joto3D/voile-lkd/releases)), Neptune with the DLSS
   bridge and the x86_64 render server ([neptune](https://github.com/Joto3D/neptune/releases)) into Obelisk's
   development runtime, `Voile/current`. Every Obelisk Linux-engine game uses that runtime; the files it replaces are
   backed up.
2. Builds **Neptune Control** into `~/Applications` (it needs `swiftc`, from Xcode's command line tools) and opens it.
3. Opens HellForge's setup ([HellForge for macOS](https://github.com/Joto3D/HellForge/releases)). Install, let it
   download the supported game build (about 24 GB), confirm Steam ownership with the QR code, then quit HellForge.

Then, with HellForge closed:

```bash
./install.sh dlss
```

This makes your own signing certificate in `~/Library/Application Support/HellForge/ngx-signing` (it never leaves your
Mac), signs the DLSS core with it ([`osslsigncode`](https://github.com/mtrojnar/osslsigncode), offered from Homebrew),
installs the core in HellForge's prefix only, and adds `~/Applications/HellForge.app` for the Dock. Open HellForge,
press PLAY, and choose DLSS in the game's graphics options. The first DLSS start may stay black for a while as MetalFX
builds its pipelines.

Everything after that is also in Neptune Control's **Install** tab, which runs these commands in Terminal.

| Command | Does |
|---|---|
| `./install.sh status` | Shows what is installed |
| `./install.sh uninstall` | Undoes both steps and restores every replaced file; HellForge and its game copy stay |

Close every Obelisk game and HellForge before installing or uninstalling: the installer refuses otherwise.

## Neptune Control

A menu-bar app (it shows "FPS" there). **Neptune Control…** opens three tabs:

- **Box**: a frame-rate box over the game, even in full screen. It shows frames shown and rendered, frame time, 1% low,
  frame generation, DLSS's render and output size, and a one-minute graph. Size, opacity, lines, drag it or snap it to
  a corner. It shows while a game runs with frame generation or `NPT_FPS_STATS=1`.
- **Performance**:
  - *Render scale*: DLSS's render size as a share of the output, 33–100%. Lower is more FPS and a softer picture. The
    game picks it up when it next chooses its DLSS mode (change DLSS quality once, or restart).
  - *Frame generation*, per game: D3DMetal's frame generator (MetalFX frame interpolation) adds one frame between each
    pair of rendered ones, from DLSS's depth and motion vectors. Shown FPS roughly doubles, with about one frame of extra
    latency. D3DMetal makes one generated frame per rendered frame; there is no 3x or 4x.
  - *Stutter profiler*, per game: Neptune logs every frame over 40 ms with where the time went; the tab sums it up after
    a session. Leave it off otherwise.

  These switches change the game's `user.reg` (backed up first) and only while no game runs; they apply from the next
  start.
- **Install**: what is installed, and `install.sh`'s steps.

Build it yourself with `./app/build.sh`. It needs [Neptune's `ngx-framegen-1`](https://github.com/Joto3D/neptune/releases)
or newer in `Voile/current` for frame generation and the frame-rate box, and the v0.2.0 core for render scale.

## What is where

| Part | Where |
|---|---|
| Neptune changes: the `NptNgx` export, the render server's NGX handler, a per-game GPU identity switch, frame generation and frame-rate stats | [Joto3D/neptune, branch `ngx-metalfx-bridge`](https://github.com/Joto3D/neptune/tree/ngx-metalfx-bridge) |
| The NGX core the game loads | `ngx/nvngx.c` |
| An NvAPI stand-in the game initialises before NGX | `ngx/nvapi64.c` |
| Self-tests of D3DMetal's NGX on a Mac, no game needed | `ngx/host-selftest*.{c,sh}` |
| DXGI identity check, run inside the engine | `ngx/dxgi-id.c` |
| x86_64 render server build | `build-render-server-x86_64.sh` |
| Swapping builds into Obelisk's runtime | `voile-dev.sh` |
| The installer, and its registry step | `install.sh`, `ngx/prefix_reg.py` |
| Neptune Control | `app/NeptuneControl.swift`, `app/build.sh` |

No binaries, signing keys or certificates are in this repository; the releases hold the unsigned core and a prebuilt
Neptune Control (signed ad hoc).

## Layout

The scripts expect this tree:

```text
<this repository>/
  vendor/neptune-src/      git clone -b ngx-metalfx-bridge https://github.com/Joto3D/neptune
  vendor/voile-lkd-src/    git clone -b offline-net-policy https://github.com/Joto3D/voile-lkd   (HellForge needs it)
  vendor/toolchains/llvm-mingw-20260922-ucrt-macos-universal/   llvm-mingw for the Windows DLLs
```

Python with Mako and PyYAML (`.venv/`), meson, ninja, Xcode's command line tools and Rosetta 2.

## Build

```bash
(cd vendor/neptune-src && LLVM_MINGW=../toolchains/llvm-mingw-20260922-ucrt-macos-universal scripts/build-client.sh)
./build-render-server-x86_64.sh       # vendor/neptune-src/build/x86_64/prefix
./ngx/build.sh                        # ngx/out/nvngx.dll, nvapi64.dll
./ngx/host-selftest-eval.sh           # D3DMetal's NGX upscales a test frame; expect 100% non-zero output
```

## Build your own instead

The installer does the following steps with the release builds; they are here for your own builds.

### Sign the core

HELLDIVERS 2's NGX SDK loads only a signed NGX core. Make your own certificate authority and trust it in the one Wine
prefix that should load the core — never in macOS's keychain:

1. `openssl` a root (CA:true) and a code-signing leaf (extendedKeyUsage codeSigning); keep both keys private.
2. `osslsigncode sign -certs <leaf+root.pem> -key <leaf.key> -h sha256 -in ngx/out/nvngx.dll -out nvngx-signed.dll`
3. Add the root to the prefix's `HKLM\Software\Microsoft\SystemCertificates\Root\Certificates\<SHA-1>`:
   `python3 -I ngx/prefix_reg.py on <prefix>/system.reg <root.crt>` writes it into the closed prefix's `system.reg`
   (`Blob` = crypt32's serialized element: property 0x20, 1, DER length, DER).

### Install by hand for HellForge (offline)

With HellForge and every Obelisk game closed:

1. `./voile-dev.sh on --engine --render-server` (applies to every game Obelisk runs on its Linux engine; `off` undoes).
2. In HellForge's prefix: the signed core as `system32\nvngx.dll` and `_nvngx.dll`, `ngx/out/nvapi64.dll` as
   `system32\nvapi64.dll`, and `HKLM\Software\NVIDIA Corporation\Global\NGXCore` `FullPath` = `C:\Windows\System32`
   (`prefix_reg.py` above adds this key too).
3. An NVIDIA identity and MetalFX for HellForge's sessions only: `D3DM_ENABLE_METALFX=1`, `D3DM_VENDOR_ID=0x10DE` and
   `D3DM_DEVICE_ID=0x2786`, one per line, in `~/Library/Application Support/HellForge/graphics.env`. HELLDIVERS 2
   starts DLSS only on an NVIDIA adapter.
4. Play and select DLSS. The first start may stay black while MetalFX builds its pipelines; the world appearing (not
   a grey or black 3D view) is the test.

## Limits

- Not for online play: the stand-in core and the identity are not made for Easy Anti-Cheat, and using them there can
  get an account kicked or banned. The installer sets up HellForge's offline prefix only.
- DLSS super sampling and 2x frame generation only; no ray reconstruction, no 3x or 4x frame generation.
- Tested on one Mac (Apple M4) with Voile v26.3.0-26 and D3DMetal 4.0b2.
- No affiliation with NVIDIA, Apple, Arrowhead, Sony, Zagrios or the HellForge team.

## License

MIT, see [LICENSE](LICENSE). It covers this repository only; the Neptune branch keeps Neptune's own licenses.
