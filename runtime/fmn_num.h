/* Int multiplication rounded to a double, as Elm's (JavaScript's) `*` is: only for elm/random's Random.peel (decision L31, the
   fork's roundTo53 n = truncate (toFloat n)); the product of the two operands is below 2^60, so the conversion back is exact */
#define FMN_MUL53(a, b) ((int64_t)(double)FMN_MUL64(a, b))

static int64_t fmn_idiv(int64_t a, int64_t b) {         /* Elm: x // 0 is 0; wraps like every Int operation */
  if (b == 0) return 0;
  if (b == -1) return FMN_NEG64(a);
  return a / b;
}

static int64_t fmn_ipow(int64_t b, int64_t e) {         /* Int ^ Int by repeated squaring, wrapping */
  int64_t r = 1;
  if (e < 0) return b == 1 ? 1 : (b == -1 ? ((e & 1) ? -1 : 1) : 0);     /* decision L4: the truncated integer result */
  while (e > 0) { if (e & 1) r = FMN_MUL64(r, b); b = FMN_MUL64(b, b); e >>= 1; }
  return r;
}

/* Float comparison as Elm's kernel does it: cmp(x, y) = x === y ? 0 : x < y ? -1 : 1, so NaN compares as GT */
/* SMALL-2 (docs/notes/SMALL-2.md): gcc 16.2.1 (-O1 and up) takes a false `a < b` for `a >= b`, also when one is a NaN, and folds later
   comparisons of the same values with that, also through a third one (!(a < c), !(c < b)). No way to write the comparisons avoids it,
   so gcc gets a copy of one operand whose origin it cannot see: no two comparisons have a pair in common. No instruction but at most a
   register move. A comparison with a literal needs none (the ranges of gcc know the NaN). */
#if !defined(__GNUC__) || defined(__clang__) || defined(__TINYC__)
#  define FMN_F_HIDE(x) ((void)0)
#elif defined(__x86_64__)
#  define FMN_F_HIDE(x) __asm__("" : "+x"(x))
#elif defined(__aarch64__)
#  define FMN_F_HIDE(x) __asm__("" : "+w"(x))
#else
#  define FMN_F_HIDE(x) __asm__("" : "+g"(x))
#endif
static uint8_t fmn_f_lt(double a, double b) { FMN_F_HIDE(a); return a < b; }
static uint8_t fmn_f_le(double a, double b) { FMN_F_HIDE(a); return a <= b; }
static uint8_t fmn_f_gt(double a, double b) { FMN_F_HIDE(a); return !(a <= b); }
static uint8_t fmn_f_ge(double a, double b) { FMN_F_HIDE(a); return !(a < b); }
static uint8_t fmn_f_eq(double a, double b) { FMN_F_HIDE(a); return a == b; }


/* Bitwise exactly as Elm (JavaScript): operands truncated to signed 32 bit, result signed 32 bit, shift count & 31;
   shiftRightZfBy gives the unsigned 32 bit result (0 .. 4294967295) */
static int32_t fmn_i32(int64_t a) { return (int32_t)(uint32_t)(uint64_t)a; }
static int64_t fmn_bw_and(int64_t a, int64_t b) { return (int64_t)(int32_t)((uint32_t)fmn_i32(a) & (uint32_t)fmn_i32(b)); }
static int64_t fmn_bw_or(int64_t a, int64_t b) { return (int64_t)(int32_t)((uint32_t)fmn_i32(a) | (uint32_t)fmn_i32(b)); }
static int64_t fmn_bw_xor(int64_t a, int64_t b) { return (int64_t)(int32_t)((uint32_t)fmn_i32(a) ^ (uint32_t)fmn_i32(b)); }
static int64_t fmn_bw_not(int64_t a) { return (int64_t)(int32_t)(~(uint32_t)fmn_i32(a)); }
static int64_t fmn_bw_shl(int64_t n, int64_t a) { return (int64_t)(int32_t)((uint32_t)fmn_i32(a) << (n & 31)); }
/* RT-PERF1 (5): shiftRightBy is a plain arithmetic shift. C99 leaves `>>` of a negative number to the implementation (6.5.7); gcc, clang and TinyC
   shift it arithmetically, and this line (a typedef of a negative size when it does not hold, as TinyC takes it) stops a compiler that does not.
   The sign test that stood here (~(~a >> s) for a negative a) kept a GCC branch in every carry step of BigInt (pidigits: 21 %). */
