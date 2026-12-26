/* driver.c -- R4a (runtime/fmn_host.h): one scripted host, built twice against a program's reactor unit (firmiana-tests/hostrx/run.py):
 *   -DRX_REF: the WASM reactor unit compiled natively as it is, the driver defining its imports (dom_more synchronous): the reference;
 *   default:  the native reactor (fmn_host_pre.h + fmn_host.h + the unit + fmn_host_rx.c), the driver as the hook table (dom_more
 *             asynchronous: -4, then fmn_rx_dom_more).
 * Both print the same log on stdout (the host calls of the program: patches by size and FNV-1a hash, titles, listeners, ports,
 * navigation, and each command's final result); run.py compares them. Diagnostics on stderr ("rx: ..."): parks, slices, decodes
 * served by decode_poll inside a call and the longest gap between two decode_poll calls.
 * Script (one command per line; '#' comments):
 *   start GIVEN FLAGS HREF        ev HID JSON        pollnext HID JSON (a decode pending during the next command)
 *   frame    run N (ticks)    send PORTNAME JSON    glob EVENTNAME ID JSON0 || JSON1 (JSON1: the dom_more answer)
 *   url HREF    req HREF    raf TOKEN TIME    stop    (R4c: a start after a stop starts the program again: RxRestart)
 *   vsend PORTNAME JSON | ELEM:V,V,... | ...   (native only: W3 attachments; the outgoing ones are printed with their values)
 *   globhold EVENTNAME ID JSON   (native only: a global event whose park (-4) is left unanswered)
 *   budget MS   (native only, R5b: fmn_rx_budget(MS) before the next command; "rx: budget slices N" on stderr: its -3 count)
 *   vplay   (native only, GUI-R4f: the GUI host's virtual player from now on: no tick inside a call; a result d >= 0 is the page's
 *           setTimeout(d), at least 1 ms; -3 continued at once after the echoes; port lines get "@T" the page's clock)
 *   vat T   (the player's timers up to T, each a fmn_rx_set_now and fmn_rx_tick, then the clock at T)
 *   vto T   (GUI-R4f2: the same for the timers before T: the page's events and sends at T come before the program's timers at T)
 *   vecho OUT IN PREFIX [stop|stopall]   ('_' in PREFIX is a space; GUI-R4g: a subscriber of OUT that sends PREFIX + the string back on IN, given to fmn_rx_send after
 *           the call (budget 4); stop: the hook calls fmn_rx_out_yield; stopall (R4f2): after every port output, answered or not)
 *   hold on|off   (native only, GUI-R4e: every call from now on keeps fmn_rx_holds(): no tick while it is > 0)
 *   loop hold|greedy MS   (native only, GUI-R4e: the host's main loop for at most MS ms of real time: poll the watches (fmn_post's
 *               wake fd, a shim's fmn_ffi_watch), fmn_rx_ready on each, ticks as above; hold: no tick while fmn_rx_holds() > 0, as
 *               fmn_host.h asks under FMN_TIME; greedy: ticks at once. "rx: maxcall_ms" on stderr: the longest call)
 *   dom on   (native only, T1c-4: `loop` answers every Browser.Dom call with NotFound of its request, from outside the program)
 *   threads   (native only, T1c-4: the threads of the process beside those of the first `threads`; -1 when /proc is not there)
 *   answer JSON   (native only, T1c-4: the host's late answer to the park that `globhold` left)
 *   nap MS        (native only, T1c-4: real time passes outside every call)
 *   cmp TOKEN OK TEXT   (GUI-R3a: the host's answer to a `hoststart` line: the result (OK 1) or the error (0), TEXT may be empty)
 * `APP pack PAGE -o OUT --id ID` (native only): the driver linked as a stub libfmngui.a in a native .gui build copies itself to OUT.
 * Native under FMN_TIME (R4d): a result >= 0 is the virtual delay, ticked at once as the reference's 0; "rx: delays" lists them. */
#define _POSIX_C_SOURCE 200809L
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef RX_REF
#include <dirent.h>
#include <poll.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#ifdef RX_REF
double fmn_wasm_start(const char *flags, size_t n, int given);
double fmn_wasm_tick(void);
double fmn_wasm_continue(void);
double fmn_wasm_send(int port, const char *json, size_t n, void **hs, size_t nh);
const char *fmn_wasm_ports(void);
int fmn_wasm_stop(void);
int fmn_wasm_yield_drop(void);
const char *fmn_wasm_error(void);
int fmn_wasm_event_decode(uint32_t hid, const char *json, size_t n);
const char *fmn_wasm_event_misses(void);
double fmn_wasm_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync);
double fmn_wasm_global_event(int32_t token, int32_t id, const char *json, size_t n);
double fmn_wasm_raf(int32_t token, double time);
double fmn_wasm_frame(void);
double fmn_wasm_complete(int32_t token, int ok, const char *p, size_t n);
double fmn_wasm_url_change(void);
double fmn_wasm_url_request(const char *p, size_t n);
#else
#include "fmn_host.h"
#endif

#ifdef RX_REF
static char href[4096] = "http://localhost/";
#endif
static struct { char name[32]; int32_t token; } listens[32];
static int nlisten;
static int32_t more_id;             /* the glob event whose dom_more answer is more_json (once) */
static char *more_json;
static int32_t asked_id = -1;       /* rx: the event of the last dom_more hook */
static long parks, slices, served, polls;
static double poll_last, poll_gap;
static uint32_t poll_hid;           /* pollnext: a decode pending during the next command */
static char *poll_json;
static int poll_r, poll_done;

