// fmn_sized.js -- Firmiana JS-a: the JavaScript kernels of the sized integers Int8 .. Word32 and of Float32 (overlay/<Type>.elm;
// docs/SIZED-PLAN.md section 3, docs/JS-FEATURES-DESIGN.md section 3), the JavaScript twin of runtime/fmn_sized.h. Emitted once by
// the JavaScript generator (Firmiana.JsOverlay) in a program that reaches a kernel of one of these modules; each kernel definition becomes
// `var $author$project$Word8$<name> = _FmnSized_Word8.<name>;` (a member `add` of the type as `Word8$$add`).
// A value is a plain number that always holds the normalized value (sign extended for IntN, zero extended for WordN), so `toInt` is
// the identity. Every operation normalizes its result: 32 bit operations with `| 0` / `>>> 0`, `*` through Math.imul (no product
// passes 2^53). `//`, `modBy` and `remainderBy` by 0 give 0, `minBound // -1` wraps, shift counts are taken `& (width - 1)`, `fromInt`
// truncates (two's complement), `fromString` out of range is Nothing (written in Elm in the overlay). Float32 is a number that is
// always exactly a float (Math.fround after each operation, correctly rounded for + - * /), printed with the shortest 1 to 9 digits
// that read back as the same float, laid out as JavaScript prints a Number.

var _FmnSized_popcount32 = function(x)
{
	x = x - ((x >>> 1) & 0x55555555);
	x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
	x = (x + (x >>> 4)) & 0x0f0f0f0f;
	return Math.imul(x, 0x01010101) >>> 24;
};

// the zero bits below the lowest one bit of a nonzero 32 bit pattern
var _FmnSized_ctz32 = function(x) { return 31 - Math.clz32(x & -x); };

// bits: 8, 16 or 32; signed: IntN (true) or WordN (false)
var _FmnSized_int = function(bits, signed)
{
	var sh = 32 - bits;
	var w =
		bits === 32 ? (signed ? function(x) { return x | 0; } : function(x) { return x >>> 0; })
		: signed ? function(x) { return (x << sh) >> sh; }
		: (function(mask) { return function(x) { return x & mask; }; })((1 << bits) - 1);
	var mask = bits === 32 ? -1 : (1 << bits) - 1;
	var mul = function(a, b) { return w(Math.imul(a, b)); };
	var pow = function(a, e)
	{
		// a negative exponent (IntN only) gives the truncated integer result (decision L4)
		if (e < 0) { return a === 1 ? 1 : a === -1 ? ((e & 1) ? w(-1) : 1) : 0; }
		var r = 1;
		for (var ue = e >>> 0; ue > 0; ue >>>= 1)
		{
			if (ue & 1) { r = mul(r, a); }
			a = mul(a, a);
		}
		return r;
	};
	var noDiv = function(m) { return m === 0 || (signed && m === -1); };
	return {
		fromInt: function(n) { return w(n); },
		toInt: function(a) { return a; },
		toString: function(a) { return a + ''; },
		add: F2(function(a, b) { return w(a + b); }),
		sub: F2(function(a, b) { return w(a - b); }),
		mul: F2(mul),
		pow: F2(pow),
		neg: function(a) { return w(-a); },
		abs: function(a) { return a < 0 ? w(-a) : a; },
		idiv: F2(function(a, b) { return b === 0 ? 0 : w(Math.trunc(a / b)); }),
		// modBy m x: the sign of m; remainderBy m x: the sign of x
		mod: F2(function(m, x)
		{
			if (noDiv(m)) { return 0; }
			var r = x % m;
			return w(r !== 0 && (r < 0) !== (m < 0) ? r + m : r);
		}),
		rem: F2(function(m, x) { return noDiv(m) ? 0 : w(x % m); }),
		and: F2(function(a, b) { return w(a & b); }),
		or: F2(function(a, b) { return w(a | b); }),
		xor: F2(function(a, b) { return w(a ^ b); }),
		complement: function(a) { return w(~a); },
		shiftLeftBy: F2(function(n, a) { return w(a << (n & (bits - 1))); }),
		// arithmetic for IntN (the value is sign extended), logical for WordN (zero extended)
		shiftRightBy: F2(function(n, a) { return signed ? a >> (n & (bits - 1)) : a >>> (n & (bits - 1)); }),
		popCount: function(a) { return _FmnSized_popcount32(a & mask); },
		countLeadingZeros: function(a) { return Math.clz32((a & mask) >>> 0) - (32 - bits); },
		countTrailingZeros: function(a) { var x = a & mask; return x === 0 ? bits : _FmnSized_ctz32(x); }
	};
};