FMN_STATIC_ASSERT((-1 >> 1) == -1 && (INT64_C(-1) >> 1) == INT64_C(-1) && (INT64_C(-8) >> 1) == INT64_C(-4), arithmetic_shift_right);
static int64_t fmn_bw_shr(int64_t n, int64_t a) { int32_t x = fmn_i32(a); int s = (int)(n & 31); return (int64_t)(x >> s); }
static int64_t fmn_bw_shrz(int64_t n, int64_t a) { return (int64_t)((uint32_t)fmn_i32(a) >> (n & 31)); }

/* Bitwise64 (name provisional): the same on the full 64 bit Int, shift count & 63; shiftRightZfBy is a logical shift
   whose result wraps to the signed 64 bit Int */
static int64_t fmn_bw64_and(int64_t a, int64_t b) { return (int64_t)((uint64_t)a & (uint64_t)b); }
static int64_t fmn_bw64_or(int64_t a, int64_t b) { return (int64_t)((uint64_t)a | (uint64_t)b); }
static int64_t fmn_bw64_xor(int64_t a, int64_t b) { return (int64_t)((uint64_t)a ^ (uint64_t)b); }
static int64_t fmn_bw64_not(int64_t a) { return (int64_t)(~(uint64_t)a); }
static int64_t fmn_bw64_shl(int64_t n, int64_t a) { return (int64_t)((uint64_t)a << (n & 63)); }
static int64_t fmn_bw64_shr(int64_t n, int64_t a) { return a >> (n & 63); }      /* arithmetic: see the check above */
static int64_t fmn_bw64_shrz(int64_t n, int64_t a) { return (int64_t)((uint64_t)a >> (n & 63)); }

/* compare as Elm's kernel: cmp(x, y) = x === y ? 0 : x < y ? -1 : 1 (a NaN gives 1); Int and Char never need the NaN case */
static int fmn_f_cmp(double a, double b) { FMN_F_HIDE(a); return !(a <= b) ? 1 : a < b ? -1 : 0; }
static int fmn_i_cmp(int64_t a, int64_t b) { return a < b ? -1 : a > b ? 1 : 0; }

/* `==` on two different functions: Elm's runtime error (`_Debug_crash(5)`, the text of a development build) */
static void fmn_panic_eq_fun(void) {
  fputs("Trying to use `(==)` on functions.\nThere is no way to know if functions are \"the same\" in the Elm sense.\nRead more about this at https://package.elm-lang.org/packages/elm/core/latest/Basics#== which describes why it is this way and what the better version will look like.\n", stderr);
  FMN_CRASHING();
  exit(1);
}

/* modBy and remainderBy: floored and truncated remainders; a zero divisor gives 0 (decision L1, Elm crashes or gives NaN) */
static int64_t fmn_modby(int64_t m, int64_t x) {
  int64_t r;
  if (m > 0 && (m & (m - 1)) == 0) return x & (m - 1);   /* RT-PERF2 1: a positive power of two: the low bits, floored for negative x too (two's complement) */
  if (m == 0 || m == -1) return 0;
  r = x % m;
  return ((r > 0 && m < 0) || (r < 0 && m > 0)) ? r + m : r;
}
static int64_t fmn_remby(int64_t m, int64_t x) {
  if (m == 0 || m == -1) return 0;
  return x % m;
}

/* Float to Int (decisions L2, 5 Nov): NaN gives 0, values out of range saturate; `round` is JavaScript's Math.round
   (ties toward positive infinity: round -2.5 is -2, round -0.5 is 0), floor, ceiling and truncate as named. */
static int64_t fmn_f2i(double d) {
  if (d != d) return 0;
  if (d >= 9223372036854775808.0) return INT64_MAX;
  if (d <= -9223372036854775808.0) return INT64_MIN;
  return (int64_t)d;
}
static int64_t fmn_round(double x) {
  double f = floor(x);
  return fmn_f2i(x - f >= 0.5 ? f + 1.0 : f);
}
static int64_t fmn_floor(double x) { return fmn_f2i(floor(x)); }
static int64_t fmn_ceiling(double x) { return fmn_f2i(ceil(x)); }
static int64_t fmn_truncate(double x) { return fmn_f2i(trunc(x)); }

