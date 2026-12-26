/* E3a: the host value API and the port calls of runtime/fmn_ports_api.h, against the program effects3/src/E3Api.fmn, compiled with
 * -DFMN_HOST_MAIN=api_main. It includes the generated E3Api_ports.h (the API text and the FMN_PORT_ names), so it also checks that
 * a host compiles against that header alone. No Elm twin: the expected output (expected/e3_api.out) follows the rules of
 * docs/E3-PORTS-DESIGN.md D2 to D4, D7, D8, D12 and D15. Under --rc the program must end with live 0: every value consumed by a
 * setter or a send (also a failed one) and every value retained and released by the host is freed. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "E3Api_ports.h"

static int fails;
#define CHECK(c) do { if (!(c)) { printf("CHECK FAILED line %d: %s\n", __LINE__, #c); fails++; } } while (0)

static void show(const char *what, fmn_hv v) {
  size_t n;
  char *j = fmn_hv_to_json(v, &n);
  printf("%s: %s\n", what, j != NULL ? j : "(null)");
  free(j);
}

static fmn_hv kept;                                  /* a value an outgoing callback retained */
static int calls;

static void on_val(void *env, fmn_hv v) {
  (void)env;
  show("valOut", v);
  calls++;
  if (calls == 1) kept = fmn_hv_retain(v);          /* keep the first value beyond the call ... */
  else if (kept != NULL) {                           /* ... and read it at the next call, then release it */
    show("kept", kept);
    fmn_hv_release(kept);
    kept = NULL;
  }
}

static void on_str(void *env, fmn_hv v) {
  size_t n;
  const char *s = fmn_hv_get_string(v, &n);
  printf("strOut (%s): %.*s (%zu bytes)\n", (const char *)env, (int)n, s != NULL ? s : "?", n);
}

static void at_end(void) {
  int rc = fmn_port_subscribe(FMN_PORT_valOut, on_val, NULL);
  printf("after the end: subscribe %d, send %d\n", rc, fmn_port_send(FMN_PORT_strIn, fmn_hv_string("x", 1)));
  if (kept != NULL) printf("a value is still retained\n");
}

