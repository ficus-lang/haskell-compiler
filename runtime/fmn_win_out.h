/* fmn_win_out.h -- WIN-C (docs/notes/WIN-C.md): a closed output pipe on Windows, which has no SIGPIPE. Empty on every other target.
 * Emitted just after fmn_win.h. A write to stdout or stderr whose reader is gone (`app.exe | findstr /m x`) ends the program at once with exit
 * code 141, quietly, as on Linux (128 + SIGPIPE, what a shell there shows; Firmiana's own handler in fmn_io.h uses it too). Only a pipe
 * counts: a file on a full disk does not end the program, also as on Linux. Output is buffered, so the program ends at the
 * write that empties the buffer, or at the flush at its end. The stdio calls of C shims ("c-ffi", their own files) are not covered. */
#ifndef FMN_WIN_OUT_H
#define FMN_WIN_OUT_H
#ifdef _WIN32
#include <stdarg.h>
__declspec(dllimport) unsigned long __stdcall GetFileType(void *);
__declspec(dllimport) int __stdcall TerminateProcess(void *, unsigned int);
__declspec(dllimport) void *__stdcall GetCurrentProcess(void);

static __attribute__((noinline, cold)) void fmn_win_out_error(FILE *f) {
  if ((f != stdout && f != stderr) || GetFileType((void *)_get_osfhandle(_fileno(f))) != 3) return;         /* 3: FILE_TYPE_PIPE */
  if (fmn_win_cp != 0) SetConsoleOutputCP(fmn_win_cp);
  TerminateProcess(GetCurrentProcess(), 141);        /* as _exit in a signal handler: no lock is taken, no other thread is waited for */
}
#define FMN_WIN_OUT_CHECK(f) do { if (__builtin_expect(ferror(f) != 0, 0)) fmn_win_out_error(f); } while (0)

static __attribute__((unused)) size_t fmn_win_fwrite(const void *p, size_t s, size_t n, FILE *f) { size_t r = fwrite(p, s, n, f); FMN_WIN_OUT_CHECK(f); return r; }
static __attribute__((unused)) int fmn_win_fputs(const char *s, FILE *f) { int r = fputs(s, f); FMN_WIN_OUT_CHECK(f); return r; }
static __attribute__((unused)) int fmn_win_fputc(int c, FILE *f) { int r = fputc(c, f); FMN_WIN_OUT_CHECK(f); return r; }
static __attribute__((unused)) int fmn_win_fflush(FILE *f) { int r = fflush(f); if (f != NULL) FMN_WIN_OUT_CHECK(f); return r; }
static __attribute__((unused, format(printf, 2, 3))) int fmn_win_fprintf(FILE *f, const char *form, ...) {
  va_list a;
  int r;
  va_start(a, form); r = vfprintf(f, form, a); va_end(a);
  FMN_WIN_OUT_CHECK(f);
  return r;
}
static void fmn_win_out_end(void) { fmn_win_fflush(stdout); }                             /* what main's end leaves in the buffer */
__attribute__((constructor)) static void fmn_win_out_init(void) { atexit(fmn_win_out_end); }

#define fwrite(p, s, n, f) fmn_win_fwrite((p), (s), (n), (f))
#define fputs(s, f) fmn_win_fputs((s), (f))
#define fputc(c, f) fmn_win_fputc((c), (f))
#define fflush(f) fmn_win_fflush(f)
#define fprintf(...) fmn_win_fprintf(__VA_ARGS__)
#endif /* _WIN32 */
#endif /* FMN_WIN_OUT_H */
