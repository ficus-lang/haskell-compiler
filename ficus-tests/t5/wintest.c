/* wintest.c (WIN-D): t5_win_fs.c and t5_win_proc.c alone, run by winsmoke.py. The program is its own child:
     args A...      prints each argument in <> and its current directory's last name, ends with 7
     flood          copies its input to stdout and writes as much to stderr, 1 MB each, while it still reads
     hold FILE MS   takes the lock, prints "held", keeps it
     who            prints the path of the program
     handles N      "open" when N is here the parent's handle of child.txt */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
#include "t5_win.h"

void fic_ffi_crash(const char *m) { fputs(m, stderr); exit(99); }
static int bad, count;
static void check(int ok, const char *what) { count++; if (!ok) { bad++; printf("FAIL wintest: %s (errno %d, error %lu)\n", what, errno, GetLastError()); } }

static char *args[64];
int main(int argc, char **argv) {
  static const char *odd[] = { "", "a b", "a\\", "a b\\", "a\\\\b c\\\\", "\"", "\\\"", "a\"b c", "na\xc3\xafve \xce\xbb \xf0\x9f\x98\x80", "%PATH%", "a&b|c>d^e", "*", "tab\there", NULL };
  char *self = t5_win_exe(), *out[2], *p, *big;
  size_t size[2], i, n;
  int64_t code;
  int e, fd, fds[3];
  void *child;
  SetConsoleOutputCP(65001);
  if (argc > 1 && strcmp(argv[1], "args") == 0) {
    int k, m;
    LPWSTR *w = CommandLineToArgvW(GetCommandLineW(), &m);
    _setmode(1, _O_BINARY);
    for (k = 2; k < m; k++) { p = t5_win_utf8(w[k]); printf("<%s>\n", p); }
    p = t5_win_cwd();
    printf("%s\n", strrchr(p, '\\') + 1);
    return 7;
  }
  if (argc > 1 && strcmp(argv[1], "flood") == 0) {
    static char b[4096];
    _setmode(0, _O_BINARY); _setmode(1, _O_BINARY); _setmode(2, _O_BINARY);
    while ((n = fread(b, 1, sizeof b, stdin)) > 0) { fwrite(b, 1, n, stderr); fwrite(b, 1, n, stdout); }
    return 0;
  }
  if (argc > 3 && strcmp(argv[1], "hold") == 0) {
    fd = t5_win_open(argv[2], O_RDWR | O_CREAT, 0666);
    if (fd < 0 || t5_win_lock(fd, 1) != 0) return 1;
    puts("held"); fflush(stdout);
    Sleep((DWORD)atoi(argv[3]));
    return 0;
  }
  if (argc > 1 && strcmp(argv[1], "who") == 0) { puts(self); return 0; }
  if (argc > 2 && strcmp(argv[1], "handles") == 0) {
    static wchar_t w[4096];
    puts(GetFinalPathNameByHandleW((HANDLE)(intptr_t)atoi(argv[2]), w, 4096, 0) && wcsstr(w, L"child.txt") ? "open" : "closed");
    return 0;
  }
  setvbuf(stdout, NULL, _IONBF, 0);

  /* arguments, the exit code */
  args[0] = self; args[1] = "args";
  for (i = 0; odd[i]; i++) args[i + 2] = (char *)odd[i];
  e = t5_win_run(args, "", 0, out, size, &code);
  check(e == 0 && code == 7, "a child runs and gives its exit code");
  for (i = 0, p = e ? "" : out[0], n = 0; odd[i]; i++) {
    size_t k = strlen(odd[i]);
    n += *p == '<' && strncmp(p + 1, odd[i], k) == 0 && strncmp(p + 1 + k, ">\n", 2) == 0;
    if ((p = strchr(p, '\n')) == NULL) break;
    p++;
  }
  check(n == i, "every argument arrives as it was");
  args[0] = "no such program"; args[1] = NULL;
  check(t5_win_run(args, "", 0, out, size, &code) == ENOENT, "a missing program is ENOENT");
  args[0] = ".\\x.bat"; args[1] = "a&b"; args[2] = NULL;
  check(t5_win_run(args, "", 0, out, size, &code) == EINVAL, "a .bat does not get an & ");

  /* a name is searched in the absolute folders of PATH only: the false ones here, in the current folder and in this program's, never run */
  { static const char *const names[] = { "clang.exe", "clang-19.1.exe", "only here.exe", "sub\\clang.exe", "bin \xce\xbb\\clang.exe", "bin \xce\xbb\\clang-19.1.exe", NULL };
    char *here = t5_win_cwd(), path[8192], *old = t5_win_utf8(_wgetenv(L"PATH"));
    const char *const callers[] = { "clang", "clang.exe", "CLANG.EXE", "clang-19.1", NULL };
    wchar_t *from = t5_win_utf16(self);
    t5_win_mkdir("sub"); t5_win_mkdir("bin \xce\xbb");
    for (i = 0; names[i]; i++) { wchar_t *to = t5_win_utf16(names[i]); CopyFileW(from, to, FALSE); free(to); }
    fd = t5_win_open("tool.bat", O_WRONLY | O_CREAT | O_TRUNC, 0666); t5_win_write(fd, "@echo false\r\n", 13); t5_win_close(fd);
    fd = t5_win_open("bin \xce\xbb\\tool.bat", O_WRONLY | O_CREAT | O_TRUNC, 0666); t5_win_write(fd, "@echo right %1\r\n", 16); t5_win_close(fd);
    args[1] = "who"; args[2] = NULL;
    sprintf(path, ".;;sub;%s;C:sub;\"\";bin \xce\xbb", here + 2);      /* none is absolute (here + 2: without its drive) */
    t5_win_setenv("PATH", path);
    for (i = 0, n = 0; callers[i]; i++) { args[0] = (char *)callers[i]; n += t5_win_which(callers[i]) == NULL && t5_win_run(args, "", 0, out, size, &code) == ENOENT; }
    check(n == 4, "folders of PATH that are not absolute are not searched, nor the current one");
    sprintf(path, ".;sub;%s\\missing;\"%s\\bin \xce\xbb\";%s\\sub", here, here, here);
    t5_win_setenv("PATH", path);
    for (i = 0, n = 0; callers[i]; i++) { args[0] = (char *)callers[i]; out[0] = NULL; e = t5_win_run(args, "", 0, out, size, &code); n += e == 0 && code == 0 && strstr(out[0], "\\bin \xce\xbb\\") != NULL; }
    check(n == 4, "the first absolute folder that has it");
    args[0] = "only here"; check(t5_win_run(args, "", 0, out, size, &code) == ENOENT, "a program of the current folder is not found by its name");
    args[0] = ".\\only here.exe"; check(t5_win_run(args, "", 0, out, size, &code) == 0 && code == 0, "but by its path");
    args[0] = "tool.bat"; args[1] = "x"; e = t5_win_run(args, "", 0, out, size, &code); check(e == 0 && size[0] >= 7 && memcmp(out[0], "right x", 7) == 0, "a batch file of PATH, not the one here");
    args[1] = "a&b"; check(t5_win_run(args, "", 0, out, size, &code) == EINVAL, "and not with an &");
    t5_win_setenv("PATH", old); }

  /* both streams full while the input is still being written */
  n = 1 << 20; big = malloc(n);
  for (i = 0; i < n; i++) big[i] = (char)('a' + i % 23);
  args[0] = self; args[1] = "flood"; args[2] = NULL;
  e = t5_win_run(args, big, n, out, size, &code);
  check(e == 0 && code == 0 && size[0] == n && size[1] == n && memcmp(out[0], big, n) == 0 && memcmp(out[1], big, n) == 0, "1 MB in, 1 MB out twice, no deadlock");
  args[1] = "args";
  check(t5_win_run(args, big, n, out, size, &code) == 0 && code == 7, "a child that does not read its input");
  args[1] = "flood";
  check(t5_win_run(args, "a\r\nb\rc\n", 7, out, size, &code) == 0 && size[0] == 6 && memcmp(out[0], "a\nb\rc\n", 6) == 0, "\\r\\n becomes \\n, a lone \\r stays");

  /* a stream to a file, a directory, nothing else inherited */
  t5_win_mkdir("d \xce\xbb");
  fd = t5_win_open("child.txt", O_WRONLY | O_CREAT | O_TRUNC, 0666);
  fds[0] = -2; fds[1] = fd; fds[2] = -1;
  args[1] = "args"; args[2] = "x"; args[3] = NULL;
  e = t5_win_start(args, "d \xce\xbb", fds, &child);
  t5_win_close(fd);
  check(e == 0 && t5_win_reap(child) == 7, "a child with streams and a directory");
  { char b[64]; int64_t k; fd = t5_win_open("child.txt", O_RDONLY, 0); k = t5_win_read(fd, b, 64); t5_win_close(fd); check(k == 9 && memcmp(b, "<x>\nd \xce\xbb\n", 9) == 0, "it wrote to the file, in the directory"); }
  fd = t5_win_open("child.txt", O_RDONLY, 0);
  { char number[16]; SetHandleInformation((HANDLE)(intptr_t)fd, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT); sprintf(number, "%d", fd); args[1] = "handles"; args[2] = number; args[3] = NULL;
    check(t5_win_run(args, "", 0, out, size, &code) == 0 && size[0] == 7 && memcmp(out[0], "closed\n", 7) == 0, "only the streams are inherited"); }
  t5_win_close(fd);
  args[1] = "hold"; args[2] = "lock"; args[3] = "60000"; args[4] = NULL;
  fds[0] = fds[2] = -2; fds[1] = -2;
  check(t5_win_start(args, NULL, fds, &child) == 0, "a child to be stopped");
  t5_win_kill(child);
  check(t5_win_reap(child) == 1, "it is stopped");

  /* locks: a shared one beside a shared one; an exclusive one waits for the other process */
  { int a = t5_win_open("lock", O_RDWR | O_CREAT, 0666), b = t5_win_open("lock", O_RDWR | O_CREAT, 0666);
    check(t5_win_lock(a, 0) == 0 && t5_win_lock(b, 0) == 0, "two shared locks");
    t5_win_close(a); t5_win_close(b); }
  args[3] = "700"; fds[1] = t5_win_open("held.txt", O_WRONLY | O_CREAT | O_TRUNC, 0666);
  e = t5_win_start(args, NULL, fds, &child);
  t5_win_close(fds[1]);
  { t5_win_status st; int k; DWORD t;
    for (k = 0; k < 500 && (t5_win_stat("held.txt", &st) != 0 || st.st_size == 0); k++) Sleep(10);
    fd = t5_win_open("lock", O_RDWR | O_CREAT, 0666); t = GetTickCount();
    check(e == 0 && t5_win_lock(fd, 1) == 0 && GetTickCount() - t >= 300, "the lock of another process is waited for");
    t5_win_close(fd); t5_win_reap(child); }

  /* paths */
  p = t5_win_cwd(); check(p && p[1] == ':', "the current directory");
  p = t5_win_realpath("D \xce\x9b/../CHILD.TXT"); check(p && p[1] == ':' && _stricmp(strrchr(p, '\\'), "\\child.txt") == 0, "the real path");
  if (p && strcmp(strrchr(p, '\\'), "\\child.txt") != 0) printf("INFO the real path keeps the case it was asked with (Wine)\n");
  check(t5_win_realpath("nothing") == NULL && errno == ENOENT, "no real path of nothing");
  check(t5_win_readlink("child.txt") == NULL && errno != ENOENT, "a file is no link");
  p = t5_win_home(); check(p && strlen(p) > 3 && p[1] == ':', "the folder for data");
  check(t5_win_access("child.txt", 1) != 0 && t5_win_access("child.txt", 2) == 0 && t5_win_access(self, 1) == 0, "what is executable");
  fd = t5_win_open("new", O_RDWR | O_CREAT | O_EXCL, 0600); check(fd > 0 && t5_win_write(fd, "x", 1) == 1, "a new file"); t5_win_close(fd);
  check(t5_win_open("new", O_RDWR | O_CREAT | O_EXCL, 0600) == -1 && errno == EEXIST, "it is new only once");
  fd = t5_win_open("NUL", O_WRONLY | O_CREAT | O_TRUNC, 0666); check(fd > 0 && t5_win_write(fd, "x", 1) == 1, "the null device"); t5_win_close(fd);
  check(t5_win_chdir("d \xce\xbb") == 0 && (p = t5_win_cwd()) != NULL && strcmp(strrchr(p, '\\') + 1, "d \xce\xbb") == 0, "chdir");
  printf("wintest: %d checks, %d failed\n", count, bad);
  return bad != 0;
}
