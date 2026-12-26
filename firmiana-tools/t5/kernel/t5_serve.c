/* t5_serve.c (WIN-D4b2, docs/notes/WIN-D4B.md): the small HTTP/1.x server below Kernel.Serve, for `reactor`. A development server: no TLS,
   no logs, one program. One thread, one server per process, at most 64 connections, each for one request (`Connection: close`).

   Firmiana calls next (waits for a request), then answer or answer_file, then next again. Sockets are only served inside these calls: while
   Firmiana works, connections wait, and their time limits stand still. answer sends what the socket takes at once; next sends the rest.

   What C guarantees about a request that Firmiana gets (everything else is answered here, and Firmiana never sees it):
     - the method is GET or HEAD (others: 405); the line is `METHOD TARGET HTTP/1.DIGIT` (another version: 505; anything else: 400)
     - every line ends with CR LF, there is no NUL in the head, and it has at most 16384 bytes (more: 431)
     - the PATH is the target up to the first `?`, with each %XX decoded exactly once (`+` stays). Before that it began with `/`, had no space, no
       control character and no `#`. After it: it begins with `/`, has no NUL, and is valid UTF-8
     - If-Modified-Since, Range and Host: at most once each (else 400), printable ASCII or tabs, without spaces around them; what they say is
       not checked. Host is always there for HTTP/1.1 (else 400)
   NOT guaranteed about the path: it can have `.` and `..` parts, `//` (also at the beginning), `\`, `:` and drives, control characters other
   than NUL (from %0A), a trailing `/` or dot, device names. A `%2F` is a `/` like any other, and a `%` in it is a plain one: do not decode again.

   PG-3 (docs/notes/PG-3.md): after t5_serve_posts(MOST) (before listen; `playground`, never `reactor`) POST is taken too, with a
   Content-Length of at most MOST bytes (none: 411; more: 413; Transfer-Encoding: 400) and a body that is valid UTF-8 without NUL (else
   400). Origin and Authorization come to Firmiana as the three headers do (at most once each, printable ASCII). Without it POST is 405.

   PG-3b: Firmiana can park the request it has (t5_serve_park: it waits, its time stands still, while Firmiana answers others), resume it
   later (t5_serve_resume, when Firmiana has no other) and answer it then; t5_serve_next_within waits at most so long for a request, so
   that Firmiana can look after something else (`playground`'s compiling child) in the same loop, without threads.

   Failures are the texts of t5_io.c's fail_with. Windows: Winsock, and files over t5_win_fs.c. */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _GNU_SOURCE
#endif
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include "fmn_ffi.h"

/* the limits; the tests make the times shorter */
#define MOST 64
#define HEAD_MOST 16384
#ifndef T5_SERVE_HEAD_MS
#define T5_SERVE_HEAD_MS 15000      /* for the whole head of a request, from the start of the connection */
#endif
#ifndef T5_SERVE_WRITE_MS
#define T5_SERVE_WRITE_MS 30000     /* without one byte taken */
#endif
#ifndef T5_SERVE_LINGER_MS
#define T5_SERVE_LINGER_MS 2000     /* for the client to close after the answer */
#endif
#ifndef T5_SERVE_EVICT_MS
#define T5_SERVE_EVICT_MS 1000      /* with 64 connections: one without a request for so long gives its place to a new one */
#endif
#define CLOSE_MS 5000
#define CHUNK 65536
#define TURN (8 * CHUNK)            /* bytes of one connection before the others have their turn */

#ifdef _WIN32
#include "t5_win.h"
typedef SOCKET sock;
#define NONE INVALID_SOCKET
#define poll WSAPoll
#define SEND_FLAGS 0
#define SHUT_WR SD_SEND
#define E(name) WSA##name
static int net_error(void) { return WSAGetLastError(); }
static void sock_close(sock s) { closesocket(s); }
static int sock_ready(sock s) {
  u_long on = 1;
  SetHandleInformation((HANDLE)s, HANDLE_FLAG_INHERIT, 0);
  return ioctlsocket(s, FIONBIO, &on) == 0 ? 0 : -1;
}
static int64_t now_ms(void) { return (int64_t)GetTickCount64(); }
#else
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
typedef int sock;
#define NONE (-1)
#ifdef MSG_NOSIGNAL
#define SEND_FLAGS MSG_NOSIGNAL
#else
#define SEND_FLAGS 0
#endif
#define E(name) name
static int net_error(void) { return errno; }
static void sock_close(sock s) { close(s); }
static int sock_ready(sock s) {
#ifdef SO_NOSIGPIPE
  int on = 1;
  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
  fcntl(s, F_SETFD, FD_CLOEXEC);      /* the compilers that `reactor` starts do not keep the port */
  return fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK) == -1 ? -1 : 0;
}
static int64_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000; }
#endif

static int not_now(int e) { return e == E(EWOULDBLOCK) || e == E(EINTR) || e == EAGAIN; }

static int64_t posts_most;      /* PG-3: 0, or the largest body of a POST */


/* ---- failures and texts */

static void *need(void *p) {
  if (p == NULL) fmn_ffi_crash("Kernel.Serve: out of memory");
  return p;
}

