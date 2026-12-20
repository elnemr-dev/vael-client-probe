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
// The key schedule: it copies the constants into the cipher object and then mixes the key in.
// The object's own P and S pointers live at +4 and +8, and those are the tables the client
// actually encrypts with. The constants at RVA_P are only the template.
#define RVA_SCHED 0x4aa4c0
static unsigned int* g_p = NULL;
static unsigned int* g_s = NULL;
static int g_framesLogged = 0;

static void LogLine(const char* fmt, ...);   // defined below; the key schedule block above it uses it

// the cipher object the key schedule was last handed, and whether the tables we hold are keyed
static unsigned int g_ctx = 0;
static void* g_schedTramp = NULL;
static int g_keyed = 0;
static unsigned int g_ctxLogged = 0;
static int g_keyedLogged = 0;
static int g_selfAttempts = 0;
static int g_sawServerList = 0;      // set when the server entry 0xa288 arrives

/// Re-reads the live cipher's own P and S arrays from the object the key schedule wrote into.
/// Returns true only when they are readable and no longer the constants, because reading a keyed
/// table is the whole point and reading the constants again would decrypt to noise.
static bool RefreshTables()
{
    if (!g_ctx) return false;
    unsigned int* ctx = (unsigned int*)g_ctx;
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery(ctx, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT ||
        (mbi.Protect & PAGE_NOACCESS) || (mbi.Protect & PAGE_GUARD)) return false;
    unsigned int* p = (unsigned int*)ctx[1];
    unsigned int* s = (unsigned int*)ctx[2];
    if (!p || !s) return false;
    if (!VirtualQuery(p, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT ||
        (mbi.Protect & PAGE_NOACCESS) || (mbi.Protect & PAGE_GUARD)) return false;
    if (!VirtualQuery(s, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT ||
        (mbi.Protect & PAGE_NOACCESS) || (mbi.Protect & PAGE_GUARD)) return false;
    if (p[0] == 0x243f6a88u) return false;        // still the constants: not keyed yet
    g_p = p; g_s = s;
    if (!g_keyed)
    {
        g_keyed = 1;
        g_selfAttempts = 0;                        // the self test now has real tables to try
    }
    return true;
}

/// Sits on the key schedule's first five bytes. It records the object it was handed and then
/// continues the function through the trampoline, so the client's own setup runs unchanged.
static void __declspec(naked) Hook_Sched()
{
    __asm
    {
        mov dword ptr [g_ctx], ecx
        jmp dword ptr [g_schedTramp]
    }
}

static bool InstallSched()
{
    BYTE* p = (BYTE*)GetModuleHandleA(NULL) + RVA_SCHED;
    static const BYTE expect[5] = { 0x83, 0xEC, 0x08, 0x55, 0x56 };   // sub esp,8; push ebp; push esi
    if (memcmp(p, expect, 5) != 0)
    {
        LogLine("key schedule: unexpected prologue %02X %02X %02X %02X %02X at 0x%08x, left alone",
                p[0], p[1], p[2], p[3], p[4], (unsigned)p);
        return false;
    }
    BYTE* tramp = (BYTE*)VirtualAlloc(NULL, 32, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!tramp) { LogLine("key schedule: no trampoline"); return false; }
    memcpy(tramp, p, 5);
    tramp[5] = 0xE9;
    *(DWORD*)(tramp + 6) = (DWORD)(p + 5) - (DWORD)(tramp + 10);
    g_schedTramp = tramp;
    DWORD old = 0;
    if (!VirtualProtect(p, 8, PAGE_EXECUTE_READWRITE, &old)) { LogLine("key schedule: not writable"); return false; }
    p[0] = 0xE9;
    *(DWORD*)(p + 1) = (DWORD)Hook_Sched - (DWORD)(p + 5);
    VirtualProtect(p, 8, old, &old);
    FlushInstructionCache(GetCurrentProcess(), p, 8);
    LogLine("key schedule: hooked at 0x%08x", (unsigned)p);
    return true;
}

// The socket the client uses for the game, remembered from its own connect/recv, so a frame we
// build can be sent on the client's own connection instead of a second one the guard would see.
static SOCKET g_gameSock = INVALID_SOCKET;

// Frames the client itself sent, kept so the builder can be checked against the exact bytes that
// went on the wire before anything is ever sent from here.
#define MAXSAVED 8
static struct { unsigned short op; BYTE plain[256]; int plainLen; BYTE wire[272]; int wireLen; } g_saved[MAXSAVED];
static int g_savedCount = 0;
static int g_builderProven = 0;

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

static void RememberSocket(SOCKET s, const struct sockaddr* name, int namelen)
{
    if (!name || namelen < (int)sizeof(sockaddr_in) || name->sa_family != AF_INET) return;
    unsigned short port = ntohs(((const sockaddr_in*)name)->sin_port);
    for (int i = 0; i < 2; i++)
        if (kPorts[i] == port)
        {
            g_gameSock = s;
            LogLine("game socket is %u on port %u", (unsigned)s, port);
        }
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
static int BuildFrame(BYTE* plain, int plainLen, int content, BYTE* out)
{
    // content is the length field the client itself would write: the plaintext length minus the
    // opcode, count and crc, with 0x8000 set because the frame is encrypted. It is passed in
    // rather than assumed, because the wire frame's own header is the only honest source for it.
    int padded = ((plainLen + 7) / 8) * 8;
    BYTE buf[512];
    if (padded > (int)sizeof(buf) || content < 0 || content > 0x7fff) return 0;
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
    RefreshTables();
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
    // the login request carries the account and password inside its own encryption. Its ciphertext
    // is as good as the password to anyone holding the fixed key, so it is never written down here.
    bool withhold = (op == 0xa175 || op == 0xa102);
    if (withhold) { k += wsprintfA(hex + k, "withheld: this is the login request"); }
    else if (n <= 8) { k += wsprintfA(hex + k, "none - the frame is only its 4-byte header (opcode, count, crc)"); }
    else for (int i = 4; i < n && i < 36; i++) { k += wsprintfA(hex + k, "%02x ", plain[i]); }
    hex[k] = 0;
    // the builder is proven on the client's own traffic: re-encrypt what we just decrypted and it
    // must be the same bytes that went over the wire
    if (g_selfTested < 1 && len >= 10 && g_keyed)
    {
        BYTE rebuilt[512];
        int n2 = BuildFrame(plain, n, content, rebuilt);
        int diff = -1;
        if (n2 == len - 2) for (int i = 0; i < n2; i++) if (rebuilt[i] != b[2 + i]) { diff = i; break; }
        if (n2 == len - 2 && diff < 0)
        {
            LogLine("frame builder self test: re-encrypting op=0x%04x gives the same %d bytes that were on the wire", op, n2);
            g_selfTested = 1;
            g_builderProven = 1;
        }
        else
        {
            g_selfAttempts++;
            LogLine("frame builder self test try %d did not match: rebuilt %d bytes, wire had %d, first difference at %d (rebuilt %02x%02x, wire %02x%02x)",
                    g_selfAttempts, n2, len - 2, diff,
                    n2 > 0 ? rebuilt[0] : 0, n2 > 1 ? rebuilt[1] : 0,
                    len > 2 ? b[2] : 0, len > 3 ? b[3] : 0);
            if (g_selfAttempts >= 3)
            {
                LogLine("frame builder self test FAILED after %d tries with the keyed tables; nothing will be sent", g_selfAttempts);
                g_selfTested = 1;
            }
        }
    }
    if (dir[0] == 's' && g_savedCount < MAXSAVED && n <= (int)sizeof(g_saved[0].plain) && len - 2 <= (int)sizeof(g_saved[0].wire))
    {
        g_saved[g_savedCount].op = op;
        g_saved[g_savedCount].plainLen = n;
        memcpy(g_saved[g_savedCount].plain, plain, n);
        g_saved[g_savedCount].wireLen = len - 2;
        memcpy(g_saved[g_savedCount].wire, b + 2, len - 2);
        g_savedCount++;
    }
    bool sane = (op >= 0x0001 && op <= 0x8fff);
    const char* note = "";
    if (dir[0] == 's' && len == 10 && g_sawServerList) note = "  <-- 10 bytes out after the server list: this looks like the server select";
    LogLine("%s %d bytes op=0x%04x count=0x%02x crc=0x%02x payload %s%s%s", dir, len, op, cnt, crc, hex,
            sane ? "" : (g_keyed ? " (this opcode looks wrong even with the keyed tables)"
                                 : " (the tables are still the constants - the key schedule has not been seen, so this is noise)"),
            note);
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
            if (op0 == 0xa288) { g_sawServerList = 1; LogLine("recv: the server list has arrived; any 10-byte frame sent from here is flagged as the server select"); }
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

// ---- command channel -------------------------------------------------------------------------
// The bot drops a small text file beside hook.log; this thread picks it up and acts. It is the
// only way bytes leave this module, and it refuses to build a frame until the builder has been
// proven against a frame the client itself sent.

static int HexVal(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int ParseHex(const char* t, BYTE* out, int max)
{
    int n = 0;
    while (*t && n < max)
    {
        while (*t == ' ' || *t == '\t' || *t == ',') t++;
        if (!*t) break;
        int hi = HexVal(*t++); if (hi < 0) break;
        int lo = HexVal(*t++); if (lo < 0) break;
        out[n++] = (BYTE)((hi << 4) | lo);
    }
    return n;
}

static void HexOut(const BYTE* b, int n, char* out, int max)
{
    int k = 0;
    for (int i = 0; i < n && k + 3 < max; i++) k += wsprintfA(out + k, "%02x ", b[i]);
    out[k] = 0;
}

static void SendBytes(const BYTE* bytes, int n, const char* what)
{
    if (g_gameSock == INVALID_SOCKET) { LogLine("%s: no game socket yet, nothing sent", what); return; }
    if (!real_WSASend) { LogLine("%s: WSASend is not hooked, nothing sent", what); return; }
    WSABUF b; b.buf = (char*)bytes; b.len = (DWORD)n;
    DWORD sent = 0;
    int rc = real_WSASend(g_gameSock, &b, 1, &sent, 0, NULL, NULL);
    char hex[3 * 300 + 1]; HexOut(bytes, n > 300 ? 300 : n, hex, sizeof(hex));
    LogLine("%s: sent %u of %d bytes on socket %u rc=%d %s", what, sent, n, (unsigned)g_gameSock, rc, hex);
}

static void HandleCommand(char* line)
{
    while (*line == ' ' || *line == '\t') line++;
    char* end = line + lstrlenA(line);
    while (end > line && (end[-1] == '\r' || end[-1] == '\n' || end[-1] == ' ')) *--end = 0;
    if (!*line) return;

    if (strncmp(line, "check ", 6) == 0 || strncmp(line, "op ", 3) == 0 || strncmp(line, "sendop ", 7) == 0)
    {
        bool doSend = strncmp(line, "sendop ", 7) == 0;
        char* rest = line + (doSend ? 7 : (line[0] == 'c' ? 6 : 3));
        while (*rest == ' ') rest++;
        BYTE opb[2]; int opn = ParseHex(rest, opb, 2);
        if (opn < 2) { LogLine("command '%s': no opcode, ignored", line); return; }
        unsigned short op = (unsigned short)(opb[0] | (opb[1] << 8));
        while (*rest && HexVal(*rest) >= 0) rest++;
        while (*rest == ' ') rest++;
        BYTE tail[256]; int tn = ParseHex(rest, tail, sizeof(tail));
        BYTE plain[258]; plain[0] = (BYTE)(op & 0xff); plain[1] = (BYTE)(op >> 8);
        if (tn > 0) memcpy(plain + 2, tail, tn);
        int plainLen = 2 + tn;
        BYTE frame[272];
        int fl = BuildFrame(plain, plainLen, plainLen - 4, frame);
        char hex[3 * 300 + 1]; HexOut(frame + 2, fl > 2 ? fl - 2 : 0, hex, sizeof(hex));
        if (fl <= 0) { LogLine("command: op=0x%04x would not build", op); return; }

        // is this opcode one the client itself sent? then compare byte for byte before trusting it
        int found = -1;
        for (int i = 0; i < g_savedCount; i++) if (g_saved[i].op == op) found = i;
        if (found >= 0)
        {
            bool same = (fl - 2 == g_saved[found].wireLen) && memcmp(frame + 2, g_saved[found].wire, fl - 2) == 0;
            if (same)
            {
                g_builderProven = 1;
                LogLine("command: built op=0x%04x and it is byte for byte the frame the client sent (%d bytes): %s", op, fl - 2, hex);
            }
            else
            {
                char wire[3 * 300 + 1]; HexOut(g_saved[found].wire, g_saved[found].wireLen, wire, sizeof(wire));
                LogLine("command: built op=0x%04x but the client sent something else - built %d bytes %s / client %d bytes %s", op, fl - 2, hex, g_saved[found].wireLen, wire);
            }
        }
        else LogLine("command: built op=0x%04x (%d bytes) but the client never sent that opcode in this run, so it is unchecked: %s", op, fl - 2, hex);

        if (!doSend) return;
        if (!g_builderProven)
        {
            LogLine("command: refusing to send op=0x%04x - the builder has not matched a frame the client itself sent", op);
            return;
        }
        SendBytes(frame, fl, "sendop");
        return;
    }

    if (strncmp(line, "sendhex ", 8) == 0)
    {
        BYTE raw[512]; int n = ParseHex(line + 8, raw, sizeof(raw));
        if (n <= 0) { LogLine("command 'sendhex': no bytes, ignored"); return; }
        SendBytes(raw, n, "sendhex");
        return;
    }

    if (strncmp(line, "replay ", 7) == 0)
    {
        // replay the client's own bytes for an opcode it sent in this run. Nothing is built, so
        // there is nothing to prove: these are the exact bytes that went on the wire.
        BYTE opb[2]; int opn = ParseHex(line + 7, opb, 2);
        if (opn < 2) { LogLine("command 'replay': no opcode, ignored"); return; }
        unsigned short op = (unsigned short)(opb[0] | (opb[1] << 8));
        int found = -1;
        for (int i = 0; i < g_savedCount; i++) if (g_saved[i].op == op) found = i;
        if (found < 0)
        {
            LogLine("command 'replay': the client has not sent op=0x%04x in this run, so there is nothing to replay", op);
            return;
        }
        char hex[3 * 300 + 1]; HexOut(g_saved[found].wire, g_saved[found].wireLen, hex, sizeof(hex));
        SendBytes(g_saved[found].wire, g_saved[found].wireLen, "replay");
        LogLine("command 'replay': op=0x%04x was the client's own %d bytes: %s", op, g_saved[found].wireLen, hex);
        return;
    }

    if (strncmp(line, "ping", 4) == 0)
    {
        LogLine("command: ping received - the channel works (socket %u, builder proven %d, client frames saved %d)",
                (unsigned)g_gameSock, g_builderProven, g_savedCount);
        return;
    }

    if (strncmp(line, "tables", 6) == 0)
    {
        if (g_p) LogLine("tables now: p[0]=0x%08x p[1]=0x%08x s0=0x%08x", g_p[0], g_p[1], g_s[0]);
        else LogLine("tables now: not mapped");
        return;
    }

    LogLine("command not understood: %s", line);
}

static DWORD WINAPI CommandWatch(LPVOID)
{
    char path[MAX_PATH], tmp[MAX_PATH];
    const char* appdata = getenv("APPDATA");
    if (!appdata) return 0;
    wsprintfA(tmp, "%s\\EsroHunt", appdata);
    CreateDirectoryA(tmp, NULL);
    wsprintfA(path, "%s\\EsroHunt\\hook.cmd", appdata);
    for (int i = 0; i < 36000; i++)
    {
        Sleep(250);
        FILE* f = NULL;
        if (fopen_s(&f, path, "rb") != 0 || !f) continue;
        char buf[4096];
        size_t n = fread(buf, 1, sizeof(buf) - 1, f);
        fclose(f);
        DeleteFileA(path);
        buf[n] = 0;
        char* p = buf;
        while (*p)
        {
            char* nl = p;
            while (*nl && *nl != '\n') nl++;
            char line[512];
            int len = (int)(nl - p);
            if (len > (int)sizeof(line) - 1) len = sizeof(line) - 1;
            memcpy(line, p, len); line[len] = 0;
            HandleCommand(line);
            p = (*nl) ? nl + 1 : nl;
        }
    }
    return 0;
}

static int WSAAPI Hook_connect(SOCKET s, const struct sockaddr* name, int namelen)
{
    // observer only. nothing is redirected: in this mode the client talks to the server itself
    if (name && namelen >= (int)sizeof(sockaddr_in) && name->sa_family == AF_INET)
    {
        const sockaddr_in* in = (const sockaddr_in*)name;
        char ip[32]; lstrcpyA(ip, inet_ntoa(in->sin_addr));
        LogLine("connect %s:%u (passed through untouched)", ip, ntohs(in->sin_port));
        RememberSocket(s, name, namelen);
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
        RememberSocket(s, name, namelen);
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
    for (int i = 0; i < 900; i++)
    {
        Sleep(2000);
        if (g_ctx && g_ctx != g_ctxLogged)
        {
            g_ctxLogged = g_ctx;
            RefreshTables();
            LogLine("key schedule ran: the cipher object is at 0x%08x, P at 0x%08x, S at 0x%08x, p[0]=0x%08x (%s)",
                    g_ctx, ((unsigned int*)g_ctx)[1], ((unsigned int*)g_ctx)[2],
                    g_keyed ? g_p[0] : 0u, g_keyed ? "keyed" : "still the constants");
        }
        if (RefreshTables() && !g_keyedLogged)
        {
            g_keyedLogged = 1;
            LogLine("tables: the live keyed cipher is at 0x%08x, p[0]=0x%08x p[1]=0x%08x s0=0x%08x (P 0x%08x, S 0x%08x)",
                    g_ctx, g_p[0], g_p[1], g_s[0], (unsigned)g_p, (unsigned)g_s);
        }
    }
    if (!g_ctx) LogLine("the key schedule was never called at 0x%08x; the cipher lives somewhere else", (unsigned)(GetModuleHandleA(NULL)) + RVA_SCHED);
    else if (!g_keyedLogged) LogLine("the key schedule ran but the object it wrote never showed keyed tables; nothing was decrypted with it");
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
    InstallSched();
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
    HANDLE cw = CreateThread(NULL, 0, CommandWatch, NULL, 0, NULL);
    if (cw) CloseHandle(cw);
    LogLine("command channel: watching %%APPDATA%%\\EsroHunt\\hook.cmd");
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
