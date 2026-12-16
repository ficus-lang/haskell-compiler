/* fic_win_fs.h -- WIN-C (docs/notes/WIN-C.md): the system calls of runtime/fic_fs.h on Windows. Empty on every other target; emitted just
 * before fic_fs.h, which names them FIC_FS(open), FIC_FS(stat), ... Each sets errno, with the value Linux gives for the same case.
 *
 *   Paths: UTF-8, `/` and `\` both separate. GetFullPathNameW makes them absolute, and one of 240 characters or more gets the prefix
 *     \\?\, so there is no limit of 260. A path that starts with \\?\ or \\.\ is taken as it is.
 *   Names Windows cannot have: the characters < > : " | ? * and those below U+0020, a dot or a space at the end, and the device names
 *     (CON, COM1, aux.txt: as this Windows defines them). Windows would open another file or a device for some of them ("a." is "a",
 *     "a:b" a hidden stream of "a"), so they are refused: ENOENT where the file must exist, EINVAL where it would be made. The path
 *     NUL alone is the null device, as /dev/null.
 *   A name on disk that is not valid UTF-16 is listed with U+FFFD and cannot be opened by that name, as a name that is not UTF-8 on Linux.
 *   Files are opened with every share right, so this program does not lock others out. One that another program holds gives EBUSY, after
 *     about 0.1 s of trying again (virus scanners and the indexer hold new files for a moment).
 *   Removing and renaming work on the link itself, on a read-only file and, since Windows 10 1709, on a file that is open with share rights.
 *   modes: 0644, 0444 for a read-only file, 0755 for a directory (what Linux gives with the umask 022).
 * <windows.h> is not included (fic_win.h). Handles fit in an int (Windows gives them 32 significant bits). */
#ifndef FIC_WIN_FS_H
#define FIC_WIN_FS_H
#ifdef _WIN32
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <wchar.h>

struct _SECURITY_ATTRIBUTES;
struct _OVERLAPPED;
__declspec(dllimport) unsigned long __stdcall GetLastError(void);
__declspec(dllimport) unsigned long __stdcall GetFileType(void *);
__declspec(dllimport) int __stdcall ReadFile(void *, void *, unsigned long, unsigned long *, struct _OVERLAPPED *);
__declspec(dllimport) int __stdcall WriteFile(void *, const void *, unsigned long, unsigned long *, struct _OVERLAPPED *);
__declspec(dllimport) void *__stdcall CreateFileW(const wchar_t *, unsigned long, unsigned long, struct _SECURITY_ATTRIBUTES *, unsigned long, unsigned long, void *);
__declspec(dllimport) int __stdcall SetEndOfFile(void *);
__declspec(dllimport) int __stdcall MultiByteToWideChar(unsigned int, unsigned long, const char *, int, wchar_t *, int);
__declspec(dllimport) unsigned long __stdcall GetFullPathNameW(const wchar_t *, unsigned long, wchar_t *, wchar_t **);
__declspec(dllimport) unsigned long __stdcall GetFileAttributesW(const wchar_t *);
__declspec(dllimport) int __stdcall SetFileAttributesW(const wchar_t *, unsigned long);
__declspec(dllimport) int __stdcall GetFileInformationByHandleEx(void *, int, void *, unsigned long);
__declspec(dllimport) int __stdcall SetFileInformationByHandle(void *, int, void *, unsigned long);
struct _BY_HANDLE_FILE_INFORMATION;
__declspec(dllimport) int __stdcall GetFileInformationByHandle(void *, struct _BY_HANDLE_FILE_INFORMATION *);
__declspec(dllimport) int __stdcall CreateDirectoryW(const wchar_t *, struct _SECURITY_ATTRIBUTES *);
__declspec(dllimport) int __stdcall MoveFileExW(const wchar_t *, const wchar_t *, unsigned long);
__declspec(dllimport) int __stdcall CompareStringOrdinal(const wchar_t *, int, const wchar_t *, int, int);
__declspec(dllimport) void *__stdcall FindFirstFileExW(const wchar_t *, int, void *, int, void *, unsigned long);
__declspec(dllimport) int __stdcall FindClose(void *);
struct _WIN32_FIND_DATAW;
__declspec(dllimport) int __stdcall FindNextFileW(void *, struct _WIN32_FIND_DATAW *);

