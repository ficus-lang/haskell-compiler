#!/bin/sh
# Compile and run the standalone runtime tests (test_*.c, output in test_*.expected) with every available C
# compiler, no warnings allowed (every test runs under `ulimit -s 256`). SAN=1 adds -fsanitize=address,undefined (leak detection on). Also checks that fic_closure.h is what
# gen_closure.py generates.
here=$(cd "$(dirname "$0")" && pwd)
rt=$here/../../targets/c
tmp=$(mktemp -d "${TMPDIR:-/tmp}/fic_test.XXXXXX")      # private scratch directory, removed when the script ends
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM INT
bad=0
case "$(clang -dumpmachine 2>/dev/null)" in *wasm32*) echo "FAIL clang targets wasm32: put the native clang first in PATH"; exit 2;; esac     # W1: a wasi-sdk early in PATH
if python3 "$here/gen_closure.py" | cmp -s - "$here/fic_closure.h"; then echo "ok   fic_closure.h is generated"; else echo "FAIL fic_closure.h differs from gen_closure.py"; bad=1; fi
# name:source:extra flags. test_rc runs under a 256 KB stack (the generic drop must not recurse); its variants check the
# layout test mode (-DFIC_DROP_ALL) and the counters (-DFIC_STATS -DFIC_CHECK) with smaller sizes; test_inplace is the S6 runtime
# (arrays updated in place, take, owning calls) as a counted program (-DFIC_RC); test_vector is fic_vector.h (V1), counted and as the oracle
tests="test_runtime:test_runtime: test_closure:test_closure: test_bitwise:test_bitwise: test_sized:test_sized: test_jsarray:test_jsarray: test_ustring:test_ustring: test_ustring_off:test_ustring_off:-DFIC_RC+-DFIC_STATS test_ustring_units:test_ustring_units:-DFIC_RC test_strview:test_strview:-DFIC_RC+-DFIC_STATS test_strview_dropall:test_strview:-DFIC_RC+-DFIC_DROP_ALL test_fdlibm:test_fdlibm: test_rc:test_rc: test_rc_dropall:test_rc:-DFIC_DROP_ALL test_rc_stats:test_rc:-DFIC_STATS+-DFIC_CHECK+-DSMALL test_inplace:test_inplace:-DFIC_RC+-DFIC_STATS test_vector:test_vector:-DFIC_RC+-DFIC_STATS test_vector_norc:test_vector: test_regex:test_regex:-DFIC_RC+-DFIC_RE_BUDGET=3000000ull+-DFIC_RE_MAX_STACK=65536 test_sort:test_sort:-DFIC_RC+-DFIC_STATS test_sort_norc:test_sort: test_sched:test_sched:-DFIC_RC+-DFIC_STATS test_rtperf1_utf8:test_rtperf1_utf8:-DFIC_RC test_rtperf1_string:test_rtperf1_string:-DFIC_RC test_rtperf1_vector:test_rtperf1_vector:-DFIC_RC test_rtperf1_popcnt:test_rtperf1_popcnt: test_rt2_modby:test_rt2_modby: test_rt2_slice:test_rt2_slice:-DFIC_RC+-DFIC_STATS test_rt2_count:test_rt2_count:-DEXPECT_COUNTING=0 test_rt2_count_rc:test_rt2_count:-DEXPECT_COUNTING=0+-DFIC_RC test_rt2_count_stats:test_rt2_count:-DEXPECT_COUNTING=1+-DFIC_STATS test_rt2_count_dropall:test_rt2_count:-DEXPECT_COUNTING=1+-DFIC_DROP_ALL test_rt2_count_obj:test_rt2_count:-DEXPECT_COUNTING=1+-DFIC_COUNT_OBJECTS test_rt2_count_sites:test_rt2_count:-DEXPECT_COUNTING=1+-DFIC_SITES test_rt2_reverse:test_rt2_reverse:-DFIC_RC test_pool:test_pool:-DFIC_CHECK test_pool_hist:test_pool_hist:-DFIC_CHECK test_pool_hist_rc:test_rc:-UFIC_BULK_N+-DFIC_BULK_N=3+-DFIC_WALK_LOOK=8u+-DFIC_WALK_RUN=1+-DFIC_DROP_ALL test_pool_rc:test_rc:-UFIC_BULK_N+-DFIC_BULK_N=1+-DFIC_CHECK+-DSMALL test_pool_dropall:test_rc:-UFIC_BULK_N+-DFIC_BULK_N=3+-DFIC_DROP_ALL test_pool_plain:test_rc:-DFIC_NO_BITMAP_POOL test_pool_strview:test_strview:-DFIC_RC+-DFIC_STATS+-UFIC_BULK_N+-DFIC_BULK_N=1 test_pool_vector:test_vector:-DFIC_RC+-DFIC_STATS+-UFIC_BULK_N+-DFIC_BULK_N=1 test_rt2_norc:test_rt2_norc: test_rt2_regex:test_rt2_regex:-DFIC_RC+-DFIC_RE_BUDGET=3000000ull+-DFIC_RO_BUDGET=3000000ull+-DFIC_RE_MAX_STACK=65536+-DFIC_RO_MAX_STACK=65536 test_vector_view:test_vector_view:-DFIC_RC test_vector_view_stats:test_vector_view:-DFIC_RC+-DFIC_STATS test_vector_view_norc:test_vector_view:"
# RT-PERF1 part 4: on x86-64 also with the POPCNT instruction (what `ficus make` passes to gcc and clang), and the check at start of a processor without it
case "$(uname -m)" in x86_64) tests="$tests test_vector_view_hw:test_vector_view:-DFIC_RC+-mpopcnt test_rtperf1_popcnt_hw:test_rtperf1_popcnt:-mpopcnt test_rtperf1_nopopcnt:test_rtperf1_nopopcnt:-mpopcnt+-DFIC_TEST_NO_POPCNT";; esac
SAN_NOPOOL=" -DFIC_NO_POOL"; [ -n "$SAN_POOL" ] && SAN_NOPOOL=     # AL-1: SAN_POOL=1 with SAN=1 keeps the pool, which poisons its free cells; RT_FLAGS: more flags for the ST tests
for cc in gcc clang; do
  command -v $cc >/dev/null || continue
  san=$RT_FLAGS; [ -n "$SAN" ] && { san="$RT_FLAGS -fsanitize=address,undefined -fno-sanitize-recover=undefined -g$SAN_NOPOOL"; [ $cc = clang ] && san="$san -fuse-ld=bfd" || san="$san -Wno-maybe-uninitialized"; }
  for entry in $tests; do
    t=${entry%%:*}; rest=${entry#*:}; src=${rest%%:*}; flags=$(echo "${rest#*:}" | tr + ' ')
    if $cc -std=c99 -pedantic -Wall -Wextra -Wno-unused-function -ffp-contract=off -O2 $san $flags \
         -I "$rt" -I "$here" "$here/$src.c" -o "$tmp/fic_$t.$cc" -lm 2>"$tmp/fic_$t.$cc.err" && [ ! -s "$tmp/fic_$t.$cc.err" ]; then
      (ulimit -s 256; "$tmp/fic_$t.$cc") > "$tmp/fic_$t.$cc.out" 2>&1
      exp="$here/$t.expected"; [ -f "$exp" ] || exp="$here/$src.expected"     # RT-PERF2 3: variants of one source may share its expected file
      if cmp -s "$tmp/fic_$t.$cc.out" "$exp"; then echo "ok   $t ($cc)"; else echo "FAIL run $t ($cc)"; cat "$tmp/fic_$t.$cc.out"; bad=1; fi
    else echo "FAIL build $t ($cc)"; cat "$tmp/fic_$t.$cc.err"; bad=1; fi
  done
done
# RT-PERF1 (5): shiftRightBy is a plain arithmetic `>>` of a signed value (fic_num.h checks at compile time that the compiler shifts so): the bit
# tests, and the sized ones, also under TinyC where it is there
if command -v tcc >/dev/null; then
  for t in test_bitwise test_sized test_vector_view test_pool test_pool_hist; do      # H22-8: test_vector_view without counts (the portable bit count)
    if tcc -std=c99 -Wall -I "$rt" -I "$here" "$here/$t.c" -o "$tmp/fic_$t.tcc" -lm 2>"$tmp/fic_$t.tcc.err" && [ ! -s "$tmp/fic_$t.tcc.err" ]; then
      (ulimit -s 256; "$tmp/fic_$t.tcc") > "$tmp/fic_$t.tcc.out" 2>&1
      if cmp -s "$tmp/fic_$t.tcc.out" "$here/$t.expected"; then echo "ok   $t (tcc)"; else echo "FAIL run $t (tcc)"; bad=1; fi
    else echo "FAIL build $t (tcc)"; cat "$tmp/fic_$t.tcc.err"; bad=1; fi
  done
fi
# T1c-1: the MT runtime (fic_rt.h with -DFIC_MT: the fic_mt_*.h files of its FIC_MT groups). test_mt: one extra thread; test_conc: a
# stress with several threads, also under ThreadSanitizer (no report allowed; skipped with a note when the compiler has no TSan
# runtime). Under SAN the pool stays on (remote free needs the slabs) and ASan poisons its free cells; test_conc also runs without it.
# The FIC_MT groups must be where the compiler expands them (Ficus.Mono.Embed: fic_rt.h, fic_vector.h, fic_lazy.h, fic_vdom_diff.h;
# since T1c-1 review 1 also fic_closure.h, fic_jsarray.h, fic_sort.h, fic_conc.h; since T1c-3 fic_debug.h, fic_io.h, fic_ustring.h, fic_ffi_{impl,vec,task,async}.h;
# since T1c-4 fic_fs.h; since STR-3 fic_strview.h),
# and runtime/mt_select.py must accept them in both modes.
groups=$(cd "$here" && grep -l '^#ifndef FIC_MT$' *.h | tr '\n' ' ')
if [ "$groups" = "fic_closure.h fic_conc.h fic_debug.h fic_ffi_async.h fic_ffi_impl.h fic_ffi_task.h fic_ffi_vec.h fic_fs.h fic_io.h fic_jsarray.h fic_lazy.h fic_rt.h fic_sort.h fic_strview.h fic_ustring.h fic_vdom_diff.h fic_vector.h " ]; then echo "ok   FIC_MT groups only in the files the compiler expands"
else echo "FAIL FIC_MT groups in: $groups"; bad=1; fi
for f in fic_rt.h fic_vector.h fic_lazy.h fic_vdom_diff.h fic_closure.h fic_jsarray.h fic_sort.h fic_conc.h fic_debug.h fic_io.h fic_strview.h fic_ustring.h fic_ffi_impl.h fic_ffi_vec.h fic_ffi_task.h fic_ffi_async.h fic_fs.h; do
  for m in st mt; do python3 "$here/mt_select.py" $m "$here/$f" > /dev/null || { echo "FAIL mt_select $m $f"; bad=1; }; done
done
mt_test() {   # name source compiler flags...
  t=$1; src=$2; cc=$3; shift 3
  if $cc -std=c99 -pedantic -Wall -Wextra -Wno-unused-function -ffp-contract=off -O2 "$@" -DFIC_MT -DFIC_RC -I "$here" "$here/$src.c" \
       -o "$tmp/fic_$t.$cc" -pthread -lm 2>"$tmp/fic_$t.$cc.err" && [ ! -s "$tmp/fic_$t.$cc.err" ]; then
    (ulimit -s 256; "$tmp/fic_$t.$cc") > "$tmp/fic_$t.$cc.out" 2>&1
    if cmp -s "$tmp/fic_$t.$cc.out" "$here/$src.expected"; then echo "ok   $t ($cc)"; else echo "FAIL run $t ($cc)"; cat "$tmp/fic_$t.$cc.out"; bad=1; fi
  else echo "FAIL build $t ($cc)"; cat "$tmp/fic_$t.$cc.err"; bad=1; fi
}
for cc in gcc clang; do
  command -v $cc >/dev/null || continue
  san=; [ -n "$SAN" ] && { san="-fsanitize=address,undefined -fno-sanitize-recover=undefined -g"; [ $cc = clang ] && san="$san -fuse-ld=bfd" || san="$san -Wno-maybe-uninitialized"; }
  mt_test test_mt test_mt $cc $san
  mt_test test_conc test_conc $cc $san
  mt_test test_strview_mt test_strview_mt $cc $san          # STR-3: views across threads
  mt_test test_dropall_mt test_dropall_mt $cc $san -DFIC_DROP_ALL      # DROPALL-MT: the registry of live objects with several threads
  mt_test test_pool_mt test_pool_mt $cc $san                # AL-2: the bitmap pool: whose cells are marked, by whom
  mt_test test_pool_hist_mt test_pool_hist $cc $san         # AL-1b: the history of the large walks, per thread
  mt_test test_conc_hist test_conc $cc $san -DFIC_BULK_N=4 -DFIC_WALK_LOOK=8u -DFIC_WALK_RUN=1 -DFIC_WALK_PLAIN=2     # AL-1b: plain and marking walks take turns
  mt_test test_conc_bulk test_conc $cc $san -DFIC_BULK_N=4      # AL-2: nearly every drop walk and drain goes on in the bitmaps
  mt_test test_conc_plain test_conc $cc $san -DFIC_NO_BITMAP_POOL       # AL-2: the pool of T1c-1, the off switch
  mt_test test_rt2_count_mt test_rt2_count $cc $san -DEXPECT_COUNTING=0       # RT-PERF2 3: no counters in an MT build either
  mt_test test_rt2_count_mt_stats test_rt2_count $cc $san -DEXPECT_COUNTING=1 -DFIC_STATS
  mt_test test_rt2_slice_mt test_rt2_slice $cc $san -DFIC_STATS
  mt_test test_rt2_reverse_mt test_rt2_reverse $cc $san           # RT-PERF2 4: the MT text (exclusive rule, shared lists)     # RT-PERF2 2: the MT text of the inline slice
  mt_test test_vector_view_mt test_vector_view $cc $san          # H22-8: the one-owner test of the views is the exclusive rule
  [ -n "$SAN" ] && mt_test test_conc_nopool test_conc $cc $san -DFIC_NO_POOL
  if echo 'int main(void){return 0;}' | $cc -x c -fsanitize=thread - -o "$tmp/tsan_probe.$cc" 2>/dev/null; then
    mt_test test_conc_tsan test_conc $cc -O1 -g -fsanitize=thread
    mt_test test_strview_mt_tsan test_strview_mt $cc -O1 -g -fsanitize=thread
    mt_test test_pool_mt_tsan test_pool_mt $cc -O1 -g -fsanitize=thread -DFIC_BULK_N=200
    mt_test test_pool_hist_mt_tsan test_pool_hist $cc -O1 -g -fsanitize=thread
    mt_test test_conc_hist_tsan test_conc $cc -O1 -g -fsanitize=thread -DFIC_BULK_N=4 -DFIC_WALK_LOOK=8u -DFIC_WALK_RUN=1 -DFIC_WALK_PLAIN=2
    mt_test test_conc_bulk_tsan test_conc $cc -O1 -g -fsanitize=thread -DFIC_BULK_N=4
    mt_test test_dropall_mt_tsan test_dropall_mt $cc -O1 -g -fsanitize=thread -DFIC_DROP_ALL
  else echo "skip test_conc_tsan ($cc: no ThreadSanitizer runtime)"; fi
done
exit $bad
