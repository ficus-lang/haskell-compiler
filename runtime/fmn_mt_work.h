/* fmn_mt_work.h -- T1c-3 (docs/T1C-REFRESH.md sections 2 and 4; docs/notes/T1C-3.md): the workers of an MT program. Not a header of its
 * own: fmn_conc.h includes it, before fmn_mt_conc.h, when FMN_MT is defined; fmn_mt_deliver.h (later in fmn_conc.h) holds the work the
 * items below stand for.
 *
 * Threads. The loop thread (number 0) runs main, the app's domain (update, every effect manager, ports, every Elm process of the app)
 * and fmn_loop.h's wait; FMN_WORKERS=n worker threads (1..n; default: cores minus one; 0 runs every domain on the loop thread, as T1c-2)
 * are made at the first spawn. FMN_TIME (the virtual clock) and tcc force 0. A domain (a Concurrent process with the Elm processes it
 * starts) gets its thread at its first step and never moves: until then it waits in the shared queue, from which idle workers take the
 * oldest (MT-F2, fmn_mt_shared.h; FMN_MT_PIN=1: pinned at its spawn, round robin over the workers, fmn_mt_place). The scheduler state (run queue, timer
 * heap, the process being stepped, the drop and walk stacks, the pool) is thread local (Firmiana.Mono.MtSched's TLS patch), so each worker
 * runs fmn_sched.h's own stepping code on its own queue. An E2 process's id says its thread: id = guid * FMN_MT_HOMES + thread.
 *
 * The rule. Only the thread of a domain touches the domain's local parts: its processes, the mailbox and `waiting` of its record, and it
 * alone writes the record's `state` and exit value (the record itself is shared, so any domain may count it). An operation of another
 * thread on them is posted to that thread as an item: a send, a spawn (the process is made by its own thread), a kill, the wake of a
 * waiter, a binding result. The exception is await (MT-F1, fmn_mt_await.h): the waiter list is atomic, any thread puts a waiter on it,
 * and one that finds the list closed reads the exit value. So an await never waits for what else the thread of the process does. An item to
 * a worker goes to its inbox (mutex FIFO, condition variable); an item to the loop thread goes through fmn_post (fmn_loop.h), which
 * wakes the loop's poll. Items arrive in the order they were posted. So a message that a process sent before its end is delivered before
 * the wake of the receiver's await (a waiter that finds the end by itself posts that wake to its own thread), and an await after a kill
 * from one domain gives Killed unless the process ended before the kill arrived. An operation whose target is on the running
 * thread is done at once, as in T1c-2 (FMN_WORKERS=0 does everything at once).
 *
 * A worker's turn: take every item of the inbox (run with fmn_sched_working set, so a wake only queues), fire the due timers, then run
 * the queue for at most FMN_MT_BUDGET steps (the budget patch: fmn_mt_more) and look at the inbox again. Between the timers and the run it
 * takes a process from the shared queue when it has nothing to run. No preemption inside a step.
 * With nothing to do it waits on its condition variable, until its next timer if it has one.
 *
 * The end (T1-D13). fmn_mt_busy_n = the workers that are active (an item taken and not yet idle again, a queued process or a timer)
 * plus the items in flight to workers. A worker that goes idle with no timer and an empty inbox decrements it; at zero it posts a
 * wake to the loop thread, whose run (Loop's patch, MtSched) ends only when its own sources are done, fmn_mt_busy_n is zero and a
 * last drain of the posts ran nothing. Then fmn_platform_teardown first stops and joins the workers (the join is the happens-before
 * of the teardown, which runs on the loop thread as T1a's), and frees what was still in an inbox.
 *
 * Posted bindings (T1-D7). On a worker, sleep, Time.now/here/zone, Process.spawn and Concurrent's operations run locally; any other
 * binding (an asynchronous extern task, a host binding) is posted to the loop thread (fmn_mt_bind_hook): the process waits in a
 * placeholder binding (FMN_MT_BIND_WAIT, timer FMN_MT_TIMER_POSTED), the binding crosses to the app's domain and runs there as a
 * stand-in Elm process (a "proxy"); when the proxy ends (a succeed or fail with an empty stack: fmn_mt_proxy_done) its value crosses
 * back and resumes the process (FMN_MI_RESUME, ignored if the process was killed meanwhile: its seq moved on). The proxy's first step
 * claims the binding (fmn_mt_call.h): one whose process was killed before that is never started. A kill of the waiting
 * process posts FMN_MI_CANCEL, which kills the proxy (an extern's cancel runs). An E2 Process.kill of a process of another thread is
 * posted to that thread (FMN_MI_EKILL). T1c-4: a synchronous extern task of the user's C is posted the same way (fmn_mt_call.h). */
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <unistd.h>