#ifndef EDQUOT                                       /* not in the CRT: a value of our own for fic_fs_errno */
#  define EDQUOT 2001
#endif
#define FIC_WIN_EOTHER 2000                          /* an error without a name: UNKNOWN */
#define FIC_WIN_NOFILE ((void *)(intptr_t)-1)
#define FIC_WIN_DIR 0x10ul                           /* FILE_ATTRIBUTE_DIRECTORY, _READONLY */
#define FIC_WIN_RO 1ul
#define FIC_WIN_BACKUP 0x02000000ul                  /* FILE_FLAG_BACKUP_SEMANTICS: directories too */
#define FIC_WIN_LINK 0x02200000ul                    /* and FILE_FLAG_OPEN_REPARSE_POINT: a link itself */

static void *fic_fs_alloc(size_t n);                 /* fic_fs.h */

static int fic_win_fs_errno(unsigned long e) {
  switch (e) {
  case 2: case 3: case 15: case 53: case 67: case 123: case 161: return ENOENT;       /* also: no such drive, server, share; not a name */
  case 4: return EMFILE;
  case 5: case 225: case 1920: return EACCES;                                         /* also: refused by the virus scanner */
  case 6: return EBADF;
  case 8: case 14: case 1450: case 1455: case 1816: return ENOMEM;
  case 17: return EXDEV;
  case 19: return EROFS;
  case 20: case 21: case 55: return ENXIO;                                            /* no disk in the drive */
  case 23: case 25: case 27: case 29: case 30: case 31: case 59: case 64: case 1117: return EIO;
  case 32: case 33: case 170: case 1224: return EBUSY;                                /* another program holds it */
  case 39: case 112: return ENOSPC;
  case 80: case 183: return EEXIST;
  case 1: case 50: case 87: return EINVAL;
  case 111: case 206: return ENAMETOOLONG;
  case 145: return ENOTEMPTY;
  case 223: return EFBIG;
  case 267: return ENOTDIR;
  case 995: return EINTR;
  case 1142: return EMLINK;
  case 1295: return EDQUOT;
  case 1314: return EPERM;
  case 1921: return ELOOP;
  default: return FIC_WIN_EOTHER;
  }
}

/* try again when another program holds the file: *ms is 1 at first */
static int fic_win_fs_again(unsigned long e, unsigned long *ms) {
  if (e != 32 || *ms > 64) return 0;
  Sleep(*ms);
  *ms *= 2;
  return 1;
}

static int fic_win_fs_sep(wchar_t c) { return c == L'/' || c == L'\\'; }

/* Windows can have every name of the path: 0, or ENAMETOOLONG or EINVAL */
static int fic_win_fs_names(const wchar_t *p) {
  size_t i = p[0] != 0 && p[1] == L':' && ((p[0] | 32) >= L'a' && (p[0] | 32) <= L'z') ? 2 : 0, k;
  while (p[i] != 0) {
    if (fic_win_fs_sep(p[i])) { i++; continue; }
    for (k = 0; p[i + k] != 0 && !fic_win_fs_sep(p[i + k]); k++) if (p[i + k] < 32 || wcschr(L"<>:\"|?*", p[i + k]) != NULL) return EINVAL;
    if (k > 255) return ENAMETOOLONG;
    if ((p[i + k - 1] == L'.' || p[i + k - 1] == L' ') && !(p[i] == L'.' && (k == 1 || (k == 2 && p[i + 1] == L'.')))) return EINVAL;
    i += k;
  }
  return 0;
}

