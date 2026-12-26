/* t5_io.c: the system part of Kernel.IO (T5-K2): the C side of its `extern task`s. Everything that the compiler asks the operating
   system for, beyond what the core modules Console and Cli do, is in this one file.

   An action that fails sets *err to one text, which Kernel.IO takes apart (`exception`):

     kind letter ('A' + the place in T5.IO.IOErrorType)   location NUL description NUL path
     path: 'N' when the failure has none, otherwise 'P' and the path

   Kinds, locations and descriptions are those of GHC 9.10.3 with directory 1.3.8.5, process 1.6.26.1 and filelock 0.1.1.9, measured:
   check/io and check/file compare them with Haskell's.

   Windows (WIN-D, docs/notes/WIN-D.md): t5_win.h with t5_win_fs.c (files) and t5_win_proc.c (processes, locks, folders). Different
   there: permissions are only "read only or not"; text files are read and written as they are, where Haskell turns "\r\n" into "\n" and
   back; the functions of T5.FilePath are those of firmiana-tools/t5/windows.
   Different on macOS: st_mtimespec, _NSGetExecutablePath; otherwise the same. Not run on macOS yet. */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _GNU_SOURCE
#endif
#include "fmn_ffi.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#ifdef _WIN32
#include <process.h>
#include "t5_win.h"
#else
#include <dirent.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
extern char **environ;
#endif


/* ---- failures */

enum kind { ALREADY_EXISTS, NO_SUCH_THING, RESOURCE_BUSY, RESOURCE_EXHAUSTED, END_OF_FILE, ILLEGAL_OPERATION, PERMISSION_DENIED,
  USER_ERROR, INVALID_ARGUMENT, INAPPROPRIATE_TYPE, UNSATISFIED_CONSTRAINTS, INTERRUPTED, OTHER_ERROR, HARDWARE_FAULT,
  RESOURCE_VANISHED, TIME_EXPIRED, UNSUPPORTED_OPERATION };

/* GHC.Internal.Foreign.C.Error.errnoToIOError */
static enum kind kind_of(int e) {
  switch (e) {
  case EEXIST: return ALREADY_EXISTS;
  case ENOENT: case ECHILD: case ENXIO: case ESRCH: return NO_SUCH_THING;
  case EBUSY: case EDEADLK: case EADDRINUSE: return RESOURCE_BUSY;
#ifdef ETXTBSY
  case ETXTBSY: return RESOURCE_BUSY;
#endif
  case E2BIG: case EAGAIN: case EMFILE: case EMLINK: case ENFILE: case ENOLCK: case ENOMEM: case ENOSPC: return RESOURCE_EXHAUSTED;
  case ENOTTY: return ILLEGAL_OPERATION;
  case EACCES: case EPERM: case EROFS: case EFBIG: return PERMISSION_DENIED;
#ifdef EDQUOT
  case EDQUOT: return PERMISSION_DENIED;
#endif
  case EBADF: case EINVAL: case EDOM: case ELOOP: case ENAMETOOLONG: case ENOEXEC: case EILSEQ: return INVALID_ARGUMENT;
  case EISDIR: case ENOTDIR: return INAPPROPRIATE_TYPE;
  case ENOTEMPTY: return UNSATISFIED_CONSTRAINTS;
  case EINTR: return INTERRUPTED;
  case EIO: return HARDWARE_FAULT;
  case EPIPE: return RESOURCE_VANISHED;
  case ETIMEDOUT: return TIME_EXPIRED;
  case ENODEV: case ENOSYS: case ERANGE: case ESPIPE: case EXDEV: return UNSUPPORTED_OPERATION;
  default: return OTHER_ERROR;
  }
}

static void *need(void *p) {
  if (p == NULL) fmn_ffi_crash("Kernel.IO: out of memory");
  return p;
}

/* path NULL: the failure has none */
static int fail_with(fmn_str *err, enum kind kind, const char *location, const char *why, const char *path, size_t n) {
  size_t l = strlen(location), w = strlen(why), size = 1 + l + 1 + w + 1 + 1 + (path ? n : 0);
  char *s = need(malloc(size)), *q = s;
  *q++ = (char)('A' + kind);
  memcpy(q, location, l + 1); q += l + 1;
  memcpy(q, why, w + 1); q += w + 1;
  *q++ = path ? 'P' : 'N';
  if (path && n) memcpy(q, path, n);
  *err = fmn_ffi_string(s, size);
  free(s);
  return 1;
}

static int fail_errno(fmn_str *err, int e, const char *location, const char *path, size_t n) {
  return fail_with(err, kind_of(e), location, strerror(e), path, n);
}


/* ---- paths and small things */

/* A path as C wants it; NULL when it has a NUL. The caller frees it. */
static char *c_path(const char *p, size_t n) {
  char *s;
  if (n && memchr(p, 0, n)) return NULL;
  s = need(malloc(n + 1));
  if (n) memcpy(s, p, n);
  s[n] = 0;
  return s;
}

static int fail_nul(fmn_str *err, const char *p, size_t n) {
  return fail_with(err, INVALID_ARGUMENT, "checkForInteriorNuls", "POSIX filepaths must not contain internal NUL octets.", p, n);
}

