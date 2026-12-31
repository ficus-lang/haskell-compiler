# Morphic bench_parse_json.mor, library adapted for Firmiana (bench/morphic/README.md), as parse_json-adapted/src/Main.fmn.
# Input: repetitions, then a JSON text. The timed kernel parses it; the printed number is a hash of the tree, computed
# afterwards with a state monad.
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
import common.ParseLoop as Parse

Value := [Null, Boolean(Bool), Number(F64), Text(List(U8)), Array(List(Value)), Object(List((List(U8), Value)))]

digit : U64, List(U8) -> Parse.Step(I64)
digit = Parse.map(Parse.byte_range(48, 57), |x| (x - 48).to_i64())

hex_digit : U64, List(U8) -> Parse.Step(I64)
hex_digit =
	Parse.or_else(
		Parse.map(Parse.byte_range(48, 57), |x| (x - 48).to_i64()),
		Parse.or_else(
			Parse.map(Parse.byte_range(65, 70), |x| (x - 65).to_i64() + 10),
			Parse.map(Parse.byte_range(97, 102), |x| (x - 97).to_i64() + 10),
		),
	)

int : U64, List(U8) -> Parse.Step(I64)
int =
	Parse.skip_pre(
		Parse.not_followed_by(Parse.byte_eq(48)),
		Parse.many1_fold(digit, 0, |accum, d| accum * 10 + d),
	)

# Morphic's `int_to_float` adds the bits from the lowest up, so it reverses them; kept, for the same work.
int_to_float : I64 -> F64
int_to_float = |n|
	if (n < 0) 0.0 - int_to_float_from(0.0, 0 - n) else int_to_float_from(0.0, n)

int_to_float_from : F64, I64 -> F64
int_to_float_from = |accum, n|
	if (n == 0) {
		accum
	} else if (n.bitwise_and(1) == 0) {
		int_to_float_from(accum * 2.0, n.shr_zf_wrap(1))
	} else {
		int_to_float_from(accum * 2.0 + 1.0, n.shr_zf_wrap(1))
	}

float_pow : F64, I64 -> F64
float_pow = |base, exp|
	if (exp == 0) {
		1.0
	} else if (exp < 0) {
		1.0 / float_pow(base, 0 - exp)
	} else if (exp.bitwise_and(1) == 0) {
		float_pow(base * base, exp.shr_zf_wrap(1))
	} else {
		base * float_pow(base * base, exp.shr_zf_wrap(1))
	}

fractional_part : U64, List(U8) -> Parse.Step(F64)
fractional_part =
	Parse.skip_pre(
		Parse.byte_eq(46),
		Parse.map(
			Parse.many1_fold(digit, (0.0, 0.1), |(accum, place), d| (accum + int_to_float(d) * place, place / 10.0)),
			|(accum, _)| accum,
		),
	)

opt_sign : U64, List(U8) -> Parse.Step(I64)
opt_sign =
	Parse.or_else(
		Parse.skip_pre(Parse.byte_eq(45), Parse.pure(-1)),
		Parse.or_else(Parse.skip_pre(Parse.byte_eq(43), Parse.pure(1)), Parse.pure(1)),
	)

exponent_part : U64, List(U8) -> Parse.Step(F64)
exponent_part =
	Parse.skip_pre(
		Parse.or_else(Parse.byte_eq(101), Parse.byte_eq(69)),
		Parse.and_then(opt_sign, |sign| Parse.and_then(int, |exp| Parse.pure(float_pow(10.0, sign * exp)))),
	)

opt_minus : U64, List(U8) -> Parse.Step(F64)
opt_minus = Parse.or_else(Parse.skip_pre(Parse.byte_eq(45), Parse.pure(-1.0)), Parse.pure(1.0))

number : U64, List(U8) -> Parse.Step(F64)
number =
	Parse.and_then(
		opt_minus,
		|sign|
			Parse.and_then(
				int,
				|int_part|
					Parse.and_then(
						Parse.or_else(fractional_part, Parse.pure(0.0)),
						|frac_part|
							Parse.and_then(
								Parse.or_else(exponent_part, Parse.pure(1.0)),
								|exp_part| Parse.pure(sign * (int_to_float(int_part) + frac_part) * exp_part),
							),
					),
			),
	)