/* the path for the wide functions (free it), without separators at its end (*slash: it had some); NULL: errno says why. make: the call
   would make the file. *dev: a device */
static wchar_t *fic_win_fs_wide(const char *path, int make, int *slash, int *dev) {
  size_t n = strlen(path);
  int k, e = 0;
  unsigned long len;
  wchar_t *in, *full, *out;
  *slash = *dev = 0;
  if (n > 0x100000) { errno = ENAMETOOLONG; return NULL; }
  in = (wchar_t *)fic_fs_alloc((n + 1) * sizeof *in);
  k = MultiByteToWideChar(65001u, 8, path, -1, in, (int)n + 1);                     /* 8: MB_ERR_INVALID_CHARS */
  if (k <= 0) { free(in); errno = make ? EINVAL : ENOENT; return NULL; }
  if (k > 4 && fic_win_fs_sep(in[0]) && fic_win_fs_sep(in[1]) && (in[2] == L'?' || in[2] == L'.') && fic_win_fs_sep(in[3])) {
    *dev = in[2] == L'.';
    for (k = 0; in[k] != 0; k++) if (in[k] == L'/') in[k] = L'\\';
    return in;
  }
  e = fic_win_fs_names(in);
  if (e != 0) { free(in); errno = e == EINVAL && !make ? ENOENT : e; return NULL; }
  len = GetFullPathNameW(in, 0, NULL, NULL);
  full = (wchar_t *)fic_fs_alloc(((size_t)len + 1) * sizeof *full);
  if (len != 0) len = GetFullPathNameW(in, len + 1, full, NULL);
  if (len == 0) { e = fic_win_fs_errno(GetLastError()); free(in); free(full); errno = e; return NULL; }
  if (len > 32000) { free(in); free(full); errno = ENAMETOOLONG; return NULL; }
  if (wcsncmp(full, L"\\\\.\\", 4) == 0) {                                            /* a device name */
    *dev = _wcsicmp(in, L"NUL") == 0;
    free(in);
    if (*dev) return full;
    free(full);
    errno = make ? EINVAL : ENOENT;
    return NULL;
  }
  free(in);
  while (len > 3 && full[len - 1] == L'\\') { full[--len] = 0; *slash = 1; }
  if (len < 240) return full;
  out = (wchar_t *)fic_fs_alloc(((size_t)len + 8) * sizeof *out);
  if (full[0] == L'\\') { wcscpy(out, L"\\\\?\\UNC\\"); wcscpy(out + 8, full + 2); }   /* \\server\share */
  else { wcscpy(out, L"\\\\?\\"); wcscpy(out + 4, full); }
  free(full);
  return out;
}

/* the last separator of a path of fic_win_fs_wide that has a name before it, or NULL */
static wchar_t *fic_win_fs_up(wchar_t *w) {
  wchar_t *s = wcsrchr(w, L'\\');
  return s == NULL || s == w || s[-1] == L':' || s[-1] == L'\\' || s[-1] == L'?' ? NULL : s;
}

/* nothing is at w: ENOTDIR when a file is where a directory must be above it, else ENOENT */
static int fic_win_fs_above(wchar_t *w) {
  wchar_t *s = fic_win_fs_up(w);
  unsigned long a;
  int e;
  if (s == NULL) return ENOENT;
  *s = 0;
  a = GetFileAttributesW(w);
  e = a == 0xFFFFFFFFul ? fic_win_fs_above(w) : (a & FIC_WIN_DIR) ? ENOENT : ENOTDIR;
  *s = L'\\';
  return e;
}

/* free w, set errno for the Windows error e of a call with it; -1 */
static int fic_win_fs_fail(wchar_t *w, unsigned long e) {
  int no = e == 2 || e == 3 ? fic_win_fs_above(w) : fic_win_fs_errno(e);
  free(w);
  errno = no;
  return -1;
}
static int fic_win_fs_refuse(wchar_t *w, int no) { free(w); errno = no; return -1; }

