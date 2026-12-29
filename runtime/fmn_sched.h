/* fmn_sched.h -- Firmiana effects slice E2: the scheduler and the platform (docs/EFFECTS-CHECK.md section 5, steps 4 to 8;
 * docs/EFFECTS-DESIGN.md sections 1 and 3). A port of elm/core 1.0.5 `Elm/Kernel/Scheduler.js` and `Platform.js`, line for line where
 * the order of events is observable; the effect managers themselves (Task, Time, Random) are compiled from their Elm source.
 * Needs fmn_rt.h and the closure runtime (fmn_closure.h). Emitted only by programs that use a task, a bag or a manager.
 *
 * Values. Every value that crosses a task, a bag or a mailbox is a closure word (fmn_word: a struct as its FMN_TAG_BOX). The objects
 * follow the header convention: the reference words first (`nptr` counts them), then the scalars, so the generic drop releases them.
 * Whether a word is a reference is known where it is made (the class at the kernel's call site) and kept as `nptr`: a SUCCEED of a
 * reference has nptr 1, of an Int nptr 0. "None" (JavaScript's null root, empty stack, empty mailbox) is the static object
 * `fmn_sched_none`, so every reference field is an object and the generic drop needs no test.
 *
 * Ownership. As everywhere in the runtime (FMN_RC_DUP/DROP): a kernel consumes the references it stores, borrows the ones it only reads.
 * The run queue, a process's root, stack and mailbox, a router's process, the manager table and the timer heap each hold one count.
 * The protocol of the model (D-fx-3) is the generated stepper's (fmn_app_step): this file never sees the model.
 *
 * As Elm (corrected by the E2 review, D-fx-6): a message to a process that waits in a binding runs the binding again, as Elm's
 * `_Scheduler_rawSend` + `_Scheduler_step` do (fmn_sched_step -> fmn_sched_bind; only the outgoing port's manager gets mail while it
 * sleeps, and its order needs the re-run: test R5PortBacklog). Deviations from Elm, all decided (D-fx-6): a resume after a kill is a
 * no-op (a process killed while it sleeps stays dead); a kill clears the stack, so a self kill ends the process (Elm keeps the stack and
 * continues; Elm code cannot reach this, no task gets its own id); a second kill of a killed process is a no-op (Elm 0.19.3 crashes:
 * `_Scheduler_kill` reads `null.$`; test R1KillTwice). */
#ifndef FMN_SCHED_H
#define FMN_SCHED_H

#define FMN_TAG_TASK_SUCCEED 0xFFC0u   /* { value }                        nptr 1 when the value is a reference */
#define FMN_TAG_TASK_FAIL    0xFFC1u   /* { error }                        the same */
#define FMN_TAG_TASK_BIND    0xFFC2u   /* { a, b, ms, kind }               a binding of the runtime; nptr = the leading references of a, b */
#define FMN_TAG_TASK_ANDTHEN 0xFFC3u   /* { callback, task } */
#define FMN_TAG_TASK_ONERROR 0xFFC4u   /* { callback, task } */
#define FMN_TAG_TASK_RECEIVE 0xFFC5u   /* { router, state }                the receive of a manager's loop (only the runtime makes one) */
#define FMN_TAG_PROC         0xFFC6u   /* { root, stack, mailbox, tail, id, seq, timer } */
#define FMN_TAG_FRAME        0xFFC7u   /* { callback, rest, kind }         a frame of a process's stack */
#define FMN_TAG_MAIL         0xFFC8u   /* { next, a, b, kind }             a message in a mailbox: fx {cmds, subs} or SELF value */
#define FMN_TAG_ROUTER       0xFFC9u   /* { process, manager } */
#define FMN_TAG_SCHED_NONE   0xFFCFu
#define FMN_TAG_BAG_LEAF     0xFFD1u   /* { value, manager } */
#define FMN_TAG_BAG_NODE     0xFFD2u   /* { list of bags } */
#define FMN_TAG_BAG_MAP      0xFFD3u   /* { tagger, bag, pair } */

static fmn_hdr fmn_sched_none = { FMN_IMMORTAL, FMN_TAG_SCHED_NONE, 0, 0 };
#define FMN_NONE (&fmn_sched_none)
/* an owned reference to "none" (it is counted like every static object, so the counts stay at FMN_IMMORTAL when the program ends) */
static fmn_ref fmn_none(void) { FMN_RC_DUP(FMN_NONE); return FMN_NONE; }

typedef struct { fmn_hdr h; fmn_word v; } fmn_task_val;
typedef struct { fmn_hdr h; fmn_ref cb; fmn_ref task; } fmn_task_chain;
typedef struct { fmn_hdr h; fmn_word a; fmn_word b; double ms; uint32_t kind; } fmn_task_bind;
typedef struct { fmn_hdr h; fmn_ref router; fmn_word state; } fmn_task_recv;
typedef struct { fmn_hdr h; fmn_ref root; fmn_ref stack; fmn_ref mbox; fmn_hdr *mtail; int64_t id; uint32_t seq; int32_t timer; } fmn_proc;
typedef struct { fmn_hdr h; fmn_ref cb; fmn_ref rest; uint32_t kind; } fmn_frame;
typedef struct { fmn_hdr h; fmn_ref next; fmn_word a; fmn_word b; uint32_t kind; } fmn_mail;
typedef struct { fmn_hdr h; fmn_ref proc; uint32_t mgr; } fmn_router;
typedef struct { fmn_hdr h; fmn_word v; uint32_t mgr; } fmn_bag_leaf_t;
typedef struct { fmn_hdr h; fmn_ref list; } fmn_bag_node_t;
typedef struct { fmn_hdr h; fmn_ref f; fmn_ref bag; uint32_t pair; } fmn_bag_map_t;
/* W2: the generic walks step 8 bytes between the reference words of these three objects (FMN_KID_STRIDE, fmn_rt.h) */
FMN_STATIC_ASSERT(FMN_TAG_TASK_BIND == 0xFFC2u && FMN_TAG_TASK_RECEIVE == 0xFFC5u && FMN_TAG_MAIL == 0xFFC8u
                  && offsetof(fmn_task_bind, b) == offsetof(fmn_task_bind, a) + 8 && offsetof(fmn_task_recv, state) == offsetof(fmn_task_recv, router) + 8
                  && offsetof(fmn_mail, a) == offsetof(fmn_mail, next) + 8 && offsetof(fmn_mail, b) == offsetof(fmn_mail, a) + 8, sched_word_stride);
/* a list cell of references (List.cons with a reference head: tag 1, head and tail) */
typedef struct FMN_ALIAS { fmn_hdr h; fmn_ref head; fmn_ref tail; } fmn_sched_cell;

/* the kinds of a binding (the runtime's version of Elm's binding callbacks) */
enum { FMN_BIND_SPAWN, FMN_BIND_SPAWN_UNIT, FMN_BIND_SEND_SELF, FMN_BIND_KILL, FMN_BIND_SEND_TO_APP, FMN_BIND_SLEEP, FMN_BIND_NOW, FMN_BIND_INTERVAL,
       FMN_BIND_HERE, FMN_BIND_ZONE };
enum { FMN_MAIL_FX, FMN_MAIL_SELF };
enum { FMN_MGR_ELM, FMN_MGR_PORT_OUT, FMN_MGR_PORT_IN };

#define FMN_W_UNIT fmn_w_b(0)

static FMN_UNUSED fmn_ref fmn_sched_dupw(fmn_word w, int isref) { if (isref) FMN_RC_DUP(w.p); return isref ? w.p : NULL; }

