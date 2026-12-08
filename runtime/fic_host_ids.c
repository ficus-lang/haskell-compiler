/* GUI-U1 (GUI planner rev 580; gui-host docs/SECURITY-REVIEW.md U1): the ids, tickets and tokens a host passes to the fic_rx_*
 * entries (runtime/fic_host_rx.c). Each such entry asks here first whether the program issued the value and still holds it; one it
 * never issued (or already released, or out of range) is ignored: the entry does nothing else, reads and writes nothing through it,
 * and returns what a call with nothing to do returns (fic_rx_ignored in fic_host_rx.c). It never fails the program, also not while a
 * decode is parked (-4) and not in a program without the feature (no view, no Http, no File, no Browser.Events or Browser.Dom, no
 * ports). Each is counted; under FIC_STATS fic_rx_stop prints "FIC_STATS rx: unknown ids N".
 *   send, check   the port: an incoming port of fic_rx_ports, after fic_rx_start
 *   event_decode  the handler id (a fact of the view)        event_release  an id of the event table (fact or tagger chain)
 *   event_send, event_drop  a ticket of a decode whose message waits (its tagger chains are checked as before: a released one
 *                 drops the message, as Elm)
 *   global_event (a listener's token; the host's event id is still ended with the dom_end hook), dom_done, raf  a live token of
 *                 runtime/fic_browser.h of that kind
 *   complete, http_done, http_progress, file_done  a parked binding of runtime/fic_wasm_host.h of that kind
 *   ready         0 (fic_post's wake fd) or a live watch     dom_more  the parked decode's event id (in fic_host_rx.c)
 * The unit is the program's reactor unit, then this file, then fic_host_rx.c (HostReactor.unitText; ficus-tests/hostrx the same). */

static unsigned long fic_rx_n_unknown;

static int fic_rx_ids_port_in(int port) {
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
  return fic_wasm_started && !fic_wasm_stopping && port >= 0 && port < fic_nmgr && fic_mgrs[port].kind == FIC_MGR_PORT_IN;
#else
  (void)port;
  return 0;
#endif
}

#ifdef FIC_VDEV_FACT
static int fic_rx_ids_ticket(uint32_t ticket) {
  size_t i;
  for (i = 0; i < fic_vdev_nwait; i++) if (fic_vdev_waits[i].ticket == ticket) return 1;
  return 0;
}
static int fic_rx_ids_event(uint32_t id) { return id != 0 && id <= fic_vdev_len && fic_vdev_tab[id - 1].kind != 0; }
static int fic_rx_ids_handler(uint32_t hid) { return fic_vdev_get(hid, FIC_VDEV_FACT) != NULL; }
#endif

#ifdef FIC_BX_TABLE_H
static int fic_rx_ids_bx(int32_t token, int kind) {
  size_t i = fic_bx_slot_of(token);
  return i != fic_bx_len && fic_bx[i].kind == kind;
}
#endif

/* kind 0: a host_start binding (fic_rx_complete), 1: an Http request, 2: a File read */
static int fic_rx_ids_host(int32_t token, int kind) {
#ifdef FIC_WH_PARKED
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  int http = 0, file = 0;
  if (token <= 0 || i >= fic_wh_len || !fic_wh[i].live || fic_wh[i].gen != (uint16_t)((uint32_t)token >> 16)) return 0;
#  ifdef FIC_BIND_HTTP
  http = fic_wh_http(i) != 0;
#  endif
#  ifdef FIC_FILE_H
  file = fic_wh_file(i) != 0;
#  endif
  return kind == 1 ? http : kind == 2 ? file : !http && !file;
#else
  (void)token; (void)kind;
  return 0;
#endif
}

static int fic_rx_ids_watch(int32_t id) {
#ifdef FIC_LOOP_H
  return id == 0 || (id > 0 && fic_loop_find((int)id) != NULL);
#else
  (void)id;
  return 0;
#endif
}

static void fic_rx_ids_report(void) {
#ifdef FIC_STATS
  fprintf(stderr, "FIC_STATS rx: unknown ids %lu\n", fic_rx_n_unknown);
#endif
}