static int fic_win_fs_isdir(const wchar_t *w) {
  unsigned long a = GetFileAttributesW(w);
  return a != 0xFFFFFFFFul && (a & FIC_WIN_DIR) != 0;
}

static void *fic_win_fs_handle(const wchar_t *w, unsigned long access, unsigned long how, unsigned long flags, unsigned long *e) {
  unsigned long ms = 1;
  void *h;
  do {
    h = CreateFileW(w, access, 7, NULL, how, flags, NULL);                             /* 7: FILE_SHARE_READ, WRITE, DELETE */
    *e = GetLastError();
  } while (h == FIC_WIN_NOFILE && fic_win_fs_again(*e, &ms));
  return h;
}

/* ---- stat ---- */

struct fic_win_fs_stat { int st_mode; int64_t st_size; struct timespec st_mtim; };

/* BY_HANDLE_FILE_INFORMATION: 13 words: attributes, 3 times, volume, size (high, low), links, the file's number (high, low) */
typedef struct { unsigned long v[13]; int link; } fic_win_fs_info;

static int fic_win_fs_fstat(int fd, struct fic_win_fs_stat *st) {
  void *h = (void *)(intptr_t)fd;
  unsigned long v[13];
  int64_t t;
  st->st_mode = S_IFCHR | 0644; st->st_size = 0; st->st_mtim.tv_sec = 0; st->st_mtim.tv_nsec = 0;
  if (GetFileType(h) != 1 || !GetFileInformationByHandle(h, (struct _BY_HANDLE_FILE_INFORMATION *)v)) return 0;       /* 1: FILE_TYPE_DISK */
  st->st_mode = (v[0] & FIC_WIN_DIR) ? S_IFDIR | 0755 : (v[0] & FIC_WIN_RO) ? S_IFREG | 0444 : S_IFREG | 0644;
  st->st_size = (int64_t)(((uint64_t)v[8] << 32) | v[9]);
  t = (int64_t)(((uint64_t)v[6] << 32) | v[5]) - 116444736000000000LL;                 /* 100 ns since 1970 */
  st->st_mtim.tv_sec = (time_t)(t >= 0 ? t / 10000000 : -((-t + 9999999) / 10000000));   /* rounded down */
  st->st_mtim.tv_nsec = (long)(t - (int64_t)st->st_mtim.tv_sec * 10000000) * 100;
  return 0;
}

static int fic_win_fs_stat(const char *path, struct fic_win_fs_stat *st) {
  int slash, dev;
  unsigned long e;
  void *h;
  wchar_t *w = fic_win_fs_wide(path, 0, &slash, &dev);
  if (w == NULL) return -1;
  h = fic_win_fs_handle(w, 0x80, 3, FIC_WIN_BACKUP, &e);                               /* FILE_READ_ATTRIBUTES, OPEN_EXISTING */
  if (h == FIC_WIN_NOFILE) return fic_win_fs_fail(w, e);
  fic_win_fs_fstat((int)(intptr_t)h, st);
  CloseHandle(h);
  if (slash && !S_ISDIR(st->st_mode)) return fic_win_fs_refuse(w, ENOTDIR);
  free(w);
  return 0;
}

/* what is at w itself (a link is not followed): 0, or the Windows error */
static unsigned long fic_win_fs_look(const wchar_t *w, fic_win_fs_info *i) {
  unsigned long e, tag[2] = { 0, 0 };
  void *h = fic_win_fs_handle(w, 0x80, 3, FIC_WIN_LINK, &e);
  if (h == FIC_WIN_NOFILE) return e;
  e = GetFileInformationByHandle(h, (struct _BY_HANDLE_FILE_INFORMATION *)i->v) ? 0 : GetLastError();
  i->link = (i->v[0] & 0x400) && GetFileInformationByHandleEx(h, 9, tag, sizeof tag) && (tag[1] == 0xA000000Cul || tag[1] == 0xA0000003ul);   /* a symbolic link, a junction */
  CloseHandle(h);
  return e;
}

