/* fmn_host_pre.h -- R4a: the start of a native reactor unit (runtime/fmn_host.h). The unit is
 *     runtime/fmn_host.h, this file, the WASM reactor's unit as it is (runtime/fmn_wasm_reactor.c with the program's C and the files
 *     WasmReactor appends), runtime/fmn_host_rx.c
 * so the generated C and the reactor's text stay one text for both targets. The renames below change that text natively only:
 *   - the drain's budget check `fmn_wasm_yield_go()` (WasmYield's patch of fmn_sched_enqueue) calls fmn_rx_yield_go, which stops the
 *     drain while a decode is parked and calls the host's decode_poll hook at every check, before the WASM budget; the definition in
 *     runtime/fmn_wasm_yield.h keeps its body as fmn_wasm_yield_go_wasm (an empty argument for the call, `void` for the declaration
 *     and the definition, C99 6.10.3, as fmn_wasm_reactor.c does with fmn_sched_run);
 *   - a manager's receive (fmn_sched_step's call `fmn_sched_receive(p, ...)`) goes through fmn_rx_receive, which parks a
 *     Browser.Events decode that asked for more of its event (async dom_more); the declaration and the definition keep the body as
 *     fmn_sched_receive_real (told apart by the first token of the first argument, as fmn_sched_bind_async in fmn_wasm_reactor.c:
 *     the type `fmn_proc` declares, the variable `p` calls; another name fails to compile);
 *   - fmn_wasm_out (a port's subscriber) is declared here and defined by runtime/fmn_host_rx.c with native attachment pointers (the
 *     WASM body, whose attachments are 32 bit words, is kept as the unused fmn_wasm_out_wasm).
 *   - fmn_wasm_bind_async (the bindings that wait: fmn_wasm_reactor.c's fmn_sched_bind_async) goes through fmn_rx_bind_async: in a program
 *     with workers (T1c-4, runtime/fmn_mt_rx.h) a worker posts the binding to the program thread; told apart as above by the first
 *     token of the first argument: the type `void` declares and defines, the variables `p` and `q` call.
 * The WASM attributes (export_name, import_module, import_name) are ignored natively: their warnings are off in this unit. */
#define FMN_HOST_RX 1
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

static int fmn_rx_yield_go(void);
#define fmn_wasm_yield_go(x) FMN_RXG_##x
#define FMN_RXG_ fmn_rx_yield_go()
#define FMN_RXG_void fmn_wasm_yield_go_wasm(void)

#define fmn_sched_receive(x, y, z) FMN_RXR_##x, y, z)
#define FMN_RXR_fmn_proc fmn_rx_receive(fmn_proc *p, fmn_task_recv *r, fmn_mail *m); static fmn_ref fmn_sched_receive_real(fmn_proc
#define FMN_RXR_p fmn_rx_receive(p

static void fmn_rx_bind_async(void *p, void *b);
#define fmn_wasm_bind_async(x, y) FMN_RXB_##x, y)
#define FMN_RXB_void fmn_wasm_bind_async_wasm(void
#define FMN_RXB_p fmn_rx_bind_async(p
#define FMN_RXB_q fmn_rx_bind_async(q

#define fmn_wasm_out(a, b) fmn_wasm_out(a, b); static void fmn_wasm_out_wasm(a, b)
