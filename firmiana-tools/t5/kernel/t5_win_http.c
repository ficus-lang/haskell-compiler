/* t5_win_http.c (WIN-D2, docs/notes/WIN-D.md): one request with WinHTTP, for t5_http.c on Windows. Empty on other systems.
   Certificates are checked by Windows, against its own store; nothing here can turn that off. The proxy is that of http_proxy,
   https_proxy, all_proxy and no_proxy when they are set (as libcurl on Linux), else the one of the user's Windows settings. */
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <winhttp.h>
#include <shlwapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include "t5_http.h"
#include "t5_win.h"

/* a session keeps its connections for the next fetch; one for each way out: the settings of Windows, no proxy, the variable's for
   http and for https (a proxy for one request only, WINHTTP_OPTION_PROXY, is not in Wine) */
enum { WINDOWS, DIRECT, NAMED, NAMED_SECURE };
static HINTERNET sessions[4];

static HINTERNET session(int way, const wchar_t *proxy) {
  static const DWORD access[4] = { WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_ACCESS_TYPE_NO_PROXY, WINHTTP_ACCESS_TYPE_NAMED_PROXY, WINHTTP_ACCESS_TYPE_NAMED_PROXY };
  DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
  HINTERNET s = sessions[way];
  if (s) return s;
  s = sessions[way] = WinHttpOpen(NULL, access[way], proxy, WINHTTP_NO_PROXY_BYPASS, 0);
  if (s == NULL) return NULL;
  if (!WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls)) {            /* an older Windows 10 has no TLS 1.3 */
    tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
    WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls);
  }
  WinHttpSetTimeouts(s, 30000, 30000, 30000, 30000);
  return s;
}

void *t5_http_open(void) { return NULL; }
void t5_http_close(void *transport) { (void)transport; }

int t5_http_resolve(const char *base, const char *location, char *out, size_t cap) {
  wchar_t *b = t5_win_utf16(base), *l = t5_win_utf16(location), full[4096];
  DWORD n = 4096;
  int ok = SUCCEEDED(UrlCombineW(b, l, full, &n, 0));
  free(b); free(l);
  if (ok) { char *s = t5_win_utf8(full); ok = strlen(s) < cap; if (ok) strcpy(out, s); free(s); }
  return ok;
}


/* ---- the proxy */

static const char *variable(const char *name) { const char *v = getenv(name); return v && *v ? v : NULL; }

/* no_proxy as curl reads it: names between commas or spaces, each also for what is under it; * for all */
static int without_proxy(const char *host) {
  const char *p = variable("no_proxy");
  size_t h = strlen(host);
  while (p && *p) {
    size_t n = strcspn(p, ", ");
    const char *name = *p == '.' ? p + 1 : p;
    size_t m = n - (size_t)(name - p);
    if (n == 1 && *p == '*') return 1;
    if (m && h >= m && _strnicmp(host + h - m, name, m) == 0 && (h == m || host[h - m - 1] == '.')) return 1;
    p += n; p += strspn(p, ", ");
  }
  return 0;
}

static int hex(char c) { return c >= '0' && c <= '9' ? c - '0' : (c | 32) >= 'a' && (c | 32) <= 'f' ? (c | 32) - 'a' + 10 : -1; }
static wchar_t *unescaped(const char *s, size_t n) {
  char *t = t5_win_need(malloc(n + 1));
  size_t i, k = 0;
  wchar_t *w;
  for (i = 0; i < n; i++)
    if (s[i] == '%' && i + 2 < n && hex(s[i + 1]) >= 0 && hex(s[i + 2]) >= 0) { t[k++] = (char)(hex(s[i + 1]) * 16 + hex(s[i + 2])); i += 2; }
    else t[k++] = s[i];
  t[k] = 0;
  w = t5_win_utf16(t);
  free(t);
  return w;
}

typedef struct { int named; wchar_t *user, *password; } login;

/* the session for this host; *no when the variable has a proxy that WinHTTP cannot use */
static HINTERNET way_out(int secure, const char *host, login *as, const char **no) {
  const char *p = variable(secure ? "https_proxy" : "http_proxy"), *at, *scheme;
  size_t n;
  char *name;
  wchar_t *w;
  HINTERNET s;
  if (p == NULL) p = variable("all_proxy");
  if (p == NULL) return session(WINDOWS, NULL);
  if (without_proxy(host)) return session(DIRECT, NULL);
  if ((scheme = strstr(p, "://")) != NULL) {
    if (_strnicmp(p, "http://", 7) != 0) { *no = "Unsupported proxy: Windows takes http:// proxies only"; return NULL; }
    p = scheme + 3;
  }
  n = strcspn(p, "/");
  for (at = p + n; at > p && at[-1] != '@'; at--) ;
  if (at > p) {
    size_t login_n = (size_t)(at - p) - 1, colon = strcspn(p, ":");
    if (colon > login_n) colon = login_n;
    as->user = unescaped(p, colon);
    as->password = colon < login_n ? unescaped(p + colon + 1, login_n - colon - 1) : t5_win_utf16("");
    n -= (size_t)(at - p); p = at;
  }
  name = t5_win_need(malloc(n + 1));
  memcpy(name, p, n); name[n] = 0;
  w = t5_win_utf16(name);
  as->named = 1;
  s = session(secure ? NAMED_SECURE : NAMED, w);
  free(name); free(w);
  return s;
}

