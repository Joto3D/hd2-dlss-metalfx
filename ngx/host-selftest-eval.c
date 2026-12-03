/* Host-side eval test: does D3DMetal's own NGX (NVSDK_NGX_D3D12_*, running MetalFX) really upscale?
 * Creates real resources (Color 1136x640, Depth, MVs, Output 1920x1080) on a D3DMetal device, fills Color with a known
 * pattern, runs CreateFeature + EvaluateFeature on a real command list, executes, waits on a fence, reads Output back
 * (before and after evaluate) and counts non-zero pixels. Everything D3DMetal exports is MS ABI.
 * Env: EVAL_FMT=8 uses R8G8B8A8_UNORM instead of R16G16B16A16_FLOAT.  Build+run: ngx/host-selftest-eval.sh
 *
 * Vtable indices (d3d12.h order; IUnknown 0..2, ID3D12Object 3..6 GetPrivateData/SetPrivateData/SetPrivateDataInterface/SetName,
 * ID3D12DeviceChild 7 GetDevice):
 *  ID3D12Device: 7 GetNodeCount, 8 CreateCommandQueue, 9 CreateCommandAllocator, 10 CreateGraphicsPSO, 11 CreateComputePSO,
 *    12 CreateCommandList, 13 CheckFeatureSupport, 14 CreateDescriptorHeap, 15 GetDescriptorHandleIncrementSize,
 *    16 CreateRootSignature, 17 CreateCBV, 18 CreateSRV, 19 CreateUAV, 20 CreateRTV, 21 CreateDSV, 22 CreateSampler,
 *    23 CopyDescriptors, 24 CopyDescriptorsSimple, 25 GetResourceAllocationInfo, 26 GetCustomHeapProperties,
 *    27 CreateCommittedResource, 28 CreateHeap, 29 CreatePlacedResource, 30 CreateReservedResource, 31 CreateSharedHandle,
 *    32 OpenSharedHandle, 33 OpenSharedHandleByName, 34 MakeResident, 35 Evict, 36 CreateFence, 37 GetDeviceRemovedReason,
 *    38 GetCopyableFootprints
 *  ID3D12CommandQueue: 8 UpdateTileMappings, 9 CopyTileMappings, 10 ExecuteCommandLists, 11 SetMarker, 12 BeginEvent,
 *    13 EndEvent, 14 Signal, 15 Wait
 *  ID3D12Fence: 8 GetCompletedValue, 9 SetEventOnCompletion, 10 Signal
 *  ID3D12GraphicsCommandList (ID3D12CommandList adds 8 GetType): 9 Close, 10 Reset, 11 ClearState, 12 DrawInstanced,
 *    13 DrawIndexedInstanced, 14 Dispatch, 15 CopyBufferRegion, 16 CopyTextureRegion, 17 CopyResource, 18 CopyTiles,
 *    19 ResolveSubresource, 20 IASetPrimitiveTopology, 21 RSSetViewports, 22 RSSetScissorRects, 23 OMSetBlendFactor,
 *    24 OMSetStencilRef, 25 SetPipelineState, 26 ResourceBarrier
 *  ID3D12Resource: 8 Map, 9 Unmap, 10 GetDesc.   IUnknown: 2 Release */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define MSABI __attribute__((ms_abi))
typedef int32_t HRESULT;
typedef struct { uint32_t a; uint16_t b, c; uint8_t d[8]; } GUID;
typedef int NGXResult;
typedef uint16_t char16_t;

