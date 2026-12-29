/* fmn_conc.h -- Firmiana T1a: the kernels of the `Concurrent` module (overlay/Concurrent.elm; docs/attach/T1A-NOTES.md;
 * docs/T1-THREADING-DESIGN.md T1-D2 to T1-D6, T1-D13, T1-D14) on the E2 scheduler (runtime/fmn_sched.h), green processes. Native
 * builds run them on worker threads (fmn_mt_conc.h); WebAssembly and tcc builds have one thread.
 * The JavaScript twin is runtime/fmn_conc.js (same rules; the differential reference).
 * Emitted after fmn_sched.h only by programs that reach a kernel of Concurrent; such a program gets fmn_sched.h with three checked
 * text patches (Firmiana.Mono.Concurrent.patchSched): the run queue's pick is fmn_conc_pick, the process being stepped is kept in
 * fmn_conc_cur_p, and fmn_platform_teardown starts with fmn_conc_teardown. Every other program gets fmn_sched.h unchanged.
 *
 * Objects. A Concurrent process is a record (fmn_cproc) beside its E2 process (fmn_proc): the handles Pid, Address and Mailbox are all
 * this record. Its mailbox is its own FIFO chain of fmn_mail (kind SELF, `a` the message word), not the E2 process's mbox: a message to
 * an E2 process re-runs the binding it waits in (E2 = Elm's rawSend), which a sleeping Concurrent process must not see. The E2 mbox only
 * gets one wake mail per block. A Channel is a record of kind channel (no process): its queue holds the messages the effect manager has
 * not yet delivered; a send to it queues the message and sends the record to the manager as a self message (through the router that
 * the manager gave with `attach`). Only the owner of a mailbox may receive from it (O8), so at most one process waits on a mailbox.
 *
 * Blocking. `receive`, `receiveWithin` and `await` return the E2 receive task (FMN_TAG_TASK_RECEIVE) whose router is a fmn_conc_router:
 * the step stops on it while the E2 mbox is empty; the wake mail makes fmn_sched_receive call the onSelfMsg of the manager slot
 * FMN_CONC_MGR (a slot above every real manager; fmn_nmgr never reaches it), fmn_conc_on_self, which continues the process.
 * receiveWithin arms an E2 interval timer for the waiting process whose task (run as a process when it fires) wakes it with `nothing`;
 * a message first cancels the timer. The epoch makes a stale timeout a no-op.
 *
 * The operations that complete at once (spawn, send, kill, and receive, receiveWithin, await that need not wait) are a task
 * `andThen op (succeed ())` whose callback op does the work when the process reaches it: the process does not yield (rule R1).
 *
 * Registry (T1-D13): every record from its creation to the end of the program (ended ones are swept when nothing else holds them), so
 * cycles through handles in mailboxes, stacks and exit values are broken at the end: fmn_conc_teardown kills what still runs, wakes
 * nobody, drops mailboxes, waiters and exit values, then the records and the router.
 *
 * FMN_SCHED_SEED=<n> (T1-D14, seeded shuffle): the run queue picks a random runnable domain instead of its head: the candidates are every
 * queued Concurrent process and the first queued other process (the app's domain keeps E2's FIFO order); xorshift64* from n. */
#ifndef FMN_CONC_H
#define FMN_CONC_H
#include <stddef.h>

#define FMN_TAG_CPROC       0xFFB0u   /* { proc, qhead, awaiters, exitv, killedv, wjust, wnothing } scalars */
#define FMN_TAG_CONC_ROUTER 0xFFB1u   /* { cproc } mgr kind: the router of a blocked receive or await (prefix = fmn_router) */
#ifndef FMN_MT
#else
FMN_STATIC_ASSERT(FMN_TAG_CPROC == FMN_MT_TAG_CPROC && FMN_TAG_CONC_ROUTER == FMN_MT_TAG_ROUTER, conc_tags_mt);   /* the crossing walk knows them (fmn_mt_cross.h) */
#endif
#define FMN_CONC_MGR (FMN_MAX_MGR - 1)

enum { FMN_CONC_RUNNING, FMN_CONC_DONE, FMN_CONC_KILLED };
enum { FMN_CONC_WAIT_RECV = 1, FMN_CONC_WAIT_WITHIN, FMN_CONC_WAIT_AWAIT, FMN_CONC_WAIT_NEVER };
enum { FMN_CONC_PROCESS, FMN_CONC_CHANNEL };

typedef struct {
  fmn_hdr h;
  fmn_ref proc;        /* the E2 process while it runs, then none (a channel: none) */
  fmn_ref qhead;       /* the mailbox (a channel: its undelivered messages): a chain of fmn_mail, none when empty */
  fmn_ref awaiters;    /* processes blocked in await of this process, oldest first (fmn_sched_cell list) */
  fmn_ref exitv;       /* the exit value once ended, none before */
  fmn_ref killedv;     /* the value `Killed` given at spawn */
  fmn_ref wjust;       /* receiveWithin pending: `Just` and `Nothing`, none otherwise */
  fmn_ref wnothing;
  fmn_hdr *qtail;
  int64_t id;          /* 1, 2, ... in creation order (processes and channels) */
  int64_t owner;       /* the E2 id of the process (the only one that may receive) */
  uint32_t state, kind, index;
  uint32_t waiting;    /* the owner waits: 0, FMN_CONC_WAIT_RECV or FMN_CONC_WAIT_WITHIN */
  uint32_t timed_out, epoch;
#ifndef FMN_MT
#else
  uint32_t home;                 /* T1c-3: the thread of its domain (0: the loop thread; fmn_mt_work.h); MT-F2: atomic, FMN_MT_UNSTARTED in the shared queue */
  struct fmn_mt_waiter *waiters; /* MT-F1: the processes blocked in await of it, or the closed mark (atomic; fmn_mt_await.h; awaiters stays none) */
  struct fmn_mt_item *unstarted; /* MT-F2: its item in the shared queue, then NULL (under fmn_mt_sh.mu; fmn_mt_shared.h) */
#endif
} fmn_cproc;

