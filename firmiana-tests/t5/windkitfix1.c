/* windkitfix1.c (WIN-FIX1): the cases of kit4.exe added by WIN-FIX1, included by windkit4.c once (it uses its helpers).
 *
 *   (the console cases)       on a real Windows wincon.exe runs in pty mode (winconpty.h: a pseudoconsole, Ctrl+C as a keyboard's);
 *                             under Wine in its key mode (Wine's pseudoconsole does not give Ctrl+C as a signal). results.txt says which.
 *   host|NAME|HOST|STATUS     one request (GET /notes.txt, Host: HOST, PORT there is the port) to ::1 while the server of `serve` runs:
 *                             the status; when the answer is 421 the line says the Host that the reactor got (its answer names it)
 *   cache4|readonly           CACHE-4 on Windows, as decided on 13 Dec 2026 (and as the Linux case of ERR-7 / elm/compiler#2042): projects\cache4
 *                             copied to work\N\cache4-readonly, `fmn make src/Main.elm --output=main.js` (exit 0); the d.dat that it
 *                             wrote in elm-stuff\*\ made read-only (as attrib +r) in a folder that can be written, elm.json changed (so
 *                             that the details are written again), make again: exit 0, d.dat replaced and writable again (WIN-C's
 *                             rename, as on Linux), no report, no raw exception
 *   cache4|folder             the same project in work\N\cache4-folder; after the first make the folder of d.dat is denied writing for
 *                             this user (icacls /deny *SID:(W)), elm.json changed, make: exit 1 and PERMISSION DENIED naming d.dat,
 *                             never a raw exception; the deny is taken away right after that make (also when a check fails), then make
 *                             works (exit 0). Under Wine (no ACLs) this case is skipped and says so.
 */

static int under_wine(void) {
  HMODULE n = GetModuleHandleW(L"ntdll.dll");
  return n != NULL && GetProcAddress(n, "wine_get_version") != NULL;
}

static void console_mode(void) {
  HMODULE k = GetModuleHandleW(L"kernel32.dll");
  int pty = !under_wine() && k != NULL && GetProcAddress(k, "CreatePseudoConsole") != NULL;
  SetEnvironmentVariableW(L"WINCON_MODE", pty ? L"pty" : L"keys");
  fprintf(results, "consoles: %s\r\n", pty ? "pty (a pseudoconsole; Ctrl+C as typed on a keyboard)" : under_wine() ? "keys (Wine)" : "keys (this Windows has no pseudoconsole)");
}

static void host_case(char **f) {
  struct addrinfo hints, *ai = NULL;
  char portname[16], request[4096], host[600], *data = NULL, text[1400], named[700] = "";
  size_t have = 0, room = 0, i, j;
  int status = 0;
  SOCKET s;
  const char *at;
  snprintf(portname, sizeof portname, "%d", port);
  for (i = j = 0; f[2][i] && j < sizeof host - 16; i++) {            /* PORT: the server's port */
    if (strncmp(f[2] + i, "PORT", 4) == 0) { j += (size_t)snprintf(host + j, sizeof host - j, "%d", port); i += 3; }
    else host[j++] = f[2][i];
  }
  host[j] = 0;
  memset(&hints, 0, sizeof hints); hints.ai_socktype = SOCK_STREAM; hints.ai_flags = AI_NUMERICHOST;
  if (getaddrinfo("::1", portname, &hints, &ai) == 0 && (s = socket(ai->ai_family, SOCK_STREAM, 0)) != INVALID_SOCKET) {
    DWORD limit = 60000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&limit, sizeof limit);
    if (connect(s, ai->ai_addr, (int)ai->ai_addrlen) == 0) {
      int k = snprintf(request, sizeof request, "GET /notes.txt HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", host);
      send(s, request, k, 0);
      for (;;) {
        if (have + 65536 > room) { room = (have + 65536) * 2; data = realloc(data, room); }
        k = recv(s, data + have, 65536, 0);
        if (k <= 0) break;
        have += (size_t)k;
      }
    }
    closesocket(s);
  }
  if (ai) freeaddrinfo(ai);
  if (data) { data = realloc(data, have + 1); data[have] = 0; }
  if (data && have > 12 && strncmp(data, "HTTP/1.", 7) == 0) status = atoi(data + 9);
  if (status == 421 && (at = strstr(data, "The request named: ")) != NULL)
    snprintf(named, sizeof named, "; the reactor got Host: %.*s", (int)strcspn(at + 19, "\r\n"), at + 19);
  snprintf(text, sizeof text, "reactor: %s: Host %s on ::1 gives %s (%d%s)", f[1], host, f[3], status, named);
  say(status == atoi(f[3]), text, "");
  free(data);
}

