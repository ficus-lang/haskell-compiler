/* fic_file.h -- WEB-file: elm/file 1.0.5 on the WASM reactor (Ficus.Mono.WebFile, core-packages/elm/file/*.fic). Emitted after
 * fic_sched.h (and fic_json.h) only by a program that calls one of its kernels; native C refuses elm/file at compile time
 * (WebFile.nativeRefusal: FileSystem is the native module).
 *
 * A File is a JavaScript object that stays in the shim (runtime/fic_wasm_file.js), named by a handle (a token: generation << 16 | slot,
 * as W2b's tokens). The program holds a File value: an object of tag FIC_TAG_FILE with the file's metadata, which never changes
 * (name, mime type, size, lastModified in ms: the shim sends them with the handle), so name, mime, size and lastModified are C.
 * The shim describes a file as the JSON array [token, name, mime, size, lastModified]: in an event's snapshot under the key "\u0000f"
 * of the File's partial object (File.decoder reads it through Decode.value), and in the answer of File.Select (an array of them).
 *
 * Lifetime. fic_file_tab holds one count of every File value the program has (one object per handle: a handle seen again gives the
 * same object). Making the object tells the shim to keep the handle (fic_wf_hold, the import file_hold); the reactor's sweep
 * (fic_wf_sweep, at the end of every outermost call, as fic_bx_live_sweep) frees each object whose only count is the table's and tells
 * the shim (file_release), which forgets the handle; fic_wasm_stop frees the rest. Without counts (no --rc) nothing is swept: the
 * handles live until the program stops. A handle the shim made for a snapshot or a selection that the program never held is released
 * by the shim itself.
 *
 * Tasks: toString, toBytes, toUrl (FIC_BIND_FILE_READ, op 0 text, 1 bytes, 2 data URL), File.Select (FIC_BIND_FILE_SELECT) park their
 * process in W2b's token table (runtime/fic_wasm_host.h: kill and fic_wasm_stop cancel them through host_cancel, which aborts the
 * FileReader or forgets the input); runtime/fic_wasm_file.h answers them. A download (FIC_BIND_FILE_DOWNLOAD) runs at once and
 * never completes, as Elm's binding never calls back.
 */
#define FIC_FILE_H 1
#define FIC_BIND_FILE_READ 67u
#define FIC_BIND_FILE_SELECT 68u
#define FIC_BIND_FILE_DOWNLOAD 69u
#define FIC_TAG_FILE 0xFFD8u

/* references first (nptr 2), then the scalars */
typedef struct fic_file { fic_hdr h; fic_ref name; fic_ref mime; int64_t size; int64_t mod; int32_t token; int32_t spare; } fic_file;
#define FIC_FILE(r) ((fic_file *)(r))

static fic_ref *fic_file_tab;
static size_t fic_file_len, fic_file_cap;

#ifdef FIC_WASM_PROGRAM
static void fic_wf_hold(int32_t token);                  /* runtime/fic_wasm_file.h: the import file_hold */
#else
/* ERR-1: a command (--output=NAME.wasm) has no reactor and no shim: no handle to keep (a program can use File.decoder, as
   mpizenberg/elm-pointer-events does, and still be built so) */
static FIC_UNUSED void fic_wf_hold(int32_t token) { (void)token; }
#endif

/* ---- metadata (File.name, mime, size, lastModified; the argument borrowed) ---- */
static FIC_UNUSED fic_ref fic_file_name(fic_ref f) { FIC_RC_DUP(FIC_FILE(f)->name); return FIC_FILE(f)->name; }
static FIC_UNUSED fic_ref fic_file_mime(fic_ref f) { FIC_RC_DUP(FIC_FILE(f)->mime); return FIC_FILE(f)->mime; }
static FIC_UNUSED int64_t fic_file_size(fic_ref f) { return FIC_FILE(f)->size; }
static FIC_UNUSED int64_t fic_file_modified(fic_ref f) { return FIC_FILE(f)->mod; }
/* Http.fileBody and filePart: the handle, in the request's JSON */
static FIC_UNUSED int64_t fic_file_token(fic_ref f) { return (int64_t)FIC_FILE(f)->token; }

/* == on File: as Elm's _Utils_eqHelp, which compares the File objects' enumerable properties (name, size, type, lastModified) */
static FIC_UNUSED int fic_file_eq(fic_ref a, fic_ref b) {
  fic_file *x = FIC_FILE(a), *y = FIC_FILE(b);
  if (a == b || x->token == y->token) return 1;
  return x->size == y->size && x->mod == y->mod
         && FIC_STR(x->name)->len == FIC_STR(y->name)->len && memcmp(FIC_STR(x->name)->data, FIC_STR(y->name)->data, (size_t)FIC_STR(x->name)->len) == 0
         && FIC_STR(x->mime)->len == FIC_STR(y->mime)->len && memcmp(FIC_STR(x->mime)->data, FIC_STR(y->mime)->data, (size_t)FIC_STR(x->mime)->len) == 0;
}

