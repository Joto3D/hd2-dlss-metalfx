/* nvngx.dll probe for the Voile Linux engine (Neptune). Stands in for NVIDIA's NGX core (the driver's
 * nvngx.dll / _nvngx.dll that a game's NGX SDK loads from NGXCore\FullPath), with the same exports as
 * D3DMetal's nvngx-on-metalfx.dll. This probe forwards nothing yet: it reports DLSS as available, logs
 * every call and every parameter the game sets, and fails CreateFeature, so a game falls back to its
 * own upscaler. The log tells what a MetalFX bridge has to answer.
 *
 * NVSDK_NGX_Parameter is a C++ interface compiled by MSVC: overloaded virtuals are grouped and laid out
 * in reverse declaration order (assumed here; each Set/Get logs its slot, so the log confirms it). Gets
 * write only on slots whose size is the same under either order, so a wrong guess can't overrun. */
#include <stdint.h>
#include <string.h>
#include "probe_log.h"

typedef int NGXResult;
#define NGX_OK              0x1
#define NGX_FAIL            ((int)0xBAD00000)
#define NGX_FAIL_NOTSUPP    ((int)0xBAD00001)
#define NGX_FAIL_INVALIDARG ((int)0xBAD00005)

/* ---- parameter store ---- */

enum { NKEYS = 192, KEYLEN = 80 };
static const char *slot_name[17] = {
    "Set void*", "Set D3D12Res", "Set D3D11Res", "Set int", "Set uint", "Set double", "Set float", "Set u64",
    "Get void*", "Get D3D12Res", "Get D3D11Res", "Get int", "Get uint", "Get double", "Get float", "Get u64",
    "Reset",
};

struct entry { char key[KEYLEN]; int slot; uint64_t bits; };
struct param {
    const void *const *vtbl;
    SRWLOCK lock;
    int n, logged;
    struct entry e[NKEYS];
};

static volatile LONG quiet; /* see detailed() */

static struct entry *find(struct param *p, const char *k)
{
    for (int i = 0; i < p->n; i++) if (!strncmp(p->e[i].key, k, KEYLEN - 1)) return &p->e[i];
    return NULL;
}

static void put(struct param *p, int slot, const char *k, uint64_t bits)
{
    if (!k) return;
    AcquireSRWLockExclusive(&p->lock);
    struct entry *e = find(p, k);
    if (!e && p->n < NKEYS) { e = &p->e[p->n++]; strncpy(e->key, k, KEYLEN - 1); e->key[KEYLEN - 1] = 0; }
    if (e) { e->slot = slot; e->bits = bits; }
    int log = p->logged++ < 400 && !quiet;
    ReleaseSRWLockExclusive(&p->lock);
    if (log) probe_log("ngx: param %p %s %s = 0x%llx", (void *)p, slot_name[slot], k, (unsigned long long)bits);
}

/* Capability answers when the game hasn't set the key itself. */
static int cap_default(const char *k, uint64_t *v)
{
    static const struct { const char *k; uint64_t v; } caps[] = {
        { "SuperSampling.Available", 1 },
        { "SuperSampling.NeedsUpdatedDriver", 0 },
        { "SuperSampling.MinDriverVersionMajor", 0 },
        { "SuperSampling.MinDriverVersionMinor", 0 },
        { "SuperSampling.FeatureInitResult", NGX_OK },
        { "SuperSamplingDenoising.Available", 0 },
        { "FrameGeneration.Available", 0 },
        { "FrameInterpolation.Available", 0 },
    };
    for (size_t i = 0; i < sizeof caps / sizeof *caps; i++) if (!strcmp(caps[i].k, k)) { *v = caps[i].v; return 1; }
    return 0;
}

/* The NGX SDK's helpers fetch these two through Get(void*) and call them (NGX_DLSS_GET_OPTIMAL_SETTINGS,
 * NGX_DLSS_GET_STATS). A missing or non-function answer there is a jump to garbage, so the probe gives real ones. */
static uint64_t read_bits(struct param *p, const char *k, uint64_t fallback)
{
    AcquireSRWLockShared(&p->lock);
    struct entry *e = find(p, k);
    uint64_t v = e ? e->bits : fallback;
    ReleaseSRWLockShared(&p->lock);
    return v;
}

