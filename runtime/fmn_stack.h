/* fmn_stack.h -- STACK-MSG (docs/notes/STACK-MSG.md): a program that runs out of stack says so on stderr and ends with exit code 1, where it
 * ended with a segmentation fault and no word. Emitted after fmn_win.h and fmn_win_out.h, before fmn_rt.h, which runs the program inside
 * fmn_stack_call; the workers (fmn_mt_work.h) run inside fmn_stack_thread; a native reactor (fmn_host_rx.c) guards the host's thread from
 * fmn_rx_start to fmn_rx_stop. Nothing runs between those calls: the system reports the fault.
 *   - Linux and macOS: a SIGSEGV handler on a stack of its own. It speaks only when the address and the stack pointer are both at the end of
 *     the stack of the thread that faulted. Every other fault gets the default action back and happens again, so its exit status and core
 *     dump are those of a program without the handler. A handler or an alternate stack that is there already (a host's) stays as it is.
 *   - Windows: the system names this fault (STATUS_STACK_OVERFLOW). A vectored handler sees it before the search for a frame's handler, which
 *     would walk millions of frames. It answers for the threads of fmn_stack_* only.
 *   - WebAssembly, sanitizer builds, other systems and -DFMN_NO_STACK_MSG: nothing.
 * A thread that a C shim starts is not covered: it runs no Firmiana code. FMN_DEV (a development build) adds the hint. */
#ifndef FMN_STACK_H
#define FMN_STACK_H

#if defined(__SANITIZE_ADDRESS__) || defined(__SANITIZE_THREAD__)
#  define FMN_STACK_SAN 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer) || __has_feature(memory_sanitizer)
#    define FMN_STACK_SAN 1
#  endif
#endif
#if defined(FMN_NO_STACK_MSG) || defined(FMN_STACK_SAN) || defined(__wasm__)
#elif defined(__linux__) || defined(__APPLE__)
#  define FMN_STACK_POSIX 1
#elif defined(_WIN32) && !defined(__TINYC__)
#  define FMN_STACK_WIN 1
#endif

#ifdef FMN_DEV
#  define FMN_STACK_HINT "This is a development build. A build with --optimize needs less stack: try that first.\n"
#else
#  define FMN_STACK_HINT ""
#endif
#define FMN_STACK_TEXT "\nThis program ran out of stack, most likely because a function calls itself too deeply (recursion that is not a tail call).\n" FMN_STACK_HINT

#ifdef FMN_STACK_POSIX
/* sigaction and sigaltstack are POSIX, not C99. This is the first system header of a program without the scheduler */
#if defined(__STRICT_ANSI__) && !defined(_POSIX_C_SOURCE)
#  define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#  define _DARWIN_C_SOURCE 1
#endif
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#if defined(__linux__)
/* glibc and musl declare these only with _GNU_SOURCE or _XOPEN_SOURCE, which would have to come before every system header */
int pthread_getattr_np(pthread_t, pthread_attr_t *);
int sigaltstack(const stack_t *, stack_t *);
#  ifndef SA_ONSTACK
#    define SA_ONSTACK 0x08000000
#  endif
#  ifndef SS_DISABLE
#    define SS_ONSTACK 1
#    define SS_DISABLE 2
#  endif
#endif

#define FMN_STACK_ALT 65536u                                  /* the handler's stack; its first words are a fmn_stack_mark */
#define FMN_STACK_GUARD 65536u                                /* the guard area below a stack: a large frame must not step over it */
#define FMN_STACK_BELOW ((uintptr_t)1 << 20)                  /* a fault this far below the end, or FMN_STACK_ABOVE above it, is at the end */
#define FMN_STACK_ABOVE ((uintptr_t)65536)
#define FMN_STACK_MAGIC ((uintptr_t)0xF1C57ACCu)
typedef struct { uintptr_t magic, end; } fmn_stack_mark;      /* read by the handler through sigaltstack: no thread local storage (tcc) */

static int fmn_stack_at_end(uintptr_t p, uintptr_t end) { return p - (end - FMN_STACK_BELOW) < FMN_STACK_BELOW + FMN_STACK_ABOVE; }

