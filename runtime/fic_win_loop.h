/* fic_win_loop.h -- WIN-B: what runtime/fic_loop.h needs on Windows before its own text: the poll bits, the wake event of fic_post and
 * stdin. Empty on every other target. Emitted just before fic_loop.h; runtime/fic_win_wait.h (the wait) comes just after it.
 *
 *   The wake (RW2): one manual-reset event in place of the self pipe. It is signalled while the post queue is not empty: fic_post
 *     sets it, fic_loop_drain resets it, both under the queue's lock. It lives as long as the process.
 *   stdin: Windows cannot wait for a pipe or a console to become readable, so a reader thread does one blocking read when the program
 *     waits for input and nothing is there (fic_win_in_arm). It reads only when asked, at most one read (64 KiB) ahead: what it got
 *     waits for the next read of the program (a killed reader loses nothing). It is never joined: the end of the process ends it.
 *     A file and NUL are always ready, as with poll(2), and are read directly; a pipe that has data or whose writers are gone is
 *     read directly too, without the thread, so a pipe filled and closed before the start is deterministic under FIC_TIME.
 *     A console is read with ReadConsoleW and converted to UTF-8; a line that starts with Ctrl+Z is the end of input.
 * <windows.h> is not included (fic_win.h). */
#ifndef FIC_WIN_LOOP_H
#define FIC_WIN_LOOP_H
#ifdef _WIN32
#include <errno.h>
#include <stdint.h>
#include <string.h>

struct _SECURITY_ATTRIBUTES;
struct _OVERLAPPED;
__declspec(dllimport) void *__stdcall CreateEventA(struct _SECURITY_ATTRIBUTES *, int, int, const char *);
__declspec(dllimport) int __stdcall SetEvent(void *);
__declspec(dllimport) int __stdcall ResetEvent(void *);
__declspec(dllimport) unsigned long __stdcall GetLastError(void);
__declspec(dllimport) unsigned long __stdcall GetFileType(void *);
__declspec(dllimport) int __stdcall ReadFile(void *, void *, unsigned long, unsigned long *, struct _OVERLAPPED *);
__declspec(dllimport) int __stdcall PeekNamedPipe(void *, void *, unsigned long, unsigned long *, unsigned long *, unsigned long *);
__declspec(dllimport) int __stdcall ReadConsoleW(void *, void *, unsigned long, unsigned long *, void *);

/* the bits and the struct of WSAPoll (winsock2.h) */
#ifndef POLLIN
#  define POLLIN 0x300
#  define POLLOUT 0x10
#  define POLLERR 1
#  define POLLHUP 2
#  define POLLNVAL 4
#endif
struct pollfd { uintptr_t fd; short events, revents; };

/* the kinds of a watched handle (runtime/fic_ffi.h, runtime/fic_host.h); the third is the runtime's own */
#define FIC_WATCH_SOCKET 0
#define FIC_WATCH_HANDLE 1
#define FIC_LOOP_STDIN 2

static void *fic_win_event(void) {                  /* a manual-reset event, not signalled */
  void *e = CreateEventA(NULL, 1, 0, NULL);
  if (e == NULL) { fprintf(stderr, "Windows gave the program no event (error %lu)\n", GetLastError()); abort(); }
  return e;
}