/* the answer to a 407: the name in the variable, or who is logged in to Windows (only for a scheme that does not send the password) */
static int log_in(HINTERNET request, const login *as) {
  DWORD offered, first, target;
  if (!WinHttpQueryAuthSchemes(request, &offered, &first, &target) || target != WINHTTP_AUTH_TARGET_PROXY) return 0;
  if (as->user) return WinHttpSetCredentials(request, target, offered & WINHTTP_AUTH_SCHEME_BASIC ? WINHTTP_AUTH_SCHEME_BASIC : first, as->user, as->password, NULL);
  if (offered & WINHTTP_AUTH_SCHEME_NEGOTIATE) first = WINHTTP_AUTH_SCHEME_NEGOTIATE; else if (offered & WINHTTP_AUTH_SCHEME_NTLM) first = WINHTTP_AUTH_SCHEME_NTLM; else return 0;
  return WinHttpSetCredentials(request, target, first, NULL, NULL, NULL);
}


/* ---- the request */

/* what Windows found wrong with the certificate; none of these: the connection could not be made safe at all */
static void CALLBACK on_status(HINTERNET h, DWORD_PTR context, DWORD status, void *info, DWORD n) {
  (void)h; (void)n;
  if (status == WINHTTP_CALLBACK_STATUS_SECURE_FAILURE && context && info) *(DWORD *)context = *(DWORD *)info;
}

static const char *words(DWORD e, DWORD flags, int named, int answered) {
  switch (e) {
  case ERROR_WINHTTP_NAME_NOT_RESOLVED: return named ? "Could not resolve proxy name" : "Could not resolve hostname";
  case ERROR_WINHTTP_CANNOT_CONNECT: return "Could not connect to server";
  case ERROR_WINHTTP_TIMEOUT: return "Timeout was reached";
  case ERROR_WINHTTP_INVALID_SERVER_RESPONSE:                     /* also for a connection that is closed at once */
  case ERROR_WINHTTP_CONNECTION_ERROR: return answered ? "Failure when receiving data from the peer" : "Server returned nothing (no headers, no data)";
  case ERROR_WINHTTP_SECURE_FAILURE: if (flags == WINHTTP_CALLBACK_STATUS_FLAG_SECURITY_CHANNEL_ERROR) return "SSL connect error"; /* fall through */
  case ERROR_WINHTTP_SECURE_CERT_DATE_INVALID: case ERROR_WINHTTP_SECURE_CERT_CN_INVALID: case ERROR_WINHTTP_SECURE_INVALID_CA:
  case ERROR_WINHTTP_SECURE_INVALID_CERT: case ERROR_WINHTTP_SECURE_CERT_REVOKED: case ERROR_WINHTTP_SECURE_CERT_WRONG_USAGE:
    return "SSL peer certificate or SSH remote key was not OK";
  case ERROR_WINHTTP_SECURE_CHANNEL_ERROR: case ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED: return "SSL connect error";
  default: { static char text[64]; snprintf(text, sizeof text, "The request failed (Windows error %lu)", e); return text; }
  }
}

static void header(HINTERNET request, DWORD which, char *to, size_t cap) {
  wchar_t w[2048];
  DWORD n = sizeof w;
  char *s;
  *to = 0;
  if (!WinHttpQueryHeaders(request, which, WINHTTP_HEADER_NAME_BY_INDEX, w, &n, WINHTTP_NO_HEADER_INDEX)) return;
  s = t5_win_utf8(w);
  snprintf(to, cap, "%s", s);
  free(s);
}

static int gunzip(t5_buf *b) {
  t5_buf out = {0};
  z_stream s;
  char part[16384];
  int r;
  memset(&s, 0, sizeof s);
  if (inflateInit2(&s, 15 + 16) != Z_OK) return 0;
  s.next_in = (Bytef *)b->p; s.avail_in = (uInt)b->n;
  do {
    s.next_out = (Bytef *)part; s.avail_out = sizeof part;
    r = inflate(&s, Z_NO_FLUSH);
    t5_buf_add(&out, part, sizeof part - s.avail_out);
  } while (r == Z_OK);
  inflateEnd(&s);
  free(b->p);
  *b = out;
  return r == Z_STREAM_END;
}

