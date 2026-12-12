/* fic_mt_rx.h -- T1c-4 (docs/T1C-REFRESH.md section 6; docs/notes/T1C-4.md): the workers of a native GUI program (runtime/fic_host_rx.c). Not
 * a header of its own: fic_conc.h includes it after fic_mt_work.h when FIC_MT is defined; FIC_HOST_RX is fic_host_pre.h's.
 *
 * The program thread, on which the host makes every call and gets every hook (fic_host.h), is the loop thread. Workers never call a
 * hook and never reach the DOM, a port or a host binding: what they need from there is posted (fic_mt_work.h), and fic_post's wake fd is
 * the host's watch 0, so the host answers with fic_rx_ready(0, ...) on the program thread. Nothing of the host API changes:
 *   - the threads start at the first spawn (fic_mt_spawn.h); a program that never spawns has none;
 *   - the slice, fic_rx_budget, -3 and the park (-4) are the program thread's: workers go on meanwhile, and their items wait in the post
 *     queue. An item that the host lets in while a slice has left work queued waits here until that work has ended, as a callback
 *     waits in Elm for the running turn (fic_mt_rx_hold): the calls then return -3 and fic_rx_continue runs the items;
 *   - fic_rx_holds counts the busy workers too. (Under FIC_TIME, its only reader, every domain runs on the program thread.);
 *   - fic_rx_stop stops and joins every worker first, before the runtime or the host drops anything. It waits for the step each one is
 *     in, however long: the process lives on (a reload starts the program again), so the 100 ms rule of fic_mt_stop.h, which ends
 *     the process, is not for it (FIC_MT_JOIN_ALL). fic_rx_start may then start the program again: fic_mt_rx_reset. */
#ifdef FIC_HOST_RX
#define FIC_MT_WORKERS 1                 /* fic_host_rx.c: a program with Concurrent's MT scheduler */
#ifndef FIC_MT_JOIN_ALL
#  define FIC_MT_JOIN_ALL 1
#endif

static fic_mt_item *fic_mt_rx_head, *fic_mt_rx_tail;                /* the items that wait for the queued work (program thread) */
static int fic_wy_waiting(void);                                   /* runtime/fic_wasm_yield.h */

/* 1: the item waits (in order: behind those that wait already) */
static int fic_mt_rx_hold(fic_mt_item *it) {
  if (fic_mt_rx_head == NULL && (fic_sched_working || !fic_wy_waiting())) return 0;
  if (fic_mt_rx_tail != NULL) fic_mt_rx_tail->next = it; else fic_mt_rx_head = it;
  fic_mt_rx_tail = it;
  return 1;
}
/* fic_rx_continue, when no other work is queued: the items that waited, then the queue (within the call's budget) */
static void fic_mt_rx_run(void) {
  fic_mt_item *it = fic_mt_rx_head;
  fic_mt_rx_head = fic_mt_rx_tail = NULL;
  fic_mt_run_items(it, 0);
  fic_sched_enqueue(NULL);
}
/* the stop, after the join */
static void fic_mt_rx_drop(void) {
  while (fic_mt_rx_head != NULL) { fic_mt_item *it = fic_mt_rx_head; fic_mt_rx_head = it->next; fic_mt_item_drop(it); }
  fic_mt_rx_tail = NULL;
}
static int64_t fic_mt_rx_busy(void) { return __atomic_load_n(&fic_mt_busy_n, __ATOMIC_ACQUIRE); }

/* after the teardown (one thread, every object of the run is dead or lost): the state back to its value at load (fic_rx_reset). The
   memory of the workers' pools goes back too: their threads are gone, nothing would allocate from it again */
static void fic_mt_rx_reset(void) {
  fic_mt_started = 0; fic_mt_rr = 0; fic_mt_busy_n = 0; fic_mt_left_n = 0; fic_mt_stop_flag = 0; fic_mt_gstuck = 0; fic_mt_cancels = 0;
#ifndef FIC_NO_POOL
  fic_mt_pool_release_others();
#endif
}
#endif
