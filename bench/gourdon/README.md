# GOURDON-1: native prime counting benchmark

Prime counting by Gourdon's method, a page-segmented sieve and the nth prime, single threaded.

    ELM_HOME=<package cache> ficus make src/CountPrimes.fic --output=countprimes.c
    gcc -std=c99 -O2 -mpopcnt -ffp-contract=off countprimes.c -o countprimes -lm -lpthread
    ./countprimes 1000000000000      # 37607912018
    ./countprimes -s 1000000000      # 50847534, by sieving
    ./countprimes -n 1000000         # 15485863

Needs a compiler with `Word64.countTrailingZeros`; one with packed sized vectors (G30) halves the
memory (10^16: 12.7 MB, 6.5 s). Counted builds only. `src/M.fic` is an old probe
that needs more memory than any machine has when built with `--no-rc`.

## On several threads

    ELM_HOME=<package cache> ficus make src/CountSplit.fic --optimize --output=countsplit
    FIC_WORKERS=8 ./countsplit 10000000000000000      # 279238341033925
    FIC_WORKERS=8 ./countsplit -s 100000000000        # 4118054813, by sieving

The same counts with every page (16 pages when sieving) a `Concurrent` process, merged in page order.
`FIC_WORKERS` is the number of worker threads (default: one less than the processors; 0: one thread);
the answer does not depend on it. The building of the tables and the Phi0 and Sigma terms are not split.

## Web page

    ficus make src/CountPage.fic                      # index.html, WebAssembly inside
    node --experimental-websocket web/check.mjs index.html 1e12=37607912018

Needs the wasi-sdk (`WASI_SDK_PATH`). `web/check.mjs` drives the page in headless Chrome: answers,
the longest time the page is frozen (under 100 ms), Cancel (under 200 ms) and refused inputs.

The count runs on the page's thread in slices of about 50 ms (`Gourdon.Slices`), each made of
chunks of work inside a sieve page (`Gourdon.Count.advance`). At 10^16 the page is never frozen
for more than 80 ms and takes about 9 percent longer than when run in whole pages. Building the
tables is not sliced: it is the longest freeze at 10^17 (about 160 to 220 ms).

## Modules

    CountPrimes          the command line
    CountPage            the web page
    CountSplit           the counts split over processes (Farm, Gourdon.Split, Sieve.Split)
    Gourdon.Count        pi(x) = A - B + C + D + Phi0 + Sigma: the page loop and the ordered merge
    Gourdon.Slices       a count run in timed slices, for a program that must stay responsive
    Gourdon.Page         one page as a work item (D, C, A, B), whole or a few units at a time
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
