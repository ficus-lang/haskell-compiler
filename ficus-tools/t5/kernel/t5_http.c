/* Builder.Http (T5-E3): the requests of builder/src/Http.hs for the translated compiler, with the system's libcurl (-lcurl) for the
   transport and zlib (-lz) for the zip archives of packages. Platform dependencies: libcurl (HTTP/1.1, TLS with the system's
   certificates) and libz. On Windows the transport is WinHTTP (t5_win_http.c) and the files of a package go through t5_win_zip.c.

   What http-client does that matters here, and how it is done:
     - HTTP/1.1 only, so that the status line has its reason phrase (the reports print it); gzip is asked for and decoded;
     - up to 10 redirects (301, 302, 303 become GET; 307 and 308 keep the method); an 11th is TooManyRedirects with the responses seen;
     - a response outside 2xx is a StatusCodeException: the status, the Location header and the first 1024 bytes of the body;
     - a response timeout of 30 s (no data for 30 s here).
   What differs: the texts of connection failures are libcurl's, not http-client's (a report of "no internet" prints another line).

   t5_http_fetch gives one byte string: byte 0 is 0 and the body follows, or 1 and a text follows (fields separated by NUL):
     "S" code reason location body   a status outside 2xx           "R" n (code reason location)*   too many redirects
     "U" reason                      an invalid URL                 "O" text                         anything else
   The zip functions read the central directory (no zip64, no encryption). Package.writePackage's rules are in t5_zip_extract. */
#include <ctype.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#ifndef _WIN32
#include <curl/curl.h>
#endif
#include <zlib.h>
#include "fic_ffi.h"
#include "t5_http.h"
#include "t5_win.h"

typedef t5_buf buf;
#define buf_add t5_buf_add

void t5_buf_add(t5_buf *b, const void *d, size_t n) {
  if (b->n + n + 1 > b->cap) {
    size_t cap = b->cap ? b->cap : 4096;
    while (cap < b->n + n + 1) cap *= 2;
    b->p = (char *)realloc(b->p, cap);
    if (!b->p) abort();
    b->cap = cap;
  }
  if (n) memcpy(b->p + b->n, d, n);
  b->n += n;
  b->p[b->n] = 0;
}

static void buf_str(buf *b, const char *s) { buf_add(b, s, strlen(s)); }

#ifndef _WIN32

/* ---------- one response ---------- */

typedef t5_http_resp resp;

static size_t on_body(char *d, size_t sz, size_t n, void *u) { buf_add(&((resp *)u)->body, d, sz * n); return sz * n; }

static size_t on_header(char *d, size_t sz, size_t n, void *u) {
  resp *r = (resp *)u;
  size_t len = sz * n, i;
  if (len >= 5 && memcmp(d, "HTTP/", 5) == 0) {          /* a status line: forget what an earlier response (1xx) had */
    const char *sp = (const char *)memchr(d, ' ', len);
    r->reason[0] = 0; r->location[0] = 0;
    if (sp) {
      const char *q = (const char *)memchr(sp + 1, ' ', len - (size_t)(sp + 1 - d));
      if (q) {
        size_t s = (size_t)(q + 1 - d), e = len;
        while (e > s && (d[e - 1] == '\r' || d[e - 1] == '\n')) e--;
        i = e - s; if (i >= sizeof r->reason) i = sizeof r->reason - 1;
        memcpy(r->reason, d + s, i); r->reason[i] = 0;
      }
    }
  } else if (len > 9 && strncasecmp(d, "location:", 9) == 0) {
    size_t s = 9, e = len;
    while (s < e && (d[s] == ' ' || d[s] == '\t')) s++;
    while (e > s && (d[e - 1] == '\r' || d[e - 1] == '\n' || d[e - 1] == ' ')) e--;
    i = e - s; if (i >= sizeof r->location) i = sizeof r->location - 1;
    memcpy(r->location, d + s, i); r->location[i] = 0;
  }
  return len;
}

