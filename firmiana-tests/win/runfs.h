/* runfs.h -- WIN-C: the part of runcase.c for programs that use files (fscases.py). Lines of cases\NAME.txt (paths are UTF-8, below the case's
 * folder out\fx\NAME, where the program runs; `|` ends a path when something follows):
 *   fixture                         the folder is made anew; after the run what it holds is appended to out\NAME.out (the line "---- tree",
 *                                   then NAME dir | NAME link | NAME file SIZE FNV-1a, sorted by the bytes of the names)
 *   dir P, file P|HEX, link P|TARGET, junction P|TARGET, mtime P|N (100 ns since 1970), readonly P, hidden P
 *   raw P|U+HEX,U+HEX..             an empty file in P whose name has these UTF-16 units
 *   deny P|read or write            that right is taken from everyone (an access control entry), and given back after the run
 *   hold P|alone or share           this program has P open while the other one runs
 *   need icu | noicu | smalldisk    (smalldisk: %FIRMIANA_SMALL_DISK% is a folder on a disk with less than 4 MB free, and the case runs there)
 *   reader out|err N                that stream is a pipe; its reader takes N bytes, which go to the output file, and closes it
 * What this user or Windows cannot do skips the case: exit code 77 and out\NAME.skip with the reason (check.c prints SKIP). */
#include <winioctl.h>
#include <aclapi.h>

static wchar_t fx_root[600];                       /* \\?\C:\...\out\fx\NAME */
static HANDLE fx_held[16];
static int fx_nheld, fx_on;
static char fx_denied[16][600], fx_name[200];
static int fx_ndenied;
static ACL *fx_old[16];
static PSECURITY_DESCRIPTOR fx_sd[16];

static int fx_rights(int k, DWORD mask);
static void fx_skip(const char *why, unsigned long err) {
  char p[300];
  FILE *f;
  int k;
  for (k = 0; k < fx_ndenied; k++) if (fx_old[k] != NULL) fx_rights(k, 0);
  snprintf(p, sizeof p, "out\\%s.skip", fx_name);
  f = fopen(p, "wb");
  if (err != 0) fprintf(f, "%s (error %lu)\n", why, err); else fprintf(f, "%s\n", why);
  fclose(f);
  ExitProcess(77);
}
static void fx_die(const char *what, const char *p) {
  fprintf(stderr, "%s %s: error %lu\n", what, p, GetLastError());
  ExitProcess(2);
}
static void fx_wide(const char *u, wchar_t *w, int cap) { if (MultiByteToWideChar(CP_UTF8, 0, u, -1, w, cap) == 0) fx_die("path", u); }
static wchar_t *fx_path(const char *p) {
  static wchar_t w[4][1200];
  static int at;
  wchar_t *r = w[at++ & 3], *c;
  wcscpy(r, fx_root); wcscat(r, L"\\");
  fx_wide(p, r + wcslen(r), 500);
  for (c = r; *c != 0; c++) if (*c == L'/') *c = L'\\';
  return r;
}

/* remove w and what is in it; a link is removed, not followed */
static void fx_remove(const wchar_t *w) {
  DWORD a = GetFileAttributesW(w);
  if (a == INVALID_FILE_ATTRIBUTES) return;
  SetFileAttributesW(w, FILE_ATTRIBUTE_NORMAL);
  if (!(a & FILE_ATTRIBUTE_DIRECTORY)) { DeleteFileW(w); return; }
  if (!(a & FILE_ATTRIBUTE_REPARSE_POINT)) {
    WIN32_FIND_DATAW d;
    size_t n = wcslen(w);
    wchar_t *q = (wchar_t *)malloc((n + 300) * sizeof *q);
    HANDLE h;
    wcscpy(q, w); wcscpy(q + n, L"\\*");
    h = FindFirstFileW(q, &d);
    if (h != INVALID_HANDLE_VALUE) {
      do if (wcscmp(d.cFileName, L".") != 0 && wcscmp(d.cFileName, L"..") != 0) { wcscpy(q + n + 1, d.cFileName); fx_remove(q); } while (FindNextFileW(h, &d));
      FindClose(h);
    }
    free(q);
  }
  RemoveDirectoryW(w);
}

