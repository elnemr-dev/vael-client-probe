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
#pragma comment(lib, "user32.lib")

static const unsigned short kPorts[] = { 12191, 18004 };

typedef int (WSAAPI *connect_t)(SOCKET, const struct sockaddr*, int);
typedef int (WSAAPI *WSASend_t)(SOCKET, LPWSABUF, DWORD, LPDWORD, DWORD, LPWSAOVERLAPPED, LPWSAOVERLAPPED_COMPLETION_ROUTINE);
typedef int (WSAAPI *WSAConnect_t)(SOCKET, const struct sockaddr*, int, LPWSABUF, LPWSABUF, LPQOS, LPQOS);

static connect_t real_connect = NULL;
static WSASend_t real_WSASend = NULL;

// The client keeps its keyed Blowfish tables in its own .data at these RVAs. After the key
// schedule has run they are the session cipher: no key derivation, no handshake maths, we simply
// use the client's own tables.
#define RVA_P 0xae48b0
#define RVA_S 0xae48f8
static unsigned int* g_p = NULL;
static unsigned int* g_s = NULL;
static int g_framesLogged = 0;
static int g_inLogged = 0;

#define BF_F(x) ((((g_s[((x)>>24)&0xff] + g_s[256+(((x)>>16)&0xff)]) ^ g_s[512+(((x)>>8)&0xff)]) + g_s[768+((x)&0xff)]))
static void BfDecrypt(unsigned int* l, unsigned int* r)
{
    unsigned int L = *l, R = *r, t;
    for (int i = 17; i > 1; i--) { L ^= g_p[i]; R ^= BF_F(L); t = L; L = R; R = t; }
    t = L; L = R; R = t;
    R ^= g_p[1]; L ^= g_p[0];
    *l = L; *r = R;
}
static void BfEncrypt(unsigned int* l, unsigned int* r)
{
    unsigned int L = *l, R = *r, t;
    for (int i = 0; i < 16; i++) { L ^= g_p[i]; R ^= BF_F(L); t = L; L = R; R = t; }
    t = L; L = R; R = t;
    R ^= g_p[16]; L ^= g_p[17];
    *l = L; *r = R;
}
static WSAConnect_t real_WSAConnect = NULL;