#define FMN_MT_MAXW 255u                 /* threads are numbered in an id: below FMN_MT_HOMES */
#ifndef FMN_MT_BUDGET
#  define FMN_MT_BUDGET 64               /* the steps a worker runs before it looks at its inbox again */
#endif
#define FMN_MT_TIMER_POSTED 8            /* fmn_proc.timer of a process whose binding was posted (>= 0: kills cancel; < FMN_FFIA_BASE) */
#define FMN_MT_BIND_WAIT 96u             /* the placeholder binding it waits in (never runs) */
#define FMN_MT_BIND_CALL 97u             /* a synchronous extern task of the user's C, stepped by a worker (fmn_mt_call.h) */
FMN_STATIC_ASSERT(FMN_TAG_PROC == FMN_MT_TAG_PROC, proc_tag_mt);      /* the crossing walk knows the tag (fmn_mt_cross.h, M1) */
#define FMN_MT_HOME_OF_ID(id) ((uint32_t)(((id) >= 0 ? (id) : -(id) - 1) % FMN_MT_HOMES))

enum { FMN_MI_SEND, FMN_MI_SPAWN, FMN_MI_KILL, FMN_MI_WAKE, FMN_MI_BIND, FMN_MI_RESUME, FMN_MI_CANCEL, FMN_MI_EKILL };

/* an item: c, p and t are counted references or NULL, w is counted when isref; key is a plain pointer (never counted) */
typedef struct fmn_mt_item {
  struct fmn_mt_item *next;
  uint32_t kind, from, seq;
  int isref, ok;
  fmn_ref c;          /* a record (send, spawn, kill) */
  fmn_ref p;          /* a process (wake, bind, resume, ekill) or the body of a spawn */
  fmn_ref t;          /* the task of a posted binding */
  fmn_word w;         /* a message, an exit value, a binding's result */
  void *key;          /* cancel: the waiting process (the proxy table holds its count); a spawn in the shared queue: fmn_mt_shared.h */
  double at;          /* a spawn in the shared queue: when a worker first left it to others, or 0 */
} fmn_mt_item;

typedef struct {
  fmn_mt_thread th;
  pthread_mutex_t mu; pthread_cond_t cv;
  fmn_mt_item *head, *tail;
  int waiting;
  uint32_t idle, live;                           /* MT-F2 (fmn_mt_shared.h), atomic: 0, FMN_MT_IDLE or FMN_MT_WOKEN; the living processes at home here */
  size_t ran;                                    /* MT-F2: the steps run while a process waited in the shared queue */
  fmn_ref *rq; size_t rq_head, rq_len, rq_cap;   /* left by a worker that stopped: its run queue and its timers, dropped by the loop */
  fmn_timer *tm; size_t tm_len;                  /* thread after the join (fmn_mt_left_drop) */
} fmn_mt_worker;

static fmn_mt_worker *fmn_mt_ws;
static uint32_t fmn_mt_nw;                       /* the workers (0: every domain on the loop thread) */
static int fmn_mt_started;                       /* decided at the first spawn (loop thread) */
static uint32_t fmn_mt_rr;                       /* round robin of the placement (atomic) */
static int64_t fmn_mt_busy_n;                    /* atomic: active workers + items in flight to workers */
static size_t fmn_mt_n_spawned, fmn_mt_n_sent, fmn_mt_n_dropped;   /* atomic; folded into fmn_conc_n_* at the end */
static pthread_mutex_t fmn_mt_left_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fmn_mt_left_cv;
static uint32_t fmn_mt_left_n;                   /* under fmn_mt_left_mu: the workers that have left (fmn_mt_stop.h) */

/* MT-F2 (fmn_mt_shared.h) */
#define FMN_MT_UNSTARTED 0xFFFFFFFFu     /* fmn_cproc.home of a process that no worker has taken yet */
#define FMN_MT_HOME(c) __atomic_load_n(&(c)->home, __ATOMIC_ACQUIRE)
static void fmn_mt_sh_init(long workers);
static double fmn_mt_sh_sleep(fmn_mt_worker *w);
static void fmn_mt_sh_awake(fmn_mt_worker *w);
static int fmn_mt_sh_run(fmn_mt_worker *w, int active);

