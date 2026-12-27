# Benchmarks Game ports (BENCH-CLBG)

    python3 bench/clbg/check.py                  # the sample sizes, against the game's own outputs
    python3 bench/clbg/check.py --size official  # the measured sizes, against the reference C

Timing: `check.py --build DIR` leaves the Firmiana programs in DIR, then
`python3 bench/harness/run.py --cases bench/clbg/cases.json --dir DIR` runs them and the C, Rust and
Haskell references at 1 and 8 threads (`gen_cases.py` writes `cases.json`).

`*/small.txt` are the outputs at the sample sizes of `check.py`, the Benchmarks Game's sample outputs
(Revised BSD licence, below); the gate step `bench` compares against them.

The reference sources, their build script and outputs are in the workspace, `bench/ref/clbg/`.
`pidigits` uses `BigInt`; `pidigits-gmp` calls GMP through the C interface. No timing here.

Parallel (one process per piece, `common/src/Bench.fmn`): binary-trees, fannkuch-redux, spectral-norm,
mandelbrot, k-nucleotide, regex-redux (the counts).
`mandelbrot` does 8 pixels at once, as the C does; `mandelbrot-1px` is the same program one pixel at a time. Serial: n-body, fasta, reverse-complement, pidigits.

## Official sizes and reference programs

The fastest entry per language on the game's measurement pages, read 18 December 2026.

| program | size | C | Rust | Haskell |
|---|---|---|---|---|
| binary-trees | 21 | [gcc #2](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/binarytrees-gcc-2.html) | [rust #5](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/binarytrees-rust-5.html) | [ghc #4](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/binarytrees-ghc-4.html) |
| fannkuch-redux | 12 | [gcc #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fannkuchredux-gcc-6.html) | [rust #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fannkuchredux-rust-6.html) | [ghc #3](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fannkuchredux-ghc-3.html) |
| n-body | 50000000 | [gcc #9](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/nbody-gcc-9.html) | [rust #9](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/nbody-rust-9.html) | [ghc #2](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/nbody-ghc-2.html) |
| spectral-norm | 5500 | [gcc #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/spectralnorm-gcc-6.html) | [rust #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/spectralnorm-rust-6.html) | [ghc #4](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/spectralnorm-ghc-4.html) |
| mandelbrot | 16000 | [gcc #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/mandelbrot-gcc-6.html) | [rust #4](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/mandelbrot-rust-4.html) | [ghc #3](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/mandelbrot-ghc-3.html) |
| fasta | 25000000 | [gcc #3](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fasta-gcc-3.html) | [rust #7](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fasta-rust-7.html) | [ghc #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/fasta-ghc-6.html) |
| k-nucleotide | fasta 25000000 on stdin | [gcc #1](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/knucleotide-gcc-1.html) | [rust #7](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/knucleotide-rust-7.html) | [ghc #2](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/knucleotide-ghc-2.html) |
| reverse-complement | fasta 100000001 on stdin | [gcc #7](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/revcomp-gcc-7.html) | [rust #1](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/revcomp-rust-1.html) | [ghc #4](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/revcomp-ghc-4.html) |
| regex-redux | fasta 5000000 on stdin | [gcc #5](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/regexredux-gcc-5.html) | [rust #7](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/regexredux-rust-7.html) | [ghc #3](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/regexredux-ghc-3.html) |
| pidigits | 10000 | [gcc #2](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/pidigits-gcc-2.html) | [rust #4](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/pidigits-rust-4.html) | [ghc #6](https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/pidigits-ghc-6.html) |

The programs are under the Revised (3-clause) BSD licence of the Benchmarks Game, copyright Brent
Fulgham and Isaac Gouy; each source names its contributors. The Firmiana ports are new code that follows
the same algorithms. k-nucleotide C also needs `khash.h` of klib (MIT,
https://github.com/attractivechaos/klib).
