/* fic_mt_work.h -- T1c-3 (docs/T1C-REFRESH.md sections 2 and 4; docs/notes/T1C-3.md): the workers of an MT program. Not a header of its
 * own: fic_conc.h includes it, before fic_mt_conc.h, when FIC_MT is defined; fic_mt_deliver.h (later in fic_conc.h) holds the work the
 * items below stand for.
 *
 * Threads. The loop thread (number 0) runs main, the app's domain (update, every effect manager, ports, every Elm process of the app)
 * and fic_loop.h's wait; FIC_WORKERS=n worker threads (1..n; default: cores minus one; 0 runs every domain on the loop thread, as T1c-2)
 * are made at the first spawn. FIC_TIME (the virtual clock) and tcc force 0. A domain (a Concurrent process with the Elm processes it
 * starts) gets its thread at its first step and never moves: until then it waits in the shared queue, from which idle workers take the
 * oldest (MT-F2, fic_mt_shared.h; FIC_MT_PIN=1: pinned at its spawn, round robin over the workers, fic_mt_place). The scheduler state (run queue, timer
 * heap, the process being stepped, the drop and walk stacks, the pool) is thread local (Ficus.Mono.MtSched's TLS patch), so each worker
 * runs fic_sched.h's own stepping code on its own queue. An E2 process's id says its thread: id = guid * FIC_MT_HOMES + thread.
 *
 * The rule. Only the thread of a domain touches the domain's local parts: its processes, the mailbox and `waiting` of its record, and it
 * alone writes the record's `state` and exit value (the record itself is shared, so any domain may count it). An operation of another
 * thread on them is posted to that thread as an item: a send, a spawn (the process is made by its own thread), a kill, the wake of a
 * waiter, a binding result. The exception is await (MT-F1, fic_mt_await.h): the waiter list is atomic, any thread puts a waiter on it,
 * and one that finds the list closed reads the exit value. So an await never waits for what else the thread of the process does. An item to
 * a worker goes to its inbox (mutex FIFO, condition variable); an item to the loop thread goes through fic_post (fic_loop.h), which
 * wakes the loop's poll. Items arrive in the order they were posted. So a message that a process sent before its end is delivered before
 * the wake of the receiver's await (a waiter that finds the end by itself posts that wake to its own thread), and an await after a kill
 * from one domain gives Killed unless the process ended before the kill arrived. An operation whose target is on the running
 * thread is done at once, as in T1c-2 (FIC_WORKERS=0 does everything at once).
 *
 * A worker's turn: take every item of the inbox (run with fic_sched_working set, so a wake only queues), fire the due timers, then run
 * the queue for at most FIC_MT_BUDGET steps (the budget patch: fic_mt_more) and look at the inbox again. Between the timers and the run it
 * takes a process from the shared queue when it has nothing to run. No preemption inside a step.
 * With nothing to do it waits on its condition variable, until its next timer if it has one.
 *
 * The end (T1-D13). fic_mt_busy_n = the workers that are active (an item taken and not yet idle again, a queued process or a timer)
 * plus the items in flight to workers. A worker that goes idle with no timer and an empty inbox decrements it; at zero it posts a
 * wake to the loop thread, whose run (Loop's patch, MtSched) ends only when its own sources are done, fic_mt_busy_n is zero and a
 * last drain of the posts ran nothing. Then fic_platform_teardown first stops and joins the workers (the join is the happens-before
 * of the teardown, which runs on the loop thread as T1a's), and frees what was still in an inbox.
 *
 * Posted bindings (T1-D7). On a worker, sleep, Time.now/here/zone, Process.spawn and Concurrent's operations run locally; any other
 * binding (an asynchronous extern task, a host binding) is posted to the loop thread (fic_mt_bind_hook): the process waits in a
 * placeholder binding (FIC_MT_BIND_WAIT, timer FIC_MT_TIMER_POSTED), the binding crosses to the app's domain and runs there as a
 * stand-in Elm process (a "proxy"); when the proxy ends (a succeed or fail with an empty stack: fic_mt_proxy_done) its value crosses
 * back and resumes the process (FIC_MI_RESUME, ignored if the process was killed meanwhile: its seq moved on). The proxy's first step
 * claims the binding (fic_mt_call.h): one whose process was killed before that is never started. A kill of the waiting
 * process posts FIC_MI_CANCEL, which kills the proxy (an extern's cancel runs). An E2 Process.kill of a process of another thread is
 * posted to that thread (FIC_MI_EKILL). T1c-4: a synchronous extern task of the user's C is posted the same way (fic_mt_call.h). */
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <unistd.h>