static void lg(const char *fmt, ...) {
  va_list a;
  va_start(a, fmt);
  vprintf(fmt, a);
  va_end(a);
  fflush(stdout);
}
static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static uint32_t fnv(const uint8_t *p, size_t n) { uint32_t h = 2166136261u; while (n--) { h ^= *p++; h *= 16777619u; } return h; }

/* ---- the host calls (WASM imports in RX_REF, hooks otherwise) ---- */
static void c_patch(const uint8_t *p, size_t n) { lg("patch %zu %08x\n", n, fnv(p, n)); }
static int vframe_wanted;             /* GUI-R4f: the player's animator draws (fmn_rx_frame) after a call that asked for a frame */
static void c_step(int bits) { lg("step %d\n", bits); vframe_wanted = 1; }
static void c_title(const char *p, size_t n) { lg("title %.*s\n", (int)n, p); }
static void c_listen(int target, const char *name, size_t n, int32_t token) {
  if (nlisten < 32) { snprintf(listens[nlisten].name, 32, "%.*s", (int)n, name); listens[nlisten++].token = token; }
  lg("listen %d %.*s %d\n", target, (int)n, name, (int)token);
}
static void c_unlisten(int32_t token) { lg("unlisten %d\n", (int)token); }
static void c_raf(int32_t token) { lg("raf %d\n", (int)token); }
static void c_raf_cancel(int32_t token) { lg("rafcancel %d\n", (int)token); }
static int dom_on, dom_n;                /* T1c-4: `dom on`: the calls that `loop` answers */
static struct { int32_t token; char req[64]; } dom_q[256];
static void c_call(const char *p, size_t n, int32_t token) {
  if (dom_on && dom_n < 256) {
    size_t i = 0;
    while (i < n && p[i] != '\t') i++;
    dom_q[dom_n].token = token;
    snprintf(dom_q[dom_n++].req, 64, "%.*s", i < n ? (int)(n - i - 1) : 0, p + (i < n ? i + 1 : n));
    return;
  }
  lg("domcall %.*s %d\n", (int)n, p, (int)token);
}
static void c_nav(int op, const char *u, size_t n) { lg("nav %d %.*s\n", op, (int)n, u); }
static void c_end(int32_t id) { lg("end %d\n", (int)id); }
/* GUI-R4f/R4g: the virtual player (vat, vecho): outputs carry the page's clock, echo subscribers queue a send-back */
static int vplay_on;
static int vev_mark;                  /* GUI-R4f2: the event's call: "@T event" after its result (the listener returns) */
static double vnow;
static int echo_out = -1, echo_in = -1;
static char echo_pre[64], echo_on[64], echo_to[64];   /* resolved at the first output (fmn_rx_ports is fixed at the start) */
static char *echo_q[256];
static int echo_n;
static int x_port_hook_stop(void);
static void x_port_after_out(void);
static void result(const char *what, double r);
static const char *port_name(int id);
static int port_id(const char *name);
static void c_port(int port, const char *j, size_t n, const char *atts) {
  if (!vplay_on) { lg("port %d %.*s%s\n", port, (int)n, j, atts); return; }
  lg("@%g port %s %.*s%s\n", vnow, port_name(port), (int)n, j, atts);
  if (echo_on[0] != 0 && echo_out < 0) { echo_out = port_id(echo_on); echo_in = port_id(echo_to); }
  if (port == echo_out && n >= 2 && j[0] == '"' && echo_n < 256) {   /* the page's subscriber sends prefix + value back at once */
    char *e = (char *)malloc(n + strlen(echo_pre) + 1);
    if (e == NULL) abort();
    sprintf(e, "\"%s%.*s", echo_pre, (int)(n - 1), j + 1);
    echo_q[echo_n++] = e;
    (void)x_port_hook_stop();
  } else x_port_after_out();      /* GUI-R4f2: the host yields after every output */
}
static void c_host_start(const char *k, size_t kn, const char *r, size_t rn, int32_t t) { lg("hoststart %.*s %.*s %d\n", (int)kn, k, (int)rn, r, (int)t); }
static void c_host_cancel(int32_t t) { lg("hostcancel %d\n", (int)t); }

