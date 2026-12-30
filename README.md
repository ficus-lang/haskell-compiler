# Firmiana

Firmiana is a pure functional programming language with Elm's syntax. It compiles to C, WebAssembly and JavaScript. This repository holds its compiler, written in Haskell and forked from Elm 0.19.3.

Firmiana is not released yet, and anything may still change.

Website: [firmiana-lang.org](https://firmiana-lang.org)

## Build

You need GHC 9.10.3, cabal 3.16 and the development files of zlib. On a new machine, run `cabal update` first. Then, in this folder:

```sh
cabal -j1 build exe:fmn --ghc-options="+RTS -M6g -RTS"
```

`cabal list-bin exe:fmn` prints where the compiler is. To turn the C it writes into a program you need a C compiler, such as gcc or clang.

## Tests

`runtime/test.sh` tests the C runtime. The compiler's tests are under `firmiana-tests/`. [CONTRIBUTING](.github/CONTRIBUTING.md) lists the ones that run from a plain clone.

## Licence

BSD-3-Clause, see [LICENSE](LICENSE).

## Credit

Firmiana's compiler is a fork of the [Elm compiler](https://github.com/elm/compiler). The language it starts from and much of this code are the work of Evan Czaplicki, the creator of Elm, and of Elm's contributors. Firmiana is a separate project and is not part of Elm.