#define PATH(s) char *s = c_path(p, n); if (s == NULL) return fail_nul(err, p, n)

/* the end of an action on a path that returned r, with errno */
static int finish(int r, char *s, const char *location, const char *p, size_t n, fmn_str *err) {
  int e = errno;
  free(s);
  return r == 0 ? 0 : fail_errno(err, e, location, p, n);
}

typedef struct { char *p; size_t n, room; } buffer;

static void grow(buffer *b, size_t more) {
  if (b->room - b->n >= more) return;
  b->room = b->room * 2 > b->n + more ? b->room * 2 : b->n + more;
  b->p = need(realloc(b->p, b->room));
}

static void add(buffer *b, const char *p, size_t n) {
  grow(b, n);
  if (n) memcpy(b->p + b->n, p, n);
  b->n += n;
}

static fmn_str to_string(buffer *b) {
  fmn_str s = fmn_ffi_string(b->n ? b->p : "", b->n);
  free(b->p);
  return s;
}

/* the first byte of the first sequence that is not UTF-8, or -1 */
static int not_utf8(const unsigned char *p, size_t n) {
  size_t i = 0, k, j;
  while (i < n) {
    unsigned char c = p[i];
    if (c < 0x80) { i++; continue; }
    k = c >= 0xC2 && c <= 0xDF ? 2 : c >= 0xE0 && c <= 0xEF ? 3 : c >= 0xF0 && c <= 0xF4 ? 4 : 0;
    if (k == 0 || i + k > n) return c;
    for (j = 1; j < k; j++) if ((p[i + j] & 0xC0) != 0x80) return c;
    if ((c == 0xE0 && p[i + 1] < 0xA0) || (c == 0xED && p[i + 1] > 0x9F) || (c == 0xF0 && p[i + 1] < 0x90) || (c == 0xF4 && p[i + 1] > 0x8F)) return c;
    i += k;
  }
  return -1;
}

static int fail_utf8(fmn_str *err, int byte, const char *path, size_t n) {
  char why[64];
  snprintf(why, sizeof why, "cannot decode byte sequence starting from %d", byte);
  return fail_with(err, INVALID_ARGUMENT, "hGetContents", why, path, n);
}


/* ---- the system calls that differ */

#ifdef _WIN32

typedef t5_win_status status;
#define sys_open t5_win_open
#define sys_close t5_win_close
#define sys_read t5_win_read
#define sys_write t5_win_write
#define sys_fstat t5_win_fstat
#define sys_stat t5_win_stat
#define sys_lstat t5_win_lstat
#define sys_mkdir t5_win_mkdir
#define sys_rmdir t5_win_rmdir
#define sys_unlink t5_win_unlink
#define sys_chdir t5_win_chdir
#define sys_chmod t5_win_chmod
#define sys_access t5_win_access
#define sys_rename t5_win_rename
#define sys_setenv t5_win_setenv
/* a text of t5_win.h into the buffer */
static int take(buffer *b, char *s) {
  if (s == NULL) return -1;
  add(b, s, strlen(s));
  free(s);
  return 0;
}
static int sys_cwd(buffer *b) { return take(b, t5_win_cwd()); }
static int sys_exe(buffer *b) { return take(b, t5_win_exe()); }
static void add_name(void *b, const char *name, size_t n) { add(b, name, n); }
static int sys_names(const char *s, buffer *b) { return t5_win_names(s, add_name, b); }
static int64_t sys_modified(const status *st) { return st->modified; }
#define sys_lock t5_win_lock
#define LOCK_FLAGS (O_RDWR | O_CREAT)      /* Wine: a shared lock needs the right to read */
#define sys_realpath t5_win_realpath
static int sys_readlink(const char *s, buffer *b) { return take(b, t5_win_readlink(s)); }
static int sys_home(buffer *b) { return take(b, t5_win_home()); }
#define O_NOCTTY 0
#define getpid _getpid

#else

