/* fic_wasm_vec.c -- W3: numeric Vectors in port payloads cross the WASM reactor as typed arrays (docs/WASM-DESIGN.md section 9, Q3
 * and "W3 wire format"; docs/JS-VECTOR-DESIGN.md section 5). Embedded after runtime/fic_wasm_reactor.c in the same unit.
 *
 * Outgoing. The payload's host value (fic_hv) holds a raw vector node (FIC_HV_VECTOR, E3d) wherever the type has a numeric Vector.
 * fic_wasm_json_out prints the value as JSON (the text of fic_hv_to_json) with each raw vector replaced by the placeholder
 * "\udfffK" (K = its index among the attachments) and lists the attachments as (elem, data pointer, length) triples of 32 bit words.
 * A Ficus String is valid UTF-8, so no string of the program can parse to a JavaScript string that starts with a lone low surrogate:
 * the placeholder cannot be a user string.
 * Incoming. The shim allocates each vector with fic_wasm_vector_alloc (and fills it at fic_wasm_vector_data), and writes the JSON with
 * the integer literal 18446744073709551615 - 10 K at the K-th vector position. fic_wasm_splice walks the parsed value by the port's
 * type description (fic_port_descs) and puts the handle in place of such a literal, at numeric Vector positions only. JSON.stringify
 * never writes such a literal (a Number has at most 17 significant digits, so an integer of 19 or 20 digits ends in 0; these end in
 * 5), and the shim writes a BigInt that stands at a Vector position as a Number: no user value can be a placeholder.
 */

#ifdef FIC_PORTS_API_H

static void fic_wasm_att_put(fic_sb *b, fic_wasm_atts *t, fic_ref v) {
  char buf[32];
  enum fic_el elem;
  size_t n;
  const void *p = fic_hv_vector(v, &elem, &n);
  if (t->n == t->cap) {
    t->cap = t->cap != 0 ? 2 * t->cap : 8;
    t->a = (uint32_t *)realloc(t->a, t->cap * 3 * sizeof(uint32_t));
    if (t->a == NULL) abort();
  }
  t->a[3 * t->n] = (uint32_t)elem; t->a[3 * t->n + 1] = (uint32_t)(uintptr_t)p; t->a[3 * t->n + 2] = (uint32_t)n;
  snprintf(buf, sizeof buf, "\"\\udfff%lu\"", (unsigned long)t->n++);
  fic_sb_puts(b, buf);
}

/* JSON.stringify of v (borrowed) with the raw vectors as attachments; malloc'd text of *n bytes. The pointers of the attachments
   are valid while v is held (the outgoing callback borrows it for the call). Iterative: any depth (as fic_pv_put). */
static char *fic_wasm_json_out(fic_hv v, size_t *n, fic_wasm_atts *t) {
  fic_sb b;
  fic_pv_stack s = { NULL, 0, 0 };
  fic_sb_init(&b);
  if (v->tag == FIC_TAG_HV_VEC) fic_wasm_att_put(&b, t, v);
  else if (!fic_pv_is_container(v)) fic_pv_put_leaf(&b, v);
  else { fic_sb_putn(&b, v->tag == FIC_TAG_JOBJ ? "{" : "[", 1); fic_pv_push(&s, v, fic_pv_len(v)); }
  while (s.n > 0) {
    fic_pv_frame *f = &s.f[s.n - 1];
    fic_ref c;
    if (f->i >= f->n) { fic_sb_putn(&b, f->c->tag == FIC_TAG_JOBJ ? "}" : "]", 1); s.n--; continue; }
    if (f->i > 0) fic_sb_putn(&b, ",", 1);
    if (f->c->tag == FIC_TAG_JOBJ) { fic_json_put_string(&b, fic_json_at(((fic_jobj *)f->c)->keys, f->i)); fic_sb_putn(&b, ":", 1); }
    c = fic_pv_item(f->c, f->i++);
    if (c->tag == FIC_TAG_HV_VEC) fic_wasm_att_put(&b, t, c);
    else if (fic_pv_is_container(c)) { fic_sb_putn(&b, c->tag == FIC_TAG_JOBJ ? "{" : "[", 1); fic_pv_push(&s, c, fic_pv_len(c)); }
    else fic_pv_put_leaf(&b, c);
  }
  free(s.f);
  *n = (size_t)b.n;
  fic_sb_putn(&b, "", 1);
  return b.p;
}

#endif /* FIC_PORTS_API_H */

/* ---- incoming ---- */
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)

