/* PG-MEASURE: no child processes on WASI; waitpid fails with ECHILD */
#ifndef PG_SYS_WAIT_H
#define PG_SYS_WAIT_H
#include <sys/types.h>
pid_t waitpid(pid_t pid, int *status, int options);
#define WIFEXITED(s) 1
#define WEXITSTATUS(s) ((s) & 0xff)
#define WIFSIGNALED(s) 0
#define WTERMSIG(s) 0
#define WNOHANG 1
#endif