#define FIC_MT_MAXW 255u                 /* threads are numbered in an id: below FIC_MT_HOMES */
#ifndef FIC_MT_BUDGET
#  define FIC_MT_BUDGET 64               /* the steps a worker runs before it looks at its inbox again */
#endif
#define FIC_MT_TIMER_POSTED 8            /* fic_proc.timer of a process whose binding was posted (>= 0: kills cancel; < FIC_FFIA_BASE) */
#define FIC_MT_BIND_WAIT 96u             /* the placeholder binding it waits in (never runs) */
#define FIC_MT_BIND_CALL 97u             /* a synchronous extern task of the user's C, stepped by a worker (fic_mt_call.h) */
FIC_STATIC_ASSERT(FIC_TAG_PROC == FIC_MT_TAG_PROC, proc_tag_mt);      /* the crossing walk knows the tag (fic_mt_cross.h, M1) */
#define FIC_MT_HOME_OF_ID(id) ((uint32_t)(((id) >= 0 ? (id) : -(id) - 1) % FIC_MT_HOMES))

enum { FIC_MI_SEND, FIC_MI_SPAWN, FIC_MI_KILL, FIC_MI_WAKE, FIC_MI_BIND, FIC_MI_RESUME, FIC_MI_CANCEL, FIC_MI_EKILL };

/* an item: c, p and t are counted references or NULL, w is counted when isref; key is a plain pointer (never counted) */
typedef struct fic_mt_item {
  struct fic_mt_item *next;
  uint32_t kind, from, seq;
  int isref, ok;
  fic_ref c;          /* a record (send, spawn, kill) */
  fic_ref p;          /* a process (wake, bind, resume, ekill) or the body of a spawn */
  fic_ref t;          /* the task of a posted binding */
  fic_word w;         /* a message, an exit value, a binding's result */
  void *key;          /* cancel: the waiting process (the proxy table holds its count); a spawn in the shared queue: fic_mt_shared.h */
  double at;          /* a spawn in the shared queue: when it came */
} fic_mt_item;

typedef struct {
  fic_mt_thread th;
  pthread_mutex_t mu; pthread_cond_t cv;
  fic_mt_item *head, *tail;
  int waiting;
  uint32_t idle, live;                           /* MT-F2 (fic_mt_shared.h), atomic: marked idle; the living processes at home here */
  size_t ran;                                    /* MT-F2: the steps run while a process waited in the shared queue */
  fic_ref *rq; size_t rq_head, rq_len, rq_cap;   /* left by a worker that stopped: its run queue and its timers, dropped by the loop */
  fic_timer *tm; size_t tm_len;                  /* thread after the join (fic_mt_left_drop) */
} fic_mt_worker;

static fic_mt_worker *fic_mt_ws;
static uint32_t fic_mt_nw;                       /* the workers (0: every domain on the loop thread) */
static int fic_mt_started;                       /* decided at the first spawn (loop thread) */
static uint32_t fic_mt_rr;                       /* round robin of the placement (atomic) */
static int64_t fic_mt_busy_n;                    /* atomic: active workers + items in flight to workers */
static size_t fic_mt_n_spawned, fic_mt_n_sent, fic_mt_n_dropped;   /* atomic; folded into fic_conc_n_* at the end */
static pthread_mutex_t fic_mt_left_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fic_mt_left_cv;
static uint32_t fic_mt_left_n;                   /* under fic_mt_left_mu: the workers that have left (fic_mt_stop.h) */

/* MT-F2 (fic_mt_shared.h) */
#define FIC_MT_UNSTARTED 0xFFFFFFFFu     /* fic_cproc.home of a process that no worker has taken yet */
#define FIC_MT_HOME(c) __atomic_load_n(&(c)->home, __ATOMIC_ACQUIRE)
static void fic_mt_sh_init(void);
static int fic_mt_sh_waits(void);
static double fic_mt_sh_sleep(fic_mt_worker *w);
static void fic_mt_sh_awake(fic_mt_worker *w);
static fic_mt_item *fic_mt_sh_take(fic_mt_worker *w, fic_mt_item **kept);

