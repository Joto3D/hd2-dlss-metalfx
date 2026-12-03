# DLSS → MetalFX bridge for HELLDIVERS 2 on Voile's Linux engine

Status: built, not yet tested in game (2026-12-02).

- Host self-test (`ngx/host-selftest.sh`): on a D3DMetal device, Init_Ext, capabilities (SuperSampling available) and
  CreateFeature(DLSS) with HD2's settings all return NGX_OK.
- Neptune guest: `NptNgx` export in d3d12.dll (G/npt_ngx.c), NGX subgroup 7 in both npt_transport_defs.h copies.
- Render server: G/../virglrenderer/src/neptune/npt_ngx.c, x86_64 build by `./build-render-server-x86_64.sh`.
- nvngx.dll forwards Init/Create/Evaluate/Release through NptNgx when d3d12.dll has it, else stays a refusing probe.
- Install: `./voile-dev.sh on --engine --render-server` (affects every Obelisk Linux-engine game; `off` reverts).
Sources: `vendor/neptune-src` (G = `mesa/src/virtio/neptune`, H = `virglrenderer/src/neptune`), `ngx/` (probe core).

## Where it stands

- HellForge's offline copy (build 25480438, no anti-cheat) loads a **signed** stand-in NGX core: the core is signed by a
  HellForge-only root trusted in HellForge's Wine prefix alone (`~/Library/Application Support/HellForge/ngx-signing`).
- With `D3DM_ENABLE_METALFX=1`, `D3DM_VENDOR_ID=0x10DE`, `D3DM_DEVICE_ID=0x2786` (HellForge `graphics.env`), the game
  offers DLSS, calls `D3D12_Init_Ext` with a real device and `CreateFeature(DLSS)` 1136x640 → 1920x1080, quality 1.
- The probe fails CreateFeature on purpose. With DLSS saved, the game crashed at start (jump to 0x1). Since the probe
  answers `DLSSOptimalSettingsCallback` / `DLSSGetStatsCallback`, only hands out pointers stored as pointers and has
  spare vtable slots, it starts with DLSS saved and retries CreateFeature about 60 times a second (2026-12-02 20:11).
  Which change fixed the crash is not known: no callback or spare slot was called in that run.

## Design

```text
game ─ NGX SDK ─▶ nvngx.dll (ours, signed, in the guest)
                    │ flattens the parameter set; resources → Neptune ids
                    ▼  GetProcAddress(GetModuleHandle("d3d12.dll"), "NptNgxCall")
                  Neptune d3d12.dll: new group-0 transport subgroup NGX, sent on the
                    command list's own ring (Create/Evaluate) or the device's (Init/Caps)
                    ▼
                  render server (macOS, x86_64, D3DMetal under Rosetta)
                    ids → host ID3D12Device / ID3D12GraphicsCommandList / ID3D12Resource
                    D3DMetal.framework NVSDK_NGX_D3D12_* (dlsym via dmn_framework_path) → MetalFX
```

Why it keeps frame order: Neptune streams command-list calls one by one and the host replays each at once on the
real list (H/npt_ring.c:328-342), lists are ring-ordered (G/npt_overrides_d3d12_list.c:332). An Evaluate sent on
`npt_com_self_ring(list)` is recorded on the host list exactly where the game recorded it.

### Guest: Neptune d3d12.dll

- Transport subgroup `NPT_TRANSPORT_NGX` (7) in both `npt_transport_defs.h` copies: methods INIT, CAPS, CREATE,
  EVALUATE, RELEASE, SHUTDOWN.
- Export `NptNgxCall(op, IUnknown *target, const void *blob, uint32_t size, void *reply, uint32_t reply_size)`
  (d3d12.def, `NPT_API`): target id via `npt_object_get_id`, ring via `npt_com_self_ring(list)` or `npt_tls_get_ring`;
  sender modelled on `npt_dispatch_com_query_version` (G/npt_dispatch.c:63-107). Replies for INIT/CAPS/CREATE.
- Export `NptObjectId(IUnknown *)` so nvngx.dll can turn resources into ids itself.

### Guest: nvngx.dll

- Keeps the parameter store it has. CREATE/EVALUATE: serialise every entry `{key, type, value}`; `Set D3D12Res`
  values become Neptune ids (`NptObjectId`). Feature handles are host-side numbers returned by CREATE.
- Capability Gets answer from the host's CAPS reply (D3DMetal's own SuperSampling.* answers), not invented ones.

### Host: render server (H)

- `case NPT_TRANSPORT_NGX` in `npt_transport_dispatch` (H/npt_dispatch.c:852-898); unknown subgroups are fatal, so
  guest and host must ship together.
- NGX entry points: `dlsym(d3d12_module, "dmn_framework_path")` → `dlopen(NOLOAD)` → `dlsym("NVSDK_NGX_D3D12_*")`,
  as H/npt_d3dmetal_quirks.c:55-80 does.
- Parameters: D3DMetal's `NVSDK_NGX_D3D12_AllocateParameters`, then its object's Set methods, resources looked up with
  `npt_context_lookup_object(..., NPT_OBJECT_TYPE_ID3D12RESOURCE)`; CreateFeature / EvaluateFeature with the host
  list from `NPT_OBJECT_TYPE_ID3D12GRAPHICSCOMMANDLIST`.

## How to tell it works

With DLSS selected and nothing filling its output, the game draws its UI over a flat grey 3D view with a vignette
(seen with the probe refusing CreateFeature). A bridge whose CreateFeature succeeds but whose EvaluateFeature fails
looks the same. Passing means the world appears; until then, play with FSR or XeSS.

## Open questions (in test order)

1. Calling convention: D3DMetal's `NVSDK_NGX_D3D12_*` exports are MS ABI (their prologues save rsi, rdi and
   xmm6-15), as its D3D exports (H/npt_library.h:46-48): call them through `NPT_STDMETHODCALLTYPE` pointers. Its
   `NVSDK_NGX_Parameter` vtable is still to check, with a host-side self-test before wiring the guest.
2. How to rebuild the **x86_64** render server Voile ships (`linux/graphics/x86_64`); `scripts/build-server.sh`
   builds arm64 only.
3. Whether D3DMetal's NGX needs `D3DM_ENABLE_METALFX` on the device it was created with (set via graphics.env).
4. Why the game still reports "Wine Adapter" (it did not stop DLSS from being offered).
