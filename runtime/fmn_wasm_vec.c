/* fmn_wasm_vec.c -- W3: numeric Vectors in port payloads cross the WASM reactor as typed arrays (docs/WASM-DESIGN.md section 9, Q3
 * and "W3 wire format"; docs/JS-VECTOR-DESIGN.md section 5). Embedded after runtime/fmn_wasm_reactor.c in the same unit.
 *
 * Outgoing. The payload's host value (fmn_hv) holds a raw vector node (FMN_HV_VECTOR, E3d) wherever the type has a numeric Vector.
 * fmn_wasm_json_out prints the value as JSON (the text of fmn_hv_to_json) with each raw vector replaced by the placeholder
 * "\udfffK" (K = its index among the attachments) and lists the attachments as (elem, data pointer, length) triples of 32 bit words.
 * A Firmiana String is valid UTF-8, so no string of the program can parse to a JavaScript string that starts with a lone low surrogate:
 * the placeholder cannot be a user string.
 * Incoming. The shim allocates each vector with fmn_wasm_vector_alloc (and fills it at fmn_wasm_vector_data), and writes the JSON with
 * the integer literal 18446744073709551615 - 10 K at the K-th vector position. fmn_wasm_splice walks the parsed value by the port's
 * type description (fmn_port_descs) and puts the handle in place of such a literal, at numeric Vector positions only. JSON.stringify
 * never writes such a literal (a Number has at most 17 significant digits, so an integer of 19 or 20 digits ends in 0; these end in
 * 5), and the shim writes a BigInt that stands at a Vector position as a Number: no user value can be a placeholder.
 */

#ifdef FMN_PORTS_API_H

static void fmn_wasm_att_put(fmn_sb *b, fmn_wasm_atts *t, fmn_ref v) {
  char buf[32];
  enum fmn_el elem;
  size_t n;
  const void *p = fmn_hv_vector(v, &elem, &n);
  if (t->n == t->cap) {
    t->cap = t->cap != 0 ? 2 * t->cap : 8;
    t->a = (uint32_t *)realloc(t->a, t->cap * 3 * sizeof(uint32_t));
    if (t->a == NULL) fmn_oom();
  }
  t->a[3 * t->n] = (uint32_t)elem; t->a[3 * t->n + 1] = (uint32_t)(uintptr_t)p; t->a[3 * t->n + 2] = (uint32_t)n;
  snprintf(buf, sizeof buf, "\"\\udfff%lu\"", (unsigned long)t->n++);
  fmn_sb_puts(b, buf);
}

/* JSON.stringify of v (borrowed) with the raw vectors as attachments; malloc'd text of *n bytes. The pointers of the attachments
   are valid while v is held (the outgoing callback borrows it for the call). Iterative: any depth (as fmn_pv_put). */
static char *fmn_wasm_json_out(fmn_hv v, size_t *n, fmn_wasm_atts *t) {
  fmn_sb b;
  fmn_pv_stack s = { NULL, 0, 0 };
  fmn_sb_init(&b);
  if (v->tag == FMN_TAG_HV_VEC) fmn_wasm_att_put(&b, t, v);
  else if (!fmn_pv_is_container(v)) fmn_pv_put_leaf(&b, v);
  else { fmn_sb_putn(&b, v->tag == FMN_TAG_JOBJ ? "{" : "[", 1); fmn_pv_push(&s, v, fmn_pv_len(v)); }
  while (s.n > 0) {
    fmn_pv_frame *f = &s.f[s.n - 1];
    fmn_ref c;
    if (f->i >= f->n) { fmn_sb_putn(&b, f->c->tag == FMN_TAG_JOBJ ? "}" : "]", 1); s.n--; continue; }
    if (f->i > 0) fmn_sb_putn(&b, ",", 1);
    if (f->c->tag == FMN_TAG_JOBJ) { fmn_json_put_string(&b, fmn_json_at(((fmn_jobj *)f->c)->keys, f->i)); fmn_sb_putn(&b, ":", 1); }
    c = fmn_pv_item(f->c, f->i++);
    if (c->tag == FMN_TAG_HV_VEC) fmn_wasm_att_put(&b, t, c);
    else if (fmn_pv_is_container(c)) { fmn_sb_putn(&b, c->tag == FMN_TAG_JOBJ ? "{" : "[", 1); fmn_pv_push(&s, c, fmn_pv_len(c)); }
    else fmn_pv_put_leaf(&b, c);
  }
  free(s.f);
  *n = (size_t)b.n;
  fmn_sb_putn(&b, "", 1);
  return b.p;
}

#endif /* FMN_PORTS_API_H */

/* ---- incoming ---- */
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)

