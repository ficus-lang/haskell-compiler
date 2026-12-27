/* GCC 16.2.1: a false `a < b` is taken for `a >= b` when an operand is a NaN, and later comparisons are folded with that.
   gcc -O2 nan-relation.c && ./a.out      expected: "f: 0 1" and "g: 2", as with -O0 */
#include <stdio.h>

/* a and b unordered: neither a >= b nor a <= b, but a != b is true */
__attribute__((noinline)) void f(double a, double b, int *o)
{
  o[0] = a >= b || a <= b;
  if (a != b)
    o[1] = 1;
}

/* c is the NaN: !(a < c) and !(c < b) say nothing about a and b */
__attribute__((noinline)) int g(double a, double b, double c)
{
  if (a < c)
    return 0;
  if (c < b)
    return 1;
  return a < b ? 2 : 3;
}

int main(void)
{
  volatile double zero = 0, one = 1, two = 2;
  double nan = zero / zero;
  int o[2] = { 0, 0 }, r;
  f(nan, one, o);
  r = g(one, two, nan);
  printf("f: %d %d (expected 0 1)\ng: %d (expected 2)\n", o[0], o[1], r);
  return !(o[0] == 0 && o[1] == 1 && r == 2);
}