typedef struct FMN_ALIAS { fmn_hdr h; fmn_ref cproc; uint32_t mgr; uint32_t kind; } fmn_conc_router;
/* F3: fmn_sched_receive reads ((fmn_router *)r)->mgr of a fmn_conc_router: the two must start alike (a compile time check, C99) */
typedef char fmn_conc_router_layout[(offsetof(fmn_router, proc) == offsetof(fmn_conc_router, cproc)
                                     && offsetof(fmn_router, mgr) == offsetof(fmn_conc_router, mgr)
                                     && sizeof(((fmn_router *)0)->mgr) == sizeof(((fmn_conc_router *)0)->mgr)) ? 1 : -1];

/* the operation closures: { code, a, b, r, w } with nptr = 2 + (w is a reference). W2: the generic walks read the references packed
   after the code pointer (a, b, r); w is an 8 byte word, which on wasm32 is not where a third packed reference would be, so a reference
   w is also kept in r (the same pointer, one count: the walks release r, the entries read w) */
typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref a; fmn_ref b; fmn_ref r; fmn_word w; } fmn_conc_op;
FMN_STATIC_ASSERT(offsetof(fmn_conc_op, r) == offsetof(fmn_conc_op, a) + 2 * sizeof(fmn_ref), conc_op_packed);

static fmn_ref *fmn_conc_reg; static size_t fmn_conc_nreg, fmn_conc_capreg, fmn_conc_sweep_at = 64;
static FMN_UNUSED size_t fmn_conc_n_spawned, fmn_conc_n_sent, fmn_conc_n_dropped;
static int64_t fmn_conc_ids;
static int fmn_conc_slot_ready;
static int fmn_conc_ending;          /* in fmn_conc_teardown: nothing is woken (a wake outside a drain would run the process now) */
static fmn_ref fmn_conc_router_ref;  /* the router of the Concurrent manager (attach), or NULL */
static fmn_ref *fmn_conc_held; static size_t fmn_conc_nheld, fmn_conc_capheld;   /* O9: channels whose oldest message waits (owned) */
#ifndef FMN_MT
static uint64_t fmn_conc_rng; static int fmn_conc_shuffle = -1;
#else
static FMN_TLS uint64_t fmn_conc_rng; static FMN_TLS int fmn_conc_shuffle = -1;   /* T1c-3: each thread shuffles its own queue */
#endif

/* ---- the run queue's pick (patched into fmn_sched_enqueue) ---- */

static uint64_t fmn_conc_next(void) {
  uint64_t x = fmn_conc_rng;
  x ^= x >> 12; x ^= x << 25; x ^= x >> 27; fmn_conc_rng = x;
  return x * 2685821657736338717ull;
}
static int fmn_conc_is_cproc_proc(fmn_ref p) { return ((fmn_proc *)p)->id < 0; }   /* a Concurrent process's id is negated at spawn */

static fmn_ref fmn_conc_pick(void) {
  size_t i, n = 0, chosen, first_other = (size_t)-1, at;
  fmn_ref q;
  if (fmn_conc_shuffle < 0) {
    const char *s = getenv("FMN_SCHED_SEED");
    fmn_conc_shuffle = s != NULL && *s != 0;
#ifndef FMN_MT
    if (fmn_conc_shuffle) { fmn_conc_rng = (uint64_t)strtoull(s, NULL, 10) * 0x9E3779B97F4A7C15ull + 1; if (fmn_conc_rng == 0) fmn_conc_rng = 1; }
#else
    if (fmn_conc_shuffle) { fmn_conc_rng = (uint64_t)strtoull(s, NULL, 10) * 0x9E3779B97F4A7C15ull + 1 + (uint64_t)fmn_mt_self * 0xD1B54A32D192ED03ull; if (fmn_conc_rng == 0) fmn_conc_rng = 1; }   /* T1c-3: a seed per thread */
#endif
  }
  if (!fmn_conc_shuffle || fmn_rq_len < 2) return fmn_rq[fmn_rq_head];
  for (i = 0; i < fmn_rq_len; i++) {                                 /* the candidates: Concurrent entries and the first other one */
    fmn_ref e = fmn_rq[(fmn_rq_head + i) % fmn_rq_cap];
    if (fmn_conc_is_cproc_proc(e)) n++;
    else if (first_other == (size_t)-1) { first_other = i; n++; }
  }
  chosen = (size_t)(fmn_conc_next() % (uint64_t)n);
  for (i = 0, at = 0; i < fmn_rq_len; i++) {
    fmn_ref e = fmn_rq[(fmn_rq_head + i) % fmn_rq_cap];
    if (fmn_conc_is_cproc_proc(e) || i == first_other) { if (at == chosen) break; at++; }
  }
  /* move entry i to the head, the entries before it one place back (the others keep their order) */
  q = fmn_rq[(fmn_rq_head + i) % fmn_rq_cap];
  for (; i > 0; i--) fmn_rq[(fmn_rq_head + i) % fmn_rq_cap] = fmn_rq[(fmn_rq_head + i - 1) % fmn_rq_cap];
  fmn_rq[fmn_rq_head] = q;
  return q;
}