typedef struct stat status;
#define sys_close close
#define sys_read read
#define sys_write write
#define sys_fstat fstat
static int sys_open(const char *s, int flags, int mode) { return open(s, flags | O_CLOEXEC, mode); }
static int sys_stat(const char *s, status *st) { return stat(s, st); }
static int sys_lstat(const char *s, status *st) { return lstat(s, st); }
static int sys_mkdir(const char *s) { return mkdir(s, 0777); }
static int sys_rmdir(const char *s) { return rmdir(s); }
static int sys_unlink(const char *s) { return unlink(s); }
static int sys_chdir(const char *s) { return chdir(s); }
static int sys_chmod(const char *s, int mode) { return chmod(s, (mode_t)mode); }
static int sys_access(const char *s, int mode) { return access(s, mode); }
static int sys_rename(const char *s, const char *to) { return rename(s, to); }
static int sys_cwd(buffer *b) {
  for (;;) {
    grow(b, b->room ? b->room + 1 : 1024);
    if (getcwd(b->p, b->room) != NULL) { b->n = strlen(b->p); return 0; }
    if (errno != ERANGE) return -1;
  }
}
static int sys_names(const char *s, buffer *b) {
  DIR *d = opendir(s);
  struct dirent *x;
  int e;
  if (d == NULL) return -1;
  while (errno = 0, (x = readdir(d)) != NULL) add(b, x->d_name, strlen(x->d_name) + 1);
  e = errno;
  closedir(d);
  errno = e;
  return e ? -1 : 0;
}
static int64_t sys_modified(const status *st) {
#ifdef __APPLE__
  return (int64_t)st->st_mtimespec.tv_sec * 1000000000 + st->st_mtimespec.tv_nsec;
#else
  return (int64_t)st->st_mtim.tv_sec * 1000000000 + st->st_mtim.tv_nsec;
#endif
}
#define LOCK_FLAGS (O_WRONLY | O_CREAT)
static int sys_lock(int fd, int exclusive) { return flock(fd, exclusive ? LOCK_EX : LOCK_SH); }
static char *sys_realpath(const char *s) { return realpath(s, NULL); }
static int sys_readlink(const char *s, buffer *b) {
  for (;;) {
    ssize_t got;
    grow(b, b->room ? b->room + 1 : 256);
    got = readlink(s, b->p, b->room);
    if (got < 0) return -1;
    if ((size_t)got < b->room) { b->n = (size_t)got; return 0; }
  }
}
static int sys_home(buffer *b) {
  struct passwd *u = getpwuid(geteuid());
  if (u == NULL || u->pw_dir == NULL) return -1;
  add(b, u->pw_dir, strlen(u->pw_dir));
  return 0;
}
static int sys_setenv(const char *name, const char *value) { return *value ? setenv(name, value, 1) : unsetenv(name); }
static int sys_exe(buffer *b) {
#ifdef __APPLE__
  uint32_t size = 0;
  char *raw, *real;
  _NSGetExecutablePath(NULL, &size);
  raw = need(malloc(size));
  _NSGetExecutablePath(raw, &size);
  real = realpath(raw, NULL);
  free(raw);
  if (real == NULL) return -1;
  add(b, real, strlen(real));
  free(real);
  return 0;
#else
  ssize_t got;
  for (;;) {
    grow(b, b->room ? b->room + 1 : 1024);
    got = readlink("/proc/self/exe", b->p, b->room);
    if (got < 0) return -1;
    if ((size_t)got < b->room) { b->n = (size_t)got; return 0; }
  }
#endif
}

#endif


/* ---- files; `where` is the Haskell function that opens the file */

static const char *opener(int64_t where) {
  return where == 0 ? "withBinaryFile" : where == 1 ? "openFile" : "withFile";
}

static int fail_nul_open(fmn_str *err, int64_t where, const char *p, size_t n) {
  return fail_with(err, INVALID_ARGUMENT, opener(where), "FilePaths must not contain internal NUL code units.", p, n);
}

static int write_all(int fd, const char *p, size_t n) {
  while (n) {
    ssize_t w = sys_write(fd, p, n > 1u << 30 ? 1u << 30 : n);
    if (w < 0) { if (errno == EINTR) continue; return -1; }
    p += w; n -= (size_t)w;
  }
  return 0;
}

static int read_all(int fd, buffer *b) {
  for (;;) {
    ssize_t r;
    grow(b, 1);
    r = sys_read(fd, b->p + b->n, b->room - b->n > 1u << 30 ? 1u << 30 : b->room - b->n);
    if (r < 0) { if (errno == EINTR) continue; return -1; }
    if (r == 0) return 0;
    b->n += (size_t)r;
  }
}

static int slurp(int64_t where, const char *p, size_t n, buffer *b, fmn_str *err) {
  char *s = c_path(p, n);
  status st;
  int fd, e;
  if (s == NULL) return fail_nul_open(err, where, p, n);
  fd = sys_open(s, O_RDONLY | O_NOCTTY, 0);
  e = errno;
  free(s);
  if (fd < 0) return fail_errno(err, e, opener(where), p, n);
  if (sys_fstat(fd, &st) == 0) {
    if ((st.st_mode & S_IFMT) == S_IFDIR) { sys_close(fd); return fail_with(err, INAPPROPRIATE_TYPE, opener(where), "is a directory", p, n); }
    /* one byte more, so that the read that finds the end needs no more room */
    if ((st.st_mode & S_IFMT) == S_IFREG && st.st_size > 0) grow(b, (size_t)st.st_size + 1);
  }
  grow(b, 4096);
  if (read_all(fd, b) != 0) { e = errno; sys_close(fd); free(b->p); return fail_errno(err, e, "hGetBuf", p, n); }
  sys_close(fd);
  return 0;
}

int t5_io_read(int64_t where, const char *p, size_t n, fmn_ffi_bytes_t *ok, fmn_str *err) {
  buffer b = {0};
  if (slurp(where, p, n, &b, err)) return 1;
  *ok = fmn_ffi_bytes((const uint8_t *)b.p, b.n);
  free(b.p);
  return 0;
}

