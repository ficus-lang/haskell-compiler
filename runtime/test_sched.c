#define _POSIX_C_SOURCE 200809L
/* Standalone tests of the scheduler (fmn_sched.h, effects slice E2): the order of the run queue, spawn order (the child runs first,
   up to its first wait; then the parent), andThen/onError frames (a failure skips andThen frames, a success skips onError frames), the
   silent end of a failed spawned task, kill of a finished process, sendToApp through the program's hook; with the event loop (step 5):
   sleep 0 yields to the loop, a timer order (deadline, then creation), kill of a sleeping process (its timer is cancelled and a late
   resume is a no-op), Time.every-like intervals. Counted (-DFMN_RC -DFMN_STATS): everything is freed at the end. Build and run: runtime/test.sh */
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_closure.h"
#include "fmn_sched.h"

/* a closure that logs its tag and the Int it gets, then continues with a task made by `next` */
typedef fmn_ref (*next_fn)(int64_t v);
typedef struct { fmn_hdr h; const fmn_code *code; const char *tag; next_fn next; } logger;
static fmn_word logger_entry(fmn_ref self, fmn_word a) {
  logger *l = (logger *)self;
  printf("%s %lld\n", l->tag, (long long)a.i);
  return fmn_w_p(l->next(a.i));
}
static const fmn_code logger_code = { (void (*)(void))logger_entry, 1u FMN_CODE_OWN0 };
static fmn_ref log_then(const char *tag, next_fn next) {
  logger *l = (logger *)fmn_alloc(sizeof(logger), FMN_TAG_CLOSURE, 0);
  l->code = &logger_code; l->tag = tag; l->next = next;
  return &l->h;
}
static fmn_ref succ_plus1(int64_t v) { return fmn_task_succeed(fmn_w_i(v + 1), 0); }
static fmn_ref fail_100(int64_t v) { (void)v; return fmn_task_fail(fmn_w_i(100), 0); }

/* the process the interval test kills: `woke` continues with `kill stop_target` */
static fmn_ref stop_target;
static fmn_ref fmn_task_kill_of(int64_t v) { (void)v; return fmn_task_kill(stop_target); }

/* sendToApp hook */
static void app_send(fmn_word m) { printf("app %lld\n", (long long)m.i); }

static void run(fmn_ref task) { fmn_ref p = fmn_sched_raw_spawn(task); FMN_RC_DROP(p); }

int main(void) {
  fmn_app_send_fn = app_send;

  printf("-- chain\n");             /* succeed 1 |> andThen log a |> andThen log b */
  run(fmn_task_and_then(log_then("b", succ_plus1), fmn_task_and_then(log_then("a", succ_plus1), fmn_task_succeed(fmn_w_i(1), 0))));

  printf("-- failure skips andThen, onError catches\n");
  run(fmn_task_on_error(log_then("caught", succ_plus1),
        fmn_task_and_then(log_then("never", succ_plus1), fmn_task_and_then(log_then("x", fail_100), fmn_task_succeed(fmn_w_i(5), 0)))));

  printf("-- success skips onError\n");
  run(fmn_task_and_then(log_then("ok", succ_plus1), fmn_task_on_error(log_then("never", succ_plus1), fmn_task_succeed(fmn_w_i(7), 0))));

  printf("-- a failed spawned task is silent\n");
  run(fmn_task_and_then(log_then("never", succ_plus1), fmn_task_fail(fmn_w_i(9), 0)));

  printf("-- spawn order: the child first, then the parent\n");
  {
    fmn_ref child = fmn_task_and_then(log_then("child2", succ_plus1), fmn_task_and_then(log_then("child1", succ_plus1), fmn_task_succeed(fmn_w_i(10), 0)));
    run(fmn_task_and_then(log_then("parent", succ_plus1), fmn_task_spawn_unit(child)));
  }

  printf("-- kill of a finished process, then sendToApp\n");
  {
    fmn_ref done = fmn_sched_raw_spawn(fmn_task_succeed(fmn_w_i(1), 0));
    run(fmn_task_and_then(log_then("after kill", succ_plus1), fmn_task_kill(done)));
    FMN_RC_DROP(done);
    run(fmn_task_send_to_app(FMN_NONE, fmn_w_i(42), 0));
  }

  /* the event loop on the virtual clock (as FMN_TIME) */
  fmn_clock_virtual = 1; fmn_clock_base = 1000; fmn_clock_vnow = 0;

  printf("-- timers: deadline order, equal deadlines in creation order, a delay below 1 is 1, sleep 0 yields\n");
  run(fmn_task_and_then(log_then("t30", succ_plus1), fmn_task_sleep(30)));
  run(fmn_task_and_then(log_then("t0", succ_plus1), fmn_task_sleep(0)));
  run(fmn_task_and_then(log_then("t1", succ_plus1), fmn_task_sleep(1)));
  run(fmn_task_and_then(log_then("t10", succ_plus1), fmn_task_sleep(10)));
  run(fmn_task_and_then(log_then("sync", succ_plus1), fmn_task_succeed(fmn_w_i(3), 0)));
  fmn_sched_run();
  printf("clock %g\n", fmn_loop_now());

  printf("-- kill of a sleeping process: its timer is gone, the loop ends at once\n");
  {
    fmn_ref sleeper = fmn_sched_raw_spawn(fmn_task_and_then(log_then("never", succ_plus1), fmn_task_sleep(1000)));
    run(fmn_task_and_then(log_then("killed", succ_plus1), fmn_task_kill(sleeper)));
    FMN_RC_DROP(sleeper);
    printf("timers %zu\n", fmn_tm_len);
    fmn_sched_run();
    printf("clock %g\n", fmn_loop_now());
  }

  printf("-- an interval spawns its task every period until it is killed\n");
  {
    fmn_ref ticker = fmn_sched_raw_spawn(fmn_task_interval(25, fmn_task_and_then(log_then("tick", succ_plus1), fmn_task_succeed(fmn_w_i(0), 0))));
    run(fmn_task_and_then(log_then("stop", succ_plus1), fmn_task_and_then(log_then("woke", fmn_task_kill_of), fmn_task_sleep(80))));
    stop_target = ticker;
    fmn_sched_run();
    FMN_RC_DROP(ticker);
    printf("clock %g timers %zu\n", fmn_loop_now(), fmn_tm_len);
  }

  fmn_platform_teardown();
  return fmn_shutdown();
}
