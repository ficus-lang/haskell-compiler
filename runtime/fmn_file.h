/* fmn_file.h -- WEB-file: elm/file 1.0.5 on the WASM reactor (Firmiana.Mono.WebFile, core-packages/elm/file/*.fmn). Emitted after
 * fmn_sched.h (and fmn_json.h) only by a program that calls one of its kernels; native C refuses elm/file at compile time
 * (WebFile.nativeRefusal: FileSystem is the native module).
 *
 * A File is a JavaScript object that stays in the shim (runtime/fmn_wasm_file.js), named by a handle (a token: generation << 16 | slot,
 * as W2b's tokens). The program holds a File value: an object of tag FMN_TAG_FILE with the file's metadata, which never changes
 * (name, mime type, size, lastModified in ms: the shim sends them with the handle), so name, mime, size and lastModified are C.
 * The shim describes a file as the JSON array [token, name, mime, size, lastModified]: in an event's snapshot under the key "\u0000f"
 * of the File's partial object (File.decoder reads it through Decode.value), and in the answer of File.Select (an array of them).
 *
 * Lifetime. fmn_file_tab holds one count of every File value the program has (one object per handle: a handle seen again gives the
 * same object). Making the object tells the shim to keep the handle (fmn_wf_hold, the import file_hold); the reactor's sweep
 * (fmn_wf_sweep, at the end of every outermost call, as fmn_bx_live_sweep) frees each object whose only count is the table's and tells
 * the shim (file_release), which forgets the handle; fmn_wasm_stop frees the rest. Without counts (no --rc) nothing is swept: the
 * handles live until the program stops. A handle the shim made for a snapshot or a selection that the program never held is released
 * by the shim itself.
 *
 * Tasks: toString, toBytes, toUrl (FMN_BIND_FILE_READ, op 0 text, 1 bytes, 2 data URL), File.Select (FMN_BIND_FILE_SELECT) park their
 * process in W2b's token table (runtime/fmn_wasm_host.h: kill and fmn_wasm_stop cancel them through host_cancel, which aborts the
 * FileReader or forgets the input); runtime/fmn_wasm_file.h answers them. A download (FMN_BIND_FILE_DOWNLOAD) runs at once and
 * never completes, as Elm's binding never calls back.
 */
#define FMN_FILE_H 1
#define FMN_BIND_FILE_READ 67u
#define FMN_BIND_FILE_SELECT 68u
#define FMN_BIND_FILE_DOWNLOAD 69u
#define FMN_TAG_FILE 0xFFD8u

/* references first (nptr 2), then the scalars */
typedef struct fmn_file { fmn_hdr h; fmn_ref name; fmn_ref mime; int64_t size; int64_t mod; int32_t token; int32_t spare; } fmn_file;
#define FMN_FILE(r) ((fmn_file *)(r))

static fmn_ref *fmn_file_tab;
static size_t fmn_file_len, fmn_file_cap;

#ifdef FMN_WASM_PROGRAM
static void fmn_wf_hold(int32_t token);                  /* runtime/fmn_wasm_file.h: the import file_hold */
#else
/* ERR-1: a command (--output=NAME.wasm) has no reactor and no shim: no handle to keep (a program can use File.decoder, as
   mpizenberg/elm-pointer-events does, and still be built so) */
static FMN_UNUSED void fmn_wf_hold(int32_t token) { (void)token; }
#endif

/* ---- metadata (File.name, mime, size, lastModified; the argument borrowed) ---- */
static FMN_UNUSED fmn_ref fmn_file_name(fmn_ref f) { FMN_RC_DUP(FMN_FILE(f)->name); return FMN_FILE(f)->name; }
static FMN_UNUSED fmn_ref fmn_file_mime(fmn_ref f) { FMN_RC_DUP(FMN_FILE(f)->mime); return FMN_FILE(f)->mime; }
static FMN_UNUSED int64_t fmn_file_size(fmn_ref f) { return FMN_FILE(f)->size; }
static FMN_UNUSED int64_t fmn_file_modified(fmn_ref f) { return FMN_FILE(f)->mod; }
/* Http.fileBody and filePart: the handle, in the request's JSON */
static FMN_UNUSED int64_t fmn_file_token(fmn_ref f) { return (int64_t)FMN_FILE(f)->token; }

/* == on File: as Elm's _Utils_eqHelp, which compares the File objects' enumerable properties (name, size, type, lastModified) */
static FMN_UNUSED int fmn_file_eq(fmn_ref a, fmn_ref b) {
  fmn_file *x = FMN_FILE(a), *y = FMN_FILE(b);
  if (a == b || x->token == y->token) return 1;
  return x->size == y->size && x->mod == y->mod
         && FMN_STR(x->name)->len == FMN_STR(y->name)->len && memcmp(FMN_STR(x->name)->data, FMN_STR(y->name)->data, (size_t)FMN_STR(x->name)->len) == 0
         && FMN_STR(x->mime)->len == FMN_STR(y->mime)->len && memcmp(FMN_STR(x->mime)->data, FMN_STR(y->mime)->data, (size_t)FMN_STR(x->mime)->len) == 0;
}

