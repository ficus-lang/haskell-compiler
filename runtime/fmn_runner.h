/* fmn_runner.h -- Firmiana IO-b (docs/IO-DESIGN.md IO-D4 items 1 and 3): the conventions of the standalone runner of a worker, for
 * `.elm` and `.fmn` programs alike. They are behaviour of the runner only (the generated main and this file): the program's own code
 * is what it was, and its JavaScript is unchanged (the node harness firmiana-tests/io/elmrun.js gives the same conventions).
 * Emitted after runtime/fmn_ports.h, only in a program that has flags or an outgoing port named `exit` (Firmiana.Mono.Io), with
 * runtime/fmn_io.h (argv, the stop of the scheduler, the exit code).
 *
 *   1. flags: FMN_FLAGS / FMN_FLAGS_FILE as before (fmn_flags_env); with neither, FMN_NO_FLAGS=1 makes them absent (undefined, as
 *      Elm's init() without flags); otherwise the JSON list of argv[1..] (`[]` with no argument; invalid UTF-8 becomes
 *      U+FFFD, as node decodes its argv). `()` flags accept anything, so a program that does not read them is not affected.
 *   3. `port exit : Int -> Cmd msg`: a value sent on it is not printed; it ends the program as Cli.exit does: stdout is flushed, the
 *      scheduler runs nothing more (the rest of the turn included), the teardown is the one of a natural end, the exit code is the
 *      value's low 8 bits. node: process.exit in the port's subscriber, which also stops at once. A value that is not an integer is
 *      printed as on any other port.
 */
#ifndef FMN_RUNNER_H
#define FMN_RUNNER_H

/* the length of the valid UTF-8 sequence at p (1 to 4), or 0 when it is not valid; *bad is then the length of its maximal valid
   prefix (at least 1), which becomes one U+FFFD (as JavaScript's TextDecoder; the rule of fmn_ffi_string) */
static size_t fmn_runner_utf8_at(const unsigned char *p, size_t n, size_t *bad) {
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

/* the flags of the runner: FMN_FLAGS / FMN_FLAGS_FILE, else absent with FMN_NO_FLAGS=1, else argv[1..] as a JSON list of strings */
static FMN_UNUSED fmn_hv fmn_runner_flags(void) {
  const char *t = getenv("FMN_FLAGS"), *f = getenv("FMN_FLAGS_FILE");
  size_t cap = 3, n = 0, k, bad;
  int i;
  char *buf;
  fmn_hv v;
  const char *nf = getenv("FMN_NO_FLAGS");
  if ((t != NULL && *t != 0) || (f != NULL && *f != 0)) return fmn_flags_env();
  if (nf != NULL && strcmp(nf, "1") == 0) return fmn_flags_env();     /* absent flags (undefined): fmn_flags_env with neither set */
  for (i = 1; i < fmn_io_argc; i++) cap += 6 * strlen(fmn_io_argv[i]) + 3;     /* \u00XX is 6 bytes for 1; U+FFFD 3 for at least 1 */
  buf = (char *)malloc(cap);
  if (buf == NULL) { fputs("out of memory\n", stderr); exit(1); }
  buf[n++] = '[';
  for (i = 1; i < fmn_io_argc; i++) {
    const unsigned char *p = (const unsigned char *)fmn_io_argv[i];
    size_t len = strlen(fmn_io_argv[i]), j = 0;
    if (i > 1) buf[n++] = ',';
    buf[n++] = '"';
    while (j < len) {
      unsigned char c = p[j];
      if (c == '"' || c == '\\') { buf[n++] = '\\'; buf[n++] = (char)c; j++; }
      else if (c < 0x20) { n += (size_t)sprintf(buf + n, "\\u%04x", c); j++; }
      else if ((k = fmn_runner_utf8_at(p + j, len - j, &bad)) != 0) { memcpy(buf + n, p + j, k); n += k; j += k; }
      else { buf[n++] = (char)0xEF; buf[n++] = (char)0xBF; buf[n++] = (char)0xBD; j += bad; }
    }
    buf[n++] = '"';
  }
  buf[n++] = ']';
  v = fmn_hv_from_json(buf, n);
  free(buf);
  if (v == NULL) { fflush(stdout); fputs("the runner: the arguments are not valid JSON (internal)\n", stderr); exit(1); }
  return v;
}

#ifdef FMN_SCHED_H
/* the subscriber of `port exit` (the printer of fmn_runner_start is taken off that port first) */
static void fmn_runner_exit(void *env, fmn_hv v) {
  if (v->tag == FMN_TAG_JINT) fmn_io_exit(((fmn_jint *)v)->i);
  else fmn_runner_print(env, v);
}

static FMN_UNUSED void fmn_runner_exit_port(void) {
  int i;
  for (i = 0; i < fmn_nmgr; i++)
    if (fmn_mgrs[i].kind == FMN_MGR_PORT_OUT && strcmp(fmn_mgrs[i].name, "exit") == 0) {
      fmn_port_unsubscribe("exit", fmn_runner_print, (void *)fmn_mgrs[i].name);
      fmn_port_subscribe("exit", fmn_runner_exit, (void *)fmn_mgrs[i].name);
    }
}
#endif

#endif /* FMN_RUNNER_H */