var _FmnSized_Int8 = _FmnSized_int(8, true);
var _FmnSized_Int16 = _FmnSized_int(16, true);
var _FmnSized_Int32 = _FmnSized_int(32, true);
var _FmnSized_Word8 = _FmnSized_int(8, false);
var _FmnSized_Word16 = _FmnSized_int(16, false);
var _FmnSized_Word32 = _FmnSized_int(32, false);


// FLOAT32

var _FmnSized_f32buf = new DataView(new ArrayBuffer(8));

// the float next to the float f (positive, finite) towards up (true) or down
var _FmnSized_f32next = function(f, up)
{
	_FmnSized_f32buf.setFloat32(0, f);
	_FmnSized_f32buf.setUint32(0, _FmnSized_f32buf.getUint32(0) + (up ? 1 : -1));
	return _FmnSized_f32buf.getFloat32(0);
};

// the exact value of a positive finite double as [mantissa, exponent of 2] (BigInt, Number)
var _FmnSized_exact = function(d)
{
	_FmnSized_f32buf.setFloat64(0, d);
	var hi = _FmnSized_f32buf.getUint32(0), lo = _FmnSized_f32buf.getUint32(4);
	var e = (hi >>> 20) & 0x7ff;
	var m = (BigInt(hi & 0xfffff) << 32n) | BigInt(lo);
	return e === 0 ? [m, -1074] : [m | (1n << 52n), e - 1075];
};

// the decimal digits * 10^ex (positive) read as a float, correctly rounded as C's strtof: Number() rounds to a double first, which
// is right unless that double lies exactly halfway between two floats (then the exact decimal decides)
var _FmnSized_readF32 = function(digits, ex)
{
	var d = Number(digits + 'e' + ex);
	var f = Math.fround(d);
	if (f === d || !isFinite(f)) { return f; }
	var g = _FmnSized_f32next(f, d > f);
	if ((f + g) / 2 !== d) { return f; }
	// d is a tie: compare digits * 10^ex with d = m * 2^k exactly
	var mk = _FmnSized_exact(d), m = mk[0], k = mk[1];
	var lhs = BigInt(digits), rhs = m;
	if (ex >= 0) { lhs *= 10n ** BigInt(ex); } else { rhs *= 10n ** BigInt(-ex); }
	if (k >= 0) { rhs <<= BigInt(k); } else { lhs <<= BigInt(-k); }
	return lhs === rhs ? f : (lhs > rhs) === (g > f) ? g : f;
};

// is x (positive, finite) exactly (d - 1/2) * 10^q, that is 2 x 10^-q = 2 d - 1?
var _FmnSized_isHalf = function(x, d, q)
{
	var mk = _FmnSized_exact(x), lhs = mk[0] * 2n, rhs = BigInt(2 * d - 1), k = mk[1];
	if (q > 0) { rhs *= 10n ** BigInt(q); } else { lhs *= 10n ** BigInt(-q); }
	if (k >= 0) { lhs <<= BigInt(k); } else { rhs <<= BigInt(-k); }
	return lhs === rhs;
};

var _FmnSized_f32ToString = function(x)
{
	if (x !== x) { return 'NaN'; }
	if (x === 0) { return '0'; }
	if (x === Infinity) { return 'Infinity'; }
	if (x === -Infinity) { return '-Infinity'; }
	var sign = '';
	if (x < 0) { sign = '-'; x = -x; }
	var digits = '', exp10 = 0;
	// as fmn_sz_fmt_f32: for p + 1 = 1 .. 9 digits, the rounded digits d, then d - 1, then d + 1: the first that reads back
	for (var p = 0; p < 9 && digits === ''; p++)
	{
		var e = x.toExponential(p);
		var at = e.indexOf('e');
		var d = Number(e.slice(0, at).replace('.', ''));
		var ex = Number(e.slice(at + 1));
		// toExponential rounds a tie up, C's printf to even: x exactly (d - 1/2) * 10^(ex - p) with d odd gives d - 1
		if (d % 2 === 1 && _FmnSized_isHalf(x, d, ex - p)) { d = d - 1; }
		var deltas = [0, -1, 1];
		for (var i = 0; i < 3; i++)
		{
			var d2 = d + deltas[i];
			if (d2 === 0) { continue; }
			if (_FmnSized_readF32(String(d2), ex - p) === x)
			{
				digits = String(d2);
				exp10 = ex + (digits.length - (p + 1));
				break;
			}
		}
	}
	digits = digits.replace(/(.)0+$/, '$1');
	var k = digits.length, n = exp10 + 1;
	var out =
		k <= n && n <= 21 ? digits + '0'.repeat(n - k)
		: 0 < n && n <= 21 ? digits.slice(0, n) + '.' + digits.slice(n)
		: -6 < n && n <= 0 ? '0.' + '0'.repeat(-n) + digits
		: digits[0] + (k > 1 ? '.' + digits.slice(1) : '') + 'e' + (n - 1 < 0 ? '-' + (1 - n) : '+' + (n - 1));
	return sign + out;
};