/* a vector of n elements of kind elem for the shim to fill (an owned handle; NULL on a bad kind or count) */
FMN_WASM_EXPORT("fmn_wasm_vector_alloc") fmn_hv fmn_wasm_vector_alloc(int elem, size_t n) {
  void *p;
  if (elem < FMN_EL_I8 || elem > FMN_EL_F64) return NULL;
  return fmn_hv_vector_alloc((enum fmn_el)elem, n, &p);
}
/* where to write its elements (natural C width: 1, 2, 4 or 8 bytes; the Vector itself, G30) */
FMN_WASM_EXPORT("fmn_wasm_vector_data") void *fmn_wasm_vector_data(fmn_hv h) { return (void *)(uintptr_t)fmn_hv_vector(h, NULL, NULL); }
/* a handle that will not be sent (the shim failed before the send) */
FMN_WASM_EXPORT("fmn_wasm_vector_free") void fmn_wasm_vector_free(fmn_hv h) { fmn_hv_release(h); }

/* puts hs[K] (moved, then NULL) in place of each placeholder of v at a numeric Vector position of the description d */
static void fmn_wasm_splice(const char *d, fmn_ref *slot, fmn_ref *hs, size_t nh) {
  fmn_ref v = *slot;
  int64_t i, n;
  switch (*d) {
  case 'V':
    if (fmn_pv_desc_el(d[1]) >= 0) {
      if (v->tag == FMN_TAG_JUINT) {
        uint64_t k = UINT64_MAX - ((fmn_juint *)v)->u;
        if (k % 10u == 0 && k / 10u < nh && hs[k / 10u] != NULL) { *slot = hs[k / 10u]; hs[k / 10u] = NULL; FMN_RC_DROP(v); }
      }
      return;
    }
    /* fall through: a Vector of other elements is a JSON array */
  case 'l': case 'a':
    if (v->tag != FMN_TAG_VEC_REF) return;
    n = fmn_json_len(v);
    for (i = 0; i < n; i++) fmn_wasm_splice(d + 1, &fmn_ja_data(v)[i].p, hs, nh);
    return;
  case 'm':
    if (v->tag != FMN_TAG_JNULL) fmn_wasm_splice(d + 1, slot, hs, nh);
    return;
  case 't': {
    const char *s = d + 2;
    int k = d[1] - '0';
    if (v->tag != FMN_TAG_VEC_REF) return;
    n = fmn_json_len(v);
    for (i = 0; i < k && i < n; i++) { fmn_wasm_splice(s, &fmn_ja_data(v)[i].p, hs, nh); s = fmn_pd_skip(s); }
    return; }
  case 'r': {
    const char *s;
    long k, nf = strtol(d + 1, (char **)&s, 10);
    s++;                                                    /* ':' */
    if (v->tag != FMN_TAG_JOBJ) return;
    for (k = 0; k < nf; k++) {
      const char *eq = strchr(s, '=');
      fmn_ref name = fmn_str_new(s, (int64_t)(eq - s));
      int64_t at = fmn_json_find_key(((fmn_jobj *)v)->keys, name);
      FMN_RC_DROP(name);
      if (at >= 0) fmn_wasm_splice(eq + 1, &fmn_ja_data(((fmn_jobj *)v)->vals)[at].p, hs, nh);
      s = fmn_pd_skip(eq + 1);
    }
    return; }
  default:
    return;
  }
}

/* fmn_port_send_json with the vectors hs[0..nh) (all consumed, also on failure) spliced into the parsed value */
static int fmn_wasm_send_vectors(int port, const char *json, size_t n, fmn_hv *hs, size_t nh) {
  size_t k;
  fmn_hv v = fmn_utf8_valid(json, n) ? fmn_hv_from_json(json, n) : NULL;
  if (v != NULL) fmn_wasm_splice(fmn_port_descs[port], &v, hs, nh);
  for (k = 0; k < nh; k++) fmn_hv_release(hs[k]);
  if (v == NULL) return fmn_port_send_json(fmn_mgrs[port].name, json, n);  /* its error text */
  return fmn_port_send(fmn_mgrs[port].name, v);
}

#endif /* FMN_PORTS_API_H && FMN_SCHED_H */

#ifdef FMN_DROP_ALL
/* test builds: the end of the program as fmn_main's tail and main would run it (the effect state, the subscribers, the counts), then
   fmn_shutdown's check. Only for programs whose model and top-level values hold no reference (the wasm-ports W3 cases). */
#ifdef FMN_SCHED_H
int fmn_wasm_yield_finish(void);              /* WASM-yield: runtime/fmn_wasm_yield.h */
#endif
FMN_WASM_EXPORT("fmn_wasm_finish") int fmn_wasm_finish(void) {
#ifdef FMN_SCHED_H
  fmn_wasm_yield_finish();                    /* WASM-yield: work queued at a budget stop runs first, as before the budget */
  fmn_platform_teardown();
#endif
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
  fmn_ports_stop();
#endif
  fflush(stdout);
  return fmn_shutdown();
}
#endif
