/* t5_win_proc.c (WIN-D): processes, locks and special folders for t5_io.c on Windows. Empty on other systems. */
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <winioctl.h>
#include <shlobj.h>
#include <errno.h>
#include <process.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "t5_win.h"

static int errno_of(DWORD e) {
  switch (e) {
  case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: case ERROR_INVALID_NAME: case ERROR_BAD_NETPATH: return ENOENT;
  case ERROR_ACCESS_DENIED: case ERROR_ELEVATION_REQUIRED: return EACCES;
  case ERROR_BAD_EXE_FORMAT: case ERROR_EXE_MACHINE_TYPE_MISMATCH: return ENOEXEC;
  case ERROR_NOT_ENOUGH_MEMORY: case ERROR_OUTOFMEMORY: case ERROR_COMMITMENT_LIMIT: return ENOMEM;
  case ERROR_FILENAME_EXCED_RANGE: return E2BIG;                /* a command line of more than 32767 characters */
  case ERROR_DIRECTORY: return ENOTDIR;
  case ERROR_SHARING_VIOLATION: case ERROR_LOCK_VIOLATION: return EBUSY;
  case ERROR_INVALID_FUNCTION: case ERROR_NOT_SUPPORTED: return ENOSYS;
  default: return EINVAL;
  }
}

/* without the prefix \\?\ , which only the wide file functions take; in place */
static wchar_t *bare(wchar_t *w) {
  if (wcsncmp(w, L"\\\\?\\UNC\\", 8) == 0) memmove(w + 2, w + 8, (wcslen(w + 8) + 1) * sizeof *w);
  else if (wcsncmp(w, L"\\\\?\\", 4) == 0 && w[5] == L':') memmove(w, w + 4, (wcslen(w + 4) + 1) * sizeof *w);
  return w;
}

static char *text_of(wchar_t *w) { char *s = t5_win_utf8(w); free(w); return s; }


/* ---- the program */

int t5_win_chdir(const char *path) {
  wchar_t *w = t5_win_wide(path, 0);
  int ok, e;
  if (w == NULL) return -1;
  ok = SetCurrentDirectoryW(bare(w)); e = (int)GetLastError();
  free(w);
  if (!ok) errno = errno_of((DWORD)e);
  return ok ? 0 : -1;
}

char *t5_win_cwd(void) {
  DWORD n = GetCurrentDirectoryW(0, NULL);
  wchar_t *w = t5_win_need(malloc(((size_t)n + 1) * sizeof *w));
  if (n == 0 || GetCurrentDirectoryW(n + 1, w) == 0) { free(w); errno = ENOENT; return NULL; }
  return text_of(w);
}

char *t5_win_exe(void) {
  wchar_t *w = t5_win_need(malloc(32768 * sizeof *w));
  DWORD n = GetModuleFileNameW(NULL, w, 32768);
  if (n == 0 || n == 32768) { free(w); errno = ENOENT; return NULL; }
  return text_of(bare(w));
}

int t5_win_setenv(const char *name, const char *value) {
  wchar_t *w = t5_win_utf16(name), *v = t5_win_utf16(value);
  int r = _wputenv_s(w, v);
  free(w); free(v);
  if (r) errno = r;
  return r ? -1 : 0;
}

char *t5_win_home(void) {
  PWSTR p = NULL;
  char *s = NULL;
  if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_RoamingAppData, KF_FLAG_CREATE, NULL, &p))) s = t5_win_utf8(p); else errno = ENOENT;
  CoTaskMemFree(p);
  return s;
}

/* one byte far behind the end: a lock on Windows also keeps others from reading what it covers */
int t5_win_lock(int fd, int exclusive) {
  OVERLAPPED at;
  memset(&at, 0, sizeof at);
  at.OffsetHigh = 0x40000000;
  if (LockFileEx((HANDLE)(intptr_t)fd, exclusive ? LOCKFILE_EXCLUSIVE_LOCK : 0, 0, 1, 0, &at)) return 0;
  errno = errno_of(GetLastError());
  return -1;
}


/* ---- links */

static HANDLE open_path(const char *path, DWORD flags) {
  wchar_t *w = t5_win_wide(path, 0);
  HANDLE h;
  DWORD e;
  if (w == NULL) return INVALID_HANDLE_VALUE;
  h = CreateFileW(w, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | flags, NULL);
  e = GetLastError();
  free(w);
  if (h == INVALID_HANDLE_VALUE) errno = errno_of(e);
  return h;
}

