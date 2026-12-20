/* windkit4.c (WIN-D4b-4): kit4.exe, the runner of the kit for `ficus repl` and `ficus reactor` on a real Windows (windkit4.py makes the kit).
 * It reads cases.txt (UTF-8, one case per line, fields between |) and writes each result to results.txt, as kit.exe of WIN-D does:
 *
 *   pipe|NAME|ARGS..          repl\NAME.in through a pipe into `bin\ficus.exe repl ARGS`: exit code, stdout and stderr equal to
 *                             expected\NAME.code, .out, .err (the Linux compiler's)
 *   console|NAME|CP|ARGS..    wincon.exe on code page CP with repl\NAME.script: the exit code wincon prints equals expected\NAME.code, and
 *                             the lines of expected\NAME.want are in the output in their order
 *   serve|ARGS..              `bin\ficus.exe reactor --port=P ARGS` in projects\reactor (P: a free port), until it prints "Go to"
 *   get|NAME|ADDRESS|TARGET|STATUS   one request (GET TARGET, Host: localhost:P) to ADDRESS (127.0.0.1 or ::1): the status, and the body equal
 *                             to expected\get-NAME.body when that file is there
 *   stop                      the server ends
 *   port|ADDRESS              a port taken on ADDRESS by this program: `ficus reactor --port=thatport` ends with expected\reactor-port.code
 *                             and says expected\reactor-port.err (PORT and PORT1 there are that port and the next)
 *   ctrlc|NAME                wincon.exe runs `ficus reactor` and presses Ctrl+C after "Go to": the code it prints is expected\NAME.code
 *   host|..., cache4|...      WIN-FIX1: windkitfix1.c (and the console cases' mode there)
 * Every program writes in work\N only (N: the first number that is free). Nothing here needs a network beyond this computer. */
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <sddl.h>

static FILE *results;
static int passed, failed, port;
static wchar_t work[MAX_PATH], kit[MAX_PATH];
static PROCESS_INFORMATION server;
static int serving;

static wchar_t *wide(const char *s) { int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0); wchar_t *w = malloc(n * sizeof *w); MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n); return w; }

static void say(int ok, const char *text, const char *detail) {
  passed += ok; failed += !ok;
  fprintf(results, "%s %s\r\n", ok ? "ok  " : "FAIL", text);
  printf("%s %s\n", ok ? "ok  " : "FAIL", text);
  if (!ok && detail && *detail) fprintf(results, "     %s\r\n", detail);
  fflush(results);
}

static char *slurp(const wchar_t *path, long *n) {
  FILE *f = _wfopen(path, L"rb");
  char *b;
  long k;
  if (f == NULL) { *n = -1; return NULL; }
  fseek(f, 0, SEEK_END); k = ftell(f); fseek(f, 0, SEEK_SET);
  b = malloc((size_t)k + 1); k = (long)fread(b, 1, (size_t)k, f); b[k] = 0; fclose(f);
  *n = k;
  return b;
}

static wchar_t *path2(const wchar_t *a, const char *b) { static wchar_t p[4][2 * MAX_PATH]; static int i; wchar_t *r = p[i++ & 3]; wchar_t *w = wide(b); swprintf(r, 2 * MAX_PATH, L"%ls\\%ls", a, w); free(w); return r; }

/* the command line of a program and its arguments, each in quotes as the C runtime reads them */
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

static int start(wchar_t *line, const wchar_t *cwd, HANDLE in, HANDLE out, HANDLE err, PROCESS_INFORMATION *p) {
  STARTUPINFOW u;
  memset(&u, 0, sizeof u); u.cb = sizeof u; u.dwFlags = STARTF_USESTDHANDLES; u.hStdInput = in; u.hStdOutput = out; u.hStdError = err;
  return CreateProcessW(NULL, line, NULL, NULL, TRUE, 0, NULL, cwd, &u, p);
}

static DWORD finish(PROCESS_INFORMATION *p, DWORD ms) {
  DWORD code = 0;
  if (WaitForSingleObject(p->hProcess, ms) != WAIT_OBJECT_0) { TerminateProcess(p->hProcess, 94); WaitForSingleObject(p->hProcess, 5000); }
  GetExitCodeProcess(p->hProcess, &code);
  CloseHandle(p->hProcess); CloseHandle(p->hThread);
  return code;
}

