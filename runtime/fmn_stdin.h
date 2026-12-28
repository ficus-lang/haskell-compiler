/* fmn_stdin.h -- Firmiana IO-c (docs/IO-DESIGN.md IO-D6, IO-D7, IO-D10, "Lines"): the C shims of Console's reads (overlay/Console.fmn),
 * `extern task async` declarations (FFI-e2). Emitted after runtime/fmn_ffi_async.h in a program that reaches one of them.
 *
 *   One buffer of stdin (plain malloc memory owned by the runtime, never a Firmiana value) serves every read, so readLine, readChunk,
 *   readAll and readAllBytes can be mixed. A read that the buffer answers finishes at once (0 or 1, as a synchronous extern task);
 *   when fd 0 is ready (poll with timeout 0) it is read at once too. Otherwise the request is queued (requests are answered in the
 *   order they were made, also across processes), fd 0 is watched (runtime/fmn_loop.h) and each POLLIN reads once (64 KiB at most)
 *   into the buffer; a completion is posted (fmn_ffi_succeed_*). fd 0 is never made O_NONBLOCK; stdout is flushed before a read.
 *   A kill of the waiting process removes its request (the bytes read stay in the buffer); the watch ends with the last request.
 *   An answer is posted with the bytes it consumed: if its reader is killed before the answer is applied (by an earlier post of the
 *   same drain), the bytes go back to the front of the buffer, in their order. A closed stdin (EBADF) is the end of input, as on node.
 *   - readLine: the bytes up to a `\n`, without it and without one `\r` before it; a last line without `\n` is returned as it is;
 *     then end of input. A line that is not UTF-8 fails with -1 - offset (Io's InvalidUtf8, the offset in the line); the line is
 *     consumed, so the next read goes on after it.
 *   - readChunk n: what the buffer holds now (after one read if it holds nothing), at most n bytes; n < 1 fails with EINVAL.
 *   - readAll, readAllBytes: everything up to the end of input ("" at the end). readAll checks UTF-8 as readLine does.
 *   End of input is sticky: the error code FMN_STDIN_EOF (not an errno index; the overlay turns it into Nothing or ""). A read error
 *   fails the oldest request with its index in Io's errno table (EISDIR for a directory); it is not sticky.
 */
#ifndef FMN_STDIN_H
#define FMN_STDIN_H

#define FMN_STDIN_EOF 1000                   /* the error code of the end of input (overlay/Console.fmn eofCode) */
#define FMN_STDIN_READ 65536

enum { FMN_IN_LINE, FMN_IN_CHUNK, FMN_IN_ALL, FMN_IN_ALL_BYTES };

typedef struct fmn_in_req { fmn_ffi_pending pt; int kind; int64_t n; struct fmn_in_req *next; } fmn_in_req;

static char *fmn_in_buf;
static size_t fmn_in_start, fmn_in_end, fmn_in_cap, fmn_in_scan;   /* the bytes not consumed are [start, end); no \n in [start, scan) */
static int fmn_in_eof;
static int fmn_in_watch;                       /* the id of the watch of fd 0, or 0 */
static fmn_in_req *fmn_in_head, *fmn_in_tail;
static size_t fmn_in_flight;                   /* answers posted, not yet applied */
static size_t fmn_in_pb;                       /* bytes put back at the front since no answer was in flight */
static int fmn_in_serve_posted;

/* n bytes were consumed from the front: they come out of the put back bytes first */
static void fmn_in_took(size_t n) { fmn_in_pb -= n < fmn_in_pb ? n : fmn_in_pb; }

/* the index of errno e in Io's table (Io.fmnFromCode, runtime/fmn_fs.h fmn_fs_errno); the errors a read of fd 0 can give */
static int64_t fmn_in_errno(int e) {
  switch (e) {
  case EISDIR: return 6;
  case EINVAL: return 8;
  case EBADF: return 9;
  case EIO: return 10;
  case EAGAIN: return 21;
  case EINTR: return 22;
  case ENXIO: return 26;
  default: return 0;
  }
}

static void fmn_in_end_all(void);

