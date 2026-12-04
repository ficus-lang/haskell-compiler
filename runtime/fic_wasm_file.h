/* fic_wasm_file.h -- WEB-file: elm/file's host side in the WASM reactor (runtime/fic_file.h; the shim's side is runtime/fic_wasm_file.js).
 * WasmReactor appends this text after runtime/fic_wasm_host.h, whose token table holds the reads and the selections:
 * fic_wasm_bind_async gives a FIC_BIND_FILE_READ or FIC_BIND_FILE_SELECT binding a slot and calls fic_wf_start; kill and fic_wasm_stop
 * free the slot and call host_cancel (the shim aborts the FileReader, or forgets the input). A download runs at once (fic_wf_download).
 *
 * fic_wasm_file_done(token, p, n): the n bytes at p answer the binding: a read's text (UTF-8: toString, toUrl) or bytes (toBytes), a
 *   selection's JSON array of file descriptions. As fic_wasm_complete: refused inside a drain, a stale token is ignored and counted.
 * fic_wf_sweep (at the end of every outermost call, from fic_wasm_next) and fic_wf_clear (fic_wasm_stop): the lifetime of the handles,
 *   runtime/fic_file.h.
 */
#ifdef FIC_FILE_H

FIC_WASM_IMPORT("file_hold") void fic_wf_import_hold(int32_t file);
FIC_WASM_IMPORT("file_release") void fic_wf_import_release(int32_t file);
FIC_WASM_IMPORT("file_read") void fic_wf_import_read(int32_t op, int32_t file, int32_t token);
FIC_WASM_IMPORT("file_select") void fic_wf_import_select(int32_t multiple, const char *accept, size_t n, int32_t token);
FIC_WASM_IMPORT("file_download") void fic_wf_import_download(const char *what, size_t wn, const char *p, size_t n);

static void fic_wf_hold(int32_t token) { fic_wf_import_hold(token); }

/* the Files whose only count is the table's: freed, and their handles released (counted programs only: without counts every object
   keeps a count of 1) */
static void fic_wf_sweep(void) {
#ifdef FIC_RC
  size_t i = 0;
  while (i < fic_file_len) {
    fic_ref f = fic_file_tab[i];
    if (f->rc == 1) {
      int32_t token = FIC_FILE(f)->token;
      fic_file_tab[i] = fic_file_tab[--fic_file_len];
      FIC_RC_DROP(f);
      fic_wf_import_release(token);
    } else i++;
  }
#endif
}

/* the program stops: every File the table holds */
static void fic_wf_clear(void) {
  size_t i;
  for (i = 0; i < fic_file_len; i++) { int32_t token = FIC_FILE(fic_file_tab[i])->token; FIC_RC_DROP(fic_file_tab[i]); fic_wf_import_release(token); }
  free(fic_file_tab); fic_file_tab = NULL; fic_file_len = fic_file_cap = 0;
}

/* a read or a selection has a slot (token): the host starts it */
static void fic_wf_start(fic_task_bind *b, int32_t token) {
  if (b->kind == FIC_BIND_FILE_READ) fic_wf_import_read((int32_t)b->b.i, FIC_FILE(b->a.p)->token, token);
  else fic_wf_import_select((int32_t)b->b.i, FIC_STR(b->a.p)->data, (size_t)FIC_STR(b->a.p)->len, token);
}

/* a download: the host clicks its link now; the process waits for ever (Elm's binding never calls back), held by no one here */
static void fic_wf_download(fic_task_bind *b) {
  fic_wf_import_download(FIC_STR(b->a.p)->data, (size_t)FIC_STR(b->a.p)->len,
                         (const char *)FIC_VEC(b->b.p)->data, (size_t)FIC_VEC(b->b.p)->len);
}

/* the live File slot of `token` (a read or a selection), or -1 */
static long fic_wf_slot(int32_t token) {
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fic_wh_len || !fic_wh[i].live || fic_wh[i].gen != (uint16_t)((uint32_t)token >> 16) || !fic_wh_file(i))
    return -1;
  return (long)i;
}

FIC_WASM_EXPORT("fic_wasm_file_done") double fic_wasm_file_done(int32_t token, const char *p, size_t n) {
  long i;
  fic_ref proc, v;
  fic_task_bind *b;
  if (!fic_wasm_started || fic_wasm_stopping) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_file_done: the program is not running");
  if (fic_wasm_depth != 0 || fic_sched_working)
    return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_file_done: called inside a drain (the host answers from a later task)");
  i = fic_wf_slot(token);
  if (i < 0) { fic_wh_n_ignored++; return fic_wasm_next(); }
  proc = fic_wh_release((size_t)i);
  fic_wh_n_completed++;
  fic_wasm_depth++;
  b = (fic_task_bind *)((fic_proc *)proc)->root;
  if (b->kind == FIC_BIND_FILE_SELECT) v = fic_file_list(p, n);
  else if (b->b.i == 1) v = fic_file_bytes(p, n);
  else v = fic_str_new(p, (int64_t)n);
  fic_sched_resume((fic_proc *)proc, fic_task_succeed(fic_w_p(v), 1));
  FIC_RC_DROP(proc);
  fic_wasm_depth--;
  fflush(stdout);
  return fic_wasm_next();
}

#endif
