/* winconpty.h (WIN-FIX1): wincon.c's second way to type at a console, included by it once. WINCON_MODE=pty (kit4.exe sets it).
 *
 * Why: the key events of WriteConsoleInputW go into conhost's input buffer as they are, and Ctrl+C there is the character 0x03 of the
 * line, never the signal: only a key from the keyboard, or from a terminal, is (microsoft/terminal src/host/input.cpp,
 * HandleGenericKeyEvent: CTRL_C_EVENT, and the cooked read that waits is ended and its line dropped; WriteConsoleInputW reaches
 * InputBuffer::_WriteBuffer, which only knows Ctrl+S). So on a real Windows, `type \c` of the key mode did nothing that a person's
 * Ctrl+C does (kit WIN-GIT-671fd505: console-2, 3 and 4 failed or waited until the window was closed by hand).
 *
 * Here the console is a pseudoconsole (CreatePseudoConsole, Windows 10 1809 and later), as Windows Terminal makes one, and what is
 * typed goes into its input as a terminal sends it: UTF-8 text, \r Enter, 0x7F Backspace, 0x1A Ctrl+Z, 0x03 Ctrl+C. conhost reads that
 * as keys of a keyboard, so Ctrl+C is the real one (the signal to every program of the console, and the read ended). `ctrlc` of the
 * script is the same 0x03. What the console shows goes to OUT.screen. The program runs below `wincon inner-pty` (which sets the code
 * page, opens CONIN$ and starts it, and survives Ctrl+C) in a job, which is ended when the time is up. */

typedef HRESULT (WINAPI *create_pc_t)(COORD, HANDLE, HANDLE, DWORD, void **);
typedef void (WINAPI *close_pc_t)(void *);

static create_pc_t pty_create(void) {
  HMODULE k = GetModuleHandleW(L"kernel32.dll");
  return k ? (create_pc_t)(void *)GetProcAddress(k, "CreatePseudoConsole") : NULL;
}

