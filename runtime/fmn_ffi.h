/* fmn_ffi.h: the C FFI as a shim author sees it (Firmiana FFI-a1, docs/FFI-DESIGN.md FFI-D2 to FFI-D4).

   A shim is a C function whose prototype the compiler writes from the Firmiana type of an `extern`:

     Int, Int8 .. Int32, Word8 .. Word64   int64_t, int8_t .. int32_t, uint8_t .. uint64_t
     Float, Float32                        double, float
     Bool                                  int (argument 0 or 1; any non zero result is True)
     Char                                  uint32_t code point (a result that is not a scalar value becomes U+FFFD)
     String argument                       const char *p, size_t n: UTF-8, borrowed for the call, not NUL terminated
     String result                         fmn_str, built with fmn_ffi_string (it copies, invalid UTF-8 becomes U+FFFD)
     Vector T argument (T one of the above  const T *data, size_t len: borrowed for the call, read only (a view of the Vector
       numbers: Int .. Float32)              itself: G30 stores every kind at its natural width)
     Vector T result                       fmn_ffi_vec, built with fmn_ffi_vector_alloc(FMN_EL_<T>, n, &data): write the n
                                           elements of type T at data, then return it (each made vector is returned exactly once)
     Bytes argument (elm/bytes)            const uint8_t *data, size_t len: the bytes, borrowed for the call, read only (IO-d)
     Bytes result                          fmn_ffi_bytes_t, built with fmn_ffi_bytes(p, n) (it copies the n bytes)
     ( a, b ), ( a, b, c ) result          void return; out pointers T1 *o1, T2 *o2 (, T3 *o3) appended to the arguments, each set
                                           (a String or Vector out pointer must be set)
     Maybe a result                        int return: 0 = Just, with *o set through the out pointer T *o appended to the arguments;
                                           any other value = Nothing (*o is then not read; do not build a String or Vector for it)

   FFI-CHECK: `fmn make` compiles each C source with these prototypes, so a function with another signature is an error (docs/guide,
   7.8, has what is not checked).

   Maybe arguments, tuple arguments, nested tuples or Maybes, records, lists, custom types, functions, Json.Value and () are refused
   by the compiler.

   The shim must not keep or write argument data, must be pure (the result depends only on the arguments, no observable effect),
   and must terminate. An impossible state calls fmn_ffi_crash, which ends the program as Debug.todo does.

   FFI-e1 (FFI-D6): `extern task "sym" f : A -> Task E V` binds a synchronous shim that may have effects; it is called when the task
   runs, once per run, inside a step of the scheduler:

     int sym(<arguments as above>, V *ok, E *err);     0 = succeed with *ok, any other value = fail with *err

   V and E are mapped as results above (a String is a fmn_str built with fmn_ffi_string); the `ok` parameter is left out for a value
   of type (), the `err` parameter for an error of type Never (a failure then ends the program). The shim must not call
   fmn_port_send or fmn_port_send_json (FFI-D7: debug builds end the program with a message; release builds, -DNDEBUG, do not
   check). It blocks every process while it runs.

   FFI-e2: `extern task async "sym" f : A -> Task E V` binds an asynchronous shim (native C and a native .gui; refused with --target=wasm):

     int sym(<arguments>, V *ok, E *err, fmn_ffi_pending pt);

   0 or 1: finished at once, as above. FMN_FFI_PENDING: the shim keeps pt and completes it exactly once later, from any thread, with
   the function of the class of V (on success) or E (on failure): fmn_ffi_succeed (V = ()), fmn_ffi_succeed_int / fmn_ffi_fail_int
   (Int, the sized integers, Bool as 0/1, Char as a code point; Word64 as its bits), _float (Float, Float32), _string (copies the
   UTF-8 bytes), _bytes (copies). The arguments are borrowed for the start call only: copy what a thread needs before returning.
   The completion is applied by the program's loop at a later turn (never inside the call). While a token is pending the program does
   not end. fmn_ffi_on_cancel (in the start call, or later on the program's thread) registers a cancel that runs once, on the
   program's thread, if the waiting process is killed or the program ends before the completion is applied (so possibly after the
   shim completed: a cancel must accept a finished operation); a completion after it is ignored. Debug builds end the
   program with a message on a second completion of a token, a completion of the wrong class, and a fmn_port_send from the start
   call, the cancel or another thread. fmn_post runs fn(env) on the program's thread at a later turn (any thread); GUI-R4e: in every program with C
   FFI sources, and in a native .gui (`fmn make --output=X.gui`, native by default) too. */
#ifndef FMN_FFI_H
#define FMN_FFI_H
#include <stddef.h>
#include <stdint.h>

/* FFI-CHECK: three types, so that a shim that returns a String where a Vector is due does not compile */
typedef struct fmn_ffi_string_result *fmn_str;
typedef struct fmn_ffi_vector_result *fmn_ffi_vec;

/* the element kinds (FFI-b): the same enum as runtime/fmn_ports_api.h, under one guard, so the two headers go in either order */
#ifndef FMN_EL_DEFINED
#define FMN_EL_DEFINED
enum fmn_el { FMN_EL_I8, FMN_EL_I16, FMN_EL_I32, FMN_EL_I64, FMN_EL_U8, FMN_EL_U16, FMN_EL_U32, FMN_EL_U64, FMN_EL_F32, FMN_EL_F64 };
#endif