/* reads once from fd 0 into the buffer: > 0 bytes, 0 end of input, -1 error (errno), -2 nothing now (EAGAIN, EINTR) */
static int64_t fmn_in_fill(void) {
  int64_t got;
  if (fmn_in_start == fmn_in_end) fmn_in_start = fmn_in_end = fmn_in_scan = 0;
  if (fmn_in_cap - fmn_in_end < FMN_STDIN_READ) {
    if (fmn_in_start > 0 && fmn_in_start >= fmn_in_cap / 2) {
      memmove(fmn_in_buf, fmn_in_buf + fmn_in_start, fmn_in_end - fmn_in_start);
      fmn_in_end -= fmn_in_start; fmn_in_scan -= fmn_in_start; fmn_in_start = 0;
    }
    if (fmn_in_cap - fmn_in_end < FMN_STDIN_READ) {
      size_t cap = fmn_in_cap == 0 ? 2 * FMN_STDIN_READ : fmn_in_cap * 2;
      char *b;
      while (cap - fmn_in_end < FMN_STDIN_READ) cap *= 2;
      b = cap <= fmn_in_cap ? NULL : (char *)realloc(fmn_in_buf, cap);     /* wasm32: twice the size may not fit */
      if (b == NULL) { fflush(stdout); fputs("Console: out of memory reading stdin\n", stderr); exit(1); }
      fmn_in_buf = b; fmn_in_cap = cap;
      fmn_loop_on_teardown(fmn_in_end_all);
    }
  }
  got = fmn_loop_read0(0, fmn_in_buf + fmn_in_end, FMN_STDIN_READ);
  if (got > 0) { fmn_in_end += (size_t)got; return got; }
  if (got == 0) { fmn_in_eof = 1; return 0; }
  if (errno == EBADF) { fmn_in_eof = 1; return 0; }                 /* a closed stdin is the end of input (as node, which reopens it) */
  if (errno == EAGAIN || errno == EINTR) return -2;
  return -1;
}

/* the first offset in [p, p + n) that does not start a valid UTF-8 sequence, or -1 */
static int64_t fmn_in_bad_utf8(const char *p, size_t n) { return fmn_ffi_utf8_bad(p, n); }

/* the answer of the buffer to a request: 0 succeed (*p, *n: the bytes, consumed already; the buffer stays valid until the next fill),
   1 fail (*err), 2 not yet */
static int fmn_in_answer(int kind, int64_t want, const char **p, size_t *n, int64_t *err) {
  size_t avail = fmn_in_end - fmn_in_start, j;
  const char *s = fmn_in_buf == NULL ? "" : fmn_in_buf + fmn_in_start;
  int64_t bad;
  switch (kind) {
  case FMN_IN_LINE: {
    char *nl = fmn_in_scan < fmn_in_end ? (char *)memchr(fmn_in_buf + fmn_in_scan, '\n', fmn_in_end - fmn_in_scan) : NULL;
    size_t len, take;
    if (nl != NULL) { j = (size_t)(nl - s); take = j + 1; len = j > 0 && s[j - 1] == '\r' ? j - 1 : j; }
    else if (fmn_in_eof) { if (avail == 0) { *err = FMN_STDIN_EOF; return 1; } take = len = avail; }
    else { fmn_in_scan = fmn_in_end; return 2; }
    fmn_in_start += take; fmn_in_scan = fmn_in_start; fmn_in_took(take);
    bad = fmn_in_bad_utf8(s, len);
    if (bad >= 0) { *err = -1 - bad; return 1; }
    *p = s; *n = len;
    return 0;
  }
  case FMN_IN_CHUNK:
    if (want < 1) { *err = 8; return 1; }                          /* EINVAL */
    if (avail == 0) { if (fmn_in_eof) { *err = FMN_STDIN_EOF; return 1; } return 2; }
    *n = (uint64_t)want < (uint64_t)avail ? (size_t)want : avail;
    *p = s; fmn_in_start += *n; fmn_in_took(*n);
    if (fmn_in_scan < fmn_in_start) fmn_in_scan = fmn_in_start;
    return 0;
  default:                                                          /* FMN_IN_ALL, FMN_IN_ALL_BYTES */
    if (!fmn_in_eof) return 2;
    fmn_in_start = fmn_in_scan = fmn_in_end; fmn_in_took(avail);
    if (kind == FMN_IN_ALL && (bad = fmn_in_bad_utf8(s, avail)) >= 0) { *err = -1 - bad; return 1; }
    *p = s; *n = avail;
    return 0;
  }
}

static int fmn_in_ready_now(void) {
#ifdef _WIN32
  return fmn_win_in_ready();
#else
  struct pollfd pf;
  pf.fd = 0; pf.events = POLLIN; pf.revents = 0;
  return poll(&pf, 1, 0) > 0;
#endif
}

static void fmn_in_cb(fmn_loop_fd fd, int revents, void *env);

static void fmn_in_unlink(fmn_in_req *r) {
  fmn_in_req **q = &fmn_in_head, *prev = NULL;
  while (*q != NULL && *q != r) { prev = *q; q = &(*q)->next; }
  if (*q == NULL) return;
  *q = r->next;
  if (fmn_in_tail == r) fmn_in_tail = prev;
  if (fmn_in_head == NULL && fmn_in_watch != 0) { fmn_loop_unwatch(fmn_in_watch); fmn_in_watch = 0; }
}