char *t5_win_realpath(const char *path) {
  HANDLE h = open_path(path, 0);
  DWORD n, e;
  wchar_t *w;
  if (h == INVALID_HANDLE_VALUE) return NULL;
  w = t5_win_need(malloc(32768 * sizeof *w));
  n = GetFinalPathNameByHandleW(h, w, 32768, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
  e = GetLastError();
  CloseHandle(h);
  if (n == 0 || n >= 32768) { free(w); errno = errno_of(e); return NULL; }
  return text_of(bare(w));
}

char *t5_win_readlink(const char *path) {
  /* REPARSE_DATA_BUFFER, as 16 bit units: tag (2), length, 0; then the places (in bytes) and lengths of two names; a symbolic
     link has its flags (2) before the names. The first name is the target, with \??\ in front when it is absolute */
  union { ULONG tag; USHORT u[MAXIMUM_REPARSE_DATA_BUFFER_SIZE / 2]; } *b;
  HANDLE h = open_path(path, FILE_FLAG_OPEN_REPARSE_POINT);
  DWORD got;
  int ok;
  wchar_t *w = NULL;
  if (h == INVALID_HANDLE_VALUE) return NULL;
  b = t5_win_need(malloc(sizeof *b));
  ok = DeviceIoControl(h, FSCTL_GET_REPARSE_POINT, NULL, 0, b, sizeof *b, &got, NULL);
  CloseHandle(h);
  if (ok && (b->tag == IO_REPARSE_TAG_SYMLINK || b->tag == IO_REPARSE_TAG_MOUNT_POINT)) {
    size_t from = (b->tag == IO_REPARSE_TAG_SYMLINK ? 10u : 8u) + b->u[4] / 2u, n = b->u[5] / 2u;
    if (n > 4 && memcmp(b->u + from, L"\\??\\", 8) == 0) { from += 4; n -= 4; }
    w = t5_win_need(malloc((n + 1) * sizeof *w));
    memcpy(w, b->u + from, n * sizeof *w);
    w[n] = 0;
  }
  free(b);
  if (w == NULL) { errno = EINVAL; return NULL; }
  return text_of(w);
}


/* ---- processes */

/* the argument so that the C runtime of the program gives it back: in quotes when it needs them, \ doubled before a " */
static wchar_t *quote(wchar_t *to, const wchar_t *a) {
  size_t slashes = 0;
  if (*a && wcspbrk(a, L" \t\n\v\"") == NULL) { while (*a) *to++ = *a++; return to; }
  *to++ = L'"';
  for (;; a++) {
    if (*a == L'\\') { slashes++; *to++ = L'\\'; continue; }
    if (*a == 0 || *a == L'"') { while (slashes) { *to++ = L'\\'; slashes--; } }
    slashes = 0;
    if (*a == 0) break;
    if (*a == L'"') *to++ = L'\\';
    *to++ = *a;
  }
  *to++ = L'"';
  return to;
}

/* 1 for a program, 2 for a batch file, by the extension; 0 for any other (clang-19.1 has none) */
static int program_kind(const char *name) {
  size_t n = strlen(name);
  if (n <= 4) return 0;
  if (_stricmp(name + n - 4, ".exe") == 0 || _stricmp(name + n - 4, ".com") == 0) return 1;
  return _stricmp(name + n - 4, ".bat") == 0 || _stricmp(name + n - 4, ".cmd") == 0 ? 2 : 0;
}

/* Only the absolute folders of PATH, in their order. CreateProcessW and SearchPathW look in the folder of this program and in the
   current one first: a clang.exe in a project would be run. */
char *t5_win_which(const char *name) {
  const wchar_t *w = _wgetenv(L"PATH");
  char *all, *path, *end, *found = NULL;
  const char *more = program_kind(name) ? "" : ".exe";
  if (*name == 0 || strpbrk(name, "/\\:") != NULL) { errno = ENOENT; return NULL; }
  if (w == NULL) { errno = ENOENT; return NULL; }
  all = path = t5_win_utf8(w);
  for (; *path && found == NULL; path = *end ? end + 1 : end) {
    size_t n;
    char *s;
    end = path + strcspn(path, ";");
    n = (size_t)(end - path);
    if (n >= 2 && *path == '"' && end[-1] == '"') { path++; n -= 2; }             /* as cmd.exe takes a folder in quotes */
    if (n < 3 || !((path[1] == ':' && (path[2] == '\\' || path[2] == '/')) || (strchr("\\/", path[0]) && strchr("\\/", path[1])))) continue;
    s = t5_win_need(malloc(n + strlen(name) + 6));
    sprintf(s, "%.*s%s%s%s", (int)n, path, strchr("\\/", path[n - 1]) ? "" : "\\", name, more);
    if (t5_win_access(s, 1) == 0) {
      t5_win_status st;
      if (t5_win_stat(s, &st) == 0 && !S_ISDIR(st.st_mode)) found = s;
    }
    if (found == NULL) free(s);
  }
  free(all);
  if (found == NULL) errno = ENOENT;
  return found;
}

/* cmd.exe runs a .bat and reads its command line in its own way: what it would interpret cannot be passed safely */
static int batch_refuses(char **argv) {
  int i;
  if (program_kind(argv[0]) != 2) return 0;
  for (i = 0; argv[i]; i++) if (strpbrk(argv[i], "\"%!&|<>^\r\n")) return 1;
  return 0;
}

static wchar_t *command_line(char **argv) {
  size_t size = 1;
  int i;
  wchar_t *line, *to;
  for (i = 0; argv[i]; i++) size += 2 * strlen(argv[i]) + 3;
  line = to = t5_win_need(malloc(size * sizeof *line));
  for (i = 0; argv[i]; i++) {
    wchar_t *a = t5_win_utf16(argv[i]), *p;
    if (i == 0) for (p = a; *p; p++) if (*p == L'/') *p = L'\\';
    if (i) *to++ = L' ';
    to = quote(to, a);
    free(a);
  }
  *to = 0;
  return line;
}

/* streams: what the child gets, NULL for none. program: its full path, or NULL when argv[0] is a path */
static int launch_at(const char *program, char **argv, const char *cwd, const HANDLE streams[3], void **process) {
  STARTUPINFOEXW s;
  PROCESS_INFORMATION made;
  HANDLE mine[3] = { NULL, NULL, NULL }, list[3];
  SIZE_T size = 0;
  DWORD e = 0, n = 0;
  int i, ok;
  wchar_t *line, *dir = NULL, *app = NULL;
  if (batch_refuses(argv)) return EINVAL;
  if (cwd) { dir = t5_win_wide(cwd, 0); if (dir == NULL) return errno; bare(dir); }
  for (i = 0; i < 3; i++) {
    HANDLE h = streams[i];
    if (h == NULL || h == INVALID_HANDLE_VALUE) continue;
    if (DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &mine[i], 0, TRUE, DUPLICATE_SAME_ACCESS)) list[n++] = mine[i]; else mine[i] = NULL;
  }
  memset(&s, 0, sizeof s);
  s.StartupInfo.cb = sizeof s;
  s.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
  s.StartupInfo.hStdInput = mine[0]; s.StartupInfo.hStdOutput = mine[1]; s.StartupInfo.hStdError = mine[2];
  InitializeProcThreadAttributeList(NULL, 1, 0, &size);
  s.lpAttributeList = t5_win_need(malloc(size));
  InitializeProcThreadAttributeList(s.lpAttributeList, 1, 0, &size);
  if (n) UpdateProcThreadAttribute(s.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, list, n * sizeof *list, NULL, NULL);
  line = command_line(argv);
  if (program) app = t5_win_utf16(program);
  ok = CreateProcessW(app, line, NULL, NULL, n != 0, EXTENDED_STARTUPINFO_PRESENT, NULL, dir, &s.StartupInfo, &made);
  if (!ok) e = GetLastError();
  DeleteProcThreadAttributeList(s.lpAttributeList);
  free(s.lpAttributeList); free(line); free(dir); free(app);
  for (i = 0; i < 3; i++) if (mine[i]) CloseHandle(mine[i]);
  if (!ok) return errno_of(e);
  CloseHandle(made.hThread);
  *process = made.hProcess;
  return 0;
}