typedef struct { char *p; size_t n, room; } text;

static void add(text *t, const char *p, size_t n) {
  if (t->room - t->n < n) {
    t->room = t->room * 2 > t->n + n ? t->room * 2 : t->n + n;
    t->p = need(realloc(t->p, t->room));
  }
  if (n) memcpy(t->p + t->n, p, n);
  t->n += n;
}
static void adds(text *t, const char *s) { add(t, s, strlen(s)); }

/* as fail_with in t5_io.c; kind is the letter of T5.IO.IOErrorType */
static int fail(fmn_str *err, char kind, const char *location, const char *why, const char *path, size_t n) {
  text t = { NULL, 0, 0 };
  add(&t, &kind, 1); add(&t, location, strlen(location) + 1); add(&t, why, strlen(why) + 1);
  adds(&t, path ? "P" : "N");
  if (path) add(&t, path, n);
  *err = fmn_ffi_string(t.p, t.n);
  free(t.p);
  return 1;
}

/* the failure e of a socket, in the same words on every system */
static int fail_net(fmn_str *err, int e, const char *where) {
  char why[64], kind = 'M';
  if (e == E(EADDRINUSE)) { kind = 'C'; strcpy(why, "Address already in use"); }
  else if (e == E(EACCES)) { kind = 'G'; strcpy(why, "Permission denied"); }
  else if (e == E(EADDRNOTAVAIL)) { kind = 'Q'; strcpy(why, "Cannot assign requested address"); }
  else if (e == E(EAFNOSUPPORT)) { kind = 'Q'; strcpy(why, "Address family not supported"); }
  else if (e == E(EMFILE)) { kind = 'D'; strcpy(why, "Too many open files"); }
  else snprintf(why, sizeof why, "network error %d", e);
  return fail(err, kind, "listen", why, where, strlen(where));
}

static int fail_file(fmn_str *err, int e, const char *path, size_t n) {
  char kind = e == ENOENT ? 'B' : e == EACCES || e == EPERM ? 'G' : e == EISDIR || e == ENOTDIR ? 'J' : e == EMFILE || e == ENFILE ? 'D'
            : e == EINVAL || e == ENAMETOOLONG || e == ELOOP ? 'I' : 'M';
  return fail(err, kind, "openFile", strerror(e), path, n);
}


/* ---- the head of a request */

static int same(const char *p, size_t n, const char *lower) {
  size_t i;
  if (n != strlen(lower)) return 0;
  for (i = 0; i < n; i++) if ((p[i] >= 'A' && p[i] <= 'Z' ? p[i] + 32 : p[i]) != lower[i]) return 0;
  return 1;
}

static int token(const char *p, size_t n) {
  size_t i;
  for (i = 0; i < n; i++) {
    char c = p[i];
    if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || (c != 0 && strchr("!#$%&'*+-.^_`|~", c) != NULL))) return 0;
  }
  return n > 0;
}

static int hex(char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }

static int utf8(const unsigned char *p, size_t n) {
  size_t i = 0, k, j;
  while (i < n) {
    unsigned char c = p[i];
    if (c < 0x80) { i++; continue; }
    k = c >= 0xC2 && c <= 0xDF ? 2 : c >= 0xE0 && c <= 0xEF ? 3 : c >= 0xF0 && c <= 0xF4 ? 4 : 0;
    if (k == 0 || k > n - i) return 0;
    for (j = 1; j < k; j++) if ((p[i + j] & 0xC0) != 0x80) return 0;
    if ((c == 0xE0 && p[i + 1] < 0xA0) || (c == 0xED && p[i + 1] > 0x9F) || (c == 0xF0 && p[i + 1] < 0x90) || (c == 0xF4 && p[i + 1] > 0x8F)) return 0;
    i += k;
  }
  return 1;
}

/* Looks at the bytes [*seen, n) of a head: 0 when more is needed, 400, or 1 with *end after the empty line. Wrong bytes are refused when they
   come, so that a client that speaks something else (TLS, bare line feeds) does not wait for the time limit. */
static int scan(const char *h, size_t n, size_t *seen, size_t *end) {
  size_t i;
  for (i = *seen; i < n; i++) {
    char c = h[i];
    if (c == 0 || (c == '\n') != (i > 0 && h[i - 1] == '\r')) return 400;
    if (c == '\n' && i >= 3 && h[i - 2] == '\n') { *end = i + 1; return 1; }
  }
  *seen = n;
  return 0;
}

/* A head that scan has accepted: 0 and the text for Firmiana (method, path and the five headers, each ended by NUL; a header is Y and its
   value, or N; then the body follows), or the status of the refusal. *bodiless as soon as the method is HEAD; *length: the body of a POST. */
