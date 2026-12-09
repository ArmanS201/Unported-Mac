// SPDX-License-Identifier: GPL-3.0-or-later
/* Swapchain re-creation test for the GPTK bundle (patch 0008).
 * Chromium and Electron GPU processes create their D3D11 swapchain on a window of another
 * process and re-create it (resize, first show). With Apple's Metal HUD on
 * (MTL_HUD_ENABLED=1), the HUD crashed the main thread of the rendering process for such a
 * layer, which is in no Cocoa window: the process then froze (here: at the second round).
 * argv[1]: "x" (swapchain on another process' window) or "same" (on its own window).
 * Each round creates a device and swapchain, presents 30 frames and releases everything;
 * a watchdog prints HANG and exits if no frame is presented for 10 seconds.
 * Build: x86_64-w64-mingw32-clang -O2 hudswap.c -o hudswap.exe -ld3d11 -ldxgi -luser32 -ldxguid */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <d3d11.h>
static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcW(h, m, w, l); }
static volatile LONG progress;
static DWORD WINAPI watchdog(void *p) { LONG last = -1; for (;;) { Sleep(10000); if (progress == last) { printf("HANG at step %ld\n", last); fflush(stdout); ExitProcess(3); } last = progress; } }
static int rounds(HWND hwnd, int n)
{
    for (int r = 0; r < n; r++)
    {
        DXGI_SWAP_CHAIN_DESC sd = { .BufferDesc = { 640, 480, { 60, 1 }, DXGI_FORMAT_B8G8R8A8_UNORM },
            .SampleDesc = { 1, 0 }, .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2,
            .OutputWindow = hwnd, .Windowed = TRUE, .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD };
        IDXGISwapChain *sc; ID3D11Device *dev; ID3D11DeviceContext *ctx; D3D_FEATURE_LEVEL fl; ID3D11Texture2D *bb; ID3D11RenderTargetView *rtv;
        HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &sd, &sc, &dev, &fl, &ctx);
        if (FAILED(hr)) { printf("round %d: swapchain hr %#lx\n", r, hr); return 1; }
        IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
        ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
        for (int i = 0; i < 30; i++) { float c[4] = { 0.1f, i / 30.0f, 0.8f, 1 }; ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
            ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, c); IDXGISwapChain_Present(sc, 1, 0); InterlockedIncrement(&progress); }
        ID3D11RenderTargetView_Release(rtv); ID3D11Texture2D_Release(bb); ID3D11DeviceContext_ClearState(ctx); ID3D11DeviceContext_Flush(ctx);
        IDXGISwapChain_Release(sc); ID3D11DeviceContext_Release(ctx); ID3D11Device_Release(dev);
        printf("round %d ok\n", r); fflush(stdout); Sleep(200);
    }
    return 0;
}
int main(int argc, char **argv)
{
    WNDCLASSW wc = { .lpfnWndProc = wndproc, .hInstance = GetModuleHandleW(NULL), .lpszClassName = L"hudswap" };
    STARTUPINFOA si = { .cb = sizeof(si) }; PROCESS_INFORMATION pi; char cmd[MAX_PATH + 64], exe[MAX_PATH]; DWORD code = 1; HWND hwnd; MSG msg;
    CreateThread(NULL, 0, watchdog, NULL, 0, NULL);
    if (argc > 2) return rounds((HWND)(ULONG_PTR)strtoull(argv[2], NULL, 16), 4);
    RegisterClassW(&wc);
    hwnd = CreateWindowW(L"hudswap", L"hudswap", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 120, 120, 640, 480, NULL, NULL, wc.hInstance, NULL);
    if (argc > 1 && !strcmp(argv[1], "same")) {
        for (int i = 0; i < 20; i++) { while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg); Sleep(10); }
        code = rounds(hwnd, 4); printf("RESULT: %s\n", code ? "FAIL" : "PASS"); return code; }
    GetModuleFileNameA(NULL, exe, sizeof(exe));
    snprintf(cmd, sizeof(cmd), "\"%s\" child %llx", exe, (unsigned long long)(ULONG_PTR)hwnd);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) { puts("RESULT: FAIL (CreateProcess)"); return 1; }
    for (;;) { DWORD r = MsgWaitForMultipleObjects(1, &pi.hProcess, FALSE, 60000, QS_ALLINPUT);
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg); if (r != WAIT_OBJECT_0 + 1) break; progress++; }
    GetExitCodeProcess(pi.hProcess, &code); printf("RESULT: %s (child exit %lu)\n", code == 0 ? "PASS" : "FAIL", code); return code != 0;
}
