/* fic_ffi_loop.h -- Ficus GUI-R4e: the fd watches of runtime/fic_loop.h for C FFI shims (runtime/fic_ffi.h: fic_ffi_watch,
 * fic_ffi_unwatch). Emitted after fic_loop.h in a program with user externs (Ficus.Mono.FfiLoop), whose fic_loop_watch is static in
 * the program's unit. The program's thread only (a shim, a watch callback or a function run by fic_post). Natively the program's loop
 * polls the fd; in a native .gui the GUI host does (the watch and unwatch hooks of runtime/fic_host.h). A watch keeps the program
 * running after its last timer, as a pending token does: remove it when done. On Windows (WIN-B) a watch is of a socket or a handle. */
#ifndef FIC_FFI_LOOP_H
#define FIC_FFI_LOOP_H
#ifdef _WIN32
int fic_ffi_watch(intptr_t handle, int kind, int events, void (*cb)(intptr_t handle, int revents, void *env), void *env);
void fic_ffi_unwatch(int id);
int fic_ffi_watch(intptr_t handle, int kind, int events, void (*cb)(intptr_t handle, int revents, void *env), void *env) {
  int id;
  if (handle == 0 || handle == -1 || (kind != FIC_WATCH_SOCKET && kind != FIC_WATCH_HANDLE) || cb == NULL) return -1;
  id = fic_loop_watch(handle, events, cb, env);
  if (id > 0) fic_loop_ws[fic_loop_nw - 1].kind = kind;
  return id;
}
#else
int fic_ffi_watch(int fd, int events, void (*cb)(int fd, int revents, void *env), void *env);
void fic_ffi_unwatch(int id);
int fic_ffi_watch(int fd, int events, void (*cb)(int fd, int revents, void *env), void *env) {
  if (fd < 0 || cb == NULL) return -1;
  return fic_loop_watch(fd, events, cb, env);
}
#endif
void fic_ffi_unwatch(int id) { fic_loop_unwatch(id); }
#endif
