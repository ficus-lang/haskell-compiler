# SIEVE-STATE: can the page sieve reach primesieve's speed?

20 December 2026, branch `perf/sieve-state` (from `perf/prime-alg` 04bb89be), compiler `bin/elmficINTEG26`, no
compiler or runtime change.

**Gate:** counting to 1e10 and to 1e11 within 1.10 times primesieve 13.0, at one thread and at eight.
**Start:** the Firmiana page sieve (`countsplit -s`) took 10.3 to 11.3 G cycles at 1e10 on one thread, against 2.6 for
primesieve.

**Answer:**

- **1e10:** the C ceiling reaches the gate, at 1.05 to 1.11 times on one thread and level at eight.
- **1e11:** it falls just short, at 1.12 times on one thread and 1.13 to 1.20 times at eight.
- **Firmiana:** with the compiler's kernels but the present program shape, Firmiana reaches about 2.2 times. The rest of the
  way needs source changes that Firmiana can already express (section 4), plus kernels from the compiler.

Every count was right at every step. Figures are from interactive runs, pinned to one core, under background load,
where cycles vary by up to 10 percent. The held job `sieve-state` (section 6) measures them all again on a quiet
machine.

## 1. The C ceiling (`bench/sieve-state/ceiling.c`)

The ceiling is the page sieve of `bench/gourdon` written in C, with the same wheel (one byte per 30 numbers, a set bit
is composite) and the same count. It is compiled as `fmn make` compiles C (`gcc -std=c99 -O2 -ffp-contract=off`, plus
`-mpopcnt`). Every step is a run time switch, so a single binary measures all of them.

**What was taken from reading primesieve** (method only, no code):

- The state of each sieving prime is kept between segments: its next multiple and its wheel position.
- Small primes are sieved in L1-sized chunks.
- Each prime's next multiple is kept at the start of a wheel turn ("aligned"), and the primes are grouped by p mod 30. A
  kernel then crosses whole turns with literal masks, and there is no entry switch or tail loop.
- The last turn may run past the chunk. It writes into an overflow area that is merged into the next segment.
- The pre-sieve patterns are grouped and ORed together.

The kernel code and the overflow handling of the ceiling are written from that description.

**Steps, counting to 1e10, one thread** (G instructions / G cycles):

| step | switches | G instr | G cycles | × primesieve |
|---|---|---:|---:|---:|
| the Firmiana algorithm in C | `-k 0 -s 0 -P 17` | 39.4 | 11.31 | 4.3 |
| + kept state | `-k 0 -s 1` | 39.1 | 9.15 | 3.5 |
| + L1 chunks, culling by planes (dropped) | `-c 32768` | 53.4 | 12.79 | 4.9 |
| + 64 kernels (8 culls per turn, byte writes, literal masks) | `-k 1 -s 1 -c 32768 -P 17` | 11.8 | 6.12 | 2.3 |
| + pre-cull pattern to 83 | `-P 83` | 11.0 | 5.77 | 2.2 |
| + small primes only below 4096, 256 KB pages | `-S 4096 -g 262144` | | 4.15–4.26 | 1.6 |
| + aligned tiers grouped by p mod 30, overflow area | `-a 1 -c 32768 -g 262144` | 6.28 | 3.53 | 1.35 |
| + pre-cull fill in one vectorisable pass | (same) | 5.60 | **2.87** | **1.05–1.11** |
| primesieve 13.0 | `-t1` | 4.40 | 2.58–2.73 | 1 |

**Sweeps:**

- **Page size:** before alignment, 128 KB to 1 MB pages made no difference (5.7 to 6.6). After it:
  - 256 KB pages: 3.53;
  - 512 KB: 3.76;
  - 128 KB: 3.86;
  - chunks of 16 KB: 3.62.