space : U64, List(U8) -> Parse.Step({})
space =
	Parse.skip_post(
		Parse.pure({}),
		Parse.or_else(Parse.byte_eq(32), Parse.or_else(Parse.byte_eq(10), Parse.or_else(Parse.byte_eq(13), Parse.byte_eq(9)))),
	)

spaces : U64, List(U8) -> Parse.Step({})
spaces = Parse.skip_many0(space)

spaced : (U64, List(U8) -> Parse.Step(a)) -> (U64, List(U8) -> Parse.Step(a))
spaced = |p| Parse.between(spaces, spaces, p)

escape : U8, U8 -> (U64, List(U8) -> Parse.Step(U8))
escape = |letter, code| Parse.skip_pre(Parse.byte_eq(letter), Parse.pure(code))

ascii_escape : U64, List(U8) -> Parse.Step(U8)
ascii_escape =
	Parse.skip_pre(
		Parse.byte_eq(92),
		Parse.or_else(escape(34, 34),
		Parse.or_else(escape(92, 92),
		Parse.or_else(escape(47, 47),
		Parse.or_else(escape(98, 8),
		Parse.or_else(escape(102, 12),
		Parse.or_else(escape(110, 10),
		Parse.or_else(escape(114, 13), escape(116, 9)))))))),
	)

code_unit : U64, List(U8) -> Parse.Step(I64)
code_unit =
	Parse.skip_pre(
		Parse.byte_eq(92),
		Parse.skip_pre(
			Parse.byte_eq(117),
			Parse.and_then(
				hex_digit,
				|d1|
					Parse.and_then(
						hex_digit,
						|d2|
							Parse.and_then(
								hex_digit,
								|d3| Parse.and_then(hex_digit, |d4| Parse.pure(d1 * 16 * 16 * 16 + d2 * 16 * 16 + d3 * 16 + d4)),
							),
					),
			),
		),
	)

unicode_escape : U64, List(U8) -> Parse.Step(I64)
unicode_escape =
	Parse.and_then(
		code_unit,
		|high|
			if (55296 <= high and high < 56320) {
				Parse.and_then(
					code_unit,
					|low|
						if (56320 <= low and low < 57344) {
							Parse.pure(65536 + (high - 55296) * 1024 + (low - 56320))
						} else {
							Parse.fail
						},
				)
			} else {
				Parse.pure(high)
			},
	)

# Morphic's `encode_utf8`, including its 5 and 6 byte forms.
encode_utf8 : List(U8), I64 -> List(U8)
encode_utf8 = |s, x|
	if (x < 128) {
		s.append(x.to_u8_wrap())
	} else if (x < 2048) {
		s.append(leading(192, 6, x)).append(continuation(0, x))
	} else if (x < 65536) {
		s.append(leading(224, 12, x)).append(continuation(6, x)).append(continuation(0, x))
	} else if (x < 2097152) {
		s.append(leading(240, 18, x)).append(continuation(12, x)).append(continuation(6, x)).append(continuation(0, x))
	} else if (x < 67108864) {
		s.append(leading(248, 24, x))
			.append(continuation(18, x))
			.append(continuation(12, x))
			.append(continuation(6, x))
			.append(continuation(0, x))
	} else {
		s.append(leading(252, 30, x))
			.append(continuation(24, x))
			.append(continuation(18, x))
			.append(continuation(12, x))
			.append(continuation(6, x))
			.append(continuation(0, x))
	}

leading : I64, U8, I64 -> U8
leading = |mark, shift, x| mark.bitwise_or(x.shr_zf_wrap(shift)).to_u8_wrap()

continuation : U8, I64 -> U8
continuation = |shift, x| x.shr_zf_wrap(shift).bitwise_and(63).bitwise_or(128).to_u8_wrap()

string : U64, List(U8) -> Parse.Step(List(U8))
string =
	Parse.lazy(
		|{}|
			Parse.between(
				Parse.byte_eq(34),
				Parse.byte_eq(34),
				Parse.many0_fold(
					Parse.or_else(
						Parse.map(
							Parse.guard(Parse.byte, |x| x >= 20 and !(x == 34 or x == 92)),
							|x| |s| s.append(x),
						),
						Parse.or_else(
							Parse.map(ascii_escape, |x| |s| s.append(x)),
							Parse.map(unicode_escape, |x| |s| encode_utf8(s, x)),
						),
					),
					[],
					|s, f| f(s),
				),
			),
	)

