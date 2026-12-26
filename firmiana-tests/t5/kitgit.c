/* kitgit.c (INTEG-23): kitgit.exe, part gitpkg of the Windows kit WIN-GIT (windkitgit.py makes the kit and gitpkg\steps.txt).
 * `fmn install` and `make` with packages from git, as firmiana-tests/t5/gitpkgcmds.py checks them, with the git.exe that PATH finds (Git for
 * Windows). The repositories are bare ones in gitpkg\remotes\STAGE; git reaches them through url.<base>.insteadOf https://github.com/ in
 * work\gitpkg\gitconfig (GIT_CONFIG_GLOBAL; GIT_CONFIG_NOSYSTEM=1): no network. KITGIT_URL, when set, is the base instead of
 * file:///KIT/gitpkg/remotes/ (the Wine try: Linux git behind a stand-in git.exe). Everything is written in work\gitpkg (emptied first).
 *
 * gitpkg\steps.txt, UTF-8, one step per line, fields between tabs. Paths: APP/.., HOME/.., CACHE/.. (HOME\0.19.3\packages), WORK/..
 *   remote STAGE                 git's base is now gitpkg\remotes\STAGE
 *   home NAME | app NAME         a fresh package home WORK\NAME (a copy of gitpkg\home) | the project folder is WORK\NAME
 *   writeapp KEY MAIN            the project anew: elm.json = gitpkg\files\KEY, src\Main.elm = gitpkg\files\MAIN
 *   run ID CODE GIT NAME ARGS..  bin\fmn.exe ARGS in the project, "y" on stdin, git on PATH or not (GIT 1/0): the exit code is CODE,
 *                                every line of expected\ID.has is in the text (words), the text equals expected\ID.text
 *   lock ID LABEL                APP\firmiana.lock equals expected\ID.lock (line ends aside)
 *   savelock NAME | restorelock NAME | lockis NAME LABEL   the lock to WORK\NAME | back | equal to it
 *   lockedit OLD NEW             every OLD in the lock becomes NEW ({PWNED}: WORK\pwned, with /)   | lockwrite KEY: the lock = files\KEY
 *   fileeq P KEY LABEL | contains P S 0/1 LABEL | exists P 0/1 LABEL | listing P ID LABEL (sorted names = expected\ID.listing)
 *   append P KEY | write P KEY | rm P | copy P Q
 *   snap | untouched LABEL       the package cache and the lock as at snap, and no folder HOME\0.19.3\git\url
 * The text of a run: stdout then stderr; the project's path becomes DIR and WORK's WORK; CR is a line end; empty lines and the progress
 * lines go; then words joined by one space, \ as /, runs of - as --. Results: results.txt, "---- gitpkg: N passed, M failed". */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#define P 4096
static FILE *results;
static int passed, failed;
static wchar_t kit[P], work[P], home[P], app[P], url[P], gitconfig[P];
static unsigned long long snap_sum; static char *snap_lock; static long snap_lock_n;

static wchar_t *wide(const char *s) { int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0); wchar_t *w = malloc(n * sizeof *w); MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n); return w; }
static char *narrow(const wchar_t *s) { int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, NULL, 0, NULL, NULL); char *c = malloc(n); WideCharToMultiByte(CP_UTF8, 0, s, -1, c, n, NULL, NULL); return c; }

static void say(int ok, const char *text, const char *detail) {
  passed += ok; failed += !ok;
  fprintf(results, "%s gitpkg: %s\r\n", ok ? "ok  " : "FAIL", text);
  printf("%s gitpkg: %s\n", ok ? "ok  " : "FAIL", text);
  if (!ok && detail && *detail) fprintf(results, "     %s\r\n", detail);
  fflush(results); fflush(stdout);
}