static void fmn_mt_deliver(fmn_mt_item *it);
static void fmn_mt_do_send(fmn_cproc *c, fmn_word m, int isref);
static void fmn_mt_do_spawn(fmn_cproc *c, fmn_ref body);
static void fmn_mt_do_kill(fmn_cproc *c);
static void fmn_mt_proxies_free(void);
static void fmn_mt_worker_left(void);
#ifdef FMN_HOST_RX
static int fmn_mt_rx_hold(fmn_mt_item *it);
#endif
static fmn_ref fmn_mt_call_take(fmn_ref bind);
static fmn_ref fmn_mt_start_task(fmn_ref what, fmn_proc *p, int iscall);
enum { FMN_MT_WAITING, FMN_MT_STARTED, FMN_MT_CANCELLED };         /* fmn_proc.posted, atomic: the claim on a posted binding (fmn_mt_call.h) */

static fmn_mt_item *fmn_mt_item_new(uint32_t kind) {
  fmn_mt_item *it = (fmn_mt_item *)calloc(1, sizeof *it);
  if (it == NULL) abort();
  it->kind = kind; it->from = fmn_mt_self;
  return it;
}
static void fmn_mt_item_drop(fmn_mt_item *it) {                     /* an item that is not run (the end after Cli.exit) */
  if (it->c != NULL) FMN_RC_DROP(it->c);
  if (it->p != NULL) FMN_RC_DROP(it->p);
  if (it->t != NULL) FMN_RC_DROP(it->t);
  if (it->isref) FMN_RC_DROP(it->w.p);
  free(it);
}

static void fmn_mt_nop(void *env) { (void)env; }

/* run items (a chain), with the scheduler only queueing; counted: items of a worker's inbox (fmn_mt_busy_n) */
static void fmn_mt_run_items(fmn_mt_item *it, int counted) {
  int prev = fmn_sched_working;
  fmn_sched_working = 1;
  while (it != NULL) {
    fmn_mt_item *next = it->next;
    fmn_mt_deliver(it);
    free(it);
    if (counted) __atomic_sub_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL);
    it = next;
  }
  fmn_sched_working = prev;
}
/* an item posted to the loop thread (fmn_post: at the top of a later turn, outside every step): run, then the queue */
static void fmn_mt_loop_item(void *env) {
  fmn_mt_item *it = (fmn_mt_item *)env;
  it->next = NULL;
#ifdef FMN_HOST_RX
  if (fmn_mt_rx_hold(it)) return;                                  /* T1c-4: a slice left work queued (fmn_mt_rx.h) */
#endif
  fmn_mt_run_items(it, 0);
  if (!fmn_sched_working) fmn_sched_enqueue(NULL);
}

/* post an item to thread t (any thread) */
static void fmn_mt_post_to(uint32_t t, fmn_mt_item *it) {
  fmn_mt_worker *w;
  it->next = NULL;
  if (t == 0) { if (fmn_post(fmn_mt_loop_item, it) != 0) abort(); return; }
  w = &fmn_mt_ws[t - 1];
  __atomic_add_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL);         /* before it can be seen: the count never misses an item */
  pthread_mutex_lock(&w->mu);
  if (w->tail != NULL) w->tail->next = it; else __atomic_store_n(&w->head, it, __ATOMIC_RELAXED);   /* atomic: fmn_mt_sh_run looks without the mutex */
  w->tail = it;
  if (w->waiting) pthread_cond_signal(&w->cv);
  pthread_mutex_unlock(&w->mu);
}

/* the thread of a new domain */
static uint32_t fmn_mt_place(void) {
  return fmn_mt_nw == 0 ? 0u : 1u + __atomic_fetch_add(&fmn_mt_rr, 1u, __ATOMIC_RELAXED) % fmn_mt_nw;
}

/* MtSched's end rule: work on the workers or on its way there */
static int fmn_mt_busy(void) { return __atomic_load_n(&fmn_mt_busy_n, __ATOMIC_ACQUIRE) != 0; }

