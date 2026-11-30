// Ficus JS-c3 (docs/JS-VECTOR-DESIGN.md section 5): the port converters of the Ficus payload types on JavaScript, a chunk that
// Generate.JavaScript emits once, after runtime/fic_vector.js or runtime/fic_sized.js, when a port of the program reaches one of them
// (Ficus.JsPorts, Optimize.Port). A program without such a port is generated as before.
//
// Decoders are Elm's PRIM decoders (`_Json_decodePrim`: a function from the raw value to a Result), so a failure is an ordinary Elm
// Error: `Failure` with C's text for a scalar (runtime/fic_ports_fic.h), `Index i e` for an element of a Vector, exactly as Elm's List
// decoder builds it, and for a value that is neither an Array nor a typed array C's text (runtime/fic_ports.h fic_pd_explain):
// "Expecting a raw vector of <ELEMENT> elements or an ARRAY" for a numeric Vector (INT, FLOAT, INT8 .. WORD64, FLOAT32), "Expecting an
// ARRAY" for any other. A typed array inside a Json.Value stays refused by Elm's own decoders (Q5).
//
// The kernels of a Vector take the kind object of runtime/fic_vector.js (`_FicVec_any`) or of fic_vector_kind.js (`_FicVec_u8`, ..) and
// its typed array constructor (null for `any`).

// a scalar decoder of an IntN or WordN up to 32 bits: a whole number in range (-0 is stored as 0)
function _FicPort_sized(lo, hi, what)
{
	return _Json_decodePrim(function(x)
	{
		return typeof x === 'number' && Number.isInteger(x) && lo <= x && x <= hi
			? $elm$core$Result$Ok(x || 0)
			: _Json_expecting(what, x);
	});
}

// Word64 (a BigInt): a BigInt from 0 to 2^64 - 1, or a whole Number from 0 to 2^53 (the JS-b rule)
var _FicPort_word64 = _Json_decodePrim(function(x)
{
	return typeof x === 'bigint'
		? (x >= 0n && x <= 18446744073709551615n ? $elm$core$Result$Ok(x) : _FicPort_word64Fail(x))
		: typeof x === 'number' && Number.isInteger(x) && x >= 0 && x <= 9007199254740992
			? $elm$core$Result$Ok(BigInt(x))
			: _FicPort_word64Fail(x);
});

function _FicPort_word64Fail(x)
{
	return _Json_expecting('a WORD64 (a whole number from 0 to 18446744073709551615)', x);
}

// Float32: any number, rounded (Float32.fromFloat)
var _FicPort_float32 = _Json_decodePrim(function(x)
{
	return typeof x === 'number' ? $elm$core$Result$Ok(Math.fround(x)) : _Json_expecting('a FLOAT', x);
});

function _FicPort_isTyped(x)
{
	return ArrayBuffer.isView(x) && !(x instanceof DataView);
}

// outgoing, a numeric kind: a NEW typed array of the kind (a slice when the buffer already is one)
function _FicPort_vecOut(T)
{
	return function(v)
	{
		var a = _FicVec_buf(v), n = v.n;
		if (a instanceof T) { return _Json_wrap(a.slice(0, n)); }
		var out = new T(n);
		for (var i = 0; i < n; i++) { out[i] = a[i]; }
		return _Json_wrap(out);
	};
}

// outgoing, any other element type: a plain Array of the encoded elements (the content is copied first: no buffer is held across the
// calls into Elm code)
function _FicPort_vecOutAny(f)
{
	return function(v)
	{
		var n = v.n, xs = _FicVec_buf(v).slice(0, n), out = new Array(n);
		for (var i = 0; i < n; i++) { out[i] = _Json_unwrap(f(xs[i])); }
		return _Json_wrap(out);
	};
}

// incoming: an Array or a typed array, always copied; each element checked by `elem`. Fast path: a typed array of exactly the kind
// (T null: none, as for `Vector Int`, whose kind f64 is also Float's).
function _FicPort_vecIn(k, T, what)
{
	return function(elem)
	{
		return _Json_decodePrim(function(x)
		{
			if (T !== null && x instanceof T) { return $elm$core$Result$Ok(_FicVec_new(k, x.slice(), x.length)); }
			if (!_Json_isArray(x) && !_FicPort_isTyped(x)) { return _Json_expecting(what, x); }
			var n = x.length, a = k.mk(n);
			for (var i = 0; i < n; i++)
			{
				var r = _Json_runHelp(elem, x[i]);
				if (!$elm$core$Result$isOk(r)) { return $elm$core$Result$Err(A2($elm$json$Json$Decode$Index, i, r.a)); }
				a[i] = r.a;
			}
			return $elm$core$Result$Ok(_FicVec_new(k, a, n));
		});
	};
}