/* ---- open, read, write, close ---- */

static int fic_win_fs_open(const char *path, int flags, ...) {
  int make = (flags & O_CREAT) != 0, slash, dev;
  unsigned long e;
  void *h;
  wchar_t *w = fic_win_fs_wide(path, make, &slash, &dev);
  if (w == NULL) return -1;
  if (make && slash) {                               /* "d/" names a directory */
    wchar_t *s = fic_win_fs_up(w);
    int there = fic_win_fs_isdir(w) || s == NULL;
    if (!there) { *s = 0; there = fic_win_fs_isdir(w); *s = L'\\'; }                    /* or would, in the directory above */
    return fic_win_fs_refuse(w, there ? EISDIR : fic_win_fs_above(w));
  }
  if (!make) h = fic_win_fs_handle(w, 0x80000000ul, 3, FIC_WIN_BACKUP, &e);            /* GENERIC_READ */
  else h = fic_win_fs_handle(w, (flags & O_APPEND) ? 0x100004ul : 0x40000000ul, dev ? 3 : 4, 0x80, &e);   /* FILE_APPEND_DATA | SYNCHRONIZE, GENERIC_WRITE; OPEN_ALWAYS */
  if (h == FIC_WIN_NOFILE) return e == 5 && make && fic_win_fs_isdir(w) ? fic_win_fs_refuse(w, EISDIR) : fic_win_fs_fail(w, e);
  if (slash) {
    struct fic_win_fs_stat st;
    fic_win_fs_fstat((int)(intptr_t)h, &st);
    if (!S_ISDIR(st.st_mode)) { CloseHandle(h); return fic_win_fs_refuse(w, ENOTDIR); }
  }
  /* not CREATE_ALWAYS: that is refused for a hidden file, and changes the attributes of any other */
  if (make && !dev && (flags & O_TRUNC) && e == 183 && !SetEndOfFile(h)) { e = GetLastError(); CloseHandle(h); return fic_win_fs_fail(w, e); }
  free(w);
  return (int)(intptr_t)h;
}

#define FIC_WIN_FS_MAX ((size_t)32 << 20)            /* of one call: old servers refuse more than 64 MB */

static int64_t fic_win_fs_read(int fd, void *p, size_t n) {
  unsigned long got = 0, e;
  if (ReadFile((void *)(intptr_t)fd, p, (unsigned long)(n > FIC_WIN_FS_MAX ? FIC_WIN_FS_MAX : n), &got, NULL)) return (int64_t)got;
  e = GetLastError();
  if (e == 38 || e == 109) return 0;                 /* the end of the file; of a pipe */
  errno = fic_win_fs_errno(e);
  return -1;
}
static int64_t fic_win_fs_write(int fd, const void *p, size_t n) {
  unsigned long got = 0;
  if (!WriteFile((void *)(intptr_t)fd, p, (unsigned long)(n > FIC_WIN_FS_MAX ? FIC_WIN_FS_MAX : n), &got, NULL)) { errno = fic_win_fs_errno(GetLastError()); return -1; }
  if (got == 0) { errno = ENOSPC; return -1; }
  return (int64_t)got;
}
static int fic_win_fs_close(int fd) { CloseHandle((void *)(intptr_t)fd); return 0; }

/* ---- directories ---- */

struct fic_win_fs_dirent { char d_name[784]; };      /* 260 characters of UTF-16 */
typedef struct {
  void *h;
  int have;                                          /* `data` holds an entry that was not given yet */
  struct fic_win_fs_dirent ent;
  union { unsigned long w[148]; wchar_t s[296]; } data;                               /* WIN32_FIND_DATAW: the name is at byte 44 */
} fic_win_fs_DIR;

