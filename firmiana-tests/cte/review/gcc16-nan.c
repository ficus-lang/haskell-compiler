#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <stdint.h>
static uint8_t gt(double a, double b) { return !(a < b || a == b); }
static uint8_t lt(double a, double b) { return a < b; }
static double lim;
__attribute__((noinline)) static void f(double x, uint8_t *o) { o[0] = gt(x, lim); o[1] = lt(x, lim); o[2] = gt(lim, x); }
__attribute__((noinline)) static void g(double x, uint8_t *o) { o[0] = gt(lim, x); }
int main(int argc, char **argv) { uint8_t o[3], p[1]; lim = argc * 1.5; double n = sqrt(-(double)argc); f(n, o); g(n, p); printf("%d %d %d | %d (want 1 0 1 | 1)\n", o[0], o[1], o[2], p[0]); return 0; }
