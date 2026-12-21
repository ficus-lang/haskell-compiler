/* wincon.c (WIN-D4b-4): a program on a console of its own, typed at like a person, for the tests of `ficus repl` and `ficus reactor` on
 * Windows (winconsole.py under Wine; the kit's run.bat on a real Windows).
 *
 *   wincon.exe CODEPAGE OUT ERR SCRIPT PROGRAM ARGS..
 *
 * A new console is made (this program starts itself again in it), its input code page is CODEPAGE (850, 1252, 65001; 0: as it is), and PROGRAM
 * runs there with the console as its standard input and the files OUT and ERR as its output. Then the lines of SCRIPT (UTF-8) are done in turn:
 *   type TEXT      key presses into the console, as typed: \r Enter, \b Backspace, \z Ctrl+Z, \c Ctrl+C (the key, which the console
 *                  itself turns into the signal), \\ a backslash; any other letter as itself
 *   wait N TEXT    until OUT has TEXT at least N times (60 s at most; then the rest is not done and the exit code is 93)
 *   file NAME      until the file NAME is there (60 s at most, as wait)
 *   ctrlc          Ctrl+C to the console (GenerateConsoleCtrlEvent: every program on it; this one ignores it)
 *   sleep MS
 *   WINE STEP      the step under Wine only (WIN-FIX1: Wine gives the line after a read that Ctrl+C ended to that read, which is gone)
 * Then PROGRAM has 60 s to end (else it is ended, exit code 94). What is printed: PROGRAM's exit code in hexadecimal, and a line for
 * each step that waited in vain.
 * WINCON_MODE=pty (WIN-FIX1, winconpty.h): the console is a pseudoconsole and the keys come as a terminal sends them, so that \c and
 * ctrlc are the Ctrl+C of a keyboard (on a real Windows the key events of the default mode are not: see there). The default mode
 * (key events by WriteConsoleInputW, ctrlc by GenerateConsoleCtrlEvent) is the one of winrepl.py under Wine. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

static BOOL WINAPI ignore(DWORD event) { (void)event; return TRUE; }

/* a script line that begins with "WINE ": its step under Wine, none elsewhere (0) */
static int wine_step(char *text) {
  static int wine = -1;
  HMODULE n;
  if (strncmp(text, "WINE ", 5) != 0) return 1;
  if (wine < 0) { n = GetModuleHandleW(L"ntdll.dll"); wine = n != NULL && GetProcAddress(n, "wine_get_version") != NULL; }
  memmove(text, text + 5, strlen(text + 5) + 1);
  return wine;
}

static void key(HANDLE in, wchar_t c, WORD vk, DWORD state) {
  INPUT_RECORD r[2];
  DWORD n;
  int i;
  memset(r, 0, sizeof r);
  for (i = 0; i < 2; i++) {
    r[i].EventType = KEY_EVENT;
    r[i].Event.KeyEvent.bKeyDown = i == 0;
    r[i].Event.KeyEvent.wRepeatCount = 1;
    r[i].Event.KeyEvent.wVirtualKeyCode = vk;
    r[i].Event.KeyEvent.wVirtualScanCode = (WORD)MapVirtualKeyW(vk, 0);
    r[i].Event.KeyEvent.uChar.UnicodeChar = c;
    r[i].Event.KeyEvent.dwControlKeyState = state;
  }
  WriteConsoleInputW(in, r, 2, &n);
}

static void type(HANDLE in, const wchar_t *t) {
  for (; *t; t++) {
    wchar_t c = *t;
    if (c == L'\\' && t[1]) {
      c = *++t;
      if (c == L'r') { key(in, L'\r', VK_RETURN, 0); Sleep(20); continue; }
      if (c == L'b') { key(in, L'\b', VK_BACK, 0); Sleep(20); continue; }
      if (c == L'z') { key(in, 0x1A, 'Z', LEFT_CTRL_PRESSED); Sleep(20); continue; }
      if (c == L'c') { key(in, 0x03, 'C', LEFT_CTRL_PRESSED); Sleep(20); continue; }
    }
    if (c >= L'a' && c <= L'z') key(in, c, (WORD)(c - L'a' + 'A'), 0);
    else if (c >= L'A' && c <= L'Z') key(in, c, (WORD)c, SHIFT_PRESSED);
    else if (c >= L'0' && c <= L'9') key(in, c, (WORD)c, 0);
    else if (c == L' ') key(in, c, VK_SPACE, 0);
    else key(in, c, 0, 0);                                            /* a letter that no key of this keyboard gives: the text alone */
    Sleep(5);
  }
}

/* how often `what` (UTF-8) is in the file */
static int count(const wchar_t *file, const char *what) {
  FILE *f = _wfopen(file, L"rb");
  char *all;
  long n;
  int k = 0;
  const char *p;
  if (f == NULL) return 0;
  fseek(f, 0, SEEK_END); n = ftell(f); fseek(f, 0, SEEK_SET);
  all = malloc((size_t)n + 1);
  n = (long)fread(all, 1, (size_t)n, f); all[n] = 0;
  fclose(f);
  for (p = all; *what && (p = strstr(p, what)) != NULL; p += strlen(what)) k++;
  free(all);
  return k;
}

/* `first` and the arguments from `from` on, each in quotes as the C runtime reads them back */
static wchar_t *quoted_line(int from, int argc, wchar_t **argv, const wchar_t *first) {
  static wchar_t line[32768];
  int i, k;
  wcscpy(line, first);
  for (i = from; i < argc; i++) {
    const wchar_t *a = argv[i];
    if (*line) wcscat(line, L" ");
    wcscat(line, L"\"");
    for (;;) {
      int slashes = 0;
      while (*a == L'\\') { a++; slashes++; }
      if (*a == 0) { for (k = 0; k < 2 * slashes; k++) wcscat(line, L"\\"); break; }
      if (*a == L'"') { for (k = 0; k < 2 * slashes + 1; k++) wcscat(line, L"\\"); wcscat(line, L"\""); }
      else { wchar_t one[2] = { *a, 0 }; for (k = 0; k < slashes; k++) wcscat(line, L"\\"); wcscat(line, one); }
      a++;
    }
    wcscat(line, L"\"");
  }
  return line;
}