/* ---- helpers ---- */

static fmn_clo fmn_conc_on_self_clo;
/* the manager slot of the blocks: only its onSelfMsg is read (fmn_sched_receive); fmn_nmgr stays below it */
static void fmn_conc_slot(void) {
  fmn_mgr *g = &fmn_mgrs[FMN_CONC_MGR];
  if (fmn_conc_slot_ready) return;
  if (fmn_nmgr > FMN_CONC_MGR) { fprintf(stderr, "Concurrent: too many effect managers\n"); abort(); }
  memset(g, 0, sizeof *g);
  g->name = NULL; g->kind = FMN_MGR_ELM; g->state_ref = 0; g->on_self = &fmn_conc_on_self_clo.h;
  g->init = FMN_NONE; g->on_effects = FMN_NONE; g->router = FMN_NONE; g->cmds = FMN_NONE; g->subs = FMN_NONE; g->port_subs = FMN_NONE;
  fmn_conc_slot_ready = 1;
}

static fmn_ref fmn_conc_cur(void) {
  if (fmn_conc_cur_p == NULL) { fprintf(stderr, "internal: a Concurrent operation outside a process\n"); abort(); }
  return (fmn_ref)fmn_conc_cur_p;
}

/* O8: a mailbox is private: a receive by any other process is the program's end with this message (as a crash: exit 1) */
static void fmn_conc_owner_check(fmn_cproc *c, const char *what) {
  if (c->kind != FMN_CONC_PROCESS || ((fmn_proc *)fmn_conc_cur())->id != c->owner) {
#ifndef FMN_MT
    fflush(stdout);
#else
    fmn_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
    fprintf(stderr, "Concurrent.%s: the mailbox belongs to another process (only the body given to spawnWith may receive from it)\n", what);
    FMN_CRASHING();
    exit(1);
  }
}

/* a list of processes, oldest first: append consumes p */
static void fmn_conc_list_append(fmn_ref *list, fmn_ref p) {
  fmn_ref *at = list;
  while (*at != FMN_NONE) at = &((fmn_sched_cell *)*at)->tail;
  FMN_RC_DROP(*at);
  *at = fmn_sched_cons(p, fmn_none());
}
/* pop the oldest (owned), or NULL */
static fmn_ref fmn_conc_list_pop(fmn_ref *list) {
  fmn_sched_cell *c; fmn_ref p;
  if (*list == FMN_NONE) return NULL;
  c = (fmn_sched_cell *)*list;
  p = c->head; FMN_RC_DUP(p);
  *list = c->tail; FMN_RC_DUP(c->tail);
  FMN_RC_DROP(&c->h);
  return p;
}

/* wake a blocked process with a mail (consumed); its root is the receive of this block unless it was killed (then dropped) */
static void fmn_conc_wake(fmn_ref p, fmn_word v, int isref) {
  fmn_sched_raw_send(p, fmn_mail_new(FMN_MAIL_SELF, v, FMN_W_UNIT, isref));
}

static fmn_ref fmn_conc_block(fmn_ref cp, uint32_t kind) {         /* the receive task of a block (cp borrowed) */
  fmn_conc_router *r = (fmn_conc_router *)fmn_alloc(sizeof(fmn_conc_router), FMN_TAG_CONC_ROUTER, 1);
  fmn_conc_slot();
  FMN_RC_DUP(cp); r->cproc = cp; r->mgr = FMN_CONC_MGR; r->kind = kind;
  return fmn_task_receive(&r->h, FMN_W_UNIT, 0);
}

static void fmn_conc_set(fmn_ref *slot, fmn_ref v) { fmn_ref old = *slot; *slot = v; FMN_RC_DROP(old); }   /* consumes v */

static void fmn_conc_drop_mail(fmn_cproc *c) {
  fmn_ref m = c->qhead;
  c->qhead = fmn_none(); c->qtail = NULL;
  FMN_RC_DROP(m);
}

static void fmn_conc_append(fmn_cproc *c, fmn_ref m) {               /* consumes the mail */
  if (c->qhead == FMN_NONE) { FMN_RC_DROP(c->qhead); c->qhead = m; } else { FMN_RC_DROP(((fmn_mail *)c->qtail)->next); ((fmn_mail *)c->qtail)->next = m; }
  c->qtail = m;
}

/* pop the head mail (owned) */
static fmn_mail *fmn_conc_pop(fmn_cproc *c) {
  fmn_mail *m = (fmn_mail *)c->qhead;
  c->qhead = m->next; m->next = fmn_none();
  if (c->qhead == FMN_NONE) c->qtail = NULL;
  return m;
}