- **Pattern length**, with 4 KB small primes:
  - to 17: 4.62;
  - to 59: 4.15;
  - to 109: 4.42;
  - to 163: 4.45.

  With the one-pass fill and aligned tiers, a pattern to 163 costs 2.95 against 2.87 for 83. Each further pattern is
  another stream to OR, and at SSE2 width that costs more than the culls it saves.

**Where the time went before alignment:** skipping each tier in turn (switch `-x`) showed this split:

- small primes about 1.9 G cycles, at 1.16 cycles per cull;
- medium primes about 2.0 G cycles, at 2.3 cycles per cull.

There were 42 M branch misses, against primesieve's 14 M. Aligned, class-grouped kernels removed the entry switch and
the tail loop, which brought the misses down to 13.6 M. The fill took 17 percent of the cycles until it became a single
pass. That pass ORs up to six pattern streams per 64-byte block, through `restrict` pointers, and GCC vectorises it at
`-O2`.

**1e11:**

- **One thread**, aligned with 32 KB chunks:
  - 256 KB pages: 37.0 G cycles;
  - 512 KB pages: 36.6;
  - 1 MB pages: 38.1;
  - primesieve: 32.7, so 1.12 times.
- **Eight threads**, aligned with 512 KB pages, wall time:
  - 1e10: 170 to 183 ms, against 178 to 183 for primesieve: level;
  - 1e11: 1502 to 1533 ms, against 1280 to 1324: 1.13 to 1.20 times.

## 2. Kept state in Firmiana (`bench/gourdon/src/Sieve/Kept.fmn`, `countsplit -k PAGE`)

The program keeps one vector of next positions per task (`8 * byte + wheel position`) and updates it in place with
`Vector.set`. The present cull loop (8 strided planes) is unchanged.

- **Copies:** none in the page loop. `FMN_WARN_COPY=1` reports only the first copy of a process. That copy comes from the
  base-prime sieve (`Sieve.Pattern.copyWords` of a shared `Vector.repeat` page), which predates this work. So the check
  used a `-DFMN_STATS` build instead: `vec_copy` is 2 at every limit and every page size.
- **Speed at 1e10, one thread, 512 KB pages:** 45.4 G instructions and 10.13 G cycles, against 52.2 and 10.32 for `-s`.
  The divisions are gone, but the planes loop dominates.
- **Small pages do not pay:**
  - 128 KB: 11.95 G cycles;
  - 32 KB: 19.44 G cycles, with 131 M branch misses.

  Each prime enters 8 short strided loops per page. The more pages there are, the more of these entries and exits.

## 3. The C kernels in the generated C (`bench/sieve-state/kernels.py`)

The script replaces only the body of the generated `cullKept` with the ceiling's 64 switch-entry kernels, called on
p mod 30. State, pages, pattern and count stay Firmiana.

| program, 1e10, one thread | G instr | G cycles |
|---|---:|---:|
| Firmiana, kept state, planes (`-k 524288`) | 45.4 | 10.13 |
| Firmiana, kept state, C kernels (`kk -k 524288`) | 15.4 | **5.79** |
| `kk` at 128 KB pages / 32 KB pages | | 6.56 / 10.11 |
| C, same shape (`-k 1 -s 1 -c 0 -g 524288 -P 83`) | 5.5 | 4.92 |
| C ceiling (aligned, chunks, one-pass fill) | 5.6 | 2.87 |

Once the compiler makes the kernels, the present Firmiana shape reaches about 2.2 times primesieve. It is within 18 percent
of C of the same shape. The remaining gap to C of that shape is the per-page work in Firmiana: the `Vector.map` of start
positions, the tuple return per prime, and the count.

Small pages still lose (214 M branch misses at 32 KB pages). The switch-entry kernel pays its entry and tail on every
page, so small pages need the aligned form.

## 4. What the ceiling lacks, and a fair gate

**What the C lacks at 1e11 and at eight threads:**

