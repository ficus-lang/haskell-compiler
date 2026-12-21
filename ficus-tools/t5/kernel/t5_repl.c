/* t5_repl.c: one line of standard input for the translated compiler's `repl` (WIN-D4b1; terminal/src/ReplInput.hs has the Haskell compiler's
   own, Haskeline). The answer is 'L' and the line (without its "\n"), 'E' (the end of the input; a last line without "\n" comes as a line first)
   or 'I' (Ctrl+C: the terminal drops what was typed, the line goes on at the next prompt).

   Linux and macOS: while this waits for input, SIGINT is caught. The program has more than one thread and the signal can be delivered to any of
   them, so a read that ends with EINTR is not what tells: the handler writes a byte to a pipe and a "\\n" to the terminal (so that the next prompt
   is on a line of its own, as Haskeline's does), and poll waits for the pipe and for fd 0. On a terminal the end of the input (Ctrl+D) is also
   followed by a "\\n". Windows (WIN-D4b-4): t5_repl_win.h. The runtime's fic_stdin.h is not used: the repl is the only thing that reads fd 0
   in this program. Input beyond the line is kept for the next call. */
#include "fic_ffi.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>
#endif

static char *kept;
static size_t kept_n, kept_cap;

#ifndef _WIN32
static int wake[2] = { -1, -1 };

static void on_interrupt(int signal_number) {
  ssize_t ignored;
  int saved = errno;
  (void)signal_number;
  ignored = write(1, "\n", 1);
  ignored = write(wake[1], "x", 1);
  (void)ignored;
  errno = saved;
}

static int wake_up_pipe(void) {
  if (wake[0] >= 0) return 0;
  if (pipe(wake) != 0) { wake[0] = wake[1] = -1; return -1; }
  for (int i = 0; i < 2; i++) {
    fcntl(wake[i], F_SETFD, FD_CLOEXEC);
    fcntl(wake[i], F_SETFL, fcntl(wake[i], F_GETFL) | O_NONBLOCK);
  }
  return 0;
}

static void drain(void) {
  char junk[64];
  while (read(wake[0], junk, sizeof junk) > 0) {}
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

/* the end of the input: a last line without "\n" comes as a line first */
static int end_of_input(fic_str *ok) {
  if (kept_n) {
    reply(ok, 'L', kept, kept_n);
    kept_n = 0;
    return 0;
  }
  return reply(ok, 'E', "", 0);
}

static void keep(const char *text, size_t n) {
  if (kept_n + n > kept_cap) {
    kept_cap = (kept_n + n) * 2;
    kept = realloc(kept, kept_cap);
    if (kept == NULL) abort();
  }
  memcpy(kept + kept_n, text, n);
  kept_n += n;
}

#ifdef _WIN32
#include "t5_repl_win.h"

int t5_repl_read(fic_str *ok, fic_str *err) {
  (void)err;
  if (take_line(ok)) return 0;
  return win_read(ok);
}

/* withReader, when the session begins (WIN-FIX1): from here on Ctrl+C never ends the program (t5_repl_winctl.h) */
int t5_repl_begin(fic_str *err) {
  (void)err;
  ctl_begin();
  return 0;
}
#else
/* withReader, when the session begins: nothing to do here (SIGINT is caught while a read waits, as before) */
int t5_repl_begin(fic_str *err) {
  (void)err;
  return 0;
}

int t5_repl_read(fic_str *ok, fic_str *err) {
  struct sigaction on, before;
  (void)err;
  if (take_line(ok)) return 0;
  if (wake_up_pipe() != 0) return reply(ok, 'E', "", 0);
  drain();
  memset(&on, 0, sizeof on);
  on.sa_handler = on_interrupt;
  sigemptyset(&on.sa_mask);
  sigaction(SIGINT, &on, &before);
  for (;;) {
    char chunk[4096];
    long got;
    struct pollfd pf[2];
    pf[0].fd = 0; pf[0].events = POLLIN; pf[0].revents = 0;
    pf[1].fd = wake[0]; pf[1].events = POLLIN; pf[1].revents = 0;
    if (poll(pf, 2, -1) < 0) {
      if (errno == EINTR) continue;
      sigaction(SIGINT, &before, NULL);
      return reply(ok, 'E', "", 0);
    }
    if (pf[1].revents & POLLIN) {          /* Ctrl+C: the terminal has dropped what was typed */
      drain();
      sigaction(SIGINT, &before, NULL);
      kept_n = 0;
      return reply(ok, 'I', "", 0);
    }
    got = (long)read(0, chunk, sizeof chunk);
    if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
    if (got <= 0) {
      sigaction(SIGINT, &before, NULL);
      if (got == 0 && !kept_n && isatty(0)) { ssize_t ignored = write(1, "\n", 1); (void)ignored; }
      return end_of_input(ok);
    }
    keep(chunk, (size_t)got);
    if (memchr(kept + kept_n - (size_t)got, '\n', (size_t)got)) {
      sigaction(SIGINT, &before, NULL);
      take_line(ok);
      return 0;
    }
  }
}
#endif