static fmn_ref fmn_sched_cons(fmn_ref head, fmn_ref tail) {        /* consumes both */
  fmn_sched_cell *c = (fmn_sched_cell *)fmn_alloc(sizeof(fmn_sched_cell), 1u, 2);
  c->head = head; c->tail = tail;
  return &c->h;
}

/* ---- tasks (Scheduler.js: succeed, fail, binding, andThen, onError, receive) ---- */

static fmn_ref fmn_task_val_new(uint16_t tag, fmn_word v, int isref) {
  fmn_task_val *t = (fmn_task_val *)fmn_alloc(sizeof(fmn_task_val), tag, isref ? 1 : 0);
  t->v = v;
  return &t->h;
}
static FMN_UNUSED fmn_ref fmn_task_succeed(fmn_word v, int isref) { return fmn_task_val_new(FMN_TAG_TASK_SUCCEED, v, isref); }
static FMN_UNUSED fmn_ref fmn_task_fail(fmn_word v, int isref) { return fmn_task_val_new(FMN_TAG_TASK_FAIL, v, isref); }

static fmn_ref fmn_task_chain_new(uint16_t tag, fmn_ref cb, fmn_ref task) {
  fmn_task_chain *t = (fmn_task_chain *)fmn_alloc(sizeof(fmn_task_chain), tag, 2);
  t->cb = cb; t->task = task;
  return &t->h;
}
static FMN_UNUSED fmn_ref fmn_task_and_then(fmn_ref cb, fmn_ref task) { return fmn_task_chain_new(FMN_TAG_TASK_ANDTHEN, cb, task); }
static FMN_UNUSED fmn_ref fmn_task_on_error(fmn_ref cb, fmn_ref task) { return fmn_task_chain_new(FMN_TAG_TASK_ONERROR, cb, task); }

/* a binding: a and b are stored (consumed); nref = how many of a, b (in this order) are references */
static fmn_ref fmn_task_bind_new(uint32_t kind, fmn_word a, fmn_word b, int nref, double ms) {
  fmn_task_bind *t = (fmn_task_bind *)fmn_alloc(sizeof(fmn_task_bind), FMN_TAG_TASK_BIND, (uint16_t)nref);
  t->a = a; t->b = b; t->ms = ms; t->kind = kind;
  return &t->h;
}
static FMN_UNUSED fmn_ref fmn_task_spawn(fmn_ref task) { return fmn_task_bind_new(FMN_BIND_SPAWN, fmn_w_p(task), FMN_W_UNIT, 1, 0); }
/* `Elm.Kernel.Scheduler.spawn` in Task.spawnCmd, whose annotation says `Task x ()`: the same, but the result is () (in JavaScript the
   process is returned and never looked at; here a reference typed as () would never be released) */
static FMN_UNUSED fmn_ref fmn_task_spawn_unit(fmn_ref task) { return fmn_task_bind_new(FMN_BIND_SPAWN_UNIT, fmn_w_p(task), FMN_W_UNIT, 1, 0); }
static FMN_UNUSED fmn_ref fmn_task_kill(fmn_ref proc) { FMN_RC_DUP(proc); return fmn_task_bind_new(FMN_BIND_KILL, fmn_w_p(proc), FMN_W_UNIT, 1, 0); }
static FMN_UNUSED fmn_ref fmn_task_send_to_app(fmn_ref router, fmn_word msg, int isref) {
  FMN_RC_DUP(router); return fmn_task_bind_new(FMN_BIND_SEND_TO_APP, fmn_w_p(router), msg, isref ? 2 : 1, 0);
}
static FMN_UNUSED fmn_ref fmn_task_send_to_self(fmn_ref router, fmn_word msg, int isref) {
  FMN_RC_DUP(router); return fmn_task_bind_new(FMN_BIND_SEND_SELF, fmn_w_p(router), msg, isref ? 2 : 1, 0);
}

/* ---- processes and the run queue ---- */

static int64_t fmn_sched_guid;
static int fmn_sched_working;
static fmn_ref *fmn_rq; static size_t fmn_rq_head, fmn_rq_len, fmn_rq_cap;

static fmn_ref fmn_proc_new(fmn_ref root) {                         /* consumes root */
  fmn_proc *p = (fmn_proc *)fmn_alloc(sizeof(fmn_proc), FMN_TAG_PROC, 3);
  p->root = root; p->stack = fmn_none(); p->mbox = fmn_none(); p->mtail = NULL;
  p->id = fmn_sched_guid++; p->seq = 0; p->timer = -1;
  return &p->h;
}

static void fmn_rq_push(fmn_ref p) {
  if (fmn_rq_len == fmn_rq_cap) {
    size_t cap = fmn_rq_cap == 0 ? 64 : fmn_rq_cap * 2, i;
    fmn_ref *q = (fmn_ref *)malloc(cap * sizeof(fmn_ref));
    if (q == NULL) abort();
    for (i = 0; i < fmn_rq_len; i++) q[i] = fmn_rq[(fmn_rq_head + i) % (fmn_rq_cap ? fmn_rq_cap : 1)];
    free(fmn_rq); fmn_rq = q; fmn_rq_cap = cap; fmn_rq_head = 0;
  }
  fmn_rq[(fmn_rq_head + fmn_rq_len) % fmn_rq_cap] = p; fmn_rq_len++;
}

static void fmn_sched_step(fmn_proc *p);

/* _Scheduler_enqueue: consumes a count of p. A call from outside the scheduler runs everything that becomes runnable before it
   returns; a call from inside a step only queues. */
static void fmn_sched_enqueue(fmn_ref p) {
  fmn_rq_push(p);
  if (fmn_sched_working) return;
  fmn_sched_working = 1;
  while (fmn_rq_len != 0) {
    fmn_ref q = fmn_rq[fmn_rq_head];
    fmn_rq_head = (fmn_rq_head + 1) % fmn_rq_cap; fmn_rq_len--;
    fmn_sched_step((fmn_proc *)q);
    FMN_RC_DROP(q);
  }
  fmn_sched_working = 0;
}

/* _Scheduler_rawSpawn: a new process (the result holds a count; the queue holds another) */
static fmn_ref fmn_sched_raw_spawn(fmn_ref task) {
  fmn_ref p = fmn_proc_new(task);
  FMN_RC_DUP(p);
  fmn_sched_enqueue(p);
  return p;
}

/* _Scheduler_rawSend: consumes the message object; p borrowed. A dead process drops it (no observable difference). */
static void fmn_sched_raw_send(fmn_ref pr, fmn_ref mail) {
  fmn_proc *p = (fmn_proc *)pr;
  if (p->root == FMN_NONE) { FMN_RC_DROP(mail); return; }
  if (p->mbox == FMN_NONE) { FMN_RC_DROP(p->mbox); p->mbox = mail; } else { FMN_RC_DROP(((fmn_mail *)p->mtail)->next); ((fmn_mail *)p->mtail)->next = mail; }
  p->mtail = mail;
  FMN_RC_DUP(pr);
  fmn_sched_enqueue(pr);
}

static fmn_ref fmn_mail_new(uint32_t kind, fmn_word a, fmn_word b, int nref) {   /* nref: the references among a, b */
  fmn_mail *m = (fmn_mail *)fmn_alloc(sizeof(fmn_mail), FMN_TAG_MAIL, (uint16_t)(1 + nref));
  m->next = fmn_none(); m->a = a; m->b = b; m->kind = kind;
  return &m->h;
}

