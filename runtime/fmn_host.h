/* fmn_host.h -- R4a: a Firmiana browser program as a native C reactor inside a host (the GUI host's B5, gui-host
 * docs/GUI-D-DESIGN.md section 1). The program is the WASM reactor's unit compiled natively (runtime/fmn_host_pre.h before it,
 * runtime/fmn_host_rx.c after it): the same generated C text, its WASM exports as the fmn_rx_* functions below and its WASM imports as
 * the hooks of fmn_rx_hooks. No GLib, no threads of its own (C99; POSIX for the fd watches).
 *
 * Rules
 *   - Every call and every hook runs on one thread, the program thread. Strings are UTF-8 with lengths; pointers passed either way are
 *     borrowed for the call only (copy what is kept).
 *   - Hooks never call fmn_rx_* (the host queues the work for after the call), with two exceptions: inside decode_poll the host may
 *     call fmn_rx_event_decode and fmn_rx_event_misses (pure: they never step the program); inside port_out, fmn_rx_out_yield (R4g).
 *   - Results of the calls that run the program (double): >= 0 the delay in ms until the next timer (call fmn_rx_tick then; under
 *     FMN_TIME the virtual delay, the earliest deadline - the clock of fmn_rx_set_now, R4d; R4f: as Elm fires every
 *     timer due at an instant at that instant, the timers already due at the clock run inside fmn_rx_tick and fmn_rx_continue, so
 *     their result is never a due timer: no 0 to answer with a setTimeout(0) of 1 virtual ms; R4f2: any other call (an event, a
 *     send) leaves them for after it, as Elm runs them after the listener: its 0 is a tick at the same instant), -1 no timer, -2 failure (fmn_rx_error_code, fmn_rx_error; the program is dead), -3 the 8 ms slice
 *     was spent with work queued (call fmn_rx_continue when idle), -4 a Browser.Events decoder waits for a larger snapshot: the
 *     dom_more hook was called; answer with fmn_rx_dom_more and HOLD every other call that runs the program until a result other
 *     than -4 (allowed meanwhile: fmn_rx_dom_more, the event decode, misses, drop and release, the read-only calls, fmn_rx_stop;
 *     anything else fails with -2). After -3 the host may still call in (Elm's order is kept by the runtime, which then finishes the
 *     queued work first); holding such calls until the work ends keeps the page responsive, as the WASM shim does.
 *   - Budget (R5b): fmn_rx_budget(ms) gives the next call that runs the program a slice of ms instead of 8 ms; past it the call
 *     returns -3 as usual. The GUI host runs an event's update inside the page's synchronous request with fmn_rx_budget(4) (the
 *     reply format: runtime/fmn_transport_ipc.js).
 *   - Time: the program's own clocks (monotonic for timers, real time for Time.now); under FMN_TIME the host's player sets the
 *     virtual clock with fmn_rx_set_now, and while fmn_rx_holds() > 0 (GUI-R4e) waits for watch 0 before it ticks.
 *   - Ids (GUI-U1): an id, ticket or token the program never issued, or already released, or out of range (a port of send and
 *     check, a handler of event_decode, an event id of event_release, a ticket of event_send and event_drop, the token of
 *     global_event, dom_done, raf, complete, http_done, http_progress, file_done, the watch of ready, the event of dom_more) is
 *     ignored: the call does nothing else (also while parked, and in a program without that feature), returns what a call with
 *     nothing to do returns (event_decode 0, check 0) and never fails the program; FMN_STATS counts them ("rx: unknown ids N" at
 *     fmn_rx_stop). runtime/fmn_host_ids.c.
 *   - Watches (GUI-R4e): a program with C FFI sources or asynchronous extern tasks asks for watch 0 (fmn_post's wake fd) at
 *     fmn_rx_start, and its shims may watch fds of their own (fmn_ffi_watch of runtime/fmn_ffi.h): the watch and unwatch hooks, after
 *     the call that made them; answer each readiness with fmn_rx_ready(id, revents) on the program thread. No call ever blocks.
 *   - Watches on Windows (WIN-B, RW1): the hooks get an intptr_t handle and its kind instead of an fd. Only on Windows; the POSIX
 *     members and their ABI are as before.
 *       FMN_WATCH_SOCKET  a Winsock SOCKET. events and revents are WSAPoll's bits (winsock2.h: POLLIN 0x300, POLLOUT 0x10, POLLERR 1,
 *                         POLLHUP 2, POLLNVAL 4; not Linux's numbers), level triggered as poll(2): answer while the socket is ready.
 *                         WSAEventSelect keeps one association per socket and makes it non-blocking; two watches of one socket are
 *                         allowed (one for POLLIN, one for POLLOUT): select the union of their events.
 *       FMN_WATCH_HANDLE  a waitable HANDLE that stays signalled until the program changes it (a manual-reset event, a process, a
 *                         thread). events is POLLIN; while it is signalled answer fmn_rx_ready(id, POLLIN) once per turn of the loop.
 *                         The host only waits on it: it never sets, resets or closes it.
 *     unwatch gets the same handle and kind as watch did; the shim may have closed the handle already. There may be more than 64
 *     watches (one WaitForMultipleObjects takes 64 handles).
 *   - The order of the hooks: the unwatches of one call come before its watches. So when a shim closes a handle (or an fd) and the
 *     system gives its number to a new one, which is watched in the same call, the host drops the old watch first: handle them in order.
 *   - How fmn_post wakes the host (RW2), the same protocol on both systems: watch 0, made by fmn_rx_start in every program that can
 *     post. POSIX: the read end of a pipe. Windows: a FMN_WATCH_HANDLE, a manual-reset event of the program, the same one for the life
 *     of the process (also after a restart). fmn_post (any thread) signals it when the queue stops being empty; only
 *     fmn_rx_ready(0, POLLIN) on the program thread empties the queue and resets it, under the queue's lock, so no wakeup is lost. It
 *     stays signalled until then: leave it out of the wait while calls are held (-4), or the wait returns at once each time.
 *   - The location (R6): fmn_rx_start's href (FMN_LOCATION overrides it, for replays); pushUrl and replaceUrl change it natively
 *     (resolved as RFC 3986 references) before the nav hook; popstate comes back as fmn_rx_url_change(href).
 *   - Output: the program writes stdout and stderr itself (Debug.log); the out hook is reserved and never called.
 *   - Restart (R4c): after fmn_rx_stop has returned 0 (or 3, objects alive in a counted test build) fmn_rx_start starts a fresh
 *     instance in the same process, as a reloaded page: init runs again with the new flags and href, ids, tokens and tickets start
 *     over. Between the two the host drops everything of the old run (its listeners, animation frames, watches, the program's
 *     tickets and handler ids) and never answers an old token (fmn_rx_complete, fmn_rx_http_*, fmn_rx_file_done, fmn_rx_dom_more):
 *     the new run reuses the numbers. It gives the new page's root with fmn_rx_dom_root before fmn_rx_start, as on the first start;
 *     k may be NULL to keep the hooks. A stop refused (FMN_E_INVALID: from inside a call, or not started) changes nothing.
 *     Limit: in a build without FMN_STATS or FMN_DROP_ALL the old run's top-level constants are not freed (fmn_main's teardown
 *     drops them only in those builds), one set per restart. After a failed start (-2 from fmn_rx_start: the flags) fmn_rx_stop
 *     only resets (0); its constants stay allocated in every build.
 */
