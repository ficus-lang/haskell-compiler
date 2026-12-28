/* fmn_fs.h -- Firmiana IO-d (docs/IO-DESIGN.md IO-D7, IO-D8, IO-D10, IO-D11): the C shims of the runtime owned module `FileSystem`
 * (overlay/FileSystem.fmn). Each is the C side of a synchronous `extern task` (FFI-e1, FFI-D6): `int sym(args, ok, err)`, 0 is
 * success; a failure sets *err to an index of the errno table (fmn_fs_errno; Io.fmnFromCode maps it to the kind and the name, and so
 * does runtime/fmn_fs.js from node's err.code), or, for a text read of bytes that are not UTF-8, to -1 - the offset of the first bad
 * sequence. Emitted by the C generator only in a program that reaches one of them (Firmiana.Mono.FileSystem), after the FFI runtime
 * (fmn_ffi_string, fmn_ffi_utf8_at) and runtime/fmn_ffi_bytes.h (fmn_ffi_bytes).
 *
 * Arguments are borrowed (FFI-D3): a path is copied once to add its NUL (a path holding a NUL fails with EINVAL, as node refuses it);
 * write data is written from the view. Results are new objects (fmn_ffi_string, fmn_ffi_bytes). Plain POSIX calls (open, read,
 * write, stat, opendir, mkdir, unlink, rmdir, rename), so the same text builds for WASI (wasi-libc). Windows (WIN-C): FMN_FS(open) and
 * the others are those of runtime/fmn_win_fs.h, emitted before this file. */
#ifndef FMN_FS_H
#define FMN_FS_H

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#ifndef _WIN32
#include <dirent.h>
#endif
#include <unistd.h>
#include <string.h>
#include <stdlib.h>

#ifndef _WIN32
#define FMN_FS(name) name
#else
#define FMN_FS(name) fmn_win_fs_##name
#endif

/* the errno table: the index of each name (Io.fmnFromCode, _FmnFs_codes in fmn_fs.js); 0 = UNKNOWN; append only */
static int64_t fmn_fs_errno(int e) {
  switch (e) {
  case ENOENT: return 1;
  case EACCES: return 2;
  case EPERM: return 3;
  case EEXIST: return 4;
  case ENOTDIR: return 5;
  case EISDIR: return 6;
  case ENOTEMPTY: return 7;
  case EINVAL: return 8;
  case EBADF: return 9;
  case EIO: return 10;
  case ENOSPC: return 11;
  case EROFS: return 12;
  case ELOOP: return 13;
  case ENAMETOOLONG: return 14;
  case EMFILE: return 15;
  case ENFILE: return 16;
  case EBUSY: return 17;
  case EXDEV: return 18;
  case EFBIG: return 19;
  case ENOMEM: return 20;
  case EAGAIN: return 21;
  case EINTR: return 22;
  case ETXTBSY: return 23;
  case EDQUOT: return 24;
  case ESPIPE: return 25;
  case ENXIO: return 26;
  case ENODEV: return 27;
  case EOVERFLOW: return 28;
  case EMLINK: return 29;
  default: return 0;
  }
}

static void *fmn_fs_alloc(size_t n) {
  void *p = malloc(n == 0 ? 1 : n);
#ifndef FMN_MT
  if (p == NULL) { fflush(stdout); fputs("out of memory\n", stderr); exit(1); }
#else
  if (p == NULL) { fmn_mt_crash_flush(); fputs("out of memory\n", stderr); exit(1); }
#endif
  return p;
}

/* the path as a C string (free it), or NULL when it is empty or holds a NUL (then *err is set) */
static char *fmn_fs_path(const char *p, size_t n, int64_t *err) {
  char *s;
  if (n == 0) { *err = 1; return NULL; }                       /* ENOENT, as Linux and node (WASI would open the preopened dir) */
  if (memchr(p, 0, n) != NULL) { *err = 8; return NULL; }
  s = (char *)fmn_fs_alloc(n + 1);
  memcpy(s, p, n);
  s[n] = 0;
  return s;
}

