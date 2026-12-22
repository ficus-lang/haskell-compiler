#!/bin/bash
# final.sh: the table of docs/notes/REUSE-2.md in one batch, min of 5 runs, one program at a time
export R=5
for v in base base-noslp vol; do ./m.sh rbtree-$v rbtree.in ./x-rbtree-$v; done
for v in v1 v2 v2b v3 v3vol v3noslp; do ./m.sh rbtree-$v rbtree.in ./x-rb-$v; done
for v in base base-noslp vol; do ./m.sh rbck-$v rbtree_ck.in ./x-rbck-$v; done
for v in v1 v2 v3 v3vol v3noslp; do ./m.sh rbck-$v rbtree_ck.in ./x-rbck-$v; done
for p in dins drem; do for v in base base-noslp vol l1 l1s l2s l3 l3s l3sv l3sn; do ./m.sh $p-$v /dev/null ./x-$p-$v; done; done
for v in base base-noslp vol n2 n12; do ./m.sh nbody-$v /dev/null ./x-nbody-$v 5000000; done