static int parse(const char *h, size_t n, text *out, int *bodiless, int64_t *length) {
  static const char *names[7] = { "if-modified-since", "range", "host", "origin", "authorization", "content-length", "transfer-encoding" };
  const char *value[7] = { NULL, NULL, NULL, NULL, NULL, NULL, NULL }, *line = h, *end = memchr(h, '\r', n), *p, *q, *version, *ask;
  size_t size[7] = { 0, 0, 0, 0, 0, 0, 0 }, at, i;
  int k, get, post;
  *length = 0;
  if (end == NULL || (p = memchr(line, ' ', (size_t)(end - line))) == NULL || !token(line, (size_t)(p - line))) return 400;
  get = p - line == 3 && memcmp(line, "GET", 3) == 0;
  post = posts_most > 0 && p - line == 4 && memcmp(line, "POST", 4) == 0;
  *bodiless = p - line == 4 && memcmp(line, "HEAD", 4) == 0;
  p++;
  if ((q = memchr(p, ' ', (size_t)(end - p))) == NULL) return 400;
  version = q + 1;
  if (end - version != 8 || memcmp(version, "HTTP/", 5) != 0 || version[5] < '0' || version[5] > '9' || version[6] != '.' || version[7] < '0' || version[7] > '9') return 400;
  if (version[5] != '1') return 505;
  if (*p != '/') return get || post || *bodiless ? 400 : 405;                     /* OPTIONS *, CONNECT host:port */
  for (i = 0; p + i < q; i++) if ((unsigned char)p[i] <= ' ' || p[i] == 127 || p[i] == '#') return 400;
  add(out, *bodiless ? "HEAD" : post ? "POST" : "GET", *bodiless || post ? 5 : 4);
  at = out->n;
  ask = memchr(p, '?', (size_t)(q - p));
  if (ask == NULL) ask = q;
  while (p < ask) {
    char c = *p++;
    if (c == '%') {
      if (ask - p < 2 || hex(p[0]) < 0 || hex(p[1]) < 0) return 400;
      c = (char)(hex(p[0]) * 16 + hex(p[1]));
      p += 2;
      if (c == 0) return 400;
    }
    add(out, &c, 1);
  }
  if (!utf8((const unsigned char *)out->p + at, out->n - at)) return 400;
  add(out, "", 1);
  for (line = end + 2; line < h + n && *line != '\r'; line = end + 2) {
    end = memchr(line, '\r', (size_t)(h + n - line));                              /* there: the head ends with CR LF CR LF */
    p = memchr(line, ':', (size_t)(end - line));
    if (p == NULL || !token(line, (size_t)(p - line))) return 400;                 /* also a continued line */
    for (q = p + 1; q < end && (*q == ' ' || *q == '\t'); q++) { }
    for (i = (size_t)(end - q); i > 0 && (q[i - 1] == ' ' || q[i - 1] == '\t'); i--) { }
    for (at = 0; at < i; at++) if (((unsigned char)q[at] < ' ' && q[at] != '\t') || q[at] == 127) return 400;
    for (k = 0; k < (posts_most > 0 ? 7 : 3); k++) if (same(line, (size_t)(p - line), names[k])) {      /* reactor: as before PG-3 */
      if (value[k] != NULL) return 400;
      for (at = 0; at < i; at++) if ((unsigned char)q[at] > 126) return 400;
      value[k] = q; size[k] = i;
    }
  }
  if (value[2] == NULL && version[7] != '0') return 400;
  if (!get && !post && !*bodiless) return 405;
  if (post) {
    if (value[6] != NULL) return 400;
    if (value[5] == NULL) return 411;
    for (at = 0; at < size[5]; at++) {
      if (value[5][at] < '0' || value[5][at] > '9') return 400;
      if (*length > posts_most) return 413;
      *length = *length * 10 + (value[5][at] - '0');
    }
    if (size[5] == 0) return 400;
    if (*length > posts_most) return 413;
  }
  for (k = 0; k < 5; k++) {
    add(out, value[k] ? "Y" : "N", 1);
    if (value[k]) add(out, value[k], size[k]);
    add(out, "", 1);
  }
  return 0;
}


/* ---- connections */

enum state { FREE, READ, BODY, READY, BUSY, WRITE, PARTING, PARKED };      /* BUSY: Firmiana has the request; BODY: the rest of a POST's body;
                                                                              PARKED: Firmiana put it aside (PG-3b) */

typedef struct {
  sock s;
  enum state state;
  int64_t born, until;      /* until: when it is closed, in READ, WRITE, PARTING */
  uint64_t number;          /* READY: who was first; PARKED: its number for resume */
  char *head;               /* READ: HEAD_MOST bytes */
  size_t have, seen;
  text request;             /* READY; BODY: the head, then what came of the body */
  int bodiless;
  int64_t want;             /* BODY: bytes of the body still to come */
  size_t body_at;           /* where the body begins in request */
  text out;                 /* WRITE: from `sent` on */
  size_t sent;
  int file;                 /* WRITE: what comes after out, or -1 */
  int64_t file_at, file_left;
} conn;

static struct { int open, sockets; sock on[2]; conn all[MOST]; uint64_t count; int64_t left, pause; } server;      /* left: when Firmiana got control */

