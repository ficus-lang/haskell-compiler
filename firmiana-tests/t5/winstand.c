/* winstand.c (WIN-D3): a stand-in for a program of llvm-mingw on Windows, for tests under Wine (winnative.py): it sends its path, its folder,
 * its arguments and its input to the server that FIRMIANA_STANDIN names (PORT:TOKEN, on this computer), which runs the same tool of the
 * llvm-mingw for Linux, and gives back its output and exit code. By the name git.exe (REG-R1, gitpkgcmds.py: git cat-file --batch reads its ids there) and by the name node.exe (WIN-D4b-4, winrepl.py) its whole input is sent too: node reads
 * the program of `repl` there.
 *   ctrlc.exe SECONDS PROGRAM ARGS..   (this program by that name) PROGRAM on a console of its own, Ctrl+C there as soon as the file
 *                                      "ready" exists; prints PROGRAM's exit code in hexadecimal */
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static SOCKET s;
static char *utf8(const wchar_t *w) { int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL); char *r = malloc((size_t)n); WideCharToMultiByte(CP_UTF8, 0, w, -1, r, n, NULL, NULL); return r; }
static void put(const void *p, int n) { const char *c = p; while (n > 0) { int k = send(s, c, n, 0); if (k <= 0) exit(97); c += k; n -= k; } }
static void text(const char *t) { put(t, (int)strlen(t) + 1); }
static void get(char *p, int n) { while (n > 0) { int k = recv(s, p, n, 0); if (k <= 0) exit(96); p += k; n -= k; } }
static unsigned number(void) { unsigned char b[4]; get((char *)b, 4); return b[0] | b[1] << 8 | b[2] << 16 | (unsigned)b[3] << 24; }
static void pass(DWORD stream) { unsigned n = number(); DWORD k; char *b = malloc(n + 1); get(b, (int)n); WriteFile(GetStdHandle(stream), b, n, &k, NULL); free(b); }

static BOOL WINAPI ignore(DWORD event) { (void)event; return TRUE; }
static int ctrlc(int argc, wchar_t **argv) {
  static wchar_t line[32768];
  STARTUPINFOW u;
  PROCESS_INFORMATION p;
  DWORD code = 0;
  int i, inner = wcscmp(argv[1], L"inner") == 0, limit = _wtoi(argv[inner ? 2 : 1]) * 100;
  if (!inner) wsprintfW(line, L"\"%s\" inner", argv[0]);
  for (i = inner ? 3 : 1; i < argc; i++) { if (*line) wcscat(line, L" "); wcscat(line, L"\""); wcscat(line, argv[i]); wcscat(line, L"\""); }
  memset(&u, 0, sizeof u); u.cb = sizeof u;
  if (!CreateProcessW(NULL, line, NULL, NULL, FALSE, inner ? 0 : CREATE_NEW_CONSOLE, NULL, NULL, &u, &p)) return 95;
  if (inner) {
    SetConsoleCtrlHandler(ignore, TRUE);                                  /* after the start: it is not inherited as NULL would be */
    for (i = 0; i < limit && GetFileAttributesW(L"ready") == INVALID_FILE_ATTRIBUTES; i++) Sleep(10);
    Sleep(200);
    GenerateConsoleCtrlEvent(CTRL_C_EVENT, 0);
  }
  if (WaitForSingleObject(p.hProcess, inner ? 20000 : 10u * (DWORD)limit + 40000) != WAIT_OBJECT_0) { TerminateProcess(p.hProcess, 94); Sleep(100); }
  GetExitCodeProcess(p.hProcess, &code);
  if (!inner) printf("%08lX\n", code);
  return (int)code;
}

int wmain(int argc, wchar_t **argv) {
  static wchar_t self[32768], here[32768];
  wchar_t *base;
  WSADATA d;
  struct sockaddr_in at;
  char *to = getenv("FIRMIANA_STANDIN"), count[16];
  int i;
  DWORD k;
  static char in[1 << 20];
  DWORD n = 0;
  GetModuleFileNameW(NULL, self, 32768);
  if (wcsstr(self, L"ctrlc")) return argc < 3 ? 95 : ctrlc(argc, argv);
  if (to == NULL || strchr(to, ':') == NULL) { fputs("winstand: no FIRMIANA_STANDIN\n", stderr); return 98; }
  GetCurrentDirectoryW(32768, here);
  WSAStartup(MAKEWORD(2, 2), &d);
  s = socket(AF_INET, SOCK_STREAM, 0);
  memset(&at, 0, sizeof at); at.sin_family = AF_INET; at.sin_port = htons((unsigned short)atoi(to)); at.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (connect(s, (struct sockaddr *)&at, sizeof at) != 0) { fputs("winstand: no server\n", stderr); return 98; }
  text(strchr(to, ':') + 1); text(utf8(self)); text(utf8(here));
  sprintf(count, "%d", argc - 1); text(count);
  for (i = 1; i < argc; i++) text(utf8(argv[i]));
  base = wcsrchr(self, L'\\'); base = base ? base + 1 : self;
  if ((argc > 1 && wcscmp(argv[argc - 1], L"-") == 0) || wcsstr(self, L"node") || _wcsicmp(base, L"git.exe") == 0) while (n < sizeof in && ReadFile(GetStdHandle(STD_INPUT_HANDLE), in + n, sizeof in - n, &k, NULL) && k) n += k;
  sprintf(count, "%lu", n); text(count); put(in, (int)n);
  i = (int)number(); pass(STD_OUTPUT_HANDLE); pass(STD_ERROR_HANDLE);
  return i;
}
