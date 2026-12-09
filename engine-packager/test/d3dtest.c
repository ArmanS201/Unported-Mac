// SPDX-License-Identifier: GPL-3.0-or-later
/* Minimal D3D11 + D3D12 smoke test for the GPTK bundle.
 * Build: x86_64-w64-mingw32-clang -O2 d3dtest.c -o d3dtest.exe -ld3d11 -ld3d12 -ldxgi -lgdi32 -luser32 -ldxguid */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <stdio.h>
#include <d3d11.h>
#include <d3d12.h>
#include <dxgi1_4.h>

static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcW(h, m, w, l); }

int main(void)
{
    IDXGIFactory1 *factory; IDXGIAdapter1 *adapter; DXGI_ADAPTER_DESC1 ad;
    int ok = 1;

    if (FAILED(CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&factory)) ||
        FAILED(IDXGIFactory1_EnumAdapters1(factory, 0, &adapter))) { puts("DXGI: FAIL"); return 1; }
    IDXGIAdapter1_GetDesc1(adapter, &ad);
    printf("DXGI adapter: %ls (vendor %04x, device %04x, %u MB)\n", ad.Description, ad.VendorId,
           ad.DeviceId, (unsigned)(ad.DedicatedVideoMemory >> 20));

    WNDCLASSW wc = { .lpfnWndProc = wndproc, .hInstance = GetModuleHandleW(NULL), .lpszClassName = L"d3dtest" };
    RegisterClassW(&wc);
    HWND hwnd = CreateWindowW(L"d3dtest", L"GPTK D3D test", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                              100, 100, 640, 480, NULL, NULL, wc.hInstance, NULL);

    /* D3D11: device + swapchain + 120 presented frames */
    DXGI_SWAP_CHAIN_DESC sd = { .BufferDesc = { 640, 480, { 60, 1 }, DXGI_FORMAT_R8G8B8A8_UNORM },
        .SampleDesc = { 1, 0 }, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2,
        .OutputWindow = hwnd, .Windowed = TRUE, .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD };
    IDXGISwapChain *sc; ID3D11Device *dev; ID3D11DeviceContext *ctx; D3D_FEATURE_LEVEL fl;
    HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                               D3D11_SDK_VERSION, &sd, &sc, &dev, &fl, &ctx);
    if (SUCCEEDED(hr))
    {
        ID3D11Texture2D *bb; ID3D11RenderTargetView *rtv; MSG msg; int i;
        IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
        ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
        for (i = 0; i < 120 && SUCCEEDED(hr); i++)
        {
            float c[4] = { i / 120.0f, 0.3f, 1.0f - i / 120.0f, 1.0f };
            while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
            ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
            ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, c);
            hr = IDXGISwapChain_Present(sc, 1, 0);
        }
        printf("D3D11: %s (feature level %x, 120 frames presented, hr %#lx)\n",
               SUCCEEDED(hr) ? "OK" : "FAIL", fl, hr);
        if (FAILED(hr)) ok = 0;
    }
    else { printf("D3D11: FAIL hr %#lx\n", hr); ok = 0; }

    /* D3D12: device + command queue + shader model query */
    ID3D12Device *d12; ID3D12CommandQueue *q;
    D3D12_COMMAND_QUEUE_DESC qd = { .Type = D3D12_COMMAND_LIST_TYPE_DIRECT };
    hr = D3D12CreateDevice((IUnknown *)adapter, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&d12);
    if (SUCCEEDED(hr) && SUCCEEDED(hr = ID3D12Device_CreateCommandQueue(d12, &qd, &IID_ID3D12CommandQueue, (void **)&q)))
    {
        D3D12_FEATURE_DATA_SHADER_MODEL sm = { D3D_SHADER_MODEL_6_6 };
        D3D12_FEATURE_DATA_D3D12_OPTIONS5 o5 = {0};
        ID3D12Device_CheckFeatureSupport(d12, D3D12_FEATURE_SHADER_MODEL, &sm, sizeof(sm));
        ID3D12Device_CheckFeatureSupport(d12, D3D12_FEATURE_D3D12_OPTIONS5, &o5, sizeof(o5));
        printf("D3D12: OK (shader model %x, raytracing tier %x)\n", sm.HighestShaderModel, o5.RaytracingTier);
    }
    else { printf("D3D12: FAIL hr %#lx\n", hr); ok = 0; }

    puts(ok ? "RESULT: PASS" : "RESULT: FAIL");
    return !ok;
}