/* fmn.exe ARGS in DIR, stdout and stderr into work\NAME.out and .err; the exit code */
static long run_firmiana(const wchar_t *dir, const char *name, const char *a1, const char *a2, const char *a3) {
  wchar_t line[32768];
  char o[300], e[300];
  HANDLE out, err, in = file_for(L"NUL", 0);
  PROCESS_INFORMATION p;
  const char *args[3] = { a1, a2, a3 };
  int i;
  snprintf(o, sizeof o, "%s.out", name); snprintf(e, sizeof e, "%s.err", name);
  out = file_for(path2(work, o), 1); err = file_for(path2(work, e), 1);
  wcscpy(line, program_line("bin\\fmn.exe", NULL, 0, NULL));
  for (i = 0; i < 3 && args[i]; i++) { wchar_t *x = wide(args[i]); add_arg(line, x); free(x); }
  if (!start(line, dir, in, out, err, &p)) { CloseHandle(out); CloseHandle(err); CloseHandle(in); return -1; }
  CloseHandle(out); CloseHandle(err); CloseHandle(in);
  return (long)(int)finish(&p, 600000);
}

static char *slurp_work(const char *name) {
  long n;
  char *t = slurp(path2(work, name), &n);
  return t ? t : calloc(1, 1);
}

/* the d.dat of the project's cache: elm-stuff\X\d.dat, the first X that has one */
static int find_details(const wchar_t *project, wchar_t *found) {
  WIN32_FIND_DATAW d;
  wchar_t pattern[2 * MAX_PATH];
  HANDLE h;
  swprintf(pattern, 2 * MAX_PATH, L"%ls\\elm-stuff\\*", project);
  if ((h = FindFirstFileW(pattern, &d)) == INVALID_HANDLE_VALUE) return 0;
  do {
    if (!(d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || d.cFileName[0] == L'.') continue;
    swprintf(found, 2 * MAX_PATH, L"%ls\\elm-stuff\\%ls\\d.dat", project, d.cFileName);
    if (GetFileAttributesW(found) != INVALID_FILE_ATTRIBUTES) { FindClose(h); return 1; }
  } while (FindNextFileW(h, &d));
  FindClose(h);
  return 0;
}

static int raw_exception(const char *t) {
  return strstr(t, "Exception") || strstr(t, "CallStack") || strstr(t, "internal error") || strstr(t, "INTERNAL") || strstr(t, "fmn.exe:") || strstr(t, "fmn:");
}

/* the project of a cache4 case, made once by its first make; 0 when that failed */
static int cache4_project(const char *name, wchar_t *project, wchar_t *details) {
  wchar_t from[2 * MAX_PATH], to[2 * MAX_PATH];
  char text[700], log[64];
  long code;
  swprintf(project, 2 * MAX_PATH, L"%ls\\cache4-%hs", work, name);
  CreateDirectoryW(project, NULL);
  swprintf(to, 2 * MAX_PATH, L"%ls\\src", project); CreateDirectoryW(to, NULL);
  swprintf(from, 2 * MAX_PATH, L"%ls\\projects\\cache4\\elm.json", kit); swprintf(to, 2 * MAX_PATH, L"%ls\\elm.json", project); CopyFileW(from, to, FALSE);
  swprintf(from, 2 * MAX_PATH, L"%ls\\projects\\cache4\\src\\Main.elm", kit); swprintf(to, 2 * MAX_PATH, L"%ls\\src\\Main.elm", project); CopyFileW(from, to, FALSE);
  snprintf(log, sizeof log, "cache4-%s-first", name);
  code = run_firmiana(project, log, "make", "src/Main.elm", "--output=main.js");
  snprintf(text, sizeof text, "cache4: %s: the first make (exit %ld)", name, code);
  say(code == 0, text, "its text is in the work folder as cache4-NAME-first.out and .err");
  if (code != 0) return 0;
  if (!find_details(project, details)) { snprintf(text, sizeof text, "cache4: %s: the first make wrote no elm-stuff\\*\\d.dat", name); say(0, text, ""); return 0; }
  return 1;
}

/* elm.json changed (a line end more, a second later): the details are written again */
static void cache4_touch(const wchar_t *project) {
  wchar_t p[2 * MAX_PATH];
  FILE *j;
  Sleep(1100);
  swprintf(p, 2 * MAX_PATH, L"%ls\\elm.json", project);
  if ((j = _wfopen(p, L"ab")) != NULL) { fputs("\r\n", j); fclose(j); }
}

static ULONGLONG write_time(const wchar_t *path) {
  WIN32_FILE_ATTRIBUTE_DATA d;
  if (!GetFileAttributesExW(path, GetFileExInfoStandard, &d)) return 0;
  return ((ULONGLONG)d.ftLastWriteTime.dwHighDateTime << 32) | d.ftLastWriteTime.dwLowDateTime;
}

static void cache4_readonly(void) {
  wchar_t project[2 * MAX_PATH], details[2 * MAX_PATH];
  char text[1400], *err, *out;
  long code;
  ULONGLONG before;
  DWORD a;
  int ok;
  if (!cache4_project("readonly", project, details)) return;
  before = write_time(details);
  ok = SetFileAttributesW(details, GetFileAttributesW(details) | FILE_ATTRIBUTE_READONLY);
  say(ok && (GetFileAttributesW(details) & FILE_ATTRIBUTE_READONLY), "cache4: readonly: elm-stuff\\0.19.3-firmiana\\d.dat made read-only (as attrib +r)", "");
  cache4_touch(project);
  code = run_firmiana(project, "cache4-readonly", "make", "src/Main.elm", "--output=main.js");
  err = slurp_work("cache4-readonly.err"); out = slurp_work("cache4-readonly.out");
  a = GetFileAttributesW(details);
  ok = code == 0 && a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_READONLY) && write_time(details) != before
       && !strstr(err, "PERMISSION DENIED") && !raw_exception(err) && !raw_exception(out);
  snprintf(text, sizeof text, "cache4: readonly: make with a read-only d.dat in a folder that can be written: exit %ld, d.dat replaced and writable again, no report", code);
  say(ok, text, err);
  free(err); free(out);
  SetFileAttributesW(details, GetFileAttributesW(details) & ~FILE_ATTRIBUTE_READONLY);
}

