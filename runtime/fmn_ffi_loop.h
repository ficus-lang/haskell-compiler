/* fmn_ffi_loop.h -- Firmiana GUI-R4e: the fd watches of runtime/fmn_loop.h for C FFI shims (runtime/fmn_ffi.h: fmn_ffi_watch,
 * fmn_ffi_unwatch). Emitted after fmn_loop.h in a program with user externs (Firmiana.Mono.FfiLoop), whose fmn_loop_watch is static in
 * the program's unit. The program's thread only (a shim, a watch callback or a function run by fmn_post). Natively the program's loop
 * polls the fd; in a native .gui the GUI host does (the watch and unwatch hooks of runtime/fmn_host.h). A watch keeps the program
 * running after its last timer, as a pending token does: remove it when done. On Windows (WIN-B) a watch is of a socket or a handle. */
#ifndef FMN_FFI_LOOP_H
#define FMN_FFI_LOOP_H
#ifdef _WIN32
int fmn_ffi_watch(intptr_t handle, int kind, int events, void (*cb)(intptr_t handle, int revents, void *env), void *env);
void fmn_ffi_unwatch(int id);
int fmn_ffi_watch(intptr_t handle, int kind, int events, void (*cb)(intptr_t handle, int revents, void *env), void *env) {
  int id;
  if (handle == 0 || handle == -1 || (kind != FMN_WATCH_SOCKET && kind != FMN_WATCH_HANDLE) || cb == NULL) return -1;
  id = fmn_loop_watch(handle, events, cb, env);
  if (id > 0) fmn_loop_ws[fmn_loop_nw - 1].kind = kind;
  return id;
}
#else
int fmn_ffi_watch(int fd, int events, void (*cb)(int fd, int revents, void *env), void *env);
void fmn_ffi_unwatch(int id);
int fmn_ffi_watch(int fd, int events, void (*cb)(int fd, int revents, void *env), void *env) {
  if (fd < 0 || cb == NULL) return -1;
  return fmn_loop_watch(fd, events, cb, env);
}
#endif
void fmn_ffi_unwatch(int id) { fmn_loop_unwatch(id); }
#endif