/* A Vector cannot cross in an extern task (the Task.map rule of docs/FFI-DESIGN.md), Bytes can: these two are pure, and copy. */
fmn_ffi_vec t5_io_to_vector(const uint8_t *data, size_t len) {
  void *to;
  fmn_ffi_vec v = fmn_ffi_vector_alloc(FMN_EL_U8, len, &to);
  if (len) memcpy(to, data, len);
  return v;
}

fmn_ffi_bytes_t t5_io_from_vector(const uint8_t *data, size_t len) { return fmn_ffi_bytes(data, len); }

int t5_io_read_text(int64_t where, const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  int bad;
  if (slurp(where, p, n, &b, err)) return 1;
  bad = not_utf8((const unsigned char *)b.p, b.n);
  if (bad >= 0) { free(b.p); return fail_utf8(err, bad, p, n); }
  *ok = to_string(&b);
  return 0;
}

/* mode 0: a new content, 1: at the end. `whole`: Haskell hands a content of 8192 bytes or more to the system in one piece, so that a
   full disk shows there and not when the file is closed */
static int spit(int64_t where, int64_t mode, int whole, const char *p, size_t n, const char *data, size_t len, fmn_str *err) {
  char *s = c_path(p, n);
  int fd, e;
  if (s == NULL) return fail_nul_open(err, where, p, n);
  fd = sys_open(s, O_WRONLY | O_CREAT | O_NOCTTY | (mode ? O_APPEND : O_TRUNC), 0666);
  e = errno;
  free(s);
  if (fd < 0) return fail_errno(err, e, opener(where), p, n);
  if (write_all(fd, data, len) != 0) { e = errno; sys_close(fd); return fail_errno(err, e, whole && len >= 8192 ? "hPutBuf" : opener(where), p, n); }
  if (sys_close(fd) != 0 && errno != EINTR) return fail_errno(err, errno, opener(where), p, n);
  return 0;
}

int t5_io_write(int64_t where, int64_t whole, const char *p, size_t n, const uint8_t *data, size_t len, fmn_str *err) {
  return spit(where, 0, whole != 0, p, n, (const char *)data, len, err);
}

int t5_io_write_text(int64_t mode, const char *p, size_t n, const char *text, size_t len, fmn_str *err) {
  return spit(2, mode, 0, p, n, text, len, err);
}


/* ---- the file system */

/* 1: a file or something else that is no directory, 2: a directory, 3: a symbolic link (when not followed) */
int t5_io_kind(int follow, const char *p, size_t n, int64_t *ok, fmn_str *err) {
  status st;
  PATH(s);
  if (follow ? sys_stat(s, &st) : sys_lstat(s, &st)) return finish(-1, s, follow ? "getFileStatus" : "getSymbolicLinkStatus", p, n, err);
  free(s);
  *ok = (st.st_mode & S_IFMT) == S_IFDIR ? 2 : 1;
#ifdef S_IFLNK
  if ((st.st_mode & S_IFMT) == S_IFLNK) *ok = 3;
#endif
  return 0;
}

/* nanoseconds since 1970 */
int t5_io_modified(const char *p, size_t n, int64_t *ok, fmn_str *err) {
  status st;
  PATH(s);
  if (sys_stat(s, &st)) return finish(-1, s, "getFileStatus", p, n, err);
  free(s);
  *ok = sys_modified(&st);
  return 0;
}

/* 1 readable, 2 writable, 4 executable (or searchable) */
int t5_io_access(const char *p, size_t n, int64_t *ok, fmn_str *err) {
  PATH(s);
  (void)err;
  *ok = (sys_access(s, 4) == 0 ? 1 : 0) | (sys_access(s, 2) == 0 ? 2 : 0) | (sys_access(s, 1) == 0 ? 4 : 0);
  free(s);
  return 0;
}

int t5_io_mkdir(const char *p, size_t n, fmn_str *err) { PATH(s); return finish(sys_mkdir(s), s, "createDirectory", p, n, err); }
int t5_io_rmdir(const char *p, size_t n, fmn_str *err) { PATH(s); return finish(sys_rmdir(s), s, "removeDirectory", p, n, err); }
int t5_io_unlink(const char *p, size_t n, fmn_str *err) { PATH(s); return finish(sys_unlink(s), s, "removeLink", p, n, err); }
int t5_io_chdir(const char *p, size_t n, fmn_str *err) { PATH(s); return finish(sys_chdir(s), s, "changeWorkingDirectory", p, n, err); }
int t5_io_chmod(int64_t mode, const char *p, size_t n, fmn_str *err) { PATH(s); return finish(sys_chmod(s, (int)mode), s, "chmod", p, n, err); }

int t5_io_rename(const char *p, size_t n, const char *q, size_t m, fmn_str *err) {
  char *to, *location;
  int e, r;
  PATH(s);
  to = c_path(q, m);
  if (to == NULL) { free(s); return fail_nul(err, q, m); }
  r = sys_rename(s, to);
  if (r != 0) {
    e = errno;
    location = need(malloc(n + m + 32));
    sprintf(location, "rename '%s' to '%s'", s, to);
    r = fail_errno(err, e, location, NULL, 0);
    free(location);
  }
  free(s); free(to);
  return r;
}