/* the whole file into *buf (malloc, free it) and *len; 0, or the errno */
static int fmn_fs_slurp(const char *path, char **buf, size_t *len) {
  int fd, e;
  size_t cap = 4096, n = 0;
  struct FMN_FS(stat) st;
  char *b;
  ssize_t k;
  do fd = FMN_FS(open)(path, O_RDONLY); while (fd < 0 && errno == EINTR);
  if (fd < 0) return errno;
  if (FMN_FS(fstat)(fd, &st) == 0) {
    if (S_ISDIR(st.st_mode)) { FMN_FS(close)(fd); return EISDIR; }     /* as Linux's read; WASI's would give EBADF */
    if (S_ISREG(st.st_mode) && st.st_size > 0) cap = (uint64_t)st.st_size < SIZE_MAX ? (size_t)st.st_size + 1 : SIZE_MAX;     /* wasm32: a file that does not fit */
  }
  b = (char *)fmn_fs_alloc(cap);
  for (;;) {
    if (n == cap) {
      char *nb = cap > SIZE_MAX / 2 ? NULL : (char *)realloc(b, cap * 2);     /* wasm32: twice the size may not fit */
#ifndef FMN_MT
      if (nb == NULL) { free(b); FMN_FS(close)(fd); fflush(stdout); fputs("out of memory\n", stderr); exit(1); }
#else
      if (nb == NULL) { free(b); FMN_FS(close)(fd); fmn_mt_crash_flush(); fputs("out of memory\n", stderr); exit(1); }
#endif
      b = nb; cap *= 2;
    }
    k = FMN_FS(read)(fd, b + n, cap - n);
    if (k < 0) {
      if (errno == EINTR) continue;
      e = errno; free(b); FMN_FS(close)(fd); return e;
    }
    if (k == 0) break;
    n += (size_t)k;
  }
  FMN_FS(close)(fd);
  *buf = b; *len = n;
  return 0;
}

/* write the bytes to the file opened with the flags; 0, or the errno */
static int fmn_fs_put(const char *path, int flags, const char *data, size_t n) {
  int fd, e;
  size_t off = 0;
  ssize_t k;
  do fd = FMN_FS(open)(path, flags, 0666); while (fd < 0 && errno == EINTR);
  if (fd < 0) return errno;
  while (off < n) {
    k = FMN_FS(write)(fd, data + off, n - off);
    if (k < 0) {
      if (errno == EINTR) continue;
      e = errno; FMN_FS(close)(fd); return e;
    }
    off += (size_t)k;
  }
  if (FMN_FS(close)(fd) != 0 && errno != EINTR) return errno;
  return 0;
}

/* FileSystem.readText: invalid UTF-8 fails with -1 - the offset of the first bad sequence */
int fmn_fs_read_text(const char *p, size_t n, fmn_ref *ok, int64_t *err) {
  char *path = fmn_fs_path(p, n, err), *buf;
  size_t len;
  int64_t bad;
  int e;
  if (path == NULL) return 1;
  e = fmn_fs_slurp(path, &buf, &len);
  free(path);
  if (e != 0) { *err = fmn_fs_errno(e); return 1; }
  bad = fmn_ffi_utf8_bad(buf, len);                               /* RT-PERF1: ASCII 8 bytes at a time; these bytes are then not checked again */
  if (bad >= 0) { free(buf); *err = -1 - bad; return 1; }
  *ok = fmn_ffi_string_valid(buf, len);
  free(buf);
  return 0;
}

static int fmn_fs_write_with(const char *p, size_t n, int flags, const char *data, size_t len, int64_t *err) {
  char *path = fmn_fs_path(p, n, err);
  int e;
  if (path == NULL) return 1;
  e = fmn_fs_put(path, flags, data, len);
  free(path);
  if (e != 0) { *err = fmn_fs_errno(e); return 1; }
  return 0;
}

int fmn_fs_write_text(const char *p, size_t n, const char *s, size_t sn, int64_t *err) {
  return fmn_fs_write_with(p, n, O_WRONLY | O_CREAT | O_TRUNC, s, sn, err);
}

int fmn_fs_append_text(const char *p, size_t n, const char *s, size_t sn, int64_t *err) {
  return fmn_fs_write_with(p, n, O_WRONLY | O_CREAT | O_APPEND, s, sn, err);
}