static void fic_mt_deliver(fic_mt_item *it);
static void fic_mt_do_send(fic_cproc *c, fic_word m, int isref);
static void fic_mt_do_spawn(fic_cproc *c, fic_ref body);
static void fic_mt_do_kill(fic_cproc *c);
static void fic_mt_proxies_free(void);
static void fic_mt_worker_left(void);
#ifdef FIC_HOST_RX
static int fic_mt_rx_hold(fic_mt_item *it);
#endif
static fic_ref fic_mt_call_take(fic_ref bind);
static fic_ref fic_mt_start_task(fic_ref what, fic_proc *p, int iscall);
enum { FIC_MT_WAITING, FIC_MT_STARTED, FIC_MT_CANCELLED };         /* fic_proc.posted, atomic: the claim on a posted binding (fic_mt_call.h) */

static fic_mt_item *fic_mt_item_new(uint32_t kind) {
  fic_mt_item *it = (fic_mt_item *)calloc(1, sizeof *it);
  if (it == NULL) abort();
  it->kind = kind; it->from = fic_mt_self;
  return it;
}
static void fic_mt_item_drop(fic_mt_item *it) {                     /* an item that is not run (the end after Cli.exit) */
  if (it->c != NULL) FIC_RC_DROP(it->c);
  if (it->p != NULL) FIC_RC_DROP(it->p);
  if (it->t != NULL) FIC_RC_DROP(it->t);
  if (it->isref) FIC_RC_DROP(it->w.p);
  free(it);
}

static void fic_mt_nop(void *env) { (void)env; }

/* run items (a chain), with the scheduler only queueing; counted: items of a worker's inbox (fic_mt_busy_n) */
static void fic_mt_run_items(fic_mt_item *it, int counted) {
  int prev = fic_sched_working;
  fic_sched_working = 1;
  while (it != NULL) {
    fic_mt_item *next = it->next;
    fic_mt_deliver(it);
    free(it);
    if (counted) __atomic_sub_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL);
    it = next;
  }
  fic_sched_working = prev;
}
/* an item posted to the loop thread (fic_post: at the top of a later turn, outside every step): run, then the queue */
static void fic_mt_loop_item(void *env) {
  fic_mt_item *it = (fic_mt_item *)env;
  it->next = NULL;
#ifdef FIC_HOST_RX
  if (fic_mt_rx_hold(it)) return;                                  /* T1c-4: a slice left work queued (fic_mt_rx.h) */
#endif
  fic_mt_run_items(it, 0);
  if (!fic_sched_working) fic_sched_enqueue(NULL);
}

/* post an item to thread t (any thread) */
static void fic_mt_post_to(uint32_t t, fic_mt_item *it) {
  fic_mt_worker *w;
  it->next = NULL;
  if (t == 0) { if (fic_post(fic_mt_loop_item, it) != 0) abort(); return; }
  w = &fic_mt_ws[t - 1];
  __atomic_add_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL);         /* before it can be seen: the count never misses an item */
  pthread_mutex_lock(&w->mu);
  if (w->tail != NULL) w->tail->next = it; else w->head = it;
  w->tail = it;
  if (w->waiting) pthread_cond_signal(&w->cv);
  pthread_mutex_unlock(&w->mu);
}

/* the thread of a new domain */
static uint32_t fic_mt_place(void) {
  return fic_mt_nw == 0 ? 0u : 1u + __atomic_fetch_add(&fic_mt_rr, 1u, __ATOMIC_RELAXED) % fic_mt_nw;
}

/* MtSched's end rule: work on the workers or on its way there */
static int fic_mt_busy(void) { return __atomic_load_n(&fic_mt_busy_n, __ATOMIC_ACQUIRE) != 0; }