static const GUID IID_Device = { 0x189819f1, 0x1db6, 0x4b57, { 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7 } };
static const GUID IID_Allocator = { 0x6102dee4, 0xaf59, 0x4b09, { 0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24 } };
static const GUID IID_List = { 0x5b160d0f, 0xac1b, 0x4185, { 0x8b, 0xa8, 0xb3, 0xae, 0x42, 0xa5, 0xa4, 0x55 } };
static const GUID IID_Queue = { 0x0ec870a6, 0x5d7e, 0x4c22, { 0x8c, 0xfc, 0x5b, 0xaa, 0xe0, 0x76, 0x16, 0xed } };
static const GUID IID_Fence = { 0x0a753dcf, 0xc4d8, 0x4b91, { 0xad, 0xf6, 0xbe, 0x5a, 0x60, 0xd9, 0x5a, 0x76 } };
static const GUID IID_Resource = { 0x696442be, 0xa72e, 0x4059, { 0xbc, 0x79, 0x5b, 0x5c, 0x98, 0x04, 0x0f, 0xad } };

typedef struct { uint32_t Type, CPUPage, MemPool, CreationNodeMask, VisibleNodeMask; } HEAPPROPS;
typedef struct { uint32_t Dimension; uint64_t Alignment, Width; uint32_t Height; uint16_t Depth, Mips; uint32_t Format;
                 uint32_t SampleCount, SampleQuality, Layout, Flags; } RESDESC;
typedef struct { uint32_t Type, Priority, Flags, NodeMask; } QUEUEDESC;
typedef struct { uint64_t Offset; uint32_t Format, Width, Height, Depth, RowPitch; } FOOTPRINT;
typedef struct { void *res; uint32_t Type; FOOTPRINT fp; } COPYLOC; /* Type 0 = subresource (fp.Offset = index), 1 = placed */
typedef struct { uint32_t Type, Flags; void *res; uint32_t Sub, Before, After; } BARRIER;

#define FMT_UNKNOWN 0
#define FMT_RGBA16F 10
#define FMT_RG16F 34
#define FMT_R32F 41
#define FMT_RGBA8 28
#define ST_COMMON 0
#define ST_UAV 0x8
#define ST_COPY_DEST 0x400
#define ST_COPY_SRC 0x800
#define ST_SRV 0xC0
#define ST_GENERIC_READ 0xAC3

typedef HRESULT (MSABI *PFN_CreateDevice)(void *adapter, int level, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateQueue)(void *dev, const QUEUEDESC *d, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateAllocator)(void *dev, int type, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateList)(void *dev, unsigned mask, int type, void *alloc, void *pso, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateCommitted)(void *dev, const HEAPPROPS *hp, uint32_t hflags, const RESDESC *d, uint32_t state,
                                             const void *clear, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateFence)(void *dev, uint64_t init, uint32_t flags, const GUID *riid, void **out);
typedef void (MSABI *PFN_GetFootprints)(void *dev, const RESDESC *d, unsigned first, unsigned n, uint64_t base, FOOTPRINT *fp,
                                        unsigned *rows, uint64_t *rowsize, uint64_t *total);
typedef void (MSABI *PFN_Exec)(void *q, unsigned n, void *const *lists);
typedef HRESULT (MSABI *PFN_Signal)(void *q, void *fence, uint64_t v);
typedef uint64_t (MSABI *PFN_Completed)(void *fence);
typedef HRESULT (MSABI *PFN_Close)(void *list);
typedef HRESULT (MSABI *PFN_Reset)(void *list, void *alloc, void *pso);
typedef void (MSABI *PFN_CopyTex)(void *list, const COPYLOC *dst, unsigned x, unsigned y, unsigned z, const COPYLOC *src, const void *box);
typedef void (MSABI *PFN_Barrier)(void *list, unsigned n, const BARRIER *b);
typedef HRESULT (MSABI *PFN_Map)(void *res, unsigned sub, const void *range, void **data);
typedef void (MSABI *PFN_Unmap)(void *res, unsigned sub, const void *range);
typedef uint32_t (MSABI *PFN_Release)(void *obj);