/* the stack pointer of the fault, or 0. On Linux by its place in the kernel's ucontext: the names in <ucontext.h> depend on feature macros */
static uintptr_t fmn_stack_sp(void *cx) {
#if defined(__linux__) && defined(__x86_64__) && !defined(__ILP32__)
  return ((const uintptr_t *)cx)[20];                         /* uc_mcontext.gregs[REG_RSP] */
#elif defined(__linux__) && defined(__aarch64__)
  return ((const uintptr_t *)cx)[54];                         /* uc_mcontext.sp */
#elif defined(__APPLE__) && defined(__x86_64__)
  return (uintptr_t)((ucontext_t *)cx)->uc_mcontext->__ss.__rsp;
#elif defined(__APPLE__) && defined(__aarch64__)
  return (uintptr_t)__darwin_arm_thread_state64_get_sp(((ucontext_t *)cx)->uc_mcontext->__ss);
#else
  (void)cx;
  return 0;
#endif
}

static void fmn_stack_fault(int sig, siginfo_t *si, void *cx) {
  static const char text[] = FMN_STACK_TEXT;
  struct sigaction dfl;
  stack_t ss;
  if (si->si_code > 0 && sigaltstack(NULL, &ss) == 0 && (ss.ss_flags & SS_ONSTACK) != 0 && ss.ss_size == FMN_STACK_ALT) {
    const fmn_stack_mark *m = (const fmn_stack_mark *)ss.ss_sp;
    uintptr_t sp = fmn_stack_sp(cx);
    if (m->magic == FMN_STACK_MAGIC && fmn_stack_at_end((uintptr_t)si->si_addr, m->end) && (sp == 0 || fmn_stack_at_end(sp, m->end))) {
      if (write(2, text, sizeof text - 1) < 0) _exit(1);
      _exit(1);                                               /* nothing is flushed: any lock may be held */
    }
  }
  memset(&dfl, 0, sizeof dfl);
  dfl.sa_handler = SIG_DFL;
  sigemptyset(&dfl.sa_mask);
  sigaction(sig, &dfl, NULL);                                 /* the instruction runs again when this returns, and faults */
  if (si->si_code <= 0) raise(sig);                           /* sent by a process: it would not come again */
}

static int fmn_stack_ours(int sig) {                          /* 1: ours, 0: the default, -1: another handler */
  struct sigaction a;
  if (sigaction(sig, NULL, &a) != 0) return -1;
  if ((a.sa_flags & SA_SIGINFO) != 0) return a.sa_sigaction == fmn_stack_fault ? 1 : -1;
  return a.sa_handler == SIG_DFL ? 0 : -1;
}
static void fmn_stack_signal(int sig) {
  struct sigaction a;
  if (fmn_stack_ours(sig) != 0) return;
  memset(&a, 0, sizeof a);
  a.sa_sigaction = fmn_stack_fault;
  a.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&a.sa_mask);
  sigaction(sig, &a, NULL);
}

static uintptr_t fmn_stack_low(void) {                        /* the end (lowest address) of this thread's stack, or 0 */
#ifdef __APPLE__
  return (uintptr_t)pthread_get_stackaddr_np(pthread_self()) - pthread_get_stacksize_np(pthread_self());
#else
  pthread_attr_t a;
  void *lo = NULL;
  size_t n = 0;
  if (pthread_getattr_np(pthread_self(), &a) != 0) return 0;
  if (pthread_attr_getstack(&a, &lo, &n) != 0) lo = NULL;
  pthread_attr_destroy(&a);
  return (uintptr_t)lo;
#endif
}

/* this thread, with `alt` (FMN_STACK_ALT bytes, aligned) for the handler */
static void fmn_stack_on(void *alt) {
  fmn_stack_mark *m = (fmn_stack_mark *)alt;
  stack_t ss;
  if (sigaltstack(NULL, &ss) != 0 || (ss.ss_flags & SS_DISABLE) == 0) return;
  m->end = fmn_stack_low();
  if (m->end <= FMN_STACK_BELOW) return;
  m->magic = FMN_STACK_MAGIC;
  memset(&ss, 0, sizeof ss);
  ss.ss_sp = (char *)alt;
  ss.ss_size = FMN_STACK_ALT;
  if (sigaltstack(&ss, NULL) != 0) return;
  fmn_stack_signal(SIGSEGV);
#ifdef __APPLE__
  fmn_stack_signal(SIGBUS);                                   /* what macOS sends for some guard pages */
#endif
}
static void fmn_stack_off(void *alt) {
  stack_t ss;
  if (sigaltstack(NULL, &ss) != 0 || (ss.ss_flags & SS_DISABLE) != 0 || ss.ss_sp != alt) return;
  memset(&ss, 0, sizeof ss);
  ss.ss_flags = SS_DISABLE;
  ss.ss_size = FMN_STACK_ALT;                                 /* macOS looks at the size here too */
  sigaltstack(&ss, NULL);
}