/* a worker's due timers: fic_sched_run_timers's work (a sleep's resume, an interval's re-arm and task), on the real clock */
static void fic_mt_timers(void) {
  int prev = fic_sched_working;
  fic_sched_working = 1;
  while (fic_tm_len != 0 && fic_tm[0].deadline <= fic_loop_now()) {
    fic_timer t = fic_tm_pop_at(0);
    FIC_MT_DOM_PUSH_OF(t.proc);
    /* (written unlike fic_sched.h's text: the patches of Ficus.Mono.MtSched and the others find their anchors once) */
    if (t.task == NULL) {                                           /* a sleep: resume the process with () */
      fic_proc *sp = (fic_proc *)t.proc;
      sp->timer = -1;
      if (sp->root != FIC_NONE && sp->root->tag == FIC_TAG_TASK_BIND) fic_sched_resume(sp, fic_task_succeed(FIC_W_UNIT, 0));
      FIC_RC_DROP(&sp->h);
    }
    else {                                                          /* an interval: re-arm, then spawn the task */
      fic_ref task = t.task, q;
      fic_tm[fic_tm_len] = t; fic_tm[fic_tm_len].deadline = fic_loop_now() + t.period; fic_tm[fic_tm_len].seq = fic_tm_seq++;
      fic_tm_up(fic_tm_len++);
      FIC_RC_DUP(task);
      q = fic_sched_raw_spawn(task); FIC_RC_DROP(q);
    }
    FIC_MT_DOM_POP();
  }
  fic_sched_working = prev;
}

/* wait on the worker's condition variable until the loop time `deadline` (ms; the monotonic clock: real time only) */
static void fic_mt_wait_until(fic_mt_worker *w, double deadline) { fic_mt_cond_until(&w->cv, &w->mu, fic_clock_base + deadline); }

/* the loop thread, after the join, under FIC_MT_DOM_ALL: the run queue and the timers a worker left. The records of fic_conc.h hold their
   processes until fic_conc_teardown, which finds no timer of them any more and gives up their roots */
static void fic_mt_left_drop(fic_mt_worker *w) {
  size_t i;
  for (i = 0; i < w->rq_len; i++) FIC_RC_DROP(w->rq[(w->rq_head + i) % w->rq_cap]);
  for (i = w->tm_len; i > 0; i--) { FIC_RC_DROP(w->tm[i - 1].proc); if (w->tm[i - 1].task != NULL) FIC_RC_DROP(w->tm[i - 1].task); }
  free(w->rq); free(w->tm);
  w->rq = NULL; w->tm = NULL; w->rq_len = w->tm_len = 0;
}

static void *fic_mt_worker_main(void *arg) {
  uint32_t me = (uint32_t)(uintptr_t)arg;
  fic_mt_worker *w = &fic_mt_ws[me - 1];
  int active = 0;
  fic_mt_self = me;
#ifdef FIC_MT_LAZY_ME_SET
  FIC_MT_LAZY_ME_SET(me);                                          /* fic_mt_lazy.h */
#endif
  for (;;) {
    fic_mt_item *it, *kept = NULL;
    pthread_mutex_lock(&w->mu);
    for (;;) {
      double from;
      if (__atomic_load_n(&fic_mt_stop_flag, __ATOMIC_ACQUIRE)) break;
      if (w->head != NULL || fic_rq_len != 0) break;
      from = fic_mt_sh_sleep(w);                                   /* MT-F2: marked idle; is there a process to take? */
      if (from < 0) break;
      if (fic_tm_len != 0) {
        double due = fic_tm[0].deadline;
        if (due <= fic_loop_now()) break;
        if (from != 0 && from - fic_clock_base < due) due = from - fic_clock_base;
        w->waiting = 1; fic_mt_wait_until(w, due); w->waiting = 0;
      } else if (from != 0) {
        w->waiting = 1; fic_mt_wait_until(w, from - fic_clock_base); w->waiting = 0;
      } else {
        if (active) {                                              /* idle: nothing queued, no timer, an empty inbox */
          active = 0;
          if (__atomic_sub_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL) == 0) fic_post(fic_mt_nop, NULL);   /* the loop decides the end */
        }
        w->waiting = 1; pthread_cond_wait(&w->cv, &w->mu); w->waiting = 0;
      }
    }
    if (__atomic_load_n(&fic_mt_stop_flag, __ATOMIC_ACQUIRE)) { pthread_mutex_unlock(&w->mu); break; }   /* the inbox is the stopper's */
    it = w->head; w->head = w->tail = NULL;
    pthread_mutex_unlock(&w->mu);
    fic_mt_sh_awake(w);
    if (it != NULL) {
      if (!active) { active = 1; __atomic_add_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL); }
      fic_mt_run_items(it, 1);
    }
    fic_mt_timers();
    if (!fic_mt_sh_waits()) w->ran = 0;
    else if ((it = fic_mt_sh_take(w, &kept)) != NULL) {            /* MT-F2: this thread is the home of the process from now on */
      if (!active) { active = 1; __atomic_add_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL); }
      fic_mt_run_items(it, 1);                                     /* made, and counted off */
      fic_mt_run_items(kept, 0);                                   /* what was sent to it before, and a kill */
    }
    if (fic_rq_len != 0) {
      fic_mt_left = FIC_MT_BUDGET; fic_sched_enqueue(NULL);
      w->ran += FIC_MT_BUDGET - fic_mt_left; fic_mt_left = (size_t)-1;
    }
  }
  /* stopped: what is still queued or timed is left to the loop thread (T1c-3 review RM1). While any worker runs, a process that is only
     abandoned keeps its home's count, so a holder of its id on another thread is never the last one: that one would walk its root and
     stack, this thread's local objects, beside this thread */
  w->rq = fic_rq; w->rq_head = fic_rq_head; w->rq_len = fic_rq_len; w->rq_cap = fic_rq_cap;
  w->tm = fic_tm; w->tm_len = fic_tm_len;
  if (active) __atomic_sub_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL);
  fic_mt_thread_end();
  fic_mt_worker_left();
  return NULL;
}