#ifndef FMN_MT
#else
#include "fmn_mt_clock.h"
#include "fmn_mt_win.h"
#include "fmn_mt_ncpu.h"
#include "fmn_mt_work.h"
#include "fmn_mt_shared.h"
#include "fmn_mt_call.h"
#include "fmn_mt_rx.h"
#include "fmn_mt_stop.h"
#include "fmn_mt_conc.h"
#include "fmn_mt_await.h"
#endif
/* the end of a process (done or killed): the exit value (consumed), the waiters woken in order, the mailbox and the process dropped */
static void fmn_conc_end(fmn_cproc *c, uint32_t state, fmn_ref exitv) {
  fmn_ref w, proc = c->proc;
#ifndef FMN_MT
  c->state = state; c->waiting = 0;
#else
  fmn_conc_set(&c->exitv, fmn_mt_conc_shared(exitv));          /* T1c-2: every await reads it; MT-F1: so before the state and the closed list */
  __atomic_store_n(&c->state, state, __ATOMIC_RELEASE); c->waiting = 0;   /* T1c-3: the registry's sweep reads it from any thread */
#endif
#ifndef FMN_MT
  fmn_conc_set(&c->exitv, exitv);
#else
#endif
  fmn_conc_drop_mail(c);
  fmn_conc_set(&c->wjust, fmn_none()); fmn_conc_set(&c->wnothing, fmn_none());
#ifndef FMN_MT
  while ((w = fmn_conc_list_pop(&c->awaiters)) != NULL) {
    if (!fmn_conc_ending) { FMN_RC_DUP(c->exitv); fmn_conc_wake(w, fmn_w_p(c->exitv), 1); }
    FMN_RC_DROP(w);
  }
#else
  (void)w; fmn_mt_waiters_close(c);                            /* MT-F1: an await from now on sees the end by itself (fmn_mt_await.h) */
#endif
  c->proc = fmn_none();
  FMN_RC_DROP(proc);
}

#ifndef FMN_MT
static void fmn_conc_reg_remove(size_t i) {
  fmn_ref last = fmn_conc_reg[--fmn_conc_nreg];
  if (i < fmn_conc_nreg) { fmn_conc_reg[i] = last; ((fmn_cproc *)last)->index = (uint32_t)i; }
}

/* drop the records of ended processes (and of channels) that only the registry still holds */
static void fmn_conc_sweep(void) {
#ifdef FMN_RC
  size_t i = 0;
  while (i < fmn_conc_nreg) {
    fmn_cproc *c = (fmn_cproc *)fmn_conc_reg[i];
    if ((c->state != FMN_CONC_RUNNING || c->kind == FMN_CONC_CHANNEL) && c->h.rc == 1) { fmn_conc_reg_remove(i); FMN_RC_DROP(&c->h); }
    else i++;
  }
#endif
  fmn_conc_sweep_at = fmn_conc_nreg * 2 < 64 ? 64 : fmn_conc_nreg * 2;
}

static void fmn_conc_reg_add(fmn_ref cp) {                          /* consumes a count */
  if (fmn_conc_nreg >= fmn_conc_sweep_at) fmn_conc_sweep();
  if (fmn_conc_nreg == fmn_conc_capreg) {
    size_t cap = fmn_conc_capreg == 0 ? 64 : fmn_conc_capreg * 2;
    fmn_ref *r = (fmn_ref *)realloc(fmn_conc_reg, cap * sizeof(fmn_ref));
    if (r == NULL) abort();
    fmn_conc_reg = r; fmn_conc_capreg = cap;
  }
  ((fmn_cproc *)cp)->index = (uint32_t)fmn_conc_nreg;
  fmn_conc_reg[fmn_conc_nreg++] = cp;
}

static fmn_cproc *fmn_conc_record(uint32_t kind) {                  /* a new record (owned) in the registry */
  fmn_cproc *c = (fmn_cproc *)fmn_alloc(sizeof(fmn_cproc), FMN_TAG_CPROC, 7);
  c->proc = fmn_none(); c->qhead = fmn_none(); c->awaiters = fmn_none(); c->exitv = fmn_none(); c->killedv = fmn_none();
  c->wjust = fmn_none(); c->wnothing = fmn_none();
  c->qtail = NULL; c->id = ++fmn_conc_ids; c->owner = 0;
  c->state = FMN_CONC_RUNNING; c->kind = kind; c->waiting = 0; c->timed_out = 0; c->epoch = 0;
  FMN_RC_DUP(&c->h); fmn_conc_reg_add(&c->h);
  return c;
}
#else
#include "fmn_mt_reg.h"
#endif

/* ---- the operations ---- */

static fmn_ref fmn_conc_op_task(const fmn_code *code, fmn_ref a, fmn_ref b, fmn_word w, int wref) {   /* consumes a, b, w */
  fmn_conc_op *o = (fmn_conc_op *)fmn_alloc(sizeof(fmn_conc_op), FMN_TAG_CLOSURE, (uint16_t)(2 + (wref ? 1 : 0)));
  o->code = code; o->a = a; o->b = b; o->r = wref ? w.p : NULL; o->w = w;
  return fmn_task_and_then(&o->h, fmn_task_succeed(FMN_W_UNIT, 0));
}
#define FMN_CONC_OP(self) ((fmn_conc_op *)(self))
#define FMN_CONC_UNIT_TASK fmn_w_p(fmn_task_succeed(FMN_W_UNIT, 0))

/* the end of the body: the exit value (a reference) */
static fmn_word fmn_conc_finish_entry(fmn_ref self, fmn_word v) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  if (c->state == FMN_CONC_RUNNING) fmn_conc_end(c, FMN_CONC_DONE, v.p); else FMN_RC_DROP(v.p);
  return FMN_CONC_UNIT_TASK;
}
static const fmn_code fmn_conc_finish_code = { (void (*)(void))fmn_conc_finish_entry, 1u FMN_CODE_OWN0 };

