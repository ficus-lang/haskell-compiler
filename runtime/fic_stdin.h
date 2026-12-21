/* fic_stdin.h -- Ficus IO-c (docs/IO-DESIGN.md IO-D6, IO-D7, IO-D10, "Lines"): the C shims of Console's reads (overlay/Console.fic),
 * `extern task async` declarations (FFI-e2). Emitted after runtime/fic_ffi_async.h in a program that reaches one of them.
 *
 *   One buffer of stdin (plain malloc memory owned by the runtime, never a Ficus value) serves every read, so readLine, readChunk,
 *   readAll and readAllBytes can be mixed. A read that the buffer answers finishes at once (0 or 1, as a synchronous extern task);
 *   when fd 0 is ready (poll with timeout 0) it is read at once too. Otherwise the request is queued (requests are answered in the
 *   order they were made, also across processes), fd 0 is watched (runtime/fic_loop.h) and each POLLIN reads once (64 KiB at most)
 *   into the buffer; a completion is posted (fic_ffi_succeed_*). fd 0 is never made O_NONBLOCK; stdout is flushed before a read.
 *   A kill of the waiting process removes its request (the bytes read stay in the buffer); the watch ends with the last request.
 *   An answer is posted with the bytes it consumed: if its reader is killed before the answer is applied (by an earlier post of the
 *   same drain), the bytes go back to the front of the buffer, in their order. A closed stdin (EBADF) is the end of input, as on node.
 *   - readLine: the bytes up to a `\n`, without it and without one `\r` before it; a last line without `\n` is returned as it is;
 *     then end of input. A line that is not UTF-8 fails with -1 - offset (Io's InvalidUtf8, the offset in the line); the line is
 *     consumed, so the next read goes on after it.
 *   - readChunk n: what the buffer holds now (after one read if it holds nothing), at most n bytes; n < 1 fails with EINVAL.
 *   - readAll, readAllBytes: everything up to the end of input ("" at the end). readAll checks UTF-8 as readLine does.
 *   End of input is sticky: the error code FIC_STDIN_EOF (not an errno index; the overlay turns it into Nothing or ""). A read error
 *   fails the oldest request with its index in Io's errno table (EISDIR for a directory); it is not sticky.
 */
#ifndef FIC_STDIN_H
#define FIC_STDIN_H

#define FIC_STDIN_EOF 1000                   /* the error code of the end of input (overlay/Console.fic eofCode) */
#define FIC_STDIN_READ 65536

enum { FIC_IN_LINE, FIC_IN_CHUNK, FIC_IN_ALL, FIC_IN_ALL_BYTES };

typedef struct fic_in_req { fic_ffi_pending pt; int kind; int64_t n; struct fic_in_req *next; } fic_in_req;

static char *fic_in_buf;
static size_t fic_in_start, fic_in_end, fic_in_cap, fic_in_scan;   /* the bytes not consumed are [start, end); no \n in [start, scan) */
static int fic_in_eof;
static int fic_in_watch;                       /* the id of the watch of fd 0, or 0 */
static fic_in_req *fic_in_head, *fic_in_tail;
static size_t fic_in_flight;                   /* answers posted, not yet applied */
static size_t fic_in_pb;                       /* bytes put back at the front since no answer was in flight */
static int fic_in_serve_posted;

/* n bytes were consumed from the front: they come out of the put back bytes first */
static void fic_in_took(size_t n) { fic_in_pb -= n < fic_in_pb ? n : fic_in_pb; }

