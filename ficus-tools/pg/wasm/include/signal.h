/* PG-MEASURE: shadows wasi-libc's signal.h (which refuses without _WASI_EMULATED_SIGNAL): the names t5_io.c and t5_repl.c use;
   no signal ever arrives, and the calls do nothing (pg_stubs.c) */
#ifndef PG_SIGNAL_H
#define PG_SIGNAL_H
#include <sys/types.h>
#include <__typedef_sigset_t.h>
typedef void (*sighandler_t)(int);
struct sigaction { sighandler_t sa_handler; sigset_t sa_mask; int sa_flags; };
#define SIG_DFL ((sighandler_t)0)
#define SIG_IGN ((sighandler_t)1)
#define SIGINT 2
#define SIGQUIT 3
#define SIGKILL 9
#define SIGPIPE 13
#define SIGTERM 15
#define SA_RESTART 0x10000000
int sigaction(int sig, const struct sigaction *act, struct sigaction *old);
int sigemptyset(sigset_t *s);
int sigaddset(sigset_t *s, int sig);
sighandler_t signal(int sig, sighandler_t h);
int kill(pid_t pid, int sig);
int raise(int sig);
#endif