int t5_http_once(void *transport, const char *method, const char *url, const char *headers, size_t hn, t5_http_resp *r, const char **why) {
  wchar_t *u = t5_win_utf16(url), host[512], *w;
  char *name, text[64];
  const char *no = NULL;
  URL_COMPONENTS c;
  HINTERNET out, connection = NULL, request = NULL;
  DWORD flags = 0, off = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES, n, e = 0;
  DWORD_PTR context = (DWORD_PTR)&flags;
  login as = { 0, NULL, NULL };
  int kind = 'U', answered = 0, secure, tries;
  size_t i, j;

  (void)transport;
  memset(&c, 0, sizeof c);
  c.dwStructSize = sizeof c;
  c.lpszHostName = host; c.dwHostNameLength = 512;
  c.dwUrlPathLength = c.dwExtraInfoLength = (DWORD)-1;
  if (strchr(url, ' ') != NULL || !WinHttpCrackUrl(u, 0, 0, &c) || host[0] == 0) {
    *why = strstr(url, "://") && GetLastError() == ERROR_WINHTTP_UNRECOGNIZED_SCHEME ? "Unsupported protocol" : "URL using bad/illegal format or missing URL";
    free(u);
    return kind;
  }
  kind = 'O';
  secure = c.nScheme == INTERNET_SCHEME_HTTPS;
  if ((w = wcschr(c.lpszUrlPath, L'#')) != NULL) *w = 0;
  name = t5_win_utf8(host);
  w = t5_win_utf16(method);
  out = way_out(secure, name, &as, &no);
  if (out) connection = WinHttpConnect(out, host, c.nPort, 0);
  if (connection) request = WinHttpOpenRequest(connection, w, *c.lpszUrlPath ? c.lpszUrlPath : L"/", NULL, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                               WINHTTP_FLAG_ESCAPE_DISABLE | WINHTTP_FLAG_ESCAPE_DISABLE_QUERY | (secure ? WINHTTP_FLAG_SECURE : 0));
  free(w);
  if (request == NULL) { e = GetLastError(); goto end; }
  WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &off, sizeof off);
  WinHttpSetOption(request, WINHTTP_OPTION_CONTEXT_VALUE, &context, sizeof context);
  WinHttpSetStatusCallback(request, on_status, WINHTTP_CALLBACK_FLAG_SECURE_FAILURE, 0);
  for (i = 0; i <= hn; i = j + 1) {                               /* the last line is ours */
    const char *line = i < hn ? headers + i : "Accept-Encoding: gzip";
    size_t k = i < hn ? 0 : strlen(line);
    char *s;
    if (i < hn) while (i + k < hn && line[k] != '\n') k++;
    j = i + k;
    if (i < hn && j >= hn) j = hn - 1;                            /* a last line without its \n: ours still comes */
    s = t5_win_need(malloc(k + 1));
    memcpy(s, line, k); s[k] = 0;
    w = t5_win_utf16(s);
    if (k) WinHttpAddRequestHeaders(request, w, (DWORD)-1, WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    free(s); free(w);
  }

  for (tries = 0; ; tries++) {
    if (!WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, context) || !WinHttpReceiveResponse(request, NULL)) {
      e = GetLastError();
      if (e == ERROR_WINHTTP_RESEND_REQUEST && tries < 5) continue;
      goto end;
    }
    header(request, WINHTTP_QUERY_STATUS_CODE, text, sizeof text);
    r->code = atol(text);
    if (r->code == 407 && tries == 0 && log_in(request, &as)) {                             /* what the proxy said is read, then again */
      char skip[4096];
      while (WinHttpReadData(request, skip, sizeof skip, &n) && n) ;
      continue;
    }
    break;
  }
  answered = 1;
  header(request, WINHTTP_QUERY_STATUS_TEXT, r->reason, sizeof r->reason);
  header(request, WINHTTP_QUERY_LOCATION, r->location, sizeof r->location);
  for (;;) {
    char part[16384];
    if (!WinHttpReadData(request, part, sizeof part, &n)) { e = GetLastError(); goto end; }
    if (n == 0) break;
    t5_buf_add(&r->body, part, n);
  }
  header(request, WINHTTP_QUERY_CONTENT_LENGTH, text, sizeof text);
  if (*text && strcmp(method, "HEAD") != 0 && (size_t)strtoull(text, NULL, 10) > r->body.n) { no = "Transferred a partial file"; goto end; }
  header(request, WINHTTP_QUERY_CONTENT_ENCODING, text, sizeof text);
  if (_stricmp(text, "gzip") == 0 && r->body.n && !gunzip(&r->body)) { no = "Unrecognized or bad HTTP Content or Transfer-Encoding"; goto end; }
  kind = 0;

end:
  if (kind) *why = no ? no : words(e, flags, as.named, answered);
  if (request) { WinHttpSetStatusCallback(request, NULL, 0, 0); WinHttpCloseHandle(request); }
  if (connection) WinHttpCloseHandle(connection);
  if (as.password) SecureZeroMemory(as.password, wcslen(as.password) * sizeof *as.password);
  free(as.user); free(as.password); free(name); free(u);
  return kind;
}
#endif
