/* icu_standin.c -- WIN-C: an icu.dll for Wine, which has none (kit.py --wine): the functions of runtime/fic_win_zone.h with ICU's signatures,
 * for five zones. The rules hold only for the two moments of fscases.py's cases and for the years around them. It shows that the
 * runtime loads the library and calls it rightly; what Windows' own ICU answers only real Windows shows. */
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#define API __declspec(dllexport)
typedef struct { const wchar_t *id, *windows; int base, dst, south; } zone;
static const zone zones[] = {
  { L"Europe/Berlin", L"W. Europe Standard Time", 60, 60, 0 }, { L"America/New_York", L"Eastern Standard Time", -300, 60, 0 },
  { L"Asia/Kolkata", L"India Standard Time", 330, 0, 0 }, { L"Australia/Lord_Howe", L"Lord Howe Standard Time", 630, 30, 1 }, { L"UTC", L"UTC", 0, 0, 0 } };
typedef struct { const zone *z; double ms; } cal;
static const zone *find(const wchar_t *id, int n) {
  size_t i;
  for (i = 0; i < sizeof zones / sizeof *zones; i++) if ((int)wcslen(zones[i].id) == n && wcsncmp(zones[i].id, id, (size_t)n) == 0) return &zones[i];
  return NULL;
}
static int give(const wchar_t *s, wchar_t *to, int cap, int *e) { int n = (int)wcslen(s); if (n < cap) wcscpy(to, s); else *e = 15; return n; }
API int ucal_getDefaultTimeZone(wchar_t *to, int cap, int *e) { return give(L"Europe/Berlin", to, cap, e); }
API int ucal_getCanonicalTimeZoneID(const wchar_t *id, int n, wchar_t *to, int cap, signed char *known, int *e) {
  const zone *z = find(id, n);
  if (z == NULL) { *e = 1; return 0; }               /* U_ILLEGAL_ARGUMENT_ERROR */
  *known = 1;
  return give(z->id, to, cap, e);
}
API int ucal_getWindowsTimeZoneID(const wchar_t *id, int n, wchar_t *to, int cap, int *e) { const zone *z = find(id, n); return z == NULL ? 0 : give(z->windows, to, cap, e); }
API void *ucal_open(const wchar_t *id, int n, const char *locale, int type, int *e) {
  cal *c = (cal *)malloc(sizeof *c);
  (void)locale; (void)type; (void)e;
  c->z = find(id, n); c->ms = 0;
  return c;
}
API void ucal_setMillis(void *c, double ms, int *e) { (void)e; ((cal *)c)->ms = ms; }
API int ucal_get(const void *p, int field, int *e) {
  const cal *c = (const cal *)p;
  double year = (c->ms / 86400000 - 10957) / 365.2425, part = year - (double)(long long)year;      /* since 2000 */
  int summer = part > 0.25 && part < 0.8;
  (void)e;
  return field == 15 ? c->z->base * 60000 : field == 16 ? (summer != c->z->south ? c->z->dst * 60000 : 0) : 0;
}
API void ucal_close(void *c) { free(c); }
