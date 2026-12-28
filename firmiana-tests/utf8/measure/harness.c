/* harness.c -- UTF8: fmn_utf_scan, fmn_utf_string and fmn_utf_encode of a program's own runtime (PROG, the C that fmn wrote for Probe.fmn
   with --rc) on 10 MB, for `perf stat`. usage: harness MODE TEXT REPS; MODE none | memcpy | scan | decode | encode. measure.py */
#define main fmn_probe_main
#include PROG
#undef main

int main(int argc, char **argv) {
  static const char *ascii = "The quick brown fox jumps over the lazy dog. 0123456789\n";
  static const char *mixed = "Gr\xC3\xBC\xC3\x9F" "e: \xE2\x82\xAC 100, \xCE\xB1\xCE\xB2\xCE\xB3 \xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E \xF0\x9F\x98\x80 and plain words.\n";
  static const char *korean = "\xED\x95\x9C\xEA\xB8\x80 \xED\x85\x8D\xEC\x8A\xA4\xED\x8A\xB8\n";
  const char *mode, *piece;
  size_t n, k, want = 10u * 1000u * 1000u;
  int reps, i;
  char *buf, *dst;
  fmn_ref v, s, r;
  int64_t units;
  if (argc != 4) return 2;
  mode = argv[1]; reps = atoi(argv[3]);
  piece = strcmp(argv[2], "ascii") == 0 ? ascii : strcmp(argv[2], "mixed") == 0 ? mixed : korean;
  k = strlen(piece);
  n = want / k * k;                                                 /* whole pieces: the text is valid to its end */
  buf = (char *)malloc(n); dst = (char *)malloc(n);
  if (buf == NULL || dst == NULL) return 3;
  for (i = 0; (size_t)i * k < n; i++) memcpy(buf + (size_t)i * k, piece, k);
  memset(dst, 0, n);
  v = fmn_vector_new((int64_t)n, 1u, NULL);
  memcpy(FMN_VECTOR(v)->data, buf, n); FMN_VECTOR(v)->len = (int64_t)n;
  s = fmn_str_new(buf, (int64_t)n);
  units = fmn_utf_scan(v);
  if (units != FMN_STR(s)->units) return 4;
  for (i = 0; i < reps; i++) {
    if (strcmp(mode, "memcpy") == 0) { memcpy(dst, buf, n); __asm__ __volatile__("" : : "r"(dst) : "memory"); }
    else if (strcmp(mode, "scan") == 0) { units = fmn_utf_scan(v); __asm__ __volatile__("" : : "r"(units) : "memory"); }
    else if (strcmp(mode, "decode") == 0) { r = fmn_utf_string(fmn_utf_scan(v), v); __asm__ __volatile__("" : : "r"(r) : "memory"); fmn_drop(r); }
    else if (strcmp(mode, "encode") == 0) { r = fmn_utf_encode(s); __asm__ __volatile__("" : : "r"(r) : "memory"); fmn_drop(r); }
  }
  printf("%lu %lu\n", (unsigned long)n, (unsigned long)units);
  return 0;
}