/* icacls FOLDER ARGS: its exit code */
static long icacls(const wchar_t *folder, const wchar_t *a1, const wchar_t *a2) {
  wchar_t line[32768], sys[MAX_PATH];
  PROCESS_INFORMATION p;
  HANDLE in = file_for(L"NUL", 0), out = file_for(path2(work, "icacls.out"), 1);
  GetSystemDirectoryW(sys, MAX_PATH);
  line[0] = 0;
  add_arg(line, path2(sys, "icacls.exe")); add_arg(line, folder); add_arg(line, a1); add_arg(line, a2);
  if (!start(line, work, in, out, out, &p)) { CloseHandle(in); CloseHandle(out); return -1; }
  CloseHandle(in); CloseHandle(out);
  return (long)(int)finish(&p, 60000);
}

/* *S-1-5-..: this user, for icacls */
static int user_sid(wchar_t *sid, size_t n) {
  HANDLE t;
  char buffer[512];
  DWORD k;
  wchar_t *s = NULL;
  int ok = 0;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &t)) return 0;
  if (GetTokenInformation(t, TokenUser, buffer, sizeof buffer, &k) && ConvertSidToStringSidW(((TOKEN_USER *)buffer)->User.Sid, &s)) {
    swprintf(sid, n, L"*%ls", s);
    LocalFree(s);
    ok = 1;
  }
  CloseHandle(t);
  return ok;
}

static void cache4_folder(void) {
  wchar_t project[2 * MAX_PATH], details[2 * MAX_PATH], folder[2 * MAX_PATH], sid[256], deny[300], *slash;
  char text[1400], *err;
  long code, denied, cleared;
  int ok;
  if (under_wine()) { say(1, "cache4: folder: skipped under Wine (it has no ACLs; icacls /deny does nothing there)", ""); return; }
  if (!cache4_project("folder", project, details)) return;
  wcscpy(folder, details);
  if ((slash = wcsrchr(folder, L'\\')) != NULL) *slash = 0;
  if (!user_sid(sid, 256)) { say(0, "cache4: folder: the SID of this user is not known", ""); return; }
  swprintf(deny, 300, L"%ls:(W)", sid);
  denied = icacls(folder, L"/deny", deny);
  cache4_touch(project);
  code = run_firmiana(project, "cache4-folder", "make", "src/Main.elm", "--output=main.js");
  cleared = icacls(folder, L"/remove:d", sid);                     /* before any check: the folder is never left so */
  err = slurp_work("cache4-folder.err");
  snprintf(text, sizeof text, "cache4: folder: icacls /deny %ls:(W) on elm-stuff\\0.19.3-firmiana (exit %ld)", sid, denied);
  say(denied == 0, text, "icacls's text is in the work folder as icacls.out");
  ok = denied == 0 && code == 1 && strstr(err, "PERMISSION DENIED") && strstr(err, "d.dat") && !raw_exception(err);
  snprintf(text, sizeof text, "cache4: folder: make with the folder of d.dat denied writing: exit %ld, PERMISSION DENIED naming d.dat, no raw exception", code);
  say(ok, text, err);
  free(err);
  snprintf(text, sizeof text, "cache4: folder: the deny taken away (icacls /remove:d, exit %ld)", cleared);
  say(cleared == 0, text, "");
  code = run_firmiana(project, "cache4-folder-after", "make", "src/Main.elm", "--output=main.js");
  snprintf(text, sizeof text, "cache4: folder: make after that (exit %ld)", code);
  say(code == 0, text, "its text is in the work folder as cache4-folder-after.out and .err");
}

static void cache4_case(char **f) {
  if (!strcmp(f[1], "readonly")) cache4_readonly();
  else if (!strcmp(f[1], "folder")) cache4_folder();
  else say(0, "cache4: no such case", f[1]);
}