static int file_open(const char *path, int64_t *size) {      /* a regular file, or -1 and errno */
  int fd, mode;
#ifdef _WIN32
  t5_win_status st;
  fd = t5_win_open(path, O_RDONLY, 0);
  if (fd == -1) return -1;
  if (GetFileType((HANDLE)(intptr_t)fd) != FILE_TYPE_DISK) { t5_win_close(fd); errno = EINVAL; return -1; }      /* NUL, CON */
  t5_win_fstat(fd, &st);
#else
  struct stat st;
  fd = open(path, O_RDONLY | O_CLOEXEC | O_NOCTTY | O_NONBLOCK);      /* not waiting at a pipe */
  if (fd == -1) return -1;
  if (fstat(fd, &st) != 0) { int e = errno; close(fd); errno = e; return -1; }
#endif
  mode = (int)(st.st_mode & S_IFMT);
  if (mode != S_IFREG) {
#ifdef _WIN32
    t5_win_close(fd);
#else
    close(fd);
#endif
    errno = mode == S_IFDIR ? EISDIR : EINVAL;
    return -1;
  }
  *size = (int64_t)st.st_size;
  return fd;
}

static void file_close(int fd) {
#ifdef _WIN32
  t5_win_close(fd);
#else
  close(fd);
#endif
}

static int64_t file_read(int fd, char *p, size_t n, int64_t at) {
#ifdef _WIN32
  OVERLAPPED o;
  DWORD got = 0;
  memset(&o, 0, sizeof o);
  o.Offset = (DWORD)at; o.OffsetHigh = (DWORD)(at >> 32);
  return ReadFile((HANDLE)(intptr_t)fd, p, (DWORD)n, &got, &o) ? (int64_t)got : -1;
#else
  ssize_t got;
  do got = pread(fd, p, n, (off_t)at); while (got < 0 && errno == EINTR);
  return (int64_t)got;
#endif
}

static void drop(conn *c) {
  if (c->state == FREE) return;
  sock_close(c->s);
  free(c->head); free(c->request.p); free(c->out.p);
  if (c->file != -1) file_close(c->file);
  memset(c, 0, sizeof *c);
  c->file = -1;
}

/* as much as the socket takes, at most TURN bytes. Then the client gets the end of the stream, and what it still sends is thrown away for a
   while: closing at once with bytes unread would reset the connection, and the client could lose the answer. */
static void push(conn *c, int64_t now) {
  size_t turn = 0;
  while (turn < TURN) {
    if (c->sent == c->out.n) {
      int64_t got;
      size_t ask = c->file_left < CHUNK ? (size_t)c->file_left : CHUNK;
      if (ask == 0) {
        shutdown(c->s, SHUT_WR);
        if (c->file != -1) file_close(c->file);
        c->file = -1; c->state = PARTING; c->until = now + T5_SERVE_LINGER_MS;
        return;
      }
      if (c->out.room < CHUNK) { c->out.p = need(realloc(c->out.p, CHUNK)); c->out.room = CHUNK; }
      got = file_read(c->file, c->out.p, ask, c->file_at);
      if (got <= 0) { drop(c); return; }                     /* the file became shorter: the client sees that bytes are missing */
      c->out.n = (size_t)got; c->sent = 0; c->file_at += got; c->file_left -= got;
    }
    {
      size_t ask = c->out.n - c->sent > CHUNK ? CHUNK : c->out.n - c->sent;
      int64_t put = (int64_t)send(c->s, c->out.p + c->sent, ask, SEND_FLAGS);
      if (put < 0) { if (!not_now(net_error())) drop(c); return; }
      c->sent += (size_t)put; turn += (size_t)put; c->until = now + T5_SERVE_WRITE_MS;
    }
  }
}

static const char *reason(int64_t status) {
  switch (status) {
  case 200: return "OK"; case 204: return "No Content"; case 206: return "Partial Content"; case 301: return "Moved Permanently";
  case 302: return "Found"; case 304: return "Not Modified"; case 307: return "Temporary Redirect"; case 308: return "Permanent Redirect";
  case 400: return "Bad Request"; case 403: return "Forbidden"; case 404: return "Not Found"; case 405: return "Method Not Allowed";
  case 409: return "Conflict"; case 411: return "Length Required"; case 413: return "Content Too Large";
  case 408: return "Request Timeout"; case 416: return "Range Not Satisfiable"; case 421: return "Misdirected Request";
  case 431: return "Request Header Fields Too Large"; case 500: return "Internal Server Error"; case 503: return "Service Unavailable";
  case 505: return "HTTP Version Not Supported";
  default: return "Status";
  }
}

