# Contributing to Firmiana

Firmiana is not released yet. Please open an issue before starting a large change.

## Build

With GHC 9.10.3, cabal 3.16 and zlib, in the repository's folder:

```sh
cabal -j1 build exe:fmn --ghc-options="+RTS -M6g -RTS"
FMN=$(cabal list-bin exe:fmn)
```

## Tests

These run on Linux from a plain clone. You need gcc, clang, Python 3, GNU time and `systemd-run --user`. `w64lit` also needs node; `casesw` needs node, wasmtime and wasi-sdk.

First make a package home for the tests (`init` asks a question, answer `y`; it downloads packages):

```sh
export FIRMIANA_HOME="$HOME/fmn-test-home"
mkdir -p "$HOME/fmn-first" && (cd "$HOME/fmn-first" && "$FMN" init)
```

Then, from the repository's folder:

```sh
sh runtime/test.sh
H=$FIRMIANA_HOME S=$PWD/firmiana-tools/safe T=firmiana-tests
python3 $T/playground/help_check.py --firmiana "$FMN"
for t in lettime g30 bigmod err7 compat1; do python3 $T/$t/run.py --elm "$FMN" --elm-home "$H"; done
python3 $T/w64lit/run.py --elm "$FMN" --safe $S --elm-home "$H"
python3 $T/effects_e1.py --elm "$FMN" --elm-home "$H"
python3 $T/e1_review.py --elm "$FMN" --elm-home "$H" --targets
python3 $T/fbip_check.py --elm "$FMN" --elm-home "$H" --safe $S
WASI_SDK_PATH=/opt/wasi-sdk python3 $T/casesw/run.py --elm "$FMN" --safe $S --elm-home "$H" --wasm
```

Other tests under `firmiana-tests/` still need files that are not in this repository.

## The rule for output

A compiled program must print what Elm 0.19.3 prints for the same program, byte for byte. Compare the two outputs; do not judge by eye. A deliberate difference needs a recorded decision (see `firmiana-tests/elm-differs.txt`).

## Licence

Contributions are under the licence of this repository, BSD-3-Clause ([LICENSE](../LICENSE)). By sending one you agree to that.