var _FmnSized_Float32 = {
	fromInt: function(n) { return Math.fround(n); },
	fromFloat: function(x) { return Math.fround(x); },
	toFloat: function(a) { return a; },
	toString: _FmnSized_f32ToString,
	add: F2(function(a, b) { return Math.fround(a + b); }),
	sub: F2(function(a, b) { return Math.fround(a - b); }),
	mul: F2(function(a, b) { return Math.fround(a * b); }),
	div: F2(function(a, b) { return Math.fround(a / b); }),
	// as C: pow in double, rounded once
	pow: F2(function(a, b) { return Math.fround(Math.pow(a, b)); }),
	neg: function(a) { return -a; },
	abs: function(a) { return a < 0 ? -a : a === 0 ? 0 : a; }
};


// WORD64 AND INT64 (JS-b)
//
// A Word64 is a BigInt that always holds the normalized value, 0 to 2^64 - 1: every operation wraps its result with
// BigInt.asUintN(64, ...), so it is exactly C's uint64_t arithmetic (SIZED-PLAN section 3: `//`, `modBy`, `remainderBy` by 0 give
// 0; shift counts `& 63`; shiftRightBy is logical; `fromInt` keeps the low 64 bits of the Int; `toInt` reads the bits as a signed
// Int). `==`, `compare`, Dict keys and List.sort work through _Utils_eq / _Utils_cmp, which take a bigint as they take a number.
// An Int64 is an Int (SIZED decision a), a Number on JavaScript: its bit operations and those of Bitwise64 are computed exactly on
// the 64 bit pattern (BigInt.asIntN(64, ...)) and given back as a Number, so they equal C's while the values stay within 2^53
// (beyond that a JavaScript Int is not exact anyway).

var _FmnSized_u64 = function(x) { return BigInt.asUintN(64, x); };
var _FmnSized_i64 = function(x) { return BigInt.asIntN(64, x); };

// a Number that is an Int (a whole number) as a BigInt; a non-finite one (only from Float arithmetic) as 0
var _FmnSized_big = function(n) { return Number.isFinite(n) ? BigInt(Math.trunc(n)) : 0n; };

var _FmnSized_popcount64 = function(x)
{
	x = BigInt.asUintN(64, x);
	return _FmnSized_popcount32(Number(x & 0xFFFFFFFFn)) + _FmnSized_popcount32(Number(x >> 32n));
};

var _FmnSized_clz64 = function(x)
{
	x = BigInt.asUintN(64, x);
	var high = Number(x >> 32n);
	return high !== 0 ? Math.clz32(high) : 32 + Math.clz32(Number(x & 0xFFFFFFFFn));
};

var _FmnSized_ctz64 = function(x)
{
	x = BigInt.asUintN(64, x);
	var low = Number(x & 0xFFFFFFFFn), high = Number(x >> 32n);
	return low !== 0 ? _FmnSized_ctz32(low) : high !== 0 ? 32 + _FmnSized_ctz32(high) : 64;
};