/* c's answer begins: the head, with `length` bytes to come; headers: name NUL value NUL ... */
static void begin(conn *c, int64_t status, const char *headers, size_t n, int64_t length) {
  static const char *days = "SunMonTueWedThuFriSat", *months = "JanFebMarAprMayJunJulAugSepOctNovDec";
  char line[128];
  size_t i = 0;
  time_t t = time(NULL);
  struct tm *u = gmtime(&t);
  free(c->head); c->head = NULL;
  free(c->out.p); memset(&c->out, 0, sizeof c->out);
  c->sent = 0; c->file = -1; c->file_at = c->file_left = 0;
  snprintf(line, sizeof line, "HTTP/1.1 %d %s\r\n", (int)status, reason(status)); adds(&c->out, line);
  if (u) {
    snprintf(line, sizeof line, "Date: %.3s, %02d %.3s %d %02d:%02d:%02d GMT\r\n", days + 3 * u->tm_wday, u->tm_mday, months + 3 * u->tm_mon, u->tm_year + 1900, u->tm_hour, u->tm_min, u->tm_sec);
    adds(&c->out, line);
  }
  while (i < n) {
    const char *name = headers + i, *value = name + strlen(name) + 1;
    adds(&c->out, name); adds(&c->out, ": "); adds(&c->out, value); adds(&c->out, "\r\n");
    i = (size_t)(value - headers) + strlen(value) + 1;
  }
  if (status != 204 && status != 304) { snprintf(line, sizeof line, "Content-Length: %lld\r\n", (long long)length); adds(&c->out, line); }
  adds(&c->out, "Connection: close\r\n\r\n");
  c->state = WRITE;
  c->until = now_ms() + T5_SERVE_WRITE_MS;
}

static int silent(conn *c, int64_t status) { return c->bodiless || status == 204 || status == 304; }

/* an answer that Firmiana does not give */
static void refuse(conn *c, int status, int64_t now) {
  static const char plain[] = "Content-Type\0text/plain;charset=utf-8", allow[] = "Content-Type\0text/plain;charset=utf-8\0Allow\0GET, HEAD",
                    allow_post[] = "Content-Type\0text/plain;charset=utf-8\0Allow\0GET, HEAD, POST";
  char body[64];
  snprintf(body, sizeof body, "%d %s\n", status, reason(status));
  if (status == 405 && posts_most > 0) begin(c, status, allow_post, sizeof allow_post, (int64_t)strlen(body));
  else begin(c, status, status == 405 ? allow : plain, status == 405 ? sizeof allow : sizeof plain, (int64_t)strlen(body));
  if (!silent(c, status)) adds(&c->out, body);
  push(c, now);
}

/* a whole body: valid UTF-8 without NUL (the text for Firmiana is split at NUL), then READY */
static void complete(conn *c, int64_t now) {
  const char *body = c->request.p + c->body_at;
  size_t n = c->request.n - c->body_at;
  if (memchr(body, 0, n) != NULL || !utf8((const unsigned char *)body, n)) { refuse(c, 400, now); return; }
  c->state = READY; c->number = server.count++;
}

static void receive_body(conn *c, int64_t now) {
  char chunk[16384];
  while (c->want > 0) {
    int64_t got = (int64_t)recv(c->s, chunk, c->want < (int64_t)sizeof chunk ? (size_t)c->want : sizeof chunk, 0);
    if (got < 0) { if (!not_now(net_error())) drop(c); return; }
    if (got == 0) { drop(c); return; }
    add(&c->request, chunk, (size_t)got);
    c->want -= got;
  }
  complete(c, now);
}

static void receive(conn *c, int64_t now) {
  if (c->state == BODY) { receive_body(c, now); return; }
  for (;;) {
    int64_t got = (int64_t)recv(c->s, c->head + c->have, HEAD_MOST - c->have, 0);
    int64_t length = 0;
    size_t end = 0, early;
    int r;
    if (got < 0) { if (!not_now(net_error())) drop(c); return; }
    if (got == 0) { drop(c); return; }
    c->have += (size_t)got;
    r = scan(c->head, c->have, &c->seen, &end);
    if (r == 1) r = parse(c->head, end, &c->request, &c->bodiless, &length);
    else if (r == 0 && c->have < HEAD_MOST) continue;
    else if (r == 0) r = 431;
    if (r != 0) { refuse(c, r, now); return; }
    c->body_at = c->request.n;
    early = c->have - end < (size_t)length ? c->have - end : (size_t)length;      /* bytes after the body are thrown away */
    add(&c->request, c->head + end, early);
    free(c->head); c->head = NULL;
    c->want = length - (int64_t)early;
    if (c->want > 0) { c->state = BODY; receive_body(c, now); }
    else complete(c, now);
    return;
  }
}

static void discard(conn *c) {
  char waste[16384];
  int i;
  for (i = 0; i < 16; i++) {
    int64_t got = (int64_t)recv(c->s, waste, sizeof waste, 0);
    if (got == 0 || (got < 0 && !not_now(net_error()))) { drop(c); return; }
    if (got < 0) return;
  }
}

/* With every place taken: the connection that can go, or NULL and in *when the time from which there may be one. One that only waits for its
   client to close goes first, then the oldest of those that have not finished a request. */
static conn *weakest(int64_t now, int64_t *when) {
  conn *old = NULL;
  int i;
  for (i = 0; i < MOST; i++) {
    conn *c = &server.all[i];
    if (c->state == PARTING) return c;
    if ((c->state == READ || c->state == BODY) && (old == NULL || c->born < old->born)) old = c;
  }
  if (old == NULL) { *when = INT64_MAX; return NULL; }
  *when = old->born + T5_SERVE_EVICT_MS;
  return *when <= now ? old : NULL;
}