/* a kill of the waiting process (or the end of the program): its request goes; what was read stays in the buffer */
static void fmn_in_cancel(fmn_ffi_pending pt, void *env) {
  (void)pt;
  fmn_in_unlink((fmn_in_req *)env);
  free(env);
}

static void fmn_in_serve(void);

/* the bytes of an answer whose reader was killed before it was applied go back to the front of the buffer, after the ones put back
   earlier in the same run of answers (they were consumed in that order), so no input is lost */
static void fmn_in_putback(const char *raw, size_t n) {
  size_t pos;
  if (fmn_in_cap - fmn_in_end < n) {
    size_t cap = fmn_in_cap == 0 ? 2 * FMN_STDIN_READ : fmn_in_cap;
    char *b;
    while (cap - fmn_in_end < n) cap *= 2;
    b = cap <= fmn_in_cap ? NULL : (char *)realloc(fmn_in_buf, cap);     /* wasm32: twice the size may not fit */
    if (b == NULL) { fflush(stdout); fputs("Console: out of memory reading stdin\n", stderr); exit(1); }
    fmn_in_buf = b; fmn_in_cap = cap;
    fmn_loop_on_teardown(fmn_in_end_all);
  }
  pos = fmn_in_start + (fmn_in_pb < fmn_in_end - fmn_in_start ? fmn_in_pb : fmn_in_end - fmn_in_start);
  memmove(fmn_in_buf + pos + n, fmn_in_buf + pos, fmn_in_end - pos);
  memcpy(fmn_in_buf + pos, raw, n);
  fmn_in_end += n; fmn_in_pb += n; fmn_in_scan = fmn_in_start;
}

static void fmn_in_serve_post(void *env) { (void)env; fmn_in_serve_posted = 0; fmn_in_serve(); }

typedef struct { fmn_ffia_msg *m; char *raw; size_t nraw; } fmn_in_answered;

/* a posted answer, applied at the top of a turn: when its reader was killed meanwhile, its bytes are put back (IO-c review fix) */
static void fmn_in_deliver(void *env) {
  fmn_in_answered *a = (fmn_in_answered *)env;
  fmn_in_flight--;
  if (a->nraw > 0 && fmn_ffia_find(a->m->pt) < 0) {
    fmn_in_putback(a->raw, a->nraw);
    if (fmn_in_head != NULL && !fmn_in_serve_posted) { fmn_in_serve_posted = 1; fmn_post(fmn_in_serve_post, NULL); }
  }
  if (fmn_in_flight == 0) fmn_in_pb = 0;
  fmn_ffia_apply(a->m);                                            /* a stale token: ignored and counted */
  free(a->raw); free(a);
}