#ifndef FMN_MT
/* spawnRaw killed body: a = killed, b = body (Mailbox msg -> Task Never exit) */
static fmn_word fmn_conc_spawn_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c = fmn_conc_record(FMN_CONC_PROCESS);
  fmn_ref root, p;
  fmn_conc_op *fin;
  (void)u;
  FMN_RC_DUP(o->a); fmn_conc_set(&c->killedv, o->a);
  fin = (fmn_conc_op *)fmn_alloc(sizeof(fmn_conc_op), FMN_TAG_CLOSURE, 2);
  fin->code = &fmn_conc_finish_code; FMN_RC_DUP(&c->h); fin->a = &c->h; fin->b = fmn_none(); fin->r = NULL; fin->w = FMN_W_UNIT;
  FMN_RC_DUP(o->b); FMN_RC_DUP(&c->h);
  root = fmn_task_and_then(&fin->h, fmn_task_and_then(o->b, fmn_task_succeed(fmn_w_p(&c->h), 1)));
  p = fmn_proc_new(root);
  ((fmn_proc *)p)->id = -((fmn_proc *)p)->id - 1;
  c->owner = ((fmn_proc *)p)->id;
  FMN_RC_DUP(p); fmn_conc_set(&c->proc, p);
  fmn_conc_n_spawned++;
  fmn_sched_enqueue(p);                                              /* queued: the parent goes on (R2) */
  return fmn_w_p(fmn_task_succeed(fmn_w_p(&c->h), 1));
}
#else
#include "fmn_mt_spawn.h"
#endif
static const fmn_code fmn_conc_spawn_code = { (void (*)(void))fmn_conc_spawn_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_spawn(fmn_ref killed, fmn_ref body) {
  return fmn_conc_op_task(&fmn_conc_spawn_code, killed, body, FMN_W_UNIT, 0);
}

/* address, self, toAddress: the same record under another type */
static FMN_UNUSED fmn_ref fmn_conc_same(fmn_ref x) { return x; }
/* channelId, chanRefId (borrowed) */
static FMN_UNUSED int64_t fmn_conc_id(fmn_ref x) { return ((fmn_cproc *)x)->id; }

#ifndef FMN_MT
/* send addr msg: a = the record, w = the message */
static fmn_word fmn_conc_send_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c = (fmn_cproc *)o->a;
  int isref = o->h.nptr == 3;
  (void)u;
  fmn_conc_n_sent++;
  if (c->kind == FMN_CONC_CHANNEL) {                                 /* a channel: to the effect manager (T1-D6) */
    if (fmn_conc_router_ref == NULL) { fmn_conc_n_dropped++; return FMN_CONC_UNIT_TASK; }
    if (isref) FMN_RC_DUP(o->w.p);
    fmn_conc_append(c, fmn_mail_new(FMN_MAIL_SELF, o->w, FMN_W_UNIT, isref));
    FMN_RC_DUP(&c->h);
    fmn_sched_raw_send(((fmn_router *)fmn_conc_router_ref)->proc, fmn_mail_new(FMN_MAIL_SELF, fmn_w_p(&c->h), FMN_W_UNIT, 1));
    return FMN_CONC_UNIT_TASK;
  }
  if (c->state != FMN_CONC_RUNNING) { fmn_conc_n_dropped++; return FMN_CONC_UNIT_TASK; }
  if (isref) FMN_RC_DUP(o->w.p);
  fmn_conc_append(c, fmn_mail_new(FMN_MAIL_SELF, o->w, FMN_W_UNIT, isref));
  if (c->waiting != 0) {                                             /* the owner waits: queue it (R3) */
    fmn_proc *p = (fmn_proc *)c->proc;
    if (c->waiting == FMN_CONC_WAIT_WITHIN && p->timer >= 0) fmn_sched_bind_async(p, NULL);   /* the message comes first: no timeout */
    c->waiting = 0; c->timed_out = 0;
    FMN_RC_DUP(&p->h);
    fmn_conc_wake(&p->h, FMN_W_UNIT, 0);
    FMN_RC_DROP(&p->h);
  }
  return FMN_CONC_UNIT_TASK;
}
#else
#include "fmn_mt_ops.h"
#endif
static const fmn_code fmn_conc_send_code = { (void (*)(void))fmn_conc_send_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_send(fmn_ref addr, fmn_word msg, int isref) {
  return fmn_conc_op_task(&fmn_conc_send_code, addr, fmn_none(), msg, isref);
}

/* the head of the mailbox as a succeed task (it is there) */
static fmn_ref fmn_conc_take_head(fmn_cproc *c) {
  fmn_mail *m = fmn_conc_pop(c);
  int isref = m->h.nptr == 2;
  fmn_word v = m->a;
  fmn_ref t;
  if (isref) FMN_RC_DUP(v.p);
  t = fmn_task_succeed(v, isref);
  FMN_RC_DROP(&m->h);
  return t;
}

/* receive (R4): the head at once, or wait */
static fmn_word fmn_conc_receive_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  (void)u;
  fmn_conc_owner_check(c, "receive");
  if (c->qhead != FMN_NONE) return fmn_w_p(fmn_conc_take_head(c));
  c->waiting = FMN_CONC_WAIT_RECV;
  return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_RECV));
}
static const fmn_code fmn_conc_receive_code = { (void (*)(void))fmn_conc_receive_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_receive(fmn_ref box) { return fmn_conc_op_task(&fmn_conc_receive_code, box, fmn_none(), FMN_W_UNIT, 0); }

/* receiveWithin: `just msg` (applied to the head) */
static fmn_ref fmn_conc_just_head(fmn_cproc *c, fmn_ref just) {
  fmn_mail *m = fmn_conc_pop(c);
  int isref = m->h.nptr == 2;
  fmn_word v = m->a, r;
  if (isref) FMN_RC_DUP(v.p);
  r = fmn_ap1(just, isref ? 1u : 0u, v);
  FMN_RC_DROP(&m->h);
  return fmn_task_succeed(r, 1);
}

/* the timeout task of a receiveWithin (run as a process by the interval timer): a = the record, w = the epoch */
static fmn_word fmn_conc_timeout_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c = (fmn_cproc *)o->a;
  (void)u;
  if (c->state == FMN_CONC_RUNNING && c->waiting == FMN_CONC_WAIT_WITHIN && (int64_t)c->epoch == o->w.i) {
    fmn_proc *p = (fmn_proc *)c->proc;
    if (p->timer >= 0) fmn_sched_bind_async(p, NULL);               /* the interval ends */
    c->waiting = 0; c->timed_out = 1;
    FMN_RC_DUP(&p->h);
    fmn_conc_wake(&p->h, FMN_W_UNIT, 0);
    FMN_RC_DROP(&p->h);
  }
  return FMN_CONC_UNIT_TASK;
}
static const fmn_code fmn_conc_timeout_code = { (void (*)(void))fmn_conc_timeout_entry, 1u FMN_CODE_OWN0 };

