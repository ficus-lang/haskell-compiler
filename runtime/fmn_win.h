/* fmn_win.h -- WIN-1: what generated C needs on Windows (x86-64, clang + mingw-w64, UCRT). Emitted first by CRuntime.prelude; empty
 * on every other target. docs/notes/WIN-1.md lists what is not covered.
 *   - stdin, stdout and stderr are binary: "\n" is written as one byte, as on Linux; a console shows the bytes as UTF-8 (its code page
 *     is restored at exit);
 *   - main runs on a thread with a FMN_STACK_MB stack (fmn_rt.h's rule for POSIX);
 *   - clock_gettime and nanosleep for the scheduler (QueryPerformanceCounter, Sleep), so winpthreads is not linked;
 *   - the arguments and the environment of the program as UTF-8 (fmn_io.h);
 *   - isatty that is true for a console only (the CRT's is also true for NUL);
 *   - (a closed output pipe: fmn_win_out.h; FileSystem: fmn_win_fs.h; the zone: fmn_win_zone.h)
 *   - localtime_r and gmtime_r (the zone offset of Time.here), getline (the ports runner of fmn_ports.h).
 * <windows.h> is not included (its macros would clash with generated names): the Win32 functions used are declared here. */
#ifndef FMN_WIN_H
#define FMN_WIN_H
#ifdef _WIN32

#include <corecrt_startup.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

union _LARGE_INTEGER;
struct _FILETIME;
__declspec(dllimport) int __stdcall QueryPerformanceCounter(union _LARGE_INTEGER *);
__declspec(dllimport) int __stdcall QueryPerformanceFrequency(union _LARGE_INTEGER *);
__declspec(dllimport) void __stdcall GetSystemTimeAsFileTime(struct _FILETIME *);
__declspec(dllimport) void __stdcall Sleep(unsigned long);
__declspec(dllimport) unsigned long __stdcall WaitForSingleObject(void *, unsigned long);
__declspec(dllimport) int __stdcall CloseHandle(void *);
__declspec(dllimport) unsigned int __stdcall GetConsoleOutputCP(void);
__declspec(dllimport) int __stdcall SetConsoleOutputCP(unsigned int);
__declspec(dllimport) int __stdcall GetConsoleMode(void *, unsigned long *);
__declspec(dllimport) int __stdcall WideCharToMultiByte(unsigned int, unsigned long, const wchar_t *, int, char *, int, const char *, int *);

static unsigned int fmn_win_cp;
static void fmn_win_restore_cp(void) { SetConsoleOutputCP(fmn_win_cp); }
__attribute__((constructor)) static void fmn_win_init(void) {
  _setmode(0, _O_BINARY); _setmode(1, _O_BINARY); _setmode(2, _O_BINARY);
  fmn_win_cp = GetConsoleOutputCP();                                    /* 0 without a console */
  if (fmn_win_cp != 0 && fmn_win_cp != 65001u && SetConsoleOutputCP(65001u)) atexit(fmn_win_restore_cp);
}

#ifndef FMN_STACK_MB
#  define FMN_STACK_MB 1024
#endif
#ifndef FMN_NO_BIG_STACK
#define FMN_WIN_MAIN 1                                                  /* fmn_rt.h then defines no fmn_run_main */
static int (*fmn_win_main_fn)(void);
static int fmn_win_main_status;
static int fmn_stack_call(int (*f)(void));                              /* STACK-MSG: fmn_stack.h, which comes after this file */
static unsigned __stdcall fmn_win_main_thread(void *arg) { (void)arg; fmn_win_main_status = fmn_stack_call(fmn_win_main_fn); return 0; }
static __attribute__((unused)) int fmn_run_main(int (*f)(void)) {
  uintptr_t t;
  fmn_win_main_fn = f;
  /* 0x10000: STACK_SIZE_PARAM_IS_A_RESERVATION (address space only, as on Linux) */
  t = _beginthreadex(NULL, (unsigned)FMN_STACK_MB << 20, fmn_win_main_thread, NULL, 0x10000u, NULL);
  if (t == 0) return fmn_stack_call(f);
  WaitForSingleObject((void *)t, 0xFFFFFFFFul);
  CloseHandle((void *)t);
  return fmn_win_main_status;
}
#endif