/* the answer of request r (consumed raw bytes [raw, raw + nraw)) is posted */
static void fmn_in_post(fmn_in_req *r, int ans, const char *p, size_t n, int64_t err, const char *raw, size_t nraw) {
  fmn_in_answered *a = (fmn_in_answered *)malloc(sizeof *a);
  fmn_ffia_msg *m = (fmn_ffia_msg *)malloc(sizeof *m);
  int bytes = r->kind == FMN_IN_CHUNK || r->kind == FMN_IN_ALL_BYTES;
  if (a == NULL || m == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  m->pt = r->pt; m->ok = ans == 0; m->valid = ans == 0 && !bytes;      /* LINE and ALL: fmn_in_answer checked these bytes (RT-PERF1) */
  m->i = err; m->d = 0; m->n = ans == 0 ? n : 0; m->bytes = NULL;
  m->cls = ans != 0 ? FMN_FFIA_INT : bytes ? FMN_FFIA_BYTES : FMN_FFIA_STRING;
  m->fn = ans != 0 ? "fmn_ffi_fail_int" : bytes ? "fmn_ffi_succeed_bytes" : "fmn_ffi_succeed_string";
  if (ans == 0) {
    m->bytes = (unsigned char *)malloc(n == 0 ? 1 : n);
    if (m->bytes == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
    if (n != 0) memcpy(m->bytes, p, n);
  }
  a->m = m; a->nraw = nraw; a->raw = NULL;
  if (nraw > 0) {
    a->raw = (char *)malloc(nraw);
    if (a->raw == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
    memcpy(a->raw, raw, nraw);
  }
  fmn_in_flight++;
  if (fmn_post(fmn_in_deliver, a) != 0) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
}

/* the queued requests that the buffer answers now are completed (posted), in order */
static void fmn_in_serve(void) {
  while (fmn_in_head != NULL) {
    fmn_in_req *r = fmn_in_head;
    const char *p = NULL;
    size_t n = 0;
    int64_t err = 0;
    size_t before = fmn_in_start;
    int a = fmn_in_answer(r->kind, r->n, &p, &n, &err);
    if (a == 2) return;
    fmn_ffi_on_cancel(r->pt, NULL, NULL);                     /* the request is answered: a later kill finds nothing to cancel */
    fmn_in_post(r, a, p, n, err, fmn_in_buf == NULL ? NULL : fmn_in_buf + before, fmn_in_start - before);
    fmn_in_unlink(r);
    free(r);
  }
}

/* fd 0 is ready (the loop, between two turns): one read, then the requests it answers */
static void fmn_in_cb(fmn_loop_fd fd, int revents, void *env) {
  int64_t got;
  (void)fd; (void)revents; (void)env;
  if (fmn_in_head == NULL) return;
  got = fmn_in_fill();
  if (got == -2) return;
  if (got == -1) {                                                 /* a read error fails the oldest request */
    fmn_in_req *r = fmn_in_head;
    fmn_ffi_on_cancel(r->pt, NULL, NULL);
    fmn_ffi_fail_int(r->pt, fmn_in_errno(errno));
    fmn_in_unlink(r);
    free(r);
    return;
  }
  fmn_in_serve();
}

/* the start of a read (the loop thread, inside a step) */
static int fmn_in_start_read(int kind, int64_t want, fmn_ref *ok, int64_t *err, fmn_ffi_pending pt) {
  fmn_in_req *r;
  fflush(stdout);                                                  /* IO-D9: before every stdin read */
  if (fmn_in_head == NULL) {                                       /* no earlier request waits: the buffer, then fd 0 if it is ready */
    for (;;) {
      const char *p = NULL;
      size_t n = 0;
      int64_t got;
      int a = fmn_in_answer(kind, want, &p, &n, err);
      if (a == 1) return 1;
      if (a == 0) {
        *ok = (kind == FMN_IN_CHUNK || kind == FMN_IN_ALL_BYTES) ? fmn_ffi_bytes((const uint8_t *)p, n) : fmn_ffi_string_valid(p, n);   /* LINE and ALL: fmn_in_answer checked these bytes */
        return 0;
      }
      if (!fmn_in_ready_now()) break;
      got = fmn_in_fill();
      if (got == -2) break;
      if (got == -1) { *err = fmn_in_errno(errno); return 1; }
    }
  }
  r = (fmn_in_req *)malloc(sizeof *r);
  if (r == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  r->pt = pt; r->kind = kind; r->n = want; r->next = NULL;
  if (fmn_in_tail != NULL) fmn_in_tail->next = r; else fmn_in_head = r;
  fmn_in_tail = r;
  fmn_ffi_on_cancel(pt, fmn_in_cancel, r);
  fmn_ffia_on_fd(pt);                                              /* not a hold: the watch keeps the loop going */
  if (fmn_in_watch == 0) {
    fmn_in_watch = fmn_loop_watch(0, POLLIN, fmn_in_cb, NULL);
    if (fmn_in_watch < 0) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  }
  return FMN_FFI_PENDING;
}

int fmn_io_read_line(fmn_ref *ok, int64_t *err, fmn_ffi_pending pt) { return fmn_in_start_read(FMN_IN_LINE, 0, ok, err, pt); }
int fmn_io_read_chunk(int64_t n, fmn_ref *ok, int64_t *err, fmn_ffi_pending pt) { return fmn_in_start_read(FMN_IN_CHUNK, n, ok, err, pt); }
int fmn_io_read_all(fmn_ref *ok, int64_t *err, fmn_ffi_pending pt) { return fmn_in_start_read(FMN_IN_ALL, 0, ok, err, pt); }
int fmn_io_read_all_bytes(fmn_ref *ok, int64_t *err, fmn_ffi_pending pt) { return fmn_in_start_read(FMN_IN_ALL_BYTES, 0, ok, err, pt); }

/* the teardown (fmn_loop.h): the buffer is freed (the requests were cancelled before, by fmn_ffia_teardown) */
static void fmn_in_end_all(void) {
  while (fmn_in_head != NULL) { fmn_in_req *r = fmn_in_head; fmn_in_head = r->next; free(r); }
  fmn_in_tail = NULL;
  free(fmn_in_buf); fmn_in_buf = NULL; fmn_in_start = fmn_in_end = fmn_in_cap = fmn_in_scan = 0; fmn_in_pb = 0;
  fmn_in_watch = 0;
}

#endif /* FMN_STDIN_H */