/* the target of a Location header against the URL it came from */
int t5_http_resolve(const char *base, const char *loc, char *out, size_t cap) {
  CURLU *u = curl_url();
  char *full = NULL;
  int ok = 0;
  if (u && curl_url_set(u, CURLUPART_URL, base, 0) == CURLUE_OK && curl_url_set(u, CURLUPART_URL, loc, 0) == CURLUE_OK &&
      curl_url_get(u, CURLUPART_URL, &full, 0) == CURLUE_OK && strlen(full) < cap) { strcpy(out, full); ok = 1; }
  if (full) curl_free(full);
  if (u) curl_url_cleanup(u);
  return ok;
}

static int once = 0;

void *t5_http_open(void) {
  CURL *c;
  if (!once) { curl_global_init(CURL_GLOBAL_DEFAULT); once = 1; }
  c = curl_easy_init();
  if (!c) abort();
  return c;
}

void t5_http_close(void *c) { curl_easy_cleanup(c); }

int t5_http_once(void *c, const char *method, const char *url, const char *h, size_t hn, resp *r, const char **why) {
  struct curl_slist *hdrs = NULL;
  size_t i = 0;
  CURLcode rc;
  while (i < hn) {
    size_t j = i;
    char line[1024];
    while (j < hn && h[j] != '\n') j++;
    if (j > i && j - i < sizeof line) { memcpy(line, h + i, j - i); line[j - i] = 0; hdrs = curl_slist_append(hdrs, line); }
    i = j + 1;
  }
  curl_easy_reset(c);
  curl_easy_setopt(c, CURLOPT_URL, url);
  curl_easy_setopt(c, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
  curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 0L);
  curl_easy_setopt(c, CURLOPT_ACCEPT_ENCODING, "gzip");
  curl_easy_setopt(c, CURLOPT_HTTPHEADER, hdrs);
  curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, on_body);
  curl_easy_setopt(c, CURLOPT_WRITEDATA, r);
  curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, on_header);
  curl_easy_setopt(c, CURLOPT_HEADERDATA, r);
  curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 30L);
  curl_easy_setopt(c, CURLOPT_LOW_SPEED_LIMIT, 1L);
  curl_easy_setopt(c, CURLOPT_LOW_SPEED_TIME, 30L);
  curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
  curl_easy_setopt(c, CURLOPT_PROTOCOLS_STR, "http,https");
  if (strcmp(method, "POST") == 0) { curl_easy_setopt(c, CURLOPT_POST, 1L); curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE, 0L); }
  else if (strcmp(method, "GET") != 0) curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, method);
  rc = curl_easy_perform(c);
  if (rc == CURLE_OK) curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &r->code);
  curl_slist_free_all(hdrs);
  *why = curl_easy_strerror(rc);
  return rc == CURLE_OK ? 0 : rc == CURLE_URL_MALFORMAT || rc == CURLE_UNSUPPORTED_PROTOCOL ? 'U' : 'O';
}

#endif

/* ---------- a fetch ---------- */

static int is_redirect(long c) { return c == 301 || c == 302 || c == 303 || c == 307 || c == 308; }

static void put_field(buf *b, const char *s, size_t n) { buf_add(b, "\0", 1); buf_add(b, s, n); }

