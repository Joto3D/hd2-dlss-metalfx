/* nvapi64.dll probe for the Voile Linux engine (Neptune). Answers the handful of NvAPI calls a game
 * makes to identify an NVIDIA GPU and driver, consistent with Neptune's NPT_DEBUG=nvidia_identity
 * (GeForce RTX 4070, driver 581.80 = UMD 35.0.15.8180). Every other function is reported as not
 * implemented (NULL), so games fall back from NVIDIA-only paths (shader extensions, Reflex, ...).
 * Each interface id asked for is logged once to nvprobe.log. */
#include <stdint.h>
#include <string.h>
#include "probe_log.h"

typedef int NvAPI_Status;
#define NVAPI_OK 0
#define NVAPI_ERROR (-1)
#define NVAPI_INVALID_ARGUMENT (-5)
#define NVAPI_INCOMPATIBLE_STRUCT_VERSION (-9)

static char gpu_tag; /* the one physical GPU handle points here */

static NvAPI_Status __cdecl nv_Initialize(void) { probe_log("nvapi: Initialize"); return NVAPI_OK; }
static NvAPI_Status __cdecl nv_Unload(void) { return NVAPI_OK; }

static NvAPI_Status __cdecl nv_GetInterfaceVersionString(char *s)
{
    if (!s) return NVAPI_INVALID_ARGUMENT;
    strcpy(s, "NVidia Complete Version 1.10");
    return NVAPI_OK;
}

static NvAPI_Status __cdecl nv_GetErrorMessage(NvAPI_Status st, char *s)
{
    if (!s) return NVAPI_INVALID_ARGUMENT;
    snprintf(s, 64, "NVAPI status %d", st);
    return NVAPI_OK;
}

static NvAPI_Status __cdecl nv_SYS_GetDriverAndBranchVersion(uint32_t *ver, char *branch)
{
    if (!ver || !branch) return NVAPI_INVALID_ARGUMENT;
    *ver = 58180;
    strcpy(branch, "r580_00");
    probe_log("nvapi: SYS_GetDriverAndBranchVersion -> 581.80");
    return NVAPI_OK;
}

static NvAPI_Status __cdecl nv_EnumPhysicalGPUs(void **handles, uint32_t *count)
{
    if (!handles || !count) return NVAPI_INVALID_ARGUMENT;
    handles[0] = &gpu_tag;
    *count = 1;
    probe_log("nvapi: EnumPhysicalGPUs -> 1");
    return NVAPI_OK;
}

static NvAPI_Status __cdecl nv_GPU_GetFullName(void *gpu, char *name)
{
    if (gpu != &gpu_tag || !name) return NVAPI_INVALID_ARGUMENT;
    strcpy(name, "NVIDIA GeForce RTX 4070");
    return NVAPI_OK;
}

struct arch_info { uint32_t version, architecture, implementation, revision; };

static NvAPI_Status __cdecl nv_GPU_GetArchInfo(void *gpu, struct arch_info *a)
{
    if (gpu != &gpu_tag || !a) return NVAPI_INVALID_ARGUMENT;
    if ((a->version & 0xffff) != sizeof *a) return NVAPI_INCOMPATIBLE_STRUCT_VERSION;
    a->architecture = 0x190;  /* AD100 (Ada) */
    a->implementation = 0x04; /* AD104 */
    a->revision = 0xA1;
    probe_log("nvapi: GPU_GetArchInfo -> Ada");
    return NVAPI_OK;
}

static NvAPI_Status __cdecl nv_GPU_GetPCIIdentifiers(void *gpu, uint32_t *dev, uint32_t *subsys, uint32_t *rev,
                                                     uint32_t *ext)
{
    if (gpu != &gpu_tag || !dev || !subsys || !rev || !ext) return NVAPI_INVALID_ARGUMENT;
    *dev = 0x278610DE; *subsys = 0; *rev = 0xA1; *ext = 0x2786;
    return NVAPI_OK;
}

static const struct { uint32_t id; const char *name; void *fn; } table[] = {
    { 0x0150E828, "Initialize", nv_Initialize },
    { 0xD22BDD7E, "Unload", nv_Unload },
    { 0x01053FA5, "GetInterfaceVersionString", nv_GetInterfaceVersionString },
    { 0x6C2D048C, "GetErrorMessage", nv_GetErrorMessage },
    { 0x2926AAAD, "SYS_GetDriverAndBranchVersion", nv_SYS_GetDriverAndBranchVersion },
    { 0xE5AC921F, "EnumPhysicalGPUs", nv_EnumPhysicalGPUs },
    { 0xCEEE8E9F, "GPU_GetFullName", nv_GPU_GetFullName },
    { 0xD8265D24, "GPU_GetArchInfo", nv_GPU_GetArchInfo },
    { 0x2DDFB66E, "GPU_GetPCIIdentifiers", nv_GPU_GetPCIIdentifiers },
};

/* Log each id once: up to 256 distinct ids. */
static volatile LONG seen_n;
static volatile LONG seen[256];

static void note(uint32_t id, const char *name)
{
    for (LONG i = 0; i < seen_n && i < 256; i++) if ((uint32_t)seen[i] == id) return;
    LONG k = InterlockedIncrement(&seen_n) - 1;
    if (k < 256) seen[k] = (LONG)id;
    probe_log("nvapi: QueryInterface 0x%08X %s", id, name ? name : "-> not implemented");
}

__declspec(dllexport) void *__cdecl nvapi_QueryInterface(uint32_t id)
{
    for (size_t i = 0; i < sizeof table / sizeof *table; i++)
        if (table[i].id == id) { note(id, table[i].name); return table[i].fn; }
    note(id, NULL);
    return NULL;
}

__declspec(dllexport) void *__cdecl nvapi_Direct_GetMethod(uint64_t id)
{
    probe_log("nvapi: Direct_GetMethod 0x%llX -> NULL", (unsigned long long)id);
    return NULL;
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r)
{
    (void)h; (void)r;
    if (reason == DLL_PROCESS_ATTACH) probe_log("nvapi64.dll loaded (probe)");
    return TRUE;
}