/* the builders (fmn_ffi_string, fmn_ffi_vector_alloc, fmn_ffi_bytes) and fmn_ffi_on_cancel: the program's thread only (R2 #4: a debug
   build of a program with asynchronous extern tasks ends with a message when another thread calls one; a host thread passes its
   result through the completion functions, which copy) */
fmn_str fmn_ffi_string(const char *p, size_t n);
fmn_ffi_vec fmn_ffi_vector_alloc(enum fmn_el elem, size_t n, void **data);
typedef struct fmn_ffi_bytes_result *fmn_ffi_bytes_t;
fmn_ffi_bytes_t fmn_ffi_bytes(const uint8_t *p, size_t n);
void fmn_ffi_crash(const char *msg);

/* FFI-e2: asynchronous extern tasks (runtime/fmn_ffi_async.h) */
#define FMN_FFI_PENDING 2
typedef uint64_t fmn_ffi_pending;
int fmn_ffi_succeed(fmn_ffi_pending pt);
int fmn_ffi_succeed_int(fmn_ffi_pending pt, int64_t v);
int fmn_ffi_succeed_float(fmn_ffi_pending pt, double v);
int fmn_ffi_succeed_string(fmn_ffi_pending pt, const char *p, size_t n);
int fmn_ffi_succeed_bytes(fmn_ffi_pending pt, const uint8_t *p, size_t n);
int fmn_ffi_fail_int(fmn_ffi_pending pt, int64_t v);
int fmn_ffi_fail_float(fmn_ffi_pending pt, double v);
int fmn_ffi_fail_string(fmn_ffi_pending pt, const char *p, size_t n);
int fmn_ffi_fail_bytes(fmn_ffi_pending pt, const uint8_t *p, size_t n);
void fmn_ffi_on_cancel(fmn_ffi_pending pt, void (*cancel)(fmn_ffi_pending pt, void *env), void *env);
/* FFI-hold: this token's host thread waits on the program: under FMN_TIME it does not hold the virtual clock (any thread; harmless twice) */
void fmn_ffi_no_hold(fmn_ffi_pending pt);
/* fmn_post: fn(env) runs on the program's thread at a later turn. At the program's end the queue is drained once during the teardown
   (after Cli.exit: a port send there runs updates that may stop partway); an item posted after that drain never runs (R2 #8).
   A native .gui can start its program again in the same process (a reload): the queue does not belong to a run, so an item that your
   thread posted before the stop can run in the next run, or in the teardown (T1c-4 review N5). When that matters, give env a mark of the
   run (a counter that an extern task of your init moves on) and let fn do nothing for an old one. A token of an asynchronous extern
   task needs no such care: one of an earlier run is ignored */
int fmn_post(void (*fn)(void *env), void *env);
/* GUI-R4e: an fd of the shim's own (a socket, a pipe from a thread), watched by the program's loop (natively its poll; in a native
   .gui the GUI host's main loop): cb(fd, revents, env) runs on the program's thread, outside every step, when poll(2) reports the fd
   (events: POLLIN, POLLOUT; POLLHUP, POLLERR and POLLNVAL are reported whatever was asked), and may call fmn_port_send and complete
   tokens. The fd is not changed (not set O_NONBLOCK; on Windows a socket is, see below). The id (> 0), or -1 (no memory, fd < 0, cb NULL). The watch stays until
   fmn_ffi_unwatch(id) (from anywhere on the program's thread, also its own callback; an id not watched: nothing) and keeps the
   program running after its last timer, as a pending token does. The program's thread only. Defined in every program with C FFI
   sources, as fmn_post; on a WASM page nothing polls the fd.
   WIN-B: on Windows there are no such fds: fmn_ffi_watch takes a handle and its kind, and the rest is as above.
     FMN_WATCH_SOCKET  a Winsock SOCKET (the shim calls WSAStartup), ready as WSAPoll says; events and revents are the POLL* bits of
                       winsock2.h, whose numbers are not Linux's. UNLIKE an fd on the other systems, the socket IS changed: watching it
                       makes it non-blocking (WSAEventSelect), and it stays so after fmn_ffi_unwatch. So accept, connect, send and recv
                       on it can fail with WSAEWOULDBLOCK, also in the callback and in other threads: handle that as "not now". Do not
                       call WSAEventSelect or WSAAsyncSelect on a watched socket yourself. Two watches of one socket are allowed.
                       WSAPoll can report a peer that closed as POLLHUP without POLLIN: a shim that reads must treat POLLHUP as
                       readable (recv gives the rest of the data, then 0 or an error), or its callback is called again and again.
     FMN_WATCH_HANDLE  a waitable HANDLE that stays signalled until you change it: a manual-reset event (reset it in cb), a process, a
                       thread. Not an auto-reset event, a mutex or a semaphore. events is POLLIN; revents is POLLIN, or POLLNVAL for a
                       handle that is closed.
   Any number of handles may be watched. Call fmn_ffi_unwatch before you close the socket or the handle: Windows gives its number to
   the next one that is opened. stdin, files and pipes cannot be watched: read them in a thread of yours and use fmn_post.
   winpthreads and Winsock are linked into every program of --target=win64. */
#ifdef _WIN32
#define FMN_WATCH_SOCKET 0
#define FMN_WATCH_HANDLE 1
int fmn_ffi_watch(intptr_t handle, int kind, int events, void (*cb)(intptr_t handle, int revents, void *env), void *env);
#else
int fmn_ffi_watch(int fd, int events, void (*cb)(int fd, int revents, void *env), void *env);
#endif
void fmn_ffi_unwatch(int id);

#endif
