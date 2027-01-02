# RELEASE-1: texts, kit files and licences for the public beta (2 Jan 2027)

Branch `integ/rel1` from c67419490. Binary `bin/elmficREL1` (`fmn 0.1.0-beta`, c6048bd7; later commits touch no compiler source).

Changed: the version; the report address; the `--help` outro; a paragraph for `elm.json` 0.19.0 to 0.19.2; kit README files, notices and `dist.sh`; three package licences; `.mjs` and `.wasm` types in `fmn reactor`; `docs/release` merged. Removed: `installers/`, `.travis.yml`, `worker/`.

## Same code as the frozen compiler

`firmiana-tests/release/samecode.py`, `elmficINTEG44` against `elmficREL1`: 0 differences, 269254565 bytes, no stamp lines. One planted difference was found.

| Programs | C | JavaScript | WASM page |
|---|---|---|---|
| bench sets, 55 | 53 same, 2 refused | 53 same, 2 refused | 31 same, 24 refused |
| identity suite, 28 | 28 same | 28 same | 28 same |
| targets, 16 | 16 same | 16 same | 16 same |

Refused means both compilers refuse the program.

## Gate steps with `elmficREL1`, all passed

dx0, err7, help, cache, publishcmds, t5, t5serve, lsp, playground, devself, guide (84 examples), fixedpoint.

`fixedpoint` failed once: the case "errors in two modules" of `fmnpkgcmds.py`. Elm orders modules with errors by file time, which can differ between the two compilers' unpacked copies. The test now ignores that order (60 of 60 runs passed). No compiler source changed.