- **Wider SIMD.** primesieve's binary picks AVX-512 pre-sieve and count routines at run time (`presieve2_x86_avx512`).
  `fmn make` has no `-march`, so it is limited to SSE2.
  - Built with `-march=native`, the ceiling counts to 1e11 in 34.5 G cycles at pattern 83, and in 35.0 at pattern 163
    with 15 percent fewer instructions. That is 1.06 times primesieve, against 35.8 (1.09) without it, measured in the
    same session.
  - Wider vectors make the longer pattern almost free.
- **Sieve size taken from the limit.** primesieve sizes the sieve at about 2√stop bytes, clamped between L1 and L2. The
  ceiling uses a fixed page.
- **EratBig.** For primes far above the sieve size, primesieve keeps buckets that are visited only on segments where a
  prime hits. It does not matter up to 1e11, where every base prime is below a 512 KB page; it will matter from about
  1e13.
- **Eight threads at 1e11** (1.13 to 1.20 times) remain unexplained. Candidates are the memory traffic of eight 512 KB
  pages and the work split, but neither was measured.

**Fair gate** (proposal):

- 1e10 within 1.10 times, at one thread and at eight. The ceiling meets this.
- 1e11 within 1.15 times at one thread and 1.20 times at eight, under `fmn make`'s flags. Or 1.10 times, if the gate may
  build with `-march=native`.
- For Firmiana, until the H22 kernels exist: the present shape with kept state, 2.2 times, as measured in section 3.

**The steps to the ceiling, for Firmiana source:**

1. Kept state per class (done here).
2. Group the primes by p mod 30 into eight vectors per tier, and keep each next multiple aligned to a wheel turn.
3. Add an overflow tail to the page, and OR it into the next page.
4. Cull the small primes per 32 KB chunk.
5. Pre-cull the pattern in one pass of unit-stride word ORs.

All five can be written in Firmiana today. Only the kernel bodies need the compiler (section 5).

## 5. Kernel specification for the compiler (H22-5, H22-8; extends `cull8` in docs/H22-DESIGN.md)

### Inputs and invariants

- `page`, a `Vector Word8` from `Vector.fromWord64s` (H22-8).
- `prime = 30 * q + r`, with r one of 1, 7, 11, 13, 17, 19, 23, 29.
- `turn`, the byte of the next wheel turn, so that `prime * k` is relative to the page.
- `end`, the bytes to sieve. The page has at least `prime` bytes of overflow after `end`.

### Results

- The page.
- `turn - end`: the state for the next page.

### The C wanted, plain kernel, r = 7

```c
/* p = 30 q + 7; offsets q*R[j] + (7*R[j])/30, masks 1 << pos((7*R[j]) mod 30): all literal but q */
static int64_t across_7(uint8_t *s, int64_t t, int64_t end, int64_t p, int64_t q) {
    uint8_t *s1 = s + 7 * q + 1, *s2 = s + 11 * q + 2, *s3 = s + 13 * q + 3, *s4 = s + 17 * q + 3,
            *s5 = s + 19 * q + 4, *s6 = s + 23 * q + 5, *s7 = s + 29 * q + 6, *s0 = s + q;
    for (; t < end; t += p) {
        s0[t] |= 0x02; s1[t] |= 0x20; s2[t] |= 0x10; s3[t] |= 0x01;
        s4[t] |= 0x80; s5[t] |= 0x08; s6[t] |= 0x04; s7[t] |= 0x40;
    }
    return t - end;
}
```

This is 8 `or byte [reg+reg], imm8` instructions plus `add`, `cmp` and `jl` per turn. There is no load of a mask, a
length or a header inside the loop, and no uniqueness test (HOIST-1 lifts it).

**The page as a local.** `data` is a flexible array member of `fmn_vector`, so the C compiler can keep `s` in a register.
The masks must be literals, not fields (dec 481).

### The counted kernel (the Gourdon partial sieve)

The counted kernel does the same, and in addition keeps the survivor count of each 64-byte block (`Vector Word16`). It
also returns the number of survivors removed. Each of the 8 culls is:

```c
{ uint8_t *a = s1 + t; unsigned v = *a; unsigned e = (~v >> 5) & 1;   /* 5 = the literal bit of mask 0x20 */
  *a = (uint8_t)(v | 0x20); blk[(t + 7 * q + 1) >> 6] -= e; removed += e; }
```

`blk` (`uint16_t *`) and `removed` are locals, and there is no branch on `e`.

### The shortest Firmiana source

```elm
{-# SPECIALIZE across r #-}
across : Int -> Int -> Int -> Int -> Int -> Vector Word8 -> ( Vector Word8, Int )
across r prime q turn end page =
    if turn >= end then
        ( page, turn - end )

    else
        across r prime q (turn + prime) end
            (page
                |> orAt (turn + q + (r * 1) // 30) (mask r 1)
                |> orAt (turn + 7 * q + (r * 7) // 30) (mask r 7)
                |> orAt (turn + 11 * q + (r * 11) // 30) (mask r 11)
                |> orAt (turn + 13 * q + (r * 13) // 30) (mask r 13)
                |> orAt (turn + 17 * q + (r * 17) // 30) (mask r 17)
                |> orAt (turn + 19 * q + (r * 19) // 30) (mask r 19)
                |> orAt (turn + 23 * q + (r * 23) // 30) (mask r 23)
                |> orAt (turn + 29 * q + (r * 29) // 30) (mask r 29)
            )


orAt : Int -> Word8 -> Vector Word8 -> Vector Word8
orAt i m page =
    Vector.unsafeSet i (Word8.or (Vector.unsafeGet i page) m) page


mask : Int -> Int -> Word8
mask r k =
    Word8.shiftLeftBy (Wheel.wheelPosition (remainderBy 30 (r * k))) (Word8.fromInt 1)
```

The caller is a `case remainderBy 30 prime of` with eight literal arms (`1 -> across 1 prime q turn end page`, and so
on). That gives eight copies.

The counted form replaces `orAt` by a `cut i bit (page, blocks, removed)`, which returns the three updated values, with
`effective = Word8.toInt (Word8.and (Word8.fromInt 1) (Word8.shiftRightBy bit (Word8.complement old)))`.

### What each slice must deliver

- **H22-5:** the eight copies.
- **H22-4:** after substitution, `(r * k) // 30` and `mask r k` become C literals. Without H22-4 they are calls.
- **H22-8:** the byte view of the word page (`fromWord64s` before culling, `toWord64s` to count).
- **HOIST-1 and Inline:** the uniqueness test hoisted out of the loop, `orAt` inlined, and the tail call made a loop.
- **Acceptance:** the generated C of `across` for r = 7 has the eight `|=` with the literal masks above and no `fmn_`
  call inside the loop, and `countsplit` reaches the kernel figures of section 3 (5.8 G cycles at 1e10) or better.

## 6. Timing job and files

**The held job:**

- **File:** `nq/held/20261220-203003-sieve-state.job`.
- **Worktree:** detached, `ficcus-haskell-compiler-benchq-ss` at 63ac3c92, step `run:bench/sieve-state/job.sh`.
- **What it runs:** every ceiling step, `countsplit -s`, `-k` and `kk`, and primesieve, at 1e10 and 1e11, at one thread
  and at eight, three rounds, after `quiet.sh`.
- **Results:** `results/sieve-state/summary.txt`.
- **Checked:** the `DRY=1` run had right counts.

**The files:**

- `bench/sieve-state/ceiling.c`;
- `bench/sieve-state/kernels.py`;
- `bench/sieve-state/job.sh`;
- `bench/gourdon/src/Sieve/Kept.fmn`;
- `CountSplit.fmn`, which gains `-k PAGE`;
- `Sieve/Segment.fmn`, which now exports `firstMultiple`.

No compiler binary was built, so `bin/BUILDS.txt` is unchanged.