/* each name with a NUL after it, in the system's order, with "." and ".." */
int t5_io_names(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  PATH(s);
  if (sys_names(s, &b) != 0) { free(b.p); return finish(-1, s, "openDirStream", p, n, err); }
  free(s);
  *ok = to_string(&b);
  return 0;
}

int t5_io_cwd(fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  if (sys_cwd(&b) != 0) { free(b.p); return fail_errno(err, errno, "getWorkingDirectory", NULL, 0); }
  *ok = to_string(&b);
  return 0;
}

int t5_io_exe(fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  if (sys_exe(&b) != 0) { free(b.p); return fail_errno(err, errno, "getExecutablePath", NULL, 0); }
  *ok = to_string(&b);
  return 0;
}

int t5_io_setenv(const char *p, size_t n, const char *v, size_t m, fmn_str *err) {
  char *name = c_path(p, n), *value = c_path(v, m);
  int e = 0;
  if (name == NULL || value == NULL) e = EINVAL;
  else if (sys_setenv(name, value) != 0) e = errno;
  free(name); free(value);
  return e ? fail_errno(err, e, "setEnv", NULL, 0) : 0;
}

fmn_str t5_io_os(int64_t unused) {
  (void)unused;
#if defined(_WIN32)
  return fmn_ffi_string("mingw32", 7);
#elif defined(__APPLE__)
  return fmn_ffi_string("darwin", 6);
#else
  return fmn_ffi_string("linux", 5);
#endif
}


/* ---- open files */

/* where, flags: 0 read, 1 write, 2 append */
int t5_io_open(int64_t where, int64_t mode, const char *p, size_t n, int64_t *ok, fmn_str *err) {
  static const int flags[3] = { O_RDONLY, O_WRONLY | O_CREAT | O_TRUNC, O_WRONLY | O_CREAT | O_APPEND };
  char *s = c_path(p, n);
  int fd, e;
  if (s == NULL) return fail_nul_open(err, where, p, n);
  fd = sys_open(s, flags[mode] | O_NOCTTY, 0666);
  e = errno;
  free(s);
  if (fd < 0) return fail_errno(err, e, opener(where), p, n);
  *ok = fd;
  return 0;
}

/* System.IO.openTempFile: `dir/nameNNN-N.ext`, mode 0600, "fd path" */
int t5_io_open_temp(int binary, const char *p, size_t n, const char *q, size_t m, fmn_str *ok, fmn_str *err) {
  static int counter = 0;
  const char *location = binary ? "openBinaryTempFile" : "openTempFile";
  size_t dot = m, i, size = n + m + 64;
  char *s, *dir;
  int fd, e, at;
  dir = c_path(p, n);
  if (dir == NULL || (m && memchr(q, 0, m))) { free(dir); return fail_with(err, INVALID_ARGUMENT, location, "FilePaths must not contain internal NUL code units.", p, n); }
  for (i = 0; i < m; i++) if (q[i] == '.') dot = i;
  s = need(malloc(size));
  for (;;) {
    at = snprintf(s, size, "%s%s%.*s%ld-%d%.*s", dir, n == 0 || dir[n - 1] == '/' ? "" : "/", (int)dot, q, (long)getpid(), counter++, (int)(m - dot), q + dot);
    fd = sys_open(s, O_RDWR | O_CREAT | O_EXCL | O_NOCTTY, 0600);
    if (fd >= 0 || errno != EEXIST) break;
  }
  e = errno;
  free(dir);
  if (fd < 0) { free(s); return fail_errno(err, e, location, p, n); }
  {
    buffer b = {0};
    char number[16];
    add(&b, number, (size_t)snprintf(number, sizeof number, "%d ", fd));
    add(&b, s, (size_t)at);
    free(s);
    *ok = to_string(&b);
  }
  return 0;
}

/* fd 1 is the stream of Console (stdio's stdout), so that what both write stays in order; fd 2 as Console.eprint */
int t5_io_put(int64_t fd, const char *p, size_t n, const uint8_t *data, size_t len, fmn_str *err) {
  if (fd == 1) { if (len) fwrite(data, 1, len, stdout); return 0; }
  if (fd == 2) fflush(stdout);
  if (write_all((int)fd, (const char *)data, len) != 0) return fail_errno(err, errno, "hPutBuf", p, n);
  return 0;
}

int t5_io_put_text(int64_t fd, const char *p, size_t n, const char *data, size_t len, fmn_str *err) {
  return t5_io_put(fd, p, n, (const uint8_t *)data, len, err);
}

int t5_io_close(int64_t fd, const char *p, size_t n, fmn_str *err) {
  if (sys_close((int)fd) != 0 && errno != EINTR) return fail_errno(err, errno, "hClose", p, n);
  return 0;
}


/* ---- what the program remembers (Haskell: an IORef made with unsafePerformIO): numbers, and the failures of File.withWriter */

static int64_t cells[8];
int t5_io_get_cell(int64_t cell, int64_t *ok) { *ok = cells[cell & 7]; return 0; }
int t5_io_set_cell(int64_t cell, int64_t value) { cells[cell & 7] = value; return 0; }

