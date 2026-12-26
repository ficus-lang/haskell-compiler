/* t5_lsp.c (L5, docs/notes/L5.md): standard input and output of `fmn lsp` in the self-hosted compiler, below
   kernel/Terminal/Lsp/Transport.fmn (the twin of terminal/src/Lsp/Transport.hs). The child checks are t5_playground.c's
   (kernel/Terminal/Lsp/Host.fmn).
     t5_lsp_wait    is there input, or its end, within so many milliseconds (negative: as long as it takes): 1, else 0
     t5_lsp_line    the next line with its "\n"; at the end of the input what is left (empty: nothing)
     t5_lsp_read    the next N bytes, fewer at the end of the input
     t5_lsp_write   bytes to standard output, all of them, at once (not through stdio's buffer)
     t5_lsp_sleep   so many milliseconds (the tests' FIRMIANA_LSP_CHILD_WAIT)
   The server has no threads: it waits here for a message, or for 20 ms while a check runs, and then looks at the check.
   Linux: poll() on fd 0. Windows: a pipe cannot be waited for with a time limit, so a thread of this file reads standard input
   (ReadFile) into a buffer and sets an event; the program's own code still runs on one thread. Both bypass stdio, so no CR LF
   translation happens on Windows. */
#ifdef _WIN32
#include <windows.h>
#else
#include <errno.h>
#include <poll.h>
#include <time.h>
#include <unistd.h>
#endif
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "fmn_ffi.h"

static uint8_t *buf;                    /* the input read and not taken yet: buf[lo..hi) */
static size_t lo, hi, cap;
static int at_end;

static void room(size_t n) {
  if (lo > 0 && lo == hi) lo = hi = 0;
  if (hi + n <= cap) return;
  if (lo > 0) { memmove(buf, buf + lo, hi - lo); hi -= lo; lo = 0; }
  if (hi + n <= cap) return;
  while (hi + n > cap) cap = cap ? cap * 2 : 65536;
  buf = realloc(buf, cap);
  if (buf == NULL) abort();
}

#ifdef _WIN32

static CRITICAL_SECTION win_lock;
static HANDLE win_came;                 /* manual reset: set when the thread got input or the end */
static uint8_t *win_got;                /* what the thread read and this side did not take yet */
static size_t win_n, win_cap;
static int win_end, win_started;

static DWORD WINAPI win_reader(LPVOID unused) {
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  static uint8_t chunk[65536];
  (void)unused;
  for (;;) {
    DWORD n = 0;
    BOOL ok = in != NULL && in != INVALID_HANDLE_VALUE && ReadFile(in, chunk, sizeof chunk, &n, NULL);
    EnterCriticalSection(&win_lock);
    if (!ok || n == 0) win_end = 1;
    else {
      if (win_n + n > win_cap) {
        while (win_n + n > win_cap) win_cap = win_cap ? win_cap * 2 : 65536;
        win_got = realloc(win_got, win_cap);
        if (win_got == NULL) abort();
      }
      memcpy(win_got + win_n, chunk, n);
      win_n += n;
    }
    SetEvent(win_came);
    LeaveCriticalSection(&win_lock);
    if (!ok || n == 0) return 0;
  }
}

static void win_start(void) {
  if (win_started) return;
  win_started = 1;
  InitializeCriticalSection(&win_lock);
  win_came = CreateEventW(NULL, TRUE, FALSE, NULL);
  if (win_came == NULL || CreateThread(NULL, 0, win_reader, NULL, 0, NULL) == NULL) abort();
}

/* more input into buf, or the end: 1; nothing within ms: 0 */
static int more(int64_t ms) {
  win_start();
  for (;;) {
    EnterCriticalSection(&win_lock);
    if (win_n > 0 || win_end) {
      room(win_n);
      memcpy(buf + hi, win_got, win_n);
      hi += win_n;
      win_n = 0;
      if (win_end) at_end = 1;
      LeaveCriticalSection(&win_lock);
      return 1;
    }
    ResetEvent(win_came);
    LeaveCriticalSection(&win_lock);
    if (WaitForSingleObject(win_came, ms < 0 ? INFINITE : (DWORD)ms) != WAIT_OBJECT_0) return 0;
  }
}

static void write_out(const uint8_t *data, size_t len) {
  HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
  while (len > 0) {
    DWORD n = 0;
    if (!WriteFile(out, data, len > 0x10000000 ? 0x10000000 : (DWORD)len, &n, NULL) || n == 0) return;
    data += n; len -= n;
  }
}

int t5_lsp_sleep(int64_t ms) { Sleep((DWORD)ms); return 0; }

#else

static int more(int64_t ms) {
  struct pollfd p;
  int got;
  ssize_t n;
  p.fd = 0; p.events = POLLIN; p.revents = 0;
  do got = poll(&p, 1, ms < 0 ? -1 : ms > 2000000000 ? 2000000000 : (int)ms); while (got == -1 && errno == EINTR);
  if (got == 0) return 0;
  room(65536);
  do n = read(0, buf + hi, cap - hi); while (n == -1 && errno == EINTR);
  if (n <= 0) at_end = 1; else hi += (size_t)n;
  return 1;
}

static void write_out(const uint8_t *data, size_t len) {
  while (len > 0) {
    ssize_t n = write(1, data, len);
    if (n == -1 && errno == EINTR) continue;
    if (n <= 0) return;
    data += n; len -= (size_t)n;
  }
}

int t5_lsp_sleep(int64_t ms) {
  struct timespec t;
  t.tv_sec = ms / 1000; t.tv_nsec = (ms % 1000) * 1000000;
  while (nanosleep(&t, &t) == -1 && errno == EINTR) { }
  return 0;
}

#endif

int t5_lsp_wait(int64_t ms, int64_t *ok) {
  *ok = hi > lo || at_end ? 1 : more(ms);
  return 0;
}

int t5_lsp_line(fmn_ffi_bytes_t *ok) {
  for (;;) {
    uint8_t *nl = hi > lo ? memchr(buf + lo, '\n', hi - lo) : NULL;
    if (nl != NULL || at_end) {
      size_t n = nl != NULL ? (size_t)(nl - (buf + lo)) + 1 : hi - lo;
      *ok = fmn_ffi_bytes(buf ? buf + lo : (const uint8_t *)"", n);
      lo += n;
      return 0;
    }
    more(-1);
  }
}

int t5_lsp_read(int64_t want, fmn_ffi_bytes_t *ok) {
  size_t n = want < 0 ? 0 : (size_t)want;
  while (hi - lo < n && !at_end) more(-1);
  if (n > hi - lo) n = hi - lo;
  *ok = fmn_ffi_bytes(buf ? buf + lo : (const uint8_t *)"", n);
  lo += n;
  return 0;
}

int t5_lsp_write(const uint8_t *data, size_t len) {
  write_out(data, len);
  return 0;
}