static char *slurp(const wchar_t *path, long *n) {
  FILE *f = _wfopen(path, L"rb"); char *b; long k;
  if (f == NULL) { *n = -1; return NULL; }
  fseek(f, 0, SEEK_END); k = ftell(f); fseek(f, 0, SEEK_SET);
  b = malloc((size_t)k + 1); k = (long)fread(b, 1, (size_t)k, f); b[k] = 0; fclose(f);
  *n = k; return b;
}
static int spit(const wchar_t *path, const char *data, long n, const wchar_t *mode) {
  FILE *f = _wfopen(path, mode); if (f == NULL) return 0;
  fwrite(data, 1, (size_t)n, f); fclose(f); return 1;
}
static void join(wchar_t *out, const wchar_t *a, const wchar_t *b) { swprintf(out, P, L"%ls\\%ls", a, b); }

/* APP/x/y and the like: a path of this side */
static wchar_t *where(const char *p) {
  static wchar_t r[4][P]; static int i; wchar_t *o = r[i++ & 3], *w = wide(p), *rest, *s, base[P];
  rest = wcschr(w, L'/');
  if (rest) *rest++ = 0;
  if (wcscmp(w, L"APP") == 0) wcscpy(base, app);
  else if (wcscmp(w, L"HOME") == 0) wcscpy(base, home);
  else if (wcscmp(w, L"CACHE") == 0) swprintf(base, P, L"%ls\\0.19.3\\packages", home);
  else wcscpy(base, work);
  if (rest && *rest) { for (s = rest; *s; s++) if (*s == L'/') *s = L'\\'; join(o, base, rest); } else wcscpy(o, base);
  free(w); return o;
}
static wchar_t *in_kit(const char *dir, const char *name) {
  static wchar_t r[4][P]; static int i; wchar_t *o = r[i++ & 3], *a = wide(dir), *b = wide(name);
  swprintf(o, P, L"%ls\\gitpkg\\%ls\\%ls", kit, a, b); free(a); free(b); return o;
}

static int is_dir(const wchar_t *p) { DWORD a = GetFileAttributesW(p); return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY); }
static int exists(const wchar_t *p) { return GetFileAttributesW(p) != INVALID_FILE_ATTRIBUTES; }
static void mkdirs(const wchar_t *p) {
  wchar_t t[P]; wchar_t *s; wcscpy(t, p);
  for (s = t + 3; *s; s++) if (*s == L'\\') { *s = 0; CreateDirectoryW(t, NULL); *s = L'\\'; }
  CreateDirectoryW(t, NULL);
}
static void rmtree(const wchar_t *p) {
  WIN32_FIND_DATAW d; HANDLE h; wchar_t pat[P], q[P];
  DWORD a = GetFileAttributesW(p);
  if (a == INVALID_FILE_ATTRIBUTES) return;
  SetFileAttributesW(p, a & ~FILE_ATTRIBUTE_READONLY);
  if (!(a & FILE_ATTRIBUTE_DIRECTORY) || (a & FILE_ATTRIBUTE_REPARSE_POINT)) { if (a & FILE_ATTRIBUTE_DIRECTORY) RemoveDirectoryW(p); else DeleteFileW(p); return; }
  swprintf(pat, P, L"%ls\\*", p);
  h = FindFirstFileW(pat, &d);
  if (h != INVALID_HANDLE_VALUE) {
    do { if (wcscmp(d.cFileName, L".") && wcscmp(d.cFileName, L"..")) { join(q, p, d.cFileName); rmtree(q); } } while (FindNextFileW(h, &d));
    FindClose(h);
  }
  RemoveDirectoryW(p);
}
static void copytree(const wchar_t *a, const wchar_t *b) {
  WIN32_FIND_DATAW d; HANDLE h; wchar_t pat[P], x[P], y[P];
  if (!is_dir(a)) { CopyFileW(a, b, FALSE); SetFileAttributesW(b, FILE_ATTRIBUTE_NORMAL); return; }
  mkdirs(b);
  swprintf(pat, P, L"%ls\\*", a);
  h = FindFirstFileW(pat, &d);
  if (h == INVALID_HANDLE_VALUE) return;
  do { if (wcscmp(d.cFileName, L".") && wcscmp(d.cFileName, L"..")) { join(x, a, d.cFileName); join(y, b, d.cFileName); copytree(x, y); } } while (FindNextFileW(h, &d));
  FindClose(h);
}
static unsigned long long fnv(const char *s, long n, unsigned long long h) { long i; for (i = 0; i < n; i++) { h ^= (unsigned char)s[i]; h *= 1099511628211ULL; } return h; }
/* the sum over the files below P of a hash of (relative path, bytes): the order of the walk does not count */
static unsigned long long digest(const wchar_t *p, const wchar_t *rel) {
  WIN32_FIND_DATAW d; HANDLE h; wchar_t pat[P], q[P], r[P]; unsigned long long sum = 0;
  swprintf(pat, P, L"%ls\\*", p);
  h = FindFirstFileW(pat, &d);
  if (h == INVALID_HANDLE_VALUE) return 0;
  do {
    if (!wcscmp(d.cFileName, L".") || !wcscmp(d.cFileName, L"..")) continue;
    join(q, p, d.cFileName); swprintf(r, P, L"%ls/%ls", rel, d.cFileName);
    if (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) sum += digest(q, r);
    else { long n; char *b = slurp(q, &n), *name = narrow(r); unsigned long long x = fnv(name, (long)strlen(name), 14695981039346656037ULL); x = fnv(b ? b : "", n > 0 ? n : 0, x ^ 0x9e3779b97f4a7c15ULL); sum += x * 2 + 1; free(b); free(name); }
  } while (FindNextFileW(h, &d));
  FindClose(h);
  return sum;
}