typedef union { fmn_stack_mark mark; long double align; char bytes[FMN_STACK_ALT]; } fmn_stack_alt;
static fmn_stack_alt fmn_stack_main;                          /* the program thread's */
static __attribute__((unused)) void fmn_stack_host_on(void) { fmn_stack_on(&fmn_stack_main); }
static __attribute__((unused)) void fmn_stack_host_off(void) {               /* the handler goes too: a host may unload this code */
  fmn_stack_off(&fmn_stack_main);
  if (fmn_stack_ours(SIGSEGV) == 1) signal(SIGSEGV, SIG_DFL);
#ifdef __APPLE__
  if (fmn_stack_ours(SIGBUS) == 1) signal(SIGBUS, SIG_DFL);
#endif
}
static __attribute__((unused)) int fmn_stack_call(int (*f)(void)) {
  int r;
  fmn_stack_on(&fmn_stack_main);
  r = f();
  fmn_stack_off(&fmn_stack_main);
  return r;
}
static __attribute__((unused)) void *fmn_stack_thread(void *(*f)(void *), void *arg) {
  fmn_stack_alt alt;                                          /* in the thread's own stack: freed with it */
  void *r;
  fmn_stack_on(&alt);
  r = f(arg);
  fmn_stack_off(&alt);
  return r;
}
#define FMN_STACK_ATTR(a) ((void)pthread_attr_setguardsize((a), FMN_STACK_GUARD))

#else

#ifdef FMN_STACK_WIN
struct _EXCEPTION_POINTERS;
__declspec(dllimport) void *__stdcall AddVectoredExceptionHandler(unsigned long, long (__stdcall *)(struct _EXCEPTION_POINTERS *));
__declspec(dllimport) unsigned long __stdcall RemoveVectoredExceptionHandler(void *);
__declspec(dllimport) int __stdcall SetThreadStackGuarantee(unsigned long *);
__declspec(dllimport) void *__stdcall GetStdHandle(unsigned long);
struct _OVERLAPPED;
__declspec(dllimport) int __stdcall WriteFile(void *, const void *, unsigned long, unsigned long *, struct _OVERLAPPED *);

static __thread int fmn_stack_mine;                           /* this thread runs Firmiana code */
static void *fmn_stack_veh;                                   /* set by the program thread, before any worker starts */
static long __stdcall fmn_stack_fault(struct _EXCEPTION_POINTERS *p) {
  static const char text[] = FMN_STACK_TEXT;
  unsigned long n;
  if (**(unsigned long **)p != 0xC00000FDul || !fmn_stack_mine) return 0;      /* ExceptionRecord->ExceptionCode; EXCEPTION_CONTINUE_SEARCH */
  WriteFile(GetStdHandle((unsigned long)-12), text, sizeof text - 1, &n, NULL);
  if (fmn_win_cp != 0) SetConsoleOutputCP(fmn_win_cp);
  TerminateProcess(GetCurrentProcess(), 1);
  return 0;
}
static __attribute__((unused)) void fmn_stack_on(void) {
  unsigned long room = 65536;                                 /* what the handler may use when the stack is full */
  SetThreadStackGuarantee(&room);
  if (fmn_stack_veh == NULL) fmn_stack_veh = AddVectoredExceptionHandler(1, fmn_stack_fault);
  fmn_stack_mine = 1;
}
static __attribute__((unused)) void fmn_stack_host_on(void) { fmn_stack_on(); }
static __attribute__((unused)) void fmn_stack_host_off(void) {
  fmn_stack_mine = 0;
  if (fmn_stack_veh != NULL) RemoveVectoredExceptionHandler(fmn_stack_veh);
  fmn_stack_veh = NULL;
}
static __attribute__((unused)) int fmn_stack_call(int (*f)(void)) { fmn_stack_on(); return f(); }
static __attribute__((unused)) void *fmn_stack_thread(void *(*f)(void *), void *arg) { fmn_stack_on(); return f(arg); }
#else
#  define fmn_stack_host_on() ((void)0)
#  define fmn_stack_host_off() ((void)0)
#  ifdef _WIN32
static __attribute__((unused)) int fmn_stack_call(int (*f)(void)) { return f(); }     /* fmn_win.h has declared it */
#  else
#    define fmn_stack_call(f) (f)()
#  endif
#  define fmn_stack_thread(f, arg) (f)(arg)
#endif
#define FMN_STACK_ATTR(a) ((void)(a))
#endif
#endif /* FMN_STACK_H */
