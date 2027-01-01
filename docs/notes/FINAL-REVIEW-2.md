# REV-6: the second reading before the freeze

review/final2 from review/final 3c0611c92, `bin/elmficINTEG43`, 1 January 2027. Nothing repaired. Programs: `firmiana-tests/final-review/fable/`.

## Verdict

**Yes for these six places.** No wrong output, memory fault, race or hang in a program that a user could write. One low finding and two remarks.

## Findings

1. **Low, since COMPAT-FIX2.** The member `x0` of a wide object (`Layout.hs:131`) is a pointer to an unnamed struct; the generic walks read the
   same word as `fmn_ref`. gcc keeps two pointer types apart. TypeSanitizer: 115 reports on `Wide.elm`, all in `fmn_free_slow` (`fable/tysan.sh`).
   No wrong run is known (REV-5: gcc -O3, -flto, clang); `fmn make` passes the flag. Later: declare the member `fmn_ref`; Wide in the step `alias`.
2. **Remark.** `fmn_stop` does not ask `fmn_mt_ending`. When the main thread ends (`Cli.exit 7`) in the microseconds in which a worker has no
   memory left, the message can stand beside exit code 7. Not seen in 300 runs in that window.
3. **Remark, Windows, by reading.** A helper thread flushes stdout before a crash message (`fmn_mt_win.h`). A thread that stops while it holds
   the lock of stdout loses what stdout buffers; on Linux and macOS that lock is recursive.

## Answers

**1. Twins.** Captures are a map by name: the order cannot differ, only the set. After Twin run `liftTwinCaptures` (twins only; it passes what
the callee captures, which the twin captured already through the reference), ModelUnpack (`update` only), ReadOrder with NestRead
(each body for itself; `keepCaptured` puts a lost name back, ReadOrderCheck sees a loss), the Rc walk (no split or dealias
of a captured variable: `cTwinCaps`), TokenCall, Hoist, RangeGuard, StrideGuard (copies without
captures, or with the same names). Unbox, LiftConst and Once run before Twin. I found no way to two sets.
The check belongs in `genClosure`, on `iCaptured` (`CGen/Program.hs:114`, from the final clones; nothing changes a body after it): names and
classes of the clone, its worker and the twin, only where an entry is written. It cannot refuse right C: the entry passes one list by
position to the parameters of the other. Over every `mdTwin` it could refuse a clone that is no longer a value.

**2. `fmn_out`.** Right. The place is always a C local of a caller, and a result owns its counts (RcCheck). `Out.fmn` (the argument itself, a field, a suffix view, a slice; nested, in tail position, twin entries): ASan, gcc, clang, drop-all.

**3. Contracts.** Any ownership is right while the walk, RcCheck and the entries use the same one; they do. The one rule that must hold
(a parameter given another class is owned, `Borrow.hs:96`) survives: a moved read keeps its class.

**4. The end.** One message (`fmn_stop_said`), one `_exit` (`fmn_mt_ending`), every wait has a limit. A
stop with a lock held ends in `_exit`, which needs none. A new worker waits at the gate.
`stop.py`: 667 runs, each exit 7 without a message or exit 1 with one. macOS: as Linux, by reading.

**5. Threads.** Every mark comes before the publication (spawn, send, exit value, Lazy value, posted task). Every test for an update in place
is `rc == 1` or the exclusive rule; `FMN_SV_OWNERS` leaves the flag out, but only chooses between a copy and a view. `Str.fmn` (room, views,
the cache; 150 objects moved, 15 marked): 25 runs, 0 to 16 workers, TSan, ASan, FMN_CHECK.

**6.** The flag alone (finding 1). Guide: "With a record or constructor of more than 255 references gcc is not promised to be right
without the flag either."

Not checked: runs on Windows and macOS, threads of extern tasks at the end.
