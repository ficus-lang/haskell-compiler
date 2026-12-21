#!/bin/bash
# build-d.sh prefix src.c
p=$1; c=$2
./cc.sh $c x-$p-l1 & ./cc.sh $c x-$p-l1s -DR2_SKIP & wait
./cc.sh $c x-$p-l2s -DR2_SKIP -DD_LATE & ./cc.sh $c x-$p-l3 -DD_LATE -DD_TOK & wait
./cc.sh $c x-$p-l3s -DR2_SKIP -DD_LATE -DD_TOK & ./cc.sh $c x-$p-l3sv -DR2_SKIP -DD_LATE -DD_TOK -DR2_VOL & wait
./cc.sh $c x-$p-l3sn -DR2_SKIP -DD_LATE -DD_TOK -fno-tree-slp-vectorize & ./cc.sh $c x-$p-l1sv -DR2_SKIP -DR2_VOL & wait
