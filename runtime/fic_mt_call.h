/* fic_mt_call.h -- T1c-4 (docs/FFI-DESIGN.md FFI-D6; docs/notes/T1C-4.md): a synchronous `extern task` of the user's C in a program with
 * workers. Not a header of its own: fic_conc.h includes it after fic_mt_work.h when FIC_MT is defined.
 *
 * The user's C is called on the loop thread only (it need not be thread safe, and it may keep thread local state). A step of a worker
 * that comes to such a call makes none: the entry of the task (Ficus.Mono.ExternTask: FIC_MT_ON_LOOP) returns a binding of kind
 * FIC_MT_BIND_CALL that holds the call's closure, and the binding is posted as every other one (fic_mt_work.h, "Posted bindings"): the
 * process waits, the other processes of the worker go on, a proxy process on the loop thread runs the closure there (so the shim is
 * called inside a step of the loop thread, as in a program with one thread), and the result, or the error, crosses back as a message.
 *   - A kill before the call has started drops the proxy: the C is not called. So a process that has seen the exit Killed (await) knows
 *     that no call of the killed process starts after that. The loop thread runs each item and then the queue, so a cancel that is
 *     posted behind a call would come too late: while a cancel is on its way a call waits one turn (fic_mt_call_later). A kill during the call does not stop it (no call of C is
 *     interrupted, as with one thread); its result is dropped when it arrives.
 *   - The end: a waiting call keeps the program running, as any posted binding. Cli.exit on a worker during a call: the workers stop at
 *     once, the loop thread when the C has returned; calls that have not started are not made.
 * The runtime's own extern tasks (Cli, Clock, Console, FileSystem: thread safe) and pure externs run on the worker. */

/* on a worker: the task that runs the call of `self` (an extern task's closure, borrowed) on the loop thread */
static FIC_UNUSED fic_ref fic_mt_call_task(fic_ref self) {
  FIC_RC_DUP(self);
  return fic_task_bind_new(FIC_MT_BIND_CALL, fic_w_p(self), FIC_W_UNIT, 1, 0);
}
/* what is posted for it (fic_mt_bind_hook): the call again, as a task; consumes the binding. The step that made the binding is the only one
   that knows it, so its count of the closure passes on: a closure with one holder moves to the loop thread (its Strings stay local) */
static fic_ref fic_mt_call_root(fic_ref bind) {
  fic_ref call = ((fic_task_bind *)bind)->a.p;
  ((fic_task_bind *)bind)->a.p = fic_none();
  FIC_RC_DROP(bind);
  return fic_task_and_then(call, fic_task_succeed(FIC_W_UNIT, 0));
}
/* fic_mt_proxy_start (loop thread): 1 when the proxy of a call is queued later, behind the items posted so far: one of them is a cancel,
   perhaps of this call (its proxy then has no root, and its step does nothing). Takes the queue's count */
static int fic_mt_call_later(fic_ref proxy) {
  fic_mt_item *it;
  if (__atomic_load_n(&fic_mt_cancels, __ATOMIC_ACQUIRE) == 0) return 0;
  it = fic_mt_item_new(FIC_MI_CALL); it->p = proxy;
  fic_mt_post_to(0, it);
  return 1;
}
/* the first statement of the entry of a user's synchronous extern task */
#define FIC_MT_ON_LOOP(self) do { if (fic_mt_self != 0) return fic_w_p(fic_mt_call_task(self)); } while (0)