/* the binding's callback(newRoot): the process continues with `task` when the queue reaches it (consumes task; p borrowed) */
static void fmn_sched_resume(fmn_proc *p, fmn_ref task) {
  fmn_ref old = p->root;
  p->root = task;
  FMN_RC_DROP(old);
  FMN_RC_DUP(&p->h);
  fmn_sched_enqueue(&p->h);
}

static fmn_ref fmn_frame_new(fmn_ref cb, fmn_ref rest, uint32_t kind) {   /* consumes cb and rest */
  fmn_frame *f = (fmn_frame *)fmn_alloc(sizeof(fmn_frame), FMN_TAG_FRAME, 2);
  f->cb = cb; f->rest = rest; f->kind = kind;
  return &f->h;
}

static void fmn_proc_pop(fmn_proc *p) {
  fmn_frame *f = (fmn_frame *)p->stack;
  fmn_ref rest = f->rest;
  FMN_RC_DUP(rest);
  p->stack = rest;
  FMN_RC_DROP(&f->h);
}

/* VEC-TASK: the frame popped, its callback owned by the caller. A frame that only the process holds gives its two counts on, so a callback
   that nobody else holds (its Task was run and dropped) has the count 1 and hands its captured values over (fmn_ap1_own). The callback of
   a Task that somebody still holds, to run it again, has a higher count: it is called as before and keeps what it captured. */
static fmn_ref fmn_proc_take(fmn_proc *p) {
  fmn_frame *f = (fmn_frame *)p->stack;
  fmn_ref cb = f->cb, rest = f->rest;
  if (fmn_is_unique(&f->h)) f->h.nptr = 0; else { FMN_RC_DUP(cb); FMN_RC_DUP(rest); }
  p->stack = rest;
  FMN_RC_DROP(&f->h);
  return cb;
}

/* the runtime's own hooks, set by the generated program and by the later parts of this file */
static void (*fmn_app_send_fn)(fmn_word msg);                      /* sendToApp: update, stepper, enqueueEffects (generated) */
static void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b);   /* the bindings that wait: Process.sleep, Time.every (step 5) */
static fmn_ref fmn_sched_receive(fmn_proc *p, fmn_task_recv *r, fmn_mail *m);   /* a manager's loop (below) */
static void fmn_sched_bind_clock(fmn_proc *p, fmn_task_bind *b);   /* Time.now, here, getZoneName (step 5) */

/* the bindings that complete at once: their callback resumes the process (which then waits in the queue behind the others, as in
   Elm), or, for a spawn, the child first */
static void fmn_sched_bind(fmn_proc *p) {
  fmn_task_bind *b = (fmn_task_bind *)p->root;
  FMN_RC_DUP(&b->h);
  switch (b->kind) {
  case FMN_BIND_SPAWN: case FMN_BIND_SPAWN_UNIT: {
    fmn_ref child;
    FMN_RC_DUP(b->a.p);
    child = fmn_sched_raw_spawn(b->a.p);
    if (b->kind == FMN_BIND_SPAWN_UNIT) { FMN_RC_DROP(child); fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0)); }
    else fmn_sched_resume(p, fmn_task_succeed(fmn_w_p(child), 1));
    break; }
  case FMN_BIND_SEND_SELF: {
    fmn_router *r = (fmn_router *)b->a.p;
    int isref = b->h.nptr == 2;
    if (isref) FMN_RC_DUP(b->b.p);
    fmn_sched_raw_send(r->proc, fmn_mail_new(FMN_MAIL_SELF, b->b, FMN_W_UNIT, isref));
    fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
    break; }
  case FMN_BIND_KILL: {
    fmn_proc *q = (fmn_proc *)b->a.p;
    fmn_ref root = q->root, stack = q->stack;
    if (q->timer >= 0) fmn_sched_bind_async(q, NULL);             /* cancels the pending timer */
    q->seq++;
    q->root = fmn_none(); q->stack = fmn_none();
    FMN_RC_DROP(root); FMN_RC_DROP(stack);
    if (q != p && q->mbox != FMN_NONE) {                          /* MT-F1b: nobody reads its mail any more, and another thread may drop q last */
      fmn_ref mbox = q->mbox;                                     /* (a self kill gets a new root below; its mailbox goes when the process ends) */
      q->mbox = fmn_none(); q->mtail = NULL;
      FMN_RC_DROP(mbox);
    }
    fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
    break; }
  case FMN_BIND_SEND_TO_APP: {
    int isref = b->h.nptr == 2;
    if (isref) FMN_RC_DUP(b->b.p);
    fmn_app_send_fn(b->b);
    fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
    break; }
  case FMN_BIND_NOW: case FMN_BIND_HERE: case FMN_BIND_ZONE:
    fmn_sched_bind_clock(p, b);
    break;
  default:
    fmn_sched_bind_async(p, b);
    break;
  }
  FMN_RC_DROP(&b->h);
}

/* _Scheduler_step */
static void fmn_sched_step(fmn_proc *p) {
  while (p->root != FMN_NONE) {
    fmn_ref r = p->root;
    uint16_t tag = r->tag;
    if (tag == FMN_TAG_TASK_SUCCEED || tag == FMN_TAG_TASK_FAIL) {
      uint32_t want = tag == FMN_TAG_TASK_SUCCEED ? 0u : 1u;
      fmn_word v, nr;
      int isref = r->nptr != 0;
      while (p->stack != FMN_NONE && ((fmn_frame *)p->stack)->kind != want) fmn_proc_pop(p);
      if (p->stack == FMN_NONE) return;                            /* done: a failure of a spawned task is silent */
      v = ((fmn_task_val *)r)->v;
      if (isref) { if (fmn_is_unique(r)) r->nptr = 0; else FMN_RC_DUP(v.p); }   /* T1c-3: a task with one holder gives its value up (no second count) */
      nr = fmn_ap1_own(fmn_proc_take(p), isref ? 1u : 0u, v);      /* VEC-TASK: the frame goes first, so it holds nothing during the callback */
      p->root = nr.p;
      FMN_RC_DROP(r);
    } else if (tag == FMN_TAG_TASK_BIND) {
      fmn_sched_bind(p);
      return;
    } else if (tag == FMN_TAG_TASK_RECEIVE) {
      fmn_mail *m;
      if (p->mbox == FMN_NONE) return;
      m = (fmn_mail *)p->mbox;
      p->mbox = m->next;                                          /* the count of `next` passes to the process */
      if (p->mbox == FMN_NONE) p->mtail = NULL;
      m->next = fmn_none();
      p->root = fmn_sched_receive(p, (fmn_task_recv *)r, m);
      FMN_RC_DROP(&m->h);
      FMN_RC_DROP(r);
    } else {                                                        /* AND_THEN, ON_ERROR: push a frame, run the inner task */
      fmn_task_chain *c = (fmn_task_chain *)r;
      fmn_ref task = c->task;
      p->stack = fmn_frame_new(c->cb, p->stack, tag == FMN_TAG_TASK_ANDTHEN ? 0u : 1u);
      p->root = task;
      if (fmn_is_unique(r)) r->nptr = 0; else { FMN_RC_DUP(c->cb); FMN_RC_DUP(task); }   /* VEC-TASK: a chain with one holder gives both up */
      FMN_RC_DROP(r);
    }
  }
}

/* ---- bags (Platform.js: leaf, batch, map) ---- */

