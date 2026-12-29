/* GUI-U1 (GUI planner rev 580; gui-host docs/SECURITY-REVIEW.md U1): the ids, tickets and tokens a host passes to the fmn_rx_*
 * entries (runtime/fmn_host_rx.c). Each such entry asks here first whether the program issued the value and still holds it; one it
 * never issued (or already released, or out of range) is ignored: the entry does nothing else, reads and writes nothing through it,
 * and returns what a call with nothing to do returns (fmn_rx_ignored in fmn_host_rx.c). It never fails the program, also not while a
 * decode is parked (-4) and not in a program without the feature (no view, no Http, no File, no Browser.Events or Browser.Dom, no
 * ports). Each is counted; under FMN_STATS fmn_rx_stop prints "FMN_STATS rx: unknown ids N".
 *   send, check   the port: an incoming port of fmn_rx_ports, after fmn_rx_start
 *   event_decode  the handler id (a fact of the view)        event_release  an id of the event table (fact or tagger chain)
 *   event_send, event_drop  a ticket of a decode whose message waits (its tagger chains are checked as before: a released one
 *                 drops the message, as Elm)
 *   global_event (a listener's token; the host's event id is still ended with the dom_end hook), dom_done, raf  a live token of
 *                 runtime/fmn_browser.h of that kind
 *   complete, http_done, http_progress, file_done  a parked binding of runtime/fmn_wasm_host.h of that kind
 *   ready         0 (fmn_post's wake fd) or a live watch     dom_more  the parked decode's event id (in fmn_host_rx.c)
 * The unit is the program's reactor unit, then this file, then fmn_host_rx.c (HostReactor.unitText; firmiana-tests/hostrx the same). */

static __attribute__((unused)) unsigned long fmn_rx_n_unknown;

static int fmn_rx_ids_port_in(int port) {
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
  return fmn_wasm_started && !fmn_wasm_stopping && port >= 0 && port < fmn_nmgr && fmn_mgrs[port].kind == FMN_MGR_PORT_IN;
#else
  (void)port;
  return 0;
#endif
}

#ifdef FMN_VDEV_FACT
static int fmn_rx_ids_ticket(uint32_t ticket) {
  size_t i;
  for (i = 0; i < fmn_vdev_nwait; i++) if (fmn_vdev_waits[i].ticket == ticket) return 1;
  return 0;
}
static int fmn_rx_ids_event(uint32_t id) { return id != 0 && id <= fmn_vdev_len && fmn_vdev_tab[id - 1].kind != 0; }
static int fmn_rx_ids_handler(uint32_t hid) { return fmn_vdev_get(hid, FMN_VDEV_FACT) != NULL; }
#endif

#ifdef FMN_BX_TABLE_H
static int fmn_rx_ids_bx(int32_t token, int kind) {
  size_t i = fmn_bx_slot_of(token);
  return i != fmn_bx_len && fmn_bx[i].kind == kind;
}
#endif

/* kind 0: a host_start binding (fmn_rx_complete), 1: an Http request, 2: a File read */
static int fmn_rx_ids_host(int32_t token, int kind) {
#ifdef FMN_WH_PARKED
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  int http = 0, file = 0;
  if (token <= 0 || i >= fmn_wh_len || !fmn_wh[i].live || fmn_wh[i].gen != (uint16_t)((uint32_t)token >> 16)) return 0;
#  ifdef FMN_BIND_HTTP
  http = fmn_wh_http(i) != 0;
#  endif
#  ifdef FMN_FILE_H
  file = fmn_wh_file(i) != 0;
#  endif
  return kind == 1 ? http : kind == 2 ? file : !http && !file;
#else
  (void)token; (void)kind;
  return 0;
#endif
}

static int fmn_rx_ids_watch(int32_t id) {
#ifdef FMN_LOOP_H
  return id == 0 || (id > 0 && fmn_loop_find((int)id) != NULL);
#else
  (void)id;
  return 0;
#endif
}

static void fmn_rx_ids_report(void) {
#ifdef FMN_STATS
  fprintf(stderr, "FMN_STATS rx: unknown ids %lu\n", fmn_rx_n_unknown);
#endif
}
