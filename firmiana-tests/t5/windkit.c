/* windkit.c -- WIN-D2: kit.exe, the runner of the Windows kit with fmn.exe (windkit.py builds the kit). It reads cases.txt, works in a
 * new folder out1, out2, .. and writes one PASS, FAIL or INFO line each to results.txt and the screen. Nothing of fmn's own code is in it.
 * A copy of it with another name is a false compiler: it writes its path into the file that KIT_MARK names and ends with 1.
 * A line of cases.txt, with | between the fields:
 *   copy|FROM|TO            a folder of the kit into the work folder (`*240`: under)
 *   false|PATH              a false compiler there
 *   KIND|NAME|FOLDER|HOME|EXIT|EXPECTED|OUTPUT|ARGUMENTS    fmn.exe, in FOLDER, with ELM_HOME=HOME; EXPECTED is a file in expected\
 *     file    OUTPUT is byte for byte EXPECTED          text    stdout is; OUTPUT, if any: the file in expected\ that stdin is
 *     prog    as text, but the program OUTPUT of FOLDER runs and not fmn.exe (stdin: expected\stdin.txt)
 *     maybe   as text, but only an INFO line says what happened
 *     report  stderr is, apart from the paths and the length of lines of -
 *     titles  stderr has one of the titles in EXPECTED (with , between), or the exit code is 0; the title goes into an INFO line
 *     lookup  EXPECTED: the false compiler that must run, or "none"; OUTPUT: the folder that PATH has. By the fmn.exe in alone\bin,
 *             which has no compiler beside it
 *     beside  as lookup, by the fmn.exe of the kit
 *     ctrlc   ARGUMENTS on a console of its own, Ctrl+C when the file "ready" is there: ctrlc.exe (winstand.c) says EXPECTED
 *   native                  what follows needs a C compiler: share\firmiana\llvm-mingw of the kit (run.bat puts it there), else it is skipped
 *   layer|NAME              wintest.exe */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LONG_PATH 4096
typedef struct { char *p; size_t n; } text;
static wchar_t kit[LONG_PATH], work[LONG_PATH];
static FILE *results;
static int passed, failed, skipped, wine;
static wchar_t path0[32768];

static wchar_t *wide(const char *s) { int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0); wchar_t *w = malloc((size_t)n * sizeof *w); MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n); return w; }
static char *utf8(const wchar_t *w) { int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL); char *s = malloc((size_t)n); WideCharToMultiByte(CP_UTF8, 0, w, -1, s, n, NULL, NULL); return s; }
/* TOP\REL. REL `*N`: a folder in TOP whose whole path has N characters (at least one letter each in three names) */
static wchar_t *under(const wchar_t *top, const char *rel) {
  if (rel[0] == '*' && rel[1] >= '0' && rel[1] <= '9') {
    size_t have = wcslen(top), n = (size_t)atol(rel + 1), i;
    wchar_t *w;
    if (n < have + 6) n = have + 6;
    w = malloc((n + 1) * sizeof *w); wcscpy(w, top);
    for (i = have; i < n; i++) w[i] = i == have || i == have + (n - have) / 3 || i == have + 2 * ((n - have) / 3) ? L'\\' : L'y';
    w[n] = 0; return w;
  }
  wchar_t *r = wide(rel), *w = malloc((wcslen(top) + wcslen(r) + 2) * sizeof *w); wsprintfW(w, L"%s", top); if (*r) { wcscat(w, L"\\"); wcscat(w, r); } free(r); return w;
}
static wchar_t *longer(const wchar_t *path) { wchar_t *w = malloc((wcslen(path) + 5) * sizeof *w); wcscpy(w, L"\\\\?\\"); wcscat(w, path); return w; }

static void say(const char *line) { fprintf(results, "%s\r\n", line); fflush(results); printf("%s\n", line); fflush(stdout); }
static void verdict(int ok, const char *name, double seconds, const char *why) {
  static char b[3000];
  if (ok) { passed++; snprintf(b, sizeof b, "PASS %s (%.1f s)", name, seconds); } else { failed++; snprintf(b, sizeof b, "FAIL %s: %s", name, why); }
  say(b);
}

