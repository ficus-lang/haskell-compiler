/* winnet.c (WIN-D2): t5_http.c alone, for both systems (libcurl or WinHTTP), run by winnet.py.
     fetch METHOD URL...   the answer of t5_http_fetch for each, one line: every byte that is not plain as \xx
     unzip FILE DEST       t5_http_zip_extract; prints "written" or the error
     names                 what t5_win_zip.c refuses (Windows)
     addroot FILE          the DER certificate becomes a root that this user trusts (Windows) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fic_ffi.h"
#include "t5_win.h"

int t5_http_fetch(const char *m, size_t mn, const char *u, size_t un, const char *h, size_t hn, fic_ffi_bytes_t *ok);
int t5_http_zip_extract(const char *dest, size_t dn, const uint8_t *d, size_t n, fic_str *err);

/* the runtime's builders: what they were given is kept */
static char *got;
static size_t got_n;
static void keep(const void *p, size_t n) { free(got); got = malloc(n + 1); if (n) memcpy(got, p, n); got[n] = 0; got_n = n; }
fic_ffi_bytes_t fic_ffi_bytes(const uint8_t *p, size_t n) { keep(p, n); return NULL; }
fic_str fic_ffi_string(const char *p, size_t n) { fic_str s; keep(p, n); memset(&s, 0, sizeof s); return s; }
fic_ffi_vec fic_ffi_vector_alloc(enum fic_el e, size_t n, void **data) { fic_ffi_vec v; (void)e; memset(&v, 0, sizeof v); *data = malloc(n + 1); return v; }
void fic_ffi_crash(const char *m) { fputs(m, stderr); exit(99); }

#ifdef _WIN32
#include <windows.h>
#include <wincrypt.h>

static int add_root(const char *file) {
  static BYTE b[65536];
  FILE *f = fopen(file, "rb");
  DWORD n = f ? (DWORD)fread(b, 1, sizeof b, f) : 0;
  HCERTSTORE s = CertOpenSystemStoreW(0, L"ROOT");
  int ok = n && s && CertAddEncodedCertificateToStore(s, X509_ASN_ENCODING, b, n, CERT_STORE_ADD_REPLACE_EXISTING, NULL);
  if (s) CertCloseStore(s, 0);
  puts(ok ? "added" : "not added");
  return !ok;
}

static int names(void) {
  static const char *const bad[] = { "/src/A.elm", "\\src\\A.elm", "C:/src/A.elm", "c:A.elm", "src/../../A.elm", "src/..", "src/A.elm:x", "src/A:B.elm", "src\\..\\A.elm", "src/NUL.elm",
    "src/con.elm", "src/Aux/A.elm", "src/prn", "src/COM1.elm", "src/lpt9.x.elm", "src/nul .elm", "src/COM\xc2\xb2.elm", "src/CONIN$", "src/a./A.elm", "src/a /A.elm", "src/.. /A.elm", "src/.../A.elm",
    "src/a?.elm", "src/a\nb.elm", NULL };
  static const char *const good[] = { "src/A.elm", "README.md", "src/Console.elm", "src/Nulls/Com10.elm", "src/COM.elm", "src/a.b.elm", "src/..a.elm", "src/\xce\xbb.elm", "src/Aux_.elm", "src/", "src//A.elm", NULL };
  static const struct { const char *path, *target; int bad; } links[] = { { "README.md", "docs/README.md", 0 }, { "src/a/B.elm", "../../README.md", 0 }, { "src/a/B.elm", "../../../x", 1 }, { "README.md", "../x", 1 },
    { "README.md", "/etc/passwd", 1 }, { "README.md", "C:\\x", 1 }, { "src/B.elm", "..\\..\\x", 1 }, { "README.md", "a/../../x", 1 }, { "README.md", "./LICENSE", 0 } };
  int i, wrong = 0, n = 0;
  for (i = 0; bad[i]; i++, n++) if (t5_win_zip_refuses(bad[i]) == NULL) { printf("FAIL taken: %s\n", bad[i]); wrong++; }
  for (i = 0; good[i]; i++, n++) if (t5_win_zip_refuses(good[i]) != NULL) { printf("FAIL refused: %s\n", good[i]); wrong++; }
  for (i = 0; i < 9; i++, n++) if ((t5_win_zip_link_refuses(links[i].path, links[i].target, strlen(links[i].target)) != NULL) != links[i].bad) { printf("FAIL link: %s -> %s\n", links[i].path, links[i].target); wrong++; }
  printf("names: %d, %d wrong\n", n, wrong);
  return wrong != 0;
}
#endif

int main(int argc, char **argv) {
  int i;
  size_t k;
  if (argc > 3 && strcmp(argv[1], "fetch") == 0) {
    for (i = 3; i < argc; i++) {
      fic_ffi_bytes_t b;
      t5_http_fetch(argv[2], strlen(argv[2]), argv[i], strlen(argv[i]), "User-Agent: winnet\nAccept: */*", 30, &b);
      for (k = 0; k < got_n; k++) if (got[k] >= 32 && got[k] < 127 && got[k] != '\\') putchar(got[k]); else printf("\\%02x", (unsigned char)got[k]);
      printf("\n");
    }
    return 0;
  }
  if (argc == 4 && strcmp(argv[1], "unzip") == 0) {
    static uint8_t b[1 << 20];
    FILE *f = fopen(argv[2], "rb");
    size_t n = f ? fread(b, 1, sizeof b, f) : 0;
    fic_str e;
    printf("%s\n", t5_http_zip_extract(argv[3], strlen(argv[3]), b, n, &e) ? got : "written");
    return 0;
  }
#ifdef _WIN32
  if (argc == 3 && strcmp(argv[1], "addroot") == 0) return add_root(argv[2]);
  if (argc == 2 && strcmp(argv[1], "names") == 0) return names();
#endif
  return 2;
}
