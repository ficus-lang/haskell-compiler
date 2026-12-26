/* fmn_mt_base.h -- T1c-1 (docs/T1C-REFRESH.md sections 3 and 8): the constants of the multi-thread (MT) runtime. Not a header of its
 * own: fmn_rt.h includes it, in place of the ST definition of FMN_IMMORTAL, when FMN_MT is defined.
 *
 * How the MT runtime is put together. fmn_rt.h (and fmn_vector.h, fmn_lazy.h, fmn_vdom_diff.h) keep the single-thread (ST) text; every
 * block that differs in MT mode is a group
 *
 *     #ifndef FMN_MT
 *     <the ST text>
 *     #else
 *     <the MT text: an #include "fmn_mt_*.h" of the MT code, or one line naming what those headers define>
 *     #endif
 *
 * A C compiler that includes fmn_rt.h picks the variant by -DFMN_MT (the runtime tests). The Firmiana compiler expands the groups when it
 * embeds the runtime (Firmiana.Mono.Embed): an ST program gets the ST text only, without the four directive lines, so its C is the C of
 * before byte for byte; an MT program (FIRMIANA_MT=1 for now; by reachability in T1c-2) gets the MT text with the fmn_mt_*.h files put in
 * place of their #include lines and `#define FMN_MT 1` at the top. runtime/mt_select.py applies the same rule (tests, examples.py).
 *
 * The MT rules (T1-D9 to T1-D11, refreshed by T1c-m):
 *   - the count of a LOCAL object (reachable from one domain, so from one thread) is a plain integer, as in ST mode;
 *   - a SHARED object has bit 31 set (FMN_SHARED | count) and is counted with atomics; statics and globals made sticky have
 *     FMN_IMMORTAL = FMN_SHARED | FMN_STICKY, and nothing changes their count. dup: `if ((int32_t)rc >= 0) rc++`; drop:
 *     `if ((int32_t)rc > 1) rc--; else if (rc == 1) free; else flagged path`; the release of a child in the drop has the same test;
 *   - a cell that leaves its domain (moved with count 1 or marked shared by the crossing walk, fmn_mt_cross.h) gets FMN_CLS_CROSSED in
 *     its size class byte. fmn_free_obj pushes a cell of a plain pool class (2..FMN_MAX_CLASS) on this thread's list with no other
 *     test: such a cell never left the thread that allocated it. Every other class (huge, malloc, crossed) takes the out of line path,
 *     where a crossed cell is tested for its owner: its own slab's list, or the owner's remote list. So the owner test runs only for
 *     cells that crossed (T1c-m finding 1), and a foreign cell is given back to its owner, never adopted (adoption grew the slabs of a
 *     consumer by 444 MB in T1c-m);
 *   - the pool is per thread (FMN_TLS free lists and bump region); the slabs belong to a heap record that outlives its thread;
 *   - the counters (fmn_live_objects, ..., FMN_STATS) are per thread; a thread that ends folds them into global sums
 *     (fmn_mt_thread_end) and fmn_shutdown adds those to its own, so `live 0` still holds for the whole program;
 *   - the exclusive rule (T1-D10): at HOIST's entry (fmn_vector_own) and in FMN_VECTOR_UNIQUE_AT / _ROOM, a flagged object whose
 *     acquire-loaded count is FMN_SHARED | 1 has one holder and no way to get another: it is made local (rc = 1), out of line.
 *
 * Reads of a count in the fast paths are plain loads (as Koka and Lean 4 do: a local object is touched by one thread only, and the
 * flag of a shared one never goes away while others hold it); under ThreadSanitizer they are relaxed atomic loads (FMN_RC_READ), so
 * TSan sees no race. */