static char **fx_lines;
static size_t fx_nlines, fx_clines;
static void fx_tree(const wchar_t *w, const char *rel) {
  WIN32_FIND_DATAW d;
  size_t n = wcslen(w);
  wchar_t *q = (wchar_t *)malloc((n + 300) * sizeof *q);
  HANDLE h;
  wcscpy(q, w); wcscpy(q + n, L"\\*");
  h = FindFirstFileW(q, &d);
  if (h == INVALID_HANDLE_VALUE) { free(q); return; }
  do {
    char name[900], *line;
    size_t r = strlen(rel);
    if (wcscmp(d.cFileName, L".") == 0 || wcscmp(d.cFileName, L"..") == 0) continue;
    WideCharToMultiByte(CP_UTF8, 0, d.cFileName, -1, name, sizeof name, NULL, NULL);
    line = (char *)malloc(r + strlen(name) + 80);
    sprintf(line, "%s%s", rel, name);
    wcscpy(q + n + 1, d.cFileName);
    if (d.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) strcat(line, " link");
    else if (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      char *sub = (char *)malloc(strlen(line) + 2);
      sprintf(sub, "%s/", line);
      fx_tree(q, sub);
      free(sub);
      strcat(line, " dir");
    } else {
      HANDLE f = CreateFileW(q, GENERIC_READ, 7, NULL, OPEN_EXISTING, 0, NULL);
      unsigned long long size = 0, fnv = 14695981039346656037ull;
      static unsigned char b[65536];
      DWORD k, i;
      if (f == INVALID_HANDLE_VALUE) strcat(line, " file unreadable");
      else {
        while (ReadFile(f, b, sizeof b, &k, NULL) && k != 0) { size += k; for (i = 0; i < k; i++) fnv = (fnv ^ b[i]) * 1099511628211ull; }
        CloseHandle(f);
        sprintf(line + strlen(line), " file %llu %016llx", size, fnv);
      }
    }
    if (fx_nlines == fx_clines) fx_lines = (char **)realloc(fx_lines, (fx_clines = fx_clines * 2 + 64) * sizeof *fx_lines);
    fx_lines[fx_nlines++] = line;
  } while (FindNextFileW(h, &d));
  FindClose(h);
  free(q);
}

/* take the rights away from everyone, for p and what is in it (an ACE that denies goes first), or restore the old list */
static int fx_rights(int k, DWORD mask) {
  wchar_t *w = fx_path(fx_denied[k]) + 4;            /* not \\?\: this call refuses it */
  EXPLICIT_ACCESSW a;
  SID everyone = { SID_REVISION, 1, SECURITY_WORLD_SID_AUTHORITY, { SECURITY_WORLD_RID } };
  ACL *now;
  DWORD e;
  if (mask == 0) return SetNamedSecurityInfoW(w, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, fx_old[k], NULL) == 0;
  if (GetNamedSecurityInfoW(w, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, &fx_old[k], NULL, &fx_sd[k]) != 0) return 0;
  memset(&a, 0, sizeof a);
  a.grfAccessPermissions = mask; a.grfAccessMode = DENY_ACCESS; a.grfInheritance = SUB_CONTAINERS_AND_OBJECTS_INHERIT;
  a.Trustee.TrusteeForm = TRUSTEE_IS_SID; a.Trustee.ptstrName = (wchar_t *)&everyone;
  if (SetEntriesInAclW(1, &a, fx_old[k], &now) != 0) return 0;
  e = SetNamedSecurityInfoW(w, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, now, NULL);
  LocalFree(now);
  return e == 0;
}
/* the right is gone: a user with the right to ignore it (an administrator's backup right), Wine */
static int fx_is_denied(const char *p, int read) {
  wchar_t w[1300];
  HANDLE h;
  wcscpy(w, fx_path(p));
  if (!read) wcscat(w, L"\\a-new-file");
  h = CreateFileW(w, read ? GENERIC_READ : GENERIC_WRITE, 7, NULL, read ? OPEN_EXISTING : CREATE_NEW, 0, NULL);
  if (h == INVALID_HANDLE_VALUE) return 1;           /* ERROR_ACCESS_DENIED; Wine says ERROR_FILE_NOT_FOUND for the folder */
  CloseHandle(h);
  if (!read) DeleteFileW(w);
  return 0;
}