static FMN_UNUSED fmn_ref fmn_bag_leaf(uint32_t mgr, fmn_word v, int isref) {
  fmn_bag_leaf_t *b = (fmn_bag_leaf_t *)fmn_alloc(sizeof(fmn_bag_leaf_t), FMN_TAG_BAG_LEAF, isref ? 1 : 0);
  b->v = v; b->mgr = mgr;
  return &b->h;
}
static FMN_UNUSED fmn_ref fmn_bag_batch(fmn_ref list) {
  fmn_bag_node_t *b = (fmn_bag_node_t *)fmn_alloc(sizeof(fmn_bag_node_t), FMN_TAG_BAG_NODE, 1);
  b->list = list;
  return &b->h;
}
static FMN_UNUSED fmn_ref fmn_bag_map(fmn_ref f, fmn_ref bag, uint32_t pair) {
  fmn_bag_map_t *b = (fmn_bag_map_t *)fmn_alloc(sizeof(fmn_bag_map_t), FMN_TAG_BAG_MAP, 2);
  b->f = f; b->bag = bag; b->pair = pair;
  return &b->h;
}

/* ---- effect managers (Platform.js: createManager, instantiateManager, setupEffects) ---- */

typedef struct fmn_mgr {
  const char *name;
  int kind, has_cmd, has_sub, state_ref;
  fmn_ref init, on_effects, on_self;            /* a task and two closures (owned by the table) */
  const fmn_ref *cmd_maps, *sub_maps;           /* cmdMap/subMap closures, one per map pair of the program (static) */
  fmn_ref router;
  fmn_ref cmds, subs;                           /* the lists being gathered by a dispatch */
  void (*port_out)(fmn_word value);             /* an outgoing port: prints the value (step 7) */
  fmn_ref port_subs;                            /* an incoming port: the current subscriptions (step 7) */
  int port_ref;                                 /* an incoming port: its payload is a reference */
} fmn_mgr;

#ifndef FMN_MAX_MGR
#  define FMN_MAX_MGR 64
#endif
static fmn_mgr fmn_mgrs[FMN_MAX_MGR];
static int fmn_nmgr;

/* the table entry of a manager compiled from Elm (generated code, in Elm's order of _Platform_effectManagers); consumes init */
static FMN_UNUSED void fmn_mgr_def(const char *name, fmn_ref init, fmn_ref on_effects, fmn_ref on_self, const fmn_ref *cmd_maps,
                                   const fmn_ref *sub_maps, int has_cmd, int has_sub, int state_ref) {
  fmn_mgr *m;
  if (fmn_nmgr == FMN_MAX_MGR) { fprintf(stderr, "too many effect managers\n"); abort(); }
  m = &fmn_mgrs[fmn_nmgr++];
  memset(m, 0, sizeof *m);
  m->name = name; m->kind = FMN_MGR_ELM; m->init = init; m->on_effects = on_effects; m->on_self = on_self;
  m->cmd_maps = cmd_maps; m->sub_maps = sub_maps; m->has_cmd = has_cmd; m->has_sub = has_sub; m->state_ref = state_ref;
  m->router = FMN_NONE; m->cmds = FMN_NONE; m->subs = FMN_NONE; m->port_subs = fmn_none();
}

/* the loop of a manager: loop state = andThen loop (receive (\msg -> ...)); the closure captures the router */
typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref router; } fmn_mgr_loop_clo;
static fmn_word fmn_mgr_loop_entry(fmn_ref self, fmn_word state);
static const fmn_code fmn_mgr_loop_code = { (void (*)(void))fmn_mgr_loop_entry, 1u FMN_CODE_OWN0 };

static fmn_ref fmn_task_receive(fmn_ref router, fmn_word state, int isref) {    /* consumes both */
  fmn_task_recv *t = (fmn_task_recv *)fmn_alloc(sizeof(fmn_task_recv), FMN_TAG_TASK_RECEIVE, isref ? 2 : 1);
  t->router = router; t->state = state;
  return &t->h;
}

static fmn_word fmn_mgr_loop_entry(fmn_ref self, fmn_word state) {
  fmn_ref router = ((fmn_mgr_loop_clo *)self)->router;
  int isref = fmn_mgrs[((fmn_router *)router)->mgr].state_ref;
  FMN_RC_DUP(self); FMN_RC_DUP(router);
  return fmn_w_p(fmn_task_and_then(self, fmn_task_receive(router, state, isref)));
}

/* the receive callback of the loop: SELF -> onSelfMsg router value state; fx -> onEffects router cmds (subs) state */
static fmn_ref fmn_sched_receive(fmn_proc *p, fmn_task_recv *r, fmn_mail *m) {
  fmn_mgr *g = &fmn_mgrs[((fmn_router *)r->router)->mgr];
  fmn_word state = r->state, res;
  uint32_t sbit = g->state_ref ? 1u : 0u;
  (void)p;
  if (g->state_ref) FMN_RC_DUP(state.p);
  FMN_RC_DUP(r->router);
  if (m->kind == FMN_MAIL_SELF) {
    int vref = m->h.nptr == 2;
    if (vref) FMN_RC_DUP(m->a.p);
    res = fmn_ap3(g->on_self, 1u | (vref ? 2u : 0u) | (sbit << 2), fmn_w_p(r->router), m->a, state);
  } else if (g->has_cmd && g->has_sub) {
    FMN_RC_DUP(m->a.p); FMN_RC_DUP(m->b.p);
    res = fmn_ap4(g->on_effects, 7u | (sbit << 3), fmn_w_p(r->router), m->a, m->b, state);
  } else {
    fmn_ref list = g->has_cmd ? m->a.p : m->b.p;
    FMN_RC_DUP(list);
    res = fmn_ap3(g->on_effects, 3u | (sbit << 2), fmn_w_p(r->router), fmn_w_p(list), state);
  }
  return res.p;
}

/* _Platform_setupEffects: every manager gets its router and process, in table order; each process runs its init at once */
static FMN_UNUSED void fmn_platform_setup(void) {
  int i;
  for (i = 0; i < fmn_nmgr; i++) {
    fmn_mgr *g = &fmn_mgrs[i];
    fmn_router *r = (fmn_router *)fmn_alloc(sizeof(fmn_router), FMN_TAG_ROUTER, 1);
    fmn_mgr_loop_clo *loop = (fmn_mgr_loop_clo *)fmn_alloc(sizeof(fmn_mgr_loop_clo), FMN_TAG_CLOSURE, 1);
    fmn_ref proc;
    r->mgr = (uint32_t)i;
    g->router = &r->h;
    loop->code = &fmn_mgr_loop_code; loop->router = &r->h; FMN_RC_DUP(&r->h);
    FMN_RC_DUP(g->init);
    proc = fmn_proc_new(fmn_task_and_then(&loop->h, g->init));
    r->proc = proc;                                                 /* the router's count */
    FMN_RC_DUP(proc);
    fmn_sched_enqueue(proc);
  }
}

/* ---- dispatch (Platform.js: enqueueEffects, dispatchEffects, gatherEffects, toEffect, insert) ---- */

typedef struct fmn_taggers { fmn_ref f; uint32_t pair; const struct fmn_taggers *rest; } fmn_taggers;
static fmn_word fmn_port_in_compose(fmn_ref outer, fmn_ref inner, uint32_t pair, int payload_ref);  /* step 7 */