static conn *place(void) {
  int i;
  for (i = 0; i < MOST; i++) if (server.all[i].state == FREE) return &server.all[i];
  return NULL;
}

static void take(sock on, int64_t now) {
  for (;;) {
    conn *c = place();
    int64_t when;
    sock s;
    if (c == NULL && weakest(now, &when) == NULL) return;
    s = accept(on, NULL, NULL);
    if (s == NONE) {
      int e = net_error();
      if (!not_now(e) && e != E(ECONNABORTED) && e != E(ECONNRESET)) server.pause = now + 100;      /* no descriptors: do not turn in circles */
      return;
    }
    if (sock_ready(s) != 0) { sock_close(s); continue; }
    if (c == NULL) { c = weakest(now, &when); drop(c); }
    c->s = s; c->state = READ; c->born = now; c->until = now + T5_SERVE_HEAD_MS;
    c->head = need(malloc(HEAD_MOST));
    receive(c, now);                   /* most often it is there already */
  }
}

static int64_t sooner(int64_t a, int64_t b) { return a < b ? a : b; }

/* one turn: waits until something happens, or `limit` (0: does not wait) */
static void turn(int64_t limit) {
  struct pollfd p[MOST + 2];
  conn *who[MOST];
  int i, n = 0, m = server.sockets, listening = 0;
  int64_t now = now_ms(), until = limit, when = 0, wait;
  if (m > 0 && server.pause > now) until = sooner(until, server.pause);
  else if (m > 0 && (place() != NULL || weakest(now, &when) != NULL)) listening = 1;
  else if (m > 0) until = sooner(until, when);
  if (!listening) m = 0;
  for (i = 0; i < m; i++) { p[i].fd = server.on[i]; p[i].events = POLLIN; p[i].revents = 0; }
  for (i = 0; i < MOST; i++) {
    conn *c = &server.all[i];
    if (c->state != READ && c->state != BODY && c->state != WRITE && c->state != PARTING) continue;
    p[m + n].fd = c->s; p[m + n].events = c->state == WRITE ? POLLOUT : POLLIN; p[m + n].revents = 0;
    who[n++] = c;
    until = sooner(until, c->until);
  }
  wait = until <= now ? 0 : until - now > 60000 ? 60000 : until - now;
  if (m + n == 0) {                    /* WSAPoll does not take an empty list */
#ifdef _WIN32
    if (wait) Sleep((DWORD)wait);
#else
    if (wait) poll(NULL, 0, (int)wait);
#endif
    return;
  }
  if (poll(p, (unsigned)(m + n), (int)wait) < 0) return;      /* EINTR */
  now = now_ms();
  for (i = 0; i < n; i++) {            /* before the new ones: they can take a place of these */
    conn *c = who[i];
    if (p[m + i].revents != 0) {
      if (c->state == READ || c->state == BODY) receive(c, now); else if (c->state == WRITE) push(c, now); else discard(c);
    }
    if (c->until > now) continue;
    if ((c->state == READ && c->have > 0) || c->state == BODY) refuse(c, 408, now);
    else if (c->state == READ || c->state == WRITE || c->state == PARTING) drop(c);
  }
  for (i = 0; i < m; i++) if (p[i].revents != 0) take(server.on[i], now);
}


/* ---- the address */

static int listen_on(const char *host, int port, sock *on, int *real) {      /* 0, or the error; -1: no address */
  struct addrinfo hint, *a;
  struct sockaddr_storage got;
  socklen_t size = sizeof got;
  char number[16];
  int one = 1, e;
  sock s;
  memset(&hint, 0, sizeof hint);
  hint.ai_socktype = SOCK_STREAM; hint.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV;
  snprintf(number, sizeof number, "%d", port);
  if (getaddrinfo(host, number, &hint, &a) != 0) return -1;
  s = socket(a->ai_family, SOCK_STREAM, IPPROTO_TCP);
  if (s == NONE) { e = net_error(); freeaddrinfo(a); return e; }
#ifdef _WIN32
  setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&one, sizeof one);      /* SO_REUSEADDR there lets a second program take the port */
#else
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);                           /* a restart while old connections time out */
#endif
  if (a->ai_family == AF_INET6) {
    int only = strcmp(host, "::") != 0;                                                /* `::` is every address, IPv4 too, on every system */
    setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, (const char *)&only, sizeof only);
  }
  if (bind(s, a->ai_addr, (socklen_t)a->ai_addrlen) != 0 || listen(s, 128) != 0 || sock_ready(s) != 0
      || getsockname(s, (struct sockaddr *)&got, &size) != 0) { e = net_error(); sock_close(s); freeaddrinfo(a); return e; }
  freeaddrinfo(a);
  *real = ntohs(got.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&got)->sin6_port : ((struct sockaddr_in *)&got)->sin_port);
  *on = s;
  return 0;
}

/* `localhost` is 127.0.0.1 and ::1: a browser that tries ::1 first reaches this server, and not another program that has only the port of ::1.
   Without IPv6 it is 127.0.0.1 alone. Other names are not looked up. Port 0: one that is free. *ok is the port. */