typedef NGXResult (MSABI *PFN_Init_Ext)(unsigned long long app, const char16_t *path, void *dev, int sdk, const void *info);
typedef NGXResult (MSABI *PFN_GetParams)(void **out);
typedef NGXResult (MSABI *PFN_CreateFeature)(void *list, int feature, void *params, void **handle);
typedef NGXResult (MSABI *PFN_EvalFeature)(void *list, void *handle, void *params, void *cb);
typedef NGXResult (MSABI *PFN_ReleaseFeature)(void *handle);
typedef void (MSABI *PFN_SetU)(void *p, const char *k, unsigned v);
typedef void (MSABI *PFN_SetI)(void *p, const char *k, int v);
typedef void (MSABI *PFN_SetF)(void *p, const char *k, float v);
typedef void (MSABI *PFN_SetR)(void *p, const char *k, void *res);

static void *must(void *lib, const char *name)
{
    void *f = dlsym(lib, name);
    if (!f) { fprintf(stderr, "FAIL: missing export %s\n", name); exit(2); }
    return f;
}
#define CHECK(what, hr) do { HRESULT h_ = (hr); printf("%-40s -> 0x%08x\n", what, (unsigned)h_); \
    if (h_ < 0) { fprintf(stderr, "FAIL: %s returned 0x%08x\n", what, (unsigned)h_); exit(1); } } while (0)

static void **VT(void *o) { return *(void ***)o; }
static void *dev, *queue, *alloc, *list, *fence;
static uint64_t fence_val;
static int g_fmt = FMT_RGBA16F;
static unsigned g_bpp = 8;

static void gpu_wait(const char *what)
{
    fence_val++;
    CHECK("Queue::Signal", ((PFN_Signal)VT(queue)[14])(queue, fence, fence_val));
    for (int i = 0; i < 20000; i++) { /* 20 s */
        if (((PFN_Completed)VT(fence)[8])(fence) >= fence_val) { printf("  [%s] fence %llu reached\n", what, (unsigned long long)fence_val); return; }
        usleep(1000);
    }
    fprintf(stderr, "FAIL: fence timeout after %s (completed=%llu want=%llu)\n", what,
            (unsigned long long)((PFN_Completed)VT(fence)[8])(fence), (unsigned long long)fence_val);
    exit(1);
}
static void list_close_exec(const char *what)
{
    CHECK("List::Close", ((PFN_Close)VT(list)[9])(list));
    void *l = list;
    ((PFN_Exec)VT(queue)[10])(queue, 1, &l);
    gpu_wait(what);
}
static void list_reset(void) { CHECK("Allocator/List::Reset", ((PFN_Reset)VT(list)[10])(list, alloc, NULL)); }

static void make_tex_desc(RESDESC *d, unsigned w, unsigned h, int fmt, uint32_t flags)
{
    memset(d, 0, sizeof *d);
    d->Dimension = 3; d->Width = w; d->Height = h; d->Depth = 1; d->Mips = 1; d->Format = fmt; d->SampleCount = 1; d->Flags = flags;
}
static void *create_res(const char *name, int heap, const RESDESC *d, uint32_t state)
{
    HEAPPROPS hp = { (uint32_t)heap, 0, 0, 1, 1 };
    void *r = NULL;
    char msg[96]; snprintf(msg, sizeof msg, "CreateCommittedResource(%s)", name);
    CHECK(msg, ((PFN_CreateCommitted)VT(dev)[27])(dev, &hp, 0, d, state, NULL, &IID_Resource, &r));
    return r;
}
static void *create_buffer(const char *name, int heap, uint64_t size, uint32_t state)
{
    RESDESC d; memset(&d, 0, sizeof d);
    d.Dimension = 1; d.Width = size; d.Height = 1; d.Depth = 1; d.Mips = 1; d.Format = FMT_UNKNOWN; d.SampleCount = 1; d.Layout = 1;
    return create_res(name, heap, &d, state);
}
static void barrier(void *res, uint32_t before, uint32_t after)
{
    BARRIER b = { 0, 0, res, 0xffffffffu, before, after };
    ((PFN_Barrier)VT(list)[26])(list, 1, &b);
}

