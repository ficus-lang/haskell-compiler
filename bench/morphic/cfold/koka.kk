// Adapted for the Morphic benchmarks from koka-lang/koka v3.2.9 test/bench/koka/cfold.kk (Apache-2.0,
// Copyright Daan Leijen and Microsoft Research): depth and repetitions from the command line; returns v2 as Morphic does.
import std/os/env
import std/time/timer
import std/time/duration

type expr
  Var( : int )
  Val( : int )
  Add( l : expr, r : expr )
  Mul( l : expr, r : expr )

fun mk_expr( n : int, v : int ) : div expr
  if n==0
   then (if v==0 then Var(1) else Val(v))
   else Add( mk_expr(n - 1, v+1), mk_expr(n - 1, max(v - 1,0)) )

fun append_add( e0 : expr, e3 : expr ) : expr
  match e0
    Add(e1,e2) -> Add(e1, append_add(e2,e3))
    _          -> Add(e0,e3)

fun append_mul( e0 : expr, e3 : expr ) : expr
  match e0
    Mul(e1,e2) -> Mul(e1, append_mul(e2,e3))
    _          -> Mul(e0,e3)

fun reassoc( e : expr ) : expr
  match e
    Add(e1,e2) -> append_add(reassoc(e1), reassoc(e2))
    Mul(e1,e2) -> append_mul(reassoc(e1), reassoc(e2))
    _ -> e

fun cfold( e : expr ) : expr
  match e
    Add(e1,e2) ->
      val e1' = cfold(e1)
      val e2' = cfold(e2)
      match e1'
        Val(a) -> match e2'
          Val(b)        -> Val(a+b)
          Add(f,Val(b)) -> Add(Val(a+b),f)
          Add(Val(b),f) -> Add(Val(a+b),f)
          _             -> Add(e1',e2')
        _ -> Add(e1',e2')
    Mul(e1,e2) ->
      val e1' = cfold(e1)
      val e2' = cfold(e2)
      match e1'
        Val(a) -> match e2'
          Val(b)        -> Val(a*b)
          Mul(f,Val(b)) -> Mul(Val(a*b),f)
          Mul(Val(b),f) -> Mul(Val(a*b),f)
          _             -> Mul(e1',e2')
        _ -> Mul(e1',e2')
    _ -> e


fun eval(e : expr) : int
  match e
    Var      -> 0
    Val(v)   -> v
    Add(l,r) -> eval(l) + eval(r)
    Mul(l,r) -> eval(l) * eval(r)

fun cfold-test( depth : int ) : div int
  val e = mk_expr(depth,1)
  val v1 = eval(e)
  val v2 = e.reassoc.cfold.eval
  if v1 == v2 then v2 else 0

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
  val r = rep(iters) { cfold-test(size) }
  val stop = ticks()
  println(r.show)
  trace("kernel_ms " ++ (stop - start).milli-seconds.show)
