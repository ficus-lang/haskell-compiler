/* t5_playground.c (PG-3, docs/notes/PG-3.md): what `fmn playground` asks of the system in the self-hosted compiler, below
   kernel/Terminal/Playground/Host.fmn (the twin of terminal/src/Playground/Host.hs):
     t5_pg_start   a compiling child with its output and errors in two files; not waited for (PG-3b: the server answers others
                   meanwhile): its number (the pid; on Windows the process handle)
     t5_pg_poll    has it ended: -2000 while it runs, else its exit code (and it is waited for)
     t5_pg_kill    kill it and wait for it
     t5_pg_limit   in that child: at most so many MB of data (Linux RLIMIT_DATA; Windows a job with a process memory limit),
                   on Linux it ends with its parent (PG-3b), and the tests' hooks FIRMIANA_PLAYGROUND_CHILD_WAIT=1 (wait to be
                   killed) and =alloc (use up the memory)
     t5_pg_token   16 random bytes as 32 hex digits
     t5_pg_open    the URL in the desktop's browser, not waited for
     t5_pg_link    is the path a symbolic link (or, on Windows, a reparse point)
   Failures are the texts of t5_io.c's fail_with. */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _GNU_SOURCE
#endif
#ifdef _WIN32
#define _CRT_RAND_S
#include <windows.h>
#include <shellapi.h>
#include <fcntl.h>
#include "t5_win.h"
#else
#include <fcntl.h>
#include <signal.h>
#include <sys/resource.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#endif
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fmn_ffi.h"

#define RUNNING (-2000)

static char *copy(const char *p, size_t n) {
  char *s = malloc(n + 1);
  if (s == NULL) fmn_ffi_crash("playground: out of memory");
  memcpy(s, p, n); s[n] = 0;
  return s;
}

static int fail(fmn_str *err, const char *location, const char *why, const char *path, size_t n) {
  /* as fail_with in t5_io.c: the kind letter, location NUL, description NUL, then P and the path, or N */
  size_t a = strlen(location) + 1, b = strlen(why) + 1, m = 1 + a + b + 1 + (path ? n : 0);
  char *t = malloc(m), *q = t;
  if (t == NULL) fmn_ffi_crash("playground: out of memory");
  *q++ = 'M'; memcpy(q, location, a); q += a; memcpy(q, why, b); q += b;
  *q++ = path ? 'P' : 'N';
  if (path) memcpy(q, path, n);
  *err = fmn_ffi_string(t, m);
  free(t);
  return 1;
}

/* the arguments: NUL after each */
static char **split(const char *exe, size_t e, const char *args, size_t m) {
  size_t count = 2, i, k = 1;
  char **argv;
  for (i = 0; i < m; i++) count += args[i] == 0;
  argv = calloc(count + 1, sizeof *argv);
  if (argv == NULL) fmn_ffi_crash("playground: out of memory");
  argv[0] = copy(exe, e);
  for (i = 0; i < m; ) {
    size_t j = i;
    while (j < m && args[j] != 0) j++;
    argv[k++] = copy(args + i, j - i);
    i = j + 1;
  }
  argv[k] = NULL;
  return argv;
}

static void unsplit(char **argv) {
  size_t i;
  for (i = 0; argv[i]; i++) free(argv[i]);
  free(argv);
}


#ifdef _WIN32