static void fmn_gather(int is_cmd, fmn_ref bag, const fmn_taggers *tg) {
  switch (bag->tag) {
  case FMN_TAG_BAG_LEAF: {
    fmn_bag_leaf_t *l = (fmn_bag_leaf_t *)bag;
    fmn_mgr *g = &fmn_mgrs[l->mgr];
    fmn_word v = l->v;
    const fmn_taggers *t;
    FMN_RC_DUP(v.p);
    for (t = tg; t != NULL; t = t->rest) {                         /* the innermost tagger first */
      FMN_RC_DUP(t->f);
      if (g->kind == FMN_MGR_ELM) v = fmn_ap2(is_cmd ? g->cmd_maps[t->pair] : g->sub_maps[t->pair], 3u, fmn_w_p(t->f), v);
      else if (g->kind == FMN_MGR_PORT_IN) v = fmn_port_in_compose(t->f, v.p, t->pair, g->port_ref);
      else FMN_RC_DROP(t->f);                                      /* an outgoing port's cmdMap ignores the tagger */
    }
    if (is_cmd) g->cmds = fmn_sched_cons(v.p, g->cmds); else g->subs = fmn_sched_cons(v.p, g->subs);
    return; }
  case FMN_TAG_BAG_NODE: {
    fmn_ref l;
    for (l = ((fmn_bag_node_t *)bag)->list; l->tag == 1u; l = ((fmn_sched_cell *)l)->tail) fmn_gather(is_cmd, ((fmn_sched_cell *)l)->head, tg);
    return; }
  case FMN_TAG_BAG_MAP: {
    fmn_bag_map_t *m = (fmn_bag_map_t *)bag;
    fmn_taggers n;
    n.f = m->f; n.pair = m->pair; n.rest = tg;
    fmn_gather(is_cmd, m->bag, &n);
    return; }
  default:                                                          /* Cmd.none, Sub.none */
    return;
  }
}

static void fmn_platform_dispatch(fmn_ref cmd, fmn_ref sub) {
  int i;
  for (i = 0; i < fmn_nmgr; i++) { fmn_mgrs[i].cmds = fmn_nil(); fmn_mgrs[i].subs = fmn_nil(); }
  fmn_gather(1, cmd, NULL);
  fmn_gather(0, sub, NULL);
  for (i = 0; i < fmn_nmgr; i++) {
    fmn_mgr *g = &fmn_mgrs[i];
    fmn_ref cmds = g->cmds, subs = g->subs;
    g->cmds = FMN_NONE; g->subs = FMN_NONE;
    fmn_sched_raw_send(((fmn_router *)g->router)->proc, fmn_mail_new(FMN_MAIL_FX, fmn_w_p(cmds), fmn_w_p(subs), 2));
  }
}

/* _Platform_enqueueEffects: consumes both bags. Effects of a synchronous command run inside a dispatch wait for the batch in progress. */
static fmn_ref *fmn_fxq; static size_t fmn_fxq_head, fmn_fxq_len, fmn_fxq_cap;
static int fmn_fx_active;

static FMN_UNUSED void fmn_platform_enqueue(fmn_ref cmd, fmn_ref sub) {
  if (fmn_fxq_head + fmn_fxq_len + 2 > fmn_fxq_cap) {
    size_t cap = fmn_fxq_cap == 0 ? 64 : fmn_fxq_cap * 2;
    fmn_ref *q;
    if (fmn_fxq_head > 0) { memmove(fmn_fxq, fmn_fxq + fmn_fxq_head, fmn_fxq_len * sizeof(fmn_ref)); fmn_fxq_head = 0; }
    if (fmn_fxq_len + 2 > fmn_fxq_cap) {
      q = (fmn_ref *)realloc(fmn_fxq, cap * sizeof(fmn_ref));
      if (q == NULL) abort();
      fmn_fxq = q; fmn_fxq_cap = cap;
    }
  }
  fmn_fxq[fmn_fxq_head + fmn_fxq_len++] = cmd;
  fmn_fxq[fmn_fxq_head + fmn_fxq_len++] = sub;
  if (fmn_fx_active) return;
  fmn_fx_active = 1;
  while (fmn_fxq_len != 0) {
    fmn_ref c = fmn_fxq[fmn_fxq_head], s = fmn_fxq[fmn_fxq_head + 1];
    fmn_fxq_head += 2; fmn_fxq_len -= 2;
    if (fmn_fxq_len == 0) fmn_fxq_head = 0;
    fmn_platform_dispatch(c, s);
    FMN_RC_DROP(c); FMN_RC_DROP(s);
  }
  fmn_fx_active = 0;
}

/* ---- the event loop (step 5; docs/EFFECTS-DESIGN.md 3.3, D-fx-5, D-fx-7) ----
 *
 * One thread. The loop runs the timers in order of (deadline, creation); each one resumes a process (Process.sleep) or spawns its task
 * (Time.every's setInterval), and the scheduler then runs everything that became runnable before the next timer: one event at a time,
 * as one JavaScript turn. The program ends when no timer is left (node ends when nothing is pending). Delays as node takes them
 * (fmn_timer_delay): outside [1, 2^31-1] ms is 1 ms, else truncated (so `sleep 0`, `sleep 1.5` and `sleep 1` wait the same and run in
 * the order they were made); an interval re-arms from the time its tick runs (node's rule).
 * Clock: Time.now is the wall clock in ms (Date.now), the timers use the monotonic clock. FMN_TIME=<ms> (decision D-fx-7, tests): a
 * virtual clock that starts at that time; the loop never sleeps, it moves the clock to the next deadline, so the order and the values
 * of a program with timers are the same on every run. Debug.log output is flushed before the loop waits. */

#include <time.h>
#if defined(__unix__) || defined(__APPLE__)
#  include <unistd.h>
#endif

typedef struct { double deadline; uint64_t seq; fmn_ref proc; fmn_ref task; double period; } fmn_timer;
static fmn_timer *fmn_tm; static size_t fmn_tm_len, fmn_tm_cap;
static uint64_t fmn_tm_seq;
static int fmn_clock_virtual = -1;            /* -1 not read yet, 0 real, 1 FMN_TIME */
static double fmn_clock_vnow, fmn_clock_base;

static double fmn_clock_mono(void) {
#if defined(CLOCK_MONOTONIC)
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)t.tv_sec * 1000.0 + (double)t.tv_nsec / 1e6;
#else
  return (double)clock() * 1000.0 / CLOCKS_PER_SEC;
#endif
}
static void fmn_clock_init(void) {
  const char *v;
  if (fmn_clock_virtual >= 0) return;
  v = getenv("FMN_TIME");
  if (v != NULL && *v != 0) { fmn_clock_virtual = 1; fmn_clock_base = strtod(v, NULL); fmn_clock_vnow = 0; }
  else { fmn_clock_virtual = 0; fmn_clock_base = fmn_clock_mono(); }
}
/* the time of the loop in ms since the start (monotonic, or virtual) */
static double fmn_loop_now(void) { fmn_clock_init(); return fmn_clock_virtual ? fmn_clock_vnow : fmn_clock_mono() - fmn_clock_base; }
/* Time.now: ms since the epoch */
static int64_t fmn_time_now_ms(void) {
  fmn_clock_init();
  if (fmn_clock_virtual) return (int64_t)(fmn_clock_base + fmn_clock_vnow);
#if defined(CLOCK_REALTIME)
  { struct timespec t; clock_gettime(CLOCK_REALTIME, &t); return (int64_t)t.tv_sec * 1000 + (int64_t)(t.tv_nsec / 1000000); }
#else
  return (int64_t)time(NULL) * 1000;
#endif
}