#ifndef FMN_HOST_H
#define FMN_HOST_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* the kinds of a watched handle on Windows (see Watches on Windows above) */
#ifdef _WIN32
#define FMN_WATCH_SOCKET 0
#define FMN_WATCH_HANDLE 1
#endif

/* a numeric Vector of a port value (W3). elem: the element kind, enum fmn_el of runtime/fmn_ports_api.h:
   0 Int8, 1 Int16, 2 Int32, 3 Int64, 4 Word8, 5 Word16, 6 Word32, 7 Word64, 8 Float32, 9 Float64 (Float);
   len: the element count; data: len elements at their natural width (1, 2, 4 or 8 bytes, host byte order). In the JSON text, the
   K-th attachment stands at its value's place: outgoing as the string "\udfffK", incoming as the integer literal
   18446744073709551615 - 10 K (runtime/fmn_wasm_vec.c) */
typedef struct { uint32_t elem, len; const void *data; } fmn_rx_vec;
#define FMN_RX_VEC_SIZE(elem) ((elem) == 0 || (elem) == 4 ? 1u : (elem) == 1 || (elem) == 5 ? 2u : (elem) == 2 || (elem) == 6 || (elem) == 8 ? 4u : 8u)

/* the WASM imports (module "firmiana") as function pointers; h is passed back to each. Members may be NULL only where noted. */
typedef struct fmn_rx_hooks {
  void *h;
  void (*dom_patch)(void *h, const uint8_t *p, size_t n);            /* a frame's patch buffer (DOM-b) */
  void (*dom_step)(void *h, int bits);
  void (*dom_title)(void *h, const char *p, size_t n);
  void (*dom_listen)(void *h, int target, const char *name, size_t n, int32_t token);   /* Browser.Events: 0 document, 1 window */
  void (*dom_unlisten)(void *h, int32_t token);
  void (*dom_more)(void *h, int32_t id, const char *miss, size_t n);  /* async: the misses of event id (JSON [[path..., key], ...]);
                                                                         the call returns -4; answer with fmn_rx_dom_more */
  void (*dom_end)(void *h, int32_t id);                               /* the program has done with global event id */
  void (*dom_raf)(void *h, int32_t token);
  void (*dom_raf_cancel)(void *h, int32_t token);
  void (*dom_call)(void *h, const char *p, size_t n, int32_t token);  /* Browser.Dom "op\trequest": fmn_rx_dom_done in the next frame */
  void (*nav)(void *h, int op, const char *url, size_t n);            /* 0 pushUrl, 1 replaceUrl, 2 go (url: the count), 3 load,
                                                                         4 reload, 5 reload skipping the cache */
  void (*port_out)(void *h, int port, const char *json, size_t n, const fmn_rx_vec *att, size_t natt);
  void (*host_start)(void *h, const char *kind, size_t kn, const char *req, size_t rn, int32_t token);   /* fmn_rx_complete */
  void (*host_cancel)(void *h, int32_t token);
  void (*out)(void *h, int fd, const char *p, size_t n);              /* reserved: never called (stdout is written directly) */
#ifdef _WIN32
  void (*watch)(void *h, intptr_t handle, int kind, int events, int32_t id);   /* kind: FMN_WATCH_*; fmn_rx_ready(id, revents) */
  void (*unwatch)(void *h, intptr_t handle, int kind, int32_t id);
#else
  void (*watch)(void *h, int fd, int events, int32_t id);             /* poll(2) events; answer with fmn_rx_ready(id, revents) */
  void (*unwatch)(void *h, int32_t id);
#endif
  /* ---- R4a additions (rev 523), after the members of gui-host's local copy ---- */
  void (*decode_poll)(void *h);       /* may be NULL. Called at the reactor's yield checks (between two steps of the program, at least
                                         once per step) during a call: a sync decode the page waits for may be served here with
                                         fmn_rx_event_decode / fmn_rx_event_misses; its fmn_rx_event_send is queued for after the call */
  void (*http_start)(void *h, const char *req, size_t n, int32_t token);       /* elm/http (fmn_wasm_http.js): fmn_rx_http_done */
  void (*file_hold)(void *h, int32_t file);                           /* elm/file (fmn_wasm_file.js): the page's File handles */
  void (*file_release)(void *h, int32_t file);
  void (*file_read)(void *h, int32_t op, int32_t file, int32_t token);                  /* fmn_rx_file_done */
  void (*file_select)(void *h, int32_t multiple, const char *accept, size_t n, int32_t token);   /* fmn_rx_file_done */
  void (*file_download)(void *h, const char *what, size_t wn, const char *p, size_t n);
} fmn_rx_hooks;