static text load(const wchar_t *path) {
  text t = { NULL, 0 };
  wchar_t *w = longer(path);
  HANDLE h = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
  LARGE_INTEGER size;
  DWORD k;
  free(w);
  if (h == INVALID_HANDLE_VALUE) return t;
  GetFileSizeEx(h, &size);
  t.p = malloc((size_t)size.QuadPart + 1);
  while (t.n < (size_t)size.QuadPart && ReadFile(h, t.p + t.n, 1 << 20 < size.QuadPart - (LONGLONG)t.n ? 1 << 20 : (DWORD)(size.QuadPart - (LONGLONG)t.n), &k, NULL) && k) t.n += k;
  t.p[t.n] = 0;
  CloseHandle(h);
  return t;
}

static void folders(const wchar_t *path) {                        /* with those above it */
  wchar_t *w = longer(path), *p;
  for (p = w + 7; *p; p++) if (*p == L'\\') { *p = 0; CreateDirectoryW(w, NULL); *p = L'\\'; }
  CreateDirectoryW(w, NULL);
  free(w);
}

static int copy(const wchar_t *from, const wchar_t *to) {
  wchar_t *pattern = under(from, "*"), *l = longer(pattern);
  WIN32_FIND_DATAW d;
  HANDLE h = FindFirstFileW(l, &d);
  int ok = h != INVALID_HANDLE_VALUE;
  free(pattern); free(l);
  folders(to);
  if (ok) do {
    char *name = utf8(d.cFileName);
    wchar_t *a = under(from, name), *b = under(to, name), *la = longer(a), *lb = longer(b);
    if (wcscmp(d.cFileName, L".") != 0 && wcscmp(d.cFileName, L"..") != 0) ok = (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY ? copy(a, b) : CopyFileW(la, lb, FALSE)) && ok;
    free(name); free(a); free(b); free(la); free(lb);
  } while (FindNextFileW(h, &d));
  FindClose(h);
  return ok;
}

/* the program in quotes and the arguments; stdout and stderr go to files. The exit code, -1: not started, -2: stopped after 3 minutes */
static const wchar_t *input;                                     /* a file, or NULL */
static long run(const wchar_t *program, const char *arguments, const wchar_t *folder, double *seconds) {
  wchar_t line[LONG_PATH * 2], *a = wide(arguments), *out = under(work, "stdout.txt"), *err = under(work, "stderr.txt");
  SECURITY_ATTRIBUTES inherit = { sizeof inherit, NULL, TRUE };
  STARTUPINFOW s;
  PROCESS_INFORMATION p;
  DWORD code = 0, t = GetTickCount();
  long r = -1;
  memset(&s, 0, sizeof s); s.cb = sizeof s; s.dwFlags = STARTF_USESTDHANDLES;
  s.hStdInput = CreateFileW(input ? input : L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherit, OPEN_EXISTING, 0, NULL);
  s.hStdOutput = CreateFileW(out, GENERIC_WRITE, FILE_SHARE_READ, &inherit, CREATE_ALWAYS, 0, NULL);
  s.hStdError = CreateFileW(err, GENERIC_WRITE, FILE_SHARE_READ, &inherit, CREATE_ALWAYS, 0, NULL);
  wcscpy(line, L"\""); wcscat(line, program); wcscat(line, L"\" "); wcscat(line, a);
  if (CreateProcessW(program, line, NULL, NULL, TRUE, 0, NULL, folder, &s, &p)) {
    if (WaitForSingleObject(p.hProcess, 180000) == WAIT_OBJECT_0) { GetExitCodeProcess(p.hProcess, &code); r = code == 0xffffffff || code == 0xfffffffe ? 1 : (long)code; }
    else { TerminateProcess(p.hProcess, 1); r = -2; }
    CloseHandle(p.hProcess); CloseHandle(p.hThread);
  }
  CloseHandle(s.hStdInput); CloseHandle(s.hStdOutput); CloseHandle(s.hStdError);
  free(a); free(out); free(err);
  *seconds = (GetTickCount() - t) / 1000.0;
  return r;
}

