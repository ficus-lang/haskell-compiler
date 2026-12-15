/* fic_mt_win.h -- WIN-B: what the workers (fic_mt_work.h) and their end (fic_mt_stop.h) need from the system, where Windows differs. Not a
 * header of its own: fic_conc.h includes it after fic_mt_clock.h when FIC_MT is defined.
 *
 *   - The threads: pthread_create of winpthreads commits the whole stack it is asked for (_beginthreadex without
 *     STACK_SIZE_PARAM_IS_A_RESERVATION), 1 GB of memory and page file per worker. So the workers are started here, with stacks that
 *     are address space only, as on Linux. Mutexes, condition variables and pthread_self are winpthreads' in them too.
 *   - The flush of stdout that waits at most FIC_MT_STOP_MS: the CRT has no ftrylockfile, so a thread of its own takes the lock. */
#ifdef _WIN32
typedef uintptr_t fic_mt_thread;
__declspec(dllimport) unsigned long __stdcall GetActiveProcessorCount(unsigned short);
typedef struct { void *(*fn)(void *); void *arg; } fic_mt_thread_arg;
static unsigned __stdcall fic_mt_thread_entry(void *p) {
  fic_mt_thread_arg a = *(fic_mt_thread_arg *)p;
  free(p);
  a.fn(a.arg);
  return 0;
}
/* a thread with a stack of mb MB (0: the system's default): 0, or an errno */
static int fic_mt_thread_start(fic_mt_thread *t, size_t mb, void *(*fn)(void *), void *arg) {
  fic_mt_thread_arg *a;
  if (mb > 4095) return EINVAL;                                    /* the size is an unsigned */
  a = (fic_mt_thread_arg *)malloc(sizeof *a);
  if (a == NULL) return ENOMEM;
  a->fn = fn; a->arg = arg;
  *t = _beginthreadex(NULL, (unsigned)(mb << 20), fic_mt_thread_entry, a, 0x10000u, NULL);     /* STACK_SIZE_PARAM_IS_A_RESERVATION */
  if (*t == 0) { int e = errno; free(a); return e != 0 ? e : EAGAIN; }
  return 0;
}
static void fic_mt_thread_join(fic_mt_thread t) { WaitForSingleObject((void *)t, 0xFFFFFFFFul); CloseHandle((void *)t); }

static unsigned __stdcall fic_mt_flush_entry(void *keep) {
  _lock_file(stdout);
  fflush(stdout);
  if (keep == NULL) _unlock_file(stdout);
  else { SetEvent(keep); for (;;) Sleep(0xFFFFFFFFul); }           /* the process ends with the lock held: nobody writes after the flush */
  return 0;
}
/* flush stdout, waiting at most ms for a thread that holds it (it may be blocked for ever on a full pipe); last: nobody writes after it */
static void fic_mt_win_flush(int last, unsigned long ms) {
  void *ev = last ? fic_win_event() : NULL;
  uintptr_t t = _beginthreadex(NULL, 0, fic_mt_flush_entry, ev, 0, NULL);
  if (t == 0) return;
  WaitForSingleObject(last ? ev : (void *)t, ms);
  CloseHandle((void *)t);
}
#else
typedef pthread_t fic_mt_thread;
#endif
