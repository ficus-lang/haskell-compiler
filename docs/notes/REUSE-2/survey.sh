#!/bin/bash
# survey.sh: every bench/morphic program and binary-trees, built by elmficINTEG27b: default (d), FIRMIANA_BORROW_REUSE=1 (r), default C with volatile cell loads (v)
W=/home/gordon/Documents/HaskellWork/FiccusDevel/ficcus-haskell-compiler-reuse2; B=/home/gordon/Documents/HaskellWork/FiccusDevel/bin/elmficINTEG27b
T=$S/sv2; mkdir -p $T/d $T/r; for m in d r; do cp -r $W/bench/morphic $T/$m/morphic; cp -r $W/bench/clbg $T/$m/clbg; done
declare -A IN=( [cfold]="10\n16\n" [deriv]="10\n8\n" [rbtree]="10\nrbtree\n420000" [rbtree_ck]="10\nrbtree-ck\n420000" [nqueens_functional]="5\nnqueens-functional\n13\n" [nqueens_iterative]="5\nnqueens-iterative\n13\n" [primes_sieve]="100\n10000\n" )
meas() { perf stat -x, -e cycles:u,instructions:u -o $T/p.txt "$@" 2>/dev/null; C=$(grep cycles $T/p.txt | cut -d, -f1); I=$(grep instructions $T/p.txt | cut -d, -f1); }
one() { # name subdir stdin args...
  name=$1; sub=$2; in=$3; shift 3
  for mode in d r; do
    ( cd $T/$mode/$sub && if [ $mode = r ]; then export FIRMIANA_BORROW_REUSE=1; fi; $B make src/Main.fmn --optimize --output=$T/$name-$mode > $T/$name-$mode.log 2>&1 ) || { echo "$name $mode: compile failed"; return; }
  done
  python3 $S/vol.py $T/d/$sub/elm-stuff/firmiana-native/$name-d.c $T/$name-v.c > $T/$name-v.log; $S/cc.sh $T/$name-v.c $T/$name-v 2>> $T/$name-v.log
  for mode in d r v; do meas $T/$name-$mode "$@" < $in > $T/$name-$mode.out; eval "c$mode=$C; i$mode=$I"; done
  same=equal; cmp -s $T/$name-d.out $T/$name-r.out || same=DIFFER; cmp -s $T/$name-d.out $T/$name-v.out || same=DIFFER
  printf "%-19s default %6.3f Gc %6.3f Gi | owned %6.3f Gc %6.3f Gi (%+5.1f%% i) | volatile %6.3f Gc %6.3f Gi (%+5.1f%% c) | %s\n" $name $(echo "$cd/1000000000" | bc -l) $(echo "$id/1000000000" | bc -l) $(echo "$cr/1000000000" | bc -l) $(echo "$ir/1000000000" | bc -l) $(echo "($ir-$id)*100/$id" | bc -l) $(echo "$cv/1000000000" | bc -l) $(echo "$iv/1000000000" | bc -l) $(echo "($cv-$cd)*100/$cd" | bc -l) $same
}
for n in cfold deriv rbtree rbtree_ck nqueens_functional nqueens_iterative primes_sieve; do printf "${IN[$n]}" > $T/$n.stdin; one $n morphic/$n $T/$n.stdin; done
for n in calc lisp parse_json text_stats unify words_trie; do one $n morphic/$n $W/bench/harness/gate/$n.stdin; done
one binary-trees clbg/binary-trees /dev/null 18
