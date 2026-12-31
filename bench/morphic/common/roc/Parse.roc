# Morphic `samples/lib/parse.mor` (MIT): parser combinators over a byte list, a parser being a closure from the position
# to the new position and the value. Only what parse_json uses. As common/src/Parse.fmn: after each item of a repetition a
# parser for the rest is returned.
Parse := [].{
	Step(a) : [Match(U64, a), NoMatch]

	Parser(a) : U64, List(U8) -> Step(a)

	parse_all : List(U8), (U64, List(U8) -> Step(a)) -> [Some(a), None]
	parse_all = |s, p|
		match p(0, s) {
			Match(i, x) => if (i == s.len()) Some(x) else None
			NoMatch => None
		}

	pure : a -> Parser(a)
	pure = |x| |i, _| Match(i, x)

	fail : U64, List(U8) -> Step(a)
	fail = |_, _| NoMatch

	lazy : ({} -> Parser(a)) -> Parser(a)
	lazy = |f| |i, s| f({})(i, s)

	map : Parser(a), (a -> b) -> Parser(b)
	map = |p, f| |i, s|
		match p(i, s) {
			Match(j, x) => Match(j, f(x))
			NoMatch => NoMatch
		}

	and_then : Parser(a), (a -> Parser(b)) -> Parser(b)
	and_then = |p, f| |i, s|
		match p(i, s) {
			Match(j, x) => f(x)(j, s)
			NoMatch => NoMatch
		}

	skip_pre : Parser(a), Parser(b) -> Parser(b)
	skip_pre = |p, q| |i, s|
		match p(i, s) {
			Match(j, _) => q(j, s)
			NoMatch => NoMatch
		}

	skip_post : Parser(a), Parser(b) -> Parser(a)
	skip_post = |p, q| |i, s|
		match p(i, s) {
			Match(j, x) =>
				match q(j, s) {
					Match(k, _) => Match(k, x)
					NoMatch => NoMatch
				}
			NoMatch => NoMatch
		}

	or_else : Parser(a), Parser(a) -> Parser(a)
	or_else = |p, q| |i, s|
		match p(i, s) {
			NoMatch => q(i, s)
			found => found
		}

	many0_fold : Parser(a), b, (b, a -> b) -> Parser(b)
	many0_fold = |p, init, combine|
		and_then(
			optional(p),
			|found|
				match found {
					None => pure(init)
					Some(x) => many0_fold(p, combine(init, x), combine)
				},
		)

	many1_fold : Parser(a), b, (b, a -> b) -> Parser(b)
	many1_fold = |p, init, combine|
		and_then(p, |x| many0_fold(p, combine(init, x), combine))

	many0 : Parser(a) -> Parser(List(a))
	many0 = |p| lazy(|{}| many0_fold(p, [], |all, x| all.append(x)))

	skip_many0 : Parser(a) -> Parser({})
	skip_many0 = |p| lazy(|{}| many0_fold(p, {}, |_, _| {}))

	sep0_fold : Parser(a), Parser(s), b, (b, a -> b) -> Parser(b)
	sep0_fold = |p, sep, init, combine|
		and_then(
			optional(p),
			|found|
				match found {
					None => pure(init)
					Some(x) => many0_fold(skip_pre(sep, p), combine(init, x), combine)
				},
		)

	sep0 : Parser(a), Parser(s) -> Parser(List(a))
	sep0 = |p, sep| lazy(|{}| sep0_fold(p, sep, [], |all, x| all.append(x)))

	optional : Parser(a) -> Parser([Some(a), None])
	optional = |p| or_else(map(p, |x| Some(x)), lazy(|{}| pure(None)))

	not_followed_by : Parser(a) -> Parser({})
	not_followed_by = |p| |i, s|
		match p(i, s) {
			Match(_, _) => NoMatch
			NoMatch => Match(i, {})
		}

	between : Parser(a), Parser(b), Parser(c) -> Parser(c)
	between = |open, close, p| skip_pre(open, skip_post(p, close))

	guard : Parser(a), (a -> Bool) -> Parser(a)
	guard = |p, f| and_then(p, |x| if (f(x)) pure(x) else fail)

	byte : U64, List(U8) -> Step(U8)
	byte = |i, s|
		match s.get(i) {
			Ok(b) => Match(i + 1, b)
			Err(OutOfBounds) => NoMatch
		}

	byte_eq : U8 -> Parser(U8)
	byte_eq = |b| guard(byte, |x| x == b)

	byte_range : U8, U8 -> Parser(U8)
	byte_range = |lo, hi| guard(byte, |x| lo <= x and x <= hi)

	lit_from : List(U8), U64 -> Parser(List(U8))
	lit_from = |s, i|
		lazy(
			|{}|
				match s.get(i) {
					Err(OutOfBounds) => pure(s)
					Ok(b) => skip_pre(byte_eq(b), lit_from(s, i + 1))
				},
		)

	lit : Str -> Parser(List(U8))
	lit = |text| lit_from(Str.to_utf8(text), 0)
}