/* T1c-4: the stacks of the workers. A domain can land on any of them, so all have one size. Asked for first: the stack of main
   (FIC_STACK_MB, fic_rt.h: address space only), so a recursion that the program thread can do a worker can do too; 64 MB where a pointer has
   32 bits and the user set no FIC_STACK_MB. When the workers cannot all have it (an address space limit, strict overcommit), or nothing
   would be left for the heap (FIC_MT_STACK_SPARE), all of them are ended and the half is tried, down to 64 MB, then the system's default.
   A new worker waits at the gate, before it touches any state of the runtime, until all are there */
#ifndef FIC_MT_STACK_MB
#  if defined(FIC_STACK_DEFAULTED) && UINTPTR_MAX <= 0xFFFFFFFFu
#    define FIC_MT_STACK_MB 64
#  else
#    define FIC_MT_STACK_MB FIC_STACK_MB
#  endif
#endif
#define FIC_MT_STACK_FLOOR 64                                        /* MB */
#define FIC_MT_STACK_SPARE ((size_t)256 << 20)                       /* address space that must be left (tried with one malloc, not touched) */
static pthread_mutex_t fic_mt_gate_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fic_mt_gate_cv = PTHREAD_COND_INITIALIZER;
static int fic_mt_gate;                                              /* under the mutex: 0 wait, 1 run, 2 end */
static void *fic_mt_worker_entry(void *arg) {
  int g;
  pthread_mutex_lock(&fic_mt_gate_mu);
  while ((g = fic_mt_gate) == 0) pthread_cond_wait(&fic_mt_gate_cv, &fic_mt_gate_mu);
  pthread_mutex_unlock(&fic_mt_gate_mu);
  return g == 1 ? fic_mt_worker_main(arg) : NULL;
}
static void fic_mt_gate_set(int g) {
  pthread_mutex_lock(&fic_mt_gate_mu);
  fic_mt_gate = g;
  pthread_cond_broadcast(&fic_mt_gate_cv);
  pthread_mutex_unlock(&fic_mt_gate_mu);
}
/* all workers with stacks of `mb` MB (0: the system's default), or none: 0, or the error */
static int fic_mt_threads_start(size_t mb) {
#ifdef _WIN32
  uint32_t i, k;
  int e = 0;
  fic_mt_gate_set(0);
  for (i = 0; i < fic_mt_nw; i++) if ((e = fic_mt_thread_start(&fic_mt_ws[i].th, mb, fic_mt_worker_entry, (void *)(uintptr_t)(i + 1))) != 0) break;
#else
  pthread_attr_t at;
  uint32_t i, k;
  int e = pthread_attr_init(&at);
  if (e != 0) return e;
  if (mb != 0) e = mb > (size_t)-1 >> 20 ? EINVAL : pthread_attr_setstacksize(&at, mb << 20);
  fic_mt_gate_set(0);
  for (i = 0; e == 0 && i < fic_mt_nw; i++) {
    e = pthread_create(&fic_mt_ws[i].th, &at, fic_mt_worker_entry, (void *)(uintptr_t)(i + 1));
    if (e != 0) break;
  }
  pthread_attr_destroy(&at);
#endif
  if (e == 0 && mb != 0) {
    void *volatile spare = malloc(FIC_MT_STACK_SPARE);               /* volatile: gcc -O2 takes a malloc that is only freed as done, and drops it */
    if (spare == NULL) e = ENOMEM;
    free(spare);
  }
  fic_mt_gate_set(e == 0 ? 1 : 2);
#ifdef _WIN32
  if (e != 0) for (k = 0; k < i; k++) fic_mt_thread_join(fic_mt_ws[k].th);
#else
  if (e != 0) for (k = 0; k < i; k++) pthread_join(fic_mt_ws[k].th, NULL);
#endif
  return e;
}
static void fic_mt_threads_start_all(void) {
  int e = ENOMEM;
#ifndef FIC_NO_BIG_STACK
  size_t mb = FIC_MT_STACK_MB;
  while ((e = fic_mt_threads_start(mb)) != 0 && mb / 2 >= FIC_MT_STACK_FLOOR) mb /= 2;
  if (e != 0) mb = 0;
#else
  size_t mb = 0;
#endif
  if (e != 0 && (e = fic_mt_threads_start(0)) != 0) { errno = e; perror("FIC_WORKERS: pthread_create"); abort(); }
#if !defined(FIC_NO_BIG_STACK) && !defined(FIC_STACK_DEFAULTED)
  if (mb != FIC_MT_STACK_MB) {
    fflush(stdout);
    if (mb != 0) fprintf(stderr, "FIC_STACK_MB: no room for %u workers with stacks of %lu MB; each has %lu MB\n", (unsigned)fic_mt_nw, (unsigned long)FIC_MT_STACK_MB, (unsigned long)mb);
    else fprintf(stderr, "FIC_STACK_MB: no room for %u workers with stacks of %lu MB; each has the system's default\n", (unsigned)fic_mt_nw, (unsigned long)FIC_MT_STACK_MB);
  }
#else
  (void)mb;
#endif
}

