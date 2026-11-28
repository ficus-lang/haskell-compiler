// fic_sized.js -- Ficus JS-a: the JavaScript kernels of the sized integers Int8 .. Word32 and of Float32 (overlay/<Type>.elm;
// docs/SIZED-PLAN.md section 3, docs/JS-FEATURES-DESIGN.md section 3), the JavaScript twin of runtime/fic_sized.h. Emitted once by
// the JavaScript generator (Ficus.JsOverlay) in a program that reaches a kernel of one of these modules; each kernel definition becomes
// `var $author$project$Word8$<name> = _FicSized_Word8.<name>;` (a member `add` of the type as `Word8$$add`).
// A value is a plain number that always holds the normalized value (sign extended for IntN, zero extended for WordN), so `toInt` is
// the identity. Every operation normalizes its result: 32 bit operations with `| 0` / `>>> 0`, `*` through Math.imul (no product
// passes 2^53). `//`, `modBy` and `remainderBy` by 0 give 0, `minBound // -1` wraps, shift counts are taken `& (width - 1)`, `fromInt`
// truncates (two's complement), `fromString` out of range is Nothing (written in Elm in the overlay). Float32 is a number that is
// always exactly a float (Math.fround after each operation, correctly rounded for + - * /), printed with the shortest 1 to 9 digits
// that read back as the same float, laid out as JavaScript prints a Number.

var _FicSized_popcount32 = function(x)
{
	x = x - ((x >>> 1) & 0x55555555);
	x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
	x = (x + (x >>> 4)) & 0x0f0f0f0f;
	return Math.imul(x, 0x01010101) >>> 24;
};

// bits: 8, 16 or 32; signed: IntN (true) or WordN (false)
var _FicSized_int = function(bits, signed)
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
		popCount: function(a) { return _FicSized_popcount32(a & mask); }
	};
};

var _FicSized_Int8 = _FicSized_int(8, true);
var _FicSized_Int16 = _FicSized_int(16, true);
var _FicSized_Int32 = _FicSized_int(32, true);
var _FicSized_Word8 = _FicSized_int(8, false);
var _FicSized_Word16 = _FicSized_int(16, false);
var _FicSized_Word32 = _FicSized_int(32, false);


// FLOAT32

var _FicSized_f32buf = new DataView(new ArrayBuffer(8));

// the float next to the float f (positive, finite) towards up (true) or down
var _FicSized_f32next = function(f, up)
{
	_FicSized_f32buf.setFloat32(0, f);
	_FicSized_f32buf.setUint32(0, _FicSized_f32buf.getUint32(0) + (up ? 1 : -1));
	return _FicSized_f32buf.getFloat32(0);
};

// the exact value of a positive finite double as [mantissa, exponent of 2] (BigInt, Number)
var _FicSized_exact = function(d)
{
	_FicSized_f32buf.setFloat64(0, d);
	var hi = _FicSized_f32buf.getUint32(0), lo = _FicSized_f32buf.getUint32(4);
	var e = (hi >>> 20) & 0x7ff;
	var m = (BigInt(hi & 0xfffff) << 32n) | BigInt(lo);
	return e === 0 ? [m, -1074] : [m | (1n << 52n), e - 1075];
};

// the decimal digits * 10^ex (positive) read as a float, correctly rounded as C's strtof: Number() rounds to a double first, which
// is right unless that double lies exactly halfway between two floats (then the exact decimal decides)
var _FicSized_readF32 = function(digits, ex)
{
	var d = Number(digits + 'e' + ex);
	var f = Math.fround(d);
	if (f === d || !isFinite(f)) { return f; }
	var g = _FicSized_f32next(f, d > f);
	if ((f + g) / 2 !== d) { return f; }
	// d is a tie: compare digits * 10^ex with d = m * 2^k exactly
	var mk = _FicSized_exact(d), m = mk[0], k = mk[1];
	var lhs = BigInt(digits), rhs = m;
	if (ex >= 0) { lhs *= 10n ** BigInt(ex); } else { rhs *= 10n ** BigInt(-ex); }
	if (k >= 0) { rhs <<= BigInt(k); } else { lhs <<= BigInt(-k); }
	return lhs === rhs ? f : (lhs > rhs) === (g > f) ? g : f;
};

// is x (positive, finite) exactly (d - 1/2) * 10^q, that is 2 x 10^-q = 2 d - 1?
var _FicSized_isHalf = function(x, d, q)
{
	var mk = _FicSized_exact(x), lhs = mk[0] * 2n, rhs = BigInt(2 * d - 1), k = mk[1];
	if (q > 0) { rhs *= 10n ** BigInt(q); } else { lhs *= 10n ** BigInt(-q); }
	if (k >= 0) { lhs <<= BigInt(k); } else { rhs <<= BigInt(-k); }
	return lhs === rhs;
};

var _FicSized_f32ToString = function(x)
{
	if (x !== x) { return 'NaN'; }
	if (x === 0) { return '0'; }
	if (x === Infinity) { return 'Infinity'; }
	if (x === -Infinity) { return '-Infinity'; }
	var sign = '';
	if (x < 0) { sign = '-'; x = -x; }
	var digits = '', exp10 = 0;
	// as fic_sz_fmt_f32: for p + 1 = 1 .. 9 digits, the rounded digits d, then d - 1, then d + 1: the first that reads back
	for (var p = 0; p < 9 && digits === ''; p++)
	{
		var e = x.toExponential(p);
		var at = e.indexOf('e');
		var d = Number(e.slice(0, at).replace('.', ''));
		var ex = Number(e.slice(at + 1));
		// toExponential rounds a tie up, C's printf to even: x exactly (d - 1/2) * 10^(ex - p) with d odd gives d - 1
		if (d % 2 === 1 && _FicSized_isHalf(x, d, ex - p)) { d = d - 1; }
		var deltas = [0, -1, 1];
		for (var i = 0; i < 3; i++)
		{
			var d2 = d + deltas[i];
			if (d2 === 0) { continue; }
			if (_FicSized_readF32(String(d2), ex - p) === x)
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

var _FicSized_Float32 = {
	fromInt: function(n) { return Math.fround(n); },
	fromFloat: function(x) { return Math.fround(x); },
	toFloat: function(a) { return a; },
	toString: _FicSized_f32ToString,
	add: F2(function(a, b) { return Math.fround(a + b); }),
	sub: F2(function(a, b) { return Math.fround(a - b); }),
	mul: F2(function(a, b) { return Math.fround(a * b); }),
	div: F2(function(a, b) { return Math.fround(a / b); }),
	// as C: pow in double, rounded once
	pow: F2(function(a, b) { return Math.fround(Math.pow(a, b)); }),
	neg: function(a) { return -a; },
	abs: function(a) { return a < 0 ? -a : a === 0 ? 0 : a; }
};
