# Contributing to Firmiana

Firmiana is not released yet. Please open an issue before starting a large change.

## Build

With GHC 9.10.3, cabal 3.16 and zlib, in the repository's folder:

```sh
cabal -j1 build exe:fmn --ghc-options="+RTS -M5g -RTS"
FMN=$(cabal list-bin exe:fmn)
```

A machine with 8 GB of memory is enough. On 8 cores the compiler builds in about 4 minutes, using at most 4.7 GiB of memory. The first build also compiles the libraries it depends on, which takes about 7 minutes more and 1.1 GiB.

## Tests

From a plain clone, on a machine with 8 GB of memory, in about an hour on 8 cores with 16 threads and **[time on 8 threads: not yet measured]** on 8 cores:

```sh
bash firmiana-tests/gates.sh --level1
```

This needs Linux on x86-64, gcc, clang with its sanitizer runtime (the package `compiler-rt` on Fedora), Python 3, node and npm. Some steps also need tcc, GMP's development files, or wasi-sdk with wasmtime; without them they are reported as skipped. `STEPS="examples known" bash firmiana-tests/gates.sh --level1` runs only those steps. The names are in `firmiana-tests/level1/steps.txt`.

The first run downloads Elm 0.19.3 and the packages the tests use into `~/.cache/firmiana/level1`, and npm packages for the browser tests. Where there is a systemd user manager, test programs run under a memory limit; elsewhere they run without one.

On GitHub the workflow `.github/workflows/linux.yml` builds the compiler and runs these tests on a pull request.

Some tests crash programs on purpose, so `gates.sh` turns core dumps off for every step; `KEEP_CORES=1` keeps them.

The maintainers run the full set of tests before a merge; much of it needs files that are not in this repository.

## The rule for output

A compiled program must print what Elm 0.19.3 prints for the same program, byte for byte. Compare the two outputs; do not judge by eye. A deliberate difference needs a recorded decision (see `firmiana-tests/elm-differs.txt`).

## Licence

Contributions are under the licence of this repository, BSD-3-Clause ([LICENSE](../LICENSE)). By sending one you agree to that.