static void *fic_post_ev;                           /* the wake event */
static void fic_post_init(void) {                   /* any thread */
  void *e, *none = NULL;
  if (__atomic_load_n(&fic_post_ev, __ATOMIC_ACQUIRE) != NULL) return;
  e = fic_win_event();
  if (!__atomic_compare_exchange_n(&fic_post_ev, &none, e, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) CloseHandle(e);
}

/* ---- stdin (loop thread, but for fic_win_in_thread) ---- */

enum { FIC_WIN_IN_NEW, FIC_WIN_IN_DIRECT, FIC_WIN_IN_PIPE, FIC_WIN_IN_CONSOLE, FIC_WIN_IN_OTHER };
enum { FIC_WIN_IN_IDLE, FIC_WIN_IN_READS };
#define FIC_WIN_IN_MAX 65536u
static int fic_win_in_kind, fic_win_in_state;
static void *fic_win_in_h;
static void *fic_win_in_go, *fic_win_in_done;        /* go: one read is wanted; done: signalled while its result waits */
/* the result: written by the thread before it sets `done`, read by the loop after it has seen `done` */
static unsigned char *fic_win_in_buf;
static size_t fic_win_in_at, fic_win_in_n;
static int fic_win_in_err;                          /* an errno, or 0: n bytes (0: the end of input) */
static wchar_t fic_win_in_high;                     /* the first half of a character cut by a console read */

static int fic_win_in_errno(void) {
  switch (GetLastError()) {
  case 38: case 109: case 233: return 0;            /* the end of a file, of a pipe whose writers are gone */
  case 6: return EBADF;
  case 995: return EINTR;                           /* a read that was broken off (Ctrl+C in a console) */
  default: return EIO;
  }
}

/* one blocking read into the buffer */
static void fic_win_in_read1(void) {
  unsigned long got = 0;
  fic_win_in_at = fic_win_in_n = 0; fic_win_in_err = 0;
  if (fic_win_in_kind == FIC_WIN_IN_CONSOLE) {
    wchar_t w[8192];
    unsigned long n = 0;
    if (fic_win_in_high != 0) { w[n++] = fic_win_in_high; fic_win_in_high = 0; }
    if (!ReadConsoleW(fic_win_in_h, w + n, 8000, &got, NULL)) { fic_win_in_err = fic_win_in_errno(); return; }
    if (got == 0) { fic_win_in_err = EINTR; return; }
    if (n == 0 && w[0] == 0x1A) return;             /* Ctrl+Z: the end of input */
    n += got;
    if (w[n - 1] >= 0xD800 && w[n - 1] < 0xDC00) fic_win_in_high = w[--n];
    if (n == 0) { fic_win_in_err = EINTR; return; }
    fic_win_in_n = (size_t)WideCharToMultiByte(65001u, 0, w, (int)n, (char *)fic_win_in_buf, (int)FIC_WIN_IN_MAX, NULL, NULL);
    return;
  }
  if (!ReadFile(fic_win_in_h, fic_win_in_buf, FIC_WIN_IN_MAX, &got, NULL)) { fic_win_in_err = fic_win_in_errno(); return; }
  if (got == 0 && fic_win_in_kind == FIC_WIN_IN_PIPE) { fic_win_in_err = EINTR; return; }   /* an empty write: not the end */
  fic_win_in_n = got;
}
static unsigned __stdcall fic_win_in_thread(void *arg) {
  (void)arg;
  for (;;) {
    WaitForSingleObject(fic_win_in_go, 0xFFFFFFFFul);
    ResetEvent(fic_win_in_go);
    fic_win_in_read1();
    SetEvent(fic_win_in_done);
  }
  return 0;
}

static void fic_win_in_start(void) {
  unsigned long mode, type;
  if (fic_win_in_kind != FIC_WIN_IN_NEW) return;
  fic_win_in_h = (void *)_get_osfhandle(0);
  if (fic_win_in_h == (void *)(intptr_t)-1 || fic_win_in_h == (void *)(intptr_t)-2) fic_win_in_h = NULL;     /* closed, or none: the read fails with EBADF */
  type = fic_win_in_h == NULL ? 0 : GetFileType(fic_win_in_h);
  fic_win_in_kind = type == 3 ? FIC_WIN_IN_PIPE : type == 2 && GetConsoleMode(fic_win_in_h, &mode) ? FIC_WIN_IN_CONSOLE : FIC_WIN_IN_DIRECT;
}

/* the reader thread reads once: the event to wait for */
static FIC_UNUSED void *fic_win_in_arm(void) {
  fic_win_in_start();
  if (fic_win_in_state == FIC_WIN_IN_READS) return fic_win_in_done;
  if (fic_win_in_buf == NULL) {
    uintptr_t t;
    fic_win_in_go = fic_win_event(); fic_win_in_done = fic_win_event();
    fic_win_in_buf = (unsigned char *)malloc(FIC_WIN_IN_MAX);
    t = fic_win_in_buf == NULL ? 0 : _beginthreadex(NULL, 1u << 18, fic_win_in_thread, NULL, 0x10000u, NULL);
    if (t == 0) { fflush(stdout); fputs("out of memory reading stdin\n", stderr); exit(1); }
    CloseHandle((void *)t);
  }
  fic_win_in_state = FIC_WIN_IN_READS;
  SetEvent(fic_win_in_go);
  return fic_win_in_done;
}

/* a read now does not wait (poll with timeout 0) */
static FIC_UNUSED int fic_win_in_ready(void) {
  unsigned long avail = 0;
  fic_win_in_start();
  if (fic_win_in_state == FIC_WIN_IN_READS) return WaitForSingleObject(fic_win_in_done, 0) == 0;
  if (fic_win_in_kind == FIC_WIN_IN_DIRECT) return 1;
  if (fic_win_in_kind == FIC_WIN_IN_PIPE) {         /* never while the thread reads: it would wait for that read */
    if (PeekNamedPipe(fic_win_in_h, NULL, 0, NULL, &avail, NULL)) return avail != 0;
    if (fic_win_in_errno() == 0) return 1;
    fic_win_in_kind = FIC_WIN_IN_OTHER;             /* a socket */
  }
  fic_win_in_arm();
  return WaitForSingleObject(fic_win_in_done, 0) == 0;
}

/* read(0, p, n), never waiting: EAGAIN when nothing is there */
static FIC_UNUSED long long fic_win_in_read(char *p, size_t n) {
  unsigned long got = 0;
  if (!fic_win_in_ready()) { errno = EAGAIN; return -1; }
  if (fic_win_in_state == FIC_WIN_IN_READS) {
    size_t k = fic_win_in_n - fic_win_in_at;
    int err = fic_win_in_err;
    if (k > n) k = n;
    if (k != 0) memcpy(p, fic_win_in_buf + fic_win_in_at, k);
    fic_win_in_at += k;
    if (fic_win_in_at == fic_win_in_n) { ResetEvent(fic_win_in_done); fic_win_in_state = FIC_WIN_IN_IDLE; }
    if (err != 0) { errno = err; return -1; }
    return (long long)k;
  }
  if (!ReadFile(fic_win_in_h, p, (unsigned long)(n > FIC_WIN_IN_MAX ? FIC_WIN_IN_MAX : n), &got, NULL)) {
    int err = fic_win_in_errno();
    if (err == 0) return 0;
    errno = err;
    return -1;
  }
  if (got == 0 && fic_win_in_kind == FIC_WIN_IN_PIPE) { errno = EAGAIN; return -1; }
  return (long long)got;
}
#endif /* _WIN32 */
#endif /* FIC_WIN_LOOP_H */
