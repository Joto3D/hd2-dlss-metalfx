/* Shared logging for the NvAPI / NGX probe DLLs: appends lines to C:\users\crossover\nvprobe.log
 * (in the game's Wine prefix), one WriteFile per line so threads don't interleave mid-line. */
#pragma once
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>

#define PROBE_LOG_PATH "C:\\users\\crossover\\nvprobe.log"

static void probe_log(const char *fmt, ...)
{
    char buf[1024];
    SYSTEMTIME t;
    GetLocalTime(&t);
    int n = snprintf(buf, sizeof buf, "%02u:%02u:%02u.%03u [%lu] ", t.wHour, t.wMinute, t.wSecond,
                     t.wMilliseconds, GetCurrentThreadId());
    va_list ap;
    va_start(ap, fmt);
    int m = vsnprintf(buf + n, sizeof buf - (size_t)n - 2, fmt, ap);
    va_end(ap);
    if (m < 0) return;
    n += m < (int)(sizeof buf - (size_t)n - 2) ? m : (int)(sizeof buf - (size_t)n - 2);
    buf[n++] = '\r'; buf[n++] = '\n';
    HANDLE h = CreateFileA(PROBE_LOG_PATH, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD w;
    WriteFile(h, buf, (DWORD)n, &w, NULL);
    CloseHandle(h);
}
