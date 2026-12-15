# STR-3: suffix views

15 December 2026, branch perf/str3 from feat/str2 `5fddb977`. Section 2 of `STR-1.md`, pointer layout: suffixes
only, from 256 bytes.

## What differs from STR-1

- **Positions.** The cache holds UTF-16 units of the parent. A view's index 0 is `parent.units - view.units`.
- **Half an emoji.** A suffix that starts inside a character starts with U+FFFD, so it is a copy.
- **Copy budget (new).** With the quarter rule alone, `uncons s` followed by `dropLeft 1 s` copied at every step of the last quarter. A
  view therefore has a field `spent`: the bytes copied on the way to it, passed on to views made from it. The copies that
  `uncons` makes out of one text are at most its length together. A view is 48 bytes (40 in WASM).
- **Cache and quarter rule.** The cache's count on the parent is not an owner. When `uncons` copies, the cache lets the parent go.
- **Without counts** (`--no-rc`) the quarter rule is off: nothing is ever freed.

Code: `runtime/fic_strview.h`; layout, release and `FIC_DROP_ALL` check: `fic_rt.h`.

## Results

- **strloop**, 200,000 characters, C and WASM: 280 to 1100 ms before, 3 to 11 ms now; Elm on node 4 to 9 ms.
- **Cost for programs with short strings only**, against STR-2:

| program | instructions | cycles | memory |
|---|---|---|---|
| wordfreq | -0.6 % | +1.4 % | 25.8 to 27.4 MB |
| Dict lookups, 4 byte keys | +2.0 % | **+2 to 3 %** (clang: -3 %) | same |
| short strings made, joined, split | -1.2 % | about 0 | same |
| self-hosted compiler on itself | -1.5 % | -4 to +1 % (3 paired runs) | 1344 to 1391 MB |

Dict is over the 2 % limit: GCC's string comparison loads the two pointers.

- **Tests:** `test_strview.c`, `test_strview_mt.c`, `strunits/Views.elm`, `T1c3Views.fic`, cases `views` (ports) and `str3-views*` (FFI);
  gate step `strloop`: at most 100 ms more for 200,000 characters than for 100,000.

## Invariants for the review

1. A string with `nptr` 0 has `data == bytes`. Whoever copies a string object must set the pointer anew (`fic_copy_one`).
2. A view has `nptr` 1; its parent has `nptr` 0. `fic_sv_suffix` is the only place that makes one.
3. `view.data + view.len == parent.data + parent.len`, so the NUL is the parent's. `view.data` is the start of a character.
4. A view holds exactly one count on its parent. These places must visit it: both `fic_free_slow`, `FIC_FOR_KIDS` (crossing, marking,
   sticky globals and their sweep) and `fic_check_object`. `fic_lazy.h` skips strings: a text holds no Lazy cell.
5. A shared or sticky view never has a local parent.
6. Text and length never change once a string is visible. Only the function that allocated the string writes its bytes
   (`fic_hv_string_seal`: its object has another tag until then).
7. `spent` is the one field written later: only with the view's count 1 and not shared (`fic_is_unique`).
8. The copy rule chooses between two equal results: a wrong owner count costs time or memory only.
9. `uncons` releases the cache only while its argument still holds the parent.
10. `fic_us_cs` is never a view. Its index and offset are a character boundary of the parent.
11. A pointer from `FIC_STR(s)->data` is valid while `s` is held, as before. No function moves the text of a live string.
12. Literals: `CText.hs` and `fic_vdom.h` write the same layout as `fic_string`, also with 4 byte pointers.

## Known limits

From the soundness review of 15 December 2026 (`STR3-soundness.md`; verdict: merge), numbered as there.

1. *Done in INTEG-15.* `trim` and `trimRight` give a view when they cut nothing at the right, as `trimLeft` does; loops over them were quadratic.
   They still copy when they cut something there.
2. **A cut inside an emoji copies the rest**, because the result starts with U+FFFD. A loop that cuts every emoji in half needs time and
   memory of the number of emoji times the length of the rest: 400,000 units of `😀` 1.4 s (STR-2 2.7 s, Elm 55 ms).
3. **A short suffix keeps its whole text alive**, as in V8: a long-lived result of `dropLeft`, `right`, `trimLeft`, or of `trim` and `trimRight`
   that cut nothing at the right. The way out is `s ++ ""`: `fic_str_append` always allocates, **and must stay so** (`test_strview.c`; memory case
   `keepcopy` of the gate step `strloop`). The guide says it in 4.4.
4. **The position cache can be the last holder.** It counts the parent, not the view. After an index into a text that is not ASCII, a thread that
   does nothing more keeps that text until its next index or its end; the copy rule on other threads sees two owners and declines. Only
   memory is affected.

**The copy budget covers the copies that `uncons` makes, and no others.** Copies by `trim` and `trimRight` that cut at the right, by a cut inside an emoji
and by slices with an end are outside it. Loops over a prefix (`dropRight 1`, `slice 1 -1`) stay quadratic, as in STR-2.