static int fmn_tm_less(const fmn_timer *a, const fmn_timer *b) { return a->deadline < b->deadline || (a->deadline == b->deadline && a->seq < b->seq); }
static void fmn_tm_up(size_t i) {
  while (i > 0) { size_t p = (i - 1) / 2; fmn_timer t; if (!fmn_tm_less(&fmn_tm[i], &fmn_tm[p])) break; t = fmn_tm[i]; fmn_tm[i] = fmn_tm[p]; fmn_tm[p] = t; i = p; }
}
static void fmn_tm_down(size_t i) {
  for (;;) {
    size_t l = 2 * i + 1, r = l + 1, m = i; fmn_timer t;
    if (l < fmn_tm_len && fmn_tm_less(&fmn_tm[l], &fmn_tm[m])) m = l;
    if (r < fmn_tm_len && fmn_tm_less(&fmn_tm[r], &fmn_tm[m])) m = r;
    if (m == i) return;
    t = fmn_tm[i]; fmn_tm[i] = fmn_tm[m]; fmn_tm[m] = t; i = m;
  }
}
/* a delay as node's setTimeout/setInterval take it (E2 review fix 2, checked on node 21): a delay outside [1, 2^31-1] ms (below 1,
   NaN, above 2^31-1, Infinity; tested before truncation, so 2147483647.2 is out) is 1 ms, any other is truncated to whole ms; equal
   delays then fire in creation order. The result is a whole number in [1, 2^31-1], so a deadline is always finite. */
static double fmn_timer_delay(double ms) { return (ms >= 1 && ms <= 2147483647.0) ? (double)(int64_t)ms : 1; }

/* a timer for a process (one count) and, for an interval, its task (one count); ms is a delay from fmn_timer_delay */
static void fmn_tm_add(fmn_proc *p, fmn_ref task, double ms, double period) {
  if (fmn_tm_len == fmn_tm_cap) {
    size_t cap = fmn_tm_cap == 0 ? 16 : fmn_tm_cap * 2;
    fmn_timer *t = (fmn_timer *)realloc(fmn_tm, cap * sizeof(fmn_timer));
    if (t == NULL) abort();
    fmn_tm = t; fmn_tm_cap = cap;
  }
  FMN_RC_DUP(&p->h);
  fmn_tm[fmn_tm_len].deadline = fmn_loop_now() + ms; fmn_tm[fmn_tm_len].seq = fmn_tm_seq++;
  fmn_tm[fmn_tm_len].proc = &p->h; fmn_tm[fmn_tm_len].task = task; fmn_tm[fmn_tm_len].period = period;
  fmn_tm_up(fmn_tm_len++);
  p->timer = 1;
}
static fmn_timer fmn_tm_pop_at(size_t i) {
  fmn_timer t = fmn_tm[i];
  fmn_tm[i] = fmn_tm[--fmn_tm_len];
  if (i < fmn_tm_len) { fmn_tm_down(i); fmn_tm_up(i); }
  return t;
}
/* the cancel function of a binding (clearTimeout, clearInterval): removes the timers of p */
static void fmn_tm_cancel(fmn_proc *p) {
  size_t i = 0;
  while (i < fmn_tm_len) {
    if (fmn_tm[i].proc == &p->h) { fmn_timer t = fmn_tm_pop_at(i); FMN_RC_DROP(t.proc); if (t.task != NULL) FMN_RC_DROP(t.task); i = 0; }
    else i++;
  }
  p->timer = -1;
}

/* the bindings that wait (Process.sleep, Time.setInterval); with b == NULL: cancel the pending one of p (kill) */
static void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b) {
  if (b == NULL) { fmn_tm_cancel(p); return; }
  switch (b->kind) {
  case FMN_BIND_SLEEP: fmn_tm_add(p, NULL, fmn_timer_delay(b->ms), 0); break;
  case FMN_BIND_INTERVAL: { double ms = fmn_timer_delay(b->ms); FMN_RC_DUP(b->a.p); fmn_tm_add(p, b->a.p, ms, ms); break; }
  /* FIX-dist: a browser-host binding (kinds 64 host, 65 Http, 67-69 File) reaches here only in a program with no browser host (a WASM
     command, run by wasmtime or node:wasi): a clear error and exit 1, not a trap. Kind numbers are literal: their headers may be absent. */
  case 65u: fflush(stdout); fprintf(stderr, "Http needs the browser host; run the generated index.html\n"); exit(1);
  case 64u: case 67u: case 68u: case 69u: fflush(stdout); fprintf(stderr, "This program needs the browser host (a host binding of kind %u); run the generated index.html\n", (unsigned)b->kind); exit(1);
  default: fprintf(stderr, "internal: a binding of kind %u\n", (unsigned)b->kind); abort();
  }
}

static FMN_UNUSED fmn_ref fmn_task_sleep(double ms) { return fmn_task_bind_new(FMN_BIND_SLEEP, FMN_W_UNIT, FMN_W_UNIT, 0, ms); }
/* Time.setInterval interval task: a binding that never completes; every `interval` ms it spawns the task */
static FMN_UNUSED fmn_ref fmn_task_interval(double ms, fmn_ref task) { return fmn_task_bind_new(FMN_BIND_INTERVAL, fmn_w_p(task), FMN_W_UNIT, 1, ms); }
/* Time.now = Elm.Kernel.Time.now millisToPosix: the result of the function is a Posix (a reference) */
static FMN_UNUSED fmn_ref fmn_task_now(fmn_ref f) { return fmn_task_bind_new(FMN_BIND_NOW, fmn_w_p(f), FMN_W_UNIT, 1, 0); }
/* Time.here and Time.getZoneName (overlay/FmnOverlayTime.elm): the offset of the local zone now, in minutes east of UTC (Elm:
   -(new Date()).getTimezoneOffset()), and the name of the zone (Intl's timeZone: TZ, else the link /etc/localtime, else "") */
static FMN_UNUSED fmn_ref fmn_task_here(void) { return fmn_task_bind_new(FMN_BIND_HERE, FMN_W_UNIT, FMN_W_UNIT, 0, 0); }
static FMN_UNUSED fmn_ref fmn_task_zone(void) { return fmn_task_bind_new(FMN_BIND_ZONE, FMN_W_UNIT, FMN_W_UNIT, 0, 0); }

static int64_t fmn_zone_offset(void) {
#if defined(__unix__) || defined(__APPLE__) || defined(_WIN32)
  time_t t = (time_t)(fmn_time_now_ms() / 1000);
  struct tm lt, gt;
  if (localtime_r(&t, &lt) != NULL && gmtime_r(&t, &gt) != NULL) {     /* tm_gmtoff is not POSIX: the difference of the two */
    int64_t days = lt.tm_year != gt.tm_year ? (lt.tm_year > gt.tm_year ? 1 : -1) : (int64_t)(lt.tm_yday - gt.tm_yday);
    return days * 1440 + (int64_t)(lt.tm_hour - gt.tm_hour) * 60 + (int64_t)(lt.tm_min - gt.tm_min);
  }
#endif
  return 0;
}
static fmn_ref fmn_zone_name(void) {
  const char *tz = getenv("TZ");
  char buf[256];
  if (tz != NULL && *tz == ':') tz++;
  if (tz != NULL && *tz != 0 && strchr(tz, ',') == NULL) return fmn_str_new(tz, (int64_t)strlen(tz));
#if defined(__unix__) || defined(__APPLE__)
  {
    ssize_t n = readlink("/etc/localtime", buf, sizeof buf - 1);
    if (n > 0) {
      const char *z;
      buf[n] = 0;
      z = strstr(buf, "zoneinfo/");
      if (z != NULL) return fmn_str_new(z + 9, (int64_t)strlen(z + 9));
    }
  }
#endif
  (void)buf;
  return fmn_str_new("", (int64_t)strlen(""));
}