int fmn_fs_read_bytes(const char *p, size_t n, fmn_ref *ok, int64_t *err) {
  char *path = fmn_fs_path(p, n, err), *buf;
  size_t len;
  int e;
  if (path == NULL) return 1;
  e = fmn_fs_slurp(path, &buf, &len);
  free(path);
  if (e != 0) { *err = fmn_fs_errno(e); return 1; }
  *ok = fmn_ffi_bytes((const uint8_t *)buf, len);
  free(buf);
  return 0;
}

int fmn_fs_write_bytes(const char *p, size_t n, const uint8_t *b, size_t bn, int64_t *err) {
  return fmn_fs_write_with(p, n, O_WRONLY | O_CREAT | O_TRUNC, (const char *)b, bn, err);
}

int fmn_fs_append_bytes(const char *p, size_t n, const uint8_t *b, size_t bn, int64_t *err) {
  return fmn_fs_write_with(p, n, O_WRONLY | O_CREAT | O_APPEND, (const char *)b, bn, err);
}

/* FileSystem.exists: stat succeeds (a link to nothing does not exist), as node's existsSync */
int fmn_fs_exists(const char *p, size_t n, int *ok) {
  int64_t err;
  struct FMN_FS(stat) st;
  char *path = fmn_fs_path(p, n, &err);
  *ok = path != NULL && FMN_FS(stat)(path, &st) == 0;
  free(path);
  return 0;
}

/* FileSystem.metadata: "kind size modified mode" (kind 1 file, 2 directory, 3 other; modified in ms, floor; mode & 07777) */
int fmn_fs_metadata(const char *p, size_t n, fmn_ref *ok, int64_t *err) {
  char *path = fmn_fs_path(p, n, err), text[96];
  struct FMN_FS(stat) st;
  int64_t ms;
  if (path == NULL) return 1;
  if (FMN_FS(stat)(path, &st) != 0) { *err = fmn_fs_errno(errno); free(path); return 1; }
  free(path);
#if defined(__APPLE__) && defined(_POSIX_C_SOURCE) && !defined(_DARWIN_C_SOURCE)     /* MAC-1: macOS has no st_mtim */
  ms = (int64_t)st.st_mtime * 1000 + (int64_t)(st.st_mtimensec / 1000000);
#elif defined(__APPLE__)
  ms = (int64_t)st.st_mtimespec.tv_sec * 1000 + (int64_t)(st.st_mtimespec.tv_nsec / 1000000);
#else
  ms = (int64_t)st.st_mtim.tv_sec * 1000 + (int64_t)(st.st_mtim.tv_nsec / 1000000);
#endif
  snprintf(text, sizeof text, "%d %lld %lld %d", S_ISREG(st.st_mode) ? 1 : S_ISDIR(st.st_mode) ? 2 : 3,
           (long long)st.st_size, (long long)ms, (int)(st.st_mode & 07777));
  *ok = fmn_ffi_string(text, strlen(text));
  return 0;
}

static int fmn_fs_name_cmp(const void *a, const void *b) {
  return strcmp(*(char *const *)a, *(char *const *)b);     /* bytes compared as unsigned char: UTF-8 byte order */
}

/* FileSystem.listDirectory: the names (no . or ..), sorted by bytes, each followed by NUL, as one String */
int fmn_fs_list_directory(const char *p, size_t n, fmn_ref *ok, int64_t *err) {
  char *path = fmn_fs_path(p, n, err), **names, *buf;
  size_t count = 0, cap = 16, total = 0, i, k;
  FMN_FS(DIR) *d;
  struct FMN_FS(dirent) *ent;
  if (path == NULL) return 1;
  d = FMN_FS(opendir)(path);
  free(path);
  if (d == NULL) { *err = fmn_fs_errno(errno); return 1; }
  names = (char **)fmn_fs_alloc(cap * sizeof(char *));
  for (;;) {
    errno = 0;
    ent = FMN_FS(readdir)(d);
    if (ent == NULL) break;
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
    if (count == cap) {
      char **nn = (char **)realloc(names, cap * 2 * sizeof(char *));
#ifndef FMN_MT
      if (nn == NULL) { fflush(stdout); fputs("out of memory\n", stderr); exit(1); }
#else
      if (nn == NULL) { fmn_mt_crash_flush(); fputs("out of memory\n", stderr); exit(1); }
#endif
      names = nn; cap *= 2;
    }
    k = strlen(ent->d_name);
    names[count] = (char *)fmn_fs_alloc(k + 1);
    memcpy(names[count], ent->d_name, k + 1);
    total += k + 1;
    count++;
  }
  if (errno != 0) {
    int e = errno;
    for (i = 0; i < count; i++) free(names[i]);
    free(names); FMN_FS(closedir)(d);
    *err = fmn_fs_errno(e);
    return 1;
  }
  FMN_FS(closedir)(d);
  qsort(names, count, sizeof(char *), fmn_fs_name_cmp);
  buf = (char *)fmn_fs_alloc(total);
  for (i = 0, total = 0; i < count; i++) {
    k = strlen(names[i]);
    memcpy(buf + total, names[i], k + 1);
    total += k + 1;
    free(names[i]);
  }
  free(names);
  *ok = fmn_ffi_string(buf, total);
  free(buf);
  return 0;
}