static void put(struct param *p, int slot, const char *k, uint64_t bits);
static uint64_t f2b(float f);

/* A render scale the player picked in the Neptune FPS overlay: render_scale=<0.25..1> in
 * %USERPROFILE%\neptune-settings.txt, read whenever the game asks for its render size. 0 when unset. */
static double render_scale_setting(void)
{
    char path[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("USERPROFILE", path, MAX_PATH - 24);
    if (!n || n >= MAX_PATH - 24) return 0.0;
    strcat(path, "\\neptune-settings.txt");
    HANDLE f = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return 0.0;
    char text[512] = "";
    DWORD got = 0;
    ReadFile(f, text, sizeof text - 1, &got, NULL);
    CloseHandle(f);
    text[got] = 0;
    const char *at = strstr(text, "render_scale=");
    if (!at) return 0.0;
    double v = 0.0, frac = 0.1;
    const char *c = at + 13;
    for (; *c >= '0' && *c <= '9'; c++) v = v * 10 + (*c - '0');
    if (*c == '.') for (c++; *c >= '0' && *c <= '9'; c++, frac /= 10) v += (*c - '0') * frac;
    return v >= 0.25 && v <= 1.0 ? v : 0.0;
}

/* Render size for the output size and quality mode, with DLSS's usual ratios (PerfQualityValue: 0 performance,
 * 1 balanced, 2 quality, 3 ultra performance, 4 ultra quality, 5 DLAA), or the overlay's render scale. */
static NGXResult __cdecl optimal_settings(struct param *p)
{
    static const double scale[6] = { 0.5, 0.58, 0.6667, 0.3333, 0.77, 1.0 };
    unsigned w = (unsigned)read_bits(p, "Width", 0), h = (unsigned)read_bits(p, "Height", 0);
    unsigned q = (unsigned)read_bits(p, "PerfQualityValue", 2);
    double f = scale[q < 6 ? q : 2];
    double picked = render_scale_setting();
    if (picked > 0.0) f = picked;
    unsigned ow = (unsigned)(w * f + 0.5), oh = (unsigned)(h * f + 0.5);
    put(p, 4, "OutWidth", ow);
    put(p, 4, "OutHeight", oh);
    put(p, 6, "Sharpness", f2b(0.0f));
    put(p, 4, "DLSS.Get.Dynamic.Max.Render.Width", ow);
    put(p, 4, "DLSS.Get.Dynamic.Max.Render.Height", oh);
    put(p, 4, "DLSS.Get.Dynamic.Min.Render.Width", ow);
    put(p, 4, "DLSS.Get.Dynamic.Min.Render.Height", oh);
    probe_log("ngx: DLSSOptimalSettingsCallback %ux%u quality %u%s -> %ux%u", w, h, q,
              picked > 0.0 ? " (overlay render scale)" : "", ow, oh);
    return NGX_OK;
}

static NGXResult __cdecl get_stats(struct param *p)
{
    put(p, 7, "SizeInBytes", 0);
    probe_log("ngx: DLSSGetStatsCallback -> 0 bytes");
    return NGX_OK;
}

static int pointer_default(const char *k, uint64_t *v)
{
    if (!strcmp(k, "DLSSOptimalSettingsCallback")) { *v = (uintptr_t)optimal_settings; return 1; }
    if (!strcmp(k, "DLSSGetStatsCallback")) { *v = (uintptr_t)get_stats; return 1; }
    return 0;
}

/* A game retries CreateFeature every frame while the probe fails it: full detail for the first attempts only, then a
 * count every 256 calls. Parameter reads in that loop are quieted with it. */
enum { DETAILED_CALLS = 3, SUMMARY_EVERY = 256 };
static volatile LONG create_calls, evaluate_calls;

static int detailed(volatile LONG *calls, const char *what)
{
    LONG n = InterlockedIncrement(calls);
    if (n <= DETAILED_CALLS) return 1;
    InterlockedExchange(&quiet, 1);
    if (n % SUMMARY_EVERY == 0) probe_log("ngx: %s called %ld times (details for the first %d only)", what, n, DETAILED_CALLS);
    return 0;
}

static NGXResult get(struct param *p, int slot, const char *k, void *out)
{
    if (!k || !out) return NGX_FAIL_INVALIDARG;
    uint64_t v = 0;
    AcquireSRWLockShared(&p->lock);
    struct entry *e = find(p, k);
    /* A pointer read only gets a pointer the game stored as one: a number read as a function is a crash. */
    int have = e != NULL && (slot != 8 || e->slot == 0);
    if (have) v = e->bits;
    ReleaseSRWLockShared(&p->lock);
    if (!have) have = slot == 8 ? pointer_default(k, &v) : cap_default(k, &v);
    /* Slots 9 and 14 are 8 vs 4 bytes depending on the vtable order: never write them in the probe. */
    int size = (slot == 11 || slot == 12) ? 4 : (slot == 9 || slot == 14) ? 0 : 8;
    if (!quiet)
        probe_log("ngx: param %p %s %s -> %s 0x%llx", (void *)p, slot_name[slot], k,
                  have && size ? "ok" : "fail", (unsigned long long)v);
    if (!have || !size) return NGX_FAIL;
    memcpy(out, &v, (size_t)size);
    return NGX_OK;
}

static uint64_t f2b(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static uint64_t d2b(double d) { uint64_t u; memcpy(&u, &d, 8); return u; }

static void set_vp(struct param *p, const char *k, void *v)          { put(p, 0, k, (uintptr_t)v); }
static void set_r12(struct param *p, const char *k, void *v)         { put(p, 1, k, (uintptr_t)v); }
static void set_r11(struct param *p, const char *k, void *v)         { put(p, 2, k, (uintptr_t)v); }
static void set_i(struct param *p, const char *k, int v)             { put(p, 3, k, (uint32_t)v); }
static void set_u(struct param *p, const char *k, unsigned v)        { put(p, 4, k, v); }
static void set_d(struct param *p, const char *k, double v)          { put(p, 5, k, d2b(v)); }
static void set_f(struct param *p, const char *k, float v)           { put(p, 6, k, f2b(v)); }
static void set_u64(struct param *p, const char *k, uint64_t v)      { put(p, 7, k, v); }
static NGXResult get_vp(struct param *p, const char *k, void *o)     { return get(p, 8, k, o); }
static NGXResult get_r12(struct param *p, const char *k, void *o)    { return get(p, 9, k, o); }
static NGXResult get_r11(struct param *p, const char *k, void *o)    { return get(p, 10, k, o); }
static NGXResult get_i(struct param *p, const char *k, void *o)      { return get(p, 11, k, o); }
static NGXResult get_u(struct param *p, const char *k, void *o)      { return get(p, 12, k, o); }
static NGXResult get_d(struct param *p, const char *k, void *o)      { return get(p, 13, k, o); }
static NGXResult get_f(struct param *p, const char *k, void *o)      { return get(p, 14, k, o); }
static NGXResult get_u64(struct param *p, const char *k, void *o)    { return get(p, 15, k, o); }
static void reset(struct param *p)
{
    AcquireSRWLockExclusive(&p->lock); p->n = 0; ReleaseSRWLockExclusive(&p->lock);
    probe_log("ngx: param %p Reset", (void *)p);
}

/* Slots past the 17 known ones: a newer interface or a wrong layout logs its slot and fails instead of jumping
 * into whatever follows the table. */
#define SPARE(n) static NGXResult spare##n(void) { probe_log("ngx: parameter object slot %d called (unknown)", n); return NGX_FAIL; }
SPARE(17) SPARE(18) SPARE(19) SPARE(20) SPARE(21) SPARE(22) SPARE(23) SPARE(24)

static const void *const param_vtbl[25] = {
    set_vp, set_r12, set_r11, set_i, set_u, set_d, set_f, set_u64,
    get_vp, get_r12, get_r11, get_i, get_u, get_d, get_f, get_u64,
    reset,
    spare17, spare18, spare19, spare20, spare21, spare22, spare23, spare24,
};

static struct param *param_new(void)
{
    struct param *p = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof *p);
    if (!p) return NULL;
    p->vtbl = param_vtbl;
    InitializeSRWLock(&p->lock);
    return p;
}

static void param_dump(const char *what, struct param *p)
{
    if (!p || p->vtbl != param_vtbl) { probe_log("ngx: %s: foreign parameter object %p", what, (void *)p); return; }
    AcquireSRWLockShared(&p->lock);
    for (int i = 0; i < p->n; i++)
        probe_log("ngx:   %s [%s] %s = 0x%llx", what, slot_name[p->e[i].slot], p->e[i].key,
                  (unsigned long long)p->e[i].bits);
    ReleaseSRWLockShared(&p->lock);
}

/* ---- NGX core exports (D3D12) ---- */

static struct param *shared_params; /* GetParameters / GetCapabilityParameters (legacy: one object) */

static void wlog(const char *what, const wchar_t *w)
{
    char s[260] = "(null)";
    if (w) WideCharToMultiByte(CP_UTF8, 0, w, -1, s, sizeof s, NULL, NULL);
    probe_log("ngx: %s %s", what, s);
}

#define EXPORT __declspec(dllexport)

/* ---- bridge to the render server (Neptune's d3d12.dll NptNgx export, npt_ngx.c) ----
 * Present in our Neptune build only. Without it the core stays a probe: it refuses CreateFeature and the game falls
 * back to its own upscaler. */
enum { BRIDGE_INIT = 0, BRIDGE_CREATE = 1, BRIDGE_EVALUATE = 2, BRIDGE_RELEASE = 3, BRIDGE_KEY_LEN = 64,
       BRIDGE_MAX_PARAMS = 128 };
struct bridge_param { char key[BRIDGE_KEY_LEN]; uint32_t type, pad; uint64_t value; }; /* npt_transport_defs.h */
typedef int (*PFN_NptNgx)(uint32_t op, void *target, uint64_t app_or_handle, int sdk_or_feature,
                          const struct bridge_param *params, uint32_t count, uint64_t *out_handle);
static PFN_NptNgx bridge;
static void *bridge_device;
static volatile LONG bridge_ready;

/* The game holds an NVSDK_NGX_Handle* ({ unsigned Id; }); ours carries the render server's handle after it. */
struct feature_handle { unsigned id; unsigned pad; uint64_t host; };
static volatile LONG next_feature_id;

static void bridge_init(unsigned long long app, void *dev, int sdkver)
{
    InterlockedExchange(&bridge_ready, 0);
    HMODULE d3d12 = GetModuleHandleA("d3d12.dll");
    bridge = d3d12 ? (PFN_NptNgx)(void *)GetProcAddress(d3d12, "NptNgx") : NULL;
    if (!bridge || !dev) {
        probe_log("ngx: bridge off (%s): CreateFeature is refused", bridge ? "no device" : "d3d12.dll has no NptNgx");
        return;
    }
    bridge_device = dev;
    int r = bridge(BRIDGE_INIT, dev, app, sdkver, NULL, 0, NULL);
    probe_log("ngx: bridge Init_Ext on the render server -> 0x%x", (unsigned)r);
    if (r == NGX_OK) InterlockedExchange(&bridge_ready, 1);
}

/* Every value the game set, as the render server rebuilds them on D3DMetal's parameter object. */
static uint32_t bridge_params(struct param *p, struct bridge_param *out)
{
    uint32_t n = 0;
    if (!p || p->vtbl != param_vtbl) return 0;
    AcquireSRWLockShared(&p->lock);
    for (int i = 0; i < p->n && n < BRIDGE_MAX_PARAMS; i++) {
        if (strlen(p->e[i].key) >= BRIDGE_KEY_LEN || p->e[i].slot > 7) continue;
        memset(&out[n], 0, sizeof out[n]);
        strcpy(out[n].key, p->e[i].key);
        out[n].type = (uint32_t)p->e[i].slot; /* Set slots 0-7 are the wire's types, in the same order */
        out[n].value = p->e[i].bits;
        n++;
    }
    ReleaseSRWLockShared(&p->lock);
    return n;
}

EXPORT NGXResult NVSDK_NGX_D3D12_Init(unsigned long long app, const wchar_t *path, void *dev, const void *info,
                                      int sdkver)
{
    probe_log("ngx: D3D12_Init app=%llu dev=%p info=%p sdk=0x%x", app, dev, info, sdkver);
    wlog("  data path", path);
    bridge_init(app, dev, sdkver);
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_Init_Ext(unsigned long long app, const wchar_t *path, void *dev, int sdkver,
                                          const void *info)
{
    probe_log("ngx: D3D12_Init_Ext app=%llu dev=%p sdk=0x%x info=%p", app, dev, sdkver, info);
    wlog("  data path", path);
    bridge_init(app, dev, sdkver);
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_Init_ProjectID(const char *proj, int engine, const char *engver, const wchar_t *path,
                                                void *dev, const void *info, int sdkver)
{
    probe_log("ngx: D3D12_Init_ProjectID proj=%s engine=%d ver=%s dev=%p info=%p sdk=0x%x", proj ? proj : "-",
              engine, engver ? engver : "-", dev, info, sdkver);
    wlog("  data path", path);
    bridge_init(0, dev, sdkver);
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_Shutdown(void) { probe_log("ngx: D3D12_Shutdown"); return NGX_OK; }
EXPORT NGXResult NVSDK_NGX_D3D12_Shutdown1(void *dev) { probe_log("ngx: D3D12_Shutdown1 dev=%p", dev); return NGX_OK; }

static NGXResult give_shared(const char *what, struct param **out)
{
    if (!out) return NGX_FAIL_INVALIDARG;
    if (!shared_params) shared_params = param_new();
    *out = shared_params;
    probe_log("ngx: %s -> %p", what, (void *)shared_params);
    return shared_params ? NGX_OK : NGX_FAIL;
}

EXPORT NGXResult NVSDK_NGX_D3D12_GetParameters(struct param **out) { return give_shared("D3D12_GetParameters", out); }
EXPORT NGXResult NVSDK_NGX_D3D12_GetCapabilityParameters(struct param **out)
{
    return give_shared("D3D12_GetCapabilityParameters", out);
}

EXPORT NGXResult NVSDK_NGX_D3D12_AllocateParameters(struct param **out)
{
    if (!out) return NGX_FAIL_INVALIDARG;
    *out = param_new();
    probe_log("ngx: D3D12_AllocateParameters -> %p", (void *)*out);
    return *out ? NGX_OK : NGX_FAIL;
}

EXPORT NGXResult NVSDK_NGX_D3D12_DestroyParameters(struct param *p)
{
    probe_log("ngx: D3D12_DestroyParameters %p", (void *)p);
    if (p && p != shared_params && p->vtbl == param_vtbl) HeapFree(GetProcessHeap(), 0, p);
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_GetScratchBufferSize(int feature, const struct param *p, size_t *out)
{
    probe_log("ngx: D3D12_GetScratchBufferSize feature=%d params=%p", feature, (const void *)p);
    if (out) *out = 0;
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_CreateFeature(void *cmdlist, int feature, struct param *p, void **out)
{
    if (out) *out = NULL;
    if (bridge_ready && cmdlist && out) {
        static struct bridge_param wire[BRIDGE_MAX_PARAMS];
        static SRWLOCK wire_lock = SRWLOCK_INIT;
        AcquireSRWLockExclusive(&wire_lock);
        uint32_t n = bridge_params(p, wire);
        uint64_t host = 0;
        int r = bridge(BRIDGE_CREATE, cmdlist, 0, feature, wire, n, &host);
        ReleaseSRWLockExclusive(&wire_lock);
        struct feature_handle *h = NULL;
        if (r == NGX_OK && host && (h = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof *h))) {
            h->id = (unsigned)InterlockedIncrement(&next_feature_id);
            h->host = host;
            *out = h;
        }
        if (detailed(&create_calls, "D3D12_CreateFeature"))
            probe_log("ngx: D3D12_CreateFeature list=%p feature=%d (%u params) -> bridge 0x%x handle %p", cmdlist,
                      feature, n, (unsigned)r, (void *)h);
        return h ? NGX_OK : (r == NGX_OK ? NGX_FAIL : r);
    }
    if (detailed(&create_calls, "D3D12_CreateFeature")) {
        probe_log("ngx: D3D12_CreateFeature list=%p feature=%d params=%p -> not supported (probe)", cmdlist, feature,
                  (void *)p);
        param_dump("create", p);
    }
    return NGX_FAIL_NOTSUPP;
}

EXPORT NGXResult NVSDK_NGX_D3D12_ReleaseFeature(void *h)
{
    probe_log("ngx: D3D12_ReleaseFeature %p", h);
    struct feature_handle *f = h;
    if (f && bridge_ready && bridge_device) bridge(BRIDGE_RELEASE, bridge_device, f->host, 0, NULL, 0, NULL);
    if (f) HeapFree(GetProcessHeap(), 0, f);
    return NGX_OK;
}

EXPORT NGXResult NVSDK_NGX_D3D12_EvaluateFeature(void *cmdlist, const void *h, struct param *p, void *cb)
{
    const struct feature_handle *f = h;
    if (bridge_ready && cmdlist && f && f->host) {
        static struct bridge_param wire[BRIDGE_MAX_PARAMS];
        static SRWLOCK wire_lock = SRWLOCK_INIT;
        AcquireSRWLockExclusive(&wire_lock);
        uint32_t n = bridge_params(p, wire);
        int r = bridge(BRIDGE_EVALUATE, cmdlist, f->host, 0, wire, n, NULL);
        ReleaseSRWLockExclusive(&wire_lock);
        if (detailed(&evaluate_calls, "D3D12_EvaluateFeature")) {
            probe_log("ngx: D3D12_EvaluateFeature list=%p handle %u (%u params) -> bridge 0x%x", cmdlist, f->id, n,
                      (unsigned)r);
            param_dump("evaluate", p);
        }
        return r;
    }
    if (detailed(&evaluate_calls, "D3D12_EvaluateFeature")) {
        probe_log("ngx: D3D12_EvaluateFeature list=%p handle=%p params=%p cb=%p", cmdlist, h, (void *)p, cb);
        param_dump("evaluate", p);
    }
    return NGX_FAIL_NOTSUPP;
}

struct feature_req { int supported; unsigned min_arch; char min_os[255]; };

EXPORT NGXResult NVSDK_NGX_D3D12_GetFeatureRequirements(void *adapter, const uint32_t *disc, struct feature_req *out)
{
    probe_log("ngx: D3D12_GetFeatureRequirements adapter=%p sdk=0x%x feature=%u", adapter, disc ? disc[0] : 0,
              disc ? disc[1] : 0);
    if (!out) return NGX_FAIL_INVALIDARG;
    out->supported = 0;      /* NVSDK_NGX_FeatureSupportResult_Supported */
    out->min_arch = 0x160;   /* Turing */
    strcpy(out->min_os, "10.0.0");
    probe_log("ngx:   -> supported, min arch 0x%x, min OS %s", out->min_arch, out->min_os);
    return NGX_OK;
}

/* ---- D3D11: not offered ---- */

#define D3D11_STUB(name) \
    EXPORT NGXResult NVSDK_NGX_D3D11_##name(void) { probe_log("ngx: D3D11_" #name " (not supported)"); return NGX_FAIL_NOTSUPP; }
D3D11_STUB(Init) D3D11_STUB(Init_Ext) D3D11_STUB(Init_ProjectID) D3D11_STUB(Shutdown) D3D11_STUB(Shutdown1)
D3D11_STUB(GetParameters) D3D11_STUB(GetCapabilityParameters) D3D11_STUB(AllocateParameters)
D3D11_STUB(DestroyParameters) D3D11_STUB(GetScratchBufferSize) D3D11_STUB(CreateFeature)
D3D11_STUB(ReleaseFeature) D3D11_STUB(EvaluateFeature) D3D11_STUB(GetFeatureRequirements)

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r)
{
    (void)r;
    if (reason == DLL_PROCESS_ATTACH) {
        char path[MAX_PATH] = "";
        GetModuleFileNameA(h, path, sizeof path);
        probe_log("nvngx probe loaded as %s", path);
    }
    return TRUE;
}
