# Firmiana

Firmiana is a pure functional programming language with Elm's syntax. It compiles to C, WebAssembly and JavaScript. This repository holds its compiler, written in Haskell and forked from Elm 0.19.3.

Firmiana is in public beta. Anything may still change.

- Website: [firmiana-lang.org](https://firmiana-lang.org)
- Install: [firmiana-lang.org/install](https://firmiana-lang.org/install), or the [releases page](https://github.com/firmiana-lang/haskell-compiler/releases)
- Guide: start with the [quickstart](docs/guide/01-quickstart.md); if you know Elm, read [how compatible Firmiana is](docs/guide/00-compatibility.md)
- [Known issues](docs/KNOWN-ISSUES.md)
- Bugs: [Issues](https://github.com/firmiana-lang/haskell-compiler/issues)
- Questions: [Discussions](https://github.com/orgs/firmiana-lang/discussions)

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
