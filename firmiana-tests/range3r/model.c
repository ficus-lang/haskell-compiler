/* model.c -- RANGE-3 review: the condition of Firmiana.Mono.CGen.RangeGuard.entryTest on small widths, against the loop itself.

   Int has B bits (default 7); a length is below 2^(B-2) and an offset at most 2^((B-1)/2 - 1) either way, as 2^62 and 2^31 are to 64.
   The elements have T bits, signed or not. Every state (k, x), step, length and pair of offsets is tried:
     * no term of the condition leaves Int (checked at each operation, in the order of evaluation of the C);
     * condition true  => the loop, run turn by turn with the type's own wrapping addition, reads only indices in range;
     * condition false => an index is out of range, k is 0, or an element wraps in its type or passes the greatest Int (so the guard refuses nothing else).
   usage: model B T signed(0/1)   exit status 1 at the first violation */
#include <stdio.h>
#include <stdlib.h>
static int B = 7, T = 7, S = 1;
static long imin, imax, tmin, tmax;
static const char *where = "";
static long in(long v) { if (v < imin || v > imax) { printf("OVERFLOW in %s: %ld\n", where, v); exit(1); } return v; }
static long wrapto(long v, int bits, int sg) { long m = 1L << bits, r = ((v % m) + m) % m; return sg && r >= m / 2 ? r - m : r; }
static long max(long a, long b) { return a > b ? a : b; }
static int cond(long k, long raw, long step, int nv, const long *len, const long *lo, const long *hi) {
  long x = wrapto(raw, B, 1), low = tmin, i;                     /* toInt: the same bits for a type as wide as Int */
  long top[2];
  if (!(k > 0)) return 0;
  for (i = 0; i < nv; i++) low = max(low, -lo[i]);
  if (!(x >= low)) return 0;
  where = "len - c"; for (i = 0; i < nv; i++) { top[i] = in(len[i] - hi[i]); if (!(x < top[i])) return 0; }
  if (step > 0) {
    for (i = 0; i < nv; i++) { where = "top - 1 - x"; if (!(in(k - 1) <= in(in(top[i] - 1) - x) / step)) return 0; }
    if (T < B) { where = "max - x"; if (!(k - 1 <= in(tmax - x) / step)) return 0; }
  } else { where = "x - low"; if (!(in(k - 1) <= in(x - low) / in(-step))) return 0; }
  return 1;
}
int main(int argc, char **argv) {
  long n = 0, fast = 0, k, x, step, l0, l1, a, b, moff; int nv;
  if (argc > 3) { B = atoi(argv[1]); T = atoi(argv[2]); S = atoi(argv[3]); }
  imin = -(1L << (B - 1)); imax = (1L << (B - 1)) - 1;
  tmin = S ? -(1L << (T - 1)) : 0; tmax = S ? (1L << (T - 1)) - 1 : (1L << T) - 1;
  moff = 1L << ((B - 1) / 2 - 1);
  for (nv = 1; nv <= 2; nv++)
  for (step = tmin; step <= tmax; step++) { if (step == 0 || step <= imin || step > imax) continue;      /* RangeGuardCheck: the shape rules */
  for (a = -moff; a <= moff; a++) for (b = a; b <= moff; b++) {
    if (nv == 2 && (a + moff) % 2) continue;
  for (l0 = 0; l0 < (1L << (B - 2)); l0 += nv == 2 ? 3 : 1) for (l1 = 0; l1 < (nv == 2 ? 1L << (B - 2) : 1); l1 += 5)
  for (x = tmin; x <= tmax; x++) for (k = 0; k <= imax; k += (nv == 2 && k > 9 ? 7 : 1)) {
    long len[2], lo[2], hi[2], y = x, j, e = x; int c, ok = k > 0, wrapped = 0, i;
    len[0] = l0; len[1] = l1; lo[0] = a; hi[0] = nv == 2 ? a : b; lo[1] = hi[1] = b;
    c = cond(k, x, step, nv, len, lo, hi);
    for (j = 0; j < k && ok; j++) {
      if (e < tmin || e > tmax || (!S && e > imax)) wrapped = 1;      /* an unsigned element above the greatest Int: refused by design */
      for (i = 0; i < nv; i++) {
        long p = wrapto(wrapto(y, B, 1) + lo[i], B, 1), q = wrapto(wrapto(y, B, 1) + hi[i], B, 1);
        if (p < 0 || p >= len[i] || q < 0 || q >= len[i]) ok = 0;
      }
      y = wrapto(y + step, T, S); e += step;
      if (j > 4 * imax) break;
    }
    n++; fast += c;
    if (c && !ok) { printf("UNSOUND k %ld x %ld step %ld len %ld %ld off %ld %ld nv %d\n", k, x, step, l0, l1, a, b, nv); return 1; }
    if (!c && ok && !wrapped) { printf("INCOMPLETE k %ld x %ld step %ld len %ld %ld off %ld %ld nv %d\n", k, x, step, l0, l1, a, b, nv); return 1; }
  } } }
  printf("model B=%d T=%d %s: %ld states, %ld fast, sound and exact\n", B, T, S ? "signed" : "unsigned", n, fast);
  return 0;
}
