/* node_gc.py: no Firmiana code. The memory grows in 2 MB steps to 40 MB, with 200 WASI writes after each step, as a program's heap does. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static unsigned work(unsigned char *p, unsigned n, unsigned s) {
  unsigned i;
  for (i = 0; i < n; i++) { p[i] = (unsigned char)(s >> 24); s = s * 1664525u + 1013904223u + p[(i * 7u) % n]; }
  return s;
}
int main(void) {
  unsigned s = 1;
  int i, k;
  for (i = 0; i < 20; i++) {
    unsigned char *p = malloc(2000000);
    if (p == NULL) return 1;
    s = work(p, 2000000, s);
    for (k = 0; k < 200; k++) if (write(1, "x\n", 2) != 2) return 2;
  }
  printf("done %u\n", s);
  return 0;
}
