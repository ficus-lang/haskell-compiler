/* fic_mt_call.h -- T1c-4 (docs/FFI-DESIGN.md FFI-D6; docs/notes/T1C-4.md): a synchronous `extern task` of the user's C in a program with
 * workers. Not a header of its own: fic_conc.h includes it after fic_mt_work.h when FIC_MT is defined.
 *
 * The user's C is called on the loop thread only (it need not be thread safe, and it may keep thread local state). A step of a worker
 * that comes to such a call makes none: the entry of the task (Ficus.Mono.ExternTask: FIC_MT_ON_LOOP) returns a binding of kind
 * FIC_MT_BIND_CALL that holds the call's closure, and the binding is posted as every other one (fic_mt_work.h, "Posted bindings"): the
 * process waits, the other processes of the worker go on, a proxy process on the loop thread runs the closure there (so the shim is
 * called inside a step of the loop thread, as in a program with one thread), and the result, or the error, crosses back as a message.
 *   - A kill before the call has started: the C is not called (the claim, below). A kill during the call does not stop it (no call of C is
 *     interrupted, as with one thread); its result is dropped when it arrives.
 *   - The end: a waiting call keeps the program running, as any posted binding. Cli.exit on a worker during a call: the workers stop at
 *     once, the loop thread when the C has returned; calls that have not started are not made.
 * The runtime's own extern tasks (Cli, Clock, Console, FileSystem: thread safe) and pure externs run on the worker.
 *
 * The claim (every posted binding: these calls, the start of an asynchronous extern task, Browser.Dom, ...). The binding is started on the
 * loop thread, its process may be killed on a worker meanwhile; the proxy can wait long behind other work, and the message of the kill
 * (FIC_MI_CANCEL) can wait behind the proxy. So both sides touch one atomic word in the waiting process, fic_proc.posted:
 *     WAITING    set by the worker before it posts the binding
 *     STARTED    by the proxy's first step, from WAITING only (compare and swap); then, in the same step, the binding is started
 *     CANCELLED  by the kill, before it ends the process, so before anybody can see it dead
 * The proxy that finds CANCELLED starts nothing and waits for its FIC_MI_CANCEL. So after `await` has given Killed, no binding of that
 * process starts any more: what may still run is one that was claimed before the kill (its C may be at its first instruction), exactly
 * as a call that was running at the kill. The word lives as long as the proxy can step: the proxy table holds a count of the process. */

/* on a worker: the task that runs the call of `self` (an extern task's closure, borrowed) on the loop thread */
static FIC_UNUSED fic_ref fic_mt_call_task(fic_ref self) {
  FIC_RC_DUP(self);
  return fic_task_bind_new(FIC_MT_BIND_CALL, fic_w_p(self), FIC_W_UNIT, 1, 0);
}
/* what is posted for it (fic_mt_bind_hook): the call's closure; consumes the binding. The step that made the binding is the only one that
   knows it, so its count of the closure passes on: a closure with one holder moves to the loop thread (its Strings stay local) */
static fic_ref fic_mt_call_take(fic_ref bind) {
  fic_ref call = ((fic_task_bind *)bind)->a.p;
  ((fic_task_bind *)bind)->a.p = fic_none();
  FIC_RC_DROP(bind);
  return call;
}

/* a proxy's first step: the claim, then the call itself, or the binding for the scheduler (which starts it in the same step) */
typedef struct { fic_hdr h; const fic_code *code; fic_ref what; fic_proc *p; int iscall; } fic_mt_start;   /* p: not counted */
static fic_word fic_mt_start_entry(fic_ref self, fic_word u) {
  fic_mt_start *s = (fic_mt_start *)self;
  int32_t want = FIC_MT_WAITING;
  if (!__atomic_compare_exchange_n(&s->p->posted, &want, FIC_MT_STARTED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
    return fic_w_p(fic_task_bind_new(FIC_MT_BIND_WAIT, FIC_W_UNIT, FIC_W_UNIT, 0, 0));      /* until its FIC_MI_CANCEL is delivered */
  if (s->iscall) return fic_ap1(s->what, 0u, u);
  FIC_RC_DUP(s->what);
  return fic_w_p(s->what);
}
static const fic_code fic_mt_start_code = { (void (*)(void))fic_mt_start_entry, 1u FIC_CODE_OWN0 };
/* fic_mt_proxy_start (loop thread): the root of the proxy for the posted `what` (consumed) of the process p */
static fic_ref fic_mt_start_task(fic_ref what, fic_proc *p, int iscall) {
  fic_mt_start *s = (fic_mt_start *)fic_alloc(sizeof(fic_mt_start), FIC_TAG_CLOSURE, 1);
  s->code = &fic_mt_start_code; s->what = what; s->p = p; s->iscall = iscall;
  return fic_task_and_then(&s->h, fic_task_succeed(FIC_W_UNIT, 0));
}
/* the first statement of the entry of a user's synchronous extern task */
#define FIC_MT_ON_LOOP(self) do { if (fic_mt_self != 0) return fic_w_p(fic_mt_call_task(self)); } while (0)
