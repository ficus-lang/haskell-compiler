/* PG-MEASURE: WASI has no processes; every posix_spawn fails with ENOSYS (pg_stubs.c) */
#ifndef PG_SPAWN_H
#define PG_SPAWN_H
#include <sys/types.h>
#include "signal.h"
typedef struct { int unused; } posix_spawnattr_t;
typedef struct { int unused; } posix_spawn_file_actions_t;
#define POSIX_SPAWN_SETSIGDEF 4
#define POSIX_SPAWN_SETSIGMASK 8
int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *a, char *const argv[], char *const envp[]);
int posix_spawn(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *a, char *const argv[], char *const envp[]);
int posix_spawnattr_init(posix_spawnattr_t *a);
int posix_spawnattr_destroy(posix_spawnattr_t *a);
int posix_spawnattr_setflags(posix_spawnattr_t *a, short flags);
int posix_spawnattr_setsigdefault(posix_spawnattr_t *a, const sigset_t *s);
int posix_spawnattr_setsigmask(posix_spawnattr_t *a, const sigset_t *s);
int posix_spawn_file_actions_init(posix_spawn_file_actions_t *fa);
int posix_spawn_file_actions_destroy(posix_spawn_file_actions_t *fa);
int posix_spawn_file_actions_addclose(posix_spawn_file_actions_t *fa, int fd);
int posix_spawn_file_actions_adddup2(posix_spawn_file_actions_t *fa, int fd, int to);
int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *fa, const char *path);
#endif
