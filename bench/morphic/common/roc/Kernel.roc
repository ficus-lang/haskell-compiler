# The pure half of the Morphic paper's harness (bench/ref/morphic, `samples/lib/bench_common.mor`), as common/src/Kernel.fmn
# does it: the input is stdin, whose first line is the repetition count; only the repetitions are timed; `kernel_ms T` goes
# to stderr, T for all of them. The effects (reading stdin, the clock, writing) are in the `main!` of each program, since
# a package cannot import the platform.
Kernel := [].{
	# the repetition count of the first line, and what follows that line
	read : List(U8) -> { count : U64, rest : List(U8) }
	read = |bytes|
		match bytes.split_first(10) {
			Ok({ before, after }) => { count: int(before), rest: after }
			Err(NotFound) => { count: int(bytes), rest: [] }
		}

	# the number that the digits of a line give
	int : List(U8) -> U64
	int = |digits|
		digits.fold(0, |n, b| if (b >= 48 and b <= 57) n * 10 + (b - 48).to_u64() else n)

	# line `i` (from 0) of the input
	line : List(U8), U64 -> List(U8)
	line = |bytes, i|
		match bytes.split_on(10).get(i) {
			Ok(found) => found
			Err(OutOfBounds) => []
		}

	# the input lines up to the first empty one, each with its newline, as the Morphic programs read them
	block : List(U8) -> List(U8)
	block = |bytes|
		match first_empty_line(bytes, 0) {
			Ok(end) => bytes.take_first(end)
			Err(NotFound) => bytes
		}

	first_empty_line : List(U8), U64 -> Try(U64, [NotFound])
	first_empty_line = |bytes, i|
		match bytes.get(i) {
			Err(OutOfBounds) => Err(NotFound)
			Ok(b) =>
				if (b == 10 and (i == 0 or bytes.get(i - 1) == Ok(10))) {
					Ok(i)
				} else {
					first_empty_line(bytes, i + 1)
				}
		}

	# run the kernel `count` times and give the last result
	repeat : U64, ({} -> a) -> a
	repeat = |count, kernel| {
		result = kernel({})
		if (count <= 1) result else repeat(count - 1, kernel)
	}

	# `kernel_ms T`, T in milliseconds with six decimals
	ms_line : U64 -> Str
	ms_line = |nanos| {
		frac = (nanos % 1000000 + 1000000).to_str().drop_prefix("1")
		"kernel_ms ${(nanos // 1000000).to_str()}.${frac}"
	}
}
