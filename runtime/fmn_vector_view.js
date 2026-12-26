// fmn_vector_view.js -- Firmiana H22-8: the JavaScript twin of runtime/fmn_vector_view.h, Vector.toWord64s, Vector.fromWord64s and
// Vector.countBits (overlay/Vector.elm). Emitted after fmn_vector.js (Firmiana.JsVector); toWord64s makes a vector of the kind u64 and
// fromWord64s one of the kind u8, whose chunks Firmiana.JsVector emits with them. A version array has no single owner, so both views always
// copy. The byte order is little endian (as in C: byte i is bits 8 * (i mod 8) up of word i / 8; every JavaScript engine in use is
// little endian, which the typed array views follow). countBits counts the bytes of a typed buffer, except the kind f64, which holds Int
// and Int64 as well as Float: a whole number counts as an Int (64 bit two's complement, as C), any other number its IEEE bits. In a plain
// Array (kind any) a Bool counts 1 when True, a Word64 (BigInt) its 64 bits, a number as in f64. (A Float that is a whole number counts
// as an Int here and as its IEEE bits in C: countBits is meant for Int, Bool and the sized integers.)

var _FmnVec_view_pop8 = (function() { var t = new Uint8Array(256), i; for (i = 1; i < 256; i++) { t[i] = (i & 1) + t[i >> 1]; } return t; })();

function _FmnVec_view_pop64(x)
{
	var u = BigInt.asUintN(64, x), c = 0;
	while (u !== BigInt(0)) { c += _FmnVec_view_pop8[Number(u & BigInt(255))]; u = u >> BigInt(8); }
	return c;
}

function _FmnVec_view_popNum(x)
{
	var d;
	if (Number.isInteger(x)) { return _FmnVec_view_pop64(BigInt(x)); }
	d = new DataView(new ArrayBuffer(8));
	d.setFloat64(0, x, true);
	return _FmnVec_view_pop64(d.getBigUint64(0, true));
}

function _FmnVec_any_toWord64s(v)
{
	var a = _FmnVec_buf(v), n = v.n, m = (n + 7) >> 3, w = new BigUint64Array(m), b = new Uint8Array(w.buffer), i;
	if (a instanceof Uint8Array) { b.set(a.subarray(0, n)); }
	else { for (i = 0; i < n; i++) { b[i] = a[i]; } }
	return _FmnVec_new(_FmnVec_u64, w, m);
}

var _FmnVec_any_fromWord64s = F2(function(n, v)
{
	var a = _FmnVec_buf(v), m = v.n * 8, k = n < 0 ? 0 : n > m ? m : n, out = new Uint8Array(k), i;
	if (a instanceof BigUint64Array) { out.set(new Uint8Array(a.buffer, a.byteOffset, k)); }
	else { for (i = 0; i < k; i++) { out[i] = Number(BigInt.asUintN(8, BigInt.asUintN(64, a[i >> 3]) >> BigInt(8 * (i & 7)))); } }
	return _FmnVec_new(_FmnVec_u8, out, k);
});

function _FmnVec_any_countBits(v)
{
	var a = _FmnVec_buf(v), n = v.n, c = 0, b, i, x;
	if (ArrayBuffer.isView(a) && !(a instanceof Float64Array))
	{
		b = new Uint8Array(a.buffer, a.byteOffset, n * a.BYTES_PER_ELEMENT);
		for (i = 0; i < b.length; i++) { c += _FmnVec_view_pop8[b[i]]; }
		return c;
	}
	for (i = 0; i < n; i++)
	{
		x = a[i];
		if (typeof x === 'boolean') { c += x ? 1 : 0; }
		else if (typeof x === 'bigint') { c += _FmnVec_view_pop64(x); }
		else if (typeof x === 'number') { c += _FmnVec_view_popNum(x); }
		else if (typeof x === 'string') { c += _FmnVec_view_pop64(BigInt(x.codePointAt(0))); }
	}
	return c;
}