static struct { char *p; size_t n; } *kept;
static size_t kept_n;
int t5_io_keep(const char *p, size_t n) {
  kept = need(realloc(kept, (kept_n + 1) * sizeof *kept));
  kept[kept_n].p = need(malloc(n + 1));
  if (n) memcpy(kept[kept_n].p, p, n);
  kept[kept_n++].n = n;
  return 0;
}
int t5_io_kept(int64_t *ok) { *ok = (int64_t)kept_n; return 0; }
/* the text at `from`, "" when there is none; that one and all after it are forgotten */
int t5_io_take_kept(int64_t from, fmn_str *ok) {
  *ok = (size_t)from < kept_n ? fmn_ffi_string(kept[from].p, kept[from].n) : fmn_ffi_string("", 0);
  while (kept_n > (size_t)from) free(kept[--kept_n].p);
  return 0;
}


/* System.FileLock (flock, the same lock as the Haskell compiler's); the descriptor is the lock */
int t5_io_lock(int exclusive, const char *p, size_t n, int64_t *ok, fmn_str *err) {
  int fd, e;
  char *s = c_path(p, n);
  if (s == NULL) return fail_with(err, INVALID_ARGUMENT, "checkForInteriorNuls", "FilePaths must not contain internal NUL code units.", p, n);
  fd = sys_open(s, LOCK_FLAGS, 0666);
  e = errno;
  free(s);
  if (fd < 0) return fail_errno(err, e, "openFdAt", p, n);
  while (sys_lock(fd, exclusive) != 0) {
    if (errno == EINTR) continue;
    e = errno;
    sys_close(fd);
    return fail_errno(err, e, "flock", NULL, 0);
  }
  *ok = fd;
  return 0;
}

int t5_io_realpath(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  char *real;
  PATH(s);
  real = sys_realpath(s);
  if (real == NULL) return finish(-1, s, "realpath", p, n, err);
  free(s);
  *ok = fmn_ffi_string(real, strlen(real));
  free(real);
  return 0;
}

int t5_io_readlink(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  PATH(s);
  if (sys_readlink(s, &b) != 0) { int e = errno; free(b.p); errno = e; return finish(-1, s, "readSymbolicLink", p, n, err); }
  free(s);
  *ok = to_string(&b);
  return 0;
}

/* the home directory of the user when HOME says nothing; on Windows the folder for the data of programs (%APPDATA%) */
int t5_io_home(fmn_str *ok, fmn_str *err) {
  buffer b = {0};
  if (sys_home(&b) != 0) return fail_errno(err, errno ? errno : ENOENT, "getHomeDirectory", NULL, 0);
  *ok = to_string(&b);
  return 0;
}


/* ---- processes */

/* Windows: the path of the program that a name without a separator means, "" for none. Other systems: findExecutable looks itself */
int t5_io_which(const char *p, size_t n, fmn_str *ok) {
#ifdef _WIN32
  char *name = c_path(p, n), *s = name ? t5_win_which(name) : NULL;
  *ok = fmn_ffi_string(s ? s : "", s ? strlen(s) : 0);
  free(name); free(s);
#else
  (void)p; (void)n;
  *ok = fmn_ffi_string("", 0);
#endif
  return 0;
}

/* the arguments: each with a NUL after it; the program is the first */
static char **c_args(char *prog, char *text, size_t n) {
  size_t count = 0, i;
  char **v;
  for (i = 0; i < n; i++) count += text[i] == 0;
  v = need(malloc((count + 2) * sizeof *v));
  v[0] = prog;
  for (count = 1, i = 0; i < n; i += strlen(text + i) + 1) v[count++] = text + i;
  v[count] = NULL;
  return v;
}

static buffer captured[2];

#ifdef _WIN32

typedef void *pid_t_;
static int delegating;
static void delegate(int on) { if (on ? delegating++ == 0 : --delegating == 0) t5_win_ctlc(on); }
#define reap t5_win_reap
#define stop t5_win_kill

/* as the one below; run: the text goes in, both streams are captured and *code is the exit code */
static int start_or_run(const char *p, size_t n, const char *args, size_t m, const char *cwd, const int fds[3], pid_t_ *pid, const char *input, size_t len, int64_t *code) {
  char *prog = c_path(p, n), *text, **argv;
  int r, i;
  if (prog == NULL) return EINVAL;
  text = need(malloc(m + 1));
  if (m) memcpy(text, args, m);
  argv = c_args(prog, text, m);
  if (code == NULL) r = t5_win_start(argv, cwd, fds, pid);
  else {
    char *out[2];
    size_t size[2];
    r = t5_win_run(argv, input, len, out, size, code);
    for (i = 0; r == 0 && i < 2; i++) { free(captured[i].p); captured[i].p = out[i]; captured[i].n = captured[i].room = size[i]; }
  }
  free(argv); free(text); free(prog);
  return r;
}
#define start(p, n, args, m, cwd, fds, pid) start_or_run(p, n, args, m, cwd, fds, pid, NULL, 0, NULL)

