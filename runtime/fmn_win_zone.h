/* fmn_win_zone.h -- WIN-C (docs/notes/WIN-C.md): the time zone from Windows' own ICU (icu.dll, Windows 10 1903 and later). Empty on every
 * other target. The library is loaded at the first use, from the system directory only; without it (or without the zone) these
 * functions give 0 and the caller does what it did before: the name "UTC" and the offset of localtime.
 *   fmn_win_zone_name: the IANA name of the zone Windows is set to ("Europe/Berlin"), where Windows' own name is "W. Europe Standard Time".
 *   fmn_win_zone_at: the offset of the zone that TZ names. The CRT understands only the form "EST5EDT" there and takes an IANA name for
 *     UTC. Without TZ the offset is localtime's, which follows Windows' settings. */
#ifndef FMN_WIN_ZONE_H
#define FMN_WIN_ZONE_H
#ifdef _WIN32
__declspec(dllimport) void *__stdcall LoadLibraryExW(const wchar_t *, void *, unsigned long);
__declspec(dllimport) void *__stdcall GetProcAddress(void *, const char *);

static struct {
  int (*def)(wchar_t *, int, int *);                                                    /* ucal_getDefaultTimeZone */
  int (*canon)(const wchar_t *, int, wchar_t *, int, signed char *, int *);             /* ucal_getCanonicalTimeZoneID */
  void *(*open)(const wchar_t *, int, const char *, int, int *);                        /* ucal_open */
  void (*set)(void *, double, int *);                                                   /* ucal_setMillis */
  int (*get)(const void *, int, int *);                                                 /* ucal_get */
  void (*close)(void *);                                                                /* ucal_close */
} fmn_win_icu;

static int fmn_win_icu_load(void) {                  /* 1: every function is there. Threads may do this at once: they store the same */
  void *m = LoadLibraryExW(L"icu.dll", NULL, 0x800);                                    /* LOAD_LIBRARY_SEARCH_SYSTEM32 */
  if (m == NULL) return 0;
  *(void **)&fmn_win_icu.def = GetProcAddress(m, "ucal_getDefaultTimeZone");
  *(void **)&fmn_win_icu.canon = GetProcAddress(m, "ucal_getCanonicalTimeZoneID");
  *(void **)&fmn_win_icu.open = GetProcAddress(m, "ucal_open");
  *(void **)&fmn_win_icu.set = GetProcAddress(m, "ucal_setMillis");
  *(void **)&fmn_win_icu.get = GetProcAddress(m, "ucal_get");
  *(void **)&fmn_win_icu.close = GetProcAddress(m, "ucal_close");
  return fmn_win_icu.def != NULL && fmn_win_icu.canon != NULL && fmn_win_icu.open != NULL && fmn_win_icu.set != NULL && fmn_win_icu.get != NULL && fmn_win_icu.close != NULL;
}

/* the name of Windows' zone into buf (with a NUL): 1, or 0 */
static FMN_UNUSED int fmn_win_zone_name(char *buf, int cap) {
  wchar_t id[128];
  int e = 0, n;
  if (!fmn_win_icu_load()) return 0;
  n = fmn_win_icu.def(id, 127, &e);
  if (e > 0 || n <= 0 || n > 127) return 0;          /* e < 0: a warning */
  id[n] = 0;
  return wcscmp(id, L"Etc/Unknown") != 0 && WideCharToMultiByte(65001u, 0, id, -1, buf, cap, NULL, NULL) > 0;
}

/* the offset of the zone `tz` (the value of TZ, without its `:`) at ms since 1970, in minutes east of UTC: 1, or 0 */
static FMN_UNUSED int fmn_win_zone_at(const char *tz, double ms, int64_t *minutes) {
  wchar_t id[128], full[128];
  signed char known = 0;
  int e = 0, n, off;
  void *cal;
  for (n = 0; tz[n] != 0; n++) { if (n == 127 || (unsigned char)tz[n] > 126) return 0; id[n] = (wchar_t)tz[n]; }
  id[n] = 0;
  if (n == 0 || !fmn_win_icu_load()) return 0;
  fmn_win_icu.canon(id, n, full, 128, &known, &e);
  if (e > 0 || !known) return 0;                     /* "JST-9": the CRT knows it */
  e = 0;
  cal = fmn_win_icu.open(id, n, "en_US", 0, &e);
  if (e > 0 || cal == NULL) return 0;
  fmn_win_icu.set(cal, ms, &e);
  off = fmn_win_icu.get(cal, 15, &e) + fmn_win_icu.get(cal, 16, &e);                    /* UCAL_ZONE_OFFSET, UCAL_DST_OFFSET: ms */
  fmn_win_icu.close(cal);
  if (e > 0) return 0;
  *minutes = off / 60000;
  return 1;
}
#endif /* _WIN32 */
#endif /* FMN_WIN_ZONE_H */