null : U64, List(U8) -> Parse.Step({})
null = Parse.lazy(|{}| Parse.skip_pre(Parse.lit("null"), Parse.pure({})))

boolean : U64, List(U8) -> Parse.Step(Bool)
boolean =
	Parse.lazy(
		|{}|
			Parse.or_else(
				Parse.skip_pre(Parse.lit("true"), Parse.pure(Bool.True)),
				Parse.skip_pre(Parse.lit("false"), Parse.pure(Bool.False)),
			),
	)

value : {} -> (U64, List(U8) -> Parse.Step(Value))
value = |{}|
	Parse.lazy(
		|{}|
			Parse.or_else(Parse.map(number, |x| Number(x)),
			Parse.or_else(Parse.map(string, |x| Text(x)),
			Parse.or_else(Parse.map(array({}), |x| Array(x)),
			Parse.or_else(Parse.map(object({}), |x| Object(x)),
			Parse.or_else(Parse.map(null, |{}| Null), Parse.map(boolean, |x| Boolean(x))))))),
	)

array : {} -> (U64, List(U8) -> Parse.Step(List(Value)))
array = |{}|
	Parse.between(
		Parse.byte_eq(91),
		Parse.byte_eq(93),
		spaced(Parse.sep0(value({}), spaced(Parse.byte_eq(44)))),
	)

object : {} -> (U64, List(U8) -> Parse.Step(List((List(U8), Value))))
object = |{}|
	Parse.between(
		Parse.byte_eq(123),
		Parse.byte_eq(125),
		spaced(
			Parse.sep0(
				Parse.and_then(
					string,
					|k|
						Parse.and_then(
							spaced(Parse.byte_eq(58)),
							|_| Parse.and_then(value({}), |v| Parse.pure((k, v))),
						),
				),
				spaced(Parse.byte_eq(44)),
			),
		),
	)

# The state monad (`lib/core/state.mor`); `for_each` folds over the list where Morphic walks a lazy iterator.

State(s, r) : s -> (s, r)

modify : (s -> s) -> State(s, {})
modify = |f| |s| (f(s), {})

seq : State(s, a), State(s, b) -> State(s, b)
seq = |first, next| |s1| {
	(s2, _) = first(s1)
	next(s2)
}

for_each : List(a), (a -> State(s, {})) -> State(s, {})
for_each = |items, f| |init| (
	items.fold(
		init,
		|accum, x| {
			(next, _) = f(x)(accum)
			next
		},
	),
	{},
)

# 64-bit wrapping arithmetic, as in Morphic
hash_combine : I64, I64 -> I64
hash_combine = |a, b|
	a.bitwise_xor(b.plus_wrap(2654435769).plus_wrap(a.shl_wrap(6)).plus_wrap(a.shr_zf_wrap(2)))

update_hash : I64 -> State(I64, {})
update_hash = |x| modify(|h| hash_combine(h, x))

hash_bytes : List(U8) -> State(I64, {})
hash_bytes = |s|
	seq(update_hash(s.len().to_i64_wrap()), for_each(s, |x| update_hash(x.to_i64())))

hash_value : Value -> State(I64, {})
hash_value = |val|
	match val {
		Null => update_hash(0)
		Boolean(b) => update_hash(if (b) 1 else 2)
		Number(_) => update_hash(3)
		Text(s) => seq(update_hash(4), hash_bytes(s))
		Array(a) => seq(update_hash(5), seq(update_hash(a.len().to_i64_wrap()), for_each(a, hash_value)))
		Object(o) =>
			seq(
				update_hash(6),
				seq(
					update_hash(o.len().to_i64_wrap()),
					for_each(o, |(k, v)| seq(hash_bytes(k), hash_value(v))),
				),
			)
	}

render : [Some(Value), None] -> Str
render = |parsed|
	match parsed {
		Some(json) => {
			(hash, _) = hash_value(json)(0)
			hash.to_str()
		}
		None => "Invalid JSON"
	}

main! = |_args| {
	input = Kernel.read(Stdin.read_to_end!()?)
	content = Kernel.block(input.rest)
	start = now!()
	result = Kernel.repeat(input.count, |{}| Parse.parse_all(content, spaced(value({}))))
	stop = now!()
	Stdout.line!(render(result))?
	Stderr.line!(Kernel.ms_line(stop.since(start).to_nanos()))
}
