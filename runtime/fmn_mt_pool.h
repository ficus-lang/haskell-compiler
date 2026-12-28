/* fmn_mt_pool.h -- T1c-1: the pool of the MT runtime (fmn_rt.h includes it in place of the ST slabs, inside #ifndef FMN_NO_POOL; see
 * fmn_mt_base.h). The heaps, the slabs and AL-2's bitmaps are in fmn_mt_slab.h, before this file. T1-D11, mimalloc's scheme:
 *   - each thread has its own free lists and bump region (FMN_TLS) and a heap record (malloc'd, so it outlives the thread) that owns its
 *     slabs and holds its remote list. A slab is FMN_SLAB_BYTES aligned (a block of twice the size; only the slab's pages are touched),
 *     so the slab of a cell is its address rounded down, and the slab's header names the owner heap;
 *   - a cell freed by another thread goes on its owner's remote list (a lock-free stack: pushes by any thread, the owner takes the whole
 *     list with one exchange, so there is no ABA); the owner drains it when one of its class lists is empty;
 *   - every heap is on a global list (taken under a lock when a thread makes its first slab), so the slabs of a thread that ended stay
 *     reachable: its cells may still be held by other threads, and frees of them still go to its remote list. They are given back by
 *     fmn_mt_pool_release_all, when every thread is done.
 * ALLOC-FIX: the link of a remote list is the cell's second word (below). With 4 byte pointers that is the header's tag, nptr and class byte,
 * which the owner still needs, so threads need 8 byte pointers. wasm32 without threads may have this text (FIRMIANA_MT=1): no cell is remote. */
#if !defined(__wasm__) || defined(__wasm_atomics__)
FMN_STATIC_ASSERT(sizeof(void *) >= sizeof(fmn_hdr), threads_need_8_byte_pointers);
#endif
static void fmn_heap_free_slabs(fmn_heap *h) {
  while (h->slabs != NULL) { fmn_slab *s = (fmn_slab *)h->slabs; h->slabs = s->next; free(s->block); }
  h->nslabs = 0; h->remote = NULL;
}
/* give every slab of this thread back (all its objects must be dead, in every thread); the heap record stays on the list, empty */
static void fmn_pool_release(void) {
  if (fmn_heap_self != NULL) fmn_heap_free_slabs(fmn_heap_self);
  fmn_pool_forget();
}
/* every heap's slabs and records back, the calling thread's included (every other thread has ended; all objects are dead) */
static void fmn_mt_pool_release_all(void) {
  fmn_heap *h;
  FMN_MT_LOCK(fmn_heaps_lock);
  h = fmn_heaps; fmn_heaps = NULL;
  FMN_MT_UNLOCK(fmn_heaps_lock);
  while (h != NULL) { fmn_heap *n = h->next; fmn_heap_free_slabs(h); free(h); h = n; }
  fmn_heap_self = NULL;
  fmn_pool_forget();
}
#ifdef FMN_HOST_RX
/* T1c-4 (fmn_mt_rx.h): the slabs and records of every other heap: the native GUI program has stopped, the workers have ended. This
   thread dropped what they left, objects that never crossed, so cells of their slabs are in its own class lists: taken out first */
static void fmn_mt_pool_release_others(void) {
  fmn_heap *h, *n;
  size_t c;
  for (c = 0; c <= FMN_MAX_CLASS; c++) {
    void **at = &fmn_free_list[c];
    while (*at != NULL) { if (FMN_SLAB_OF(*at)->owner != fmn_heap_self) *at = *(void **)*at; else at = (void **)*at; }
  }
  FMN_MT_LOCK(fmn_heaps_lock);
  h = fmn_heaps; fmn_heaps = NULL;
  while (h != NULL) {
    n = h->next;
    if (h == fmn_heap_self) { h->next = NULL; fmn_heaps = h; } else { fmn_heap_free_slabs(h); free(h); }
    h = n;
  }
  FMN_MT_UNLOCK(fmn_heaps_lock);
}
#endif
/* the cells other threads freed (the link is the cell's second word; the class is in its header) onto the class lists; the head of
   class c after that. AL-2: the first FMN_BULK_N only: they come back in the order of the other thread's walk, so the rest of a longer
   list is marked in the pages (every cell of the list is of a slab of this heap: fmn_free_remote) */
static void *fmn_pool_take_remote(size_t c) {
  void *r = fmn_heap_self != NULL ? __atomic_exchange_n(&fmn_heap_self->remote, (void *)NULL, __ATOMIC_ACQUIRE) : NULL;
#ifdef FMN_BITMAP_POOL
  size_t left = FMN_BULK_N;
#endif
  while (r != NULL) {
    void *nx = ((void **)r)[1];
    unsigned k = ((fmn_hdr *)r)->cls & ~FMN_CLS_CROSSED;
#ifdef FMN_BITMAP_POOL
    if (left == 0) { fmn_pool_mark(r, k); r = nx; continue; }
    left--;
#endif
    *(void **)r = fmn_free_list[k]; fmn_free_list[k] = r;
    FMN_POISON((char *)r + 8, (size_t)k * 8 - 8);
    r = nx;
  }
  return fmn_free_list[c];
}
/* a cell of another thread's slab: onto its owner's remote list */
static void fmn_free_remote(void *o) {
  fmn_heap *h = FMN_SLAB_OF(o)->owner;
  void *top = __atomic_load_n(&h->remote, __ATOMIC_RELAXED);
  do ((void **)o)[1] = top;
  while (!__atomic_compare_exchange_n(&h->remote, &top, o, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED));
}
/* a cell for class c, whose list is empty: of the cells other threads gave back, else (AL-2) up to FMN_REFILL marked or fresh ones, the
   rest of which go on the list, else the next one of the bump region */
#ifdef FMN_BITMAP_POOL
static FMN_NOINLINE void *fmn_pool_refill(size_t c) {
  void *h = NULL;
  if (fmn_heap_self != NULL && __atomic_load_n(&fmn_heap_self->remote, __ATOMIC_RELAXED) != NULL) h = fmn_pool_take_remote(c);
  if (h == NULL) h = fmn_pool_take(c);
  if (h == NULL) h = fmn_pool_fresh(c);
  fmn_free_list[c] = *(void **)h;
  FMN_UNPOISON(h, c * 8);
  return h;
}
#else
static void *fmn_pool_refill(size_t c) {
  fmn_hdr *h = NULL;
  if (fmn_heap_self != NULL && __atomic_load_n(&fmn_heap_self->remote, __ATOMIC_RELAXED) != NULL) h = (fmn_hdr *)fmn_pool_take_remote(c);
  if (h != NULL) { fmn_free_list[c] = *(void **)h; FMN_UNPOISON((char *)h + 8, c * 8 - 8); }
  else { h = (fmn_hdr *)fmn_bump_alloc(c * 8); FMN_UNPOISON(h, c * 8); }
  return h;
}
#endif