/* the bits of fmn_rx_event_decode's result r > 0 (DOM-c, FIX-r2c): the message waits under the ticket r >> 3 for
   fmn_rx_event_send(ticket, ...) or fmn_rx_event_drop(ticket); call event.stopPropagation() and event.preventDefault() as the bits
   say, and pass sync = stopPropagation (Elm's isSync) to fmn_rx_event_send */
#define FMN_RX_EV_MSG 1               /* always set when r > 0: a message waits */
#define FMN_RX_EV_STOP 2              /* stopPropagation */
#define FMN_RX_EV_PREVENT 4           /* preventDefault */
#define FMN_RX_EV_TICKET(r) ((uint32_t)(r) >> 3)   /* 1 .. 2^27 - 1, wrapping */

/* ---- start, time, fds ---- */
double fmn_rx_start(const fmn_rx_hooks *k, const char *flags, size_t n, int given, const char *href, size_t hn);
                                     /* k is copied; flags: JSON (given 0: none); href: the page's location.href (R6), NULL = default */
double fmn_rx_tick(void);            /* the timers that are due */
double fmn_rx_continue(void);        /* the next slice after -3; R4f: when the queued work ends, the timers already due at the clock
                                        run in the same call (a fresh slice; -3 again when it is cut), as Elm runs every timer due at
                                        one instant in that instant (fmn_rx_tick too) */
