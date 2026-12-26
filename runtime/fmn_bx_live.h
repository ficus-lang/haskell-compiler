/* fmn_bx_live.h -- R2 #2: the live global events of Browser.Events on the WASM reactor (embedded before runtime/fmn_browser.h by
 * Firmiana.Mono.BrowserFx).
 *
 * A listener's event runs `sendToSelf event` in a new process; the manager decodes it in its onSelfMsg, at least two steps later.
 * A decoder that misses a field asks the shim for a larger snapshot of that event (dom_more), so the event must still be live when
 * the manager decodes it. Under WASM-yield a budget stop can fall between the spawn and the decode (always with
 * FMN_WASM_YIELD_STEPS=1), so the event is not live "while fmn_bx_event runs" but per event: an entry {value, current snapshot, id}
 * is kept until the manager's step that decoded it has ended, which is when nothing but the entry holds the value (its count;
 * checked by fmn_bx_live_sweep at the end of every outermost export, fmn_wasm_next). The id names the event to the shim (the
 * shim keeps the event and its trie until dom_end(id)). Without counts (--no-rc) the entries end only by age (FMN_BX_LIVE_MAX, the
 * oldest first) and at the program's end. Natively there is no host and no entry. */

#ifndef FMN_BX_LIVE_MAX
#  define FMN_BX_LIVE_MAX 64
#endif

typedef struct { fmn_ref val, cur; int32_t id; } fmn_bx_live_t;   /* val: the value given to sendToSelf (counted, compared by
                                                                      pointer); cur: its largest snapshot so far (counted) */
static fmn_bx_live_t fmn_bx_lv[FMN_BX_LIVE_MAX];
static int fmn_bx_nlv;

#ifdef FMN_WASM_REACTOR
/* the event id is no longer needed: the shim forgets the event (and writes its trace line, with the snapshot as it grew) */
__attribute__((import_module("firmiana"), import_name("dom_end"))) void fmn_host_dom_end(int32_t id);
#endif

static void fmn_bx_live_end(int k) {
  fmn_bx_live_t e = fmn_bx_lv[k];
  memmove(&fmn_bx_lv[k], &fmn_bx_lv[k + 1], (size_t)(fmn_bx_nlv - k - 1) * sizeof e);
  fmn_bx_nlv--;
#ifdef FMN_WASM_REACTOR
  fmn_host_dom_end(e.id);
#endif
  FMN_RC_DROP(e.cur);
  FMN_RC_DROP(e.val);
}

/* a new live event (ev borrowed: the entry takes two counts, as value and as current snapshot) */
static FMN_UNUSED void fmn_bx_live_add(fmn_ref ev, int32_t id) {
  if (fmn_bx_nlv == FMN_BX_LIVE_MAX) fmn_bx_live_end(0);
  FMN_RC_DUP(ev); FMN_RC_DUP(ev);
  fmn_bx_lv[fmn_bx_nlv].val = ev; fmn_bx_lv[fmn_bx_nlv].cur = ev; fmn_bx_lv[fmn_bx_nlv].id = id;
  fmn_bx_nlv++;
}

/* the entry of a value given to sendToSelf, else -1 */
static FMN_UNUSED int fmn_bx_live_of(fmn_ref val) {
  int k;
  for (k = fmn_bx_nlv - 1; k >= 0; k--) if (fmn_bx_lv[k].val == val) return k;
  return -1;
}
static FMN_UNUSED int fmn_bx_live_by_id(int32_t id) {
  int k;
  for (k = fmn_bx_nlv - 1; k >= 0; k--) if (fmn_bx_lv[k].id == id) return k;
  return -1;
}

/* ends every entry whose value only the entry holds: the manager has decoded it (or dropped it: no subscription took it) */
static FMN_UNUSED void fmn_bx_live_sweep(void) {
#ifdef FMN_RC
  int k = 0;
  while (k < fmn_bx_nlv) {
    fmn_bx_live_t *e = &fmn_bx_lv[k];
    if (e->val->rc == (e->cur == e->val ? 2u : 1u)) fmn_bx_live_end(k); else k++;
  }
#endif
}

/* the program's end: every entry goes */
static FMN_UNUSED void fmn_bx_live_clear(void) { while (fmn_bx_nlv > 0) fmn_bx_live_end(fmn_bx_nlv - 1); }