static fic_win_fs_DIR *fic_win_fs_opendir(const char *path) {
  int slash, dev;
  unsigned long e;
  size_t n;
  fic_win_fs_info i;
  fic_win_fs_DIR *d;
  wchar_t *w = fic_win_fs_wide(path, 0, &slash, &dev), *q;
  if (w == NULL) return NULL;
  if (dev) { fic_win_fs_refuse(w, ENOTDIR); return NULL; }
  e = fic_win_fs_look(w, &i);
  if (e != 0) { fic_win_fs_fail(w, e); return NULL; }
  if (!(i.v[0] & FIC_WIN_DIR)) { fic_win_fs_refuse(w, ENOTDIR); return NULL; }
  n = wcslen(w);
  q = (wchar_t *)fic_fs_alloc((n + 3) * sizeof *q);
  wcscpy(q, w);
  wcscpy(q + n, w[n - 1] == L'\\' ? L"*" : L"\\*");
  d = (fic_win_fs_DIR *)fic_fs_alloc(sizeof *d);
  d->h = FindFirstFileExW(q, 1, &d->data, 0, NULL, 2);                                 /* FindExInfoBasic, FIND_FIRST_EX_LARGE_FETCH */
  e = GetLastError();
  free(q);
  d->have = d->h != FIC_WIN_NOFILE;
  if (!d->have && e != 2) { free(d); fic_win_fs_fail(w, e); return NULL; }             /* 2: the root of an empty disk */
  free(w);
  return d;
}

static struct fic_win_fs_dirent *fic_win_fs_readdir(fic_win_fs_DIR *d) {
  if (!d->have) {
    if (d->h == FIC_WIN_NOFILE) return NULL;
    if (!FindNextFileW(d->h, (struct _WIN32_FIND_DATAW *)&d->data)) {
      unsigned long e = GetLastError();
      if (e != 18) errno = fic_win_fs_errno(e);      /* ERROR_NO_MORE_FILES */
      return NULL;
    }
  }
  d->have = 0;
  if (WideCharToMultiByte(65001u, 0, d->data.s + 22, -1, d->ent.d_name, (int)sizeof d->ent.d_name, NULL, NULL) == 0) d->ent.d_name[0] = 0;   /* half a surrogate pair: U+FFFD */
  return &d->ent;
}
static int fic_win_fs_closedir(fic_win_fs_DIR *d) {
  if (d->h != FIC_WIN_NOFILE) FindClose(d->h);
  free(d);
  return 0;
}

static int fic_win_fs_mkdir(const char *path) {
  int slash, dev;
  unsigned long e;
  wchar_t *w = fic_win_fs_wide(path, 1, &slash, &dev);
  if (w == NULL) return -1;
  if (dev) return fic_win_fs_refuse(w, EEXIST);
  if (CreateDirectoryW(w, NULL)) { free(w); return 0; }
  e = GetLastError();
  if (e == 5 && GetFileAttributesW(w) != 0xFFFFFFFFul) e = 183;                         /* C:\ */
  return fic_win_fs_fail(w, e);
}

/* the directory and the missing ones above it: 0, or the Windows error */
static unsigned long fic_win_fs_make_all(wchar_t *w) {
  wchar_t *s = wcsrchr(w, L'\\'), dev[16];
  unsigned long e;
  dev[0] = 0;
  if (s != NULL && s[1] != 0 && GetFullPathNameW(s + 1, 16, dev, NULL) < 16 && wcsncmp(dev, L"\\\\.\\", 4) == 0) return 87;    /* CON/x: EINVAL */
  if (CreateDirectoryW(w, NULL)) return 0;
  e = GetLastError();
  if (fic_win_fs_isdir(w)) return 0;
  if (e != 3 || (s = fic_win_fs_up(w)) == NULL) return e;
  *s = 0;
  e = fic_win_fs_make_all(w);
  *s = L'\\';
  if (e != 0) return e == 183 ? 267 : e;             /* a file is in the way */
  if (CreateDirectoryW(w, NULL)) return 0;
  e = GetLastError();
  return fic_win_fs_isdir(w) ? 0 : e;
}
static int fic_win_fs_mkdir_all(const char *path) {
  int slash, dev;
  unsigned long e;
  wchar_t *w = fic_win_fs_wide(path, 1, &slash, &dev);
  if (w == NULL) return -1;
  if (dev) return fic_win_fs_refuse(w, EEXIST);
  e = fic_win_fs_make_all(w);
  if (e != 0) return fic_win_fs_fail(w, e);
  free(w);
  return 0;
}

