/* fic_runner_input.h -- Ficus IO-c (docs/IO-DESIGN.md IO-D4 item 4): the runner's `port input`. Emitted after runtime/fic_runner.h
 * (and runtime/fic_loop.h before the scheduler) only in a program with an incoming port named `input` (Ficus.Mono.Stdin), so the C
 * text of every other runner program is unchanged.
 *
 *   `port input : (String -> msg) -> Sub msg`: when FIC_PORTS_IN is not set, each line of stdin is sent on it, without its `\n` and
 *   one `\r` before it; a last line without `\n` is sent too; at the end of input nothing more. Bytes that are not UTF-8 become
 *   U+FFFD (as node decodes them). fd 0 is watched by the loop (runtime/fic_loop.h), so the program goes on while it waits; the watch
 *   keeps the program alive until the end of input. A port whose type does not take a String is Elm's crash (as FIC_PORTS_IN).
 *   node: ficus-tests/io/elmrun.js.
 */
#ifndef FIC_RUNNER_INPUT_H
#define FIC_RUNNER_INPUT_H
static char *fic_rin_buf;
static size_t fic_rin_len, fic_rin_cap;
static int fic_rin_watch;

static void fic_rin_free(void) {
  free(fic_rin_buf); fic_rin_buf = NULL; fic_rin_len = fic_rin_cap = 0;
  if (fic_rin_watch > 0) fic_loop_unwatch(fic_rin_watch);
  fic_rin_watch = 0;
}

/* one line (without its \n) on `input`, invalid UTF-8 repaired to U+FFFD */
static void fic_rin_send(const char *p, size_t n) {
  size_t cap = 3 * n + 1, k, bad, j = 0, o = 0;
  char *t = (char *)malloc(cap);
  fic_hv v;
  int rc;
  if (t == NULL) { fputs("out of memory\n", stderr); exit(1); }
  if (n > 0 && p[n - 1] == '\r') n--;
  while (j < n) {
    if ((k = fic_runner_utf8_at((const unsigned char *)p + j, n - j, &bad)) != 0) { memcpy(t + o, p + j, k); o += k; j += k; }
    else { t[o++] = (char)0xEF; t[o++] = (char)0xBF; t[o++] = (char)0xBD; j += bad; }
  }
  v = fic_hv_string(t, o);
  free(t);
  rc = fic_port_send("input", v);
  if (rc == FIC_E_DECODE) {
    fflush(stdout);
    fprintf(stderr, "Trying to send an unexpected type of value through port `input`:\n%s\n", fic_port_error());
    exit(1);
  }
  if (rc != FIC_OK && rc != FIC_E_STOPPED) { fflush(stdout); fprintf(stderr, "%s\n", fic_port_error()); exit(1); }
}

static void fic_rin_cb(fic_loop_fd fd, int revents, void *env) {
  ssize_t got;
  size_t i, from = 0;
  (void)revents; (void)env;
  if (fic_rin_cap - fic_rin_len < 65536) {
    size_t cap = fic_rin_cap == 0 ? 131072 : fic_rin_cap * 2;
    char *b = (char *)realloc(fic_rin_buf, cap);
    if (b == NULL) { fputs("out of memory\n", stderr); exit(1); }
    fic_rin_buf = b; fic_rin_cap = cap;
  }
  got = fic_loop_read0(fd, fic_rin_buf + fic_rin_len, 65536);
  if (got < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (got <= 0) {                                    /* the end of input (or an error: the same, nothing more is sent) */
    if (fic_rin_len > 0 && fic_io_code < 0) fic_rin_send(fic_rin_buf, fic_rin_len);
    fic_rin_free();
    return;
  }
  fic_rin_len += (size_t)got;
  for (i = fic_rin_len - (size_t)got; i < fic_rin_len && fic_io_code < 0; i++)
    if (fic_rin_buf[i] == '\n') { fic_rin_send(fic_rin_buf + from, i - from); from = i + 1; }
  if (fic_io_code >= 0) { fic_rin_free(); return; }  /* `port exit` (or Cli.exit) ended the program */
  memmove(fic_rin_buf, fic_rin_buf + from, fic_rin_len - from);
  fic_rin_len -= from;
}

static FIC_UNUSED void fic_runner_input(void) {
  const char *path = getenv("FIC_PORTS_IN");
  if (path != NULL && *path != 0) return;
  fic_rin_watch = fic_loop_watch(0, POLLIN, fic_rin_cb, NULL);
  if (fic_rin_watch < 0) { fputs("out of memory\n", stderr); exit(1); }
  fic_loop_on_teardown(fic_rin_free);
}
#endif /* FIC_RUNNER_INPUT_H */
