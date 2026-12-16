/* t5_win_zip.c (WIN-D2, docs/notes/WIN-D.md): the paths and files of a package that t5_http.c unpacks on Windows. Empty on other systems.
   Windows reads more in a path than Linux: \ separates, C: is a drive, x:y a second stream of x, NUL.elm a device, and "a." is a. */
#ifdef _WIN32
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "t5_win.h"

/* the part before the first dot, without the spaces at its end, is what Windows compares; also COM and LPT with a raised 1, 2 or 3 */
static int device(const char *s, size_t n) {
  static const char *const names[] = { "con", "prn", "aux", "nul", "conin$", "conout$" };
  size_t i;
  for (i = 0; i < n; i++) if (s[i] == '.') n = i;
  while (n && s[n - 1] == ' ') n--;
  for (i = 0; i < sizeof names / sizeof *names; i++) if (n == strlen(names[i]) && _strnicmp(s, names[i], n) == 0) return 1;
  if (n < 4 || (_strnicmp(s, "com", 3) != 0 && _strnicmp(s, "lpt", 3) != 0)) return 0;
  return (n == 4 && s[3] >= '0' && s[3] <= '9') || (n == 5 && s[3] == '\xc2' && (s[4] == '\xb9' || s[4] == '\xb2' || s[4] == '\xb3'));
}

const char *t5_win_zip_refuses(const char *path) {
  const char *p, *e;
  if (*path == '/' || *path == '\\') return "it is absolute";
  if (path[0] && path[1] == ':') return "it has a drive";
  for (p = path; *p; p++) {
    if (*p == ':') return "it has a `:`";
    if (*p == '\\') return "it has a `\\`";
    if ((unsigned char)*p < 32 || strchr("<>\"|?*", *p)) return "it has a character that no name has on Windows";
  }
  for (p = path; *p; p = *e ? e + 1 : e) {
    e = p + strcspn(p, "/");
    if (e - p == 2 && p[0] == '.' && p[1] == '.') return "it has `..`";
    if (e - p == 1 && *p == '.') continue;
    if (e > p && (e[-1] == '.' || e[-1] == ' ')) return "a name ends with a dot or a space";
    if (device(p, (size_t)(e - p))) return "it names a device";
  }
  return NULL;
}

/* path: one that t5_win_zip_refuses takes. Its folder and then the target, one name after the other: never above the package */
const char *t5_win_zip_link_refuses(const char *path, const char *target, size_t n) {
  size_t depth = 0, i, k;
  for (i = 0; path[i]; i++) if (path[i] == '/' && path[i + 1] != '/' && !(path[i + 1] == '.' && path[i + 2] == '/')) depth++;
  if (n && (*target == '/' || *target == '\\')) return "it is a link to an absolute path";
  for (i = 0; i < n; i += k + 1) {
    for (k = 0; i + k < n && target[i + k] != '/' && target[i + k] != '\\'; k++) if (target[i + k] == ':' || target[i + k] == 0) return "it is a link to a drive or a stream";
    if (k == 2 && memcmp(target + i, "..", 2) == 0) { if (depth-- == 0) return "it is a link out of the package"; }
    else if (k && !(k == 1 && target[i] == '.')) depth++;
  }
  return NULL;
}

int t5_win_mkdirs(const char *path) {
  t5_win_status st;
  char *up;
  size_t n = strlen(path);
  int r = 0;
  while (n && (path[n - 1] == '/' || path[n - 1] == '\\')) n--;
  up = t5_win_need(malloc(n + 1));
  memcpy(up, path, n); up[n] = 0;
  if (t5_win_stat(up, &st) == 0) { free(up); if (S_ISDIR(st.st_mode)) return 0; errno = ENOTDIR; return -1; }
  while (n && up[n - 1] != '/' && up[n - 1] != '\\') n--;
  if (n > 3) { char c = up[n - 1]; up[n - 1] = 0; r = t5_win_mkdirs(up); up[n - 1] = c; }
  if (r == 0 && t5_win_mkdir(up) != 0 && errno != EEXIST) r = -1;
  free(up);
  return r;
}

int t5_win_put(const char *path, const void *data, size_t n) {
  const char *p = data;
  int fd = t5_win_open(path, O_WRONLY | O_CREAT | O_TRUNC, 0666), e = 0;
  if (fd < 0) return -1;
  while (n) {
    int64_t k = t5_win_write(fd, p, n > 1 << 20 ? 1 << 20 : n);
    if (k <= 0) { e = k < 0 ? errno : EIO; break; }
    p += k; n -= (size_t)k;
  }
  if (t5_win_close(fd) != 0 && e == 0) e = errno;
  errno = e;
  return e ? -1 : 0;
}
#endif
