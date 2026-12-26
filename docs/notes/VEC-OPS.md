# VEC-OPS (2026-12-23)

Two rules in code generation (`Firmiana.Mono.CGen.VecOps`), from bench requests 1 and 2 (FIRMIANA-SIEVE).

## Rules

1. The range test of `Vector.get` and `Vector.update` is one compare, `(uint64_t)i < len`. The runtime `set` already did this.
2. A copy loop gets a `memcpy` before its head. The loop is a self tail call that counts `n` down to 0, steps both indices by 1 and does `Vector.set dst di (read src si)`, where `read` is `unsafeGet`, `withDefault d (get ..)`, the same inlined as an `if`, or a helper that is one of these.

## When the memcpy fires

All of: `n > 0`; both indices at least 0; both whole ranges in bounds; source and destination are different vectors; the destination has one owner. Otherwise the loop runs as before.

Never for: reference elements, other steps or directions, loops with other work or other changing arguments, builds without reference counting, or functions that already have a range or stride guard.

Off switch for both rules: `FIRMIANA_NO_VECOPS=1` at compile time.

## Page sieve port at 1e10

G cycles:u (times safe Rust) / wall seconds; median of 5 interleaved rounds; load 1.1–1.9.

| | 1 thread | 8 threads |
|---|--:|--:|
| safe Rust | 5.21 / 1.06 | 5.50 / 0.205 |
| port before, -O2 | 7.70 (1.48) / 1.61 | 8.38 (1.52) / 0.270 |
| port after, -O2 | 5.67 (1.09) / 1.16 | 6.17 (1.12) / 0.201 |
| port before, -O3 | 7.99 (1.54) / 1.63 | 8.60 (1.56) / 0.274 |
| port after, -O3 | 5.54 (1.07) / 1.14 | 6.07 (1.10) / 0.200 |

The two rules were measured together only.

## CountSplit -s

At -O2 it is +3% cycles (5.76 to 5.93 G) with −1% instructions, and there is no change at -O3, so it comes from code placement; not pursued.
