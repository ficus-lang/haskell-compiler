/* fic_mt_pool.h -- T1c-1: the pool of the MT runtime (fic_rt.h includes it in place of the ST slabs, inside #ifndef FIC_NO_POOL; see
 * fic_mt_base.h). T1-D11, mimalloc's scheme:
 *   - each thread has its own free lists and bump region (FIC_TLS) and a heap record (malloc'd, so it outlives the thread) that owns its
 *     slabs and holds its remote list. A slab is FIC_SLAB_BYTES aligned (a block of twice the size; only the slab's pages are touched),
 *     so the slab of a cell is its address rounded down, and the slab's header names the owner heap;
 *   - a cell freed by another thread goes on its owner's remote list (a lock-free stack: pushes by any thread, the owner takes the whole
 *     list with one exchange, so there is no ABA); the owner drains it when one of its class lists is empty;
 *   - every heap is on a global list (taken under a lock when a thread makes its first slab), so the slabs of a thread that ended stay
 *     reachable: its cells may still be held by other threads, and frees of them still go to its remote list. They are given back by
 *     fic_mt_pool_release_all, when every thread is done. */
#define FIC_SLAB_BYTES ((size_t)1 << 20)
typedef struct fic_heap { void *remote; void *slabs; struct fic_heap *next; size_t nslabs; } fic_heap;
typedef struct fic_slab { void *next; fic_heap *owner; void *block; void *spare; } fic_slab;
static FIC_TLS void *fic_free_list[FIC_MAX_CLASS + 1];
static FIC_TLS unsigned char *fic_bump, *fic_bump_end;
static FIC_TLS fic_heap *fic_heap_self;             /* NULL until the thread makes its first slab */
static FIC_TLS size_t fic_slab_count;               /* the slabs this thread made */
static fic_heap *fic_heaps; static unsigned char fic_heaps_lock;
#define FIC_SLAB_OF(o) ((fic_slab *)((uintptr_t)(o) & ~(uintptr_t)(FIC_SLAB_BYTES - 1)))

static fic_heap *fic_heap_new(void) {
  fic_heap *h = (fic_heap *)calloc(1, sizeof(fic_heap));
  if (h == NULL) abort();
  FIC_MT_LOCK(fic_heaps_lock);
  h->next = fic_heaps; fic_heaps = h;
  FIC_MT_UNLOCK(fic_heaps_lock);
  return h;
}

static void *fic_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fic_bump_end - fic_bump) < n) {
    unsigned char *block = (unsigned char *)malloc(2 * FIC_SLAB_BYTES), *slab;
    fic_slab *s;
    if (block == NULL) abort();
    if (fic_heap_self == NULL) fic_heap_self = fic_heap_new();
    slab = (unsigned char *)(((uintptr_t)block + FIC_SLAB_BYTES - 1) & ~(uintptr_t)(FIC_SLAB_BYTES - 1));
    s = (fic_slab *)slab;
    s->next = fic_heap_self->slabs; s->owner = fic_heap_self; s->block = block; s->spare = NULL;
    fic_heap_self->slabs = slab; fic_heap_self->nslabs++; fic_slab_count++;
    fic_bump = slab + sizeof(fic_slab); fic_bump_end = slab + FIC_SLAB_BYTES;
    FIC_POISON(fic_bump, (size_t)(fic_bump_end - fic_bump));
  }
  p = fic_bump; fic_bump += n;
  return p;
}
static void fic_heap_free_slabs(fic_heap *h) {
  while (h->slabs != NULL) { fic_slab *s = (fic_slab *)h->slabs; h->slabs = s->next; free(s->block); }
  h->nslabs = 0; h->remote = NULL;
}
/* give every slab of this thread back (all its objects must be dead, in every thread); the heap record stays on the list, empty */
static void fic_pool_release(void) {
  if (fic_heap_self != NULL) fic_heap_free_slabs(fic_heap_self);
  memset(fic_free_list, 0, sizeof fic_free_list);
  fic_bump = fic_bump_end = NULL; fic_slab_count = 0;
}
/* every heap's slabs and records back, the calling thread's included (every other thread has ended; all objects are dead) */
static void fic_mt_pool_release_all(void) {
  fic_heap *h;
  FIC_MT_LOCK(fic_heaps_lock);
  h = fic_heaps; fic_heaps = NULL;
  FIC_MT_UNLOCK(fic_heaps_lock);
  while (h != NULL) { fic_heap *n = h->next; fic_heap_free_slabs(h); free(h); h = n; }
  fic_heap_self = NULL;
  memset(fic_free_list, 0, sizeof fic_free_list);
  fic_bump = fic_bump_end = NULL; fic_slab_count = 0;
}
#ifdef FIC_HOST_RX
/* T1c-4 (fic_mt_rx.h): the slabs and records of every other heap: the native GUI program has stopped, the workers have ended. This
   thread dropped what they left, objects that never crossed, so cells of their slabs are in its own class lists: taken out first */
static void fic_mt_pool_release_others(void) {
  fic_heap *h, *n;
  size_t c;
  for (c = 0; c <= FIC_MAX_CLASS; c++) {
    void **at = &fic_free_list[c];
    while (*at != NULL) { if (FIC_SLAB_OF(*at)->owner != fic_heap_self) *at = *(void **)*at; else at = (void **)*at; }
  }
  FIC_MT_LOCK(fic_heaps_lock);
  h = fic_heaps; fic_heaps = NULL;
  while (h != NULL) {
    n = h->next;
    if (h == fic_heap_self) { h->next = NULL; fic_heaps = h; } else { fic_heap_free_slabs(h); free(h); }
    h = n;
  }
  FIC_MT_UNLOCK(fic_heaps_lock);
}
#endif
/* the cells other threads freed (the link is the cell's second word; the class is in its header) onto the class lists; the head of
   class c after that */
static void *fic_pool_take_remote(size_t c) {
  void *r = fic_heap_self != NULL ? __atomic_exchange_n(&fic_heap_self->remote, (void *)NULL, __ATOMIC_ACQUIRE) : NULL;
  while (r != NULL) {
    void *nx = ((void **)r)[1];
    unsigned k = ((fic_hdr *)r)->cls & ~FIC_CLS_CROSSED;
    *(void **)r = fic_free_list[k]; fic_free_list[k] = r;
    FIC_POISON((char *)r + 8, (size_t)k * 8 - 8);
    r = nx;
  }
  return fic_free_list[c];
}
/* a cell of another thread's slab: onto its owner's remote list */
static void fic_free_remote(void *o) {
  fic_heap *h = FIC_SLAB_OF(o)->owner;
  void *top = __atomic_load_n(&h->remote, __ATOMIC_RELAXED);
  do ((void **)o)[1] = top;
  while (!__atomic_compare_exchange_n(&h->remote, &top, o, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED));
}
/* the cell of a class list or the bump region for class c (the free list of c is empty) */
static void *fic_pool_refill(size_t c) {
  fic_hdr *h = NULL;
  if (fic_heap_self != NULL && __atomic_load_n(&fic_heap_self->remote, __ATOMIC_RELAXED) != NULL) h = (fic_hdr *)fic_pool_take_remote(c);
  if (h != NULL) { fic_free_list[c] = *(void **)h; FIC_UNPOISON((char *)h + 8, c * 8 - 8); }
  else { h = (fic_hdr *)fic_bump_alloc(c * 8); FIC_UNPOISON(h, c * 8); }
  return h;
}
