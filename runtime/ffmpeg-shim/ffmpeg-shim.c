// Minimal Windows PE shim installed as YMM4's user ffmpeg.exe.
// It relays argv and stdin/stdout/stderr over localhost to linux-ffmpeg.py,
// which runs the host Linux FFmpeg with translated arguments.
//
// Build:
//   x86_64-w64-mingw32-clang -O2 -Wall -Wextra -o ffmpeg.exe ffmpeg-shim.c -lshell32 -lws2_32

#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0601
#include <winsock2.h>
#include <windows.h>
#include <shellapi.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BRIDGE_MAGIC 0x594D4D46u /* "YMMF" */
#define STREAM_STDIN 0
#define STREAM_STDOUT 1
#define STREAM_STDERR 2
#define STREAM_EXIT 3
#define STREAM_STDIN_EOF 4

static SOCKET g_sock = INVALID_SOCKET;
static CRITICAL_SECTION g_send_lock;

static void put_be32(unsigned char *p, uint32_t v)
{
    p[0] = (unsigned char)(v >> 24);
    p[1] = (unsigned char)(v >> 16);
    p[2] = (unsigned char)(v >> 8);
    p[3] = (unsigned char)v;
}

static uint32_t get_be32(const unsigned char *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static int send_all(const char *data, size_t len)
{
    while (len > 0) {
        int chunk = len > (1u << 20) ? (1 << 20) : (int)len;
        int n = send(g_sock, data, chunk, 0);
        if (n <= 0)
            return -1;
        data += n;
        len -= (size_t)n;
    }
    return 0;
}

static int send_frame(unsigned char id, const void *data, uint32_t len)
{
    unsigned char hdr[5];
    int rc = 0;

    hdr[0] = id;
    put_be32(hdr + 1, len);
    EnterCriticalSection(&g_send_lock);
    if (send_all((const char *)hdr, 5) < 0)
        rc = -1;
    else if (len && send_all((const char *)data, len) < 0)
        rc = -1;
    LeaveCriticalSection(&g_send_lock);
    return rc;
}

static int recv_all(void *buf, size_t len)
{
    char *p = (char *)buf;
    while (len > 0) {
        int chunk = len > (1u << 20) ? (1 << 20) : (int)len;
        int n = recv(g_sock, p, chunk, 0);
        if (n <= 0)
            return -1;
        p += n;
        len -= (size_t)n;
    }
    return 0;
}

static int is_redirected(HANDLE h)
{
    DWORD type;
    if (h == NULL || h == INVALID_HANDLE_VALUE)
        return 0;
    type = GetFileType(h);
    return type == FILE_TYPE_PIPE || type == FILE_TYPE_DISK;
}

static void write_handle(HANDLE h, const char *data, size_t len)
{
    while (len > 0) {
        DWORD chunk = len > (1u << 20) ? (1u << 20) : (DWORD)len;
        DWORD written = 0;
        if (!WriteFile(h, data, chunk, &written, NULL) || written == 0)
            return;
        data += written;
        len -= written;
    }
}

typedef struct {
    HANDLE handle;
} STDIN_THREAD_ARG;

static DWORD WINAPI stdin_thread_proc(LPVOID param)
{
    STDIN_THREAD_ARG *arg = (STDIN_THREAD_ARG *)param;
    char buf[65536];

    for (;;) {
        DWORD n = 0;
        if (!ReadFile(arg->handle, buf, sizeof(buf), &n, NULL) || n == 0)
            break;
        if (send_frame(STREAM_STDIN, buf, n) < 0)
            return 0;
    }
    send_frame(STREAM_STDIN_EOF, NULL, 0);
    return 0;
}

static void report_error(const char *msg)
{
    HANDLE hErr = GetStdHandle(STD_ERROR_HANDLE);
    if (is_redirected(hErr))
        write_handle(hErr, msg, strlen(msg));
    if (g_sock != INVALID_SOCKET)
        send_frame(STREAM_STDERR, msg, (uint32_t)strlen(msg));
}

static int connect_bridge(int port)
{
    struct sockaddr_in addr;
    int attempt;

    ZeroMemory(&addr, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((u_short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    for (attempt = 0; attempt < 100; attempt++) {
        SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (s == INVALID_SOCKET)
            return -1;
        if (connect(s, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            int one = 1;
            setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&one, sizeof(one));
            g_sock = s;
            return 0;
        }
        closesocket(s);
        Sleep(100);
    }
    return -1;
}

int main(void)
{
    WSADATA wsa;
    const char *port_str = getenv("YMM4_LINUX_FFMPEG_PORT");
    int port = port_str ? atoi(port_str) : 45123;
    LPWSTR *wargv;
    int argc = 0, i, rc = 1;
    HANDLE hIn, hOut, hErr;
    int out_redirected, err_redirected, in_redirected;
    unsigned char hdr[8];
    STDIN_THREAD_ARG stdin_arg;
    HANDLE stdin_thread = NULL;

    hIn = GetStdHandle(STD_INPUT_HANDLE);
    hOut = GetStdHandle(STD_OUTPUT_HANDLE);
    hErr = GetStdHandle(STD_ERROR_HANDLE);
    in_redirected = is_redirected(hIn);
    out_redirected = is_redirected(hOut);
    err_redirected = is_redirected(hErr);

    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        report_error("ffmpeg-shim: WSAStartup failed\n");
        return 1;
    }
    if (connect_bridge(port) != 0) {
        char msg[128];
        _snprintf(msg, sizeof(msg), "ffmpeg-shim: cannot connect to linux-ffmpeg.py on port %d\n", port);
        report_error(msg);
        WSACleanup();
        return 1;
    }

    InitializeCriticalSection(&g_send_lock);

    wargv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (wargv == NULL) {
        report_error("ffmpeg-shim: CommandLineToArgvW failed\n");
        goto done;
    }

    put_be32(hdr, BRIDGE_MAGIC);
    put_be32(hdr + 4, (uint32_t)(argc > 1 ? argc - 1 : 0));
    if (send_all((const char *)hdr, sizeof(hdr)) < 0) {
        report_error("ffmpeg-shim: failed to send header\n");
        LocalFree(wargv);
        goto done;
    }

    for (i = 1; i < argc; i++) {
        int wlen = (int)wcslen(wargv[i]);
        int ulen = WideCharToMultiByte(CP_UTF8, 0, wargv[i], wlen, NULL, 0, NULL, NULL);
        char *utf8;
        unsigned char len_buf[4];

        if (ulen < 0)
            ulen = 0;
        utf8 = (char *)malloc((size_t)ulen + 1);
        if (utf8 == NULL) {
            LocalFree(wargv);
            goto done;
        }
        if (ulen > 0)
            WideCharToMultiByte(CP_UTF8, 0, wargv[i], wlen, utf8, ulen, NULL, NULL);
        put_be32(len_buf, (uint32_t)ulen);
        if (send_all((const char *)len_buf, 4) < 0 ||
            (ulen > 0 && send_all(utf8, (size_t)ulen) < 0)) {
            free(utf8);
            LocalFree(wargv);
            goto done;
        }
        free(utf8);
    }
    LocalFree(wargv);

    if (in_redirected) {
        stdin_arg.handle = hIn;
        stdin_thread = CreateThread(NULL, 0, stdin_thread_proc, &stdin_arg, 0, NULL);
        if (stdin_thread == NULL) {
            report_error("ffmpeg-shim: failed to create stdin thread\n");
            goto done;
        }
    } else {
        if (send_frame(STREAM_STDIN_EOF, NULL, 0) < 0)
            goto done;
    }

    for (;;) {
        unsigned char frame_hdr[5];
        unsigned char *payload = NULL;
        uint32_t len;
        unsigned char id;

        if (recv_all(frame_hdr, sizeof(frame_hdr)) < 0)
            break;
        id = frame_hdr[0];
        len = get_be32(frame_hdr + 1);
        if (len > 0) {
            payload = (unsigned char *)malloc(len);
            if (payload == NULL)
                break;
            if (recv_all(payload, len) < 0) {
                free(payload);
                break;
            }
        }
        if (id == STREAM_STDOUT) {
            if (out_redirected && len)
                write_handle(hOut, (const char *)payload, len);
        } else if (id == STREAM_STDERR) {
            if (err_redirected && len)
                write_handle(hErr, (const char *)payload, len);
        } else if (id == STREAM_EXIT) {
            if (len == 4)
                rc = (int)(int32_t)get_be32(payload);
            else
                rc = 1;
            free(payload);
            break;
        }
        free(payload);
    }

done:
    if (g_sock != INVALID_SOCKET) {
        closesocket(g_sock);
        g_sock = INVALID_SOCKET;
    }
    WSACleanup();
    return rc;
}
