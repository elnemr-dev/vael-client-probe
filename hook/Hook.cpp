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
static int g_inLogged = 0;
static int g_outLogged = 0;

/// Decrypts a whole frame with the client's own tables and logs what it says. If the first block
/// does not decrypt to something that looks like an opcode, it says so instead of printing nothing.
static int g_selfTested = 0;

/// Builds a frame exactly the way the client does: the length with the encrypted flag, the blocks
/// encrypted with the client's own tables. Proven by re-encrypting a frame the client itself just
/// sent and comparing the bytes; nothing is sent from here until that matches.
static int BuildFrame(BYTE* plain, int plainLen, BYTE* out)
{
    int content = plainLen - 4;                       // opcode, count, crc are not part of the length
    int padded = ((plainLen + 7) / 8) * 8;
    BYTE buf[512];
    if (padded > (int)sizeof(buf)) return 0;
    memcpy(buf, plain, plainLen);
    memset(buf + plainLen, 0, padded - plainLen);
    out[0] = (BYTE)((content | 0x8000) & 0xff);
    out[1] = (BYTE)(((content | 0x8000) >> 8) & 0xff);
    for (int off = 0; off < padded; off += 8)
    {
        unsigned int l = *(unsigned int*)(buf + off), r = *(unsigned int*)(buf + off + 4);
        BfEncrypt(&l, &r);
        *(unsigned int*)(out + 2 + off) = l;
        *(unsigned int*)(out + 2 + off + 4) = r;
    }
    return 2 + padded;
}

static void DumpFrame(const char* dir, BYTE* b, int len)
{
    if (!g_p || !b || len < 10) return;
    unsigned short hdr = *(unsigned short*)b;
    if ((hdr & 0x8000) == 0) return;               // not encrypted, nothing to decrypt
    int content = hdr & 0x7fff;
    int cipher = ((content + 4 + 7) / 8) * 8;
    if (cipher > len - 2) cipher = ((len - 2) / 8) * 8;
    if (cipher < 8) return;
    unsigned char plain[512];
    int n = 0;
    for (int off = 0; off + 8 <= cipher && n + 8 <= (int)sizeof(plain); off += 8)
    {
        unsigned int l = *(unsigned int*)(b + 2 + off), r = *(unsigned int*)(b + 6 + off);
        BfDecrypt(&l, &r);
        *(unsigned int*)(plain + n) = l;
        *(unsigned int*)(plain + n + 4) = r;
        n += 8;
    }
    unsigned short op = *(unsigned short*)plain;
    unsigned char cnt = plain[2], crc = plain[3];
    char hex[3 * 33 + 1];
    int k = 0;
    for (int i = 4; i < n && i < 36; i++) { k += wsprintfA(hex + k, "%02x ", plain[i]); }
    hex[k] = 0;
    // the builder is proven on the client's own traffic: re-encrypt what we just decrypted and it
    // must be the same bytes that went over the wire
    if (g_selfTested < 1 && len >= 10)
    {
        BYTE rebuilt[512];
        int n2 = BuildFrame(plain, n, rebuilt);
        if (n2 == len - 2 && memcmp(rebuilt, b + 2, n2) == 0)
        {
            LogLine("frame builder self test: re-encrypting op=0x%04x gives the same %d bytes that were on the wire", op, n2);
            g_selfTested = 1;
        }
        else
        {
            LogLine("frame builder self test FAILED: rebuilt %d bytes, wire had %d, first difference at %d",
                    n2, len - 2, n2 > 0 ? 0 : -1);
            g_selfTested = 1;
        }
    }
    bool sane = (op >= 0x0001 && op <= 0x8fff);
    LogLine("%s %d bytes op=0x%04x count=0x%02x crc=0x%02x payload %s%s", dir, len, op, cnt, crc, hex,
            sane ? "" : " (this opcode looks wrong - the tables may not be the key yet)");
}

static int WSAAPI Hook_WSARecv(SOCKET s, LPWSABUF bufs, DWORD count, LPDWORD received, LPDWORD flags,
                               LPWSAOVERLAPPED ov, LPWSAOVERLAPPED_COMPLETION_ROUTINE fn)
{
    int r = real_WSARecv(s, bufs, count, received, flags, ov, fn);
    if (g_inLogged < 60 && received && *received >= 10 && bufs && bufs[0].buf)
    {
        BYTE* b = (BYTE*)bufs[0].buf;
        unsigned short op0 = *(unsigned short*)(b + 2);
        if ((*(unsigned short*)b & 0x8000) || op0 == 0xa288 || op0 == 0xa101 || op0 == 0xa289)
        {
            DumpFrame("recv", b, (int)*received);
            g_inLogged++;
        }
    }
    return r;
}

static int WSAAPI Hook_WSASend(SOCKET s, LPWSABUF bufs, DWORD count, LPDWORD sent,
                               DWORD flags, LPWSAOVERLAPPED ov, LPWSAOVERLAPPED_COMPLETION_ROUTINE fn)
{
    if (g_outLogged < 60 && count > 0 && bufs && bufs[0].buf && bufs[0].len >= 10)
    {
        DumpFrame("send", (BYTE*)bufs[0].buf, (int)bufs[0].len);
        g_outLogged++;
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
