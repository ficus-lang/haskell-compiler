/* t5_repl.c: one line of standard input for the translated compiler's `repl` (WIN-D4b1; terminal/src/ReplInput.hs has the Haskell compiler's
   own, Haskeline). The answer is 'L' and the line (without its "\n"), 'E' (the end of the input; a last line without "\n" comes as a line first)
   or 'I' (Ctrl+C: the terminal drops what was typed, the line goes on at the next prompt).

   Linux and macOS: while this waits SIGINT is caught without restarting the read, and a "\n" is written so that the next prompt is on a line of
   its own (Haskeline's ESC E does the same). Windows: no Ctrl+C here yet (WIN-D4b-4). The runtime's fic_stdin.h is not used: it retries a read that a
   signal ended, and the repl is the only thing that reads fd 0 in this program. Input beyond the line is kept for the next call. */
#include "fic_ffi.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <io.h>
#else
#include <poll.h>
#include <signal.h>
#include <unistd.h>
#endif

static char *kept;
static size_t kept_n, kept_cap;

#ifndef _WIN32
static void on_interrupt(int signal_number) {
  ssize_t ignored;
  (void)signal_number;
  ignored = write(1, "\n", 1);
  (void)ignored;
}
#endif

static int reply(fic_str *ok, char kind, const char *text, size_t n) {
  char *s = malloc(n + 1);
  if (s == NULL) abort();
  s[0] = kind;
  if (n) memcpy(s + 1, text, n);
  *ok = fic_ffi_string(s, n + 1);
  free(s);
  return 0;
}

/* a line from `kept` (0: none) */
static int take_line(fic_str *ok) {
  char *nl = kept_n ? memchr(kept, '\n', kept_n) : NULL;
  size_t n;
  if (nl == NULL) return 0;
  n = (size_t)(nl - kept);
  reply(ok, 'L', kept, n);
  memmove(kept, nl + 1, kept_n - n - 1);
  kept_n -= n + 1;
  return 1;
}

int t5_repl_read(fic_str *ok, fic_str *err) {
  (void)err;
  if (take_line(ok)) return 0;
#ifndef _WIN32
  struct sigaction on, before;
  memset(&on, 0, sizeof on);
  on.sa_handler = on_interrupt;            /* no SA_RESTART: read ends with EINTR */
  sigemptyset(&on.sa_mask);
  sigaction(SIGINT, &on, &before);
#endif
  for (;;) {
    char chunk[4096];
    long got;
#ifdef _WIN32
    got = _read(0, chunk, sizeof chunk);
#else
    got = (long)read(0, chunk, sizeof chunk);
#endif
    if (got < 0 && errno == EINTR) {
#ifndef _WIN32
      sigaction(SIGINT, &before, NULL);
#endif
      kept_n = 0;                          /* what came of the dropped line */
      return reply(ok, 'I', "", 0);
    }
#ifndef _WIN32
    if (got < 0 && errno == EAGAIN) {
      struct pollfd pf;
      pf.fd = 0; pf.events = POLLIN; pf.revents = 0;
      if (poll(&pf, 1, -1) < 0 && errno == EINTR) { sigaction(SIGINT, &before, NULL); kept_n = 0; return reply(ok, 'I', "", 0); }
      continue;
    }
#endif
    if (got <= 0) {
#ifndef _WIN32
      sigaction(SIGINT, &before, NULL);
#endif
      if (kept_n) {                        /* the last line has no "\n" */
        reply(ok, 'L', kept, kept_n);
        kept_n = 0;
        return 0;
      }
      return reply(ok, 'E', "", 0);
    }
    if (kept_n + (size_t)got > kept_cap) {
      kept_cap = (kept_n + (size_t)got) * 2;
      kept = realloc(kept, kept_cap);
      if (kept == NULL) abort();
    }
    memcpy(kept + kept_n, chunk, (size_t)got);
    kept_n += (size_t)got;
    if (memchr(kept + kept_n - (size_t)got, '\n', (size_t)got)) {
#ifndef _WIN32
      sigaction(SIGINT, &before, NULL);
#endif
      take_line(ok);
      return 0;
    }
  }
}
