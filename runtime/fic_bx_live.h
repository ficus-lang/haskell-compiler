/* fic_bx_live.h -- R2 #2: the live global events of Browser.Events on the WASM reactor (embedded before runtime/fic_browser.h by
 * Ficus.Mono.BrowserFx).
 *
 * A listener's event runs `sendToSelf event` in a new process; the manager decodes it in its onSelfMsg, at least two steps later.
 * A decoder that misses a field asks the shim for a larger snapshot of that event (dom_more), so the event must still be live when
 * the manager decodes it. Under WASM-yield a budget stop can fall between the spawn and the decode (always with
 * FIC_WASM_YIELD_STEPS=1), so the event is not live "while fic_bx_event runs" but per event: an entry {value, current snapshot, id}
 * is kept until the manager's step that decoded it has ended, which is when nothing but the entry holds the value (its count;
 * checked by fic_bx_live_sweep at the end of every outermost export, fic_wasm_next). The id names the event to the shim (the
 * shim keeps the event and its trie until dom_end(id)). Without counts (--no-rc) the entries end only by age (FIC_BX_LIVE_MAX, the
 * oldest first) and at the program's end. Natively there is no host and no entry. */

#ifndef FIC_BX_LIVE_MAX
#  define FIC_BX_LIVE_MAX 64
#endif

typedef struct { fic_ref val, cur; int32_t id; } fic_bx_live_t;   /* val: the value given to sendToSelf (counted, compared by
                                                                      pointer); cur: its largest snapshot so far (counted) */
static fic_bx_live_t fic_bx_lv[FIC_BX_LIVE_MAX];
static int fic_bx_nlv;

#ifdef FIC_WASM_REACTOR
/* the event id is no longer needed: the shim forgets the event (and writes its trace line, with the snapshot as it grew) */
__attribute__((import_module("ficus"), import_name("dom_end"))) void fic_host_dom_end(int32_t id);
#endif

static void fic_bx_live_end(int k) {
  fic_bx_live_t e = fic_bx_lv[k];
  memmove(&fic_bx_lv[k], &fic_bx_lv[k + 1], (size_t)(fic_bx_nlv - k - 1) * sizeof e);
  fic_bx_nlv--;
#ifdef FIC_WASM_REACTOR
  fic_host_dom_end(e.id);
#endif
  FIC_RC_DROP(e.cur);
  FIC_RC_DROP(e.val);
}

/* a new live event (ev borrowed: the entry takes two counts, as value and as current snapshot) */
static FIC_UNUSED void fic_bx_live_add(fic_ref ev, int32_t id) {
  if (fic_bx_nlv == FIC_BX_LIVE_MAX) fic_bx_live_end(0);
  FIC_RC_DUP(ev); FIC_RC_DUP(ev);
  fic_bx_lv[fic_bx_nlv].val = ev; fic_bx_lv[fic_bx_nlv].cur = ev; fic_bx_lv[fic_bx_nlv].id = id;
  fic_bx_nlv++;
}

/* the entry of a value given to sendToSelf, else -1 */
static FIC_UNUSED int fic_bx_live_of(fic_ref val) {
  int k;
  for (k = fic_bx_nlv - 1; k >= 0; k--) if (fic_bx_lv[k].val == val) return k;
  return -1;
}
static FIC_UNUSED int fic_bx_live_by_id(int32_t id) {
  int k;
  for (k = fic_bx_nlv - 1; k >= 0; k--) if (fic_bx_lv[k].id == id) return k;
  return -1;
}

/* ends every entry whose value only the entry holds: the manager has decoded it (or dropped it: no subscription took it) */
static FIC_UNUSED void fic_bx_live_sweep(void) {
#ifdef FIC_RC
  int k = 0;
  while (k < fic_bx_nlv) {
    fic_bx_live_t *e = &fic_bx_lv[k];
    if (e->val->rc == (e->cur == e->val ? 2u : 1u)) fic_bx_live_end(k); else k++;
  }
#endif
}

/* the program's end: every entry goes */
static FIC_UNUSED void fic_bx_live_clear(void) { while (fic_bx_nlv > 0) fic_bx_live_end(fic_bx_nlv - 1); }