int api_main(void) {
  fmn_hv a, o, s, v, b;
  int64_t i;
  double d;
  int bo, rc;
  size_t n;
  char *p;

  /* scalars and kinds */
  CHECK(fmn_hv_kind(NULL) == FMN_HV_INVALID);
  v = fmn_hv_null(); CHECK(fmn_hv_kind(v) == FMN_HV_NULL); fmn_hv_release(v);
  v = fmn_hv_bool(7); CHECK(fmn_hv_get_bool(v, &bo) == FMN_OK && bo == 1); CHECK(fmn_hv_get_int(v, &i) == FMN_E_INVALID); fmn_hv_release(v);
  v = fmn_hv_int(-9007199254740993LL); CHECK(fmn_hv_get_int(v, &i) == FMN_OK && i == -9007199254740993LL); show("int", v); fmn_hv_release(v);
  v = fmn_hv_float(1e3); CHECK(fmn_hv_kind(v) == FMN_HV_FLOAT); CHECK(fmn_hv_get_int(v, &i) == FMN_OK && i == 1000); fmn_hv_release(v);
  v = fmn_hv_float(1.5); CHECK(fmn_hv_get_int(v, &i) == FMN_E_INVALID); CHECK(fmn_hv_get_float(v, &d) == FMN_OK && d == 1.5); fmn_hv_release(v);
  v = fmn_hv_float(0.0 / 0.0); show("nan", v); fmn_hv_release(v);

  /* strings (D4) */
  v = fmn_hv_string("h\xc3\xa9 \xf0\x9f\x98\x80", 8); CHECK(v != NULL); show("string", v); fmn_hv_release(v);
  CHECK(fmn_hv_string("\xc0\x80", 2) == NULL);              /* overlong */
  CHECK(fmn_hv_string("\xed\xa0\x80", 3) == NULL);          /* a surrogate */
  CHECK(fmn_hv_string("\xf4\x90\x80\x80", 4) == NULL);      /* above U+10FFFF */
  CHECK(fmn_hv_string("\xe2\x82", 2) == NULL);              /* truncated */
  CHECK(fmn_hv_string("\xff", 1) == NULL);
  v = fmn_hv_string("", 0); CHECK(v != NULL && fmn_hv_get_string(v, &n) != NULL && n == 0); fmn_hv_release(v);
  s = fmn_hv_string_alloc(12, &p); memcpy(p, "hello w\xc3\xb6rld", 12); s = fmn_hv_string_seal(s);
  CHECK(s != NULL && fmn_hv_kind(s) == FMN_HV_STRING); show("sealed", s); fmn_hv_release(s);
  s = fmn_hv_string_alloc(3, &p); memcpy(p, "a\xc3x", 3); CHECK(fmn_hv_string_seal(s) == NULL);

  /* arrays and objects: L35 order, the last duplicate wins at the place of the first, unset slots, wrong values */
  o = fmn_hv_object(5);
  CHECK(fmn_hv_object_set(o, 0, "b", 1, fmn_hv_int(1)) == FMN_OK);
  CHECK(fmn_hv_object_set(o, 1, "a", 1, fmn_hv_int(2)) == FMN_OK);
  CHECK(fmn_hv_object_set(o, 2, "2", 1, fmn_hv_bool(1)) == FMN_OK);
  CHECK(fmn_hv_object_set(o, 3, "1", 1, fmn_hv_null()) == FMN_OK);
  CHECK(fmn_hv_object_set(o, 4, "b", 1, fmn_hv_string("last", 4)) == FMN_OK);
  CHECK(fmn_hv_object_set(o, 5, "c", 1, fmn_hv_int(9)) == FMN_E_INVALID);     /* out of range: the value is consumed */
  CHECK(fmn_hv_object_set(o, 0, "\xff", 1, fmn_hv_int(9)) == FMN_E_INVALID);  /* a key that is not UTF-8 */
  CHECK(fmn_hv_kind(o) == FMN_HV_INVALID);                                  /* unsealed */
  o = fmn_hv_finish(o);
  CHECK(fmn_hv_kind(o) == FMN_HV_OBJECT && fmn_hv_len(o) == 4);
  show("object", o);
  CHECK(fmn_hv_field(o, "b") != NULL && fmn_hv_get_string(fmn_hv_field(o, "b"), &n) != NULL && n == 4);
  CHECK(fmn_hv_field(o, "zz") == NULL);
  CHECK(fmn_hv_key(o, 0, &n) != NULL && n == 1 && fmn_hv_key(o, 0, &n)[0] == '1');
  a = fmn_hv_array(3);
  CHECK(fmn_hv_array_set(a, 0, fmn_hv_float(2.5)) == FMN_OK);
  CHECK(fmn_hv_array_set(a, 1, o) == FMN_OK);                             /* o is consumed */
  CHECK(fmn_hv_array_set(a, 3, fmn_hv_int(1)) == FMN_E_INVALID);
  b = fmn_hv_array(1);
  CHECK(fmn_hv_array_set(a, 2, b) == FMN_E_INVALID);                      /* an unsealed array: consumed, refused */
  printf("error: %s\n", fmn_port_error());
#ifdef FMN_RC
  CHECK(fmn_hv_finish(fmn_hv_retain(a)) == NULL);                          /* a shared builder is refused (and the count released) */
#endif
  CHECK(fmn_hv_array_set(a, 2, fmn_hv_string("z", 1)) == FMN_OK);
  CHECK(fmn_hv_array_set(a, 2, fmn_hv_string("y", 1)) == FMN_OK);         /* a slot set again */
  a = fmn_hv_finish(a);
  CHECK(fmn_hv_kind(a) == FMN_HV_ARRAY && fmn_hv_len(a) == 3 && fmn_hv_kind(fmn_hv_at(a, 1)) == FMN_HV_OBJECT && fmn_hv_at(a, 3) == NULL);
  show("array", a);
  fmn_hv_release(a);
  b = fmn_hv_array(2);
  CHECK(fmn_hv_array_set(b, 1, fmn_hv_int(1)) == FMN_OK);
  CHECK(fmn_hv_finish(b) == NULL);                                         /* slot 0 never set */
  printf("error: %s\n", fmn_port_error());
  v = fmn_hv_finish(fmn_hv_object(0)); CHECK(v != NULL); show("empty", v); fmn_hv_release(v);

  /* JSON text (D8) */
  { const char *t = " [1, 2.5, \"x\\u00e9\", null, true, {\"k\": -0, \"2\": 1e400}] "; v = fmn_hv_from_json(t, strlen(t)); }
  CHECK(v != NULL); show("parsed", v);
  p = fmn_hv_to_json(v, &n); CHECK(p != NULL && n == strlen(p)); free(p);
  fmn_hv_release(v);
  CHECK(fmn_hv_from_json("[1,", 3) == NULL);
  CHECK(fmn_hv_from_json("\"\xff\"", 3) == NULL);
  CHECK(fmn_hv_to_json(NULL, &n) == NULL);

  /* the program (D11: () flags are never read; a second start is refused) */
  CHECK(fmn_port_send(FMN_PORT_strIn, fmn_hv_string("early", 5)) == FMN_E_NO_PORT);   /* before the start: no ports yet */
  rc = fmn_app_start(fmn_hv_int(5));
  CHECK(rc == FMN_OK);
  CHECK(fmn_app_start(NULL) == FMN_E_INVALID);
  printf("error: %s\n", fmn_port_error());

  /* ports */
  CHECK(fmn_port_subscribe(FMN_PORT_valOut, on_val, NULL) == FMN_OK);
  CHECK(fmn_port_subscribe(FMN_PORT_strOut, on_str, "first") == FMN_OK);
  CHECK(fmn_port_subscribe(FMN_PORT_strOut, on_str, "second") == FMN_OK);
  CHECK(fmn_port_unsubscribe(FMN_PORT_strOut, on_str, "second") == FMN_OK);
  CHECK(fmn_port_unsubscribe(FMN_PORT_strOut, on_str, "never") == FMN_OK);  /* not subscribed: nothing happens, as Elm */
  CHECK(fmn_port_subscribe(FMN_PORT_strIn, on_str, NULL) == FMN_E_NO_PORT);  /* an incoming port has no subscribe */
  printf("error: %s\n", fmn_port_error());
  CHECK(fmn_port_subscribe(FMN_PORT_strOut, NULL, NULL) == FMN_E_INVALID);
  CHECK(fmn_port_send(FMN_PORT_valOut, fmn_hv_null()) == FMN_E_NO_PORT);     /* an outgoing port has no send */
  printf("error: %s\n", fmn_port_error());
  CHECK(fmn_port_send("nope", fmn_hv_null()) == FMN_E_NO_PORT);
  CHECK(fmn_port_send(FMN_PORT_strIn, NULL) == FMN_E_INVALID);
  CHECK(fmn_port_send(FMN_PORT_strIn, fmn_hv_object(1)) == FMN_E_INVALID);    /* unsealed */
  CHECK(fmn_port_send(FMN_PORT_strIn, fmn_hv_int(3)) == FMN_E_DECODE);
  printf("error: %s\n", fmn_port_error());
  CHECK(fmn_port_send_json(FMN_PORT_valIn, "{bad", 4) == FMN_E_DECODE);
  printf("error: %s\n", fmn_port_error());
  CHECK(fmn_port_send_json(FMN_PORT_valIn, "\"\xff\"", 3) == FMN_E_INVALID);
  CHECK(fmn_port_send(FMN_PORT_strIn, fmn_hv_string("h\xc3\xa9\xf0\x9f\x98\x80", 7)) == FMN_OK);   /* String.length: UTF-16 units */
  v = fmn_hv_object(2);
  fmn_hv_object_set(v, 0, "z", 1, fmn_hv_int(1));
  fmn_hv_object_set(v, 1, "a", 1, fmn_hv_from_json("[1,{\"q\":null}]", strlen("[1,{\"q\":null}]")));
  v = fmn_hv_finish(v);
  CHECK(fmn_port_send(FMN_PORT_valIn, fmn_hv_retain(v)) == FMN_OK);         /* the host keeps its count: the program shares the value */
  show("still held", v);
  fmn_hv_release(v);
  CHECK(fmn_port_send_json(FMN_PORT_valIn, "[3]", 3) == FMN_OK);
  atexit(at_end);
  printf("checks failed: %d\n", fails);
  return 0;
}
