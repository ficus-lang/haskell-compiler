/* the externs of firmiana-tests/stackmsg: the case of the run (SM_MODE), and a fault that is not the stack's */
#include <stdint.h>
#include <stdlib.h>
int64_t sm_mode(int64_t k) {                              /* k 0: modes 1 to 9; k -10: 11 to 19, less 10 (DeepMt's program thread) */
  const char *s = getenv("SM_MODE");
  int64_t m = (s != NULL ? atoi(s) : 0) + k;
  return m > 0 && m < 10 ? m : 0;
}
int64_t sm_null(int64_t k) { int64_t *volatile p = NULL; return *(p + k); }