static int launch(char **argv, const char *cwd, const HANDLE streams[3], void **process) {
  char *given = argv[0], *program;
  int e;
  if (strpbrk(given, "/\\") != NULL) return launch_at(NULL, argv, cwd, streams, process);
  program = t5_win_which(given);
  if (program == NULL) return errno;
  if (program_kind(program) == 2) argv[0] = program;               /* cmd.exe would search for the bare name, the current folder first */
  e = launch_at(program, argv, cwd, streams, process);
  argv[0] = given;
  free(program);
  return e;
}

int t5_win_start(char **argv, const char *cwd, const int fds[3], void **process) {
  static const DWORD own[3] = { STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE };
  HANDLE streams[3];
  int i;
  for (i = 0; i < 3; i++)
    streams[i] = fds[i] == -2 ? NULL : fds[i] == -1 ? GetStdHandle(own[i]) : fds[i] == 1 || fds[i] == 2 ? GetStdHandle(own[fds[i]]) : (HANDLE)(intptr_t)fds[i];
  return launch(argv, cwd, streams, process);
}

static volatile ULONGLONG ctlc_ended;

int64_t t5_win_reap(void *process) {
  DWORD code = 1;
  WaitForSingleObject(process, INFINITE);
  GetExitCodeProcess(process, &code);
  CloseHandle(process);
  if (code == 0xC000013Aul) ctlc_ended = GetTickCount64();       /* STATUS_CONTROL_C_EXIT: see t5_win_ctlc_ended */
  return (int32_t)code;
}