var _FmnSized_Word64 = (function()
{
	var w = _FmnSized_u64;
	var mul = function(a, b) { return w(a * b); };
	var pow = function(a, e)
	{
		var r = 1n;
		for (; e > 0n; e >>= 1n)
		{
			if (e & 1n) { r = mul(r, a); }
			a = mul(a, a);
		}
		return r;
	};
	var maxDecimal = 18446744073709551615n;
	return {
		fromInt: function(n) { return w(_FmnSized_big(n)); },
		toInt: function(a) { return Number(_FmnSized_i64(a)); },
		toString: function(a) { return a.toString(); },
		// decimal digits only, no sign; Nothing when the number does not fit (it does not wrap around)
		fromString: function(s)
		{
			if (!/^[0-9]+$/.test(s)) { return $elm$core$Maybe$Nothing; }
			var v = BigInt(s);
			return v > maxDecimal ? $elm$core$Maybe$Nothing : $elm$core$Maybe$Just(v);
		},
		add: F2(function(a, b) { return w(a + b); }),
		sub: F2(function(a, b) { return w(a - b); }),
		mul: F2(mul),
		pow: F2(pow),
		neg: function(a) { return w(-a); },
		abs: function(a) { return a; },
		idiv: F2(function(a, b) { return b === 0n ? 0n : a / b; }),
		mod: F2(function(m, x) { return m === 0n ? 0n : x % m; }),
		rem: F2(function(m, x) { return m === 0n ? 0n : x % m; }),
		and: F2(function(a, b) { return a & b; }),
		or: F2(function(a, b) { return a | b; }),
		xor: F2(function(a, b) { return a ^ b; }),
		complement: function(a) { return w(~a); },
		shiftLeftBy: F2(function(n, a) { return w(a << BigInt(n & 63)); }),
		shiftRightBy: F2(function(n, a) { return a >> BigInt(n & 63); }),
		popCount: _FmnSized_popcount64,
		countLeadingZeros: _FmnSized_clz64,
		countTrailingZeros: _FmnSized_ctz64,
		// ports (E3 D5): a JSON number, exact up to 2^53; an error above it. `encodeFloat` is Json.Encode.float.
		fmnPortEncode: function(encodeFloat)
		{
			return function(a)
			{
				if (a > 9007199254740992n)
				{
					throw new Error('Firmiana: the Word64 ' + a + ' is above 2^53, the largest whole number a JSON number holds exactly on JavaScript');
				}
				return encodeFloat(Number(a));
			};
		},
		// `succeed` and `fail` are those of Json.Decode, the value comes from Json.Decode.value; the failure text is C's
		fmnPortDecode: F3(function(succeed, fail, value)
		{
			var n = _Json_unwrap(value);
			return typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 9007199254740992
				? succeed(BigInt(n))
				: fail('Expecting a WORD64 (a whole number from 0 to 18446744073709551615)');
		})
	};
})();

// Int64 (an Int) and Bitwise64: the 64 bit pattern of the Int, back as a Number
var _FmnSized_bw64 = (function()
{
	var on = function(f) { return F2(function(a, b) { return Number(_FmnSized_i64(f(_FmnSized_big(a), _FmnSized_big(b)))); }); };
	return {
		and: on(function(a, b) { return a & b; }),
		or: on(function(a, b) { return a | b; }),
		xor: on(function(a, b) { return a ^ b; }),
		complement: function(a) { return Number(_FmnSized_i64(~_FmnSized_big(a))); },
		shiftLeftBy: F2(function(n, a) { return Number(_FmnSized_i64(_FmnSized_big(a) << BigInt(n & 63))); }),
		shiftRightBy: F2(function(n, a) { return Number(_FmnSized_i64(_FmnSized_big(a)) >> BigInt(n & 63)); }),
		shiftRightZfBy: F2(function(n, a) { return Number(_FmnSized_i64(_FmnSized_u64(_FmnSized_big(a)) >> BigInt(n & 63))); }),
		popCount: function(a) { return _FmnSized_popcount64(_FmnSized_big(a)); },
		countLeadingZeros: function(a) { return _FmnSized_clz64(_FmnSized_big(a)); },
		countTrailingZeros: function(a) { return _FmnSized_ctz64(_FmnSized_big(a)); }
	};
})();

var _FmnSized_Int64 = _FmnSized_bw64;
var _FmnSized_Bitwise64 = _FmnSized_bw64;

// Debug.toString of a Word64 (Elm's printer has no bigint case): the decimal digits, as C prints it. Function declarations are
// hoisted, so this holds wherever the Debug kernel stands in the output; without it (no Debug.toString) there is nothing to do.
if (typeof _Debug_toAnsiString !== 'undefined')
{
	var _FmnSized_debugElm = _Debug_toAnsiString;
	_Debug_toAnsiString = function(ansi, value)
	{
		return typeof value === 'bigint' ? _Debug_numberColor(ansi, value + '') : _FmnSized_debugElm(ansi, value);
	};
}