#define FMN_SHARED          0x80000000u   /* an object reachable from more than one domain: counted with atomics */
#define FMN_STICKY          0x40000000u   /* with FMN_SHARED: a static or a global made sticky; its count never changes */
#define FMN_IMMORTAL        0xC0000000u   /* MT: statics are shared and sticky (T1-D9) */
#define FMN_CLS_CROSSED     0x80u         /* in the size class byte: the cell left its domain, its slab may be another thread's */
#if defined(__TINYC__)
#  define FMN_TLS                         /* tcc has no TLS: an MT program runs on one thread there (T1-D11) */
/* T1c-2: nor the __atomic builtins. A program that reaches Concurrent.spawn is an MT program, also when tcc builds it: on one thread
   the builtins are the plain operations */
#  define __ATOMIC_RELAXED 0
#  define __ATOMIC_ACQUIRE 2
#  define __ATOMIC_RELEASE 3
#  define __ATOMIC_ACQ_REL 4
#  define __ATOMIC_SEQ_CST 5
#  define __atomic_load_n(p, o)                         (*(p))
#  define __atomic_store_n(p, v, o)                     ((void)(*(p) = (v)))
#  define __atomic_fetch_add(p, v, o)                   ({ __typeof__(*(p)) fmn_o_ = *(p); *(p) = fmn_o_ + (v); fmn_o_; })
#  define __atomic_add_fetch(p, v, o)                   (*(p) += (v))
#  define __atomic_sub_fetch(p, v, o)                   (*(p) -= (v))
#  define __atomic_exchange_n(p, v, o)                  ({ __typeof__(*(p)) fmn_o_ = *(p); *(p) = (v); fmn_o_; })
#  define __atomic_compare_exchange_n(p, e, d, w, s, f) ({ int fmn_ok_ = *(p) == *(e); if (fmn_ok_) *(p) = (d); else *(e) = *(p); fmn_ok_; })
#  define __atomic_test_and_set(p, o)                   ({ int fmn_o_ = *(p) != 0; *(p) = 1; fmn_o_; })
#  define __atomic_clear(p, o)                          ((void)(*(p) = 0))
#else
#  define FMN_TLS __thread
#endif
#if defined(__SANITIZE_THREAD__)
#  define FMN_MT_TSAN 1
#elif defined(__has_feature)
#  if __has_feature(thread_sanitizer)
#    define FMN_MT_TSAN 1
#  endif
#endif
/* out of line and cold: the exclusive rule's reclaim (inlined into fmn_vector_own it cost fannkuch_vec 14% more instructions) and the
   rare free path. The flagged release of a child stays inline: out of line it cost bintree 12% more (T1c-m) */
#if defined(__GNUC__)
#  define FMN_COLD __attribute__((noinline, cold))
#else
#  define FMN_COLD
#endif
#ifdef FMN_MT_TSAN
#  define FMN_RC_READ(p) __atomic_load_n(&(p)->rc, __ATOMIC_RELAXED)
#else
#  define FMN_RC_READ(p) ((p)->rc)
#endif
/* a static object: its count is FMN_IMMORTAL exactly and never changes. In ST mode the test is `rc >= FMN_IMMORTAL / 2`, which in MT
   mode would take a shared object (FMN_SHARED | n) for a static. A global made sticky (fmn_mt_stick) keeps its count below the flags,
   so it is not a static here: it may hold captures and lazy cells. FMN_IS_STICKY: either */
#define FMN_IS_STATIC(p)    (FMN_RC_READ(p) == FMN_IMMORTAL)
#define FMN_IS_STICKY(p)    ((FMN_RC_READ(p) & FMN_IMMORTAL) == FMN_IMMORTAL)
/* a short lock for the registries of heaps and counters (taken when a thread starts allocating and when it ends; never on a hot path) */
#define FMN_MT_LOCK(l)      do { while (__atomic_test_and_set(&(l), __ATOMIC_ACQUIRE)) { } } while (0)
#define FMN_MT_UNLOCK(l)    __atomic_clear(&(l), __ATOMIC_RELEASE)