static int inner(int argc, wchar_t **argv) {
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  STARTUPINFOW u;
  PROCESS_INFORMATION p;
  HANDLE in, out, err;
  FILE *script, *log;
  char text[8192];
  wchar_t logname[32768];
  DWORD code = 0;
  int cp = _wtoi(argv[2]), bad = 0;
  if (cp) SetConsoleCP((UINT)cp);
  in = CreateFileW(L"CONIN$", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
  out = CreateFileW(argv[3], GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, CREATE_ALWAYS, 0, NULL);
  err = CreateFileW(argv[4], GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, CREATE_ALWAYS, 0, NULL);
  if (in == INVALID_HANDLE_VALUE || out == INVALID_HANDLE_VALUE || err == INVALID_HANDLE_VALUE) return 90;
  memset(&u, 0, sizeof u); u.cb = sizeof u; u.dwFlags = STARTF_USESTDHANDLES; u.hStdInput = in; u.hStdOutput = out; u.hStdError = err;
  if (!CreateProcessW(NULL, quoted_line(6, argc, argv, L""), NULL, NULL, TRUE, 0, NULL, NULL, &u, &p)) return 91;
  SetConsoleCtrlHandler(ignore, TRUE);
  CloseHandle(out); CloseHandle(err);
  swprintf(logname, 32768, L"%ls.log", argv[3]);
  log = _wfopen(logname, L"wb");
  script = _wfopen(argv[5], L"rb");
  if (script == NULL) return 92;
  while (!bad && fgets(text, sizeof text, script)) {
    wchar_t w[8192];
    size_t n = strcspn(text, "\r\n");
    text[n] = 0;
    if (!wine_step(text)) continue;
    MultiByteToWideChar(CP_UTF8, 0, text, -1, w, 8192);
    if (strncmp(text, "type ", 5) == 0) type(in, w + 5);
    else if (strcmp(text, "ctrlc") == 0) GenerateConsoleCtrlEvent(CTRL_C_EVENT, 0);
    else if (strncmp(text, "sleep ", 6) == 0) Sleep((DWORD)atoi(text + 6));
    else if (strncmp(text, "file ", 5) == 0) {
      int i;
      for (i = 0; i < 6000 && GetFileAttributesW(w + 5) == INVALID_FILE_ATTRIBUTES; i++) Sleep(10);
      if (i >= 6000) { if (log) fprintf(log, "waited in vain: %s\n", text); bad = 1; }
    }
    else if (strncmp(text, "wait ", 5) == 0) {
      int want = atoi(text + 5), i;
      const char *what = strchr(text + 5, ' ');
      what = what ? what + 1 : "";
      for (i = 0; i < 6000 && count(argv[3], what) < want; i++) {
        if (WaitForSingleObject(p.hProcess, 0) == WAIT_OBJECT_0 && count(argv[3], what) < want) { i = 6000; break; }
        Sleep(10);
      }
      if (i >= 6000) { if (log) fprintf(log, "waited in vain: %s\n", text); bad = 1; }
    }
  }
  fclose(script);
  if (WaitForSingleObject(p.hProcess, bad ? 3000 : 60000) != WAIT_OBJECT_0) { TerminateProcess(p.hProcess, 94); WaitForSingleObject(p.hProcess, 5000); }
  GetExitCodeProcess(p.hProcess, &code);
  if (log) fclose(log);
  return bad && code != 94 ? 93 : (int)code;
}

#include "winconpty.h"

int wmain(int argc, wchar_t **argv) {
  static wchar_t self[32768];
  STARTUPINFOW u;
  PROCESS_INFORMATION p;
  DWORD code = 0;
  FILE *log;
  wchar_t logname[32768];
  char line[8192];
  if (argc >= 2 && wcscmp(argv[1], L"inner") == 0) return argc < 7 ? 95 : inner(argc, argv);
  if (argc >= 2 && wcscmp(argv[1], L"inner-pty") == 0) return argc < 7 ? 95 : pty_inner(argc, argv);
  if (argc < 6) { fputs("wincon CODEPAGE OUT ERR SCRIPT PROGRAM ARGS..\n", stderr); return 95; }
  {
    wchar_t mode[16];
    DWORD n = GetEnvironmentVariableW(L"WINCON_MODE", mode, 16);
    if (n > 0 && n < 16 && wcscmp(mode, L"pty") == 0) return pty_outer(argc, argv);
  }
  GetModuleFileNameW(NULL, self, 32768);
  {
    static wchar_t first[32768];
    swprintf(first, 32768, L"\"%ls\" inner", self);
    memset(&u, 0, sizeof u); u.cb = sizeof u;
    if (!CreateProcessW(self, quoted_line(1, argc, argv, first), NULL, NULL, FALSE, CREATE_NEW_CONSOLE, NULL, NULL, &u, &p)) return 95;
  }
  if (WaitForSingleObject(p.hProcess, 600000) != WAIT_OBJECT_0) TerminateProcess(p.hProcess, 94);
  GetExitCodeProcess(p.hProcess, &code);
  printf("%08lX\n", code);
  swprintf(logname, 32768, L"%ls.log", argv[2]);
  if ((log = _wfopen(logname, L"rb")) != NULL) { while (fgets(line, sizeof line, log)) fputs(line, stdout); fclose(log); }
  return 0;
}