static void fx_junction(const wchar_t *w, const wchar_t *target) {
  struct { DWORD tag; WORD len, zero, so, sl, po, pl; wchar_t path[1400]; } r;
  wchar_t sub[700];
  DWORD k;
  HANDLE h;
  swprintf(sub, 700, L"\\??\\%ls", target + 4);      /* target: \\?\C:\... */
  memset(&r, 0, sizeof r);
  r.tag = IO_REPARSE_TAG_MOUNT_POINT;
  r.sl = (WORD)(wcslen(sub) * 2); r.po = (WORD)(r.sl + 2); r.pl = (WORD)(wcslen(target + 4) * 2);
  wcscpy(r.path, sub); wcscpy(r.path + wcslen(sub) + 1, target + 4);
  r.len = (WORD)(8 + r.sl + 2 + r.pl + 2);
  if (!CreateDirectoryW(w, NULL)) fx_die("junction", "folder");
  h = CreateFileW(w, GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE || !DeviceIoControl(h, FSCTL_SET_REPARSE_POINT, &r, r.len + 8, NULL, 0, &k, NULL)) fx_skip("this disk has no junctions", GetLastError());
  CloseHandle(h);
}

/* one line of the case; 1: it was one of these */
static int fx_line(const char *key, char *v) {
  char *more = strchr(v, '|');
  if (strcmp(key, "need") == 0) {
    HMODULE icu = LoadLibraryExA("icu.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (strcmp(v, "icu") == 0 && icu == NULL) fx_skip("this Windows has no icu.dll (it comes with Windows 10 1903)", 0);
    if (strcmp(v, "noicu") == 0 && icu != NULL) fx_skip("this Windows has icu.dll, so its absence cannot be tested", 0);
    if (strcmp(v, "smalldisk") == 0) {
      const char *d = getenv("FIRMIANA_SMALL_DISK");
      if (d == NULL || *d == 0) fx_skip("needs a disk with less than 4 MB free: set FIRMIANA_SMALL_DISK to a folder on one", 0);
      fx_wide(d, fx_root, 400);
      fx_on = 2;
    }
    return 1;
  }
  if (strcmp(key, "fixture") == 0) {
    wchar_t w[600];
    char p[300];
    CreateDirectoryA("out\\fx", NULL);
    snprintf(p, sizeof p, "out\\fx\\%s", fx_name);
    fx_wide(p, w, 600);
    wcscpy(fx_root, L"\\\\?\\");
    GetFullPathNameW(w, 590, fx_root + 4, NULL);
    fx_remove(fx_root);
    if (!CreateDirectoryW(fx_root, NULL)) fx_die("fixture", fx_name);
    fx_on = 1;
    return 1;
  }
  if (!fx_on) return 0;
  if (more != NULL) *more++ = 0;
  if (strcmp(key, "dir") == 0) { if (!CreateDirectoryW(fx_path(v), NULL)) fx_die("dir", v); }
  else if (strcmp(key, "file") == 0) {
    HANDLE h = CreateFileW(fx_path(v), GENERIC_WRITE, 0, NULL, CREATE_NEW, 0, NULL);
    DWORD k;
    if (h == INVALID_HANDLE_VALUE) fx_die("file", v);
    for (; more[0] != 0 && more[1] != 0; more += 2) { char x[3] = { more[0], more[1], 0 }; unsigned char b = (unsigned char)strtoul(x, NULL, 16); WriteFile(h, &b, 1, &k, NULL); }
    CloseHandle(h);
  } else if (strcmp(key, "link") == 0) {
    wchar_t t[600];
    DWORD a;
    fx_wide(more, t, 600);
    a = GetFileAttributesW(fx_path(more));
    if (!CreateSymbolicLinkW(fx_path(v), t, 2 | (a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0)))
      fx_skip("this user may not make symbolic links (Windows allows it with the developer mode or to administrators)", GetLastError());
  } else if (strcmp(key, "junction") == 0) fx_junction(fx_path(v), fx_path(more));
  else if (strcmp(key, "mtime") == 0) {
    HANDLE h = CreateFileW(fx_path(v), FILE_WRITE_ATTRIBUTES, 7, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    long long t = _strtoi64(more, NULL, 10) + 116444736000000000LL;
    if (h == INVALID_HANDLE_VALUE || !SetFileTime(h, NULL, NULL, (FILETIME *)&t)) fx_die("mtime", v);
    CloseHandle(h);
  } else if (strcmp(key, "readonly") == 0) { if (!SetFileAttributesW(fx_path(v), FILE_ATTRIBUTE_READONLY)) fx_die("readonly", v); }
  else if (strcmp(key, "hidden") == 0) { if (!SetFileAttributesW(fx_path(v), FILE_ATTRIBUTE_HIDDEN)) fx_die("hidden", v); }
  else if (strcmp(key, "raw") == 0) {
    wchar_t *w = fx_path(v), *e = w + wcslen(w);
    HANDLE h;
    *e++ = L'\\';
    for (;;) { *e++ = (wchar_t)strtoul(more + 2, &more, 16); if (*more != ',') break; more++; }
    *e = 0;
    h = CreateFileW(w, GENERIC_WRITE, 0, NULL, CREATE_NEW, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) fx_skip("this disk refuses names that are not valid UTF-16", GetLastError());
    CloseHandle(h);
  } else if (strcmp(key, "deny") == 0) {
    int read = strcmp(more, "read") == 0;
    strcpy(fx_denied[fx_ndenied++], v);
    if (!fx_rights(fx_ndenied - 1, read ? FILE_READ_DATA : FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY | FILE_DELETE_CHILD | DELETE) || !fx_is_denied(v, read))
      fx_skip("rights cannot be taken away on this disk or from this user", 0);
  } else if (strcmp(key, "hold") == 0) {
    HANDLE h = CreateFileW(fx_path(v), GENERIC_READ | GENERIC_WRITE, strcmp(more, "alone") == 0 ? 0 : 7, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) fx_die("hold", v);
    fx_held[fx_nheld++] = h;
  } else return 0;
  return 1;
}

/* the folder the program runs in, or NULL (here) */
static const wchar_t *fx_cwd(void) { return fx_on == 0 ? NULL : fx_on == 2 ? fx_root : fx_root + 4; }

static void fx_after(const char *out) {
  size_t i;
  FILE *f;
  int k;
  for (k = 0; k < fx_nheld; k++) CloseHandle(fx_held[k]);
  for (k = 0; k < fx_ndenied; k++) fx_rights(k, 0);
  if (fx_on != 1) return;
  fx_tree(fx_root, "");
  qsort(fx_lines, fx_nlines, sizeof *fx_lines, by_line);
  f = fopen(out, "ab");
  fputs("---- tree\n", f);
  for (i = 0; i < fx_nlines; i++) fprintf(f, "%s\n", fx_lines[i]);
  fclose(f);
  fx_remove(fx_root);
}

/* ---- a reader that goes away ---- */
static HANDLE rd_pipe, rd_file;
static DWORD rd_max;
static int rd_err;
static DWORD WINAPI rd_run(void *a) {
  char b[4096];
  DWORD k, w;
  (void)a;
  while (rd_max != 0 && ReadFile(rd_pipe, b, rd_max < sizeof b ? rd_max : sizeof b, &k, NULL) && k != 0) { WriteFile(rd_file, b, k, &w, NULL); rd_max -= k; }
  CloseHandle(rd_pipe);
  return 0;
}
