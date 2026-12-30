# Morphic bench_rbtree.mor, "rbtree" (based on Koka's rbtree-ck.kk), as src/Main.fmn.
# Input: repetitions, the word rbtree (unused here), size.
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
import common.RbTree

make : I64, RbTree -> RbTree
make = |n, t|
	if (n <= 0) {
		t
	} else {
		n1 = n - 1
		make(n1, t.insert(n1, RbTree.modulo(n1, 10) == 0))
	}

test_rbtree : I64 -> I64
test_rbtree = |n|
	make(n, Leaf).fold(0, |_, v, r| if (v) r + 1 else r)

main! = |_args| {
	input = Kernel.read(Stdin.read_to_end!()?)
	size = Kernel.int(Kernel.line(input.rest, 1)).to_i64_wrap()
	start = now!()
	result = Kernel.repeat(input.count, |{}| test_rbtree(size))
	stop = now!()
	Stdout.line!(result.to_str())?
	Stderr.line!(Kernel.ms_line(stop.since(start).to_nanos()))
}
