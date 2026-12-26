/* zonecheck.h -- WIN-C: the case win-zone-local: exe\win-zone.exe without TZ and FMN_TIME, against what Windows says by other ways: the offset
 * of GetTimeZoneInformation, and the Windows name that ICU gives for the IANA name, which must be the key of the user's zone. What was
 * compared goes to out\win-zone-local.out, after the line "ok" or "wrong" (the expected file has that line only, so this prints it alone). */
static int zone_check(void) {
  DYNAMIC_TIME_ZONE_INFORMATION z;
  char line[300] = "", name[200] = "", key[300];
  wchar_t w[200], back[200] = L"";
  int offset = 0, want, ok, e = 0, n;
  DWORD kind;
  HMODULE icu = LoadLibraryExA("icu.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
  int (*windows_id)(const wchar_t *, int, wchar_t *, int, int *);
  FILE *p, *f;
  if (icu == NULL) fx_skip("this Windows has no icu.dll (it comes with Windows 10 1903)", 0);
  SetEnvironmentVariableA("TZ", NULL);
  SetEnvironmentVariableA("FMN_TIME", NULL);
  kind = GetDynamicTimeZoneInformation(&z);
  want = -(int)(z.Bias + (kind == TIME_ZONE_ID_DAYLIGHT ? z.DaylightBias : kind == TIME_ZONE_ID_STANDARD ? z.StandardBias : 0));
  p = _popen("exe\\win-zone.exe", "rb");
  if (p == NULL) return 2;
  if (fgets(line, sizeof line, p) == NULL) line[0] = 0;
  _pclose(p);
  if (sscanf(line, "zone %199s %d", name, &offset) != 2) name[0] = 0;
  WideCharToMultiByte(CP_UTF8, 0, z.TimeZoneKeyName, -1, key, sizeof key, NULL, NULL);
  windows_id = (int (*)(const wchar_t *, int, wchar_t *, int, int *))(void *)GetProcAddress(icu, "ucal_getWindowsTimeZoneID");
  n = MultiByteToWideChar(CP_UTF8, 0, name, -1, w, 200) - 1;
  if (windows_id != NULL) windows_id(w, n, back, 200, &e);
  /* with "adjust for daylight saving time" switched off ICU gives a zone without it (Etc/GMT-1), which has another Windows name */
  ok = offset == want && name[0] != 0 && (z.DynamicDaylightTimeDisabled || wcscmp(back, z.TimeZoneKeyName) == 0);
  f = fopen("out\\win-zone-local.out", "wb");
  fputs(ok ? "ok\n" : "wrong\n", f);
  fclose(f);
  f = fopen("out\\info.txt", "ab");
  fprintf(f, "INFO the zone of this computer: Windows \"%s\" offset %d; Firmiana \"%s\" offset %d\n", key, want, name, offset);
  fclose(f);
  return 0;
}