/* a worker's due timers: fmn_sched_run_timers's work (a sleep's resume, an interval's re-arm and task), on the real clock */
static void fmn_mt_timers(void) {
  int prev = fmn_sched_working;
  fmn_sched_working = 1;
  while (fmn_tm_len != 0 && fmn_tm[0].deadline <= fmn_loop_now()) {
    fmn_timer t = fmn_tm_pop_at(0);
    FMN_MT_DOM_PUSH_OF(t.proc);
    /* (written unlike fmn_sched.h's text: the patches of Firmiana.Mono.MtSched and the others find their anchors once) */
    if (t.task == NULL) {                                           /* a sleep: resume the process with () */
      fmn_proc *sp = (fmn_proc *)t.proc;
      sp->timer = -1;
      if (sp->root != FMN_NONE && sp->root->tag == FMN_TAG_TASK_BIND) fmn_sched_resume(sp, fmn_task_succeed(FMN_W_UNIT, 0));
      FMN_RC_DROP(&sp->h);
    }
    else {                                                          /* an interval: re-arm, then spawn the task */
      fmn_ref task = t.task, q;
      fmn_tm[fmn_tm_len] = t; fmn_tm[fmn_tm_len].deadline = fmn_loop_now() + t.period; fmn_tm[fmn_tm_len].seq = fmn_tm_seq++;
      fmn_tm_up(fmn_tm_len++);
      FMN_RC_DUP(task);
      q = fmn_sched_raw_spawn(task); FMN_RC_DROP(q);
    }
    FMN_MT_DOM_POP();
  }
  fmn_sched_working = prev;
}

/* wait on the worker's condition variable until the loop time `deadline` (ms; the monotonic clock: real time only) */
static void fmn_mt_wait_until(fmn_mt_worker *w, double deadline) { fmn_mt_cond_until(&w->cv, &w->mu, fmn_clock_base + deadline); }

/* the loop thread, after the join, under FMN_MT_DOM_ALL: the run queue and the timers a worker left. The records of fmn_conc.h hold their
   processes until fmn_conc_teardown, which finds no timer of them any more and gives up their roots */
static void fmn_mt_left_drop(fmn_mt_worker *w) {
  size_t i;
  for (i = 0; i < w->rq_len; i++) FMN_RC_DROP(w->rq[(w->rq_head + i) % w->rq_cap]);
  for (i = w->tm_len; i > 0; i--) { FMN_RC_DROP(w->tm[i - 1].proc); if (w->tm[i - 1].task != NULL) FMN_RC_DROP(w->tm[i - 1].task); }
  free(w->rq); free(w->tm);
  w->rq = NULL; w->tm = NULL; w->rq_len = w->tm_len = 0;
}

static void *fmn_mt_worker_main(void *arg) {
  uint32_t me = (uint32_t)(uintptr_t)arg;
  fmn_mt_worker *w = &fmn_mt_ws[me - 1];
  int active = 0;
  fmn_mt_self = me;
#ifdef FMN_MT_LAZY_ME_SET
  FMN_MT_LAZY_ME_SET(me);                                          /* fmn_mt_lazy.h */
#endif
  for (;;) {
    fmn_mt_item *it;
    pthread_mutex_lock(&w->mu);
    for (;;) {
      double from;
      if (__atomic_load_n(&fmn_mt_stop_flag, __ATOMIC_ACQUIRE)) break;
      if (w->head != NULL || fmn_rq_len != 0) break;
      from = fmn_mt_sh_sleep(w);                                   /* MT-F2: marked idle; is there a process to take? */
      if (from < 0) break;
      if (fmn_tm_len != 0) {
        double due = fmn_tm[0].deadline;
        if (due <= fmn_loop_now()) break;
        if (from != 0 && from - fmn_clock_base < due) due = from - fmn_clock_base;
        w->waiting = 1; fmn_mt_wait_until(w, due); w->waiting = 0;
      } else if (from != 0) {
        w->waiting = 1; fmn_mt_wait_until(w, from - fmn_clock_base); w->waiting = 0;
      } else {
        if (active) {                                              /* idle: nothing queued, no timer, an empty inbox */
          active = 0;
          if (__atomic_sub_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL) == 0) fmn_post(fmn_mt_nop, NULL);   /* the loop decides the end */
        }
        w->waiting = 1; pthread_cond_wait(&w->cv, &w->mu); w->waiting = 0;
      }
    }
    if (__atomic_load_n(&fmn_mt_stop_flag, __ATOMIC_ACQUIRE)) { pthread_mutex_unlock(&w->mu); break; }   /* the inbox is the stopper's */
    it = w->head; w->head = w->tail = NULL;
    pthread_mutex_unlock(&w->mu);
    fmn_mt_sh_awake(w);
    if (it != NULL) {
      if (!active) { active = 1; __atomic_add_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL); }
      fmn_mt_run_items(it, 1);
    }
    fmn_mt_timers();
    fmn_mt_left = FMN_MT_BUDGET;
    active |= fmn_mt_sh_run(w, active);                            /* MT-F2: the queue, and processes from the shared queue */
    fmn_mt_left = (size_t)-1;
  }
  /* stopped: what is still queued or timed is left to the loop thread (T1c-3 review RM1). While any worker runs, a process that is only
     abandoned keeps its home's count, so a holder of its id on another thread is never the last one: that one would walk its root and
     stack, this thread's local objects, beside this thread */
  w->rq = fmn_rq; w->rq_head = fmn_rq_head; w->rq_len = fmn_rq_len; w->rq_cap = fmn_rq_cap;
  w->tm = fmn_tm; w->tm_len = fmn_tm_len;
  if (active) __atomic_sub_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL);
  fmn_mt_thread_end();
  fmn_mt_worker_left();
  return NULL;
}

