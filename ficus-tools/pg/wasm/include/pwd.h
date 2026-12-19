/* PG-MEASURE: WASI has no users; getpwuid gives NULL (t5_io.c then fails home(), the caller falls back to $HOME) */
#ifndef PG_PWD_H
#define PG_PWD_H
#include <sys/types.h>
struct passwd { char *pw_name; char *pw_dir; };
struct passwd *getpwuid(uid_t uid);
uid_t geteuid(void);
#endif