/* method, URL, header lines separated by \n ("Name: value"); result as described above (the error type is Never) */
int t5_http_fetch(const char *m, size_t mn, const char *u, size_t un, const char *h, size_t hn, fic_ffi_bytes_t *ok) {
  char method[16], url[4096], next[4096];
  buf out = {0}, hist = {0};
  int redirects = 0, nhist = 0;
  void *c;
  if (mn >= sizeof method || un >= sizeof url) { buf_add(&out, "\1U\0URL too long", 15); *ok = fic_ffi_bytes((const uint8_t *)out.p, out.n); free(out.p); return 0; }
  memcpy(method, m, mn); method[mn] = 0;
  memcpy(url, u, un); url[un] = 0;
  c = t5_http_open();
  for (;;) {
    t5_http_resp r;
    const char *msg;
    int bad;
    memset(&r, 0, sizeof r);
    bad = t5_http_once(c, method, url, h, hn, &r, &msg);
    if (bad) {
      char kind = (char)bad;
      buf_add(&out, "\1", 1); buf_add(&out, &kind, 1);
      put_field(&out, msg, strlen(msg));
      free(r.body.p);
      break;
    }
    if (is_redirect(r.code) && r.location[0]) {
      char num[16];
      snprintf(num, sizeof num, "%ld", r.code);
      put_field(&hist, num, strlen(num));
      put_field(&hist, r.reason, strlen(r.reason));
      put_field(&hist, r.location, strlen(r.location));
      nhist++;
      free(r.body.p);
      if (redirects >= 10) {
        char cnt[16];
        snprintf(cnt, sizeof cnt, "%d", nhist);
        buf_add(&out, "\1R\0", 3); buf_str(&out, cnt); buf_add(&out, hist.p, hist.n);
        break;
      }
      if (!t5_http_resolve(url, r.location, next, sizeof next)) { buf_add(&out, "\1U\0", 3); buf_str(&out, "Invalid redirect URL"); break; }
      strcpy(url, next);
      if (r.code == 301 || r.code == 302 || r.code == 303) strcpy(method, "GET");
      redirects++;
      continue;
    }
    if (r.code >= 200 && r.code < 300) {
      buf_add(&out, "\0", 1);
      buf_add(&out, r.body.p ? r.body.p : "", r.body.n);
    } else {
      char num[16];
      size_t k = r.body.n < 1024 ? r.body.n : 1024;
      snprintf(num, sizeof num, "%ld", r.code);
      buf_add(&out, "\1S\0", 3); buf_str(&out, num);
      put_field(&out, r.reason, strlen(r.reason));
      put_field(&out, r.location, strlen(r.location));
      put_field(&out, r.body.p ? r.body.p : "", k);
    }
    free(r.body.p);
    break;
  }
  t5_http_close(c);
  free(hist.p);
  *ok = fic_ffi_bytes((const uint8_t *)out.p, out.n);
  free(out.p);
  return 0;
}

/* ---------- Bytes <-> Vector (a Vector cannot cross in an extern task, Bytes can) ---------- */

fic_ffi_vec t5_http_vec(const uint8_t *data, size_t len) {
  void *to;
  fic_ffi_vec v = fic_ffi_vector_alloc(FIC_EL_U8, len, &to);
  if (len) memcpy(to, data, len);
  return v;
}

fic_ffi_bytes_t t5_http_bytes(const uint8_t *data, size_t len) { return fic_ffi_bytes(data, len); }

/* ---------- SHA-1 (the digest of an archive: Data.Digest.Pure.SHA.sha1Incremental over its bytes) ---------- */

typedef struct { uint32_t h[5]; uint64_t len; uint8_t blk[64]; size_t fill; } sha1;

#define ROL(x, n) (((x) << (n)) | ((x) >> (32 - (n))))

static void sha1_block(sha1 *s, const uint8_t *p) {
  uint32_t w[80], a, b, c, d, e, t;
  int i;
  for (i = 0; i < 16; i++) w[i] = ((uint32_t)p[4 * i] << 24) | ((uint32_t)p[4 * i + 1] << 16) | ((uint32_t)p[4 * i + 2] << 8) | p[4 * i + 3];
  for (i = 16; i < 80; i++) w[i] = ROL(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
  a = s->h[0]; b = s->h[1]; c = s->h[2]; d = s->h[3]; e = s->h[4];
  for (i = 0; i < 80; i++) {
    uint32_t f, k;
    if (i < 20) { f = (b & c) | (~b & d); k = 0x5A827999u; }
    else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1u; }
    else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDCu; }
    else { f = b ^ c ^ d; k = 0xCA62C1D6u; }
    t = ROL(a, 5) + f + e + k + w[i];
    e = d; d = c; c = ROL(b, 30); b = a; a = t;
  }
  s->h[0] += a; s->h[1] += b; s->h[2] += c; s->h[3] += d; s->h[4] += e;
}