static void replace(text *t, const char *what, const char *with) {
  size_t a = strlen(what), b = strlen(with), n = 0, i = 0;
  char *out = malloc(t->n * (b > a ? b : a) + 1);
  while (i < t->n) if (a && t->n - i >= a && memcmp(t->p + i, what, a) == 0) { memcpy(out + n, with, b); n += b; i += a; } else out[n++] = t->p[i++];
  out[n] = 0;
  free(t->p); t->p = out; t->n = n;
}

/* a report without what may differ: the folder, the separators (doubled in JSON), the length of lines of -, \r */
static void plain(text *t, const wchar_t *folder) {
  char *dir = utf8(folder);
  text twice = { strdup(dir), strlen(dir) };
  size_t i, n = 0;
  replace(&twice, "\\", "\\\\");
  replace(t, twice.p, "DIR"); replace(t, dir, "DIR"); replace(t, "\\\\", "/"); replace(t, "\\", "/"); replace(t, "\r", "");
  for (i = 0; i < t->n; i++) if (!(t->p[i] == '-' && n >= 2 && t->p[n - 1] == '-' && t->p[n - 2] == '-')) t->p[n++] = t->p[i];
  t->p[n] = 0; t->n = n;
  free(dir); free(twice.p);
}

/* 1, or 0 and where they differ, with both lines */
static int same(const text *got, const text *want, char *why, size_t room) {
  size_t i, line = 1, from = 0;
  if (got->p == NULL || want->p == NULL) { snprintf(why, room, "no %s file", got->p == NULL ? "output" : "expected"); return 0; }
  for (i = 0; i < got->n && i < want->n && got->p[i] == want->p[i]; i++) if (got->p[i] == '\n') { line++; from = i + 1; }
  if (i == got->n && i == want->n) return 1;
  if (i - from > 60) from = i - 60;
  snprintf(why, room, "differs at line %u (%u bytes, expected %u)\r\n  got:      %.*s\r\n  expected: %.*s", (unsigned)line, (unsigned)got->n, (unsigned)want->n,
           (int)strcspn(got->p + from, "\r\n") > 160 ? 160 : (int)strcspn(got->p + from, "\r\n"), got->p + from, (int)strcspn(want->p + from, "\r\n") > 160 ? 160 : (int)strcspn(want->p + from, "\r\n"), want->p + from);
  return 0;
}

static void title_of(const text *t, char *title, size_t room) {    /* the first "-- TITLE ---" */
  const char *p = t->p ? strstr(t->p, "-- ") : NULL, *e = p ? strstr(p + 3, " --") : NULL;
  snprintf(title, room, "%.*s", e ? (int)(e - p - 3) : 0, e ? p + 3 : "");
}