/* the operations of one path that only fail or succeed */
static int fmn_fs_simple(const char *p, size_t n, int (*op)(const char *), int64_t *err) {
  char *path = fmn_fs_path(p, n, err);
  int r;
  if (path == NULL) return 1;
  r = op(path);
  if (r != 0) *err = fmn_fs_errno(errno);
  free(path);
  return r != 0;
}

#ifndef _WIN32
static int fmn_fs_mkdir1(const char *path) { return mkdir(path, 0777); }

/* mkdir -p: each prefix that ends before a `/` (an existing one is fine), then the whole path (fine when it is a directory) */
static int fmn_fs_mkdir_all(const char *path0) {
  char *path = (char *)fmn_fs_alloc(strlen(path0) + 1), *s;
  struct FMN_FS(stat) st;
  int e;
  strcpy(path, path0);
  for (s = path; *s == '/'; s++) { }
  for (; *s != 0; s++) {
    if (*s != '/' || s[-1] == '/') continue;
    *s = 0;
    if (mkdir(path, 0777) != 0 && errno != EEXIST) { e = errno; free(path); errno = e; return -1; }
    *s = '/';
  }
  free(path);
  if (mkdir(path0, 0777) == 0) return 0;
  e = errno;
  if (e == EEXIST && stat(path0, &st) == 0 && S_ISDIR(st.st_mode)) return 0;
  errno = e;
  return -1;
}
#else
#define fmn_fs_mkdir1 fmn_win_fs_mkdir
#define fmn_fs_mkdir_all fmn_win_fs_mkdir_all
#endif

int fmn_fs_create_directory(const char *p, size_t n, int64_t *err) { return fmn_fs_simple(p, n, fmn_fs_mkdir1, err); }
int fmn_fs_create_directory_all(const char *p, size_t n, int64_t *err) { return fmn_fs_simple(p, n, fmn_fs_mkdir_all, err); }
#ifdef __APPLE__
/* MAC-1: for a directory macOS's unlink says EPERM; answer EISDIR, as Linux does */
static int fmn_fs_unlink(const char *path) {
  struct FMN_FS(stat) st;
  int r = unlink(path), e = errno;
  if (r != 0 && e == EPERM) {
    if (lstat(path, &st) == 0 && S_ISDIR(st.st_mode)) e = EISDIR;
    errno = e;
  }
  return r;
}
#else
#define fmn_fs_unlink FMN_FS(unlink)
#endif
int fmn_fs_remove_file(const char *p, size_t n, int64_t *err) { return fmn_fs_simple(p, n, fmn_fs_unlink, err); }
int fmn_fs_remove_directory(const char *p, size_t n, int64_t *err) { return fmn_fs_simple(p, n, FMN_FS(rmdir), err); }

int fmn_fs_rename(const char *p, size_t n, const char *q, size_t qn, int64_t *err) {
  char *from = fmn_fs_path(p, n, err), *to;
  int r;
  if (from == NULL) return 1;
  to = fmn_fs_path(q, qn, err);
  if (to == NULL) { free(from); return 1; }
  r = FMN_FS(rename)(from, to);
  if (r != 0) *err = fmn_fs_errno(errno);
  free(from); free(to);
  return r != 0;
}

#endif /* FMN_FS_H */
