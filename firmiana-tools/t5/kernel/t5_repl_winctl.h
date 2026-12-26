/* t5_repl_winctl.h (WIN-FIX1): Ctrl+C for the whole `repl` session on Windows, included by t5_repl_win.h once.

   WIN-D4b-4 took Ctrl+C only while a read waited: before the first read, while an input was evaluated in the child and between the end
   of the child and the next read, the default handler was there, and it ends the program (exit code 0xC000013A). A Ctrl+C for the
   evaluation reaches this program too: conhost sends it to each program of the console in turn, after the console's lock is given
   back (src/host/input.cpp ProcessCtrlEvents of microsoft/terminal), so it can come after the child has ended and the handler of
   delegate_ctlc (t5_win_proc.c) is gone. And it can come while the next read already waits, where it would end that read.

   So: ctl_begin (from withReader, when the session starts) puts one handler in place for the rest of the program. It takes
   CTRL_C_EVENT always; Ctrl+Break and the closing of the console go on to the default handler, which ends the program. What it
   does with a Ctrl+C:
   - a Ctrl+C that comes at most CTL_LATE ms after a child that Ctrl+C ended (exit code 0xC000013A, t5_win_reap) belongs to that
     child: nothing more is done (a child that ended otherwise opens no such time: a Ctrl+C at the prompt just after an answer counts);
   - a Ctrl+C whose read the console itself ended (owed, below) is that read's: nothing more is done;
   - otherwise it is counted (pending), and a read that waits is ended (CancelSynchronousIo: Wine's console and a Ctrl+C sent by
     GenerateConsoleCtrlEvent do not end it). The count is set to 0 when a read begins: a Ctrl+C between two reads is for nothing.
   A console read that conhost ends with no characters is a Ctrl+C typed at the console (conhost ends a cooked read on the key itself,
   COOKED_READ_DATA::Notify with CtrlC, and drops the line): the answer is Ctrl+C at once; when its signal has not come yet, it is
   owed, and taken when it comes (for CTL_OWED ms at most).
   The handler cancels only the read that waited when it came (ctl_seq): never one that began later. */

#define CTL_LATE 1500
#define CTL_OWED 3000

static CRITICAL_SECTION ctl_lock;
static HANDLE ctl_woke;                 /* set when a Ctrl+C is counted */
static HANDLE ctl_reader;               /* the thread that reads (the program's one thread of Firmiana code) */
static int ctl_ready, ctl_reading, ctl_pending;
static unsigned ctl_seq;
static ULONGLONG ctl_owed_until;        /* 0: nothing owed */

static BOOL WINAPI ctl_on(DWORD event) {
  unsigned seq;
  int cancel, i;
  ULONGLONG now = GetTickCount64(), ended = t5_win_ctlc_ended();
  if (event != CTRL_C_EVENT) return FALSE;
  EnterCriticalSection(&ctl_lock);
  if (ctl_owed_until && now <= ctl_owed_until) { ctl_owed_until = 0; LeaveCriticalSection(&ctl_lock); return TRUE; }
  ctl_owed_until = 0;
  if (ended && now - ended <= CTL_LATE) { LeaveCriticalSection(&ctl_lock); return TRUE; }
  ctl_pending++;
  SetEvent(ctl_woke);
  seq = ctl_seq;
  cancel = ctl_reading;
  LeaveCriticalSection(&ctl_lock);
  /* the read may be about to begin: CancelSynchronousIo finds nothing before it is there, so try again for a while */
  for (i = 0; cancel && i < 400; i++) {
    BOOL done;
    EnterCriticalSection(&ctl_lock);
    if (!ctl_reading || ctl_seq != seq) { LeaveCriticalSection(&ctl_lock); break; }
    done = CancelSynchronousIo(ctl_reader);
    LeaveCriticalSection(&ctl_lock);
    if (done) break;
    Sleep(5);
  }
  return TRUE;
}

static void ctl_begin(void) {
  if (ctl_ready) return;
  InitializeCriticalSection(&ctl_lock);
  if ((ctl_woke = CreateEventW(NULL, TRUE, FALSE, NULL)) == NULL) abort();
  if (!DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &ctl_reader, 0, FALSE, DUPLICATE_SAME_ACCESS)) abort();
  ctl_ready = 1;
  SetConsoleCtrlHandler(ctl_on, TRUE);
}

/* before a read: 1 when a Ctrl+C has come since ctl_read_begins (the read is not made) */
static int ctl_before_read(int first) {
  int any;
  EnterCriticalSection(&ctl_lock);
  if (first) { ctl_pending = 0; ResetEvent(ctl_woke); }
  any = ctl_pending > 0;
  if (!any) { ctl_reading = 1; ctl_seq++; }
  LeaveCriticalSection(&ctl_lock);
  return any;
}

/* after a read: 1 when a Ctrl+C was counted while it waited (or before) */
static int ctl_after_read(void) {
  int any;
  EnterCriticalSection(&ctl_lock);
  ctl_reading = 0;
  any = ctl_pending > 0;
  LeaveCriticalSection(&ctl_lock);
  return any;
}

/* the console ended a read with no characters: a Ctrl+C typed there. Its signal is taken here when it comes within `wait` ms, or owed */
static void ctl_console_ended(DWORD wait) {
  if (WaitForSingleObject(ctl_woke, wait) == WAIT_OBJECT_0) return;
  EnterCriticalSection(&ctl_lock);
  if (ctl_pending == 0) ctl_owed_until = GetTickCount64() + CTL_OWED;
  LeaveCriticalSection(&ctl_lock);
}