int t5_pg_start(const char *exe, size_t e, const char *args, size_t m, const char *cwd, size_t c, const char *out, size_t o,
                const char *er, size_t r, int64_t *ok, fmn_str *err) {
  char **argv = split(exe, e, args, m), *dir = copy(cwd, c), *op = copy(out, o), *ep = copy(er, r);
  int fds[3] = { -2, -1, -1 }, failed;
  void *process = NULL;
  fds[1] = t5_win_open(op, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  fds[2] = t5_win_open(ep, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  failed = fds[1] == -1 || fds[2] == -1 || t5_win_start(argv, dir, fds, &process) != 0;
  if (fds[1] != -1) t5_win_close(fds[1]);
  if (fds[2] != -1) t5_win_close(fds[2]);
  unsplit(argv); free(dir); free(op); free(ep);
  if (failed) return fail(err, "playground: CreateProcess", strerror(errno), exe, e);
  *ok = (int64_t)(intptr_t)process;
  return 0;
}

int t5_pg_poll(int64_t child, int64_t *ok) {
  HANDLE process = (HANDLE)(intptr_t)child;
  *ok = WaitForSingleObject(process, 0) == WAIT_TIMEOUT ? RUNNING : t5_win_reap(process);
  return 0;
}

int t5_pg_kill(int64_t child) {
  HANDLE process = (HANDLE)(intptr_t)child;
  TerminateProcess(process, 1);
  t5_win_reap(process);
  return 0;
}

int t5_pg_limit(int64_t mb) {
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION info;
  HANDLE job = CreateJobObjectW(NULL, NULL);
  const char *hook = getenv("FIRMIANA_PLAYGROUND_CHILD_WAIT");
  memset(&info, 0, sizeof info);
  info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY;
  info.ProcessMemoryLimit = (SIZE_T)mb * 1024 * 1024;
  if (job != NULL) {
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, sizeof info);
    AssignProcessToJobObject(job, GetCurrentProcess());       /* Windows 8 and later: also inside another job */
  }
  if (hook && strcmp(hook, "1") == 0) for (;;) Sleep(1000);
  if (hook && strcmp(hook, "alloc") == 0)
    for (;;) { char *p = malloc(64 << 20); if (p == NULL) exit(3); memset(p, 1, 64 << 20); }
  return 0;
}

int t5_pg_token(fmn_str *ok) {
  char hex[33];
  int i;
  for (i = 0; i < 4; i++) {
    unsigned int v = 0;
    if (rand_s(&v) != 0) fmn_ffi_crash("playground: no random numbers");
    snprintf(hex + 8 * i, 9, "%08x", v);
  }
  *ok = fmn_ffi_string(hex, 32);
  return 0;
}

int t5_pg_open(const char *p, size_t n, int64_t *ok) {
  char *url = copy(p, n);
  wchar_t *w = t5_win_utf16(url);
  free(url);
  *ok = w != NULL && (INT_PTR)ShellExecuteW(NULL, L"open", w, NULL, NULL, SW_SHOWNORMAL) > 32;
  free(w);
  return 0;
}

int t5_pg_link(const char *p, size_t n, int64_t *ok) {
  char *path = copy(p, n);
  t5_win_status st;
  *ok = t5_win_lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK;
  free(path);
  return 0;
}

#else


int t5_pg_start(const char *exe, size_t e, const char *args, size_t m, const char *cwd, size_t c, const char *out, size_t o,
                const char *er, size_t r, int64_t *ok, fmn_str *err) {
  char **argv = split(exe, e, args, m), *dir = copy(cwd, c), *op = copy(out, o), *ep = copy(er, r);
  int fo = open(op, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644), fe = open(ep, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644), why;
  pid_t pid = -1;
  free(op); free(ep);
  if (fo != -1 && fe != -1) pid = fork();
  why = errno;
  if (pid == 0) {
    int nul = open("/dev/null", O_RDONLY);
    if (nul == -1 || dup2(nul, 0) == -1 || dup2(fo, 1) == -1 || dup2(fe, 2) == -1 || chdir(dir) != 0) _exit(127);
    execv(argv[0], argv);
    _exit(127);
  }
  if (fo != -1) close(fo);
  if (fe != -1) close(fe);
  unsplit(argv); free(dir);
  if (pid == -1) return fail(err, "playground: fork", strerror(why), exe, e);
  *ok = (int64_t)pid;
  return 0;
}

static int64_t code_of(int status) { return WIFSIGNALED(status) ? -(int64_t)WTERMSIG(status) : WEXITSTATUS(status); }

int t5_pg_poll(int64_t child, int64_t *ok) {
  int status = 0;
  pid_t got;
  do got = waitpid((pid_t)child, &status, WNOHANG); while (got == -1 && errno == EINTR);
  *ok = got == 0 ? RUNNING : got == (pid_t)child ? code_of(status) : -1;
  return 0;
}

/* only a child that was not waited for yet (t5_pg_poll answered RUNNING): its pid is still its own */
int t5_pg_kill(int64_t child) {
  int status = 0;
  kill((pid_t)child, SIGKILL);
  while (waitpid((pid_t)child, &status, 0) == -1 && errno == EINTR) { }
  return 0;
}

int t5_pg_limit(int64_t mb) {
  struct rlimit limit;
  const char *hook = getenv("FIRMIANA_PLAYGROUND_CHILD_WAIT");
  limit.rlim_cur = limit.rlim_max = (rlim_t)mb * 1024 * 1024;
  setrlimit(RLIMIT_DATA, &limit);
#ifdef __linux__
  {                                    /* the child goes when the playground goes; its parent has one thread, so this is that parent */
    pid_t parent = getppid();
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    if (getppid() != parent) _exit(9);
  }
#endif
  if (hook && strcmp(hook, "1") == 0) for (;;) sleep(1);
  if (hook && strcmp(hook, "alloc") == 0)
    for (;;) { char *p = malloc(64 << 20); if (p == NULL) exit(3); memset(p, 1, 64 << 20); }
  return 0;
}

int t5_pg_token(fmn_str *ok) {
  unsigned char bytes[16];
  char hex[33];
  size_t got = 0;
  int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC), i;
  while (fd != -1 && got < sizeof bytes) {
    ssize_t r = read(fd, bytes + got, sizeof bytes - got);
    if (r <= 0 && errno != EINTR) break;
    if (r > 0) got += (size_t)r;
  }
  if (fd != -1) close(fd);
  if (got < sizeof bytes) fmn_ffi_crash("playground: /dev/urandom cannot be read");
  for (i = 0; i < 16; i++) snprintf(hex + 2 * i, 3, "%02x", bytes[i]);
  *ok = fmn_ffi_string(hex, 32);
  return 0;
}

/* xdg-open (macOS: open) in a grandchild of its own session, so that nothing waits for it and no zombie stays */
int t5_pg_open(const char *p, size_t n, int64_t *ok) {
#ifdef __APPLE__
  const char *opener = "open";
#else
  const char *opener = "xdg-open";
#endif
  char *url = copy(p, n);
  int status = 0;
  pid_t pid = fork();
  if (pid == 0) {
    int nul = open("/dev/null", O_RDWR);
    if (fork() != 0) _exit(0);
    setsid();
    if (nul != -1) { dup2(nul, 0); dup2(nul, 1); dup2(nul, 2); }
    execlp(opener, opener, url, (char *)NULL);
    _exit(127);
  }
  free(url);
  if (pid == -1) { *ok = 0; return 0; }
  while (waitpid(pid, &status, 0) == -1 && errno == EINTR) { }
  *ok = 1;
  return 0;
}

int t5_pg_link(const char *p, size_t n, int64_t *ok) {
  char *path = copy(p, n);
  struct stat st;
  *ok = lstat(path, &st) == 0 && S_ISLNK(st.st_mode);
  free(path);
  return 0;
}

#endif