typedef struct { HANDLE to; char *data; long n; } feed;
static DWORD WINAPI feeder(void *arg) {
  feed *f = arg;
  DWORD k;
  long at = 0;
  while (at < f->n && WriteFile(f->to, f->data + at, (DWORD)(f->n - at), &k, NULL)) at += (long)k;
  CloseHandle(f->to);
  return 0;
}

static int same_file(const wchar_t *a, const wchar_t *b) {
  long n, m;
  char *x = slurp(a, &n), *y = slurp(b, &m);
  int same = n >= 0 && n == m && memcmp(x, y, (size_t)n) == 0;
  free(x); free(y);
  return same;
}

static long expected_code(const char *name) {
  long n;
  char *t, file[600];
  snprintf(file, sizeof file, "expected\\%s.code", name);
  t = slurp(path2(kit, file), &n);
  if (t == NULL) return -999;
  n = (long)(int)strtoul(t, NULL, 0); free(t);          /* 0xC000013A: the 32 bits of an exit code */
  return n;
}

static wchar_t *program_line(const char *exe_rel, char **args, int nargs, const char *more) {
  static wchar_t line[32768];
  int i;
  line[0] = 0;
  add_arg(line, path2(kit, exe_rel));
  for (i = 0; i < nargs; i++) { wchar_t *w = wide(args[i]); add_arg(line, w); free(w); }
  if (more) { wchar_t *w = wide(more); add_arg(line, w); free(w); }
  return line;
}

static void pipe_case(char **f, int n) {
  char rel[600], text[700];
  long len, code;
  feed fd;
  HANDLE r, w, out, err;
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  PROCESS_INFORMATION p;
  wchar_t line[32768];
  int ok;
  snprintf(rel, sizeof rel, "repl\\%s.in", f[1]);
  fd.data = slurp(path2(kit, rel), &len); fd.n = len;
  CreatePipe(&r, &w, &sa, 0); SetHandleInformation(w, HANDLE_FLAG_INHERIT, 0);
  out = file_for(path2(work, "out.txt"), 1); err = file_for(path2(work, "err.txt"), 1);
  line[0] = 0; wcscpy(line, program_line("bin\\ficus.exe", NULL, 0, "repl"));
  { int i; for (i = 2; i < n; i++) { wchar_t *a = wide(f[i]); add_arg(line, a); free(a); } }
  if (!start(line, work, r, out, err, &p)) { say(0, "repl through a pipe: ficus.exe does not start", ""); return; }
  CloseHandle(r); CloseHandle(out); CloseHandle(err);
  fd.to = w;
  CloseHandle(CreateThread(NULL, 0, feeder, &fd, 0, NULL));
  code = (long)(int)finish(&p, 300000);
  snprintf(rel, sizeof rel, "expected\\%s.out", f[1]); ok = same_file(path2(work, "out.txt"), path2(kit, rel));
  snprintf(rel, sizeof rel, "expected\\%s.err", f[1]); ok = ok && same_file(path2(work, "err.txt"), path2(kit, rel));
  ok = ok && code == expected_code(f[1]);
  snprintf(text, sizeof text, "repl through a pipe: %s (exit %ld)", f[1], code);
  if (!ok) { char keep[700]; snprintf(keep, sizeof keep, "%ls\\%s.out", work, f[1]); CopyFileW(path2(work, "out.txt"), wide(keep), FALSE); snprintf(keep, sizeof keep, "%ls\\%s.err", work, f[1]); CopyFileW(path2(work, "err.txt"), wide(keep), FALSE); }
  say(ok, text, "the output is in the work folder as NAME.out and NAME.err");
}

