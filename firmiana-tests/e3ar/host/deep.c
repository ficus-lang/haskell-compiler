/* E3a review: deep host values (built with the API, so no parser limit applies). DEEP_MODE picks one step:
   tojson  fmn_hv_to_json of a value nested DEEP levels
   refuse  fmn_port_send of it to pInt (refused: the error text encodes it)
   release build it and release it (a recursive free?)
   accept  fmn_port_send of it to pVal (the program encodes it with E.encode 0) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fmn_ports_api.h"

static void cb(void *env, fmn_hv v) { size_t n; const char *s = fmn_hv_get_string(v, &n); (void)env; printf("out: %zu bytes %.20s\n", n, s); }

static fmn_hv nest(long d) {
  fmn_hv v = fmn_hv_int(1);
  long i;
  for (i = 0; i < d; i++) { fmn_hv a = fmn_hv_array(1); fmn_hv_array_set(a, 0, v); v = fmn_hv_finish(a); }
  return v;
}

int deep_main(void) {
  const char *mode = getenv("DEEP_MODE");
  long d = atol(getenv("DEEP"));
  fmn_hv v;
  int rc;
  if (fmn_app_start(NULL) != FMN_OK) return 2;
  fmn_port_subscribe("out", cb, NULL);
  v = nest(d);
  printf("built %ld\n", d); fflush(stdout);
  if (strcmp(mode, "tojson") == 0) { size_t n; char *j = fmn_hv_to_json(v, &n); printf("to_json: %zu bytes\n", n); free(j); fmn_hv_release(v); }
  else if (strcmp(mode, "refuse") == 0) { rc = fmn_port_send("pInt", v); printf("send pInt: %d, %zu bytes of text\n", rc, strlen(fmn_port_error())); }
  else if (strcmp(mode, "release") == 0) { fmn_hv_release(v); printf("released\n"); }
  else { rc = fmn_port_send("pVal", v); printf("send pVal: %d\n", rc); }
  fflush(stdout);
  return 0;
}