/* ---- remove, rename ---- */

/* removes what is at w (a link itself; an empty directory): 0, or the Windows error */
static unsigned long fic_win_fs_drop(const wchar_t *w, unsigned long attr) {
  unsigned long e, how = 1 | 2 | 0x10;               /* FILE_DISPOSITION_DELETE, _POSIX_SEMANTICS (the name goes at once), _IGNORE_READONLY_ATTRIBUTE */
  unsigned char yes = 1;
  void *h = fic_win_fs_handle(w, 0x10000, 3, FIC_WIN_LINK, &e);                         /* DELETE */
  if (h == FIC_WIN_NOFILE) return e;
  e = SetFileInformationByHandle(h, 21, &how, sizeof how) ? 0 : GetLastError();         /* FileDispositionInfoEx */
  if (e != 0 && e != 145) {                          /* before Windows 10 1809, FAT, some servers */
    if (attr & FIC_WIN_RO) SetFileAttributesW(w, attr & ~FIC_WIN_RO);
    e = SetFileInformationByHandle(h, 4, &yes, sizeof yes) ? 0 : GetLastError();        /* FileDispositionInfo */
    if (e != 0 && (attr & FIC_WIN_RO)) SetFileAttributesW(w, attr);
  }
  CloseHandle(h);
  return e;
}

static int fic_win_fs_remove(const char *path, int dir) {
  int slash, dev;
  unsigned long e;
  fic_win_fs_info i;
  wchar_t *w = fic_win_fs_wide(path, 0, &slash, &dev);
  if (w == NULL) return -1;
  if (dev) return fic_win_fs_refuse(w, dir ? ENOTDIR : EACCES);
  e = fic_win_fs_look(w, &i);
  if (e == 0) {
    int isdir = (i.v[0] & FIC_WIN_DIR) && !i.link;
    if (dir != isdir) return fic_win_fs_refuse(w, dir ? ENOTDIR : EISDIR);
    if (!dir && slash) return fic_win_fs_refuse(w, ENOTDIR);
    e = fic_win_fs_drop(w, i.v[0]);
  }
  if (e != 0) return fic_win_fs_fail(w, e);
  free(w);
  return 0;
}
static int fic_win_fs_unlink(const char *path) { return fic_win_fs_remove(path, 0); }
static int fic_win_fs_rmdir(const char *path) { return fic_win_fs_remove(path, 1); }

/* a onto the file b, at once and also when b is open or read-only; 0, or the Windows error */
static unsigned long fic_win_fs_replace(const wchar_t *a, const wchar_t *b) {
  typedef struct { unsigned long flags; void *root; unsigned long len; wchar_t name[1]; } info;                     /* FILE_RENAME_INFO */
  size_t n = wcslen(b), size = sizeof(info) + n * sizeof *b;
  unsigned long e;
  info *r;
  void *h = fic_win_fs_handle(a, 0x10000, 3, FIC_WIN_LINK, &e);
  if (h == FIC_WIN_NOFILE) return e;
  r = (info *)fic_fs_alloc(size);
  r->flags = 1 | 2 | 0x40;                           /* FILE_RENAME_REPLACE_IF_EXISTS, _POSIX_SEMANTICS, _IGNORE_READONLY_ATTRIBUTE */
  r->root = NULL; r->len = (unsigned long)(n * sizeof *b);
  memcpy(r->name, b, (n + 1) * sizeof *b);
  e = SetFileInformationByHandle(h, 22, r, (unsigned long)size) ? 0 : GetLastError();   /* FileRenameInfoEx */
  free(r);
  CloseHandle(h);
  return e;
}

