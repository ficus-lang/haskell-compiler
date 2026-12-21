/* t5_repl_win.h: the Windows part of t5_repl.c (WIN-D4b-4), included there once.

   The console: ReadConsoleW in the console's own line mode, so the console edits the line (Backspace, the arrow keys, its history with F7
   and Up) and the text comes as UTF-16 whatever the code page is (chcp 850 or 1252: the bytes of ReadFile would be in that code page).
   It is given on as UTF-8, a line end "\r\n" as "\n", as a terminal on Linux gives it. A line that begins with Ctrl+Z (Ctrl+Z, then Enter)
   ends the input, as Ctrl+D does on Linux and as Python's console does; anywhere else Ctrl+Z is a character of the line.
   A pipe or a file: ReadFile, the bytes as they are (a "\r" stays, as on Linux; Ctrl+Z is a character).

   Ctrl+C: t5_repl_winctl.h (WIN-FIX1), one handler for the whole session. A read that a Ctrl+C ended, or that ended with text after a
   Ctrl+C, gives 'I' and a "\n" is written, as on Linux; what was kept of the line is dropped. Typed at the console, Ctrl+C ends the
   read there (no characters, the line dropped by conhost); sent by GenerateConsoleCtrlEvent or under Wine, the handler ends it with
   CancelSynchronousIo (Wine then gives the next line to the read that was cancelled: one line is lost, under Wine only).
   Ctrl+Break is not taken: it ends the program. */

#include "t5_win.h"
#include "t5_repl_winctl.h"

static wchar_t win_high;                /* the first half of a surrogate pair that the last read ended with */
static int win_line_start = 1;          /* the next character begins a line (a Ctrl+Z there ends the input) */

/* UTF-16 of the console to UTF-8 in `kept`; "\r\n" as "\n"; 1 when a Ctrl+Z begins a line (the end of the input) */
static int win_keep_console(const wchar_t *w, DWORD n) {
  wchar_t *all = malloc((n + 2) * sizeof *all);
  DWORD i, m = 0;
  int end = 0;
  if (all == NULL) abort();
  if (win_high) { all[m++] = win_high; win_high = 0; }
  for (i = 0; i < n; i++) {
    if (w[i] == L'\r' && i + 1 < n && w[i + 1] == L'\n') continue;
    if (w[i] == 0x1A && win_line_start) { end = 1; break; }
    all[m++] = w[i];
    win_line_start = w[i] == L'\n';
  }
  if (!end && m && all[m - 1] >= 0xD800 && all[m - 1] <= 0xDBFF) win_high = all[--m];     /* its second half comes with the next read */
  if (m) {
    int k = WideCharToMultiByte(CP_UTF8, 0, all, (int)m, NULL, 0, NULL, NULL);
    char *b = malloc((size_t)k + 1);
    if (b == NULL) abort();
    WideCharToMultiByte(CP_UTF8, 0, all, (int)m, b, k, NULL, NULL);
    keep(b, (size_t)k);
    free(b);
  }
  free(all);
  return end;
}

static int win_read(fic_str *ok) {
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  DWORD mode = 0;
  int console = in != NULL && in != INVALID_HANDLE_VALUE && GetConsoleMode(in, &mode), answer = 0, first = 1;
  ctl_begin();                          /* done by withReader at the start of the session; here too for a read without it */
  if (console) SetConsoleMode(in, mode | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT);
  for (;;) {
    wchar_t w[4096];
    char chunk[4096];
    DWORD got = 0, why;
    BOOL read_ok;
    if (ctl_before_read(first)) { answer = 'I'; break; }
    first = 0;
    read_ok = console ? ReadConsoleW(in, w, 4096, &got, NULL) : ReadFile(in, chunk, sizeof chunk, &got, NULL);
    why = read_ok ? 0 : GetLastError();
    if (ctl_after_read()) { answer = 'I'; break; }        /* text that came with it is dropped */
    if (console && got == 0 && (read_ok || why == ERROR_OPERATION_ABORTED)) {
      ctl_console_ended(500);           /* Ctrl+C typed at the console: conhost ended the read and dropped the line */
      answer = 'I';
      break;
    }
    if (!read_ok || got == 0) {
      /* a pipe: its end, or a read that a Ctrl+C ended just now (the count may come a little after the read) */
      if (why == ERROR_OPERATION_ABORTED && WaitForSingleObject(ctl_woke, 500) == WAIT_OBJECT_0) { answer = 'I'; break; }
      answer = 'E';
      break;
    }
    if (console) {
      if (win_keep_console(w, got)) { answer = 'Z'; break; }
    } else {
      keep(chunk, got);
    }
    if (memchr(kept, '\n', kept_n)) { answer = 'L'; break; }
  }
  if (console) SetConsoleMode(in, mode);
  switch (answer) {
    case 'I':                           /* the line state is new for the next read */
      kept_n = 0; win_high = 0; win_line_start = 1;
      fwrite("\n", 1, 1, stdout);
      fflush(stdout);
      return reply(ok, 'I', "", 0);
    case 'Z':                           /* what came before the Ctrl+Z on earlier lines is given first, as at the end of a pipe */
      win_line_start = 1;
      return end_of_input(ok);
    case 'L':
      take_line(ok);
      return 0;
    default:
      return end_of_input(ok);
  }
}
