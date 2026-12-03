# GOURDON-1: native prime counting benchmark

Prime counting by Gourdon's method, a page-segmented sieve and the nth prime, single threaded.

    ELM_HOME=<package cache> ficus make src/CountPrimes.fic --output=countprimes.c
    gcc -std=c99 -O2 -mpopcnt -ffp-contract=off countprimes.c -o countprimes -lm -lpthread
    ./countprimes 1000000000000      # 37607912018
    ./countprimes -s 1000000000      # 50847534, by sieving
    ./countprimes -n 1000000         # 15485863

Needs a compiler with `Word64.countTrailingZeros`. Counted builds only. `src/M.fic` is an old probe
that needs more memory than any machine has when built with `--no-rc`.

## Modules

    CountPrimes          the command line
    Gourdon.Count        pi(x) = A - B + C + D + Phi0 + Sigma: the page loop and the ordered merge
    Gourdon.Page         one page as a work item: D, C, A and B with zero carried values
    Gourdon.Queries      the query loops
    Gourdon.Terms        Phi0 and Sigma
    Gourdon.Tables       factor table, prime counts and primes up to y
    Gourdon.Bounds       the split points and alpha
    Sieve.Cull           culling, plain and with block counts
    Sieve.Counts         survivor counts of a page
    Sieve.Pattern        the pre-cull pattern
    Sieve.Segment        one segment of the plain sieve
    Sieve.Count, Nth     counting and the nth prime by sieving
    Sieve.Wheel          the 30-wheel and integer roots

## What is ported

From arithmoi (branch Gourdon-Counting-and-Sieving): Counting/CountingImpl.hs, in the form of its
threaded driver but run on one thread; Sieve/Sieve.hs and Sieve/WheelIndexing.hs; the page sieve and
counting of Sieve/Eratosthenes.hs.

Not ported: the Template Haskell kernels (Kernels.hs; the scalar cullers are used), the planner
that cuts low pages into chunks to balance threads, the reverse generator of the single-thread
driver (the B primes are sieved page by page, as in the threaded one), parallel execution, the prime
lists and NthPrimeImpl.hs: `-n` sieves from the start instead of counting up to an estimate first.
