# ALIAS-1: the strict aliasing fault of the generated C (28 Dec 2026)

**Fault.** One object had two unrelated struct types: a closure is written as `fmn_k_*` and read as `fmn_clo`, a list cell is an `fmn_o_*` of the
generated code and an `fmn_us_cell` of the runtime. gcc -O2 takes such accesses for accesses of different objects and reorders them; the test1
runner crashed (bench/notes/GCC-O2-TEST1.md of the workspace).

**Repair, twice.**

1. Source: `FMN_ALIAS` (runtime/fmn_rt.h: `__attribute__((may_alias))`, empty for TinyC) on the runtime's type of each pair. One mark per pair is
   enough. **A new runtime struct that overlays an object of the generated code, or another runtime struct, needs it.**
2. The flag `-fno-strict-aliasing` in every optimized compile: terminal/src/CcFlags.hs (Native, NativeFfi, Win64, HostReactor, Wasm),
   firmiana-tests/t5/ccflags.py (e1build.py, winbuild.py), firmiana-tools/pg/build_wasm.sh.

| marked | where | second type for | seen by TypeSanitizer without the mark |
|---|---|---|---|
| fmn_clo | fmn_rt.h | fmn_k_*, the runtime's own closures, extern tasks | yes |
| fmn_strview | fmn_rt.h | fmn_string | no, by reading |
| fmn_us_cell, fmn_us_ccell, fmn_us_icell | fmn_ustring.h | list cells | yes |
| fmn_bytes_en, _een, _eef, _ewr, _er, _cell | fmn_bytes.h | the constructors of Bytes.Encode.Encoder, list cells | en, een, cell |
| fmn_jd_ci | fmn_json.h | list cells | yes |
| fmn_jd_cd, _cc, _ce, _e2, _ei, _e1 | fmn_json.h | list cells, Json.Decode.Error | no, by reading |
| fmn_sched_cell, fmn_conc_cell | fmn_sched.h, fmn_conc.h | list cells | no, by reading |
| fmn_conc_router | fmn_conc.h | fmn_router | yes (fmn_sched_receive) |
| fmn_port_node | fmn_ports.h | Array.Node | no, by reading |
| fmn_vdom_cell2, fmn_vdom_sstr | fmn_vdom.h | list cells and boxes, fmn_string | no, by reading (browser programs only) |
| the struct of a static vector | CGen/StaticVector.hs | fmn_vector | yes; harmless (never written) |

**Reuse in place.** `fmn_reuse` gives the cell of an old object to a new one, often of another type. TypeSanitizer reports that (examples clos, reuse, reuserev,
reusetree, vec, constlet, indirectbytes, readorder); with `-DFMN_NO_REUSE` (every token is freed) none is left. gcc keeps the order: the
reads of the old fields before the stores of the new ones is an anti dependence, two stores are an output dependence, and gcc asks for both without the
types (`refs_anti_dependent_p`, `refs_output_dependent_p`); types only let a read pass an earlier store. LLVM has one question for all of
them and uses the types, so **clang without the flag is not promised to be right**; no such case was seen. The guide names the flag.

**Not marked.** The struct of a static string literal (read as fmn_string): nothing writes it but the initialiser and, through fmn_hdr, the count.

**Cost** (instructions:u against no mark and no flag, `--optimize`, -O2 -mpopcnt, FMN_WORKERS=0):

| program | gcc marks | gcc marks + flag | clang marks | clang marks + flag |
|---|---|---|---|---|
| n-body 4e6 | 0.00% | +2.85% | 0.00% | +2.21% |
| spectral-norm 2000 | 0.00% | 0.00% | 0.00% | 0.00% |
| binary-trees 17 | 0.00% | 0.00% | 0.00% | 0.00% |
| fannkuch 10 | 0.00% | +2.04% | 0.00% | 0.00% |
| page sieve 1e10 | 0.00% | 0.00% | 0.00% | 0.00% |
| Gourdon 1e14 | 0.00% | +0.01% | 0.00% | 0.00% |

The self-hosted compiler: `selfcost:` lines in the log of nq job alias1 (firmiana-tests/alias/selfcost.py).

**Test.** Step `alias` (firmiana-tests/alias/run.py). `--audit` runs TypeSanitizer over every program of targets, examples, io, strgrow, utf8, workers and
effects; `--audit --unmarked` shows what the marks repair; `--audit --reuse` counts the reuse reports as well. nbody and fannkuch run into the time limit
(no report until then).