/* T1c-4: the stacks of the workers. A domain can land on any of them, so all have one size. Asked for first: the stack of main
   (FMN_STACK_MB, fmn_rt.h: address space only), so a recursion that the program thread can do a worker can do too; 64 MB where a pointer has
   32 bits and the user set no FMN_STACK_MB. When the workers cannot all have it (an address space limit, strict overcommit), or nothing
   would be left for the heap (FMN_MT_STACK_SPARE), all of them are ended and the half is tried, down to 64 MB, then the system's default.
   A new worker waits at the gate, before it touches any state of the runtime, until all are there */
#ifndef FMN_MT_STACK_MB
#  if defined(FMN_STACK_DEFAULTED) && UINTPTR_MAX <= 0xFFFFFFFFu
#    define FMN_MT_STACK_MB 64
#  else
#    define FMN_MT_STACK_MB FMN_STACK_MB
#  endif
#endif
#define FMN_MT_STACK_FLOOR 64                                        /* MB */
#define FMN_MT_STACK_SPARE ((size_t)256 << 20)                       /* address space that must be left (tried with one malloc, not touched) */
static pthread_mutex_t fmn_mt_gate_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fmn_mt_gate_cv = PTHREAD_COND_INITIALIZER;
static int fmn_mt_gate;                                              /* under the mutex: 0 wait, 1 run, 2 end */
static void *fmn_mt_worker_entry(void *arg) {
  int g;
  pthread_mutex_lock(&fmn_mt_gate_mu);
  while ((g = fmn_mt_gate) == 0) pthread_cond_wait(&fmn_mt_gate_cv, &fmn_mt_gate_mu);
  pthread_mutex_unlock(&fmn_mt_gate_mu);
  return g == 1 ? fmn_stack_thread(fmn_mt_worker_main, arg) : NULL;       /* STACK-MSG: fmn_stack.h */
}
static void fmn_mt_gate_set(int g) {
  pthread_mutex_lock(&fmn_mt_gate_mu);
  fmn_mt_gate = g;
  pthread_cond_broadcast(&fmn_mt_gate_cv);
  pthread_mutex_unlock(&fmn_mt_gate_mu);
}
/* all workers with stacks of `mb` MB (0: the system's default), or none: 0, or the error */
static int fmn_mt_threads_start(size_t mb) {
#ifdef _WIN32
  uint32_t i, k;
  int e = 0;
  fmn_mt_gate_set(0);
  for (i = 0; i < fmn_mt_nw; i++) if ((e = fmn_mt_thread_start(&fmn_mt_ws[i].th, mb, fmn_mt_worker_entry, (void *)(uintptr_t)(i + 1))) != 0) break;
#else
  pthread_attr_t at;
  uint32_t i, k;
  int e = pthread_attr_init(&at);
  if (e != 0) return e;
  if (mb != 0) e = mb > (size_t)-1 >> 20 ? EINVAL : pthread_attr_setstacksize(&at, mb << 20);
  FMN_STACK_ATTR(&at);
  fmn_mt_gate_set(0);
  for (i = 0; e == 0 && i < fmn_mt_nw; i++) {
    e = pthread_create(&fmn_mt_ws[i].th, &at, fmn_mt_worker_entry, (void *)(uintptr_t)(i + 1));
    if (e != 0) break;
  }
  pthread_attr_destroy(&at);
#endif
  if (e == 0 && mb != 0) {
    void *volatile spare = malloc(FMN_MT_STACK_SPARE);               /* volatile: gcc -O2 takes a malloc that is only freed as done, and drops it */
    if (spare == NULL) e = ENOMEM;
    free(spare);
  }
  fmn_mt_gate_set(e == 0 ? 1 : 2);
#ifdef _WIN32
  if (e != 0) for (k = 0; k < i; k++) fmn_mt_thread_join(fmn_mt_ws[k].th);
#else
  if (e != 0) for (k = 0; k < i; k++) pthread_join(fmn_mt_ws[k].th, NULL);
#endif
  return e;
}
static void fmn_mt_threads_start_all(void) {
  int e = ENOMEM;
#ifndef FMN_NO_BIG_STACK
  size_t mb = FMN_MT_STACK_MB;
  while ((e = fmn_mt_threads_start(mb)) != 0 && mb / 2 >= FMN_MT_STACK_FLOOR) mb /= 2;
  if (e != 0) mb = 0;
#else
  size_t mb = 0;
#endif
  if (e != 0 && (e = fmn_mt_threads_start(0)) != 0) { errno = e; perror("FMN_WORKERS: pthread_create"); abort(); }
#if !defined(FMN_NO_BIG_STACK) && !defined(FMN_STACK_DEFAULTED)
  if (mb != FMN_MT_STACK_MB) {
    fflush(stdout);
    if (mb != 0) fprintf(stderr, "FMN_STACK_MB: no room for %u workers with stacks of %lu MB; each has %lu MB\n", (unsigned)fmn_mt_nw, (unsigned long)FMN_MT_STACK_MB, (unsigned long)mb);
    else fprintf(stderr, "FMN_STACK_MB: no room for %u workers with stacks of %lu MB; each has the system's default\n", (unsigned)fmn_mt_nw, (unsigned long)FMN_MT_STACK_MB);
  }
#else
  (void)mb;
#endif
}