/* the first spawn (loop thread): how many workers, and start them */
static void fic_mt_workers_start(void) {
  const char *s;
  long n;
  uint32_t i;
  if (fic_mt_started) return;
  fic_mt_started = 1;
  fic_clock_init();
  fic_conc_slot();                                                 /* written once here, only read by the workers */
  s = getenv("FIC_WORKERS");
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
  if (fic_clock_virtual) n = 0;                                    /* FIC_TIME: deterministic virtual time on one thread */
#if defined(__TINYC__) || defined(__wasi__)
  n = 0;                                                           /* tcc: no TLS; WASI: no threads */
#endif
  if (n < 0) n = 0;
  if (n > (long)FIC_MT_MAXW) n = (long)FIC_MT_MAXW;
  if (n == 0) return;
  fic_mt_ws = (fic_mt_worker *)calloc((size_t)n, sizeof *fic_mt_ws);
  if (fic_mt_ws == NULL) abort();
  fic_mt_sh_init();
  fic_mt_cond_init(&fic_mt_left_cv);
  for (i = 0; i < (uint32_t)n; i++) { fic_mt_cond_init(&fic_mt_ws[i].cv); pthread_mutex_init(&fic_mt_ws[i].mu, NULL); }
  fic_mt_nw = (uint32_t)n;
  fic_mt_threads_start_all();
}

/* ---- posted bindings (T1-D7) ---- */

typedef struct { fic_ref proxy; fic_ref p; uint32_t from, seq; } fic_mt_proxy;
static fic_mt_proxy *fic_mt_px; static size_t fic_mt_px_cap;      /* loop thread; fic_mt_nproxy (MtSched's header) entries */

