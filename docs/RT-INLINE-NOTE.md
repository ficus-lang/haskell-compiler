# RT-inline: the hot allocation and count paths always inlined (runtime only)

Branch `fix/rt-inline`, from `ficus` 5cb1c753; binary `elmficRTI1` (the runtime is embedded in the compiler, so the binary changes, the
code generator does not).

**Why.** LIFT-const found GCC no longer inlining the `static inline` `fic_alloc` and `fic_free_obj` once a generated file grows
(`--param inline-unit-growth`): in the T5 pilot GCC calls `fic_alloc` at 7,465 sites and `fic_drop` at 2,729; clang calls `fic_drop`
at 9,848 sites in the same file.

**Change** (`runtime/` only):

| | |
|---|---|
| `FIC_ALWAYS_INLINE` | `__attribute__((always_inline))` for GCC and clang, empty for TinyC and others (`fic_rt.h`, top) |
| on | `fic_alloc`, `fic_free_obj`, `fic_reuse`, `fic_dup`, `fic_drop`, `fic_drop_shared`, `fic_free_shell`; MT: `fic_alloc`, `fic_free_obj`, `fic_dup`, `fic_drop`, `fic_rc_lose`, `fic_drop_shared` |
| `fic_alloc_large` | the huge/malloc path of `fic_alloc` (above the pooled classes), out of line, ST and MT |
| `FIC_NOINLINE` | on `fic_mkpap` (building a partial application, the slow path of `fic_apN`) |

`fic_mkpap`: with `fic_alloc` forced, GCC inlined `fic_mkpap` into `fic_ap2`, which then saved a register before its arity test (the
fast path is a tail call): CurryClosure and CurryOver +5 %. Out of line they are equal to before.

Tried and dropped: the bump allocation inlined with an out-of-line slab refill (GCC inlined the refill too: pilot `.text` +44 %, no gain).

**Results** (user instructions per round, `.text`; C from `elmficLIFT1` for the pilot and `elmficHead` for the programs; the runtime
text of the C replaced, the rest equal; `-O2 -ffp-contract=off -ffunction-sections -Wl,--gc-sections`).

Pilot (T5 parser, phases as in LIFT-CONST-NOTE):

| phase | gcc before | gcc after | | clang before | clang after | |
|---|---|---|---|---|---|---|
| interfaces | 1.049 Gi | 0.866 Gi | -17.5 % | 1.076 Gi | 0.967 Gi | -10.1 % |
| parse | 5.352 | 4.985 | -6.9 % | 5.508 | 5.161 | -6.3 % |
| elaborate | 0.659 | 0.565 | -14.3 % | 0.719 | 0.611 | -15.0 % |
| all | 3.123 | 2.651 | -15.1 % | 3.423 | 2.888 | -15.6 % |
| `.text` | 2,300,355 | 2,785,499 | +21.1 % | 3,830,950 | 3,835,966 | +0.1 % |

27 programs (C by `elmficRTI1` equal to `elmficHead`'s with the runtime text replaced, every one):

| | instructions | `.text` |
|---|---|---|
| gcc, total | +0.11 % | +0.87 % |
| clang, total | -9.28 % | -3.66 % |

Clang gains broadly (spectral -27 %, CurryClosure -29 %, sieve_user -25 %, nbody -19 %). GCC: dict -1.2 % (`.text` +17 %), fbip
-2.5 % (+9 %), bintree -1.4 %, sievepq -1.4 %; losses fannkuch +1.7 %, sieve_user +2.4 %, sievestream +1.1 % (inlining of generated
functions reshuffled: `fic_drop` forced moves work between `f17_set` and `fic_main` in fannkuch, function sizes otherwise equal), and
hamming/hamvec +2 to 3 % of 3 to 4 M instructions (start-up).

Measured with scratch scripts (`rtpatch.py`: the runtime diff of this branch applied to a generated file; `pm.sh`: the pilot;
`meas2.py`: the programs) of the RT-inline session.

Outputs equal everywhere.
