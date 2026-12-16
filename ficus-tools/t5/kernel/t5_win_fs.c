/* t5_win_fs.c (WIN-D): files for t5_io.c on Windows, over the functions of FileSystem (runtime/fic_win_fs.h, WIN-C): long paths, UTF-8
   and Linux's errors. Empty on other systems. <windows.h> is not included here: fic_win_fs.h declares what it needs. */
#ifdef _WIN32
#include <stdio.h>
#include <stdlib.h>
#include "fic_ffi.h"
#include "t5_win.h"

__declspec(dllimport) void __stdcall Sleep(unsigned long);
__declspec(dllimport) int __stdcall CloseHandle(void *);
__declspec(dllimport) int __stdcall WideCharToMultiByte(unsigned int, unsigned long, const wchar_t *, int, char *, int, const char *, int *);
__declspec(dllimport) void *__stdcall GetStdHandle(unsigned long);
#include "fic_win_fs.h"

void *t5_win_need(void *p) {
  if (p == NULL) fic_ffi_crash("Kernel.IO: out of memory");
  return p;
}
static void *fic_fs_alloc(size_t n) { return t5_win_need(malloc(n)); }

wchar_t *t5_win_wide(const char *path, int make) { int slash, dev; return fic_win_fs_wide(path, make, &slash, &dev); }

wchar_t *t5_win_utf16(const char *text) {
  int n = MultiByteToWideChar(65001u, 0, text, -1, NULL, 0);
  wchar_t *w = fic_fs_alloc((size_t)(n > 0 ? n : 1) * sizeof *w);
  w[0] = 0;
  if (n > 0) MultiByteToWideChar(65001u, 0, text, -1, w, n);
  return w;
}

char *t5_win_utf8(const wchar_t *text) {
  int n = WideCharToMultiByte(65001u, 0, text, -1, NULL, 0, NULL, NULL);
  char *s = fic_fs_alloc((size_t)(n > 0 ? n : 1));
  s[0] = 0;
  if (n > 0) WideCharToMultiByte(65001u, 0, text, -1, s, n, NULL, NULL);
  return s;
}

int t5_win_open(const char *path, int flags, int mode) {
  wchar_t *w;
  void *h;
  unsigned long e;
  (void)mode;
  if (!(flags & (O_EXCL | O_RDWR))) return fic_win_fs_open(path, flags);
  w = t5_win_wide(path, 1);
  if (w == NULL) return -1;
  h = fic_win_fs_handle(w, 0xC0000000ul, flags & O_EXCL ? 1 : 4, 0x80, &e);          /* GENERIC_READ | GENERIC_WRITE, CREATE_NEW, OPEN_ALWAYS */
  if (h == FIC_WIN_NOFILE) return fic_win_fs_fail(w, e);
  free(w);
  return (int)(intptr_t)h;
}

/* 1 and 2 are the program's own streams */
static int stream(int fd) { return fd == 1 || fd == 2 ? (int)(intptr_t)GetStdHandle(fd == 1 ? (unsigned long)-11 : (unsigned long)-12) : fd; }
int64_t t5_win_read(int fd, void *p, size_t n) { return fic_win_fs_read(fd, p, n); }
int64_t t5_win_write(int fd, const void *p, size_t n) { return fic_win_fs_write(stream(fd), p, n); }
int t5_win_close(int fd) { return fic_win_fs_close(fd); }

static void status(const struct fic_win_fs_stat *from, t5_win_status *st) {
  st->st_mode = from->st_mode; st->st_size = from->st_size;
  st->modified = (int64_t)from->st_mtim.tv_sec * 1000000000 + from->st_mtim.tv_nsec;
}
int t5_win_fstat(int fd, t5_win_status *st) { struct fic_win_fs_stat s; fic_win_fs_fstat(fd, &s); status(&s, st); return 0; }
int t5_win_stat(const char *path, t5_win_status *st) {
  struct fic_win_fs_stat s;
  if (fic_win_fs_stat(path, &s) != 0) return -1;
  status(&s, st);
  return 0;
}
int t5_win_lstat(const char *path, t5_win_status *st) {
  fic_win_fs_info i;
  unsigned long e;
  wchar_t *w = t5_win_wide(path, 0);
  if (w == NULL) return -1;
  e = fic_win_fs_look(w, &i);
  if (e != 0) return fic_win_fs_fail(w, e);
  free(w);
  if (!i.link) return t5_win_stat(path, st);
  st->st_mode = S_IFLNK | 0777; st->st_size = 0; st->modified = 0;
  return 0;
}

int t5_win_mkdir(const char *path) { return fic_win_fs_mkdir(path); }
int t5_win_rmdir(const char *path) { return fic_win_fs_rmdir(path); }
int t5_win_unlink(const char *path) { return fic_win_fs_unlink(path); }
int t5_win_rename(const char *from, const char *to) { return fic_win_fs_rename(from, to); }

int t5_win_chmod(const char *path, int mode) {
  unsigned long a;
  wchar_t *w = t5_win_wide(path, 0);
  if (w == NULL) return -1;
  a = GetFileAttributesW(w);
  if (a == 0xFFFFFFFFul) return fic_win_fs_fail(w, GetLastError());
  if (!(a & FIC_WIN_DIR) && !SetFileAttributesW(w, mode & 0200 ? a & ~FIC_WIN_RO : a | FIC_WIN_RO)) return fic_win_fs_fail(w, GetLastError());
  free(w);
  return 0;
}

int t5_win_access(const char *path, int mode) {
  static const char *const programs[] = { ".exe", ".com", ".bat", ".cmd" };
  t5_win_status st;
  size_t n = strlen(path), i;
  if (t5_win_stat(path, &st) != 0) return -1;
  if (S_ISDIR(st.st_mode) || mode == 4) return 0;
  errno = EACCES;
  if (mode == 2) return st.st_mode & 0200 ? 0 : -1;
  for (i = 0; i < 4; i++) if (n > 4 && _stricmp(path + n - 4, programs[i]) == 0) return 0;
  return -1;
}

int t5_win_names(const char *path, void (*each)(void *, const char *, size_t), void *to) {
  fic_win_fs_DIR *d = fic_win_fs_opendir(path);
  struct fic_win_fs_dirent *x;
  int e;
  if (d == NULL) return -1;
  while (errno = 0, (x = fic_win_fs_readdir(d)) != NULL) each(to, x->d_name, strlen(x->d_name) + 1);
  e = errno;
  fic_win_fs_closedir(d);
  errno = e;
  return e ? -1 : 0;
}
#endif
