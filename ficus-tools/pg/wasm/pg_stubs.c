/* pg_stubs.c (PG-MEASURE): the self-hosted compiler as a WASI program (wasm32-wasip1, the flags of terminal/src/Wasm.hs).
   t5_io.c, t5_text.c and t5_repl.c are compiled unchanged with include/ (stand-in pwd.h, spawn.h, signal.h, sys/wait.h, sys/file.h)
   and -include pg_compat.h; this file gives what WASI does not have:
     processes (posix_spawn*, waitpid, kill, exec*, pipe, dup*)  fail with ENOSYS / ECHILD: `ficus` cannot start gcc, git, a browser
     signals (sigaction ...)                                     do nothing: nothing ever arrives
     users (getpwuid)                                            none: the home is $HOME (Kernel.IO's fallback)
     file locks (flock)                                          always granted: one program per in-memory file system
   and takes the place of these kernel files:
     t5_http.c (libcurl: install, fetch, publish)   t5_serve.c (sockets: reactor, playground, with t5_playground.c)   t5_zlib.c (zlib: the gzip page of --target=wasm)   t5_lsp.c (standard input of `ficus lsp`)
   whose functions stop the program with a message (fic_ffi_crash), except t5_http_fetch: no connection. */
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/types.h>
#include "fic_ffi.h"
#include "include/signal.h"
#include "include/spawn.h"
#include "include/pwd.h"

#define NO(e) do { errno = (e); return -1; } while (0)

/* ---- processes */
int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *a, char *const argv[], char *const envp[]) {
  (void)pid; (void)file; (void)fa; (void)a; (void)argv; (void)envp; return ENOSYS;
}
int posix_spawn(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *a, char *const argv[], char *const envp[]) {
  (void)pid; (void)file; (void)fa; (void)a; (void)argv; (void)envp; return ENOSYS;
}
int posix_spawnattr_init(posix_spawnattr_t *a) { (void)a; return 0; }
int posix_spawnattr_destroy(posix_spawnattr_t *a) { (void)a; return 0; }
int posix_spawnattr_setflags(posix_spawnattr_t *a, short f) { (void)a; (void)f; return 0; }
int posix_spawnattr_setsigdefault(posix_spawnattr_t *a, const sigset_t *s) { (void)a; (void)s; return 0; }
int posix_spawnattr_setsigmask(posix_spawnattr_t *a, const sigset_t *s) { (void)a; (void)s; return 0; }
int posix_spawn_file_actions_init(posix_spawn_file_actions_t *fa) { (void)fa; return 0; }
int posix_spawn_file_actions_destroy(posix_spawn_file_actions_t *fa) { (void)fa; return 0; }
int posix_spawn_file_actions_addclose(posix_spawn_file_actions_t *fa, int fd) { (void)fa; (void)fd; return 0; }
int posix_spawn_file_actions_adddup2(posix_spawn_file_actions_t *fa, int fd, int to) { (void)fa; (void)fd; (void)to; return 0; }
int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *fa, const char *p) { (void)fa; (void)p; return 0; }
pid_t waitpid(pid_t pid, int *status, int options) { (void)pid; (void)status; (void)options; NO(ECHILD); }
int kill(pid_t pid, int sig) { (void)pid; (void)sig; NO(ENOSYS); }
int execv(const char *path, char *const argv[]) { (void)path; (void)argv; NO(ENOSYS); }
int execvp(const char *file, char *const argv[]) { (void)file; (void)argv; NO(ENOSYS); }
int pipe(int fds[2]) { (void)fds; NO(ENOSYS); }
int dup(int fd) { (void)fd; NO(ENOSYS); }
int dup2(int fd, int to) { (void)fd; (void)to; NO(ENOSYS); }
pid_t getpid(void) { return 1; }

/* ---- signals */
int sigaction(int sig, const struct sigaction *act, struct sigaction *old) {
  (void)sig; (void)act;
  if (old) memset(old, 0, sizeof *old);
  return 0;
}
int sigemptyset(sigset_t *s) { *s = 0; return 0; }
int sigaddset(sigset_t *s, int sig) { (void)s; (void)sig; return 0; }
sighandler_t signal(int sig, sighandler_t h) { (void)sig; (void)h; return SIG_DFL; }
int raise(int sig) { (void)sig; return 0; }

/* ---- users, locks */
struct passwd *getpwuid(uid_t uid) { (void)uid; return NULL; }
uid_t geteuid(void) { return 0; }
int flock(int fd, int op) { (void)fd; (void)op; return 0; }

/* ---- what the playground leaves out: network, server, gzip */
#define OUT(what) fic_ffi_crash("ficus (WASM): " what " is not in the playground")
typedef struct { char *p; size_t n, cap; } t5_buf;
void t5_buf_add(t5_buf *b, const void *d, size_t n) { (void)b; (void)d; (void)n; OUT("HTTP"); }
int t5_http_resolve(const char *base, const char *loc, char *out, size_t cap) { (void)base; (void)loc; (void)out; (void)cap; OUT("HTTP"); return 0; }
void *t5_http_open(void) { OUT("HTTP"); return NULL; }
void t5_http_close(void *c) { (void)c; }
int t5_http_once(void *c, const char *m, const char *u, const char *h, size_t hn, void *r, const char **why) {
  (void)c; (void)m; (void)u; (void)h; (void)hn; (void)r; (void)why; OUT("HTTP"); return 0;
}
/* a fetch fails as with no connection (t5_http.c's form: \1, the kind 'O', NUL, curl's text): the builder then works offline from
   the registry.dat it has, as the Haskell compiler does without a network; a package that is not in the home is reported missing */
