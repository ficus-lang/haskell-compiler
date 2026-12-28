#!/bin/bash
# faults.sh (S=scratch folder): the runtime of STR-4: test_strgrow and test_strgrow_mt must pass, and find each of these faults in fmn_strgrow.h and fmn_strgrow_join.h
W=$(cd "$(dirname "$0")/../../runtime" && pwd); S=${S:?a scratch folder}; X="-std=c99 -w -ffp-contract=off -DFMN_RC -O1 -g"
f() { d=$S/fault-$1; mkdir -p $d; cp $W/test_strgrow*.c $W/fmn_strgrow*.h $d/; python3 -c "
import sys;p='$d/${4:-fmn_strgrow.h}';s=open(p).read();assert s.count(sys.argv[1])==1,sys.argv[1];open(p,'w').write(s.replace(sys.argv[1],sys.argv[2]))" "$2" "$3" || exit 2; }
f none 'return fmn_is_unique(s);' 'return fmn_is_unique(s);'
f owner 'return fmn_is_unique(s);' 'return 1;'
f cache 'if (s == fmn_us_cs && FMN_SV_OWNERS(s) == 2) fmn_us_release();' 'if (s == fmn_us_cs && FMN_SV_OWNERS(s) == 2) return 1;'
f quarter '(size_t)n < FMN_SG_CAP(FMN_STR(p)) / 4 ||' ''
f slide 'if (all >= n / 2 + 2 * need) {' 'if (0) {'
f crossed '(unsigned)(a)->cls - 2u <= FMN_MAX_CLASS - 2u' '1'
f overlap 'return fmn_sg_overlap(a, b, 1);' ';'
J=fmn_strgrow_join.h
f list 'p->tag != 0u && fmn_is_unique(p);' 'p->tag != 0u;' $J
f text ' || !fmn_sg_unique(big->f0)' '' $J
f taken 'big->f0 = fmn_nil();' '' $J
f middle 'front = total;' 'front = 0;' $J
t() { d=$S/fault-$1; gcc $X -I$d -I$W $3 $d/$2.c -o $d/t$4 -lm -pthread && timeout 12 $d/t$4 > $d/log$4 2>&1; r=$?
  good=1; if [ $1 = none ]; then [ $r = 0 ] || good=0; else [ $r != 0 ] || good=0; fi
  echo "$([ $good = 1 ] && echo ok || echo FAIL) $1 $2: exit $r $(grep -m1 'FAIL\|ERROR\|WARNING' $d/log$4 | cut -c1-80)"; }
export -f t; export W S X
printf '%s\n' "none test_strgrow" "owner test_strgrow" "cache test_strgrow" "quarter test_strgrow" "slide test_strgrow" "overlap test_strgrow" "list test_strgrow" "text test_strgrow" "taken test_strgrow" "middle test_strgrow" "none test_strgrow_mt -DFMN_MT mt" \
  "owner test_strgrow_mt -DFMN_MT mt" "crossed test_strgrow_mt -DFMN_MT mt" | xargs -P2 -I{} bash -c 't {}'