/* wincon.exe CP out err SCRIPT PROGRAM ARGS: the text it prints */
static char *wincon(const char *cp, const char *script, char **args, int nargs, const char *what) {
  wchar_t line[32768];
  HANDLE r, w;
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  PROCESS_INFORMATION p;
  static char said[4096];
  DWORD k, at = 0;
  int i;
  line[0] = 0;
  add_arg(line, path2(kit, "wincon.exe"));
  { wchar_t *x = wide(cp); add_arg(line, x); free(x); }
  add_arg(line, path2(work, "out.txt")); add_arg(line, path2(work, "err.txt")); add_arg(line, path2(kit, script));
  add_arg(line, path2(kit, "bin\\ficus.exe"));
  { wchar_t *x = wide(what); add_arg(line, x); free(x); }
  for (i = 0; i < nargs; i++) { wchar_t *x = wide(args[i]); add_arg(line, x); free(x); }
  CreatePipe(&r, &w, &sa, 0); SetHandleInformation(r, HANDLE_FLAG_INHERIT, 0);
  if (!start(line, work, GetStdHandle(STD_INPUT_HANDLE), w, w, &p)) { CloseHandle(r); CloseHandle(w); return NULL; }
  CloseHandle(w);
  while (at < sizeof said - 1 && ReadFile(r, said + at, sizeof said - 1 - at, &k, NULL) && k) at += k;
  said[at] = 0;
  CloseHandle(r);
  finish(&p, 700000);
  return said;
}

static void console_case(char **f, int n) {
  char script[600], want_file[600], text[700], *said, *out, *want, *at, *l;
  long len, wn;
  int ok;
  snprintf(script, sizeof script, "repl\\%s.script", f[1]);
  said = wincon(f[2], script, f + 3, n - 3, "repl");
  if (said == NULL) { say(0, "repl at a console: wincon.exe does not start", ""); return; }
  out = slurp(path2(work, "out.txt"), &len);
  snprintf(want_file, sizeof want_file, "expected\\%s.want", f[1]);
  want = slurp(path2(kit, want_file), &wn);
  ok = out != NULL && want != NULL && strtoul(said, NULL, 16) == (unsigned long)expected_code(f[1]) && strchr(said, '\n') == said + strcspn(said, "\n") && said[strcspn(said, "\n") + 1] == 0;
  at = out;
  for (l = want ? strtok(want, "\n") : NULL; ok && l; l = strtok(NULL, "\n")) {
    char *x = l, *y = l;
    for (; *x; x++) { if (*x == '\\' && x[1] == 'n') { *y++ = '\n'; x++; } else *y++ = *x; }        /* \n in a line of .want: a line end */
    *y = 0;
    if ((at = strstr(at, l)) == NULL) ok = 0; else at += strlen(l);
  }
  snprintf(text, sizeof text, "repl at a console: %s (wincon says %.*s)", f[1], (int)strcspn(said, "\r\n"), said);
  if (!ok) { char keep[700]; snprintf(keep, sizeof keep, "%ls\\%s.console", work, f[1]); CopyFileW(path2(work, "out.txt"), wide(keep), FALSE); }
  say(ok, text, said);
  free(out); free(want);
}

static int free_port(void) {
  SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a;
  int n = sizeof a, p;
  memset(&a, 0, sizeof a); a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  bind(s, (struct sockaddr *)&a, sizeof a); getsockname(s, (struct sockaddr *)&a, &n); p = ntohs(a.sin_port); closesocket(s);
  return p;
}

static void serve_case(char **f, int n) {
  wchar_t line[32768];
  char portarg[32];
  HANDLE out, err, in;
  long len;
  int i;
  port = free_port();
  snprintf(portarg, sizeof portarg, "--port=%d", port);
  wcscpy(line, program_line("bin\\ficus.exe", NULL, 0, "reactor"));
  { wchar_t *x = wide(portarg); add_arg(line, x); free(x); }
  for (i = 1; i < n; i++) { wchar_t *x = wide(f[i]); add_arg(line, x); free(x); }
  out = file_for(path2(work, "serve.out"), 1); err = file_for(path2(work, "serve.err"), 1); in = file_for(L"NUL", 0);
  serving = start(line, path2(kit, "projects\\reactor"), in, out, err, &server);
  CloseHandle(out); CloseHandle(err); CloseHandle(in);
  for (i = 0; serving && i < 1800; i++) {
    char *t = slurp(path2(work, "serve.out"), &len);
    int there = t && strstr(t, "Go to ") != NULL;
    free(t);
    if (there || WaitForSingleObject(server.hProcess, 0) == WAIT_OBJECT_0) break;
    Sleep(100);
  }
  { char *t = slurp(path2(work, "serve.out"), &len); char text[600]; snprintf(text, sizeof text, "reactor %s listens on port %d and says: %.*s", n > 1 ? f[1] : "", port, t ? (int)strcspn(t, "\r\n") : 0, t ? t : "");
    say(serving && t && strstr(t, "Go to http://") && WaitForSingleObject(server.hProcess, 0) == WAIT_TIMEOUT, text, ""); free(t); }
}