int t5_io_run(const char *p, size_t n, const char *args, size_t m, const char *text, size_t len, int64_t *ok, fmn_str *err) {
  int e = start_or_run(p, n, args, m, NULL, NULL, NULL, text, len, ok);
  return e ? fail_errno(err, e, "readCreateProcessWithExitCode: CreateProcess", p, n) : 0;
}

#else

typedef pid_t pid_t_;
#define stop(pid) kill(pid, SIGTERM)

/* delegate_ctlc: while such a process runs, SIGINT and SIGQUIT are not for this program */
static struct sigaction before_int, before_quit;
static int delegating;
static void delegate(int on) {
  struct sigaction ignore;
  if (on && delegating++ == 0) {
    memset(&ignore, 0, sizeof ignore);
    ignore.sa_handler = SIG_IGN;
    sigaction(SIGINT, &ignore, &before_int);
    sigaction(SIGQUIT, &ignore, &before_quit);
  }
  if (!on && --delegating == 0) { sigaction(SIGINT, &before_int, NULL); sigaction(SIGQUIT, &before_quit, NULL); }
}

/* fds: what the child gets as 0, 1 and 2; -1: the same as this program; -2: none. errno, or 0 */
static int start(const char *p, size_t n, const char *args, size_t m, const char *cwd, const int fds[3], pid_t *pid) {
  char *prog = c_path(p, n), *text, **argv;
  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attr;
  sigset_t set;
  int i, r;
  if (prog == NULL) return EINVAL;
  text = need(malloc(m + 1));
  if (m) memcpy(text, args, m);
  argv = c_args(prog, text, m);
  posix_spawn_file_actions_init(&actions);
  posix_spawnattr_init(&attr);
  sigemptyset(&set);
  sigaddset(&set, SIGPIPE);      /* the child starts with the default actions */
  if (delegating) { sigaddset(&set, SIGINT); sigaddset(&set, SIGQUIT); }
  posix_spawnattr_setsigdefault(&attr, &set);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);
  for (i = 0; i < 3; i++) {
    if (fds[i] == -2) posix_spawn_file_actions_addclose(&actions, i);
    else if (fds[i] >= 0) posix_spawn_file_actions_adddup2(&actions, fds[i], i);
  }
  if (cwd) posix_spawn_file_actions_addchdir_np(&actions, cwd);
  r = posix_spawnp(pid, prog, &actions, &attr, argv, environ);
  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attr);
  free(argv); free(text); free(prog);
  return r;
}

/* the exit code, or minus the signal that ended it */
static int64_t reap(pid_t pid) {
  int status_ = 0;
  while (waitpid(pid, &status_, 0) < 0) if (errno != EINTR) return -1;
  return WIFSIGNALED(status_) ? -(int64_t)WTERMSIG(status_) : WEXITSTATUS(status_);
}

