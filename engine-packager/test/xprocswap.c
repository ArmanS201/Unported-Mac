// SPDX-License-Identifier: GPL-3.0-or-later
/* Cross-process swapchain test for the GPTK bundle (patch 0007).
 * The parent creates a window; a child process creates a D3D11 swapchain on that
 * window and presents into it, like the GPU process of Chromium and Electron
 * applications does when DirectComposition is unavailable.
 * The child must succeed, and the driver of the parent must have been asked to
 * show the child's layer: verify.sh looks for "host_remote_layer" in a
 * WINEDEBUG=+macdrv trace. What ends up on screen cannot be checked from here.
 * Build: x86_64-w64-mingw32-clang -O2 xprocswap.c -o xprocswap.exe -ld3d11 -ldxgi -luser32 -ldxguid */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <d3d11.h>

static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcW(h, m, w, l); }

static int child(HWND hwnd)
{
    DXGI_SWAP_CHAIN_DESC sd = { .BufferDesc = { 640, 480, { 60, 1 }, DXGI_FORMAT_R8G8B8A8_UNORM },
        .SampleDesc = { 1, 0 }, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2,
        .OutputWindow = hwnd, .Windowed = TRUE, .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD };
    IDXGISwapChain *sc; ID3D11Device *dev; ID3D11DeviceContext *ctx; D3D_FEATURE_LEVEL fl;
    ID3D11Texture2D *bb; ID3D11RenderTargetView *rtv; DWORD pid = 0; int i;
    HRESULT hr;

    GetWindowThreadProcessId(hwnd, &pid);
    if (!IsWindow(hwnd) || pid == GetCurrentProcessId()) { puts("CHILD: FAIL (not another process' window)"); return 1; }
    hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                       D3D11_SDK_VERSION, &sd, &sc, &dev, &fl, &ctx);
    if (FAILED(hr)) { printf("CHILD: FAIL swapchain hr %#lx\n", hr); return 1; }
    IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
    ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
    for (i = 0; i < 90 && SUCCEEDED(hr); i++)
    {
        float c[4] = { 0.1f, i / 90.0f, 0.8f, 1.0f };
        ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, c);
        hr = IDXGISwapChain_Present(sc, 1, 0);
    }
    printf("CHILD: %s (90 frames presented on window %p of process %lu, hr %#lx)\n",
           SUCCEEDED(hr) ? "OK" : "FAIL", (void *)hwnd, pid, hr);
    return FAILED(hr);
}

int main(int argc, char **argv)
{
    WNDCLASSW wc = { .lpfnWndProc = wndproc, .hInstance = GetModuleHandleW(NULL), .lpszClassName = L"xprocswap" };
    STARTUPINFOA si = { .cb = sizeof(si) }; PROCESS_INFORMATION pi;
    char cmd[MAX_PATH + 64], exe[MAX_PATH]; DWORD code = 1; HWND hwnd; MSG msg;

    if (argc > 1) return child((HWND)(ULONG_PTR)strtoull(argv[1], NULL, 16));

    RegisterClassW(&wc);
    hwnd = CreateWindowW(L"xprocswap", L"GPTK cross-process swapchain test", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                         120, 120, 640, 480, NULL, NULL, wc.hInstance, NULL);
    GetModuleFileNameA(NULL, exe, sizeof(exe));
    snprintf(cmd, sizeof(cmd), "\"%s\" %llx", exe, (unsigned long long)(ULONG_PTR)hwnd);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) { puts("RESULT: FAIL (CreateProcess)"); return 1; }
    for (;;)
    {
        DWORD r = MsgWaitForMultipleObjects(1, &pi.hProcess, FALSE, 30000, QS_ALLINPUT);
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
        if (r != WAIT_OBJECT_0 + 1) break;
    }
    GetExitCodeProcess(pi.hProcess, &code);
    /* let the driver handle the request the child posted to our window */
    for (int i = 0; i < 50; i++) { while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg); Sleep(10); }
    printf("RESULT: %s\n", code == 0 ? "PASS" : "FAIL");
    return code != 0;
}
