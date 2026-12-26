/* fmn_mt_rx.h -- T1c-4 (docs/T1C-REFRESH.md section 6; docs/notes/T1C-4.md): the workers of a native GUI program (runtime/fmn_host_rx.c). Not
 * a header of its own: fmn_conc.h includes it after fmn_mt_work.h when FMN_MT is defined; FMN_HOST_RX is fmn_host_pre.h's.
 *
 * The program thread, on which the host makes every call and gets every hook (fmn_host.h), is the loop thread. Workers never call a
 * hook and never reach the DOM, a port or a host binding: what they need from there is posted (fmn_mt_work.h), and fmn_post's wake fd is
 * the host's watch 0, so the host answers with fmn_rx_ready(0, ...) on the program thread. Nothing of the host API changes:
 *   - the threads start at the first spawn (fmn_mt_spawn.h); a program that never spawns has none;
 *   - the slice, fmn_rx_budget, -3 and the park (-4) are the program thread's: workers go on meanwhile, and their items wait in the post
 *     queue. An item that the host lets in while a slice has left work queued waits here until that work has ended, as a callback
 *     waits in Elm for the running turn (fmn_mt_rx_hold): the calls then return -3 and fmn_rx_continue runs the items;
 *   - fmn_rx_holds counts the busy workers too. (Under FMN_TIME, its only reader, every domain runs on the program thread.);
 *   - fmn_rx_stop stops and joins every worker first, before the runtime or the host drops anything. It waits for the step each one is
 *     in, however long: the process lives on (a reload starts the program again), so the 100 ms rule of fmn_mt_stop.h, which ends
 *     the process, is not for it (FMN_MT_JOIN_ALL). fmn_rx_start may then start the program again: fmn_mt_rx_reset. */
#ifdef FMN_HOST_RX
#define FMN_MT_WORKERS 1                 /* fmn_host_rx.c: a program with Concurrent's MT scheduler */
#ifndef FMN_MT_JOIN_ALL
#  define FMN_MT_JOIN_ALL 1
#endif

static fmn_mt_item *fmn_mt_rx_head, *fmn_mt_rx_tail;                /* the items that wait for the queued work (program thread) */
static int fmn_wy_waiting(void);                                   /* runtime/fmn_wasm_yield.h */

/* 1: the item waits (in order: behind those that wait already) */
static int fmn_mt_rx_hold(fmn_mt_item *it) {
  if (fmn_mt_rx_head == NULL && (fmn_sched_working || !fmn_wy_waiting())) return 0;
  if (fmn_mt_rx_tail != NULL) fmn_mt_rx_tail->next = it; else fmn_mt_rx_head = it;
  fmn_mt_rx_tail = it;
  return 1;
}
/* fmn_rx_continue, when no other work is queued: the items that waited, then the queue (within the call's budget) */
static void fmn_mt_rx_run(void) {
  fmn_mt_item *it = fmn_mt_rx_head;
  fmn_mt_rx_head = fmn_mt_rx_tail = NULL;
  fmn_mt_run_items(it, 0);
  fmn_sched_enqueue(NULL);
}
/* the stop, after the join */
static void fmn_mt_rx_drop(void) {
  while (fmn_mt_rx_head != NULL) { fmn_mt_item *it = fmn_mt_rx_head; fmn_mt_rx_head = it->next; fmn_mt_item_drop(it); }
  fmn_mt_rx_tail = NULL;
}
static int64_t fmn_mt_rx_busy(void) { return __atomic_load_n(&fmn_mt_busy_n, __ATOMIC_ACQUIRE); }

/* after the teardown (one thread, every object of the run is dead or lost): the state back to its value at load (fmn_rx_reset). The
   memory of the workers' pools goes back too: their threads are gone, nothing would allocate from it again */
static void fmn_mt_rx_reset(void) {
  fmn_mt_started = 0; fmn_mt_rr = 0; fmn_mt_busy_n = 0; fmn_mt_left_n = 0; fmn_mt_stop_flag = 0; fmn_mt_gstuck = 0;
#ifndef FMN_NO_POOL
  fmn_mt_pool_release_others();
#endif
}
#endif
