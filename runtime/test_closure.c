/* Standalone tests of the closure runtime: calls with the right, a smaller and a larger number of arguments,
   partial applications of partial applications, every mix of scalars and references in the words.
   Build and run: runtime/test.sh */
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_closure.h"

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)

/* arity 1, 2, 3 and 4 functions over Int; a function of arity 1 that returns a function of arity 2 */
static fmn_word inc(fmn_ref self, fmn_word a) { (void)self; return fmn_w_i(a.i + 1); }
static fmn_word add(fmn_ref self, fmn_word a, fmn_word b) { (void)self; return fmn_w_i(a.i + b.i); }
static fmn_word sub3(fmn_ref self, fmn_word a, fmn_word b, fmn_word c) { (void)self; return fmn_w_i(a.i - b.i - c.i); }
static fmn_word mix4(fmn_ref self, fmn_word a, fmn_word b, fmn_word c, fmn_word d) { (void)self; return fmn_w_d(a.i + b.d + c.c + d.b); }
static const fmn_code inc_code = { (void (*)(void))inc, 1u };
static const fmn_code add_code = { (void (*)(void))add, 2u };
static const fmn_code sub3_code = { (void (*)(void))sub3, 3u };
static const fmn_code mix4_code = { (void (*)(void))mix4, 4u };
static fmn_clo inc_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &inc_code };
static fmn_clo add_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &add_code };
static fmn_clo sub3_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &sub3_code };
static fmn_clo mix4_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &mix4_code };

/* a closure with a captured scalar: \x -> x + k */
typedef struct { fmn_hdr h; const fmn_code *code; int64_t k; } adder;
static fmn_word adder_entry(fmn_ref self, fmn_word a) { return fmn_w_i(a.i + ((adder *)self)->k); }
static const fmn_code adder_code = { (void (*)(void))adder_entry, 1u };
static fmn_ref make_adder(int64_t k) {
  adder *o = (adder *)fmn_alloc(sizeof(adder), FMN_TAG_CLOSURE, 0);
  o->code = &adder_code; o->k = k;
  return &o->h;
}
/* arity 1 returning a closure of arity 1: \k -> (\x -> x + k) */
static fmn_word curry_entry(fmn_ref self, fmn_word k) { (void)self; return fmn_w_p(make_adder(k.i)); }
static const fmn_code curry_code = { (void (*)(void))curry_entry, 1u };
static fmn_clo curry_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &curry_code };

/* arity 2 returning a closure of arity 1: \a b -> sub3 a b */
static fmn_word pair_entry(fmn_ref self, fmn_word a, fmn_word b) { (void)self; return fmn_w_p(fmn_ap2(&sub3_clo.h, 0, a, b).p); }
static const fmn_code pair_code = { (void (*)(void))pair_entry, 2u };
static fmn_clo pair_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &pair_code };

/* arity 9 (Elm's F9/A9): a1 + 2 a2 + ... + 9 a9 */
static fmn_word nine(fmn_ref self, fmn_word a, fmn_word b, fmn_word c, fmn_word d, fmn_word e, fmn_word f, fmn_word g, fmn_word h, fmn_word i) {
  (void)self; return fmn_w_i(a.i + 2 * b.i + 3 * c.i + 4 * d.i + 5 * e.i + 6 * f.i + 7 * g.i + 8 * h.i + 9 * i.i);
}
static const fmn_code nine_code = { (void (*)(void))nine, 9u };
static fmn_clo nine_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &nine_code };