/* the first spawn (loop thread): how many workers, and start them */
static void fmn_mt_workers_start(void) {
  const char *s;
  long n;
  uint32_t i;
  if (fmn_mt_started) return;
  fmn_mt_started = 1;
  fmn_clock_init();
  fmn_conc_slot();                                                 /* written once here, only read by the workers */
  s = getenv("FMN_WORKERS");
  if (s != NULL && *s != 0) n = strtol(s, NULL, 10);
  else {
#ifdef _WIN32
    long c = (long)GetActiveProcessorCount(0xFFFFu);               /* of all processor groups */
    n = c > 1 ? c - 1 : 0;
#elif defined(_SC_NPROCESSORS_ONLN)
    long c = sysconf(_SC_NPROCESSORS_ONLN);
    n = c > 1 ? c - 1 : 0;
#else
    n = 0;
#endif
  }
  if (fmn_clock_virtual) n = 0;                                    /* FMN_TIME: deterministic virtual time on one thread */
#if defined(__TINYC__) || defined(__wasi__)
  n = 0;                                                           /* tcc: no TLS; WASI: no threads */
#endif
  if (n < 0) n = 0;
  if (n > (long)FMN_MT_MAXW) n = (long)FMN_MT_MAXW;
  if (n == 0) return;
  fmn_mt_ws = (fmn_mt_worker *)calloc((size_t)n, sizeof *fmn_mt_ws);
  if (fmn_mt_ws == NULL) abort();
  fmn_mt_sh_init(n);
  fmn_mt_cond_init(&fmn_mt_left_cv);
  for (i = 0; i < (uint32_t)n; i++) { fmn_mt_cond_init(&fmn_mt_ws[i].cv); pthread_mutex_init(&fmn_mt_ws[i].mu, NULL); }
  fmn_mt_nw = (uint32_t)n;
  fmn_mt_threads_start_all();
}

/* ---- posted bindings (T1-D7) ---- */