int t5_serve_listen(const char *p, size_t n, int64_t port, int64_t *ok, fmn_str *err) {
  char host[64], where[96];
  int real = 0, e, i, both = n == 9 && memcmp(p, "localhost", 9) == 0;
  sock first = NONE, second = NONE;
#ifdef _WIN32
  static int started;
  WSADATA data;
  if (!started && WSAStartup(MAKEWORD(2, 2), &data) != 0) return fail(err, 'M', "listen", "Winsock does not start", NULL, 0);
  started = 1;
#endif
  if (server.open) return fail(err, 'F', "listen", "this program has a server already", NULL, 0);
  if (port < 0 || port > 65535) return fail(err, 'I', "listen", "a port is a number from 0 to 65535", NULL, 0);
  if (n == 0 || n >= sizeof host || memchr(p, 0, n) != NULL) return fail(err, 'I', "listen", "not an IP address, and not localhost", p, n);
  memcpy(host, p, n); host[n] = 0;
  if (!both && strcspn(host, "%") != strspn(host, "0123456789abcdefABCDEF.:")) return fail(err, 'I', "listen", "not an IP address, and not localhost", p, n);      /* Windows takes [::1] */
  if (both) strcpy(host, "127.0.0.1");
  for (i = 0; ; i++) {
    e = listen_on(host, (int)port, &first, &real);
    if (e == -1) return fail(err, 'I', "listen", "not an IP address, and not localhost", p, n);
    snprintf(where, sizeof where, strchr(host, ':') ? "[%s]:%d" : "%s:%d", host, (int)port);
    if (e != 0) return fail_net(err, e, where);
    if (!both) break;
    e = listen_on("::1", real, &second, &real);
    if (e == 0 || e == -1 || e == E(EADDRNOTAVAIL) || e == E(EAFNOSUPPORT) || e == E(EPROTONOSUPPORT)) break;
    sock_close(first);
    if (port != 0 || i == 20) { snprintf(where, sizeof where, "[::1]:%d", (int)port); return fail_net(err, e, where); }
  }
  memset(&server, 0, sizeof server);
  for (i = 0; i < MOST; i++) server.all[i].file = -1;
  server.open = 1; server.on[server.sockets++] = first;
  if (second != NONE) server.on[server.sockets++] = second;
  server.left = now_ms();
  *ok = real;
  return 0;
}


/* ---- what Firmiana calls */

static conn *busy(void) {
  int i;
  for (i = 0; i < MOST; i++) if (server.all[i].state == BUSY) return &server.all[i];
  return NULL;
}

static void back(void) {                                     /* the time that Firmiana needed does not count */
  int64_t away = now_ms() - server.left;
  int i;
  for (i = 0; i < MOST; i++) { server.all[i].born += away; server.all[i].until += away; }
}

/* waits for the next request until `end` (INT64_MAX: for ever), then *ok is empty; one that had no answer gets a 500 */
static int next_until(int64_t end, fmn_str *ok, fmn_str *err) {
  conn *c;
  if (!server.open) return fail(err, 'F', "next", "no server", NULL, 0);
  back();
  if ((c = busy()) != NULL) refuse(c, 500, now_ms());
  for (c = NULL; ; ) {
    int i, some = 0;
    for (i = 0; i < MOST; i++) some |= server.all[i].state == READY;
    turn(some ? 0 : end);                                    /* always one: answers go on while requests come */
    for (i = 0; i < MOST; i++) if (server.all[i].state == READY && (c == NULL || server.all[i].number < c->number)) c = &server.all[i];
    if (c != NULL) break;
    if (end != INT64_MAX && now_ms() >= end) { *ok = fmn_ffi_string("", 0); server.left = now_ms(); return 0; }
  }
  c->state = BUSY;
  *ok = fmn_ffi_string(c->request.p, c->request.n);
  free(c->request.p); memset(&c->request, 0, sizeof c->request);
  server.left = now_ms();
  return 0;
}

int t5_serve_next(fmn_str *ok, fmn_str *err) {
  return next_until(INT64_MAX, ok, err);
}

/* PG-3b: as next, but after `ms` milliseconds without a request *ok is empty (ms < 0: as next) */
int t5_serve_next_within(int64_t ms, fmn_str *ok, fmn_str *err) {
  return next_until(ms < 0 ? INT64_MAX : now_ms() + ms, ok, err);
}

/* PG-3b: the request that Firmiana has waits aside; *ok is its number. Its connection is not served meanwhile: a client that went away
   is found when the answer is sent, which is no failure. */
int t5_serve_park(int64_t *ok, fmn_str *err) {
  conn *c = server.open ? busy() : NULL;
  if (c == NULL) return fail(err, 'F', "park", "no request waits for an answer", NULL, 0);
  c->state = PARKED; c->number = server.count++;
  *ok = (int64_t)c->number;
  return 0;
}

