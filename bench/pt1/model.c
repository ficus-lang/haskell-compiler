/* model.c -- PT-1: the entry condition of docs/notes/PT-1.md checked for EVERY input at a small word width (W bits in place of 64).
   The loop: while (x < end) { test ((a * x + c) >> k) in 0 .. n - 1; x += s; } with a = 2, k = 2 and arithmetic that wraps at W bits.
   For each (x, end, s, c, n) that the condition accepts, every index the loop reaches must be in range and the loop must end.
   Then the condition without one of its terms: "unsafe" says that the term is needed (a counterexample is printed), "never unsafe" that
   it is not needed for safety. gcc -O2 -fwrapv model.c && ./a.out */
#include <stdio.h>
#ifndef W
#define W 7                        /* 7: a few seconds, every n and end; -DW=8 (n and end sampled): 2 minutes */
#endif
#define A 2
#define K 2
#define ENDMAX (1 << (W - 3))      /* stands for 2^56 at 64 bits with a = 8: a * end <= 2^(W-2) */
#define SMAX (1 << (W - 2))        /* 2^62 */
#define CMAX (1 << (W - 3))        /* 2^61 */
static int w(int v) { v &= (1 << W) - 1; return v < (1 << (W - 1)) ? v : v - (1 << W); }
static int ok(int x, int end, int s, int c, int n, int drop) {
  if (drop != 0 && !(x >= 0)) return 0;
  if (drop != 1 && !(x < end)) return 0;
  if (drop != 2 && !(end <= ENDMAX)) return 0;
  if (drop != 3 && !(s > 0)) return 0;
  if (drop != 4 && !(s <= SMAX)) return 0;
  if (drop != 5 && !(c >= 0)) return 0;
  if (drop != 6 && !(c <= CMAX)) return 0;
  if (drop != 7 && !((w(w(A * w(end - 1)) + c) >> K) < n)) return 0;
  return 1;
}
/* 0 safe, 1 an index out of range, 2 no end */
static int run(int x, int end, int s, int c, int n) {
  int turns = 0;
  while (x < end) {
    int i = w(w(A * x) + c) >> K;
    if (i < 0 || i >= n) return 1;
    x = w(x + s);
    if (++turns > (1 << W)) return 2;
  }
  return 0;
}
int main(void) {
  static const char *term[] = { "x >= 0", "x < end", "end <= max", "s > 0", "s <= max", "c >= 0", "c <= max", "last index < n", "(none)" };
  int lo = -(1 << (W - 1)), hi = (1 << (W - 1)) - 1, bad = 0;
  for (int drop = 8; drop >= 0; drop--) {
    long accepted = 0, unsafe = 0; int e[5] = { 0 }, kind = 0;
    for (int n = 0; n <= (hi >> K) + 1; n += (W < 8 || n < 3 ? 1 : 5))
      for (int c = lo; c <= hi; c++) for (int s = lo; s <= hi; s++) for (int end = lo; end <= hi; end += (W < 8 || n < 3 ? 1 : 3)) for (int x = lo; x <= hi; x++)
        if (ok(x, end, s, c, n, drop)) {
          int r = run(x, end, s, c, n);
          accepted++;
          if (r && !unsafe++) { kind = r; e[0] = x; e[1] = end; e[2] = s; e[3] = c; e[4] = n; }
        }
    printf("without %-15s %11ld accepted, %10ld unsafe", term[drop], accepted, unsafe);
    if (unsafe) printf("   x=%d end=%d s=%d c=%d n=%d: %s", e[0], e[1], e[2], e[3], e[4], kind == 1 ? "index out of range" : "no end");
    puts(unsafe ? "" : drop == 8 ? "   the condition is safe" : "   never unsafe");
    if (drop == 8 && (unsafe || !accepted)) bad = 1;
  }
  return bad;
}
