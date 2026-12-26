/* fmn_ffi_task_ports.h (Firmiana FFI-e1, FFI-D7): in a program with ports and an extern task, the host entries that run an update are
   these checked wrappers (fmn_app_start is not wrapped: a second call, the only one an extern can make, fails without running).
   The compiler renames the functions of runtime/fmn_ports.h to *_unchecked before the runtime (the runtime's own calls use them)
   and emits this file after it. */
#undef fmn_port_send
#undef fmn_port_send_json

int fmn_port_send(const char *port, fmn_hv v);
int fmn_port_send_json(const char *port, const char *text, size_t n);

int fmn_port_send(const char *port, fmn_hv v) { fmn_ffi_reentry("fmn_port_send"); return fmn_port_send_unchecked(port, v); }
int fmn_port_send_json(const char *port, const char *text, size_t n) {
  fmn_ffi_reentry("fmn_port_send_json");
  return fmn_port_send_json_unchecked(port, text, n);
}