static void sha1_add(sha1 *s, const uint8_t *p, size_t n) {
  s->len += n;
  while (n > 0) {
    size_t k = 64 - s->fill;
    if (k > n) k = n;
    memcpy(s->blk + s->fill, p, k);
    s->fill += k; p += k; n -= k;
    if (s->fill == 64) { sha1_block(s, s->blk); s->fill = 0; }
  }
}

fic_str t5_http_sha1(const uint8_t *data, size_t len) {
  sha1 s;
  uint8_t pad[72];
  uint64_t bits;
  size_t padn, i;
  char hex[41];
  s.h[0] = 0x67452301u; s.h[1] = 0xEFCDAB89u; s.h[2] = 0x98BADCFEu; s.h[3] = 0x10325476u; s.h[4] = 0xC3D2E1F0u;
  s.len = 0; s.fill = 0;
  sha1_add(&s, data, len);
  bits = s.len * 8;
  padn = (s.fill < 56) ? 56 - s.fill : 120 - s.fill;
  memset(pad, 0, sizeof pad);
  pad[0] = 0x80;
  for (i = 0; i < 8; i++) pad[padn + i] = (uint8_t)(bits >> (56 - 8 * i));
  sha1_add(&s, pad, padn + 8);
  for (i = 0; i < 20; i++) snprintf(hex + 2 * i, 3, "%02x", (s.h[i / 4] >> (24 - 8 * (i % 4))) & 255);
  return fic_ffi_string(hex, 40);
}

/* ---------- zip archives ---------- */

typedef struct {
  const uint8_t *base;
  size_t size;
  size_t n;          /* entries */
  size_t cd;         /* offset of the central directory */
} zip;

static uint32_t u16(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8); }
static uint32_t u32(const uint8_t *p) { return u16(p) | (u16(p + 2) << 16); }

static int zip_open(zip *z, const uint8_t *d, size_t n) {
  size_t i, lo;
  if (n < 22) return 0;
  lo = n > 22 + 65535 ? n - 22 - 65535 : 0;
  for (i = n - 22 + 1; i-- > lo; ) {
    if (u32(d + i) == 0x06054b50u) {
      size_t cdsize = u32(d + i + 12), cdoff = u32(d + i + 16);
      z->base = d; z->size = n; z->n = u16(d + i + 10); z->cd = cdoff;
      if (u16(d + i + 10) == 0xFFFF || cdoff == 0xFFFFFFFFu) return 0;     /* zip64 */
      if (cdoff > n || cdsize > n - cdoff) return 0;
      return 1;
    }
  }
  return 0;
}

typedef struct { const uint8_t *name; size_t namelen; uint32_t method, csize, usize, off; int link; } entry;

/* the next entry of the central directory at *pos */
static int zip_next(const zip *z, size_t *pos, entry *e) {
  const uint8_t *p;
  size_t nl, xl, cl;
  if (*pos + 46 > z->size) return 0;
  p = z->base + *pos;
  if (u32(p) != 0x02014b50u) return 0;
  nl = u16(p + 28); xl = u16(p + 30); cl = u16(p + 32);
  if (*pos + 46 + nl + xl + cl > z->size) return 0;
  e->method = u16(p + 10); e->csize = u32(p + 20); e->usize = u32(p + 24); e->off = u32(p + 42);
  e->name = p + 46; e->namelen = nl;
  e->link = p[5] == 3 && (u16(p + 40) & 0xF000) == 0xA000;             /* made on Unix, and its mode says: a symbolic link */
  *pos += 46 + nl + xl + cl;
  return 1;
}

