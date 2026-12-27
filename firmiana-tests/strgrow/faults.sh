#!/bin/bash
# faults.sh (S=scratch folder): test_strgrow in three builds, and four faults that it must find
W=$(cd "$(dirname "$0")/../../runtime" && pwd); S=${S:?a scratch folder}; X="-std=c99 -Wall -Wextra -Wno-unused-function -ffp-contract=off -DFMN_RC"
t() { I=$W; [ -d $S/fault-$1 ] && I=$S/fault-$1; gcc $X -I$I -I$W "${@:2}" $I/test_strgrow.c -o $S/tg-$1 -lm && timeout 12 $S/tg-$1 > $S/tg-$1.log 2>&1; r=$?; echo "$1: exit $r, ok $(grep -c '^ok' $S/tg-$1.log), $(grep -m1 'FAIL\|ERROR\|0 bad' $S/tg-$1.log | cut -c1-90)"; }
f() { d=$S/fault-$1; mkdir -p $d; cp $W/test_strgrow.c $W/fmn_strgrow*.h $d/; python3 -c "
import sys;p='$d/fmn_strgrow.h';s=open(p).read();assert s.count(sys.argv[1])==1,sys.argv[1];open(p,'w').write(s.replace(sys.argv[1],sys.argv[2]))" "$2" "$3"; }
f owner 'return fmn_is_unique(s);' 'return 1;'
f cache '{ fmn_us_cs = NULL; s->rc = 1; }' '{ return 1; }'
f quarter '(size_t)n < FMN_SG_CAP(FMN_STR(p)) / 4 ||' ''
f slide 'if (all >= n / 2 + 2 * need) {' 'if (0) {'
export -f t; export W S X
printf '%s\n' "o2 -O2" "san -O1 -g -fsanitize=address,undefined -DFMN_NO_POOL" "da -O1 -DFMN_DROP_ALL -DFMN_CHECK" "owner -O1" "cache -O1" "quarter -O1" "slide -O1" | xargs -P2 -I{} bash -c 't {}'
