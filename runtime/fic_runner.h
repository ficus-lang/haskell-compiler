/* fic_runner.h -- Ficus IO-b (docs/IO-DESIGN.md IO-D4 items 1 and 3): the conventions of the standalone runner of a worker, for
 * `.elm` and `.fic` programs alike. They are behaviour of the runner only (the generated main and this file): the program's own code
 * is what it was, and its JavaScript is unchanged (the node harness ficus-tests/io/elmrun.js gives the same conventions).
 * Emitted after runtime/fic_ports.h, only in a program that has flags or an outgoing port named `exit` (Ficus.Mono.Io), with
 * runtime/fic_io.h (argv, the stop of the scheduler, the exit code).
 *
 *   1. flags: FIC_FLAGS / FIC_FLAGS_FILE as before (fic_flags_env); with neither, FIC_NO_FLAGS=1 makes them absent (undefined, as
 *      Elm's init() without flags); otherwise the JSON list of argv[1..] (`[]` with no argument; invalid UTF-8 becomes
 *      U+FFFD, as node decodes its argv). `()` flags accept anything, so a program that does not read them is not affected.
 *   3. `port exit : Int -> Cmd msg`: a value sent on it is not printed; it ends the program as Cli.exit does: stdout is flushed, the
 *      scheduler runs nothing more (the rest of the turn included), the teardown is the one of a natural end, the exit code is the
 *      value's low 8 bits. node: process.exit in the port's subscriber, which also stops at once. A value that is not an integer is
 *      printed as on any other port.
 *   4. (IO-c) `port input : (String -> msg) -> Sub msg`: when FIC_PORTS_IN is not set, each line of stdin is sent on it, without its
 *      `\n` and one `\r` before it; a last line without `\n` is sent too; at the end of input nothing more. Bytes that are not
 *      UTF-8 become U+FFFD (as node decodes them). fd 0 is watched by the loop (runtime/fic_loop.h), so the program goes on while
 *      it waits; the watch keeps the program alive until the end of input. A port whose type does not take a String is Elm's crash
 *      (as FIC_PORTS_IN). node: ficus-tests/io/elmrun.js.
 */
#ifndef FIC_RUNNER_H
#define FIC_RUNNER_H

/* the length of the valid UTF-8 sequence at p (1 to 4), or 0 when it is not valid; *bad is then the length of its maximal valid
   prefix (at least 1), which becomes one U+FFFD (as JavaScript's TextDecoder; the rule of fic_ffi_string) */
static size_t fic_runner_utf8_at(const unsigned char *p, size_t n, size_t *bad) {
  unsigned char c = p[0], lo = 0x80, hi = 0xBF;
  size_t need, i;
  if (c < 0x80) return 1;
  if (c >= 0xC2 && c <= 0xDF) need = 2;
  else if (c >= 0xE0 && c <= 0xEF) { need = 3; if (c == 0xE0) lo = 0xA0; if (c == 0xED) hi = 0x9F; }
  else if (c >= 0xF0 && c <= 0xF4) { need = 4; if (c == 0xF0) lo = 0x90; if (c == 0xF4) hi = 0x8F; }
  else { *bad = 1; return 0; }
  for (i = 1; i < need; i++) {
    unsigned char lo_i = i == 1 ? lo : 0x80, hi_i = i == 1 ? hi : 0xBF;
    if (i >= n || p[i] < lo_i || p[i] > hi_i) { *bad = i; return 0; }
  }
  return need;
}

/* the flags of the runner: FIC_FLAGS / FIC_FLAGS_FILE, else absent with FIC_NO_FLAGS=1, else argv[1..] as a JSON list of strings */
static FIC_UNUSED fic_hv fic_runner_flags(void) {
  const char *t = getenv("FIC_FLAGS"), *f = getenv("FIC_FLAGS_FILE");
  size_t cap = 3, n = 0, k, bad;
  int i;
  char *buf;
  fic_hv v;
  const char *nf = getenv("FIC_NO_FLAGS");
  if ((t != NULL && *t != 0) || (f != NULL && *f != 0)) return fic_flags_env();
  if (nf != NULL && strcmp(nf, "1") == 0) return fic_flags_env();     /* absent flags (undefined): fic_flags_env with neither set */
  for (i = 1; i < fic_io_argc; i++) cap += 6 * strlen(fic_io_argv[i]) + 3;     /* \u00XX is 6 bytes for 1; U+FFFD 3 for at least 1 */
  buf = (char *)malloc(cap);
  if (buf == NULL) { fputs("out of memory\n", stderr); exit(1); }
  buf[n++] = '[';
  for (i = 1; i < fic_io_argc; i++) {
    const unsigned char *p = (const unsigned char *)fic_io_argv[i];
    size_t len = strlen(fic_io_argv[i]), j = 0;
    if (i > 1) buf[n++] = ',';
    buf[n++] = '"';
    while (j < len) {
      unsigned char c = p[j];
      if (c == '"' || c == '\\') { buf[n++] = '\\'; buf[n++] = (char)c; j++; }
      else if (c < 0x20) { n += (size_t)sprintf(buf + n, "\\u%04x", c); j++; }
      else if ((k = fic_runner_utf8_at(p + j, len - j, &bad)) != 0) { memcpy(buf + n, p + j, k); n += k; j += k; }
      else { buf[n++] = (char)0xEF; buf[n++] = (char)0xBF; buf[n++] = (char)0xBD; j += bad; }
    }
    buf[n++] = '"';
  }
  buf[n++] = ']';
  v = fic_hv_from_json(buf, n);
  free(buf);
  if (v == NULL) { fflush(stdout); fputs("the runner: the arguments are not valid JSON (internal)\n", stderr); exit(1); }
  return v;
}

#ifdef FIC_SCHED_H
/* the subscriber of `port exit` (the printer of fic_runner_start is taken off that port first) */
static void fic_runner_exit(void *env, fic_hv v) {
  if (v->tag == FIC_TAG_JINT) fic_io_exit(((fic_jint *)v)->i);
  else fic_runner_print(env, v);
}

static FIC_UNUSED void fic_runner_exit_port(void) {
  int i;
  for (i = 0; i < fic_nmgr; i++)
    if (fic_mgrs[i].kind == FIC_MGR_PORT_OUT && strcmp(fic_mgrs[i].name, "exit") == 0) {
      fic_port_unsubscribe("exit", fic_runner_print, (void *)fic_mgrs[i].name);
      fic_port_subscribe("exit", fic_runner_exit, (void *)fic_mgrs[i].name);
    }
}

#ifdef FIC_LOOP_H
/* ---- IO-c (item 4): stdin lines on `port input` ---- */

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

static void fic_rin_cb(int fd, int revents, void *env) {
  ssize_t got;
  size_t i, from = 0;
  (void)revents; (void)env;
  if (fic_rin_cap - fic_rin_len < 65536) {
    size_t cap = fic_rin_cap == 0 ? 131072 : fic_rin_cap * 2;
    char *b = (char *)realloc(fic_rin_buf, cap);
    if (b == NULL) { fputs("out of memory\n", stderr); exit(1); }
    fic_rin_buf = b; fic_rin_cap = cap;
  }
  got = read(fd, fic_rin_buf + fic_rin_len, 65536);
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
#endif
#endif

#endif /* FIC_RUNNER_H */
