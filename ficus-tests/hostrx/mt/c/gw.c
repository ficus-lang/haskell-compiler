/* T1c-4 (ficus-tests/hostrx/mt_cases.py): a synchronous extern task that is not thread safe, and says when it runs on another thread than
   the program's (gw_here is called by the update's command first). */
#include "fic_ffi.h"
#include <pthread.h>
static pthread_t home;
static int64_t sum;
int gw_here(int64_t *ok) { home = pthread_self(); *ok = 0; return 0; }
int gw_add(int64_t x, int64_t *ok) { sum += x; *ok = pthread_equal(home, pthread_self()) ? x : -1000000; return 0; }
