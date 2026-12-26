/* E3a review: ownership at the boundary and re-entrancy (D3, D12), driven through the public API only.
   Linked with a generated R1Own.c (-DFMN_HOST_MAIN=own_main); run --rc under ASan + UBSan: must end with live 0 and no reports. */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "R1Own_ports.h"

static void say(const char *what, int rc) {
  printf("%s: %d%s%s\n", what, rc, rc != 0 ? " | " : "", rc != 0 ? fmn_port_error() : "");
}
static fmn_hv str(const char *s) { return fmn_hv_string(s, strlen(s)); }
static fmn_hv json(const char *s) { return fmn_hv_from_json(s, strlen(s)); }
static void show(const char *who, fmn_hv v) { size_t n; char *j = fmn_hv_to_json(v, &n); printf("%s %s\n", who, j ? j : "(not a value)"); free(j); }

static fmn_hv kept = NULL;          /* retained from a callback, released by a later one */
static int ncallsV = 0, ncallsS = 0, ncallsX = 0;

static void cbX(void *env, fmn_hv v) { (void)env; ncallsX++; show("  X got", v); }

static void cbV(void *env, fmn_hv v) {
  (void)env;
  ncallsV++;
  show("  V got", v);
  if (ncallsV == 1) {
    kept = fmn_hv_retain(v);                              /* keep it beyond the call */
    say("  V: send pStr from inside the callback", fmn_port_send("pStr", str("nested")));
    say("  V: subscribe X during the delivery", fmn_port_subscribe("outV", cbX, NULL));
    say("  V: unsubscribe myself during the delivery", fmn_port_unsubscribe("outV", cbV, NULL));
    say("  V: send the kept value back (retained again first)", fmn_port_send("pVal", fmn_hv_retain(kept)));
  }
}

static void cbS(void *env, fmn_hv v) {
  (void)env;
  ncallsS++;
  show("  S got", v);
  if (kept != NULL && ncallsS >= 4) { show("  S: the kept value is still", kept); fmn_hv_release(kept); kept = NULL; }
  if (ncallsS == 6) {
    say("  S: unsubscribe X", fmn_port_unsubscribe("outV", cbX, NULL));
    say("  S: unsubscribe a callback that is not there", fmn_port_unsubscribe("outV", cbV, (void *)1));
  }
}

int own_main(void) {
  fmn_hv a, b, s, o;
  char *p;
  int i;
  say("subscribe before start", fmn_port_subscribe("outS", cbS, NULL));
  say("send before start", fmn_port_send("pStr", str("early")));
  say("start", fmn_app_start(NULL));
  say("start again", fmn_app_start(NULL));
  say("subscribe S", fmn_port_subscribe("outS", cbS, NULL));
  say("subscribe V", fmn_port_subscribe("outV", cbV, NULL));
  /* decode failures after partial work: the parts decoded first must be released */
  say("pRec, second string of xs is a number", fmn_port_send("pRec", json("{\"name\":\"nm\",\"xs\":[\"a\",\"b\",1]}")));
  say("pRec, name ok, xs missing", fmn_port_send("pRec", json("{\"name\":\"nm\"}")));
  say("pTup, 2nd fails late", fmn_port_send("pTup", json("[\"s\",[\"a\",null]]")));
  {
    char buf[64];
    a = fmn_hv_array(40);
    for (i = 0; i < 40; i++) { snprintf(buf, sizeof buf, "e%d", i); fmn_hv_array_set(a, (size_t)i, i == 39 ? fmn_hv_int(5) : str(buf)); }
    say("pArr, element 39 of 40 is a number", fmn_port_send("pArr", fmn_hv_finish(a)));
    a = fmn_hv_array(1057);
    for (i = 0; i < 1057; i++) { snprintf(buf, sizeof buf, "e%d", i); fmn_hv_array_set(a, (size_t)i, str(buf)); }
    say("pArr, 1057 strings", fmn_port_send("pArr", fmn_hv_finish(a)));
  }
  /* builder misuse */
  a = fmn_hv_array(2);
  say("set slot 0", fmn_hv_array_set(a, 0, str("x")));
  say("set slot 0 again", fmn_hv_array_set(a, 0, str("y")));
  say("set slot 2 (out of range)", fmn_hv_array_set(a, 2, str("z")));
  say("send the unsealed builder", fmn_port_send("pVal", fmn_hv_retain(a)));
  printf("finish with slot 1 unset: %s\n", fmn_hv_finish(a) == NULL ? "NULL" : "a value");
  a = fmn_hv_array(1);
  fmn_hv_array_set(a, 0, str("x"));
  b = fmn_hv_retain(a);
  { fmn_hv r = fmn_hv_finish(a); printf("finish a retained builder: %s | %s\n", r == NULL ? "NULL" : "a value", fmn_port_error()); }
  fmn_hv_release(b);
  o = fmn_hv_object(2);
  say("object key not UTF-8", fmn_hv_object_set(o, 0, "\xff", 1, str("v")));
  fmn_hv_object_set(o, 0, "k", 1, str("v1"));
  fmn_hv_object_set(o, 1, "k", 1, str("v2"));
  o = fmn_hv_finish(o);
  show("object with a duplicate key", o);
  say("pVal with it", fmn_port_send("pVal", o));
  s = fmn_hv_string_alloc(3, &p);
  memcpy(p, "abc", 3);
  say("send an unsealed string", fmn_port_send("pStr", fmn_hv_retain(s)));
  s = fmn_hv_string_seal(s);
  b = fmn_hv_retain(s);
  say("pStr with a retained string", fmn_port_send("pStr", s));
  show("the host's string after the update appended to it", b);
  fmn_hv_release(b);
  s = fmn_hv_string_alloc(2, &p);
  memcpy(p, "\xc0\x80", 2);
  printf("seal an overlong NUL: %s\n", fmn_hv_string_seal(s) == NULL ? "NULL" : "a value");
  say("pMV null", fmn_port_send("pMV", fmn_hv_null()));
  say("pMV object", fmn_port_send("pMV", json("{\"q\":[1,2.5,\"\\u00e9\"]}")));
  say("send_json not JSON", fmn_port_send_json("pStr", "[1,", 3));
  say("send NULL", fmn_port_send("pStr", NULL));
  say("send to a missing port", fmn_port_send("nope", str("x")));
  say("send to an outgoing port", fmn_port_send("outS", str("x")));
  say("pVal, a value that the updates keep and echo", fmn_port_send("pVal", json("{\"keep\":true}")));
  return 0;
}