/* fic_sched_bind_async's first line (MtSched): 1 when the binding was handled here */
static int fic_mt_bind_hook(void *pp, void *bb) {
  fic_proc *p = (fic_proc *)pp;
  fic_task_bind *b = (fic_task_bind *)bb;
  fic_mt_item *it;
  fic_ref task;
  int iscall;
  if (b == NULL) {                                                 /* a kill: a posted binding is cancelled on the loop thread */
    if (p->timer != FIC_MT_TIMER_POSTED) return 0;
    p->timer = -1;
    __atomic_store_n(&p->posted, FIC_MT_CANCELLED, __ATOMIC_RELEASE);   /* before anybody can see this process dead (fic_mt_call.h) */
    if (fic_conc_ending) return 1;                                 /* S3: the teardown: the proxies are freed, no loop runs the cancel */
    it = fic_mt_item_new(FIC_MI_CANCEL); it->key = p;
    fic_mt_post_to(0, it);
    return 1;
  }
  if (b->kind == FIC_MT_BIND_WAIT) return 1;                       /* the placeholder: a re-run waits on */
  if (fic_mt_self == 0 || b->kind == FIC_BIND_SLEEP || b->kind == FIC_BIND_INTERVAL) return 0;
  task = p->root;                                                  /* its count passes to the item */
  iscall = b->kind == FIC_MT_BIND_CALL;
  if (iscall) task = fic_mt_call_take(task);                       /* T1c-4: the user's C is called on the loop thread */
  p->root = fic_task_bind_new(FIC_MT_BIND_WAIT, FIC_W_UNIT, FIC_W_UNIT, 0, 0);
  p->timer = FIC_MT_TIMER_POSTED;
  __atomic_store_n(&p->posted, FIC_MT_WAITING, __ATOMIC_RELAXED);  /* the post below publishes it */
#ifdef FIC_RC
  fic_cross_to(task, 0u);                                          /* to the app's domain */
#endif
  it = fic_mt_item_new(FIC_MI_BIND); it->ok = iscall;
  it->t = task; FIC_RC_DUP(&p->h); it->p = &p->h; it->seq = p->seq;
  fic_mt_post_to(0, it);
  return 1;
}

/* fic_sched_bind's kill (MtSched): an E2 process of another thread is killed by that thread; the killer goes on at once */
static int fic_mt_ekill_hook(void *pp, void *qq) {
  fic_proc *p = (fic_proc *)pp, *q = (fic_proc *)qq;
  uint32_t home = FIC_MT_HOME_OF_ID(q->id);
  fic_mt_item *it;
  if (home > fic_mt_nw) { fprintf(stderr, "internal: a process of thread %u, but there are %u workers\n", (unsigned)home, (unsigned)fic_mt_nw); abort(); }   /* N5: ids are made by running threads */
  if (home == fic_mt_self) return 0;
  it = fic_mt_item_new(FIC_MI_EKILL);
  FIC_RC_DUP(&q->h); it->p = &q->h;
  fic_mt_post_to(home, it);
  fic_sched_resume(p, fic_task_succeed(FIC_W_UNIT, 0));
  return 1;
}

/* a proxy's result goes back to its process (fic_mt_proc_done; loop thread with proxies only) */
static void fic_mt_proxy_done(void *qq, void *rr) {
  fic_ref q = (fic_ref)qq, r = (fic_ref)rr;
  size_t i;
  fic_mt_proxy e;
  fic_mt_item *it;
  for (i = 0; i < fic_mt_nproxy; i++) if (fic_mt_px[i].proxy == q) break;
  if (i == fic_mt_nproxy) return;
  e = fic_mt_px[i]; fic_mt_px[i] = fic_mt_px[--fic_mt_nproxy];
  it = fic_mt_item_new(FIC_MI_RESUME);
  it->isref = r->nptr != 0; it->ok = r->tag == FIC_TAG_TASK_SUCCEED; it->w = ((fic_task_val *)r)->v;
  if (it->isref) {
    FIC_RC_DUP(it->w.p);
#ifdef FIC_RC
    fic_cross_to(it->w.p, FIC_MT_DOM_OF(e.p));
#endif
  }
  it->p = e.p; it->seq = e.seq;
  FIC_RC_DROP(e.proxy);                                            /* the table's count (the queue holds one while it steps) */
  fic_mt_post_to(e.from, it);
}

