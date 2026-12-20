// Hook.dll - injected into the game client. It does one thing: any outbound connection the
// client makes to the game's ports is sent to this machine instead, where the bot is listening.
// The bot then owns the real connection to the server, so the guard sees one connection from
// one process, and nothing is left on the machine between runs (no hosts edit).
//
// Nothing here reads or writes the game's data. It rewrites the destination address of connect()
// and WSAConnect() and nothing else.

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>

#pragma comment(lib, "ws2_32.lib")

static const unsigned short kPorts[] = { 12191, 18004 };

typedef int (WSAAPI *connect_t)(SOCKET, const struct sockaddr*, int);
typedef int (WSAAPI *WSAConnect_t)(SOCKET, const struct sockaddr*, int, LPWSABUF, LPWSABUF, LPQOS, LPQOS);

static connect_t real_connect = NULL;
static WSAConnect_t real_WSAConnect = NULL;

static void LogLine(const char* fmt, ...)
{
    char path[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("TEMP", path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH - 32) return;
    lstrcatA(path, "\\EsroHunt-hook.log");
    FILE* f = NULL;
    if (fopen_s(&f, path, "a") != 0 || !f) return;
    SYSTEMTIME st; GetLocalTime(&st);
    fprintf(f, "%02d:%02d:%02d ", st.wHour, st.wMinute, st.wSecond);
    va_list ap; va_start(ap, fmt); vfprintf(f, fmt, ap); va_end(ap);
    fprintf(f, "\n");
    fclose(f);
}

static bool ShouldRedirect(const struct sockaddr* name, int namelen, sockaddr_in* out)
{
    if (!name || namelen < (int)sizeof(sockaddr_in)) return false;
    if (name->sa_family != AF_INET) return false;
    const sockaddr_in* in = (const sockaddr_in*)name;
    unsigned short port = ntohs(in->sin_port);
    bool match = false;
    for (int i = 0; i < 2; i++) if (kPorts[i] == port) match = true;
    if (!match) return false;
    unsigned long addr = ntohl(in->sin_addr.s_addr);
    if ((addr >> 24) == 127) return false;          // already this machine
    *out = *in;
    out->sin_addr.s_addr = htonl(0x7F000001);       // 127.0.0.1, same port
    return true;
}

static int WSAAPI Hook_connect(SOCKET s, const struct sockaddr* name, int namelen)
{
    sockaddr_in redirect;
    if (ShouldRedirect(name, namelen, &redirect))
    {
        const sockaddr_in* in = (const sockaddr_in*)name;
        char ip[32]; lstrcpyA(ip, inet_ntoa(in->sin_addr));
        LogLine("connect %s:%u -> 127.0.0.1:%u", ip, ntohs(in->sin_port), ntohs(redirect.sin_port));
        return real_connect(s, (const struct sockaddr*)&redirect, sizeof(redirect));
    }
    return real_connect(s, name, namelen);
}

static int WSAAPI Hook_WSAConnect(SOCKET s, const struct sockaddr* name, int namelen,
                                  LPWSABUF a, LPWSABUF b, LPQOS c, LPQOS d)
{
    sockaddr_in redirect;
    if (ShouldRedirect(name, namelen, &redirect))
    {
        const sockaddr_in* in = (const sockaddr_in*)name;
        char ip[32]; lstrcpyA(ip, inet_ntoa(in->sin_addr));
        LogLine("WSAConnect %s:%u -> 127.0.0.1:%u", ip, ntohs(in->sin_port), ntohs(redirect.sin_port));
        return real_WSAConnect(s, (const struct sockaddr*)&redirect, sizeof(redirect), a, b, c, d);
    }
    return real_WSAConnect(s, name, namelen, a, b, c, d);
}

// A five byte patch at the front of the function, with the bytes it displaced moved into a
// trampoline that jumps back. ws2_32's connect starts with mov edi,edi; push ebp; mov ebp,esp,
// which is exactly five bytes, and that is checked before anything is written.
static bool Install(void** target, void* detour, const char* name)
{
    BYTE* p = (BYTE*)*target;
    if (!p) { LogLine("%s: no address", name); return false; }
    static const BYTE expect[5] = { 0x8B, 0xFF, 0x55, 0x8B, 0xEC };
    if (memcmp(p, expect, 5) != 0)
    {
        LogLine("%s: unexpected prologue %02X %02X %02X %02X %02X, left alone",
                name, p[0], p[1], p[2], p[3], p[4]);
        return false;
    }
    BYTE* tramp = (BYTE*)VirtualAlloc(NULL, 32, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!tramp) { LogLine("%s: no trampoline", name); return false; }
    memcpy(tramp, p, 5);
    tramp[5] = 0xE9;
    *(DWORD*)(tramp + 6) = (DWORD)(p + 5) - (DWORD)(tramp + 10);

    DWORD old = 0;
    if (!VirtualProtect(p, 8, PAGE_EXECUTE_READWRITE, &old)) { LogLine("%s: not writable", name); return false; }
    p[0] = 0xE9;
    *(DWORD*)(p + 1) = (DWORD)detour - (DWORD)(p + 5);
    VirtualProtect(p, 8, old, &old);
    FlushInstructionCache(GetCurrentProcess(), p, 8);
    *target = tramp;
    LogLine("%s: hooked", name);
    return true;
}

static DWORD WINAPI InstallThread(LPVOID)
{
    Sleep(30);
    HMODULE ws = LoadLibraryA("ws2_32.dll");
    if (!ws) { LogLine("ws2_32.dll would not load"); return 0; }
    FARPROC c = GetProcAddress(ws, "connect");
    FARPROC wc = GetProcAddress(ws, "WSAConnect");
    void* pc = (void*)c;
    void* pwc = (void*)wc;
    bool ok1 = Install(&pc, (void*)Hook_connect, "connect");
    real_connect = (connect_t)pc;
    bool ok2 = false;
    if (pwc)
    {
        ok2 = Install(&pwc, (void*)Hook_WSAConnect, "WSAConnect");
        real_WSAConnect = (WSAConnect_t)pwc;
    }
    LogLine("hook installed: connect=%d WSAConnect=%d pid=%u", (int)ok1, (int)ok2, GetCurrentProcessId());
    return 0;
}

BOOL APIENTRY DllMain(HMODULE, DWORD reason, LPVOID)
{
    if (reason == DLL_PROCESS_ATTACH)
    {
        DisableThreadLibraryCalls(GetModuleHandle(NULL));
        HANDLE t = CreateThread(NULL, 0, InstallThread, NULL, 0, NULL);
        if (t) CloseHandle(t);
    }
    return TRUE;
}