void   fmn_rx_budget(double ms);     /* R5b: the slice of the next call that runs the program (<= 0: the default 8 ms); under
                                        FMN_TIME the step count is scaled (4096 steps per 8 ms) */
double fmn_rx_ready(int32_t id, int revents);      /* a watched fd or handle is ready (id 0: fmn_post's wake) */
void   fmn_rx_set_now(double ms);    /* FMN_TIME only: the virtual clock, ms since the start (never moves back) */
int    fmn_rx_holds(void);           /* GUI-R4e: pending host thread completions (async extern task tokens); under FMN_TIME, while
                                        > 0, do not tick or set the clock: wait for watch 0 and call fmn_rx_ready(0, ...) first */
int    fmn_rx_stop(void);            /* ends the program (queued work and a parked decode dropped); 0, else an error code;
                                        R4c: then fmn_rx_start may start it again (see Restart above) */
int    fmn_rx_error_code(void);
const char *fmn_rx_error(void);

/* ---- ports and host bindings ---- */
const char *fmn_rx_ports(void);      /* [[id, "name", "in" | "out", desc], ...] after fmn_rx_start */
double fmn_rx_send(int port, const char *json, size_t n, const fmn_rx_vec *att, size_t natt);
double fmn_rx_check(int port, const char *json, size_t n);   /* a held send's value decoded and dropped: 0, or -2 with its error */
void   fmn_rx_out_yield(void);       /* GUI-R4g: only inside the port_out hook (else nothing): the call ends right after this port's
                                        delivery (-3 when work is left) and opens the nested window: every fmn_rx_send before the
                                        host's next other call runs as Elm's send from inside a port subscriber (the update at once,
                                        ahead of the queued work, which then waits for fmn_rx_continue). The host gives the page the
                                        port value, takes its subscriber's sends, then calls fmn_rx_continue. R4f2: no other timer runs
                                        in that call (a tick yields -3 when timers are still due: the continuation runs them), so
                                        yielding after an output nobody answers keeps Elm's order */
double fmn_rx_complete(int32_t token, int ok, const char *p, size_t n);   /* host_start's answer */
double fmn_rx_http_done(int32_t token, const char *p, size_t n);
double fmn_rx_http_progress(int32_t token, const char *p, size_t n);
double fmn_rx_file_done(int32_t token, const char *p, size_t n);

/* ---- the DOM ---- */
int    fmn_rx_dom_kind(void);        /* 0 sandbox or element, 1 document, 2 application; -1 not a browser program */
void   fmn_rx_dom_root(const uint8_t *p, size_t n);        /* before fmn_rx_start: the virtualized root (fmn_wasm_dom_root) */
int    fmn_rx_event_decode(uint32_t hid, const char *json, size_t n);   /* pure, never steps: -1 misses, 0 nothing to do, else bits */
const char *fmn_rx_event_misses(void);                     /* JSON text [[path..., key or null], ...] of the last decode ("[]") */
double fmn_rx_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync);
void   fmn_rx_event_drop(uint32_t ticket);
void   fmn_rx_event_release(uint32_t id);
double fmn_rx_global_event(int32_t token, int32_t id, const char *json, size_t n);
double fmn_rx_dom_more(int32_t id, const char *json, size_t n);   /* the grown snapshot of event id; NULL or n 0: nothing new */
double fmn_rx_dom_done(int32_t token, int ok, const char *p, size_t n);
double fmn_rx_raf(int32_t token, double time);
double fmn_rx_frame(void);
double fmn_rx_url_change(const char *href, size_t n);      /* popstate (R6): the new location.href */
double fmn_rx_url_request(const char *href, size_t n);     /* a link the page diverted */

#ifdef __cplusplus
}
#endif
#endif
