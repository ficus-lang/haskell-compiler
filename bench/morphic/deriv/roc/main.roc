# Morphic bench_deriv.mor (based on Koka's deriv.kk), as src/Main.fmn. Input: repetitions, number of derivatives.
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	common: "../../common/roc/main.roc",
}

import cli.Stdin
import cli.Stdout
import cli.Stderr
import cli.Monotonic exposing [now!, since]
import cli.Duration exposing [to_nanos]
import common.Kernel

Expr := [Val(I64), Var(Str), Add(Expr, Expr), Mul(Expr, Expr), Pow(Expr, Expr), Ln(Expr)]

pow_rec : I64, I64, I64 -> I64
pow_rec = |accum, a, b|
	if (b == 0) accum else pow_rec(a * accum, a, b - 1)

pown : I64, I64 -> I64
pown = |a, b| pow_rec(1, a, b)

add : Expr, Expr -> Expr
add = |n0, m0|
	match (n0, m0) {
		(Val(n), Val(m)) => Val(n + m)
		(Val(0), f) => f
		(f, Val(0)) => f
		(f, Val(n)) => add(Val(n), f)
		(Val(n), Add(Val(m), f)) => add(Val(n + m), f)
		(f, Add(Val(n), g)) => add(Val(n), add(f, g))
		(Add(f, g), h) => add(f, add(g, h))
		(f, g) => Add(f, g)
	}

mul : Expr, Expr -> Expr
mul = |n0, m0|
	match (n0, m0) {
		(Val(n), Val(m)) => Val(n * m)
		(Val(0), _) => Val(0)
		(_, Val(0)) => Val(0)
		(Val(1), f) => f
		(f, Val(1)) => f
		(f, Val(n)) => mul(Val(n), f)
		(Val(n), Mul(Val(m), f)) => mul(Val(n * m), f)
		(f, Mul(Val(n), g)) => mul(Val(n), mul(f, g))
		(Mul(f, g), h) => mul(f, mul(g, h))
		(f, g) => Mul(f, g)
	}

powr : Expr, Expr -> Expr
powr = |m0, n0|
	match (m0, n0) {
		(Val(m), Val(n)) => Val(pown(m, n))
		(_, Val(0)) => Val(1)
		(f, Val(1)) => f
		(Val(0), _) => Val(0)
		(f, g) => Pow(f, g)
	}

ln : Expr -> Expr
ln = |n|
	match n {
		Val(1) => Val(0)
		f => Ln(f)
	}

d : Str, Expr -> Expr
d = |x, e|
	match e {
		Val(_) => Val(0)
		Var(y) => if (x == y) Val(1) else Val(0)
		Add(f, g) => add(d(x, f), d(x, g))
		Mul(f, g) => add(mul(f, d(x, g)), mul(g, d(x, f)))
		Pow(f, g) => mul(powr(f, g), add(mul(mul(g, d(x, f)), powr(f, Val(-1))), mul(ln(f), d(x, g))))
		Ln(f) => mul(d(x, f), powr(f, Val(-1)))
	}

count : Expr -> I64
count = |e|
	match e {
		Val(_) => 1
		Var(_) => 1
		Add(f, g) => count(f) + count(g)
		Mul(f, g) => count(f) + count(g)
		Pow(f, g) => count(f) + count(g)
		Ln(f) => count(f)
	}

endopow : I64, (a -> a), a -> a
endopow = |n, f, e|
	if (n == 0) e else endopow(n - 1, f, f(e))

run_deriv : I64 -> I64
run_deriv = |i| {
	x = Var("x")
	f = powr(x, x)
	count(endopow(i, |e| d("x", e), f))
}

main! = |_args| {
	input = Kernel.read(Stdin.read_to_end!()?)
	derivs = Kernel.int(Kernel.line(input.rest, 0)).to_i64_wrap()
	start = now!()
	result = Kernel.repeat(input.count, |{}| run_deriv(derivs))
	stop = now!()
	Stdout.line!(result.to_str())?
	Stderr.line!(Kernel.ms_line(stop.since(start).to_nanos()))
}
