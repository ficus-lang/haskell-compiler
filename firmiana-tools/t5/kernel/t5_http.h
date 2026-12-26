/* t5_http.h (WIN-D2): one request, as t5_http.c (the redirects, the answer's form) asks it of the transport: libcurl, in t5_http.c, or
   WinHTTP, in t5_win_http.c. */
#ifndef T5_HTTP_H
#define T5_HTTP_H
#include <stddef.h>

typedef struct { char *p; size_t n, cap; } t5_buf;
void t5_buf_add(t5_buf *b, const void *d, size_t n);            /* p[n] is 0 */

typedef struct {
  t5_buf body;                                                  /* unpacked */
  long code;
  char reason[128];
  char location[2048];
} t5_http_resp;

/* headers: "Name: value" lines, each ended by \n. 0, or 'U' for a URL that cannot be, 'O' for another failure: then *why says it, in
   the words of curl_easy_strerror */
int t5_http_once(void *transport, const char *method, const char *url, const char *headers, size_t n, t5_http_resp *r, const char **why);
int t5_http_resolve(const char *base, const char *location, char *out, size_t cap);      /* 0 when there is no such URL */
void *t5_http_open(void);                                       /* for the requests of one fetch */
void t5_http_close(void *transport);
#endif