int main(void) {
  fmn_ref f1 = &inc_clo.h, f2 = &add_clo.h, f3 = &sub3_clo.h, f4 = &mix4_clo.h, cu = &curry_clo.h;
  /* arity equals the number of arguments */
  CHECK(fmn_ap1(f1, 0, fmn_w_i(41)).i == 42);
  CHECK(fmn_ap2(f2, 0, fmn_w_i(40), fmn_w_i(2)).i == 42);
  CHECK(fmn_ap3(f3, 0, fmn_w_i(50), fmn_w_i(5), fmn_w_i(3)).i == 42);
  CHECK(fmn_ap4(f4, 0, fmn_w_i(1), fmn_w_d(0.5), fmn_w_c(3), fmn_w_b(1)).d == 5.5);
  /* fewer arguments than the arity: a partial application, then the rest */
  { fmn_ref p = fmn_ap1(f2, 0, fmn_w_i(40)).p;                       /* add 40 */
    CHECK(FMN_CLO(p)->code->arity == 1u);
    CHECK(fmn_ap1(p, 0, fmn_w_i(2)).i == 42);
    CHECK(fmn_ap1(p, 0, fmn_w_i(5)).i == 45); }                      /* a partial application is reusable */
  { fmn_ref p = fmn_ap1(f3, 0, fmn_w_i(50)).p;                       /* sub3 50 : arity 2 */
    fmn_ref q = fmn_ap1(p, 0, fmn_w_i(5)).p;                         /* then sub3 50 5 : arity 1 */
    CHECK(FMN_CLO(p)->code->arity == 2u && FMN_CLO(q)->code->arity == 1u);
    CHECK(fmn_ap1(q, 0, fmn_w_i(3)).i == 42);
    CHECK(fmn_ap2(p, 0, fmn_w_i(5), fmn_w_i(3)).i == 42); }
  { fmn_ref p = fmn_ap2(f3, 0, fmn_w_i(50), fmn_w_i(5)).p;           /* two of three at once */
    CHECK(FMN_CLO(p)->code->arity == 1u && fmn_ap1(p, 0, fmn_w_i(3)).i == 42); }
  { fmn_ref p = fmn_ap3(f4, 0, fmn_w_i(1), fmn_w_d(0.5), fmn_w_c(3)).p;   /* mixed classes in a partial application */
    CHECK(fmn_ap1(p, 0, fmn_w_b(1)).d == 5.5); }
  /* more arguments than the arity: call with the first ones, apply the result to the rest */
  CHECK(fmn_ap2(cu, 0, fmn_w_i(40), fmn_w_i(2)).i == 42);            /* curry 40 2 */
  CHECK(fmn_ap3(&pair_clo.h, 0, fmn_w_i(50), fmn_w_i(5), fmn_w_i(3)).i == 42);   /* arity 2 returning arity 1, 3 arguments */
  /* a partial application of a closure with a captured value, applied through a different number of arguments */
  { fmn_ref a = make_adder(40);
    CHECK(fmn_ap1(a, 0, fmn_w_i(2)).i == 42); }
  { fmn_word w1 = fmn_w_i(1), w2 = fmn_w_i(2), w3 = fmn_w_i(3), w4 = fmn_w_i(4), w5 = fmn_w_i(5), w6 = fmn_w_i(6), w7 = fmn_w_i(7), w8 = fmn_w_i(8), w9 = fmn_w_i(9);
    fmn_ref n = &nine_clo.h;                                         /* 1 + 4 + 9 + 16 + 25 + 36 + 49 + 64 + 81 = 285 */
    CHECK(fmn_ap9(n, 0, w1, w2, w3, w4, w5, w6, w7, w8, w9).i == 285);
    { fmn_ref p = fmn_ap4(n, 0, w1, w2, w3, w4).p;
      CHECK(FMN_CLO(p)->code->arity == 5u && fmn_ap5(p, 0, w5, w6, w7, w8, w9).i == 285); }
    { fmn_ref p = fmn_ap8(n, 0, w1, w2, w3, w4, w5, w6, w7, w8).p;
      CHECK(fmn_ap1(p, 0, w9).i == 285); }
    { fmn_ref p = fmn_ap1(n, 0, w1).p; fmn_ref q = fmn_ap3(p, 0, w2, w3, w4).p;
      CHECK(fmn_ap5(q, 0, w5, w6, w7, w8, w9).i == 285); } }
  if (failures) { printf("%d failure(s)\n", failures); return 1; }
  printf("closure tests ok\n");
  return 0;
}
