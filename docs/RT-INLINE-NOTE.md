# RT-inline: the hot allocation and count paths always inlined (runtime only)

Branch `fix/rt-inline`, from `ficus` 5cb1c753; binary `elmficRTI1` (the runtime is embedded in the compiler, so the binary changes, the
code generator does not).

**Why.** LIFT-const found GCC no longer inlining the `static inline` `fmn_alloc` and `fmn_free_obj` once a generated file grows
(`--param inline-unit-growth`): in the T5 pilot GCC calls `fmn_alloc` at 7,465 sites and `fmn_drop` at 2,729; clang calls `fmn_drop`
at 9,848 sites in the same file.

**Change** (`runtime/` only):

| | |
|---|---|
| `FMN_ALWAYS_INLINE` | `__attribute__((always_inline))` for GCC and clang, empty for TinyC and others (`fmn_rt.h`, top) |
| on | `fmn_alloc`, `fmn_free_obj`, `fmn_reuse`, `fmn_dup`, `fmn_drop`, `fmn_drop_shared`, `fmn_free_shell`; MT: `fmn_alloc`, `fmn_free_obj`, `fmn_dup`, `fmn_drop`, `fmn_rc_lose`, `fmn_drop_shared` |
| `fmn_alloc_large` | the huge/malloc path of `fmn_alloc` (above the pooled classes), out of line, ST and MT |
| `FMN_NOINLINE` | on `fmn_mkpap` (building a partial application, the slow path of `fmn_apN`) |

`fmn_mkpap`: with `fmn_alloc` forced, GCC inlined `fmn_mkpap` into `fmn_ap2`, which then saved a register before its arity test (the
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
functions reshuffled: `fmn_drop` forced moves work between `f17_set` and `fmn_main` in fannkuch, function sizes otherwise equal), and
hamming/hamvec +2 to 3 % of 3 to 4 M instructions (start-up).

Measured with scratch scripts (`rtpatch.py`: the runtime diff of this branch applied to a generated file; `pm.sh`: the pilot;
`meas2.py`: the programs) of the RT-inline session.

Outputs equal everywhere.