#ifdef RX_REF
void fmn_host_dom_patch(const uint8_t *p, size_t n) { c_patch(p, n); }
void fmn_host_dom_step(int bits) { c_step(bits); }
void fmn_host_dom_title(const char *p, size_t n) { c_title(p, n); }
void fmn_host_dom_listen(int target, const char *name, size_t n, int32_t token) { c_listen(target, name, n, token); }
void fmn_host_dom_unlisten(int32_t token) { c_unlisten(token); }
void fmn_host_dom_raf(int32_t token) { c_raf(token); }
void fmn_host_dom_raf_cancel(int32_t token) { c_raf_cancel(token); }
void fmn_host_dom_call(const char *p, size_t n, int32_t token) { c_call(p, n, token); }
void fmn_host_nav(int op, const char *u, size_t n) { c_nav(op, u, n); }
void fmn_host_dom_end(int32_t id) { c_end(id); }
int32_t fmn_host_nav_href(char *buf, size_t cap) { size_t n = strlen(href); if (n <= cap) memcpy(buf, href, n); return (int32_t)n; }
int32_t fmn_host_dom_more(int32_t id, const char *miss, size_t n, char **out) {
  size_t k;
  fprintf(stderr, "rx: more %d %.*s\n", (int)id, (int)n, miss);
  if (id != more_id || more_json == NULL) return -1;
  k = strlen(more_json);
  *out = (char *)malloc(k);
  memcpy(*out, more_json, k);
  free(more_json); more_json = NULL;
  return (int32_t)k;
}
void fmn_host_port_out(int port, const char *p, size_t n, const uint32_t *att, size_t natt) {
  char b[4096] = "";
  size_t i;
  for (i = 0; i < natt && strlen(b) < 4000; i++) snprintf(b + strlen(b), sizeof b - strlen(b), " [%u:%u]", att[3 * i], att[3 * i + 2]);
  c_port(port, p, n, b);
}
void fmn_host_start(const char *k, size_t kn, const char *r, size_t rn, int32_t t) { c_host_start(k, kn, r, rn, t); }
void fmn_host_cancel(int32_t t) { c_host_cancel(t); }
int fmn_host_zone(int32_t *offset, char *buf, int cap) { (void)buf; (void)cap; *offset = 0; return 3; }
#define X_TICK fmn_wasm_tick
#define X_FRAME fmn_wasm_frame
#define X_DECODE fmn_wasm_event_decode
#define X_MISSES fmn_wasm_event_misses
#define X_SEND_EV fmn_wasm_event_send
#define X_GLOBAL fmn_wasm_global_event
#define X_RAF fmn_wasm_raf
#define X_REQ fmn_wasm_url_request
#define X_COMPLETE fmn_wasm_complete
#define X_PORTS fmn_wasm_ports
#define X_ERROR fmn_wasm_error
static double x_start(const char *f, size_t n, int given, const char *h) { snprintf(href, sizeof href, "%s", h); return fmn_wasm_start(f, n, given); }
static double x_send(int port, const char *j, size_t n) { return fmn_wasm_send(port, j, n, NULL, 0); }
static double x_url(const char *h) { snprintf(href, sizeof href, "%s", h); return fmn_wasm_url_change(); }
static int x_stop(void) { fmn_wasm_yield_drop(); return fmn_wasm_stop(); }
static double settle(double r) { while (r == -3) { slices++; r = fmn_wasm_continue(); } return r; }
#else
static void h_patch(void *h, const uint8_t *p, size_t n) { (void)h; c_patch(p, n); }
static void h_step(void *h, int bits) { (void)h; c_step(bits); }
static void h_title(void *h, const char *p, size_t n) { (void)h; c_title(p, n); }
static void h_listen(void *h, int target, const char *name, size_t n, int32_t token) { (void)h; c_listen(target, name, n, token); }
static void h_unlisten(void *h, int32_t token) { (void)h; c_unlisten(token); }
static void h_more(void *h, int32_t id, const char *miss, size_t n) {
  (void)h;
  fprintf(stderr, "rx: more %d %.*s\n", (int)id, (int)n, miss);
  asked_id = id;
}
static void h_end(void *h, int32_t id) { (void)h; c_end(id); }
static void h_raf(void *h, int32_t token) { (void)h; c_raf(token); }
static void h_raf_cancel(void *h, int32_t token) { (void)h; c_raf_cancel(token); }
static void h_call(void *h, const char *p, size_t n, int32_t token) { (void)h; c_call(p, n, token); }
static void h_nav(void *h, int op, const char *u, size_t n) { (void)h; c_nav(op, u, n); }
static void h_port(void *h, int port, const char *j, size_t n, const fmn_rx_vec *att, size_t natt) {
  static char b[65536];
  size_t i, k, m = 0;
  (void)h;
  b[0] = 0;
  for (i = 0; i < natt; i++) {                 /* the values at their natural width (fmn_host.h, fmn_rx_vec) */
    const unsigned char *d = (const unsigned char *)att[i].data;
    m += (size_t)snprintf(b + m, sizeof b - m, " [%u:%u:", att[i].elem, att[i].len);
    for (k = 0; k < att[i].len && m < sizeof b - 64; k++) {
      const char *sep = k ? "," : "";
      switch (att[i].elem) {
      case 0: m += (size_t)snprintf(b + m, sizeof b - m, "%s%d", sep, ((const int8_t *)d)[k]); break;
      case 1: m += (size_t)snprintf(b + m, sizeof b - m, "%s%d", sep, ((const int16_t *)d)[k]); break;
      case 2: m += (size_t)snprintf(b + m, sizeof b - m, "%s%ld", sep, (long)((const int32_t *)d)[k]); break;
      case 3: m += (size_t)snprintf(b + m, sizeof b - m, "%s%lld", sep, (long long)((const int64_t *)d)[k]); break;
      case 4: m += (size_t)snprintf(b + m, sizeof b - m, "%s%u", sep, ((const uint8_t *)d)[k]); break;
      case 5: m += (size_t)snprintf(b + m, sizeof b - m, "%s%u", sep, ((const uint16_t *)d)[k]); break;
      case 6: m += (size_t)snprintf(b + m, sizeof b - m, "%s%lu", sep, (unsigned long)((const uint32_t *)d)[k]); break;
      case 7: m += (size_t)snprintf(b + m, sizeof b - m, "%s%llu", sep, (unsigned long long)((const uint64_t *)d)[k]); break;
      case 8: m += (size_t)snprintf(b + m, sizeof b - m, "%s%.9g", sep, (double)((const float *)d)[k]); break;
      default: m += (size_t)snprintf(b + m, sizeof b - m, "%s%.17g", sep, ((const double *)d)[k]); break;
      }
    }
    m += (size_t)snprintf(b + m, sizeof b - m, "]");
  }
  c_port(port, j, n, b);
}
/* vsend's attachments: "ELEM:V,V,..." parts after the JSON, separated by " | " */
static double vsend(int port, char *rest) {
  fmn_rx_vec att[16];
  void *bufs[16];
  size_t na = 0, i;
  double r;
  char *bar = strstr(rest, " | "), *p;
  if (bar != NULL) *bar = 0;
  while (bar != NULL && na < 16) {
    unsigned elem;
    size_t cap = 16, len = 0, w;
    unsigned char *d;
    p = bar + 3;
    bar = strstr(p, " | ");
    if (bar != NULL) *bar = 0;
    elem = (unsigned)strtoul(p, &p, 10);
    w = FMN_RX_VEC_SIZE(elem);
    d = (unsigned char *)malloc(cap * w);
    if (*p == ':') p++;
    while (*p != 0) {
      char *e;
      if (len == cap) { cap *= 2; d = (unsigned char *)realloc(d, cap * w); }
      switch (elem) {
      case 0: { int8_t v = (int8_t)strtoll(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 1: { int16_t v = (int16_t)strtoll(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 2: { int32_t v = (int32_t)strtoll(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 3: { int64_t v = (int64_t)strtoll(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 4: { uint8_t v = (uint8_t)strtoull(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 5: { uint16_t v = (uint16_t)strtoull(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 6: { uint32_t v = (uint32_t)strtoull(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 7: { uint64_t v = (uint64_t)strtoull(p, &e, 10); memcpy(d + len * w, &v, w); break; }
      case 8: { float v = (float)strtod(p, &e); memcpy(d + len * w, &v, w); break; }
      default: { double v = strtod(p, &e); memcpy(d + len * w, &v, w); break; }
      }
      len++;
      p = e;
      if (*p == ',') p++;
      else break;
    }
    att[na].elem = elem; att[na].len = (uint32_t)len; att[na].data = d; bufs[na++] = d;
  }
  r = fmn_rx_send(port, rest, strlen(rest), att, na);
  for (i = 0; i < na; i++) free(bufs[i]);
  return r;
}
static void h_host_start(void *h, const char *k, size_t kn, const char *r, size_t rn, int32_t t) { (void)h; c_host_start(k, kn, r, rn, t); }
static void h_host_cancel(void *h, int32_t t) { (void)h; c_host_cancel(t); }
/* GUI-R4e: the watches (fmn_post's wake fd is id 0; a shim's fmn_ffi_watch), polled by the `loop` command */
static struct { int fd, events; int32_t id; } watches[16];
static int nwatch;
static void h_watch(void *h, int fd, int ev, int32_t id) {
  (void)h;
  if (id != 0) fprintf(stderr, "rx: watch fd %d events %d id %d\n", fd, ev, (int)id);
  if (nwatch < 16) { watches[nwatch].fd = fd; watches[nwatch].events = ev; watches[nwatch++].id = id; }
}
static void h_unwatch(void *h, int32_t id) {
  int i;
  (void)h;
  if (id != 0) fprintf(stderr, "rx: unwatch %d\n", (int)id);
  for (i = 0; i < nwatch; i++) if (watches[i].id == id) { watches[i] = watches[--nwatch]; break; }
}
static int hold_mode;                          /* GUI-R4e: `loop hold`: no tick while fmn_rx_holds() > 0 (FMN_TIME) */
static double call_t0, maxcall;                /* GUI-R4e: the longest wall time of one call that runs the program */
static void call_time(void) { double d = now_ms() - call_t0; if (d > maxcall) maxcall = d; }
static int in_call;
static void h_poll(void *h) {                  /* rev 523 item 5: a decode the page waits for, served between two steps */
  double t = now_ms();
  (void)h;
  if (polls++ > 0 && t - poll_last > poll_gap) poll_gap = t - poll_last;
  poll_last = t;
  if (poll_json != NULL && !poll_done && in_call) {
    poll_r = fmn_rx_event_decode(poll_hid, poll_json, strlen(poll_json));
    poll_done = 1;
    served++;
  }
}
static fmn_rx_hooks hooks = { NULL, h_patch, h_step, h_title, h_listen, h_unlisten, h_more, h_end, h_raf, h_raf_cancel, h_call, h_nav,
                              h_port, h_host_start, h_host_cancel, NULL, h_watch, h_unwatch, h_poll, NULL, NULL, NULL, NULL, NULL, NULL };
#define X_TICK fmn_rx_tick
#define X_FRAME fmn_rx_frame
#define X_DECODE fmn_rx_event_decode
#define X_MISSES fmn_rx_event_misses
#define X_SEND_EV fmn_rx_event_send
#define X_GLOBAL fmn_rx_global_event
#define X_RAF fmn_rx_raf
#define X_REQ fmn_rx_url_request
#define X_COMPLETE fmn_rx_complete
#define X_PORTS fmn_rx_ports
#define X_ERROR fmn_rx_error
static double x_start(const char *f, size_t n, int given, const char *h) { return fmn_rx_start(&hooks, f, n, given, h, strlen(h)); }
static double x_send(int port, const char *j, size_t n) { return fmn_rx_send(port, j, n, NULL, 0); }
static double x_url(const char *h) { return fmn_rx_url_change(h, strlen(h)); }
static int x_stop(void) { return fmn_rx_stop(); }
static int threads(void) {
  static int base = -1;
  int n = 0;
  struct dirent *e;
  DIR *d = opendir("/proc/self/task");
  if (d == NULL) return -1;
  while ((e = readdir(d)) != NULL) n += e->d_name[0] != '.';
  closedir(d);
  if (base < 0) base = n;
  return n - base;
}
static int slicepoll;                          /* T1c-4: `slicepoll on`: as the GUI host's main loop, the watched fds go before the next slice */
static double settle(double r) {
  for (;;) {
    if (r == -3) {
      slices++;
#ifndef RX_REF
      if (slicepoll && fmn_rx_ready(99999, 1) != -3) lg("ignored id: the answer is not -3\n");   /* T1c-4 review N2: no such watch */
      if (slicepoll && nwatch > 0) {           /* watch 0, the wake fd: the workers' items are let in while work is queued */
        struct pollfd w;
        w.fd = watches[0].fd; w.events = POLLIN; w.revents = 0;
        if (poll(&w, 1, 0) > 0) { r = fmn_rx_ready(watches[0].id, w.revents); if (r != -3) continue; }
      }
#endif
      r = fmn_rx_continue();
    }
    else if (r == -4) {                        /* the host's answer to dom_more: the scripted snapshot once, then nothing new */
      int32_t id = asked_id;
      parks++;
      if (id == more_id && more_json != NULL) { char *j = more_json; more_json = NULL; r = fmn_rx_dom_more(id, j, strlen(j)); free(j); }
      else r = fmn_rx_dom_more(id, NULL, 0);
    } else return r;
  }
}
#endif

/* a call of a command, with the pending decode of pollnext (rx: served inside by decode_poll; reference: after it, as the WASM shim
   holds the event until the queued work has ended) and its send */
#ifndef RX_REF
static long budget_at;
static int budget_on;
static double delays[64];
static size_t ndelays;
static void print_delays(void) {
  size_t i;
  fprintf(stderr, "rx: delays");
  for (i = 0; i < ndelays; i++) fprintf(stderr, "%s%g", i ? "," : " ", delays[i]);
  fprintf(stderr, "\n");
}
#endif
#ifndef RX_REF
/* GUI-R4f/R4g: the GUI host's handling of a result (gui-host src/rx.c settle) on the page's virtual clock: -3 the idle continuation,
   after the queued send-backs of echo subscribers (fmn_rx_send with the page's budget 4, as a firmianaChannel.call item); a delay d
   is the page's setTimeout(d) (node's rule: below 1 ms is 1 ms), whose callback ticks at vnow + d */
static double vtarget = -1;
static int echo_stop;
static long vtimer_zero;               /* results 0 (a timer due at the clock) */
#if defined(__GNUC__)
#pragma weak fmn_rx_out_yield                  /* a runtime before R4g (old binaries, for comparisons) */
#endif
static int x_port_hook_stop(void) { if (echo_stop && fmn_rx_out_yield != NULL) fmn_rx_out_yield(); return echo_stop; }
static void x_port_after_out(void) { if (echo_stop == 2) (void)x_port_hook_stop(); }
static double vsettle(double r) {
  static int tr = -1;
  if (tr < 0) tr = getenv("VPLAY_TRACE") != NULL;
  if (vev_mark) { vev_mark = 0; lg("@%g event\n", vnow); }   /* before the continuation (-3) and the echoes: the page's sync call */
  for (;;) {
    if (tr) lg("v@%g r=%g nest %d\n", vnow, r, (int)echo_n);
    if (r == -2) { result("call", r); return r; }
    if (echo_n > 0) {
      char *e = echo_q[0];
      memmove(echo_q, echo_q + 1, (size_t)--echo_n * sizeof *echo_q);
      fmn_rx_budget(4);
      call_t0 = now_ms(); r = fmn_rx_send(echo_in, e, strlen(e), NULL, 0); call_time();
      free(e);
      continue;
    }
    if (r == -3) { slices++; call_t0 = now_ms(); r = fmn_rx_continue(); call_time(); continue; }
    if (vframe_wanted) {                       /* the page's animation frame: a call with the page's budget (R5b) */
      vframe_wanted = 0;
      fmn_rx_budget(4);
      call_t0 = now_ms(); r = fmn_rx_frame(); call_time();
      continue;
    }
    break;
  }
  if (r == 0) vtimer_zero++;
  /* the GUI host: a new target is the page's setTimeout(r) (at least 1 ms); the same target keeps the page's timer (R4f2: 0 after
     an event at T whose timer is due at T: the tick at T, after the event) */
  vtarget = r < 0 ? -1 : vnow + r == vtarget ? vtarget : vnow + (r < 1 ? 1 : (double)(long)r);
  return r;
}
#else
static int x_port_hook_stop(void) { return 0; }
static void x_port_after_out(void) { }
#endif
static double call_done(double r) {
#ifndef RX_REF
  in_call = 0;
  call_time();
  if (vplay_on) return vsettle(r);
#endif
  r = settle(r);
  {                                            /* a timer due now (0, as the WASM shim's setTimeout 0; under FMN_TIME any timer:
                                                  the programs use finite timer chains). R4d: the native result under FMN_TIME is the
                                                  virtual delay (the reference's 0), recorded for run.py ("rx: delays") */
    int guard = 0;
#ifdef RX_REF
    while (r == 0 && guard++ < 100000) r = settle(X_TICK());
#else
    while (r >= 0 && guard++ < 100000 && !(hold_mode && fmn_rx_holds() > 0)) {
      if (ndelays < sizeof delays / sizeof delays[0]) delays[ndelays++] = r;
      call_t0 = now_ms();
      r = settle(X_TICK());
      call_time();
    }
#endif
  }
  if (poll_json != NULL) {
#ifdef RX_REF
    poll_r = X_DECODE(poll_hid, poll_json, strlen(poll_json));
#else
    if (!poll_done) { poll_r = X_DECODE(poll_hid, poll_json, strlen(poll_json)); fprintf(stderr, "rx: pollnext not served in the call\n"); }
#endif
    lg("polled %u -> %d\n", poll_hid, poll_r);
    free(poll_json); poll_json = NULL; poll_done = 0;
    if (poll_r > 0) r = call_done(X_SEND_EV((uint32_t)poll_r >> 3, NULL, 0, (poll_r & 2) != 0));
  }
  return r;
}
#ifdef RX_REF
#define CALL(e) call_done(e)
#else
#define CALL(e) (in_call = 1, call_t0 = now_ms(), call_done(e))
#endif

static void result(const char *what, double r) {
  if (r == -2) lg("%s -> -2 %s\n", what, X_ERROR());
  else lg("%s -> %g\n", what, r);
}

static const char *port_name(int id) {   /* GUI-R4f: the name of port id in fmn_rx_ports' JSON */
  static char name[64];
  char key[32];
  const char *p = X_PORTS(), *q;
  size_t k = 0;
  snprintf(key, sizeof key, "[%d,\"", id);
  q = strstr(p, key);
  if (q == NULL) { snprintf(name, sizeof name, "%d", id); return name; }
  q += strlen(key);
  while (*q && *q != '"' && k < sizeof name - 1) name[k++] = *q++;
  name[k] = 0;
  return name;
}
static int port_id(const char *name) {
  const char *p = X_PORTS(), *q;
  char key[80];
  snprintf(key, sizeof key, ",\"%s\",", name);
  q = strstr(p, key);
  if (q == NULL) return -1;
  while (q > p && q[-1] >= '0' && q[-1] <= '9') q--;
  return atoi(q);
}

int main(int argc, char **argv) {
  FILE *f;
  char line[65536];
#ifndef RX_REF
  if (argc == 7 && strcmp(argv[1], "pack") == 0) {   /* GUI-R4e: linked as a stub libfmngui.a, `APP pack PAGE -o OUT --id ID` */
    FILE *in = fopen("/proc/self/exe", "rb"), *out = fopen(argv[4], "wb");
    size_t k;
    if (in == NULL || out == NULL) return 74;
    while ((k = fread(line, 1, sizeof line, in)) > 0) fwrite(line, 1, k, out);
    fclose(in);
    return fclose(out) == 0 && chmod(argv[4], 0755) == 0 ? 0 : 74;
  }
#endif
  if (argc < 2 || (f = fopen(argv[1], "r")) == NULL) { fprintf(stderr, "usage: driver SCRIPT\n"); return 2; }
  while (fgets(line, sizeof line, f) != NULL) {
    char cmd[32] = "", *rest;
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
    if (n == 0 || line[0] == '#') continue;
    sscanf(line, "%31s", cmd);
    rest = line + strlen(cmd);
    while (*rest == ' ') rest++;
    if (strcmp(cmd, "start") == 0) {
      int given; char flags[4096], h[4096];
      if (sscanf(rest, "%d %4095s %4095s", &given, flags, h) != 3) return 2;
      nlisten = 0;                             /* R4c: a start after a stop is a fresh page: the listeners are the new run's */
      result("start", CALL(x_start(flags, strlen(flags), given, h)));
    } else if (strcmp(cmd, "frame") == 0) result("frame", CALL(X_FRAME()));
    else if (strcmp(cmd, "run") == 0) {
      int k, i;
      double r = 0;
      k = atoi(rest);
      for (i = 0; i < k && r >= 0; i++) { r = CALL(X_TICK()); result("tick", r); }
    } else if (strcmp(cmd, "ev") == 0) {
      unsigned hid; int r; char *j = strchr(rest, ' ');
      if (j == NULL) return 2;
      hid = (unsigned)atoi(rest); j++;
      r = X_DECODE(hid, j, strlen(j));
      lg("decode %u -> %d\n", hid, r);
      if (r == -1) lg("misses %s\n", X_MISSES());
#ifndef RX_REF
      if (vplay_on && r <= 0) lg("@%g event\n", vnow);   /* GUI-R4f2: the listener returns (drive.mjs's "event" record) */
      vev_mark = vplay_on && r > 0;
#endif
      if (r > 0) result("send", CALL(X_SEND_EV((uint32_t)r >> 3, NULL, 0, (r & 2) != 0)));
    } else if (strcmp(cmd, "pollnext") == 0) {
      char *j = strchr(rest, ' ');
      if (j == NULL) return 2;
      poll_hid = (uint32_t)atoi(rest); poll_json = strdup(j + 1); poll_done = 0;
    } else if (strcmp(cmd, "send") == 0) {
      char name[64]; char *j = strchr(rest, ' ');
      if (j == NULL || sscanf(rest, "%63s", name) != 1) return 2;
      j++;
      result("portsend", CALL(x_send(port_id(name), j, strlen(j))));
#ifndef RX_REF
    } else if (strcmp(cmd, "globhold") == 0) {
      char name[32]; int id, i; int32_t tok = 0; char *j = rest;
      if (sscanf(rest, "%31s %d", name, &id) != 2) return 2;
      j = strchr(j, ' ') + 1; j = strchr(j, ' ') + 1;
      for (i = nlisten - 1; i >= 0; i--) if (strcmp(listens[i].name, name) == 0) { tok = listens[i].token; break; }
      result("globhold", fmn_rx_global_event(tok, id, j, strlen(j)));
    } else if (strcmp(cmd, "bogus") == 0) {    /* GUI-U1: `bogus KIND A [B]`: fmn_rx_KIND with an id, ticket or token never issued; the
                                                  pointers are invalid (a read is an ASan report or a crash) and must not be read */
      char kind[16], a1[64]; long long b = 0; double r = 0; int k = 0;
      const uint32_t *bad_chains = (const uint32_t *)(uintptr_t)8;
      const fmn_rx_vec *bad_att = (const fmn_rx_vec *)(uintptr_t)16;
      const char *bad_p = (const char *)(uintptr_t)24;
      long long a;
      if (sscanf(rest, "%15s %63s %lld", kind, a1, &b) < 2) return 2;
      a = (a1[0] == '-' || (a1[0] >= '0' && a1[0] <= '9')) ? atoll(a1) : (long long)port_id(a1);
      if (strcmp(kind, "send") == 0) r = fmn_rx_send((int)a, bad_p, 4, bad_att, 3);
      else if (strcmp(kind, "check") == 0) r = fmn_rx_check((int)a, bad_p, 4);
      else if (strcmp(kind, "decode") == 0) k = fmn_rx_event_decode((uint32_t)a, bad_p, 4);
      else if (strcmp(kind, "evsend") == 0) r = fmn_rx_event_send((uint32_t)a, bad_chains, 3, 1);
      else if (strcmp(kind, "drop") == 0) fmn_rx_event_drop((uint32_t)a);
      else if (strcmp(kind, "rel") == 0) fmn_rx_event_release((uint32_t)a);
      else if (strcmp(kind, "glob") == 0) r = fmn_rx_global_event((int32_t)a, (int32_t)b, bad_p, 4);
      else if (strcmp(kind, "domdone") == 0) r = fmn_rx_dom_done((int32_t)a, 1, bad_p, 4);
      else if (strcmp(kind, "raf") == 0) r = fmn_rx_raf((int32_t)a, 1.0);
      else if (strcmp(kind, "cmp") == 0) r = fmn_rx_complete((int32_t)a, 1, bad_p, 4);
      else if (strcmp(kind, "hd") == 0) r = fmn_rx_http_done((int32_t)a, bad_p, 4);
      else if (strcmp(kind, "hp") == 0) r = fmn_rx_http_progress((int32_t)a, bad_p, 4);
      else if (strcmp(kind, "fd") == 0) r = fmn_rx_file_done((int32_t)a, bad_p, 4);
      else if (strcmp(kind, "more") == 0) r = fmn_rx_dom_more((int32_t)a, bad_p, 4);
      else if (strcmp(kind, "ready") == 0) r = fmn_rx_ready((int32_t)a, 1);
      else return 2;
      fprintf(stderr, "bogus %s %s -> %g %d error %d\n", kind, a1, r, k, fmn_rx_error_code());
      continue;
    } else if (strcmp(cmd, "vsend") == 0) {
      char name[64]; char *j = strchr(rest, ' ');
      if (j == NULL || sscanf(rest, "%63s", name) != 1) return 2;
      result("vsend", CALL(vsend(port_id(name), j + 1)));
#endif
    } else if (strcmp(cmd, "glob") == 0) {
      char name[32]; int id, i; int32_t tok = 0; char *j = rest, *bar;
      if (sscanf(rest, "%31s %d", name, &id) != 2) return 2;
      j = strchr(j, ' ') + 1; j = strchr(j, ' ') + 1;
      bar = strstr(j, " || ");
      if (bar != NULL) { *bar = 0; free(more_json); more_json = strdup(bar + 4); more_id = id; }
      for (i = nlisten - 1; i >= 0; i--) if (strcmp(listens[i].name, name) == 0) { tok = listens[i].token; break; }
      result("glob", CALL(X_GLOBAL(tok, id, j, strlen(j))));
    } else if (strcmp(cmd, "url") == 0) result("url", CALL(x_url(rest)));
    else if (strcmp(cmd, "req") == 0) result("req", CALL(X_REQ(rest, strlen(rest))));
    else if (strcmp(cmd, "raf") == 0) {
      int tok; double t;
      if (sscanf(rest, "%d %lf", &tok, &t) != 2) return 2;
      result("raf", CALL(X_RAF(tok, t)));
    } else if (strcmp(cmd, "cmp") == 0) {     /* GUI-R3a */
      int tok, ok, at = 0;
      if (sscanf(rest, "%d %d%n", &tok, &ok, &at) != 2) return 2;
      rest += at;
      if (*rest == ' ') rest++;
      result("cmp", CALL(X_COMPLETE(tok, ok, rest, strlen(rest))));
    } else if (strcmp(cmd, "stop") == 0) lg("stop -> %d\n", x_stop());
#ifndef RX_REF
    else if (strcmp(cmd, "vplay") == 0) { vplay_on = 1; continue; }   /* GUI-R4f: the virtual player from now on */
    else if (strcmp(cmd, "vecho") == 0) {      /* GUI-R4g: vecho OUT IN PREFIX [stop|stopall] (stopall: after every output, as the GUI host) */
      char o[64], i[64], st[16] = "";
      if (sscanf(rest, "%63s %63s %63s %15s", o, i, echo_pre, st) < 3) return 2;
      snprintf(echo_on, sizeof echo_on, "%s", o); snprintf(echo_to, sizeof echo_to, "%s", i); echo_stop = strcmp(st, "stop") == 0 ? 1 : strcmp(st, "stopall") == 0 ? 2 : 0;
      { char *u; for (u = echo_pre; *u; u++) if (*u == '_') *u = ' '; }   /* '_' in PREFIX is a space */
      continue;
    } else if (strcmp(cmd, "vat") == 0 || strcmp(cmd, "vto") == 0) {   /* GUI-R4f: the page's timers up to T, then the clock at T;
                                                   GUI-R4f2 vto: those before T (the page's events and sends at T come first, as
                                                   their setTimeout was set before the program's) */
      double t = atof(rest), r; int to = cmd[1] == 't';
      while (vtarget >= 0 && (to ? vtarget < t : vtarget <= t)) {
        vnow = vtarget; vtarget = -1;
        fmn_rx_set_now(vnow);
        r = CALL(fmn_rx_tick());
        if (r == -2) break;
      }
      vnow = t;
      fmn_rx_set_now(vnow);
      continue;
    } else if (strcmp(cmd, "answer") == 0) result("answer", CALL(fmn_rx_dom_more(asked_id, rest, strlen(rest))));
    else if (strcmp(cmd, "nap") == 0) { struct timespec t; t.tv_sec = 0; t.tv_nsec = atol(rest) * 1000000L; nanosleep(&t, NULL); continue; }
    else if (strcmp(cmd, "threads") == 0) { lg("threads %d\n", threads()); continue; }
    else if (strcmp(cmd, "dom") == 0) { dom_on = 1; continue; }
    else if (strcmp(cmd, "slicepoll") == 0) { slicepoll = 1; continue; }
    else if (strcmp(cmd, "hold") == 0) { hold_mode = strcmp(rest, "on") == 0; continue; }   /* GUI-R4e: fmn_rx_holds() kept from now on */
    else if (strcmp(cmd, "loop") == 0) {       /* GUI-R4e: `loop hold|greedy MS`: the host's main loop for at most MS ms real time */
      char mode[16]; double ms, end, r = 0;
      if (sscanf(rest, "%15s %lf", mode, &ms) != 2) return 2;
      int keep = hold_mode;
      hold_mode = keep || strcmp(mode, "hold") == 0;
      end = now_ms() + ms;
      lg("holds %d\n", fmn_rx_holds());
      for (;;) {
        struct pollfd pf[16];
        int i, n, wait, left = (int)(end - now_ms());
        if (left <= 0) { lg("loop: out of time\n"); break; }
        if (r >= 0 && !(hold_mode && fmn_rx_holds() > 0)) r = CALL(fmn_rx_tick());   /* a timer left by an earlier call */
        if (dom_n > 0) {                       /* T1c-4: `dom on` */
          int32_t tok = dom_q[0].token; char req[64];
          memcpy(req, dom_q[0].req, sizeof req);
          memmove(dom_q, dom_q + 1, (size_t)--dom_n * sizeof dom_q[0]);
          r = CALL(fmn_rx_dom_done(tok, 0, req, strlen(req)));
          if (r == -2) { result("dom", r); break; }
          continue;
        }
        if (fmn_rx_holds() == 0 && nwatch <= 1 && r == -1) {         /* only the wake fd: nothing outside the program is pending */
          struct pollfd w;                     /* T1c-4: but a worker may have posted before it went idle */
          if (nwatch == 0) break;
          w.fd = watches[0].fd; w.events = POLLIN; w.revents = 0;
          if (fmn_rx_holds() == 0 && poll(&w, 1, 0) <= 0) break;
        }
        for (i = 0; i < nwatch; i++) { pf[i].fd = watches[i].fd; pf[i].events = (short)watches[i].events; pf[i].revents = 0; }
        n = nwatch;
        wait = left;                           /* as a host does: until the program's next timer, whose tick is at the top of the loop */
        if (r >= 0 && r < left && !(hold_mode && fmn_rx_holds() > 0)) wait = (int)r + 1;
        if (poll(pf, (nfds_t)n, wait) <= 0) continue;
        for (i = 0; i < n; i++)
          if (pf[i].revents != 0) { r = CALL(fmn_rx_ready(watches[i].id, pf[i].revents)); if (r == -2) { result("ready", r); break; } }
      }
      hold_mode = keep;
      lg("loop end, holds %d\n", fmn_rx_holds());
    } else if (strcmp(cmd, "budget") == 0) {     /* R5b: fmn_rx_budget for the next command; its slices go to stderr */
      fmn_rx_budget(atof(rest));
      budget_at = slices; budget_on = 1;
      continue;
    }
#endif
    else { fprintf(stderr, "unknown command %s\n", cmd); return 2; }
#ifndef RX_REF
    if (budget_on) { fprintf(stderr, "rx: budget slices %ld\n", slices - budget_at); budget_on = 0; }
#endif
  }
  fprintf(stderr, "rx: parks %ld slices %ld served %ld polls %ld maxgap_us %.0f\n", parks, slices, served, polls, poll_gap * 1000);
#ifndef RX_REF
  print_delays();
  fprintf(stderr, "rx: maxcall_ms %.1f\n", maxcall);
  if (vplay_on) fprintf(stderr, "rx: zero delays %ld\n", vtimer_zero);
#endif
  return 0;
}