/* readProcessWithExitCode: the text goes in while both streams come out, so that neither side waits for the other */
int t5_io_run(const char *p, size_t n, const char *args, size_t m, const char *text, size_t len, int64_t *ok, fmn_str *err) {
  int ends[3][2], fds[3], i, e, open_ = 3;
  struct sigaction ignore, before;
  struct pollfd poll_[3];
  pid_t pid;
  for (i = 0; i < 3; i++) {
    if (pipe(ends[i]) != 0) { e = errno; while (i-- > 0) { close(ends[i][0]); close(ends[i][1]); } return fail_errno(err, e, "readCreateProcessWithExitCode: pipe", p, n); }
    fcntl(ends[i][0], F_SETFD, FD_CLOEXEC); fcntl(ends[i][1], F_SETFD, FD_CLOEXEC);
  }
  fds[0] = ends[0][0]; fds[1] = ends[1][1]; fds[2] = ends[2][1];
  e = start(p, n, args, m, NULL, fds, &pid);
  for (i = 0; i < 3; i++) close(fds[i]);
  if (e != 0) { close(ends[0][1]); close(ends[1][0]); close(ends[2][0]); return fail_errno(err, e, "readCreateProcessWithExitCode: posix_spawnp", p, n); }
  memset(&ignore, 0, sizeof ignore);
  ignore.sa_handler = SIG_IGN;
  sigaction(SIGPIPE, &ignore, &before);      /* a child that does not read its input is no failure */
  fcntl(ends[0][1], F_SETFL, O_NONBLOCK);
  captured[0].n = captured[1].n = 0;
  for (i = 0; i < 3; i++) { poll_[i].fd = i == 0 ? ends[0][1] : ends[i][0]; poll_[i].events = i == 0 ? POLLOUT : POLLIN; }
  if (len == 0) { close(poll_[0].fd); poll_[0].fd = -1; open_--; }
  while (open_) {
    if (poll(poll_, 3, -1) < 0) { if (errno == EINTR) continue; break; }
    for (i = 0; i < 3; i++) {
      ssize_t r;
      if (poll_[i].fd < 0 || poll_[i].revents == 0) continue;
      if (i == 0) {
        r = write(poll_[0].fd, text, len);
        if (r < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (r > 0) { text += r; len -= (size_t)r; }
        if (r > 0 && len) continue;
      } else {
        buffer *b = &captured[i - 1];
        grow(b, 65536);
        r = read(poll_[i].fd, b->p + b->n, b->room - b->n);
        if (r < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (r > 0) { b->n += (size_t)r; continue; }
      }
      close(poll_[i].fd); poll_[i].fd = -1; open_--;
    }
  }
  sigaction(SIGPIPE, &before, NULL);
  *ok = reap(pid);
  return 0;
}

#endif

static struct { pid_t_ pid; int ended, ctlc; int64_t code; } *process;
static size_t process_n;

/* cwd: "" for this program's; otherwise "P" and the directory */
int t5_io_spawn(const char *p, size_t n, const char *args, size_t m, const char *cwd, size_t c, int ctlc, int64_t in, int64_t out, int64_t er, int64_t *ok, fmn_str *err) {
  int fds[3] = { (int)in, (int)out, (int)er }, e;
  char *dir = c ? c_path(cwd + 1, c - 1) : NULL;
  pid_t_ pid;
  if (ctlc) delegate(1);
  e = start(p, n, args, m, dir, fds, &pid);
  free(dir);
  if (e != 0 && ctlc) delegate(0);
  if (e != 0) return fail_errno(err, e, "createProcess: posix_spawnp", p, n);
  process = need(realloc(process, (process_n + 1) * sizeof *process));
  process[process_n].pid = pid;
  process[process_n].ended = 0;
  process[process_n].ctlc = ctlc;
  *ok = (int64_t)process_n++;
  return 0;
}

int t5_io_wait(int64_t slot, int64_t *ok, fmn_str *err) {
  (void)err;
  if (!process[slot].ended) { process[slot].code = reap(process[slot].pid); process[slot].ended = 1; if (process[slot].ctlc) delegate(0); }
  *ok = process[slot].code;
  return 0;
}

/* System.Process.cleanupProcess: a process that still runs is told to stop */
int t5_io_end(int64_t slot) {
  int64_t code;
  fmn_str none;
  if (!process[slot].ended) stop(process[slot].pid);
  t5_io_wait(slot, &code, &none);
  return 0;
}

/* what the last t5_io_run wrote to stdout (1) and stderr (2) */
int t5_io_captured(int64_t stream, fmn_str *ok, fmn_str *err) {
  buffer *b = &captured[stream == 2];
  int bad = not_utf8((const unsigned char *)b->p, b->n);
  if (bad >= 0) return fail_utf8(err, bad, stream == 2 ? "stderr" : "stdout", 6);
  *ok = fmn_ffi_string(b->n ? b->p : "", b->n);
  return 0;
}


/* ---- for `run` and `test` (Terminal.CommandIO; WIN-D3) */

#ifdef _WIN32
#include <io.h>
#define dup _dup
#define dup2 _dup2            /* for 1 it sets the standard handle of the program too, which t5_win_start gives to a child */
#define close _close
#endif

/* on: what goes to stdout goes to stderr; off: to stdout again */
int t5_io_divert(int on, fmn_str *err) {
  static int saved = -1;
  int e = 0;
  fflush(stdout);
  if (on && saved < 0) {
    saved = dup(1);
    if (saved < 0 || dup2(2, 1) < 0) e = errno;
#ifndef _WIN32
    else fcntl(saved, F_SETFD, FD_CLOEXEC);
#endif
  } else if (!on && saved >= 0) {
    if (dup2(saved, 1) < 0) e = errno;
    close(saved);
    saved = -1;
  }
  return e ? fail_errno(err, e, "hDuplicateTo", NULL, 0) : 0;
}

int t5_io_exit(int64_t code) { fflush(stdout); exit((int)code); }

int t5_io_now(int64_t *ok) {
  struct timespec t;
  timespec_get(&t, TIME_UTC);
  *ok = (int64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
  return 0;
}


/* ---- for `gui` (Terminal.ExecHost; WIN-D4a) */

/* this process becomes the program p with the arguments args, each ended by NUL: it comes back only with a failure */
int t5_io_exec(const char *p, size_t n, const char *args, size_t m, fmn_str *err) {
#ifdef _WIN32
  (void)args; (void)m;
  return fail_with(err, UNSUPPORTED_OPERATION, "execv", "not written for Windows yet", p, n);
#else
  char *path = c_path(p, n), **argv, *all;
  size_t i, count = 0;
  int e;
  if (path == NULL) return fail_nul(err, p, n);
  for (i = 0; i < m; i++) count += args[i] == 0;
  argv = need(malloc((count + 2) * sizeof *argv));
  all = need(malloc(m + 1));
  if (m) memcpy(all, args, m);
  argv[0] = path;
  argv[count + 1] = NULL;
  for (i = 1; i <= count; i++) { argv[i] = all; all += strlen(all) + 1; }
  fflush(stdout);
  signal(SIGPIPE, SIG_DFL);      /* the runtime has a handler; exec would keep GHC's "ignore" */
  execv(path, argv);
  e = errno;
  all = need(malloc(n + 12));
  memcpy(all, "cannot run ", 11);
  memcpy(all + 11, path, n + 1);
  return fail_errno(err, e, all, NULL, 0);
#endif
}