/* Random.generate (step 6): elm/random's manager is compiled unchanged; its init seeds from Time.now. FMN_SEED=<n> (D-fx-7) replaces the
   time that the Time.now of the Random manager's own process reads (its init: `initialSeed (posixToMillis time)`), so the seed is n and
   nothing else changes; FMN_TIME fixes it too, with the rest of the clock. */
static int64_t fmn_random_seed_time(fmn_proc *p) {
  const char *v = getenv("FMN_SEED");
  int i;
  if (v != NULL && *v != 0)
    for (i = 0; i < fmn_nmgr; i++)
      if (fmn_mgrs[i].name != NULL && strcmp(fmn_mgrs[i].name, "elm/random:Random") == 0 && fmn_mgrs[i].router != FMN_NONE && ((fmn_router *)fmn_mgrs[i].router)->proc == &p->h)
        return (int64_t)strtoll(v, NULL, 10);
  return fmn_time_now_ms();
}

/* the bindings of the clock complete at once (fmn_sched_bind) */
static void fmn_sched_bind_clock(fmn_proc *p, fmn_task_bind *b) {
  switch (b->kind) {
  case FMN_BIND_NOW: { fmn_word t = fmn_ap1(b->a.p, 0u, fmn_w_i(fmn_random_seed_time(p))); fmn_sched_resume(p, fmn_task_succeed(t, 1)); break; }
  case FMN_BIND_HERE: fmn_sched_resume(p, fmn_task_succeed(fmn_w_i(fmn_zone_offset()), 0)); break;
  case FMN_BIND_ZONE: fmn_sched_resume(p, fmn_task_succeed(fmn_w_p(fmn_zone_name()), 1)); break;
  default: abort();
  }
}

/* run the timers until none is left */
static FMN_UNUSED void fmn_sched_run(void) {
  fmn_clock_init();
  while (fmn_tm_len != 0) {
    fmn_timer t = fmn_tm[0];
    if (fmn_clock_virtual) { if (t.deadline > fmn_clock_vnow) fmn_clock_vnow = t.deadline; }
    else {
      double now = fmn_loop_now();
      if (t.deadline > now) {
#if defined(__unix__) || defined(__APPLE__) || defined(_WIN32)
        struct timespec d;
        double w = t.deadline - now;               /* in (0, 2^31-1]: deadlines are finite (fmn_timer_delay), so the casts are defined */
        long ns;
        fflush(stdout);
        d.tv_sec = (time_t)(w / 1000); ns = (long)((w - (double)d.tv_sec * 1000) * 1e6);
        d.tv_nsec = ns < 0 ? 0 : ns > 999999999L ? 999999999L : ns;
        nanosleep(&d, NULL);
#endif
        continue;
      }
    }
    t = fmn_tm_pop_at(0);
    if (t.task == NULL) {                                           /* Process.sleep: resume the process with () */
      fmn_proc *p = (fmn_proc *)t.proc;
      p->timer = -1;
      if (p->root != FMN_NONE && p->root->tag == FMN_TAG_TASK_BIND) fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
      FMN_RC_DROP(t.proc);
    } else {                                                        /* setInterval: re-arm, then spawn the task */
      /* E2 review fix 3: as node (listOnTimeout: start = getLibuvNow() before the callback, insert(timer, repeat, start) after it), the
         next deadline is the time the tick runs plus the period, not the previous deadline plus the period: after a slow update the
         missed ticks are not fired back to back. Under FMN_TIME the loop time is the deadline, so nothing changes there. */
      fmn_ref task = t.task;
      fmn_tm[fmn_tm_len] = t; fmn_tm[fmn_tm_len].deadline = fmn_loop_now() + t.period; fmn_tm[fmn_tm_len].seq = fmn_tm_seq++;
      if (fmn_tm_len == fmn_tm_cap) abort();
      fmn_tm_up(fmn_tm_len++);
      FMN_RC_DUP(task);
      { fmn_ref q = fmn_sched_raw_spawn(task); FMN_RC_DROP(q); }
    }
  }
  fflush(stdout);
}

/* ---- ports (step 7; docs/EFFECTS-DESIGN.md 1.7, D-fx-4) ----
 *
 * A port is a manager of the run time, in the table in Elm's order (`_Platform_effectManagers`).
 * Outgoing (`port out : T -> Cmd msg`): Elm's manager exactly: init is `Process.sleep 0`, onEffects delivers every value of the list (in
 * list order: the reverse of the batch) to the subscribers and returns init again, so delivery is asynchronous (after the current turn).
 * The C program has one subscriber, the runner: it prints `<port>: <JSON>` on stdout (the JSON of JSON.stringify; the same stream as
 * Debug.log), except a String on a port named `output`, which is printed as its text (workertests' harness: runner.js prints the
 * strings of `output`). The leaf already holds the JSON (the generated encoder ran when the command was made: the value is the same).
 * Incoming (`port inn : (T -> msg) -> Sub msg`): onEffects keeps the subscription list; `fmn_port_send` decodes the JSON with the generated
 * decoder (a value that does not fit is Elm's crash 4: the message and exit 1) and calls sendToApp with each tagger's message, at once.
 * The runner sends the lines of the file in FMN_PORTS_IN (`<port> <JSON>`) after init, before the loop starts, as workertests' runner
 * sends its inputs after `init` returns. A Sub.map over an incoming port composes the taggers (Elm's incomingPortMap). */

static const unsigned char *fmn_subpair_ref;     /* (generated) per Sub.map pair: is the inner message a reference */

typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref outer; fmn_ref inner; uint32_t aref, pref; } fmn_port_compose_clo;
static fmn_word fmn_port_compose_entry(fmn_ref self, fmn_word x) {
  fmn_port_compose_clo *c = (fmn_port_compose_clo *)self;
  fmn_word m = fmn_ap1(c->inner, c->pref, x);
  return fmn_ap1(c->outer, c->aref, m);
}
static const fmn_code fmn_port_compose_code = { (void (*)(void))fmn_port_compose_entry, 1u FMN_CODE_OWN0 };
/* a tagger of an incoming port under a Sub.map of the given pair (both consumed) */
static fmn_word fmn_port_in_compose(fmn_ref outer, fmn_ref inner, uint32_t pair, int payload_ref) {
  fmn_port_compose_clo *c = (fmn_port_compose_clo *)fmn_alloc(sizeof(fmn_port_compose_clo), FMN_TAG_CLOSURE, 2);
  c->code = &fmn_port_compose_code; c->outer = outer; c->inner = inner;
  c->aref = fmn_subpair_ref != NULL && fmn_subpair_ref[pair + 1] ? 1u : 0u; c->pref = payload_ref ? 1u : 0u;
  return fmn_w_p(&c->h);
}

/* the onSelfMsg of a port: never called (a port has no self messages) */
static fmn_word fmn_port_self_entry(fmn_ref self, fmn_word router, fmn_word msg, fmn_word state) {
  (void)self; (void)msg; (void)state; FMN_RC_DROP(router.p);
  return fmn_w_p(fmn_task_succeed(FMN_W_UNIT, 0));
}
static const fmn_code fmn_port_self_code = { (void (*)(void))fmn_port_self_entry, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_port_self_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_port_self_code };

static fmn_mgr *fmn_port_def(const char *name, int kind) {
  fmn_mgr *m;
  if (fmn_nmgr == FMN_MAX_MGR) { fprintf(stderr, "too many effect managers\n"); abort(); }
  m = &fmn_mgrs[fmn_nmgr++];
  memset(m, 0, sizeof *m);
  m->name = name; m->kind = kind; m->on_self = &fmn_port_self_clo.h;
  m->router = FMN_NONE; m->cmds = FMN_NONE; m->subs = FMN_NONE; m->port_subs = fmn_none();
  return m;
}