static void firmiana(char **f) {
  const char *kind = f[0], *name = f[1], *expected = f[5], *output = f[6];
  int lookup = strcmp(kind, "lookup") == 0 || strcmp(kind, "beside") == 0, prog = strcmp(kind, "prog") == 0, maybe = strcmp(kind, "maybe") == 0, ctrlc = strcmp(kind, "ctrlc") == 0;
  wchar_t *exe = strcmp(kind, "lookup") == 0 ? under(work, "alone\\bin\\fmn.exe") : ctrlc ? under(kit, "ctrlc.exe") : under(kit, "bin\\fmn.exe"), *in = NULL, *folder = under(work, f[2]), *home = under(work, f[3]), *mark = under(work, "started.txt"), *w;
  char why[2500] = "", more[2000];
  double s;
  long code, want = atol(f[4]);
  int ok = 0;
  text got = { NULL, 0 }, good = { NULL, 0 };
  SetEnvironmentVariableW(L"ELM_HOME", home);
  SetEnvironmentVariableW(L"KIT_MARK", mark);
  if (prog) { free(exe); exe = under(folder, output); }
  if (prog || ((maybe || strcmp(kind, "text") == 0) && *output)) { snprintf(more, sizeof more, "expected\\%s", prog ? "stdin.txt" : output); in = under(kit, more); }
  if (prog || maybe || ctrlc) kind = "text";
  if (ctrlc) { w = under(folder, "ready"); DeleteFileW(w); free(w); }
  if (lookup) {
    static wchar_t path[LONG_PATH * 2], windows[MAX_PATH];
    GetSystemDirectoryW(windows, MAX_PATH);
    w = under(work, output); wsprintfW(path, L".;;%s;%s", w, windows); free(w);
    SetEnvironmentVariableW(L"PATH", path);
    DeleteFileW(mark);
  }
  input = in; code = run(exe, f[7], folder, &s); input = NULL;
  if (lookup) SetEnvironmentVariableW(L"PATH", path0);
  if (code == -1) snprintf(why, sizeof why, "fmn.exe did not start (Windows error %lu)", GetLastError());
  else if (code == -2) snprintf(why, sizeof why, "stopped after 3 minutes");
  else if (lookup) {
    text started = load(mark);
    if (strcmp(expected, "none") == 0) ok = started.p == NULL; else { w = under(work, expected); { char *e = utf8(w); ok = started.p != NULL; if (ok) { char *l = strtok(started.p, "\n"); while (l) { if (_stricmp(l, e) != 0) ok = 0; l = strtok(NULL, "\n"); } } free(e); } free(w); }
    ok = ok && code == want;
    { text again = load(mark); snprintf(why, sizeof why, "exit code %ld, expected %ld; started: %s", code, want, again.p ? again.p : "nothing"); }
  } else {
    w = under(work, "stderr.txt"); got = load(w); free(w);
    if (strcmp(kind, "titles") == 0) {
      char title[200];
      title_of(&got, title, sizeof title);
      ok = code == 0 || (*title && strstr(expected, title) != NULL);
      snprintf(why, sizeof why, "INFO %s: exit code %ld%s%s", name, code, *title ? ", " : "", title); say(why);
      snprintf(why, sizeof why, "exit code %ld, the report is `%s`, expected one of: %s", code, title, expected);
    } else if (code != want) snprintf(why, sizeof why, "exit code %ld, expected %ld; it said: %.1200s", code, want, got.p ? got.p : "");
    else {
      free(got.p);
      if (strcmp(kind, "file") == 0) { w = under(folder, output); } else w = under(work, strcmp(kind, "text") == 0 ? "stdout.txt" : "stderr.txt");
      got = load(w); free(w);
      snprintf(more, sizeof more, "expected\\%s", expected); w = under(kit, more); good = load(w); free(w);
      if (strcmp(kind, "report") == 0 && got.p && good.p) { plain(&got, folder); plain(&good, folder); }
      if (strcmp(kind, "text") == 0 && got.p) {
        char *d;
        replace(&got, "\r", "");
        if ((d = strstr(got.p, "\nDuration:")) != NULL) { size_t k = strcspn(d + 1, "\n") + 1; memmove(d, d + k, strlen(d + k) + 1); got.n -= k; }     /* fmn test */
      }
      ok = same(&got, &good, why, sizeof why);
    }
  }
  if (maybe) { snprintf(more, sizeof more, "INFO %s: %s (%.1f s)%s%.1500s", name, ok ? "works" : "does NOT work", s, ok ? "" : ", ", ok ? "" : why); say(more); } else verdict(ok, name, s, why);
  free(in); free(exe); free(folder); free(home); free(mark); free(got.p); free(good.p);
}