/* ---- text */
typedef struct { char *s; long n, cap; } buf;
static void put(buf *b, const char *s, long n) { if (b->n + n + 1 > b->cap) { b->cap = (b->n + n + 1) * 2; b->s = realloc(b->s, (size_t)b->cap); } memcpy(b->s + b->n, s, (size_t)n); b->n += n; b->s[b->n] = 0; }
static char *replace(const char *s, const char *old, const char *new) {
  buf b = {0}; long lo = (long)strlen(old); const char *at;
  put(&b, "", 0);
  if (lo == 0) { put(&b, s, (long)strlen(s)); return b.s; }
  while ((at = strstr(s, old)) != NULL) { put(&b, s, (long)(at - s)); put(&b, new, (long)strlen(new)); s = at + lo; }
  put(&b, s, (long)strlen(s));
  return b.s;
}
static char *swap(char *s, const char *old, const char *new) { char *r = replace(s, old, new); free(s); return r; }
static int ws(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'; }
static int progress(const char *l) {
  static const char *names[] = { "Verifying dependencies", "Dependencies ready", "Dependencies loaded", "Compiling", "Starting downloads", "Building dependencies", "Success! Compiled", NULL };
  int n = 0, i;
  while (l[n] == ' ' || l[n] == '\t' || l[n] == '\v' || l[n] == '\f') n++;
  for (i = 0; names[i]; i++) if (strncmp(l + n, names[i], strlen(names[i])) == 0) return 1;
  return n >= 2 && l[n - 1] == ' ' && l[n - 2] == ' ' && strncmp(l + n, "\xe2\x97\x8f ", 4) == 0;      /* "  ● " */
}
/* gitpkgcmds.normal: CR as a line end, lines without their end spaces, no empty or progress lines */
static char *normal(const char *text) {
  buf b = {0}; char *t = replace(text, "\r", "\n"), *l = t, *e; int first = 1;
  put(&b, "", 0);
  for (;;) {
    long n; int blank = 1; char *k;
    e = strchr(l, '\n'); if (e) *e = 0;
    n = (long)strlen(l);
    while (n > 0 && ws(l[n - 1])) n--;
    for (k = l; k < l + n; k++) if (!ws(*k)) blank = 0;
    if (!blank && !progress(l)) { if (!first) put(&b, "\n", 1); put(&b, l, n); first = 0; }
    if (!e) break;
    l = e + 1;
  }
  free(t); return b.s;
}
static char *words(const char *s) {
  buf b = {0}; int space = 0, any = 0;
  put(&b, "", 0);
  for (; *s; s++) { if (ws(*s)) { space = any; continue; } if (space) put(&b, " ", 1); put(&b, s, 1); space = 0; any = 1; }
  return b.s;
}
/* windkitgit.same: Wine's arrow, Z:\, \ as /, words, runs of - as -- */
static char *same(const char *text) {
  char *t = replace(text, "\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80>", "--->"), *w, *o; buf b = {0}; const char *s;
  t = swap(t, "Z:\\", "\\"); t = swap(t, "\\", "/");
  w = words(t); free(t);
  put(&b, "", 0);
  for (s = w; *s; s++) {
    if (s[0] == '-' && s[1] == '-') { while (*s == '-') s++; s--; put(&b, "--", 2); }
    else put(&b, s, 1);
  }
  put(&b, "\n", 1); free(w); o = b.s; return o;
}
static char *crlf_out(char *s) { return swap(s, "\r\n", "\n"); }

/* ---- processes */
static void add_arg(wchar_t *line, const wchar_t *a) {
  int k;
  if (*line) wcscat(line, L" ");
  wcscat(line, L"\"");
  for (;;) {
    int slashes = 0;
    while (*a == L'\\') { a++; slashes++; }
    if (*a == 0) { for (k = 0; k < 2 * slashes; k++) wcscat(line, L"\\"); break; }
    if (*a == L'"') { for (k = 0; k < 2 * slashes + 1; k++) wcscat(line, L"\\"); wcscat(line, L"\""); }
    else { wchar_t one[2] = { *a, 0 }; for (k = 0; k < slashes; k++) wcscat(line, L"\\"); wcscat(line, one); }
    a++;
  }
  wcscat(line, L"\"");
}
static HANDLE file_for(const wchar_t *path, int write) {
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  return CreateFileW(path, write ? GENERIC_WRITE : GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, write ? CREATE_ALWAYS : OPEN_EXISTING, 0, NULL);
}
/* this process's environment with NAME=VALUE pairs set (VALUE NULL: taken out) */
static wchar_t *environment(const wchar_t **names, const wchar_t **values, int n) {
  wchar_t *env = GetEnvironmentStringsW(), *e, *out; size_t len = 0, at = 0; int i;
  for (e = env; *e; e += wcslen(e) + 1) len += wcslen(e) + 1;
  for (i = 0; i < n; i++) if (values[i]) len += wcslen(names[i]) + wcslen(values[i]) + 2;
  out = malloc((len + 2) * sizeof *out);
  for (e = env; *e; e += wcslen(e) + 1) {
    int skip = 0;
    for (i = 0; i < n; i++) { size_t k = wcslen(names[i]); if (_wcsnicmp(e, names[i], k) == 0 && e[k] == L'=') skip = 1; }
    if (!skip) { wcscpy(out + at, e); at += wcslen(e) + 1; }
  }
  for (i = 0; i < n; i++) if (values[i]) { swprintf(out + at, len + 2 - at, L"%ls=%ls", names[i], values[i]); at += wcslen(out + at) + 1; }
  out[at] = 0;
  FreeEnvironmentStringsW(env);
  return out;
}
static DWORD run_firmiana(char **args, int nargs, int git, const wchar_t *out, const wchar_t *err) {
  static wchar_t line[32768];
  wchar_t exe[P], inp[P], sysroot[P / 2], nogit[P], *env;
  const wchar_t *names[] = { L"ELM_HOME", L"FIRMIANA_HOME", L"https_proxy", L"http_proxy", L"GIT_CONFIG_GLOBAL", L"GIT_CONFIG_NOSYSTEM", L"GIT_TERMINAL_PROMPT", L"PATH" };
  const wchar_t *values[8];
  STARTUPINFOW u; PROCESS_INFORMATION p; HANDLE in, o, e; DWORD code = 99; int i;
  GetEnvironmentVariableW(L"SystemRoot", sysroot, P / 2);
  swprintf(nogit, P, L"%ls\\System32;%ls", sysroot, sysroot);
  values[0] = home; values[1] = NULL; values[2] = values[3] = L"http://127.0.0.1:9"; values[4] = gitconfig; values[5] = L"1"; values[6] = NULL;
  values[7] = git ? NULL : nogit;
  env = environment(names, values, git ? 7 : 8);
  swprintf(exe, P, L"%ls\\bin\\fmn.exe", kit);
  line[0] = 0; add_arg(line, exe);
  for (i = 0; i < nargs; i++) { wchar_t *w = wide(args[i]); add_arg(line, w); free(w); }
  join(inp, work, L"stdin.txt"); spit(inp, "y\n", 2, L"wb");
  in = file_for(inp, 0); o = file_for(out, 1); e = file_for(err, 1);
  memset(&u, 0, sizeof u); u.cb = sizeof u; u.dwFlags = STARTF_USESTDHANDLES; u.hStdInput = in; u.hStdOutput = o; u.hStdError = e;
  if (CreateProcessW(exe, line, NULL, NULL, TRUE, CREATE_UNICODE_ENVIRONMENT, env, app, &u, &p)) {
    if (WaitForSingleObject(p.hProcess, 600000) != WAIT_OBJECT_0) { TerminateProcess(p.hProcess, 94); WaitForSingleObject(p.hProcess, 5000); }
    GetExitCodeProcess(p.hProcess, &code); CloseHandle(p.hProcess); CloseHandle(p.hThread);
  } else code = 98;
  CloseHandle(in); CloseHandle(o); CloseHandle(e); free(env);
  return code;
}

/* the text of a run as the expected one was made */
static char *shown(const char *raw) {
  char *t = malloc(strlen(raw) + 1), *a = narrow(app), *w = narrow(work), *a2, *w2, *n, *s;
  strcpy(t, raw);
  a2 = replace(a, "\\", "/"); w2 = replace(w, "\\", "/");
  t = swap(t, a, "DIR"); t = swap(t, a2, "DIR"); t = swap(t, w, "WORK"); t = swap(t, w2, "WORK");
  n = normal(t); free(t); free(a); free(w); free(a2); free(w2);
  (void)s;
  return n;
}

static void do_run(char **f, int n) {
  wchar_t out[P], err[P], fail[P]; long n1, n2, nh, nt; char *o, *e, *raw, *text, *got, *coll, *has, *want, *line, *missing = NULL, label[2048], detail[1024], id_w[64];
  long code = strtol(f[2], NULL, 10); DWORD rc; buf b = {0};
  join(out, work, L"out.txt"); join(err, work, L"err.txt");
  rc = run_firmiana(f + 5, n - 5, f[3][0] == '1', out, err);
  o = slurp(out, &n1); e = slurp(err, &n2);
  put(&b, "", 0); if (o) put(&b, o, n1); if (e) put(&b, e, n2); raw = b.s;
  text = shown(raw); got = same(text); coll = words(text);
  snprintf(id_w, sizeof id_w, "%s.has", f[1]); has = slurp(in_kit("expected", id_w), &nh);
  snprintf(id_w, sizeof id_w, "%s.text", f[1]); want = slurp(in_kit("expected", id_w), &nt);
  for (line = has ? strtok(has, "\n") : NULL; line; line = strtok(NULL, "\n")) if (*line && !strstr(coll, line)) { missing = line; break; }
  snprintf(label, sizeof label, "%s %s: exit %ld", f[1], f[4], code);
  if ((long)(int)rc == code && !missing && want && strcmp(got, want) == 0) say(1, label, NULL);
  else {
    wchar_t *wid = wide(f[1]);
    if ((long)(int)rc != code) snprintf(detail, sizeof detail, "exit %ld, not %ld (text in work\\gitpkg\\fail-%s.txt)", (long)(int)rc, code, f[1]);
    else if (missing) snprintf(detail, sizeof detail, "the text lacks \"%.300s\" (work\\gitpkg\\fail-%s.txt)", missing, f[1]);
    else snprintf(detail, sizeof detail, "the text differs from the Linux compiler's (work\\gitpkg\\fail-%s.txt)", f[1]);
    say(0, label, detail);
    swprintf(fail, P, L"%ls\\fail-%ls.txt", work, wid); free(wid);
    { buf d = {0}; put(&d, "---- the text, as compared\r\n", 28); put(&d, got, (long)strlen(got)); put(&d, "---- expected\r\n", 15); if (want) put(&d, want, nt);
      put(&d, "---- stdout and stderr\r\n", 24); put(&d, raw, (long)strlen(raw)); spit(fail, d.s, d.n, L"wb"); free(d.s); }
  }
  free(o); free(e); free(raw); free(text); free(got); free(coll); free(has); free(want);
}

static int same_lock(const wchar_t *a, const char *b, long nb) {
  long na; char *x = slurp(a, &na), *y; int ok;
  if (x == NULL) { x = malloc(7); strcpy(x, "<none>"); }
  y = malloc((size_t)nb + 1); memcpy(y, b, (size_t)nb); y[nb] = 0;
  x = crlf_out(x); y = crlf_out(y);
  ok = strcmp(x, y) == 0; free(x); free(y); return ok;
}

static void write_config(const char *stage) {
  char *u = narrow(url), text[3 * P];
  snprintf(text, sizeof text, "[url \"%s%s/\"]\n\tinsteadOf = https://github.com/\n[protocol \"file\"]\n\tallow = always\n[safe]\n\tdirectory = *\n", u, stage);
  spit(gitconfig, text, (long)strlen(text), L"wb"); free(u);
}

static void step(char **f, int n) {
  char label[2048]; long k;
  if (!strcmp(f[0], "remote")) write_config(f[1]);
  else if (!strcmp(f[0], "home")) { wchar_t t[P], *w = wide(f[1]); join(home, work, w); free(w); rmtree(home); swprintf(t, P, L"%ls\\gitpkg\\home", kit); copytree(t, home); }
  else if (!strcmp(f[0], "app")) { wchar_t *w = wide(f[1]); join(app, work, w); free(w); }
  else if (!strcmp(f[0], "writeapp")) {
    wchar_t s[P], t[P]; rmtree(app); join(s, app, L"src"); mkdirs(s);
    join(t, app, L"elm.json"); CopyFileW(in_kit("files", f[1]), t, FALSE); join(t, s, L"Main.elm"); CopyFileW(in_kit("files", f[2]), t, FALSE);
  }
  else if (!strcmp(f[0], "run")) do_run(f, n);
  else if (!strcmp(f[0], "lock")) {
    wchar_t t[P]; char name[64]; char *want; snprintf(name, sizeof name, "%s.lock", f[1]); want = slurp(in_kit("expected", name), &k);
    join(t, app, L"firmiana.lock");
    snprintf(label, sizeof label, "%s %s", f[1], f[2]); say(want && same_lock(t, want, k), label, "firmiana.lock differs from the Linux compiler's"); free(want);
  }
  else if (!strcmp(f[0], "savelock") || !strcmp(f[0], "restorelock")) {
    wchar_t t[P], s[P], *w = wide(f[1]); join(t, app, L"firmiana.lock"); join(s, work, w); free(w);
    if (f[0][0] == 's') CopyFileW(t, s, FALSE); else CopyFileW(s, t, FALSE);
  }
  else if (!strcmp(f[0], "lockis")) {
    wchar_t s[P], t[P], *w = wide(f[1]); long a, b; char *x, *y; join(t, app, L"firmiana.lock"); join(s, work, w); free(w);
    x = slurp(t, &a); y = slurp(s, &b);
    snprintf(label, sizeof label, "%s", f[2]); say(x && y && a == b && memcmp(x, y, (size_t)a) == 0, label, "firmiana.lock changed"); free(x); free(y);
  }
  else if (!strcmp(f[0], "lockedit")) {
    wchar_t t[P]; char *x, *wk = narrow(work), *wk2 = replace(wk, "\\", "/"), *pw, *nw; join(t, app, L"firmiana.lock");
    x = slurp(t, &k); pw = malloc(strlen(wk2) + 8); sprintf(pw, "%s/pwned", wk2);
    nw = replace(f[2], "{PWNED}", pw);
    if (x && strstr(x, f[1])) { x = swap(x, f[1], nw); spit(t, x, (long)strlen(x), L"wb"); }
    else say(0, "lockedit: the lock has the value to change", f[1]);
    free(x); free(wk); free(wk2); free(pw); free(nw);
  }
  else if (!strcmp(f[0], "lockwrite")) { wchar_t t[P]; join(t, app, L"firmiana.lock"); CopyFileW(in_kit("files", f[1]), t, FALSE); }
  else if (!strcmp(f[0], "fileeq")) {
    long a, b; char *x = slurp(where(f[1]), &a), *y = slurp(in_kit("files", f[2]), &b);
    say(x && y && a == b && memcmp(x, y, (size_t)a) == 0, f[3], f[1]); free(x); free(y);
  }
  else if (!strcmp(f[0], "contains")) { char *x = slurp(where(f[1]), &k); say(x && (strstr(x, f[2]) != NULL) == (f[3][0] == '1'), f[4], f[1]); free(x); }
  else if (!strcmp(f[0], "exists")) say(exists(where(f[1])) == (f[2][0] == '1'), f[3], f[1]);
  else if (!strcmp(f[0], "listing")) {
    WIN32_FIND_DATAW d; HANDLE h; wchar_t pat[P]; char *names[4096], name[64], *want; int m = 0, i, j; buf b = {0};
    swprintf(pat, P, L"%ls\\*", where(f[1]));
    put(&b, "", 0);
    h = FindFirstFileW(pat, &d);
    if (h == INVALID_HANDLE_VALUE) put(&b, "<none>\n", 7);
    else {
      do { if (wcscmp(d.cFileName, L".") && wcscmp(d.cFileName, L"..") && m < 4096) names[m++] = narrow(d.cFileName); } while (FindNextFileW(h, &d));
      FindClose(h);
      for (i = 1; i < m; i++) for (j = i; j > 0 && strcmp(names[j - 1], names[j]) > 0; j--) { char *t = names[j]; names[j] = names[j - 1]; names[j - 1] = t; }
      for (i = 0; i < m; i++) { put(&b, names[i], (long)strlen(names[i])); put(&b, "\n", 1); free(names[i]); }
    }
    snprintf(name, sizeof name, "%s.listing", f[2]); want = slurp(in_kit("expected", name), &k);
    say(want && strcmp(b.s, want) == 0, f[3], b.s); free(want); free(b.s);
  }
  else if (!strcmp(f[0], "append") || !strcmp(f[0], "write")) { char *x = slurp(in_kit("files", f[2]), &k); spit(where(f[1]), x ? x : "", x ? k : 0, f[0][0] == 'a' ? L"ab" : L"wb"); free(x); }
  else if (!strcmp(f[0], "rm")) rmtree(where(f[1]));
  else if (!strcmp(f[0], "copy")) { CopyFileW(where(f[1]), where(f[2]), FALSE); }
  else if (!strcmp(f[0], "snap")) { wchar_t t[P]; snap_sum = digest(where("CACHE/"), L""); join(t, app, L"firmiana.lock"); free(snap_lock); snap_lock = slurp(t, &snap_lock_n); }
  else if (!strcmp(f[0], "untouched")) {
    wchar_t t[P], m[P]; long a; char *x; int ok;
    join(t, app, L"firmiana.lock"); x = slurp(t, &a);
    swprintf(m, P, L"%ls\\0.19.3\\git\\url", home);
    ok = digest(where("CACHE/"), L"") == snap_sum && ((x == NULL && snap_lock == NULL) || (x && snap_lock && a == snap_lock_n && memcmp(x, snap_lock, (size_t)a) == 0)) && !exists(m);
    say(ok, f[1], "the package cache or the lock changed, or a mirror was made"); free(x);
  }
  else say(0, "a step that kitgit.exe does not know", f[0]);
}

int wmain(void) {
  wchar_t steps[P], t[P], *slash, gitexe[P], *part; long n; char *text, *l, *e, version[256] = "";
  GetModuleFileNameW(NULL, kit, P);
  slash = wcsrchr(kit, L'\\'); if (slash) *slash = 0;
  join(t, kit, L"results.txt");
  results = _wfopen(t, L"ab");
  if (results == NULL) { printf("kitgit: cannot write results.txt\n"); return 2; }
  swprintf(work, P, L"%ls\\work\\gitpkg", kit);
  rmtree(work); mkdirs(work);
  join(gitconfig, work, L"gitconfig");
  if (GetEnvironmentVariableW(L"KITGIT_URL", url, P) == 0) {
    wchar_t *s; swprintf(url, P, L"file:///%ls\\gitpkg\\remotes\\", kit);
    for (s = url; *s; s++) if (*s == L'\\') *s = L'/';
  }
  fprintf(results, "---- gitpkg: packages from git (kitgit.exe), with the git.exe of PATH\r\n");
  if (SearchPathW(NULL, L"git.exe", NULL, P, gitexe, &part)) {
    char *out = NULL; long k; wchar_t line[P * 2], o[P]; STARTUPINFOW u; PROCESS_INFORMATION p; HANDLE h;
    join(o, work, L"git-version.txt"); h = file_for(o, 1);
    line[0] = 0; add_arg(line, gitexe); add_arg(line, L"--version");
    memset(&u, 0, sizeof u); u.cb = sizeof u; u.dwFlags = STARTF_USESTDHANDLES; u.hStdInput = GetStdHandle(STD_INPUT_HANDLE); u.hStdOutput = h; u.hStdError = h;
    if (CreateProcessW(gitexe, line, NULL, NULL, TRUE, 0, NULL, NULL, &u, &p)) { WaitForSingleObject(p.hProcess, 60000); CloseHandle(p.hProcess); CloseHandle(p.hThread); }
    CloseHandle(h); out = slurp(o, &k);
    if (out) { char *s = out; while (*s && *s != '\r' && *s != '\n') s++; *s = 0; snprintf(version, sizeof version, "%s", out); free(out); }
    { char *g = narrow(gitexe), label[P]; snprintf(label, sizeof label, "git.exe on PATH: %s (%s)", g, version); say(1, label, NULL); free(g); }
  } else say(0, "git.exe on PATH (install Git for Windows from https://git-scm.com with its default options, then open a new Command Prompt)", NULL);
  swprintf(steps, P, L"%ls\\gitpkg\\steps.txt", kit);
  text = slurp(steps, &n);
  if (text == NULL) { say(0, "gitpkg\\steps.txt is there", NULL); fclose(results); return 1; }
  for (l = text; l < text + n; l = e + 1) {
    char *f[64]; int m = 0;
    e = strchr(l, '\n'); if (e == NULL) e = text + n; else *e = 0;
    if (e > l && e[-1] == '\r') e[-1] = 0;
    if (*l) {
      char *s = l; f[m++] = s;
      while ((s = strchr(s, '\t')) != NULL && m < 64) { *s++ = 0; f[m++] = s; }
      step(f, m);
    }
  }
  fprintf(results, "---- gitpkg: %d passed, %d failed\r\n", passed, failed);
  printf("---- gitpkg: %d passed, %d failed\n", passed, failed);
  fclose(results);
  return failed ? 1 : 0;
}