typedef struct { fmn_ref proxy; fmn_ref p; uint32_t from, seq; } fmn_mt_proxy;
static fmn_mt_proxy *fmn_mt_px; static size_t fmn_mt_px_cap;      /* loop thread; fmn_mt_nproxy (MtSched's header) entries */

/* fmn_sched_bind_async's first line (MtSched): 1 when the binding was handled here */
static int fmn_mt_bind_hook(void *pp, void *bb) {
  fmn_proc *p = (fmn_proc *)pp;
  fmn_task_bind *b = (fmn_task_bind *)bb;
  fmn_mt_item *it;
  fmn_ref task;
  int iscall;
  if (b == NULL) {                                                 /* a kill: a posted binding is cancelled on the loop thread */
    if (p->timer != FMN_MT_TIMER_POSTED) return 0;
    p->timer = -1;
    __atomic_store_n(&p->posted, FMN_MT_CANCELLED, __ATOMIC_RELEASE);   /* before anybody can see this process dead (fmn_mt_call.h) */
    if (fmn_conc_ending) return 1;                                 /* S3: the teardown: the proxies are freed, no loop runs the cancel */
    it = fmn_mt_item_new(FMN_MI_CANCEL); it->key = p;
    fmn_mt_post_to(0, it);
    return 1;
  }
  if (b->kind == FMN_MT_BIND_WAIT) return 1;                       /* the placeholder: a re-run waits on */
  if (fmn_mt_self == 0 || b->kind == FMN_BIND_SLEEP || b->kind == FMN_BIND_INTERVAL) return 0;
  task = p->root;                                                  /* its count passes to the item */
  iscall = b->kind == FMN_MT_BIND_CALL;
  if (iscall) task = fmn_mt_call_take(task);                       /* T1c-4: the user's C is called on the loop thread */
  p->root = fmn_task_bind_new(FMN_MT_BIND_WAIT, FMN_W_UNIT, FMN_W_UNIT, 0, 0);
  p->timer = FMN_MT_TIMER_POSTED;
  __atomic_store_n(&p->posted, FMN_MT_WAITING, __ATOMIC_RELAXED);  /* the post below publishes it */
#ifdef FMN_RC
  fmn_cross_to(task, 0u);                                          /* to the app's domain */
#endif
  it = fmn_mt_item_new(FMN_MI_BIND); it->ok = iscall;
  it->t = task; FMN_RC_DUP(&p->h); it->p = &p->h; it->seq = p->seq;
  fmn_mt_post_to(0, it);
  return 1;
}

/* fmn_sched_bind's kill (MtSched): an E2 process of another thread is killed by that thread; the killer goes on at once */
static int fmn_mt_ekill_hook(void *pp, void *qq) {
  fmn_proc *p = (fmn_proc *)pp, *q = (fmn_proc *)qq;
  uint32_t home = FMN_MT_HOME_OF_ID(q->id);
  fmn_mt_item *it;
  if (home > fmn_mt_nw) { fprintf(stderr, "internal: a process of thread %u, but there are %u workers\n", (unsigned)home, (unsigned)fmn_mt_nw); abort(); }   /* N5: ids are made by running threads */
  if (home == fmn_mt_self) return 0;
  it = fmn_mt_item_new(FMN_MI_EKILL);
  FMN_RC_DUP(&q->h); it->p = &q->h;
  fmn_mt_post_to(home, it);
  fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
  return 1;
}

/* a proxy's result goes back to its process (fmn_mt_proc_done; loop thread with proxies only) */
static void fmn_mt_proxy_done(void *qq, void *rr) {
  fmn_ref q = (fmn_ref)qq, r = (fmn_ref)rr;
  size_t i;
  fmn_mt_proxy e;
  fmn_mt_item *it;
  for (i = 0; i < fmn_mt_nproxy; i++) if (fmn_mt_px[i].proxy == q) break;
  if (i == fmn_mt_nproxy) return;
  e = fmn_mt_px[i]; fmn_mt_px[i] = fmn_mt_px[--fmn_mt_nproxy];
  it = fmn_mt_item_new(FMN_MI_RESUME);
  it->isref = r->nptr != 0; it->ok = r->tag == FMN_TAG_TASK_SUCCEED; it->w = ((fmn_task_val *)r)->v;
  if (it->isref) {
    FMN_RC_DUP(it->w.p);
#ifdef FMN_RC
    fmn_cross_to(it->w.p, FMN_MT_DOM_OF(e.p));
#endif
  }
  it->p = e.p; it->seq = e.seq;
  FMN_RC_DROP(e.proxy);                                            /* the table's count (the queue holds one while it steps) */
  fmn_mt_post_to(e.from, it);
}

