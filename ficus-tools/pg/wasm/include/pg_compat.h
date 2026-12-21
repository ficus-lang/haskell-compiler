/* PG-MEASURE: given to every kernel file with -include: what wasi-libc's unistd.h leaves out (no processes); pg_stubs.c */
#ifndef PG_COMPAT_H
#define PG_COMPAT_H
int execv(const char *path, char *const argv[]);
int execvp(const char *file, char *const argv[]);
#endif
