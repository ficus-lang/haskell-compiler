{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.MtSites
  ( siteBlockMt
  )
  where


-- T1c-4: the allocation site counters (Firmiana.Mono.CGen.Values.siteBlock: FIRMIANA_ALLOC_SITES=1, -DFMN_SITES) of an MT program. Each
-- thread counts in a table of its own, linked into a list when the thread first counts; the report at the program's end (the workers
-- are joined) adds them up. The table of the live objects (pointer, site, activation) is one for the program, under a lock, because an
-- object may be freed by another thread than the one that made it; the number of an activation says its thread (the top 16 bits), so
-- such an object is never taken for one of the freeing activation. The report has the lines of an ST program; its total is each thread's
-- allocations up to the end of the last activation it ran.


import qualified Data.List as List


siteBlockMt :: [String] -> [String]
siteBlockMt tab =
  [ "#ifdef FMN_SITES"
  , "#include <stdint.h>"
  , "#define FMN_NSITES " ++ show (max 1 (length tab))
  , "static const char *const fmn_site_name[FMN_NSITES] = {" ++ (if null tab then "\"\"" else List.intercalate ", " (map show tab)) ++ "};"
  , "typedef struct fmn_sites { size_t cnt[FMN_NSITES], exec[FMN_NSITES], fsame[FMN_NSITES], fother[FMN_NSITES], t0, total; uint64_t cur, ctr; struct fmn_sites *next; } fmn_sites;"
  , "static FMN_TLS fmn_sites *fmn_site_my; static fmn_sites *fmn_site_all; static uint64_t fmn_site_threads; static char fmn_site_lock;"
  , "static fmn_sites *fmn_site_me(void) {"
  , "  fmn_sites *s = fmn_site_my;"
  , "  if (s != NULL) return s;"
  , "  s = (fmn_sites *)calloc(1, sizeof *s);"
  , "  if (s == NULL) fmn_oom();"
  , "  FMN_MT_LOCK(fmn_site_lock);"
  , "  s->ctr = fmn_site_threads++ << 48; s->next = fmn_site_all; __atomic_store_n(&fmn_site_all, s, __ATOMIC_RELEASE);"
  , "  FMN_MT_UNLOCK(fmn_site_lock);"
  , "  fmn_site_my = s;"
  , "  return s;"
  , "}"
  , "typedef struct { uint64_t prev; } fmn_fr_t;"
  , "static fmn_fr_t fmn_fr_enter(void) { fmn_sites *s = fmn_site_me(); fmn_fr_t f; f.prev = s->cur; s->cur = ++s->ctr; return f; }"
  , "static void fmn_fr_leave(fmn_fr_t *f) { fmn_sites *s = fmn_site_me(); s->cur = f->prev; s->total = fmn_total_allocs; }"
  , "typedef struct { void *p; uint64_t frame; uint32_t site; } fmn_se;      /* p: NULL empty, (void *)1 deleted; under fmn_site_lock */"
  , "static fmn_se *fmn_st; static size_t fmn_st_cap, fmn_st_used, fmn_st_live;"
  , "extern void __real_free(void *);"
  , "static size_t fmn_st_h(void *p, size_t cap) { return (size_t)((((uint64_t)(uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ull) >> 28) & (cap - 1); }"
  , "static void fmn_st_grow(void) {"
  , "  size_t ocap = fmn_st_cap, ncap = ocap == 0 ? ((size_t)1 << 20) : (fmn_st_live * 4 >= ocap ? ocap * 2 : ocap), i;"
  , "  fmn_se *o = fmn_st, *n = (fmn_se *)calloc(ncap, sizeof(fmn_se));"
  , "  if (n == NULL) fmn_oom();"
  , "  fmn_st = n; fmn_st_cap = ncap; fmn_st_used = 0;"
  , "  for (i = 0; i < ocap; i++) if (o[i].p != NULL && o[i].p != (void *)1) {"
  , "    size_t j = fmn_st_h(o[i].p, ncap); while (n[j].p != NULL) j = (j + 1) & (ncap - 1);"
  , "    n[j] = o[i]; fmn_st_used++;"
  , "  }"
  , "  if (o != NULL) __real_free(o);"
  , "}"
  , "static void fmn_st_put(void *p, uint32_t site, uint64_t frame) {"
  , "  size_t m, i, t = (size_t)-1; int isnew = 1;"
  , "  FMN_MT_LOCK(fmn_site_lock);"
  , "  if ((fmn_st_used + 1) * 2 > fmn_st_cap) fmn_st_grow();"
  , "  m = fmn_st_cap - 1;"
  , "  for (i = fmn_st_h(p, fmn_st_cap);; i = (i + 1) & m) {"
  , "    void *q = fmn_st[i].p;"
  , "    if (q == p) { t = i; isnew = 0; break; }"
  , "    if (q == (void *)1) { if (t == (size_t)-1) t = i; continue; }"
  , "    if (q == NULL) { if (t == (size_t)-1) { t = i; fmn_st_used++; } break; }"
  , "  }"
  , "  if (isnew) fmn_st_live++;"
  , "  fmn_st[t].p = p; fmn_st[t].site = site; fmn_st[t].frame = frame;"
  , "  FMN_MT_UNLOCK(fmn_site_lock);"
  , "}"
  , "void __wrap_free(void *p) {"
  , "  if (p != NULL && __atomic_load_n(&fmn_site_all, __ATOMIC_RELAXED) != NULL) {"
  , "    fmn_sites *s = fmn_site_me();"
  , "    FMN_MT_LOCK(fmn_site_lock);"
  , "    if (fmn_st_cap != 0) {"
  , "      size_t m = fmn_st_cap - 1, i;"
  , "      for (i = fmn_st_h(p, fmn_st_cap);; i = (i + 1) & m) {"
  , "        void *q = fmn_st[i].p;"
  , "        if (q == NULL) break;"
  , "        if (q == p) {"
  , "          if (fmn_st[i].frame == s->cur) s->fsame[fmn_st[i].site]++; else s->fother[fmn_st[i].site]++;"
  , "          fmn_st[i].p = (void *)1; fmn_st_live--; break;"
  , "        }"
  , "      }"
  , "    }"
  , "    FMN_MT_UNLOCK(fmn_site_lock);"
  , "  }"
  , "  __real_free(p);"
  , "}"
  , "static void fmn_site_report(void) {"
  , "  size_t i, sum = 0, total = 0;"
  , "  { const fmn_sites *s; for (s = fmn_site_all; s != NULL; s = s->next) total += s->total; }"
  , "  for (i = 0; i < FMN_NSITES; i++) {"
  , "    size_t cnt = 0, exec = 0, same = 0, other = 0;"
  , "    const fmn_sites *s;"
  , "    for (s = fmn_site_all; s != NULL; s = s->next) { cnt += s->cnt[i]; exec += s->exec[i]; same += s->fsame[i]; other += s->fother[i]; }"
  , "    if (exec == 0) continue;"
  , "    sum += cnt;"
  , "    fprintf(stderr, \"FMN_SITE %zu\\t%zu\\t%zu\\t%zu\\t%zu\\t%s\\n\", i, cnt, exec, same, other, fmn_site_name[i]);"
  , "  }"
  , "  fprintf(stderr, \"FMN_SITE_TOTAL allocs %zu attributed %zu\\n\", total, sum);"
  , "}"
  , "__attribute__((constructor)) static void fmn_site_init(void) { atexit(fmn_site_report); }"
  , "#define FMN_ENTER() fmn_fr_t fmn_fr __attribute__((cleanup(fmn_fr_leave))) = fmn_fr_enter()"
  , "#define FMN_SITE_PRE() (fmn_site_me()->t0 = fmn_total_allocs)"
  , "#define FMN_SITE_POST(n, o) do { fmn_sites *s_ = fmn_site_me(); s_->cnt[n] += fmn_total_allocs - s_->t0; s_->exec[n]++; fmn_st_put((void *)(o), (uint32_t)(n), s_->cur); } while (0)"
  , "#else"
  , "#define FMN_ENTER()"
  , "#define FMN_SITE_PRE() ((void)0)"
  , "#define FMN_SITE_POST(n, o) ((void)0)"
  , "#endif"
  ]