/* Upload tex from an upload buffer. pattern: 0 = zeros, 1 = color pattern. Buffer is intentionally leaked until exit. */
static void upload(void *tex, const RESDESC *d, int pattern)
{
    FOOTPRINT fp; unsigned rows; uint64_t rowsize, total;
    ((PFN_GetFootprints)VT(dev)[38])(dev, d, 0, 1, 0, &fp, &rows, &rowsize, &total);
    void *up = create_buffer("upload", 2, total, ST_GENERIC_READ);
    uint8_t *p = NULL;
    CHECK("Upload::Map", ((PFN_Map)VT(up)[8])(up, 0, NULL, (void **)&p));
    memset(p, 0, total);
    if (pattern) {
        unsigned bpp = g_bpp;
        for (unsigned y = 0; y < fp.Height; y++)
            for (unsigned x = 0; x < fp.Width; x++) {
                uint8_t *px = p + (uint64_t)y * fp.RowPitch + (uint64_t)x * bpp;
                if (g_fmt == FMT_RGBA16F) { /* 0.25..0.75 gradient in R,G, B=0.5, A=1.0 (half floats: 0x3400 .. 0x3A00) */
                    uint16_t *h = (uint16_t *)px;
                    h[0] = (uint16_t)(0x3400 + (x * 0x600) / fp.Width); h[1] = (uint16_t)(0x3400 + (y * 0x600) / fp.Height);
                    h[2] = 0x3800; h[3] = 0x3c00;
                } else { px[0] = (uint8_t)(x * 255 / fp.Width); px[1] = (uint8_t)(y * 255 / fp.Height); px[2] = 128; px[3] = 255; }
            }
    }
    ((PFN_Unmap)VT(up)[9])(up, 0, NULL);
    COPYLOC dst = { tex, 0, { 0 } }, src = { up, 1, fp };
    ((PFN_CopyTex)VT(list)[16])(list, &dst, 0, 0, 0, &src, NULL);
}

/* Copy tex (in COPY_SOURCE) into a fresh readback buffer; returns the buffer + footprint. */
static void *record_readback(void *tex, const RESDESC *d, FOOTPRINT *fp_out, uint64_t *total_out)
{
    unsigned rows; uint64_t rowsize, total;
    ((PFN_GetFootprints)VT(dev)[38])(dev, d, 0, 1, 0, fp_out, &rows, &rowsize, &total);
    void *rb = create_buffer("readback", 3, total, ST_COPY_DEST);
    COPYLOC dst = { rb, 1, *fp_out }, src = { tex, 0, { 0 } };
    ((PFN_CopyTex)VT(list)[16])(list, &dst, 0, 0, 0, &src, NULL);
    *total_out = total;
    return rb;
}
static void analyze(const char *label, void *rb, const FOOTPRINT *fp)
{
    uint8_t *p = NULL;
    CHECK("Readback::Map", ((PFN_Map)VT(rb)[8])(rb, 0, NULL, (void **)&p));
    uint64_t nz = 0, n = (uint64_t)fp->Width * fp->Height;
    for (unsigned y = 0; y < fp->Height; y++)
        for (unsigned x = 0; x < fp->Width; x++) {
            const uint8_t *px = p + (uint64_t)y * fp->RowPitch + (uint64_t)x * g_bpp;
            for (unsigned b = 0; b < g_bpp; b++) if (px[b]) { nz++; break; }
        }
    printf("%s: %llu of %llu pixels non-zero (%.2f%%)\n", label, (unsigned long long)nz, (unsigned long long)n, 100.0 * nz / n);
    unsigned pts[5][2] = { { 0, 0 }, { fp->Width / 4, fp->Height / 4 }, { fp->Width / 2, fp->Height / 2 }, { fp->Width * 3 / 4, fp->Height * 3 / 4 }, { fp->Width - 1, fp->Height - 1 } };
    for (int i = 0; i < 5; i++) {
        const uint8_t *px = p + (uint64_t)pts[i][1] * fp->RowPitch + (uint64_t)pts[i][0] * g_bpp;
        printf("  (%4u,%4u):", pts[i][0], pts[i][1]);
        if (g_fmt == FMT_RGBA16F) { const uint16_t *h = (const uint16_t *)px; printf(" half %04x %04x %04x %04x\n", h[0], h[1], h[2], h[3]); }
        else printf(" %02x %02x %02x %02x\n", px[0], px[1], px[2], px[3]);
    }
    ((PFN_Unmap)VT(rb)[9])(rb, 0, NULL);
}