/* the end of an Elm process: a step whose stack is empty (MtSched), on the process's own thread. It gives up its root (the final task
   and its value) and its mailbox here (T1c-3 review M1): its id may be held by another thread, whose drop of the last count must find
   only statics below it, never this thread's local objects */
static void fic_mt_proc_done(void *pp, void *rr) {
  fic_proc *p = (fic_proc *)pp;
  fic_ref r = (fic_ref)rr, mbox = p->mbox;
  if (fic_mt_self == 0 && fic_mt_nproxy != 0) fic_mt_proxy_done(p, r);
  p->root = fic_none(); p->mbox = fic_none(); p->mtail = NULL;
  FIC_RC_DROP(r); FIC_RC_DROP(mbox);
}

/* FIC_MI_BIND (loop thread): the proxy, a new Elm process of the app's domain whose root starts the binding */
static void fic_mt_proxy_start(fic_mt_item *it) {
  fic_ref q;
  if (fic_mt_nproxy == fic_mt_px_cap) {
    size_t cap = fic_mt_px_cap == 0 ? 8 : fic_mt_px_cap * 2;
    fic_mt_proxy *t = (fic_mt_proxy *)realloc(fic_mt_px, cap * sizeof *t);
    if (t == NULL) abort();
    fic_mt_px = t; fic_mt_px_cap = cap;
  }
  FIC_MT_DOM_PUSH(0u);
  q = fic_proc_new(fic_mt_start_task(it->t, (fic_proc *)it->p, it->ok)); it->t = NULL;
  fic_mt_px[fic_mt_nproxy].proxy = q; fic_mt_px[fic_mt_nproxy].p = it->p; it->p = NULL;
  fic_mt_px[fic_mt_nproxy].from = it->from; fic_mt_px[fic_mt_nproxy].seq = it->seq;
  fic_mt_nproxy++;
  FIC_RC_DUP(q);
  fic_sched_enqueue(q);                                            /* queued (items run with fic_sched_working set) */
  FIC_MT_DOM_POP();
}

/* FIC_MI_CANCEL (loop thread): the waiting process was killed: its proxy is killed (an extern's cancel runs), its count goes back */
static void fic_mt_proxy_cancel(fic_mt_item *it) {
  size_t i;
  fic_mt_proxy e;
  fic_proc *q;
  fic_ref root, stack;
  fic_mt_item *back;
  for (i = 0; i < fic_mt_nproxy; i++) if (fic_mt_px[i].p == (fic_ref)it->key && fic_mt_px[i].from == it->from) break;
  if (i == fic_mt_nproxy) return;                                  /* done already: its result is on the way and will be ignored */
  e = fic_mt_px[i]; fic_mt_px[i] = fic_mt_px[--fic_mt_nproxy];
  FIC_MT_DOM_PUSH(0u);
  q = (fic_proc *)e.proxy;
  if (q->timer >= 0) fic_sched_bind_async(q, NULL);
  q->seq++;
  root = q->root; stack = q->stack;
  q->root = fic_none(); q->stack = fic_none();
  FIC_RC_DROP(root); FIC_RC_DROP(stack);
  FIC_RC_DROP(e.proxy);
  FIC_MT_DOM_POP();
  back = fic_mt_item_new(FIC_MI_RESUME);                           /* seq moved on there: only the count goes back */
  back->p = e.p; back->seq = e.seq; back->w = FIC_W_UNIT;
  fic_mt_post_to(e.from, back);
}

/* teardown (loop thread, after the join): proxies still pending (the end after Cli.exit) */
static void fic_mt_proxies_free(void) {
  while (fic_mt_nproxy > 0) { fic_mt_nproxy--; FIC_RC_DROP(fic_mt_px[fic_mt_nproxy].proxy); FIC_RC_DROP(fic_mt_px[fic_mt_nproxy].p); }
  free(fic_mt_px); fic_mt_px = NULL; fic_mt_px_cap = 0;
}
