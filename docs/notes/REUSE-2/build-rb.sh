#!/bin/bash
# build-rb.sh prefix src.c : every variant
p=$1; c=$2
./cc.sh $c x-$p-v1 &
./cc.sh $c x-$p-v1s -DR2_SKIP & wait
./cc.sh $c x-$p-v2 -DR2_OWNS &
./cc.sh $c x-$p-v2b -DR2_OWNS -DR2_BEST & wait
./cc.sh $c x-$p-v3 -DR2_OWNS -DR2_BEST -DR2_SKIP &
./cc.sh $c x-$p-v3ff -DR2_OWNS -DR2_SKIP & wait
./cc.sh $c x-$p-v3vol -DR2_OWNS -DR2_BEST -DR2_SKIP -DR2_VOL &
./cc.sh $c x-$p-v3asm -DR2_OWNS -DR2_BEST -DR2_SKIP -DR2_ASM & wait
./cc.sh $c x-$p-v3noslp -DR2_OWNS -DR2_BEST -DR2_SKIP -fno-tree-slp-vectorize &
./cc.sh $c x-$p-v2vol -DR2_OWNS -DR2_VOL & wait
./cc.sh $c x-$p-v2noslp -DR2_OWNS -fno-tree-slp-vectorize &
./cc.sh $c x-$p-v1vol -DR2_VOL & wait