/* CLOCK_REALTIME: 100 ns units since 1601; any other clock: the monotonic performance counter */
static __attribute__((unused)) int fmn_win_clock_gettime(int clock, struct timespec *t) {
  int64_t c, f;
  if (clock == CLOCK_REALTIME) {
    GetSystemTimeAsFileTime((struct _FILETIME *)&c);
    c -= 116444736000000000LL; f = 10000000;
  } else {
    QueryPerformanceCounter((union _LARGE_INTEGER *)&c);
    QueryPerformanceFrequency((union _LARGE_INTEGER *)&f);
  }
  t->tv_sec = (time_t)(c / f);
  t->tv_nsec = (long)((c % f) * 1000000000 / f);
  return 0;
}
/* whole milliseconds, rounded up (never early) */
static __attribute__((unused)) void fmn_win_nanosleep(const struct timespec *d) {
  int64_t ms = (int64_t)d->tv_sec * 1000 + (d->tv_nsec + 999999) / 1000000;
  Sleep(ms > 0x7FFFFFFF ? 0x7FFFFFFFul : (unsigned long)ms);
}
#undef clock_gettime
#undef nanosleep
#define clock_gettime(c, t) fmn_win_clock_gettime((c), (t))
#define nanosleep(d, rem) fmn_win_nanosleep(d)

/* argv of main and the narrow environment are in the ANSI code page: take the wide ones and convert them */
static __attribute__((unused)) char **fmn_win_utf8(wchar_t **w, int n) {      /* NULL when it fails */
  int i, len;
  char **a = (char **)calloc((size_t)n + 1, sizeof *a);
  if (a == NULL) return NULL;
  for (i = 0; i < n; i++) {
    len = WideCharToMultiByte(65001u, 0, w[i], -1, NULL, 0, NULL, NULL);
    a[i] = len > 0 ? (char *)malloc((size_t)len) : NULL;
    if (a[i] == NULL) return NULL;
    WideCharToMultiByte(65001u, 0, w[i], -1, a[i], len, NULL, NULL);
  }
  return a;
}
/* argc and argv, and environ and getenv, become UTF-8 (each left as it is when that fails) */
static __attribute__((unused)) void fmn_win_utf8_args(int *argc, char ***argv) {
  char **a;
  int n = 0;
  if (_configure_wide_argv(_crt_argv_unexpanded_arguments) == 0 && __wargv != NULL && (a = fmn_win_utf8(__wargv, __argc)) != NULL) {
    *argc = __argc; *argv = a;
  }
  if (_initialize_wide_environment() == 0 && _wenviron != NULL) {
    while (_wenviron[n] != NULL) n++;
    if ((a = fmn_win_utf8(_wenviron, n)) != NULL) _environ = a;
  }
}

static __attribute__((unused)) int fmn_win_isatty(int fd) {
  unsigned long mode;
  return GetConsoleMode((void *)_get_osfhandle(fd), &mode) != 0;
}
#define isatty(fd) fmn_win_isatty(fd)

static __attribute__((unused)) struct tm *fmn_win_localtime(const time_t *t, struct tm *r) { return localtime_s(r, t) == 0 ? r : NULL; }
static __attribute__((unused)) struct tm *fmn_win_gmtime(const time_t *t, struct tm *r) { return gmtime_s(r, t) == 0 ? r : NULL; }
#undef localtime_r
#undef gmtime_r
#define localtime_r(t, r) fmn_win_localtime((t), (r))
#define gmtime_r(t, r) fmn_win_gmtime((t), (r))

static __attribute__((unused)) long long fmn_win_getline(char **line, size_t *cap, FILE *f) {
  size_t n = 0;
  int c;
  while ((c = getc(f)) != EOF) {
    if (n + 2 > *cap) {
      size_t m = *cap < 64 ? 128 : *cap * 2;
      char *p = (char *)realloc(*line, m);
      if (p == NULL) return -1;
      *line = p; *cap = m;
    }
    (*line)[n++] = (char)c;
    if (c == '\n') break;
  }
  if (n == 0) return -1;
  (*line)[n] = 0;
  return (long long)n;
}
#define getline fmn_win_getline

#endif /* _WIN32 */
#endif /* FMN_WIN_H */