/* the index of errno e in Io's table (Io.ficFromCode, runtime/fic_fs.h fic_fs_errno); the errors a read of fd 0 can give */
static int64_t fic_in_errno(int e) {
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

static void fic_in_end_all(void);

/* reads once from fd 0 into the buffer: > 0 bytes, 0 end of input, -1 error (errno), -2 nothing now (EAGAIN, EINTR) */
static int64_t fic_in_fill(void) {
  int64_t got;
  if (fic_in_start == fic_in_end) fic_in_start = fic_in_end = fic_in_scan = 0;
  if (fic_in_cap - fic_in_end < FIC_STDIN_READ) {
    if (fic_in_start > 0 && fic_in_start >= fic_in_cap / 2) {
      memmove(fic_in_buf, fic_in_buf + fic_in_start, fic_in_end - fic_in_start);
      fic_in_end -= fic_in_start; fic_in_scan -= fic_in_start; fic_in_start = 0;
    }
    if (fic_in_cap - fic_in_end < FIC_STDIN_READ) {
      size_t cap = fic_in_cap == 0 ? 2 * FIC_STDIN_READ : fic_in_cap * 2;
      char *b;
      while (cap - fic_in_end < FIC_STDIN_READ) cap *= 2;
      b = (char *)realloc(fic_in_buf, cap);
      if (b == NULL) { fflush(stdout); fputs("Console: out of memory reading stdin\n", stderr); exit(1); }
      fic_in_buf = b; fic_in_cap = cap;
      fic_loop_on_teardown(fic_in_end_all);
    }
  }
  got = fic_loop_read0(0, fic_in_buf + fic_in_end, FIC_STDIN_READ);
  if (got > 0) { fic_in_end += (size_t)got; return got; }
  if (got == 0) { fic_in_eof = 1; return 0; }
  if (errno == EBADF) { fic_in_eof = 1; return 0; }                 /* a closed stdin is the end of input (as node, which reopens it) */
  if (errno == EAGAIN || errno == EINTR) return -2;
  return -1;
}

/* the first offset in [p, p + n) that does not start a valid UTF-8 sequence, or -1 */
static int64_t fic_in_bad_utf8(const char *p, size_t n) { return fic_ffi_utf8_bad(p, n); }

/* the answer of the buffer to a request: 0 succeed (*p, *n: the bytes, consumed already; the buffer stays valid until the next fill),
   1 fail (*err), 2 not yet */
static int fic_in_answer(int kind, int64_t want, const char **p, size_t *n, int64_t *err) {
  size_t avail = fic_in_end - fic_in_start, j;
  const char *s = fic_in_buf == NULL ? "" : fic_in_buf + fic_in_start;
  int64_t bad;
  switch (kind) {
  case FIC_IN_LINE: {
    char *nl = fic_in_scan < fic_in_end ? (char *)memchr(fic_in_buf + fic_in_scan, '\n', fic_in_end - fic_in_scan) : NULL;
    size_t len, take;
    if (nl != NULL) { j = (size_t)(nl - s); take = j + 1; len = j > 0 && s[j - 1] == '\r' ? j - 1 : j; }
    else if (fic_in_eof) { if (avail == 0) { *err = FIC_STDIN_EOF; return 1; } take = len = avail; }
    else { fic_in_scan = fic_in_end; return 2; }
    fic_in_start += take; fic_in_scan = fic_in_start; fic_in_took(take);
    bad = fic_in_bad_utf8(s, len);
    if (bad >= 0) { *err = -1 - bad; return 1; }
    *p = s; *n = len;
    return 0;
  }
  case FIC_IN_CHUNK:
    if (want < 1) { *err = 8; return 1; }                          /* EINVAL */
    if (avail == 0) { if (fic_in_eof) { *err = FIC_STDIN_EOF; return 1; } return 2; }
    *n = (uint64_t)want < (uint64_t)avail ? (size_t)want : avail;
    *p = s; fic_in_start += *n; fic_in_took(*n);
    if (fic_in_scan < fic_in_start) fic_in_scan = fic_in_start;
    return 0;
  default:                                                          /* FIC_IN_ALL, FIC_IN_ALL_BYTES */
    if (!fic_in_eof) return 2;
    fic_in_start = fic_in_scan = fic_in_end; fic_in_took(avail);
    if (kind == FIC_IN_ALL && (bad = fic_in_bad_utf8(s, avail)) >= 0) { *err = -1 - bad; return 1; }
    *p = s; *n = avail;
    return 0;
  }
}

static int fic_in_ready_now(void) {
#ifdef _WIN32
  return fic_win_in_ready();
#else
  struct pollfd pf;
  pf.fd = 0; pf.events = POLLIN; pf.revents = 0;
  return poll(&pf, 1, 0) > 0;
#endif
}

static void fic_in_cb(fic_loop_fd fd, int revents, void *env);

static void fic_in_unlink(fic_in_req *r) {
  fic_in_req **q = &fic_in_head, *prev = NULL;
  while (*q != NULL && *q != r) { prev = *q; q = &(*q)->next; }
  if (*q == NULL) return;
  *q = r->next;
  if (fic_in_tail == r) fic_in_tail = prev;
  if (fic_in_head == NULL && fic_in_watch != 0) { fic_loop_unwatch(fic_in_watch); fic_in_watch = 0; }
}

/* a kill of the waiting process (or the end of the program): its request goes; what was read stays in the buffer */
static void fic_in_cancel(fic_ffi_pending pt, void *env) {
  (void)pt;
  fic_in_unlink((fic_in_req *)env);
  free(env);
}

static void fic_in_serve(void);

/* the bytes of an answer whose reader was killed before it was applied go back to the front of the buffer, after the ones put back
   earlier in the same run of answers (they were consumed in that order), so no input is lost */
static void fic_in_putback(const char *raw, size_t n) {
  size_t pos;
  if (fic_in_cap - fic_in_end < n) {
    size_t cap = fic_in_cap == 0 ? 2 * FIC_STDIN_READ : fic_in_cap;
    char *b;
    while (cap - fic_in_end < n) cap *= 2;
    b = (char *)realloc(fic_in_buf, cap);
    if (b == NULL) { fflush(stdout); fputs("Console: out of memory reading stdin\n", stderr); exit(1); }
    fic_in_buf = b; fic_in_cap = cap;
    fic_loop_on_teardown(fic_in_end_all);
  }
  pos = fic_in_start + (fic_in_pb < fic_in_end - fic_in_start ? fic_in_pb : fic_in_end - fic_in_start);
  memmove(fic_in_buf + pos + n, fic_in_buf + pos, fic_in_end - pos);
  memcpy(fic_in_buf + pos, raw, n);
  fic_in_end += n; fic_in_pb += n; fic_in_scan = fic_in_start;
}

static void fic_in_serve_post(void *env) { (void)env; fic_in_serve_posted = 0; fic_in_serve(); }

typedef struct { fic_ffia_msg *m; char *raw; size_t nraw; } fic_in_answered;

/* a posted answer, applied at the top of a turn: when its reader was killed meanwhile, its bytes are put back (IO-c review fix) */
static void fic_in_deliver(void *env) {
  fic_in_answered *a = (fic_in_answered *)env;
  fic_in_flight--;
  if (a->nraw > 0 && fic_ffia_find(a->m->pt) < 0) {
    fic_in_putback(a->raw, a->nraw);
    if (fic_in_head != NULL && !fic_in_serve_posted) { fic_in_serve_posted = 1; fic_post(fic_in_serve_post, NULL); }
  }
  if (fic_in_flight == 0) fic_in_pb = 0;
  fic_ffia_apply(a->m);                                            /* a stale token: ignored and counted */
  free(a->raw); free(a);
}

/* the answer of request r (consumed raw bytes [raw, raw + nraw)) is posted */
static void fic_in_post(fic_in_req *r, int ans, const char *p, size_t n, int64_t err, const char *raw, size_t nraw) {
  fic_in_answered *a = (fic_in_answered *)malloc(sizeof *a);
  fic_ffia_msg *m = (fic_ffia_msg *)malloc(sizeof *m);
  int bytes = r->kind == FIC_IN_CHUNK || r->kind == FIC_IN_ALL_BYTES;
  if (a == NULL || m == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  m->pt = r->pt; m->ok = ans == 0; m->valid = ans == 0 && !bytes;      /* LINE and ALL: fic_in_answer checked these bytes (RT-PERF1) */
  m->i = err; m->d = 0; m->n = ans == 0 ? n : 0; m->bytes = NULL;
  m->cls = ans != 0 ? FIC_FFIA_INT : bytes ? FIC_FFIA_BYTES : FIC_FFIA_STRING;
  m->fn = ans != 0 ? "fic_ffi_fail_int" : bytes ? "fic_ffi_succeed_bytes" : "fic_ffi_succeed_string";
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
  fic_in_flight++;
  if (fic_post(fic_in_deliver, a) != 0) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
}

/* the queued requests that the buffer answers now are completed (posted), in order */
static void fic_in_serve(void) {
  while (fic_in_head != NULL) {
    fic_in_req *r = fic_in_head;
    const char *p = NULL;
    size_t n = 0;
    int64_t err = 0;
    size_t before = fic_in_start;
    int a = fic_in_answer(r->kind, r->n, &p, &n, &err);
    if (a == 2) return;
    fic_ffi_on_cancel(r->pt, NULL, NULL);                     /* the request is answered: a later kill finds nothing to cancel */
    fic_in_post(r, a, p, n, err, fic_in_buf == NULL ? NULL : fic_in_buf + before, fic_in_start - before);
    fic_in_unlink(r);
    free(r);
  }
}

/* fd 0 is ready (the loop, between two turns): one read, then the requests it answers */
static void fic_in_cb(fic_loop_fd fd, int revents, void *env) {
  int64_t got;
  (void)fd; (void)revents; (void)env;
  if (fic_in_head == NULL) return;
  got = fic_in_fill();
  if (got == -2) return;
  if (got == -1) {                                                 /* a read error fails the oldest request */
    fic_in_req *r = fic_in_head;
    fic_ffi_on_cancel(r->pt, NULL, NULL);
    fic_ffi_fail_int(r->pt, fic_in_errno(errno));
    fic_in_unlink(r);
    free(r);
    return;
  }
  fic_in_serve();
}

/* the start of a read (the loop thread, inside a step) */
static int fic_in_start_read(int kind, int64_t want, fic_ref *ok, int64_t *err, fic_ffi_pending pt) {
  fic_in_req *r;
  fflush(stdout);                                                  /* IO-D9: before every stdin read */
  if (fic_in_head == NULL) {                                       /* no earlier request waits: the buffer, then fd 0 if it is ready */
    for (;;) {
      const char *p = NULL;
      size_t n = 0;
      int64_t got;
      int a = fic_in_answer(kind, want, &p, &n, err);
      if (a == 1) return 1;
      if (a == 0) {
        *ok = (kind == FIC_IN_CHUNK || kind == FIC_IN_ALL_BYTES) ? fic_ffi_bytes((const uint8_t *)p, n) : fic_ffi_string_valid(p, n);   /* LINE and ALL: fic_in_answer checked these bytes */
        return 0;
      }
      if (!fic_in_ready_now()) break;
      got = fic_in_fill();
      if (got == -2) break;
      if (got == -1) { *err = fic_in_errno(errno); return 1; }
    }
  }
  r = (fic_in_req *)malloc(sizeof *r);
  if (r == NULL) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  r->pt = pt; r->kind = kind; r->n = want; r->next = NULL;
  if (fic_in_tail != NULL) fic_in_tail->next = r; else fic_in_head = r;
  fic_in_tail = r;
  fic_ffi_on_cancel(pt, fic_in_cancel, r);
  fic_ffia_on_fd(pt);                                              /* not a hold: the watch keeps the loop going */
  if (fic_in_watch == 0) {
    fic_in_watch = fic_loop_watch(0, POLLIN, fic_in_cb, NULL);
    if (fic_in_watch < 0) { fflush(stdout); fputs("Console: out of memory\n", stderr); exit(1); }
  }
  return FIC_FFI_PENDING;
}

int fic_io_read_line(fic_ref *ok, int64_t *err, fic_ffi_pending pt) { return fic_in_start_read(FIC_IN_LINE, 0, ok, err, pt); }
int fic_io_read_chunk(int64_t n, fic_ref *ok, int64_t *err, fic_ffi_pending pt) { return fic_in_start_read(FIC_IN_CHUNK, n, ok, err, pt); }
int fic_io_read_all(fic_ref *ok, int64_t *err, fic_ffi_pending pt) { return fic_in_start_read(FIC_IN_ALL, 0, ok, err, pt); }
int fic_io_read_all_bytes(fic_ref *ok, int64_t *err, fic_ffi_pending pt) { return fic_in_start_read(FIC_IN_ALL_BYTES, 0, ok, err, pt); }

/* the teardown (fic_loop.h): the buffer is freed (the requests were cancelled before, by fic_ffia_teardown) */
static void fic_in_end_all(void) {
  while (fic_in_head != NULL) { fic_in_req *r = fic_in_head; fic_in_head = r->next; free(r); }
  fic_in_tail = NULL;
  free(fic_in_buf); fic_in_buf = NULL; fic_in_start = fic_in_end = fic_in_cap = fic_in_scan = 0; fic_in_pb = 0;
  fic_in_watch = 0;
}

#endif /* FIC_STDIN_H */