/* ---- File values from the shim's descriptions ---- */
static int64_t fmn_file_num(fmn_ref v) {
  if (v->tag == FMN_TAG_JINT) return ((fmn_jint *)v)->i;
  if (v->tag == FMN_TAG_JFLOAT) return (int64_t)((fmn_jfloat *)v)->d;
  return 0;
}
/* is v the description [token, name, mime, size, lastModified]? */
static int fmn_file_is_desc(fmn_ref v) {
  return v->tag == FMN_TAG_VEC_REF && fmn_json_len(v) == 5 && fmn_json_at(v, 0)->tag == FMN_TAG_JINT
         && fmn_json_at(v, 1)->tag == FMN_TAG_STRING && fmn_json_at(v, 2)->tag == FMN_TAG_STRING;
}
/* the File of a description (borrowed): the one the program has for the handle, else a new one that the shim is told to keep */
static fmn_ref fmn_file_from_desc(fmn_ref d) {
  int32_t token = (int32_t)((fmn_jint *)fmn_json_at(d, 0))->i;
  fmn_file *f;
  size_t i;
  for (i = 0; i < fmn_file_len; i++)
    if (FMN_FILE(fmn_file_tab[i])->token == token) { FMN_RC_DUP(fmn_file_tab[i]); return fmn_file_tab[i]; }
  f = (fmn_file *)fmn_alloc(sizeof(fmn_file), FMN_TAG_FILE, 2);
  f->name = fmn_json_at(d, 1); FMN_RC_DUP(f->name);
  f->mime = fmn_json_at(d, 2); FMN_RC_DUP(f->mime);
  f->size = fmn_file_num(fmn_json_at(d, 3));
  f->mod = fmn_file_num(fmn_json_at(d, 4));
  f->token = token; f->spare = 0;
  if (fmn_file_len == fmn_file_cap) {
    size_t cap = fmn_file_cap == 0 ? 16 : fmn_file_cap * 2;
    fmn_ref *t = (fmn_ref *)realloc(fmn_file_tab, cap * sizeof(fmn_ref));
    if (t == NULL) fmn_oom();
    fmn_file_tab = t; fmn_file_cap = cap;
  }
  FMN_RC_DUP(&f->h);                                       /* the table's count */
  fmn_file_tab[fmn_file_len++] = &f->h;
  fmn_wf_hold(token);
  return &f->h;
}
/* the description under the key "\u0000f" of a snapshot's object (or of Decode.value's view of it), else NULL */
static fmn_ref fmn_file_desc_of(fmn_ref v) {
  int64_t i, n;
  if (v->tag != FMN_TAG_JOBJ) return NULL;
  n = fmn_json_len(((fmn_jobj *)v)->keys);
  for (i = 0; i < n; i++) {
    fmn_ref k = fmn_json_at(((fmn_jobj *)v)->keys, i);
    if (FMN_STR(k)->len == 2 && FMN_STR(k)->data[0] == 0 && FMN_STR(k)->data[1] == 'f') {
      fmn_ref d = fmn_json_at(((fmn_jobj *)v)->vals, i);
      return fmn_file_is_desc(d) ? d : NULL;
    }
  }
  return NULL;
}
/* File.decoder: Decode.value, then is it a File (1, 0) and the File (the value borrowed) */
static FMN_UNUSED int64_t fmn_file_is(fmn_ref v) { return fmn_file_desc_of(v) != NULL; }
static FMN_UNUSED fmn_ref fmn_file_of(fmn_ref v) {
  fmn_ref d = fmn_file_desc_of(v);
  if (d == NULL) { fprintf(stderr, "internal: File.decoder: not a File\n"); abort(); }
  return fmn_file_from_desc(d);
}
/* the answer of a selection: the JSON text of the descriptions; an owned List File */
static FMN_UNUSED fmn_ref fmn_file_list(const char *p, size_t n) {
  fmn_ref text = fmn_str_new(p, (int64_t)n), arr = fmn_json_parse(text), list = fmn_nil();
  int64_t i;
  FMN_RC_DROP(text);
  if (arr == NULL) return list;
  if (arr->tag == FMN_TAG_VEC_REF)
    for (i = fmn_json_len(arr) - 1; i >= 0; i--)
      if (fmn_file_is_desc(fmn_json_at(arr, i))) list = fmn_sched_cons(fmn_file_from_desc(fmn_json_at(arr, i)), list);
  FMN_RC_DROP(arr);
  return list;
}

/* ---- the tasks (their arguments consumed: stored in the binding) ---- */
/* toString (op 0), toBytes (1), toUrl (2) : Task x String or Bytes */
static FMN_UNUSED fmn_ref fmn_file_read(int64_t op, fmn_ref f) {
  return fmn_task_bind_new(FMN_BIND_FILE_READ, fmn_w_p(f), fmn_w_i(op), 1, 0);
}
/* File.Select: one file (multiple 0) or more, the accepted MIME types joined by "," : Task x (List File) */
static FMN_UNUSED fmn_ref fmn_file_select(int64_t multiple, fmn_ref accept) {
  return fmn_task_bind_new(FMN_BIND_FILE_SELECT, fmn_w_p(accept), fmn_w_i(multiple), 1, 0);
}
/* File.Download: the JSON text [0, name, mime] (string, bytes: the content in `content`) or [1, href] (url) : Task Never () */
static FMN_UNUSED fmn_ref fmn_file_download(fmn_ref what, fmn_ref content) {
  return fmn_task_bind_new(FMN_BIND_FILE_DOWNLOAD, fmn_w_p(what), fmn_w_p(content), 2, 0);
}
/* a Bytes value of the n bytes at p (toBytes) */
static FMN_UNUSED fmn_ref fmn_file_bytes(const void *p, size_t n) {
  fmn_ref v = fmn_vec_new(n < 1 ? 1 : (int64_t)n, 1, FMN_TAG_VEC_RAW);
  FMN_VEC(v)->len = (int64_t)n;
  if (n != 0) memcpy(FMN_VEC(v)->data, p, n);
  return v;
}