/* the entry's data, inflated: malloc'ed, *n bytes; NULL when it cannot be read */
static uint8_t *zip_data(const zip *z, const entry *e, size_t *n) {
  const uint8_t *l;
  size_t start;
  uint8_t *out;
  if ((size_t)e->off + 30 > z->size) return NULL;
  l = z->base + e->off;
  if (u32(l) != 0x04034b50u) return NULL;
  start = (size_t)e->off + 30 + u16(l + 26) + u16(l + 28);
  if (start > z->size || e->csize > z->size - start) return NULL;
  out = (uint8_t *)malloc(e->usize ? e->usize : 1);
  if (!out) abort();
  if (e->method == 0) {
    if (e->csize != e->usize) { free(out); return NULL; }
    memcpy(out, z->base + start, e->usize);
  } else if (e->method == 8) {
    z_stream s;
    int r;
    memset(&s, 0, sizeof s);
    if (inflateInit2(&s, -15) != Z_OK) { free(out); return NULL; }
    s.next_in = (Bytef *)(z->base + start); s.avail_in = e->csize;
    s.next_out = out; s.avail_out = e->usize;
    r = inflate(&s, Z_FINISH);
    inflateEnd(&s);
    if (r != Z_STREAM_END || s.total_out != e->usize) { free(out); return NULL; }
  } else { free(out); return NULL; }
  *n = e->usize;
  return out;
}

/* the number of entries, or -1 when the bytes are not a zip archive the reader understands (Binary.get of Archive failed) */
int64_t t5_http_zip_check(const uint8_t *d, size_t n) {
  zip z;
  size_t pos, k = 0;
  entry e;
  if (!zip_open(&z, d, n)) return -1;
  pos = z.cd;
  while (k < z.n) { if (!zip_next(&z, &pos, &e)) return -1; k++; }
  return (int64_t)k;
}

static int fail_text(fic_str *err, const char *what, const char *path) {
  char msg[2048];
  snprintf(msg, sizeof msg, "%s: %s", what, path);
  *err = fic_ffi_string(msg, strlen(msg));
  return 1;
}

#ifdef _WIN32
#define mkdirs t5_win_mkdirs
#define put_file(path, data, n) (t5_win_put(path, data, n) == 0)
#else
static int put_file(const char *path, const uint8_t *data, size_t n) {
  FILE *f = fopen(path, "wb");
  int ok = f != NULL && !(n && fwrite(data, 1, n, f) != n);
  if (f) fclose(f);
  return ok;
}

static int mkdirs(char *path) {          /* mkdir -p of the whole path */
  char *q;
  for (q = path + 1; *q; q++) {
    if (*q == '/') { *q = 0; if (mkdir(path, 0777) != 0 && errno != EEXIST) { *q = '/'; return -1; } *q = '/'; }
  }
  if (mkdir(path, 0777) != 0 && errno != EEXIST) return -1;
  return 0;
}
#endif

static int has_prefix(const char *s, const char *p) { return strncmp(s, p, strlen(p)) == 0; }

static int ends_with(const char *s, const char *x) { size_t a = strlen(s), b = strlen(x); return a >= b && strcmp(s + a - b, x) == 0; }

/* the path has a ".." component or starts with "/" */
static int unsafe(const char *s) {
  const char *p = s;
  if (*s == '/') return 1;
  while (*p) {
    const char *e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n == 2 && p[0] == '.' && p[1] == '.') return 1;
    if (!e) break;
    p = e + 1;
  }
  return 0;
}

#define DIRECTORY 1
#define WANTED 2
/* what an entry is, by its path without the folder of the archive: DIRECTORY, WANTED or 0 */
static int role(const char *path, size_t pl) {
  if (has_prefix(path, "src/") && pl > 0 && path[pl - 1] == '/') return DIRECTORY;
  return (has_prefix(path, "src/") && (ends_with(path, ".elm") || (has_prefix(path, "src/Elm/Kernel/") && ends_with(path, ".js"))))
      || strcmp(path, "LICENSE") == 0 || strcmp(path, "README.md") == 0 || strcmp(path, "elm.json") == 0 ? WANTED : 0;
}

