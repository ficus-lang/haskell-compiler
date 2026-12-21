// Adapted for the Morphic benchmarks from koka-lang/koka v3.2.9 test/bench/koka/nqueens.kk (Apache-2.0,
// Copyright Daan Leijen and Microsoft Research): n and repetitions from the command line.
import std/num/int32
import std/os/env
import std/time/timer
import std/time/duration

alias solution = list<int32>
alias solutions = list<list<int32>>

fun safe( queen : int32, diag : int32, ^xs : solution ) : bool 
  match xs
    Cons(q,qs) -> (queen != q && queen != (q+diag) && queen != (q - diag) && safe(queen,diag.inc,qs))
    _          -> True

fun append-safe( queen : int32, xs : solution, xss : solutions ) : div solutions 
  if queen <= 0.int32 then xss
  elif safe(queen,1.int32,xs) then append-safe( queen.dec, xs, Cons(Cons(queen,xs),xss) )
  else append-safe( queen.dec, xs, xss )

fun extend( queen : int32, acc : solutions, xss : solutions ) : div solutions
  match xss 
    Cons(xs,rest) -> extend(queen, append-safe(queen,xs,acc), rest)
    Nil           -> acc

fun find-solutions( n : int32, queen : int32 ) : div solutions
  if queen.is-zero
   then [[]]
   else extend(n, [], find-solutions(n,queen.dec))

pub fun queens( n : int32 ) : div int
  find-solutions(n,n).length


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
  val r = rep(iters) { queens(size.int32) }
  val stop = ticks()
  println(r.show)
  trace("kernel_ms " ++ (stop - start).milli-seconds.show)
