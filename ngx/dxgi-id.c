/* Prints what DXGI tells a game about its GPU: vendor and device id through GetDesc and GetDesc1 of every adapter.
 * Checks Neptune's NPT_ADAPTER_VENDOR_ID / NPT_ADAPTER_DEVICE_ID identity switch. Build: x86_64-w64-mingw32-clang. */
#define COBJMACROS
#include <windows.h>
#include <dxgi.h>
#include <stdio.h>

int main(void)
{
    IDXGIFactory1 *factory = NULL;
    HRESULT hr = CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&factory);
    printf("CreateDXGIFactory1 -> 0x%08lx\n", hr);
    if (FAILED(hr)) return 1;
    IDXGIAdapter1 *adapter = NULL;
    for (UINT i = 0; IDXGIFactory1_EnumAdapters1(factory, i, &adapter) == S_OK; i++) {
        DXGI_ADAPTER_DESC desc;
        DXGI_ADAPTER_DESC1 desc1;
        IDXGIAdapter1_GetDesc((IDXGIAdapter *)adapter, &desc);
        IDXGIAdapter1_GetDesc1(adapter, &desc1);
        printf("adapter %u: %ls  GetDesc vendor 0x%04x device 0x%04x  GetDesc1 vendor 0x%04x device 0x%04x\n", i,
               desc1.Description, desc.VendorId, desc.DeviceId, desc1.VendorId, desc1.DeviceId);
        IDXGIAdapter1_Release(adapter);
    }
    IDXGIFactory1_Release(factory);
    return 0;
}