/* receiveWithinRaw ms box just nothing: a = box, b = just, w = nothing (a reference); the delay is in the op of the call */
typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref box; fmn_ref just; fmn_ref nothing; double ms; } fmn_conc_within_op;
static fmn_word fmn_conc_within_entry(fmn_ref self, fmn_word u) {
  fmn_conc_within_op *o = (fmn_conc_within_op *)self;
  fmn_cproc *c = (fmn_cproc *)o->box;
  fmn_proc *p;
  double ms;
  (void)u;
  fmn_conc_owner_check(c, "receiveWithin");
  if (c->qhead != FMN_NONE) return fmn_w_p(fmn_conc_just_head(c, o->just));
  p = (fmn_proc *)c->proc;
  FMN_RC_DUP(o->just); fmn_conc_set(&c->wjust, o->just);
  FMN_RC_DUP(o->nothing); fmn_conc_set(&c->wnothing, o->nothing);
  c->waiting = FMN_CONC_WAIT_WITHIN; c->timed_out = 0; c->epoch++;
  ms = fmn_timer_delay(o->ms);
  FMN_RC_DUP(&c->h);
  fmn_tm_add(p, fmn_conc_op_task(&fmn_conc_timeout_code, &c->h, fmn_none(), fmn_w_i((int64_t)c->epoch), 0), ms, ms);
  return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_WITHIN));
}
static const fmn_code fmn_conc_within_code = { (void (*)(void))fmn_conc_within_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_receive_within(double ms, fmn_ref box, fmn_ref just, fmn_ref nothing) {
  fmn_conc_within_op *o = (fmn_conc_within_op *)fmn_alloc(sizeof(fmn_conc_within_op), FMN_TAG_CLOSURE, 3);
  o->code = &fmn_conc_within_code; o->box = box; o->just = just; o->nothing = nothing; o->ms = ms;
  return fmn_task_and_then(&o->h, fmn_task_succeed(FMN_W_UNIT, 0));
}

#ifndef FMN_MT
/* await pid (R5) */
static fmn_word fmn_conc_await_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  fmn_ref p;
  (void)u;
  if (c->state != FMN_CONC_RUNNING) { FMN_RC_DUP(c->exitv); return fmn_w_p(fmn_task_succeed(fmn_w_p(c->exitv), 1)); }
  p = fmn_conc_cur();
  FMN_RC_DUP(p);
  fmn_conc_list_append(&c->awaiters, p);
  return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_AWAIT));
}
#else
#endif
static const fmn_code fmn_conc_await_code = { (void (*)(void))fmn_conc_await_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_await(fmn_ref pid) { return fmn_conc_op_task(&fmn_conc_await_code, pid, fmn_none(), FMN_W_UNIT, 0); }

/* stop the E2 process of c now (E2's kill: the pending timer cancelled, root and stack dropped; a later resume is a no-op) */
static void fmn_conc_stop(fmn_cproc *c) {
  fmn_proc *q = (fmn_proc *)c->proc;
  fmn_ref root, stack;
  if (&q->h == FMN_NONE) return;
  if (q->timer >= 0) fmn_sched_bind_async(q, NULL);
  q->seq++;
  root = q->root; stack = q->stack;
  q->root = fmn_none(); q->stack = fmn_none();
  FMN_RC_DROP(root); FMN_RC_DROP(stack);
}

#ifndef FMN_MT
/* kill pid (R6): a self kill stops the process after this operation (the step popped its frame already: the result is a block
   that nothing wakes, and the process is released when the step ends) */
static fmn_word fmn_conc_kill_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  int own;
  (void)u;
  if (c->state != FMN_CONC_RUNNING) return FMN_CONC_UNIT_TASK;
  own = c->proc == fmn_conc_cur();
  if (!own) fmn_conc_stop(c);
  FMN_RC_DUP(c->killedv);
  fmn_conc_end(c, FMN_CONC_KILLED, c->killedv);
  if (own) return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_NEVER));
  return FMN_CONC_UNIT_TASK;
}
#else
#endif
static const fmn_code fmn_conc_kill_code = { (void (*)(void))fmn_conc_kill_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_kill(fmn_ref pid) { return fmn_conc_op_task(&fmn_conc_kill_code, pid, fmn_none(), FMN_W_UNIT, 0); }

#ifndef FMN_MT
#else
#include "fmn_mt_deliver.h"
#endif
/* ---- channels and the effect manager (T1-D6) ---- */

static fmn_word fmn_conc_new_channel_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = fmn_conc_record(FMN_CONC_CHANNEL);
  (void)self; (void)u;
  return fmn_w_p(fmn_task_succeed(fmn_w_p(&c->h), 1));
}
static const fmn_code fmn_conc_new_channel_code = { (void (*)(void))fmn_conc_new_channel_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_new_channel(void) { return fmn_conc_op_task(&fmn_conc_new_channel_code, fmn_none(), fmn_none(), FMN_W_UNIT, 0); }

/* current ch: the oldest undelivered message (it stays) */
static fmn_word fmn_conc_current_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  fmn_mail *m;
  int isref;
  (void)u;
  if (c->qhead == FMN_NONE) { fprintf(stderr, "internal: Concurrent: a channel without a message\n"); abort(); }
  m = (fmn_mail *)c->qhead; isref = m->h.nptr == 2;
  if (isref) FMN_RC_DUP(m->a.p);
  return fmn_w_p(fmn_task_succeed(m->a, isref));
}
static const fmn_code fmn_conc_current_code = { (void (*)(void))fmn_conc_current_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_current(fmn_ref ch) { return fmn_conc_op_task(&fmn_conc_current_code, ch, fmn_none(), FMN_W_UNIT, 0); }

/* O9: an effects dispatch for the Concurrent manager is under way: fmn_platform_dispatch has gathered but not yet sent its FX mail (it
 * sets every manager's cmds to a list and back to none when it sends), or the FX mail waits in the manager's mailbox. A message that
 * finds no listen then is kept until that onEffects (the start-up race of R9: a message sent in the turn that subscribes). */
static int fmn_conc_fx_pending(void) {
  fmn_router *r = (fmn_router *)fmn_conc_router_ref;
  fmn_ref q;
  if (fmn_mgrs[r->mgr].cmds != FMN_NONE) return 1;
  for (q = ((fmn_proc *)r->proc)->mbox; q != FMN_NONE; q = ((fmn_mail *)q)->next)
    if (((fmn_mail *)q)->kind == FMN_MAIL_FX) return 1;
  return 0;
}

/* advance ref listeners: the delivered (or, with no listener, dropped) message goes. listeners 0 (onSelfMsg): kept instead while a
 * dispatch is under way (O9); -1 (onEffects, a kept message that still has no listen): dropped. */
static fmn_word fmn_conc_advance_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c = (fmn_cproc *)o->a;
  (void)u;
  if (o->w.i == 0 && fmn_conc_fx_pending()) {                        /* O9: kept for the listens of the dispatch under way */
    if (fmn_conc_nheld == fmn_conc_capheld) {
      size_t cap = fmn_conc_capheld == 0 ? 8 : fmn_conc_capheld * 2;
      fmn_ref *q = (fmn_ref *)realloc(fmn_conc_held, cap * sizeof(fmn_ref));
      if (q == NULL) abort();
      fmn_conc_held = q; fmn_conc_capheld = cap;
    }
    FMN_RC_DUP(&c->h); fmn_conc_held[fmn_conc_nheld++] = &c->h;
    return FMN_CONC_UNIT_TASK;
  }
  if (c->qhead != FMN_NONE) { fmn_mail *m = fmn_conc_pop(c); FMN_RC_DROP(&m->h); }
  if (o->w.i <= 0) fmn_conc_n_dropped++;
  return FMN_CONC_UNIT_TASK;
}
static const fmn_code fmn_conc_advance_code = { (void (*)(void))fmn_conc_advance_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_advance(fmn_ref ref, int64_t n) { return fmn_conc_op_task(&fmn_conc_advance_code, ref, fmn_none(), fmn_w_i(n), 0); }

/* held (): the kept channels, oldest first (O9; onEffects delivers them with the new subscriptions) */
typedef struct FMN_ALIAS { fmn_hdr h; fmn_ref f0; fmn_ref f1; } fmn_conc_cell;
static fmn_word fmn_conc_held_entry(fmn_ref self, fmn_word u) {
  fmn_ref list = fmn_nil();
  (void)self; (void)u;
  while (fmn_conc_nheld > 0) {
    fmn_conc_cell *c = (fmn_conc_cell *)fmn_alloc(sizeof(fmn_conc_cell), 1u, 2);
    c->f0 = fmn_conc_held[--fmn_conc_nheld]; c->f1 = list; list = &c->h;
  }
  return fmn_w_p(fmn_task_succeed(fmn_w_p(list), 1));
}
static const fmn_code fmn_conc_held_code = { (void (*)(void))fmn_conc_held_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_held_task(void) { return fmn_conc_op_task(&fmn_conc_held_code, fmn_none(), fmn_none(), FMN_W_UNIT, 0); }

/* attach router: the manager's router, kept from its first onEffects to the end */
static fmn_word fmn_conc_attach_entry(fmn_ref self, fmn_word u) {
  fmn_ref r = FMN_CONC_OP(self)->a;
  (void)u;
  if (fmn_conc_router_ref == NULL) { FMN_RC_DUP(r); fmn_conc_router_ref = r; }
  return FMN_CONC_UNIT_TASK;
}
static const fmn_code fmn_conc_attach_code = { (void (*)(void))fmn_conc_attach_entry, 1u FMN_CODE_OWN0 };
static FMN_UNUSED fmn_ref fmn_conc_attach(fmn_ref router) { return fmn_conc_op_task(&fmn_conc_attach_code, router, fmn_none(), FMN_W_UNIT, 0); }

/* ---- the continuation of a block ---- */

/* the onSelfMsg of the slot FMN_CONC_MGR: a blocked process continues (router owned, msg owned when a reference, state unit) */
static fmn_word fmn_conc_on_self_entry(fmn_ref self, fmn_word router, fmn_word msg, fmn_word state) {
  fmn_conc_router *r = (fmn_conc_router *)router.p;
  fmn_cproc *c = (fmn_cproc *)r->cproc;
  fmn_ref t;
  (void)self; (void)state;
  switch (r->kind) {
  case FMN_CONC_WAIT_RECV: t = fmn_conc_take_head(c); break;
  case FMN_CONC_WAIT_WITHIN:
    if (c->timed_out) { c->timed_out = 0; FMN_RC_DUP(c->wnothing); t = fmn_task_succeed(fmn_w_p(c->wnothing), 1); }
    else t = fmn_conc_just_head(c, c->wjust);
    fmn_conc_set(&c->wjust, fmn_none()); fmn_conc_set(&c->wnothing, fmn_none());
    break;
  case FMN_CONC_WAIT_AWAIT: t = fmn_task_succeed(msg, 1); break;          /* the exit value (owned) */
  default: fprintf(stderr, "internal: a wake of a stopped Concurrent process\n"); abort();
  }
  FMN_RC_DROP(router.p);
  return fmn_w_p(t);
}
static const fmn_code fmn_conc_on_self_code = { (void (*)(void))fmn_conc_on_self_entry, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_conc_on_self_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_conc_on_self_code };

/* ---- the end of the program (patched into the start of fmn_platform_teardown) ---- */

static void fmn_conc_teardown(void) {
  size_t i, blocked = 0;
#ifndef FMN_MT
#else
  FMN_MT_DOM_ALL();                                                 /* T1c-2: the end, after every domain: unchecked (fmn_mt_owner.h) */
  fmn_mt_conc_fold();                                               /* T1c-3: the workers' counters (fmn_mt_deliver.h) */
#endif
  fmn_conc_ending = 1;
  for (i = 0; i < fmn_conc_nreg; i++) {
    fmn_cproc *c = (fmn_cproc *)fmn_conc_reg[i];
    if (c->kind == FMN_CONC_PROCESS && c->state == FMN_CONC_RUNNING) { blocked++; fmn_conc_stop(c); FMN_RC_DUP(c->killedv); fmn_conc_end(c, FMN_CONC_KILLED, c->killedv); }
    else fmn_conc_drop_mail(c);
  }
  for (i = 0; i < fmn_conc_nreg; i++) {                              /* the cycles through exit values and handles */
    fmn_cproc *c = (fmn_cproc *)fmn_conc_reg[i];
    fmn_conc_set(&c->exitv, fmn_none()); fmn_conc_set(&c->killedv, fmn_none());
  }
#if defined(FMN_STATS) || defined(FMN_WARN_BLOCKED)
  fprintf(stderr, "FMN_STATS concurrent: spawned %zu sent %zu dropped %zu blocked_at_end %zu\n",
          fmn_conc_n_spawned, fmn_conc_n_sent, fmn_conc_n_dropped, blocked);
#ifndef FMN_MT
#else
  fmn_mt_conc_stats();                                              /* T1c-2: the crossings (fmn_mt_conc.h) */
#endif
#else
  (void)blocked;
#endif
  while (fmn_conc_nheld > 0) FMN_RC_DROP(fmn_conc_held[--fmn_conc_nheld]);   /* O9: kept past the last dispatch: freed */
  free(fmn_conc_held); fmn_conc_held = NULL; fmn_conc_capheld = 0;
  for (i = 0; i < fmn_conc_nreg; i++) FMN_RC_DROP(fmn_conc_reg[i]);
  free(fmn_conc_reg); fmn_conc_reg = NULL; fmn_conc_nreg = fmn_conc_capreg = 0;
  if (fmn_conc_router_ref != NULL) { FMN_RC_DROP(fmn_conc_router_ref); fmn_conc_router_ref = NULL; }
  if (fmn_conc_slot_ready) { memset(&fmn_mgrs[FMN_CONC_MGR], 0, sizeof fmn_mgrs[FMN_CONC_MGR]); fmn_conc_slot_ready = 0; }
  fmn_conc_ending = 0;
}

#endif /* FMN_CONC_H */
