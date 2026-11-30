/* fic_ffi_task_ports.h (Ficus FFI-e1, FFI-D7): in a program with ports and an extern task, the host entries that run an update are
   these checked wrappers (fic_app_start is not wrapped: a second call, the only one an extern can make, fails without running).
   The compiler renames the functions of runtime/fic_ports.h to *_unchecked before the runtime (the runtime's own calls use them)
   and emits this file after it. */
#undef fic_port_send
#undef fic_port_send_json

int fic_port_send(const char *port, fic_hv v);
int fic_port_send_json(const char *port, const char *text, size_t n);

int fic_port_send(const char *port, fic_hv v) { fic_ffi_reentry("fic_port_send"); return fic_port_send_unchecked(port, v); }
int fic_port_send_json(const char *port, const char *text, size_t n) {
  fic_ffi_reentry("fic_port_send_json");
  return fic_port_send_json_unchecked(port, text, n);
}
