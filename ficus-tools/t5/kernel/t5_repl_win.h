/* t5_repl_win.h: the Windows part of t5_repl.c (WIN-D4b-4), included there once.

   The console: ReadConsoleW in the console's own line mode, so the console edits the line (Backspace, the arrow keys, its history with F7
   and Up) and the text comes as UTF-16 whatever the code page is (chcp 850 or 1252: the bytes of ReadFile would be in that code page).
   It is given on as UTF-8, a line end "\r\n" as "\n", as a terminal on Linux gives it. A line that begins with Ctrl+Z (Ctrl+Z, then Enter)
   ends the input, as Ctrl+D does on Linux and as Python's console does; anywhere else Ctrl+Z is a character of the line.
   A pipe or a file: ReadFile, the bytes as they are (a "\r" stays, as on Linux; Ctrl+Z is a character).

   Ctrl+C while this waits: a handler of our own takes CTRL_C_EVENT and sets an event; the answer is 'I' and a "\n" is written, as on Linux.
   The console ends ReadConsoleW by itself then (no characters, ERROR_OPERATION_ABORTED), and drops the line: the event tells that it was
   Ctrl+C (as CPython's console reader does). A read from a pipe is ended by the handler with CancelSynchronousIo. (Not for the console:
   Wine's keeps the read that was ended so, and the next line goes to it; Windows' was not tried with it.) The handler is there only while this waits: elsewhere Ctrl+C ends the program as before, and in an
   evaluation the child is the one to end (the parent swallows it then, t5_win_ctlc). Ctrl+Break is not taken: it ends the program. */

static HANDLE win_woke;                 /* set by the handler */
static HANDLE win_reader;               /* the thread that reads */
static volatile LONG win_reading;
static wchar_t win_high;                /* the first half of a surrogate pair that the last read ended with */
static int win_line_start = 1;          /* the next character begins a line (a Ctrl+Z there ends the input) */
static int win_console;                 /* the read is from the console */

static BOOL WINAPI win_on_ctrl(DWORD event) {
  int i;
  if (event != CTRL_C_EVENT) return FALSE;
  SetEvent(win_woke);
  /* the read may just be starting: try again for a while (CancelSynchronousIo finds no read before it is there) */
  for (i = 0; i < 400 && win_reading && !win_console; i++) {
    if (CancelSynchronousIo(win_reader)) break;
    Sleep(5);
  }
  return TRUE;
}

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
  int console = in != NULL && in != INVALID_HANDLE_VALUE && GetConsoleMode(in, &mode), answer = 0;
  win_console = console;
  if (win_woke == NULL && (win_woke = CreateEventW(NULL, TRUE, FALSE, NULL)) == NULL) abort();
  ResetEvent(win_woke);
  if (!DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &win_reader, 0, FALSE, DUPLICATE_SAME_ACCESS)) abort();
  if (console) SetConsoleMode(in, mode | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT);
  SetConsoleCtrlHandler(win_on_ctrl, TRUE);
  for (;;) {
    wchar_t w[4096];
    char chunk[4096];
    DWORD got = 0, why;
    BOOL read_ok;
    if (WaitForSingleObject(win_woke, 0) == WAIT_OBJECT_0) { answer = 'I'; break; }
    InterlockedExchange(&win_reading, 1);
    read_ok = console ? ReadConsoleW(in, w, 4096, &got, NULL) : ReadFile(in, chunk, sizeof chunk, &got, NULL);
    why = read_ok ? 0 : GetLastError();
    InterlockedExchange(&win_reading, 0);
    if (!read_ok || got == 0) {
      /* Ctrl+C: the handler runs in a thread of its own, maybe a little after the read has ended */
      if (WaitForSingleObject(win_woke, console || why == ERROR_OPERATION_ABORTED ? 500 : 0) == WAIT_OBJECT_0) { answer = 'I'; break; }
      if (console && read_ok) continue;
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
  SetConsoleCtrlHandler(win_on_ctrl, FALSE);
  if (console) SetConsoleMode(in, mode);
  CloseHandle(win_reader);
  win_reader = NULL;
  switch (answer) {
    case 'I':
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
