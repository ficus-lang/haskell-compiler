/* REV-3 finding 2 (ALLOC-FIX: a static assertion in fmn_mt_pool.h now refuses the build with 4 byte pointers): the link of the remote list is the cell's second WORD, which with 4 byte pointers is the header's tag, nptr and cls; a drain
 * then reads the class from a pointer. Two threads, one cell. -m32, or wasm32-wasip1-threads. On 64 bits: class 3. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#define FMN_RC 1
#define FMN_MT 1
#include "fmn_rt.h"
#include "fmn_pool.h"
static fmn_ref a, b;
static void *other(void *x) { (void)x; fmn_drop(a); fmn_drop(b); return NULL; }
int main(void) {
  pthread_t t; void *r;
  a = (fmn_ref)fmn_alloc(24, 1, 0); b = (fmn_ref)fmn_alloc(24, 1, 0); fmn_cross(a); fmn_cross(b);
  if (pthread_create(&t, NULL, other, NULL) != 0) return 2;
  pthread_join(t, NULL);
  r = fmn_heap_self->remote;
  printf("pointers of %d bytes: the owner reads class %u from a freed cell of class 3\n", (int)sizeof(void *), ((fmn_hdr *)r)->cls & ~FMN_CLS_CROSSED);
  return (((fmn_hdr *)r)->cls & ~FMN_CLS_CROSSED) != 3;
}