/* a vector of n elements of kind elem for the shim to fill (an owned handle; NULL on a bad kind or count) */
FIC_WASM_EXPORT("fic_wasm_vector_alloc") fic_hv fic_wasm_vector_alloc(int elem, size_t n) {
  void *p;
  if (elem < FIC_EL_I8 || elem > FIC_EL_F64) return NULL;
  return fic_hv_vector_alloc((enum fic_el)elem, n, &p);
}
/* where to write its elements (natural C width: 1, 2, 4 or 8 bytes; Word8 and the other narrow kinds are widened by the decoder) */
FIC_WASM_EXPORT("fic_wasm_vector_data") void *fic_wasm_vector_data(fic_hv h) { return (void *)(uintptr_t)fic_hv_vector(h, NULL, NULL); }
/* a handle that will not be sent (the shim failed before the send) */
FIC_WASM_EXPORT("fic_wasm_vector_free") void fic_wasm_vector_free(fic_hv h) { fic_hv_release(h); }

/* puts hs[K] (moved, then NULL) in place of each placeholder of v at a numeric Vector position of the description d */
static void fic_wasm_splice(const char *d, fic_ref *slot, fic_ref *hs, size_t nh) {
  fic_ref v = *slot;
  int64_t i, n;
  switch (*d) {
  case 'V':
    if (fic_pv_desc_el(d[1]) >= 0) {
      if (v->tag == FIC_TAG_JUINT) {
        uint64_t k = UINT64_MAX - ((fic_juint *)v)->u;
        if (k % 10u == 0 && k / 10u < nh && hs[k / 10u] != NULL) { *slot = hs[k / 10u]; hs[k / 10u] = NULL; FIC_RC_DROP(v); }
      }
      return;
    }
    /* fall through: a Vector of other elements is a JSON array */
  case 'l': case 'a':
    if (v->tag != FIC_TAG_VEC_REF) return;
    n = fic_json_len(v);
    for (i = 0; i < n; i++) fic_wasm_splice(d + 1, &fic_ja_data(v)[i].p, hs, nh);
    return;
  case 'm':
    if (v->tag != FIC_TAG_JNULL) fic_wasm_splice(d + 1, slot, hs, nh);
    return;
  case 't': {
    const char *s = d + 2;
    int k = d[1] - '0';
    if (v->tag != FIC_TAG_VEC_REF) return;
    n = fic_json_len(v);
    for (i = 0; i < k && i < n; i++) { fic_wasm_splice(s, &fic_ja_data(v)[i].p, hs, nh); s = fic_pd_skip(s); }
    return; }
  case 'r': {
    const char *s;
    long k, nf = strtol(d + 1, (char **)&s, 10);
    s++;                                                    /* ':' */
    if (v->tag != FIC_TAG_JOBJ) return;
    for (k = 0; k < nf; k++) {
      const char *eq = strchr(s, '=');
      fic_ref name = fic_str_new(s, (int64_t)(eq - s));
      int64_t at = fic_json_find_key(((fic_jobj *)v)->keys, name);
      FIC_RC_DROP(name);
      if (at >= 0) fic_wasm_splice(eq + 1, &fic_ja_data(((fic_jobj *)v)->vals)[at].p, hs, nh);
      s = fic_pd_skip(eq + 1);
    }
    return; }
  default:
    return;
  }
}

/* fic_port_send_json with the vectors hs[0..nh) (all consumed, also on failure) spliced into the parsed value */
static int fic_wasm_send_vectors(int port, const char *json, size_t n, fic_hv *hs, size_t nh) {
  size_t k;
  fic_hv v = fic_utf8_valid(json, n) ? fic_hv_from_json(json, n) : NULL;
  if (v != NULL) fic_wasm_splice(fic_port_descs[port], &v, hs, nh);
  for (k = 0; k < nh; k++) fic_hv_release(hs[k]);
  if (v == NULL) return fic_port_send_json(fic_mgrs[port].name, json, n);  /* its error text */
  return fic_port_send(fic_mgrs[port].name, v);
}

#endif /* FIC_PORTS_API_H && FIC_SCHED_H */

#ifdef FIC_DROP_ALL
/* test builds: the end of the program as fic_main's tail and main would run it (the effect state, the subscribers, the counts), then
   fic_shutdown's check. Only for programs whose model and top-level values hold no reference (the wasm-ports W3 cases). */
#ifdef FIC_SCHED_H
int fic_wasm_yield_finish(void);              /* WASM-yield: runtime/fic_wasm_yield.h */
#endif
FIC_WASM_EXPORT("fic_wasm_finish") int fic_wasm_finish(void) {
#ifdef FIC_SCHED_H
  fic_wasm_yield_finish();                    /* WASM-yield: work queued at a budget stop runs first, as before the budget */
  fic_platform_teardown();
#endif
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
  fic_ports_stop();
#endif
  fflush(stdout);
  return fic_shutdown();
}
#endif