/* ---- File values from the shim's descriptions ---- */
static int64_t fic_file_num(fic_ref v) {
  if (v->tag == FIC_TAG_JINT) return ((fic_jint *)v)->i;
  if (v->tag == FIC_TAG_JFLOAT) return (int64_t)((fic_jfloat *)v)->d;
  return 0;
}
/* is v the description [token, name, mime, size, lastModified]? */
static int fic_file_is_desc(fic_ref v) {
  return v->tag == FIC_TAG_VEC_REF && fic_json_len(v) == 5 && fic_json_at(v, 0)->tag == FIC_TAG_JINT
         && fic_json_at(v, 1)->tag == FIC_TAG_STRING && fic_json_at(v, 2)->tag == FIC_TAG_STRING;
}
/* the File of a description (borrowed): the one the program has for the handle, else a new one that the shim is told to keep */
static fic_ref fic_file_from_desc(fic_ref d) {
  int32_t token = (int32_t)((fic_jint *)fic_json_at(d, 0))->i;
  fic_file *f;
  size_t i;
  for (i = 0; i < fic_file_len; i++)
    if (FIC_FILE(fic_file_tab[i])->token == token) { FIC_RC_DUP(fic_file_tab[i]); return fic_file_tab[i]; }
  f = (fic_file *)fic_alloc(sizeof(fic_file), FIC_TAG_FILE, 2);
  f->name = fic_json_at(d, 1); FIC_RC_DUP(f->name);
  f->mime = fic_json_at(d, 2); FIC_RC_DUP(f->mime);
  f->size = fic_file_num(fic_json_at(d, 3));
  f->mod = fic_file_num(fic_json_at(d, 4));
  f->token = token; f->spare = 0;
  if (fic_file_len == fic_file_cap) {
    size_t cap = fic_file_cap == 0 ? 16 : fic_file_cap * 2;
    fic_ref *t = (fic_ref *)realloc(fic_file_tab, cap * sizeof(fic_ref));
    if (t == NULL) abort();
    fic_file_tab = t; fic_file_cap = cap;
  }
  FIC_RC_DUP(&f->h);                                       /* the table's count */
  fic_file_tab[fic_file_len++] = &f->h;
  fic_wf_hold(token);
  return &f->h;
}
/* the description under the key "\u0000f" of a snapshot's object (or of Decode.value's view of it), else NULL */
static fic_ref fic_file_desc_of(fic_ref v) {
  int64_t i, n;
  if (v->tag != FIC_TAG_JOBJ) return NULL;
  n = fic_json_len(((fic_jobj *)v)->keys);
  for (i = 0; i < n; i++) {
    fic_ref k = fic_json_at(((fic_jobj *)v)->keys, i);
    if (FIC_STR(k)->len == 2 && FIC_STR(k)->data[0] == 0 && FIC_STR(k)->data[1] == 'f') {
      fic_ref d = fic_json_at(((fic_jobj *)v)->vals, i);
      return fic_file_is_desc(d) ? d : NULL;
    }
  }
  return NULL;
}
/* File.decoder: Decode.value, then is it a File (1, 0) and the File (the value borrowed) */
static FIC_UNUSED int64_t fic_file_is(fic_ref v) { return fic_file_desc_of(v) != NULL; }
static FIC_UNUSED fic_ref fic_file_of(fic_ref v) {
  fic_ref d = fic_file_desc_of(v);
  if (d == NULL) { fprintf(stderr, "internal: File.decoder: not a File\n"); abort(); }
  return fic_file_from_desc(d);
}
/* the answer of a selection: the JSON text of the descriptions; an owned List File */
static FIC_UNUSED fic_ref fic_file_list(const char *p, size_t n) {
  fic_ref text = fic_str_new(p, (int64_t)n), arr = fic_json_parse(text), list = fic_nil();
  int64_t i;
  FIC_RC_DROP(text);
  if (arr == NULL) return list;
  if (arr->tag == FIC_TAG_VEC_REF)
    for (i = fic_json_len(arr) - 1; i >= 0; i--)
      if (fic_file_is_desc(fic_json_at(arr, i))) list = fic_sched_cons(fic_file_from_desc(fic_json_at(arr, i)), list);
  FIC_RC_DROP(arr);
  return list;
}

/* ---- the tasks (their arguments consumed: stored in the binding) ---- */
/* toString (op 0), toBytes (1), toUrl (2) : Task x String or Bytes */
static FIC_UNUSED fic_ref fic_file_read(int64_t op, fic_ref f) {
  return fic_task_bind_new(FIC_BIND_FILE_READ, fic_w_p(f), fic_w_i(op), 1, 0);
}
/* File.Select: one file (multiple 0) or more, the accepted MIME types joined by "," : Task x (List File) */
static FIC_UNUSED fic_ref fic_file_select(int64_t multiple, fic_ref accept) {
  return fic_task_bind_new(FIC_BIND_FILE_SELECT, fic_w_p(accept), fic_w_i(multiple), 1, 0);
}
/* File.Download: the JSON text [0, name, mime] (string, bytes: the content in `content`) or [1, href] (url) : Task Never () */
static FIC_UNUSED fic_ref fic_file_download(fic_ref what, fic_ref content) {
  return fic_task_bind_new(FIC_BIND_FILE_DOWNLOAD, fic_w_p(what), fic_w_p(content), 2, 0);
}
/* a Bytes value of the n bytes at p (toBytes) */
static FIC_UNUSED fic_ref fic_file_bytes(const void *p, size_t n) {
  fic_ref v = fic_vec_new(n < 1 ? 1 : (int64_t)n, 1, FIC_TAG_VEC_RAW);
  FIC_VEC(v)->len = (int64_t)n;
  if (n != 0) memcpy(FIC_VEC(v)->data, p, n);
  return v;
}