/* the end of an Elm process: a step whose stack is empty (MtSched), on the process's own thread. It gives up its root (the final task
   and its value) and its mailbox here (T1c-3 review M1): its id may be held by another thread, whose drop of the last count must find
   only statics below it, never this thread's local objects */
static void fmn_mt_proc_done(void *pp, void *rr) {
  fmn_proc *p = (fmn_proc *)pp;
  fmn_ref r = (fmn_ref)rr, mbox = p->mbox;
  if (fmn_mt_self == 0 && fmn_mt_nproxy != 0) fmn_mt_proxy_done(p, r);
  p->root = fmn_none(); p->mbox = fmn_none(); p->mtail = NULL;
  FMN_RC_DROP(r); FMN_RC_DROP(mbox);
}

/* FMN_MI_BIND (loop thread): the proxy, a new Elm process of the app's domain whose root starts the binding */
static void fmn_mt_proxy_start(fmn_mt_item *it) {
  fmn_ref q;
  if (fmn_mt_nproxy == fmn_mt_px_cap) {
    size_t cap = fmn_mt_px_cap == 0 ? 8 : fmn_mt_px_cap * 2;
    fmn_mt_proxy *t = (fmn_mt_proxy *)realloc(fmn_mt_px, cap * sizeof *t);
    if (t == NULL) abort();
    fmn_mt_px = t; fmn_mt_px_cap = cap;
  }
  FMN_MT_DOM_PUSH(0u);
  q = fmn_proc_new(fmn_mt_start_task(it->t, (fmn_proc *)it->p, it->ok)); it->t = NULL;
  fmn_mt_px[fmn_mt_nproxy].proxy = q; fmn_mt_px[fmn_mt_nproxy].p = it->p; it->p = NULL;
  fmn_mt_px[fmn_mt_nproxy].from = it->from; fmn_mt_px[fmn_mt_nproxy].seq = it->seq;
  fmn_mt_nproxy++;
  FMN_RC_DUP(q);
  fmn_sched_enqueue(q);                                            /* queued (items run with fmn_sched_working set) */
  FMN_MT_DOM_POP();
}

/* FMN_MI_CANCEL (loop thread): the waiting process was killed: its proxy is killed (an extern's cancel runs), its count goes back */
static void fmn_mt_proxy_cancel(fmn_mt_item *it) {
  size_t i;
  fmn_mt_proxy e;
  fmn_proc *q;
  fmn_ref root, stack;
  fmn_mt_item *back;
  for (i = 0; i < fmn_mt_nproxy; i++) if (fmn_mt_px[i].p == (fmn_ref)it->key && fmn_mt_px[i].from == it->from) break;
  if (i == fmn_mt_nproxy) return;                                  /* done already: its result is on the way and will be ignored */
  e = fmn_mt_px[i]; fmn_mt_px[i] = fmn_mt_px[--fmn_mt_nproxy];
  FMN_MT_DOM_PUSH(0u);
  q = (fmn_proc *)e.proxy;
  if (q->timer >= 0) fmn_sched_bind_async(q, NULL);
  q->seq++;
  root = q->root; stack = q->stack;
  q->root = fmn_none(); q->stack = fmn_none();
  FMN_RC_DROP(root); FMN_RC_DROP(stack);
  FMN_RC_DROP(e.proxy);
  FMN_MT_DOM_POP();
  back = fmn_mt_item_new(FMN_MI_RESUME);                           /* seq moved on there: only the count goes back */
  back->p = e.p; back->seq = e.seq; back->w = FMN_W_UNIT;
  fmn_mt_post_to(e.from, back);
}

/* teardown (loop thread, after the join): proxies still pending (the end after Cli.exit) */
static void fmn_mt_proxies_free(void) {
  while (fmn_mt_nproxy > 0) { fmn_mt_nproxy--; FMN_RC_DROP(fmn_mt_px[fmn_mt_nproxy].proxy); FMN_RC_DROP(fmn_mt_px[fmn_mt_nproxy].p); }
  free(fmn_mt_px); fmn_mt_px = NULL; fmn_mt_px_cap = 0;
}
