{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.MtSites
  ( siteBlockMt
  )
  where


-- T1c-4: the allocation site counters (Ficus.Mono.CGen.Values.siteBlock: FICUS_ALLOC_SITES=1, -DFIC_SITES) of an MT program. Each
-- thread counts in a table of its own, linked into a list when the thread first counts; the report at the program's end (the workers
-- are joined) adds them up. The table of the live objects (pointer, site, activation) is one for the program, under a lock, because an
-- object may be freed by another thread than the one that made it; the number of an activation says its thread (the top 16 bits), so
-- such an object is never taken for one of the freeing activation. The report has the lines of an ST program; its total is each thread's
-- allocations up to the end of the last activation it ran.


import qualified Data.List as List


siteBlockMt :: [String] -> [String]
siteBlockMt tab =
  [ "#ifdef FIC_SITES"
  , "#include <stdint.h>"
  , "#define FIC_NSITES " ++ show (max 1 (length tab))
  , "static const char *const fic_site_name[FIC_NSITES] = {" ++ (if null tab then "\"\"" else List.intercalate ", " (map show tab)) ++ "};"
  , "typedef struct fic_sites { size_t cnt[FIC_NSITES], exec[FIC_NSITES], fsame[FIC_NSITES], fother[FIC_NSITES], t0, total; uint64_t cur, ctr; struct fic_sites *next; } fic_sites;"
  , "static FIC_TLS fic_sites *fic_site_my; static fic_sites *fic_site_all; static uint64_t fic_site_threads; static char fic_site_lock;"
  , "static fic_sites *fic_site_me(void) {"
  , "  fic_sites *s = fic_site_my;"
  , "  if (s != NULL) return s;"
  , "  s = (fic_sites *)calloc(1, sizeof *s);"
  , "  if (s == NULL) abort();"
  , "  FIC_MT_LOCK(fic_site_lock);"
  , "  s->ctr = fic_site_threads++ << 48; s->next = fic_site_all; __atomic_store_n(&fic_site_all, s, __ATOMIC_RELEASE);"
  , "  FIC_MT_UNLOCK(fic_site_lock);"
  , "  fic_site_my = s;"
  , "  return s;"
  , "}"
  , "typedef struct { uint64_t prev; } fic_fr_t;"
  , "static fic_fr_t fic_fr_enter(void) { fic_sites *s = fic_site_me(); fic_fr_t f; f.prev = s->cur; s->cur = ++s->ctr; return f; }"
  , "static void fic_fr_leave(fic_fr_t *f) { fic_sites *s = fic_site_me(); s->cur = f->prev; s->total = fic_total_allocs; }"
  , "typedef struct { void *p; uint64_t frame; uint32_t site; } fic_se;      /* p: NULL empty, (void *)1 deleted; under fic_site_lock */"
  , "static fic_se *fic_st; static size_t fic_st_cap, fic_st_used, fic_st_live;"
  , "extern void __real_free(void *);"
  , "static size_t fic_st_h(void *p, size_t cap) { return (size_t)((((uint64_t)(uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ull) >> 28) & (cap - 1); }"
  , "static void fic_st_grow(void) {"
  , "  size_t ocap = fic_st_cap, ncap = ocap == 0 ? ((size_t)1 << 20) : (fic_st_live * 4 >= ocap ? ocap * 2 : ocap), i;"
  , "  fic_se *o = fic_st, *n = (fic_se *)calloc(ncap, sizeof(fic_se));"
  , "  if (n == NULL) abort();"
  , "  fic_st = n; fic_st_cap = ncap; fic_st_used = 0;"
  , "  for (i = 0; i < ocap; i++) if (o[i].p != NULL && o[i].p != (void *)1) {"
  , "    size_t j = fic_st_h(o[i].p, ncap); while (n[j].p != NULL) j = (j + 1) & (ncap - 1);"
  , "    n[j] = o[i]; fic_st_used++;"
  , "  }"
  , "  if (o != NULL) __real_free(o);"
  , "}"
  , "static void fic_st_put(void *p, uint32_t site, uint64_t frame) {"
  , "  size_t m, i, t = (size_t)-1; int isnew = 1;"
  , "  FIC_MT_LOCK(fic_site_lock);"
  , "  if ((fic_st_used + 1) * 2 > fic_st_cap) fic_st_grow();"
  , "  m = fic_st_cap - 1;"
  , "  for (i = fic_st_h(p, fic_st_cap);; i = (i + 1) & m) {"
  , "    void *q = fic_st[i].p;"
  , "    if (q == p) { t = i; isnew = 0; break; }"
  , "    if (q == (void *)1) { if (t == (size_t)-1) t = i; continue; }"
  , "    if (q == NULL) { if (t == (size_t)-1) { t = i; fic_st_used++; } break; }"
  , "  }"
  , "  if (isnew) fic_st_live++;"
  , "  fic_st[t].p = p; fic_st[t].site = site; fic_st[t].frame = frame;"
  , "  FIC_MT_UNLOCK(fic_site_lock);"
  , "}"
  , "void __wrap_free(void *p) {"
  , "  if (p != NULL && __atomic_load_n(&fic_site_all, __ATOMIC_RELAXED) != NULL) {"
  , "    fic_sites *s = fic_site_me();"
  , "    FIC_MT_LOCK(fic_site_lock);"
  , "    if (fic_st_cap != 0) {"
  , "      size_t m = fic_st_cap - 1, i;"
  , "      for (i = fic_st_h(p, fic_st_cap);; i = (i + 1) & m) {"
  , "        void *q = fic_st[i].p;"
  , "        if (q == NULL) break;"
  , "        if (q == p) {"
  , "          if (fic_st[i].frame == s->cur) s->fsame[fic_st[i].site]++; else s->fother[fic_st[i].site]++;"
  , "          fic_st[i].p = (void *)1; fic_st_live--; break;"
  , "        }"
  , "      }"
  , "    }"
  , "    FIC_MT_UNLOCK(fic_site_lock);"
  , "  }"
  , "  __real_free(p);"
  , "}"
  , "static void fic_site_report(void) {"
  , "  size_t i, sum = 0, total = 0;"
  , "  { const fic_sites *s; for (s = fic_site_all; s != NULL; s = s->next) total += s->total; }"
  , "  for (i = 0; i < FIC_NSITES; i++) {"
  , "    size_t cnt = 0, exec = 0, same = 0, other = 0;"
  , "    const fic_sites *s;"
  , "    for (s = fic_site_all; s != NULL; s = s->next) { cnt += s->cnt[i]; exec += s->exec[i]; same += s->fsame[i]; other += s->fother[i]; }"
  , "    if (exec == 0) continue;"
  , "    sum += cnt;"
  , "    fprintf(stderr, \"FIC_SITE %zu\\t%zu\\t%zu\\t%zu\\t%zu\\t%s\\n\", i, cnt, exec, same, other, fic_site_name[i]);"
  , "  }"
  , "  fprintf(stderr, \"FIC_SITE_TOTAL allocs %zu attributed %zu\\n\", total, sum);"
  , "}"
  , "__attribute__((constructor)) static void fic_site_init(void) { atexit(fic_site_report); }"
  , "#define FIC_ENTER() fic_fr_t fic_fr __attribute__((cleanup(fic_fr_leave))) = fic_fr_enter()"
  , "#define FIC_SITE_PRE() (fic_site_me()->t0 = fic_total_allocs)"
  , "#define FIC_SITE_POST(n, o) do { fic_sites *s_ = fic_site_me(); s_->cnt[n] += fic_total_allocs - s_->t0; s_->exec[n]++; fic_st_put((void *)(o), (uint32_t)(n), s_->cur); } while (0)"
  , "#else"
  , "#define FIC_ENTER()"
  , "#define FIC_SITE_PRE() ((void)0)"
  , "#define FIC_SITE_POST(n, o) ((void)0)"
  , "#endif"
  ]
