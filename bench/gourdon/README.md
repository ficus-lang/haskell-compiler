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

## Web page

    ficus make src/CountPage.fic                      # index.html, WebAssembly inside
    node --experimental-websocket web/check.mjs index.html 1e12=37607912018

Needs the wasi-sdk (`WASI_SDK_PATH`). `web/check.mjs` drives the page in headless Chrome: answers,
progress, Cancel and refused inputs. The count runs in steps of whole sieve pages
(`Gourdon.Count.step`) on the page's thread. 10^16 takes 9.2 s in Chrome; its first page alone
takes about 4 s, during which the page does not respond (9 s of 27 s natively at 10^17). Cutting
that page into smaller steps, or running the count in a web worker, is not done.

## Modules

    CountPrimes          the command line
    CountPage            the web page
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
