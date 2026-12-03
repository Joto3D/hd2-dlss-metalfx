/* Host-side self-test for the DLSS -> MetalFX bridge: does D3DMetal's own NGX (its NVSDK_NGX_D3D12_* exports, which
 * run MetalFX) work when a native macOS x86_64 process calls it on a D3DMetal device, the way Neptune's render server
 * would? Creates a device and a command list through d3dmetal-native, then Init_Ext, the capability parameters, and
 * CreateFeature(DLSS) with HELLDIVERS 2's own settings (1136x640 -> 1920x1080, balanced, flags 0x4b).
 *
 * D3DMetal's D3D and NGX exports, and its NVSDK_NGX_Parameter member functions, are MS ABI: every call goes through an
 * ms_abi function pointer. Build and run: ngx/host-selftest.sh */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MSABI __attribute__((ms_abi))
typedef int32_t HRESULT;
typedef struct { uint32_t a; uint16_t b, c; uint8_t d[8]; } GUID;
typedef int NGXResult;
typedef uint16_t char16_t; /* UTF-16, as Windows wchar_t; macOS has no <uchar.h> */
#define NGX_OK 0x1

static const GUID IID_Device = { 0x189819f1, 0x1db6, 0x4b57, { 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7 } };
static const GUID IID_Allocator = { 0x6102dee4, 0xaf59, 0x4b09, { 0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24 } };
static const GUID IID_List = { 0x5b160d0f, 0xac1b, 0x4185, { 0x8b, 0xa8, 0xb3, 0xae, 0x42, 0xa5, 0xa4, 0x55 } };

typedef HRESULT (MSABI *PFN_CreateDevice)(void *adapter, int level, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateAllocator)(void *dev, int type, const GUID *riid, void **out);
typedef HRESULT (MSABI *PFN_CreateList)(void *dev, unsigned mask, int type, void *alloc, void *pso, const GUID *riid, void **out);

typedef NGXResult (MSABI *PFN_Init_Ext)(unsigned long long app, const char16_t *path, void *dev, int sdk, const void *info);
typedef NGXResult (MSABI *PFN_GetParams)(void **out);
typedef NGXResult (MSABI *PFN_CreateFeature)(void *list, int feature, void *params, void **handle);
typedef NGXResult (MSABI *PFN_ReleaseFeature)(void *handle);
typedef void (MSABI *PFN_SetU)(void *p, const char *k, unsigned v);
typedef void (MSABI *PFN_SetI)(void *p, const char *k, int v);
typedef NGXResult (MSABI *PFN_GetI)(void *p, const char *k, int *v);
typedef NGXResult (MSABI *PFN_GetU)(void *p, const char *k, unsigned *v);

static void *must(void *lib, const char *name)
{
    void *f = dlsym(lib, name);
    if (!f) { fprintf(stderr, "missing export %s\n", name); exit(2); }
    return f;
}

int main(void)
{
    const char *native = getenv("DMN_LIBRARY");
    void *dmn = native ? dlopen(native, RTLD_NOW | RTLD_LOCAL) : NULL;
    if (!dmn) { fprintf(stderr, "d3dmetal-native: %s\n", dlerror()); return 2; }

    void *dev = NULL, *alloc = NULL, *list = NULL;
    HRESULT hr = ((PFN_CreateDevice)must(dmn, "D3D12CreateDevice"))(NULL, 0xb000, &IID_Device, &dev);
    printf("D3D12CreateDevice -> 0x%08x device %p\n", (unsigned)hr, dev);
    if (hr < 0 || !dev) return 1;
    void **vtbl = *(void ***)dev;
    hr = ((PFN_CreateAllocator)vtbl[9])(dev, 0, &IID_Allocator, &alloc);
    printf("CreateCommandAllocator -> 0x%08x\n", (unsigned)hr);
    hr = ((PFN_CreateList)vtbl[12])(dev, 0, 0, alloc, NULL, &IID_List, &list);
    printf("CreateCommandList -> 0x%08x list %p\n", (unsigned)hr, list);
    if (hr < 0 || !list) return 1;

    const char *(*framework_path)(void) = (const char *(*)(void))must(dmn, "dmn_framework_path");
    void *d3dm = dlopen(framework_path(), RTLD_NOW | RTLD_LOCAL | RTLD_NOLOAD);
    if (!d3dm) { fprintf(stderr, "D3DMetal.framework not loaded: %s\n", dlerror()); return 2; }
    printf("D3DMetal %s\n", (const char *)must(d3dm, "D3DMetalVersionString"));

    PFN_SetU set_u = (PFN_SetU)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKcj");
    PFN_SetI set_i = (PFN_SetI)must(d3dm, "_ZN19NVSDK_NGX_Parameter3SetEPKci");
    PFN_GetI get_i = (PFN_GetI)must(d3dm, "_ZNK19NVSDK_NGX_Parameter3GetEPKcPi");
    PFN_GetU get_u = (PFN_GetU)must(d3dm, "_ZNK19NVSDK_NGX_Parameter3GetEPKcPj");

    NGXResult r = ((PFN_Init_Ext)must(d3dm, "NVSDK_NGX_D3D12_Init_Ext"))(102739611ull, u"./", dev, 0x15, NULL);
    printf("NVSDK_NGX_D3D12_Init_Ext -> 0x%08x\n", (unsigned)r);

    void *caps = NULL;
    r = ((PFN_GetParams)must(d3dm, "NVSDK_NGX_D3D12_GetCapabilityParameters"))(&caps);
    printf("GetCapabilityParameters -> 0x%08x params %p\n", (unsigned)r, caps);
    if (caps) {
        static const char *keys[] = { "SuperSampling.Available", "SuperSampling.NeedsUpdatedDriver",
                                      "SuperSampling.FeatureInitResult", "FrameGeneration.Available" };
        for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
            int v = -1; unsigned u = 0xffffffffu;
            NGXResult ri = get_i(caps, keys[i], &v), ru = get_u(caps, keys[i], &u);
            printf("  %-36s int 0x%08x=%d  uint 0x%08x=0x%x\n", keys[i], (unsigned)ri, v, (unsigned)ru, u);
        }
    }

    void *params = NULL;
    r = ((PFN_GetParams)must(d3dm, "NVSDK_NGX_D3D12_AllocateParameters"))(&params);
    printf("AllocateParameters -> 0x%08x params %p\n", (unsigned)r, params);
    if (!params) return 1;
    set_u(params, "CreationNodeMask", 1);
    set_u(params, "VisibilityNodeMask", 1);
    set_u(params, "Width", 1136);
    set_u(params, "Height", 640);
    set_u(params, "OutWidth", 1920);
    set_u(params, "OutHeight", 1080);
    set_i(params, "PerfQualityValue", 1);
    set_i(params, "DLSS.Feature.Create.Flags", 0x4b);
    set_i(params, "DLSS.Enable.Output.Subrects", 0);

    void *handle = NULL;
    r = ((PFN_CreateFeature)must(d3dm, "NVSDK_NGX_D3D12_CreateFeature"))(list, 1, params, &handle);
    printf("CreateFeature(SuperSampling) -> 0x%08x handle %p\n", (unsigned)r, handle);
    if (handle) {
        r = ((PFN_ReleaseFeature)must(d3dm, "NVSDK_NGX_D3D12_ReleaseFeature"))(handle);
        printf("ReleaseFeature -> 0x%08x\n", (unsigned)r);
    }
    return 0;
}
