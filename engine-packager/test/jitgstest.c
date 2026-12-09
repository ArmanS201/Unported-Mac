// SPDX-License-Identifier: GPL-3.0-or-later
/* Checks that code a program generates at run time (JIT: Mono, .NET, V8...) can read the
 * TEB through %gs, like code in a PE module can. On macOS that needs Wine to register the
 * memory with Rosetta (patch 0006). Without it, Marshal.GetLastWin32Error() is garbage in
 * every Unity/Mono game.
 * Build: x86_64-w64-mingw32-clang -O1 jitgstest.c -o jitgstest.exe */
#include <windows.h>
#include <stdio.h>
#include <string.h>

typedef unsigned long long (*fn_t)(void);
/* mov eax, gs:[0x68] ; ret          -> TEB.LastErrorValue, what Mono's JIT inlines */
static const unsigned char read_last_error[] = { 0x65,0x8b,0x04,0x25,0x68,0x00,0x00,0x00, 0xc3 };
/* mov rax, gs:[0x48] ; ret          -> TEB.ClientId.UniqueThread */
static const unsigned char read_thread_id[]  = { 0x65,0x48,0x8b,0x04,0x25,0x48,0x00,0x00,0x00, 0xc3 };
static int failures;

static void check(const char *what, unsigned long long got, unsigned long long expected)
{
    printf("%-58s %s (got %llu, expected %llu)\n", what, got == expected ? "ok" : "WRONG", got, expected);
    if (got != expected) failures++;
}

static fn_t code_rwx(const unsigned char *code, size_t len)
{
    unsigned char *p = VirtualAlloc(NULL, 0x10000, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    memcpy(p, code, len);
    return (fn_t)p;
}

/* reserve, commit read-write, write the code, then flip to read-execute (W^X JITs) */
static fn_t code_protect(const unsigned char *code, size_t len)
{
    DWORD old;
    unsigned char *p = VirtualAlloc(NULL, 0x100000, MEM_RESERVE, PAGE_NOACCESS);
    VirtualAlloc(p + 0x20000, 0x1000, MEM_COMMIT, PAGE_READWRITE);
    memcpy(p + 0x20000, code, len);
    VirtualProtect(p + 0x20000, 0x1000, PAGE_EXECUTE_READ, &old);
    return (fn_t)(p + 0x20000);
}

static fn_t f_rwx, f_prot, f_tid;

static DWORD WINAPI thread_proc(void *arg)
{
    SetLastError(4321);
    check("second thread, last error from JIT code", f_rwx(), 4321);
    check("second thread, thread id from JIT code", f_tid(), GetCurrentThreadId());
    return 0;
}

int main(void)
{
    f_rwx = code_rwx(read_last_error, sizeof read_last_error);
    f_prot = code_protect(read_last_error, sizeof read_last_error);
    f_tid = code_rwx(read_thread_id, sizeof read_thread_id);

    SetLastError(1234);
    check("last error from JIT code (execute-read-write alloc)", f_rwx(), 1234);
    check("last error from JIT code (alloc then VirtualProtect)", f_prot(), 1234);
    GetFileAttributesW(L"C:\\this file does not exist.txt");
    check("last error after a failed API call, from JIT code", f_rwx(), ERROR_FILE_NOT_FOUND);
    check("thread id from JIT code", f_tid(), GetCurrentThreadId());
    WaitForSingleObject(CreateThread(NULL, 0, thread_proc, NULL, 0, NULL), INFINITE);

    printf("RESULT: %s\n", failures ? "FAIL" : "PASS");
    fflush(stdout);
    return failures != 0;
}