static const wchar_t *fic_win_fs_bare(const wchar_t *w) { return wcsncmp(w, L"\\\\?\\", 4) == 0 ? w + 4 : w; }

static int fic_win_fs_rename(const char *from, const char *to) {
  int sa, sb, dev, adir, bdir = 0, there;
  unsigned long e, ms = 1;
  size_t na, nb;
  fic_win_fs_info ia, ib;
  const wchar_t *pa, *pb;
  wchar_t *a = fic_win_fs_wide(from, 0, &sa, &dev), *b;
  if (a == NULL) return -1;
  if (dev) return fic_win_fs_refuse(a, EACCES);
  e = fic_win_fs_look(a, &ia);
  if (e != 0) return fic_win_fs_fail(a, e);
  adir = (ia.v[0] & FIC_WIN_DIR) && !ia.link;
  if (sa && !adir) return fic_win_fs_refuse(a, ENOTDIR);
  b = fic_win_fs_wide(to, 1, &sb, &dev);
  if (b == NULL) { e = (unsigned long)errno; return fic_win_fs_refuse(a, (int)e); }
  if (dev) { free(b); return fic_win_fs_refuse(a, EACCES); }
  pa = fic_win_fs_bare(a); pb = fic_win_fs_bare(b);                                   /* only a long one has the prefix */
  na = wcslen(pa); nb = wcslen(pb);
  there = fic_win_fs_look(b, &ib) == 0;
  if (there && ib.v[4] == ia.v[4] && ib.v[11] == ia.v[11] && ib.v[12] == ia.v[12]) {      /* the same file */
    if (wcscmp(pa, pb) == 0 || CompareStringOrdinal(pa, (int)na, pb, (int)nb, 1) != 2) { free(b); free(a); return 0; }
    there = 0;                                       /* "a" to "A" */
  } else if (there) {
    bdir = (ib.v[0] & FIC_WIN_DIR) && !ib.link;
    if (adir != bdir) { free(b); return fic_win_fs_refuse(a, adir ? ENOTDIR : EISDIR); }
  }
  if (sb && !adir) { free(b); return fic_win_fs_refuse(a, ENOTDIR); }
  if (adir && nb > na && pb[na] == L'\\' && CompareStringOrdinal(pa, (int)na, pb, (int)na, 1) == 2) { free(b); return fic_win_fs_refuse(a, EINVAL); }   /* into itself */
  if (bdir) {                                        /* an empty directory is replaced */
    e = fic_win_fs_drop(b, ib.v[0]);
    if (e != 0) { free(a); return fic_win_fs_fail(b, e); }
  }
  e = there && !bdir ? fic_win_fs_replace(a, b) : 1;
  if (e != 0 && e != 17) {
    if (there && !bdir && (ib.v[0] & FIC_WIN_RO)) SetFileAttributesW(b, ib.v[0] & ~FIC_WIN_RO);
    do e = MoveFileExW(a, b, there && !bdir ? 1 : 0) ? 0 : GetLastError(); while (fic_win_fs_again(e, &ms));         /* MOVEFILE_REPLACE_EXISTING; never a copy */
    if (e != 0 && there && !bdir && (ib.v[0] & FIC_WIN_RO)) SetFileAttributesW(b, ib.v[0]);
    if (e != 0 && bdir) CreateDirectoryW(b, NULL);
  }
  if (e == 5 && there && !bdir) {                    /* also the answer when another program holds b */
    unsigned long e2;
    void *h = CreateFileW(b, 0x10000, 7, NULL, 3, FIC_WIN_LINK, NULL);
    e2 = GetLastError();
    if (h != FIC_WIN_NOFILE) CloseHandle(h); else if (e2 == 32) e = 32;
  }
  free(a);
  if (e != 0) return fic_win_fs_fail(b, e);
  free(b);
  return 0;
}
#endif /* _WIN32 */
#endif /* FIC_WIN_FS_H */