void t5_win_kill(void *process) { TerminateProcess(process, 1); }

/* a function and not NULL: that setting would be inherited by the child, which is the one to end */
static BOOL WINAPI swallow(DWORD event) { return event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT; }
void t5_win_ctlc(int ignore) { SetConsoleCtrlHandler(swallow, ignore != 0); }
/* WIN-FIX1: when the last child that Ctrl+C ended was reaped (GetTickCount64; 0: none yet). The Ctrl+C that ended it can reach this
   program later than that: conhost sends it to the programs of the console one after the other (t5_repl_winctl.h) */
unsigned long long t5_win_ctlc_ended(void) { return ctlc_ended; }

typedef struct { HANDLE from; char *p; size_t n, room; } capture;

static unsigned __stdcall collect(void *arg) {
  capture *c = arg;
  size_t i, k;
  DWORD got;
  for (;;) {
    if (c->room - c->n < 65536) { c->room = 2 * c->room + 65536; c->p = t5_win_need(realloc(c->p, c->room)); }
    if (!ReadFile(c->from, c->p + c->n, 65536, &got, NULL) || got == 0) break;
    c->n += got;
  }
  for (i = k = 0; i < c->n; i++) if (c->p[i] != '\r' || i + 1 == c->n || c->p[i + 1] != '\n') c->p[k++] = c->p[i];
  c->n = k;
  return 0;
}

int t5_win_run(char **argv, const char *text, size_t n, char *out[2], size_t size[2], int64_t *code) {
  HANDLE ends[3][2], streams[3], readers[2];
  capture c[2];
  void *process;
  int i, e;
  for (i = 0; i < 3; i++)
    if (!CreatePipe(&ends[i][0], &ends[i][1], NULL, 0)) { e = errno_of(GetLastError()); while (i-- > 0) { CloseHandle(ends[i][0]); CloseHandle(ends[i][1]); } return e; }
  streams[0] = ends[0][0]; streams[1] = ends[1][1]; streams[2] = ends[2][1];
  e = launch(argv, NULL, streams, &process);
  for (i = 0; i < 3; i++) CloseHandle(streams[i]);
  if (e) { CloseHandle(ends[0][1]); CloseHandle(ends[1][0]); CloseHandle(ends[2][0]); return e; }
  memset(c, 0, sizeof c);
  for (i = 0; i < 2; i++) {
    c[i].from = ends[i + 1][0];
    readers[i] = (HANDLE)_beginthreadex(NULL, 0, collect, &c[i], 0, NULL);
    t5_win_need(readers[i]);
  }
  while (n) {                                                    /* a child that does not read its input is no failure */
    DWORD put;
    if (!WriteFile(ends[0][1], text, n > 65536 ? 65536 : (DWORD)n, &put, NULL)) break;
    text += put; n -= put;
  }
  CloseHandle(ends[0][1]);
  WaitForMultipleObjects(2, readers, TRUE, INFINITE);
  for (i = 0; i < 2; i++) { CloseHandle(readers[i]); CloseHandle(c[i].from); out[i] = c[i].p; size[i] = c[i].n; }
  *code = t5_win_reap(process);
  return 0;
}
#endif