/* inner-pty CODEPAGE OUT ERR SCRIPT PROGRAM ARGS..: on the pseudoconsole; the program's exit code (SCRIPT is the outer one's) */
static int pty_inner(int argc, wchar_t **argv) {
  SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
  STARTUPINFOW u;
  PROCESS_INFORMATION p;
  HANDLE in, out, err;
  DWORD code = 0;
  int cp = _wtoi(argv[2]);
  SetConsoleCtrlHandler(ignore, TRUE);
  if (cp) SetConsoleCP((UINT)cp);
  in = CreateFileW(L"CONIN$", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
  out = CreateFileW(argv[3], GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, CREATE_ALWAYS, 0, NULL);
  err = CreateFileW(argv[4], GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, CREATE_ALWAYS, 0, NULL);
  if (in == INVALID_HANDLE_VALUE || out == INVALID_HANDLE_VALUE || err == INVALID_HANDLE_VALUE) return 90;
  memset(&u, 0, sizeof u); u.cb = sizeof u; u.dwFlags = STARTF_USESTDHANDLES; u.hStdInput = in; u.hStdOutput = out; u.hStdError = err;
  if (!CreateProcessW(NULL, quoted_line(6, argc, argv, L""), NULL, NULL, TRUE, 0, NULL, NULL, &u, &p)) return 91;
  CloseHandle(out); CloseHandle(err);
  WaitForSingleObject(p.hProcess, INFINITE);
  GetExitCodeProcess(p.hProcess, &code);
  return (int)code;
}

typedef struct { HANDLE from; FILE *to; } pty_drain_t;

static DWORD WINAPI pty_drain(void *arg) {
  pty_drain_t *d = arg;
  char b[4096];
  DWORD n;
  while (ReadFile(d->from, b, sizeof b, &n, NULL) && n) if (d->to) { fwrite(b, 1, n, d->to); fflush(d->to); }
  return 0;
}

static void pty_put(HANDLE to, const char *bytes, DWORD n) {
  DWORD k;
  while (n && WriteFile(to, bytes, n, &k, NULL)) { bytes += k; n -= k; }
}

/* a script's `type` text (UTF-8) as a terminal sends it */
static void pty_type(HANDLE to, const char *t) {
  for (; *t; t++) {
    char c = *t;
    if (c == '\\' && t[1]) {
      c = *++t;
      if (c == 'r') { pty_put(to, "\r", 1); Sleep(20); continue; }
      if (c == 'b') { pty_put(to, "\x7f", 1); Sleep(20); continue; }
      if (c == 'z') { pty_put(to, "\x1a", 1); Sleep(20); continue; }
      if (c == 'c') { pty_put(to, "\x03", 1); Sleep(20); continue; }
    }
    {
      int len = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 1, i;   /* a letter: all its bytes at once */
      for (i = 1; i < len && t[i]; i++) {}
      pty_put(to, t, (DWORD)i);
      t += i - 1;
    }
    Sleep(5);
  }
}

/* the whole run in pty mode: the text wincon prints (the exit code, then the steps that waited in vain) goes to stdout */
static int pty_outer(int argc, wchar_t **argv) {
  static wchar_t self[32768], first[32768], screen[32768];
  create_pc_t create = pty_create();
  close_pc_t close_pc = (close_pc_t)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "ClosePseudoConsole");
  HANDLE in_r, in_w, out_r, out_w, job, drainer;
  void *pc = NULL;
  COORD size = { 120, 40 };
  STARTUPINFOEXW u;
  PROCESS_INFORMATION p;
  SIZE_T attr_size = 0;
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limit;
  pty_drain_t drain;
  FILE *script;
  char text[8192], *vain = NULL;
  size_t vain_n = 0;
  DWORD code = 0;
  int bad = 0;
  if (create == NULL || close_pc == NULL) { printf("%08X\nno pseudoconsole on this Windows (it needs Windows 10 1809 or later)\n", 96); return 0; }
  if (!CreatePipe(&in_r, &in_w, NULL, 0) || !CreatePipe(&out_r, &out_w, NULL, 0)) return 95;
  if (FAILED(create(size, in_r, out_w, 0, &pc))) { printf("%08X\nCreatePseudoConsole failed\n", 96); return 0; }
  CloseHandle(in_r); CloseHandle(out_w);
  swprintf(screen, 32768, L"%ls.screen", argv[2]);
  drain.from = out_r; drain.to = _wfopen(screen, L"wb");
  drainer = CreateThread(NULL, 0, pty_drain, &drain, 0, NULL);
  GetModuleFileNameW(NULL, self, 32768);
  swprintf(first, 32768, L"\"%ls\" inner-pty", self);
  memset(&u, 0, sizeof u); u.StartupInfo.cb = sizeof u;
  InitializeProcThreadAttributeList(NULL, 1, 0, &attr_size);
  u.lpAttributeList = malloc(attr_size);
  if (!InitializeProcThreadAttributeList(u.lpAttributeList, 1, 0, &attr_size)
      || !UpdateProcThreadAttribute(u.lpAttributeList, 0, 0x00020016 /* PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE */, pc, sizeof pc, NULL, NULL)) return 95;
  job = CreateJobObjectW(NULL, NULL);
  memset(&limit, 0, sizeof limit); limit.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limit, sizeof limit);
  if (!CreateProcessW(self, quoted_line(1, argc, argv, first), NULL, NULL, FALSE, EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED, NULL, NULL, &u.StartupInfo, &p)) return 95;
  AssignProcessToJobObject(job, p.hProcess);
  ResumeThread(p.hThread);
  script = _wfopen(argv[4], L"rb");
  if (script == NULL) return 92;
  while (!bad && fgets(text, sizeof text, script)) {
    wchar_t w[8192];
    size_t n = strcspn(text, "\r\n");
    text[n] = 0;
    if (!wine_step(text)) continue;
    MultiByteToWideChar(CP_UTF8, 0, text, -1, w, 8192);
    if (strncmp(text, "type ", 5) == 0) pty_type(in_w, text + 5);
    else if (strcmp(text, "ctrlc") == 0) pty_put(in_w, "\x03", 1);
    else if (strncmp(text, "sleep ", 6) == 0) Sleep((DWORD)atoi(text + 6));
    else if (strncmp(text, "file ", 5) == 0) {
      int i;
      for (i = 0; i < 6000 && GetFileAttributesW(w + 5) == INVALID_FILE_ATTRIBUTES; i++) Sleep(10);
      if (i >= 6000) bad = 1;
    }
    else if (strncmp(text, "wait ", 5) == 0) {
      int want = atoi(text + 5), i;
      const char *what = strchr(text + 5, ' ');
      what = what ? what + 1 : "";
      for (i = 0; i < 6000 && count(argv[2], what) < want; i++) {
        if (WaitForSingleObject(p.hProcess, 0) == WAIT_OBJECT_0 && count(argv[2], what) < want) { i = 6000; break; }
        Sleep(10);
      }
      if (i >= 6000) bad = 1;
    }
    if (bad) { vain = realloc(vain, vain_n + strlen(text) + 32); vain_n += (size_t)sprintf(vain + vain_n, "waited in vain: %s\n", text); }
  }
  fclose(script);
  if (WaitForSingleObject(p.hProcess, bad ? 3000 : 60000) != WAIT_OBJECT_0) { TerminateJobObject(job, 94); WaitForSingleObject(p.hProcess, 5000); }
  GetExitCodeProcess(p.hProcess, &code);
  CloseHandle(in_w);
  close_pc(pc);                          /* the programs still on it are ended (the job is, too) */
  WaitForSingleObject(drainer, 5000);
  CloseHandle(out_r);
  if (drain.to) fclose(drain.to);
  CloseHandle(job);
  printf("%08lX\n", bad && code != 94 ? 93ul : (unsigned long)code);
  if (vain) fputs(vain, stdout);
  return 0;
}
