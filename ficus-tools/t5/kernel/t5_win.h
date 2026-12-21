/* t5_win.h (WIN-D, docs/notes/WIN-D.md): what t5_io.c asks of Windows. Paths are UTF-8. A function that returns an int gives 0 (or a
   descriptor) when it worked, otherwise -1 and errno as Linux has it; one that returns text gives NULL and errno (the caller frees
   the text). Descriptors are Windows handles (they fit in an int); 1 and 2 are stdout and stderr, and no handle has these numbers. */
#ifndef T5_WIN_H
#define T5_WIN_H
#ifdef _WIN32
#include <stddef.h>
#include <stdint.h>
#include <sys/stat.h>
#ifndef S_IFLNK
#define S_IFLNK 0xA000
#endif

typedef struct { int st_mode; int64_t st_size, modified; } t5_win_status;            /* modified: ns since 1970 */

/* t5_win_fs.c */
void *t5_win_need(void *p);
wchar_t *t5_win_wide(const char *path, int make);                                    /* for the wide functions, checked; free it */
wchar_t *t5_win_utf16(const char *text);
char *t5_win_utf8(const wchar_t *text);
int t5_win_open(const char *path, int flags, int mode);                              /* O_EXCL: a new file; O_RDWR: made when it is missing */
int64_t t5_win_read(int fd, void *p, size_t n);
int64_t t5_win_write(int fd, const void *p, size_t n);
int t5_win_close(int fd);
int t5_win_fstat(int fd, t5_win_status *st);
int t5_win_stat(const char *path, t5_win_status *st);
int t5_win_lstat(const char *path, t5_win_status *st);
int t5_win_mkdir(const char *path);
int t5_win_rmdir(const char *path);
int t5_win_unlink(const char *path);
int t5_win_rename(const char *from, const char *to);
int t5_win_chmod(const char *path, int mode);
int t5_win_access(const char *path, int mode);                                       /* 4 readable, 2 writable, 1 executable (by its name) */
int t5_win_names(const char *path, void (*each)(void *, const char *, size_t), void *to);   /* each name with its NUL */

/* t5_win_proc.c */
int t5_win_chdir(const char *path);
char *t5_win_cwd(void);
char *t5_win_exe(void);
int t5_win_setenv(const char *name, const char *value);
int t5_win_lock(int fd, int exclusive);                                              /* waits; closing fd gives it back */
char *t5_win_realpath(const char *path);
char *t5_win_readlink(const char *path);
char *t5_win_home(void);                                                             /* the folder for the data of programs */
char *t5_win_which(const char *name);                                                /* the program that a name without a separator means: from PATH only */
/* argv ends with NULL; fds as t5_io.c's start(). 0 and *process, or an errno value */
int t5_win_start(char **argv, const char *cwd, const int fds[3], void **process);
int64_t t5_win_reap(void *process);                                                  /* waits; the exit code */
void t5_win_kill(void *process);
void t5_win_ctlc(int ignore);
unsigned long long t5_win_ctlc_ended(void);                                           /* GetTickCount64 when a child that Ctrl+C ended was reaped; 0: none */
/* the program with `text` as its input; what it writes, with \n at the line ends. 0 and *code, or an errno value */
int t5_win_run(char **argv, const char *text, size_t n, char *out[2], size_t size[2], int64_t *code);

/* t5_win_zip.c: what t5_http.c asks when it unpacks a package */
const char *t5_win_zip_refuses(const char *path);                                    /* why this path of an archive is not written, or NULL */
const char *t5_win_zip_link_refuses(const char *path, const char *target, size_t n);
int t5_win_mkdirs(const char *path);                                                 /* with the folders above it */
int t5_win_put(const char *path, const void *data, size_t n);
#endif
#endif