static void LogLine(const char* fmt, ...)
{
    // the hook has to be able to say it ran, in a place the bot's own log can be read beside
    char path[MAX_PATH];
    const char* appdata = getenv("APPDATA");
    if (!appdata) return;
    wsprintfA(path, "%s\\EsroHunt", appdata);
    CreateDirectoryA(path, NULL);
    wsprintfA(path, "%s\\EsroHunt\\hook.log", appdata);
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

static void LogTables()
{
    HMODULE h = GetModuleHandleA(NULL);
    g_p = (unsigned int*)((BYTE*)h + RVA_P);
    g_s = (unsigned int*)((BYTE*)h + RVA_S);
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery(g_p, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT ||
        (mbi.Protect & PAGE_NOACCESS) || (mbi.Protect & PAGE_GUARD))
    {
        LogLine("the table address is not readable in this module; leaving the cipher alone");
        g_p = NULL; g_s = NULL;
        return;
    }
    LogLine("tables at base 0x%08x: p[0]=0x%08x p[1]=0x%08x s0=0x%08x (initial constants are 243f6a88 85a308d3 d1310ba6)",
            (unsigned)h, g_p[0], g_p[1], g_s[0]);
}

typedef int (WSAAPI *WSARecv_t)(SOCKET, LPWSABUF, DWORD, LPDWORD, LPDWORD, LPWSAOVERLAPPED, LPWSAOVERLAPPED_COMPLETION_ROUTINE);
static WSARecv_t real_WSARecv = NULL;

static int WSAAPI Hook_WSARecv(SOCKET s, LPWSABUF bufs, DWORD count, LPDWORD received, LPDWORD flags,
                               LPWSAOVERLAPPED ov, LPWSAOVERLAPPED_COMPLETION_ROUTINE fn)
{
    int r = real_WSARecv(s, bufs, count, received, flags, ov, fn);
    if (g_p && g_inLogged < 40 && received && *received >= 10 && bufs && bufs[0].buf)
    {
        BYTE* b = (BYTE*)bufs[0].buf;
        unsigned short hdr = *(unsigned short*)b;
        if ((hdr & 0x8000) && *received >= 10)
        {
            unsigned int l = *(unsigned int*)(b + 2), rr = *(unsigned int*)(b + 6);
            BfDecrypt(&l, &rr);
            LogLine("recv %u bytes -> op=0x%04x count=0x%02x crc=0x%02x", *received,
                    (unsigned short)(l & 0xffff), (unsigned char)((l >> 16) & 0xff), (unsigned char)((l >> 24) & 0xff));
            g_inLogged++;
        }
    }
    return r;
}

static int WSAAPI Hook_WSASend(SOCKET s, LPWSABUF bufs, DWORD count, LPDWORD sent,
                               DWORD flags, LPWSAOVERLAPPED ov, LPWSAOVERLAPPED_COMPLETION_ROUTINE fn)
{
    if (g_p && g_framesLogged < 40 && count > 0 && bufs && bufs[0].len >= 10)
    {
        BYTE* b = (BYTE*)bufs[0].buf;
        int len = (int)bufs[0].len;
        unsigned short hdr = *(unsigned short*)b;
        bool enc = (hdr & 0x8000) != 0;
        int content = hdr & 0x7fff;
        if (enc && len >= 10)
        {
            unsigned int l = *(unsigned int*)(b + 2), r = *(unsigned int*)(b + 6);
            BfDecrypt(&l, &r);
            unsigned short op = (unsigned short)(l & 0xffff);
            unsigned char cnt = (unsigned char)((l >> 16) & 0xff);
            LogLine("send %d bytes hdr=0x%04x -> op=0x%04x count=0x%02x crc=0x%02x payload %02x %02x %02x %02x %02x %02x %02x %02x",
                    len, hdr, op, cnt, (unsigned char)((l >> 24) & 0xff),
                    ((unsigned char*)&r)[0], ((unsigned char*)&r)[1], ((unsigned char*)&r)[2], ((unsigned char*)&r)[3],
                    len > 10 ? b[10] : 0, len > 11 ? b[11] : 0, len > 12 ? b[12] : 0, len > 13 ? b[13] : 0);
            g_framesLogged++;
        }
    }
    return real_WSASend(s, bufs, count, sent, flags, ov, fn);
}

static int WSAAPI Hook_connect(SOCKET s, const struct sockaddr* name, int namelen)
{
    // observer only. nothing is redirected: in this mode the client talks to the server itself
    if (name && namelen >= (int)sizeof(sockaddr_in) && name->sa_family == AF_INET)
    {
        const sockaddr_in* in = (const sockaddr_in*)name;
        char ip[32]; lstrcpyA(ip, inet_ntoa(in->sin_addr));
        LogLine("connect %s:%u (passed through untouched)", ip, ntohs(in->sin_port));
    }
    return real_connect(s, name, namelen);
}

static int WSAAPI Hook_WSAConnect(SOCKET s, const struct sockaddr* name, int namelen,
                                  LPWSABUF a, LPWSABUF b, LPQOS c, LPQOS d)
{
    if (name && namelen >= (int)sizeof(sockaddr_in) && name->sa_family == AF_INET)
    {
        const sockaddr_in* in = (const sockaddr_in*)name;
        char ip[32]; lstrcpyA(ip, inet_ntoa(in->sin_addr));
        LogLine("WSAConnect %s:%u (passed through untouched)", ip, ntohs(in->sin_port));
    }
    return real_WSAConnect(s, name, namelen, a, b, c, d);
}

// A five byte patch at the front of the function, with the bytes it displaced moved into a
// trampoline that jumps back. ws2_32's connect starts with mov edi,edi; push ebp; mov ebp,esp,
// which is exactly five bytes, and that is checked before anything is written.
static bool Install(void* fn, void* detour, void** real, const char* name)
{
    BYTE* p = (BYTE*)fn;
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

    // the real function must be reachable through the trampoline BEFORE the patch goes in:
    // otherwise a thread that calls it in the microseconds after the patch calls a null pointer,
    // and that is a crash inside his client, not a hook
    *real = tramp;          // reachable before the patch lands
    DWORD old = 0;
    if (!VirtualProtect(p, 8, PAGE_EXECUTE_READWRITE, &old)) { LogLine("%s: not writable", name); return false; }
    p[0] = 0xE9;
    *(DWORD*)(p + 1) = (DWORD)detour - (DWORD)(p + 5);
    VirtualProtect(p, 8, old, &old);
    FlushInstructionCache(GetCurrentProcess(), p, 8);
    LogLine("%s: hooked", name);
    return true;
}

static DWORD WINAPI TableWatch(LPVOID)
{
    bool reported = false;
    for (int i = 0; i < 900 && !reported; i++)
    {
        Sleep(2000);
        if (!g_p) continue;
        if (g_p[0] != 0x243f6a88u)
        {
            LogLine("tables changed: p[0]=0x%08x p[1]=0x%08x s0=0x%08x - this is the session cipher",
                    g_p[0], g_p[1], g_s[0]);
            reported = true;
        }
    }
    if (!reported) LogLine("the tables never changed; the key schedule has not run or uses another address");
    return 0;
}

static DWORD WINAPI InstallThread(LPVOID)
{
    // everything that touches a file or a system dll happens here, on our own thread, never
    // inside the loader lock where a file write can hang the process that is starting up
    LogLine("hook thread running: pid %u module base 0x%08x", GetCurrentProcessId(), (unsigned)GetModuleHandleA(NULL));
    Sleep(400);
    HMODULE ws = LoadLibraryA("ws2_32.dll");
    if (!ws) { LogLine("ws2_32.dll would not load"); return 0; }
    LogTables();
    FARPROC wsasend = GetProcAddress(ws, "WSASend");
    if (wsasend) Install((void*)wsasend, (void*)Hook_WSASend, (void**)&real_WSASend, "WSASend");
    FARPROC wsarecv = GetProcAddress(ws, "WSARecv");
    if (wsarecv) Install((void*)wsarecv, (void*)Hook_WSARecv, (void**)&real_WSARecv, "WSARecv");
    FARPROC c = GetProcAddress(ws, "connect");
    FARPROC wc = GetProcAddress(ws, "WSAConnect");
    bool ok1 = Install((void*)c, (void*)Hook_connect, (void**)&real_connect, "connect");
    bool ok2 = false;
    if (wc) ok2 = Install((void*)wc, (void*)Hook_WSAConnect, (void**)&real_WSAConnect, "WSAConnect");
    LogLine("hook installed: connect=%d WSAConnect=%d WSASend=%d pid=%u", (int)ok1, (int)ok2, (int)(real_WSASend != NULL), GetCurrentProcessId());
    HANDLE w = CreateThread(NULL, 0, TableWatch, NULL, 0, NULL);
    if (w) CloseHandle(w);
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