int t5_http_fetch(const char *m, size_t mn, const char *u, size_t un, const char *h, size_t hn, fic_ffi_bytes_t *ok) {
  static const char no[] = "\1O\0Couldn't resolve host name";
  (void)m; (void)mn; (void)u; (void)un; (void)h; (void)hn;
  *ok = fic_ffi_bytes((const uint8_t *)no, sizeof no - 1);
  return 0;
}
fic_ffi_vec t5_http_vec(const uint8_t *data, size_t len) {          /* as t5_http.c: the bytes of an answer as a Vector Word8 */
  void *to;
  fic_ffi_vec v = fic_ffi_vector_alloc(FIC_EL_U8, len, &to);
  if (len) memcpy(to, data, len);
  return v;
}
fic_ffi_bytes_t t5_http_bytes(const uint8_t *data, size_t len) { return fic_ffi_bytes(data, len); }
fic_str t5_http_sha1(const uint8_t *data, size_t len) { (void)data; (void)len; OUT("SHA-1 of a package"); return fic_ffi_string("", 0); }
int64_t t5_http_zip_check(const uint8_t *d, size_t n) { (void)d; (void)n; OUT("unpacking a package"); return 0; }
int t5_http_zip_extract(const char *dest, size_t dn, const uint8_t *d, size_t n, fic_str *err) {
  (void)dest; (void)dn; (void)d; (void)n; (void)err; OUT("unpacking a package"); return 1;
}
int t5_serve_listen(const char *p, size_t n, int64_t port, int64_t *ok, fic_str *err) { (void)p; (void)n; (void)port; (void)ok; (void)err; OUT("reactor (sockets)"); return 1; }
int t5_serve_next(fic_str *ok, fic_str *err) { (void)ok; (void)err; OUT("reactor"); return 1; }
int t5_serve_answer(int64_t s, const char *h, size_t n, const uint8_t *d, size_t len, fic_str *err) { (void)s; (void)h; (void)n; (void)d; (void)len; (void)err; OUT("reactor"); return 1; }
int t5_serve_answer_file(int64_t s, const char *h, size_t n, const char *p, size_t m, int64_t at, int64_t l, fic_str *err) {
  (void)s; (void)h; (void)n; (void)p; (void)m; (void)at; (void)l; (void)err; OUT("reactor"); return 1;
}
int t5_serve_file_size(const char *p, size_t m, int64_t *ok, fic_str *err) { (void)p; (void)m; (void)ok; (void)err; OUT("reactor"); return 1; }
int t5_serve_close(void) { return 0; }
/* PG-3: `ficus playground` (t5_playground.c and the POST, park and resume part of t5_serve.c) is left out as reactor is */
int t5_serve_posts(int64_t most) { (void)most; OUT("playground (sockets)"); return 1; }
int t5_serve_next_within(int64_t ms, fic_str *ok, fic_str *err) { (void)ms; (void)ok; (void)err; OUT("playground"); return 1; }
int t5_serve_park(int64_t *ok, fic_str *err) { (void)ok; (void)err; OUT("playground"); return 1; }
int t5_serve_resume(int64_t number, fic_str *err) { (void)number; (void)err; OUT("playground"); return 1; }
int t5_pg_start(const char *exe, size_t e, const char *args, size_t m, const char *cwd, size_t c, const char *out, size_t o,
                const char *er, size_t r, int64_t *ok, fic_str *err) {
  (void)exe; (void)e; (void)args; (void)m; (void)cwd; (void)c; (void)out; (void)o; (void)er; (void)r; (void)ok; (void)err; OUT("playground"); return 1;
}
int t5_pg_poll(int64_t child, int64_t *ok) { (void)child; (void)ok; OUT("playground"); return 1; }
int t5_pg_kill(int64_t child) { (void)child; OUT("playground"); return 1; }
int t5_pg_limit(int64_t mb) { (void)mb; OUT("playground"); return 1; }
int t5_pg_token(fic_str *ok) { (void)ok; OUT("playground"); return 1; }
int t5_pg_open(const char *p, size_t n, int64_t *ok) { (void)p; (void)n; (void)ok; OUT("playground"); return 1; }
int t5_pg_link(const char *p, size_t n, int64_t *ok) { (void)p; (void)n; (void)ok; OUT("playground"); return 1; }
fic_ffi_vec t5_gzip(const uint8_t *a, size_t n) { (void)a; (void)n; OUT("gzip (the page of --target=wasm)"); fic_ffi_vec v; memset(&v, 0, sizeof v); return v; }

/* t5_assets.c (reactor's pages, about 300 KB) is left out with reactor */
fic_ffi_vec t5_asset(int64_t which) { (void)which; OUT("reactor (its pages)"); fic_ffi_vec v; memset(&v, 0, sizeof v); return v; }
/* t5_lsp.c (L5) is left out with the other servers: `ficus lsp` stops with a message */
int t5_lsp_wait(int64_t ms, int64_t *ok) { (void)ms; (void)ok; OUT("lsp"); return 1; }
int t5_lsp_line(fic_ffi_bytes_t *ok) { (void)ok; OUT("lsp"); return 1; }
int t5_lsp_read(int64_t want, fic_ffi_bytes_t *ok) { (void)want; (void)ok; OUT("lsp"); return 1; }
int t5_lsp_write(const uint8_t *data, size_t len) { (void)data; (void)len; OUT("lsp"); return 1; }
int t5_lsp_sleep(int64_t ms) { (void)ms; OUT("lsp"); return 1; }