/* PG-3b: the parked request becomes the one that Firmiana answers next; Firmiana must have no other */
int t5_serve_resume(int64_t number, fmn_str *err) {
  int i;
  if (!server.open) return fail(err, 'F', "resume", "no server", NULL, 0);
  if (busy() != NULL) return fail(err, 'F', "resume", "another request waits for an answer", NULL, 0);
  for (i = 0; i < MOST; i++)
    if (server.all[i].state == PARKED && server.all[i].number == (uint64_t)number) { server.all[i].state = BUSY; return 0; }
  return fail(err, 'F', "resume", "no request is parked with this number", NULL, 0);
}

/* The connection that waits for an answer with this status and these headers, or NULL and *err: then it still waits, and Firmiana can give
   another answer. C writes these four headers itself; a line end in a header would let a path write headers of its own. */
static conn *ready(int64_t status, const char *headers, size_t n, fmn_str *err) {
  static const char *own[4] = { "date", "connection", "content-length", "transfer-encoding" };
  conn *c = server.open ? busy() : NULL;
  const char *p = headers, *end = headers + n;
  if (c == NULL) { fail(err, 'F', "respond", "no request waits for an answer", NULL, 0); return NULL; }
  if (status < 200 || status > 599) { fail(err, 'I', "respond", "a status is a number from 200 to 599", NULL, 0); return NULL; }
  while (p < end) {
    const char *stop = memchr(p, 0, (size_t)(end - p)), *value = stop ? stop + 1 : NULL;
    int k;
    stop = value && value < end ? memchr(value, 0, (size_t)(end - value)) : NULL;
    if (stop == NULL || !token(p, strlen(p))) { fail(err, 'I', "respond", "not a header", NULL, 0); return NULL; }
    for (k = 0; k < 4; k++) if (same(p, strlen(p), own[k])) { fail(err, 'I', "respond", "a header that the server writes itself", p, strlen(p)); return NULL; }
    for (; value < stop; value++) if (((unsigned char)*value < ' ' && *value != '\t') || *value == 127) { fail(err, 'I', "respond", "a control character in a header", p, strlen(p)); return NULL; }
    p = stop + 1;
  }
  return c;
}

int t5_serve_answer(int64_t status, const char *headers, size_t n, const uint8_t *data, size_t len, fmn_str *err) {
  conn *c = ready(status, headers, n, err);
  if (c == NULL) return 1;
  begin(c, status, headers, n, (int64_t)len);
  if (!silent(c, status)) add(&c->out, (const char *)data, len);
  push(c, now_ms());
  return 0;
}

/* `length` bytes of the regular file from `at` on; -1: to its end */
int t5_serve_answer_file(int64_t status, const char *headers, size_t n, const char *p, size_t m, int64_t at, int64_t length, fmn_str *err) {
  conn *c = ready(status, headers, n, err);
  char *path;
  int64_t size = 0;
  int fd, e;
  if (c == NULL) return 1;
  if (m == 0 || memchr(p, 0, m) != NULL) return fail_file(err, m == 0 ? ENOENT : EINVAL, p, m);
  path = need(malloc(m + 1)); memcpy(path, p, m); path[m] = 0;
  fd = file_open(path, &size);
  e = errno;
  free(path);
  if (fd == -1) return fail_file(err, e, p, m);
  if (length == -1 && at >= 0 && at <= size) length = size - at;
  if (at < 0 || length < 0 || at > size || length > size - at) { file_close(fd); return fail(err, 'I', "respond", "a part that the file does not have", p, m); }
  begin(c, status, headers, n, length);
  if (silent(c, status)) file_close(fd);
  else { c->file = fd; c->file_at = at; c->file_left = length; }
  push(c, now_ms());
  return 0;
}

int t5_serve_file_size(const char *p, size_t m, int64_t *ok, fmn_str *err) {
  char *path;
  int fd, e;
  if (m == 0 || memchr(p, 0, m) != NULL) return fail_file(err, m == 0 ? ENOENT : EINVAL, p, m);
  path = need(malloc(m + 1)); memcpy(path, p, m); path[m] = 0;
  fd = file_open(path, ok);
  e = errno;
  free(path);
  if (fd == -1) return fail_file(err, e, p, m);
  file_close(fd);
  return 0;
}

/* PG-3: POST with a body of at most `most` bytes, for the next listen (0: no POST) */
int t5_serve_posts(int64_t most) {
  posts_most = most < 0 ? 0 : most;
  return 0;
}

/* no new connections; answers that are on their way have 5 s */
int t5_serve_close(void) {
  int64_t end = now_ms() + CLOSE_MS;
  conn *c;
  int i, some = 1;
  if (!server.open) return 0;
  back();
  for (i = 0; i < server.sockets; i++) sock_close(server.on[i]);
  server.sockets = 0;
  if ((c = busy()) != NULL) refuse(c, 500, now_ms());
  for (i = 0; i < MOST; i++)
    if (server.all[i].state == READ || server.all[i].state == BODY || server.all[i].state == READY || server.all[i].state == PARKED) drop(&server.all[i]);
  while (some && now_ms() < end) {
    for (some = 0, i = 0; i < MOST; i++) some |= server.all[i].state != FREE;
    if (some) turn(end);
  }
  for (i = 0; i < MOST; i++) drop(&server.all[i]);
  server.open = 0;
  return 0;
}