#ifdef _WIN32
/* before anything is written: every path that would be, and where links would lead (a link itself is written as a file with its text,
   as everywhere). 1 and *err when the archive is refused as a whole */
static int refused(const zip *z, fic_str *err) {
  size_t pos = z->cd, k, root = 0, n;
  entry e;
  for (k = 0; k < z->n; k++) {
    char path[4096], text[4400];
    const char *why = NULL;
    int what;
    if (!zip_next(z, &pos, &e)) return 0;
    if (k == 0) { root = e.namelen; continue; }
    if (e.namelen < root) continue;
    n = e.namelen - root;
    if (n >= sizeof path) return fail_text(err, "writePackage: refused", "a path of more than 4095 bytes");
    memcpy(path, e.name + root, n); path[n] = 0;
    what = role(path, n);
    if (what == 0) continue;
    why = strlen(path) != n ? "it has a NUL" : t5_win_zip_refuses(path);
    if (why == NULL && what == WANTED && e.link) {
      size_t m;
      uint8_t *target = zip_data(z, &e, &m);
      if (target) why = t5_win_zip_link_refuses(path, (const char *)target, m);
      free(target);
    }
    if (why) { snprintf(text, sizeof text, "%s (%s)", path, why); return fail_text(err, "writePackage: the package has a path that Windows must not write", text); }
  }
  return 0;
}
#endif

/* Http.writePackage: the first entry (the folder of the archive) gives the length of the prefix that every path loses; then
   a folder under src/ is made; a file is written when it is src/ .elm files, src/Elm/Kernel/ .js files, LICENSE, README.md or elm.json */
int t5_http_zip_extract(const char *dest, size_t dn, const uint8_t *d, size_t n, fic_str *err) {
  zip z;
  size_t pos, k, root = 0;
  entry e;
  char dir[4096];
  if (!zip_open(&z, d, n)) return fail_text(err, "writePackage", "not a zip archive");
  if (dn + 1 >= sizeof dir) return fail_text(err, "writePackage", "path too long");
  memcpy(dir, dest, dn); dir[dn] = 0;
#ifdef _WIN32
  if (refused(&z, err)) return 1;
#endif
  pos = z.cd;
  for (k = 0; k < z.n; k++) {
    char *path, *full;
    size_t pl;
    int is_dir, want;
    if (!zip_next(&z, &pos, &e)) return fail_text(err, "writePackage", "bad central directory");
    if (k == 0) { root = e.namelen; continue; }
    if (e.namelen < root) continue;
    pl = e.namelen - root;
    path = (char *)malloc(pl + 1);
    if (!path) abort();
    memcpy(path, e.name + root, pl); path[pl] = 0;
    is_dir = role(path, pl) == DIRECTORY; want = role(path, pl) == WANTED;
    if ((is_dir || want) && unsafe(path)) { free(path); continue; }
    full = (char *)malloc(dn + 1 + pl + 1);
    if (!full) abort();
    sprintf(full, "%s/%s", dir, path);
    if (is_dir) {
      if (mkdirs(full) != 0) { int r = fail_text(err, "createDirectory", full); free(full); free(path); return r; }
    } else if (want) {
      size_t m;
      uint8_t *data = zip_data(&z, &e, &m);
      char *slash;
      if (!data) { int r = fail_text(err, "writePackage: cannot read the entry", path); free(full); free(path); return r; }
      slash = strrchr(full, '/');
      if (slash && slash != full) { *slash = 0; mkdirs(full); *slash = '/'; }
      if (!put_file(full, data, m)) {
        int r = fail_text(err, "openBinaryFile", full);
        free(data); free(full); free(path);
        return r;
      }
      free(data);
    }
    free(full);
    free(path);
  }
  return 0;
}
