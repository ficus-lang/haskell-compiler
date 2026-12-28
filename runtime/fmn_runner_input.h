/* fmn_runner_input.h -- Firmiana IO-c (docs/IO-DESIGN.md IO-D4 item 4): the runner's `port input`. Emitted after runtime/fmn_runner.h
 * (and runtime/fmn_loop.h before the scheduler) only in a program with an incoming port named `input` (Firmiana.Mono.Stdin), so the C
 * text of every other runner program is unchanged.
 *
 *   `port input : (String -> msg) -> Sub msg`: when FMN_PORTS_IN is not set, each line of stdin is sent on it, without its `\n` and
 *   one `\r` before it; a last line without `\n` is sent too; at the end of input nothing more. Bytes that are not UTF-8 become
 *   U+FFFD (as node decodes them). fd 0 is watched by the loop (runtime/fmn_loop.h), so the program goes on while it waits; the watch
 *   keeps the program alive until the end of input. A port whose type does not take a String is Elm's crash (as FMN_PORTS_IN).
 *   node: firmiana-tests/io/elmrun.js.
 */
#ifndef FMN_RUNNER_INPUT_H
#define FMN_RUNNER_INPUT_H
static char *fmn_rin_buf;
static size_t fmn_rin_len, fmn_rin_cap;
static int fmn_rin_watch;

static void fmn_rin_free(void) {
  free(fmn_rin_buf); fmn_rin_buf = NULL; fmn_rin_len = fmn_rin_cap = 0;
  if (fmn_rin_watch > 0) fmn_loop_unwatch(fmn_rin_watch);
  fmn_rin_watch = 0;
}

/* one line (without its \n) on `input`, invalid UTF-8 repaired to U+FFFD */
static void fmn_rin_send(const char *p, size_t n) {
  size_t cap = fmn_size((int64_t)n, 3, 1), k, bad, j = 0, o = 0;
  char *t = (char *)malloc(cap);
  fmn_hv v;
  int rc;
  if (t == NULL) { fputs("out of memory\n", stderr); exit(1); }
  if (n > 0 && p[n - 1] == '\r') n--;
  while (j < n) {
    if ((k = fmn_runner_utf8_at((const unsigned char *)p + j, n - j, &bad)) != 0) { memcpy(t + o, p + j, k); o += k; j += k; }
    else { t[o++] = (char)0xEF; t[o++] = (char)0xBF; t[o++] = (char)0xBD; j += bad; }
  }
  v = fmn_hv_string(t, o);
  free(t);
  rc = fmn_port_send("input", v);
  if (rc == FMN_E_DECODE) {
    fflush(stdout);
    fprintf(stderr, "Trying to send an unexpected type of value through port `input`:\n%s\n", fmn_port_error());
    exit(1);
  }
  if (rc != FMN_OK && rc != FMN_E_STOPPED) { fflush(stdout); fprintf(stderr, "%s\n", fmn_port_error()); exit(1); }
}

static void fmn_rin_cb(fmn_loop_fd fd, int revents, void *env) {
  ssize_t got;
  size_t i, from = 0;
  (void)revents; (void)env;
  if (fmn_rin_cap - fmn_rin_len < 65536) {
    size_t cap = fmn_rin_cap == 0 ? 131072 : fmn_rin_cap * 2;
    char *b = cap <= fmn_rin_cap ? NULL : (char *)realloc(fmn_rin_buf, cap);
    if (b == NULL) { fputs("out of memory\n", stderr); exit(1); }
    fmn_rin_buf = b; fmn_rin_cap = cap;
  }
  got = fmn_loop_read0(fd, fmn_rin_buf + fmn_rin_len, 65536);
  if (got < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (got <= 0) {                                    /* the end of input (or an error: the same, nothing more is sent) */
    if (fmn_rin_len > 0 && fmn_io_code < 0) fmn_rin_send(fmn_rin_buf, fmn_rin_len);
    fmn_rin_free();
    return;
  }
  fmn_rin_len += (size_t)got;
  for (i = fmn_rin_len - (size_t)got; i < fmn_rin_len && fmn_io_code < 0; i++)
    if (fmn_rin_buf[i] == '\n') { fmn_rin_send(fmn_rin_buf + from, i - from); from = i + 1; }
  if (fmn_io_code >= 0) { fmn_rin_free(); return; }  /* `port exit` (or Cli.exit) ended the program */
  memmove(fmn_rin_buf, fmn_rin_buf + from, fmn_rin_len - from);
  fmn_rin_len -= from;
}

static FMN_UNUSED void fmn_runner_input(void) {
  const char *path = getenv("FMN_PORTS_IN");
  if (path != NULL && *path != 0) return;
  fmn_rin_watch = fmn_loop_watch(0, POLLIN, fmn_rin_cb, NULL);
  if (fmn_rin_watch < 0) { fputs("out of memory\n", stderr); exit(1); }
  fmn_loop_on_teardown(fmn_rin_free);
}
#endif /* FMN_RUNNER_INPUT_H */
