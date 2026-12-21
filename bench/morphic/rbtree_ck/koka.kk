// Adapted for the Morphic benchmarks from koka-lang/koka v3.2.9 test/bench/koka/rbtree-ck.kk (Apache-2.0,
// Copyright Daan Leijen and Microsoft Research): size and repetitions from the command line.
import std/os/env
import std/time/timer
import std/time/duration

type color
  Red
  Black

type tree
  Leaf()
  Node(color: color, lchild: tree, key: int, value: bool, rchild: tree)


fun fold(t: tree, acc: l, f: (int, bool, l) -> l): l
  match t
    Leaf                -> acc
    Node(_, l, k, v, r) -> r.fold( f(k, v, l.fold(acc, f)), f)


fun balance1(kv: int, vv: bool, t: tree, s: tree): tree
  match s
    Leaf -> Leaf
    Node(_, Node(Red, l, kx, vx, r1), ky, vy, r2)
      -> Node(Red, Node(Black, l, kx, vx, r1), ky, vy, Node(Black, r2, kv, vv, t))
    Node(_, l1, ky, vy, Node(Red, l2, kx, vx, r))
      -> Node(Red, Node(Black, l1, ky, vy, l2), kx, vx, Node(Black, r, kv, vv, t))
    Node(_, l, ky, vy, r)
      -> Node(Black, Node(Red, l, ky, vy, r), kv, vv, t)


fun balance2(t: tree, kv: int, vv: bool, s: tree): tree
  match s
    Leaf -> Leaf
    Node(_, Node(Red, l, kx1, vx1, r1), ky, vy, r2)
      -> Node(Red, Node(Black, t, kv, vv, l), kx1, vx1, Node(Black, r1, ky, vy, r2))
    Node(_, l1, ky, vy, Node(Red, l2, kx2, vx2, r2))
      -> Node(Red, Node(Black, t, kv, vv, l1), ky, vy, Node(Black, l2, kx2, vx2, r2))
    Node(_, l, ky, vy, r)
      -> Node(Black, t, kv, vv, Node(Red, l, ky, vy, r))


fun tree/is-red(t : tree) : bool
  match t
    Node(Red) -> True
    _         -> False


fun ins(t: tree, kx: int, vx: bool): tree
  match t
    Leaf
      -> Node(Red, Leaf, kx, vx, Leaf)
    Node(Red, l, ky, vy, r)
      -> if kx < ky then Node(Red, ins(l, kx, vx), ky, vy, r)
         elif kx == ky then Node(Red, l, kx, vx, r)
         else Node(Red, l, ky, vy, ins(r, kx, vx))
    Node(Black, l, ky, vy, r)
      -> if kx < ky then (if is-red(l) then balance1(ky, vy, r, ins(l, kx, vx))
                                       else Node(Black, ins(l, kx, vx), ky, vy, r))
         elif kx == ky then Node(Black, l, kx, vx, r)
         elif is-red(r) then balance2(l, ky, vy, ins(r, kx, vx))
         else Node(Black, l, ky, vy, ins(r, kx, vx))

fun set-black(t: tree) : tree
  match t
    Node(_, l, k, v, r) -> Node(Black, l, k, v, r)
    _ -> t


fun insert(t: tree, k: int, v: bool): tree
  if is-red(t)
    then ins(t, k, v).set-black
    else ins(t, k, v)


fun make-tree-aux(freq : int, n: int, t: tree, acc : list<tree> ): div list<tree>
  if n <= 0 then Cons(t,acc) else
    val t' = insert(t, n, (n % 10) == 0)
    make-tree-aux(freq, n.dec, t', if ((n%freq)==0) then Cons(t',acc) else acc)


fun make-tree(freq : int, n: int): div list<tree>
  make-tree-aux(freq, n, Leaf, [])

fun ck-test( n : int ) : div int
  make-tree(5, n).head(Leaf).fold(0) fn(k,v,r){ if v then r + 1 else r }

// Morphic harness shape: arguments are repetitions and size; only the repetitions are timed (stderr).
fun rep( n : int, f : () -> <div|e> a ) : <div|e> a
  val r = f()
  if n <= 1 then r else rep(n - 1, f)

fun arg( args : list<string>, i : int ) : int
  args.drop(i).head("").parse-int.default(0)

pub fun main()
  val args  = get-args()
  val iters = arg(args, 0)
  val size  = arg(args, 1)
  val start = ticks()
  val r = rep(iters) { ck-test(size) }
  val stop = ticks()
  println(r.show)
  trace("kernel_ms " ++ (stop - start).milli-seconds.show)
