/* LEVEL1-CI: with PROBE_MAP set, probe.c also prints where the pages that it counts are (from the top of the stack down), and what
   /proc/self/smaps says of each mapping of the stack. On GitHub's Ubuntu 24.04 machine the count at 4N was up to 8 MB over the count on
   other machines, cause unknown. */
static void probe_map(char *lo, size_t pages) {
  static unsigned char v[1 << 19];
  char *hi = lo + pages * 4096, line[512];
  if (pages > sizeof v || mincore(lo, pages * 4096, v) != 0) { fprintf(stderr, "MAP mincore failed\n"); return; }
  fprintf(stderr, "MAP stack %p-%p\n", (void *)lo, (void *)hi);
  int ranges = 0; size_t rest = 0;
  for (size_t i = pages; i > 0; ) {
    if (!(v[i - 1] & 1)) { i--; continue; }
    size_t e = i;
    while (i > 0 && (v[i - 1] & 1)) i--;
    if (ranges++ < 16) fprintf(stderr, "MAP touched %p-%p, %zu KB, %zu KB below the top\n", (void *)(lo + i * 4096), (void *)(lo + e * 4096), (e - i) * 4, (pages - e) * 4);
    else rest += (e - i) * 4;
  }
  if (ranges > 16) fprintf(stderr, "MAP and %d ranges more, %zu KB\n", ranges - 16, rest);
  FILE *f = fopen("/proc/self/smaps", "r");
  if (!f) { fprintf(stderr, "MAP no smaps\n"); return; }
  int in = 0;
  while (fgets(line, sizeof line, f)) {
    unsigned long a, b;
    line[strcspn(line, "\n")] = 0;
    if (sscanf(line, "%lx-%lx ", &a, &b) == 2) {
      in = a < (unsigned long)hi && b > (unsigned long)lo;
      if (in) fprintf(stderr, "MAP smaps %s\n", line);
    } else if (in && (!strncmp(line, "Size:", 5) || !strncmp(line, "Rss:", 4) || !strncmp(line, "AnonHugePages:", 14) || !strncmp(line, "THPeligible:", 12) || !strncmp(line, "VmFlags:", 8)))
      fprintf(stderr, "MAP smaps   %s\n", line);
  }
  fclose(f);
}
