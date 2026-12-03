# GOURDON-0: native prime counting benchmark

So far the page-segmented sieve, with prime counting and the nth prime; the Gourdon counting is not
ported yet.

    ELM_HOME=<package cache> ficus make src/CountPrimes.fic --output=countprimes.c
    gcc -std=c99 -O2 -ffp-contract=off countprimes.c -o countprimes -lm -lpthread
    ./countprimes 1000000000        # 50847534
    ./countprimes -n 1000000        # 15485863

Counted builds only. `src/M.fic` is an old probe that needs more memory than any machine has when
built with `--no-rc`.

Ported from the arithmoi Sieve folder: WheelIndexing.hs (without the cube root), the page sieve and
counting of Eratosthenes.hs, and the scalar culler of Sieve.hs. Not ported: the Template Haskell
kernels (Kernels.hs), the block count operations of Sieve.hs (used only by the Gourdon counting),
parallel sparks, the prime lists and NthPrimeImpl.hs: `-n` sieves from the start instead of counting
up to an estimate first.