static void get_case(char **f) {
  struct addrinfo hints, *ai = NULL;
  char portname[16], request[4096], *data = NULL, text[900], rel[600];
  size_t have = 0, room = 0;
  int status = 0, ok;
  SOCKET s;
  snprintf(portname, sizeof portname, "%d", port);
  memset(&hints, 0, sizeof hints); hints.ai_socktype = SOCK_STREAM; hints.ai_flags = AI_NUMERICHOST;
  if (getaddrinfo(f[2], portname, &hints, &ai) == 0 && (s = socket(ai->ai_family, SOCK_STREAM, 0)) != INVALID_SOCKET) {
    DWORD limit = 300000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&limit, sizeof limit);
    if (connect(s, ai->ai_addr, (int)ai->ai_addrlen) == 0) {
      int k = snprintf(request, sizeof request, "GET %s HTTP/1.1\r\nHost: localhost:%d\r\nConnection: close\r\n\r\n", f[3], port);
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
  if (data && have > 12 && strncmp(data, "HTTP/1.", 7) == 0) status = atoi(data + 9);
  ok = status == atoi(f[4]);
  snprintf(rel, sizeof rel, "expected\\get-%s.body", f[1]);
  if (ok && GetFileAttributesW(path2(kit, rel)) != INVALID_FILE_ATTRIBUTES) {
    long n;
    char *want = slurp(path2(kit, rel), &n), *body = data ? strstr(data, "\r\n\r\n") : NULL;
    size_t got = body ? have - (size_t)(body + 4 - data) : 0;
    ok = body && n >= 0 && (size_t)n == got && memcmp(body + 4, want, got) == 0;
    free(want);
  }
  snprintf(text, sizeof text, "reactor: %s: %s on %s gives %s (%d)", f[1], f[3], f[2], f[4], status);
  say(ok, text, "");
  free(data);
}

static void stop_case(void) {
  if (serving) { TerminateProcess(server.hProcess, 0); finish(&server, 10000); serving = 0; }
}

static void port_case(char **f) {
  struct addrinfo hints, *ai = NULL;
  SOCKET s = INVALID_SOCKET;
  int taken = 0, ok, n = 0;
  char text[600], *err = NULL, *want = NULL;
  wchar_t line[32768];
  memset(&hints, 0, sizeof hints); hints.ai_socktype = SOCK_STREAM; hints.ai_flags = AI_NUMERICHOST;
  if (getaddrinfo(f[1], "0", &hints, &ai) == 0 && (s = socket(ai->ai_family, SOCK_STREAM, 0)) != INVALID_SOCKET && bind(s, ai->ai_addr, (int)ai->ai_addrlen) == 0 && listen(s, 1) == 0) {
    struct sockaddr_storage a;
    int k = sizeof a;
    getsockname(s, (struct sockaddr *)&a, &k);
    taken = ntohs(a.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&a)->sin6_port : ((struct sockaddr_in *)&a)->sin_port);
  }
  if (ai) freeaddrinfo(ai);
  if (taken) {
    char portarg[32];
    PROCESS_INFORMATION p;
    HANDLE out = file_for(path2(work, "reactor-port.out"), 1), e = file_for(path2(work, "reactor-port.err"), 1), in = file_for(L"NUL", 0);
    long code, len;
    snprintf(portarg, sizeof portarg, "--port=%d", taken);
    wcscpy(line, program_line("bin\\ficus.exe", NULL, 0, "reactor"));
    { wchar_t *x = wide(portarg); add_arg(line, x); free(x); }
    if (start(line, work, in, out, e, &p)) {
      char ports[2][16], *at;
      CloseHandle(out); CloseHandle(e); CloseHandle(in);
      code = (long)(int)finish(&p, 120000);
      err = slurp(path2(work, "reactor-port.err"), &len);
      want = slurp(path2(kit, "expected\\reactor-port.err"), &len);
      snprintf(ports[0], 16, "%d", taken); snprintf(ports[1], 16, "%d", taken + 1);
      /* PORT1 first: PORT is a part of it */
      for (n = 1; n >= 0 && want; n--) {
        const char *key = n ? "PORT1" : "PORT";
        while ((at = strstr(want, key)) != NULL) {
          char *b = malloc(strlen(want) + 32);
          sprintf(b, "%.*s%s%s", (int)(at - want), want, ports[n], at + strlen(key));
          free(want); want = b;
        }
      }
      ok = code == expected_code("reactor-port") && err && want && strcmp(err, want) == 0;
      snprintf(text, sizeof text, "reactor: a port in use on %s (%d): exit %ld and the text of Linux", f[1], taken, code);
      say(ok, text, err ? err : "");
    } else say(0, "reactor: a port in use: ficus.exe does not start", "");
  } else {
    snprintf(text, sizeof text, "reactor: a port in use on %s: this computer has no such address (not a fault of ficus)", f[1]);
    say(1, text, "");
  }
  if (s != INVALID_SOCKET) closesocket(s);
  free(err); free(want);
}

