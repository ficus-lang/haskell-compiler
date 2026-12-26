/* check.exe NAME GOT-FILE EXPECTED-FILE EXIT-CODE EXPECTED-EXIT-CODE -- WIN-1: one result line of the Windows kit (kit.py).
 * Under Wine EXPECTED.wine.out is taken when it is there: where Wine itself differs from Windows (fscases.py says how).
 * Exit code 77 and a file GOT.skip (runfs.h): SKIP with the reason in it. The two files are compared byte for byte, except that a number before " milliseconds" is read as T (timings differ). */
#include <windows.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *load(const char *path, size_t *len) {
  FILE *f = fopen(path, "rb");
  char *raw, *out;
  size_t n = 0, cap = 1 << 16, got, i, j, k;
  if (f == NULL) return NULL;
  raw = (char *)malloc(cap);
  while (raw != NULL && (got = fread(raw + n, 1, cap - n, f)) > 0) { n += got; if (n == cap) raw = (char *)realloc(raw, cap *= 2); }
  fclose(f);
  out = raw != NULL ? (char *)malloc(n + 1) : NULL;
  if (out == NULL) return NULL;
  for (i = 0, j = 0; i < n;) {
    for (k = i; k < n && isdigit((unsigned char)raw[k]); k++) {}
    if (k > i && n - k >= 13 && memcmp(raw + k, " milliseconds", 13) == 0) { out[j++] = 'T'; i = k; }
    else if (k > i) { memcpy(out + j, raw + i, k - i); j += k - i; i = k; }
    else out[j++] = raw[i++];
  }
  free(raw);
  *len = j;
  return out;
}

int main(int argc, char **argv) {
  size_t a = 0, b = 0, i, line = 1;
  char *got, *want;
  const char *wine = "";
  if (argc != 6) { fputs("usage: check NAME GOT EXPECTED EXIT EXPECTED-EXIT\n", stderr); return 2; }
  if (strcmp(argv[4], "77") == 0 && strlen(argv[2]) > 4) {
    char *p = (char *)malloc(strlen(argv[2]) + 2), *why;
    strcpy(p, argv[2]); strcpy(p + strlen(p) - 3, "skip");
    why = load(p, &a);
    if (why != NULL) { why[a] = 0; why[strcspn(why, "\r\n")] = 0; printf("SKIP %s: %s\n", argv[1], why); return 0; }
  }
  got = load(argv[2], &a);
  want = NULL;
  if (strlen(argv[3]) > 4 && GetProcAddress(GetModuleHandleA("ntdll.dll"), "wine_get_version") != NULL) {
    char *p = (char *)malloc(strlen(argv[3]) + 8);
    strcpy(p, argv[3]); strcpy(p + strlen(p) - 3, "wine.out");
    want = load(p, &b);
    if (want != NULL) wine = " (as Wine answers)";
  }
  if (want == NULL) want = load(argv[3], &b);
  if (got == NULL || want == NULL) { printf("FAIL %s: cannot read the %s file\n", argv[1], got == NULL ? "output" : "expected"); return 1; }
  if (strcmp(argv[4], argv[5]) != 0) { printf("FAIL %s: exit code %s, expected %s\n", argv[1], argv[4], argv[5]); return 1; }
  for (i = 0; i < a && i < b && got[i] == want[i]; i++) if (got[i] == '\n') line++;
  if (i == a && i == b) { printf("PASS %s%s\n", argv[1], wine); return 0; }
  printf("FAIL %s: output differs at line %u (%u bytes, expected %u)\n", argv[1], (unsigned)line, (unsigned)a, (unsigned)b);
  return 1;
}
