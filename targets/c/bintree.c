/* bintree.c -- what the Ficcus compiler should emit for BinaryTrees.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 bintree.c -o bintree
 *
 * type Tree = Nil | Node Tree Int Tree   =>   Nil is the tagged scalar, Node is
 * { header, left, right, item } (nptr 2, references first). Assumed compiler passes:
 *   - Perceus ownership: itemCheck and sizeTree borrow their argument (they only read it);
 *     mapTree consumes its argument; bottomUp returns an owned tree;
 *   - a last use of a variable passes ownership, an earlier use of a variable that is used
 *     again later is a dup (see `base` in the map-over-shared-tree case);
 *   - mapTree: a unique node is updated in place (children moved out, memory reused for
 *     the result node), a shared node is copied and its count lowered (persistence);
 *   - a tree whose last owner is dropped is freed iteratively along one child (the depth
 *     of the C stack is the tree depth, not the node count);
 *   - the function argument `f` of mapTree is a known top level function; a compiler would
 *     specialize mapTree for it, here it is a plain function pointer;
 *   - NO common subexpression elimination of the two recursive calls in bottomUp.
 * The output lines are those of the Elm program (minus the Debug.log ": ()" suffix).
 */
#include <stdio.h>
#include <time.h>
#include "ficrt.h"

typedef struct Node { fic_hdr h; fic_ref l, r; int64_t item; } Node;
#define TAG_NODE 3
#define Nil FIC_SCALAR(0)

static Node *node_make(Node *tok, fic_ref l, int64_t item, fic_ref r) {
  Node *n = tok != NULL ? tok : (Node *)fic_alloc(sizeof(Node), TAG_NODE, 2);
  n->l = l; n->r = r; n->item = item;
  return n;
}

static fic_ref bottomUp(int64_t item, int64_t depth) {
  if (depth > 0) {
    fic_ref l = bottomUp(2 * item - 1, depth - 1);
    fic_ref r = bottomUp(2 * item, depth - 1);
    return (fic_ref)node_make(NULL, l, item, r);
  }
  return (fic_ref)node_make(NULL, Nil, item, Nil);
}

static int64_t itemCheck(fic_ref t) {                    /* t borrowed */
  const Node *n;
  if (FIC_IS_SCALAR(t)) return 0;
  n = (const Node *)t;
  return n->item + itemCheck(n->l) - itemCheck(n->r);
}

static int64_t sizeTree(fic_ref t) {                     /* t borrowed */
  const Node *n;
  if (FIC_IS_SCALAR(t)) return 0;
  n = (const Node *)t;
  return 1 + sizeTree(n->l) + sizeTree(n->r);
}

static int64_t inc(int64_t x) { return x + 1; }

static fic_ref mapTree(int64_t (*f)(int64_t), fic_ref t) {   /* t owned */
  Node *n, *tok = NULL; fic_ref l, r; int64_t i;
  if (FIC_IS_SCALAR(t)) return t;
  n = (Node *)t; l = n->l; r = n->r; i = n->item;
  if (n->h.rc == 1) tok = n;                              /* unique: children moved, node reused */
  else { fic_dup(l); fic_dup(r); n->h.rc--; }             /* shared: copy */
  l = mapTree(f, l);
  r = mapTree(f, r);
  return (fic_ref)node_make(tok, l, f(i), r);
}

static fic_ref sharedTree(int64_t depth) {
  if (depth > 0) {
    fic_ref t = sharedTree(depth - 1);
    return (fic_ref)node_make(NULL, t, depth, fic_dup(t)); /* both children are the same object */
  }
  return (fic_ref)node_make(NULL, Nil, 0, Nil);
}

static const int64_t minDepth = 4, maxDepth = 16;

static int64_t sumChecks(int64_t depth, int64_t iterations) {
  int64_t acc = 0, i;
  for (i = 1; i <= iterations; i++) {
    fic_ref a = bottomUp(i, depth), b;
    acc += itemCheck(a); fic_drop(a);
    b = bottomUp(-i, depth);
    acc += itemCheck(b); fic_drop(b);
  }
  return acc;
}

int main(void) {
  clock_t strt = clock();
  int64_t depth, mapDepth = 16, uniqueMapped, copiedMapped, baseAfter;
  size_t a0;
  fic_ref t, longLived, shared, base, m;

  t = bottomUp(0, maxDepth + 1);
  printf("stretch tree of depth %lld check: %lld\r\n", (long long)(maxDepth + 1), (long long)itemCheck(t));
  fic_drop(t);
  longLived = bottomUp(0, maxDepth);
  for (depth = minDepth; depth <= maxDepth; depth += 2) {
    int64_t iterations = (int64_t)1 << (maxDepth - depth + minDepth);
    printf("%lld trees of depth %lld check: %lld\r\n", (long long)(2 * iterations), (long long)depth,
           (long long)sumChecks(depth, iterations));
  }
  printf("long lived tree of depth %lld check: %lld\r\n", (long long)maxDepth, (long long)itemCheck(longLived));
  fic_drop(longLived);

  a0 = fic_total_allocs;
  shared = sharedTree(20);
  printf("shared tree of depth 20 logical size: %lld\r\n", (long long)sizeTree(shared));
  printf("  (%zu allocations for %lld logical nodes)\r\n", fic_total_allocs - a0, (long long)sizeTree(shared));
  fic_drop(shared);

  a0 = fic_total_allocs;
  m = mapTree(inc, bottomUp(1, mapDepth));                /* the tree is unique when mapped */
  uniqueMapped = itemCheck(m); fic_drop(m);
  printf("map over unique tree check: %lld\r\n  (%zu allocations: the build only)\r\n", (long long)uniqueMapped,
         fic_total_allocs - a0);

  a0 = fic_total_allocs;
  base = bottomUp(1, mapDepth);
  m = mapTree(inc, fic_dup(base));                        /* base is used again below */
  copiedMapped = itemCheck(m); fic_drop(m);
  baseAfter = itemCheck(base); fic_drop(base);
  printf("map over shared tree check: %lld, original still: %lld\r\n  (%zu allocations: build plus copy)\r\n",
         (long long)copiedMapped, (long long)baseAfter, fic_total_allocs - a0);

  printf("(total %zu allocations, %zu objects still live, %ld milliseconds)\r\n", fic_total_allocs,
         fic_live_objects, (long)((clock() - strt) * 1000L / CLOCKS_PER_SEC));
  return fic_live_objects == 0 ? 0 : 1;
}
