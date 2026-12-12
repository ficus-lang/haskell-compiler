/* fic_host_pre.h -- R4a: the start of a native reactor unit (runtime/fic_host.h). The unit is
 *     runtime/fic_host.h, this file, the WASM reactor's unit as it is (runtime/fic_wasm_reactor.c with the program's C and the files
 *     WasmReactor appends), runtime/fic_host_rx.c
 * so the generated C and the reactor's text stay one text for both targets. The renames below change that text natively only:
 *   - the drain's budget check `fic_wasm_yield_go()` (WasmYield's patch of fic_sched_enqueue) calls fic_rx_yield_go, which stops the
 *     drain while a decode is parked and calls the host's decode_poll hook at every check, before the WASM budget; the definition in
 *     runtime/fic_wasm_yield.h keeps its body as fic_wasm_yield_go_wasm (an empty argument for the call, `void` for the declaration
 *     and the definition, C99 6.10.3, as fic_wasm_reactor.c does with fic_sched_run);
 *   - a manager's receive (fic_sched_step's call `fic_sched_receive(p, ...)`) goes through fic_rx_receive, which parks a
 *     Browser.Events decode that asked for more of its event (async dom_more); the declaration and the definition keep the body as
 *     fic_sched_receive_real (told apart by the first token of the first argument, as fic_sched_bind_async in fic_wasm_reactor.c:
 *     the type `fic_proc` declares, the variable `p` calls; another name fails to compile);
 *   - fic_wasm_out (a port's subscriber) is declared here and defined by runtime/fic_host_rx.c with native attachment pointers (the
 *     WASM body, whose attachments are 32 bit words, is kept as the unused fic_wasm_out_wasm).
 *   - fic_wasm_bind_async (the bindings that wait: fic_wasm_reactor.c's fic_sched_bind_async) goes through fic_rx_bind_async: in a program
 *     with workers (T1c-4, runtime/fic_mt_rx.h) a worker posts the binding to the program thread; told apart as above by the first
 *     token of the first argument: the type `void` declares and defines, the variables `p` and `q` call.
 * The WASM attributes (export_name, import_module, import_name) are ignored natively: their warnings are off in this unit. */
#define FIC_HOST_RX 1
#ifndef _POSIX_C_SOURCE
#  define _POSIX_C_SOURCE 200809L        /* before any system header: localtime_r, readlink, pipe (-std=c99) */
#endif
#if defined(__clang__)
#  pragma clang diagnostic ignored "-Wunknown-attributes"
#  pragma clang diagnostic ignored "-Wignored-attributes"
#endif
#if defined(__GNUC__)
#  pragma GCC diagnostic ignored "-Wattributes"
#  pragma GCC diagnostic ignored "-Wunused-function"
#endif

static int fic_rx_yield_go(void);
#define fic_wasm_yield_go(x) FIC_RXG_##x
#define FIC_RXG_ fic_rx_yield_go()
#define FIC_RXG_void fic_wasm_yield_go_wasm(void)

#define fic_sched_receive(x, y, z) FIC_RXR_##x, y, z)
#define FIC_RXR_fic_proc fic_rx_receive(fic_proc *p, fic_task_recv *r, fic_mail *m); static fic_ref fic_sched_receive_real(fic_proc
#define FIC_RXR_p fic_rx_receive(p

static void fic_rx_bind_async(void *p, void *b);
#define fic_wasm_bind_async(x, y) FIC_RXB_##x, y)
#define FIC_RXB_void fic_wasm_bind_async_wasm(void
#define FIC_RXB_p fic_rx_bind_async(p
#define FIC_RXB_q fic_rx_bind_async(q

#define fic_wasm_out(a, b) fic_wasm_out(a, b); static void fic_wasm_out_wasm(a, b)