int main(void)
{
    if (getenv("EVAL_FMT") && atoi(getenv("EVAL_FMT")) == 8) { g_fmt = FMT_RGBA8; g_bpp = 4; }
    printf("color/output format: %s\n", g_fmt == FMT_RGBA16F ? "R16G16B16A16_FLOAT" : "R8G8B8A8_UNORM");
    const char *native = getenv("DMN_LIBRARY");
    void *dmn = native ? dlopen(native, RTLD_NOW | RTLD_LOCAL) : NULL;
    if (!dmn) { fprintf(stderr, "FAIL: d3dmetal-native: %s\n", dlerror()); return 2; }

    CHECK("D3D12CreateDevice", ((PFN_CreateDevice)must(dmn, "D3D12CreateDevice"))(NULL, 0xb000, &IID_Device, &dev));
    QUEUEDESC qd = { 0, 0, 0, 0 }; /* DIRECT */
    CHECK("CreateCommandQueue", ((PFN_CreateQueue)VT(dev)[8])(dev, &qd, &IID_Queue, &queue));
    CHECK("CreateCommandAllocator", ((PFN_CreateAllocator)VT(dev)[9])(dev, 0, &IID_Allocator, &alloc));
    CHECK("CreateCommandList", ((PFN_CreateList)VT(dev)[12])(dev, 0, 0, alloc, NULL, &IID_List, &list));
    CHECK("CreateFence", ((PFN_CreateFence)VT(dev)[36])(dev, 0, 0, &IID_Fence, &fence));

    const char *(*framework_path)(void) = (const char *(*)(void))must(dmn, "dmn_framework_path");
    void *d3dm = dlopen(framework_path(), RTLD_NOW | RTLD_LOCAL | RTLD_NOLOAD);
    if (!d3dm) { fprintf(stderr, "FAIL: D3DMetal.framework not loaded: %s\n", dlerror()); return 2; }
    printf("D3DMetal %s\n", (const char *)must(d3dm, "D3DMetalVersionString"));
    PFN_SetU set_u = (PFN_SetU)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKcj");
    PFN_SetI set_i = (PFN_SetI)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKci");
    PFN_SetF set_f = (PFN_SetF)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKcf");
    PFN_SetR set_r = (PFN_SetR)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKcP14ID3D12Resource");

    /* resources */
    RESDESC dColor, dDepth, dMV, dOut;
    make_tex_desc(&dColor, 1136, 640, g_fmt, 0);
    make_tex_desc(&dDepth, 1136, 640, FMT_R32F, 0);
    make_tex_desc(&dMV, 1136, 640, FMT_RG16F, 0);
    make_tex_desc(&dOut, 1920, 1080, g_fmt, 0x4 /* ALLOW_UNORDERED_ACCESS */);
    void *color = create_res("Color", 1, &dColor, ST_COPY_DEST);
    void *depth = create_res("Depth", 1, &dDepth, ST_COPY_DEST);
    void *mv = create_res("MotionVectors", 1, &dMV, ST_COPY_DEST);
    void *out = create_res("Output", 1, &dOut, ST_COPY_DEST);

    /* phase A: upload color pattern + zeros, transition to shader-read / copy-source */
    upload(color, &dColor, 1); upload(depth, &dDepth, 0); upload(mv, &dMV, 0); upload(out, &dOut, 0);
    barrier(color, ST_COPY_DEST, ST_SRV); barrier(depth, ST_COPY_DEST, ST_SRV); barrier(mv, ST_COPY_DEST, ST_SRV);
    barrier(out, ST_COPY_DEST, ST_COPY_SRC);
    FOOTPRINT fpPre; uint64_t totPre;
    void *rbPre = record_readback(out, &dOut, &fpPre, &totPre);
    barrier(out, ST_COPY_SRC, ST_UAV);
    list_close_exec("upload+readback-before");
    analyze("Output BEFORE evaluate", rbPre, &fpPre);

    /* NGX */
    NGXResult r = ((PFN_Init_Ext)must(d3dm, "NVSDK_NGX_D3D12_Init_Ext"))(102739611ull, u"./", dev, 0x15, NULL);
    printf("NGX Init_Ext -> 0x%08x\n", (unsigned)r);
    if (r != 1) { fprintf(stderr, "FAIL: Init_Ext\n"); return 1; }
    void *params = NULL;
    r = ((PFN_GetParams)must(d3dm, "NVSDK_NGX_D3D12_AllocateParameters"))(&params);
    printf("NGX AllocateParameters(create) -> 0x%08x %p\n", (unsigned)r, params);
    if (r != 1 || !params) { fprintf(stderr, "FAIL: AllocateParameters\n"); return 1; }
    set_u(params, "CreationNodeMask", 1); set_u(params, "VisibilityNodeMask", 1);
    set_u(params, "Width", 1136); set_u(params, "Height", 640); set_u(params, "OutWidth", 1920); set_u(params, "OutHeight", 1080);
    set_i(params, "PerfQualityValue", 1); set_i(params, "DLSS.Feature.Create.Flags", 0x4b); set_i(params, "DLSS.Enable.Output.Subrects", 0);

    list_reset();
    void *handle = NULL;
    r = ((PFN_CreateFeature)must(d3dm, "NVSDK_NGX_D3D12_CreateFeature"))(list, 1, params, &handle);
    printf("NGX CreateFeature -> 0x%08x handle %p\n", (unsigned)r, handle);
    if (r != 1 || !handle) { fprintf(stderr, "FAIL: CreateFeature\n"); return 1; }

    void *ep = NULL;
    r = ((PFN_GetParams)must(d3dm, "NVSDK_NGX_D3D12_AllocateParameters"))(&ep);
    printf("NGX AllocateParameters(eval) -> 0x%08x %p\n", (unsigned)r, ep);
    if (r != 1 || !ep) { fprintf(stderr, "FAIL: AllocateParameters(eval)\n"); return 1; }
    set_r(ep, "Color", color); set_r(ep, "Output", out); set_r(ep, "Depth", depth); set_r(ep, "MotionVectors", mv);
    set_f(ep, "Jitter.Offset.X", 0); set_f(ep, "Jitter.Offset.Y", 0); set_f(ep, "MV.Scale.X", 1); set_f(ep, "MV.Scale.Y", 1);
    set_f(ep, "Sharpness", 0); set_u(ep, "Reset", 1);
    set_u(ep, "DLSS.Render.Subrect.Dimensions.Width", 1136); set_u(ep, "DLSS.Render.Subrect.Dimensions.Height", 640);
    NGXResult re = ((PFN_EvalFeature)must(d3dm, "NVSDK_NGX_D3D12_EvaluateFeature"))(list, handle, ep, NULL);
    printf("NGX EvaluateFeature -> 0x%08x\n", (unsigned)re);
    list_close_exec("create+evaluate");

    /* phase D: read back output */
    list_reset();
    barrier(out, ST_UAV, ST_COPY_SRC);
    FOOTPRINT fpPost; uint64_t totPost;
    void *rbPost = record_readback(out, &dOut, &fpPost, &totPost);
    list_close_exec("readback-after");
    analyze("Output AFTER evaluate", rbPost, &fpPost);

    printf("ReleaseFeature -> 0x%08x\n", (unsigned)((PFN_ReleaseFeature)must(d3dm, "NVSDK_NGX_D3D12_ReleaseFeature"))(handle));
    printf("RESULT: CreateFeature=ok EvaluateFeature=0x%08x\n", (unsigned)re);
    return re == 1 ? 0 : 3;
}