int main(void) {
  wchar_t self[LONG_PATH], *w;
  char line[2000], summary[200];
  static char lead[300];
  int without = 0;
  FILE *cases;
  int i;
  DWORD t = GetTickCount();
  GetModuleFileNameW(NULL, self, LONG_PATH);
  w = wcsrchr(self, L'\\');
  if (_wcsicmp(w + 1, L"kit.exe") != 0) {                          /* a false compiler */
    static wchar_t mark[LONG_PATH];
    GetEnvironmentVariableW(L"KIT_MARK", mark, LONG_PATH);
    { FILE *f = _wfopen(mark, L"ab"); char *s = utf8(self); if (f) { fprintf(f, "%s\n", s); fclose(f); } }
    return 1;
  }
  SetConsoleOutputCP(CP_UTF8);
  *w = 0; wcscpy(kit, self);
  wine = GetProcAddress(GetModuleHandleA("ntdll.dll"), "wine_get_version") != NULL;
  w = under(kit, "results.txt"); results = _wfopen(w, L"ab"); free(w);
  w = under(kit, "cases.txt"); cases = _wfopen(w, L"rb"); free(w);
  if (results == NULL || cases == NULL) { puts("kit.exe: cannot write results.txt here, or cases.txt is missing"); return 2; }
  for (i = 1; i < 1000; i++) { char n[20]; snprintf(n, sizeof n, "out%d", i); w = under(kit, n); if (CreateDirectoryW(w, NULL)) { wcscpy(work, w); free(w); break; } free(w); }
  { char *s = utf8(work); snprintf(lead, sizeof lead, "INFO work folder: %u characters, %s", (unsigned)wcslen(work), strrchr(s, '\\') + 1); say(lead); free(s); }
  SetEnvironmentVariableW(L"FIRMIANA_HOME", NULL); SetEnvironmentVariableW(L"FIRMIANA_CC", NULL); SetEnvironmentVariableW(L"CC", NULL); SetEnvironmentVariableW(L"no_proxy", NULL);
  SetEnvironmentVariableW(L"http_proxy", L"http://127.0.0.1:9"); SetEnvironmentVariableW(L"https_proxy", L"http://127.0.0.1:9");      /* nothing is there: no network */

  GetEnvironmentVariableW(L"PATH", path0, 32768);
  while (fgets(line, sizeof line, cases)) {
    char *f[8] = { 0 }, *p = line;
    int n = 0;
    line[strcspn(line, "\r\n")] = 0;
    while (n < 8) { f[n++] = p; if ((p = strchr(p, '|')) == NULL) break; *p++ = 0; }
    if (strcmp(f[0], "native") == 0) {
      wchar_t *c = under(kit, "share\\firmiana\\llvm-mingw\\bin\\x86_64-w64-mingw32-clang.exe");
      without = GetFileAttributesW(c) == INVALID_FILE_ATTRIBUTES;
      if (without) say("INFO no llvm-mingw in share\\firmiana: nothing is built, run or tested as a Windows program (README.txt, step 2)");
      free(c);
    } else if (without) { if (n == 8) skipped++;
    } else if (strcmp(f[0], "copy") == 0 && n == 3) {
      wchar_t *a = under(kit, f[1]), *b = under(work, f[2]);
      if (!copy(a, b)) verdict(0, f[2], 0, "the folder could not be copied");
      free(a); free(b);
    } else if (strcmp(f[0], "false") == 0 && n == 2) {
      wchar_t *a = under(kit, "kit.exe"), *b = under(work, f[1]), *e = wcsrchr(b, L'\\');
      *e = 0; folders(b); *e = L'\\';
      if (!CopyFileW(a, b, FALSE)) verdict(0, f[1], 0, "the false compiler could not be made");
      free(a); free(b);
    } else if (strcmp(f[0], "layer") == 0) {
      wchar_t *exe = under(kit, "wintest.exe"), *folder = under(work, "layer"), *o = under(work, "stdout.txt");
      double s;
      long code;
      text t2;
      char *l;
      folders(folder);
      code = run(exe, "", folder, &s);
      t2 = load(o);
      verdict(code == 0, f[1], s, "see the lines below");
      for (l = t2.p ? strtok(t2.p, "\r\n") : NULL; l; l = strtok(NULL, "\r\n")) { snprintf(lead, sizeof lead, "     %s", l); say(lead); if (strstr(l, "INFO the real path") && !wine) verdict(0, "the real path's case", 0, "it keeps the case that was asked with"); }
    } else if (n == 8) firmiana(f);
  }
  snprintf(summary, sizeof summary, "---- %d passed, %d failed, %d skipped, %.0f s%s", passed, failed, skipped, (GetTickCount() - t) / 1000.0, wine ? ", under Wine" : ""); say(summary);
  return failed != 0;
}