#ifdef FMN_TAG_JNULL
/* outgoing: onEffects router cmds state = deliver each value, then init (sleep 0) again */
static fmn_word fmn_port_out_effects(fmn_ref self, fmn_word router, fmn_word cmds, fmn_word state) {
  fmn_mgr *g = &fmn_mgrs[((fmn_router *)router.p)->mgr];
  fmn_ref l;
  (void)self; (void)state;
  for (l = cmds.p; l->tag == 1u; l = ((fmn_sched_cell *)l)->tail) {
    fmn_ref v = ((fmn_sched_cell *)l)->head;
    if (v->tag == FMN_TAG_STRING && strcmp(g->name, "output") == 0) {          /* workertests' runner: the text of `output` */
      fwrite(FMN_STR(v)->data, 1, (size_t)FMN_STR(v)->len, stdout); fputc('\n', stdout);
    } else {
      fmn_ref text = fmn_json_encode(0, v);
      fputs(g->name, stdout); fputs(": ", stdout);
      fwrite(FMN_STR(text)->data, 1, (size_t)FMN_STR(text)->len, stdout); fputc('\n', stdout);
      FMN_RC_DROP(text);
    }
  }
  FMN_RC_DROP(router.p); FMN_RC_DROP(cmds.p);
  FMN_RC_DUP(g->init);
  return fmn_w_p(g->init);
}
static const fmn_code fmn_port_out_code = { (void (*)(void))fmn_port_out_effects, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_port_out_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_port_out_code };

static FMN_UNUSED void fmn_port_out_def(const char *name) {
  fmn_mgr *m = fmn_port_def(name, FMN_MGR_PORT_OUT);
  m->init = fmn_task_sleep(0); m->on_effects = &fmn_port_out_clo.h; m->has_cmd = 1; m->has_sub = 0; m->state_ref = 0;
}

/* incoming: onEffects router subs state = keep the subscriptions */
static fmn_word fmn_port_in_effects(fmn_ref self, fmn_word router, fmn_word subs, fmn_word state) {
  fmn_mgr *g = &fmn_mgrs[((fmn_router *)router.p)->mgr];
  fmn_ref old = g->port_subs;
  (void)self; (void)state;
  g->port_subs = subs.p;
  FMN_RC_DROP(old); FMN_RC_DROP(router.p);
  return fmn_w_p(fmn_task_succeed(FMN_W_UNIT, 0));
}
static const fmn_code fmn_port_in_code = { (void (*)(void))fmn_port_in_effects, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_port_in_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_port_in_code };

typedef int (*fmn_port_decode)(fmn_ref json, fmn_word *out);
static fmn_port_decode fmn_port_decoders[FMN_MAX_MGR];

static FMN_UNUSED void fmn_port_in_def(const char *name, fmn_port_decode dec, int payload_ref) {
  fmn_mgr *m = fmn_port_def(name, FMN_MGR_PORT_IN);
  m->init = fmn_task_succeed(FMN_W_UNIT, 0); m->on_effects = &fmn_port_in_clo.h; m->has_cmd = 0; m->has_sub = 1; m->state_ref = 0;
  m->port_ref = payload_ref;
  fmn_port_decoders[fmn_nmgr - 1] = dec;
}

/* app.ports.<name>.send(value): json borrowed */
static void fmn_port_send(const char *name, fmn_ref json) {
  int i;
  for (i = 0; i < fmn_nmgr; i++) {
    fmn_mgr *g = &fmn_mgrs[i];
    if (g->kind == FMN_MGR_PORT_IN && strcmp(g->name, name) == 0) {
      fmn_word v;
      fmn_ref subs, l;
      if (!fmn_port_decoders[i](json, &v)) {
        fflush(stdout);
        fprintf(stderr, "Trying to send an unexpected type of value through port `%s`\n", name);
        exit(1);
      }
      subs = g->port_subs;
      FMN_RC_DUP(subs);                                    /* the list of this moment, as Elm's loop over `subs` */
      for (l = subs; l->tag == 1u; l = ((fmn_sched_cell *)l)->tail) {
        if (g->port_ref) FMN_RC_DUP(v.p);
        fmn_app_send_fn(fmn_ap1(((fmn_sched_cell *)l)->head, g->port_ref ? 1u : 0u, v));
      }
      FMN_RC_DROP(subs);
      if (g->port_ref) FMN_RC_DROP(v.p);
      return;
    }
  }
  fflush(stdout);
  fprintf(stderr, "there is no incoming port `%s`\n", name);
  exit(1);
}

/* the runner's script: FMN_PORTS_IN names a file of lines `<port> <JSON>` */
static FMN_UNUSED void fmn_ports_script(void) {
  const char *path = getenv("FMN_PORTS_IN");
  FILE *f;
  char line[65536];
  if (path == NULL || *path == 0) return;
  f = fopen(path, "r");
  if (f == NULL) { fprintf(stderr, "FMN_PORTS_IN: cannot open %s\n", path); exit(1); }
  while (fgets(line, sizeof line, f) != NULL) {
    char *sp = strchr(line, ' ');
    size_t n = strlen(line);
    fmn_ref text, json;
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
    if (n == 0) continue;
    if (sp == NULL) { fprintf(stderr, "FMN_PORTS_IN: no JSON on the line: %s\n", line); exit(1); }
    *sp = 0;
    text = fmn_str_new(sp + 1, (int64_t)strlen(sp + 1));
    json = fmn_json_parse(text);
    FMN_RC_DROP(text);
    if (json == NULL) { fprintf(stderr, "FMN_PORTS_IN: not JSON: %s\n", sp + 1); exit(1); }
    fmn_port_send(line, json);
    FMN_RC_DROP(json);
  }
  fclose(f);
}
#endif

/* ---- the end of the program (step 8): the effect state is released, so a counted program ends with nothing live ---- */

static FMN_UNUSED void fmn_platform_teardown(void) {
  int i;
  for (i = 0; i < fmn_nmgr; i++) {
    fmn_mgr *g = &fmn_mgrs[i];
    fmn_router *r = (fmn_router *)g->router;
    if (g->router != FMN_NONE) {
      fmn_proc *p = (fmn_proc *)r->proc;
      fmn_ref root = p->root, stack = p->stack, mbox = p->mbox;
      p->root = fmn_none(); p->stack = fmn_none(); p->mbox = fmn_none(); p->mtail = NULL;
      FMN_RC_DROP(root); FMN_RC_DROP(stack); FMN_RC_DROP(mbox);     /* the loop closure and the receive release the router */
      r->proc = fmn_none();
      FMN_RC_DROP(&p->h);
      FMN_RC_DROP(g->router);
    }
    FMN_RC_DROP(g->init); FMN_RC_DROP(g->on_effects); FMN_RC_DROP(g->on_self); FMN_RC_DROP(g->port_subs);
  }
  fmn_nmgr = 0;
  while (fmn_tm_len != 0) { fmn_timer t = fmn_tm[--fmn_tm_len]; FMN_RC_DROP(t.proc); if (t.task != NULL) FMN_RC_DROP(t.task); }
  free(fmn_tm); fmn_tm = NULL; fmn_tm_cap = 0;
  free(fmn_rq); fmn_rq = NULL; fmn_rq_cap = fmn_rq_len = fmn_rq_head = 0;
  free(fmn_fxq); fmn_fxq = NULL; fmn_fxq_cap = fmn_fxq_len = fmn_fxq_head = 0;
}

#endif /* FMN_SCHED_H */