static void ctrlc_case(char **f) {
  char portarg[32], *args[1], text[600], *said;
  snprintf(portarg, sizeof portarg, "--port=%d", free_port());
  args[0] = portarg;
  said = wincon("850", "projects\\ctrlc.script", args, 1, "reactor");
  snprintf(text, sizeof text, "reactor: Ctrl+C on its console ends it (wincon says %.*s)", said ? (int)strcspn(said, "\r\n") : 0, said ? said : "");
  say(said && strtoul(said, NULL, 16) == (unsigned long)expected_code(f[1]), text, said ? said : "");
}

#include "windkitfix1.c"

int wmain(void) {
  WSADATA wsa;
  char line[8192];
  FILE *cases;
  int i;
  wchar_t *slash;
  SetConsoleOutputCP(65001);
  GetModuleFileNameW(NULL, kit, MAX_PATH);
  if ((slash = wcsrchr(kit, L'\\')) != NULL) *slash = 0;
  for (i = 1; ; i++) { swprintf(work, MAX_PATH, L"%ls\\work\\%d", kit, i); if (GetFileAttributesW(work) == INVALID_FILE_ATTRIBUTES) break; }
  CreateDirectoryW(path2(kit, "work"), NULL); CreateDirectoryW(work, NULL);
  SetEnvironmentVariableW(L"FICUS_HOME", path2(kit, "home"));
  SetEnvironmentVariableW(L"ELM_HOME", NULL);
  SetEnvironmentVariableW(L"https_proxy", L"http://127.0.0.1:9");
  SetEnvironmentVariableW(L"http_proxy", L"http://127.0.0.1:9");
  WSAStartup(MAKEWORD(2, 2), &wsa);
  results = _wfopen(path2(kit, "results.txt"), L"ab");
  cases = _wfopen(path2(kit, "cases.txt"), L"rb");
  if (results == NULL || cases == NULL) { puts("kit4: no results.txt or cases.txt"); return 2; }
  fprintf(results, "work folder: work\\%d\r\n", i);
  console_mode();
  while (fgets(line, sizeof line, cases)) {
    char *f[64];
    int n = 0;
    char *p = line;
    line[strcspn(line, "\r\n")] = 0;
    if (!*line || *line == '#') continue;
    while (n < 64) { f[n++] = p; p = strchr(p, '|'); if (!p) break; *p++ = 0; }
    if (!strcmp(f[0], "pipe")) pipe_case(f, n);
    else if (!strcmp(f[0], "console")) console_case(f, n);
    else if (!strcmp(f[0], "serve")) serve_case(f, n);
    else if (!strcmp(f[0], "get")) get_case(f);
    else if (!strcmp(f[0], "stop")) stop_case();
    else if (!strcmp(f[0], "port")) port_case(f);
    else if (!strcmp(f[0], "ctrlc")) ctrlc_case(f);
    else if (!strcmp(f[0], "host") && n >= 4) host_case(f);
    else if (!strcmp(f[0], "cache4")) cache4_case(f);
  }
  stop_case();
  fprintf(results, "---- %d passed, %d failed\r\n", passed, failed);
  printf("---- %d passed, %d failed\n", passed, failed);
  fclose(results);
  return failed != 0;
}
