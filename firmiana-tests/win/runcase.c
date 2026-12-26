/* runcase.exe NAME -- WIN-B: runs one case of the Windows kit that needs a stdin, variables or a time limit (loopcases.py), from
 * cases\NAME.txt, one `key value` per line:
 *   exe FILE            env NAME=VALUE         timeout SECONDS (default 60; the exit code is then 259)
 *   stdin null | closed | file | pipe | hold   (file: cases\NAME.in is the handle; pipe: its bytes are written to a pipe, which is then
 *                       closed; hold: the pipe stays open until the program ends; filled: the pipe is written and closed before the start)
 *   chunk N, delay MS, pre MS                  (pipe, hold: pieces of N bytes, MS apart, the first after MS)
 *   sort                (the lines of the output are sorted: programs whose threads decide the order)
 * WIN-C: the lines of runfs.h (files, rights, links, a reader that goes away, what a case needs); runcase.exe --zone is zonecheck.h.
 * stdout and stderr go to out\NAME.out; the exit code is the program's. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *load(const char *p, size_t *n) {
  FILE *f = fopen(p, "rb");
  char *b;
  long k;
  if (f == NULL) return NULL;
  fseek(f, 0, SEEK_END); k = ftell(f); rewind(f);
  b = (char *)malloc((size_t)k + 2);
  *n = fread(b, 1, (size_t)k, f);
  fclose(f);
  return b;
}
static int by_line(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }
static void sort_file(const char *p) {
  size_t n, k = 0, i;
  char *b = load(p, &n), **l, *q;
  FILE *f;
  if (b == NULL) return;
  if (n > 0 && b[n - 1] != '\n') b[n++] = '\n';
  b[n] = 0;
  l = (char **)malloc((n + 1) * sizeof *l);
  for (q = b; *q != 0;) { char *e = strchr(q, '\n'); *e = 0; l[k++] = q; q = e + 1; }
  qsort(l, k, sizeof *l, by_line);
  f = fopen(p, "wb");
  for (i = 0; i < k; i++) fprintf(f, "%s\n", l[i]);
  fclose(f);
}

#include "runfs.h"
#include "zonecheck.h"

static HANDLE wr;
static char *data;
static size_t ndata, chunk;
static DWORD delay, pre;
static int hold;
static DWORD WINAPI feed(void *a) {
  size_t at = 0;
  DWORD k;
  (void)a;
  Sleep(pre);
  while (at < ndata) {
    size_t c = chunk != 0 && chunk < ndata - at ? chunk : ndata - at;
    if (at != 0 && delay != 0) Sleep(delay);
    if (!WriteFile(wr, data + at, (DWORD)c, &k, NULL)) break;
    at += k;
  }
  if (!hold) CloseHandle(wr);
  return 0;
}

int main(int argc, char **argv) {
  static char line[65536];
  char path[300], out[300], exe[300] = "", mode[16] = "null", full[MAX_PATH + 40];
  wchar_t cmd[700];
  DWORD timeout = 60, code = 0;
  int sort = 0;
  FILE *f;
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  STARTUPINFOW si;
  PROCESS_INFORMATION pi;
  HANDLE in = NULL, o, t = NULL, job, rd_thread = NULL;
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION lim;
  if (argc != 2) return 2;
  snprintf(fx_name, sizeof fx_name, "%s", argv[1]);
  snprintf(out, sizeof out, "out\\%s.skip", argv[1]);
  remove(out);
  if (strcmp(argv[1], "win-zone-local") == 0) return zone_check();
  snprintf(path, sizeof path, "cases\\%s.txt", argv[1]);
  if ((f = fopen(path, "r")) == NULL) { fprintf(stderr, "no %s\n", path); return 2; }
  while (fgets(line, sizeof line, f) != NULL) {
    char *v;
    line[strcspn(line, "\r\n")] = 0;
    v = strchr(line, ' ');
    if (v != NULL) *v++ = 0; else v = line + strlen(line);
    if (strcmp(line, "exe") == 0) snprintf(exe, sizeof exe, "%s", v);
    else if (strcmp(line, "env") == 0) { char *e = strchr(v, '='); *e = 0; SetEnvironmentVariableA(v, e + 1); }
    else if (strcmp(line, "timeout") == 0) timeout = (DWORD)atoi(v);
    else if (strcmp(line, "stdin") == 0) snprintf(mode, sizeof mode, "%s", v);
    else if (strcmp(line, "chunk") == 0) chunk = (size_t)atoi(v);
    else if (strcmp(line, "delay") == 0) delay = (DWORD)atoi(v);
    else if (strcmp(line, "pre") == 0) pre = (DWORD)atoi(v);
    else if (strcmp(line, "sort") == 0) sort = 1;
    else if (strcmp(line, "reader") == 0) { rd_err = strncmp(v, "err", 3) == 0; rd_max = (DWORD)atoi(v + 4); rd_file = INVALID_HANDLE_VALUE; }
    else if (!fx_line(line, v)) { fprintf(stderr, "%s: what is `%s`?\n", path, line); return 2; }
  }
  fclose(f);
  snprintf(path, sizeof path, "cases\\%s.in", argv[1]);
  snprintf(out, sizeof out, "out\\%s.out", argv[1]);
  GetFullPathNameA(exe, MAX_PATH, full, NULL);
  swprintf(cmd, 700, L"\"%hs\"", full);
  o = CreateFileA(out, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, 0, NULL);
  if (o == INVALID_HANDLE_VALUE) return 2;
  if (strcmp(mode, "null") == 0) in = CreateFileA("NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
  else if (strcmp(mode, "file") == 0) in = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, &sa, OPEN_EXISTING, 0, NULL);
  else if (strcmp(mode, "closed") != 0) {
    data = load(path, &ndata);
    if (data == NULL || !CreatePipe(&in, &wr, &sa, 0)) return 2;
    SetHandleInformation(wr, HANDLE_FLAG_INHERIT, 0);
    hold = strcmp(mode, "hold") == 0;
    if (strcmp(mode, "filled") == 0) { pre = 0; delay = 0; feed(NULL); wr = NULL; }
  }
  memset(&si, 0, sizeof si);
  si.cb = sizeof si;
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = in; si.hStdOutput = o; si.hStdError = o;
  if (rd_file != NULL) {
    HANDLE pw;
    rd_file = o;
    if (!CreatePipe(&rd_pipe, &pw, &sa, 4096)) return 2;
    SetHandleInformation(rd_pipe, HANDLE_FLAG_INHERIT, 0);
    if (rd_err) si.hStdError = pw; else si.hStdOutput = pw;
    o = pw;
  }
  job = CreateJobObjectA(NULL, NULL);       /* the memory cap, as under systemd-run */
  memset(&lim, 0, sizeof lim);
  lim.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  lim.ProcessMemoryLimit = (SIZE_T)4 << 30;
  SetInformationJobObject(job, JobObjectExtendedLimitInformation, &lim, sizeof lim);
  if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, fx_cwd(), &si, &pi)) { fprintf(stderr, "cannot start %s: %lu\n", exe, GetLastError()); return 2; }
  AssignProcessToJobObject(job, pi.hProcess);
  ResumeThread(pi.hThread);
  CloseHandle(o);
  if (rd_file != NULL) rd_thread = CreateThread(NULL, 0, rd_run, NULL, 0, NULL);
  if (in != NULL) CloseHandle(in);
  if (wr != NULL) t = CreateThread(NULL, 0, feed, NULL, 0, NULL);
  if (WaitForSingleObject(pi.hProcess, timeout * 1000) == WAIT_TIMEOUT) { TerminateProcess(pi.hProcess, 259); WaitForSingleObject(pi.hProcess, 5000); }
  GetExitCodeProcess(pi.hProcess, &code);
  if (t != NULL) WaitForSingleObject(t, 5000);
  if (rd_thread != NULL) { WaitForSingleObject(rd_thread, 5000); CloseHandle(rd_file); }
  fx_after(out);
  if (sort) sort_file(out);
  return (int)code;
}
