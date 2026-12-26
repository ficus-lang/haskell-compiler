/* fmn_wasm_file.h -- WEB-file: elm/file's host side in the WASM reactor (runtime/fmn_file.h; the shim's side is runtime/fmn_wasm_file.js).
 * WasmReactor appends this text after runtime/fmn_wasm_host.h, whose token table holds the reads and the selections:
 * fmn_wasm_bind_async gives a FMN_BIND_FILE_READ or FMN_BIND_FILE_SELECT binding a slot and calls fmn_wf_start; kill and fmn_wasm_stop
 * free the slot and call host_cancel (the shim aborts the FileReader, or forgets the input). A download runs at once (fmn_wf_download).
 *
 * fmn_wasm_file_done(token, p, n): the n bytes at p answer the binding: a read's text (UTF-8: toString, toUrl) or bytes (toBytes), a
 *   selection's JSON array of file descriptions. As fmn_wasm_complete: refused inside a drain, a stale token is ignored and counted.
 * fmn_wf_sweep (at the end of every outermost call, from fmn_wasm_next) and fmn_wf_clear (fmn_wasm_stop): the lifetime of the handles,
 *   runtime/fmn_file.h.
 */
#ifdef FMN_FILE_H

FMN_WASM_IMPORT("file_hold") void fmn_wf_import_hold(int32_t file);
FMN_WASM_IMPORT("file_release") void fmn_wf_import_release(int32_t file);
FMN_WASM_IMPORT("file_read") void fmn_wf_import_read(int32_t op, int32_t file, int32_t token);
FMN_WASM_IMPORT("file_select") void fmn_wf_import_select(int32_t multiple, const char *accept, size_t n, int32_t token);
FMN_WASM_IMPORT("file_download") void fmn_wf_import_download(const char *what, size_t wn, const char *p, size_t n);

static void fmn_wf_hold(int32_t token) { fmn_wf_import_hold(token); }

/* the Files whose only count is the table's: freed, and their handles released (counted programs only: without counts every object
   keeps a count of 1) */
static void fmn_wf_sweep(void) {
#ifdef FMN_RC
  size_t i = 0;
  while (i < fmn_file_len) {
    fmn_ref f = fmn_file_tab[i];
    if (f->rc == 1) {
      int32_t token = FMN_FILE(f)->token;
      fmn_file_tab[i] = fmn_file_tab[--fmn_file_len];
      FMN_RC_DROP(f);
      fmn_wf_import_release(token);
    } else i++;
  }
#endif
}

/* the program stops: every File the table holds */
static void fmn_wf_clear(void) {
  size_t i;
  for (i = 0; i < fmn_file_len; i++) { int32_t token = FMN_FILE(fmn_file_tab[i])->token; FMN_RC_DROP(fmn_file_tab[i]); fmn_wf_import_release(token); }
  free(fmn_file_tab); fmn_file_tab = NULL; fmn_file_len = fmn_file_cap = 0;
}

/* a read or a selection has a slot (token): the host starts it */
static void fmn_wf_start(fmn_task_bind *b, int32_t token) {
  if (b->kind == FMN_BIND_FILE_READ) fmn_wf_import_read((int32_t)b->b.i, FMN_FILE(b->a.p)->token, token);
  else fmn_wf_import_select((int32_t)b->b.i, FMN_STR(b->a.p)->data, (size_t)FMN_STR(b->a.p)->len, token);
}

/* a download: the host clicks its link now; the process waits for ever (Elm's binding never calls back), held by no one here */
static void fmn_wf_download(fmn_task_bind *b) {
  fmn_wf_import_download(FMN_STR(b->a.p)->data, (size_t)FMN_STR(b->a.p)->len,
                         (const char *)FMN_VEC(b->b.p)->data, (size_t)FMN_VEC(b->b.p)->len);
}

/* the live File slot of `token` (a read or a selection), or -1 */
static long fmn_wf_slot(int32_t token) {
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fmn_wh_len || !fmn_wh[i].live || fmn_wh[i].gen != (uint16_t)((uint32_t)token >> 16) || !fmn_wh_file(i))
    return -1;
  return (long)i;
}

FMN_WASM_EXPORT("fmn_wasm_file_done") double fmn_wasm_file_done(int32_t token, const char *p, size_t n) {
  long i;
  fmn_ref proc, v;
  fmn_task_bind *b;
  if (!fmn_wasm_started || fmn_wasm_stopping) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_file_done: the program is not running");
  if (fmn_wasm_depth != 0 || fmn_sched_working)
    return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_file_done: called inside a drain (the host answers from a later task)");
  i = fmn_wf_slot(token);
  if (i < 0) { fmn_wh_n_ignored++; return fmn_wasm_next(); }
  proc = fmn_wh_release((size_t)i);
  fmn_wh_n_completed++;
  fmn_wasm_depth++;
  b = (fmn_task_bind *)((fmn_proc *)proc)->root;
  if (b->kind == FMN_BIND_FILE_SELECT) v = fmn_file_list(p, n);
  else if (b->b.i == 1) v = fmn_file_bytes(p, n);
  else v = fmn_str_new(p, (int64_t)n);
  fmn_sched_resume((fmn_proc *)proc, fmn_task_succeed(fmn_w_p(v), 1));
  FMN_RC_DROP(proc);
  fmn_wasm_depth--;
  fflush(stdout);
  return fmn_wasm_next();
}

#endif
